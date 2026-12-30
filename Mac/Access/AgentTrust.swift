import CryptoKit
import Foundation
import Security

struct AgentProof: Codable, Sendable {
    let id: String
    let signature: Data
}

/// The owner assigns this name. The connector's self-reported label is independent.
struct AgentIdentity: Codable, Identifiable, Equatable, Sendable {
    let id, name: String
    var label: String { name + " · " + String(id.prefix(8)) }
    var variable: String { "PERSONOS_\(id.prefix(8))_TOKEN" }
}

/// The keychain contains identity keys only. Reading permissions never survive
/// locking, quitting or disabling local requests.
@MainActor final class AgentVault {
    private struct Entry: Codable {
        let identity: AgentIdentity
        let key: Data
    }
    private let isolated = ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.personos.local.agents",
        kSecAttrAccount as String: "request-credentials-v1"
    ]
    private var entries = [Entry]()
    var identities: [AgentIdentity] { entries.map(\.identity) }
    func load() throws {
        guard !isolated else { return }
        var attributes = query
        attributes[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &value)
        if status == errSecItemNotFound { entries = []; return }
        guard status == errSecSuccess, let data = value as? Data,
              let decoded = try? JSONDecoder().decode([Entry].self, from: data),
              decoded.allSatisfy({ $0.key.count == 32 && UUID(uuidString: $0.identity.id)?.uuidString == $0.identity.id }) else {
            entries = []
            throw LinkFailure(String(localized: "无法读取 AI 凭据，请检查钥匙串。"))
        }
        entries = decoded
    }

    private func write(_ next: [Entry]) throws {
        if !isolated {
            let values = [kSecValueData as String: try JSONEncoder().encode(next)]
            var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw LinkFailure(String(localized: "无法更新 AI 凭据，请检查钥匙串。")) }
        }
        entries = next
    }

    func create(name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.unicodeScalars.count <= 40,
              AgentQuery(client: name, purpose: "登记", query: "", scope: "note", limit: 1).valid else {
            throw LinkFailure(String(localized: "名称应为 1 至 40 个可见字符。"))
        }
        try load()
        guard !entries.contains(where: { $0.identity.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { throw LinkFailure(String(localized: "请使用不同的凭据名称。")) }
        let id = UUID().uuidString
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try write(entries + [Entry(identity: AgentIdentity(id: id, name: name), key: key)])
        return id + "." + key.base64EncodedString()
    }

    func remove(id: String) throws {
        try load()
        try write(entries.filter { $0.identity.id != id })
    }

    func verify(_ query: AgentQuery, challenge: String, pid: Int32) -> AgentIdentity? {
        guard pid > 0, let proof = query.authentication, proof.signature.count == 32,
              let credential = entries.first(where: { $0.identity.id == proof.id }) else { return nil }
        let message = (["PERSONOS-AUTH-1", challenge, String(pid), proof.id] + query.fields).joined(separator: "\n")
        guard HMAC<SHA256>.isValidAuthenticationCode(proof.signature, authenticating: Data(message.utf8),
                                                     using: SymmetricKey(data: credential.key)) else { return nil }
        return credential.identity
    }
}

extension AgentQuery {
    var eligibleForGrant: Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return valid && ["note", "web", "file", "audio", "session", "all"].contains(scope) && !term.isEmpty &&
            (!term.hasPrefix("#") && !term.hasPrefix("＃") || ContextTags.filter(term) != nil)
    }

    /// Bind all parameters byte-for-byte, including the purpose and the result limit.
    var fields: [String] {
        [client, purpose, query, scope, String(limit)] + (plugin.map { [$0.id] } ?? []) + (context?.fields ?? [])
    }
    var binding: Data { Data(fields.joined(separator: "\n").utf8) }
}

/// Minutes allowed for an explicit, verified Mac approval. One-time reads do not create a grant.
enum RepeatDuration: Int, CaseIterable {
    case five = 5, fifteen = 15, thirty = 30, hour = 60
    var title: String { self == .hour ? String(localized: "1 小时") : String(localized: "\(rawValue.formatted()) 分钟") }
}

/// Fixed excerpts only, including tag queries. Current visibility and content
/// are rechecked for every read. The grant retains no second copy of the text.
struct AgentGrant {
    let summary: LinkedGrant
    let owner, client: String
    let plugin: LocalAgent?
    private let binding: Data
    private let digests: [String: String]
    private let deadline: ContinuousClock.Instant

    init(identity: AgentIdentity, query: AgentQuery, selected: [LinkedItem], duration: Int) throws {
        guard query.eligibleForGrant, RepeatDuration(rawValue: duration) != nil, !selected.isEmpty, selected.count <= query.limit,
              !selected.contains(where: { $0.localSourceTitle != nil }), Set(selected.map(\.id)).count == selected.count else {
            throw LinkFailure(String(localized: "请选择原件并指定搜索词或标签路径，再设置限时授权。"))
        }
        owner = identity.id
        client = query.client
        plugin = query.plugin
        binding = query.binding
        digests = try Dictionary(uniqueKeysWithValues: selected.map { ($0.id, try AccessHistory.digest($0)) })
        let seconds = duration * 60
        deadline = .now.advanced(by: .seconds(seconds))
        summary = LinkedGrant(id: UUID().uuidString, identity: identity.label, purpose: query.purpose,
                              query: query.query, scope: query.scope, expires: Date().timeIntervalSince1970 + Double(seconds),
                              count: selected.count, limit: query.limit, tag: ContextTags.filter(query.query))
    }

    var active: Bool { active(at: Date(), instant: .now) }

    func active(at date: Date, instant: ContinuousClock.Instant) -> Bool {
        deadline > instant && summary.expires > date.timeIntervalSince1970
    }

    func matches(_ query: AgentQuery, identity: AgentIdentity) -> Bool {
        owner == identity.id && binding == query.binding && active
    }

    func verified(_ candidates: [LinkedItem]) throws -> [LinkedItem]? {
        let selected = candidates.filter { digests[$0.id] != nil }
        guard active, selected.count == digests.count, Set(selected.map(\.id)).count == selected.count else { return nil }
        for item in selected where try AccessHistory.digest(item) != digests[item.id] { return nil }
        return active ? selected : nil
    }
}
