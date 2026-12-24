import Foundation

@main
struct TiMemSmoke {
    static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { fatalError("Needs isolated home") }
        let transcript = """
        2026-04-01T15:25:16.100+08:00 user 先走到码头
        2026-04-01T15:25:19.900+08:00 participant 不着急
        等下一班船
        """
        let messages = ReviewUtterance.read(transcript)
        precondition(messages.map(\.who) == ["我", "其他参与者"])
        precondition(messages.last?.time == "04/01  15:25:19")
        precondition(messages.last?.words == "不着急\n等下一班船")
        precondition(ReviewUtterance.read("一条普通笔记").isEmpty)
        let archive = try Archive()
        let base = Date().timeIntervalSince1970 - 120
        for i in 1...2 {
            try archive.save(Capture(id: "n\(i)", kind: "note", url: "", title: "Z17 Cedar Trail",
                text: "The Cedar Trail Z17 trip is ready \(i)", source: "test", created: base+Double(i), updated: base+Double(i)), channel: "manual")
        }
        let first = try await StoryWorker.call("sync")
        print(first.status, first.step ?? "", first.stats ?? [:])
        precondition(first.status == "ready" && first.stats?["total"] == 2)
        let list = try await StoryWorker.call("list",mode: 1,query: "Cedar")
        precondition(list.items?.count == 1 && list.items?.first?.amount == 2)
        let insights = try await LocalStore.shared.insightSources()
        precondition(insights.stamp == first.stamp && insights.steps?.count == 2)
        let topics = InsightTopic.discover(insights.steps ?? [])
        precondition(topics.contains { $0.samples.count == 2 })
        let sources = QuestionSources(store: .shared, memory: .init(transient: []), sessions: { [] })
        let result = try await sources.search(["overview": "threads"])
        precondition(!result.isError && result.text.contains("Cedar"))
        let search = try await sources.search(["query": "Cedar"])
        precondition(search.text.contains("自动整理") && search.text.contains("[1]"))
        let threads = try await LocalStore.shared.phonePage(scope: "thread", query: "Cedar", limit: 20, offset: 0)
        precondition(threads.items.count == 1 && threads.items.first?.kind == "thread")
        let mixed = try await LocalStore.shared.phonePage(scope: "mixed", query: "Cedar", limit: 20, offset: 0)
        precondition(mixed.items.isEmpty)
        let originals = try await LocalStore.shared.phonePage(scope: "storyOriginals", query: "Cedar", limit: 20, offset: 0)
        precondition(originals.items.count == 2 && originals.items.allSatisfy { $0.text.contains("Cedar") })
        try archive.setEnabled("manual", false)
        let withdrawn = try await LocalStore.shared.insightSources()
        precondition(withdrawn.steps == nil && withdrawn.status == "changed")
        let hidden = try await StoryWorker.call("detail", mode: 2, id: insights.steps![0].source)
        precondition(hidden.status == "waiting" && hidden.steps == nil)
        let oldThread = try await StoryWorker.call("detail", mode: 1, id: list.items![0].id)
        precondition(oldThread.status == "waiting" && oldThread.steps == nil)
        let route = PicoRoute.agent(PicoAgent(kind: .codex, executable: "/unused"))
        do {
            try await LocalStore.shared.authorizeInsight(route, samples: topics[0].samples)
            fatalError("Paused sources are no longer eligible for analysis")
        } catch is LocalFailure {}
        let rebuilt = try await StoryWorker.call("sync")
        precondition(rebuilt.status == "ready" && rebuilt.stamp != first.stamp && rebuilt.stats?["total"] == 0)
        let paused = try await sources.search(["query": "Cedar"])
        precondition(!paused.text.contains("Cedar"))
        let filtered = try await LocalStore.shared.phonePage(scope: "storyOriginals", query: "", limit: 20, offset: 0)
        precondition(filtered.items.isEmpty)
        try archive.setEnabled("manual", true)
        let same = try await StoryWorker.call("sync")
        precondition(same.stamp == first.stamp)
        let restored = try await StoryWorker.call("list", mode: 1, query: "Cedar")
        precondition(restored.items?.count == 1)
        let detail = try await StoryWorker.call("detail", mode: 1, id: restored.items![0].id)
        precondition(Set(detail.steps!.compactMap(\.original)) == ["n1","n2"])
        try archive.remove("n2")
        let invalidated = try await LocalStore.shared.insightSources()
        precondition(invalidated.steps == nil && invalidated.status == "changed")
        let stale = try await StoryWorker.call("list",mode: 1)
        precondition(stale.status == "waiting" && stale.items == nil)
        do {
            _ = try await LocalStore.shared.phonePage(scope: "thread", query: "", limit: 20, offset: 0)
            fatalError("A stale phone memory should be hidden")
        } catch is LinkFailure {}
        // The owner can refresh a stale library by opening the phone feed. A local note
        // must remain outside the connector projection before and after that refresh.
        let library = try await LocalStore.shared.phonePage(scope: "library", query: "", limit: 20, offset: 0)
        precondition(library.items.isEmpty)
        let fresh = try await StoryWorker.call("library", mode: 2)
        precondition(fresh.status == "ready" && fresh.items?.isEmpty == true)
        let after = try await StoryWorker.call("sync")
        precondition(after.stats?["total"] == 1 && after.stamp != first.stamp)
        let last = try await StoryWorker.call("list",mode: 1)
        precondition(last.items?.isEmpty == true)
        print("TiMem OK: native production, evidence, replay, withdrawal")
    }
}
