import Foundation

/// The address, login and optional device signing key are always replaced together.
struct CloudAccount: Codable, Equatable {
    let server, username, principal, token: String
    var device: CloudDevice?
    var userID: String?
}

struct CloudDraft: Codable, Equatable, Identifiable {
    var id = UUID()
    var title, text, source: String
}

struct CloudSubmission: Codable, Equatable, Identifiable {
    let draft: CloudDraft
    let category: String
    let level: Int
    let saved: Date
    var id: UUID { draft.id }
}

struct CloudRecord: Decodable, Equatable, Identifiable {
    struct Field: Decodable, Equatable { let label, value: String }
    struct Subject: Decodable, Equatable { let kind: String; let name, id: String? }
    struct Capture: Decodable, Equatable {
        let site, canonicalURL, conversationId, sessionKey, sessionKeyType, capturedAt, completeness: String?
        let messageIds: [String]?
    }
    let id, title, body, category, source, createdAt, updatedAt, status: String
    let fields: [Field]
    let level: Int
    let subject: Subject?
    let capture: Capture?
    let origin: CloudMetadata?
}

struct CloudReadRequest: Decodable, Equatable, Identifiable {
    let id, caller, purpose, status, createdAt, operation: String
    let query, sessionId, principalId, hostSessionId: String?
    let recordIds: [String]
}

struct CloudGrant: Decodable, Equatable, Identifiable {
    let id, caller, purpose, status, expiresAt, duration: String
    let recordIds: [String]
}

struct CloudDelivery: Decodable, Identifiable {
    let id, action, caller, createdAt: String
    let detail: String
    let recordIds: [String]
    let sessionId: String?
}

struct CloudSession: Decodable, Identifiable {
    let id, label, host_session_id, principal_id, status: String
    let expires_at: Double
}

struct CloudCredential: Decodable, Identifiable {
    let principal_id, role, label: String
    let created_at, expires_at: Double
    let revoked_at: Double?
    var id: String { principal_id }
}

struct CloudState: Decodable {
    let revision: Int
    let records: [CloudRecord]?
    let requests: [CloudReadRequest]
    let grants: [CloudGrant]
    let activity: [CloudDelivery]?
}

struct CloudDelta: Decodable {
    let mode: String
    let baseRevision: Int?
    let state: CloudState
    let removedRecordIds: [String]
}

/// Display the original source metadata alongside the body on the consent screen.
indirect enum CloudMetadata: Decodable, Equatable {
    case value(String), list([CloudMetadata]), object([String: CloudMetadata])
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .value("—") }
        else if let value = try? box.decode(String.self) { self = .value(value) }
        else if let value = try? box.decode(Double.self) { self = .value(String(value)) }
        else if let value = try? box.decode(Bool.self) { self = .value(String(value)) }
        else if let value = try? box.decode([CloudMetadata].self) { self = .list(value) }
        else { self = .object(try box.decode([String: CloudMetadata].self)) }
    }
    var display: String {
        switch self {
        case .value(let value): value
        case .list(let list): list.map(\.display).joined(separator: " · ")
        case .object(let object): object.keys.sorted().map { "\($0)  \(object[$0]?.display ?? "")" }.joined(separator: "\n")
        }
    }
}

enum CloudFailure: LocalizedError {
    case input(String)
    case server(Int, String)
    case malformed
    case credentials
    case cancelled

    var errorDescription: String? {
        switch self {
        case .input(let message): return message
        case .malformed: return String(localized: "云端返回的数据无法核对，请刷新。")
        case .credentials: return String(localized: "无法访问本机钥匙串，请解锁设备后重试。")
        case .cancelled: return String(localized: "未完成身份验证，未授予访问权限。")
        case .server(let status, let code):
            switch code {
            case "invalid_push_registration": return String(localized: "云服务无法登记通知，请检查 App 标识、环境和设备数量。")
            case "context_loading": return String(localized: "云端正在准备资料，稍后会自动刷新。")
            case "invalid_credentials", "invalid_current_password": return String(localized: "账号或密码错误。")
            case "account_unavailable": return String(localized: "此账号已被使用。")
            case "invalid_password": return String(localized: "请使用 12 到 256 个字符的密码。")
            case "invalid_username": return String(localized: "账号需为 3 到 128 个字母、数字或 . _ @ + -")
            case "content_changed": return String(localized: "资料已变更，请让对方重新申请。")
            case "already_decided": return String(localized: "这条申请已经处理。")
            case "device_not_registered", "device_confirmation_invalid", "device_proof_required":
                return String(localized: "请在云空间的「访问管理」中重新登记此设备。")
            case "idempotency_conflict": return String(localized: "上次上传的内容与此版本不同，未替换原件。")
            case "record_deleted": return String(localized: "该副本已在云端删除，未自动恢复。")
            case "record_changed": return String(localized: "云端内容已修改，未覆盖对方的改动。")
            default: break
            }
            switch status {
            case 301...399: return String(localized: "服务要求跳转，已停止连接。请直接填写服务地址。")
            case 401: return String(localized: "云端登录已失效，请重新登录。")
            case 403, 423: return String(localized: "当前登录无权操作。加密资料库请使用已接入的可信设备。")
            case 404: return String(localized: "未找到该资源，请核对服务地址或刷新。")
            case 409: return String(localized: "云端状态已变化，请刷新后再试。")
            case 429: return String(localized: "请求过于频繁，请稍后重试。")
            case 503: return String(localized: "云端服务暂时不可用，请稍后重试。")
            default: return String(localized: "云端未完成操作（\(status.formatted())）。")
            }
        }
    }

    static func describe(_ error: Error) -> String {
        if let failure = error as? Self { return failure.localizedDescription }
        if error is DecodingError { return Self.malformed.localizedDescription }
        return String(localized: "暂时无法连接 自建资料库，请检查网络和服务地址。")
    }
}

private final class CloudNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudAPI: Sendable {
    let origin: String
    private let token: String?
    private static let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: CloudNoRedirect(), delegateQueue: nil)
    }()

    init(_ address: String, token: String? = nil) throws {
        let clean = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: clean), let host = parts.host?.lowercased(), !host.isEmpty,
              let scheme = parts.scheme?.lowercased(), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              ["", "/", "/client", "/client/", "/context", "/context/"].contains(parts.percentEncodedPath),
              !clean.contains("\\"), !clean.contains("%"),
              (1...65535).contains(parts.port ?? 443) else {
            throw CloudFailure.input(String(localized: "请填写完整的 HTTPS 服务地址。"))
        }
        let local = ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && local) else {
            throw CloudFailure.input(String(localized: "远端服务需要 HTTPS。"))
        }
        guard local || ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil else {
            throw CloudFailure.input(String(localized: "隔离环境仅允许连接本机测试服务。"))
        }
        if parts.path.hasSuffix("/") { parts.path.removeLast() }
        parts.scheme = scheme
        parts.host = host
        guard let url = parts.url, url.host?.lowercased() == host else { throw CloudFailure.malformed }
        self.origin = url.absoluteString
        if let token, token.isEmpty || token.utf8.contains(where: { $0 <= 32 || $0 >= 127 }) {
            throw CloudFailure.malformed
        }
        self.token = token
    }

    init(_ account: CloudAccount) throws {
        try self.init(account.server, token: account.token)
    }

    static func identifier(_ value: String) throws -> String {
        guard (1...200).contains(value.utf8.count),
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw CloudFailure.malformed
        }
        return value
    }

    func read<T: Decodable>(_ path: String, _ type: T.Type, method: String = "GET",
                            body: [String: Any]? = nil, key: String? = nil) async throws -> T {
        guard path.hasPrefix("/api/"), let url = URL(string: origin + path) else { throw CloudFailure.malformed }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        let (data, response) = try await Self.network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.malformed }
        guard (200..<300).contains(http.statusCode) else {
            let code = (try? JSONDecoder().decode([String: Failure].self, from: data))?["error"]?.code ?? ""
            throw CloudFailure.server(http.statusCode, code)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    private struct Failure: Decodable { let code: String }
    struct Receipt: Decodable {}
    func send(_ path: String, body: [String: Any] = [:], method: String = "POST") async throws {
        _ = try await read(path, Receipt.self, method: method, body: method == "DELETE" ? nil : body)
    }

    func login(username: String, password: String, register: Bool) async throws -> CloudAccount {
        struct Login: Decodable {
            struct User: Decodable { let id, username: String }
            let user: User
            let role, principal_id, token: String
        }
        let login = try await read(register ? "/api/auth/register" : "/api/auth/login", Login.self,
                                   method: "POST", body: ["username": username, "password": password])
        guard login.role == "owner", !login.user.username.isEmpty, !login.token.isEmpty else {
            throw CloudFailure.malformed
        }
        return CloudAccount(server: origin, username: login.user.username,
                            principal: try Self.identifier(login.principal_id), token: login.token, userID: login.user.id)
    }

    func create(_ draft: CloudDraft, category: String, level: Int) async throws -> CloudRecord {
        struct Created: Decodable { let record: CloudRecord }
        let response = try await read("/api/records", Created.self, method: "POST", body: [
            "title": draft.title, "body": draft.text, "source": draft.source,
            "category": category, "level": level
        ], key: draft.id.uuidString)
        // An idempotent replay can return a record another owner session has since edited.
        let received = response.record
        guard received.title == draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
              received.body == draft.text.trimmingCharacters(in: .whitespacesAndNewlines),
              received.source == draft.source.trimmingCharacters(in: .whitespacesAndNewlines),
              received.category == category, received.level == level else {
            throw CloudFailure.server(409, "record_changed")
        }
        return received
    }

    func decide(_ request: CloudReadRequest, ids: [String], proof: [String: String]?) async throws {
        guard request.operation == "read", request.status == "pending",
              Set(ids).count == ids.count, Set(ids).isSubset(of: request.recordIds) else {
            throw CloudFailure.malformed
        }
        var body: [String: Any] = ["decision": ids.isEmpty ? "deny" : "allow",
                                   "allowedIds": ids, "duration": "once"]
        if let proof { body["deviceProof"] = proof }
        try await send("/api/requests/\(Self.identifier(request.id))/decision", body: body)
    }
}
