import Foundation

/// Real connection state machine with in-memory preferences, a scripted login
/// and a fake system permission. No provider, browser or calendar is contacted.
@main @MainActor enum WelcomeAppsCheck {
    private final class Preferences: UserDefaults {
        var entries = [String: [String]]()
        override func stringArray(forKey key: String) -> [String]? { entries[key] }
        override func set(_ value: Any?, forKey key: String) { entries[key] = value as? [String] }
    }

    static func main() async throws {
        let cloudIDs = ["notion", "googledrive", "gmail", "github", "googlecalendar", "dropbox",
                        "googlephotos", "linear", "trello"]
        let catalog = (cloudIDs + ["slack"]).map {
            CloudApp(slug: $0, category: .documents, name: $0, preview: "Examples",
                     direct: ["notion", "linear", "trello"].contains($0) ? "mcp.example.test" : nil,
                     callbackPort: nil, consentName: nil, oauthHost: nil, hosted: nil)
        }
        let preferences = Preferences()
        var opened = [String]()
        var allowed = true
        var permission = "notDetermined"
        var answer = "denied"
        var requests = 0
        func store(_ defaults: Preferences) -> CloudConnections {
            CloudConnections(defaults: defaults, catalog: catalog, removeLogin: { _ in fatalError("Removed an account") }) {
                app, action, _, saved in
                precondition(action != .preview)
                opened.append("\(app.slug)/\(action)")
                if app.slug == "github" { throw LocalFailure("private diagnostic") }
                saved()
                if app.slug == "gmail" && action == .connect { return CloudReply(pending: true) }
                return CloudReply(connected: true)
            }
        }
        func setup(_ cloud: CloudConnections, apps: [CloudApp]? = nil) -> WelcomeApps {
            WelcomeApps(cloud: cloud, catalog: apps ?? catalog, calendarStatus: { permission }, calendarRequest: {
                requests += 1
                permission = answer
                return answer
            }, canPresent: { allowed })
        }
        func state(_ result: [String: Any], _ id: String) -> String? {
            (result["items"] as? [[String: String]])?.first { $0["id"] == id }?["state"]
        }
        let cloud = store(preferences)
        let bridge = setup(cloud)
        func submit(_ ids: [String]) async throws -> [String: Any] {
            try await bridge.handle(["act": "save", "ids": ids])
        }
        let initial = try await bridge.handle(["act": "status"])
        precondition(state(initial, "calendar") == "idle" && state(initial, "notion") == "idle")
        precondition(state(initial, "slack") == nil && opened.isEmpty && requests == 0)
        let items = initial["items"] as! [[String: String]]
        precondition(items.compactMap { $0["id"] } == ["calendar"] + cloudIDs)
        precondition(items.filter { $0["route"] == "direct" }.count == 3)
        precondition(JSONSerialization.isValidJSONObject(initial))
        let missing = setup(cloud, apps: [])
        let unavailable = try await missing.handle(["act": "save", "ids": ["gmail"]])
        precondition(state(unavailable, "gmail") == "unavailable" && cloud.queued.isEmpty)
        for input: [String: Any] in [["act": "save", "ids": ["calendar", "slack"]], ["act": "save"],
                                    ["act": "save", "ids": ["gmail", "gmail"]],
                                    ["act": "save", "ids": [13]], ["act": "preview", "ids": ["gmail"]]] {
            do {
                _ = try await bridge.handle(input)
                preconditionFailure("Invalid request passed validation")
            } catch is LocalFailure {}
        }
        _ = try await submit([])
        precondition(requests == 0 && opened.isEmpty && cloud.queued.isEmpty)
        _ = try await submit(["notion", "gmail"])
        let chosen = try await submit(["gmail", "github"])
        precondition(opened.isEmpty && requests == 0 && state(chosen, "notion") == "queued")
        precondition(chosen["queued"] as? [String] == ["notion", "gmail", "github"])
        precondition(chosen["done"] as? Bool == false && cloud.connected.isEmpty && cloud.pending.isEmpty)
        let restored = store(preferences)
        precondition(restored.queued == cloud.queued && store(Preferences()).queued.isEmpty)
        let regular = setup(restored)
        func authorize(_ slug: String, _ action: CloudAction) async throws {
            let app = catalog.first { $0.slug == slug }!
            restored.request(app, action)
            for _ in 0..<100 where restored.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(restored.busy == nil)
        }
        try await authorize("gmail", .connect)
        let waiting = try await regular.handle(["act": "status"])
        precondition(state(waiting, "gmail") == "pending" && restored.queued.contains("gmail"))
        try await authorize("gmail", .check)
        precondition(restored.connected == ["gmail"] && restored.queued == ["notion", "github"])
        try await authorize("github", .connect)
        let failed = try await regular.handle(["act": "status"])
        precondition(restored.queued == ["notion", "github"] && !String(describing: failed).contains("private diagnostic"))
        restored.dismissQueued("github")
        precondition(store(preferences).queued == ["notion"])
        try await authorize("notion", .connect)
        let reopened = store(preferences)
        precondition(reopened.queued.isEmpty && reopened.connected == ["notion", "gmail"])
        let again = setup(reopened)
        let calendar = try await again.handle(["act": "save", "ids": ["calendar", "gmail", "linear"]])
        precondition(requests == 1 && state(calendar, "calendar") == "denied" && reopened.queued == ["linear"])
        _ = try await again.handle(["act": "save", "ids": ["calendar", "linear"]])
        precondition(requests == 1)
        permission = "writeOnly"
        answer = "fullAccess"
        let accepted = try await again.handle(["act": "save", "ids": ["calendar", "linear"]])
        precondition(state(accepted, "calendar") == "connected" && requests == 2)
        precondition(!reopened.connected.contains("calendar"))
        permission = "restricted"
        let revoked = try await again.handle(["act": "status"])
        precondition(state(revoked, "calendar") == "unavailable")
        precondition(opened == ["gmail/connect", "gmail/check", "github/connect", "notion/connect"])
        allowed = false
        do {
            _ = try await again.handle(["act": "save", "ids": ["dropbox"]])
            preconditionFailure("Locked bridge changed the queue")
        } catch is LocalFailure {}
        precondition(reopened.queued == ["linear"])
        print("PASS  Welcome app selections, calendar permissions, connector handoff, pending OAuth, failure and isolation")
    }
}
