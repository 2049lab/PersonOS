import AppKit
import Combine

struct CloudApp: Hashable, Identifiable, Decodable {
    let slug: String
    let category: AppCategory
    let name: String
    struct Hosted: Hashable, Decodable {
        let preview: String
    }
    var preview: String?
    var direct: String?
    let callbackPort: Int?
    let consentName: String?
    let oauthHost: String?
    let hosted: Hosted?
    var id: String { slug }
    static let catalog: [CloudApp] = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "CloudApps"),
              let data = try? Data(contentsOf: url),
              let apps = try? JSONDecoder().decode([CloudApp].self, from: data)
        else { return [] }
        return apps
    }()

    private static let aliases = [
        "gmail": "谷歌 邮箱 邮件", "outlook": "微软 邮箱 邮件", "zoho_mail": "邮箱 邮件",
        "slack": "聊天 消息", "discord": "聊天 消息", "whatsapp": "聊天 消息",
        "sayver": "SIT MCP 录音 事件 摘要 会议纪要 待办",
        "googlecalendar": "谷歌 日历 会议", "googlemeet": "谷歌 视频会议",
        "zoom": "视频会议", "webex": "视频会议", "zoho_meeting": "会议", "microsoft_teams": "微软 消息 聊天 会议",
        "googledrive": "谷歌 云盘 网盘", "one_drive": "微软 云盘 网盘", "dropbox": "云盘 网盘",
        "googledocs": "谷歌 文档", "googlesheets": "谷歌 表格", "excel": "微软 表格",
        "notion": "笔记 文档", "onenote": "微软 笔记", "confluence": "知识库 文档",
        "googlephotos": "谷歌 照片", "figma": "原型 设计", "canva": "可画 海报",
        "github": "代码 仓库", "gitlab": "代码 仓库", "bitbucket": "代码 仓库",
        "jira": "项目管理 研发 缺陷", "linear": "项目管理 研发", "trello": "项目管理 看板",
        "todoist": "待办 清单", "ticktick": "滴答清单 待办", "microsoft_todo": "微软 待办",
    ]

    var keywords: String {
        let route = direct == nil ? "Composio" : "直连"
        return [slug, "云端", route, Self.aliases[slug] ?? "", preview ?? ""].joined(separator: " ")
    }
}

struct CloudOption: Identifiable, Equatable {
    let id: String
    let name: String
}

struct CloudReply {
    var connected = false
    var pending = false
    var lines: [String]?
    var options: [CloudOption]?
}

enum CloudAction: Equatable {
    case connect, check, preview

    var request: [String: Any] {
        switch self {
        case .connect: return ["action": "connect"]
        case .check: return ["action": "check"]
        case .preview: return ["action": "preview"]
        }
    }
}

enum CloudWorker {
    private static func vault(_ host: String?) -> PAKeychain {
        PAKeychain(account: Library.hash(Library.support.path + "/" + (host ?? "composio")),
                    service: "com.personos.local.cloud", label: "PersonOS · " + (host ?? "Composio"))
    }

    static func signOut(_ host: String? = nil) throws { try vault(host).remove() }

    static func perform(_ app: CloudApp, _ action: CloudAction, _ selection: String?,
                        saved: @MainActor @Sendable () -> Void) async throws -> CloudReply {
        let vault = vault(app.direct)
        var request = action.request
        request["slug"] = app.slug
        request["hosted"] = app.direct == nil
        if let selection { request["selection"] = selection }
        if let data = try vault.read() {
            request["credentials"] = try JSONSerialization.jsonObject(with: data)
        } else if action != .connect {
            throw LocalFailure("请重新连接应用。")
        }
        guard let script = Bundle.main.url(forResource: "cloud", withExtension: "mjs", subdirectory: "Pico"),
              let resources = Bundle.main.resourceURL else { throw LocalFailure("未安装云端组件。") }
        let worker = Process(), input = Pipe(), output = Pipe()
        worker.executableURL = resources.deletingLastPathComponent().appendingPathComponent("Helpers/pico-node")
        worker.arguments = ["--use-system-ca", script.path]
        worker.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        let failure = LocalFailure(app.direct == nil ? "连接未完成，请检查网络或在云端页退出 Composio 后重试。" : "连接未完成，请检查网络或移除本机连接后重试。")
        let hosts = app.direct.map { [app.oauthHost ?? $0] } ?? ["login.composio.dev", "connect.composio.dev"]
        let payload = try JSONSerialization.data(withJSONObject: request)
        try Task.checkCancellation()
        try worker.run()
        return try await withTaskCancellationHandler {
            defer {
                try? input.fileHandleForWriting.close()
                if worker.isRunning { worker.terminate() }
            }
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                else { throw failure }
                if let credentials = row["credentials"] as? [String: Any] {
                    try vault.replace(JSONSerialization.data(withJSONObject: credentials))
                    await saved()
                    continue
                }
                if let browser = row["browser"] as? String {
                    guard action == .connect, let url = URL(string: browser), url.scheme == "https",
                          hosts.contains(url.host ?? ""), url.user == nil, url.password == nil,
                          url.port == nil || url.port == 443,
                          await MainActor.run(body: { NSWorkspace.shared.open(url) }) else { throw failure }
                    if row["pending"] as? Bool == true { return CloudReply(pending: true) }
                    continue
                }
                if let active = row["connected"] as? Bool {
                    let options = (row["options"] as? [[String: String]])?.compactMap { item -> CloudOption? in
                        guard let id = item["id"], let name = item["name"] else { return nil }
                        return CloudOption(id: id, name: name)
                    }
                    return CloudReply(connected: active, lines: row["lines"] as? [String], options: options)
                }
                if row["failure"] as? String == "DECLINED" {
                    throw LocalFailure("未获得授权。需要时可重新连接。")
                }
                if let port = app.callbackPort, let reason = row["failure"] as? String {
                    if reason == "CALLBACK_UNREGISTERED" {
                        throw LocalFailure("Sayver SIT 尚未登记匹配的授权回调 http://127.0.0.1:\(port)/callback。")
                    }
                    if reason == "EADDRINUSE" {
                        throw LocalFailure("本机授权端口 \(port) 正被占用，请结束其他登录流程后重试。")
                    }
                }
                if row["failure"] as? String == "tool" {
                    throw LocalFailure("当前账号没有开放所需的查询，请核对工作区权限或服务版本。")
                }
                if row["failure"] as? String == "request" {
                    throw LocalFailure("请检查该应用的账号授权、可用权限和服务额度。")
                }
                throw failure
            }
            throw failure
        } onCancel: {
            if worker.isRunning { worker.terminate() }
        }
    }
}

@MainActor
final class CloudConnections: ObservableObject {
    @Published private(set) var connected: Set<String>
    /// Local reminders only. Browser handoffs and granted accounts have
    /// independent lifetimes and are never inferred from this list.
    @Published private(set) var queued = [String]()
    @Published private(set) var pending = Set<String>()
    @Published private(set) var busy: String?
    @Published private(set) var logins: Set<String>
    @Published private(set) var issue = ""
    @Published private(set) var legacy = Set<String>()
    private(set) var authorizing = false
    private var task: Task<Void, Never>?
    private let defaults: UserDefaults
    private let catalog: [CloudApp]
    private let key = "cloud." + Library.hash(Library.support.path)
    typealias Perform = (CloudApp, CloudAction, String?, @MainActor @Sendable () -> Void) async throws -> CloudReply
    private let perform: Perform

    private let removeLogin: (String?) throws -> Void

    init(defaults: UserDefaults = .standard, catalog: [CloudApp] = CloudApp.catalog,
         removeLogin: @escaping (String?) throws -> Void = CloudWorker.signOut,
         perform: @escaping Perform = CloudWorker.perform) {
        self.defaults = defaults
        self.catalog = catalog
        self.perform = perform
        self.removeLogin = removeLogin
        // The previous format persisted only slugs. An existing hosted account remains on that route
        // until the user explicitly switches, even if another app shares its new direct host.
        let stored = Set(defaults.stringArray(forKey: key) ?? [])
        connected = Set(stored.map { $0.hasPrefix("direct/") ? String($0.dropFirst(7)) : $0 })
        legacy = Set(catalog.filter { $0.hosted != nil && stored.contains($0.slug) }.map(\.slug))
        logins = Set(defaults.stringArray(forKey: key + ".logins") ?? [])
        queued = unconnected(defaults.stringArray(forKey: key + ".queue") ?? [])
    }

    private func unconnected(_ ids: [String]) -> [String] {
        var available = Set(catalog.map(\.slug)).subtracting(connected)
        return ids.filter { available.remove($0) != nil }
    }

    func queue(_ ids: [String]) {
        let next = unconnected(queued + ids)
        guard next != queued else { return }
        queued = next
        defaults.set(next, forKey: key + ".queue")
    }

    func dismissQueued(_ id: String) {
        guard queued.contains(id) else { return }
        queued.removeAll { $0 == id }
        defaults.set(queued, forKey: key + ".queue")
    }

    private func persist() {
        let entries = catalog.filter { connected.contains($0.slug) }.map { app in
            app.direct != nil && !legacy.contains(app.slug) ? "direct/" + app.slug : app.slug
        }
        defaults.set(entries, forKey: key)
    }

    func route(_ app: CloudApp) -> CloudApp {
        guard legacy.contains(app.slug), let hosted = app.hosted else { return app }
        var copy = app
        copy.direct = nil
        copy.preview = hosted.preview
        return copy
    }

    func sharesLogin(_ app: CloudApp) -> Bool {
        guard let host = app.direct else { return false }
        return catalog.contains {
            $0.slug != app.slug && connected.contains($0.slug) && route($0).direct == host
        }
    }

    private func execute(_ app: CloudApp, _ action: CloudAction, _ selection: String?) async throws -> CloudReply {
        try await perform(app, action, selection) { [self] in
            // A refresh can succeed even if the subsequent read fails.
            logins.insert(app.direct ?? "composio")
            defaults.set(Array(logins), forKey: key + ".logins")
        }
    }

    func request(_ source: CloudApp, _ action: CloudAction, selection: String? = nil,
                 choose: @escaping ([CloudOption]) -> Void = { _ in },
                 show: @escaping ([String]) -> Void = { _ in }) {
        let app = action == .connect ? source : route(source)
        guard busy == nil, action != .preview || (connected.contains(app.slug) && app.preview != nil) else { return }
        busy = app.slug
        authorizing = action == .connect
        issue = ""
        task = Task {
            defer { busy = nil; task = nil; authorizing = false }
            do {
                let reply = try await execute(app, action, selection)
                try Task.checkCancellation()
                if reply.pending {
                    pending.insert(app.slug)
                } else if reply.connected {
                    if app.direct != nil { legacy.remove(app.slug) }
                    connected.insert(app.slug)
                    pending.remove(app.slug)
                    if let options = reply.options { choose(options) }
                    if let lines = reply.lines { show(lines) }
                } else {
                    connected.remove(app.slug)
                    legacy.remove(app.slug)
                    issue = "尚未确认授权，请在浏览器完成后再检查。"
                }
                persist()
                if reply.connected && !reply.pending { dismissQueued(app.slug) }
            } catch {
                if !Task.isCancelled { issue = (error as? LocalFailure)?.message ?? "连接失败，请重试。" }
            }
        }
    }

    func cancel() { task?.cancel() }

    func forget(_ app: CloudApp) {
        guard busy == nil else { return }
        if let host = app.direct, logins.contains(host), !sharesLogin(app) {
            do {
                try removeLogin(host)
                logins.remove(host)
                defaults.set(Array(logins), forKey: key + ".logins")
            }
            catch { issue = error.localizedDescription; return }
        }
        connected.remove(app.slug)
        legacy.remove(app.slug)
        pending.remove(app.slug)
        dismissQueued(app.slug)
        persist()
        issue = ""
    }

    func signOut() {
        guard busy == nil else { return }
        do {
            try removeLogin(nil)
            logins.remove("composio")
            pending.removeAll()
            let direct = catalog.filter { route($0).direct != nil }.map(\.slug)
            connected.formIntersection(direct)
            legacy.removeAll()
            persist()
            defaults.set(Array(logins), forKey: key + ".logins")
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func clearIssue() { if busy == nil { issue = "" } }
}
