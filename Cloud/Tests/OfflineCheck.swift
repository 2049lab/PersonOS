import Foundation

extension CloudCheck {
    /// Exercise the shipping client without a listener, credentials or Keychain access.
    @MainActor static func offline() throws {
        let url = "http://127.0.0.1/client"
        let client = try CloudAPI(" \(url)/ ")
        precondition(client.origin == url)
        for address in ["http://example.org", "https://user@127.0.0.1", url + "/bad", url + "?a=1",
                        url + "#test", "https://example.org", "http://127.0.0.1.example.org"] {
            precondition((try? CloudAPI(address)) == nil)
        }
        precondition((try? CloudAPI.identifier("../bad")) == nil)
        precondition((try? CloudAPI(url, token: "invalid\ntoken")) == nil)

        let account = CloudAccount(server: url, username: "fictional", principal: "owner",
                                   token: UUID().uuidString, userID: "first")
        let keychain = CloudKeychain()
        try keychain.persist(account)
        let local = PersonCloud()
        precondition(!local.offersHostedLibrary)
        local.start()
        precondition(!local.signedIn && local.records.isEmpty && !local.pushEnabled)
        local.stop()

        var other = account
        other.userID = "second"
        let drafts = try SealedLocalFile.drafts(for: account)
        let draft = CloudDraft(title: "Coffee", text: "A fictional cafe with a blue door", source: "Fiction")
        let submission = CloudSubmission(draft: draft, category: "memory", level: 1, saved: Date())
        try drafts.save([submission])
        let file = drafts.folder.appendingPathComponent(drafts.owner + ".bin")
        let bytes = try Data(contentsOf: file)
        precondition(bytes.range(of: Data(draft.text.utf8)) == nil)
        let restored = try SealedLocalFile.drafts(for: account).decode([CloudSubmission].self)
        let unrelated = try SealedLocalFile.drafts(for: other).decode([CloudSubmission].self)
        precondition(restored == [submission] && unrelated == nil)

        guard let scope = account.pushScope else { fatalError("Missing push scope") }
        precondition(other.pushScope != scope)
        let previous = CloudPushBinding(scope: scope, principal: account.principal)
        let current = CloudPushBinding(scope: scope, principal: account.principal)
        try previous.save()
        try current.save()
        try previous.forgetIfCurrent()
        let retained = try CloudPushBinding.load(scope)
        precondition(retained == current)
        try current.forgetIfCurrent()
        let removed = try CloudPushBinding.load(scope)
        precondition(removed == nil)
        try approvalScope(account)
        print("Cloud client passed offline: addresses, isolated encrypted drafts, push bindings and approval scope.")
    }

    private static func approvalScope(_ account: CloudAccount) throws {
        let request = CloudReadRequest(id: "read", caller: "Reader", purpose: "Review", status: "pending",
                                       createdAt: "2026-01-01", operation: "read", query: nil, sessionId: "session",
                                       principalId: "reader", hostSessionId: nil, recordIds: ["coffee", "tea"])
        let expires = Date().timeIntervalSince1970.rounded() + 60
        let payload = try JSONSerialization.data(withJSONObject: [
            "protocol": "context-device-confirmation-v1", "id": "challenge", "expiresAt": expires,
            "principalId": account.principal, "purpose": "approve", "deviceId": "device", "deviceSource": "legacy",
            "requestId": request.id, "operation": "read", "decision": "allow", "duration": "once",
            "agentPrincipalId": "reader", "sessionId": "session", "allowedIds": ["coffee"],
            "versions": ["coffee": String(repeating: "a", count: 64)]
        ] as [String: Any])
        let challenge = CloudChallenge(challengeId: "challenge", payload: payload, expiresAt: expires)
        try challenge.checkApproval(account: account, device: "device", request: request, ids: ["coffee"])
        precondition((try? challenge.checkApproval(account: account, device: "device", request: request,
                                                   ids: request.recordIds)) == nil)
    }
}
