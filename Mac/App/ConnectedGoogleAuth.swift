import CryptoKit
import Foundation

protocol ConnectedGoogleCredentialStore {
    func read() throws -> Data?
    func replace(_ data: Data) throws
    func remove() throws
}

/// Each source has a separate grant. Only explicit user actions may open a browser.
actor ConnectedGoogleAuth {
    struct Grant: Codable, Sendable {
        let accountID: String
        let email: String
        let accessToken: String
        let pickedFileIDs: [String]
    }

    private struct Saved: Codable {
        let source: ConnectedSource
        let clientID: String
        let scopes: Set<String>
        let grant: Grant
        let refreshToken: String
        let expires: Date
    }

    struct Configuration: Sendable {
        let clientID: String
        let clientSecret: String?

        init?(info: [String: Any]) {
            guard let id = info["PersonOSGoogleClientID"] as? String,
                  id.wholeMatch(of: #/[0-9]+(-[a-zA-Z0-9_-]+)?\.apps\.googleusercontent\.com/#) != nil else { return nil }
            clientID = id
            let secret = info["PersonOSGoogleClientSecret"] as? String ?? ""
            guard secret.utf8.count < 1024, secret.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
            clientSecret = secret.isEmpty ? nil : secret
        }
    }

    typealias Vault = @Sendable (ConnectedSource) -> any ConnectedGoogleCredentialStore
    typealias Exchange = @Sendable (URLRequest) async throws -> (Data, Int)
    typealias Open = @MainActor @Sendable (URL) -> Bool
    typealias Notice = @MainActor @Sendable (ConnectedSource, URL?) -> Void

    static let configuration = Configuration(info: Bundle.main.infoDictionary ?? [:])
    static var isConfigured: Bool { configuration != nil }

    private let configuration: Configuration?
    private let vault: Vault
    private let exchange: Exchange
    private let open: Open
    private let notice: Notice
    private let activate: @MainActor @Sendable () -> Void
    private let timeout: Duration
    private var pending: [ConnectedSource: UUID] = [:]
    private var listeners: [ConnectedSource: ConnectedGoogleAuthCallback] = [:]

    init(configuration: Configuration?, vault: @escaping Vault, exchange: @escaping Exchange,
         timeout: Duration = .seconds(180), notice: @escaping Notice = { _, _ in },
         activate: @escaping @MainActor @Sendable () -> Void = {}, open: @escaping Open) {
        self.configuration = configuration
        self.vault = vault
        self.exchange = exchange
        self.timeout = timeout
        self.open = open
        self.notice = notice
        self.activate = activate
    }

    func authorize(_ source: ConnectedSource) async throws -> Grant {
        try await resolve(source, interactive: true, forceRefresh: false)
    }

    func access(_ source: ConnectedSource, forceRefresh: Bool = false) async throws -> Grant {
        try await resolve(source, interactive: false, forceRefresh: forceRefresh)
    }

    /// Google revocation invalidates all grants for this project and account. Disconnect locally
    /// so removing a single source cannot also disconnect the user's other Google services.
    func disconnect(_ source: ConnectedSource) async throws {
        guard source.google else { throw URLError(.unsupportedURL) }
        if pending[source] != nil { pending[source] = UUID() }
        try vault(source).remove()
        if let listener = listeners[source] { await listener.cancel() }
    }

    private func resolve(_ source: ConnectedSource, interactive: Bool, forceRefresh: Bool) async throws -> Grant {
        guard source.google, let configuration else {
            throw ConnectedFailure(String(localized: "此版本尚未配置 Google 登录。"))
        }
        guard pending[source] == nil else {
            throw ConnectedFailure(String(localized: "正在核对 Google 授权，请稍后再试。"))
        }
        let operation = UUID()
        pending[source] = operation
        defer { pending[source] = nil; listeners[source] = nil }
        func check() throws {
            try Task.checkCancellation()
            guard pending[source] == operation else { throw CancellationError() }
        }
        do {
            try check()
            let store = vault(source)
            let data = try store.read()
            let previous = try data.map { try JSONDecoder().decode(Saved.self, from: $0) }
            let scopes = Self.scopes(source)
            if let previous {
                guard previous.source == source, previous.clientID == configuration.clientID,
                      previous.scopes == scopes else {
                    throw ConnectedFailure(String(localized: "Google 授权配置已更改。请先断开此项再重新连接。"))
                }
            }
            var updated: Saved?
            if let previous, !(interactive && source == .drive) {
                // Recheck the grant when editing the selection, even if the cached access token
                // has time left. An account owner may have revoked the grant in Google settings.
                if !interactive && !forceRefresh && previous.expires.timeIntervalSinceNow > 120 { return previous.grant }
                do {
                    updated = try await redeem(source, configuration, previous, ticket: nil)
                } catch let error as URLError where interactive && error.code == .userAuthenticationRequired {
                    // A revoked or expired refresh token can only be replaced by a new consent.
                }
            }
            try check()
            if updated == nil {
                guard interactive else { throw URLError(.userAuthenticationRequired) }
                let verifier = Self.random()
                let state = Self.random()
                let listener = try await ConnectedGoogleAuthCallback(state: state, picker: source == .drive)
                try check()
                listeners[source] = listener
                let ticket = try await listener.wait(timeout: timeout, clear: { [notice] in notice(source, nil) }) {
                    [open, notice] redirect in
                    let url = try Self.consent(clientID: configuration.clientID, source: source, state: state,
                                              verifier: verifier, redirect: redirect, email: previous?.grant.email)
                    guard open(url) else { throw URLError(.cannotOpenFile) }
                    notice(source, url)
                }
                listeners[source] = nil
                try check()
                await activate()
                updated = try await redeem(source, configuration, previous, ticket: ticket, verifier: verifier)
            }
            try check()
            guard let updated, try store.read() == data else { throw CancellationError() }
            try store.replace(JSONEncoder().encode(updated))
            return updated.grant
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as ConnectedFailure {
            throw failure
        } catch {
            try check()
            switch (error as? URLError)?.code {
            case .userCancelledAuthentication:
                await activate()
                throw ConnectedFailure(String(localized: "Google 未授予访问权限。请确认所选账号允许此连接。"))
            case .userAuthenticationRequired:
                throw ConnectedFailure(String(localized: "请重新连接 Google 并允许所需权限。"))
            case .timedOut: throw ConnectedFailure(String(localized: "Google 登录超时，请重试。"))
            case .cannotOpenFile: throw ConnectedFailure(String(localized: "无法打开默认浏览器。请检查浏览器设置。"))
            default: throw ConnectedFailure(String(localized: "无法核实 Google 登录，请检查网络后重试。"))
            }
        }
    }

    static func missingPermission(_ source: ConnectedSource) -> String {
        switch source {
        case .tasks: String(localized: "未授权读取任务。请重试，在 Google 页面勾选「查看您的任务」。")
        case .calendar: String(localized: "日历权限不完整。请重试，勾选查看日历列表和日程两项权限。")
        case .people: String(localized: "未授权读取通讯录。请重试，勾选查看和下载联系人的权限。")
        case .gmail: String(localized: "未授权读取邮件头。请重试，勾选查看邮件标签和标头的权限。")
        case .drive: String(localized: "未授权访问所选文件。请重试，在 Google 云端硬盘选择文件并授权。")
        default: String(localized: "请重新连接 Google 并允许所需权限。")
        }
    }

    private static func scopes(_ source: ConnectedSource) -> Set<String> {
        let base = "https://www.googleapis.com/auth/"
        let names: [String]
        switch source {
        case .drive: return [base + "drive.file"]
        case .gmail: names = ["gmail.metadata"]
        case .calendar: names = ["calendar.calendarlist.readonly", "calendar.events.readonly"]
        case .tasks: names = ["tasks.readonly"]
        case .people: names = ["contacts.readonly"]
        default: return []
        }
        return Set(["openid", "email"] + names.map { base + $0 })
    }

    private static func random() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { base64URL(Data($0)) }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func consent(clientID: String, source: ConnectedSource, state: String, verifier: String,
                                redirect: String, email: String?) throws -> URL {
        var values = ["client_id": clientID, "redirect_uri": redirect, "state": state, "response_type": "code",
                      "code_challenge_method": "S256", "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
                      "prompt": "consent", "access_type": "offline", "scope": scopes(source).sorted().joined(separator: " ")]
        values["login_hint"] = email
        if source == .drive {
            values["trigger_onepick"] = "true"
            values["allow_multiple"] = "true"
            values["mimetypes"] = ["document", "spreadsheet", "presentation"]
                .map { "application/vnd.google-apps." + $0 }.joined(separator: ",")
        }
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = values.map { URLQueryItem(name: $0.key, value: $0.value) }
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let result = url.url else { throw URLError(.badURL) }
        return result
    }

    private struct Failure: Decodable { let error: String }
    private struct Token: Decodable {
        let access_token, token_type: String
        let expires_in: Int
        let refresh_token, scope: String?
    }

    private func redeem(_ source: ConnectedSource, _ config: Configuration, _ previous: Saved?,
                        ticket: ConnectedGoogleAuthCallback.Ticket?, verifier: String? = nil) async throws -> Saved {
        var fields = ["client_id": config.clientID]
        fields["client_secret"] = config.clientSecret
        if let ticket, let verifier {
            fields["grant_type"] = "authorization_code"
            fields["code"] = ticket.code
            fields["redirect_uri"] = ticket.redirect
            fields["code_verifier"] = verifier
        } else {
            fields["grant_type"] = "refresh_token"
            fields["refresh_token"] = previous?.refreshToken
        }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }.joined(separator: "&").utf8)
        let start = Date()
        let token: Token = try await response(request)
        let scopes = Self.scopes(source)
        let returned = token.scope.map {
            Set($0.split(separator: " ").map { $0 == "https://www.googleapis.com/auth/userinfo.email" ? "email" : String($0) })
        }
        // Google can complete sign-in even if the user skips a service checkbox.
        // Only give consent guidance on an interactive attempt. Refresh errors must
        // still be able to initiate a new consent when the user reconnects.
        if ticket != nil, let returned, !scopes.subtracting(["email", "openid"]).isSubset(of: returned) {
            throw ConnectedFailure(Self.missingPermission(source))
        }
        guard returned == scopes || (ticket == nil && returned == nil) else { throw URLError(.userAuthenticationRequired) }
        guard token.token_type.lowercased() == "bearer", (1...86400).contains(token.expires_in),
              let refresh = token.refresh_token ?? (ticket == nil ? previous?.refreshToken : nil),
              [refresh, token.access_token].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 8192 && $0.utf8.allSatisfy { (33...126).contains($0) } })
        else { throw URLError(.badServerResponse) }
        let (id, email) = try await identity(source, token: token.access_token)
        if let previous, id != previous.grant.accountID {
            throw ConnectedFailure(String(localized: "选择的 Google 账号与当前连接不符。切换账号前请先断开此项。"))
        }
        let grant = Grant(accountID: id, email: email, accessToken: token.access_token,
                          pickedFileIDs: ticket?.pickedFileIDs ?? previous?.grant.pickedFileIDs ?? [])
        return Saved(source: source, clientID: config.clientID, scopes: scopes, grant: grant, refreshToken: refresh,
                     expires: start.addingTimeInterval(TimeInterval(token.expires_in)))
    }

    /// The desktop Picker requires drive.file alone. Use the ID from Drive rather than add OpenID scopes.
    private func identity(_ source: ConnectedSource, token: String) async throws -> (String, String) {
        struct User: Decodable { let sub, email: String; let email_verified: Bool }
        struct About: Decodable {
            struct Owner: Decodable { let permissionId, emailAddress: String }
            let user: Owner
        }
        let endpoint = source == .drive
            ? "https://www.googleapis.com/drive/v3/about?fields=user(permissionId,emailAddress)"
            : "https://openidconnect.googleapis.com/v1/userinfo"
        var request = URLRequest(url: URL(string: endpoint)!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let id, email: String
        if source == .drive {
            let about: About = try await response(request)
            (id, email) = (about.user.permissionId, about.user.emailAddress)
        } else {
            let user: User = try await response(request)
            guard user.email_verified else { throw URLError(.userAuthenticationRequired) }
            (id, email) = (user.sub, user.email)
        }
        guard id.wholeMatch(of: #/[A-Za-z0-9_-]{1,255}/#) != nil, email.utf8.count <= 320,
              email.wholeMatch(of: #/[^@\s]+@[^@\s]+/#) != nil, email.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw URLError(.badServerResponse) }
        return (id, email)
    }

    private func response<T: Decodable>(_ request: URLRequest) async throws -> T {
        try Task.checkCancellation()
        let (body, status) = try await exchange(request)
        try Task.checkCancellation()
        if status == 401 || (status == 400 && (try? JSONDecoder().decode(Failure.self, from: body))?.error == "invalid_grant") {
            throw URLError(.userAuthenticationRequired)
        }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: body)
    }
}
