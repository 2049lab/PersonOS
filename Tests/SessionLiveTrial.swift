import Foundation

/// Explicit, one-library acceptance probe. Never part of the automatic test suite.
/// Only the supplied sample can enter a fresh trial; no credential is persisted.
@main @MainActor enum SessionLiveTrial {
    private static let key = "sample-coast-01"

    static func main() async {
        do { try await exercise() }
        catch {
            print("Trial stopped", type(of: error))
            exit(1)
        }
    }

    static func exercise() async throws {
        let root = Library.support.deletingLastPathComponent()
        guard CommandLine.arguments.dropFirst() == ["--new-trial"],
              root.lastPathComponent.hasPrefix("Session."), root.deletingLastPathComponent().lastPathComponent == "PersonOS Trials",
              Library.support.lastPathComponent == "library",
              Library.kristal.path == Library.support.appendingPathComponent(".kristal").path,
              FileManager.default.fileExists(atPath: root.appendingPathComponent(".trial").path),
              try FileManager.default.contentsOfDirectory(atPath: Library.support.path).isEmpty
        else { throw LocalFailure("Expected an empty, isolated trial") }
        let local = LocalStore.shared
        let policy = try await local.sessionPolicy()
        guard !policy.l2, !policy.legacy else { throw LocalFailure("New library required") }
        let zero = try await SessionWorker.run(.init(policy: policy, selected: nil))
        guard ["current", "waiting"].contains(zero.state) else { throw LocalFailure("Missing local reader") }
        print("Empty library", zero.state)
        fflush(stdout)
        guard let line = readLine(), let model = try PAModel.catalog(Data(line.utf8)).first,
              model.provider == "trial", model.sessionCompatible else { throw LocalFailure("No compatible model") }
        let grant = try await local.saveSessionPolicy(for: model, history: false, l3: false)
        let clock = ContinuousClock.now
        let texts = [
            "我决定用六周完成海岸摄影计划，目标是选出十二张照片，做一本四季灯塔图册。",
            "原来打算每周跑三个地点，现在改为只拍东岸灯塔。这样能在同一个位置对比不同潮位。",
            "我的拍摄流程是先查潮汐表，再用固定机位拍三组样片，最后核对地平线和曝光。",
            "今天已完成第一组灯塔样片。下周我会补拍低潮时的礁石，比较成片后再选封面。"
        ]
        let now = Date().timeIntervalSince1970
        let turns = texts.enumerated().map { i, text in SessionTurn(role: "user", text: text, at: now + Double(i) * 0.01) }
        let capture = Capture(id: key, kind: "conversation", url: "", title: "试用 · 海岸摄影",
                              text: texts.map { "我\n" + $0 }.joined(separator: "\n\n"), source: "Codex",
                              created: now, updated: now + 0.03, occurred: now, turns: turns)
        try Archive().save(capture, channel: "agents")
        let offline = try await SessionWorker.run(.init(policy: grant, selected: nil))
        guard offline.l1_sessions == 1, offline.l2_sessions == 0 else { throw LocalFailure("Expected local L1") }
        let db = try SQL(Library.database)
        func requests() throws -> Int {
            try db.run("SELECT rowid FROM audit WHERE action LIKE 'AI 会话 L%'").count
        }
        guard try requests() == 0 else { throw LocalFailure("Unexpected external request") }
        print("L1", clock.duration(to: .now))
        fflush(stdout)
        let report = try await SessionWorker.run(.init(policy: grant, selected: model))
        print("L2", report.state, report.issue ?? "-", clock.duration(to: .now), "attempts", try requests())
        fflush(stdout)
        let first = await SessionReadings.load(canPresent: { true })
        guard first.sessions.map(\.originalID) == [key], !first.sessions[0].refs.isEmpty else {
            throw LocalFailure("Missing cited summary")
        }
        let terms = try await local.timelineSearch("灯塔", filter: .init(category: .session), limit: 3, sessions: [])
        guard terms.contains(where: { $0.id == key }) else { throw LocalFailure("No source in search") }
        let deeper = try await local.saveSessionPolicy(for: model, history: false, l3: true)
        let more = try await SessionWorker.run(.init(policy: deeper, selected: model))
        let result = await SessionReadings.load(canPresent: { true })
        let candidates = try await local.agentReadings(scope: .matter, topic: "海岸", limit: 5) { true }
        print("L3", more.state, more.issue ?? "-", clock.duration(to: .now), "attempts", try requests(),
              "changes", result.changes.count, "project and goal steps", result.perspectives.count,
              "methods", result.methods.count, "approvable project steps", candidates.items.count)
        guard result.sessions.map(\.originalID) == [key] else { throw LocalFailure("Reading lost") }
        try db.run("INSERT OR REPLACE INTO policy VALUES('session_memory_paused','on')")
        print("PASS  source, local L1, live summary, desktop citation, search and candidate projection")
    }
}
