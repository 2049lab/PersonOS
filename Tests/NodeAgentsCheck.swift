import Foundation

/// Only this isolated test target substitutes the CLI entry point. Never pair,
/// read a real home directory, or send the synthetic packets to the network.
@main enum NodeMain {
    static let root = Library.support.appendingPathComponent("Node")
    static let agents = Set(LocalAgent.allCases)

    static func check(_ ok: Bool, _ label: String) throws {
        guard ok else { throw LocalFailure("Agent check failed: " + label) }
    }

    static func peer() -> StudioPeer {
        StudioPeer(id: UUID(), name: "Test", port: 4040, key: StudioWire.secret(), rights: [.collect], sources: agents)
    }

    @discardableResult static func log(_ agent: LocalAgent, _ name: String, _ data: String) throws -> URL {
        let path = Library.agentHome.appendingPathComponent(agent.directory).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(data.utf8).write(to: path)
        return path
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

    static func all(_ settings: NodeSettings) async throws -> StudioOutbox {
        let counts = try NodeAgents.preview(settings)
        try check(counts.count == agents.count && counts.values.allSatisfy { $0 == 1 }, "metadata preview")
        let target = peer()
        let outbox = try StudioOutbox(folder: root, peer: target)
        for agent in agents {
            let pass = try await NodeAgents.scan(agent, history: .all, box: outbox)
            try check(pass.staged == 1 && pass.rejected == 0, agent.name + " discovery")
            let again = try await NodeAgents.scan(agent, history: .all, box: outbox)
            try check(again.staged == 0 && again.rejected == 0, agent.name + " unchanged checkpoint")
        }
        let cold = try StudioOutbox(folder: root, peer: target)
        try check(try await cold.count(sources: []) == 0, "paused sources")
        try check(try await cold.count(sources: [.hermes]) == 1, "selective retry")
        for agent in agents {
            guard let item = try await cold.next(sources: [agent]) else { throw LocalFailure("Missing retry") }
            let body = String(decoding: try JSONEncoder().encode(StudioCall.upload(item.packet)), as: UTF8.self)
            try check(body.contains("visible") && !body.contains("private-"), agent.name + " public text only")
            try await cold.confirm(item, receipt: StudioReceipt(id: "accepted", changed: true))
        }
        try check(try await cold.count() == 0, "confirmed")
        let bytes = try Data(contentsOf: root.appendingPathComponent(target.id.uuidString + ".sqlite3"))
        try check(bytes.range(of: Data("visible".utf8)) == nil, "encrypted outbox")
        return cold
    }

    static func newSessions(_ original: NodeSettings, _ db: SQL, _ all: StudioOutbox) async throws {
        var settings = original
        settings.history = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, .new) })
        let target = peer()
        try await NodeAgents.prepare(settings, peer: target)
        let box = try StudioOutbox(folder: root, peer: target)
        // An archived rollout, a resumed log and existing DB rows remain excluded.
        let codex = Library.agentHome.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codex.appendingPathComponent("archived_sessions"),
                                                withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: codex.appendingPathComponent("sessions/rollout-demo.jsonl"),
                                         to: codex.appendingPathComponent("archived_sessions/rollout-demo.jsonl"))
        try log(.claude, "sample/demo.jsonl",
                #"{"type":"user","sessionId":"demo","message":{"role":"user","content":"private-resumed"}}"#)
        try db.run("INSERT INTO messages VALUES(4,'demo',1700000003,'assistant','private-resumed')")
        for agent in agents {
            let pass = try await NodeAgents.scan(agent, history: .new, box: box)
            try check(pass.staged == 0 && pass.rejected == 0, agent.name + " previous sessions")
        }
        try log(.openclaw, "main/sessions/next.jsonl", """
            {"type":"session","id":"next"}
            {"type":"message","message":{"role":"user","content":"recent"}}
            """)
        try db.run("INSERT INTO sessions VALUES('next',1700000004,NULL)")
        try db.run("INSERT INTO messages VALUES(5,'next',1700000004,'user','recent')")
        try await NodeAgents.prepare(settings, peer: target)
        for agent in [LocalAgent.hermes, .openclaw] {
            let pass = try await NodeAgents.scan(agent, history: .new, box: box)
            let item = try await box.next(sources: [agent])
            try check(pass.staged == 1 && item?.packet.turns.first?.text == "recent", "persistent new-only scope")
        }
        let restored = try await NodeAgents.scan(.hermes, history: .all, box: box)
        try check(restored.staged == 1, "history expansion preserves pending")
        let first = try await NodeAgents.scan(.hermes, history: .all, box: all)
        try check(first.staged == 2, "WAL change")
        try db.run("INSERT INTO messages VALUES(6,'next',1700000005,'assistant','later')")
        let second = try await NodeAgents.scan(.hermes, history: .all, box: all)
        try check(second.staged == 1, "WAL change stages only affected session")
    }

    static func transferCost() async throws {
        let box = try StudioOutbox(folder: root, peer: peer())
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
        let call = StudioCall.upload(full.packet)
        let bytes = try JSONEncoder().encode(call)
        try check(!String(decoding: bytes, as: UTF8.self).contains("private-") &&
                  full.packet.turns[0].images == nil && full.packet.turns[0].imageCount == 1, "no pixels or envelope")
        let receipt = StudioReceipt(id: "accepted", changed: true, count: turns.count,
                                    digest: StudioTranscript.digest(turns[...]))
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
        let directory = SourceDirectory(source: .wechat)
        let pin = Library.hash("fixture-account")
        let database = directory.database(pin)
        let root = HiSource.wechat.folder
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
        let settings = NodeSettings(host: "studio.example.ts.net", sources: agents.map(\.id))
        let db = try fixtures()
        let outbox = try await all(settings)
        try await newSessions(settings, db, outbox)
        try await transferCost()
        try mirror()
        print("PASS · five agent sources, history scopes, WAL, retries and transfer limits")
    }
}
