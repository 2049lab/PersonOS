import CryptoKit
import Foundation

/// Only an already paired LAN peer can advertise a route. Never follow a URL
/// embedded in a QR invitation, a remote notification or a relay response.
struct LinkRelay: Codable, Sendable, Equatable {
    let server, channel: String

    static func origin(_ input: String) throws -> String {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = LinkFailure(String(localized: "请使用中继服务的 HTTPS 地址，不含路径、账号或参数。"))
        guard var parts = URLComponents(string: clean), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
              ["", "/"].contains(parts.percentEncodedPath), !clean.contains("\\"),
              !clean.contains("%"), (1...65535).contains(parts.port ?? 443),
              host.utf8.count <= 253 else { throw invalid }
        #if os(macOS) || targetEnvironment(simulator)
        let localTest = parts.scheme == "http" && host == "127.0.0.1"
        #else
        let localTest = false
        #endif
        guard parts.scheme == "https" || localTest else { throw invalid }
        parts.path = ""
        guard let result = parts.url, result.host == host else { throw invalid }
        return result.absoluteString
    }

    var valid: Bool {
        channel.utf8.count == 64 && channel.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
            && (try? Self.origin(server)) == server
    }

    static func fresh(server: String) throws -> Self {
        let channel = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).hexString }
        return try Self(server: origin(server), channel: channel)
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

struct RelayPacket: Codable, Sendable {
    let id, epoch: String
    let box: Data
}

struct RelayResponse: Decodable, Sendable {
    let ok: Bool
    var epoch: String?
    var packet: RelayPacket?
    var pushAvailable: Bool?
    var pushEnabled: Bool?
}

private final class RelayNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// HTTP credentials authorize access to a mailbox only. The LAN key and
/// direction-specific AES keys never leave the two paired devices.
struct RelayClient: Sendable {
    let endpoint: LinkRelay
    private let root: SymmetricKey
    private let unavailable = LinkFailure(String(localized: "无法连接中继。请检查网络和 Mac 上的跨网络连接设置。"))
    private let invalid = LinkFailure(String(localized: "无法核对中继消息，请重新连接。"))

    init(_ endpoint: LinkRelay, key: Data) {
        self.endpoint = endpoint
        root = SymmetricKey(data: key)
    }

    private func key(_ domain: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: Data(endpoint.channel.utf8),
            info: Data(("PersonOS relay v1/" + domain).utf8), outputByteCount: 32)
    }

    private func credential(_ role: String) -> String {
        key("access/" + role).withUnsafeBytes { Data($0).hexString }
    }

    private func associated(_ id: String, _ epoch: String, _ direction: String) -> Data {
        Data(("v1/" + endpoint.channel + "/" + epoch + "/" + id + "/" + direction).utf8)
    }

    private func seal<T: Encodable>(_ body: T, id: String, epoch: String, direction: String) throws -> RelayPacket {
        let plain = try JSONEncoder().encode(body)
        let limit = direction == "request" ? LinkWire.maxRequest : LinkWire.maxReply
        guard plain.count <= limit else { throw LinkFailure(String(localized: "内容过长，请缩小范围。")) }
        let box = try AES.GCM.seal(plain, using: key(direction), authenticating: associated(id, epoch, direction))
        guard let combined = box.combined else { throw invalid }
        return RelayPacket(id: id, epoch: epoch, box: combined)
    }

    private func open<T: Decodable>(_ packet: RelayPacket, direction: String, as: T.Type) throws -> T {
        guard UUID(uuidString: packet.id) != nil, UUID(uuidString: packet.epoch) != nil,
              packet.box.count <= (direction == "request" ? LinkWire.maxRequest : LinkWire.maxReply) + 28,
              let box = try? AES.GCM.SealedBox(combined: packet.box),
              let plain = try? AES.GCM.open(box, using: key(direction),
                  authenticating: associated(packet.id, packet.epoch, direction)),
              let result = try? JSONDecoder().decode(T.self, from: plain) else { throw invalid }
        return result
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 23
        configuration.timeoutIntervalForResource = 25
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: RelayNoRedirect(), delegateQueue: nil)
    }()

    private func post<T: Encodable>(_ path: String, _ body: T, phone: Bool = false,
                                    invitation: String? = nil) async throws -> RelayResponse {
        guard endpoint.valid, root.bitCount == 256,
              let url = URL(string: endpoint.server + "/v1/relay/" + endpoint.channel + "/" + path)
        else { throw invalid }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let token = invitation ?? credential(phone ? "phone" : "mac")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        request.httpBody = try encoder.encode(body)
        let (body, response): (Data, URLResponse)
        do { (body, response) = try await Self.session.data(for: request) }
        catch {
            try Task.checkCancellation()
            throw unavailable
        }
        guard let http = response as? HTTPURLResponse else { throw unavailable }
        switch http.statusCode {
        case 200: break
        case 401, 403, 404:
            throw LinkFailure(path == "enroll" ? String(localized: "中继接入码无效或已过期。") : String(localized: "跨网络连接已失效，请在同一局域网重新连接 Mac。"))
        case 408, 409, 410, 504: throw LinkFailure(String(localized: "Mac 暂时离线或已锁定。请在 Mac 上解锁 PersonOS。"))
        case 429: throw LinkFailure(String(localized: "中继正在处理其他请求，请稍后重试。"))
        case 503 where path == "push" || path == "device": throw LinkFailure(String(localized: "中继推送服务尚未就绪，请检查 APNs 配置。"))
        default: throw unavailable
        }
        guard body.count <= (path == "call" ? 15 * 1024 * 1024 : 256 * 1024),
              let data = try? JSONDecoder().decode(RelayResponse.self, from: body), data.ok else { throw invalid }
        return data
    }

    private struct Message: Codable {
        let expires: Double
        let call: LinkCall
    }

    func call(_ request: LinkCall) async throws -> LinkReply {
        guard request.action != .pair, !request.directTransfer else { throw invalid }
        let state = try await post("session", [String: String](), phone: true)
        guard let epoch = state.epoch, UUID(uuidString: epoch) != nil else { throw invalid }
        let id = UUID().uuidString
        let body = Message(expires: Date().timeIntervalSince1970 + 22, call: request)
        let packet = try seal(body, id: id, epoch: epoch, direction: "request")
        let result = try await post("call", packet, phone: true)
        guard let reply = result.packet, reply.id == id, reply.epoch == epoch else { throw invalid }
        return try open(reply, direction: "reply", as: LinkReply.self)
    }

    func updatePush(token: String?, sandbox: Bool) async throws {
        struct Registration: Encodable { let token: String?; let sandbox: Bool }
        _ = try await post("device", Registration(token: token, sandbox: sandbox), phone: true)
    }

    #if os(macOS)
    func enroll(_ invitation: String) async throws -> RelayResponse {
        let code = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (32...128).contains(code.utf8.count),
              code.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw LinkFailure(String(localized: "请输入一次性中继接入码。")) }
        func digest(_ role: String) -> String {
            Data(SHA256.hash(data: Data(credential(role).utf8))).hexString
        }
        return try await post("enroll", ["mac": digest("mac"), "phone": digest("phone")], invitation: code)
    }
    func next(epoch: String, ready: Bool) async throws -> RelayResponse {
        try await post(ready ? "listen" : "start", ["epoch": epoch])
    }
    func pause(epoch: String) async throws {
        _ = try await post("pause", ["epoch": epoch])
    }
    func read(_ packet: RelayPacket, epoch: String) throws -> LinkCall {
        guard packet.epoch == epoch else { throw invalid }
        let message = try open(packet, direction: "request", as: Message.self)
        let now = Date().timeIntervalSince1970
        guard message.call.action != .pair, !message.call.directTransfer, (now...now + 60).contains(message.expires) else { throw invalid }
        return message.call
    }
    func respond(_ value: LinkReply, to packet: RelayPacket, finish: Bool = false) async throws {
        let reply = try seal(value, id: packet.id, epoch: packet.epoch, direction: "reply")
        _ = try await post(finish ? "finish" : "reply", reply)
    }
    func notify(id: String, expires: Double) async throws -> RelayResponse {
        struct Push: Encodable { let id: String; let expires: Int }
        return try await post("push", Push(id: id, expires: Int(expires)))
    }
    func revoke() async throws {
        _ = try await post("revoke", [String: String]())
    }
    #endif
}
