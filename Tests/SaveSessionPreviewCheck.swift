import Foundation

/// A two-session source exercises single-item selection without any configured
/// agent, model, desktop window or access to the user's home.
@main @MainActor enum SaveSessionPreviewCheck {
    @MainActor final class Gate { var open = true }

    static func denied(_ action: () async throws -> Void) async throws {
        do {
            try await action()
            fatalError("Expected refusal")
        } catch is LocalFailure {} catch is CancellationError {}
    }

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil &&
                     Library.support.standardizedFileURL.path == root.appendingPathComponent("library").path)
        precondition(!FileManager.default.fileExists(atPath: Library.database.path))
        let file = Library.agentHome.appendingPathComponent(LocalAgent.hermes.directory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = try SQL(file)
        try source.run("CREATE TABLE sessions(id TEXT, title TEXT, parent_session_id TEXT, started_at REAL)")
        try source.run("CREATE TABLE messages(id INTEGER PRIMARY KEY,session_id TEXT,role TEXT,content TEXT,timestamp REAL)")
        try source.run("INSERT INTO sessions VALUES('a','路线',NULL,1700000000),('b','拍照',NULL,1700000100)")
        try source.run("""
            INSERT INTO messages(session_id,role,content,timestamp) VALUES
            ('a','user','走哪条路线？',1700000000),('a','assistant','西线。',1700000010),
            ('a','tool','不保存工具调用',1700000011),('b','user','其他会话',1700000100)
            """)
        let events = try await SessionIndex().scan(home: Library.agentHome).events
        guard let entry = events.first(where: { $0.session?.id == "a" })?.session, events.count == 2
        else { throw LocalFailure("Missing fixture") }
        let gate = Gate()
        let library = try Archive()
        let policies = try library.db.run("SELECT key,value FROM policy ORDER BY key").map(\.values)
        try await denied { _ = try await SaveSessionPreview.open(entry) { false } }
        let first = try await SaveSessionPreview.open(entry) { gate.open }
        precondition(first.turns.map(\.role) == ["user", "assistant"])
        gate.open = false
        try await denied { _ = try await first.save() }
        gate.open = true
        try library.db.run("INSERT OR REPLACE INTO policy VALUES('agents','off')")
        try await denied { _ = try await first.save() }
        try library.db.run("DELETE FROM policy WHERE key='agents'")
        try library.db.run("INSERT OR REPLACE INTO policy VALUES('session_memory_generation',?)", [UUID().uuidString])
        try await denied { _ = try await first.save() }
        try library.db.run("DELETE FROM policy WHERE key='session_memory_generation'")
        try library.db.run("INSERT OR REPLACE INTO policy VALUES('restore:'||?, 'off')", [entry.key])
        try await denied { _ = try await first.save() }
        try library.db.run("DELETE FROM policy WHERE key='restore:'||?", [entry.key])
        try source.run("UPDATE messages SET content='东线。' WHERE role='assistant'")
        try await denied { _ = try await first.save() }
        let missing = try library.get(entry.key)
        precondition(missing == nil)

        let preview = try await SaveSessionPreview.open(entry) { gate.open }
        let cancelled = Task { @MainActor in try await preview.save() }
        cancelled.cancel()
        try await denied { _ = try await cancelled.value }
        let changed = try await preview.save()
        let duplicate = try await preview.save()
        precondition(changed && !duplicate)
        let saved = try library.dialogue(entry.key)
        precondition(saved.map(\.text) == ["走哪条路线？", "东线。"] && saved.map(\.at) == preview.turns.map(\.at))
        let ids = try library.db.run("SELECT id FROM originals").map { $0["id"] }
        let files = try library.db.run("SELECT 1 FROM agent_files")
        let after = try library.db.run("SELECT key,value FROM policy ORDER BY key").map(\.values)
        precondition(ids == [entry.key] && files.isEmpty && after == policies)
        let writes = try library.db.run("SELECT 1 FROM audit WHERE channel='agents' AND action IN ('保存','更新')")
        precondition(writes.count == 1)
        try library.remove(entry.key)
        try await denied { _ = try await preview.save() }

        let log = Library.agentHome.appendingPathComponent(".codex/archived_sessions/rollout-fixture.jsonl")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = """
            {"type":"session_meta","timestamp":"2024-01-01T10:00:00Z","payload":{"id":"fixture"}}
            {"type":"event_msg","timestamp":"2024-01-01T10:00:01Z","payload":{"type":"user_message","message":"归档路线"}}
            """
        try Data(raw.utf8).write(to: log)
        let again = try await SessionIndex().scan(home: Library.agentHome)
        guard let archived = again.events.first(where: { $0.session?.id == "fixture" })?.session else {
            throw LocalFailure("Missing archived session")
        }
        let snapshot = try await SaveSessionPreview.open(archived) { true }
        try Data(raw.utf8).write(to: log, options: .atomic)
        try await denied { _ = try await snapshot.save() }
        let reopened = try await SaveSessionPreview.open(archived) { true }
        let imported = try await reopened.save()
        let archivedTurns = try library.dialogue(archived.key)
        precondition(imported && archivedTurns.map(\.text) == ["归档路线"])
        print("PASS selected preview only, lock, withdrawal, changed source, idempotency, no sync or restore")
    }
}
