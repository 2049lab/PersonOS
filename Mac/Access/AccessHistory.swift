import Foundation
import SwiftUI

/// The journal keeps metadata, never a second copy of the excerpts.
/// Proofs stay on the Mac. A phone receives only the public receipt.
enum AccessHistory {
    private struct Proof: Codable {
        let id: String
        let digest: String

        init(_ item: LinkedItem) throws {
            id = item.id
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            digest = Library.hash(String(decoding: try encoder.encode(item), as: UTF8.self))
        }
    }

    private struct StoredReceipt: Codable {
        let event: LinkedAudit
        let proofs: [Proof]

        enum Keys: String, CodingKey { case proofs }

        init(_ event: LinkedAudit, items: [LinkedItem]) throws {
            self.event = event
            proofs = event.canReview == true ? try items.map(Proof.init) : []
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

    static func record(_ event: LinkedAudit, items: [LinkedItem]) throws {
        let db = try open()
        let receipt = try StoredReceipt(event, items: items)
        let encoded = String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
        try db.run("INSERT INTO access_history VALUES(?,?,?)", [event.id, String(event.created), encoded])
    }

    static func verify(receipt: String, position: Int, in store: isolated LocalStore) throws -> LinkedItem {
        let rows = try open().run("SELECT receipt FROM access_history WHERE id=?", [receipt])
        guard let row = rows.first else { throw LinkFailure("找不到这条授权记录。") }
        let saved = try JSONDecoder().decode(StoredReceipt.self, from: Data(row["receipt"].utf8))
        guard saved.event.canReview == true, ["已允许", "自动允许"].contains(saved.event.outcome),
              let scope = ContextScope(rawValue: saved.event.scope),
              saved.proofs.indices.contains(position) else { throw LinkFailure("这条记录无法核对。") }
        let proof = saved.proofs[position]
        let term = saved.event.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = try store.linkedOriginals(scope: scope, term: term, limit: 1, originalID: proof.id)
        guard let item = items.first, try Proof(item).digest == proof.digest else {
            throw LinkFailure("原件已变化或不可用，无法还原当时的摘录。")
        }
        return item
    }

    static func recent() throws -> [LinkedAudit] {
        let db = try open()
        return try db.run("SELECT receipt FROM access_history ORDER BY stamp DESC LIMIT 250").map {
            try JSONDecoder().decode(LinkedAudit.self, from: Data($0["receipt"].utf8))
        }
    }
}

extension LocalStore {
    func auditHistory() throws -> [LinkedAudit] { try AccessHistory.recent() }
    func reviewExcerpt(receipt: String, position: Int) throws -> LinkedItem {
        try AccessHistory.verify(receipt: receipt, position: position, in: self)
    }
}

struct AccessHistoryView: View {
    @ObservedObject var access: LocalAccess
    @ObservedObject var cloud: PersonCloud
    @State private var events = [LinkedAudit]()
    @State private var search = ""
    @State private var filter = ""
    @State private var selected: String?
    @State private var issue = ""

    private var outcomes: [String] {
        let standard = ["已允许", "已拒绝", "云端领取"]
        return standard + Set(events.map(\.outcome)).subtracting(standard).sorted()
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
        return (events + hosted).filter { entry in
            entry.matches(term: term, outcome: filter == "云端领取" ? "已领取" : filter)
        }.sorted { $0.created > $1.created }
    }

    var body: some View {
        let list = filtered
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
                    TextField("搜索申请方、用途、标题或授权编号", text: $search).textFieldStyle(.plain)
                    if !search.isEmpty { POSIconButton(symbol: "xmark.circle.fill", label: "清空搜索") { search = "" } }
                }.padding(.horizontal, 12).frame(height: 36).background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
                let values = ["全部结果"] + outcomes
                POSValueMenu(label: "筛选", choices: values, current: filter.isEmpty ? values[0] : filter) { index in
                    filter = index == 0 ? "" : values[index]
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
            if list.isEmpty {
                ContentUnavailableView(search.isEmpty && filter.isEmpty ? "暂无授权记录" : "没有匹配的记录",
                                       systemImage: "checkmark.shield").padding(.vertical, 54)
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
            }
            Text("最近 250 条本机决定和 30 条云端领取记录。已验证表示持有本机专用凭据，其他名称由申请方提供。")
                .font(.posMeta).foregroundStyle(Color.muted)
        }.onChange(of: outcomes) { _, values in
            if !values.contains(filter) { filter = "" }
        }.task(id: access.revision) {
            do { events = try await LocalStore.shared.auditHistory(); issue = "" }
            catch { issue = "无法读取授权记录。" }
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
            if let identity = entry.identity {
                Label(identity, systemImage: "checkmark.shield").foregroundStyle(Color.ink)
                Text(verbatim: "凭据已验证 · 自报名称 " + entry.client).foregroundStyle(Color.hint)
            } else if entry.candidates != nil {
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
