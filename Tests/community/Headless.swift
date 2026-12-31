import SwiftUI

// Use the production HubStore, market actions, review and connection forms.
// Only the surrounding app shell and unrelated native connectors stay out.
@MainActor struct ConnectorGallery {
    let hub = HubStore.shared
    private final class Selection {
        var market = HubBrowser()
        var query = ""
    }
    private let selection = Selection()
    var market: HubBrowser {
        get { selection.market }
        nonmutating set { selection.market = newValue }
    }
    var query: String {
        get { selection.query }
        nonmutating set { selection.query = newValue }
    }
    let permissions = [String: Bool]()
    var health: Bool? { get { nil } nonmutating set { fatalError("Unexpected health data") } }
    func open(_ target: HubDestination) { fatalError("Unexpected native connector") }
    func connectionAction(_ source: ConnectedSource, prominent: Bool = false) -> EmptyView {
        fatalError("Unexpected native account connection")
    }
    func summary(_ item: Connector, active: Bool) -> (dot: Color?, caption: String) {
        fatalError("Unexpected native connector")
    }
}

struct MacHealthStore {
    static let shared = Self()
    func summary() async throws -> Bool { throw LocalFailure("Unexpected health access") }
}

final class PersonModel {
    func reload() { fatalError("Unexpected desktop reload") }
}

extension WorkerSource {
    var canManage: Bool { HubStore.hasWorker(packageID) }
}

struct SyncCadence {
    static let standard = Self()
    func label(_ source: WorkerSource) -> String { fatalError("Unexpected account worker") }
}

// Bind the production import extensions to an isolated, persistent Archive.
actor LocalStore {
    static let shared = LocalStore()
    private var local: Archive?

    // The selected-file collector must never start a folder scan or photo recognition.
    func sourcePermissions() throws -> [String: Bool] { fatalError("Unexpected folder permission check") }
    func scanPhoto(_ id: String, force: Bool = false) async throws -> Bool { fatalError("Unexpected photo scan") }

    func archive() throws -> Archive {
        if let local { try local.refresh(); return local }
        let fresh = try Archive()
        local = fresh
        return fresh
    }
}

// Unreachable dependencies of the other connection and import modes.
// Reject them even if the selected-file worker or grant changes.
struct PAKeychain {
    let account, service, label: String
    func read() throws -> Data? { throw LocalFailure("Unexpected keychain read") }
    func replace(_ data: Data) throws { throw LocalFailure("Unexpected keychain write") }
    func remove() throws { throw LocalFailure("Unexpected keychain removal") }
}

struct Event {
    let session: LocalSession
    var id: String { session.key }
    var stamp: Date? { session.started }
    init(_ session: LocalSession) { fatalError("Unexpected session scan") }
    static func newest(_ a: Event, _ b: Event) -> Bool { fatalError("Unexpected session scan") }
}
