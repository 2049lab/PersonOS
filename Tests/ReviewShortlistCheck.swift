import Foundation

/// Standalone test entry point with an empty, disposable archive. Only the
/// temporary original projection is populated. Never start a search worker.
@main enum ReviewShortlistCheck {
    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        guard root.lastPathComponent.hasPrefix("smoke."),
              Library.support.path == root.appendingPathComponent("library").path,
              !FileManager.default.fileExists(atPath: Library.database.path) else {
            throw LocalFailure("Expected an isolated test home")
        }
        let store = LocalStore()
        try await seed(store)
        try await rankedEvidence(store)
        try await pages(store)
        try await unchangedRoutes(store)
        try await compoundQueries(store)
        try await deadlines(store)
        try await visibility(store)
    }

    private static func check(_ ok: Bool, _ message: String) {
        if !ok {
            print("FAIL", message)
            exit(1)
        }
    }

    private static func pages(_ store: isolated LocalStore) throws {
        let page = try store.linkedOriginals(scope: .session, term: "苔原", limit: 4)
        check(page.map(\.id) == ["repeat-39", "map", "survey", "plan"], "Earlier discussion lost")
        try store.validateApproval(page, references: [:], scope: .session, query: "苔原", client: "Reader")
        let all = try store.linkedOriginals(scope: .session, term: "苔原", limit: 50)
        let chunks = try stride(from: 0, to: 44, by: 4).flatMap {
            try store.linkedOriginals(scope: .session, term: "苔原", limit: 4, offset: $0)
        }
        check(all == chunks && Set(all.map(\.id)).count == 43, "Paging repeated or dropped an original")
        let browse = try store.linkedOriginals(scope: .session, term: "", limit: 4)
        check(browse.map(\.id) == ["repeat-39", "repeat-38", "repeat-37", "repeat-36"], "Browse order changed")
        let context = AgentCandidates(items: Array(browse.dropFirst()) + [page[3]])
        let mixed = try store.originalCandidates(scope: .all, term: "苔原", limit: 4, offset: 0, phone: false,
                                                 sharedOnly: true, context: context, review: true)
        check(Set(mixed.items) == Set(page), "Repeated ranked copies displaced distinct discussions")
        let burst = try store.linkedOriginals(scope: .all, term: "Aster", limit: 4)
        check(burst.count == 4 && burst.first?.id == "probe-39" && burst.contains { $0.id == "design" },
              "A single burst of distinct follow-ups hid the opening discussion")
        print("PASS  literal and ranked discussion coverage, stable paging and per-item validation")
    }

    private static func unchangedRoutes(_ store: LocalStore) async throws {
        let recent = ["repeat-39", "repeat-38", "repeat-37", "repeat-36"]
        let automatic = try await store.linkedItems(scope: .session, query: "苔原", limit: 4, sharedOnly: true)
        let phone = try await store.phonePage(scope: "session", query: "苔原", limit: 4, offset: 0, literalOnly: true)
        check(automatic.map(\.id) == recent && phone.items.map(\.id) == recent, "Automatic or phone ordering changed")
        check(try await store.linkedOriginals(scope: .session, term: "#苔原", limit: 4).isEmpty, "Tag became a keyword")
        check(try await store.linkedOriginals(scope: .all, term: "苔原 Aster", limit: 4).isEmpty, "Matched across records")
        check(try await store.linkedOriginals(scope: .note, term: "苔原", limit: 4).isEmpty, "Escaped category filter")
        print("PASS  automatic reads, phone browsing, tags, multi-word matching and category filters")
    }

    private static func rankedEvidence(_ store: isolated LocalStore) throws {
        guard let row = try store.agentOriginals(scope: .session, items: ["item-plan"])["item-plan"] else {
            throw LocalFailure("Missing synthetic discussion")
        }
        let quote = "沿坡面划分三个海拔带，每带随机选两个样方。"
        let turns = [SessionTurn(role: "assistant", text: quote, at: 100)]
        let citation = OriginalVectors.Citation(id: "turn-0", role: "assistant", at: "1970-01-01T00:01:40Z")
        let hit = OriginalVectors.Hit(item: "item-plan", kind: "摘要", segment: "sample", version: 1,
                                      excerpt: "Generated interpretation", citations: [citation])
        let ref = try AgentReference(hit: hit, row: row, turns: turns)
        let item = try ref.excerpt(row, topic: "苔原", turns: turns)
        let ranked = (21...39).reversed().map { "repeat-\($0)" } + ["plan"]
        let page = try store.originalCandidates(scope: .session, term: "苔原", limit: 4, offset: 0, phone: false,
                                                sharedOnly: true, rankedIDs: ranked, review: true) { selected in
            check(selected.count == 4 && selected.contains("plan"), "Loaded excess candidates or missed evidence")
            return AgentCandidates(items: [item], references: ["plan": ref])
        }
        check(page.items.count == 4 && page.items[1].id == "plan" && page.items[1].text == quote && page.oneTimeIDs == ["plan"],
              "Worker copies consumed highlights or a citation was replaced by its full body")
        do {
            _ = try ref.excerpt(row, topic: "苔原", turns: [SessionTurn(role: "assistant", text: "Edited", at: 100)])
            check(false, "Changed source accepted")
        } catch is LinkFailure {}
        print("PASS  bounded resolution, duplicate highlights and verified one-time evidence")
    }

    private static func compoundQueries(_ store: isolated LocalStore) async throws {
        let db = try store.archive().db
        func add(_ id: String, _ title: String, _ body: String, _ time: Int) throws {
            try db.run("""
                INSERT INTO originals(id,channel,kind,title,body,source,note,tags,created,occurred,item_id,version)
                VALUES(?,'agents','conversation',?,?,'Guide','','[]',?,?,?,1)
                """, [id, title, body, String(time), String(time), "item-" + id])
        }
        let term = "潮汐研究 XR"
        try add("early", "传感器选型", "潮汐研究使用什么传感器？\n\nGuide\n首选防水型 xr 模组。", 600)
        try add("start", "第一次计划", "潮汐研究 XR 的目标是什么？\n\nGuide\n连续测量三个潮汐周期。", 1620)
        try add("incidental", "清单", String(repeating: "另一项工作", count: 80) + term, 409100)
        try add("trace", "整理工作区", String(repeating: "工具日志", count: 80) + term, 415000)
        try add("title", term, "检查试运行状态。", 416000)
        for i in 0..<6 {
            try add("again-\(i)", term, "我\n查找潮汐研究 XR 的旧记录。\n\nGuide\n第 \(i) 次搜索。", 418000 + i * 1400)
        }
        try add("partial", "潮汐研究", "只包含一个词。", 450000)
        let control = try await store.linkedItems(scope: .session, query: term, limit: 4, sharedOnly: true)
        let repeats = ["again-5", "again-4", "again-3", "again-2"]
        check(control.map(\.id) == repeats, "Unreviewed lookup changed")
        let first = try store.linkedOriginals(scope: .session, term: term, limit: 4)
        print("Compound first page", first.map(\.id))
        check(first.first?.id == repeats[0] && Set(first.map(\.id)).isSuperset(of: ["start", "early"]),
              "Repeated prompts and incidental mentions hid the original conversations")
        let ranked = try store.originalCandidates(scope: .all, term: term, limit: 4, offset: 0, phone: false,
                                                 sharedOnly: true, context: AgentCandidates(items: control), review: true)
        check(Set(ranked.items.map(\.id)).isSuperset(of: ["start", "early"]), "Mixed results displaced the topic")
        let chunks = try stride(from: 0, to: 12, by: 4).flatMap {
            try store.linkedOriginals(scope: .session, term: term, limit: 4, offset: $0)
        }
        let all = try store.linkedOriginals(scope: .session, term: term, limit: 20)
        check(all == chunks && Set(all.map(\.id)).count == 11 && !all.contains { $0.id == "partial" },
              "Compound query changed scope or paging")
        try store.validateApproval(first, references: [:], scope: .session, query: term, client: "Reader")
        print("PASS  compound terms, differing replies, isolated mentions, selection and pagination")
    }

    private static func deadlines(_ store: LocalStore) async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let fast = try await AgentCandidates.reviewPage(limit: 4, ranked: {
            try await Task.sleep(for: .seconds(12))
            throw LinkFailure()
        }, literal: {
            try await store.linkedOriginals(scope: .all, term: "苔原", limit: 4)
        })
        let elapsed = start.duration(to: clock.now)
        check(elapsed >= .seconds(3) && elapsed < .seconds(7), "Unexpected fallback delay or uncancelled ranking")
        check(fast.items.count == 4 && fast.items.contains { $0.id == "plan" }, "Full fallback lost discussion")
        let partial = try await AgentCandidates.reviewPage(limit: 4, delay: .milliseconds(1), ranked: {
            try await Task.sleep(for: .milliseconds(50))
            return fast
        }, literal: { Array(fast.items.prefix(3)) })
        check(partial.items == fast.items, "Partial fallback won over ranked results")
        print("PASS  three-second fallback, cancellation and partial-page wait")
    }

    private static func visibility(_ store: isolated LocalStore) throws {
        let original = try store.linkedOriginals(scope: .session, term: "苔原", limit: 1, originalID: "plan")
        let db = try store.archive().db
        try db.run("INSERT INTO policy VALUES('local-journal:plan','off')")
        let shared = try store.originalCandidates(scope: .session, term: "苔原", limit: 4, offset: 0,
                                                  phone: false, sharedOnly: true, context: AgentCandidates(), review: true)
        check(original.count == 1 && shared.items.count == 4 && !shared.items.contains { $0.id == "plan" },
              "Local-only discussion in shared results")
        do {
            try store.validateApproval(original, references: [:], scope: .session, query: "苔原",
                                       client: "Reader", sharedOnly: true)
            check(false, "Revoked discussion passed verification")
        } catch is LinkFailure {}
        try db.run("INSERT INTO policy VALUES('agents','off')")
        check(try store.linkedOriginals(scope: .all, term: "苔原", limit: 4).isEmpty, "Disabled source in shortlist")
        print("PASS  shared visibility, withdrawal and disabled source")
    }

    private static func seed(_ store: isolated LocalStore) throws {
        let db = try store.archive().db
        func add(_ id: String, _ body: String, _ time: Int) throws {
            try db.run("""
                INSERT INTO originals(id,channel,kind,title,body,source,note,tags,created,occurred,item_id,version)
                VALUES(?,'agents','conversation','Expedition',?,'Guide','','[]',?,?,?,1)
                """, [id, body, String(time), String(time), "item-" + id])
        }
        try add("plan", "我\n苔原样方怎么选？\n\nGuide\n沿坡面划分三个海拔带，每带随机选两个样方。\n\n我\n苔原植被覆盖率用方格记录。", 100)
        try add("survey", "沿东北坡标记苔原样方边界。", 86400)
        try add("map", "苔原图例的绿色表示地衣。", 172800)
        try add("design", "Aster plots need flat ground and a sheltered exposure.", 201000)
        for i in 0..<40 {
            try add("probe-\(i)", "Can you find the ASTER record from run \(i)?", 202000 + i)
            try add("repeat-\(i)", "我\n再找一遍苔原的记录？", 400000 + i)
        }
    }
}
