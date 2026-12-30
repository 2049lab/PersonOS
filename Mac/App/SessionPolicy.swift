import Foundation

/// A missing grant is local-only, even on machines where both source switches
/// are on by default. Keep provider credentials out of this database.
struct SessionPolicy: Sendable {
    let generation, modelID, route: String
    let since: TimeInterval
    let l2, history, l3, legacy, agents, chat, paused: Bool

    var canSend: Bool { !paused && authorized }
    fileprivate var authorized: Bool {
        !legacy && agents && chat && l2 && UUID(uuidString: generation) != nil &&
            !route.isEmpty && !modelID.isEmpty && since.isFinite && since > 0
    }

    static var independentWorker: Bool {
        let files = FileManager.default
        let current = Library.support.appendingPathComponent("Runtime/session-memory/current")
        if files.fileExists(atPath: current.path) || (try? files.destinationOfSymbolicLink(atPath: current.path)) != nil {
            return true
        }
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil else { return false }
        return files.fileExists(atPath: files.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.personos.session-memory.plist").path)
    }

    init(_ database: SQL) throws {
        let rows = try database.run("""
            SELECT key, value FROM policy
            WHERE key IN ('agents','chat') OR key GLOB 'session_memory_*'
            """)
        let entries = Dictionary(uniqueKeysWithValues: rows.map { ($0["key"], $0["value"]) })
        generation = entries["session_memory_generation"] ?? ""
        modelID = entries["session_memory_model_id"] ?? ""
        route = entries["session_memory_route"] ?? ""
        since = Double(entries["session_memory_since"] ?? "") ?? 0
        agents = entries["agents"] != "off"
        chat = entries["chat"] != "off"
        paused = entries["session_memory_paused"] == "on"
        l2 = entries["session_memory_l2"] == "on"
        l3 = l2 && entries["session_memory_l3"] == "on"
        history = l2 && entries["session_memory_history"] == "on"
        legacy = Self.independentWorker
    }
}

extension PAModel {
    var sessionRoute: String? {
        guard let url = sessionEndpoint, sessionCompatible else { return nil }
        return model + "/" + Library.hash(url.absoluteString)
    }
}

extension LocalStore {
    func sessionPolicy() throws -> SessionPolicy { try SessionPolicy(policyDB()) }

    /// A pause is independent of the grant. Keep its original cutoff and lease
    /// generation so the worker can commit responses already in flight.
    func setSessionPaused(_ paused: Bool) throws -> SessionPolicy {
        let db = try policyDB()
        return try db.write {
            try Task.checkCancellation()
            let previous = try SessionPolicy(db)
            guard !previous.legacy else { throw LocalFailure("独立后台任务正在管理会话整理。") }
            guard paused != previous.paused else { return previous }
            try db.run("INSERT OR REPLACE INTO policy VALUES('session_memory_paused',?)", [paused ? "on" : "off"])
            try db.run("INSERT INTO audit VALUES(?, 'chat', ?, '')", [
                String(Date().timeIntervalSince1970), paused ? "会话整理 · 暂停" : "会话整理 · 继续"
            ])
            return try SessionPolicy(db)
        }
    }

    /// Commit the grant, binding, scope and audit together. A fresh generation
    /// invalidates old callbacks even if the user quickly toggles off and on.
    func saveSessionPolicy(for model: PAModel?, history: Bool, l3: Bool,
                           stopCluesOnly: Bool = false) throws -> SessionPolicy {
        let db = try policyDB()
        let updated = try db.write {
            try Task.checkCancellation()
            let previous = try SessionPolicy(db)
            guard !previous.legacy else { throw LocalFailure("独立后台任务正在管理会话整理。") }
            let enable = stopCluesOnly ? previous.l2 : model != nil
            let history = stopCluesOnly ? previous.history : history
            let l3 = stopCluesOnly ? false : l3
            let route = model?.sessionRoute
            if stopCluesOnly {
                guard model == nil else { throw LocalFailure("关闭线索时不能更换模型。") }
            } else if enable {
                guard route != nil else { throw LocalFailure("请选择兼容的分析模型。") }
                if l3 && (!previous.l2 || previous.modelID != model?.id || previous.route != route ||
                          previous.history != history) {
                    throw LocalFailure("请先单独确认摘要使用的模型与范围。")
                }
                guard previous.agents && previous.chat else {
                    throw LocalFailure("请先允许「本地 AI 会话」和「外部资料分析」。")
                }
            }
            let sameRange = previous.authorized && previous.route == route &&
                previous.modelID == model?.id && previous.history == history
            let now = Date().timeIntervalSince1970
            let fields = [
                "generation": UUID().uuidString,
                "model_id": model?.id ?? previous.modelID,
                "route": route ?? previous.route,
                "since": String(sameRange || stopCluesOnly ? previous.since : now),
                "l2": enable ? "on" : "off",
                "history": enable && history ? "on" : "off",
                "l3": enable && l3 ? "on" : "off",
            ]
            for (key, value) in fields {
                try db.run("INSERT OR REPLACE INTO policy VALUES(?,?)", ["session_memory_" + key, value])
            }
            let scope = history ? "含历史" : "仅新建"
            let stages = l3 ? "摘要和线索" : "摘要"
            let action = stopCluesOnly ? "会话整理 · 关闭线索" :
                (enable ? "会话整理 · 允许\(stages) · \(scope)" : "会话整理 · 停止外发")
            try db.run("INSERT INTO audit VALUES(?,?,?,?)", [String(now), "chat", action, model?.id ?? ""])
            return try SessionPolicy(db)
        }
        // The database policy already blocks reads. Remove the legacy display
        // marker immediately; managed cleanup retries if the file is busy.
        if !updated.l3 {
            let root = Library.support.resolvingSymlinksInPath()
            let directory = root.appendingPathComponent("TiMem/sessions")
            if directory.resolvingSymlinksInPath().path == directory.path {
                _ = unlink(directory.appendingPathComponent("l3.enabled").path)
            }
        }
        return updated
    }
}
