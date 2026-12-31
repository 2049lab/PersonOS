import CryptoKit
import Foundation
import SwiftUI

/// Only the host handles Microsoft device sign-in and the long-lived refresh token.
enum GraphFeed: String, CaseIterable {
    case mail, calendar, contacts, drive, notes, todo, planner, teams

    var title: String {
        switch self {
        case .mail: String(localized: "收件箱邮件")
        case .calendar: String(localized: "未来两周日程")
        case .contacts: String(localized: "联系人姓名")
        case .drive: String(localized: "OneDrive 根目录文件")
        case .notes: String(localized: "OneNote 页面标题")
        case .todo: String(localized: "To Do 默认列表")
        case .planner: String(localized: "我的 Planner 任务")
        case .teams: String(localized: "指定 Teams 聊天")
        }
    }

    var permission: String {
        switch self {
        case .mail: "Mail.ReadBasic"
        case .calendar: "Calendars.ReadBasic"
        case .contacts: "Contacts.Read"
        case .drive: "Files.Read"
        case .notes: "Notes.Read"
        case .todo, .planner: "Tasks.Read"
        case .teams: "Chat.Read"
        }
    }
}

private final class HubNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GraphLogin {
    typealias Fields = [String: String]
    typealias Exchange = (URLRequest) async throws -> Data
    let send: Exchange

    init(send: @escaping Exchange = GraphLogin.exchange) { self.send = send }

    static func exchange(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: HubNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (body, reply) = try await session.data(for: request)
        guard let http = reply as? HTTPURLResponse, [200, 400].contains(http.statusCode), body.count <= 65_536 else {
            throw LocalFailure(String(localized: "Microsoft 登录失败，请检查网络和租户设置。"))
        }
        return body
    }

    private struct Response: Decodable {
        let user_code, device_code, access_token, refresh_token, error: String?
        let expires_in, interval: Int?
    }

    static func scopes(_ feeds: Set<GraphFeed>) -> String {
        (["offline_access", "User.Read"] + Set(feeds.map(\.permission)).sorted()).joined(separator: " ")
    }

    private func request(_ action: String, _ fields: Fields) async throws -> Response {
        let tenant = fields["tenant"] ?? "common"
        guard tenant == "common" || UUID(uuidString: tenant) != nil,
              UUID(uuidString: fields["client_id"] ?? "") != nil else { throw LocalFailure(String(localized: "请检查应用 ID 和租户 ID。")) }
        var request = URLRequest(url: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/\(action)")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.filter { $0.key != "tenant" }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }.joined(separator: "&").utf8)
        return try JSONDecoder().decode(Response.self, from: await send(request))
    }

    func authorize(client: String, tenant: String, feeds: Set<GraphFeed>, chat: String,
                   showCode: @MainActor (String) -> Void) async throws -> Fields {
        try Task.checkCancellation()
        guard !feeds.isEmpty else { throw LocalFailure(String(localized: "请至少选一项。")) }
        let base = ["client_id": client, "tenant": tenant.isEmpty ? "common" : tenant]
        var start = base
        start["scope"] = Self.scopes(feeds)
        let challenge = try await request("devicecode", start)
        try Task.checkCancellation()
        guard let code = challenge.user_code, !code.isEmpty, code.count <= 24,
              let device = challenge.device_code, !device.isEmpty, let lifetime = challenge.expires_in, lifetime > 0
        else { throw LocalFailure(String(localized: "请检查应用 ID、租户和公共客户端流设置。")) }
        await showCode(code)
        var wait = max(5, challenge.interval ?? 5)
        let end = ContinuousClock.now.advanced(by: .seconds(min(900, lifetime)))
        while ContinuousClock.now < end {
            try await Task.sleep(for: .seconds(wait))
            var poll = base
            poll["grant_type"] = "urn:ietf:params:oauth:grant-type:device_code"
            poll["device_code"] = device
            let response = try await request("token", poll)
            try Task.checkCancellation()
            if response.error == "authorization_pending" { continue }
            if response.error == "slow_down" { wait = min(60, wait + 5); continue }
            guard let refresh = response.refresh_token, !refresh.isEmpty,
                  let access = response.access_token, !access.isEmpty else {
                throw LocalFailure(String(localized: "Microsoft 未完成授权，请重试。"))
            }
            var me = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me?$select=id")!)
            me.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            let profile = try JSONDecoder().decode(Fields.self, from: await send(me))
            try Task.checkCancellation()
            guard let id = profile["id"], !id.isEmpty else { throw LocalFailure(String(localized: "无法确认 Microsoft 账号。")) }
            var saved = base
            saved["feeds"] = feeds.map(\.rawValue).sorted().joined(separator: ",")
            saved["account"] = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
            if feeds.contains(.teams) { saved["channel"] = chat }
            saved["refreshToken"] = refresh
            return saved
        }
        throw LocalFailure(String(localized: "登录码已过期，请重试。"))
    }

    func renew(_ grant: Fields) async throws -> (payload: Fields, replacement: Fields?) {
        guard let client = grant["client_id"], let tenant = grant["tenant"], let owner = grant["account"],
              let refresh = grant["refreshToken"], let values = grant["feeds"] else {
            throw LocalFailure(String(localized: "请重新连接 Microsoft 365。"))
        }
        let keys = values.split(separator: ",")
        let feeds = Set(keys.compactMap { GraphFeed(rawValue: String($0)) })
        guard !feeds.isEmpty, feeds.count == keys.count else { throw LocalFailure(String(localized: "请重新选择采集范围。")) }
        let result = try await request("token", ["tenant": tenant, "client_id": client, "refresh_token": refresh,
                                                 "grant_type": "refresh_token", "scope": Self.scopes(feeds)])
        guard let bearer = result.access_token, !bearer.isEmpty else { throw LocalFailure(String(localized: "请重新连接 Microsoft 365。")) }
        var replacement: Fields?
        if let next = result.refresh_token, !next.isEmpty && next != refresh {
            var updated = grant
            updated["refreshToken"] = next
            replacement = updated
        }
        var payload = ["token": bearer, "account": owner, "feeds": values]
        if feeds.contains(.teams) { payload["channel"] = grant["channel"] }
        return (payload, replacement)
    }
}

struct MicrosoftSetup: View {
    private static let signInURL = URL(string: "https://microsoft.com/devicelogin")!
    let item: HubEntry
    @ObservedObject var hub: HubStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @FocusState private var headingFocused: Bool
    @State private var client = ""
    @State private var tenant = ""
    @State private var chat = ""
    @State private var includeSender = false
    @State private var feeds: Set<GraphFeed> = []
    @State private var login: Task<Void, Never>?
    @State private var code = ""
    @State private var issue = ""

    private func start() {
        guard login == nil, !feeds.isEmpty, !hub.busy else { return }
        issue = ""
        headingFocused = true
        let options = item.mailOptions(selected: feeds.contains(.mail), includeSender: includeSender)
        login = Task {
            defer { if !Task.isCancelled { login = nil; code = "" } }
            do {
                let grant = try await GraphLogin().authorize(client: client, tenant: tenant, feeds: feeds, chat: chat) { value in
                    guard !Task.isCancelled else { return }
                    code = value
                    openURL(Self.signInURL)
                }
                try Task.checkCancellation()
                guard !hub.busy else { throw LocalFailure(String(localized: "市场正在更新，请重试。")) }
                await hub.connectSnapshot(item, options: options, credentials: grant)
                try Task.checkCancellation()
                if hub.issue.isEmpty { dismiss() } else { issue = hub.issue }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                issue = (error as? LocalFailure)?.message ?? String(localized: "无法登录 Microsoft，请检查网络和授权。")
            }
        }
    }

    private func cancelLogin() {
        login?.cancel()
        login = nil
        code = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "连接 Microsoft 365")).font(.system(size: 21, weight: .semibold))
                .focusable().focusEffectDisabled().focused($headingFocused)
                .onTapGesture { headingFocused = true }
            if code.isEmpty {
                HubSheetContent(limit: 485) {
                    VStack(alignment: .leading, spacing: 14) {
                        options
                        if !feeds.isEmpty {
                            Rule()
                            HubCollectionPreview(item: item, feeds: Set(feeds.map(\.rawValue)), includeSender: includeSender)
                                .onTapGesture { headingFocused = true }
                            if feeds.contains(.mail) && item.offersMailFields {
                                Toggle(String(localized: "同时保存发件人"), isOn: $includeSender).toggleStyle(.checkbox).disabled(login != nil)
                            }
                        }
                    }
                }
            } else {
                Text(String(localized: "在 Microsoft 登录页面输入下方代码，确认账号和读取权限。"))
                    .fixedSize(horizontal: false, vertical: true)
                Text(code).font(.title.monospaced()).textSelection(.enabled)
                Link(String(localized: "前往 Microsoft 登录"), destination: Self.signInURL)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextDanger) }
            HStack {
                if login != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "取消")) { cancelLogin(); dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                if login == nil {
                    Button(String(localized: "登录并允许采集"), action: start).buttonStyle(POSChoice(primary: true))
                        .disabled(feeds.isEmpty || (feeds.contains(.teams) && chat.isEmpty) || UUID(uuidString: client) == nil ||
                                  (!tenant.isEmpty && UUID(uuidString: tenant) == nil) || hub.busy)
                }
            }
        }.padding(24).frame(width: 500).font(.system(size: 15)).foregroundStyle(Color.ink)
            .defaultFocus($headingFocused, true).controlSize(.large)
            .background(Color.white.onTapGesture { headingFocused = true })
            .onDisappear(perform: cancelLogin)
    }

    @ViewBuilder private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            SnapshotField(label: String(localized: "应用程序（客户端）ID"), text: $client)
            SnapshotField(label: String(localized: "目录（租户）ID，多租户应用可留空"), text: $tenant)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                ForEach(GraphFeed.allCases, id: \.self) { feed in
                    Toggle(feed.title, isOn: Binding(get: { feeds.contains(feed) }, set: { enabled in
                        if enabled { feeds.insert(feed) } else { feeds.remove(feed) }
                    })).toggleStyle(.checkbox)
                }
            }
            if feeds.contains(.teams) {
                SnapshotField(label: String(localized: "工作或学校账号的 Teams 聊天 ID"), text: $chat)
            }
        }.disabled(login != nil)
        Link(String(localized: "查看应用注册和只读权限"), destination: URL(string: "https://github.com/2049lab/personos-hub/tree/main/connectors/microsoft-365")!)
    }
}
