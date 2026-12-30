import Foundation

/// Exercise the desktop search through the same local Kristal archive used by the app.
@main enum OriginalSearchCheck {
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw LocalFailure(message) }
    }

    static func checkCitations() throws {
        let turns = [SessionTurn(role: "user", text: "First", at: 1),
                     SessionTurn(role: "assistant", text: "Second", at: 2.25)]
        let first = OriginalVectors.Citation(id: "turn-0", role: "user", at: "1970-01-01T00:00:01Z")
        let second = OriginalVectors.Citation(id: "turn-000000001", role: "assistant", at: "1970-01-01T00:00:02.250Z")
        let hit = OriginalVectors.Hit(item: "item", kind: "摘要", segment: "segment", version: 1,
                                      excerpt: nil, citations: [
                                        .init(id: "turn-0", role: "assistant", at: first.at),
                                        .init(id: "turn-0", role: "user", at: second.at),
                                        .init(id: "turn-2", role: "assistant", at: second.at),
                                        second, second, first
                                      ])
        try check(hit.citedTurns(in: turns) == [1, 0] && hit.citedTurn(in: turns) == 1
                  && hit.citedSources(in: turns).last?.citation.role == "user",
                  "Stale, duplicated or out-of-order citation jumps")
    }

    @MainActor static func checkFullPage(_ local: LocalStore) async throws {
        var immediate = [Event]()
        let result = try await local.timelineSearch("海洋配色", filter: .init(category: .session),
                                                    limit: 1, sessions: []) { immediate = $0 }
        try check(immediate.map(\.id) == ["test-session"] && immediate[0].searchMatch == nil,
                  "A full literal page was not delivered immediately")
        try check(result.map(\.id) == ["test-session"] && result[0].searchMatch?.kind == "引文",
                  "A full literal page bypassed context or lost its evidence")
        let interrupted = Task {
            try await local.timelineSearch("海洋配色", filter: .init(category: .session), limit: 1, sessions: []) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await interrupted.value
            throw LocalFailure("A cancelled preview published final results")
        } catch is CancellationError {}
    }

    static func checkMedia(_ local: LocalStore) async throws {
        try FileManager.default.createDirectory(at: Library.media, withIntermediateDirectories: true)
        let photos = try SQL(Library.imported)
        try photos.run("""
            CREATE TABLE timeline_media(id TEXT PRIMARY KEY,kind TEXT,local_time TEXT,path TEXT,
                live_path TEXT,width INTEGER,height INTEGER,duration_ms INTEGER,sha256 TEXT)
            """)
        for (id, kind, file) in [("a", "photo", "a.jpg"), ("b", "video", "b.mov")] {
            try photos.run("INSERT INTO timeline_media VALUES(?,?,'2024-01-02T11:12:00',?,'',640,480,62000,?)",
                           [id, kind, file, Library.hash(id)])
        }
        let root = Library.support.appendingPathComponent("TiMem")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("production"),
                                                withIntermediateDirectories: true)
        let publication = root.appendingPathComponent("production/video.json")
        try Data("[]".utf8).write(to: publication)
        guard let token = MediaMatch.publicationStamp() else { throw LocalFailure("Missing video publication") }
        let frames = try SQL(root.appendingPathComponent("vision.sqlite3"))
        try frames.run("CREATE TABLE frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
        try frames.run("INSERT INTO frames VALUES('a',?,?)", [Library.hash("a"),
            #"{"id":"a","readable":true,"text":"琥珀展览 A17","labels":["museum"]}"#])
        try frames.run("INSERT INTO frames VALUES('b',?,?)", [Library.hash("b"), """
            {"id":"b","passages":[{"kind":"speech","text":"琥珀展览开幕","seconds":13.5,"publication":"\(token)"},
                                  {"kind":"ocr","text":"登船码 Q51","seconds":54.25}]}
            """])
        func search(_ term: String, _ filter: TimelineFilter) async throws -> [Event] {
            try await local.timelineSearch(term, filter: filter, limit: 5, sessions: [])
        }
        let photo = TimelineFilter(category: .photo), video = TimelineFilter(category: .video)
        let still = try await search("琥珀 a17", photo)
        try check(still.map(\.id) == ["media-a"] && still.first?.searchExcerpt?.contains("A17") == true,
                  "Missing legacy OCR excerpt")
        try check(try await search("museum", photo).first?.id == "media-a", "Missing Vision labels")
        try check(try await search("A17", video).isEmpty, "Photo leaked into video results")
        let clip = try await search("琥珀", video)
        try check(clip.first?.mediaMatch?.seconds == 13.5, "Missing speech locator")
        let opened = try await local.original("media-b", fallback: nil, media: clip.first?.mediaMatch)
        try check(opened?.mediaMatch?.seconds == 13.5, "Gallery dropped the video locator on open")
        try FileManager.default.removeItem(at: publication)
        let stale = try await local.original("media-b", fallback: nil, media: clip.first?.mediaMatch)
        try check(stale?.mediaMatch == nil, "Gallery opened a withdrawn transcript")
        try check(try await search("琥珀", video).isEmpty, "Withdrawn speech remained searchable")
        try check(try await search("Q51", video).first?.mediaMatch?.seconds == 54.25, "Missing frame locator")
        try photos.run("UPDATE timeline_media SET sha256='changed' WHERE id='b'")
        try check(try await search("Q51", video).isEmpty, "Stale frame appeared on a replacement video")
        try await local.access("media", enable: false)
        try check(try await search("museum", photo).isEmpty, "Revoked media still searchable")
        try await local.access("media", enable: true)
        try await local.remove("media-a")
        try check(try await search("museum", photo).isEmpty, "Hidden media still searchable")
        print("PASS  gallery OCR, labels, video locators, revocation, replacement and withdrawal")
    }

    static func checkAttachments(_ local: LocalStore) async throws {
        let file = Library.support.appendingPathComponent("lantern-cove.jpg")
        try Data("synthetic attachment".utf8).write(to: file)
        let note = try await local.save("灯笼湾之行", file: file, syncJournal: false)
        let photo = TimelineFilter(category: .photo)
        for term in ["灯笼湾", "lantern-cove"] {
            let matches = try await local.timelineSearch(term, filter: photo, limit: 5, sessions: [])
            try check(matches.filter(photo.acceptsSearch).map(\.id) == [note.id], "Missing journal photo")
        }
        let video = try await local.timelineSearch("lantern-cove", filter: .init(category: .video), limit: 5, sessions: [])
        try check(video.isEmpty, "Photo attachment leaked into video results")
        try await local.remove(note.id)
        print("PASS  attachment names, annotations and media type filters")
    }

    static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LocalFailure("Use Tests/run.sh") }
        let local = LocalStore()
        try await local.access("chat", enable: false)
        try check(await local.hasSearchSources(), "Warmup could not see an eligible original")
        await local.vectors.warm()
        func search(_ term: String, _ filter: TimelineFilter = .init(), limit: Int = 12) async throws -> [Event] {
            try await local.timelineSearch(term, filter: filter, limit: limit, sessions: [])
        }
        let reading = try await search("蓝色方案", .init(category: .session))
        try check(reading.map(\.id) == ["test-session"] && reading.first?.searchMatch?.kind == "摘要"
                  && reading.first?.searchMatch?.citations?.first?.role == "user",
                  "Missing current cited L2 reading through Kristal")
        let turns = try await local.dialogue("test-session")
        try checkCitations()
        try await checkFullPage(local)
        let hasEncoder = ProcessInfo.processInfo.environment["PERSONOS_TEST_ENCODER"] == "1"
        let question = "新版花纹的颜色是怎么确定的"
        func verifyQuoteUnavailable() async throws {
            guard hasEncoder else { return }
            let desktop = try await search(question, .init(category: .session))
            let agent = try await local.linkedItems(scope: .session, query: question, limit: 3)
            try check(desktop.isEmpty && agent.isEmpty, "Unavailable quote still returned through a semantic search")
        }
        if hasEncoder {
            try check(try await local.search(question).isEmpty, "Question must not match literally")
            let related = try await search(question, .init(category: .session))
            let match = related.first?.searchMatch
            try check(related.map(\.id) == ["test-session"] && match?.kind == "引文"
                      && match?.segment.hasPrefix("timem:") == false && match?.citedTurn(in: turns) == 0,
                      "No semantic quote from the current reading")
            let candidates = try await local.linkedItems(scope: .session, query: question, limit: 3)
            try check(candidates.map(\.id) == related.map(\.id) && candidates.first?.text == turns.first?.text,
                      "Agent and desktop did not retrieve the same original quote")
            print("PASS  real local encoder, paraphrase to cited quote shared by desktop and Agent")
        }
        let agent = try await local.linkedItems(scope: .session, query: "蓝色方案", limit: 3)
        try check(agent.first?.id == "test-session" && agent.first?.text == turns.first?.text,
                  "Agent must return the cited original turn, without the generated summary")
        try check(try await local.linkedItems(scope: .note, query: "蓝色方案", limit: 3).isEmpty,
                  "Agent reading crossed the requested scope")
        try check(reading.first?.searchMatch?.citedTurn(in: turns) == 0, "Citation did not resolve to the original turn")
        try check(try await local.search("蓝色方案").isEmpty, "Fixture was a literal match")
        try await local.access("agents", enable: false)
        try await verifyQuoteUnavailable()
        try check(try await local.linkedItems(scope: .session, query: "蓝色方案", limit: 3).isEmpty,
                  "Agent retained access to a paused source")
        try check(try await search("蓝色方案", .init(category: .session)).allSatisfy { $0.searchMatch?.citations == nil },
                  "Revoked L2 result")
        try await local.access("agents", enable: true)
        try await local.remove("test-session")
        try await verifyQuoteUnavailable()
        try check(try await search("蓝色方案").isEmpty, "Removed L2 result")
        print("PASS  Kristal context to current TiMem reading, citation, revocation and removal")
        let exact = try await local.save("报销流程", file: nil)
        let related = try await local.save("出差的费用可以凭发票找财务拿回来。", file: nil)
        let more = try await local.save("山顶 Z17\n" + String(repeating: "云", count: 1500) + "蓝色灯塔 50%_A", file: nil)
        var enhanced = exact
        enhanced.searchExcerpt = "Context evidence"
        let full = OriginalResults.ordered(literal: [exact, more], context: [enhanced, related, related], limit: 2)
        try check(full.map(\.id) == [exact.id, related.id] && full.first?.searchExcerpt == enhanced.searchExcerpt,
                  "A full page hid Kristal's leading related match or discarded evidence")
        for term in ["Z17", "山顶 Z17"] {
            let code = try await search(term, limit: 1)
            try check(code.map(\.id) == [more.id] && code.first?.searchMatch?.raw == true,
                      "An identifier or mixed query bypassed the authorized original context")
        }
        let hits = try await search("报销")
        try check(hits.first?.id == exact.id, "Literal hits must stay first")
        if hasEncoder {
            try check(hits.map(\.id) == [exact.id, related.id], "Missing semantic match or unrelated hit")
        }
        try check(try await search("报销", limit: 1).map(\.id) == [exact.id], "Exceeded the preview limit")
        try check(try await search("报销", .init(category: .web)).isEmpty, "Semantic hit crossed the category filter")
        try check(try await search("#报销").isEmpty, "Expanded a tag")
        try check(try await search("报销 X197").isEmpty, "Dropped an identifier")
        try check(try await local.search("报销").map(\.id) == [exact.id], "Expanded a non-UI read")
        let scattered = try await search("灯塔 z17")
        try check(scattered.map(\.id) == [more.id] && scattered.first?.searchExcerpt?.contains("灯塔") == true,
                  "Failed to match separate terms or show their passage")
        try check(try await search("50%_a").map(\.id) == [more.id], "Lost punctuation or case folding")
        try check(try await search("50%_b").isEmpty, "Pattern characters were treated as wildcards")
        let blocks = try await OriginalPassage.blocks(more.capture!.text, query: "灯塔 z17")
        try check(blocks.first(where: \.focused)?.text.contains("灯塔") == true, "Lost scattered match in original")
        let phrase = try await local.save("灯塔 Z17", file: nil)
        try check(try await search("灯塔 z17").map(\.id) == [phrase.id, more.id], "Lost phrase order or deduplication")
        _ = try await local.save("更新后的天气预报", file: nil, prior: related.capture)
        try check(try await search("报销").map(\.id) == [exact.id], "Stale vector after edit")
        try await local.remove(exact.id)
        try check(try await search("报销").isEmpty, "Stale match after deletion")
        try check(!(await local.allowsExternalAnalysis()), "Search changed the analysis setting")
        print("PASS  exact, multi-term, local semantic, type and tag filters, edits and removal")
        try await checkMedia(local)
        try await checkAttachments(local)
    }
}
