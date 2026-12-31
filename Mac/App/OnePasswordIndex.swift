import CryptoKit
import Foundation

/// A local collection of private item shortcuts. Only the encrypted Keychain value
/// contains titles or identifiers. No archive, preferences, or search index is involved.
actor OnePasswordIndex {
    struct Entry: Identifiable, Sendable, Equatable, CustomStringConvertible {
        let accountID: String
        let vaultID: String
        let itemID: String
        let title: String

        var description: String { "<private item>" }

        var id: String {
            let key = [accountID, vaultID, itemID].joined(separator: "\u{0}")
            return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        var destination: URL {
            var link = URLComponents()
            link.scheme = "onepassword"
            link.host = "open"
            link.path = "/i"
            link.queryItems = [URLQueryItem(name: "a", value: accountID),
                               URLQueryItem(name: "v", value: vaultID),
                               URLQueryItem(name: "i", value: itemID)]
            // The authority and path are static and URLComponents escapes each query value.
            return link.url!
        }
    }

    enum Failure: Error { case invalid, tooLarge, damaged }

    static let service = "com.personos.local.onepassword-index.v1"
    private static let maxEntries = 2_000
    private static let maxBytes = 1_048_576
    private let storage: any PrivateItemPersistence

    init(bundle: String, library: URL) {
        storage = PrivateItemKeychain(bundle: bundle, library: library, service: Self.service)
    }

    init(storage: any PrivateItemPersistence) { self.storage = storage }

    func load() throws -> [Entry] {
        try Task.checkCancellation()
        guard let data = try storage.read() else { return [] }
        guard data.count <= Self.maxBytes,
              let rows = try? JSONDecoder().decode([[String: String]].self, from: data),
              rows.count <= Self.maxEntries else { throw Failure.damaged }
        let entries = try rows.map { row -> Entry in
            guard row.count == 4, let account = row["accountID"], let vault = row["vaultID"],
                  let item = row["itemID"], let title = row["title"] else { throw Failure.damaged }
            return Entry(accountID: account, vaultID: vault, itemID: item, title: title)
        }
        guard Self.valid(entries) else { throw Failure.damaged }
        return entries
    }

    func replace(account: String, vault: String, with entries: [Entry]) throws -> [Entry] {
        guard entries.count <= Self.maxEntries else { throw Failure.tooLarge }
        func belongs(_ item: Entry) -> Bool { item.accountID == account && item.vaultID == vault }
        guard Self.validID(account), Self.validID(vault), entries.allSatisfy(belongs),
              Self.valid(entries) else { throw Failure.invalid }
        var current = try load()
        let position = current.firstIndex(where: belongs) ?? current.endIndex
        current.removeAll(where: belongs)
        current.insert(contentsOf: entries, at: position)
        return try save(current)
    }

    func remove(_ item: Entry) throws -> [Entry] {
        guard Self.valid([item]) else { throw Failure.invalid }
        var current = try load()
        let id = item.id
        guard let index = current.firstIndex(where: { $0.id == id }) else { return current }
        current.remove(at: index)
        return try save(current)
    }

    /// Only an explicit disconnect can erase an unreadable index.
    func removeAll() throws {
        try Task.checkCancellation()
        try storage.write(nil)
    }

    private func save(_ entries: [Entry]) throws -> [Entry] {
        guard entries.count <= Self.maxEntries else { throw Failure.tooLarge }
        let data = try JSONEncoder().encode(entries.map {
            ["accountID": $0.accountID, "vaultID": $0.vaultID, "itemID": $0.itemID, "title": $0.title]
        })
        guard data.count <= Self.maxBytes else { throw Failure.tooLarge }
        try Task.checkCancellation()
        try storage.write(entries.isEmpty ? nil : data)
        return entries
    }

    private static func valid(_ entries: [Entry]) -> Bool {
        var seen = Set<String>()
        return entries.allSatisfy { entry in
            validID(entry.accountID) && validID(entry.vaultID) && validID(entry.itemID)
                && validTitle(entry.title) && seen.insert(entry.id).inserted
        }
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 26 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    private static func validTitle(_ value: String) -> Bool {
        guard value.utf8.count <= 4_096 else { return false }
        var visible = false
        for scalar in value.unicodeScalars {
            let properties = scalar.properties
            if properties.isBidiControl { return false }
            switch properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return false
            case .format where scalar.value != 0x200C && scalar.value != 0x200D: return false
            default: break
            }
            if !properties.isWhitespace && !properties.isDefaultIgnorableCodePoint { visible = true }
        }
        return visible
    }
}
