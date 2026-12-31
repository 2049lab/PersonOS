import Contacts
import Foundation

@main enum ConnectedContactsCheck {
    typealias Reader = ConnectedContacts

    // No CNContactStore is constructed. Every operation, including permission
    // changes and the history token, goes through this in-memory address book.
    final class Fixture: Reader.Database, @unchecked Sendable {
        var status = CNAuthorizationStatus.notDetermined
        var history: Data? = Data("first snapshot".utf8)
        var grant = true
        var requests = 0
        var visits: [Reader.Query] = []
        var visitsCount = 0
        var options = [Set<String>]()
        var revokeDuringFetch = false
        var cards: [Reader.Card] = [
            .init(id: "one", name: "Sample Name", organization: "Example", emails: ["one@example.invalid"], phones: ["+12025550100"]),
            .init(id: "two", name: "Sample Name", organization: "Another"),
            .init(id: "three", name: "", organization: "Team"),
            .init(id: "four", name: "Fourth", organization: ""),
            .init(id: "five", name: "", organization: "", emails: ["only@example.invalid"]),
        ]

        func request() async throws {
            requests += 1
            status = grant ? .authorized : .denied
        }

        func sources() throws -> [Reader.Location] {
            [.init(id: "work", name: "Work"), .init(id: "home", name: "Home")]
        }

        func groups(in source: String) throws -> [Reader.Location] {
            [.init(id: source + "-group", name: "Friends")]
        }

        func visit(_ query: Reader.Query, options: Set<String>, _ body: (Reader.Card) -> Bool) throws {
            visits.append(query)
            self.options.append(options)
            if revokeDuringFetch { status = .denied }
            let members: [Reader.Card]
            switch query {
            case .source("work"): members = cards
            case .source("home"): members = [.init(id: "other", name: "Other", organization: "")]
            case .group("work-group"): members = Array(cards.prefix(2))
            case .contacts(let ids):
                let selected = Set(ids)
                members = cards.filter { selected.contains($0.id) }
            default: members = []
            }
            for card in members {
                visitsCount += 1
                if !body(card) { break }
            }
        }
    }

    static func reject(_ task: () async throws -> Void, settings: Bool = false) async throws {
        do {
            try await task()
            fatalError("Invalid or unauthorized request accepted")
        } catch let error as ConnectedFailure {
            precondition((error.settings != nil) == settings)
        }
    }

    static func main() async throws {
        let fixture = Fixture()
        let reader = Reader(makeStore: { fixture })
        let work = ConnectedSelection(ids: ["source:work"])
        for mode in [ConnectedMode.preview, .manual, .background] {
            try await reject { _ = try await reader.read(work, mode: mode, cursor: nil) }
        }
        precondition(fixture.requests == 0 && fixture.visits.isEmpty)
        let choices = try await reader.choices()
        precondition(fixture.requests == 1 && fixture.options.allSatisfy(\.isEmpty))
        precondition(Set(choices.filter { $0.name == "Sample Name" }.map(\.id)) == ["person:one", "person:two"])
        precondition(Set(choices.filter { $0.name == "Friends" }.map(\.detail)) == ["Home", "Work"])
        precondition(choices.contains { $0.id == "source:work" })
        precondition(choices.contains { $0.id == "person:three" && $0.name == "Team" && $0.detail == "Work" })
        precondition(!choices.contains { ($0.name + $0.detail).contains("@") })
        let removed = fixture.cards.removeFirst()
        for mode in [ConnectedMode.preview, .manual] {
            try await reject {
                _ = try await reader.read(.init(ids: ["person:one", "person:two"]), mode: mode, cursor: nil)
            }
        }
        // Removing one selected contact must not stall ongoing updates for the rest.
        let remaining = try await reader.read(.init(ids: ["person:one", "person:two"]), mode: .background, cursor: nil)
        precondition(remaining.records.map(\.id) == ["two"])
        fixture.cards.insert(removed, at: 0)
        try await reject {
            _ = try await reader.read(.init(ids: ["person:five"]), mode: .preview, cursor: nil)
        }
        let retry = try await reader.read(.init(ids: ["person:five"], options: ["email"]), mode: .preview, cursor: nil)
        precondition(retry.records.map(\.title) == ["only@example.invalid"])
        let emptyGroup = try await reader.read(.init(ids: ["group:home-group"]), mode: .preview, cursor: nil)
        precondition(emptyGroup.records.isEmpty && emptyGroup.notice != nil)
        fixture.visits.removeAll()
        fixture.visitsCount = 0
        for ids: Set<String> in [[], ["source:"], ["source:work", "invalid"]] {
            try await reject { _ = try await reader.read(.init(ids: ids), mode: .manual, cursor: nil) }
        }
        precondition(fixture.visits.isEmpty)
        let preview = try await reader.read(work, mode: .preview, cursor: nil)
        precondition(preview.records.count == 3 && preview.cursor == nil && fixture.visitsCount == 3)
        precondition(fixture.visits == [.source("work")])
        let initial = try await reader.read(work, mode: .manual, cursor: nil)
        precondition(initial.records.count == 4 && initial.cursor != nil)
        precondition(!initial.cursor!.contains("work") && !initial.cursor!.contains("snapshot"))
        precondition(initial.records.allSatisfy { !$0.text.contains("@") && !$0.text.contains("+1") })
        fixture.visits.removeAll()
        let same = try await reader.read(work, mode: .background, cursor: initial.cursor)
        precondition(same.records.isEmpty && same.cursor == initial.cursor && fixture.visits.isEmpty)
        let email = ConnectedSelection(ids: work.ids, options: ["email"])
        let expanded = try await reader.read(email, mode: .background, cursor: initial.cursor)
        precondition(expanded.records.count == 5 && expanded.cursor != initial.cursor)
        precondition(expanded.records[0].text.contains("one@example.invalid") && !expanded.records[0].text.contains("+1"))
        let phone = ConnectedSelection(ids: ["group:work-group", "person:one"], options: ["phone"])
        let scoped = try await reader.read(phone, mode: .background, cursor: expanded.cursor)
        precondition(scoped.records.count == 2 && scoped.records[0].text.contains("+12025550100"))
        precondition(!scoped.records[0].text.contains("@"))
        let single = try await reader.read(.init(ids: ["person:two"]), mode: .manual, cursor: scoped.cursor)
        precondition(single.records.count == 1 && single.records[0].text.contains("Another"))
        fixture.history = Data("second snapshot".utf8)
        fixture.cards[0] = .init(id: "one", name: "Edited", organization: "Example")
        let updated = try await reader.read(work, mode: .background, cursor: initial.cursor)
        precondition(updated.records[0].id == initial.records[0].id && updated.records[0].title == "Edited")
        fixture.history = nil
        let noToken = try await reader.read(work, mode: .background, cursor: nil)
        precondition(!noToken.records.isEmpty && noToken.cursor == nil)

        // Inspect only locally constructed request descriptions, never execute them.
        let names: Set<String> = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey,
                                  CNContactFamilyNameKey, CNContactOrganizationNameKey]
        for options: Set<String> in [[], ["email"], ["phone"], ["email", "phone"]] {
            var expected = names
            if options.contains("email") { expected.insert(CNContactEmailAddressesKey) }
            if options.contains("phone") { expected.insert(CNContactPhoneNumbersKey) }
            for query in [Reader.Query.source("work"), .group("home-group"), .contacts(["one"])] {
                let request = query.request(options: options)
                precondition(request.predicate != nil && !request.unifyResults)
                precondition(Set(request.keysToFetch.map { $0 as! String }) == expected)
            }
        }
        fixture.visits.removeAll()
        fixture.cards = (0..<10_000).map { .init(id: String($0), name: "Person \($0)", organization: "") }
        let many = Set(fixture.cards.map { "person:" + $0.id })
        let full = try await reader.read(.init(ids: many), mode: .manual, cursor: nil)
        precondition(full.records.count == 10_000 && fixture.visits.count > 1)
        fixture.revokeDuringFetch = true
        try await reject({ _ = try await reader.read(work, mode: .background, cursor: nil) }, settings: true)
        try await reject({ _ = try await reader.choices() }, settings: true)
        precondition(fixture.requests == 1)
        fixture.status = .restricted
        try await reject { _ = try await reader.choices() }
        precondition(fixture.requests == 1)
        fixture.status = .notDetermined
        fixture.grant = false
        try await reject({ _ = try await reader.choices() }, settings: true)
        precondition(fixture.requests == 2)
        print("PASS  Contacts permissions, source/group/person scope, field minimization, preview and change checks")
    }
}
