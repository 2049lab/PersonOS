import Foundation

/// Discovery inspects metadata only. AgentSync owns permission changes, plugin
/// installation and the single checkpointed importer for history and new turns.
@MainActor final class WelcomeAgents {
    private static let sources: [LocalAgent] = [.codex, .claude, .dsh, .hermes, .openclaw]
    private let separate = Library.separateInstall || ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil
    private weak var model: PersonModel?
    private var saving = false
    private var pluginRequests = Set<LocalAgent>()
    private let discovery = WelcomeProbe<[LocalAgent: Discovery]?>()

    init(model: PersonModel) { self.model = model }

    func prewarm() {
        guard !saving, model?.canPresent == true, model?.setupStage == .welcome else { return }
        discovery.start(probe(speculative: true))
    }

    func stop() {
        discovery.invalidate()
        model = nil
    }

    func handle(_ payload: [String: Any]) async throws -> [String: Any] {
        let model = try workspace()
        guard let act = payload["act"] as? String, act == "status" || act == "save" else {
            throw LocalFailure("无法识别会话来源操作。")
        }
        var requested = Set<LocalAgent>()
        if act == "save" {
            guard !saving, let ids = payload["ids"] as? [String], ids.count <= Self.sources.count,
                  Set(ids).count == ids.count, ids.allSatisfy({ id in Self.sources.contains { $0.id == id } })
            else { throw LocalFailure("请重新选择会话来源。") }
            requested = Set(ids.compactMap(LocalAgent.init(rawValue:)))
            saving = true
            discovery.invalidate()
        } else if saving {
            throw CancellationError()
        }
        defer {
            if act == "save" {
                saving = false
                discovery.invalidate()
            }
        }

        let revision = discovery.revision
        let sync = model.agents
        var (connected, allowed) = try await settings(model)
        _ = try workspace()
        guard revision == discovery.revision else { throw CancellationError() }
        let found: [LocalAgent: Discovery]
        if allowed {
            // A preflight can decline a speculative read. Only a fresh
            // affirmative policy check above permits the foreground retry.
            if let ready = try await discovery.value(probe(speculative: false)) {
                found = ready
            } else {
                _ = try workspace()
                found = try await discovery.value(probe(speculative: false)) ?? [:]
            }
        } else {
            discovery.invalidate()
            found = [:]
        }
        _ = try workspace()
        let additions = requested.subtracting(connected)
        guard allowed || additions.isEmpty else { throw LocalFailure("会话同步已暂停，请先在设置中恢复。") }
        let candidates = Self.sources.filter { agent in
            additions.contains(agent) && found[agent]?.available == true &&
                !sync.configuring.contains(agent) && !remote(agent, model)
        }
        if !candidates.isEmpty {
            try await connect(candidates, model)
            _ = try workspace()
            (connected, allowed) = try await settings(model)
        }
        _ = try workspace()
        let paused = !allowed
        let saved = additions.intersection(connected).intersection(sync.connected)
        // Status polling follows this setup's own installation attempts only.
        // A pre-existing directory-only connection is not a failed install.
        let plugins = pluginRequests.intersection(connected)
        let pending = plugins.intersection(sync.configuring)
        let failed = plugins.subtracting(pending).filter {
            (act == "status" || requested.contains($0)) && sync.plugins[$0] != .current
        }
        func ids(_ agents: Set<LocalAgent>) -> [String] { Self.sources.filter(agents.contains).map(\.id) }

        let rows = Self.sources.map { agent -> [String: Any] in
            let info = paused ? Discovery() : found[agent] ?? Discovery()
            let linked = connected.contains(agent)
            let plugin = agent.hasPlugin && !separate
            let routed = remote(agent, model)
            return [
                "id": agent.id, "name": agent.name, "present": info.present, "files": info.files,
                "available": info.available, "connected": linked,
                "selectable": info.available && !linked && !routed && !sync.configuring.contains(agent),
                "plugin": plugin, "pluginState": plugin ? sync.plugins[agent]?.rawValue ?? "unknown" : "unsupported",
                "detail": info.detail(agent, paused: paused, linked: linked, routed: routed, progress: sync.progress[agent])
            ]
        }
        return ["agents": rows, "ids": ids(connected), "paused": paused, "separate": separate,
                "saved": ids(saved), "failed": ids(additions.subtracting(saved)),
                "pluginPending": ids(pending), "pluginFailed": ids(failed)]
    }

    private func connect(_ candidates: [LocalAgent], _ model: PersonModel) async throws {
        let sync = model.agents
        // The main window may still be hidden on first launch. Its usual
        // .task has not necessarily attached AgentSync to the model yet.
        sync.start(model)
        for _ in 0..<40 {
            if !sync.paused { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !sync.paused else { throw LocalFailure("同步尚未就绪，请稍后重试。") }
        for agent in candidates {
            _ = try workspace()
            guard !sync.paused, !sync.connected.contains(agent),
                  !sync.configuring.contains(agent), !remote(agent, model) else { continue }
            let install = agent.hasPlugin && !separate
            await sync.connect([agent], installPlugins: install)
            if install, sync.connected.contains(agent) { pluginRequests.insert(agent) }
        }
        // Installation runs independently of import. Never block onboarding
        // indefinitely or call a pending job a successful installation.
        for _ in 0..<20 {
            if sync.configuring.isDisjoint(with: candidates) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func workspace() throws -> PersonModel {
        try Task.checkCancellation()
        guard let model, model.canPresent, model.setupStage == .welcome else { throw CancellationError() }
        try Library.requireWelcomeLibrary()
        return model
    }

    private func settings(_ model: PersonModel) async throws -> (Set<LocalAgent>, Bool) {
        // The first discovery must not create the archive. AgentSync rechecks
        // the durable policy before accepting any new connection.
        guard FileManager.default.fileExists(atPath: Library.database.path) else { return ([], true) }
        do { return try await SQL.retryRead { try await model.local.agentSyncSettings() } }
        catch { throw LocalFailure("暂时无法确认同步设置，请稍后重试。") }
    }

    private func remote(_ agent: LocalAgent, _ model: PersonModel) -> Bool {
        model.localAccess.studio.config.upstream?.sources.contains(agent) == true
    }

    private func probe(speculative: Bool) -> WelcomeProbe<[LocalAgent: Discovery]?>.Read {
        { [weak model, sources = Self.sources] in
            guard model?.canPresent == true, model?.setupStage == .welcome else { throw CancellationError() }
            let task = Task.detached(priority: speculative ? .utility : .userInitiated) { () throws -> [LocalAgent: Discovery]? in
                try Task.checkCancellation()
                try Library.requireWelcomeLibrary()
                guard !speculative || Self.canDiscover() else { return nil }
                var result = [LocalAgent: Discovery]()
                for agent in sources {
                    try Task.checkCancellation()
                    let info = agent.discover(home: Library.agentHome)
                    result[agent] = Discovery(present: info.present, unreadable: info.unreadable, files: info.files.count)
                }
                try Task.checkCancellation()
                // A source can appear between unlocking and reaching this page.
                // Recheck an empty preflight before deciding to skip the page.
                if speculative && !result.values.contains(where: { $0.present }) { return nil }
                return result
            }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
    }

    // Opening LocalStore.policyDB can initialize the archive. A speculative
    // read must not initialize it or create missing SQLite WAL sidecars.
    nonisolated private static func canDiscover() -> Bool {
        let file = Library.database
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return true }
        let wal = fm.fileExists(atPath: file.path + "-wal")
        guard wal == fm.fileExists(atPath: file.path + "-shm"),
              !fm.fileExists(atPath: file.path + "-journal"),
              let rows = try? SQL(file, readOnly: true, immutable: !wal)
                .run("SELECT value FROM policy WHERE key='agents'") else { return false }
        return rows.first?["value"] != "off"
    }

    private struct Discovery: Sendable {
        var present = false
        var unreadable = false
        var files = 0
        var available: Bool { present && !unreadable }

        func detail(_ agent: LocalAgent, paused: Bool, linked: Bool, routed: Bool, progress: AgentProgress?) -> String {
            if paused { return "会话同步已暂停" }
            if routed { return "此来源由其他设备接收，请在设置中管理" }
            if unreadable { return "无法读取，请检查权限" }
            if !present { return "未找到本机目录" }
            if linked {
                guard let progress else { return "等待同步" }
                if progress.failed > 0 { return "\(progress.failed) 份记录未导入" }
                if !progress.issue.isEmpty { return "同步遇到问题，请在设置中检查" }
                if progress.scanning { return "正在检查历史记录" }
                if progress.pending > 0 { return "正在导入，剩余 \(progress.pending) 份" }
                return "已开启自动同步"
            }
            if files == 0 { return "暂无会话文件，可同步后续记录" }
            return agent == .hermes ? "已找到会话数据库" : "已找到 \(files) 份会话文件"
        }
    }
}
