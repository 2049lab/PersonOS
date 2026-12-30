import Foundation

/// Narrow, local protocol for the desktop. No forget, profile reset or arbitrary CLI forwarding.
enum NodeManagement {
    @MainActor static func run(_ args: [String]) async throws {
        guard let build = NodeInstallation.build else { throw LinkFailure("请使用内置同步组件。") }
        if args == ["status"] {
            let state = try status(build: build)
            let data = try JSONEncoder().encode(state)
            FileHandle.standardOutput.write(data)
            return
        }
        guard !NodeLogin.isolated else { throw LinkFailure("测试资料库不能管理登录项。") }
        try FileManager.default.createDirectory(at: NodeMain.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = try NodeLogin.lock()
        defer { try? lock.close() }
        let job = try NodeLogin.job()
        if args == ["pair"] {
            try await NodeMain.withServiceLock {
                guard try status(build: build).canPair, try NodeMain.vault.read() == nil,
                      let input = try FileHandle.standardInput.read(upToCount: 4096),
                      let selection = try? JSONDecoder().decode(BundledNodePair.self, from: input),
                      !selection.sources.isEmpty else { throw LinkFailure("已存在配置或配对，请先刷新检查。") }
                let settings = NodeSettings(host: selection.host, sources: selection.sources,
                    history: Dictionary(uniqueKeysWithValues: Set(selection.sources).map { ($0, .new) }))
                try settings.validate()
                do { try await NodeMain.pair(settings, firstRun: true) }
                catch { throw LinkFailure("配对未完成。请刷新状态，确认接收端只勾选「同步 AI 会话」。") }
            }
            return
        }
        guard args.count == 2, let action = BundledNode.Action(rawValue: args[0]) else { throw LinkFailure("无效操作。") }
        let current = try job.snapshot()
        let state = try status(build: build, existing: current)
        guard state.ownership != "conflict", state.revision == args[1] else {
            throw LinkFailure("登录项或配置已更改，请刷新后重新确认。")
        }
        if action == .stop {
            guard state.ownership == "bundled" else { throw LinkFailure("只能暂停当前应用管理的登录项。") }
            try job.stop(expected: current)
            return
        }
        guard state.mode == "node" || state.mode == "inbox",
              (action == .adopt) == (state.ownership == "external") else { throw LinkFailure("请检查原有配对和登录项。") }
        try FileManager.default.createDirectory(at: NodeLogin.folder, withIntermediateDirectories: true)
        try job.start(host: state.mode == "inbox", minutes: state.intervalMinutes ?? 0,
                      adopting: action == .adopt, expected: current) {
            do {
                let config = try NodeMain.paired()
                if state.mode == "inbox" {
                    guard config.hosting, config.upstream == nil, !config.phoneAdmin,
                          config.peers.allSatisfy({ $0.rights == [.collect] }),
                          config.bindAddress.map(PersonalHostNetwork.isTailIP) == true else { throw LinkFailure() }
                } else {
                    guard let peer = config.upstream, peer.rights == [.collect], !config.hosting else { throw LinkFailure() }
                    _ = try NodeSettings.read().applying(to: peer)
                }
            } catch { throw LinkFailure("无法读取原配对或验证授权，请检查钥匙串和配置。未停止原服务。") }
            guard try status(build: build, existing: current).revision == state.revision else {
                throw LinkFailure("配对或设置已变更，请刷新后重新确认。")
            }
        }
    }

    static func status(build: String, existing: NodeLoginJob.Snapshot? = nil) throws -> BundledNodeStatus {
        let role = try NodeReport.Role.load()
        let settings = role.mode == "node" ? try? NodeSettings.read() : nil
        let snapshot: NodeLoginJob.Snapshot?
        if let existing { snapshot = existing }
        else if NodeLogin.isolated { snapshot = .init() }
        else { snapshot = try? NodeLogin.job().snapshot() }
        let ownership: String
        if let snapshot {
            if snapshot.binary == nil { ownership = "none" }
            else if (role.mode == "inbox" && snapshot.command == "serve") ||
                    (role.mode == "node" && snapshot.command == "sync") {
                ownership = snapshot.binary == NodeInstallation.executable.path ? "bundled" : "external"
            } else { ownership = "conflict" }
        } else { ownership = "conflict" }
        let report = role.mode == "node" ? NodeReport.read() : nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let identity = try? String(contentsOf: NodeMain.root.appendingPathComponent("identity"), encoding: .utf8)
        let binding = [role.mode, String(role.devices), identity ?? "", try encoder.encode(settings).base64EncodedString()]
        let revision = snapshot?.revision(mode: binding.joined(separator: "/")) ?? ""
        let entries = try? FileManager.default.contentsOfDirectory(atPath: NodeMain.root.path)
        let canPair = role.mode == "unpaired" && ownership == "none" && !NodeLogin.isolated &&
            !FileManager.default.fileExists(atPath: NodeSettings.file.path) &&
            (entries ?? []).allSatisfy { ["login.lock", "service.lock"].contains($0) }
        let reload = role.mode == "inbox" && ownership == "bundled" && snapshot?.loaded == true &&
            (Int(snapshot?.build ?? "") ?? Int.max) < (Int(build) ?? 0)
        return BundledNodeStatus(mode: role.mode, enabled: snapshot.map { $0.data != nil } ?? NodeLogin.enabled,
            loaded: snapshot?.loaded ?? false, ownership: ownership, revision: revision,
            intervalMinutes: settings?.minutes, sources: settings?.sources ?? [], canPair: canPair, needsRestart: reload,
            sync: report.flatMap { row in
                guard row.lastPass != nil else { return nil }
                return .init(pending: row.pending, delivered: row.delivered, failures: row.failures,
                             lastPass: row.lastPass, connected: row.connected)
            })
    }
}
