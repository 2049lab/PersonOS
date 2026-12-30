import Foundation

/// Run with a disposable library and the packaged, offline archive reader.
@main @MainActor enum SessionFlowSourcesCheck {
    typealias Flow = SessionFlowSources

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil &&
                     Library.support.standardizedFileURL.path == root.appendingPathComponent("library").path)
        precondition(!FileManager.default.fileExists(atPath: Library.database.path))
        let archive = try Archive()
        let when = 1_700_000_000.0
        let turns = [SessionTurn(role: "user", text: "周末走哪条路线？", at: when),
                     SessionTurn(role: "assistant", text: "走西线。", at: when + 9)]
        let original = Capture(id: "route", kind: "conversation", url: "", title: "路线",
                               text: "我\n周末走哪条路线？\n\nCodex\n走西线。", source: "Codex",
                               created: when, updated: when + 9, occurred: when, turns: turns)
        try archive.save(original, channel: "agents")
        let rows = try await Flow.load { true }
        guard rows.count == 1, let row = rows.first else { throw LocalFailure("Missing original") }
        precondition(row.id == "route" && row.l1 == .pending && row.l2 == .pending && row.l3 == .pending)
        let dialogue = try await Flow.dialogue(row) { true }
        precondition(dialogue.map(\.role) == turns.map(\.role) && dialogue.map(\.at) == turns.map(\.at))
        precondition(dialogue.map(\.text) == turns.map(\.text))
        let locked = try await Flow.load { false }
        precondition(locked.isEmpty)
        let folder = Library.support.appendingPathComponent("TiMem/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let manifest = try Data(contentsOf: root.appendingPathComponent("Resources/Kristal/session_recipe.json"))
        let recipe = try JSONDecoder().decode([String: String].self, from: manifest)["recipe"]!
        let model = "fixture/" + String(repeating: "a", count: 64)
        let expected = Library.hash("[\"\(recipe)\",\"\(model)\"]")
        for (key, value) in ["generation": UUID().uuidString, "route": model, "l2": "on", "l3": "on"] {
            try archive.db.run("INSERT OR REPLACE INTO policy VALUES(?,?)", ["session_memory_" + key, value])
        }
        for name in ["timeline.enabled", "l3.enabled"] {
            let file = folder.appendingPathComponent(name)
            try Data().write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        let file = folder.appendingPathComponent("reading.sqlite3")
        let db = try SQL(file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try db.run("CREATE TABLE state(id INTEGER, stamp TEXT)")
        try db.run("CREATE TABLE authority(access TEXT)")
        try db.run("INSERT INTO authority VALUES(?)", [Library.hash("[[],[]]")])
        try db.run("CREATE TABLE sessions(id TEXT PRIMARY KEY,item TEXT,version INTEGER,recipe TEXT,devices TEXT)")
        try db.run("INSERT INTO sessions VALUES('route',?,?,?,'[]')", [row.item, String(row.version), expected])
        try db.run("CREATE TABLE contributions(id TEXT)")
        try db.run("INSERT INTO contributions VALUES('route')")
        try db.run("CREATE TABLE parts(id TEXT,position INTEGER,retry REAL,answer TEXT)")
        try db.run("INSERT INTO parts VALUES('route',0,1,NULL)")
        let retry = try await Flow.load { true }
        precondition(retry.first?.l1 == .completed && retry.first?.l2 == .retry)
        try db.run("UPDATE parts SET retry=NULL")
        let blocked = try await Flow.load { true }
        precondition(blocked.first?.l2 == .blocked)
        try db.run("UPDATE parts SET retry=0,answer='not a readable body'")
        try db.run("INSERT INTO parts VALUES('route',-1,0,NULL)")
        let partial = try await Flow.load { true }
        precondition(partial.first?.l2 == .processing && partial.first?.l3 == .pending)
        try db.run("UPDATE parts SET answer='{}' WHERE position=-1")
        for stage in ["changes", "paths", "structure", "assignments"] {
            try db.run("CREATE TABLE session_\(stage)(id TEXT,version INTEGER,state TEXT,retry REAL,events TEXT)")
            try db.run("INSERT INTO session_\(stage) VALUES('route',?,'done',0,'[]')", [String(row.version)])
        }
        let empty = try await Flow.load { true }
        precondition(empty.first?.l2 == .completed && empty.first?.l3 == .empty)
        try db.run("UPDATE session_structure SET events='[{}]'")
        try db.run("UPDATE session_assignments SET state='invalid'")
        let split = try await Flow.load { true }
        precondition(split.first?.structure == .completed && split.first?.assignments == .blocked)
        precondition(split.first?.l3 == .blocked)
        try archive.db.run("UPDATE policy SET value='off' WHERE key='session_memory_l3'")
        let cluesOff = try await Flow.load { true }
        precondition(cluesOff.first?.structure == .pending && cluesOff.first?.l3 == .pending)
        try archive.db.run("UPDATE policy SET value='on' WHERE key='session_memory_l3'")
        try db.run("UPDATE session_assignments SET state='done'")
        try db.run("UPDATE session_paths SET version=version+1")
        let stale = try await Flow.load { true }
        precondition(stale.first?.paths == .stale && stale.first?.l3 == .stale)
        try db.run("UPDATE sessions SET version=version+1")
        let obsolete = try await Flow.load { true }
        precondition(obsolete.first?.l1 == .stale && obsolete.first?.l2 == .stale)
        try archive.db.run("INSERT OR REPLACE INTO policy VALUES('restore:route','off')")
        let hidden = try await Flow.load { true }
        precondition(hidden.isEmpty)
        do {
            _ = try await Flow.dialogue(row) { true }
            fatalError("Revoked original was opened")
        } catch is LocalFailure {}
        try archive.db.run("DELETE FROM policy WHERE key='restore:route'")
        var newer = original
        newer.turns?.append(SessionTurn(role: "user", text: "定了。", at: when + 20))
        newer.text += "\n\n我\n定了。"
        newer.updated = when + 20
        try archive.save(newer, channel: "agents")
        do {
            _ = try await Flow.dialogue(row) { true }
            fatalError("Stale original was opened")
        } catch is LocalFailure {}
        try archive.db.run("INSERT OR REPLACE INTO policy VALUES('agents','off')")
        let disabled = try await Flow.load { true }
        precondition(disabled.isEmpty)
        print("PASS scoped originals, turn times, stage metadata, stale versions, withdrawal and lock")
    }
}
