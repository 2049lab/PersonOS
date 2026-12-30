import Foundation

/// Optional second half of SessionLiveTrial. Only run on its unopened, one-item output.
@main @MainActor enum SessionLiveContinuation {
    static let first = "sample-coast-01", next = "sample-harbor-02"

    static func main() async {
        do { try await verify() }
        catch {
            print("Trial stopped", type(of: error))
            exit(1)
        }
    }

    static func verify() async throws {
        let root = Library.support.deletingLastPathComponent()
        guard CommandLine.arguments.dropFirst() == ["--next-trial"],
              root.lastPathComponent.hasPrefix("Session."), root.deletingLastPathComponent().lastPathComponent == "PersonOS Trials",
              Library.support.lastPathComponent == "library", root.path == ProcessInfo.processInfo.environment["HOME"],
              root.resolvingSymlinksInPath().path == root.path,
              Library.kristal.path == Library.support.appendingPathComponent(".kristal").path,
              (try String(contentsOf: root.appendingPathComponent(".trial"), encoding: .utf8)) == "Session trial v1\n"
        else { throw LocalFailure("Missing trial") }
        let local = LocalStore.shared
        let archive = try SQL(Library.kristal.appendingPathComponent("kristal.db"), readOnly: true)
        let originals = try archive.run("SELECT version FROM kristal_items")
        let before = await SessionReadings.load(canPresent: { true })
        let grant = try await local.sessionPolicy()
        guard originals.count == 1, originals[0]["version"] == "1",
              before.sessions.map(\.originalID) == [first], before.sessions[0].summary.contains("灯塔"),
              grant.paused && grant.l3 && !grant.history && !grant.legacy,
              let line = readLine(), let model = try PAModel.catalog(Data(line.utf8)).first,
              model.provider == "trial", model.id == grant.modelID, model.sessionRoute == grant.route
        else { throw LocalFailure("Unexpected trial state") }
        let db = try SQL(Library.database)
        func attempts(_ id: String, _ stage: String = "") throws -> Int {
            try db.run("SELECT rowid FROM audit WHERE item=? AND action LIKE ?", [id, "AI 会话 L" + stage + "%"]).count
        }
        let prior = try attempts(first)
        guard prior > 0, try attempts(next) == 0 else { throw LocalFailure("Unexpected prior attempts") }
        let now = Date().timeIntervalSince1970
        let texts = [
            "我负责的「蓝港」项目是改造公共图书馆的借还书服务。我的目标是三个月内把排队时间缩短到两分钟以内。",
            "这周我已经完成了蓝港项目第一阶段的读者访谈，整理出十二份记录和一张动线图。",
            "蓝港项目原计划采购自助设备。因为采购预算减半，我今天决定取消采购，改为先调整还书流程。",
            "我做现场研究时，先观察三组读者，再逐分钟记录拥堵位置，最后复核高峰时段的平均排队时间。",
            "我下周要在蓝港项目的西门服务台试行新流程，周五检查是否达到两分钟的目标。"
        ]
        let turns = texts.enumerated().map { i, text in SessionTurn(role: "user", text: text, at: now + Double(i) * 0.01) }
        try Archive().save(Capture(id: next, kind: "conversation", url: "", title: "试用 · 蓝港图书馆",
                                   text: texts.map { "我\n" + $0 }.joined(separator: "\n\n"), source: "Codex",
                                   created: now, updated: now + 0.04, occurred: now, turns: turns), channel: "agents")
        let idle = try await SessionWorker.run(.init(policy: grant, selected: model))
        print("Paused before start", idle.state, try attempts(next))
        guard try attempts(next) == 0, try attempts(first) == prior else { throw LocalFailure("Unexpected request") }
        defer { _ = try? db.run("INSERT OR REPLACE INTO policy VALUES('session_memory_paused','on')") }
        let clock = ContinuousClock.now
        let active = try await local.setSessionPaused(false)
        guard active.generation == grant.generation else { throw LocalFailure("Grant changed") }
        var pause: Task<SessionPolicy, Error>?
        var last = ""
        let monitor: SessionWorker.Monitor = { snapshot in
            let status = "\(snapshot.state) \(snapshot.stage) \(snapshot.completed)/\(snapshot.total) in flight \(snapshot.inFlight)"
            if last != status {
                print(clock.duration(to: .now), status)
                fflush(stdout)
                last = status
            }
            if pause == nil, snapshot.stage == "l2", snapshot.inFlight > 0 {
                pause = Task { try await local.setSessionPaused(true) }
            }
        }
        let held = try await SessionWorker.run(.init(policy: active, selected: model), progress: monitor)
        let sealed = try await pause?.value
        let middle = await SessionReadings.load(canPresent: { true })
        print("Pause checkpoint", held.state, held.paused == true, "summaries", middle.sessions.count,
              "new attempts", try attempts(next), "old attempts", try attempts(first))
        guard sealed?.paused == true, held.paused == true, try attempts(next) == 1, try attempts(first) == prior
        else { throw LocalFailure("Unexpected pause state") }
        let resume = try await local.setSessionPaused(false)
        guard resume.generation == grant.generation else { throw LocalFailure("Grant changed") }
        let completed = try await SessionWorker.run(.init(policy: resume, selected: model), progress: monitor)
        let result = await SessionReadings.load(canPresent: { true })
        let candidates = try await local.agentReadings(scope: .matter, topic: "蓝港", limit: 5) { true }
        print("Resumed", completed.state, completed.issue ?? "-", clock.duration(to: .now), "summaries", result.sessions.count,
              "changes", result.changes.count, "project and goal steps", result.perspectives.count,
              "methods", result.methods.count, "approvable project steps", candidates.items.count)
        let n = try attempts(next)
        guard completed.state == "current", Set(result.sessions.map(\.originalID)) == [first,next],
              result.sessions.allSatisfy({ !$0.refs.isEmpty }), try attempts(next, "2") == 1, try attempts(first) == prior
        else { throw LocalFailure("Missing citations or extra calls") }
        let check = try await SessionWorker.run(.init(policy: resume, selected: model))
        let stopped = try await local.setSessionPaused(true)
        guard check.state == "current", stopped.paused, try attempts(next) == n, try attempts(first) == prior
        else { throw LocalFailure("Unexpected reprocessing") }
        print("PASS  in-flight pause, resume, restart", "new", n, "old", prior, "repeat requests", 0)
    }
}
