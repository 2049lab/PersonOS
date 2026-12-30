import Foundation

extension HubSnapshot {
    /// Installing a package never changes another app. Only explicit hook grants run this helper.
    func changeHook(_ item: HubEntry, install: Bool) async throws {
        guard options["managedHook"] == "yes" else { return }
        let invalid = LocalFailure(String(localized: "无法更新会话记录配置。请检查应用的 hooks.json 和目录权限后重试。"))
        let slug = item.package.id
        guard ["cursor", "trae"].contains(slug), SnapshotScope(files) == .directory,
              files["shared/agenthooks/setup_hook.py"] != nil,
              let folder = options["input"], digest == item.installedDigest else { throw invalid }
        var fields = options
        if install { try HubDirectory.verify(&fields) }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AgentSetup-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        _ = try stage(item, in: root)
        let process = Process()
        process.executableURL = WorkerRuntime.python(for: HubStore.script)
        process.arguments = ["-ISB", root.appendingPathComponent("setup_hook.py").path,
                             install ? "install" : "uninstall", slug, folder]
        process.environment = ["HOME": fm.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = root
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while process.isRunning {
            guard ContinuousClock.now < deadline else { throw invalid }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard process.terminationStatus == 0 else { throw invalid }
    }

    /// Paid API calls must remain bounded across quit and relaunch, including failed responses.
    func nextCheck(_ item: HubEntry, now: Date = Date()) throws -> Int {
        guard item.package.id == "zhihu" else { return 0 }
        let url = HubStore.root.appendingPathComponent("grants/zhihu.last-attempt")
        if FileManager.default.fileExists(atPath: url.path) {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard let start = TimeInterval(text), start.isFinite else {
                throw LocalFailure(String(localized: "无法确认上次知乎请求时间，已暂停请求。"))
            }
            let remaining = start + Double(item.checkInterval) - now.timeIntervalSince1970
            if remaining > 0 { return Int(min(remaining.rounded(.up), Double(item.checkInterval))) }
        }
        try String(now.timeIntervalSince1970).write(to: url, atomically: true, encoding: .utf8)
        return 0
    }
}
