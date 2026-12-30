import Foundation

/// Synthetic, isolated approval fixtures. No session database or remote model is required.
@main @MainActor enum AgentReadingCheck {
    static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Agent L3 check failed at line \(line)") }
    }

    static let sid = "0123456789abcdef"
    static let first = [sid, "2025-04-01 23:59:00", "U1", "先看东边路线"]
    static let last = [sid, "2025-04-02 00:01:00", "U3", "再比较西边路线"]
    static let links: [[String: Any]] = [
        ["label": "U1", "at": 1743523140.25, "pointer": "turn-000000000"],
        ["label": "U3", "at": 1743523260.5, "pointer": "turn-000000002"]
    ]

    static func snapshot(pointers: [[String: Any]]? = nil) throws -> SessionReadings.Snapshot {
        let row: [String: Any] = [
            "id": sid, "key": "session-fiction", "item": "item-fiction", "version": 3,
            "agent": "Test", "title": "周末路线", "summary": "换一条路线。",
            "first": 1743523140, "end": 1743523260.5, "count": 2,
            "turns": [Array(first.dropFirst()), Array(last.dropFirst())],
            "refs": [["label": "U2", "at": 1743523260.5, "pointer": "turn-000000002",
                      "quote": last[3], "role": "user"]],
            "pointers": pointers ?? links
        ]
        func event(_ id: String, _ kind: String) -> [String: Any] {
            ["id": id, "topic": "周末路线", "kind": kind, "title": "路线调整",
             "summary": "周末改走西线。", "refs": [first, last], "stage": "调整", "background": "", "next": ""]
        }
        let data: [String: Any] = [
            "sessions": [row], "reviewed": [], "automatic": [event("ai-route", "调整")],
            "perspectives": [event("path-route", "project"), event("path-goal", "goal")]
        ]
        return try SessionReadings.decode(JSONSerialization.data(withJSONObject: data))
    }

    static func main() async {
        do {
            try run()
            if CommandLine.arguments.contains("--published") { try await approval() }
            print("PASS  single-use L3 candidates and exact current evidence")
        } catch {
            print(error)
            exit(1)
        }
    }

    static func run() throws {
        let snapshot = try snapshot()
        try check(snapshot.changes.first?.refs.compactMap(\.pointer) == ["turn-000000000", "turn-000000002"])
        for (scope, count) in [(ContextScope.memory, 3), (.matter, 1), (.goal, 1), (.session, 0), (.all, 0)] {
            try check(AgentReading.matches(snapshot, scope: scope, topic: "路线").count == count)
        }
        for (query, manual, literal) in [("路线", false, false), ("路线", true, true), ("#路线", true, false),
                                          ("", true, false), ("/路线", true, false)] {
            try check(AgentReading.topic(query, scope: .memory, manualMac: manual, literalOnly: literal) == nil)
        }
        let partial = try Self.snapshot(pointers: [links[0]])
        try check(AgentReading.matches(partial, scope: .memory, topic: "路线").isEmpty)
        let row = ["channel": "agents", "kind": "conversation", "item_id": "item-fiction",
                   "id": "session-fiction", "version": "3", "body": first[3] + "\n" + last[3]]
        let turns = [SessionTurn(role: "user", text: first[3], at: 1743523140.25),
                     SessionTurn(role: "assistant", text: "虚构助手", at: 1743523141.5),
                     SessionTurn(role: "user", text: last[3], at: 1743523260.5)]
        guard let candidate = AgentReading.matches(snapshot, scope: .memory, topic: "东边").first,
              let (item, proof) = candidate.verified(in: DBRow(values: row), turns: turns, scope: .memory) else {
            throw LocalFailure("No fully verified candidate")
        }
        try check(proof.localOnly && item.text.contains(first[3]) && item.text.contains(last[3]))
        try check(AgentCandidates(items: [item], references: [item.id: proof]).oneTimeIDs == [item.id])
        try check((try? AgentCandidates.studio(StudioReply(items: [item]), term: "路线", scope: .memory)) == nil)
        for (key, value) in [("channel", "notes"), ("item_id", "other"), ("version", "4"), ("body", first[3])] {
            var stale = row
            stale[key] = value
            try check(candidate.verified(in: DBRow(values: stale), turns: turns, scope: .memory) == nil)
        }
        for changed in [turns + [turns[0]], [turns[0], turns[1]], [turns[0], turns[1], turns[1]],
                        [turns[0], turns[1], SessionTurn(role: "user", text: last[3], at: 1743523260.75)]] {
            try check(candidate.verified(in: DBRow(values: row), turns: changed, scope: .memory) == nil)
        }
    }

    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw LocalFailure("Timed out waiting for synthetic client")
    }

    static func approval() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LocalFailure("Fixture required") }
        let db = try SQL(Library.database)
        try check(try db.run("SELECT value FROM policy WHERE key='session_memory_generation'").first?["value"] == "synthetic")
        let local = LocalStore()
        let snapshot = await SessionReadings.load(forAgent: true) { true }
        try check(snapshot.changes.count == 1 && snapshot.perspectives.count == 2)
        let suite = "AgentReadingCheck-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = LocalAccess(local: local, preferences: defaults, verifyPlugin: { _, _, _ in true },
                                 authenticate: { _, _ in true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        try check(access.issue.isEmpty)
        let token = try await access.createIdentity(name: "合成资料测试")
        func request(scope: String = "memory", automatic: Bool = false) async throws -> (Process, Pipe) {
            let client = Process()
            let pipe = Pipe()
            client.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            client.environment = ["PERSONOS_HOME": Library.support.path, "HOME": Library.support.path,
                                  "TEST_IDENTITY": token]
            if automatic {
                client.arguments = ["-IB", "-c", """
                    import json, sys
                    sys.path.insert(0, 'Connectors/plugins/personos-local')
                    import access
                    args = dict(purpose='核对路线', query='路线', scope='memory', limit=5)
                    print(json.dumps(access.read_context(access.request_line('Codex', args, 'codex'))))
                    """]
            } else {
                client.arguments = ["-IB", "Connectors/plugins/personos-local/personos.py", "read",
                                    "--client", "测试助手", "--purpose", "核对路线", "--query", "路线",
                                    "--scope", scope, "--limit", "5", "--credential-env", "TEST_IDENTITY"]
            }
            client.standardOutput = pipe
            try client.run()
            try await wait { access.first != nil || !client.isRunning }
            return (client, pipe)
        }
        func answer(_ client: (Process, Pipe), _ status: AgentAnswer.Status, _ items: [LinkedItem]) async throws {
            try await wait { !client.0.isRunning }
            let data = try client.1.fileHandleForReading.readToEnd() ?? Data()
            let result = try JSONDecoder().decode(AgentAnswer.self, from: data)
            try check(result.status == status && result.items == items)
        }

        let client = try await request()
        guard let ticket = access.first, let selected = ticket.items.first else {
            throw LocalFailure("Missing approval preview")
        }
        try check(ticket.items.count == 3 && ticket.identity != nil)
        for item in ticket.items {
            try check(item.source.contains("自动候选") && item.text.contains("蓝色路线") &&
                      item.text.contains("西边的路线") && !item.text.contains("助手建议"))
        }
        let ids = Set(ticket.items.map(\.id))
        let selection = ApprovalSelection()
        try check(selection.contents(for: ticket).isEmpty)
        try check(access.pending.isEmpty && !access.canRepeat(ticket.id, selected: ids))
        do {
            _ = try await access.phone.handle(LinkCall(action: .decide, id: ticket.id, allowed: Array(ids)))
            throw LocalFailure("Phone approved a hidden selection")
        } catch is LinkFailure {}
        do {
            try await access.respond(id: ticket.id, allowed: ids, duration: 5)
            throw LocalFailure("Created a repeat grant")
        } catch is LinkFailure {}
        try check(access.grants.isEmpty)
        try await access.respond(id: ticket.id, allowed: [selected.id])
        try await answer(client, .approved, [selected])
        let record = try db.run("SELECT receipt FROM access_history WHERE id=?", [ticket.id])[0]["receipt"]
        for value in ["fiction-session", "周末比较两条路线", "蓝色路线", "西边的路线", "助手建议"] {
            try check(!record.contains(value))
        }
        try check(try await local.auditHistory(phone: true).allSatisfy { $0.id != ticket.id })
        try check(try await local.reviewExcerpt(receipt: ticket.id, position: 0) == selected)
        try check((try? await local.reviewExcerpt(receipt: ticket.id, position: 0, phone: true)) == nil)

        try await access.setAutomaticScopes([.memory], for: .codex)
        let plugin = try await request(automatic: true)
        try check(access.first == nil)
        try await answer(plugin, .approved, [])
        for scope in ["matter", "goal"] {
            let client = try await request(scope: scope)
            guard let request = access.first, let item = request.items.first else {
                throw LocalFailure("Missing preview for \(scope)")
            }
            try check(request.items.count == 1 && item.kind == scope && item.source.contains("自动候选"))
            try await access.respond(id: request.id, allowed: [item.id])
            try await answer(client, .approved, [item])
        }
        for key in ["restore:fiction-session", "local-journal:fiction-session", "agents"] {
            try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'off')", [key])
            try check((try? await local.reviewExcerpt(receipt: ticket.id, position: 0)) == nil)
            try db.run("DELETE FROM policy WHERE key=?", [key])
            try check(try await local.reviewExcerpt(receipt: ticket.id, position: 0) == selected)
        }
        let second = try await request()
        guard let pending = access.first else { throw LocalFailure("Missing second preview") }
        try check(Set(pending.items.map(\.id)) == ids)
        try db.run("UPDATE policy SET value='off' WHERE key='session_memory_l3'")
        do {
            try await access.respond(id: pending.id, allowed: ids)
            throw LocalFailure("Delivered revoked L3 evidence")
        } catch is LinkFailure {}
        try await answer(second, .unavailable, [])
        try check((try? await local.reviewExcerpt(receipt: ticket.id, position: 0)) == nil)
        print("PASS  Mac approval, selective delivery, receipt, revocation and plugin isolation")
    }
}
