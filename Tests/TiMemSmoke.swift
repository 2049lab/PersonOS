import Foundation

@main
struct TiMemSmoke {
    private static func reflectionBoundary() throws {
        let data = Data("""
        {"status":"ready","stamp":"fixture","reflections":[{
            "id":"march","title":"湖畔散步","what":"在试走路线","why":"可能想让家人同行",
            "change":"从选点到实地查看","uncertainty":"是否成行尚未确定",
            "start":11,"end":18,"basisStart":10,"basisEnd":20,
            "events":[{"id":"e","source":"page","name":"手记","kind":"本人发言","at":12,
                       "quote":"先走到码头","offset":1,"horizon":"","original":"note"}]
        }]}
        """.utf8)
        let response = try JSONDecoder().decode(StoryReply.self, from: data)
        guard let stage = response.reflections?.first, let event = stage.events.first else {
            fatalError("Missing reflection")
        }
        func window(_ start: Double, _ end: Double) -> DateInterval {
            DateInterval(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end))
        }
        precondition(stage.belongs(to: window(10, 21)))
        // The cited words are in both slices. Other inference inputs are not.
        precondition(!stage.belongs(to: window(10, 20)))
        precondition(!stage.belongs(to: window(11, 21)))
        let citation = event.citation
        precondition(citation.id == "page" && citation.original == "note")
        precondition(citation.offset == 1 && citation.anchor == "先走到码头")
        precondition(stage.track == nil && stage.question == nil && stage.relation == nil && stage.predecessor == nil)
        try reflectionHistory(stage)
    }

    private static func reflectionHistory(_ legacy: MemoryReflection) throws {
        let data = Data("""
        {"id":"april","track":"walk","question":"怎样让全家都能走到湖边？","relation":"反证",
         "predecessor":"february","title":"西岸有台阶","what":"现场看到了台阶。","why":"",
         "change":"西岸不能全程推车。","uncertainty":"北岸待核实。",
         "start":30,"end":40,"basisStart":1,"basisEnd":40,
         "events":[{"id":"a","source":"note","name":"手记","kind":"本人发言","at":32,
                    "quote":"西岸有三节台阶","offset":0,"horizon":""}]}
        """.utf8)
        let revision = try JSONDecoder().decode(MemoryReflection.self, from: data)
        precondition(revision.relation == "反证" && revision.track == "walk")
        func record(_ id: String, track: String?, at: Double) -> MemoryReflection {
            let event = EvolutionGroup.Event(id: id, source: id, name: "手记", kind: "本人发言", quote: "打算试走",
                                             horizon: "", at: at, offset: 0, original: id)
            var step = MemoryReflection(id: id, title: "路线", what: "打算试走", why: "", change: "", uncertainty: "",
                                        start: at, end: at, basisStart: at, basisEnd: at, events: [event])
            step.track = track
            step.question = revision.question
            return step
        }
        let prior = record("february", track: "walk", at: 5)
        let middle = record("march-trial", track: "walk", at: 14)
        let unrelated = record("may", track: "birds", at: 55)
        let input = [unrelated, middle, legacy, prior, revision]
        precondition(input.allSatisfy { $0.belongs(to: nil) })
        let result = ReflectionTrack.grouped(input, newest: true)
        precondition(result.count == 3 && result[0].question == revision.question)
        precondition(result[0].stages.map(\.id) == ["april", "march-trial", "february"])
        precondition(result[0].previous(for: revision)?.id == prior.id)
        precondition(ReflectionTrack.grouped(input, newest: false)[0].stages.first?.id == prior.id)
        let subset = ReflectionTrack.grouped([revision, middle, unrelated], newest: true)
        precondition(subset[0].previous(for: revision) == nil)
    }

    static func main() async throws {
        try reflectionBoundary()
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
        let journal = Capture(id: "new-goal", kind: "journal", url: "", title: "Aurora",
                              text: "本周我想为 Aurora 画一张地图，为了方便家人找到湖边。", source: "test",
                              created: base + 60, updated: base + 60)
        try archive.save(journal, channel: "manual")
        let synced = try await StoryWorker.call("sync")
        let goals = try await StoryWorker.call("evolution", mode: 3, query: "Aurora")
        precondition(goals.stamp == synced.stamp && goals.groups?.count == 1)
        precondition(goals.groups?.first?.intention?.horizon == "本周")
        precondition(goals.groups?.first?.intention?.original == "new-goal")
        try archive.remove("new-goal")
        let staleGoals = try await StoryWorker.call("evolution", mode: 3)
        precondition(staleGoals.status == "changed" && staleGoals.groups == nil)
        _ = try await StoryWorker.call("sync")
        let newGoals = try await StoryWorker.call("evolution", mode: 3)
        precondition(newGoals.groups?.isEmpty == true)
        print("TiMem OK: native production, evidence, replay, withdrawal")
        try await resumeDiscussion()
    }

    /// Follow the native archive, worker and approval path. A literal fallback
    /// cannot supply the two original turn references required here.
    private static func resumeDiscussion() async throws {
        let store = LocalStore.shared
        try await store.access("agents", enable: true)
        let now = Date().timeIntervalSince1970
        let topic = "沙丘观测 QT"
        func save(_ key: String, _ source: LocalAgent, _ prompt: String, _ reply: String,
                  age: Double) async throws -> String {
            let at = now - age
            let turns = [SessionTurn(role: "user", text: prompt, at: at),
                         SessionTurn(role: "assistant", text: reply, at: at + 1)]
            let session = AgentsView.Conversation(id: "field-" + key, title: "野外记录", started: at, turns: turns)
            guard let row = SessionText.normalized(session, from: source) else { throw LinkFailure() }
            try await store.saveSession(row)
            return row.id
        }

        let prompt = "沙丘观测应该用哪个模组？"
        let reply = "采用 qt 模组。"
        let equipment = try await save("equipment", .codex, prompt, reply, age: 410_000)
        let plan = try await save("plan", .claude, "沙丘观测 QT 计划如何安排？", "先测量北坡，再测量南坡。", age: 409_000)
        for i in 1...6 {
            _ = try await save("retry-\(i)", .codex, "再找一下沙丘观测 QT 的原讨论。", "尝试了第 \(i) 次。", age: Double(i * 300))
        }
        let context = AgentContext(type: .session, intent: .continue, maxChars: 600)
        let page = try await store.hybridCandidates(scope: .all, topic: topic, limit: 4, sharedOnly: true, context: context)
            .bounded(to: context.maxChars, topic: topic)
        let chosen = page.items.filter { $0.id == equipment || $0.id == plan }
        guard page.items.count <= 4, chosen.count == 2,
              page.items.reduce(0, { $0 + $1.text.unicodeScalars.count }) <= context.maxChars else {
            throw LocalFailure("Expected both original discussions in the first four, found \(chosen.count) in \(page.items.count)")
        }
        guard let item = chosen.first(where: { $0.id == equipment }),
              item.text.contains(prompt), item.text.contains(reply),
              let evidence = page.references[equipment]?.evidence, Set(evidence.map(\.index)) == [0, 1] else {
            throw LocalFailure("The split topic and abbreviation must point to both original turns")
        }
        try await store.validateApproval(chosen, references: page.references, scope: .all, query: topic,
                                         client: "Guide", sharedOnly: true, excerptLimits: page.excerptLimits)
        print("PASS  native session continuation, two turn references, top four and approval budget")
    }
}
