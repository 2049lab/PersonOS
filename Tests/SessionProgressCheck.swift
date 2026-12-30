import Darwin
import Foundation

/// Use an empty synthetic home. No process, model or provider is needed.
@main enum SessionProgressCheck {
    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil &&
                     Library.support.standardizedFileURL.path == root.appendingPathComponent("library").path)
        let folder = Library.support.appendingPathComponent("TiMem/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("progress.json")
        var row: [String: Any] = [
            "version": 1, "pid": getpid(), "state": "running", "stage": "l2",
            "completed": 2, "total": 8, "pending": 6, "retry": 1, "blocked": 0, "in_flight": 2,
            "started_at": 100, "updated_at": 111, "elapsed": 11
        ]
        func publish() throws {
            try JSONSerialization.data(withJSONObject: row).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        try publish()
        let live = SessionProgress.read()
        precondition(live?.fraction == 0.25 && live?.inFlight == 2 && live?.elapsed == 11)
        precondition(live?.unitTitle == "片段" && live?.l2Sessions == nil)
        row["l1_sessions"] = 14
        row["l2_sessions"] = 7
        try publish()
        let newer = SessionProgress.read()
        precondition(newer?.l1Sessions == 14 && newer?.l2Sessions == 7)
        precondition(SessionProgress.read(pid: getpid() + 1) == nil)
        row["pid"] = Int32.max
        try publish()
        precondition(SessionProgress.read()?.state == "interrupted")
        row["state"] = "paused"
        row["total"] = 0
        try publish()
        let unknown = SessionProgress.read()
        precondition(unknown?.state == "paused" && unknown?.fraction == nil)
        row["stage"] = "bad"
        try publish()
        precondition(SessionProgress.read() == nil)
        row["stage"] = "l2"
        row["pending"] = -1
        try publish()
        precondition(SessionProgress.read() == nil)
        row["pending"] = 6
        try publish()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        precondition(SessionProgress.read() == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let original = folder.appendingPathComponent("other.json")
        try FileManager.default.moveItem(at: file, to: original)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: original)
        precondition(SessionProgress.read() == nil)
        try FileManager.default.removeItem(at: file)

        let local = LocalStore.shared
        let first = try await local.sessionPolicy()
        precondition(!first.paused && !first.legacy)
        let provider: [String: Any] = ["api": "openai-completions", "apiKey": "fixture",
                                       "baseUrl": "https://example.invalid/v1", "models": [["id": "fiction"]]]
        let model = try PAModel.catalog(JSONSerialization.data(withJSONObject: ["providers": ["test": provider]]))[0]
        let grant = try await local.saveSessionPolicy(for: model, history: false, l3: false)
        let paused = try await local.setSessionPaused(true)
        precondition(paused.paused && !paused.canSend && paused.l2 && !paused.history)
        _ = try await local.setSessionPaused(true)
        let audits = try SQL(Library.database, readOnly: true).run("SELECT count(*) AS n FROM audit WHERE action = '会话整理 · 暂停'")
        precondition(audits.first?["n"] == "1")
        let restored = try SessionPolicy(SQL(Library.database, readOnly: true))
        precondition(restored.paused && restored.generation == grant.generation && restored.since == grant.since)
        let request = try SessionWorker.Request(policy: restored, selected: model)
        precondition(request.apiKey == nil && request.action != "run")
        let resumed = try await local.setSessionPaused(false)
        precondition(resumed.canSend && resumed.route == grant.route && resumed.generation == grant.generation)
        precondition(resumed.since == grant.since)
        _ = try await local.setSessionPaused(true)
        let restricted = try await local.saveSessionPolicy(for: nil, history: false, l3: false)
        precondition(restricted.paused && !restricted.l2)
        let after = try await local.setSessionPaused(false)
        precondition(!after.paused && !after.canSend)

        guard let canonical = realpath(folder.path, nil) else { throw LocalFailure("Invalid fixture") }
        defer { free(canonical) }
        let canonicalFolder = URL(fileURLWithPath: String(cString: canonical))
        let path = canonicalFolder.appendingPathComponent("reading.sqlite3")
        precondition(!FileManager.default.fileExists(atPath: path.path))
        do {
            let db = try SQL(path)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
            try db.run("PRAGMA journal_mode = WAL")
            try db.run("CREATE TABLE sessions(id TEXT PRIMARY KEY)")
            try db.run("CREATE TABLE parts(id TEXT, answer TEXT, retry INT)")
            try db.run("INSERT INTO sessions VALUES('a'),('b'),('c'),('d')")
            try db.run("INSERT INTO parts VALUES('a','{}',0),('b','{}',0),('b',NULL,NULL),('d',NULL,5)")
            try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        // Some versions of Apple's SQLite persist even the empty sidecars.
        // Only this synthetic, checkpointed database has been closed here.
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: path.path + suffix) {
            try FileManager.default.removeItem(atPath: path.path + suffix)
        }
        func noSidecars() -> Bool {
            ["-wal", "-shm"].allSatisfy { !FileManager.default.fileExists(atPath: path.path + $0) }
        }
        precondition(noSidecars())
        let originalDatabase = try Data(contentsOf: path)
        let missing = canonicalFolder.appendingPathComponent("missing.sqlite3")
        do {
            _ = try SQL(missing, existingQueryOnly: true)
            fatalError("Query-only connections must not create missing databases")
        } catch is LocalFailure {}
        precondition(!FileManager.default.fileExists(atPath: missing.path))
        // A legacy reader may succeed on newer SQLite builds, but must never
        // create sidecars when read-only access is unavailable.
        _ = try? SessionWorker.storedCounts(legacy: true)
        precondition(noSidecars())
        let closedCounts = try SessionWorker.storedCounts()
        precondition(closedCounts?.total == 4 && closedCounts?.summaries == 1)
        do {
            let connection = try SQL(path, existingQueryOnly: true)
            let mode = try connection.run("PRAGMA query_only")
            precondition(mode.first?["query_only"] == "1")
            do {
                try connection.run("DELETE FROM sessions")
                fatalError("Query-only connection allowed writes")
            } catch is LocalFailure {}
        }
        let afterReading = try Data(contentsOf: path)
        precondition(afterReading == originalDatabase)

        let legacy = Library.support.appendingPathComponent("Runtime/session-memory/current")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        do {
            _ = try await local.setSessionPaused(true)
            fatalError("Independent session processing was modified")
        } catch is LocalFailure {}
        let db = try SQL(path)
        try db.run("INSERT INTO sessions VALUES('new')")
        let counts = try SessionWorker.storedCounts()
        precondition(counts?.total == 5 && counts?.summaries == 1 && counts?.pending == 1 && counts?.blocked == 1)
        withExtendedLifetime(db) {}
        print("PASS private progress, interrupted worker, durable pause/resume, withdrawal and read-only legacy counts")
    }
}
