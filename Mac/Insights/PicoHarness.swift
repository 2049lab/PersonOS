import Foundation

/// The user's own CLIs have their own accounts, session stores and policy.
struct PicoAgent: Identifiable, Sendable {
  let kind: LocalAgent
  let executable: String
  var name: String { kind.name }
  var id: String { "agent:" + kind.rawValue }
  var historyID: String { Library.hash(id + "\n" + executable) }

  static func discover(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [PicoAgent] {
    guard !Library.separateInstall else { return [] }
    let fm = FileManager.default
    let nvm = home.appendingPathComponent(".nvm/versions/node")
    let versions = (try? fm.contentsOfDirectory(atPath: nvm.path)) ?? []
    let dirs =
      [
        home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
        home.path + "/.bun/bin", home.path + "/Library/pnpm", home.path + "/.local/share/pnpm/bin",
        home.path + "/.npm-global/bin", home.path + "/.volta/bin",
      ]
      + versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
      .map { nvm.appendingPathComponent($0 + "/bin").path }
      + ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS"]
    let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
      .filter { $0.hasPrefix("/") }.map(String.init)
    let candidates = (dirs + path).map { $0 + "/" + LocalAgent.codex.id }
    guard let cli = candidates.first(where: fm.isExecutableFile(atPath:)) else { return [] }
    return [PicoAgent(kind: .codex, executable: cli)]
  }
}

enum PicoRoute: Sendable {
  case provider(PAModel)
  case agent(PicoAgent)

  var name: String {
    switch self {
    case .provider(let m): return m.name
    case .agent(let a): return a.name
    }
  }
  var id: String {
    switch self {
    case .provider(let m): return m.id
    case .agent(let a): return a.id
    }
  }
  var historyID: String {
    switch self {
    case .provider(let m): return m.historyID
    case .agent(let a): return a.historyID
    }
  }
}

enum PicoHarness {
  struct Result {
    let text: String
    let session: String
  }

  static let root = Library.support.appendingPathComponent("Pico", isDirectory: true)
  static func activity(_ model: PAModel, instructions: String, prompt: String) async throws -> String {
    let payload: [String: Any] = [
      "engine": "activity", "model": try model.openCodeModel(),
      "instructions": instructions, "prompt": prompt,
    ]
    let result = try await run(try JSONSerialization.data(withJSONObject: payload),
                               route: .provider(model), progress: { _, _ in })
    return result.text
  }

  static func insight(_ agent: PicoAgent, instructions: String, prompt: String) async throws -> String {
    guard agent.kind == .codex else { throw LocalFailure(String(localized: "请选择 Codex。")) }
    let input: [String: Any] = [
      "engine": "codex", "executable": agent.executable, "home": root.path, "temporary": true,
      "instructions": instructions, "prompt": prompt,
    ]
    let packet = try JSONSerialization.data(withJSONObject: input)
    return try await run(packet, route: .agent(agent), progress: { _, _ in }).text
  }

  private static func run(
    _ payload: Data, route: PicoRoute,
    progress: @escaping @MainActor (String, String) -> Void
  ) async throws -> Result {
    let process = Process()
    let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
    let helpers = contents.appendingPathComponent("Helpers")
    process.executableURL = helpers.appendingPathComponent("pico-node")
    process.arguments = [contents.appendingPathComponent("Resources/Pico/run.mjs").path]
    let system = ProcessInfo.processInfo.environment
    let user = Library.separateInstall ? Library.support.path : FileManager.default.homeDirectoryForCurrentUser.path
    if Library.separateInstall { process.currentDirectoryURL = Library.support }
    var environment = [
      "HOME": user, "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    if case .agent(let agent) = route {
      guard !Library.separateInstall else { throw LocalFailure(String(localized: "独立资料库不能调用本机 Codex。")) }
      let dir = URL(fileURLWithPath: agent.executable).deletingLastPathComponent().path
      environment["PATH"] = [
        dir, helpers.path, user + "/.local/bin", "/opt/homebrew/bin",
        "/usr/local/bin", "/usr/bin", "/bin",
      ].joined(separator: ":")
      for key in [
        "USER", "TMPDIR", "SSH_AUTH_SOCK", "CODEX_HOME",
      ] {
        environment[key] = system[key]
      }
    }
    process.environment = environment
    let input = Pipe()
    let output = Pipe()
    // The worker may exit before the input pipe closes.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try Task.checkCancellation()
    do { try process.run() } catch { throw LocalFailure(String(localized: "无法启动分析服务，请检查应用安装。")) }
    let failed = LocalFailure(String(localized: "\(route.name) 未能完成分析。请检查连接、登录或模型权限。"))
    return try await withTaskCancellationHandler {
      defer {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
      }
      try input.fileHandleForWriting.write(contentsOf: payload + Data([10]))
      for try await line in output.fileHandleForReading.bytes.lines {
        try Task.checkCancellation()
        guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
          let type = row["type"] as? String
        else { throw failed }
        let text = row["text"] as? String ?? ""
        switch type {
        case "progress", "delta", "step": await progress(type, text)
        case "done":
          guard let session = row["session"] as? String, !session.isEmpty else { throw failed }
          guard row["action"] == nil, !text.isEmpty else { throw failed }
          return Result(text: text, session: session)
        case "error":
          if let code = row["status"] as? Int, code > 0 {
            throw LocalFailure(String(localized: "\(route.name) 请求失败（\(String(code))），请检查模型配置和可用额度。"))
          }
          throw failed
        default: throw failed
        }
      }
      try Task.checkCancellation()
      throw failed
    } onCancel: {
      if process.isRunning { process.terminate() }
    }
  }
}

extension PicoHarness {
  static func folderAnalysis(
    _ work: FolderWork, model: PAModel,
    progress: @escaping @MainActor (String, String) -> Void
  ) async throws -> FolderReport {
    try Task.checkCancellation()
    let data = try JSONEncoder().encode(work)
    var input: [String: Any] = [
      "engine": work.replay ? "folderReplay" : "folder", "temporary": true, "home": root.path,
      "folder": try JSONSerialization.jsonObject(with: data),
    ]
    if !work.replay {
      input["model"] = try model.openCodeModel()
      try await LocalStore.shared.logFolderReview(model.id, sourceCount: work.files.count)
    }
    let packet = try JSONSerialization.data(withJSONObject: input)
    let result = try await run(packet, route: .provider(model), progress: progress)
    guard let report = try? JSONDecoder().decode(FolderReport.self, from: Data(result.text.utf8))
    else { throw LocalFailure(String(localized: "整理方案不完整，请重新分析。")) }
    return report
  }
}

extension LocalStore {
  // Keep the existing permission key so older opt-outs continue to apply.
  func allowsExternalAnalysis() -> Bool { (try? archive().allowed("chat")) == true }

  func logFolderReview(_ model: String, sourceCount: Int) throws {
    guard allowsExternalAnalysis() else { throw LocalFailure(String(localized: "外部资料分析已暂停")) }
    try archive().log("chat", "文件夹整理 · \(model) · 已选 \(sourceCount) 份资料，按需摘录", "")
  }
}
