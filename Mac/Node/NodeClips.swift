import Foundation

enum NodeClips {
    static func scope(_ args: [String]) throws -> NodeHistory? {
        switch args {
        case ["clips", "enable"]: return .new
        case ["clips", "enable", "--include-history"]: return .all
        case ["clips", "disable"]: return nil
        default: throw LinkFailure("Use clips enable [--include-history], disable or status [--json].")
        }
    }

    static func label(_ scope: NodeHistory?) -> String {
        switch scope {
        case .new: "New only"
        case .all: "Including history"
        case nil: "Off"
        }
    }

    static func configure(_ scope: NodeHistory?, settings: inout NodeSettings, peer: inout PersonalHostPeer) throws {
        guard peer.rights == [.collect] else { throw LinkFailure("Pair a capture node first.") }
        try PersonalHostClipSync.configure(scope.map { $0 == .all ? .all : .new }, peer: &peer, root: NodeMain.root)
        settings.clips = scope
    }

    static func sync(_ scope: NodeHistory, peer: PersonalHostPeer,
                     call: PersonalHostClipSync.Call) async throws -> PersonalHostClipSync.Result {
        try await PersonalHostClipSync.sync(scope == .all ? .all : .new, peer: peer, root: NodeMain.root, call: call)
    }
}
