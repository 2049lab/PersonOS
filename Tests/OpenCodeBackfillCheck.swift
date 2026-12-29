import Foundation

/// Exercises the production SQLite reader and archive under an isolated PERSONOS_HOME.
@main enum OpenCodeBackfillCheck {
    actor Progress {
        var counts = [Int]()
        func note(_ state: AgentProgress) { counts.append(state.pending) }
    }

    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw LocalFailure(message) }
    }

    static func file() throws -> AgentFile {
        guard let file = AgentFile(Library.agentHome.appendingPathComponent(LocalAgent.opencode.directory))
        else { throw LocalFailure("Missing synthetic database") }
        return file
    }

    static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil,
              Library.agentHome.path.hasPrefix(Library.support.path + "/fixture"),
              !FileManager.default.fileExists(atPath: Library.database.path)
        else { throw LocalFailure("Use an empty test home") }
        let root = Library.agentHome.appendingPathComponent(LocalAgent.opencode.directory)
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = try SQL(root)
        try source.run("PRAGMA journal_mode=WAL")
        try source.run("CREATE TABLE session_v2(id TEXT PRIMARY KEY,parent_id,title,directory,time_created INTEGER)")
        try source.run("CREATE TABLE session_message(id TEXT PRIMARY KEY,session_id,type,time_created INTEGER,seq INTEGER,data)")
        try source.run("CREATE INDEX by_session ON session_message(session_id,seq)")
        for number in 0..<25 {
            let id = String(number)
            let question = number == 24 ? String(repeating: "maple ", count: 15_000) : "Question " + id
            try source.run("INSERT INTO session_v2 VALUES(?,NULL,'Sample','/',?)", [id, String(1700000000000 + number)])
            try source.run("""
                INSERT INTO session_message VALUES
                (?1||'q',?1,'user',1700000000000,1,json_object('text',?2)),
                (?1||'a',?1,'assistant',1700000000001,2,'{"content":[{"type":"text","text":"Reply"}]}')
                """, [id, question])
        }
        try source.run("UPDATE session_v2 SET parent_id='0' WHERE id='1'")
        try source.run("UPDATE session_v2 SET directory=? WHERE id='2'", [Library.support.appendingPathComponent("Pico/job").path])
        try source.run("UPDATE session_message SET data='{' WHERE id='23q'")
        let store = LocalStore()
        try await store.access("sync:opencode", enable: true)
        try await store.access("restore:session-" + Library.hash("opencode:3"), enable: false)
        let initial = try file()
        let probe = Progress()
        do {
            _ = try await store.syncOpenCode(initial) { progress in
                await probe.note(progress)
                if progress.pending == 15 { try? await store.access("sync:opencode", enable: false) }
            }
            throw LocalFailure("A revoked import continued")
        } catch is CancellationError {}
        let receipts = try SQL(Library.database, readOnly: true)
        func count(_ table: String) throws -> Int {
            try Int(receipts.run("SELECT COUNT(*) AS n FROM " + table).first?["n"] ?? "") ?? -1
        }
        try check(await probe.counts == [23, 15], "Expected bounded, newest-first pages")
        try check(try count("opencode_checkpoints") == 7 && count("agent_files") == 0, "First page receipts")
        try await store.access("sync:opencode", enable: true)
        let resumed = Progress()
        let retry = try await store.syncOpenCode(initial) { await resumed.note($0) }
        try check(await resumed.counts.first == 16, "Resume repeated successful rows")
        try check(retry.failed == 1 && retry.saved == 14, "A corrupt session blocked unrelated roots")
        try check(try count("opencode_checkpoints") == 21 && count("agent_files") == 0, "Premature file receipt")
        try source.run("UPDATE session_message SET data='{\"text\":\"Repaired\"}' WHERE id='23q'")
        let recovered = try file()
        let fixed = try await store.syncOpenCode(recovered) { _ in }
        try check(fixed.failed == 0 && fixed.saved == 1, "Recovery did not isolate the repaired turn")
        try check(try count("agent_files") == 1 && count("opencode_checkpoints") == 22, "Final receipts")
        try check(try await store.pendingFiles([recovered], for: .opencode).isEmpty, "Unchanged database replayed")
        try source.run("DELETE FROM session_message WHERE id='22a'")
        try source.run("UPDATE session_message SET data='{\"text\":\"Changed\"}' WHERE id='21q'")
        let rolledBack = try file()
        let applied = try await store.syncOpenCode(rolledBack) { _ in }
        try check(applied.saved == 1 && applied.failed == 1, "Single archive failure blocked next update")
        try check(try await store.pendingFiles([rolledBack], for: .opencode).count == 1, "Skipped an unresolved error")
        print("PASS OpenCode paging, revocation, resume, malformed input, WAL, replay and archive rejection")
    }
}
