import Foundation
import Network
import Security

struct LinkedItem: Codable, Identifiable, Hashable, Sendable {
    let id, kind, title, text, source: String
    let created: Double
    // Populated only for the owner's paired phone. AI requests and receipts omit these fields.
    var originalURL: String?
    var ownerTags: [String]?
    var speakerNames: [String: String]?
    var durationSeconds: Double?

    var displayTitle: String {
        !title.isEmpty ? title : (source.isEmpty ? String(localized: "无标题") : source)
    }

    // Keep receipts stable when the system language changes.
    var receiptTitle: String { !title.isEmpty ? title : (source.isEmpty ? "无标题" : source) }

    /// Compact review only. Expanded review and delivery always use the unmodified text.
    var preview: String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heading.isEmpty, body.hasPrefix(heading) else { return body }
        let rest = body.dropFirst(heading.count)
        guard rest.first?.isWhitespace != false else { return body }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct LinkedRequest: Codable, Identifiable, Sendable {
    let id, client, purpose, query, scope: String
    let expires: Double
    let items: [LinkedItem]
    var identity: String?
    var limit: Int?
    var signedApplication: String?

    func selectionSummary(_ ids: Set<String>) -> String {
        guard !ids.isEmpty else { return String(localized: "共 \(items.count.formatted()) 条，勾选后仅允许本次读取") }
        let count = items.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.text.count }
        return String(localized: "已选 \(ids.count.formatted())/\(items.count.formatted()) 条 · 正文 \(count.formatted()) 字")
    }
}

struct LinkedAudit: Codable, Identifiable, Sendable {
    let id, client, purpose, query, scope, device, outcome: String
    let created: Double
    let titles: [String]
    // Absent on receipts written before itemized review.
    var candidates: Int?
    var characters: Int?
    var canReview: Bool?
    var identity: String?
    var grantID: String?
    var expires: Double?
    var signedApplication: String?

    // Outcome values are part of the receipt format. Only localize their presentation.
    static func outcomeLabel(_ value: String) -> String {
        switch value {
        case "已允许": String(localized: "已允许")
        case "自动允许": String(localized: "自动允许")
        case "已拒绝": String(localized: "已拒绝")
        case "已撤销": String(localized: "已撤销")
        case "已领取": String(localized: "已领取")
        case "已取消": String(localized: "已取消")
        case "已断开": String(localized: "已断开")
        case "已超时": String(localized: "已超时")
        case "未交付": String(localized: "未交付")
        case "已告知无结果": String(localized: "已告知无结果")
        default: value
        }
    }

    var resultLabel: String {
        let label = Self.outcomeLabel(outcome)
        if (outcome == "已允许" || outcome == "自动允许"), let candidates {
            return String(localized: "\(label) \(titles.count.formatted())/\(candidates.formatted()) 条")
        }
        if outcome == "已领取" { return String(localized: "已领取 \(titles.count.formatted()) 条") }
        return label
    }

    func matches(term: String, outcome filter: String) -> Bool {
        guard filter.isEmpty || outcome == filter else { return false }
        return term.isEmpty || ([client, purpose, query, device, outcome, identity ?? "", grantID ?? ""] + titles)
            .contains { $0.localizedStandardContains(term) }
    }
}

/// A two-minute request shown by the joining Mac. Never contains the permanent credential.
struct ComputerRequest: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let expires: Date
    let secret: Data
    let port: UInt16
    static let prefix = "personos-mac:1:"

    var code: String { Self.prefix + ((try? JSONEncoder().encode(self).base64EncodedString()) ?? "") }

    static func parse(_ raw: String) throws -> ComputerRequest {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.utf8.count <= 1024, code.hasPrefix(prefix),
              let data = Data(base64Encoded: String(code.dropFirst(prefix.count))),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.secret.count == 32, value.port >= 49152, value.expires > Date(),
              value.expires.timeIntervalSinceNow <= 150, (1...100).contains(value.name.utf8.count),
              value.name.unicodeScalars.allSatisfy({ !$0.properties.isBidiControl && !CharacterSet.controlCharacters.contains($0) })
        else { throw LinkFailure(String(localized: "配对请求无效或已过期，请在新 Mac 上重新生成。")) }
        return value
    }
}

struct LinkCall: Codable, Sendable {
    enum Action: String, Codable, Sendable { case pair, linkComputer, health, journalPhoto, list, pending, decide, save, journal, disconnect, tags, history, reportEmpty, review, grants, revokeGrant, requestIDs }
    let action: Action
    var directTransfer: Bool { action == .health || action == .journalPhoto || photo != nil }
    var scope: String?
    var query: String?
    var limit: Int?
    var offset: Int?
    var id: String?
    var allowed: [String]?
    var text: String?
    var created: Double?
    var position: Int?
    var includeReader: Bool?
    var photo: PhotoRequest?
    var health: HealthPiece?
    var healthProgress: HealthSyncProgress?
    var journal: JournalChange?
    var afterVersion: Int64?
}

struct LinkReply: Codable, Sendable {
    var link: LinkedMac?
    var items: [LinkedItem]?
    var cardJSON: String?
    var requests: [LinkedRequest]?
    var history: [LinkedAudit]?
    var tags: [String]?
    var error: String?
    var grants: [LinkedGrant]?
    var requestIDs: [String]?
    var photo: PhotoReceipt?
    var healthGeneration: UUID?
    var received: Int?
    var journals: [JournalChange]?
    var relay: LinkRelay?
}

struct LinkFailure: LocalizedError, Sendable {
    let reason: String
    var errorDescription: String? { reason }
    init(_ message: String = String(localized: "无法连接 Mac，请检查网络并确认 Mac 上的 PersonOS 已解锁。")) {
        reason = message
    }
}

/// Do not pay a full connection timeout on every tap while away. Retry the direct route
/// within a few seconds. Hints disappear with the unlocked session and are never synced.
private final class DirectRetry: @unchecked Sendable {
    private let lock = NSLock()
    private var failed: [String: ContinuousClock.Instant] = [:]

    func shouldTry(_ address: String) -> Bool {
        lock.withLock { failed[address].map { $0.duration(to: .now) >= .seconds(8) } ?? true }
    }

    func record(_ address: String, connected: Bool) {
        lock.withLock { failed[address] = connected ? nil : .now }
    }
}

/// A short-lived pairing endpoint exchanges a single-use QR credential for a different,
/// device-only credential. Only the latter belongs in the phone's Keychain.
struct LinkedMac: Codable, Sendable {
    let name, host: String
    let port: UInt16
    let key: Data
    var relay: LinkRelay?
    var privateHost: String?
    private let retry = DirectRetry()
    private enum CodingKeys: String, CodingKey { case name, host, port, key, relay, privateHost }

    static func acceptsPrivateHost(_ address: String) -> Bool {
        let pieces = address.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = pieces.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map({ String($0) }).joined(separator: ".") == address else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 100 && (64...127).contains(bytes[1]))
    }

    static func pair(code: String) async throws -> LinkedMac {
        let prefix = "personos-link:1:"
        guard code.hasPrefix(prefix), code.utf8.count <= 2048,
              let data = Data(base64Encoded: String(code.dropFirst(prefix.count))),
              let invitation = try? JSONDecoder().decode(Self.self, from: data), invitation.valid,
              invitation.relay == nil, invitation.privateHost == nil else {
            throw LinkFailure(String(localized: "请扫描 PersonOS 在 Mac 上显示的配对码。"))
        }
        guard let link = try await invitation.call(.init(action: .pair)).link, link.valid,
              link.privateHost == nil, link.relay == nil, invitation.host == link.host, invitation.key != link.key else {
            throw LinkFailure(String(localized: "配对码已失效，请在 Mac 上重新生成。"))
        }
        return link
    }

    var valid: Bool {
        let label = host.lowercased()
        return privateHost.map(Self.acceptsPrivateHost) != false && relay?.valid != false && key.count == 32 && port > 1023 && name.utf8.count <= 512 &&
            (label == "127.0.0.1" || label.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,62}\.local/#) != nil)
    }

    func linkComputer(_ code: String, rights: [String]) async throws {
        _ = try await call(.init(action: .linkComputer, allowed: rights, text: code))
    }

    func list(scope: String = "all", query: String = "", limit: Int = 40, offset: Int = 0) async throws -> [LinkedItem] {
        guard let items = try await call(.init(action: .list, scope: scope, query: query, limit: limit, offset: offset)).items
        else { throw LinkFailure() }
        return items
    }
    /// A paired owner's reader is independent of AI requests and their excerpt limits.
    func knowledgeShelf(limit: Int) async throws -> LinkReply {
        let reply = try await call(.init(action: .list, scope: "knowledge", query: "", limit: limit,
                                         offset: 0, includeReader: true))
        guard reply.cardJSON != nil || reply.items != nil else { throw LinkFailure() }
        return reply
    }
    func tags() async throws -> [String] {
        guard let tags = try await call(.init(action: .tags)).tags else { throw LinkFailure() }
        return tags
    }
    func history() async throws -> [LinkedAudit] {
        guard let events = try await call(.init(action: .history)).history else { throw LinkFailure() }
        return events
    }
    func pending() async throws -> [LinkedRequest] {
        guard let requests = try await call(.init(action: .pending)).requests else { throw LinkFailure() }
        return requests
    }
    func decide(id: String, allowed: [String]) async throws {
        _ = try await call(.init(action: .decide, id: id, allowed: allowed))
    }
    func reportEmpty(id: String) async throws {
        _ = try await call(.init(action: .reportEmpty, id: id))
    }
    func review(receipt: String, position: Int) async throws -> LinkedItem {
        let reply = try await call(.init(action: .review, id: receipt, position: position))
        guard let items = reply.items, items.count == 1 else { throw LinkFailure(String(localized: "无法核对这份摘录。")) }
        return items[0]
    }
    func healthDestination(progress: HealthSyncProgress? = nil) async throws -> UUID {
        guard let id = try await call(.init(action: .health, healthProgress: progress)).healthGeneration else { throw LinkFailure() }
        return id
    }

    func sendHealth(_ delta: HealthDelta, generation: UUID, progress: HealthSyncProgress? = nil) async throws {
        for piece in try HealthPiece.encode(delta, generation: generation) {
            try Task.checkCancellation()
            let reply = try await call(.init(action: .health, health: piece, healthProgress: progress))
            guard reply.healthGeneration == generation, reply.received == piece.offset + piece.bytes.count else {
                throw LinkFailure(String(localized: "Mac 未确认健康记录。"))
            }
        }
    }

    func journalChanges(after version: Int64) async throws -> [JournalChange] {
        guard let page = try await call(.init(action: .journal, afterVersion: version)).journals,
              page.count <= JournalChange.pageSize else { throw LinkFailure() }
        return page
    }

    func putJournal(_ change: JournalChange) async throws -> JournalChange {
        guard let rows = try await call(.init(action: .journal, journal: change)).journals,
              rows.count == 1, let row = rows.first, row.id == change.id else { throw LinkFailure() }
        return row
    }

    func save(id: UUID, text: String, created: Double) async throws {
        _ = try await call(.init(action: .save, id: id.uuidString, text: text, created: created))
    }
    func disconnect() async throws { _ = try await call(.init(action: .disconnect)) }

    func grants() async throws -> [LinkedGrant] {
        guard let result = try await call(.init(action: .grants)).grants else { throw LinkFailure() }
        return result
    }
    func revokeGrant(id: String) async throws {
        _ = try await call(.init(action: .revokeGrant, id: id))
    }
    func requestIDs() async throws -> [String] {
        guard let result = try await call(.init(action: .requestIDs)).requestIDs else { throw LinkFailure() }
        return result
    }
    func updatePush(token: String?, sandbox: Bool) async throws {
        guard let relay else { throw LinkFailure(String(localized: "请先在 Mac 上开启跨网络连接。")) }
        try await RelayClient(relay, key: key).updatePush(token: token, sandbox: sandbox)
    }

    func status() async throws -> (requests: [LinkedRequest], relay: LinkRelay?, remote: Bool, viaPrivateHost: Bool) {
        let (reply, route) = try await route(.init(action: .pending))
        guard let requests = reply.requests, reply.relay?.valid != false else { throw LinkFailure() }
        return (requests, route == .relay ? relay : reply.relay, route == .relay, route == .privateNetwork)
    }

    func photoRequest(_ photo: PhotoRequest) async throws -> LinkReply {
        try await call(.init(action: .journalPhoto, photo: photo))
    }

    private func call(_ request: LinkCall) async throws -> LinkReply {
        try await route(request).0
    }

    private enum Route { case local, privateNetwork, relay }

    /// Only switch transports before sending. A lost acknowledgement must never repeat a decision.
    private func route(_ request: LinkCall) async throws -> (LinkReply, Route) {
        guard valid, let port = NWEndpoint.Port(rawValue: port) else { throw LinkFailure() }
        let fastFallback = privateHost != nil || relay != nil
        if request.directTransfer || !fastFallback || retry.shouldTry(host),
           let result = try await direct(request, host: host, port: port, timeout: fastFallback ? 1.2 : request.directTransfer ? 5 : 15) {
            return (result, .local)
        }
        if let privateHost, request.directTransfer || relay == nil || retry.shouldTry(privateHost),
           let result = try await direct(request, host: privateHost, port: port,
                                                           timeout: relay == nil ? 6 : 2) {
            return (result, .privateNetwork)
        }
        try Task.checkCancellation()
        guard let relay, request.action != .pair, !request.directTransfer else { throw LinkFailure() }
        let reply = try await RelayClient(relay, key: key).call(request)
        if let message = reply.error { throw LinkFailure(message) }
        return (reply, .relay)
    }

    private func direct(_ request: LinkCall, host: String, port: NWEndpoint.Port,
                        timeout: TimeInterval) async throws -> LinkReply? {
        let connection = NWConnection(host: .init(host), port: port, using: LinkWire.parameters(key))
        return try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try Task.checkCancellation()
            do {
                try await LinkWire.start(connection, timeout: timeout)
            } catch {
                try Task.checkCancellation()
                retry.record(host, connected: false)
                return nil
            }
            retry.record(host, connected: true)
            // A lost network path after TLS setup must not strand the health worker.
            let deadline = request.directTransfer ? Task<Void, Never> {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                connection.cancel()
            } : nil
            defer { deadline?.cancel() }
            try Task.checkCancellation()
            do {
                try await LinkWire.send(request, over: connection)
                let reply: LinkReply = try await LinkWire.receive(over: connection, limit: LinkWire.maxReply)
                if let message = reply.error { throw LinkFailure(message) }
                return reply
            } catch let error as LinkFailure { throw error }
            catch { throw LinkFailure() }
        } onCancel: { connection.cancel() }
    }
}

/// One length-delimited request per mutually authenticated TLS connection.
/// No cleartext transport, certificate fallback, or session tickets.
enum LinkWire {
    static let maxRequest = 128 * 1024
    static let maxReply = 10 * 1024 * 1024
    private static let queue = DispatchQueue(label: "com.personos.link")
    private static let pskGCM = tls_ciphersuite_t(rawValue: 0x00a8)! // TLS_PSK_WITH_AES_128_GCM_SHA256

    static func parameters(_ key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let identity = Data("PersonOS-v1".utf8)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_add_pre_shared_key(options,
            key.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData },
            identity.withUnsafeBytes { DispatchData(bytes: $0) as __DispatchData })
        sec_protocol_options_append_tls_ciphersuite(options, pskGCM)
        return NWParameters(tls: tls)
    }

    /// State changes and the timeout run on the same serial queue. A cancelled connection can
    /// still deliver its final callback, so consume the continuation just once.
    private final class Handshake: @unchecked Sendable {
        var waiting: CheckedContinuation<Void, Error>?
        init(_ waiting: CheckedContinuation<Void, Error>) { self.waiting = waiting }
    }

    static func start(_ connection: NWConnection, timeout interval: TimeInterval = 15, lifetime: TimeInterval = 15) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let handshake = Handshake(continuation)
            let timeout = DispatchWorkItem {
                let waiting = handshake.waiting
                handshake.waiting = nil
                waiting?.resume(throwing: LinkFailure())
            }
            queue.asyncAfter(deadline: .now() + interval, execute: timeout)
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .ready, .failed, .cancelled, .waiting:
                    guard let continuation = handshake.waiting else { return }
                    handshake.waiting = nil
                    timeout.cancel()
                    if case .ready = state, let connection, let tls = connection.metadata(definition: NWProtocolTLS.definition)
                        as? NWProtocolTLS.Metadata,
                       sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata) == pskGCM {
                        queue.asyncAfter(deadline: .now() + lifetime) { [weak connection] in connection?.cancel() }
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: LinkFailure())
                    }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    static func send<T: Encodable>(_ value: T, over connection: NWConnection, isReply: Bool = false) async throws {
        let body = try JSONEncoder().encode(value)
        guard body.count <= maxReply else { throw LinkFailure(String(localized: "内容过长，请缩小范围。")) }
        var length = UInt32(body.count).bigEndian
        let packet = withUnsafeBytes(of: &length) { Data($0) } + body
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: packet, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
        // contentProcessed only means the local stack accepted the bytes. For large replies
        // let the reader close this one-request connection once it has the complete frame.
        guard isReply, body.count > maxRequest else { return }
        let timeout = DispatchWorkItem { [weak connection] in connection?.cancel() }
        queue.asyncAfter(deadline: .now() + 8, execute: timeout)
        defer { timeout.cancel() }
        await withCheckedContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in done.resume() }
        }
    }

    private struct IncompleteFrame: Error {}

    static func isInterruption(_ error: Error) -> Bool {
        if error is IncompleteFrame { return true }
        guard let error = error as? NWError else { return false }
        switch error {
        case .posix(let code):
            return [.ECONNRESET, .ECONNABORTED, .EPIPE, .ENOTCONN, .ETIMEDOUT, .ENETDOWN, .ENETRESET].contains(code)
        case .tls(let status): return status == errSSLClosedAbort || status == errSSLClosedGraceful
        default: return false
        }
    }

    static func receive<T: Decodable>(over connection: NWConnection, limit: Int) async throws -> T {
        func read(_ count: Int) async throws -> Data {
            var result = Data()
            result.reserveCapacity(count)
            while result.count < count {
                try Task.checkCancellation()
                let remaining = count - result.count
                let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                    connection.receive(minimumIncompleteLength: min(remaining, 64 * 1024), maximumLength: remaining) {
                        data, _, complete, error in
                        if let data, !data.isEmpty, data.count == remaining || (!complete && error == nil) {
                            continuation.resume(returning: data)
                        } else if let error { continuation.resume(throwing: error) }
                        else { continuation.resume(throwing: IncompleteFrame()) }
                    }
                }
                result.append(chunk)
            }
            return result
        }
        let length = try await read(4).reduce(0) { $0 * 256 + Int($1) }
        guard (1...limit).contains(length) else { throw LinkFailure() }
        return try await JSONDecoder().decode(T.self, from: read(length))
    }
}
