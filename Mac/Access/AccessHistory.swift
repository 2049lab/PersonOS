import Foundation
import SwiftUI

/// The journal keeps metadata, never a second copy of the excerpts.
/// Proofs stay on the Mac. A phone receives only the public receipt.
enum AccessHistory {
    private struct Proof: Codable {
        let id: String
        let digest: String
        let reference: AgentReference?

        init(_ item: LinkedItem, reference: AgentReference? = nil) throws {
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
        var localOnly: Bool { proofs.contains { $0.reference?.localOnly == true } }

        enum Keys: String, CodingKey { case proofs }

        init(_ event: LinkedAudit, items: [LinkedItem], references: [String: AgentReference]) throws {
            self.event = event
            proofs = event.canReview == true ? try items.map { try Proof($0, reference: references[$0.id]) } : []
        }

        init(from decoder: Decoder) throws {
            event = try LinkedAudit(from: decoder)
            let container = try decoder.container(keyedBy: Keys.self)
            proofs = try container.decodeIfPresent([Proof].self, forKey: .proofs) ?? []
        }

        func encode(to encoder: Encoder) throws {
            try event.encode(to: encoder)
            var container = encoder.container(keyedBy: Keys.self)
            if !proofs.isEmpty { try container.encode(proofs, forKey: .proofs) }
        }
    }

    private static func open() throws -> SQL {
        let db = try SQL(Library.database)
        try db.run("PRAGMA busy_timeout=250")
        try db.run("""
            CREATE TABLE IF NOT EXISTS access_history(
                id TEXT PRIMARY KEY, stamp REAL NOT NULL, receipt TEXT NOT NULL)
            """)
        try db.run("CREATE INDEX IF NOT EXISTS access_by_time ON access_history(stamp DESC)")
        return db
    }

    static func digest(_ item: LinkedItem) throws -> String { try Proof(item).digest }

    static func record(_ event: LinkedAudit, items: [LinkedItem], references: [String: AgentReference] = [:]) throws {
        let db = try open()
        let receipt = try StoredReceipt(event, items: items, references: references)
        let encoded = String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
        try db.run("INSERT INTO access_history VALUES(?,?,?)", [event.id, String(event.created), encoded])
    }

    static func verify(receipt: String, position: Int, in store: isolated LocalStore,
                       phone: Bool = false) async throws -> LinkedItem {
        let rows = try open().run("SELECT receipt FROM access_history WHERE id=?", [receipt])
        guard let row = rows.first else { throw LinkFailure("找不到这条授权记录。") }
        let saved = try JSONDecoder().decode(StoredReceipt.self, from: Data(row["receipt"].utf8))
        guard !phone || !saved.localOnly, saved.event.canReview == true,
              ["已允许", "自动允许"].contains(saved.event.outcome),
              let scope = ContextScope(rawValue: saved.event.scope),
              saved.proofs.indices.contains(position) else { throw LinkFailure("这条记录无法核对。") }
        let proof = saved.proofs[position]
        let term = saved.event.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items: [LinkedItem]
        if let reference = proof.reference, reference.reading != nil {
            guard !phone, saved.event.device == "Mac", saved.event.outcome == "已允许", saved.event.grantID == nil,
                  let topic = AgentReading.topic(term, scope: scope, manualMac: true, literalOnly: false)
            else { throw LinkFailure() }
            let current = try await store.agentReadings(scope: scope, topic: topic, limit: 1, onlyID: proof.id) {
                !Task.isCancelled
            }
            guard current.references[proof.id] == reference else {
                throw LinkFailure("候选或依据已变化，无法核对原摘录。")
            }
            items = current.items
        } else if let reference = proof.reference, let source = reference.source {
            guard scope == .all, saved.event.device == "Mac", saved.event.outcome == "已允许",
                  saved.event.grantID == nil, AgentQuery.hybridTopic(term, in: scope) != nil,
                  source.isLocator(for: reference.item) else { throw LinkFailure() }
            items = [try store.sourceItem(source, term: term, item: reference.item)]
        } else if let reference = proof.reference {
            guard AgentQuery.permitsTopic(term, in: scope),
                  let row = try store.agentOriginals(scope: scope, items: [reference.item])[reference.item],
                  row["id"] == proof.id else { throw LinkFailure() }
            let turns = try reference.evidence == nil ? [] : store.archive().dialogue(proof.id)
            items = [try reference.excerpt(row, topic: term, turns: turns)]
        } else if saved.localOnly, [.memory, .matter, .goal].contains(scope) {
            // A mixed receipt may include a manually maintained memory or a published thread.
            items = try await store.linkedItems(scope: scope, query: term, limit: 20).filter { $0.id == proof.id }
        } else {
            items = try store.linkedOriginals(scope: scope, term: term, limit: 1, originalID: proof.id)
        }
        guard let item = items.first, item.id == proof.id, try Proof(item).digest == proof.digest else {
            throw LinkFailure("原件已变化或不可用，无法还原当时的摘录。")
        }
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
    func auditHistory(phone: Bool = false) throws -> [LinkedAudit] { try AccessHistory.recent(phone: phone) }
    func reviewExcerpt(receipt: String, position: Int, phone: Bool = false) async throws -> LinkedItem {
        try await AccessHistory.verify(receipt: receipt, position: position, in: self, phone: phone)
    }
}

private struct AuditSearch: View {
    let prompt: String
    let all: String
    let choices: [String]
    let findFocus: Int
    @Binding var query: String
    @Binding var filter: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: POS.posSpace12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.muted).accessibilityHidden(true)
                TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: "清空搜索") { query = "" }
                }
            }
            .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeTile)
            .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
            .onChange(of: findFocus) { _, _ in focused = true }
            let values = [all] + choices
            POSValueMenu(label: "筛选", choices: values, current: filter.isEmpty ? all : filter) { index in
                filter = index == 0 ? "" : values[index]
            }.disabled(choices.isEmpty)
        }
        .onChange(of: choices) { _, values in
            if !values.contains(filter) { filter = "" }
        }
    }
}

private struct AuditEmptyState: View {
    let title: String
    let icon: String
    @Binding var search: String
    @Binding var filter: String

    var body: some View {
        let filtered = !filter.isEmpty || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ContentUnavailableView {
            Label(filtered ? "没有匹配的记录" : title, systemImage: filtered ? "magnifyingglass" : icon)
        } actions: {
            if filtered {
                Button("清除搜索和筛选") {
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
            action = row["action"]
            switch key {
            case "browser": channel = "浏览器插件"
            case "media": channel = "本地照片与视频"
            case "files": channel = "文件与录音"
            case "manual": channel = "手记"
            case "agents": channel = "本地 AI 会话"
            case "chat":
                if action.hasPrefix("生成洞察") { channel = "洞察" }
                else if action.hasPrefix("文件夹整理") { channel = "文件夹整理" }
                else { channel = "外部资料分析" }
            case "access": channel = "跨应用访问"
            default: channel = LocalAgent.allCases.first { $0.key == key }?.name ?? key
            }
            date = Double(row["stamp"]).map(Date.init(timeIntervalSince1970:))
            original = row["item"].isEmpty || action == "移除" ? nil : row["item"]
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
            AuditSearch(prompt: "搜索来源或操作", all: "全部来源", choices: channels,
                        findFocus: findFocus, query: $search, filter: $filter)
            if failed {
                ContentUnavailableView("无法读取访问记录", systemImage: "exclamationmark.triangle")
            } else if rows == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if matches.isEmpty {
                AuditEmptyState(title: "暂无访问记录", icon: "clock", search: $search, filter: $filter)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { entry in
                        row(entry)
                        Rule()
                    }
                }.padding(.trailing, POS.posSpace36)
                Text("显示最近 150 条本机记录中的 \(matches.count) 条。")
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
                Button("查看原件") { open(original) }.buttonStyle(POSChoice()).fixedSize()
            }
            Text(entry.date?.formatted(date: .abbreviated, time: .standard) ?? "时间未知")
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
    @State private var issue = ""

    private var outcomes: [String] {
        let standard = ["已允许", "自动允许", "已拒绝", "已撤销", "云端领取"]
        var available = Set(events.map(\.outcome))
        if !cloud.deliveries.isEmpty { available.insert("云端领取") }
        return standard.filter(available.contains) + available.subtracting(standard).sorted()
    }

    private var filtered: [LinkedAudit] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosted = cloud.deliveries.map { item in
            let stamp = (try? Date(item.createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
                ?? (try? Date(item.createdAt, strategy: .iso8601))
            return LinkedAudit(id: "cloud-" + item.id, client: item.caller, purpose: item.detail, query: "",
                scope: "云空间", device: "PersonOS 云", outcome: "已领取",
                created: stamp?.timeIntervalSince1970 ?? 0, titles: item.recordIds.map { cloud.record($0)?.title ?? $0 })
        }
        let outcome = filter == "云端领取" ? "已领取" : filter
        return (events + hosted).filter { entry in
            guard outcome.isEmpty || entry.outcome == outcome else { return false }
            return entry.matches(term: term, outcome: "") || entry.id.localizedStandardContains(term)
        }.sorted { $0.created > $1.created }
    }

    var body: some View {
        let list = filtered
        VStack(alignment: .leading, spacing: 16) {
            AuditSearch(prompt: "搜索申请方、用途、标题或授权编号", all: "全部结果", choices: outcomes,
                        findFocus: findFocus, query: $search, filter: $filter)
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else if list.isEmpty && issue.isEmpty {
                AuditEmptyState(title: "暂无授权记录", icon: "checkmark.shield", search: $search, filter: $filter)
            }
            LazyVStack(spacing: 0) {
                ForEach(list) { entry in
                    Button {
                        selected = selected == entry.id ? nil : entry.id
                    } label: {
                        HStack(spacing: 14) {
                            POIcon(icon: icon(entry), size: 36)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: entry.identity ?? entry.client).font(.posTitle).lineLimit(1)
                                Text(verbatim: entry.purpose).font(.posControl).foregroundStyle(Color.hint).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 5) {
                                Text(entry.resultLabel).font(.posControl)
                                    .foregroundStyle(["已允许", "自动允许"].contains(entry.outcome) ? POS.posTextSuccess : Color.hint)
                                Text(Date(timeIntervalSince1970: entry.created).formatted(date: .abbreviated, time: .standard))
                                    .font(.posMeta).foregroundStyle(Color.muted)
                            }
                            Image(systemName: entry.id == selected ? "chevron.up" : "chevron.down")
                                .font(.posMeta).foregroundStyle(Color.muted)
                        }.padding(.vertical, 14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if entry.id == selected {
                        AuditReceiptDetail(entry: entry)
                        if let grantID = entry.grantID {
                            grantActions(grantID)
                        }
                    }
                    Rule()
                }
            }.padding(.trailing, POS.posSpace36)
            if !list.isEmpty {
                Text("最近 250 条本机决定和 30 条云端领取记录。展开记录可核对应用签名或专用凭据。未验证的名称由申请方提供。")
                    .font(.posMeta).foregroundStyle(Color.muted)
            }
        }.task(id: access.revision) {
            do {
                let latest = try await LocalStore.shared.auditHistory()
                guard !Task.isCancelled else { return }
                events = latest
                issue = ""
            } catch {
                guard !Task.isCancelled else { return }
                events = []
                issue = "无法读取本机授权记录。"
            }
            loaded = true
        }
    }

    private func grantActions(_ id: String) -> some View {
        let count = events.filter { $0.grantID == id && $0.outcome == "自动允许" }.count
        return HStack(spacing: 12) {
            Button(search == id ? "查看全部记录" : "查看同一授权") {
                search = search == id ? "" : id
                filter = ""
            }.buttonStyle(POSChoice())
            Text("近期自动允许 \(count) 次").font(.posControl).foregroundStyle(Color.hint)
            Spacer()
            if access.grants.contains(where: { $0.id == id }) {
                Button("结束授权") {
                    do { try access.revokeGrant(id: id) }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(POSChoice())
            } else {
                Text("授权已结束").foregroundStyle(Color.muted)
            }
        }.padding(.bottom, 14)
    }

    private func icon(_ entry: LinkedAudit) -> String {
        if entry.device == "PersonOS 云" { return "icloud" }
        return entry.device == "iPhone" ? "iphone" : entry.device == "系统" ? "clock" : "macbook"
    }

}

struct AuditReceiptDetail: View {
    let entry: LinkedAudit
    @State private var reviewing: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let app = entry.signedApplication {
                Label("应用签名已验证 · " + app, systemImage: "checkmark.shield").foregroundStyle(Color.ink)
            }
            if let identity = entry.identity {
                Label(identity, systemImage: "checkmark.shield").foregroundStyle(Color.ink)
                Text(verbatim: "凭据已验证 · 自报名称 " + entry.client).foregroundStyle(Color.hint)
            } else if entry.candidates != nil && entry.signedApplication == nil {
                Text(verbatim: "未验证 · 自报名称 " + entry.client).foregroundStyle(Color.hint)
            }
            if let grant = entry.grantID {
                let deadline = entry.expires.map { " · 原定截至 " + Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .standard) } ?? ""
                Text(verbatim: "限时授权 " + String(grant.prefix(8)) + deadline).foregroundStyle(Color.hint)
            }
            Text(verbatim: entry.purpose)
            Text(verbatim: [entry.device, ContextScope(rawValue: entry.scope)?.title ?? entry.scope, entry.query]
                .filter { !$0.isEmpty }.joined(separator: "  ·  ")).foregroundStyle(Color.hint)
            if !entry.titles.isEmpty {
                Rule()
                if let count = entry.characters {
                    Text("获准资料 · 正文 \(count) 字").font(.posMeta).foregroundStyle(Color.hint)
                }
                ForEach(entry.titles.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline) {
                        Label(entry.titles[i], systemImage: "doc.text").textSelection(.enabled)
                        Spacer()
                        if entry.canReview == true {
                            Button(reviewing == i ? "收起" : "核对摘录") {
                                reviewing = reviewing == i ? nil : i
                            }.buttonStyle(.plain).foregroundStyle(Color.iris).fixedSize()
                        }
                    }
                    if reviewing == i {
                        VerifiedExcerpt { try await LocalStore.shared.reviewExcerpt(receipt: entry.id, position: i) }
                            .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                if ["已允许", "自动允许"].contains(entry.outcome) {
                    Text("允许表示已授权，无法确认申请方是否收到。").font(.posMeta).foregroundStyle(Color.muted)
                }
            }
            Text(verbatim: entry.id).font(.caption.monospaced()).foregroundStyle(Color.muted).textSelection(.enabled)
        }.font(.posBody).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.soft, in: RoundedRectangle(cornerRadius: 12)).padding(.bottom, 14)
    }
}
