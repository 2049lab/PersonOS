import Darwin
import SwiftUI

enum AgentSetupStage {
  static let preference = "personos.agentSetup.completed"
  case welcome, select, result
}

enum AgentPlugin {
  static let wake = "com.personos.local.agent-turn"
  enum Action: String { case status, install, remove }
  enum State: String {
    case current, legacy, missing, disabled, conflict, foreign, failed
    case checking, installing, removing, retained, removalFailed

    var label: String {
      switch self {
      case .current: String(localized: "插件已安装")
      case .legacy: String(localized: "仅同步插件")
      case .missing: String(localized: "仅目录同步")
      case .disabled: String(localized: "插件已停用")
      case .conflict: String(localized: "已有其他入口")
      case .foreign: String(localized: "插件来源或版本不同")
      case .failed: String(localized: "未能确认插件状态")
      case .checking: String(localized: "正在检查插件")
      case .installing: String(localized: "正在安装插件")
      case .removing: String(localized: "正在卸载插件")
      case .retained: String(localized: "已保留原插件")
      case .removalFailed: String(localized: "插件未卸载")
      }
    }
    var installLabel: String? {
      switch self {
      case .legacy: String(localized: "升级插件")
      case .missing: String(localized: "安装插件")
      case .failed: String(localized: "重试安装")
      case .conflict, .foreign, .disabled: String(localized: "重新检查")
      default: nil
      }
    }
    var checkOnly: Bool { self == .conflict || self == .foreign || self == .disabled }
    var hasHook: Bool { self == .current || self == .legacy }
  }

  static func supports(_ agent: LocalAgent) -> Bool {
    !Library.separateInstall && agent.hasPlugin
  }

  // Both the settings command and one-click setup use the same host-owned registry.
  static func run(_ agent: LocalAgent, _ action: Action, home: URL) -> State {
    guard AgentPlugin.supports(agent), ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil,
          let script = Bundle.main.resourceURL?.appendingPathComponent("AgentPlugins/plugin.py")
    else { return .missing }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-IB", script.path, agent.id, action.rawValue]
    process.currentDirectoryURL = Library.support
    process.environment = [
      "HOME": home.path, "LANG": "en_US.UTF-8",
      "PATH": home.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
    ]
    let out = Pipe()
    process.standardOutput = out
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return .failed }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return State(rawValue: result) ?? .failed
  }
}

struct AgentProgress: Sendable {
  var pending = 0
  var failed = 0
  var saved = 0
  var scanning = false
  var issue = ""
}

@MainActor
final class AgentSync: ObservableObject {
  static let intervals = [5, 15, 30, 60, 120]
  @Published private(set) var minutes: Int = {
    let saved = UserDefaults.standard.integer(forKey: "agentScanMinutes")
    return AgentSync.intervals.contains(saved) ? saved : SyncCadence.standard.agent / 60
  }()

  func setInterval(_ value: Int) {
    guard Self.intervals.contains(value), value != minutes else { return }
    minutes = value
    UserDefaults.standard.set(value, forKey: "agentScanMinutes")
    if model != nil { scheduleScan() }
  }

  @Published var discoveries = [LocalAgent: LocalAgent.Discovery]()
  @Published private(set) var packageDiscoveries = Set<String>()
  @Published var connected = Set<LocalAgent>()
  @Published var progress = [LocalAgent: AgentProgress]()
  @Published var plugins = [LocalAgent: AgentPlugin.State]()
  @Published var paused = true
  @Published var issue = ""
  @Published var scanning = false
  @Published var configuring = Set<LocalAgent>()
  private weak var model: PersonModel?
  private let home: URL
  private let readSettings: @Sendable () async throws -> (Set<LocalAgent>, Bool)
  private var settingsRequest = UUID()
  private var needsSettings = false
  private var timer: Task<Void, Never>?
  private var work = [LocalAgent: Task<Void, Never>]()
  @Published private(set) var again = SyncBacklog<LocalAgent>()
  private var lastScan: ContinuousClock.Instant?
  private enum Route: Equatable { case local, waiting, personalHost(ObjectIdentifier) }
  private var routes = [LocalAgent: Route]()
  private var lastRefresh = Date.distantPast

  convenience init() {
    self.init(readSettings: { try await LocalStore.shared.agentSyncSettings() })
  }
  init(readSettings: @escaping @Sendable () async throws -> (Set<LocalAgent>, Bool)) {
    home = Library.agentHome
    self.readSettings = readSettings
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
    if !Library.separateInstall { observePluginUpdates() }
    Task { [weak self] in await self?.resume() }
    scheduleScan()
  }

  private func observePluginUpdates() {
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(),
      Unmanaged.passUnretained(self).toOpaque(),
      { _, observer, _, _, _ in
        guard let observer else { return }
        let sync = Unmanaged<AgentSync>.fromOpaque(observer).takeUnretainedValue()
        Task { @MainActor in sync.refresh(pluginsOnly: true) }
      }, AgentPlugin.wake as CFString, nil, .deliverImmediately)
  }

  private func scheduleScan() {
    timer?.cancel()
    timer = Task { [weak self, minutes] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
        self?.refreshAfterWake()
      }
    }
  }
  func resume() async {
    let id = UUID()
    settingsRequest = id
    needsSettings = false
    do {
      let (sources, allowed) = try await SQL.retryRead(readSettings)
      guard settingsRequest == id else { return }
      connected = sources
      paused = !allowed
      issue = ""
    } catch {
      guard settingsRequest == id else { return }
      needsSettings = true
      paused = true
      if !Task.isCancelled { issue = error.localizedDescription }
    }
    if paused {
      again = SyncBacklog()
      for job in work.values { job.cancel() }
      return
    }
    for agent in connected where AgentPlugin.supports(agent) && !configuring.contains(agent) {
      configure(agent, action: .status)
    }
    refresh()
  }
  func available(_ agent: LocalAgent) -> Bool {
    discoveries[agent].map { $0.present && !$0.unreadable } ?? false
  }

  func available(packageID: String) -> Bool {
    packageDiscoveries.contains(packageID)
  }

  func lastSuccess(_ agent: LocalAgent) -> Date? {
    UserDefaults.standard.object(forKey: agent.key + ".lastSuccess") as? Date
  }

  func detail(_ agent: LocalAgent) -> String {
    let info = discoveries[agent]
    if connected.contains(agent) {
      if paused { return String(localized: "同步已暂停") }
      let state = progress[agent] ?? AgentProgress()
      if agent == .opencode, state.pending > 0, routes[agent] == .local {
        let retry = state.failed > 0 ? String(localized: " · 待重试 \(state.failed.formatted())") : ""
        return String(localized: "已保存 \(state.saved.formatted()) · 待检查 \(state.pending.formatted())") + retry
      }
      if !state.issue.isEmpty {
        let issue = state.issue == "请检查来源目录与读取权限" ? String(localized: "请检查来源目录与读取权限") : ImportMessages.display(state.issue)
        return state.failed > 0 ? String(localized: "\(state.failed.formatted()) 份未导入 · \(issue)") : issue
      }
      if state.scanning { return String(localized: "正在检查历史记录") }
      if state.pending > 0 { return String(localized: "正在导入 · 剩余 \(state.pending.formatted()) 份") }
      if state.saved > 0 { return String(localized: "同步完成 · 自动同步") }
      return String(localized: "已检查更新 · 自动同步")
    }
    guard let info else { return String(localized: "正在查找") }
    if info.unreadable { return String(localized: "无法读取，请检查权限") }
    if !info.present { return String(localized: "未发现") }
    if info.files.isEmpty { return String(localized: "暂无本机会话") }
    if agent.usesDatabase { return String(localized: "已找到本机数据库") }
    return String(localized: "已找到本机会话")
  }

  func discover() async {
    guard !scanning else { return }
    scanning = true
    defer { scanning = false }
    discoveries = [:]
    packageDiscoveries = []
    issue = ""
    if !Library.separateInstall {
      let found = await Task.detached(priority: .userInitiated) { [home] in
        AgentSessionPackage.detected(home: home)
      }.value
      guard !Task.isCancelled else { return }
      packageDiscoveries = found
    }
    for agent in LocalAgent.allCases {
      if Task.isCancelled { return }
      let result = await Task.detached(priority: .userInitiated) { [home] in
        agent.discover(home: home)
      }.value
      discoveries[agent] = result
    }
  }
  func connect(_ agents: Set<LocalAgent>, installPlugins: Bool = true) async {
    guard let store = model?.local, !paused else { return }
    issue = ""
    for agent in agents where !connected.contains(agent) {
      do {
        try await store.checkImport("agents")
        try await store.access(agent.key, enable: true)
        connected.insert(agent)
        if installPlugins && AgentPlugin.supports(agent) { configure(agent, action: .install) }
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
      routes[agent] = nil
      UserDefaults.standard.removeObject(forKey: agent.key + ".lastSuccess")
      again.remove(agent)
      work[agent]?.cancel()
      progress[agent] = nil
      if AgentPlugin.supports(agent) {
        model?.localAccess.disconnect(agent)
        configure(agent, action: .remove)
      } else {
        plugins[agent] = nil
      }
      model?.reload()
    } catch { issue = error.localizedDescription }
  }
  func configure(_ agent: LocalAgent, action: AgentPlugin.Action) {
    guard AgentPlugin.supports(agent), configuring.insert(agent).inserted else { return }
    plugins[agent] = action == .status ? .checking : action == .install ? .installing : .removing
    Task {
      let state = await Task.detached(priority: .utility) { [home] in
        AgentPlugin.run(agent, action, home: home)
      }.value
      configuring.remove(agent)
      if action == .remove {
        plugins[agent] = state == .missing ? nil : state.checkOnly ? .retained : .removalFailed
      } else {
        plugins[agent] = state
      }
    }
  }

  private func destination(_ agent: LocalAgent) -> (Route, PersonalHostOutbox?) {
    guard !Library.separateInstall, let personalHost = model?.localAccess.personalHost,
          personalHost.config.upstream?.sources.contains(agent) == true
    else { return (.local, nil) }
    guard let queue = personalHost.client.box else { return (.waiting, nil) }
    return (.personalHost(ObjectIdentifier(queue)), queue)
  }

  func reroute() {
    for agent in connected where routes[agent] != destination(agent).0 {
      work[agent]?.cancel()
      enqueue(agent)
    }
  }

  // macOS wake and application unlock can be delivered in either order.
  // The first start always calls resume(), even if the view isn't attached yet.
  func refreshAfterWake(now: ContinuousClock.Instant = .now) {
    if !needsSettings, let lastScan, lastScan.duration(to: now) < .seconds(5) { return }
    refresh(now: now)
  }

  func refresh(pluginsOnly: Bool = false, now: ContinuousClock.Instant = .now) {
    // A failed startup read leaves no connected sources for the normal scan to visit.
    if needsSettings {
      needsSettings = false
      Task { [weak self] in await self?.resume() }
      return
    }
    if !pluginsOnly {
      lastScan = now
      if model?.showsSessions == true, model?.checkingSessions == false { model?.refreshSessions() }
    }
    for agent in connected where !pluginsOnly || AgentPlugin.supports(agent) { enqueue(agent) }
  }
  func enqueue(_ agent: LocalAgent) {
    guard !paused, connected.contains(agent), model != nil, !again.contains(agent) else { return }
    again.insert(agent)
    startPending()
  }
  private func startPending() {
    guard !paused, let store = model?.local else { return }
    while let agent = again.next(running: work) {
      again.remove(agent)
      guard connected.contains(agent) else { continue }
      let (route, queue) = destination(agent)
      routes[agent] = route
      guard route != .waiting else { progress[agent] = nil; continue }
      scan(agent, store: store, queue: queue)
    }
  }
  private func scan(_ agent: LocalAgent, store: LocalStore, queue: PersonalHostOutbox?) {
    progress[agent] = AgentProgress(scanning: true)
    work[agent] = Task.detached(priority: .utility) { [weak self, home] in
      let found = agent.discover(home: home)
      var state = AgentProgress()
      if found.unreadable || !found.present { state.issue = "请检查来源目录与读取权限" }
      do {
        try Task.checkCancellation()
        let candidates: [AgentFile]
        if let queue {
          candidates = try await queue.pending(found.files, agent: agent)
        } else { candidates = found.files }
        let files = try await store.pendingFiles(candidates, for: agent, remote: queue != nil)
        // The host connection keeps its own per-session outbox and atomic file receipts.
        if agent == .opencode, queue == nil, let file = files.first {
          state = try await store.syncOpenCode(file) { [weak self] partial in
            await self?.report(agent, partial, done: false)
          }
          await self?.report(agent, state, done: true)
          return
        }
        state.pending = files.count
        await self?.report(agent, state, done: false)
        var lastUpdate = Date()
        for file in files {
          try Task.checkCancellation()
          do {
            let captures = try file.captures(from: agent)
            try Task.checkCancellation()
            if let queue {
              let permitted = try await store.allowedForSync(agent, entries: captures)
              try Task.checkCancellation()
              state.saved += try await queue.stage(permitted, file: file, agent: agent)
            } else {
              state.saved += try await store.commitAgentFile(file, captures: captures, for: agent)
            }
          } catch is CancellationError { break } catch {
            state.failed += 1
            state.issue = (error as? LocalFailure)?.message ?? String(localized: "记录暂时无法读取")
          }
          state.pending -= 1
          if Date().timeIntervalSince(lastUpdate) > 0.5 {
            await self?.report(agent, state, done: false)
            // Check for recently appended conversations before continuing a large backfill.
            if await self?.again.contains(agent) == true { break }
            lastUpdate = Date()
          }
        }
      } catch is CancellationError {
        // A revoked source can reject an otherwise live task. It did not complete a sync.
        if !Task.isCancelled { state.issue = String(localized: "同步已暂停") }
      } catch { state.issue = error.localizedDescription }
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
        if !Library.separateInstall, let personalHost = model?.localAccess.personalHost,
           personalHost.config.upstream?.sources.contains(agent) == true {
          personalHost.client.flush()
        } else { model?.reload() }
        lastRefresh = Date()
      }
    }
    if done {
      work[agent] = nil
      startPending()
    }
  }
}
extension LocalStore {
  func agentSyncSettings() throws -> (Set<LocalAgent>, Bool) {
    let rows = try policyDB().run("SELECT key,value FROM policy WHERE key='agents' OR key GLOB 'sync:*'")
    let sources = rows.compactMap { row -> LocalAgent? in
      guard row["value"] == "on", row["key"].hasPrefix("sync:") else { return nil }
      return LocalAgent(rawValue: String(row["key"].dropFirst(5)))
    }
    return (Set(sources), !rows.contains { $0["key"] == "agents" && $0["value"] == "off" })
  }

  func agentsAllowed() throws -> Bool {
    try policyDB().run("SELECT value FROM policy WHERE key='agents'").first?["value"] != "off"
  }
}
