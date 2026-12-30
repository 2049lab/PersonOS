import Foundation

// The command-line check needs only these fields of the real hub.py reply.
// No UI, timers or notification center. HubSnapshot owns the grant and scan.
struct HubEntry: Decodable {
    let id, digest: String
    let package: HubPackage
    let installed: Bool
    let installedDigest: String?
    var folderProfile: Bool { package.runtime?.type == "file-profile-v1" }
}

enum HubStore {
    static let root = Library.support.appendingPathComponent("Hub")
    static let script = URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent().appendingPathComponent("Resources/Kristal/hub.py")
}

// Bind the production import extensions to an isolated, persistent Archive.
actor LocalStore {
    static let shared = LocalStore()
    private var local: Archive?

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

struct GraphLogin {
    typealias Fields = [String: String]
    func renew(_ input: Fields) async throws -> (replacement: Fields?, payload: Fields) {
        throw LocalFailure("Unexpected account login")
    }
}

enum HubRepositories {
    static func verify(_ input: inout [String: String]) throws {
        throw LocalFailure("Unexpected repository access")
    }
}

struct Event {
    let session: LocalSession
    var id: String { session.key }
    var stamp: Date? { session.started }
    init(_ session: LocalSession) { fatalError("Unexpected session scan") }
    static func newest(_ a: Event, _ b: Event) -> Bool { fatalError("Unexpected session scan") }
}
