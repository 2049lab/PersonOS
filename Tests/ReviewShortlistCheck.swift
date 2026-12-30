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
        try requestOptions()
        let store = LocalStore()
        try await seed(store)
        try await rankedEvidence(store)
        try await pages(store)
        try await unchangedRoutes(store)
        try await compoundQueries(store)
        try await workerResults(store)
        try await budgets(store)
        try await sourceFilter(store)
        try await signedClient()
        try await visibility(store)
    }

    private static func check(_ ok: Bool, _ message: String) {
        if !ok {
            print("FAIL", message)
            exit(1)
        }
    }

    private static func requestOptions() throws {
        func decode(_ options: [String: Any]) throws -> AgentQuery {
            let base: [String: Any] = ["client": "Guide", "purpose": "plan", "query": "moss", "scope": "all", "limit": 4]
            var fields = base.merging(options) { _, new in new }
            if !options.isEmpty && fields["operation"] == nil {
                fields["operation"] = fields["source"] == nil ? "context-v1" : "source-v1"
            }
            let data = try JSONSerialization.data(withJSONObject: fields)
            return try JSONDecoder().decode(AgentQuery.self, from: data)
        }
        let legacy = try decode([:])
        check(legacy.valid && legacy.fields == ["Guide", "plan", "moss", "all", "4"], "Legacy binding changed")
        let request = try decode(["context_type": "session", "intent": "continue", "max_chars": 420])
        check(request.valid && request.fields == legacy.fields + ["context-v1", "session", "continue", "420"],
              "Context is missing from the authenticated request")
        check(try decode(["intent": "verify"]).fields == legacy.fields + ["context-v1", "auto", "verify", "4000"],
              "Request defaults diverged")
        let sourced = try decode(["source": "codex", "plugin": "codex", "client": "Codex"])
        check(sourced.valid && sourced.fields.suffix(7) == ["codex", "context-v1", "auto", "auto", "4000", "source-v1", "codex"],
              "The source was not bound after the plugin identity")
        let invalid: [[String: Any]] = [
            ["source": "Codex"], ["source": "codex", "operation": "context-v1"],
            ["source": "codex", "operation": "review-shared-v1"], ["intent": "continue", "operation": "source-v1"],
            ["context_type": "sessions"], ["intent": "answer"], ["max_chars": 255], ["max_chars": 16_001],
            ["intent": "review", "query": "#garden"], ["query": "", "context_type": "knowledge"],
            ["context_type": "session", "scope": "session", "query": "@personos/handoff:garden"],
            ["query": "/tmp", "max_chars": 500], ["scope": "goal", "context_type": "project"]
        ]
        for input in invalid {
            check((try? decode(input))?.valid != true, "Invalid or unsupported context accepted")
        }
        print("PASS  authenticated context, defaults, unsupported combinations and limits")
    }

    @MainActor private static func signedClient() async throws {
        // This listener only verifies the protocol. It never dispatches a search.
        let vault = AgentVault()
        let token = try vault.create(name: "Guide")
        let socket = AgentSocket()
        var verified = false
        socket.received = { [weak socket] id, query, pid, challenge in
            if let challenge, vault.verify(query, challenge: challenge, pid: pid) != nil {
                verified = query.context == AgentContext(type: .decision, intent: .verify, maxChars: 870, source: .codex)
            }
            socket?.answer(id, AgentAnswer(status: verified ? .approved : .invalid))
        }
        try socket.start(directory: Library.support)
        defer { socket.stop() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-IB", "Hub/connectors/agent-access/plugins/personos-local/personos.py", "read",
                             "--client", "Guide", "--purpose", "review", "--scope", "session", "--query", "moss",
                             "--source", "codex", "--context-type", "decision", "--intent", "verify",
                             "--max-chars", "870", "--credential-env", "TEST_IDENTITY"]
        process.environment = ["HOME": Library.support.path, "PERSONOS_HOME": Library.support.path,
                               "TEST_IDENTITY": token]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        for _ in 0..<250 where process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        check(!process.isRunning && process.terminationStatus == 0 && verified, "Hub signature and Swift context differed")
        print("PASS  signed Hub CLI to isolated approval socket, no search or application launch")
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
        let burst = try store.linkedOriginals(scope: .all, term: "Aster", limit: 4)
        check(burst.count == 4 && burst.first?.id == "probe-39" && burst.contains { $0.id == "design" },
              "A single burst of distinct follow-ups hid the opening discussion")
        print("PASS  offline literal discussion coverage, stable paging and per-item validation")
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
        let page = AgentCandidates(items: [item], references: ["plan": ref])
        check(page.items[0].text == quote && page.oneTimeIDs == ["plan"],
              "A citation was replaced by a generated interpretation or full body")
        do {
            _ = try ref.excerpt(row, topic: "苔原", turns: [SessionTurn(role: "assistant", text: "Edited", at: 100)])
            check(false, "Changed source accepted")
        } catch is LinkFailure {}
        print("PASS  verified one-time evidence")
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
        let chunks = try stride(from: 0, to: 12, by: 4).flatMap {
            try store.linkedOriginals(scope: .session, term: term, limit: 4, offset: $0)
        }
        let all = try store.linkedOriginals(scope: .session, term: term, limit: 20)
        check(all == chunks && Set(all.map(\.id)).count == 11 && !all.contains { $0.id == "partial" },
              "Compound query changed scope or paging")
        try store.validateApproval(first, references: [:], scope: .session, query: term, client: "Reader")
        print("PASS  compound terms, differing replies, isolated mentions, selection and pagination")
    }

    private struct ResultReader: AgentContextReader {
        enum Reply { case empty, partial, unavailable, stale, rejected }
        let reply: Reply
        func context(_ term: String, allowed: [String: Int], readings: Bool,
                     excluded: [String], limit: Int, sources: [String],
                     context: AgentContext?) async throws -> [OriginalVectors.Hit] {
            check(term == "苔原" && allowed["item-plan"] == 1 && sources.isEmpty && limit == 4, "Worker scope changed")
            let expected = AgentContext(type: .decision, intent: .research, maxChars: 560)
            check(context == expected, "Source category overwrote context or intent")
            switch reply {
            case .empty: return []
            case .unavailable: throw LocalFailure("Offline")
            case .rejected: throw LinkFailure()
            case .partial, .stale:
                return ["item-repeat-2", "item-repeat-5"].map {
                    OriginalVectors.Hit(item: $0, kind: "原文", segment: "sample", version: reply == .stale ? 2 : 1,
                                        excerpt: "我\n再找一遍苔原的记录？", citations: nil, raw: true, focus: "苔原")
                }
            }
        }
    }

    private static func workerResults(_ store: LocalStore) async throws {
        func read(_ reply: ResultReader.Reply) async throws -> AgentCandidates {
            try await store.hybridCandidates(scope: .session, topic: "苔原", limit: 4, sharedOnly: true,
                                             context: AgentContext(type: .decision, intent: .research, maxChars: 560),
                                             reader: ResultReader(reply: reply))
        }
        check(try await read(.empty).items.isEmpty, "Worker's empty result was backfilled")
        let partial = try await read(.partial)
        check(partial.items.map(\.id) == ["repeat-2", "repeat-5"], "Partial page was reranked, collapsed or padded")
        let offline = try await read(.unavailable)
        check(offline.items.count == 4 && offline.items.contains { $0.id == "plan" }, "Offline fallback lost discussion")
        for reply in [ResultReader.Reply.stale, .rejected] {
            do {
                _ = try await read(reply)
                check(false, "Stale or rejected results fell back to unreviewed originals")
            } catch is LinkFailure {}
        }
        print("PASS  authoritative TiMem order, empty and partial pages, transport-only fallback")
    }

    private static func budgets(_ store: isolated LocalStore) throws {
        let db = try store.archive().db
        let content = String(repeating: "🌙", count: 600) + "高山湿地" + String(repeating: "🐦", count: 600)
        for i in 0...3 {
            try db.run("""
                INSERT INTO originals(id,channel,kind,title,body,source,note,tags,created,occurred,item_id,version)
                VALUES(?,'agents','conversation','Camp',?,'Guide','','[]',?,?,?,1)
                """, ["camp-\(i)", content, String(i + 1), String(i + 1), "item-camp-\(i)"])
        }
        let items = try store.linkedOriginals(scope: .session, term: "高山湿地", limit: 4)
        let candidates = AgentCandidates(items: items)
        let page = candidates.bounded(to: 560, topic: "高山湿地")
        check(page.items.map(\.id) == items.map(\.id) && page.items.allSatisfy { $0.text.contains("高山湿地") },
              "Budget changed ordering or lost the match")
        for n in [256, 560, 4_000, 16_000] {
            let visible = candidates.bounded(to: n, topic: "高山湿地").items
            check(visible.reduce(0, { $0 + $1.text.unicodeScalars.count }) <= n, "Exceeded aggregate budget")
        }
        try store.validateApproval(page.items, references: [:], scope: .session, query: "高山湿地",
                                   client: "Guide", excerptLimits: page.excerptLimits)
        let event = LinkedAudit(id: UUID().uuidString, client: "Guide", purpose: "plan", query: "高山湿地",
                                scope: "session", device: "Mac", outcome: "已允许", created: 100,
                                titles: page.items.map(\.title), candidates: 4, characters: 560, canReview: true)
        try AccessHistory.record(event, items: page.items, excerptLimits: page.excerptLimits)
        check(try store.reviewExcerpt(receipt: event.id, position: 1) == page.items[1], "Budgeted receipt diverged")
        try db.run("UPDATE originals SET body='高山湿地已更正', version=2 WHERE id=?", [page.items[1].id])
        do {
            _ = try store.reviewExcerpt(receipt: event.id, position: 1)
            check(false, "Changed source replayed from a budgeted receipt")
        } catch is LinkFailure {}
        print("PASS  aggregate Unicode budget, approval and exact receipt replay")
    }

    private struct OfflineReader: AgentContextReader {
        func context(_ term: String, allowed: [String: Int], readings: Bool,
                     excluded: [String], limit: Int, sources: [String],
                     context: AgentContext?) async throws -> [OriginalVectors.Hit] {
            check(allowed == ["typed-a": 1] && context?.source == .codex && !readings && sources.isEmpty,
                  "The source, literal, or sharing scope expanded before ranking")
            throw LocalFailure("Offline")
        }
    }

    private static func sourceFilter(_ store: isolated LocalStore) async throws {
        let db = try store.archive().db
        func add(_ id: String, _ channel: String, _ source: String, _ body: String = "池塘设计") throws {
            try db.run("""
                INSERT INTO originals(id,channel,kind,title,body,source,note,tags,created,occurred,item_id,version)
                VALUES(?,?,'conversation','Field',?,?,'','[]',22,22,?,1)
                """, [id, channel, body, source, "typed-\(id)"])
        }
        try add("a", "agents", "Codex")
        try add("b", "agents", "Claude Code")
        try add("c", "browser", "Claude")
        try add("d", "agents", "Codex", "温泉")
        try add("e", "agents", "Codex")
        try add("f", "browser", "ChatGPT")
        try add("g", "files", "Codex")
        try db.run("INSERT INTO policy VALUES('local-journal:e','off')")
        for (source, ids) in [(AgentContext.Source.claude, ["b", "c"]), (.codex, ["a"]), (.browser, ["c", "f"]),
                              (.chatgpt, ["f"]), (.gemini, []), (.wechat, []), (.manual, []), (.files, ["g"])] {
            let rows = try store.originalCandidates(scope: .all, term: "池塘设计", limit: 4, offset: 0,
                                                   phone: false, sharedOnly: true, context: AgentCandidates(),
                                                   review: true, source: source)
            check(Set(rows.items.map(\.id)) == Set(ids), "Offline results widened the requested source")
        }
        let request = AgentContext(type: .project, intent: .review, source: .codex)
        let results = try await store.hybridCandidates(scope: .all, topic: "池塘设计", limit: 4,
                                                      sharedOnly: true, context: request,
                                                      literalScope: true, reader: OfflineReader())
        check(results.items.map(\.id) == ["a"], "Offline fallback widened a source")
        try store.validateApproval(results.items, references: results.references, scope: .all,
                                   query: "池塘设计", client: "Guide", sharedOnly: true)
        try db.run("UPDATE originals SET channel='files' WHERE id='a'")
        do {
            try store.validateApproval(results.items, references: results.references, scope: .all,
                                       query: "池塘设计", client: "Guide", sharedOnly: true)
            check(false, "Changed channel passed an otherwise identical receipt")
        } catch is LinkFailure {}
        print("PASS  source intersection before recall, scoped fallback and channel recheck")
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
