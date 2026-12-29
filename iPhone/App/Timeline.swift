import SwiftUI

private struct Search: Equatable {
    let device: UUID
    let query: String
    let scope: ItemScope
    let reachable: Bool
}

enum FeedSync {
    static func mac(scope: ItemScope, contacted: Bool, received: Int) -> String {
        if received > 0 { return "已显示 \(received) 条，正在载入更多" }
        if !contacted { return "正在连接 Mac" }
        if scope == .knowledge { return "正在载入知识卡片" }
        return ItemScope.memories.contains(scope) || ItemScope.stories.contains(scope)
            ? "正在载入记忆" : "正在载入记录"
    }

    static func canShowEmpty(hasRows: Bool, hasNotice: Bool, progress: String?) -> Bool {
        !hasRows && !hasNotice && progress == nil
    }
}

/// Polling for approvals and typing in the journal do not invalidate a merged timeline.
private struct FeedInput: Equatable {
    let notes: [HandNote]
    let hidden: Set<String>
    let pages: [ItemScope: MacJournalPage]
    let apple: [AppleNote]
    let cloud: [CloudRecord]
    let scope: ItemScope
    let query: String

    func rows() -> [JournalRow] {
        JournalRow.rows(notes: notes, results: scope.macScopes.flatMap { pages[$0]?.items ?? [] }.filter { !hidden.contains($0.id) },
                        filter: scope, query: query, apple: apple, cloud: cloud)
    }
}

struct TimelineViewPhone: View {
    @Environment(PhoneSession.self) private var session
    @Environment(PhoneNavigation.self) private var navigation
    @EnvironmentObject private var cloud: PersonCloud
    @EnvironmentObject private var apple: PersonAppleSync
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let memory: Bool
    var lock: () -> Void
    @Binding var draft: String
    @State private var scope: ItemScope = .all
    @State private var memoryScope: ItemScope = .memory
    @State private var query = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var visibleSearch: Search?
    @State private var pages: [ItemScope: MacJournalPage] = [:]
    @State private var groups: [JournalGroup] = []
    @State private var shelfJSON: String?
    @State private var preparingShelf = false
    @State private var loading = false
    @State private var failure: String?
    @State private var loadID = UUID()
    @State private var showPairing = false
    @State private var showTrash = false
    @State private var selected: JournalID?

    private var search: Search {
        Search(device: session.device, query: query.trimmingCharacters(in: .whitespacesAndNewlines),
               scope: filter, reachable: session.connectionError == nil)
    }

    private var input: FeedInput {
        FeedInput(notes: filter.includesPhone ? session.notes : [],
                  hidden: Set(session.deleted.compactMap { $0.binding?.peer == session.journalPeer ? $0.binding?.remoteID : nil }),
                  pages: visibleSearch == search ? pages : [:],
                  apple: filter.includesApple && apple.enabled ? apple.records : [],
                  cloud: filter.includesCloud && cloud.signedIn ? cloud.records : [],
                  scope: filter, query: search.query)
    }

    private var filter: ItemScope { memory ? memoryScope : scope }
    private var showingCards: Bool {
        filter == .knowledge && session.mac != nil && visibleSearch == search && shelfJSON != nil
    }
    private var canBrowse: Bool {
        !memory || session.mac != nil || (cloud.signedIn && cloud.records.contains { $0.category == "memory" })
    }
    private var writing: Bool { !memory && navigation.composing }
    private var title: String {
        if writing { return "仅此 iPhone" }
        if memory { return memoryScope == .memory ? "记忆" : memoryScope.name }
        return "PersonOS"
    }
    private var appleName: String { apple.usingFolder ? "文件夹" : "iCloud" }

    var body: some View {
        NavigationStack {
            content
                .phonePage(title)
                .toolbar(showingCards ? .hidden : .visible, for: .navigationBar)
                .toolbar {
                    if !memory && !writing {
                        ToolbarItem(placement: .topBarLeading) { filters }
                        ToolbarItem(placement: .principal) {
                            if scope == .all {
                                Image("PersonWord").resizable().scaledToFit().frame(width: 100, height: 21)
                                    .accessibilityLabel("PersonOS").accessibilityAddTraits(.isHeader)
                            } else {
                                HStack(spacing: 2) {
                                    Text(verbatim: scope == .apple ? appleName : scope.name).font(.headline)
                                    Button { scope = .all } label: {
                                        Image(systemName: "xmark.circle.fill").font(.callout).foregroundStyle(.secondary)
                                            .frame(width: 36, height: 44).contentShape(Rectangle())
                                    }.accessibilityLabel("取消筛选")
                                }
                            }
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if writing {
                            Button("收起键盘", systemImage: "chevron.down") { navigation.composing = false }
                        } else if !memory {
                            if !searching {
                                Button("搜索", systemImage: "magnifyingglass") {
                                    searching = true
                                    searchFocused = true
                                }
                            }
                        } else if session.mac != nil {
                            MemoryMenu(selection: $memoryScope)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { dock }
                .navigationDestination(item: $selected) { id in
                    destination(id)
                }
                .sheet(isPresented: $showPairing) { PairingSheet() }
                .sheet(isPresented: $showTrash) { DeletedJournals() }
        }
        .onChange(of: navigation.intent, initial: true) { _, action in
            guard !memory, let action else { return }
            navigation.intent = nil
            selected = nil
            switch action {
            case .write:
                query = ""
                searching = false
                searchFocused = false
                navigation.composing = true
            case .search(let term):
                if !term.isEmpty && scope != .phone { scope = .all }
                navigation.composing = false
                query = term
                searching = true
                searchFocused = term.isEmpty
            }
        }
        .onChange(of: navigation.savedEntry) { _, _ in
            guard !memory else { return }
            if scope != .phone { scope = .all }
            query = ""
            searching = false
        }
        .onChange(of: memoryScope) { _, next in
            if next == .knowledge { query = ""; searchFocused = false }
        }
        .onChange(of: input, initial: true) { _, updated in
            groups = JournalGroup.timeline(updated.rows(), fold: !memory && updated.query.isEmpty)
            if case .phone(let id) = selected, session.deleted.contains(where: { $0.id == id }) { selected = nil }
            if case .mac(let id) = selected, updated.hidden.contains(id) { selected = nil }
        }
        .task(id: search) {
            if visibleSearch != search {
                pages = [:]
                shelfJSON = nil
                visibleSearch = search
            }
            await load(more: false)
        }
        .onChange(of: session.device) { _, _ in
            selected = nil
            scope = .all
            memoryScope = .memory
        }
        .onChange(of: cloud.signedIn) { _, active in
            if !active {
                if case .cloud = selected { selected = nil }
                if scope == .hosted { resetFilter() }
            }
        }
        .onChange(of: apple.enabled) { _, active in
            if !active {
                if case .apple = selected { selected = nil }
                if scope == .apple { resetFilter() }
            }
        }
    }

    private func resetFilter() {
        scope = .all
        query = ""
        searching = false
        searchFocused = false
    }

    @ViewBuilder private func destination(_ id: JournalID) -> some View {
        switch id {
        case .cloud(let key):
            if cloud.signedIn, let row = cloud.record(key) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        CloudRecordBody(row: row)
                        if let link = JournalLink(row.capture?.canonicalURL) {
                            JournalLinkView(link: link)
                        }
                    }.padding(22)
                }
                    .navigationTitle("PersonOS 云").navigationBarTitleDisplayMode(.inline)
            } else { unavailable }
        case .apple(let key):
            if apple.enabled, let note = apple.records.first(where: { $0.id == key }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(verbatim: note.title).font(.title2.weight(.semibold))
                        Text(verbatim: [appleLabel(key), note.source, note.created.formatted()]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(verbatim: note.text).lineSpacing(5).textSelection(.enabled)
                        ForEach(JournalPreview(title: note.title, text: note.text, expanded: true,
                                               detectLinks: true).links) { link in
                            JournalLinkView(link: link)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }
                .navigationTitle(appleName).navigationBarTitleDisplayMode(.inline)
            } else { unavailable }
        case .mac, .phone:
            if let row = groups.lazy.flatMap(\.members).first(where: { $0.id == id }) {
                ItemReader(row: row) { Task { await load(more: false) } }
            } else { unavailable }
        }
    }

    private var unavailable: some View {
        PhoneEmptyState(title: "这条资料已不可用")
    }

    private func sourceOption(_ value: ItemScope, _ label: String) -> some View {
        Button { scope = value } label: {
            if value == scope { Label(label, systemImage: "checkmark") }
            else { Text(label) }
        }
    }

    private var visibleTypes: [ItemScope] {
        ItemScope.originals.filter { kind in
            switch kind {
            case .library: session.mac != nil
            case .attachments: session.notes.contains { $0.attachment != nil }
            case .session: session.mac != nil || cloud.signedIn
            case .file, .audio, .photo, .movie:
                session.mac != nil || cloud.signedIn || session.notes.contains(where: kind.includes(note:))
            default: true
            }
        }
    }

    private var filters: some View {
        Menu {
            Section("来源") {
                sourceOption(.all, "全部来源")
                sourceOption(.phone, ItemScope.phone.name)
                if session.mac != nil { sourceOption(.mac, "Mac") }
                if apple.enabled { sourceOption(.apple, appleName) }
                if cloud.signedIn { sourceOption(.hosted, "PersonOS 云") }
            }
            if session.mac != nil || cloud.signedIn || apple.enabled || !session.notes.isEmpty {
                Menu("按类型筛选", systemImage: "line.3.horizontal.decrease") {
                    ForEach(visibleTypes) { kind in
                        Button { scope = kind } label: {
                            if scope == kind { Label(kind.name, systemImage: "checkmark") }
                            else { Text(kind.name) }
                        }
                    }
                }
            }
            Section {
                Button("浏览标签", systemImage: "tag") { navigation.present(.tags) }
                Button("最近删除", systemImage: "trash") { showTrash = true }
                Button("Apple 健康", systemImage: "heart") { navigation.present(.health) }
                Button("设备与设置", systemImage: "gearshape") { navigation.present(.settings) }
                Button("立即锁定", systemImage: "lock", action: lock)
            }
        } label: {
            Label("筛选与设置", systemImage: "line.3.horizontal.decrease")
        }
    }

    private var dock: some View {
        VStack(spacing: 10) {
            if searching || (memory && canBrowse && !showingCards) {
                PhoneSearchBar(query: $query, focused: $searchFocused, prompt: memory ? "搜索记忆" : "搜索记录",
                               cancel: memory ? nil : { searching = false; query = ""; searchFocused = false })
            } else if !memory {
                JournalInput(draft: $draft) { navigation.savedEntry += 1 }
            }
            PhoneRail()
                .opacity(writing || searchFocused ? 0 : 1)
                .animation(reduceMotion || writing ? nil : .easeIn(duration: 0.13).delay(0.13), value: writing)
                .frame(height: writing || searchFocused ? 0 : 46, alignment: .top)
                .accessibilityHidden(writing || searchFocused)
                .allowsHitTesting(!writing && !searchFocused)
        }
        .background {
            if !memory || canBrowse {
                Color.phoneCanvas
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [.clear, .phoneCanvas], startPoint: .top, endPoint: .bottom)
                            .frame(height: 24).offset(y: -24)
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
        }
        .padding(.bottom, writing || searchFocused ? -2 : 0)
        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: writing)
    }

    @ViewBuilder private var content: some View {
        if showingCards, let shelfJSON {
            PhoneKnowledgeReader(json: shelfJSON, onReady: { preparingShelf = false }) {
                self.shelfJSON = nil
                failure = "暂时无法显示知识卡片，请下拉重试。"
            }
            .id(loadID)
            .overlay {
                if preparingShelf {
                    ZStack {
                        PhonePaper()
                        syncIndicator("正在整理卡片")
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                MemoryMenu(selection: $memoryScope)
                    .font(.title3).foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    .padding(.top, 10).padding(.trailing, 16)
            }
        } else if canBrowse {
            list
        } else {
            PhoneEmptyState(title: "连接 Mac，查看记忆和知识", pair: { showPairing = true })
        }
    }

    private var journalOnly: Bool {
        session.connectionError != nil && session.syncsNotes && session.journalContact
    }

    private var notices: [String] {
        var result: [String] = []
        if filter.includesPhone, let message = session.storageError { result.append(message) }
        if !filter.macScopes.isEmpty, let error = session.connectionError ?? failure {
            result.append(journalOnly ? "Mac 已锁定，手记仍可同步" : "Mac · " + error)
        }
        if filter.includesApple, apple.enabled, let issue = apple.issue { result.append(appleName + " · " + issue) }
        if filter.includesCloud, cloud.signedIn, let issue = cloud.connectionIssue {
            result.append("PersonOS 云 · " + issue)
        }
        return result
    }

    private var progress: String? {
        // The first render precedes the load task, including just after pairing.
        if session.mac != nil, !filter.macScopes.isEmpty, search.reachable,
           visibleSearch != search || loading {
            return FeedSync.mac(scope: filter, contacted: session.lastContact != nil,
                                received: visibleSearch == search ? groups.count : 0)
        }
        if filter.includesCloud, cloud.signedIn, !cloud.loaded, cloud.connectionIssue == nil {
            return "正在同步 PersonOS 云"
        }
        if filter.includesApple, apple.enabled, apple.lastSync == nil, apple.busy {
            return "正在同步" + appleName
        }
        return nil
    }

    private func syncIndicator(_ label: String) -> some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(verbatim: label).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed.progress")
        .allowsHitTesting(false)
    }

    private var list: some View {
        let filtered = !memory && scope != .all
        let messages = notices
        let status = progress
        let empty = FeedSync.canShowEmpty(hasRows: !groups.isEmpty, hasNotice: !messages.isEmpty, progress: status)
        let hasMore = pages.values.contains { $0.more }
        // An older cloud history may extend far past this Mac page.
        let boundary = pages.values.filter(\.more).compactMap { $0.items.last?.created }.max()
        let nextAfter = boundary.flatMap { limit in groups.last(where: { $0.first.item.created >= limit })?.id }
        return List {
            ForEach(messages, id: \.self) { message in
                Text(verbatim: message).font(.subheadline).foregroundStyle(.secondary)
            }
            if !journalOnly, !filter.macScopes.isEmpty, session.mac != nil, session.connectionError != nil || failure != nil {
                Button("重试") { Task { await refreshMac() } }
                    .disabled(loading)
                    .listRowSeparator(.hidden)
            }
            if let status, !groups.isEmpty, !hasMore {
                syncIndicator(status).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            ForEach(groups) { group in
                if !memory, let day = group.day {
                    JournalDayTitle(day: day)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: group.id == groups.first?.id ? 6 : 19, leading: 22, bottom: 5, trailing: 20))
                }
                if group.members.count > 1 {
                    JournalPlaceholderGroup(group: group) { selected = $0 }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
                } else {
                    entry(group.first)
                }
                if group.id == nextAfter { nextPage }
            }
            if hasMore && nextAfter == nil { nextPage }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, memory ? 44 : 0)
        .contentMargins(.top, memory ? 8 : 5, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            if filter.includesApple { apple.refresh() }
            if filter.includesCloud && cloud.signedIn { await cloud.refresh() }
            if !filter.macScopes.isEmpty { await refreshMac() }
        }
        .overlay {
            if let status, groups.isEmpty {
                syncIndicator(status)
            } else if empty {
                if !filtered && search.query.isEmpty && !memory {
                    VStack(spacing: 5) {
                        Text(greeting).font(.body.weight(.medium))
                        Text("今天想记点什么？").font(.body).foregroundStyle(.primary.opacity(0.72))
                    }.allowsHitTesting(false)
                } else {
                    PhoneEmptyState(title: !search.query.isEmpty ? "没有匹配的内容" :
                        filter == .knowledge ? "暂无知识卡片" : memory ? "暂无记忆" : "暂无记录")
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var nextPage: some View {
        Button { Task { await load(more: true) } } label: {
            Group {
                if loading, let progress { syncIndicator(progress) }
                else { Image(systemName: "chevron.down.circle").font(.title2) }
            }.frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityLabel("继续载入 Mac 记录")
        .disabled(loading)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func appleLabel(_ id: UUID) -> String {
        if apple.usingFolder { return apple.folderName.isEmpty ? "文件夹" : "文件夹 · " + apple.folderName }
        if apple.conflicts.contains(where: { $0.id == id }) { return "iCloud · 有冲突" }
        return apple.queued(id) ? "iCloud · 待同步" : "iCloud"
    }

    private func entry(_ row: JournalRow) -> some View {
        JournalEntry(row: row, memory: memory, showCategory: memory && memoryScope == .memory,
                     status: status(for: row), open: { selected = row.id }) { path in
            query = "#" + path
            searching = true
            searchFocused = false
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: memory ? 6 : 5, leading: 12, bottom: memory ? 6 : 5, trailing: 12))
    }

    private func status(for row: JournalRow) -> JournalEntry.Status? {
        if let binding = row.local?.binding, binding.peer == session.journalPeer {
            if binding.conflict != nil { return .macConflict }
            if binding.dirty { return .macPending }
        }
        if case .apple(let id) = row.id {
            if apple.conflicts.contains(where: { $0.id == id }) { return .conflict }
            if apple.queued(id) { return .queued }
        }
        return (row.level ?? 0) >= 2 ? .sensitive : nil
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<11: "早上好"
        case 11..<14: "中午好"
        case 14..<18: "下午好"
        default: "晚上好"
        }
    }

    private func refreshMac() async {
        let current = search
        await session.refresh()
        // Reconnecting changes the search identity and starts its own load task.
        if current == search, current.reachable, !Task.isCancelled { await load(more: false) }
    }

    private func load(more append: Bool) async {
        let current = search
        let id = UUID()
        loadID = id
        failure = nil
        loading = false
        guard let mac = session.mac, current.reachable, !current.scope.macScopes.isEmpty else { return }
        guard current.query.unicodeScalars.count <= 256 else { failure = "搜索内容最多 256 字。"; return }
        loading = true
        defer { if id == loadID { loading = false } }
        if !append && !current.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(270)) } catch { return }
        }
        if !memory, let path = ContextTags.filter(current.query) {
            // A tag found only in a private cloud space must not be sent to the Mac.
            if !session.hasPairedTag(path) { await session.refreshTags() }
            guard id == loadID, current == search, !Task.isCancelled else { return }
            guard session.hasPairedTag(path) else { pages = [:]; failure = session.tagError; return }
        }
        for index in current.scope.macScopes {
            var page = pages[index] ?? MacJournalPage()
            if append && !page.more { continue }
            guard id == loadID, current == search, !Task.isCancelled else { return }
            do {
                let batch: [LinkedItem]
                if index == .knowledge, !append, current.query.isEmpty {
                    let reply = try await mac.knowledgeShelf(limit: MacJournalPage.limit)
                    guard !Task.isCancelled, id == loadID, current == search else { return }
                    if let json = reply.cardJSON {
                        preparingShelf = true
                        shelfJSON = json
                        pages = [:]
                        return
                    }
                    batch = reply.items ?? []
                } else {
                    batch = try await mac.list(scope: index.rawValue, query: current.query,
                                               limit: MacJournalPage.limit, offset: append ? page.items.count : 0)
                }
                guard !Task.isCancelled, id == loadID, current == search else { return }
                page.receive(batch, appending: append)
                pages[index] = page
            } catch {
                guard !Task.isCancelled, id == loadID, current == search else { return }
                if !append { pages[index] = nil }
                if failure == nil {
                    failure = memory && (error as? LinkFailure)?.reason == LinkFailure().reason
                        ? "请确认 Mac 在线、已解锁并已更新 PersonOS。" : error.localizedDescription
                }
            }
        }
    }
}
