import AppKit
import CryptoKit

/// Isolated library and synthetic credentials. The real CLI, PID, protocol,
/// archive, receipts and TLS phone queue are used. Only biometrics are stubbed.
@main @MainActor enum TrustCheck {
    typealias Client = (Process, Pipe)
    static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Trust check failed at line \(line)") }
    }

    static func wait(line: Int = #line, _ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw LocalFailure("Timed out at line \(line)")
    }

    static func client(_ token: String?, name: String = "Fixture", purpose: String = "排班",
                       query: String = "#花园/花期", scope: String = "note", limit: Int = 5) throws -> Client {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        var arguments = ["-IB", "Hub/connectors/agent-access/plugins/personos-local/personos.py", "read", "--client", name,
                         "--purpose", purpose, "--query", query, "--scope", scope, "--limit", String(limit)]
        var environment = ["PERSONOS_HOME": Library.support.path]
        if let token {
            environment["PERSONOS_FIXTURE_TOKEN"] = token
            arguments += ["--credential-env", "PERSONOS_FIXTURE_TOKEN"]
        }
        p.environment = environment
        p.arguments = arguments
        p.standardOutput = pipe
        try p.run()
        return (p, pipe)
    }

    static func answer(_ caller: Client, _ status: AgentAnswer.Status, _ ids: [String] = [], line: Int = #line) async throws {
        try await wait(line: line) { !caller.0.isRunning }
        let bytes = try caller.1.fileHandleForReading.readToEnd() ?? Data()
        let result = try JSONDecoder().decode(AgentAnswer.self, from: bytes)
        try check(result.status == status && result.items.map(\.id) == ids, line: line)
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func signaturesAndExpiry() throws {
        let vault = AgentVault()
        let token = try vault.create(name: "签名测试")
        let key = SymmetricKey(data: Data(base64Encoded: String(token.split(separator: ".")[1]))!)
        let identity = vault.identities[0]
        let nonce = UUID().uuidString
        let message = "PERSONOS-AUTH-1\n\(nonce)\n321\n\(identity.id)\nTest\n整理\n#植物\nall\n2"
        let signature = Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key))
        let proof = AgentProof(id: identity.id, signature: signature)
        let query = AgentQuery(client: "Test", purpose: "整理", query: "#植物", scope: "all", limit: 2, authentication: proof)
        try check(vault.verify(query, challenge: nonce, pid: 321) == identity)
        try check(vault.verify(query, challenge: UUID().uuidString, pid: 321) == nil)
        try check(vault.verify(query, challenge: nonce, pid: 322) == nil)
        let other = AgentQuery(client: "Test", purpose: "整理", query: "#植物", scope: "all", limit: 3, authentication: proof)
        try check(vault.verify(other, challenge: nonce, pid: 321) == nil)
        let sample = LinkedItem(id: "a", kind: "note", title: "盆栽", text: "#植物", source: "test", created: 1)
        let grant = try AgentGrant(identity: identity, query: query, selected: [sample], duration: 5)
        try check(grant.active && grant.matches(query, identity: identity))
        try check(!grant.active(at: Date(timeIntervalSince1970: grant.summary.expires), instant: .now))
        try check(!grant.active(at: .distantPast, instant: .now.advanced(by: .seconds(300))))
        try check(!grant.matches(other, identity: identity))
        for period in RepeatDuration.allCases {
            let timed = try AgentGrant(identity: identity, query: query, selected: [sample], duration: period.rawValue)
            let deadline = Date(timeIntervalSince1970: timed.summary.expires)
            try check(timed.active(at: deadline.addingTimeInterval(-1), instant: .now))
            try check(!timed.active(at: deadline, instant: .now))
            try check(!timed.active(at: .distantPast, instant: .now.advanced(by: .seconds(period.rawValue * 60))))
        }
        for duration in [-1, 0, 45, 61, 240, Int.max] {
            do {
                _ = try AgentGrant(identity: identity, query: query, selected: [sample], duration: duration)
                throw LocalFailure("Unsupported duration")
            } catch is LinkFailure {}
        }
        for (term, scope) in [("", "note"), (" #植物//", "all"), ("植物", "memory"), ("#植物", "library")] {
            try check(!AgentQuery(client: "X", purpose: "整理", query: term, scope: scope, limit: 1).eligibleForGrant)
        }
        print("PASS credential proof binds nonce, PID and request; monotonic and wall-clock expiry")
    }

    static func run() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        try check(root.lastPathComponent.hasPrefix("smoke.") &&
                  ProcessInfo.processInfo.environment["PERSONOS_HOME"] == root.appendingPathComponent("library").path &&
                  Library.support.path == root.appendingPathComponent("library").path)
        NSApplication.shared.setActivationPolicy(.prohibited)
        try signaturesAndExpiry()
        let suite = "TrustCheck." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let local = LocalStore.shared
        let note = try await local.save("樱花\n三号温室 #花园/花期/春", file: nil)
        _ = try await local.save("水仙 #花园/花期", file: nil)
        _ = try await local.save("除外 #花园/花期间隔", file: nil)
        let db = try Archive.openRegistry()
        var biometrics = false
        let access = LocalAccess(local: local, preferences: preferences, authenticate: { _, _ in biometrics })
        var wakes = 0
        access.wake = { wakes += 1 }
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        try check(access.enabled && access.issue.isEmpty)
        do { _ = try await access.createIdentity(name: "无效"); throw LocalFailure("Unverified enrollment") }
        catch is LinkFailure {}
        biometrics = true
        let token = try await access.createIdentity(name: "温室助手")
        let identity = access.identities[0]
        let second = try await access.createIdentity(name: "另一个助手")
        let setup = try MCPSetup.configuration(script: root.appendingPathComponent("test app/local.py"),
                                               vscode: false, identity: identity)
        try check(setup.contains(identity.variable) && setup.contains("--credential-env") && !setup.contains(token))
        let invalid = identity.id + "." + Data(repeating: 1, count: 32).base64EncodedString()
        try await answer(client(invalid), .denied)
        try check(wakes == 0)
        try await access.phone.invite(host: "127.0.0.1")
        var mac = try await LinkedMac.pair(code: access.phone.code!)
        let env = ProcessInfo.processInfo.environment
        if let server = env["PERSONOS_TEST_RELAY"], let invitation = env["PERSONOS_TEST_RELAY_INVITE"],
           let offline = env["PERSONOS_TEST_OFFLINE_PORT"].flatMap(UInt16.init) {
            try await access.phone.enableRemote(server: server, invitation: invitation)
            try await wait { access.phone.relay.online }
            let endpoint = try await mac.status().relay
            mac = LinkedMac(name: mac.name, host: mac.host, port: offline, key: mac.key, relay: endpoint)
            try check(try await mac.status().remote)
        }
        let first = try client(token)
        try await wait { access.first != nil }
        let request = access.first!
        try check(request.identity == identity.label && request.items.count == 2 && request.limit == 5)
        try check(try await mac.requestIDs() == [request.id])
        try check(try await mac.pending().first?.identity == identity.label)
        biometrics = false
        do {
            try await access.respond(id: request.id, allowed: [note.id], duration: 60)
            throw LocalFailure("Unverified grant")
        } catch is LinkFailure {}
        try check(access.grants.isEmpty)
        biometrics = true
        try await access.respond(id: request.id, allowed: [note.id], duration: 60)
        try await answer(first, .approved, [note.id])
        let grants = try await mac.grants()
        try check(grants == access.grants && grants.count == 1 && grants[0].tag == "花园/花期" && grants[0].count == 1)
        try check((3580...3600).contains(grants[0].expires - Date().timeIntervalSince1970))
        _ = try await local.save("后来加入 #花园/花期/春", file: nil)
        try await answer(client(token), .approved, [note.id])
        try check(wakes == 1 && access.pending.isEmpty)
        try check(try await mac.requestIDs().isEmpty)
        let history = try await mac.history()
        try check(history.first?.resultLabel == "自动允许 1/3 条" && history.first?.identity == identity.label)
        try check(history.filter { $0.matches(term: grants[0].id, outcome: "") }.count == 2)
        try check(history.filter { $0.matches(term: grants[0].id, outcome: "自动允许") }.count == 1)
        try check(history.prefix(2).allSatisfy { $0.grantID == grants[0].id && $0.expires == grants[0].expires })
        try check(try await mac.review(receipt: history[0].id, position: 0).id == note.id)
        let raw = try db.run("SELECT receipt FROM access_history WHERE id=?", [history[0].id])[0]["receipt"]
        try check(!raw.contains("三号温室") && !raw.contains(token) && !raw.contains("signature"))
        print("PASS signed CLI, biometric gate, verified phone identity, child tags, frozen subset and auditable auto read")

        func reject(_ caller: Client, verified: Bool = true) async throws {
            try await wait { access.first != nil }
            try check((access.first?.identity != nil) == verified)
            try await access.respond(id: access.first!.id, allowed: [])
            try await answer(caller, .denied)
        }
        try await reject(client(nil), verified: false)
        try await reject(client(second))
        try await reject(client(token, name: "Fixture 2"))
        try await reject(client(token, purpose: "播种"))
        try await reject(client(token, query: "#花园"))
        try await reject(client(token, query: "#花园/花期/春"))
        try await reject(client(token, scope: "all"))
        try await reject(client(token, limit: 4))
        try check(access.grants.count == 1)
        try db.run("CREATE TRIGGER simulate_failure BEFORE INSERT ON access_history BEGIN SELECT RAISE(ABORT, 'full'); END")
        try await answer(client(token), .unavailable)
        try db.run("DROP TRIGGER simulate_failure")
        try await mac.revokeGrant(id: grants[0].id)
        try check(access.grants.isEmpty)
        let revoked = try await mac.history().first
        try check(revoked?.outcome == "已撤销" && revoked?.client == "Fixture" && revoked?.identity == identity.label)
        try await reject(client(token))
        print("PASS spoofed name, other key, changed purpose/query/tag/scope/limit, audit failure and paired phone revocation")

        func issue() async throws {
            let caller = try client(token)
            try await wait { access.first != nil }
            try await access.respond(id: access.first!.id, allowed: [note.id], duration: 30)
            try await answer(caller, .approved, [note.id])
            try check(access.grants.count == 1)
        }
        let before = try client(token)
        try await wait { access.first != nil }
        let concurrent = try client(token)
        try await wait { access.pending.count == 2 }
        try await access.respond(id: access.first!.id, allowed: [note.id], duration: 5)
        try await answer(before, .approved, [note.id])
        try check(access.grants.count == 1)
        try await reject(concurrent)
        try check(access.grants.isEmpty)
        try await issue()
        try db.run("INSERT OR REPLACE INTO policy VALUES('manual','off')")
        try await reject(client(token))
        try check(access.grants.isEmpty)
        try db.run("DELETE FROM policy WHERE key='manual'")
        try await issue()
        _ = try await local.save("樱花\n内容改变 #花园/花期/春", file: nil, prior: note.capture)
        try await reject(client(token))
        try check(access.grants.isEmpty)
        try await issue()
        access.lock()
        try check(access.grants.isEmpty)
        if mac.relay != nil {
            try await Task.sleep(for: .milliseconds(300))
            do { _ = try await mac.history(); throw LocalFailure("Inactive relay answered") }
            catch is LinkFailure {}
            access.resume()
            try await wait { access.phone.relay.online }
            try check(try await mac.status().remote)
            try check(try await mac.grants().isEmpty)
            try await mac.disconnect()
            try check(!access.phone.paired)
            print("PASS relay suspends on lock, resumes without grants and acknowledges final disconnect")
        }
        try await issue()
        access.setEnabled(false)
        try check(access.grants.isEmpty)
        access.setEnabled(true)
        try await issue()
        try access.revokeGrant(id: access.grants[0].id)
        try check(access.grants.isEmpty)
        try await issue()
        let pending = try client(token, purpose: "独立申请")
        try await wait { access.first != nil }
        try access.removeIdentity(id: identity.id)
        try await answer(pending, .denied)
        try await answer(client(token), .denied)
        try check(access.grants.isEmpty && access.identities.count == 1)
        print("PASS source visibility, changed excerpt, lock, disable, local revoke and credential removal")
    }
}
