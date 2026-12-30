import CryptoKit
import Foundation
import Network

enum PersonalHostRight: String, Codable, CaseIterable, Sendable {
    case browse, collect
    // Decode stored pairings without treating the retired right as a browsing grant.
    case retired = "provider"
    static let allCases: [Self] = [.browse, .collect]
    var title: String {
        switch self {
        case .browse: String(localized: "浏览与搜索资料")
        case .collect: String(localized: "同步 AI 会话及另行授权的来源")
        case .retired: String(localized: "已停用")
        }
    }
}

struct PersonalHostPeer: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let port: UInt16
    let key: Data
    let rights: Set<PersonalHostRight>
    var address = ""
    var sources = Set<LocalAgent>()
    var mcp = false
    // The receiver grants uploads separately from session collection. Only the
    // sender keeps approved root identities, in its local configuration vault.
    // Host-owned. Old peer records decode as denied. Never inferred from upload, browse or provider.
    var readsLibrary: Bool?
    var acceptsFiles: Bool?
    var folderApprovals: [String: String]?
    var newSessionsOnly: Set<LocalAgent>?
    var acceptsConnections: Bool?
    var connectionApprovals: [String: String]?
    // Host-owned, optional so pre-clip grants stay closed after an upgrade.
    var acceptsClips: Bool?
    var acceptsClipRemovals: Bool?
    // Sender-only. Always cleared on join, even if present in a reply.
    var clipApproval: String?
    var clipScope: PersonalHostClipScope?
    // Receiver grants and local publishing choices are never exchanged at pairing.
    var acceptedSources: Set<PersonalHostSource>?
    var sourceSelections: [PersonalHostSource: PersonalHostSourceSelection]?

    func call(_ request: PersonalHostCall) async throws -> PersonalHostReply {
        try await PersonalHostWire.call(request, address: address, port: port, key: key)
    }
}

enum PersonalHostCall: Codable, Sendable {
    case join(UUID)
    case status
    case library(LibraryRequest)
    case handoff(AgentHandoffRead)
    case context(scope: String, term: String, limit: Int, context: AgentContext)
    case page(scope: String, term: String, offset: Int, limit: Int, literalOnly: Bool? = nil)
    case upload(PersonalHostTranscript)
    case folder(PersonalHostFolderPacket)
    case connection(PersonalHostConnectionPacket)
    case clip(PersonalHostClipPacket)
    case withdrawClip(PersonalHostClipRemoval)
    case source(PersonalHostSourcePacket)
    case leave

    var timeout: TimeInterval {
        switch self {
        case .library(.search), .library(.review), .library(.item): 90
        case .source: 90
        case .library(.block), .upload, .folder, .connection, .clip, .withdrawClip: 45
        default: 18
        }
    }
}

struct PersonalHostReply: Codable, Sendable {
    var wire = 1
    var joined: PersonalHostPeer?
    var name: String?
    var items: [LinkedItem]?
    var handoffs: [LinkedItem]?
    // Nil means a legacy host that cannot attest which excerpts allow a repeat read.
    var oneTimeIDs: Set<String>?
    var library: LibraryResult?
    var receipt: PersonalHostReceipt?
    // A missing field is unknown. Only the authenticated host can attest
    // these grants. Delivery and browsing are independent.
    var acceptsSessions: Bool?
    var allowsBrowsing: Bool?
    var readsLibrary: Bool?
    var acceptsFiles: Bool?
    var acceptsConnections: Bool?
    var fileReceipt: PersonalHostFolderReceipt?
    var acceptsClips: Bool?
    var acceptsClipRemovals: Bool?
    var clipReceipt: PersonalHostClipReceipt?
    var acceptedSources: Set<PersonalHostSource>?
    var sourceReceipt: PersonalHostSourceReceipt?
    var error: String?
}

enum PersonalHostWire {
    static let incompatible = String(localized: "请更新两端的 PersonOS。")
    static func secret() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func accepts(_ address: String) -> Bool {
        guard address.utf8.count <= 253 else { return false }
        if address.lowercased().hasSuffix(".ts.net") {
            let labels = address.split(separator: ".", omittingEmptySubsequences: false)
            return labels.count >= 4 && labels.allSatisfy { label in
                label.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9-]{0,62}/#) != nil && !label.hasSuffix("-")
            }
        }
        return address == "127.0.0.1" || LinkedMac.acceptsPrivateHost(address)
            || address.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9-]{0,62}\.local/#) != nil
    }

    static func call(_ request: PersonalHostCall, address: String, port: UInt16, key: Data) async throws -> PersonalHostReply {
        guard accepts(address), key.count == 32, port > 1023, let port = NWEndpoint.Port(rawValue: port)
        else { throw LinkFailure(String(localized: "请使用主机的局域网名称或专网 IPv4 地址。")) }
        let reply: PersonalHostReply
        do {
            do {
                reply = try await exchange(request, address: address, port: port, key: key)
            } catch {
                try Task.checkCancellation()
                // Retry exactly once with the original revision, part and offset. A new
                // authenticated request also rechecks the current grant on the host.
                guard LinkWire.isInterruption(error) else { throw error }
                switch request {
                case .library(.block), .source: break
                default: throw error
                }
                try await Task.sleep(for: .milliseconds(150))
                reply = try await exchange(request, address: address, port: port, key: key)
            }
        } catch {
            try Task.checkCancellation()
            throw LinkFailure(String(localized: "未连上主机，请检查地址、网络和主机上的授权。"))
        }
        try Task.checkCancellation()
        guard reply.wire == 1 else { throw LinkFailure(incompatible) }
        if let error = reply.error { throw LinkFailure(error) }
        return reply
    }

    private static func exchange(_ request: PersonalHostCall, address: String, port: NWEndpoint.Port, key: Data) async throws -> PersonalHostReply {
        let parameters = LinkWire.parameters(key)
        // Direct private-network RPC. A system HTTP proxy cannot negotiate the device PSK.
        parameters.preferNoProxies = true
        let connection = NWConnection(host: .init(address), port: port, using: parameters)
        return try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try Task.checkCancellation()
            try await LinkWire.start(connection, timeout: 4, lifetime: request.timeout)
            try await LinkWire.send(request, over: connection)
            return try await LinkWire.receive(over: connection, limit: LinkWire.maxReply)
        } onCancel: { connection.cancel() }
    }
}

extension LinkListener {
    @MainActor func startPersonalHost(_ body: @escaping @MainActor (PersonalHostCall) async throws -> PersonalHostReply) async throws -> UInt16 {
        let endpoint = try await serve(host: "127.0.0.1", name: "PersonOS", limit: LinkWire.maxReply,
                                       lifetime: 105) { (request: PersonalHostCall) -> PersonalHostReply in
            do { return try await body(request) }
            catch let error as LinkFailure { return PersonalHostReply(error: error.reason) }
            catch { return PersonalHostReply(error: String(localized: "主机未能完成本次操作，请在主机查看同步状态。")) }
        }
        return endpoint.port
    }
}
