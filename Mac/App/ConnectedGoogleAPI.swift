import CryptoKit
import Foundation

/// Only choices() can start an interactive grant. Background reads never launch a browser.
struct ConnectedGoogleAPI: ConnectedReader {
    let source: ConnectedSource
    var configuration: URLSessionConfiguration = .ephemeral

    func choices() async throws -> [ConnectedChoice] {
        let grant = try await ConnectedGoogleAuth.shared.authorize(source)
        do {
            let reader = try GoogleReader(source, grant, configuration)
            return try await reader.choices(grant.pickedFileIDs)
        } catch let failure as GoogleHTTP { throw ConnectedFailure(failure.localizedDescription) }
    }

    func read(_ selection: ConnectedSelection, mode: ConnectedMode, cursor: String?) async throws -> ConnectedBatch {
        func load(refresh: Bool) async throws -> ConnectedBatch {
            let grant = try await ConnectedGoogleAuth.shared.access(source, forceRefresh: refresh)
            return try await GoogleReader(source, grant, configuration).read(selection, mode, cursor)
        }
        do {
            do { return try await load(refresh: false) }
            catch GoogleHTTP.unauthorized {
                try Task.checkCancellation()
                return try await load(refresh: true)
            }
        } catch let failure as GoogleHTTP { throw ConnectedFailure(failure.localizedDescription) }
    }

    func disconnect() async throws {
        try await ConnectedGoogleAuth.shared.disconnect(source)
    }
}

enum GoogleHTTP: LocalizedError {
    case unauthorized, missing, invalid, limit, denied, busy, offline, changed
    var errorDescription: String? {
        switch self {
        case .unauthorized: String(localized: "Google 授权已失效，请重新连接。")
        case .missing: String(localized: "找不到所选内容，请重新选择。")
        case .invalid: String(localized: "Google 返回的数据不完整，请稍后重试。")
        case .limit: String(localized: "所选内容过多，请缩小范围后重试。")
        case .denied: String(localized: "Google 拒绝访问，请检查账号权限和服务是否可用。")
        case .busy: String(localized: "Google 服务暂时不可用，请稍后重试。")
        case .offline: String(localized: "无法连接 Google，请检查网络后重试。")
        case .changed: String(localized: "Google 账号或所选内容已变化，请重新选择。")
        }
    }
}

private final class GoogleNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One short-lived, uncached GET-only session for one service and account.
final class GoogleReader: Sendable {
    enum Service: String {
        case calendar = "www.googleapis.com/calendar/v3"
        case tasks = "tasks.googleapis.com/tasks/v1"
        case people = "people.googleapis.com/v1"
        case gmail = "gmail.googleapis.com/gmail/v1/users/me"
        case drive = "www.googleapis.com/drive/v3"
        case sheets = "sheets.googleapis.com/v4/spreadsheets"
    }
    typealias Query = [(String, String)]

    let source: ConnectedSource
    let prefix: String
    let account: String
    private let token: String
    private let session: URLSession
    private let deadline = ContinuousClock.now + .seconds(180)

    init(_ source: ConnectedSource, _ grant: ConnectedGoogleAuth.Grant, _ configuration: URLSessionConfiguration) throws {
        guard source.google, !grant.accountID.isEmpty, !grant.accessToken.isEmpty,
              !grant.accessToken.contains(where: { $0.isWhitespace || !$0.isASCII }) else { throw GoogleHTTP.unauthorized }
        self.source = source
        prefix = Self.digest([source.id, grant.accountID]) + ":"
        account = grant.email
        token = grant.accessToken
        let config = configuration.copy() as! URLSessionConfiguration
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 25
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config, delegate: GoogleNoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    /// Length-delimited identities keep original account IDs, names and text out of sync checkpoints.
    static func digest(_ values: [String]) -> String {
        var hash = SHA256()
        for value in values {
            hash.update(data: Data("\(value.utf8.count):".utf8))
            hash.update(data: Data(value.utf8))
        }
        return Data(hash.finalize().prefix(16)).base64EncodedString()
    }

    func recordID(_ id: String, parent: String = "") -> String {
        Self.digest([prefix, parent, id])
    }

    func component(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.count <= 512, value != ".", value != "..",
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              !value.contains("/"), !value.contains("\\"),
              let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))
        else { throw GoogleHTTP.invalid }
        return encoded
    }

    func get(_ service: Service, _ path: String, _ query: Query, limit: Int = 4 * 1024 * 1024) async throws -> Data {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw GoogleHTTP.busy }
        var parts = URLComponents(string: "https://" + service.rawValue + "/" + path)!
        parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url, url.absoluteString.utf8.count < 16_384 else { throw GoogleHTTP.limit }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard response.url == url, let http = response as? HTTPURLResponse else { throw GoogleHTTP.invalid }
            switch http.statusCode {
            case 200: break
            case 401: throw GoogleHTTP.unauthorized
            case 403: throw GoogleHTTP.denied
            case 404, 410: throw GoogleHTTP.missing
            case 429, 500...599: throw GoogleHTTP.busy
            default: throw GoogleHTTP.invalid
            }
            guard response.expectedContentLength <= limit else { throw GoogleHTTP.limit }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw GoogleHTTP.limit }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } catch let failure as GoogleHTTP { throw failure }
        catch {
            // Never surface URLSession errors containing resource IDs or page tokens.
            try Task.checkCancellation()
            throw GoogleHTTP.offline
        }
    }

    func json<T: Decodable>(_ service: Service, _ path: String, _ query: Query) async throws -> T {
        let data = try await get(service, path, query)
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw GoogleHTTP.invalid }
        return value
    }

    struct Page<Row: Decodable>: Decodable {
        let nextPageToken: String?
        let items: [Row]?
        let connections: [Row]?
        let messages: [Row]?
    }

    func list<Row: Decodable>(_ service: Service, _ path: String, _ query: Query, limit: Int = 30_000,
                              first: Int? = nil) async throws -> [Row] {
        var seen = Set<String>(), extra = Query(), rows = [Row]()
        while true {
            let page: Page<Row> = try await json(service, path, query + extra)
            let items: [Row]?
            switch service {
            case .people: items = page.connections
            case .gmail: items = page.messages
            default: items = page.items
            }
            rows += items ?? []
            if let first, rows.count >= first { return Array(rows.prefix(first)) }
            guard rows.count <= limit else { throw GoogleHTTP.limit }
            guard let token = page.nextPageToken, !token.isEmpty else { return rows }
            guard seen.insert(token).inserted, seen.count <= 200 else { throw GoogleHTTP.invalid }
            extra = [("pageToken", token)]
        }
    }

    func choices(_ picked: [String]) async throws -> [ConnectedChoice] {
        let rows: [ConnectedChoice]
        switch source {
        case .calendar, .tasks, .people: rows = try await personalChoices()
        case .gmail: rows = [ConnectedChoice(id: prefix + "INBOX", name: String(localized: "收件箱"), detail: account)]
        case .drive: rows = try await fileChoices(picked)
        default: throw GoogleHTTP.invalid
        }
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    func read(_ selection: ConnectedSelection, _ mode: ConnectedMode, _ cursor: String?) async throws -> ConnectedBatch {
        let allowed: Set<String> = source == .people ? ["email", "phone"] : source == .gmail ? ["sender"] : []
        guard selection.options.isSubset(of: allowed) else { throw GoogleHTTP.invalid }
        let count = source == .people ? 1_000 : source == .drive ? 10 : 20
        guard !selection.ids.isEmpty, selection.ids.count <= count else { throw GoogleHTTP.limit }
        let ids = try selection.ids.sorted().map { key in
            guard key.hasPrefix(prefix), key.count > prefix.count else { throw GoogleHTTP.changed }
            return String(key.dropFirst(prefix.count))
        }
        let scope = Self.digest([prefix] + ids + [""] + selection.options.sorted())
        let batch = try GoogleChanges(scope: scope, mode: mode, cursor: cursor)
        switch source {
        case .calendar: try await events(ids, batch)
        case .tasks: try await tasks(ids, batch)
        case .people: try await contacts(ids, selection.options, batch)
        case .gmail:
            guard ids == ["INBOX"] else { throw GoogleHTTP.invalid }
            try await mail(selection.options.contains("sender"), batch)
        case .drive: try await documents(ids, batch)
        default: throw GoogleHTTP.invalid
        }
        try Task.checkCancellation()
        return try batch.result()
    }

    static func timestamp(_ value: String) throws -> Date {
        if let date = try? Date(value, strategy: .iso8601) { return date }
        // Older macOS versions require a separate strategy for fractional seconds.
        guard let date = try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        else { throw GoogleHTTP.invalid }
        return date
    }
}

/// The host persists this cursor only after it has committed the complete batch.
/// A preview has no checkpoint and never suppresses the subsequent first sync.
final class GoogleChanges {
    struct Cursor: Codable {
        let scope: String
        var seen = Set<String>()
        var history: String?
        var updated = [String: Date]()
    }
    let preview: Bool
    let previous: Cursor
    var next: Cursor
    var notice: String?
    var hasMore = false
    private var records = [ConnectedRecord]()
    private var ids = Set<String>()
    private var size = 0
    var full: Bool { preview && records.count >= 3 }
    var remaining: Int? { preview ? 3 - records.count : nil }

    init(scope: String, mode: ConnectedMode, cursor: String?) throws {
        preview = mode == .preview
        next = Cursor(scope: scope)
        if !preview, let cursor {
            guard cursor.utf8.count < 100_000,
                  let saved = try? JSONDecoder().decode(Cursor.self, from: Data(cursor.utf8)),
                  saved.scope == scope else { throw GoogleHTTP.changed }
            previous = saved
        } else { previous = next }
    }

    func append(_ record: ConnectedRecord, version: String? = nil) throws {
        guard !full, ids.insert(record.id).inserted else { return }
        let width = record.title.utf8.count + record.text.utf8.count + record.url.utf8.count
        guard width <= 128 * 1024 else {
            throw ConnectedFailure(String(localized: "单条内容超过 128 KB，请缩小范围后重试。"))
        }
        let signature = version ?? GoogleReader.digest([record.id, record.title, record.text, record.url,
                                                        record.date.map { String($0.timeIntervalSince1970) } ?? ""])
        next.seen.insert(signature)
        if previous.seen.contains(signature) { return }
        size += width
        guard size <= 16 * 1024 * 1024 else { throw GoogleHTTP.limit }
        records.append(record)
    }

    func result() throws -> ConnectedBatch {
        if preview { return ConnectedBatch(records: records, notice: notice) }
        let data = try JSONEncoder().encode(next)
        guard data.count < 100_000 else { throw GoogleHTTP.limit }
        return ConnectedBatch(records: records, cursor: String(decoding: data, as: UTF8.self), notice: notice, hasMore: hasMore)
    }
}
