import Foundation

/// An explicit authenticated round trip. Local doctor and status remain usable over SSH.
enum NodeLinkCheck {
    struct Route: Codable {
        let channel: String
        let selected: Bool
        let host: String
    }

    static func routes(_ settings: NodeSettings, _ reply: StudioReply) -> [Route] {
        let legacy = reply.acceptsSessions == nil
        func row(_ name: String, _ enabled: Bool, _ flag: Bool?) -> Route {
            let state = flag == true ? "allowed" : legacy ? "unknown" : "not enabled"
            return Route(channel: name, selected: enabled, host: state)
        }
        return [
            row("sessions", !settings.sources.isEmpty, reply.acceptsSessions),
            row("clips", settings.clips != nil, reply.acceptsClips),
            row("files", settings.folders?.contains(where: { $0.enabled }) == true, reply.acceptsFiles),
            row("connections", settings.connections?.isEmpty == false, reply.acceptsConnections),
            row("library read", true, reply.readsLibrary)
        ]
    }

    @MainActor static func run(json: Bool) async throws {
        guard try NodeReport.Role.load().mode == "node", let peer = try NodeMain.paired().upstream
        else { throw LinkFailure("Run this check on the paired collector. On the host use personos devices.") }
        let settings = try NodeSettings.read()
        let host = try settings.applying(to: peer)
        let reply = try await host.call(.status)
        let rows = routes(settings, reply)
        if json {
            struct Result: Encodable {
                let connected = true
                let routes: [Route]
            }
            print(String(decoding: try JSONEncoder().encode(Result(routes: rows)), as: UTF8.self))
            return
        }
        print("  Connected to \(settings.host) · current permissions only")
        print("  Channel          Local       Host")
        for row in rows {
            let local = row.channel == "library read" ? "on demand" : row.selected ? "on" : "off"
            print("  " + row.channel.padding(toLength: 17, withPad: " ", startingAt: 0)
                  + local.padding(toLength: 12, withPad: " ", startingAt: 0) + row.host)
        }
        if rows.contains(where: { $0.selected && $0.host == "not enabled" }) {
            print("  Check personos devices and the source switches on the receiving Mac.")
        }
        if rows.contains(where: { $0.host == "unknown" }) {
            print("  This host does not report all permissions. Update the inbox to check them.")
        }
        print("  No content sent. Use personos status to check delivery.")
    }
}
