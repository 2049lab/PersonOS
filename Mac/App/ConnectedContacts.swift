import Contacts
import CryptoKit
import Foundation

/// A fresh store per operation keeps Contacts objects off the main actor and
/// releases all previously fetched values between changes to the address book.
struct ConnectedContacts: ConnectedReader {
    struct Location {
        let id, name: String
    }

    struct Card {
        let id, name, organization: String
        var emails: [String] = []
        var phones: [String] = []

        func record(options: Set<String>) -> ConnectedRecord? {
            var values = [name, organization]
            if options.contains("email") { values += emails }
            if options.contains("phone") { values += phones }
            var seen = Set<String>()
            let lines = values.filter { !$0.isEmpty && seen.insert($0).inserted }
            guard let title = lines.first else { return nil }
            return ConnectedRecord(id: id, title: title, text: lines.joined(separator: "\n"))
        }
    }

    protocol Database {
        var status: CNAuthorizationStatus { get }
        var history: Data? { get }
        func request() async throws
        func sources() throws -> [Location]
        func groups(in source: String) throws -> [Location]
        func visit(_ query: Query, options: Set<String>, _ body: (Card) -> Bool) throws
    }

    private let makeStore: @Sendable () -> any Database

    init(makeStore: @escaping @Sendable () -> any Database = { SystemBook() }) {
        self.makeStore = makeStore
    }

    private func requireAccess(_ status: CNAuthorizationStatus) throws {
        switch status {
        case .authorized: return
        case .denied:
            throw ConnectedFailure(String(localized: "请在「隐私与安全性 → 通讯录」中允许 PersonOS 访问联系人。"),
                                   settings: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts"))
        case .restricted:
            throw ConnectedFailure(String(localized: "这台 Mac 限制了通讯录访问。"))
        default:
            throw ConnectedFailure(String(localized: "请先授权访问通讯录。"))
        }
    }

    private func access<Result>(request: Bool, _ operation: (any Database) throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let book = makeStore()
        do {
            if request, book.status == .notDetermined { try await book.request() }
            try Task.checkCancellation()
            try requireAccess(book.status)
            let value = try operation(book)
            try Task.checkCancellation()
            try requireAccess(book.status)
            return value
        } catch {
            try Task.checkCancellation()
            try requireAccess(book.status)
            if let failure = error as? ConnectedFailure { throw failure }
            throw ConnectedFailure(String(localized: "无法读取通讯录，请稍后重试。"))
        }
    }

    func choices() async throws -> [ConnectedChoice] {
        try await access(request: true) { book in
            var sources = [ConnectedChoice](), groups = [ConnectedChoice](), people = [ConnectedChoice]()
            var seen = Set<String>()
            for source in try book.sources() where !source.id.isEmpty {
                try Task.checkCancellation()
                let name = source.name.isEmpty ? String(localized: "通讯录") : source.name
                sources.append(.init(id: "source:" + source.id, name: name, group: String(localized: "来源"),
                                     detail: String(localized: "包括此来源后续新增的联系人")))
                for group in try book.groups(in: source.id) where !group.id.isEmpty {
                    groups.append(.init(id: "group:" + group.id, name: group.name,
                                        group: String(localized: "分组"), detail: name))
                }
                try book.visit(.source(source.id), options: []) { card in
                    guard !card.id.isEmpty, seen.insert(card.id).inserted else { return true }
                    let title = [card.name, card.organization].first { !$0.isEmpty } ?? String(localized: "未命名联系人")
                    let detail = card.organization.isEmpty || title == card.organization ? name : card.organization + " · " + name
                    people.append(.init(id: "person:" + card.id, name: title, group: String(localized: "联系人"), detail: detail))
                    return true
                }
            }
            func ordered(_ lhs: ConnectedChoice, _ rhs: ConnectedChoice) -> Bool {
                let result = lhs.name.localizedStandardCompare(rhs.name)
                return result == .orderedSame ? (lhs.detail, lhs.id) < (rhs.detail, rhs.id) : result == .orderedAscending
            }
            return sources.sorted(by: ordered) + groups.sorted(by: ordered) + people.sorted(by: ordered)
        }
    }

    func read(_ selection: ConnectedSelection, mode: ConnectedMode, cursor: String?) async throws -> ConnectedBatch {
        let queries = try Query.plan(selection.ids)
        return try await access(request: false) { book in
            // A change while fetching must trigger another pass. Commit only the
            // pre-fetch history token after the host has saved this entire batch.
            let next = mode == .preview ? nil : try Self.checkpoint(book.history, selection)
            if mode == .background, let next, next == cursor {
                return ConnectedBatch(records: [], cursor: next)
            }
            var records = [ConnectedRecord](), seen = Set<String>()
            let limit = mode == .preview ? 3 : Int.max
            let confirming = mode == .preview || (mode == .manual && cursor == nil)
            for query in queries {
                try Task.checkCancellation()
                try requireAccess(book.status)
                try book.visit(query, options: selection.options) { card in
                    if !card.id.isEmpty, seen.insert(card.id).inserted,
                       let record = card.record(options: selection.options) { records.append(record) }
                    return records.count < limit
                }
                if records.count >= limit { break }
                // A short preview can mean a picked person vanished between the
                // picker and review. A full preview intentionally stopped early.
                if confirming, case .contacts(let ids) = query, !seen.isSuperset(of: ids) {
                    throw ConnectedFailure(String(localized: "选中的内容已不可用，请重新选择。"))
                }
            }
            // Empty sources and groups can receive new contacts later.
            if confirming, records.isEmpty, selection.ids.allSatisfy({ $0.hasPrefix("person:") }) {
                throw ConnectedFailure(String(localized: "所选联系人没有可保存的内容。请更改所选联系人或字段。"))
            }
            return ConnectedBatch(records: records, cursor: next, notice: records.isEmpty
                ? String(localized: "所选范围内没有可同步的联系人。") : nil)
        }
    }

    private static func checkpoint(_ history: Data?, _ selection: ConnectedSelection) throws -> String? {
        guard let history, !history.isEmpty else { return nil }
        var hash = SHA256()
        hash.update(data: history)
        hash.update(data: try JSONEncoder().encode([selection.ids.sorted(), selection.options.sorted()]))
        return Data(hash.finalize()).base64EncodedString()
    }
}

extension ConnectedContacts {
    enum Query: Equatable {
        case source(String), group(String), contacts([String])

        static func plan(_ ids: Set<String>) throws -> [Self] {
            let invalid = ConnectedFailure(String(localized: "请选择通讯录来源、分组或联系人。"))
            guard !ids.isEmpty else { throw invalid }
            var scopes = [Self](), people = [String]()
            for id in ids.sorted() {
                guard let separator = id.firstIndex(of: ":") else { throw invalid }
                let value = String(id[id.index(after: separator)...])
                guard !value.isEmpty else { throw invalid }
                switch id[..<separator] {
                case "source": scopes.append(.source(value))
                case "group": scopes.append(.group(value))
                case "person": people.append(value)
                default: throw invalid
                }
            }
            // Keep explicit people first in the preview and bound the size of each predicate.
            let batchSize = 250
            let batches: [Self] = stride(from: 0, to: people.count, by: batchSize).map { start in
                .contacts(Array(people[start..<min(start + batchSize, people.count)]))
            }
            return batches + scopes
        }

        func request(options: Set<String>) -> CNContactFetchRequest {
            var keys = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey,
                        CNContactFamilyNameKey, CNContactOrganizationNameKey]
            if options.contains("email") { keys.append(CNContactEmailAddressesKey) }
            if options.contains("phone") { keys.append(CNContactPhoneNumbersKey) }
            let request = CNContactFetchRequest(keysToFetch: keys.map { $0 as NSString })
            // Unified cards can contain fields from a linked, unselected account.
            request.unifyResults = false
            switch self {
            case .source(let id): request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: id)
            case .group(let id): request.predicate = CNContact.predicateForContactsInGroup(withIdentifier: id)
            case .contacts(let ids): request.predicate = CNContact.predicateForContacts(withIdentifiers: ids)
            }
            return request
        }
    }

    private struct SystemBook: Database {
        private let store = CNContactStore()

        var status: CNAuthorizationStatus { CNContactStore.authorizationStatus(for: .contacts) }
        var history: Data? { store.currentHistoryToken }

        func request() async throws {
            _ = try await store.requestAccess(for: .contacts)
        }

        func sources() throws -> [Location] {
            try store.containers(matching: nil).map { Location(id: $0.identifier, name: $0.name) }
        }

        func groups(in source: String) throws -> [Location] {
            let predicate = CNGroup.predicateForGroupsInContainer(withIdentifier: source)
            return try store.groups(matching: predicate).map { Location(id: $0.identifier, name: $0.name) }
        }

        func visit(_ query: Query, options: Set<String>, _ body: (Card) -> Bool) throws {
            try store.enumerateContacts(with: query.request(options: options)) { contact, stop in
                guard !Task.isCancelled else { stop.pointee = true; return }
                let parts = PersonNameComponents(givenName: contact.givenName, middleName: contact.middleName,
                                                 familyName: contact.familyName)
                let name = parts.formatted(.name(style: .medium)).trimmingCharacters(in: .whitespacesAndNewlines)
                let organization = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
                var card = Card(id: contact.identifier, name: name, organization: organization)
                if options.contains("email") { card.emails = contact.emailAddresses.map { $0.value as String } }
                if options.contains("phone") { card.phones = contact.phoneNumbers.map { $0.value.stringValue } }
                if !body(card) { stop.pointee = true }
            }
            try Task.checkCancellation()
        }
    }
}
