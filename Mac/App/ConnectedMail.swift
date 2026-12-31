import CryptoKit
import Foundation

/// The picker reads only mailbox names. The second Apple event resolves the exact
/// account and path again before asking Mail for individual header fields.
struct ConnectedMail: ConnectedReader {
    typealias Run = @Sendable (String, Bool) async throws -> Data
    private let run: Run
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() },
         run: @escaping Run = { try await ConnectedMailAutomation.run($0, background: $1) }) {
        self.now = now
        self.run = run
    }

    private struct Scope: Codable {
        let account: String
        let path: [String]

        var valid: Bool {
            func validPart(_ value: String) -> Bool {
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                value.utf8.count <= 512 && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            }
            return validPart(account) && (1...24).contains(path.count) && path.allSatisfy(validPart)
        }

        var key: String {
            get throws {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                return try encoder.encode(self).base64EncodedString()
            }
        }
    }

    private struct Box: Decodable {
        let scope: Scope
        let group: String
    }

    // Resume *within* a second across multiple mailboxes without depending on
    // Mail's visible sort order. Never persist raw Message-ID headers or subjects.
    private struct Position: Codable {
        let time, slot, local: Int
    }

    private struct Progress: Codable {
        let grant: String
        let through: Int
        let after: Position?
        let recent: [String]
    }

    private struct Request: Encodable {
        var boxes: [Scope] = []
        var sender = false
        var preview = false
        var background = false
        var start = 0
        var end = 0
        var through = 0
        var after: Position?
    }

    private struct Header: Decodable {
        let position: Position
        let messageID: String?
        let subject: String
        let sender: String?
    }

    private struct Reply: Decodable {
        var choices: [Box]?
        var noAccount: Bool?
        var headers: [Header]?
        var after: Position?
        var error: Int?
    }

    static let permission = ConnectedFailure(
        String(localized: "请在“隐私与安全性”的“自动化”中允许 PersonOS 访问“邮件”。"),
        settings: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"))
    static let unavailable = ConnectedFailure(String(localized: "暂时无法读取“邮件”，请打开邮件并稍后重试。"))
    static let changed = ConnectedFailure(String(localized: "所选邮箱已更改或不可用，请重新选择。"))
    static let timeout = ConnectedFailure(String(localized: "读取邮箱超时，请稍后重试或减少所选邮箱。"))

    private func execute(_ request: Request) async throws -> Reply {
        try Task.checkCancellation()
        let input = try JSONEncoder().encode(request)
        let script = ConnectedMailAutomation.script + "\nfunction run() { return mailRequest(" +
            String(decoding: input, as: UTF8.self) + "); }"
        let data = try await run(script, request.background)
        try Task.checkCancellation()
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Self.unavailable }
        switch reply.error {
        case nil: return reply
        case -1743, -1744: throw Self.permission
        case -1712: throw Self.timeout
        case -600: throw ConnectedMailAutomation.NotRunning()
        case -1728: throw Self.changed
        default: throw Self.unavailable
        }
    }

    func choices() async throws -> [ConnectedChoice] {
        let reply: Reply
        do { reply = try await execute(Request()) }
        catch is ConnectedMailAutomation.NotRunning { throw Self.unavailable }
        guard let boxes = reply.choices, boxes.count <= 4096 else { throw Self.unavailable }
        if boxes.isEmpty {
            if reply.noAccount == true {
                throw ConnectedFailure(
                    String(localized: "这台 Mac 上没有启用邮件的账户。请在「互联网账户」中添加账户或开启「邮件」，然后重试。"),
                    settings: URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"))
            }
            throw ConnectedFailure(String(localized: "还没有可选的邮箱。请打开「邮件」，等收件箱加载后重试。"))
        }
        var ids = Set<String>()
        return try boxes.map { box in
            let key = try box.scope.key
            guard box.scope.valid, !box.group.isEmpty, ids.insert(key).inserted else { throw Self.changed }
            return ConnectedChoice(id: key, name: box.scope.path.joined(separator: " › "), group: box.group)
        }.sorted {
            $0.group == $1.group ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                                 : $0.group.localizedStandardCompare($1.group) == .orderedAscending
        }
    }

    private static func digest(_ parts: [String]) -> String {
        let data = Data(parts.joined(separator: "\u{0}").utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Restrict Mail links to ordinary Message-ID atoms. Encoding @ keeps the ID
    /// together in the host, not URL userinfo. Unusual headers still sync as text.
    static func originalURL(_ messageID: String) -> String {
        guard messageID.utf8.count <= 998 else { return "" }
        let value = messageID.hasPrefix("<") && messageID.hasSuffix(">")
            ? String(messageID.dropFirst().dropLast()) : messageID
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].utf8.count <= 253,
              parts[0].wholeMatch(of: #/[a-zA-Z0-9_+=-]+(?:\.[a-zA-Z0-9_+=-]+)*/#) != nil,
              parts[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  $0.wholeMatch(of: #/[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?/#) != nil
              }) else { return "" }
        let local = parts[0].replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "=", with: "%3D")
        return "message://%3C\(local)%40\(parts[1])%3E"
    }

    static func isOriginalURL(_ value: String) -> Bool {
        guard value.utf8.count <= 3040, value.hasPrefix("message://%3C"),
              let host = URL(string: value)?.host(percentEncoded: false) else { return false }
        return value == originalURL(host)
    }

    private func record(_ header: Header, request: Request) throws -> ConnectedRecord {
        let place = header.position
        guard request.boxes.indices.contains(place.slot), place.local > 0,
              (request.start...request.end).contains(place.time),
              request.sender || header.sender == nil else { throw Self.changed }
        let account = request.boxes[place.slot].account
        let identifier = header.messageID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let link = Self.originalURL(identifier)
        let identity = identifier.isEmpty ? ["local", String(place.local), String(place.time)]
                                          : ["header", link.isEmpty ? identifier : link]
        let id = Self.digest([account] + identity)
        let subject = header.subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let title = subject.isEmpty ? String(localized: "（无主题）") : subject
        let sender = header.sender?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return ConnectedRecord(id: id, title: title, text: sender.isEmpty ? title : "\(title)\n\(sender)",
                               date: Date(timeIntervalSince1970: TimeInterval(place.time)), url: link)
    }

    func read(_ selection: ConnectedSelection, mode: ConnectedMode, cursor: String?) async throws -> ConnectedBatch {
        guard (1...16).contains(selection.ids.count), selection.options.isSubset(of: ["sender"]) else { throw Self.changed }
        let ids = selection.ids.sorted()
        let boxes = try ids.map { key -> Scope in
            guard key.utf8.count <= 32768, let data = Data(base64Encoded: key),
                  let scope = try? JSONDecoder().decode(Scope.self, from: data), scope.valid,
                  try scope.key == key else { throw Self.changed }
            return scope
        }
        let grant = Self.digest(ids + selection.options.sorted())
        let end = Int(now().timeIntervalSince1970)
        var progress: Progress?
        if let cursor, mode != .preview {
            guard cursor.utf8.count <= 65536,
                  let saved = try? JSONDecoder().decode(Progress.self, from: Data(cursor.utf8)),
                  saved.grant == grant, saved.through >= 0, saved.through <= end,
                  saved.recent.count <= 64 else { throw Self.changed }
            if let after = saved.after {
                guard after.time == saved.through, boxes.indices.contains(after.slot), after.local > 0 else { throw Self.changed }
            }
            progress = saved
        }
        let start = progress.map { $0.after?.time ?? ($0.through - 6 * 3600) } ?? end - 7 * 86400
        let request = Request(boxes: boxes, sender: selection.options.contains("sender"),
                              preview: mode == .preview, background: mode == .background,
                              start: start, end: end, through: progress?.through ?? 0, after: progress?.after)
        let reply: Reply
        do { reply = try await execute(request) }
        catch is ConnectedMailAutomation.NotRunning {
            if mode != .background { throw Self.unavailable }
            return ConnectedBatch(records: [], cursor: cursor, notice: String(localized: "“邮件”已退出，打开后将继续同步。"))
        }
        guard let headers = reply.headers, headers.count <= 200 else { throw Self.unavailable }
        var seen = Set(progress?.recent ?? [])
        let records = try headers.map { try record($0, request: request) }.filter { seen.insert($0.id).inserted }
        if mode == .preview { return ConnectedBatch(records: Array(records.prefix(3))) }
        let recent = Array(((progress?.recent ?? []) + records.map(\.id)).suffix(64))
        let next = Progress(grant: grant, through: reply.after?.time ?? end, after: reply.after, recent: recent)
        return ConnectedBatch(records: records, cursor: String(decoding: try JSONEncoder().encode(next), as: UTF8.self),
                              hasMore: reply.after != nil)
    }
}
