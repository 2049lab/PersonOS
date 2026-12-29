import Foundation

@MainActor
enum SyncBusyCheck {
    @MainActor private final class Policy {
        var enabled: Bool?
        var reads = 0
        var saves = 0

        func read() throws -> Bool {
            reads += 1
            guard let enabled else { throw LocalFailure("busy", databaseBusy: true) }
            return enabled
        }
        func save() -> Bool { saves += 1; return true }
    }

    private static func until(_ message: String, _ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw LocalFailure(message)
    }

    static func run() async throws {
        let policy = Policy()
        let agents = AgentSync(readSettings: { ([.hermes], try await policy.read()) })
        await agents.resume()
        guard agents.paused, agents.connected.isEmpty, !agents.issue.isEmpty, policy.reads > 1 else {
            throw LocalFailure("Failed to suspend agent sync on startup contention")
        }
        policy.enabled = true
        agents.refresh(pluginsOnly: true)
        try await until("Agent sync did not recover on wake") {
            !agents.paused && agents.connected == [.hermes] && agents.issue.isEmpty
        }
        policy.enabled = false
        await agents.resume()
        guard agents.paused, agents.issue.isEmpty else { throw LocalFailure("Agent opt-out lost") }

        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent("project"), registry = home.appendingPathComponent("registry")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("example".utf8).write(to: root.appendingPathComponent("note.txt"))
        let folders = FolderConnector(directory: registry, scope: FolderFiles(home: home, stores: [registry]),
            allowed: { try await policy.read() }, save: { _, _, _, _ in await policy.save() })
        defer { folders.stop() }
        policy.enabled = nil
        folders.start()
        try await until("Could not distinguish unavailable folder policy from opt-out") {
            folders.paused && !folders.issue.isEmpty && !folders.issue.contains("重新授权")
        }
        policy.enabled = true
        folders.refresh()
        try await until("Folder settings did not recover") { !folders.paused && folders.issue.isEmpty }
        policy.enabled = nil
        folders.connect(root)
        try await until("Folder scan ignored a failed policy check") {
            folders.paused && !folders.issue.isEmpty && folders.problems.isEmpty && folders.progress.isEmpty
        }
        guard policy.saves == 0 else { throw LocalFailure("Folder access before permission check") }
        policy.enabled = false
        folders.refresh()
        try await until("Explicit folder opt-out reported as busy") { folders.paused && folders.issue.isEmpty }
        policy.enabled = true
        folders.refresh()
        try await until("Folder sync did not recover") { !folders.paused && policy.saves == 1 && folders.progress.isEmpty }
        print("PASS  sync startup contention, permission checks and recovery")
    }
}
