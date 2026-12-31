import Foundation
import Security

/// All examples are synthetic. No Keychain operations, clipboard access, network or app launches.
@main enum PrivateItemLinksCheck {
    final class Memory: PrivateItemPersistence, @unchecked Sendable {
        private let lock = NSLock()
        private var value: Data?
        func read() -> Data? { lock.withLock { value } }
        func write(_ data: Data?) { lock.withLock { value = data } }
    }

    static func main() async throws {
        let account = String(repeating: "A", count: 26)
        let vault = String(repeating: "b", count: 26)
        let item = String(repeating: "c", count: 26)
        let query = "a=\(account)&v=\(vault)&i=\(item)"
        let prefix = "https://start.1password.com/open/i?"
        let link = prefix + query
        guard let first = PrivateItemReference(" \n\(link)\n"),
              let other = PrivateItemReference(link.replacingOccurrences(of: item, with: vault)),
              let reordered = PrivateItemReference(prefix + "i=\(item)&v=\(vault)&a=\(account)&h=my.1password.com")
        else { preconditionFailure("Copy Private Link was rejected") }
        precondition(first.destination.absoluteString == "onepassword://open/i?" + query)
        precondition(reordered.destination.absoluteString == "onepassword://open/i?" + query + "&h=my.1password.com")
        precondition(!String(reflecting: first).contains(account))
        for region in ["ca", "eu", "com"] {
            let regional = "https://start.1password.\(region)/open/i?" + query + "&h=sample-team.1password.\(region)"
            precondition(PrivateItemReference(regional) != nil)
        }
        for bad in [
            "", "op://example/record/password", "https://share.1password.com/s#demo",
            "onepassword://open/i?" + query, "https://start.1password.com/open/v?" + query,
            "http://start.1password.com/open/i?" + query, "https://start.1password.com.invalid/open/i?" + query,
            "https://start.1password.com@invalid.example/open/i?" + query,
            "https://user@start.1password.com/open/i?" + query, "https://start.1password.com:443/open/i?" + query,
            "https://start.1password.com/open/%69?" + query, prefix + "v=\(vault)&i=\(item)",
            link + "#secret", link + "&", link + "&token=demo", link + "&i=\(vault)", link + "&h=",
            link + "&h=evil.example", link + "&h=my.1password.com.invalid", link + "&h=foo.bar.1password.com",
            link + "&h=my.1password.com:80", link + "&h=.1password.com", link + "&h=my.1password.com&h=my.1password.eu",
            link + "&h=bad%2E1password.com", link + "&h=a\n.1password.com", link + "&h=-unsafe.1password.com",
            link + "\n" + link, link + "&next=https://example.invalid", link + "?share", link + "=",
            prefix + "a=\(account)\n&v=\(vault)&i=\(item)", link + "1", String(link.dropLast()),
            link + String(repeating: " ", count: 512)
        ] {
            precondition(PrivateItemReference(bad) == nil, "An invalid reference was accepted")
        }

        let scope = URL(fileURLWithPath: "/fixture/library")
        let names = [PrivateItemKeychain(bundle: "fixture", library: scope),
                     PrivateItemKeychain(bundle: "fixture", library: scope.appendingPathComponent("other")),
                     PrivateItemKeychain(bundle: "fixture.other", library: scope)].map(\.namespace)
        precondition(Set(names).count == 3 && names.allSatisfy { $0.count == 64 && !$0.contains("fixture") })
        var requirement: SecRequirement?
        precondition(SecRequirementCreateWithString(PrivateItemApplication.policy as CFString, [], &requirement) == errSecSuccess)
        precondition(!PrivateItemApplication.verified(URL(string: "https://example.invalid/Test.app")!))

        let memory = Memory()
        let store = PrivateItemLinks(storage: memory)
        let empty = try await store.load()
        precondition(empty.isEmpty && memory.read() == nil)
        for invalid in ["", "  ", "line\nbreak", "a\u{202e}c", link, String(repeating: "x", count: 49)] {
            precondition((try? PrivateItemLink(alias: invalid, reference: first)) == nil)
        }
        let one = try PrivateItemLink(alias: "  Sample  ", reference: first)
        let two = try PrivateItemLink(alias: "Another", reference: other)
        let saved = try await store.add(one)
        precondition(saved == [one] && one.alias == "Sample")
        precondition(!String(reflecting: one).contains("Sample"))
        let payload = try JSONDecoder().decode([[String: String]].self, from: memory.read()!)
        precondition(payload == [["alias": "Sample", "link": link]])
        precondition(!String(describing: one.id).contains(one.alias))
        for duplicate in [try PrivateItemLink(alias: "sAMple", reference: other),
                          try PrivateItemLink(alias: "Elsewhere", reference: reordered)] {
            do { _ = try await store.add(duplicate); preconditionFailure("Duplicate was accepted") }
            catch PrivateItemLinksError.duplicate {}
        }
        _ = try await store.add(two)
        let reloaded = try await PrivateItemLinks(storage: memory).load()
        precondition(reloaded == [one, two])
        let removed = try await store.remove(one)
        precondition(removed == [two])
        _ = try await store.remove(two)
        precondition(memory.read() == nil)

        let bad = Data(#"[{"alias":"Sample","link":"https://share.1password.com/s#demo"}]"#.utf8)
        for invalid in [bad, Data(), try JSONEncoder().encode(payload + payload)] {
            memory.write(invalid)
            do { _ = try await store.add(one); preconditionFailure("Invalid stored data was trusted") }
            catch PrivateItemLinksError.keychain {}
            precondition(memory.read() == invalid)
        }
        print("Private item links passed")
    }
}
