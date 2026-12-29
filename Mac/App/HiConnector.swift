import SwiftUI

/// The subscriptions share scheduling and preferences. Each worker owns its source and storage.
enum HiSource: String, Sendable {
    case hi = "Hi"
    case redoc = "REDoc"
    case wechat = "WeChat"
    var isChat: Bool { self != .redoc }
    var manager: String { isChat ? "会话管理" : "空间管理" }
    var folder: URL { Library.support.appendingPathComponent(rawValue) }
    var token: URL { folder.appendingPathComponent("connected") }

    var worker: URL? {
        if self != .wechat && Bundle.main.url(forResource: "Kristal/sync_catalog", withExtension: "py") == nil {
            return nil
        }
        return Bundle.main.url(forResource: "Kristal/" + rawValue.lowercased() + "_sync", withExtension: "py")
    }

    // An existing connection can always be revoked, even after removing its worker.
    var canManage: Bool { worker != nil || FileManager.default.fileExists(atPath: token.path) }
}

@MainActor final class HiConnector: ObservableObject {
    struct Space: Codable, Sendable {
        let id: String
        let title: String
    }

    struct Report: Codable, Sendable {
        var spaces: [Space]?
        var people: [REDocPerson]?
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
    @Published private(set) var paused = false
    @Published private(set) var running = false
    @Published private(set) var report = Report()
    @Published private(set) var issue = ""
    private var task: Task<Void, Never>?
    private var process: Process?
    @Published private(set) var refreshRequested = false
    @Published private(set) var manual = false
    let source: HiSource
    private let vault: any WeChatVault
    init(_ source: HiSource = .hi, vault: (any WeChatVault)? = nil) {
        self.source = source
        self.vault = vault ?? PAKeychain(account: Library.hash(source.folder.path),
            service: "com.personos.local.wechat", label: "PersonOS · WeFlow")
    }
    private var root: URL { source.folder }
    private var token: URL { source.token }
    private var summary: URL { root.appendingPathComponent("summary.json") }

    private var enabled: URL { root.appendingPathComponent("enabled") }
    func start() {
        guard task == nil, FileManager.default.fileExists(atPath: token.path) else { return }
        connected = true
        guard source.worker != nil else {
            paused = true
            return
        }
        if let data = try? Data(contentsOf: summary), let saved = try? JSONDecoder().decode(Report.self, from: data) {
            report = saved
            issue = saved.issue ?? ""
        }
        if source == .wechat {
            paused = !FileManager.default.fileExists(atPath: enabled.path)
        }
        if !paused { schedule() }
    }

    private func stopWorker() {
        task?.cancel()
        manual = false
        refreshRequested = false
        task = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        running = false
    }

    func disconnect() {
        do {
            if source == .wechat {
                if FileManager.default.fileExists(atPath: enabled.path) { try FileManager.default.removeItem(at: enabled) }
                paused = true
                stopWorker()
                try vault.remove()
            }
            if FileManager.default.fileExists(atPath: token.path) { try FileManager.default.removeItem(at: token) }
        } catch {
            issue = "未能断开连接，请检查本机目录权限。"
            return
        }
        stopWorker()
        connected = false
        issue = ""
        report = Report()
        try? FileManager.default.removeItem(at: summary)
    }

    func schedule(refresh: Bool = false) {
        guard source.worker != nil else { return }
        if source == .wechat && (!connected || paused) { return }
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
                        throw LocalFailure(state.issue ?? "同步未完成，会自动重试。")
                    }
                    if source == .wechat {
                        state.port = report.port
                    }
                    let finished = Date()
                    state.lastSuccess = state.didCheck == true ? finished : report.lastSuccess
                    try JSONEncoder().encode(state).write(to: summary, options: .atomic)
                    report = state
                    issue = state.issue ?? ""
                    seconds = cadence.delay(for: source, report: state, now: finished.timeIntervalSince1970)
                    retryDelay = 30
                } catch {
                    if Task.isCancelled { return }
                    issue = (error as? LocalFailure)?.message ?? "无法运行同步组件，请检查本机安装。"
                    seconds = retryDelay
                    retryDelay = min(cadence.interval(source), retryDelay * 2)
                }
                manual = refreshRequested
                refreshRequested = false
                if connected && manual { continue }
                running = false
                guard connected else { return }
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
        }
    }

    func checkWeFlow(port: Int) async -> Report {
        guard source == .wechat, !connected, !running else { return Report() }
        guard WeChatSettings.ports.contains(port) else { return Report(issue: "请输入 1024 到 65535 之间的端口。") }
        do {
            return try await invoke("probe", input: JSONEncoder().encode(["port": port]))
        } catch {
            return Report(issue: (error as? LocalFailure)?.message ?? "检测失败，请重试。")
        }
    }

    func linkWeChat(_ config: WeChatSettings) async {
        guard source == .wechat, !running, !connected else { return }
        running = true
        issue = ""
        defer { running = false }
        do {
            let data = try JSONEncoder().encode(config)
            guard config.validCredential else { throw LocalFailure("请在 WeFlow 点「复制凭据」，粘贴完整的应用凭据。") }
            var state = try await invoke("identify", input: data)
            try Task.checkCancellation()
            guard let pin = state.pin, pin.count == 64, pin.allSatisfy(\.isHexDigit) else {
                throw LocalFailure(state.issue ?? "未能读取会话目录。")
            }
            state.port = config.port
            if FileManager.default.fileExists(atPath: enabled.path) { try FileManager.default.removeItem(at: enabled) }
            try JSONEncoder().encode(state).write(to: summary, options: .atomic)
            try vault.replace(data)
            do { try Data(pin.utf8).write(to: token, options: .atomic) }
            catch { try vault.remove(); throw error }
            report = state
            paused = true
            connected = true
        } catch { issue = (error as? LocalFailure)?.message ?? "连接失败，请检查本机服务和钥匙串权限。" }
    }

    func pauseWeChat(_ pause: Bool) {
        guard source == .wechat, connected else { return }
        do {
            if pause {
                if FileManager.default.fileExists(atPath: enabled.path) { try FileManager.default.removeItem(at: enabled) }
                stopWorker()
            } else {
                let pin = try SourceDirectory(source: source).account()
                try Data(pin.utf8).write(to: enabled, options: .atomic)
            }
            issue = ""
            paused = pause
            if !pause { schedule(refresh: true) }
        } catch { issue = "无法更改同步状态，请检查本机目录权限。" }
    }

    func refreshDirectory() {
        guard source == .wechat, paused else { schedule(refresh: true); return }
        guard connected && !running else { return }
        running = true
        task = Task {
            defer { if !Task.isCancelled { running = false } }
            do {
                let state = try await invoke("directory")
                guard !Task.isCancelled else { return }
                issue = state.issue ?? ""
                if let updated = state.updated {
                    report.updated = updated
                    report.chats = state.chats
                }
            } catch { if !Task.isCancelled { issue = "会话目录刷新失败。" } }
        }
    }

    private func connect() async throws {
        issue = ""
        let identity = try await invoke("identify")
        try Task.checkCancellation()
        guard let pin = identity.pin, pin.count == 64, pin.allSatisfy(\.isHexDigit) else {
            throw LocalFailure(identity.issue ?? "请先登录本机 Hi CLI。")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(pin.utf8).write(to: token, options: .atomic)
        connected = true
    }

    func findPeople(_ query: String, pin: String) async throws -> Report {
        guard source == .redoc, connected, query.count <= 128 else { throw LocalFailure("请输入姓名、昵称或邮箱。") }
        let result = try await invoke("people", input: Data(query.utf8))
        guard connected, result.pin == pin, result.people != nil else {
            throw LocalFailure(result.issue ?? "账号已切换，请重新打开。")
        }
        return result
    }

    func lookupSpace(_ link: String) async throws -> SourceDirectory.Entry {
        guard source == .redoc, connected, !link.isEmpty, link.utf8.count <= 4096 else {
            throw LocalFailure("请粘贴 REDoc 空间链接。")
        }
        let result = try await invoke("lookup", input: Data(link.utf8))
        guard let pin = result.pin, let space = result.spaces?.first else {
            throw LocalFailure(result.issue ?? "未找到这个空间。")
        }
        return SourceDirectory.Entry(id: space.id, title: space.title, kind: "team", subtitle: "",
                                     listed: true, mode: .excluded, account: pin)
    }

    private func invoke(_ action: String, input: Data? = nil) async throws -> Report {
        guard let script = source.worker else {
            throw LocalFailure("未找到同步组件，请重新安装 PersonOS。")
        }
        var payload = input
        let p = Process(), output = Pipe()
        p.executableURL = WorkerRuntime.python(for: script)
        if source == .wechat {
            if payload == nil { payload = try vault.read() }
            guard payload != nil else { throw LocalFailure("应用凭据不可用，请断开后重新连接。") }
            p.arguments = ["-IB", script.path, root.path, action]
        } else {
            guard let cli = Self.executable() else { throw LocalFailure("未找到本机 Hi CLI，请先安装并登录。") }
            p.arguments = ["-IB", script.path, root.path, cli, Library.agentHome.path, action]
        }
        p.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        p.currentDirectoryURL = script.deletingLastPathComponent()
        let pipe = payload == nil ? nil : Pipe()
        p.standardInput = pipe?.fileHandleForReading ?? FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardOutput = output
        try p.run()
        if let pipe, let input = payload {
            try pipe.fileHandleForWriting.write(contentsOf: input)
            try pipe.fileHandleForWriting.close()
        }
        if action != "probe" && (input == nil || source == .wechat) { process = p }
        defer { if process === p { process = nil } }
        return try await Task.detached(priority: .utility) {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw LocalFailure("同步中断，会自动重试。") }
            return try JSONDecoder().decode(Report.self, from: data)
        }.value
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

struct HiConnectionDetail: View {
    @ObservedObject var hi: HiConnector
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var managing = false
    @State private var choosingPeople = false

    var body: some View {
        POSFormGroup {
            let available = hi.source.worker != nil
            let title = available ? (hi.connected ? "已连接" : "使用本机 Hi 账号") : "未安装组件 · 同步已暂停"
            POSFormRow(title: title, icon: "link") {
                if hi.connected {
                    Button("断开连接") { confirm = true }.buttonStyle(POSChoice())
                        .alert("断开 \(hi.source.rawValue) 连接？", isPresented: $confirm) {
                            Button("取消", role: .cancel) {}
                            Button("断开连接", role: .destructive) {
                                hi.disconnect()
                                if !available && !hi.connected { dismiss() }
                            }
                        } message: { Text("本机资料、同步进度和偏好会保留。") }
                } else if available {
                    Button(hi.running ? "连接中" : "连接并同步") { hi.schedule() }
                        .buttonStyle(POSChoice(primary: true)).disabled(hi.running)
                }
            }
            if available && hi.connected {
                ConnectorSyncRows(frequency: SyncCadence.standard.label(hi.source),
                                  lastSuccess: hi.report.lastSuccess, running: hi.running,
                                  queued: hi.refreshRequested, disabled: hi.manual) {
                    hi.schedule(refresh: true)
                }
                if hi.source == .redoc {
                    POSNavigationRow(title: hi.source.manager, icon: "slider.horizontal.3") { managing = true }
                    POSNavigationRow(title: "关注的人", icon: "person.2") { choosingPeople = true }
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
        if hi.source == .hi && hi.connected && hi.source.worker != nil {
            HiScopeControls(connector: hi, managing: $managing)
        }
        if !hi.issue.isEmpty {
            Text(hi.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
        }
    }
}

struct HiScopeControls: View {
    @ObservedObject var connector: HiConnector
    @Binding var managing: Bool
    @State private var settings: SourceDirectory.ScopeSettings?
    @State private var issue = ""
    @State private var saving = false

    var body: some View {
        POSFormGroup {
            ForEach(HiScope.allCases, id: \.rawValue) { scope in
                let label = connector.source == .wechat && scope == .service ? "公众号与系统" : scope.label
                POSFormRow(title: label, icon: scope.icon) {
                    Toggle(label, isOn: Binding(
                        get: { settings?.enabled.contains(scope) ?? (scope != .service) },
                        set: { change(scope, enabled: $0) }
                    )).toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(saving || settings == nil)
                }
            }
            POSNavigationRow(title: "会话管理", icon: "slider.horizontal.3") { managing = true }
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
            } catch { issue = "无法读取同步范围，请重新打开连接器。" }
        }
        if !issue.isEmpty {
            Text(issue).font(.posControl).foregroundStyle(POS.posTextWarning)
        }
    }

    private func change(_ scope: HiScope, enabled: Bool) {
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
                issue = (error as? LocalFailure)?.message ?? "未能保存同步范围，请重试。"
            }
        }
    }
}
