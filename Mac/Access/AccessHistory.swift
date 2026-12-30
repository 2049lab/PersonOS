import Foundation
import SwiftUI

/// The journal keeps metadata, never a second copy of the excerpts.
/// Proofs stay on the Mac. A phone receives only the public receipt.
enum AccessHistory {
    private struct Proof: Codable {
        let id: String
        let digest: String
        let reference: AgentReference?
        let excerptLimit: Int?

        init(_ item: LinkedItem, reference: AgentReference? = nil, excerptLimit: Int? = nil) throws {
            self.excerptLimit = excerptLimit
            id = item.id
            self.reference = reference
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            digest = Library.hash(String(decoding: try encoder.encode(item), as: UTF8.self))
        }
    }

    private struct StoredReceipt: Codable {
        let event: LinkedAudit
        let proofs: [Proof]
        let handoffHost: UUID?
        var localOnly: Bool { proofs.contains { $0.reference?.source != nil } }

        enum Keys: String, CodingKey { case proofs, handoffHost }

        init(_ event: LinkedAudit, items: [LinkedItem], references: [String: AgentReference],
             excerptLimits: [String: Int], handoffHost: UUID?) throws {
            self.event = event
            self.handoffHost = event.canReview == true ? handoffHost : nil
            proofs = event.canReview == true ? try items.map {
                try Proof($0, reference: references[$0.id], excerptLimit: excerptLimits[$0.id])
            } : []
        }

        init(from decoder: Decoder) throws {
            event = try LinkedAudit(from: decoder)
            let container = try decoder.container(keyedBy: Keys.self)
            proofs = try container.decodeIfPresent([Proof].self, forKey: .proofs) ?? []
            handoffHost = try container.decodeIfPresent(UUID.self, forKey: .handoffHost)
        }

        func encode(to encoder: Encoder) throws {
            try event.encode(to: encoder)
            var container = encoder.container(keyedBy: Keys.self)
            if !proofs.isEmpty { try container.encode(proofs, forKey: .proofs) }
            try container.encodeIfPresent(handoffHost, forKey: .handoffHost)
        }
    }

    private static func open() throws -> SQL {
        let db = try Archive.openRegistry()
        try db.run("PRAGMA busy_timeout=250")
        return db
    }

    static func digest(_ item: LinkedItem) throws -> String { try Proof(item).digest }

    static func record(_ event: LinkedAudit, items: [LinkedItem], references: [String: AgentReference] = [:],
                       excerptLimits: [String: Int] = [:], handoffHost: UUID? = nil, recheck: () -> LinkedAudit? = { nil }) throws {
        let db = try open()
        let receipt = try StoredReceipt(event, items: items, references: references,
                                        excerptLimits: excerptLimits, handoffHost: handoffHost)
        let encoded = String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
        // A busy writer can outlast a request. Recheck after the insert, while
        // the receipt is still private to this transaction, before publishing it.
        try db.write {
            let rows = try db.run("INSERT INTO access_history VALUES(?,?,?) RETURNING id",
                                  [event.id, String(event.created), encoded])
            guard rows.first?["id"] == event.id else { throw LinkFailure() }
            if let stopped = recheck() {
                // Replace the entire receipt so no approval proof or handoff survives.
                let redacted = String(decoding: try JSONEncoder().encode(stopped), as: UTF8.self)
                let updated = try db.run("UPDATE access_history SET receipt=? WHERE id=? RETURNING id",
                                         [redacted, event.id])
                guard updated.first?["id"] == event.id else { throw LinkFailure() }
            }
        }
    }

    private static func load(receipt: String, position: Int, phone: Bool) throws -> StoredReceipt {
        let rows = try open().run("SELECT receipt FROM access_history WHERE id=?", [receipt])
        guard let row = rows.first else { throw LinkFailure(String(localized: "找不到这条授权记录。")) }
        let saved = try JSONDecoder().decode(StoredReceipt.self, from: Data(row["receipt"].utf8))
        guard !phone || !saved.localOnly, saved.event.canReview == true,
              ["已允许", "自动允许"].contains(saved.event.outcome),
              saved.proofs.indices.contains(position) else { throw LinkFailure(String(localized: "这条记录无法核对。")) }
        if saved.localOnly {
            guard saved.handoffHost == nil, saved.event.device == "Mac",
                  saved.event.outcome == "已允许", saved.event.grantID == nil else { throw LinkFailure() }
        }
        return saved
    }

    static func remoteHandoff(receipt: String, position: Int, phone: Bool = false) throws
        -> (host: UUID, query: AgentQuery, id: String, digest: String)? {
        let saved = try load(receipt: receipt, position: position, phone: phone)
        guard let host = saved.handoffHost else { return nil }
        let event = saved.event, proof = saved.proofs[position]
        let query = AgentQuery(client: event.client, purpose: event.purpose, query: event.query,
                               scope: event.scope, limit: event.candidates ?? 0)
        guard query.valid, AgentHandoff(event.query) != nil else { throw LinkFailure() }
        return (host, query, proof.id, proof.digest)
    }

    static func verify(receipt: String, position: Int, in store: isolated LocalStore,
                       phone: Bool = false) throws -> LinkedItem {
        let saved = try load(receipt: receipt, position: position, phone: phone)
        guard saved.handoffHost == nil, let scope = ContextScope(rawValue: saved.event.scope) else { throw LinkFailure() }
        let proof = saved.proofs[position]
        let item = try store.approvalOriginal(id: proof.id, reference: proof.reference, scope: scope,
                                              query: saved.event.query, client: saved.event.client)
            .limited(to: proof.excerptLimit, topic: saved.event.query)
        guard try Proof(item).digest == proof.digest else { throw LinkFailure(String(localized: "原件已变化或不可用，无法还原当时的摘录。")) }
        return item
    }

    static func recent(phone: Bool = false) throws -> [LinkedAudit] {
        let db = try open()
        return try db.run("SELECT receipt FROM access_history ORDER BY stamp DESC LIMIT 250").compactMap {
            let data = Data($0["receipt"].utf8)
            if phone {
                let receipt = try JSONDecoder().decode(StoredReceipt.self, from: data)
                return receipt.localOnly ? nil : receipt.event
            }
            return try JSONDecoder().decode(LinkedAudit.self, from: data)
        }
    }
}

extension LocalStore {
    /// Resolve one approved original using the same current visibility,
    /// version and quoted turns as a receipt review. Never rerank the library.
    func approvalOriginal(id: String, reference: AgentReference?, scope: ContextScope,
                          query: String, client: String, sharedOnly: Bool = false) throws -> LinkedItem {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items: [LinkedItem]
        if let reference, let source = reference.source {
            guard !sharedOnly, scope == .all, AgentQuery.hybridTopic(term, in: scope) != nil,
                  source.isLocator(for: reference.item) else { throw LinkFailure() }
            guard let current = try? sourceItem(source, term: term, item: reference.item) else {
                try Task.checkCancellation()
                throw LinkFailure(String(localized: "原件已变化或不可用，无法还原当时的摘录。"))
            }
            items = [current]
        } else if let reference {
            guard AgentQuery.permitsTopic(term, in: scope),
                  let row = try agentOriginals(scope: scope, items: [reference.item], source: reference.sourceFilter)[reference.item],
                  row["id"] == id else { throw LinkFailure() }
            let turns = try reference.evidence == nil ? [] : archive().dialogue(id)
            items = [try reference.excerpt(row, topic: term, turns: turns)]
        } else if scope == .session, let request = AgentHandoff(term) {
            items = try agentHandoffs(request, client: client, limit: 1, originalID: id)
        } else {
            items = try originalCandidates(scope: scope, term: term, limit: 1, offset: 0, originalID: id,
                                           phone: false, sharedOnly: sharedOnly, context: AgentCandidates()).items
        }
        guard let item = items.first, item.id == id else {
            throw LinkFailure(String(localized: "原件已变化或不可用，无法还原当时的摘录。"))
        }
        return item
    }

    func validateApproval(_ selected: [LinkedItem], references: [String: AgentReference],
                          scope: ContextScope, query: String, client: String, sharedOnly: Bool = false,
                          excerptLimits: [String: Int] = [:]) throws {
        let library = try archive()
        let revision = library.revision
        for item in selected {
            try Task.checkCancellation()
            let current = try approvalOriginal(id: item.id, reference: references[item.id], scope: scope,
                                              query: query, client: client, sharedOnly: sharedOnly)
                .limited(to: excerptLimits[item.id], topic: query)
            guard current == item else { throw LinkFailure(String(localized: "资料已变化，请重新申请。")) }
        }
        try library.refresh()
        guard library.revision == revision else { throw LinkFailure(String(localized: "资料已变化，请重新申请。")) }
    }

    func auditHistory(phone: Bool = false) throws -> [LinkedAudit] { try AccessHistory.recent(phone: phone) }
    func reviewExcerpt(receipt: String, position: Int, phone: Bool = false) throws -> LinkedItem {
        try AccessHistory.verify(receipt: receipt, position: position, in: self, phone: phone)
    }
}

private struct AuditSearch: View {
    let prompt: String
    let all: String
    let choices: [String]
    let findFocus: Int
    @Binding var query: String
    @Binding var filter: String
    var display: (String) -> String = { $0 }
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: POS.posSpace12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(scheme.auditMuted).accessibilityHidden(true)
                TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
                if !query.isEmpty {
                    if scheme == .dark {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                        }.buttonStyle(.plain).accessibilityLabel(String(localized: "清空搜索"))
                    } else {
                        POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清空搜索")) { query = "" }
                    }
                }
            }
            .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeTile)
            .background(scheme.auditSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
            .onChange(of: findFocus) { _, _ in focused = true }
            if scheme == .dark {
                Picker(String(localized: "筛选"), selection: $filter) {
                    Text(all).tag("")
                    ForEach(choices, id: \.self) { Text(display($0)).tag($0) }
                }.pickerStyle(.menu).labelsHidden().fixedSize().disabled(choices.isEmpty)
            } else {
                let labels = [all] + choices.map(display)
                POSValueMenu(label: String(localized: "筛选"), choices: labels, current: filter.isEmpty ? all : display(filter)) { index in
                    filter = index == 0 ? "" : choices[index - 1]
                }.disabled(choices.isEmpty)
            }
        }
        .onChange(of: choices) { _, values in
            if !values.contains(filter) { filter = "" }
        }
    }
}

private extension ColorScheme {
    var auditPrimary: Color { self == .dark ? .primary : .ink }
    var auditSubtle: Color { self == .dark ? Color.primary.opacity(0.07) : POS.posSurfaceSubtle }
    var auditSecondary: Color { self == .dark ? .secondary : .hint }
    var auditMuted: Color { self == .dark ? .secondary : .muted }
    var auditAccent: Color { self == .dark ? .accentColor : .iris }
    var auditPaper: Color { self == .dark ? Color(nsColor: .windowBackgroundColor) : POS.posSurfacePaper }
}

private struct AuditEmptyState: View {
    let title: String
    let icon: String
    @Binding var search: String
    @Binding var filter: String

    var body: some View {
        let filtered = !filter.isEmpty || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ContentUnavailableView {
            Label(filtered ? String(localized: "没有匹配的记录") : title, systemImage: filtered ? "magnifyingglass" : icon)
        } actions: {
            if filtered {
                Button(String(localized: "清除搜索和筛选")) {
                    search = ""
                    filter = ""
                }.buttonStyle(POSChoice())
            }
        }.padding(.vertical, POS.posSpace48)
    }
}

struct AccessLogView: View {
    @ObservedObject var access: LocalAccess
    let revision: Int
    let findFocus: Int
    let open: (String) -> Void
    @State private var rows: [Entry]?
    @State private var search = ""
    @State private var filter = ""
    @State private var failed = false

    private struct Entry: Identifiable {
        let id: String
        let channel: String
        let action: String
        let date: Date?
        let original: String?

        init(_ row: DBRow) {
            id = row["id"]
            let key = row["channel"]
            let rawAction = row["action"]
            action = Self.actionLabel(rawAction, channel: key)
            switch key {
            case "browser": channel = String(localized: "浏览器插件")
            case "media": channel = String(localized: "本地照片与视频")
            case "files": channel = String(localized: "文件与录音")
            case "manual": channel = String(localized: "手记")
            case "agents": channel = String(localized: "本地 AI 会话")
            case "chat":
                if rawAction.hasPrefix("生成洞察") { channel = String(localized: "洞察") }
                else if rawAction.hasPrefix("文件夹整理") { channel = String(localized: "文件夹整理") }
                else { channel = String(localized: "外部资料分析") }
            case "access": channel = String(localized: "跨应用访问")
            default: channel = LocalAgent.allCases.first { $0.key == key }?.name ?? key
            }
            date = Double(row["stamp"]).map(Date.init(timeIntervalSince1970:))
            original = row["item"].isEmpty || rawAction == "移除" ? nil : row["item"]
        }

        // Rows on disk use fixed action names. Match only complete event templates
        // emitted by PersonOS so model names, identifiers and unknown actions stay intact.
        private static func actionLabel(_ raw: String, channel: String) -> String {
            switch raw {
            case "开启": return String(localized: "开启")
            case "暂停": return String(localized: "暂停")
            case "保存": return String(localized: "保存")
            case "更新": return String(localized: "更新")
            case "移除": return String(localized: "移除")
            case "拒绝访问": return String(localized: "拒绝访问")
            case "读取剪藏列表": return String(localized: "读取剪藏列表")
            case "读取剪藏": return String(localized: "读取剪藏")
            case "iPhone · 核对授权摘录": return String(localized: "iPhone · 核对授权摘录")
            default: break
            }
            if channel == "chat" {
                if let event = raw.wholeMatch(of: #/生成洞察 · (.+) · ([0-9]+) 条摘录/#) {
                    let model = String(event.1), count = String(event.2)
                    return String(localized: "生成洞察 · \(model) · \(count) 条摘录")
                }
                if let event = raw.wholeMatch(of: #/文件夹整理 · (.+) · 已选 ([0-9]+) 份资料，按需摘录/#) {
                    let model = String(event.1), count = String(event.2)
                    return String(localized: "文件夹整理 · \(model) · 已选 \(count) 份资料，按需摘录")
                }
            }
            guard channel == "access" else { return raw }
            if let event = raw.wholeMatch(of: #/iPhone · 知识 · ([0-9]+) 张/#) {
                let count = String(event.1)
                return String(localized: "iPhone · 知识 · \(count) 张")
            }
            if let event = raw.wholeMatch(of: #/(iPhone|Mac [0-9A-Fa-f]{8}) · (.+) · ([0-9]+) 条/#) {
                let device = String(event.1), scope = scopeLabel(String(event.2)), count = String(event.3)
                return String(localized: "\(device) · \(scope) · \(count) 条")
            }
            if let event = raw.wholeMatch(of: #/Mac ([0-9A-Fa-f]{8}) · 资料库 · 读取原件/#) {
                let device = String(event.1)
                return String(localized: "Mac \(device) · 资料库 · 读取原件")
            }
            if let event = raw.wholeMatch(of: #/Mac ([0-9A-Fa-f]{8}) · 资料库 · (正文|附件) · ([0-9]+ \+ [0-9]+)/#) {
                let device = String(event.1), range = String(event.3)
                let part = event.2 == "正文" ? String(localized: "正文") : String(localized: "附件")
                return String(localized: "Mac \(device) · 资料库 · \(part) · \(range)")
            }
            let fields = raw.components(separatedBy: " · ")
            guard let id = fields.last, UUID(uuidString: id) != nil else { return raw }
            switch (fields[0], fields.count) {
            case ("Mac 同步", 2): return String(localized: "Mac 同步 · \(id)")
            case ("Mac 同步", 3):
                let source = DesktopLabels.source(fields[1])
                return String(localized: "Mac 同步 · \(source) · \(id)")
            case ("Mac 同步剪藏", 2): return String(localized: "Mac 同步剪藏 · \(id)")
            case ("Mac 撤回剪藏", 2): return String(localized: "Mac 撤回剪藏 · \(id)")
            default: return raw
            }
        }

        private static func scopeLabel(_ scope: String) -> String {
            if let value = ContextScope.allCases.first(where: { $0.title == scope }) { return value.settingsTitle }
            if let value = Perspective.allCases.first(where: { $0.storageName == scope }) { return value.name }
            switch scope {
            case "资料库 · 检索": return String(localized: "资料库 · 检索")
            case "图库": return String(localized: "图库")
            case "知识": return String(localized: "知识")
            case "主线": return String(localized: "主线")
            case "跨来源主线": return String(localized: "跨来源主线")
            case "全部原件": return String(localized: "全部原件")
            case "视频": return String(localized: "视频")
            default: return scope
            }
        }
    }

    var body: some View {
        let entries = rows ?? []
        let channels = Set(entries.map(\.channel)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = entries.filter {
            (filter.isEmpty || $0.channel == filter) &&
            (term.isEmpty || $0.channel.localizedCaseInsensitiveContains(term) || $0.action.localizedCaseInsensitiveContains(term))
        }
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            AuditSearch(prompt: String(localized: "搜索来源或操作"), all: String(localized: "全部来源"), choices: channels,
                        findFocus: findFocus, query: $search, filter: $filter)
            if failed {
                ContentUnavailableView(String(localized: "无法读取访问记录"), systemImage: "exclamationmark.triangle")
            } else if rows == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if matches.isEmpty {
                AuditEmptyState(title: String(localized: "暂无访问记录"), icon: "clock", search: $search, filter: $filter)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { entry in
                        row(entry)
                        Rule()
                    }
                }.padding(.trailing, POS.posSpace36)
                Text(String(localized: "显示最近 150 条本机记录中的 \(matches.count.formatted()) 条。"))
                    .font(.posMeta).foregroundStyle(Color.muted)
            }
        }
        .task(id: [revision, access.revision]) {
            do {
                let latest = try await LocalStore.shared.accessLog()
                guard !Task.isCancelled else { return }
                rows = latest.map(Entry.init)
                failed = false
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        HStack(spacing: POS.posSpace16) {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                Text(verbatim: entry.channel).font(.posTitle)
                Text(verbatim: entry.action).font(.posControl).foregroundStyle(Color.hint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: POS.posSpace8)
            if let original = entry.original {
                Button(String(localized: "查看原件")) { open(original) }.buttonStyle(POSChoice()).fixedSize()
            }
            Text(entry.date?.formatted(date: .abbreviated, time: .standard) ?? String(localized: "时间未知"))
                .font(.posTime).foregroundStyle(Color.muted).fixedSize()
        }
        .padding(.vertical, POS.posSpace12)
    }
}

struct AccessHistoryView: View {
    @ObservedObject var access: LocalAccess
    @ObservedObject var cloud: PersonCloud
    let findFocus: Int
    @State private var events = [LinkedAudit]()
    @State private var loaded = false
    @State private var search = ""
    @State private var filter = ""
    @State private var selected: String?
    @State private var review: ReviewRequestSheet.Target?
    @State private var issue = ""
    @Environment(\.colorScheme) private var scheme

    private func outcomeLabel(_ value: String) -> String {
        switch value {
        case ReviewInboxQuery.pending: String(localized: "待审批")
        default:
            value == "云端领取" ? String(localized: "云端领取") : LinkedAudit.outcomeLabel(value)
        }
    }

    private var outcomes: [String] {
        let standard = ["已允许", "自动允许", "已拒绝", "已撤销", "云端领取"]
        var available = Set(events.map(\.outcome))
        if !cloud.deliveries.isEmpty { available.insert("云端领取") }
        return [ReviewInboxQuery.pending] + standard.filter(available.contains) + available.subtracting(standard).sorted()
    }

    // The notification style already presents the current preview in a floating
    // panel. Keep its in-progress selection instead of opening a second form.
    private var panelRequestID: String? {
        access.reminderStyle == .notification ? access.first?.id : nil
    }

    private func openReview(_ id: String) {
        guard access.pendingReviews.contains(where: { $0.id == id }) else { return }
        if id == panelRequestID {
            access.wake()
        } else {
            review = .init(id: id)
        }
    }

    private func receipts(matching query: ReviewInboxQuery) -> [LinkedAudit] {
        guard !query.pendingOnly else { return [] }
        let term = query.term
        let hosted = cloud.deliveries.map { item in
            let stamp = (try? Date(item.createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
                ?? (try? Date(item.createdAt, strategy: .iso8601))
            return LinkedAudit(id: "cloud-" + item.id, client: item.caller, purpose: item.detail, query: "",
                scope: "云空间", device: "自建资料库", outcome: "已领取",
                created: stamp?.timeIntervalSince1970 ?? 0, titles: item.recordIds.map { cloud.record($0)?.title ?? $0 })
        }
        let outcome = filter == "云端领取" ? "已领取" : filter
        return (events + hosted).filter { entry in
            guard outcome.isEmpty || entry.outcome == outcome else { return false }
            return entry.matches(term: term, outcome: "") || entry.id.localizedStandardContains(term) ||
                entry.signedApplication?.localizedStandardContains(term) == true ||
                entry.resultLabel.localizedStandardContains(term) || entry.deviceLabel.localizedStandardContains(term) ||
                entry.scopeLabel.localizedStandardContains(term)
        }.sorted { $0.created > $1.created }
    }

    var body: some View {
        let query = ReviewInboxQuery(search: search, filter: filter)
        let list = receipts(matching: query)
        let pending = access.pendingReviews.filter {
            query.matches(id: $0.id, client: $0.client, purpose: $0.purpose, preview: $0.preview)
        }
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            AuditSearch(prompt: String(localized: "搜索审批记录"), all: String(localized: "全部结果"), choices: outcomes,
                        findFocus: findFocus, query: $search, filter: $filter, display: outcomeLabel)
                .help(String(localized: "搜索申请方、用途、标题或授权编号"))
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    if query.pendingOnly && pending.isEmpty && query.term.isEmpty {
                        ContentUnavailableView(String(localized: "暂无待审批申请"), systemImage: "checkmark.shield")
                            .padding(.vertical, POS.posSpace48)
                    } else if !query.pendingOnly && !loaded {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if list.isEmpty && pending.isEmpty && (issue.isEmpty || query.pendingOnly) {
                        AuditEmptyState(title: String(localized: "暂无授权记录"), icon: "checkmark.shield",
                                        search: $search, filter: $filter)
                    }
                    if !query.pendingOnly {
                        if !issue.isEmpty { Text(issue).foregroundStyle(scheme == .dark ? Color.orange : POS.posTextWarning) }
                        ForEach(list) { entry in receipt(entry) }
                        if !list.isEmpty && (events.count >= 250 || !cloud.deliveries.isEmpty) {
                            Text(cloud.deliveries.isEmpty ? String(localized: "仅显示最近 250 条审批记录。")
                                 : String(localized: "最近 250 条本机决定和 30 条云端领取记录。"))
                                .font(.posMeta).foregroundStyle(scheme.auditMuted).padding(.top, POS.posSpace12)
                                .help(String(localized: "最近 250 条本机决定和 30 条云端领取记录。展开记录可核对应用签名或专用凭据。未验证的名称由申请方提供。"))
                        }
                    }
                } header: {
                    if !pending.isEmpty {
                        VStack(alignment: .leading, spacing: POS.posSpace8) {
                            HStack(spacing: POS.posSpace8) {
                                Text(String(localized: "待审批")).font(.posTitle)
                                Text(pending.count.formatted()).font(.posTime).foregroundStyle(.secondary)
                            }
                            VStack(spacing: 0) {
                                ForEach(pending) { request in
                                    ReviewInboxRow(client: request.client, purpose: request.purpose,
                                                   expires: request.expires, preview: request.preview) {
                                        openReview(request.id)
                                    }
                                }
                            }
                            .background(scheme.auditSubtle,
                                        in: RoundedRectangle(cornerRadius: POS.posRadiusCard, style: .continuous))
                        }
                        .padding(.vertical, POS.posSpace8)
                        .background(scheme.auditPaper)
                    }
                }
            }
        }
        .sheet(item: $review) { target in
            ReviewRequestSheet(access: access, target: target).id(target.id)
        }
        .onChange(of: panelRequestID) { _, id in
            if let id, id == review?.id { review = nil }
        }
        .task(id: access.revision) {
            do {
                let latest = try await LocalStore.shared.auditHistory()
                guard !Task.isCancelled else { return }
                events = latest
                issue = ""
            } catch {
                guard !Task.isCancelled else { return }
                events = []
                issue = String(localized: "无法读取本机授权记录。")
            }
            loaded = true
        }
    }

    @ViewBuilder private func receipt(_ entry: LinkedAudit) -> some View {
        Button {
            selected = selected == entry.id ? nil : entry.id
        } label: {
            HStack(spacing: POS.posSpace12) {
                POIcon(icon: icon(entry), fill: scheme.auditSubtle, size: POS.posSizeTile)
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(verbatim: entry.identity ?? entry.signedApplication ?? entry.client)
                        .font(.posTitle).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: entry.purpose.isEmpty ? entry.scopeLabel : entry.purpose)
                        .font(.posControl).foregroundStyle(scheme.auditSecondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: POS.posSpace4) {
                    if scheme == .dark {
                        Text(entry.resultLabel).foregroundStyle(.secondary)
                    } else {
                        Text(entry.resultLabel)
                            .foregroundStyle(["已允许", "自动允许"].contains(entry.outcome) ? POS.posTextSuccess : Color.hint)
                    }
                    let date = Date(timeIntervalSince1970: entry.created)
                    ViewThatFits(in: .horizontal) {
                        Text(date.formatted(date: .abbreviated, time: .standard))
                        Text(date.formatted(date: .numeric, time: .shortened))
                    }.font(.posTime).foregroundStyle(scheme.auditMuted)
                }.font(.posControl).monospacedDigit().lineLimit(1).layoutPriority(1)
                Image(systemName: entry.id == selected ? "chevron.up" : "chevron.down")
                    .font(.posMeta).foregroundStyle(scheme.auditMuted)
            }.padding(.vertical, POS.posSpace12).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if entry.id == selected {
            AuditReceiptDetail(entry: entry, access: access)
            if let grantID = entry.grantID { grantActions(grantID) }
        }
        if scheme == .dark { Divider() } else { Rule() }
    }

    private func grantActions(_ id: String) -> some View {
        let count = events.filter { $0.grantID == id && $0.outcome == "自动允许" }.count
        return HStack(spacing: POS.posSpace12) {
            Button(search == id ? String(localized: "查看全部记录") : String(localized: "查看同一授权")) {
                search = search == id ? "" : id
                filter = ""
            }.buttonStyle(POSChoice())
            Text(String(localized: "近期自动允许 \(count.formatted()) 次")).font(.posControl).foregroundStyle(scheme.auditSecondary)
            Spacer()
            if access.grants.contains(where: { $0.id == id }) {
                Button(String(localized: "结束授权")) {
                    do { try access.revokeGrant(id: id) }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(POSChoice())
            } else {
                Text(String(localized: "授权已结束")).foregroundStyle(scheme.auditMuted)
            }
        }.padding(.bottom, POS.posSpace12)
    }

    private func icon(_ entry: LinkedAudit) -> String {
        if entry.device == "自建资料库" { return "icloud" }
        return entry.device == "iPhone" ? "iphone" : entry.device == "系统" ? "clock" : "macbook"
    }
}

private extension LinkedAudit {
    var deviceLabel: String {
        switch device {
        case "系统": String(localized: "系统")
        case "自建资料库": String(localized: "自建资料库")
        default: device
        }
    }

    var scopeLabel: String {
        if scope == "云空间" { return String(localized: "云空间") }
        return ContextScope(rawValue: scope)?.settingsTitle ?? scope
    }
}

struct AuditReceiptDetail: View {
    let entry: LinkedAudit
    var access: LocalAccess?
    @State private var reviewing: Int?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            if let app = entry.signedApplication {
                Label(String(localized: "应用签名已验证 · \(app)"), systemImage: "checkmark.shield").foregroundStyle(scheme.auditPrimary)
            }
            if let identity = entry.identity {
                Label(identity, systemImage: "checkmark.shield").foregroundStyle(scheme.auditPrimary)
                Text(verbatim: String(localized: "凭据已验证 · 自报名称 \(entry.client)")).foregroundStyle(scheme.auditSecondary)
            } else if entry.candidates != nil && entry.signedApplication == nil {
                Text(verbatim: String(localized: "未验证 · 自报名称 \(entry.client)")).foregroundStyle(scheme.auditSecondary)
            }
            if let grant = entry.grantID {
                let identifier = String(grant.prefix(8))
                if let expires = entry.expires {
                    let deadline = Date(timeIntervalSince1970: expires).formatted(date: .omitted, time: .standard)
                    Text(verbatim: String(localized: "限时授权 \(identifier) · 原定截至 \(deadline)")).foregroundStyle(scheme.auditSecondary)
                } else {
                    Text(verbatim: String(localized: "限时授权 \(identifier)")).foregroundStyle(scheme.auditSecondary)
                }
            }
            if !entry.purpose.isEmpty { Text(verbatim: entry.purpose) }
            Text(verbatim: [entry.deviceLabel, entry.scopeLabel, entry.query]
                .filter { !$0.isEmpty }.joined(separator: "  ·  ")).foregroundStyle(scheme.auditSecondary)
            if !entry.titles.isEmpty {
                if scheme == .dark { Divider() } else { Rule() }
                if let count = entry.characters {
                    Text(String(localized: "获准资料 · 正文 \(count.formatted()) 字")).font(.posMeta).foregroundStyle(scheme.auditSecondary)
                }
                ForEach(entry.titles.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline) {
                        Label(entry.titles[i], systemImage: "doc.text").textSelection(.enabled)
                        Spacer()
                        if entry.canReview == true {
                            Button(reviewing == i ? String(localized: "收起") : String(localized: "核对摘录")) {
                                reviewing = reviewing == i ? nil : i
                            }.buttonStyle(.plain).foregroundStyle(scheme.auditAccent).fixedSize()
                        }
                    }
                    if reviewing == i {
                        VerifiedExcerpt {
                            if let access { return try await access.reviewExcerpt(receipt: entry.id, position: i) }
                            return try await LocalStore.shared.reviewExcerpt(receipt: entry.id, position: i)
                        }
                            .padding(POS.posSpace12).background(scheme.auditPaper, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
                    }
                }
                if ["已允许", "自动允许"].contains(entry.outcome) {
                    Text(String(localized: "允许表示已授权，无法确认申请方是否收到。")).font(.posMeta).foregroundStyle(scheme.auditMuted)
                }
            }
            Text(verbatim: entry.id).font(.caption.monospaced()).foregroundStyle(scheme.auditMuted).textSelection(.enabled)
        }.font(.posBody).padding(POS.posSpace16).frame(maxWidth: .infinity, alignment: .leading)
            .background(scheme.auditSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusCard)).padding(.bottom, POS.posSpace12)
    }
}
