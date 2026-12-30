import Foundation

@main @MainActor enum SourceAccessCheck {
    static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Source approval check failed at line \(line)") }
    }

    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<600 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw LocalFailure("Timed out waiting for the local approval socket")
    }

    static func main() async throws {
        let fixture = try SourceEvidenceFixtures()
        let local = LocalStore()
        try await local.access("media", enable: true)
        let term = fixture.term
        try check(try await local.hybridCandidates(scope: .all, topic: term, limit: 5).items.isEmpty)
        try check(try await local.hybridCandidates(scope: .all, topic: term, limit: 5,
                                                   phone: true, manualMac: true).items.isEmpty)
        try check(try await local.hybridCandidates(scope: .all, topic: term, limit: 5,
                                                   sharedOnly: true, manualMac: true).items.isEmpty)
        try check(try await local.hybridCandidates(scope: .note, topic: term, limit: 5, manualMac: true).items.isEmpty)

        let suite = "SourceAccessCheck-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = LocalAccess(local: local, preferences: defaults, authenticate: { _, _ in true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        let token = try await access.createIdentity(name: "合成资料测试")
        func request() async throws -> (Process, Pipe, LinkedRequest) {
            let client = Process()
            let pipe = Pipe()
            client.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            client.environment = ["PERSONOS_HOME": Library.support.path, "HOME": Library.support.path,
                                  "TEST_IDENTITY": token]
            client.arguments = ["-IB", "Hub/connectors/agent-access/plugins/personos-local/personos.py", "read",
                                "--client", "测试助手", "--purpose", "核对展览时间", "--query", term,
                                "--scope", "all", "--limit", "5", "--credential-env", "TEST_IDENTITY"]
            client.standardOutput = pipe
            try client.run()
            try await wait { access.first != nil || !client.isRunning }
            guard let preview = access.first else { throw LocalFailure("Missing approval preview") }
            return (client, pipe, preview)
        }
        func answer(_ process: Process, _ pipe: Pipe, status: AgentAnswer.Status, items: [LinkedItem]) async throws {
            try await wait { !process.isRunning }
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            let result = try JSONDecoder().decode(AgentAnswer.self, from: data)
            try check(result.status == status && result.items == items)
        }

        let (client, pipe, ticket) = try await request()
        try check(ticket.identity != nil && ticket.items.count == 3)
        try check(Set(ticket.items.map(\.kind)) == ["wechat", "photo", "video"])
        for source in [fixture.message, fixture.photo, fixture.video] {
            let shown = ticket.items.first { $0.id == "source-" + Library.hash(source.item!) }
            try check(shown?.text == source.text)
        }
        let ids = Set(ticket.items.map(\.id))
        let single = LinkedRequest(id: ticket.id, client: ticket.client, purpose: ticket.purpose, query: term,
                                   scope: ticket.scope, expires: ticket.expires, items: [ticket.items[0]])
        var selection = ApprovalSelection()
        try check(selection.contents(for: single).isEmpty && selection.contents(for: ticket).isEmpty)
        selection.toggle(ids)
        try check(selection.contents(for: ticket) == ticket.items)
        try check(access.pending.isEmpty && !access.canRepeat(ticket.id, selected: ids))
        do {
            _ = try await access.phone.handle(LinkCall(action: .decide, id: ticket.id, allowed: Array(ids)))
            throw LocalFailure("Phone approved a hidden selection")
        } catch is LinkFailure {}
        do {
            try await access.respond(id: ticket.id, allowed: ids, duration: 5)
            throw LocalFailure("Created a repeat grant for source evidence")
        } catch is LinkFailure {}
        try check(access.grants.isEmpty)
        try await access.respond(id: ticket.id, allowed: ids)
        try await answer(client, pipe, status: .approved, items: ticket.items)

        let db = try SQL(Library.database)
        let record = try db.run("SELECT receipt FROM access_history WHERE id=?", [ticket.id])[0]["receipt"]
        for value in ["demo-mid", "demo-chat", "展览组", "杉", "下周开幕", "展览 A17", "展览开幕", "still", "clip", "a.jpg", "b.mov"] {
            try check(!record.contains(value))
        }
        try check(try await local.auditHistory(phone: true).allSatisfy { $0.id != ticket.id })
        for (index, item) in ticket.items.enumerated() {
            try check(try await local.reviewExcerpt(receipt: ticket.id, position: index) == item)
            let hidden = try? await local.reviewExcerpt(receipt: ticket.id, position: index, phone: true)
            try check(hidden == nil)
        }
        let note = try await local.save(term + " · 布展手记", file: nil)
        let (second, output, pending) = try await request()
        try check(Set(pending.items.map(\.id)) == ids.union([note.id]))
        try check(access.pending.first?.items.map(\.id) == [note.id])
        try fixture.withdraw()
        do {
            try await access.respond(id: pending.id, allowed: ids)
            throw LocalFailure("Delivered withdrawn source evidence")
        } catch is LinkFailure {}
        try await answer(second, output, status: .unavailable, items: [])
        for index in ticket.items.indices {
            let stale = try? await local.reviewExcerpt(receipt: ticket.id, position: index)
            try check(stale == nil)
        }
        print("PASS  Mac-only source previews, precise approvals, minimal receipts and live revalidation")
    }
}
