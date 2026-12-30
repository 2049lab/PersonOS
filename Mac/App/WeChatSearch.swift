import SwiftUI

/// A local-only search. No WeChat message enters the archive, Agent grants or receipts.
enum WeChatSearch {
    struct Hit: Identifiable, Sendable, Hashable {
        let id, title, sender, excerpt: String
        let date: Date
        let imported: Bool
        fileprivate let pin, chat, mid, term, digest: String

        fileprivate init(_ row: WeChatMessage, term: String, imported: Bool, pin: String) {
            id = Library.hash((imported ? "import/" : "sync/") + pin + row.id)
            title = row.title
            sender = row.sender
            excerpt = ChatEvidence.sentence(row.body, matching: term)
            date = Date(timeIntervalSince1970: Double(row.sent) / 1000)
            self.imported = imported
            self.pin = pin
            self.term = term
            chat = row.chat
            mid = row.mid
            digest = Library.hash(row.body)
        }
    }

    private static func read<T>(_ imported: Bool, _ block: (SQL, String) throws -> T) throws -> T {
        let directory = SourceDirectory(source: .wechat)
        func account() throws -> String {
            let pin = try directory.account()
            let marker = WorkerSource.wechat.folder.appendingPathComponent("enabled")
            guard try String(contentsOf: marker, encoding: .utf8) == pin else { throw LocalFailure(String(localized: "微信同步已暂停。")) }
            return pin
        }
        let active = imported ? "" : try account()
        let url = imported ? WeChatImport.database : directory.database(active)
        guard FileManager.default.fileExists(atPath: url.path),
              url.resolvingSymlinksInPath().path.hasPrefix(Library.support.resolvingSymlinksInPath().path + "/")
        else { throw LocalFailure(String(localized: "没有可用的本机微信记录。")) }
        let db = try SQL(url, readOnly: true)
        let version = try db.run("PRAGMA data_version").first?["data_version"]
        let pin = imported ? try db.run("SELECT account FROM owner WHERE id=1").first?["account"] ?? "" : active
        guard pin.count == 64, pin.allSatisfy(\.isHexDigit) else { throw LocalFailure(String(localized: "无法核对微信账号。")) }
        let result = try block(db, pin)
        guard try (imported || account() == active),
              try db.run("PRAGMA data_version").first?["data_version"] == version else {
            throw LocalFailure(String(localized: "微信记录已变化，请重新搜索。"))
        }
        return result
    }

    @concurrent static func search(_ query: String, limit: Int = 4) async -> [Hit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !term.isEmpty, !term.utf8.contains(0), term.unicodeScalars.count <= 256,
              ContextTags.filter(term) == nil else { return [] }
        let count = min(limit, 20)
        var hits = [Hit]()
        for imported in [false, true] {
            guard !Task.isCancelled else { return [] }
            // A missing or revoked subscription has no bearing on independent local imports.
            if let rows = try? read(imported, { db, pin in
                try WeChatMessage.read(db, term, chat: nil, before: nil, imported: imported, limit: count)
                    .map { Hit($0, term: term, imported: imported, pin: pin) }
            }) { hits += rows }
        }
        return Task.isCancelled ? [] : Array(hits.sorted { $0.date > $1.date }.prefix(count))
    }

    @concurrent static func context(_ hit: Hit) async throws -> [WeChatMessage] {
        try read(hit.imported) { db, pin in
            guard pin == hit.pin,
                  let message = try WeChatMessage.select(db, imported: hit.imported,
                    where: "m.chat=? AND m.mid=?", [hit.chat, hit.mid]).first,
                  Hit(message, term: hit.term, imported: hit.imported, pin: pin) == hit
            else { throw LocalFailure(String(localized: "这条微信消息已变化或不再可见。")) }
            func nearby(before: Bool) throws -> [WeChatMessage] {
                let order = before ? "DESC" : "ASC"
                return try WeChatMessage.select(db, imported: hit.imported, where: """
                    m.chat=? AND (m.sent,m.mid)\(before ? "<" : ">")(CAST(? AS INTEGER),?)
                    ORDER BY m.sent \(order),m.mid \(order) LIMIT 2
                    """, [message.chat, String(message.sent), message.mid])
            }
            return try nearby(before: true).reversed() + [message] + nearby(before: false)
        }
    }
}

struct WeChatMessageText: View {
    let row: WeChatMessage
    let term: String

    var body: some View {
        let sentence = term.isEmpty ? row.body : ChatEvidence.sentence(row.body, matching: term)
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            Text(verbatim: sentence).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if sentence != row.body {
                DisclosureGroup(String(localized: "完整消息")) {
                    Text(verbatim: row.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.font(.posReading).lineSpacing(3)
    }
}

struct WeChatSearchDetail: View {
    let hit: WeChatSearch.Hit
    @ObservedObject var link: LibraryConnector
    @Environment(\.dismiss) private var dismiss
    @State private var rows = [WeChatMessage]()
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(rows.first?.title ?? String(localized: "微信消息")).font(.posPage).lineLimit(1)
                Text(hit.imported ? String(localized: "本机导入") : String(localized: "微信同步")).font(.posMeta).foregroundStyle(Color.muted)
                Spacer()
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if rows.isEmpty {
                Group {
                    if failed { Text(String(localized: "消息已变化或无法读取，请重新搜索。")).foregroundStyle(Color.muted) }
                    else { ProgressView().controlSize(.small) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: POS.posSpace8) {
                            ForEach(rows) { row in
                                let focused = row.mid == hit.mid
                                VStack(alignment: .leading, spacing: POS.posSpace8) {
                                    HStack {
                                        Text(row.sender).font(.posTitle).lineLimit(1)
                                        if focused { Text(String(localized: "定位消息")).foregroundStyle(Color.iris) }
                                        Spacer()
                                        Text(Date(timeIntervalSince1970: Double(row.sent) / 1000),
                                             format: .dateTime.year().month().day().hour().minute().second())
                                    }.font(.posMeta).foregroundStyle(Color.muted)
                                    WeChatMessageText(row: row, term: focused ? hit.term : "")
                                }.padding(POS.posSpace12)
                                .background(focused ? Color.lavender : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                                .id(row.mid)
                            }
                        }
                    }.onAppear { proxy.scrollTo(hit.mid, anchor: .center) }
                }
            }
        }
        .padding(POS.posSpace24).frame(width: 640, height: 530).background(Color.white)
        .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .onChange(of: link.connected) { if !hit.imported { dismiss() } }
        .onChange(of: link.paused) { if !hit.imported { dismiss() } }
        .task(id: hit.imported ? nil : link.report.updated) {
            do {
                let current = try await WeChatSearch.context(hit)
                guard !Task.isCancelled else { return }
                rows = current
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                rows = []
                failed = true
            }
        }
    }
}
