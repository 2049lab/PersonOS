import Foundation

/// Only this isolated test target substitutes the CLI entry point. Never pair,
/// read a real home directory, or send the synthetic packets to the network.
@main enum NodeMain {
    static let root = Library.support.appendingPathComponent("Node")
    static let agents = Set(LocalAgent.allCases)

    static func check(_ ok: Bool, _ label: String) throws {
        guard ok else { throw LocalFailure("Agent check failed: " + label) }
    }

    static func peer() -> PersonalHostPeer {
        PersonalHostPeer(id: UUID(), name: "Test", port: 4040, key: PersonalHostWire.secret(), rights: [.collect], sources: agents)
    }

    @discardableResult static func log(_ agent: LocalAgent, _ name: String, _ data: String) throws -> URL {
        let path = Library.agentHome.appendingPathComponent(agent.directory).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(data.utf8).write(to: path)
        return path
    }

    static func openCodeFixture() throws -> SQL {
        let path = Library.agentHome.appendingPathComponent(LocalAgent.opencode.directory)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try SQL(path)
        try db.run("PRAGMA journal_mode=WAL")
        try db.run("CREATE TABLE session_v2(id TEXT PRIMARY KEY,parent_id,title,directory,time_created)")
        try db.run("CREATE TABLE session_message(id TEXT PRIMARY KEY,session_id,type,time_created,seq INTEGER,data)")
        try db.run("INSERT INTO session_v2 VALUES('demo',NULL,'Workspace','/',1700000000123),('child','demo','','/',1)")
        try db.run("""
            INSERT INTO session_message VALUES
              ('a','demo','user',1700000000123,1,'{"text":"visible","files":[{"name":"private-file"}]}'),
              ('b','demo','assistant',1700000001456,2,'{"content":[{"type":"reasoning","text":"private-reasoning"},
                {"type":"text","text":"first"},{"type":"tool","text":"private-tool"},{"type":"text","text":"last"}]}'),
              ('c','demo','synthetic',1700000002345,3,'{"text":"private-synthetic"}'),
              ('d','child','user',1700000003123,1,'{"text":"private-child"}')
            """)
        return db
    }

    static func fixtures() throws -> SQL {
        try log(.claude, "sample/demo.jsonl",
                #"{"type":"user","sessionId":"demo","message":{"role":"user","content":"visible"}}"#)
        try log(.codex, "rollout-demo.jsonl", """
            {"type":"session_meta","payload":{"id":"demo"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"visible"}}
            {"type":"response_item","payload":{"type":"function_call_output","output":"private-tool-output"}}
            """)
        try log(.dsh, "sample.v3.jsonl", """
            {"type":"session","id":"demo","createdAt":1700000000000}
            {"type":"user/message","data":{"content":"visible"}}
            {"type":"assistant/message","data":{"message":{"content":[{"type":"text","text":"ok"},{"type":"thinking","text":"private-reasoning"}]}}}
            """)
        try log(.openclaw, "main/sessions/demo.jsonl", """
            {"type":"session","id":"demo"}
            {"type":"message","message":{"role":"user","content":[{"type":"text","text":"visible"}]}}
            {"type":"message","message":{"role":"toolResult","content":"private-tool-output"}}
            """)
        try log(.gemini, "project/chats/session-demo.json", """
            {"sessionId":"demo","startTime":"2026-04-07T01:00:00Z","messages":[
              {"type":"user","timestamp":"2026-04-07T01:00:00Z","content":"visible"},
              {"type":"gemini","timestamp":"2026-04-07T01:00:01Z","content":"ok","thoughts":[{"subject":"private-thought"}]}]}
            """)
        try log(.kimi, "workspace/demo/wire.jsonl", """
            {"timestamp":1704067200,"message":{"type":"TurnBegin","payload":{"user_input":[{"type":"text","text":"visible"}]}}}
            {"timestamp":1704067201,"message":{"type":"ContentPart","payload":{"type":"text","text":"ok"}}}
            {"timestamp":1704067202,"message":{"type":"TurnEnd","payload":{}}}
            """)
        try log(.kimi, "workspace/demo/agents/subagent/wire.jsonl", "private-child")
        try log(.gemini, "project/session-demo.json", "private-unrelated")
        try log(.claude, "sample/subagents/worker.jsonl", "{}")
        let path = Library.agentHome.appendingPathComponent(LocalAgent.hermes.directory)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try SQL(path)
        try db.run("PRAGMA journal_mode=WAL")
        try db.run("CREATE TABLE sessions(id TEXT PRIMARY KEY,started_at,parent_session_id)")
        try db.run("CREATE TABLE messages(id INTEGER PRIMARY KEY,session_id,timestamp,role,content)")
        try db.run("INSERT INTO sessions VALUES('demo',1700000000,NULL),('child',1700000000,'demo')")
        try db.run("""
            INSERT INTO messages VALUES(1,'demo',1700000000,'user','visible'),
            (2,'demo',1700000001,'tool','private-tool-output'), (3,'child',1700000002,'user','private-child')
            """)
        return db
    }

    static func all(_ settings: NodeSettings) async throws -> PersonalHostOutbox {
        let counts = try NodeAgents.preview(settings)
        try check(counts.count == agents.count && counts.values.allSatisfy { $0 == 1 }, "metadata preview")
        let target = peer()
        let outbox = try PersonalHostOutbox(folder: root, peer: target)
        for agent in agents {
            let pass = try await NodeAgents.scan(agent, history: .all, box: outbox)
            try check(pass.staged == 1 && pass.rejected == 0, agent.name + " discovery")
            let again = try await NodeAgents.scan(agent, history: .all, box: outbox)
            try check(again.staged == 0 && again.rejected == 0, agent.name + " unchanged checkpoint")
        }
        let cold = try PersonalHostOutbox(folder: root, peer: target)
        try check(try await cold.count(sources: []) == 0, "paused sources")
        try check(try await cold.count(sources: [.hermes]) == 1, "selective retry")
        for agent in agents {
            guard let item = try await cold.next(sources: [agent]) else { throw LocalFailure("Missing retry") }
            let body = String(decoding: try JSONEncoder().encode(PersonalHostCall.upload(item.packet)), as: UTF8.self)
            try check(body.contains("visible") && !body.contains("private-"), agent.name + " public text only")
            if agent == .opencode {
                let turns = item.packet.turns
                try check(turns.count == 2 && turns[0].at == 1700000000.123 &&
                          turns[1].text == "first\nlast" && turns[1].at == 1700000001.456, "OpenCode visible sequence and time")
            }
            try await cold.confirm(item, receipt: PersonalHostReceipt(id: "accepted", changed: true))
        }
        try check(try await cold.count() == 0, "confirmed")
        let bytes = try Data(contentsOf: root.appendingPathComponent(target.id.uuidString + ".sqlite3"))
        try check(bytes.range(of: Data("visible".utf8)) == nil, "encrypted outbox")
        return cold
    }

    static func newSessions(_ original: NodeSettings, _ db: SQL, _ openCode: SQL, _ all: PersonalHostOutbox) async throws {
        var settings = original
        settings.history = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, .new) })
        let target = peer()
        try await NodeAgents.prepare(settings, peer: target)
        let box = try PersonalHostOutbox(folder: root, peer: target)
        // An archived rollout, a resumed log and existing DB rows remain excluded.
        let codex = Library.agentHome.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codex.appendingPathComponent("archived_sessions"),
                                                withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: codex.appendingPathComponent("sessions/rollout-demo.jsonl"),
                                         to: codex.appendingPathComponent("archived_sessions/rollout-demo.jsonl"))
        try log(.claude, "sample/demo.jsonl",
                #"{"type":"user","sessionId":"demo","message":{"role":"user","content":"private-resumed"}}"#)
        // Migrating the on-disk format must not bring an excluded conversation back into scope.
        let originalFile = Library.agentHome.appendingPathComponent(".gemini/tmp/project/chats/session-demo.json")
        try FileManager.default.removeItem(at: originalFile)
        try log(.gemini, "project/chats/session-demo.jsonl", """
            {"sessionId":"demo","startTime":"2026-04-07T01:00:00Z"}
            {"id":"m1","type":"user","timestamp":"2026-04-07T01:00:01Z","content":"private-resumed"}
            """)
        let migrated = Library.agentHome.appendingPathComponent(".kimi-code/sessions/workspace/demo/agents/main/wire.jsonl")
        try FileManager.default.createDirectory(at: migrated.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"time":1704067200000,"type":"turn.prompt","input":[{"type":"text","text":"private-resumed"}]}"#.utf8)
            .write(to: migrated)
        try db.run("INSERT INTO messages VALUES(4,'demo',1700000003,'assistant','private-resumed')")
        try openCode.run("""
            INSERT INTO session_message VALUES('e','demo','user',1700000004123,4,'{"text":"private-resumed"}')
            """)
        for agent in agents {
            let pass = try await NodeAgents.scan(agent, history: .new, box: box)
            try check(pass.staged == 0 && pass.rejected == 0, agent.name + " previous sessions")
            if agent == .gemini || agent == .kimi { try check(pass.eligible == 0, "old CLI history re-entered scope") }
        }
        try log(.openclaw, "main/sessions/next.jsonl", """
            {"type":"session","id":"next"}
            {"type":"message","message":{"role":"user","content":"recent"}}
            """)
        try log(.gemini, "project/chats/session-next.jsonl", """
            {"sessionId":"next","startTime":"2026-04-07T01:00:00Z"}
            {"id":"m1","type":"user","timestamp":"2026-04-07T01:00:01Z","content":"recent"}
            """)
        let newKimi = Library.agentHome.appendingPathComponent(".kimi-code/sessions/workspace/next/agents/main/wire.jsonl")
        try FileManager.default.createDirectory(at: newKimi.deletingLastPathComponent(), withIntermediateDirectories: true)
        let wire = """
            {"time":1704067200000,"type":"turn.prompt","input":[{"type":"text","text":"recent"}]}
            {"time":1704067201000,"type":"context.append_loop_event","event":{"type":"content.part","part":{"type":"text","text":"ok"}}}
            """
        try Data(wire.utf8).write(to: newKimi)
        try db.run("INSERT INTO sessions VALUES('next',1700000004,NULL)")
        try db.run("INSERT INTO messages VALUES(5,'next',1700000004,'user','recent')")
        try openCode.run("INSERT INTO session_v2 VALUES('next',NULL,'Later','/',1700000005123)")
        try openCode.run("""
            INSERT INTO session_message VALUES('f','next','user',1700000005123,1,'{"text":"recent"}')
            """)
        try await NodeAgents.prepare(settings, peer: target)
        for agent in [LocalAgent.hermes, .openclaw, .opencode, .gemini, .kimi] {
            let pass = try await NodeAgents.scan(agent, history: .new, box: box)
            let item = try await box.next(sources: [agent])
            try check(pass.staged == 1 && item?.packet.turns.first?.text == "recent", "persistent new-only scope")
        }
        try check(try await NodeAgents.scan(.opencode, history: .all, box: box).staged == 1, "OpenCode history expansion")
        try check(try await NodeAgents.scan(.opencode, history: .all, box: all).staged == 2, "OpenCode WAL change")
        try openCode.run("""
            UPDATE session_message SET data='{"text":"updated"}' WHERE id='f'
            """)
        try check(try await NodeAgents.scan(.opencode, history: .all, box: all).staged == 1, "OpenCode changed session only")
        let restored = try await NodeAgents.scan(.hermes, history: .all, box: box)
        try check(restored.staged == 1, "history expansion preserves pending")
        let first = try await NodeAgents.scan(.hermes, history: .all, box: all)
        try check(first.staged == 2, "WAL change")
        try db.run("INSERT INTO messages VALUES(6,'next',1700000005,'assistant','later')")
        let second = try await NodeAgents.scan(.hermes, history: .all, box: all)
        try check(second.staged == 1, "WAL change stages only affected session")
    }

    static func migration(_ db: SQL) throws {
        let path = Library.agentHome.appendingPathComponent(LocalAgent.opencode.directory)
        guard let file = AgentFile(path) else { throw LocalFailure("Missing OpenCode fixture") }
        try db.run("CREATE TABLE session(id TEXT PRIMARY KEY,parent_id,title,directory,time_created)")
        try db.run("CREATE TABLE kv(key TEXT PRIMARY KEY,value)")
        try db.run("CREATE TABLE message(id TEXT PRIMARY KEY,session_id,time_created,data)")
        try db.run("CREATE TABLE part(id TEXT PRIMARY KEY,session_id,message_id,time_created,data)")
        try db.run("""
            INSERT INTO session VALUES ('demo',NULL,'Backup','/',1700000000123), ('child',NULL,'Backup','/',1),
              ('internal',NULL,'Internal',?,1), ('previous',NULL,'Old','/',1700000000123)
            """, [Library.support.appendingPathComponent("Pico/task").path])
        try db.run("""
            INSERT INTO message VALUES ('a','demo',1700000000123,'{"role":"user"}'),
              ('g','demo',1700000001000,'{"role":"assistant"}'), ('h','previous',1700000001000,'{"role":"user"}')
            """)
        try db.run("""
            INSERT INTO part VALUES
              ('a','demo','a',1,'{"type":"text","text":"private-duplicate"}'),
              ('b','demo','g',1,'{"type":"text","text":"middle"}'),
              ('c','previous','h',1,'{"type":"text","text":"historical"}'),
              ('d','previous','h',2,'{"type":"text","text":"private-tool","synthetic":true}')
            """)
        let index = try OpenCodeSessions(SQL.sessionDatabase(path)).index(file: path)
        try check(Set(index.map(\.id)) == ["demo", "next", "previous"] &&
                  index.first { $0.id == "demo" }?.title == "Workspace", "mixed schema root selection")
        let selected = try file.captures(from: .opencode, selecting: "demo")
        try check(selected.count == 1 && selected[0].turns?.map(\.text) ==
                  ["visible", "middle", "first\nlast", "private-resumed"], "mixed version order and deduplication")
        let previous = try file.captures(from: .opencode, selecting: "previous")
        try check(previous.first?.turns?.map(\.text) == ["historical"], "unmigrated v1 session")
        try db.run("""
            INSERT INTO kv VALUES('migration.v1-v2','{"phase":"completed"}')
            """)
        try check(try file.captures(from: .opencode, selecting: "previous").isEmpty, "migration resurrected backup")
        try check(try file.captures(from: .opencode, selecting: "child").isEmpty, "migration resurrected child")
        try check(try file.captures(from: .opencode, selecting: "demo' OR '1'='1").isEmpty, "session selection")
        try check((try? file.captures(from: .hermes)) == nil, "database read with another agent's permission")

        let fm = FileManager.default
        let alias = root.appendingPathComponent("other.db")
        try fm.linkItem(at: path, to: alias)
        try check(AgentFile(path) == nil && (try? file.captures(from: .opencode)) == nil, "linked database")
        try fm.removeItem(at: alias)
        let side = URL(fileURLWithPath: path.path + "-journal")
        try fm.createSymbolicLink(at: side, withDestinationURL: path)
        try check(AgentFile(path) == nil && (try? SQL.sessionDatabase(path)) == nil, "linked sidecar")
        try fm.removeItem(at: side)
    }

    static func transferCost() async throws {
        let box = try PersonalHostOutbox(folder: root, peer: peer())
        let path = try log(.codex, "rollout-size.jsonl", "{}")
        guard let file = AgentFile(path) else { throw LocalFailure("Missing sample log") }
        let caption = String(repeating: "sample ", count: 512)
        var turns = (0..<64).map { i in
            SessionTurn(role: i.isMultiple(of: 2) ? "user" : "assistant", text: caption, at: 1700000000 + Double(i))
        }
        turns[0].imageCount = 1
        turns[0].images = ["private-pixels" + String(repeating: "A", count: 1_048_576)]
        var entry = Capture(id: "session-" + Library.hash("cost"), kind: "conversation", url: "private-url",
                            title: "Sample", text: "private-envelope", source: "Codex", turns: turns)
        try await box.stage([entry], file: file, agent: .codex)
        guard let full = try await box.next(sources: [.codex]) else { throw LocalFailure("Missing initial packet") }
        let call = PersonalHostCall.upload(full.packet)
        let bytes = try JSONEncoder().encode(call)
        try check(!String(decoding: bytes, as: UTF8.self).contains("private-") &&
                  full.packet.turns[0].images == nil && full.packet.turns[0].imageCount == 1, "no pixels or envelope")
        let receipt = PersonalHostReceipt(id: "accepted", changed: true, count: turns.count,
                                    digest: PersonalHostTranscript.digest(turns[...]))
        // A delayed acknowledgement must not delete a newer pending revision.
        entry.turns?.append(SessionTurn(role: "user", text: "A short follow-up", at: 1700000100))
        try await box.stage([entry], file: file, agent: .codex)
        try await box.confirm(full, receipt: receipt)
        guard let delta = try await box.next(sources: [.codex]) else { throw LocalFailure("Lost new revision") }
        var budget = NodeAgents.UploadBudget()
        let admitted = try budget.admit(.upload(delta.packet))
        try check(admitted && delta.packet.turns.count == 1 && budget.bytes < bytes.count / 100, "delta bytes")
        print("Synthetic session JSON · initial \(bytes.count) B · follow-up \(budget.bytes) B")
        while try budget.admit(call) {}
        try check(budget.bytes <= NodeAgents.UploadBudget.limit &&
                  budget.bytes + bytes.count > NodeAgents.UploadBudget.limit, "attempt budget")
        try check(try await box.count() == 1, "budget preserves pending data")
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data((String(describing: error) + "\n").utf8))
            exit(1)
        }
    }

    static func mirror() throws {
        let optional = WorkerSource.allCases.filter(\.requiresInstallation)
        let old = NodeSettings(host: "inbox.example.ts.net", sources: [], connections: optional.map(\.connectionID))
        try check(NodeSettings.decode(JSONEncoder().encode(old)) == old, "withdraw uninstalled subscriptions")
        for source in optional {
            try FileManager.default.createDirectory(at: source.folder, withIntermediateDirectories: true)
            try Data(Library.hash("former account").utf8).write(to: source.token)
            try Data(Library.hash("former grant").utf8).write(to: source.grant)
            try check(source.worker == nil && (try? NodeConnections.preview(source.connectionID)) == nil,
                      "uninstalled subscription advertised for upload")
        }
        let directory = SourceDirectory(source: .wechat)
        let pin = Library.hash("fixture-account")
        let database = directory.database(pin)
        let root = WorkerSource.wechat.folder
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(pin.utf8).write(to: root.appendingPathComponent("connected"))
        let active = root.appendingPathComponent("enabled")
        try Data(pin.utf8).write(to: active)
        let db = try SQL(database)
        try db.run("CREATE TABLE hi_scope(kind TEXT, enabled INTEGER)")
        try db.run("INSERT INTO hi_scope VALUES('1',1),('2',0)")
        try db.run("CREATE TABLE preferences(id TEXT, listed INTEGER, mode TEXT)")
        try db.run("INSERT INTO preferences VALUES('ok',1,'normal'), ('hidden',1,'excluded'), ('group',1,'normal')")
        try db.run("CREATE TABLE chats(id TEXT, kind TEXT)")
        try db.run("INSERT INTO chats VALUES('ok','1'),('hidden','1'),('group','2')")
        try db.run("CREATE VIEW directory AS SELECT id,kind,'Sample' AS title,'' AS subtitle,1 AS sortkey,0 AS spoken FROM chats")
        try db.run("""
            CREATE VIEW eligible AS SELECT d.* FROM directory d JOIN preferences p USING(id)
            JOIN hi_scope USING(kind) WHERE listed AND mode!='excluded' AND enabled
            """)
        try db.run("CREATE TABLE messages(chat TEXT, mid TEXT, sent INTEGER, sender TEXT, body TEXT)")
        try db.run("""
            INSERT INTO messages VALUES('group','a',1800000015000,'sender','private-group'),
                ('hidden','b',1800000014000,'sender','private-hidden'),
                ('ok','c',1800000013000,'sender','token=private-secret'),
                ('ok','d',1800000012000,'sender','sample /tmp/private-path')
            """)
        for i in 0..<54 {
            try db.run("INSERT INTO messages VALUES('ok',?,1700000000000,'sender','sample')", [String(i)])
        }
        let scope = try NodeConnections.preview("wechat")
        try check(scope.count == 1, "active chat grant")
        let page = try NodeConnections.page("wechat", fingerprint: scope.fingerprint)
        let more = try NodeConnections.page("wechat", fingerprint: scope.fingerprint, after: page.next)
        let docs = page.documents + more.documents
        try check(page.next?.count == 64 && more.next == nil && Set(docs.map(\.id)).count == 55, "opaque pagination")
        try check(docs.allSatisfy { !$0.text.contains("private") }, "excluded chats, secrets and paths")
        func blocked(_ why: String) throws {
            do { try NodeConnections.check("wechat", fingerprint: scope.fingerprint, revision: page.revision) }
            catch { return }
            throw LocalFailure(why)
        }
        try NodeConnections.check("wechat", fingerprint: scope.fingerprint, revision: page.revision)
        try db.run("UPDATE hi_scope SET enabled=1 WHERE kind='2'")
        try blocked("scope expansion")
        try check(try NodeConnections.preview("wechat").fingerprint != scope.fingerprint, "pinned permissions")
        try db.run("UPDATE hi_scope SET enabled=0 WHERE kind='2'")
        try FileManager.default.removeItem(at: active)
        try blocked("paused connector")
        try Data(Library.hash("switched-account").utf8).write(to: active)
        try blocked("wrong account")
        print("PASS · local WeChat subscription scope, pagination, filters, pause and account change")
    }

    static func run() async throws {
        guard let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"],
              !FileManager.default.fileExists(atPath: home) else { throw LinkFailure() }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let settings = NodeSettings(host: "inbox.example.ts.net", sources: agents.map(\.id))
        try check(Set(NodeSettings.agentsInOrder) == Set(agents.map(\.id)), "terminal and worker source list")
        try settings.validate()
        let db = try fixtures()
        let openCode = try openCodeFixture()
        let outbox = try await all(settings)
        try await newSessions(settings, db, openCode, outbox)
        try migration(openCode)
        try await transferCost()
        try mirror()
        print("PASS · \(agents.count) agent sources, history scopes, WAL, retries and transfer limits")
    }
}
