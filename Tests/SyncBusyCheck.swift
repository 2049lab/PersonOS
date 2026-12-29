import Foundation

@MainActor
enum SyncBusyCheck {
    @MainActor private final class Policy {
        var enabled: Bool?
        var reads = 0
        var saves = 0
        var held = false
        var inFlight = 0
        var peak = 0

        func read() throws -> Bool {
            reads += 1
            guard let enabled else { throw LocalFailure("busy", databaseBusy: true) }
            return enabled
        }
        func save() async throws -> Bool {
            inFlight += 1
            peak = max(peak, inFlight)
            defer { inFlight -= 1 }
            while held { try await Task.sleep(for: .milliseconds(10)) }
            saves += 1
            return true
        }
    }

    private static func until(_ message: String, _ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw LocalFailure(message)
    }

    static func run() async throws {
        try await wake()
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
            allowed: { try await policy.read() }, save: { _, _, _, _ in try await policy.save() })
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
        policy.held = true
        for i in 0..<4 {
            let folder = home.appendingPathComponent("source-\(i)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("example".utf8).write(to: folder.appendingPathComponent("note.txt"))
            folders.connect(folder)
        }
        try await until("Folder scans did not overlap") { policy.inFlight >= 2 }
        guard folders.folders.count == 5, let last = folders.folders.last else { throw LocalFailure("Missing folders") }
        folders.setEnabled(last.id, false)
        policy.held = false
        try await until("Folder queue did not drain") { folders.progress.isEmpty }
        guard policy.peak == 2, policy.saves == 4, !FileManager.default.fileExists(atPath: registry.appendingPathComponent(last.id).path)
        else { throw LocalFailure("Folder scan exceeded its limit or ran after cancellation") }
        try codexLookup(home)
        print("PASS  sync startup recovery, wake coalescing, bounded scans and selective Codex lookup")
    }

    private static func wake() async throws {
        let model = PersonModel()
        defer { withExtendedLifetime(model) {} }
        let worker = AgentSync(readSettings: { ([.hermes], true) })
        worker.start(model)
        try await until("Initial agent scan never completed") { worker.progress[.hermes]?.scanning == false }
        let wake = ContinuousClock.now.advanced(by: .seconds(10))
        worker.refreshAfterWake(now: wake)
        worker.refreshAfterWake(now: wake.advanced(by: .seconds(1)))
        worker.reroute()
        guard worker.progress[.hermes]?.scanning == true, !worker.again.contains(.hermes)
        else { throw LocalFailure("Unlock or unchanged routing repeated the wake scan") }
        worker.enqueue(.hermes)
        guard worker.again.contains(.hermes) else { throw LocalFailure("Manual rescan lost") }
        try await until("Queued agent scan did not finish") {
            worker.progress[.hermes]?.scanning == false && !worker.again.contains(.hermes)
        }
    }

    private static func codexLookup(_ home: URL) throws {
        let folder = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let db = try SQL(folder.appendingPathComponent("state_1.sqlite"))
        try db.run("CREATE TABLE threads(id,rollout_path,created_at,title,thread_source)")
        try db.run("CREATE TABLE thread_spawn_edges(child_thread_id)")
        try db.run("INSERT INTO thread_spawn_edges VALUES('worker')")
        let path = folder.appendingPathComponent("rollout-a.jsonl").path
        try db.run("INSERT INTO threads VALUES('worker',?,1700000000,'','user'),('normal',?,1700000000,'','user')",
                   [path, path + "-other"])
        let compressed = path + ".zst"
        let subset = SessionIndex.codexThreads(home: home, matching: [compressed])
        guard subset.count == 1, subset[compressed]?.isInternal == true else {
            throw LocalFailure("Incremental lookup lost a compressed child session or included unrelated paths")
        }

        let review = path + "-review"
        let jsonChild = path + "-child"
        let composed = path + "-café"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        let unrelated = path + "-unrelated"
        try db.run("ALTER TABLE threads ADD COLUMN source")
        try db.run("""
            INSERT INTO threads VALUES
            ('review',?,NULL,'','guardian_review','cli'),
            ('child',?,1700000000,'','',?),
            ('unicode',?,1700000000,'','internal','cli'),
            ('unrelated',?,1700000000,'','internal','cli')
            """, [review, jsonChild, #"{"subagent":{"thread_spawn":{}}}"#, composed, unrelated])
        // Internal files never get import checkpoints. A normal incremental scan can
        // therefore contain hundreds of these paths even with one new conversation.
        var paths = Set((0..<512).map { path + "-\($0).zst" })
        paths.formUnion([compressed, review, jsonChild, path + "-other"])
        let blocked = SessionIndex.internalCodexPaths(home: home, matching: paths)
        guard blocked == [compressed, review, jsonChild],
              SessionIndex.internalCodexPaths(home: home, matching: [decomposed]) == [decomposed],
              SessionIndex.internalCodexPaths(home: home, matching: []).isEmpty else {
            throw LocalFailure("Bulk lookup lost a hidden task or included a visible or unrelated path")
        }
    }
}
