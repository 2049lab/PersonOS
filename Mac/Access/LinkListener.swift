import Foundation
import CryptoKit
import Network

/// Admission and revocation are serialized with the desktop lock and the approval queue.
/// Closing a listener also cancels in-flight client operations.
@MainActor final class LinkListener {
    typealias Handler = @MainActor (LinkCall) async throws -> LinkReply
    private let server: NWListener
    private let key: Data
    private var retired = false
    private var clients = [UUID: NWConnection]()
    private var waiting: CheckedContinuation<UInt16, Error>?
    var failed: (() -> Void)?

    init(link: LinkedMac? = nil, bindAddress: String? = nil) throws {
        let secret = link?.key ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        key = secret
        let parameters = LinkWire.parameters(secret)
        parameters.allowLocalEndpointReuse = true
        let port = link.flatMap { NWEndpoint.Port(rawValue: $0.port) } ?? .any
        if let bindAddress {
            guard let ip = IPv4Address(bindAddress) else { throw LinkFailure(String(localized: "主机地址无效。")) }
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: port)
            server = try NWListener(using: parameters)
        } else {
            server = try NWListener(using: parameters, on: port)
        }
    }

    func start(host: String, name: String, handler: @escaping Handler) async throws -> LinkedMac {
        try await serve(host: host, name: name, limit: LinkWire.maxRequest, lifetime: 15) { (call: LinkCall) -> LinkReply in
            do { return try await handler(call) }
            catch let error as LinkFailure { return LinkReply(error: error.reason) }
            catch { return LinkReply(error: String(localized: "Mac 未能完成操作，请稍后重试。")) }
        }
    }

    func serve<Request: Decodable & Sendable, Response: Encodable & Sendable>(
        host: String, name: String, limit: Int, lifetime: TimeInterval,
        handler: @escaping @MainActor (Request) async throws -> Response
    ) async throws -> LinkedMac {
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            server.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = self.server.port {
                            self.waiting?.resume(returning: port.rawValue)
                            self.waiting = nil
                        }
                    case .cancelled where self.retired: break
                    case .failed, .cancelled:
                        let live = self.waiting == nil
                        self.stop()
                        if live, case .failed = state { self.failed?() }
                    default: break
                    }
                }
            }
            self.server.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, !self.retired, self.clients.count < 8, case .ready = self.server.state else {
                        connection.cancel()
                        return
                    }
                    let id = UUID()
                    self.clients[id] = connection
                    defer {
                        self.clients[id] = nil
                        connection.cancel()
                    }
                    do {
                        try await LinkWire.start(connection, lifetime: lifetime)
                        let call: Request = try await LinkWire.receive(over: connection, limit: limit)
                        guard self.clients[id] != nil else { return }
                        let reply = try await handler(call)
                        guard self.clients[id] != nil else { return }
                        try await LinkWire.send(reply, over: connection, isReply: true)
                    } catch {
                        // Malformed, unauthenticated and disconnected peers receive nothing.
                    }
                }
            }
            server.start(queue: .main)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if self?.waiting != nil { self?.stop() }
            }
        }
        let link = LinkedMac(name: name, host: host, port: port, key: key)
        guard link.valid else { stop(); throw LinkFailure(String(localized: "请检查 Mac 的本地主机名。")) }
        return link
    }

    /// Let the final authenticated RPC send its receipt after consuming a code or revoking a phone.
    func retire() {
        retired = true
        server.cancel()
    }

    func stop() {
        waiting?.resume(throwing: LinkFailure(String(localized: "无法启动设备连接。")))
        waiting = nil
        server.cancel()
        cancelClients()
    }

    func cancelClients() {
        for client in clients.values { client.cancel() }
        clients.removeAll()
    }
}

extension LinkedMac {
    func invitation() throws -> String {
        "personos-link:1:" + (try JSONEncoder().encode(self)).base64EncodedString()
    }
}
