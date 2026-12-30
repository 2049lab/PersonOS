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

    static func run() async throws {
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
        guard let topic = InsightTopic.discover([recent, middle, early]).first(where: { $0.title == "鲸鱼" }) else {
            throw LocalFailure("Missing shared topic")
        }
        let selected = topic.samples.filter { $0.id != middle.source }
        let prompt = InsightReading.prompt(selected)
        guard prompt.contains(early.body), prompt.contains(recent.body),
              !prompt.contains(middle.body), !prompt.contains("private-"), !prompt.contains("source-") else {
            throw LocalFailure("Prompt must include only selected excerpts without local identifiers")
        }
        func parse(_ evidence: String) throws -> InsightReading {
            let json = #"{"observation":"观鲸时间待定","question":"日落前出发吗？","evidence":\#(evidence)}"#
            return try InsightReading.parse(json, samples: selected, model: "fixture")
        }
        for invalid in ["[1,1]", "[1,3]", #"[1,"2"]"#] {
            if (try? parse(invalid)) != nil { throw LocalFailure("Accepted invalid citation numbers \(invalid)") }
        }
        let reading = try parse("[2,1,2]")
        guard reading.references.map(\.id) == [early.source, recent.source],
              reading.references.last?.citation.original == recent.original else {
            throw LocalFailure("Citation numbers must map back to the selected originals")
        }
        let draft = topic.draft(.cognition, reading: reading)
        guard draft.latest.summary == reading.observation,
              draft.latest.links.map(\.id) == ["private-1", "private-3"] else {
            throw LocalFailure("A draft must include only cited originals")
        }
        let manual = topic.draft(.cognition, reading: nil)
        guard manual.latest.links.count == 3, manual.latest.summary.isEmpty else {
            throw LocalFailure("An unreviewed topic should link its sources without inventing a finding")
        }
        print("PASS  Local insight topics, selection and citation mapping")
    }
}
