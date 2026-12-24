import Darwin
import SwiftUI

enum AgentSetupStage {
  static let preference = "personos.agentSetup.completed"
  case welcome, select, result
}

enum AgentPlugin {
  static let id = "personos-sync@personos-local"
  static let wake = "com.personos.local.agent-turn"
  static func cached(_ agent: LocalAgent, home: URL) -> Bool {
    let hooks = home.appendingPathComponent(
      ".\(agent.id)/plugins/cache/personos-local/personos-sync/1.0.0/hooks/hooks.json")
    guard let root = Bundle.main.resourceURL, let file = try? Data(contentsOf: hooks) else {
      return false
    }
    return file
      == (try? Data(
        contentsOf: root.appendingPathComponent(
          "AgentPlugins/plugins/personos-sync/hooks/hooks.json")))
  }

  // The host owns its plugin registry and trust prompts. Never edit the host's configuration.
  static func change(_ agent: LocalAgent, install: Bool, home: URL) -> Bool {
    guard agent.hasPlugin, ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil,
      let root = Bundle.main.resourceURL?.appendingPathComponent("AgentPlugins"),
      let cli = [home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        .map({ $0 + "/" + agent.id }).first(where: FileManager.default.isExecutableFile(atPath:))
    else { return false }
    func run(_ args: [String]) -> Data? {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: cli)
      process.arguments = ["plugin"] + args
      process.currentDirectoryURL = Library.support
      var env = ProcessInfo.processInfo.environment
      env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + home.path + "/.local/bin"
      env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
      env["DISABLE_TELEMETRY"] = "1"
      process.environment = env
      let out = Pipe()
      process.standardOutput = out
      process.standardInput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      do { try process.run() } catch { return nil }
      let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
      DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
      defer { timeout.cancel() }
      let data = out.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return process.terminationStatus == 0 ? data : nil
    }
    if !install {
      guard run([agent == .codex ? "remove" : "uninstall", id]) != nil else { return false }
      return run(["marketplace", "remove", "personos-local"]) != nil
    }
    guard run(["marketplace", "add", root.path]) != nil,
      let data = run(["marketplace", "list", "--json"]),
      let parsed = try? JSONSerialization.jsonObject(with: data)
    else { return false }
    typealias Record = [String: Any]
    let list = (parsed as? Record)?["marketplaces"] as? [Record] ?? parsed as? [Record] ?? []
    guard let market = list.first(where: { $0["name"] as? String == "personos-local" }),
      let path = market[agent == .codex ? "root" : "path"] as? String,
      URL(fileURLWithPath: path).standardizedFileURL.path == root.standardizedFileURL.path
    else { return false }
    return run([agent == .codex ? "add" : "install", id]) != nil && cached(agent, home: home)
  }
}

struct AgentProgress {
  var pending = 0
  var failed = 0
  var saved = 0
  var scanning = false
  var issue = ""
}

@MainActor
final class AgentSync: ObservableObject {
  @Published var discoveries = [LocalAgent: LocalAgent.Discovery]()
  @Published var connected = Set<LocalAgent>()
  @Published var progress = [LocalAgent: AgentProgress]()
  @Published var plugins = [LocalAgent: String]()
  @Published var paused = false
  @Published var issue = ""
  @Published var scanning = false
  @Published var configuring = Set<LocalAgent>()
  private weak var model: PersonModel?
  private let home: URL
  private var timer: Task<Void, Never>?
  private var work = [LocalAgent: Task<Void, Never>]()
  @Published private(set) var again = Set<LocalAgent>()
  private var lastRefresh = Date.distantPast

  init() {
    home = Library.agentHome
  }
  deinit {
    timer?.cancel()
    CFNotificationCenterRemoveEveryObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
    for job in work.values { job.cancel() }
  }

  func start(_ m: PersonModel) {
    guard model == nil else { return }
    model = m
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(),
      Unmanaged.passUnretained(self).toOpaque(),
      { _, observer, _, _, _ in
        guard let observer else { return }
        let sync = Unmanaged<AgentSync>.fromOpaque(observer).takeUnretainedValue()
        Task { @MainActor in sync.refresh(pluginsOnly: true) }
      }, AgentPlugin.wake as CFString, nil, .deliverImmediately)
    timer = Task { [weak self] in
      await self?.resume()
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(SyncCadence.standard.agent))
        if !Task.isCancelled { self?.refresh() }
      }
    }
  }
  func resume() async {
    guard let store = model?.local else { return }
    do {
      connected = try await store.activeAgents()
      paused = try await !store.agentsAllowed()
      if paused {
        for job in work.values { job.cancel() }
        return
      }
      for agent in connected where agent.hasPlugin && !configuring.contains(agent) {
        plugins[agent] = AgentPlugin.cached(agent, home: home) ? "插件已安装" : "仅目录同步"
      }
      refresh()
    } catch { issue = error.localizedDescription }
  }
  func available(_ agent: LocalAgent) -> Bool {
    discoveries[agent].map { $0.present && !$0.unreadable } ?? false
  }

  func lastSuccess(_ agent: LocalAgent) -> Date? {
    UserDefaults.standard.object(forKey: agent.key + ".lastSuccess") as? Date
  }

  func detail(_ agent: LocalAgent) -> String {
    let info = discoveries[agent]
    if connected.contains(agent) {
      if paused { return "同步已暂停" }
      let state = progress[agent] ?? AgentProgress()
      if !state.issue.isEmpty {
        return (state.failed > 0 ? "\(state.failed) 份未导入 · " : "") + state.issue
      }
      if state.scanning { return "正在检查历史记录" }
      if state.pending > 0 { return "正在导入 · 剩余 \(state.pending.formatted()) 份" }
      if state.saved > 0 { return "同步完成 · 自动同步" }
      return "已检查更新 · 自动同步"
    }
    guard let info else { return "正在查找" }
    if info.unreadable { return "无法读取，请检查权限" }
    if !info.present { return "未发现" }
    if info.files.isEmpty { return "暂无本机会话" }
    if agent == .hermes { return "已找到本机数据库" }
    return "已找到本机会话"
  }

  func discover() async {
    guard !scanning else { return }
    scanning = true
    defer { scanning = false }
    discoveries = [:]
    issue = ""
    for agent in LocalAgent.allCases {
      if Task.isCancelled { return }
      let result = await Task.detached(priority: .userInitiated) { [home] in
        agent.discover(home: home)
      }.value
      discoveries[agent] = result
    }
  }
  func connect(_ agents: Set<LocalAgent>) async {
    guard let store = model?.local, !paused else { return }
    issue = ""
    for agent in agents where !connected.contains(agent) {
      do {
        try await store.checkImport("agents")
        try await store.access(agent.key, enable: true)
        connected.insert(agent)
        if agent.hasPlugin { configure(agent, install: true) }
        enqueue(agent)
      } catch { issue = error.localizedDescription }
    }
  }
  func disconnect(_ agent: LocalAgent) async {
    guard let store = model?.local, !configuring.contains(agent) else { return }
    issue = ""
    do {
      try await store.access(agent.key, enable: false)
      connected.remove(agent)
      UserDefaults.standard.removeObject(forKey: agent.key + ".lastSuccess")
      again.remove(agent)
      work[agent]?.cancel()
      progress[agent] = nil
      if agent.hasPlugin && AgentPlugin.cached(agent, home: home) {
        configure(agent, install: false)
      } else {
        plugins[agent] = nil
      }
      model?.reload()
    } catch { issue = error.localizedDescription }
  }
  func configure(_ agent: LocalAgent, install: Bool) {
    guard configuring.insert(agent).inserted else { return }
    plugins[agent] = install ? "正在安装插件" : "正在卸载插件"
    Task {
      let ok = await Task.detached(priority: .utility) { [home] in
        AgentPlugin.change(agent, install: install, home: home)
      }.value
      configuring.remove(agent)
      if install {
        plugins[agent] = ok ? "插件已安装" : "仅目录同步"
      } else {
        plugins[agent] = ok ? nil : "插件未卸载"
      }
    }
  }

  func refresh(pluginsOnly: Bool = false) {
    if !pluginsOnly, model?.showsSessions == true, model?.checkingSessions == false { model?.refreshSessions() }
    for agent in connected where !pluginsOnly || agent.hasPlugin { enqueue(agent) }
  }
  func enqueue(_ agent: LocalAgent) {
    guard !paused, connected.contains(agent), let store = model?.local else { return }
    guard work[agent] == nil else {
      again.insert(agent)
      return
    }
    progress[agent] = AgentProgress(scanning: true)
    work[agent] = Task.detached(priority: .utility) { [weak self, home] in
      let found = agent.discover(home: home)
      var state = AgentProgress()
      if found.unreadable || !found.present { state.issue = "请检查来源目录与读取权限" }
      do {
        let files = try await store.pendingFiles(found.files, for: agent)
        state.pending = files.count
        await self?.report(agent, state, done: false)
        var lastUpdate = Date()
        for file in files {
          try Task.checkCancellation()
          do {
            let captures = try file.captures(from: agent)
            try Task.checkCancellation()
            state.saved += try await store.commitAgentFile(file, captures: captures, for: agent)
          } catch is CancellationError { break } catch {
            state.failed += 1
            state.issue = (error as? LocalFailure)?.message ?? "记录暂时无法读取"
          }
          state.pending -= 1
          if Date().timeIntervalSince(lastUpdate) > 0.5 {
            await self?.report(agent, state, done: false)
            // Check for recently appended conversations before continuing a large backfill.
            if await self?.again.contains(agent) == true { break }
            lastUpdate = Date()
          }
        }
      } catch is CancellationError {} catch { state.issue = error.localizedDescription }
      await self?.report(agent, state, done: true)
    }
  }
  private func report(_ agent: LocalAgent, _ state: AgentProgress, done: Bool) {
    if connected.contains(agent) && !paused && !Task.isCancelled {
      if done && state.pending == 0 && state.failed == 0 && state.issue.isEmpty {
        UserDefaults.standard.set(Date(), forKey: agent.key + ".lastSuccess")
      }
      progress[agent] = state
      if state.saved > 0 && (done || Date().timeIntervalSince(lastRefresh) > 4) {
        model?.reload()
        lastRefresh = Date()
      }
    }
    if done {
      work[agent] = nil
      if again.remove(agent) != nil { enqueue(agent) }
    }
  }
}
extension LocalStore {
  func agentsAllowed() throws -> Bool { try archive().allowed("agents") }
}
