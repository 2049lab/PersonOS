import SwiftUI

struct ConnectorGallery: View {
    @ObservedObject var m: PersonModel
    @ObservedObject var folders: FolderConnector
    @ObservedObject var appActivity: AppActivityStore
    @ObservedObject var planner: PlannerStore
    @ObservedObject var connections: ConnectedStore
    @State var connectionSheet: ConnectedSource?
    @State var startingSource: ConnectedSource?
    @State var openingConnection: Task<Void, Never>?
    @State var initialChoices: [ConnectedChoice]?
    @State var connectionFailure: (issue: ConnectedFailure, retry: ConnectedSource)?
    @State var githubAvailable = false
    @AppStorage(OnePasswordIndex.connectedKey) private var onePasswordConnected = false
    @State private var showingOnePassword = false
    @ObservedObject var sync: AgentSync
    @ObservedObject var cloud: CloudConnections
    @ObservedObject var hi: LibraryConnector
    @ObservedObject var wechat: LibraryConnector
    @ObservedObject var redoc: LibraryConnector
    @Binding var permissions: [String: Bool]
    let allow: (String, Bool) -> Void
    @State var query = ""
    @State private var selected: Connector?
    @ObservedObject var hub = HubStore.shared
    @State var market = HubBrowser()
    @State private var showingAgents = false
    @State private var sessionSetup: HubEntry?
    @State private var targetingMarket = false
    @State private var publishing = false
    @State var health = MacHealthStore.Summary()
    @FocusState private var searching: Bool
    @Environment(\.appearsActive) private var appearsActive
    @State private var updatesVisible = false

    private var marketActive: Bool {
        appearsActive && m.setupStage == nil && !m.showImport && m.requestedConnector == nil &&
            selected == nil && connectionSheet == nil && !showingOnePassword && sessionSetup == nil &&
            !market.managing && !publishing && market.review == nil
    }

    private var showingAllUpdates: Bool {
        market.installedOnly && !showingAgents && market.selectedID == nil && market.category == nil && query.isEmpty
    }

    private func openUpdates() {
        searching = false
        browse(installed: true)
        if hub.updatesRequested { hub.updatesRequested = false }
        hub.markUpdatesSeen()
    }

    private func browse(_ category: HubCategory? = nil, installed: Bool = false, search: String = "") {
        market.category = category
        market.installedOnly = installed
        market.selectedID = nil
        showingAgents = false
        query = search
        market.position.scrollTo(edge: .top)
    }

    private func switchMarket(_ source: HubSource?) {
        market.sourceID = source?.isDefault == false ? source?.id : nil
        market.order = .featured
        browse()
    }

    var body: some View {
        let current = market.selection(in: hub.entries)
        let inDirectory = current == nil && !showingAgents
        ZStack(alignment: .top) {
            // Retain the native scroll view so Back restores even a manually scrolled list.
            VStack(spacing: 0) {
                header.padding(.horizontal, POS.posSpace32).padding(.top, POS.posSpace28)
                controls.padding(.horizontal, POS.posSpace32).padding(.top, POS.posSpace12)
                if inDirectory { notices }
                if permissions.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    directory
                }
            }
            .opacity(inDirectory ? 1 : 0)
            .disabled(!inDirectory)
            .allowsHitTesting(inDirectory)
            .accessibilityHidden(!inDirectory)
            if !inDirectory {
                VStack(spacing: 0) {
                    backButton
                    notices
                    if let current {
                        if let family = current.codeCollector {
                            codeDetail(current, family: family)
                        } else {
                            detail(current)
                        }
                    } else {
                        agentSessionList
                    }
                }
                .id(current?.id)
            }
        }
        .frame(maxWidth: 1100)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .posCanvas()
        .onChange(of: m.requestedConnector, initial: true) { _, target in
            guard let target else { return }
            m.requestedConnector = nil
            guard Connector.all.contains(target) else { return }
            browse(installed: true, search: target.name)
            selected = target
        }
        .task {
            hub.start()
            hub.checkOnMarketOpen()
        }
        .task(id: appearsActive) {
            if appearsActive { githubAvailable = await ConnectedGitHub.hasLogin() }
        }
        .onDisappear { cancelConnection(); showingOnePassword = false }
        .disabled(startingSource != nil)
        .overlay(alignment: .top) { connectionNotice }
        .task(id: hub.updatesRequested && marketActive && !hub.busy) {
            guard hub.updatesRequested, marketActive, !hub.busy else { return }
            await Task.yield()
            guard !Task.isCancelled, hub.updatesRequested, marketActive, !hub.busy else { return }
            openUpdates()
        }
        .onChange(of: market.selectedID) { _, selection in
            if selection != nil { searching = false; market.hovered = nil }
        }
        .onChange(of: m.connectorFindFocus) { _, _ in
            guard market.review == nil, selected == nil, sessionSetup == nil, !showingOnePassword, !market.managing, !publishing else { return }
            market.selectedID = nil
            showingAgents = false
            searching = true
        }
        .onChange(of: query) { _, value in
            if !value.isEmpty { market.selectedID = nil; showingAgents = false }
            market.position.scrollTo(edge: .top)
        }
        .onChange(of: marketSources.map(\.id)) { _, ids in
            if let id = market.sourceID, !ids.contains(id) { switchMarket(nil) }
        }
        .task(id: permissions["agents"]) {
            if permissions["agents"] == true { await sync.discover() }
        }
        .overlay {
            if targetingMarket {
                RoundedRectangle(cornerRadius: POS.posRadiusGroup)
                    .strokeBorder(Color.iris, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !hub.busy, !market.managing, !publishing, market.review == nil,
                  urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            inspect(url)
            return true
        } isTargeted: { targetingMarket = $0 }
        .sheet(isPresented: $publishing) {
            HubSubmissionView().preferredColorScheme(.light)
        }
        .sheet(isPresented: $market.managing) {
            HubSourceManager(hub: hub) { id in
                switchMarket(marketSources.first { $0.id == id })
            }.preferredColorScheme(.light)
        }
        .sheet(item: $market.review) { change in
            HubReviewView(change: change) {
                market.review = nil
                apply(change) { installed in
                    guard showingAgents, m.page == .sources, market.review == nil,
                          AgentSessionPackage.accepts(installed), market.selectedID == installed.id else { return }
                    market.selectedID = nil
                    sessionSetup = installed
                }
            }.preferredColorScheme(.light)
        }
        .sheet(item: $sessionSetup) { entry in
            SnapshotSetup(item: entry, hub: hub).preferredColorScheme(.light)
        }
        .sheet(item: $connectionSheet, onDismiss: { initialChoices = nil }) { source in
            ConnectedPanel(source: source, store: connections, initialChoices: initialChoices).preferredColorScheme(.light)
        }
        .sheet(isPresented: $showingOnePassword) {
            if let lock = m.appLock {
                OnePasswordPanel().environmentObject(lock).preferredColorScheme(.light)
                    .onReceive(lock.$phase) { phase in
                        if phase != .unlocked { showingOnePassword = false }
                    }
            }
        }
        .sheet(item: $selected) { item in
            if item == .folder {
                FolderConnectorView(connector: folders).preferredColorScheme(.light)
            } else {
                ConnectorDetail(item: item, m: m, sync: sync, permissions: $permissions, allow: allow)
                    .preferredColorScheme(.light)
            }
        }
    }

    private var backButton: some View {
        Button {
            if market.selection(in: hub.entries) == nil { showingAgents = false }
            market.selectedID = nil
        } label: {
            HStack(spacing: POS.posSpace8) {
                Image(systemName: "chevron.backward").font(.posControl.weight(.semibold))
                Text(String(localized: "返回列表")).font(.posReading)
            }
            .frame(height: POS.posSizeButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Color.hint)
        .keyboardShortcut("[", modifiers: .command)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, POS.posSpace32).padding(.top, POS.posSpace32)
    }

    @ViewBuilder private var notices: some View {
        if !cloud.issue.isEmpty && selected == nil {
            Text(cloud.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                .padding(.horizontal, POS.posSpace32)
        }
        if !hub.issue.isEmpty {
            HStack {
                Text(hub.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                Spacer()
                POSIconButton(symbol: "xmark", label: String(localized: "清除提示")) { hub.clearIssue() }
            }.padding(.horizontal, POS.posSpace32).padding(.top, POS.posSpace8)
        }
    }

    func open(_ destination: HubDestination) {
        switch destination {
        case .agents:
            searching = false
            market.selectedID = nil
            showingAgents = true
        case .fileImport: m.showImport = true
        case .connected(let source): startConnection(source)
        case .settings(let item):
            guard Connector.all.contains(item) else { return }
            cloud.clearIssue()
            selected = item
        }
    }

    private var marketSources: [HubSource] {
        var list = hub.sources
        if let local = hub.entries.first(where: \.isLocal) { list.append(local.source) }
        return list
    }

    private var updateMenu: some View {
        Menu(String(localized: "更新检查")) {
            Toggle(String(localized: "自动检查更新"), isOn: $hub.automaticChecks)
            Picker(String(localized: "检查频率"), selection: $hub.updateIntervalHours) {
                Text(String(localized: "每 6 小时")).tag(6)
                Text(String(localized: "每 12 小时")).tag(12)
                Text(String(localized: "每天")).tag(24)
                Text(String(localized: "每 3 天")).tag(72)
                Text(String(localized: "每周")).tag(168)
            }.pickerStyle(.menu).disabled(!hub.automaticChecks)
            Toggle(String(localized: "系统通知"), isOn: Binding(
                get: { hub.notificationsEnabled },
                set: { enabled in Task { await hub.setNotificationsEnabled(enabled) } }
            )).disabled(!hub.automaticChecks)
            Divider()
            if hub.checkingUpdates {
                Text(String(localized: "正在检查…"))
            } else if let date = hub.lastUpdateCheck {
                let time = date.formatted(.dateTime.month().day().hour().minute())
                Text(String(localized: "上次检查 \(time)"))
            } else {
                Text(String(localized: "尚未检查"))
            }
        }
    }

    private var marketMenu: some View {
        let sources = marketSources
        let current = sources.first { $0.id == market.sourceID } ?? sources.first(where: \.isDefault)
        let title = market.installedOnly ? String(localized: "全部市场") : current?.marketTitle ?? "PersonOS Hub"
        let address = market.installedOnly || current?.isDefault == true ? "" : current?.address ?? ""
        return Menu {
            ForEach(sources) { source in
                Button { switchMarket(source) } label: {
                    if !market.installedOnly && source.id == current?.id { Label(source.displayName, systemImage: "checkmark") }
                    else { Text(source.displayName) }
                }
            }
            Divider()
            let bookmarks = hub.bookmarkedEntries
            if !bookmarks.isEmpty {
                Menu(String(localized: "我的收藏")) {
                    ForEach(bookmarks) { item in
                        Button(item.displayName) { market.selectedID = item.id }
                    }
                }
            }
            Button(String(localized: "管理市场…")) { hub.clearIssue(); market.managing = true }.disabled(hub.busy)
            updateMenu
            Divider()
            Button(String(localized: "发布我的采集器…")) { publishing = true }
            Link(String(localized: "开发采集器…"), destination: HubSubmission.development)
        } label: {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 22, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.hint)
                if hub.sources.contains(where: { !$0.issue.isEmpty }) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(POS.posTextWarning)
                }
            }.contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        .accessibilityLabel(String(localized: "切换插件市场")).accessibilityValue(title).accessibilityAddTraits(.isHeader)
        .help(address.isEmpty ? String(localized: "切换或管理插件市场") : address)
    }

    private var header: some View {
        HStack(spacing: POS.posSpace16) {
            marketMenu.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            POSSegments(labels: [String(localized: "发现"), String(localized: "已安装")], selected: market.installedOnly ? 1 : 0,
                        width: Connector.Filter.width, capsule: true) { index in
                browse(installed: index == 1)
            }
            .fixedSize()
            HStack(spacing: POS.posSpace12) {
                if hub.busy || hub.checkingUpdates || sync.scanning {
                    ProgressView().controlSize(.small).frame(width: POS.posSizeBadge)
                } else {
                    POSIconButton(symbol: "arrow.clockwise", label: String(localized: "刷新插件市场")) {
                        Task {
                            if permissions["agents"] == true { await sync.discover() }
                            await hub.refresh()
                        }
                    }
                }
                Button {
                    if let url = HubPicker.choose(.package) { inspect(url) }
                } label: {
                    Text(String(localized: "本地安装")).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white).padding(.horizontal, 15).frame(height: POS.posSizeButton)
                        .background(Color.ink, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).fixedSize().disabled(hub.busy)
            }.frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }.posHeader()
    }

    private func chooseCategory(_ category: HubCategory?) {
        browse(category, installed: market.installedOnly, search: query)
    }

    private var categoryMenu: some View {
        var all = market
        all.category = nil
        let categories = all.listing(hub.entries, query: "", forCategoryMenu: true, githubAvailable: githubAvailable,
                                     linked: connections.linked, onePasswordConnected: onePasswordConnected).categories
        let title = market.category?.title ?? String(localized: "全部分类")
        return Menu {
            Button(String(localized: "全部分类")) { chooseCategory(nil) }
            Divider()
            ForEach(categories, id: \.self) { group in
                Button { chooseCategory(group) } label: {
                    if market.category == group { Label(group.title, systemImage: "checkmark") }
                    else { Text(group.title) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.posControl)
                Image(systemName: "chevron.down").font(.caption)
            }.foregroundStyle(market.category == nil ? Color.hint : Color.ink).contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .accessibilityLabel(String(localized: "选择分类")).accessibilityValue(title)
    }

    private var controls: some View {
        HStack(spacing: POS.posSpace12) {
            search
            Menu {
                Picker(String(localized: "排序"), selection: $market.order) {
                    ForEach(HubOrder.allCases, id: \.self) { order in Text(order.title).tag(order) }
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                Image(systemName: market.order == .featured ? "line.3.horizontal.decrease" : "arrow.up.arrow.down")
                    .font(.posSection).foregroundStyle(Color.hint)
                    .frame(width: POS.posSizeBadge, height: POS.posSizeBadge).contentShape(Rectangle())
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                .accessibilityLabel(String(localized: "排序")).help(String(localized: "排序"))
            if hub.availableUpdateCount > 0 && !showingAllUpdates {
                Button(action: openUpdates) {
                    Text(String(localized: "\(hub.availableUpdateCount.formatted()) 个更新")).font(.posControl)
                        .foregroundStyle(Color.iris).frame(height: POS.posSizeButton)
                }.buttonStyle(.plain).fixedSize().help(String(localized: "查看全部市场的更新"))
            }
            Spacer(minLength: 0)
            CloudAccountMenu(cloud: cloud)
            categoryMenu
            Divider().frame(height: POS.posSpace16)
            Button { m.openSettings(.permissions) } label: {
                HStack(spacing: 5) {
                    Text(SettingsPane.permissions.title)
                    Image(systemName: "arrow.up.right").font(.caption)
                }.font(.posControl).foregroundStyle(Color.hint)
            }
        }.frame(height: POS.posSpace40).lineLimit(1)
    }

    private var placeholder: String {
        if market.installedOnly { return String(localized: "搜索已安装的插件") }
        if let group = market.category { return String(localized: "搜索\(group.title)") }
        return String(localized: "搜索插件")
    }

    private var search: some View {
        HStack(spacing: POS.posSpace8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain).focused($searching)
                .onExitCommand { query = ""; searching = false }
            if !query.isEmpty {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
                }.accessibilityLabel(String(localized: "清除搜索"))
            }
        }
        .font(.posControl).padding(.horizontal, POS.posSpace12)
        .frame(minWidth: 134, idealWidth: 224, maxWidth: 224, minHeight: POS.posSizeButton, maxHeight: POS.posSizeButton)
        .background(Color.white, in: Capsule())
        .overlay(Capsule().strokeBorder(searching ? POS.posLineFocus.opacity(POS.posOpacityFocus) : Color.ink.opacity(0.13)))
        .clipShape(Capsule())
    }

    let columns = Array(repeating: GridItem(.flexible(), spacing: POS.posSpace32), count: 2)

    @ViewBuilder private var directory: some View {
        let list = market.listing(hub.entries, query: query, githubAvailable: githubAvailable,
                                  linked: connections.linked, onePasswordConnected: onePasswordConnected)
        if list.isEmpty {
            empty
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: POS.posSpace32) {
                    if !list.updates.isEmpty { updatesGroup(list) }
                    ForEach(list.categories, id: \.self) { group in
                        let cards = list.cards(in: group, order: market.order)
                        if !cards.isEmpty { categorySection(group, cards: cards, list: list) }
                    }
                    marketGroup(String(localized: "暂不可用"), list.visible(list.unavailable))
                }
                .padding(.horizontal, POS.posSpace24)
                .padding(.top, POS.posSpace20).padding(.bottom, POS.posSpace32)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($market.position)
            .onChange(of: market.order) { _, _ in market.position.scrollTo(edge: .top) }
        }
    }

    private func updatesGroup(_ list: HubListing) -> some View {
        let releases = marketActive && market.selectedID == nil && !showingAgents && updatesVisible ? HubUpdatePolicy.releases(in: list.updates) : [:]
        return marketGroup(String(localized: "可更新"), list.visible(list.updates))
            .onScrollVisibilityChange(threshold: 0.01) { updatesVisible = $0 }
            .onDisappear { updatesVisible = false }
            .task(id: releases) {
                guard !releases.isEmpty else { return }
                await Task.yield()
                guard !Task.isCancelled, marketActive, market.selectedID == nil, !showingAgents, updatesVisible else { return }
                if showingAllUpdates { hub.markUpdatesSeen() }
                else { hub.markUpdatesSeen(in: list.updates) }
            }
    }

    private func categorySection(_ group: HubCategory, cards: [HubCard], list: HubListing) -> some View {
        let preview = market.category == nil && !market.installedOnly && market.order == .featured &&
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && cards.count > 4
        return section(group.title, category: group, total: preview ? cards.count : nil) {
            ForEach(cards.prefix(preview ? 4 : cards.count)) { card in
                switch card {
                case .package(let item): marketTile(item)
                case .connector(let item): tile(item)
                case .agentSessions: agentSessionsTile(list)
                case .service(let item): serviceTile(item)
                case .onePassword: onePasswordTile
                }
            }
        }
    }

    private var onePasswordTile: some View {
        let name = HubCard.onePassword.name
        let caption = String(localized: "在本机查找所选登录项目")
        let action = onePasswordConnected ? String(localized: "管理") : String(localized: "连接")
        return Button {
            guard m.appLock?.unlocked == true, startingSource == nil else { return }
            showingOnePassword = true
        } label: {
            HStack(spacing: POS.posSpace12) {
                AppIcon(logo: nil, symbol: "key.fill", tint: .blue, size: POS.posSizeTile,
                        applications: [PrivateItemApplication.bundle])
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    HStack(spacing: POS.posSpace8) {
                        Text(name).font(.posTitle)
                        HubOfficialTag()
                    }
                    Text(caption).font(.posReading).foregroundStyle(Color.hint)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if onePasswordConnected {
                        Text(action).font(.posControl)
                    } else {
                        Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                    }
                }.foregroundStyle(Color.ink).frame(minWidth: 32, minHeight: 32).fixedSize()
            }
            .padding(.horizontal, POS.posSpace8)
            .frame(minHeight: POS.posSizeEntry).contentShape(Rectangle())
        }
        .buttonStyle(ConnectorTileStyle())
        .accessibilityLabel(action + " " + name).accessibilityValue(caption)
    }

    private func section<Content: View>(_ title: String, category: HubCategory? = nil, total: Int? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            let heading = Text(title).font(.posSection.weight(.semibold)).padding(.leading, POS.posSpace8)
                .frame(height: POS.posSpace24)
            if let category, market.category == nil {
                Button { chooseCategory(category) } label: {
                    HStack(spacing: POS.posSpace8) {
                        heading
                        if let total { Text(total.formatted()).font(.posControl).foregroundStyle(Color.hint) }
                        Image(systemName: "chevron.right").font(.posMeta).foregroundStyle(Color.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(String(localized: "查看全部\(title)")).accessibilityAddTraits(.isHeader)
            } else {
                heading.accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: columns, spacing: POS.posSpace12, content: content)
        }
    }

    @ViewBuilder private func marketGroup(_ title: String, _ entries: [HubEntry]) -> some View {
        if !entries.isEmpty {
            section(title) { ForEach(entries) { marketTile($0) } }
        }
    }

    private var empty: some View {
        VStack(spacing: POS.posSpace16) {
            Image(systemName: "magnifyingglass").font(.posPage).foregroundStyle(Color.muted)
            Text(String(localized: "没有匹配的插件")).font(.posTitle)
            if market.category != nil && !query.isEmpty {
                Button(String(localized: "在全部中搜索")) { chooseCategory(nil) }.buttonStyle(POSChoice())
            } else {
                Button(String(localized: "查看全部")) { browse() }.buttonStyle(POSChoice())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func agentSessionsTile(_ list: HubListing) -> some View {
        let connected = sync.connected.count + list.agentPackages.filter(\.active).count
        let names = list.agents.map(\.name) + list.agentPackages.map(\.displayName)
        let caption = if !query.isEmpty && names.count <= 3 {
            names.joined(separator: HubLabels.separator)
        } else if connected > 0 {
            String(localized: "已连接 \(connected.formatted()) 个来源")
        } else {
            String(localized: "保存本机编程助手的对话")
        }
        return Button { open(.agents) } label: {
            HStack(spacing: POS.posSpace12) {
                HubDestination.agents.icon(size: POS.posSizeTile)
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(HubDestination.agents.name).font(.posTitle)
                    Text(caption).font(.posControl).foregroundStyle(Color.muted)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if list.agentPackages.contains(where: \.isUpdate) {
                    Text(String(localized: "可更新")).font(.posControl).foregroundStyle(Color.iris)
                }
                Image(systemName: "chevron.right").foregroundStyle(Color.hint)
                    .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
            }
            .padding(.horizontal, POS.posSpace8)
            .frame(minHeight: POS.posSizeEntry).contentShape(Rectangle())
        }.buttonStyle(ConnectorTileStyle())
    }

    /// The directory groups assistants, but each row still opens its own consent and management UI.
    private var agentSessionList: some View {
        let packages = hub.entries.filter { AgentSessionPackage.accepts($0) && ($0.installed || !$0.managementOnly) }
        let native = LocalAgent.allCases.map { HubCard.connector(.agent($0)) }
        let rows = (native + packages.map(HubCard.package)).sorted { agentPriority($0) < agentPriority($1) }
        return ScrollView {
            VStack(alignment: .leading, spacing: POS.posSpace16) {
                HStack(spacing: POS.posSpace12) {
                    HubDestination.agents.icon(size: POS.posSpace48)
                    VStack(alignment: .leading, spacing: POS.posSpace4) {
                        Text(HubDestination.agents.name).font(.posPage).accessibilityAddTraits(.isHeader)
                        Text(String(localized: "保存本机编程助手的对话")).font(.posReading).foregroundStyle(Color.hint)
                    }
                    Spacer()
                    if sync.scanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(String(localized: "重新查找")) { Task { await sync.discover() } }
                            .buttonStyle(POSChoice())
                    }
                }.frame(height: POS.posSpace48).padding(.horizontal, POS.posSpace8)
                VStack(spacing: POS.posSpace4) {
                    ForEach(rows) { row in
                        switch row {
                        case .connector(let item): tile(item)
                        case .package(let entry): editorTile(entry)
                        case .agentSessions, .service, .onePassword: EmptyView()
                        }
                    }
                }
            }
            .padding(.horizontal, POS.posSpace24)
            .padding(.top, POS.posSpace20).padding(.bottom, POS.posSpace32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .task {
            if sync.discoveries.count < LocalAgent.allCases.count { await sync.discover() }
        }
    }

    private func agentPriority(_ row: HubCard) -> Int {
        let found: Bool
        let linked: Bool
        let match: Bool
        switch row {
        case .connector(.agent(let agent)):
            found = sync.available(agent)
            linked = sync.connected.contains(agent)
            match = Connector.agent(agent).matches(query)
        case .package(let item):
            found = sync.available(packageID: item.package.id)
            linked = item.installed
            match = item.matchesMarket(query)
        default: return 4
        }
        let rank = found ? 0 : linked ? 1 : 2
        return match ? rank : rank + 3
    }

    private func tile(_ item: Connector) -> some View {
        let active = item.enabled(permissions)
        let summary = summary(item, active: active)
        let canConnect = if case .agent(let agent) = item {
            active && sync.available(agent) && !sync.connected.contains(agent) && !sync.configuring.contains(agent)
        } else if item == .health { health.lastContact == nil && health.lastReceived == nil }
        else if item == .folder { folders.folders.isEmpty && active }
        else if item == .appActivity { !appActivity.enabled }
        else if item == .applePlanner { !planner.enabled }
        else if item == .hi { !hi.connected && hi.source.worker != nil }
        else if item == .redoc { !redoc.connected && redoc.source.worker != nil }
        else { item == .wechat && !wechat.connected && !WeChatImport.available }
        return connectionTile(name: item.name, summary: summary, canConnect: canConnect) {
            item.icon(size: POS.posSizeTile)
        } action: {
            cloud.clearIssue()
            selected = item
        }
    }

    private func editorTile(_ entry: HubEntry) -> some View {
        let found = sync.available(packageID: entry.package.id)
        let canAdd = found && !entry.installed && entry.canInstall
        let status: String
        if entry.isUpdate { status = String(localized: "可更新至 \(entry.package.version)") }
        else if entry.active { status = entry.status.isEmpty ? String(localized: "正在同步") : entry.status }
        else if entry.installed { status = String(localized: "已安装") }
        else if sync.scanning { status = String(localized: "正在查找") }
        else if !found { status = String(localized: "未在本机发现") }
        else { status = entry.supportsAgentHook ? String(localized: "已找到本机配置") : String(localized: "已找到会话文件") }
        return connectionTile(name: entry.cardName, summary: (status, nil), canConnect: canAdd) {
            HubBadge(item: entry, size: POS.posSizeTile)
        } action: {
            if canAdd { market.review = .install(entry) }
            else { market.selectedID = entry.id }
        }.disabled(hub.busy)
    }

    private func connectionTile<Icon: View>(name: String, summary: (caption: String, dot: Color?), canConnect: Bool,
                                            @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: POS.posSpace12) {
                icon()
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(name).font(.posTitle).minimumScaleFactor(0.94)
                    HStack(spacing: 6) {
                        if let tint = summary.dot {
                            Circle().fill(tint).frame(width: 6, height: 6)
                        }
                        Text(summary.caption).font(.posControl).foregroundStyle(Color.muted)
                    }
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: canConnect ? "plus" : "ellipsis")
                    .font(.posTitle).foregroundStyle(Color.ink)
                    .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, POS.posSpace8)
            .frame(maxWidth: .infinity, minHeight: POS.posSizeEntry, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ConnectorTileStyle())
        .accessibilityLabel(name).accessibilityValue(summary.caption)
    }

    func summary(_ item: Connector, active: Bool) -> (caption: String, dot: Color?) {
        if !active {
            if case .agent(let agent) = item, sync.connected.contains(agent) {
                return (String(localized: "已连接 · 同步已暂停"), POS.posTextWarning)
            }
            return (String(localized: "已暂停"), POS.posTextWarning)
        }
        switch item {
        case .agent(let agent):
            if sync.configuring.contains(agent) { return (sync.plugins[agent]?.label ?? String(localized: "正在配置"), nil) }
            if sync.connected.contains(agent) {
                let progress = sync.progress[agent] ?? AgentProgress()
                if !progress.issue.isEmpty { return (String(localized: "同步异常"), POS.posTextWarning) }
                return (String(localized: "已开启正文同步"), POS.posTextSuccess)
            }
            guard let discovery = sync.discoveries[agent] else { return (String(localized: "正在查找"), nil) }
            if discovery.unreadable { return (String(localized: "无法读取"), POS.posTextWarning) }
            if m.previewAgents.contains(agent) { return (String(localized: "只读预览"), nil) }
            return (discovery.present ? String(localized: "在这台 Mac 上发现") : String(localized: "未在本机发现"), nil)
        case .wechat:
            if wechat.needsReconnect { return (String(localized: "需要重新连接"), POS.posTextWarning) }
            if !wechat.issue.isEmpty { return (String(localized: "需要检查"), POS.posTextWarning) }
            if !wechat.connected { return (WeChatImport.available ? String(localized: "已导入本机") : String(localized: "微信聊天记录"), nil) }
            return wechat.paused ? (String(localized: "已连接 · 未同步"), nil) : (String(localized: "已连接"), POS.posTextSuccess)
        case .hi, .redoc:
            let link = item == .hi ? hi : redoc
            if !link.issue.isEmpty { return (String(localized: "需要检查"), POS.posTextWarning) }
            if link.source.worker == nil { return (String(localized: "未安装组件 · 同步已暂停"), nil) }
            if link.needsReconnect { return (String(localized: "需要重新连接"), POS.posTextWarning) }
            if link.connected { return link.paused ? (String(localized: "已暂停"), POS.posTextWarning) : (String(localized: "已连接"), POS.posTextSuccess) }
            return (item == .hi ? String(localized: "自动同步聊天消息") : String(localized: "按空间同步文档"), nil)
        case .health:
            if health.batch != nil { return (String(localized: "正在同步"), POS.posTextSuccess) }
            if health.receiving { return (String(localized: "刚刚收到更新"), POS.posTextSuccess) }
            if let date = health.lastReceived {
                let time = date.formatted(date: .numeric, time: .shortened)
                return (String(localized: "上次接收 \(time)"), nil)
            }
            return (health.lastContact == nil ? String(localized: "从 iPhone 同步") : String(localized: "等待健康记录"), nil)
        case .folder: return (folders.status, folders.folders.isEmpty ? nil : (folders.issue.isEmpty ? POS.posTextSuccess : POS.posTextWarning))
        case .applePlanner:
            if planner.busy { return (String(localized: "正在同步"), nil) }
            if planner.enabled {
                let revoked = PlannerKind.allCases.contains { !(planner.selections[$0] ?? []).isEmpty && !planner.authorized($0) }
                return revoked ? (String(localized: "需要重新授权"), POS.posTextWarning) : (String(localized: "已开启同步"), POS.posTextSuccess)
            }
            return (String(localized: "同步选定的日历和清单"), nil)
        case .appActivity:
            if !appActivity.issue.isEmpty { return (String(localized: "采集异常"), POS.posTextWarning) }
            return appActivity.enabled ? (String(localized: "已开启时长统计"), POS.posTextSuccess) : (String(localized: "按天统计前台应用时长"), nil)
        case .browser: return (String(localized: "Chrome、Dia 扩展"), nil)
        }
    }
}

private struct ConnectorTileStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(RoundedRectangle(cornerRadius: POS.posRadiusCard)
                .fill(Color.ink.opacity(!enabled ? 0 : configuration.isPressed ? 0.07 : hovered ? 0.035 : 0)))
            .onHover { hovered = $0 }
    }
}
