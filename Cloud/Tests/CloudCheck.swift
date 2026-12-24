import Foundation
import CryptoKit

private struct Agent: Decodable { let token: String }
private struct Request: Decodable { let request: CloudReadRequest }
private struct Result: Decodable { let accessStatus: String; let records: [CloudRecord] }

@main
struct CloudCheck {
    @MainActor static func main() async throws {
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil)
        let url = CommandLine.arguments[1], username = "fictional-owner", password = UUID().uuidString
        for address in ["http://example.org", "https://user@127.0.0.1", url + "/bad", url + "?a=1",
                        url + "#test", "https://example.org", "http://127.0.0.1.example.org"] {
            precondition((try? CloudAPI(address)) == nil)
        }
        precondition((try? CloudAPI.identifier("../bad")) == nil)
        let local = PersonCloud()
        var seen: [String?] = []
        local.pendingChanged = { seen.append($0?.id) }
        local.start()
        precondition(!local.signedIn && local.records.isEmpty)
        await local.login(server: url, username: username, password: password, register: true)
        // The page and poller may request the first snapshot while a cold account is opening.
        async let firstPage: Void = local.refresh(full: true)
        async let secondPage: Void = local.refresh()
        _ = await (firstPage, secondPage)
        precondition(local.signedIn && local.loaded && local.connectionIssue == nil, local.errorMessage ?? "signup failed")

        let draft = CloudDraft(title: "Coffee", text: "My fictional cafe", source: "Fiction")
        try local.keep(draft, category: "memory", level: 1)
        precondition(local.drafts.count == 1 && local.records.isEmpty)
        local.stop()
        precondition(local.drafts.isEmpty && local.lastSync == nil)
        local.start()
        await local.refresh()
        precondition(local.drafts.first?.draft == draft && local.records.isEmpty && local.lastSync != nil)
        local.discard(local.drafts[0])
        precondition(local.drafts.isEmpty)
        try local.keep(draft, category: "memory", level: 1)
        for _ in 0...1 {
            let ok = await local.save(draft, category: "memory", level: 1, replacing: local.drafts.first)
            precondition(ok, local.errorMessage ?? "save failed")
        }
        precondition(local.records.count == 1 && local.drafts.isEmpty)
        let first = local.records[0]
        let secondLogin = try await CloudAPI(url).login(username: username, password: password, register: false)
        let remote = try CloudAPI(secondLogin)
        let second = try await remote.create(CloudDraft(title: "Tea", text: "Another cafe", source: "Fiction"),
                                             category: "document", level: 0)
        await local.refresh()
        precondition(local.records.count == 2)
        local.stop()
        precondition(local.records.isEmpty && local.signedIn)
        local.start()
        await local.refresh()
        precondition(local.record(first.id) == first && local.record(second.id) == second)
        let agent = try await remote.read("/api/auth/agents", Agent.self, method: "POST", body: ["label": "Test Reader"])
        let client = try CloudAPI(url, token: agent.token)
        let session = try await client.read("/api/auth/sessions", CloudSession.self, method: "POST",
                                            body: ["host_session_id": "test-session", "label": "Test conversation"])
        var check = URLRequest(url: URL(string: url + "/api/owner/push/status")!)
        check.setValue("Bearer " + agent.token, forHTTPHeaderField: "Authorization")
        check.setValue(session.id, forHTTPHeaderField: "X-Context-Session")
        let (_, forbidden) = try await URLSession.shared.data(for: check)
        precondition((forbidden as? HTTPURLResponse)?.statusCode == 403)
        func agentCall<T: Decodable>(_ path: String, type: T.Type, payload: [String: Any]? = nil) async throws -> T {
            var request = URLRequest(url: URL(string: url + path)!)
            request.setValue("Bearer " + agent.token, forHTTPHeaderField: "Authorization")
            request.setValue(session.id, forHTTPHeaderField: "X-Context-Session")
            if let payload {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            precondition((200...299).contains((response as! HTTPURLResponse).statusCode), "agent call failed")
            return try JSONDecoder().decode(type, from: data)
        }
        func ask(_ ids: [String]) async throws -> CloudReadRequest {
            try await agentCall("/api/requests", type: Request.self,
                                payload: ["operation": "read", "caller": "fake label", "purpose": "Review coffee",
                                          "recordIds": ids]).request
        }
        func receive(_ id: String) async throws -> Result {
            try await agentCall("/api/requests/\(id)/result", type: Result.self)
        }

        let one = try await ask([first.id, second.id])
        await local.refresh()
        precondition(local.pending == one && seen.first == one.id && one.caller == "Test Reader")
        let waiting = try await receive(one.id)
        precondition(waiting.accessStatus == "pending" && waiting.records.isEmpty)
        let denied = await local.decide(one, selected: [])
        let deniedResult = try await receive(one.id)
        precondition(denied && local.pending == nil && deniedResult.accessStatus == "denied")

        let two = try await ask([first.id, second.id])
        await local.refresh()
        precondition(local.pending == two)
        try await remote.decide(two, ids: [first.id], proof: nil)
        await local.refresh()
        precondition(local.pending == nil && local.grants.count == 1)
        let delivery = try await receive(two.id)
        let replay = try await receive(two.id)
        precondition(delivery.records == [first] && replay.accessStatus == "consumed" && replay.records.isEmpty)

        let three = try await ask([second.id])
        try await remote.decide(three, ids: [second.id], proof: nil)
        await local.refresh()
        precondition(local.deliveries.count == 1 && local.deliveries.first?.recordIds == [first.id])
        await local.revoke(.grant(local.grants[0]))
        let revoked = try await receive(three.id)
        precondition(revoked.accessStatus == "revoked" && revoked.records.isEmpty)
        try await testProof(api: remote, account: secondLogin, password: password, ask: ask)
        await local.loadAccess()
        precondition(local.sessions.count == 1 && local.credentials.count == 2)
        await local.revoke(.session(session))
        precondition(local.sessions.isEmpty)
        await local.revoke(.credential(local.credentials.first { $0.role == "agent" }!))
        precondition(local.credentials.count == 1)
        try await remote.send("/api/records/\(second.id)", method: "DELETE")
        await local.refresh()
        precondition(local.record(second.id) == nil)
        // A retry after a lost receipt must preserve the local copy even when the server now
        // returns a different version under that key, or reports a later deletion.
        try local.keep(draft, category: "memory", level: 1)
        let prior = local.drafts[0]
        var alternate = draft
        alternate.text = "Offline alternate"
        precondition((try? local.keep(alternate, category: "memory", level: 1)) == nil)
        let conflict = await local.save(alternate, category: "memory", level: 1, replacing: prior)
        precondition(!conflict && local.conflictingDraft == draft.id && local.drafts == [prior])
        try await remote.send("/api/records/\(first.id)", body: ["body": "Changed elsewhere"], method: "PATCH")
        let edited = await local.save(draft, category: "memory", level: 1, replacing: prior)
        precondition(!edited && local.record(first.id)?.body == "Changed elsewhere" && local.drafts == [prior])
        try await remote.send("/api/records/\(first.id)", method: "DELETE")
        let gone = await local.save(draft, category: "memory", level: 1, replacing: prior)
        precondition(!gone && local.record(first.id) == nil && local.drafts == [prior])
        await local.logout()
        precondition(local.requests.isEmpty && local.records.isEmpty && !local.signedIn)
        try await testPush(url: url, password: password)
        print("Cloud integration passed: encrypted manual drafts, replay conflicts after remote edits and deletion, two device sessions, sync, partial approval, denial, single delivery, device challenge, revocations and logout.")
    }

    @MainActor private static func testPush(url: String, password: String) async throws {
        let cloud = PersonCloud()
        let username = "fictional-notices"
        cloud.start()
        precondition(cloud.pushScope == nil && !cloud.pushEnabled && !cloud.pushRemovalPending)
        await cloud.login(server: url, username: username, password: password, register: true)
        await cloud.refresh()
        guard let scope = cloud.pushScope else { fatalError("No push identity after login") }
        let api = try CloudAPI(url)
        let another = try await api.login(username: username, password: password, register: false)
        let remote = try CloudAPI(another)
        precondition(scope == another.pushScope && !cloud.pushEnabled && cloud.pushStatus == nil)
        let token = String(repeating: "ab", count: 32)
        let unsolicited = try? await cloud.registerPush(token: token, sandbox: true, scope: scope)
        precondition(unsolicited == nil)
        precondition((try? cloud.enablePush(scope: "incorrect")) == nil)
        try cloud.enablePush(scope: scope)
        let malformed = try? await cloud.registerPush(token: "not a token", sandbox: true, scope: scope)
        precondition(malformed == nil)
        let result = try await cloud.registerPush(token: token, sandbox: true, scope: scope)
        precondition(cloud.pushEnabled && !result.available && result.reason == "not_configured" && result.registered)
        let checked = try await cloud.refreshPushStatus(scope: scope)
        precondition(checked == result)
        guard let current = try CloudPushBinding.load(scope) else { fatalError("Missing push preference") }
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PERSONOS_HOME"]!)
        let bytes = try Data(contentsOf: home.appendingPathComponent("Push/\(scope).plist"))
        precondition(bytes.range(of: Data(token.utf8)) == nil)
        cloud.stop()
        let asleep = try? await cloud.registerPush(token: token, sandbox: true, scope: scope)
        precondition(asleep == nil)
        cloud.start()
        precondition(cloud.pushEnabled)
        let refreshed = try await cloud.registerPush(token: String(repeating: "cd", count: 32), sandbox: false, scope: scope)
        precondition(refreshed.registered)
        let rotated = try CloudPushBinding.load(scope)
        precondition(rotated == current)
        let different = CloudPushBinding(scope: scope, principal: another.principal)
        _ = try await remote.registerPush(different, token: String(repeating: "ef", count: 32), sandbox: true)
        let upload = Task { try? await cloud.registerPush(token: token, sandbox: true, scope: scope) }
        await Task.yield()
        try await cloud.disablePush(scope: scope)
        _ = await upload.value
        let removed = try await remote.pushStatus(current)
        let retained = try await remote.pushStatus(different)
        precondition(!cloud.pushEnabled && !cloud.pushRemovalPending && !removed.registered && retained.registered)
        try cloud.enablePush(scope: scope)
        try await cloud.registerPush(token: token, sandbox: true, scope: scope)
        let leaving = try CloudPushBinding.load(scope)!
        await cloud.logout()
        let left = try await remote.pushStatus(leaving)
        precondition(!left.registered && !cloud.pushEnabled && cloud.pushScope == nil)

        // Revoke from another owner session. The obsolete credential cannot DELETE. Only a
        // fresh login to the same account can finish the pending removal.
        await cloud.login(server: url, username: username, password: password, register: false)
        await cloud.refresh()
        precondition(cloud.pushScope == scope && !cloud.pushEnabled)
        try cloud.enablePush(scope: scope)
        try await cloud.registerPush(token: token, sandbox: true, scope: scope)
        let expired = try CloudPushBinding.load(scope)!
        try await remote.send("/api/auth/credentials/\(expired.principal!)", method: "DELETE")
        await cloud.refresh(full: true)
        precondition(!cloud.signedIn && !cloud.pushEnabled && cloud.pushScope == nil)
        await cloud.login(server: url, username: "other-notices", password: password, register: true)
        await cloud.refresh()
        precondition(cloud.pushScope != scope && !cloud.pushEnabled && !cloud.pushRemovalPending)
        let wrong = try? await cloud.refreshPushStatus(scope: scope)
        precondition(wrong == nil)
        await cloud.logout()
        await cloud.login(server: url, username: username, password: password, register: false)
        await cloud.refresh()
        for _ in 0..<100 where cloud.pushRemovalPending { try await Task.sleep(for: .milliseconds(50)) }
        let after = try await remote.pushStatus(expired)
        let unaffected = try await remote.pushStatus(different)
        precondition(cloud.signedIn && !cloud.pushEnabled && !cloud.pushRemovalPending && !after.registered && unaffected.registered)
        try await remote.unregisterPush(different)
        await cloud.logout()
        print("Cloud push passed: opt-in, token rotation, disabled APNs state, per-account consent, concurrent removal, logout and revoked login recovery.")
    }

    /// Exercise the backend signature contract with a disposable test-only key.
    static func testProof(api: CloudAPI, account: CloudAccount, password: String,
                          ask: ([String]) async throws -> CloudReadRequest) async throws {
        let key = P256.Signing.PrivateKey()
        let challenge = try await api.read("/api/device-confirmation/challenge", CloudChallenge.self,
                                           method: "POST", body: ["deviceName": "Fictional device",
                                            "publicKey": key.publicKey.x963Representation.base64EncodedString(),
                                            "current_password": password])
        let values = try challenge.validate(principal: account.principal, purpose: "register")
        let device = values["deviceId"] as! String
        func proof(_ value: CloudChallenge) throws -> [String: String] {
            ["challengeId": value.challengeId, "signature": try key.signature(for: value.payload).derRepresentation.base64EncodedString()]
        }
        try await api.send("/api/device-confirmation/register", body: proof(challenge))
        let record = try await api.create(CloudDraft(title: "Personal", text: "Private test", source: "Fiction"),
                                          category: "document", level: 3)
        let request = try await ask([record.id])
        let approval = try await api.read("/api/requests/\(request.id)/confirmation", CloudChallenge.self,
                                         method: "POST", body: ["deviceId": device, "allowedIds": [record.id], "duration": "once"])
        precondition((try? approval.checkApproval(account: account, device: device, request: request, ids: ["wrong"])) == nil)
        try approval.checkApproval(account: account, device: device, request: request, ids: [record.id])
        try await api.decide(request, ids: [record.id], proof: proof(approval))
    }
}
