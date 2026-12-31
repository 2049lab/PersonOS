import Foundation

/// Only synthetic item metadata. The production Keychain adapter is never read or written.
@main enum OnePasswordIndexCheck {
    typealias Entry = OnePasswordIndex.Entry

    final class Memory: PrivateItemPersistence, @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        func read() -> Data? { lock.withLock { data } }
        func write(_ next: Data?) { lock.withLock { data = next } }
    }

    static func reject(_ reason: OnePasswordIndex.Failure, _ operation: () async throws -> [Entry]) async throws {
        do {
            _ = try await operation()
            preconditionFailure("The index accepted an unsafe operation")
        } catch let failure as OnePasswordIndex.Failure {
            precondition(failure == reason)
        }
    }

    static func main() async throws {
        let scope = URL(fileURLWithPath: "/fixture/library")
        let links = PrivateItemKeychain(bundle: "example", library: scope)
        let index = PrivateItemKeychain(bundle: "example", library: scope, service: OnePasswordIndex.service)
        let other = PrivateItemKeychain(bundle: "example", library: scope.appendingPathComponent("other"),
                                        service: OnePasswordIndex.service)
        precondition(links.service == "com.personos.local.private-item-links.v1")
        precondition(links.service != index.service && links.namespace == index.namespace && index.namespace != other.namespace)

        let account = "Ab" + String(repeating: "1", count: 24)
        let vault = "Bc" + String(repeating: "2", count: 24)
        let item = "Cd" + String(repeating: "3", count: 24)
        func entry(_ name: String, a: String = account, v: String = vault, i: String = item) -> Entry {
            Entry(accountID: a, vaultID: v, itemID: i, title: name)
        }
        let first = entry("Example 👩‍💻")
        let second = entry("Second", i: item.lowercased())
        let renamed = entry("Updated")
        let inOtherVault = entry("Example", v: vault.lowercased())
        let inOtherAccount = entry("Example", a: account.lowercased())
        precondition(first.id == renamed.id && first != renamed && first.id.count == 64)
        precondition(Set([first, second, inOtherVault, inOtherAccount].map(\.id)).count == 4)
        precondition(first.destination.absoluteString == "onepassword://open/i?a=\(account)&v=\(vault)&i=\(item)")
        precondition(!String(reflecting: first).contains(first.title) && !String(describing: first).contains(account))
        let memory = Memory()
        let store = OnePasswordIndex(storage: memory)
        let empty = try await store.load()
        precondition(empty.isEmpty && memory.read() == nil)
        let initial = try await store.replace(account: account, vault: vault, with: [first, second])
        precondition(initial == [first, second])
        let raw = try JSONDecoder().decode([[String: String]].self, from: memory.read()!)
        precondition(raw[0] == ["accountID": account, "vaultID": vault, "itemID": item, "title": first.title])
        let restored = try await OnePasswordIndex(storage: memory).load()
        precondition(restored == initial)

        let original = memory.read()
        for bad in [inOtherVault, inOtherAccount, entry("bad", i: "short"),
                    entry("bad", i: String(repeating: "A", count: 25) + "&"),
                    entry("bad", i: String(repeating: "é", count: 13)),
                    entry(""), entry(" \t "), entry("A\u{202e}B"), entry("A\u{2066}B"),
                    entry("A\u{200e}B"), entry("a\nb"), entry("a\u{0}b"), entry("\u{200d}"),
                    entry(String(repeating: "中", count: 1_366)),
                    entry(String(repeating: "x", count: 4_097))] {
            try await reject(.invalid) { try await store.replace(account: account, vault: vault, with: [bad]) }
        }
        try await reject(.invalid) { try await store.replace(account: "", vault: vault, with: []) }
        try await reject(.invalid) { try await store.replace(account: account, vault: vault + "&", with: []) }
        try await reject(.invalid) { try await store.replace(account: account, vault: vault, with: [first, renamed]) }
        precondition(original == memory.read())

        _ = try await store.replace(account: inOtherAccount.accountID, vault: vault, with: [inOtherAccount])
        _ = try await store.replace(account: account, vault: inOtherVault.vaultID, with: [inOtherVault])
        let changed = try await store.replace(account: account, vault: vault, with: [renamed, second])
        precondition(changed.count == 4 && changed.contains(renamed) && !changed.contains(first))
        let afterItem = try await store.remove(renamed)
        precondition(afterItem.count == 3 && afterItem.contains(second) && !afterItem.contains(renamed))
        let afterVault = try await store.replace(account: account, vault: vault, with: [])
        precondition(afterVault == [inOtherAccount, inOtherVault])
        try await store.removeAll()
        precondition(memory.read() == nil)

        async let addFirst = store.replace(account: account, vault: vault, with: [first])
        async let addOther = store.replace(account: inOtherAccount.accountID, vault: vault, with: [inOtherAccount])
        _ = try await (addFirst, addOther)
        let joined = try await store.load()
        precondition(joined.count == 2 && joined.contains(first) && joined.contains(inOtherAccount))
        _ = try await store.remove(first)
        let last = try await store.remove(inOtherAccount)
        precondition(last.isEmpty && memory.read() == nil)

        let boundary = entry(String(repeating: "x", count: 4_096))
        let accepted = try await store.replace(account: account, vault: vault, with: [boundary])
        precondition(accepted == [boundary])

        let entries = (0..<2_000).map { entry("Example", i: String(format: "%026d", $0)) }
        let full = try await store.replace(account: account, vault: vault, with: entries)
        precondition(full.count == 2_000)
        let snapshot = memory.read()
        try await reject(.tooLarge) {
            try await store.replace(account: account, vault: inOtherVault.vaultID, with: [inOtherVault])
        }
        let long = String(repeating: "x", count: 512)
        try await reject(.tooLarge) {
            try await store.replace(account: account, vault: vault, with: entries.map { entry(long, i: $0.itemID) })
        }
        precondition(snapshot == memory.read())
        _ = try await store.replace(account: account, vault: vault, with: [])
        precondition(memory.read() == nil)

        var unexpected = raw[0]
        unexpected["extra"] = "unexpected"
        var invalid = raw[0]
        invalid["itemID"] = "invalid"
        for data in [Data(), Data("{".utf8), Data(repeating: 32, count: 1_048_577),
                     try JSONEncoder().encode([raw[0], raw[0]]), try JSONEncoder().encode([unexpected]),
                     try JSONEncoder().encode([invalid])] {
            memory.write(data)
            try await reject(.damaged) { try await store.load() }
            try await reject(.damaged) { try await store.replace(account: account, vault: vault, with: [first]) }
            try await reject(.damaged) { try await store.remove(first) }
            precondition(memory.read() == data)
        }
        try await store.removeAll()
        precondition(memory.read() == nil)
        print("1Password synthetic index checks passed")
    }
}
