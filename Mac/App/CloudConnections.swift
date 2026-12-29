import AppKit
import Combine

struct CloudApp: Hashable, Identifiable, Decodable {
    let slug: String
    let name: String
    struct Hosted: Hashable, Decodable {
        let preview: String
    }
    var preview: String?
    var direct: String?
    let consentName: String?
    let hosted: Hosted?
    var id: String { slug }
    var chatScope: String {
        if slug == "gmail", preview != nil { return "搜索邮件、按需读取正文" }
        if slug == "sayver" { return "SIT 的录音事件、事件摘要和待办，不含音频和逐字稿" }
        return preview ?? "仅连接状态"
    }

    static let catalog: [CloudApp] = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "CloudApps"),
              let data = try? Data(contentsOf: url),
              let apps = try? JSONDecoder().decode([CloudApp].self, from: data)
        else { return [] }
        return apps
    }()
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
    var messages: [[String: String]]?
    var sayver: [String: Any]?
}

enum CloudAction: Equatable {
    case check, preview
    case gmailSearch(String, Int)
    case gmailRead(String)
    case sayver(SayverRead)

    var request: [String: Any] {
        switch self {
        case .check: return ["action": "check"]
        case .preview: return ["action": "preview"]
        case .gmailSearch(let query, let limit):
            return ["action": "gmail_search", "query": query, "limit": limit]
        case .gmailRead(let id): return ["action": "gmail_read", "message_id": id]
        case .sayver(let read): return read.request
        }
    }
}

/// Both callers use existing credentials. The Mac no longer initiates cloud sign-in.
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
        } else {
            throw LocalFailure("此账号的本机登录信息已失效。")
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
        let failure = LocalFailure("无法确认已有授权，请检查网络和账号状态。")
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
                guard row["browser"] == nil else { throw failure }
                if let active = row["connected"] as? Bool {
                    let options = (row["options"] as? [[String: String]])?.compactMap { item -> CloudOption? in
                        guard let id = item["id"], let name = item["name"] else { return nil }
                        return CloudOption(id: id, name: name)
                    }
                    return CloudReply(connected: active, lines: row["lines"] as? [String], options: options,
                                      messages: row["messages"] as? [[String: String]],
                                      sayver: row["sayver"] as? [String: Any])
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
    @Published private(set) var pending = Set<String>()
    @Published private(set) var busy: String?
    @Published private(set) var logins: Set<String>
    @Published private(set) var issue = ""
    @Published private(set) var legacy = Set<String>()
    @Published private(set) var sessionID: UUID
    var chatReading: Bool { busy != nil && task == nil }
    private var task: Task<Void, Never>?
    private let defaults: UserDefaults
    private let key = "cloud." + Library.hash(Library.support.path)
    typealias Perform = (CloudApp, CloudAction, String?, @MainActor @Sendable () -> Void) async throws -> CloudReply
    private let perform: Perform

    private let removeLogin: (String?) throws -> Void

    init(defaults: UserDefaults = .standard,
         removeLogin: @escaping (String?) throws -> Void = CloudWorker.signOut,
         perform: @escaping Perform = CloudWorker.perform) {
        self.defaults = defaults
        self.perform = perform
        self.removeLogin = removeLogin
        let session = defaults.string(forKey: key + ".session").flatMap(UUID.init(uuidString:)) ?? UUID()
        sessionID = session
        defaults.set(session.uuidString, forKey: key + ".session")
        // Preserve the original route even when another app shares a direct login.
        let stored = Set(defaults.stringArray(forKey: key) ?? [])
        connected = Set(stored.map { $0.hasPrefix("direct/") ? String($0.dropFirst(7)) : $0 })
        legacy = Set(CloudApp.catalog.filter { $0.hosted != nil && stored.contains($0.slug) }.map(\.slug))
        logins = Set(defaults.stringArray(forKey: key + ".logins") ?? [])
        pending = Set(defaults.stringArray(forKey: key + ".pending") ?? []).subtracting(connected)
    }

    var managedApps: [CloudApp] {
        CloudApp.catalog.filter { connected.contains($0.slug) || pending.contains($0.slug) }
    }

    // Failed sign-ins can leave a credential behind. It can only be cleared.
    var unusedLogins: [String] {
        let inUse = Set(managedApps.compactMap { route($0).direct })
        return logins.subtracting(inUse).subtracting(["composio"]).sorted()
    }

    private func persist() {
        let entries = CloudApp.catalog.filter { connected.contains($0.slug) }.map { app in
            app.direct != nil && !legacy.contains(app.slug) ? "direct/" + app.slug : app.slug
        }
        if Set(entries) != Set(defaults.stringArray(forKey: key) ?? []) {
            sessionID = UUID()
            defaults.set(sessionID.uuidString, forKey: key + ".session")
        }
        defaults.set(entries, forKey: key)
        defaults.set(Array(pending), forKey: key + ".pending")
    }

    func route(_ app: CloudApp) -> CloudApp {
        guard legacy.contains(app.slug), let hosted = app.hosted else { return app }
        var copy = app
        copy.direct = nil
        copy.preview = hosted.preview
        return copy
    }

    func sharesLogin(_ app: CloudApp) -> Bool {
        guard let host = route(app).direct else { return false }
        return managedApps.contains { $0.slug != app.slug && route($0).direct == host }
    }

    private func execute(_ app: CloudApp, _ action: CloudAction, _ selection: String?) async throws -> CloudReply {
        try await perform(app, action, selection) { [self] in
            // A refresh can succeed even if the subsequent read fails.
            logins.insert(app.direct ?? "composio")
            defaults.set(Array(logins), forKey: key + ".logins")
        }
    }

    func readForChat(_ app: CloudApp, action: CloudAction, selection: String?) async throws -> CloudReply {
        guard busy == nil else { throw LocalFailure("连接器正在处理另一项请求，请稍后再试。") }
        guard connected.contains(app.slug), app.preview != nil,
              let source = CloudApp.catalog.first(where: { $0.slug == app.slug }), route(source) == app
        else { throw LocalFailure("此账号不可用，请检查已有授权。") }
        switch action {
        case .preview: break
        case .gmailSearch, .gmailRead:
            guard app.slug == "gmail" else { throw LocalFailure("邮件查询仅适用于 Gmail。") }
        case .sayver:
            guard app.slug == "sayver", app.direct != nil else { throw LocalFailure("Sayver 账号不可用。") }
        case .check: throw LocalFailure("聊天不能检查账号授权。")
        }
        busy = app.slug
        defer { busy = nil }
        try Task.checkCancellation()
        let response = try await execute(app, action, selection)
        try Task.checkCancellation()
        guard response.connected else {
            connected.remove(app.slug)
            legacy.remove(app.slug)
            persist()
            throw LocalFailure("此账号授权已失效，已停止读取。")
        }
        return response
    }

    func request(_ source: CloudApp, _ action: CloudAction, selection: String? = nil,
                 choose: @escaping ([CloudOption]) -> Void = { _ in },
                 show: @escaping ([String]) -> Void = { _ in }) {
        guard busy == nil, managedApps.contains(source) else { return }
        let app = route(source)
        switch action {
        case .check: break
        case .preview: guard connected.contains(app.slug), app.preview != nil else { return }
        default: return
        }
        busy = app.slug
        issue = ""
        task = Task {
            defer { busy = nil; task = nil }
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
                    issue = pending.contains(app.slug) ? "尚未确认授权。" : "此账号授权已失效，已停止读取。"
                }
                persist()
            } catch {
                if !Task.isCancelled { issue = (error as? LocalFailure)?.message ?? "连接失败，请重试。" }
            }
        }
    }

    func cancel() { task?.cancel() }

    func forget(_ app: CloudApp) {
        guard busy == nil, managedApps.contains(app) else { return }
        if let host = route(app).direct, logins.contains(host), !sharesLogin(app) {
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
        persist()
        issue = ""
    }

    func signOut(_ host: String = "composio") {
        guard busy == nil, host == "composio" || unusedLogins.contains(host) else { return }
        do {
            try removeLogin(host == "composio" ? nil : host)
            logins.remove(host)
            if host == "composio" {
                let direct = managedApps.filter { route($0).direct != nil }.map(\.slug)
                connected.formIntersection(direct)
                pending.formIntersection(direct)
                legacy.removeAll()
            }
            persist()
            defaults.set(Array(logins), forKey: key + ".logins")
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func clearIssue() { if busy == nil { issue = "" } }
}
