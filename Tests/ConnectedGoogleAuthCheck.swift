import CryptoKit
import Foundation

/// All Google responses and credentials are synthetic. Only the app's ephemeral loopback
/// callback is contacted. The production browser and Keychain adapter are not linked.
@main @MainActor enum ConnectedGoogleAuthCheck {
    private final class Memory: ConnectedGoogleCredentialStore, @unchecked Sendable {
        private let lock = NSLock()
        private var value: Data?
        func read() -> Data? { lock.withLock { value } }
        func replace(_ data: Data) { lock.withLock { value = data } }
        func remove() { lock.withLock { value = nil } }
    }

    @MainActor private final class Fixture {
        var state = Set<String>()
        var pending: [ConnectedSource: URL] = [:]
        var challenge = ""
        var redirect = ""
        var scopes = ""
        var user = "12345"
        var verified = true
        var refreshDenied = false
        var picked = "first,second"
        var deny = false
        var stalled = false
        var wrongScope = false
        var returnedScopes: String?
        var exchanges = 0
        var refreshes = 0
        let stores = Dictionary(uniqueKeysWithValues: ConnectedSource.allCases.map { ($0, Memory()) })

        func auth(timeout: Duration = .seconds(4)) -> ConnectedGoogleAuth {
            return ConnectedGoogleAuth(
                configuration: .init(info: ["PersonOSGoogleClientID": "123-test.apps.googleusercontent.com"]),
                vault: { [stores] in stores[$0]! }, exchange: { await self.exchange($0) }, timeout: timeout,
                notice: { self.pending[$0] = $1 }, open: { self.open($0) }
            )
        }

        func open(_ url: URL) -> Bool {
            precondition(url.scheme == "https" && url.host == "accounts.google.com" && url.path == "/o/oauth2/v2/auth")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let items = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value!) })
            let key = items["state"]!
            precondition(state.insert(key).inserted && key.count == 43)
            challenge = items["code_challenge"]!
            scopes = items["scope"]!
            redirect = items["redirect_uri"]!
            precondition(redirect.wholeMatch(of: #/http:\/\/127\.0\.0\.1:[0-9]+/#) != nil)
            precondition(items["access_type"] == "offline" && items["response_type"] == "code")
            precondition(items["prompt"] == "consent" && items["code_challenge_method"] == "S256")
            precondition(items["client_secret"] == nil && items["code_verifier"] == nil)
            let picker = items["trigger_onepick"] == "true"
            if picker {
                precondition(scopes == "https://www.googleapis.com/auth/drive.file")
                precondition(items["allow_multiple"] == "true" && items["mimetypes"]?.split(separator: ",").count == 3)
            }
            if stalled { return true }
            let endpoint = redirect
            let result = deny ? "&error=access_denied" : "&code=sample%2Bcode" + (picker ? "&picked_file_ids=" + picked : "")
            Task {
                let config = URLSessionConfiguration.ephemeral
                config.connectionProxyDictionary = ["HTTPEnable": false, "ProxyAutoConfigEnable": false]
                let session = URLSession(configuration: config)
                defer { session.invalidateAndCancel() }
                func visit(_ path: String, expected: Int) async {
                    do {
                        let (body, reply) = try await session.data(from: URL(string: endpoint + path)!)
                        precondition((reply as? HTTPURLResponse)?.statusCode == expected)
                        let page = String(decoding: body, as: UTF8.self)
                        precondition(!page.contains("sample") && !page.contains(key))
                        if expected == 200 {
                            let http = reply as! HTTPURLResponse
                            precondition(http.mimeType == "text/html" && page.contains("history.replaceState"))
                            precondition(http.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("script-src 'nonce-") == true)
                        } else { precondition(page.isEmpty) }
                    } catch { preconditionFailure("Unexpected loopback error") }
                }
                await visit("/?state=other&code=sample", expected: 400)
                await visit("/wrong?state=" + key + "&code=sample", expected: 400)
                await visit("/?state=" + key + "&state=" + key + "&code=sample", expected: 400)
                await visit("/?state=" + key + "&iss=https://example.invalid&code=sample", expected: 400)
                await visit("/?state=" + key + result, expected: 200)
            }
            return true
        }

        func exchange(_ request: URLRequest) -> (Data, Int) {
            exchanges += 1
            let url = request.url!
            precondition(url.scheme == "https")
            var body = [String: Any]()
            switch url.host {
            case "oauth2.googleapis.com":
                precondition(url.path == "/token" && request.httpMethod == "POST" && url.query == nil)
                let input = String(decoding: request.httpBody!, as: UTF8.self)
                let pairs = URLComponents(string: "?" + input)!.queryItems!
                let fields = Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value!) })
                precondition(fields["client_id"] == "123-test.apps.googleusercontent.com")
                if fields["grant_type"] == "refresh_token" {
                    refreshes += 1
                    precondition(fields["refresh_token"] == (refreshes == 1 ? "test-r1" : "test-r2"))
                    if refreshDenied { return (Data(#"{"error":"invalid_grant"}"#.utf8), 400) }
                    if refreshes == 1 { body["refresh_token"] = "test-r2" }
                } else {
                    let verifier = fields["code_verifier"]!
                    let expected = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "=", with: "")
                    precondition(challenge == expected && verifier.count == 43)
                    precondition(fields["code"] == "sample+code" && fields["redirect_uri"] == redirect)
                    body["refresh_token"] = "test-r1"
                }
                body["access_token"] = "test-access-\(exchanges)"
                body["scope"] = returnedScopes ?? (wrongScope ? "openid" :
                    scopes.replacingOccurrences(of: "email", with: "https://www.googleapis.com/auth/userinfo.email"))
                body["expires_in"] = 3600
                body["token_type"] = "Bearer"
            case "openidconnect.googleapis.com":
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-access-\(exchanges - 1)")
                precondition(url.path == "/v1/userinfo")
                body = ["email": "test@example.invalid", "sub": user, "email_verified": verified]
            case "www.googleapis.com":
                precondition(url.path == "/drive/v3/about" && url.query == "fields=user(permissionId,emailAddress)")
                body = ["user": ["permissionId": user, "emailAddress": "test@example.invalid"]]
            default: preconditionFailure("Unapproved destination")
            }
            return (try! JSONSerialization.data(withJSONObject: body), 200)
        }
    }

    private static func rejected(cancelled: Bool = false, message: String? = nil,
                                 _ run: () async throws -> ConnectedGoogleAuth.Grant) async {
        do {
            _ = try await run()
            preconditionFailure("Unexpected authorization")
        } catch {
            precondition((error is CancellationError) == cancelled && (cancelled || error is ConnectedFailure))
            if let message { precondition((error as? ConnectedFailure)?.message == message) }
        }
    }

    private static func checkPartialConsent() async throws {
        // Google may return both email aliases when only the account was approved.
        // Drive uses its existing Picker callback and requests drive.file alone.
        let identity = "email https://www.googleapis.com/auth/userinfo.email openid"
        for (source, partial) in [
            (ConnectedSource.tasks, identity), (.people, identity), (.gmail, identity), (.drive, ""),
            (.calendar, identity + " https://www.googleapis.com/auth/calendar.calendarlist.readonly"),
            (.calendar, identity + " https://www.googleapis.com/auth/calendar.events.readonly")
        ] {
            let fixture = Fixture()
            let auth = fixture.auth()
            fixture.returnedScopes = partial
            await rejected(message: ConnectedGoogleAuth.missingPermission(source)) {
                try await auth.authorize(source)
            }
            precondition(fixture.stores[source]!.read() == nil && fixture.pending.isEmpty)
            await rejected { try await auth.access(source) }
            precondition(fixture.state.count == 1 && fixture.refreshes == 0)

            fixture.returnedScopes = source == .tasks ? identity + " https://www.googleapis.com/auth/tasks.readonly" : nil
            let grant = try await auth.authorize(source)
            precondition(fixture.state.count == 2 && grant.accountID == fixture.user)
            if source == .drive { precondition(grant.pickedFileIDs == ["first", "second"]) }
            let cached = try await auth.access(source)
            precondition(cached.accessToken == grant.accessToken && fixture.stores[source]!.read() != nil)

            fixture.returnedScopes = partial
            await rejected { try await auth.access(source, forceRefresh: true) }
            precondition(fixture.refreshes == 1 && fixture.state.count == 2 && fixture.pending.isEmpty)
        }
    }

    static func main() async throws {
        precondition(ConnectedGoogleAuth.Configuration(info: [:]) == nil)
        precondition(ConnectedGoogleAuth.Configuration(info: ["PersonOSGoogleClientID": "a.example.invalid"]) == nil)
        try await checkPartialConsent()
        for (source, scopes) in [
            (ConnectedSource.calendar, ["calendar.calendarlist.readonly", "calendar.events.readonly"]),
            (.people, ["contacts.readonly"]), (.tasks, ["tasks.readonly"]), (.gmail, ["gmail.metadata"])
        ] {
            let fixture = Fixture()
            let auth = fixture.auth()
            await rejected { try await auth.access(source) }
            precondition(fixture.state.isEmpty && fixture.exchanges == 0)
            let initial = try await auth.authorize(source)
            let expected = Set(["email", "openid"] + scopes.map { "https://www.googleapis.com/auth/" + $0 })
            precondition(Set(fixture.scopes.components(separatedBy: " ")) == expected)
            precondition(initial.accountID == fixture.user && initial.email == "test@example.invalid")
            let cached = try await auth.access(source)
            precondition(initial.accessToken == cached.accessToken && fixture.state.count == 1)
            let refreshed = try await auth.access(source, forceRefresh: true)
            precondition(initial.accessToken != refreshed.accessToken && fixture.refreshes == 1)
            fixture.user = "54321"
            await rejected { try await auth.access(source, forceRefresh: true) }
            let unchanged = try await auth.access(source)
            precondition(unchanged.accessToken == refreshed.accessToken && fixture.state.count == 1)
            fixture.refreshDenied = true
            await rejected { try await auth.access(source, forceRefresh: true) }
            precondition(fixture.state.count == 1)
            fixture.user = initial.accountID
            let recovered = try await auth.authorize(source)
            precondition(fixture.state.count == 2 && recovered.accountID == initial.accountID)
            try await auth.disconnect(source)
            await rejected { try await auth.access(source) }
        }

        let picker = Fixture()
        let drive = picker.auth()
        let first = try await drive.authorize(.drive)
        precondition(first.pickedFileIDs == ["first", "second"])
        picker.user = "other"
        await rejected { try await drive.authorize(.drive) }
        picker.picked = "../bad"
        await rejected { try await drive.authorize(.drive) }
        picker.picked = "1,2,3,4,5,6,7,8,9,10,11"
        await rejected { try await drive.authorize(.drive) }
        picker.deny = true
        await rejected { try await drive.authorize(.drive) }
        let previous = try await drive.access(.drive)
        precondition(previous.accountID == first.accountID && previous.pickedFileIDs == first.pickedFileIDs)
        let invalid = Fixture()
        invalid.wrongScope = true
        let auth = invalid.auth()
        await rejected { try await auth.authorize(.tasks) }
        invalid.wrongScope = false
        invalid.verified = false
        await rejected { try await auth.authorize(.tasks) }
        await rejected { try await auth.access(.tasks) }
        let stalled = Fixture()
        stalled.stalled = true
        let short = stalled.auth(timeout: .milliseconds(120))
        await rejected { try await short.authorize(.calendar) }
        let task = Task { try await short.authorize(.calendar) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await rejected(cancelled: true) { try await task.value }
        precondition(stalled.exchanges == 0 && stalled.pending.isEmpty && picker.pending.isEmpty)
        let active = stalled.auth()
        let cancelled = Task { try await active.authorize(.tasks) }
        for _ in 0..<100 where stalled.pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(stalled.pending[.tasks]?.host == "accounts.google.com")
        try await active.disconnect(.tasks)
        await rejected(cancelled: true) { try await cancelled.value }
        precondition(stalled.pending.isEmpty && stalled.exchanges == 0)
        print("PASS  Google desktop PKCE, loopback validation, scope and identity checks, refresh, Picker, cancellation and local removal")
    }
}
