import Combine
import Darwin
import SwiftUI

extension WorkerSource {
    var manager: String { isChat ? String(localized: "会话管理") : String(localized: "空间管理") }
    var folder: URL { Library.support.appendingPathComponent(rawValue) }
    var token: URL { folder.appendingPathComponent("connected") }

    var grant: URL { folder.appendingPathComponent("worker-grant") }

    var worker: URL? {
        // A broken installation must not silently fall back to another implementation.
        if HubStore.hasWorker(packageID) { return HubStore.worker(packageID) }
        return bundledWorker
    }

    var bundledWorker: URL? {
        #if PERSONOS_INTERNAL_HUB
        if requiresInstallation && Bundle.main.url(forResource: "Kristal/sync_catalog", withExtension: "py") == nil {
            return nil
        }
        #else
        guard !requiresInstallation else { return nil }
        #endif
        return Bundle.main.url(forResource: "Kristal/" + rawValue.lowercased() + "_sync", withExtension: "py")
    }

    // The Hub stages each approved package in its own content-addressed directory.
    // Older builds only saved an account pin, which can authorize the bundled worker alone.
    func binding(_ script: URL, pin: String) -> String {
        let revision = script == bundledWorker ? "bundled" : script.deletingLastPathComponent().lastPathComponent
        return Library.hash([packageID, revision, pin].joined(separator: "\n"))
    }

    func authorized(_ script: URL, pin: String) -> Bool {
        do {
            return try String(contentsOf: grant, encoding: .utf8) == binding(script, pin: pin)
        } catch CocoaError.fileReadNoSuchFile {
            return script == bundledWorker
        } catch { return false }
    }

    // An existing connection can always be revoked, even after removing its worker.
    var canManage: Bool { worker != nil || FileManager.default.fileExists(atPath: token.path) }
}

@MainActor final class LibraryConnector: ObservableObject {
    struct Space: Codable, Sendable {
        let id: String
        let title: String
    }

    struct Report: Codable, Sendable {
        var spaces: [Space]?
        var people: [DirectoryPerson]?
        var organization: String?
        var partialList: Bool?
        var pin: String?
        var port: Int?
        var available: Bool?
        var issue: String?
        var messages: Int?
        var chats: Int?
        var pending: Int?
        var failed: Int?
        var discovering: Bool?
        var updated: TimeInterval?
        var busy: Bool?
        var nextCheck: TimeInterval?
        var didCheck: Bool?
        var lastSuccess: Date?
    }

    @Published private(set) var connected = false
    @Published private(set) var needsReconnect = false
    @Published private(set) var paused = false
    @Published private(set) var running = false
    @Published private(set) var report = Report()
    @Published private(set) var issue = ""
    private var task: Task<Void, Never>?
    private var processes = [ObjectIdentifier: Process]()
    private var generation = 0
    private var changingPackage = false
    private var packageChanges: AnyCancellable?
    @Published private(set) var refreshRequested = false
    @Published private(set) var manual = false
    let source: WorkerSource
    private let vault: any WeChatVault
    init(_ source: WorkerSource = .hi, vault: (any WeChatVault)? = nil) {
        self.source = source
        self.vault = vault ?? PAKeychain(account: Library.hash(source.folder.path),
            service: "com.personos.local.wechat", label: "PersonOS · WeFlow")
        let center = NotificationCenter.default
        packageChanges = center.publisher(for: HubStore.willChange)
            .merge(with: center.publisher(for: HubStore.didChange))
            .sink { [weak self] change in
                guard let self, change.object as? String == source.packageID else { return }
                if change.name == HubStore.willChange {
                    self.changingPackage = true
                    self.stopWorker()
                    return
                }
                self.changingPackage = false
                self.objectWillChange.send()
                // Only a successful package change revokes the previous authorization.
                switch change.userInfo?["action"] as? String {
                case "install", "remove":
                    if self.connected { self.disconnect() }
                case "failed": self.start()
                default: break
                }
            }
    }
    private var root: URL { source.folder }
    private var token: URL { source.token }
    private var summary: URL { root.appendingPathComponent("summary.json") }

    private var enabled: URL { root.appendingPathComponent("enabled") }
    private func authorized(_ script: URL) -> Bool {
        guard let pin = try? SourceDirectory(source: source).account() else { return false }
        return source.authorized(script, pin: pin)
    }

    private func saveConnection(_ pin: String) throws {
        guard let script = source.worker else { throw LocalFailure(String(localized: "请先在插件市场安装采集器。")) }
        try Data(source.binding(script, pin: pin).utf8).write(to: source.grant, options: .atomic)
        try Data(pin.utf8).write(to: token, options: .atomic)
        needsReconnect = false
    }

    func start() {
        guard !changingPackage, task == nil, FileManager.default.fileExists(atPath: token.path) else { return }
        connected = true
        if let data = try? Data(contentsOf: summary), let saved = try? JSONDecoder().decode(Report.self, from: data) {
            report = saved
            issue = displayIssue(saved) ?? ""
        }
        needsReconnect = source.worker.map { !authorized($0) } ?? true
        paused = needsReconnect
        if source == .wechat && !paused {
            let pin = try? SourceDirectory(source: source).account()
            paused = pin == nil || (try? String(contentsOf: enabled, encoding: .utf8)) != pin
        }
        if !paused { schedule() }
    }

    // Probes, account discovery and directory lookups can overlap a scheduled sync.
    // Invalidate results already in flight, including an outstanding sign-in.
    func stopWorker() {
        generation &+= 1
        task?.cancel()
        manual = false
        refreshRequested = false
        task = nil
        for process in processes.values where process.isRunning {
            let pid = process.processIdentifier
            // The provider CLI may still be running under the worker.
            if pid > 1 && getpgid(pid) == pid { killpg(pid, SIGTERM) }
            else { process.terminate() }
        }
        processes.removeAll()
        running = false
    }

    func disconnect() {
        stopWorker()
        paused = true
        needsReconnect = true
        do {
            if source == .wechat {
                if FileManager.default.fileExists(atPath: enabled.path) { try FileManager.default.removeItem(at: enabled) }
                try vault.remove()
            }
            if FileManager.default.fileExists(atPath: token.path) { try FileManager.default.removeItem(at: token) }
        } catch {
            issue = String(localized: "未能断开连接，请检查本机目录权限。")
            return
        }
        connected = false
        paused = false
        needsReconnect = false
        issue = ""
        report = Report()
        try? FileManager.default.removeItem(at: summary)
        try? FileManager.default.removeItem(at: source.grant)
    }

    func schedule(refresh: Bool = false) {
        guard !changingPackage, !paused, !needsReconnect, source.worker != nil else { return }
        // Only the explicit "connect" button may initiate account discovery.
        if !connected && (refresh || source == .wechat) { return }
        if running {
            if refresh { refreshRequested = true }
            return
        }
        task?.cancel()
        running = true
        manual = refresh
        task = Task {
            let cadence = SyncCadence.standard
            var retryDelay = 30
            while !Task.isCancelled {
                running = true
                var seconds: Int
                do {
                    if !connected { try await connect() }
                    try Task.checkCancellation()
                    var state = try await invoke(manual ? "refresh" : "sync")
                    try Task.checkCancellation()
                    guard state.updated != nil else {
                        throw LocalFailure(displayIssue(state) ?? String(localized: "同步未完成，会自动重试。"))
                    }
                    if source == .wechat {
                        state.port = report.port
                    }
                    let finished = Date()
                    state.lastSuccess = state.didCheck == true ? finished : report.lastSuccess
                    try JSONEncoder().encode(state).write(to: summary, options: .atomic)
                    report = state
                    issue = displayIssue(state) ?? ""
                    seconds = cadence.delay(for: source, report: state, now: finished.timeIntervalSince1970)
                    retryDelay = 30
                } catch {
                    if Task.isCancelled { return }
                    issue = (error as? LocalFailure)?.message ?? String(localized: "无法运行同步组件，请检查本机安装。")
                    seconds = retryDelay
                    retryDelay = min(cadence.interval(source), retryDelay * 2)
                }
                manual = refreshRequested
                refreshRequested = false
                if connected && !paused && manual { continue }
                running = false
                guard connected && !paused else { return }
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
        }
    }

    // The saved report is a checkpoint. Localize known worker messages only when
    // presenting them, including reports written before a language change.
    private func displayIssue(_ report: Report) -> String? {
        guard source == .wechat, let issue = report.issue else { return report.issue }
        switch issue {
        case "WeFlow 的消息编号或时间无效。": return String(localized: "WeFlow 的消息编号或时间无效。")
        case "WeFlow 返回的单条消息超过接口限制。": return String(localized: "WeFlow 返回的单条消息超过接口限制。")
        case "调整分页大小后重试。": return String(localized: "调整分页大小后重试。")
        case "WeFlow 单页出现重复消息编号。": return String(localized: "WeFlow 单页出现重复消息编号。")
        case "同步已停止。": return String(localized: "同步已停止。")
        case "部分会话暂不可读，稍后重试。": return String(localized: "部分会话暂不可读，稍后重试。")
        case "未知操作。": return String(localized: "未知操作。")
        case "WeFlow 账号已切换，请断开并重新连接。": return String(localized: "WeFlow 账号已切换，请断开并重新连接。")
        case "请输入 1024 到 65535 之间的端口。": return String(localized: "请输入 1024 到 65535 之间的端口。")
        case "微信同步正在运行，稍后重试。": return String(localized: "微信同步正在运行，稍后重试。")
        case "请断开旧连接，再连接 WeFlow。": return String(localized: "请断开旧连接，再连接 WeFlow。")
        case "本机微信同步失败，已保留上次进度。": return String(localized: "本机微信同步失败，已保留上次进度。")
        case "本机返回的内容无法解析。": return String(localized: "本机返回的内容无法解析。")
        case "本机返回的格式无法识别。": return String(localized: "本机返回的格式无法识别。")
        case "未获本机接口授权": return String(localized: "未获本机接口授权")
        case "不支持的本机接口。": return String(localized: "不支持的本机接口。")
        case "请输入本机服务的访问令牌。": return String(localized: "请输入本机服务的访问令牌。")
        case "分页已失效，下次重新读取。": return String(localized: "分页已失效，下次重新读取。")
        case "请求过于频繁，稍后重试。": return String(localized: "请求过于频繁，稍后重试。")
        case "请确认本机服务已启动，接口和端口可用。": return String(localized: "请确认本机服务已启动，接口和端口可用。")
        case "本机读取失败": return String(localized: "本机读取失败")
        case "端口上的服务与 WeFlow Lite 不匹配，请核对端口。": return String(localized: "端口上的服务与 WeFlow Lite 不匹配，请核对端口。")
        case "未检测到服务，请检查 WeFlow 是否已开启服务并核对端口。": return String(localized: "未检测到服务，请检查 WeFlow 是否已开启服务并核对端口。")
        case "请先解锁 WeFlow，再重试。": return String(localized: "请先解锁 WeFlow，再重试。")
        case "请在 WeFlow 切换到创建授权时的微信账号。": return String(localized: "请在 WeFlow 切换到创建授权时的微信账号。")
        case "WeFlow 当前账号已变化，请切回授权账号再试。": return String(localized: "WeFlow 当前账号已变化，请切回授权账号再试。")
        case "授权已过期或撤销，请在 WeFlow 重新创建授权并用新凭据连接。": return String(localized: "授权已过期或撤销，请在 WeFlow 重新创建授权并用新凭据连接。")
        case "请重新授权账号信息、会话列表和消息分页，再用新凭据连接。": return String(localized: "请重新授权账号信息、会话列表和消息分页，再用新凭据连接。")
        case "请在 WeFlow 检查授权的会话范围，再刷新会话目录。": return String(localized: "请在 WeFlow 检查授权的会话范围，再刷新会话目录。")
        case "请核对授权的消息时间范围。同步全部历史时，创建授权时留空起止时间。": return String(localized: "请核对授权的消息时间范围。同步全部历史时，创建授权时留空起止时间。")
        case "请确认 WeFlow 版本支持数据集成，并能在其中查看微信会话。": return String(localized: "请确认 WeFlow 版本支持数据集成，并能在其中查看微信会话。")
        case "请在 WeFlow 的「数据集成中心」点「开启服务」。": return String(localized: "请在 WeFlow 的「数据集成中心」点「开启服务」。")
        case "请确认 WeFlow 能显示微信会话，服务已开启，再重试。": return String(localized: "请确认 WeFlow 能显示微信会话，服务已开启，再重试。")
        case "应用凭据无效或已过期，请在 WeFlow 重新创建授权并复制新凭据。": return String(localized: "应用凭据无效或已过期，请在 WeFlow 重新创建授权并复制新凭据。")
        case "只支持读取微信。": return String(localized: "只支持读取微信。")
        case "WeFlow 返回格式不匹配，请检查版本。": return String(localized: "WeFlow 返回格式不匹配，请检查版本。")
        case "WeFlow 分页位置无效。": return String(localized: "WeFlow 分页位置无效。")
        case "无法读取授权信息，请检查 WeFlow 版本。": return String(localized: "无法读取授权信息，请检查 WeFlow 版本。")
        case "WeFlow 返回的授权信息不完整。": return String(localized: "WeFlow 返回的授权信息不完整。")
        case "请确认 WeFlow 的授权账号已就绪。": return String(localized: "请确认 WeFlow 的授权账号已就绪。")
        case "会话编号缺失或重复，请刷新。": return String(localized: "会话编号缺失或重复，请刷新。")
        case "WeFlow 会话目录分页重复。": return String(localized: "WeFlow 会话目录分页重复。")
        case "WeFlow 返回了其他会话的消息。": return String(localized: "WeFlow 返回了其他会话的消息。")
        default: break
        }
        let http = "WeFlow 请求失败（HTTP ", guidance = "），请检查本机服务版本。"
        if issue.hasPrefix(http), issue.hasSuffix(guidance) {
            let code = String(issue.dropFirst(http.count).dropLast(guidance.count))
            if code.count == 3, code.allSatisfy(\.isNumber) {
                return String(localized: "WeFlow 请求失败（HTTP \(code)），请检查本机服务版本。")
            }
        }
        let missing = "缺少「", grant = "」权限，请在 WeFlow 补齐授权后用新凭据连接。"
        if issue.hasPrefix(missing), issue.hasSuffix(grant) {
            let scopes = String(issue.dropFirst(missing.count).dropLast(grant.count)).components(separatedBy: "」「")
            let names = ["授权账号信息": String(localized: "授权账号信息"),
                         "会话列表": String(localized: "会话列表"),
                         "消息分页": String(localized: "消息分页")]
            if scopes.allSatisfy({ names[$0] != nil }) {
                let list = scopes.compactMap { names[$0] }.joined(separator: String(localized: "」「"))
                return String(localized: "缺少「\(list)」权限，请在 WeFlow 补齐授权后用新凭据连接。")
            }
        }
        return issue
    }

    func checkWeFlow(port: Int) async -> Report {
        guard source == .wechat, !connected, !running else { return Report() }
        guard WeChatSettings.ports.contains(port) else { return Report(issue: String(localized: "请输入 1024 到 65535 之间的端口。")) }
        do {
            var result = try await invoke("probe", input: JSONEncoder().encode(["port": port]))
            result.issue = displayIssue(result)
            return result
        } catch {
            return Report(issue: (error as? LocalFailure)?.message ?? String(localized: "检测失败，请重试。"))
        }
    }

    func linkWeChat(_ config: WeChatSettings) async {
        guard source == .wechat, !running, !connected else { return }
        running = true
        issue = ""
        let started = generation
        defer { if started == generation { running = false } }
        do {
            let data = try JSONEncoder().encode(config)
            guard config.validCredential else { throw LocalFailure(String(localized: "请在 WeFlow 点「复制凭据」，粘贴完整的应用凭据。")) }
            var state = try await invoke("identify", input: data)
            try Task.checkCancellation()
            guard started == generation else { return }
            guard let pin = state.pin, pin.count == 64, pin.allSatisfy(\.isHexDigit) else {
                throw LocalFailure(displayIssue(state) ?? String(localized: "未能读取会话目录。"))
            }
            state.port = config.port
            if FileManager.default.fileExists(atPath: enabled.path) { try FileManager.default.removeItem(at: enabled) }
            try JSONEncoder().encode(state).write(to: summary, options: .atomic)
            try vault.replace(data)
            do { try saveConnection(pin) }
            catch { try vault.remove(); throw error }
            report = state
            paused = true
            connected = true
        } catch {
            if started == generation && !Task.isCancelled {
                issue = (error as? LocalFailure)?.message ?? String(localized: "连接失败，请检查本机服务和钥匙串权限。")
            }
        }
    }

    func pauseWeChat(_ pause: Bool) {
        guard source == .wechat, connected, !needsReconnect else { return }
        do {
            if pause {
                if FileManager.default.fileExists(atPath: enabled.path) { try FileManager.default.removeItem(at: enabled) }
                stopWorker()
            } else {
                guard let script = source.worker, authorized(script) else {
                    needsReconnect = true
                    return
                }
                let pin = try SourceDirectory(source: source).account()
                try Data(pin.utf8).write(to: enabled, options: .atomic)
            }
            issue = ""
            paused = pause
            if !pause { schedule(refresh: true) }
        } catch { issue = String(localized: "无法更改同步状态，请检查本机目录权限。") }
    }

    func refreshDirectory() {
        guard connected, !needsReconnect else { return }
        guard source == .wechat, paused else { schedule(refresh: true); return }
        guard !running else { return }
        running = true
        task = Task {
            defer { if !Task.isCancelled { running = false } }
            do {
                let state = try await invoke("directory")
                guard !Task.isCancelled else { return }
                issue = displayIssue(state) ?? ""
                if let updated = state.updated {
                    report.updated = updated
                    report.chats = state.chats
                }
            } catch { if !Task.isCancelled { issue = String(localized: "会话目录刷新失败。") } }
        }
    }

    private func connect() async throws {
        issue = ""
        let identity = try await invoke("identify")
        try Task.checkCancellation()
        guard let pin = identity.pin, pin.count == 64, pin.allSatisfy(\.isHexDigit) else {
            throw LocalFailure(identity.issue ?? String(localized: "请先登录采集器使用的本机账号。"))
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try saveConnection(pin)
        connected = true
    }

    func findPeople(_ query: String, pin: String) async throws -> Report {
        guard source == .redoc, connected, query.count <= 128 else { throw LocalFailure(String(localized: "请输入姓名、昵称或邮箱。")) }
        let result = try await invoke("people", input: Data(query.utf8))
        guard connected, result.pin == pin, result.people != nil else {
            throw LocalFailure(result.issue ?? String(localized: "账号已切换，请重新打开。"))
        }
        return result
    }

    func lookupSpace(_ link: String) async throws -> SourceDirectory.Entry {
        guard source == .redoc, connected, !link.isEmpty, link.utf8.count <= 4096 else {
            throw LocalFailure(String(localized: "请粘贴空间链接。"))
        }
        let result = try await invoke("lookup", input: Data(link.utf8))
        guard let pin = result.pin, let space = result.spaces?.first else {
            throw LocalFailure(result.issue ?? String(localized: "未找到这个空间。"))
        }
        return SourceDirectory.Entry(id: space.id, title: space.title, kind: "team", subtitle: "",
                                     listed: true, mode: .excluded, account: pin)
    }

    private func invoke(_ action: String, input: Data? = nil) async throws -> Report {
        try Task.checkCancellation()
        guard !changingPackage else { throw CancellationError() }
        guard let script = source.worker else {
            if connected {
                needsReconnect = true
                paused = true
            }
            throw LocalFailure(String(localized: "请在插件市场重新安装采集器。"))
        }
        if action != "probe" && action != "identify" {
            guard connected, !needsReconnect, authorized(script) else {
                needsReconnect = true
                paused = true
                throw LocalFailure(String(localized: "采集器或账号已变化，请断开后重新连接。"))
            }
        }
        var payload = input
        let p = Process(), output = Pipe()
        // Only the host may supply Python, never a Runtime/ alongside an installed package.
        guard let host = Bundle.main.url(forResource: "Kristal/archive", withExtension: "py") else {
            throw LocalFailure(String(localized: "未找到本机运行环境，请重新安装 PersonOS。"))
        }
        p.executableURL = WorkerRuntime.python(for: host)
        if source == .wechat {
            if payload == nil { payload = try vault.read() }
            guard payload != nil else { throw LocalFailure(String(localized: "应用凭据不可用，请断开后重新连接。")) }
            p.arguments = ["-IB", script.path, root.path, action]
        } else {
            guard let cli = Self.executable() else { throw LocalFailure(String(localized: "请先安装采集器所需的命令行工具并登录。")) }
            // A migrated worker can still import the exact host modules from its former bundle.
            let run = "import sys,runpy;sys.path.append(sys.argv.pop(1));sys.argv.pop(0);runpy.run_path(sys.argv[0],run_name='__main__')"
            p.arguments = ["-IB", "-c", run, host.deletingLastPathComponent().path, script.path,
                           root.path, cli, Library.agentHome.path, action]
        }
        p.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        p.currentDirectoryURL = script.deletingLastPathComponent()
        let pipe = payload == nil ? nil : Pipe()
        p.standardInput = pipe?.fileHandleForReading ?? FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardOutput = output
        try p.run()
        let started = generation
        let key = ObjectIdentifier(p)
        processes[key] = p
        defer { processes[key] = nil }
        if let pipe, let input = payload {
            let writer = pipe.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            do {
                try writer.write(contentsOf: input)
                try writer.close()
            } catch {
                try? writer.close()
                if p.isRunning { p.terminate() }
                throw error
            }
        }
        let result = try await Task.detached(priority: .utility) {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw LocalFailure(String(localized: "同步中断，会自动重试。")) }
            return try JSONDecoder().decode(Report.self, from: data)
        }.value
        try Task.checkCancellation()
        guard started == generation, source.worker == script else { throw CancellationError() }
        return result
    }

    static func executable() -> String? {
        let fm = FileManager.default
        let home = Library.agentHome
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = (try? fm.contentsOfDirectory(atPath: nvm.path)) ?? []
        var dirs = [home.path + "/.local/bin", home.path + "/.npm-global/bin", home.path + "/.bun/bin"]
        dirs += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { nvm.appendingPathComponent($0 + "/bin").path }
        if ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
            dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
        }
        return dirs.map { $0 + "/hi" }.first(where: fm.isExecutableFile(atPath:))
    }
}

struct WorkerConnectionDetail: View {
    @ObservedObject var hi: LibraryConnector
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var managing = false
    @State private var choosingPeople = false

    var body: some View {
        POSFormGroup {
            let available = hi.source.worker != nil
            let title = !available ? String(localized: "采集器不可用 · 同步已暂停")
                : hi.needsReconnect ? String(localized: "需要重新连接") : hi.connected ? String(localized: "已连接") : String(localized: "使用本机账号")
            POSFormRow(title: title, icon: "link") {
                if hi.connected {
                    Button(String(localized: "断开连接")) { confirm = true }.buttonStyle(POSChoice())
                        .alert(String(localized: "断开 \(hi.source.rawValue) 连接？"), isPresented: $confirm) {
                            Button(String(localized: "取消"), role: .cancel) {}
                            Button(String(localized: "断开连接"), role: .destructive) {
                                hi.disconnect()
                                if !available && !hi.connected { dismiss() }
                            }
                        } message: { Text(String(localized: "本机资料、同步进度和偏好会保留。")) }
                } else if available {
                    Button(hi.running ? String(localized: "连接中") : String(localized: "连接并同步")) { hi.schedule() }
                        .buttonStyle(POSChoice(primary: true)).disabled(hi.running)
                }
            }
            if available && hi.connected && !hi.needsReconnect {
                ConnectorSyncRows(frequency: SyncCadence.standard.label(hi.source),
                                  lastSuccess: hi.report.lastSuccess, running: hi.running,
                                  queued: hi.refreshRequested, disabled: hi.manual) {
                    hi.schedule(refresh: true)
                }
                if hi.source == .redoc {
                    POSNavigationRow(title: hi.source.manager, icon: "slider.horizontal.3") { managing = true }
                    POSNavigationRow(title: String(localized: "关注的人"), icon: "person.2") { choosingPeople = true }
                }
            }
        }
        .sheet(isPresented: $managing) {
            SourceDirectoryView(connector: hi)
                .preferredColorScheme(.light)
        }
        .sheet(isPresented: $choosingPeople) {
            FollowPeopleView(connector: hi).preferredColorScheme(.light)
        }
        if hi.needsReconnect {
            Text(hi.source.worker == nil ? String(localized: "请在插件市场重新安装采集器，或断开旧连接。") : String(localized: "采集器或账号已变化。请先断开，再重新连接。"))
                .font(.posControl).foregroundStyle(Color.hint)
        }
        if hi.source == .hi && hi.connected && !hi.needsReconnect && hi.source.worker != nil {
            ChatScopeControls(connector: hi, managing: $managing)
        }
        if !hi.issue.isEmpty {
            Text(hi.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
        }
    }
}

struct ChatScopeControls: View {
    @ObservedObject var connector: LibraryConnector
    @Binding var managing: Bool
    @State private var settings: SourceDirectory.ScopeSettings?
    @State private var issue = ""
    @State private var saving = false

    var body: some View {
        POSFormGroup {
            ForEach(ChatScope.allCases, id: \.rawValue) { scope in
                let label = connector.source == .wechat && scope == .service ? String(localized: "公众号与系统") : scope.label
                POSFormRow(title: label, icon: scope.icon) {
                    Toggle(label, isOn: Binding(
                        get: { settings?.enabled.contains(scope) ?? (scope != .service) },
                        set: { change(scope, enabled: $0) }
                    )).toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(saving || settings == nil)
                }
            }
            POSNavigationRow(title: String(localized: "会话管理"), icon: "slider.horizontal.3") { managing = true }
                .disabled(saving || settings == nil || (connector.source == .hi && settings?.enabled.isEmpty == true))
        }
        .task(id: connector.report.updated) {
            guard !saving else { return }
            do {
                let source = connector.source
                let current = try await Task.detached { try SourceDirectory(source: source).scopes() }.value
                guard !Task.isCancelled && !saving else { return }
                settings = current
                issue = ""
            } catch { issue = String(localized: "无法读取同步范围，请重新打开连接器。") }
        }
        if !issue.isEmpty {
            Text(issue).font(.posControl).foregroundStyle(POS.posTextWarning)
        }
    }

    private func change(_ scope: ChatScope, enabled: Bool) {
        guard let current = settings, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let source = connector.source
                settings = try await Task.detached {
                    let directory = SourceDirectory(source: source)
                    try directory.setScope(scope, enabled: enabled, settings: current)
                    return try directory.scopes()
                }.value
                issue = ""
                if enabled { connector.schedule(refresh: true) }
            } catch {
                issue = (error as? LocalFailure)?.message ?? String(localized: "未能保存同步范围，请重试。")
            }
        }
    }
}
