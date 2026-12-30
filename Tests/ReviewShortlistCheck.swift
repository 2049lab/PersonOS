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
        try await pages(store)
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
        print("PASS  literal and ranked discussion coverage, stable paging and per-item validation")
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
        check(shared.items.count == 4 && !shared.items.contains(original[0]), "Local-only discussion in shared results")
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
        for i in 0..<40 {
            try add("repeat-\(i)", "我\n再找一遍苔原的记录？", 400000 + i)
        }
    }
}
