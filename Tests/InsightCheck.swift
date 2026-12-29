import Foundation
import os

/// Local topic and citation checks. No model, account or archive is involved.
enum InsightCheck {
    private final class TestStore: PAConfigurationStore, Sendable {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        func read() throws -> Data? {
            guard !Thread.isMainThread else { throw LocalFailure("Main thread read the model vault") }
            reads.withLock { $0 += 1 }
            let catalog = """
            {"providers":{"test":{"api":"openai-completions","baseUrl":"https://example.invalid","models":[{"id":"a"},{"id":"b"}]}}}
            """
            return Data(catalog.utf8)
        }
        func replace(_ data: Data) throws { throw LocalFailure("Unexpected configuration change") }
        func remove() throws { throw LocalFailure("Unexpected configuration removal") }
    }

    @MainActor private static func deferredModels() async throws {
        let name = "InsightCheck-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("test/b", forKey: "pa.model")
        defaults.set(true, forKey: "pa.excerpts")
        let vault = TestStore()
        let settings = PASettings(defaults: defaults, vault: vault, availableAgents: [])
        guard !settings.loaded, settings.active == nil, vault.reads.withLock({ $0 }) == 0 else {
            throw LocalFailure("Window creation must not open the model vault")
        }
        settings.setExcerpts(false)
        async let first: Void = settings.loadIfNeeded()
        async let second: Void = settings.loadIfNeeded()
        _ = await (first, second)
        await settings.loadIfNeeded()
        guard settings.loaded, settings.active?.id == "test/b", !settings.shareExcerpts,
              vault.reads.withLock({ $0 }) == 1 else {
            throw LocalFailure("Model loading lost selection, restored sharing or duplicated a vault read")
        }
    }

    @MainActor private static func deferredArchive() async throws {
        let name = "InsightCheck-\(UUID()).json"
        let url = Library.support.appendingPathComponent("Insights").appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = POInsightFile<[String]>(name, empty: [], deferred: true)
        guard !file.loaded, !file.save(["premature"]) else { throw LocalFailure("Write before loading") }
        await file.loadIfNeeded()
        guard file.loaded, file.value.isEmpty, file.save(["first"]) else {
            throw LocalFailure("Failed to initialize empty archive")
        }
        let reopened = POInsightFile<[String]>(name, empty: [], deferred: true)
        await reopened.loadIfNeeded()
        guard reopened.value == ["first"], reopened.save(["second"]) else {
            throw LocalFailure("Failed to reopen saved entries")
        }
        await reopened.loadIfNeeded()
        guard reopened.value == ["second"] else { throw LocalFailure("Read overwrote a later edit") }
        let corrupt = Data("{".utf8)
        try corrupt.write(to: url)
        let broken = POInsightFile<[String]>(name, empty: [], deferred: true)
        await broken.loadIfNeeded()
        guard broken.readFailure != nil, !broken.save([]), try Data(contentsOf: url) == corrupt else {
            throw LocalFailure("Failed read must preserve the source file")
        }
    }

    @MainActor private static func cardNavigation() throws {
        let shelf = KnowledgeShelf()
        let edition = shelf.cardsRevision
        shelf.showCard("example")
        let request = shelf.cardRequest
        shelf.showCard("example")
        guard shelf.targetCard == "example", shelf.cardRequest != request, shelf.cardsRevision == edition else {
            throw LocalFailure("Reopening a card must issue navigation without replacing the whole reader")
        }

        let lens = MemoryLens(scale: .week, anchor: Date(timeIntervalSince1970: 1_700_000_000))
        let interval = lens.interval!
        var fact = InsightFact(date: interval.start, name: "Item", state: "Draft")
        let first = MemoryEntry(.project).corrected(fact, savedAt: interval.start)
        fact.focus = "Next week"
        let next = first.corrected(fact, savedAt: interval.end)
        let entries = PersonalContext([next], knownAt: interval.end).entries
        let map = ContextMap(lens: lens, days: [interval.start, interval.end].map {
            ContextDay(at: $0.timeIntervalSince1970, count: 1)
        })
        guard entries.count == 1, entries[0].latest.id == first.latest.id, lens.matches(entries[0]),
              map.counts[interval.start] == 1, map.counts[interval.end] == nil else {
            throw LocalFailure("The projection and time axis must use the same exclusive end")
        }
    }

    static func run() async throws {
        try await cardNavigation()
        try await deferredModels()
        try await deferredArchive()
        let abandoned = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await StoryWorker.call("status")
        }
        do {
            try await abandoned.value
            throw LocalFailure("An abandoned page should not launch the story worker")
        } catch is CancellationError {}
        print("PASS  Deferred models, archive protection and cancellation of stale reads")
        func step(_ id: Int, _ source: String, _ body: String, day: Int = 0) -> StoryReply.Step {
            let start = Date(timeIntervalSince1970: 1_700_000_000)
            return StoryReply.Step(name: source, title: "（\(id)）", body: body, phase: "",
                                   source: "source-\(id)", note: "", original: "private-\(id)",
                                   child: nil, head: nil, at: Dates.shift(start, day).timeIntervalSince1970)
        }

        let early = step(1, "眼镜", "鲸鱼。海浪翻涌。")
        let middle = step(2, "聊天", "鲸鱼。不要发出这句话。")
        let recent = step(3, "网页剪藏", "鲸鱼。等日落再出发。", day: 6)
        let duplicateID = step(1, "眼镜", "鲸鱼。海面很静。")
        let duplicateText = step(4, "手记", " \(early.body)\n")
        guard InsightTopic.discover([early, duplicateID, duplicateText]).isEmpty else {
            throw LocalFailure("Duplicate originals or repeated text produced a topic")
        }
        guard let topic = InsightTopic.discover([recent, middle, early]).first(where: { $0.title == "鲸鱼" }),
              topic.count == 3, topic.sources.count == 3, topic.days == 2,
              topic.first.timeIntervalSince1970 == early.at, topic.last.timeIntervalSince1970 == recent.at else {
            throw LocalFailure("Lost a Chinese topic, its distinct days or its date range")
        }

        let chat = step(7, "AI 会话", "2026-04-01T15:25:16.100+08:00 user 鲸鱼。能看见吗？\n2026-04-01T15:25:19.900+08:00 assistant 还没出现。")
        guard let cleaned = InsightTopic.discover([chat, recent]).first?.samples.first,
              cleaned.quote == "我：鲸鱼。能看见吗？\n助手：还没出现。", cleaned.citation.anchor == "鲸鱼。能看见吗？" else {
            throw LocalFailure("Speaker labels or the original transcript anchor were lost")
        }
        let padding = String(repeating: "。", count: 200)
        let rows = (0..<9).reversed().map { i in
            step(i, i == 1 ? "照片" : "手记", "\(padding)Aurora \(i)\(padding)", day: i)
        }
        guard let long = InsightTopic.discover(rows).first(where: { $0.id == "aurora" }),
              long.count == 9, long.samples.count == 6, long.samples.contains(where: { $0.source == "照片" }),
              long.samples.first?.id == "source-0", long.samples.last?.id == "source-8",
              long.samples.allSatisfy({ $0.quote.count <= 180 && $0.quote.contains("Aurora") }) else {
            throw LocalFailure("Topic sampling lost range, source diversity or the quoted keyword")
        }

        let selected = topic.samples.filter { $0.id != middle.source }
        let expected = "[1] \(Dates.day(topic.first)) · 眼镜\n\(early.body)\n\n[2] \(Dates.day(topic.last)) · 网页剪藏\n\(recent.body)"
        guard InsightReading.prompt(selected) == expected else {
            throw LocalFailure("Prompt must contain only the selected dates, source names and excerpts")
        }
        func parse(_ evidence: String) throws -> InsightReading {
            let json = #"{"observation":"观鲸时间待定","question":"日落前出发吗？","evidence":\#(evidence)}"#
            return try InsightReading.parse(json, samples: selected, model: "fixture")
        }
        for invalid in ["[]", "[1]", "[1,1]", "[0,1]", "[1,3]", "[1,2,3]", #"[1,"2"]"#] {
            if (try? parse(invalid)) != nil { throw LocalFailure("Accepted invalid citation numbers \(invalid)") }
        }
        let reading = try parse("[2,1,2]")
        guard reading.references.map(\.id) == [early.source, recent.source],
              reading.references.last?.citation.original == recent.original else {
            throw LocalFailure("Citation numbers must map back to the selected originals")
        }
        for category in Perspective.visible {
            let draft = topic.draft(category, reading: reading)
            guard draft.prior.isEmpty, draft.category == category,
                  draft.latest.name == topic.title, draft.latest.state == "待核对",
                  draft.latest.summary == reading.observation, draft.latest.interpretation?.contains(reading.question) == true, draft.latest.context.isEmpty,
                  draft.latest.links.map(\.id) == ["private-1", "private-3"] else {
                throw LocalFailure("An insight draft must stay editable and include only cited originals")
            }
        }
        let manual = topic.draft(.cognition, reading: nil)
        guard manual.latest.links.count == 3, manual.latest.summary.isEmpty else {
            throw LocalFailure("An unreviewed topic should link its sources without inventing a finding")
        }
        print("PASS  Local insight topics, bounded excerpts, selection and citation mapping")
    }
}
