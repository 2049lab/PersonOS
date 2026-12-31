import CryptoKit
import Foundation
import Security

/// Accept the HTTPS form of Copy Private Link only. Sharing links, secret references,
/// custom schemes and extra query parameters must never reach the Keychain or Launch Services.
struct PrivateItemReference: Sendable, Equatable, CustomStringConvertible {
    fileprivate let privateLink: String
    fileprivate let identity: String
    let destination: URL
    var description: String { "<private item>" }

    init?(_ pasted: String) {
        guard pasted.utf8.count <= 512 else { return nil }
        let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let domains = ["1password.com", "1password.ca", "1password.eu"]
        let parts = text.split(separator: "?", omittingEmptySubsequences: false)
        guard parts.count == 2, domains.contains(where: { parts[0] == "https://start.\($0)/open/i" }) else { return nil }
        var fields = [String: String]()
        for pair in parts[1].split(separator: "&", omittingEmptySubsequences: false) {
            let entry = pair.split(separator: "=", omittingEmptySubsequences: false)
            guard entry.count == 2 else { return nil }
            let key = String(entry[0]), value = String(entry[1])
            guard fields[key] == nil else { return nil }
            switch key {
            case "a", "v", "i":
                guard value.range(of: #"^[a-zA-Z0-9]{26}$"#, options: .regularExpression) != nil else { return nil }
            case "h":
                let host = value.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
                guard host.count == 2, domains.contains(String(host[1])),
                      host[0].range(of: #"^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$"#,
                                    options: .regularExpression) != nil else { return nil }
            default: return nil
            }
            fields[key] = value
        }
        guard let account = fields["a"], let vault = fields["v"], let item = fields["i"] else { return nil }
        identity = "a=\(account)&v=\(vault)&i=\(item)"
        let query = identity + (fields["h"].map { "&h=" + $0 } ?? "")
        guard let url = URL(string: "onepassword://open/i?" + query) else { return nil }
        destination = url
        privateLink = parts[0] + "?" + query
    }
}

enum PrivateItemLinksError: Error {
    case alias, duplicate, keychain, unavailable
}

/// Store only the two user-supplied values inside kSecValueData. Never put an alias,
/// URL, library path or item ID in the Keychain's searchable attributes.
struct PrivateItemLink: Sendable, Equatable, Identifiable, CustomStringConvertible {
    let alias: String
    let reference: PrivateItemReference
    // SwiftUI may log duplicate view IDs. Keep both user-supplied values out of them.
    var id: SHA256.Digest { SHA256.hash(data: Data(reference.identity.utf8)) }
    var description: String { "<private link>" }

    init(alias: String, reference: PrivateItemReference) throws {
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 48, name.utf8.count <= 192,
              !name.contains("://"), name.rangeOfCharacter(from: .controlCharacters) == nil,
              name.rangeOfCharacter(from: .newlines) == nil else { throw PrivateItemLinksError.alias }
        self.alias = name
        self.reference = reference
    }
}

protocol PrivateItemPersistence: Sendable {
    func read() throws -> Data?
    func write(_ data: Data?) throws
}

struct PrivateItemKeychain: PrivateItemPersistence {
    let namespace: String
    let service: String

    init(bundle: String, library: URL, service: String = "com.personos.local.private-item-links.v1") {
        self.service = service
        let scope = bundle + "\u{0}" + library.standardizedFileURL.path
        namespace = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: namespace,
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PrivateItemLinksError.keychain }
        return data
    }

    func write(_ data: Data?) throws {
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PrivateItemLinksError.keychain }
            return
        }
        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query
            entry[kSecValueData as String] = data
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PrivateItemLinksError.keychain }
    }
}

/// Serialize read/modify/write across sheets without caching private links.
actor PrivateItemLinks {
    private struct Stored: Codable {
        let alias: String
        let link: String
    }

    private let storage: any PrivateItemPersistence
    init(storage: any PrivateItemPersistence) { self.storage = storage }

    func load() throws -> [PrivateItemLink] {
        try Task.checkCancellation()
        guard let data = try storage.read() else { return [] }
        guard let rows = try? JSONDecoder().decode([Stored].self, from: data) else { throw PrivateItemLinksError.keychain }
        var identifiers = Set<PrivateItemLink.ID>()
        return try rows.map { row in
            guard let reference = PrivateItemReference(row.link),
                  let item = try? PrivateItemLink(alias: row.alias, reference: reference),
                  identifiers.insert(item.id).inserted
            else { throw PrivateItemLinksError.keychain }
            return item
        }
    }

    func add(_ item: PrivateItemLink) throws -> [PrivateItemLink] {
        let items = try load()
        guard !items.contains(where: {
            $0.alias.caseInsensitiveCompare(item.alias) == .orderedSame || $0.reference.identity == item.reference.identity
        }) else { throw PrivateItemLinksError.duplicate }
        return try save(items + [item])
    }

    func remove(_ item: PrivateItemLink) throws -> [PrivateItemLink] {
        let items = try load()
        guard items.contains(item) else { return items }
        return try save(items.filter { $0 != item })
    }

    private func save(_ items: [PrivateItemLink]) throws -> [PrivateItemLink] {
        try Task.checkCancellation()
        let rows = items.map { Stored(alias: $0.alias, link: $0.reference.privateLink) }
        try storage.write(rows.isEmpty ? nil : JSONEncoder().encode(rows))
        return items
    }
}

/// Check the vendor's signature before sending a private reference to the desktop app.
/// See support.1password.com/deploy-1password and support.1password.com/verify-download.
enum PrivateItemApplication {
    static let bundle = "com.1password.1password"
    static let policy = """
        anchor apple generic and identifier "\(bundle)" and certificate leaf[subject.OU] = "2BUA8C4S2C" \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """

    static func verified(_ url: URL) -> Bool {
        var code: SecStaticCode?, requirement: SecRequirement?
        guard url.isFileURL, url.pathExtension == "app",
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
