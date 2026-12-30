import Foundation

/// This suite binds a fictional provider only to exercise the authorization store.
/// The HTTP boundary is replaced by a deterministic provider in a disposable home.
@main @MainActor enum SessionOrganizerCheck {
    static func prepare(_ root: URL, request: SessionWorker.Request) throws {
        let job = Process(), pipe = Pipe()
        job.executableURL = WorkerRuntime.python(for: root.appendingPathComponent("Resources/Kristal/session_readings.py"))
        job.arguments = ["-IB", root.appendingPathComponent("SessionOrganizerFixture.py").path]
        job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        job.currentDirectoryURL = root
        job.standardInput = pipe
        try job.run()
        try pipe.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try pipe.fileHandleForWriting.close()
        job.waitUntilExit()
        guard job.terminationStatus == 0 else { throw LocalFailure("The packaged session fixture failed") }
    }

    static func add(_ id: String, text: String) throws {
        let now = Date().timeIntervalSince1970
        let session = Capture(id: id, kind: "conversation", url: "", title: "取景", text: "我\n" + text,
                              source: "Codex", created: now, updated: now, occurred: now,
                              turns: [SessionTurn(role: "user", text: text, at: now)])
        try Archive().save(session, channel: "agents")
    }

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") && Library.support.path == root.appendingPathComponent("library").path)
        let local = LocalStore.shared
        let initial = try await local.sessionPolicy()
        precondition(!initial.l2 && !initial.l3 && !initial.history && !initial.legacy)
        let request = try SessionWorker.Request(policy: initial, selected: nil)
        precondition(request.action == "index" && request.apiKey == nil)
        let result = try await SessionWorker.run(request)
        precondition(["current", "waiting"].contains(result.state) && (result.l1_sessions ?? 0) == 0 && (result.l2_sessions ?? 0) == 0)
        try add("before-opt-in", text: "我决定下一次重走旧日航程。")
        let offline = try await SessionWorker.run(request)
        precondition(offline.state == "current" && offline.l1_sessions == 1 && offline.l2_sessions == 0)
        func model(base: String = "https://model.invalid/v1", api: String = "openai-completions") throws -> PAModel {
            let provider: [String: Any] = ["api": api, "apiKey": "fixture-credential", "baseUrl": base,
                                          "models": [["id": "test-model"]]]
            return try PAModel.catalog(JSONSerialization.data(withJSONObject: ["providers": ["demo": provider]]))[0]
        }
        let chosen = try model()
        let other = try model(base: "https://other.invalid/v1")
        let unsupported = try model(api: "openai-responses")
        let insecure = try model(base: "http://localhost:8989/v1")
        precondition(chosen.sessionCompatible && !unsupported.sessionCompatible && !insecure.sessionCompatible)
        precondition(chosen.sessionEndpoint?.absoluteString == "https://model.invalid/v1/chat/completions")
        let a = try await local.saveSessionPolicy(for: chosen, history: false, l3: false)
        let b = try await local.saveSessionPolicy(for: chosen, history: false, l3: true)
        precondition(a.l2 && !a.l3 && !b.history && b.l3 && a.since == b.since && a.generation != b.generation)
        let run = try SessionWorker.Request(policy: b, selected: chosen)
        let locked = try SessionWorker.Request(policy: b, selected: nil)
        let moved = try SessionWorker.Request(policy: b, selected: other)
        precondition(run.action == "run" && run.apiKey == "fixture-credential" && run.l3 == true)
        precondition(locked.action == "index" && moved.action == "index" && moved.apiKey == nil)
        try add("new-session", text: "海岸摄影决定改拍灯塔，已拍好第一张照片。")
        try prepare(root, request: run)
        let snapshot = await SessionReadings.load(canPresent: { true })
        precondition(snapshot.sessions.map(\.originalID) == ["new-session"], "No desktop reading")
        precondition(snapshot.perspectives.count == 2, "Distinct stages of the same quotation were lost")
        let found = try await local.timelineSearch("蓝色时刻", filter: .init(category: .session), limit: 4, sessions: [])
        precondition(found.first?.id == "new-session" && found.first?.searchMatch?.kind == "摘要", "No cited L2 search")
        let candidates = try await local.agentReadings(scope: .matter, topic: "海岸摄影", limit: 5) { true }
        precondition(candidates.items.count == 2 && candidates.references.count == 2, "No traceable L3 candidates")
        let noClues = try await local.saveSessionPolicy(for: nil, history: false, l3: false, stopCluesOnly: true)
        precondition(noClues.l2 && !noClues.l3 && noClues.since == b.since && noClues.route == b.route)
        let hidden = try await local.agentReadings(scope: .matter, topic: "海岸摄影", limit: 5) { true }
        precondition(hidden.items.isEmpty && hidden.references.isEmpty)
        let remaining = await SessionReadings.load(canPresent: { true })
        precondition(remaining.perspectives.isEmpty && remaining.sessions.count == 1)
        try await local.remove("new-session")
        let withdrawn = await SessionReadings.load(canPresent: { true })
        precondition(withdrawn.sessions.isEmpty)
        let after = try await local.timelineSearch("蓝色时刻", filter: .init(category: .session), limit: 4, sessions: [])
        precondition(after.isEmpty)
        let c = try await local.saveSessionPolicy(for: chosen, history: true, l3: false)
        precondition(c.history)
        let d = try await local.saveSessionPolicy(for: chosen, history: false, l3: false)
        precondition(!d.history && d.since > a.since)
        let db = try SQL(Library.database)
        let keys = try db.run("SELECT value FROM policy WHERE key LIKE 'session_memory_%'")
        precondition(!keys.contains { $0["value"].contains("fixture-credential") || $0["value"].contains("https://") })
        try db.run("INSERT OR REPLACE INTO policy VALUES('chat','off')")
        let paused = try await local.sessionPolicy()
        let disabledRequest = try SessionWorker.Request(policy: paused, selected: chosen)
        precondition(disabledRequest.action == "index" && disabledRequest.apiKey == nil)
        let marker = Library.support.appendingPathComponent("TiMem/sessions/l3.enabled")
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: marker)
        let off = try await local.saveSessionPolicy(for: nil, history: true, l3: true)
        precondition(!off.l2 && !off.l3 && !off.history && off.route == d.route)
        precondition(!FileManager.default.fileExists(atPath: marker.path))
        let legacy = Library.support.appendingPathComponent("Runtime/session-memory/current")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let existing = try await local.sessionPolicy()
        precondition(existing.legacy)
        do {
            _ = try await local.saveSessionPolicy(for: chosen, history: true, l3: true)
            fatalError("The existing scheduler must retain ownership")
        } catch is LocalFailure { }
        print("PASS  clean install → local L1 → opt-in L2/L3 → search and cited candidates → withdrawal")
    }
}
