// CLI regression checks. Run with Tests/run.sh in a disposable synthetic library.
import Foundation

@main
enum LocalSmoke {
    private static func check(_ passed: Bool, _ message: String, line: Int = #line) throws {
        if !passed { throw LocalFailure("LocalSmoke.swift (\(line)) \(message)") }
    }

    static func main() async {
        do {
            let root = Bundle.main.executableURL!.deletingLastPathComponent()
            try check(
                root.lastPathComponent.hasPrefix("smoke.")
                    && root.deletingLastPathComponent().lastPathComponent == ".build"
                    && Library.support.path == root.appendingPathComponent("library").path
                    && Library.media.path == root.appendingPathComponent("media").path,
                "Refusing to run outside the isolated test library")
            try migration()
            try await concurrentRefresh()
            try await cancelLongRead()
            try await SyncBusyCheck.run()
            try await childSessions()
            let store = LocalStore()
            try await continuations(store)
            try await notesAndPermissions(store)
            try await chatGPTExport(store)
            try await imageMessages(store)
            try await sessions(store)
            try connectors()
            try await InsightCheck.run()
            try ChronologyCheck.run()
            try PersonalContextCheck.run()
            try await hiConnection()
            try await weChatConnection()
            try await cloudConnections()
            try await agentConnections(store)
            try await media(store)
            try await searchOriginals(store)
            try assistantModels()
            try snapshot()
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func migration() throws {
        let old = try SQL(Library.database)
        try old.run("CREATE TABLE captures(id, channel, kind, url, title, body, source, attachment, created, updated)")
        try old.run("INSERT INTO captures VALUES('before','manual','journal','','T','Before','Notes','legacy.txt',1,2)")
        let file = Library.attachments.appendingPathComponent("legacy.txt")
        try FileManager.default.createDirectory(at: Library.attachments, withIntermediateDirectories: true)
        let failed = Result { try Archive() }
        guard case .failure = failed else { throw LocalFailure("Migrated a missing attachment") }
        try check(try old.run("SELECT * FROM policy WHERE key='archive-v1'").isEmpty, "Marked incomplete migration")
        try Data("file".utf8).write(to: file)
        let a = try Archive()
        guard let imported = try a.get("before"), let blob = Event(imported).url else { throw LocalFailure("Missing migrated item") }
        try check(imported.itemID != nil && imported.text == "Before" && blob != file, "Migration fields")
        try check(try Data(contentsOf: blob) == Data("file".utf8), "Attachment mismatch")
        try check(try old.run("SELECT name FROM sqlite_master WHERE name='originals'").isEmpty, "Second durable archive")
        try a.remove("before")
        try check(try Archive().get("before") == nil, "Reimported deleted legacy item")
        try check(try old.run("SELECT * FROM captures").count == 1 && FileManager.default.fileExists(atPath: file.path),
                  "Legacy rollback data changed")
        print("PASS  migration recovery, SDK attachment, no durable projection or legacy resurrection")
    }

    private static func cancelLongRead() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let job = Task.detached {
            let db = try SQL(Library.database, inMemory: true)
            defer { signal.finish() }
            signal.yield()
            do {
                _ = try db.cancellableRead("""
                    WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<10000000)
                    SELECT sum(i) FROM n
                    """)
                throw LocalFailure("Cancelled scan completed")
            } catch is CancellationError {}
            try db.run("CREATE TABLE writable(id INTEGER)")
            try db.run("WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<5000) INSERT INTO writable SELECT i FROM n")
            return try db.run("SELECT count(*) AS n FROM writable").first?["n"]
        }
        for await _ in started { break }
        try await Task.sleep(for: .milliseconds(20))
        job.cancel()
        try check(try await job.value == "5000", "A cancelled search interrupted the next write")
        print("PASS  interrupt a running SQLite scan and restore the connection for writes")
    }

    private static func concurrentRefresh() async throws {
        let reader = try Archive(), writer = try Archive()
        let note = Capture(id: "busy-check", kind: "journal", url: "", title: "Test", text: "#sample", source: "Notes")
        try writer.save(note, channel: "manual")
        do {
            try writer.db.run("BEGIN IMMEDIATE")
            defer { _ = try? writer.db.run("ROLLBACK") }
            let day = Dates.day(Date(timeIntervalSince1970: note.created))
            let store = LocalStore()
            let window = try await store.timeline(around: day, filter: TimelineFilter(), sessions: [],
                                                  reusing: nil, expanded: nil, anchor: day)
            try check(window.page(for: day)?.events.contains { $0.id == note.id } == true,
                      "Cold timeline could not load under write lock")
        }
        try reader.db.run("PRAGMA busy_timeout=10")
        try writer.db.write {
            try writer.db.run("INSERT INTO policy VALUES('busy-check','off')")
            try check(try reader.get(note.id)?.text == note.text, "Unable to refresh TEMP index under write lock")
            try check(try reader.allowed("busy-check"), "Read uncommitted policy")
            do {
                try reader.remove(note.id)
                throw LocalFailure("Removal bypassed the writer lock")
            } catch let failure as LocalFailure where failure.databaseBusy {}
            try writer.db.run("DELETE FROM policy WHERE key='busy-check'")
        }
        try check(try Archive().get(note.id)?.text == note.text, "Blocked removal reached the archive")
        try writer.remove(note.id)
        try check(try reader.get(note.id) == nil, "Stale item after concurrent removal")

        var attempts = 0
        let value = try await SQL.retryRead {
            attempts += 1
            if attempts == 1 { throw LocalFailure("busy", databaseBusy: true) }
            return 42
        }
        try check(attempts == 2 && value == 42, "Read was not retried")
        do {
            try await SQL.retryRead {
                attempts += 1
                throw LocalFailure("invalid")
            }
            throw LocalFailure("Swallowed a permanent error")
        } catch let failure as LocalFailure where failure.message == "invalid" {}
        try check(attempts == 3, "Permanent error retried")
        print("PASS  concurrent index refresh, write exclusion and bounded read recovery")
    }

    private static func childSessions() async throws {
        let home = Library.support.appendingPathComponent("origin-fixture").resolvingSymlinksInPath()
        let dir = home.appendingPathComponent(LocalAgent.codex.directory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let visible = """
            {"type":"session_meta","timestamp":"2026-01-02T03:04:05Z","payload":{"id":"fork","forked_from_id":"parent","thread_source":"user"}}
            {"type":"event_msg","timestamp":"2026-01-02T03:04:06Z","payload":{"type":"user_message","message":"question"}}
            {"type":"event_msg","timestamp":"2026-01-02T03:04:07Z","payload":{"type":"agent_message","message":"answer"}}
            """
        let child = dir.appendingPathComponent("rollout-worker.jsonl")
        let fork = dir.appendingPathComponent("rollout-fork.jsonl")
        let review = dir.appendingPathComponent("rollout-review.jsonl")
        try Data(visible.utf8).write(to: fork)
        let worker = #"{"type":"session_meta","payload":{"id":"worker","source":{"subagent":{"thread_spawn":{}}}}}"#
        try Data((worker + "\n" + visible).utf8).write(to: child)
        try Data(visible.utf8).write(to: review)
        let db = try SQL(home.appendingPathComponent(".codex/state_5.sqlite"))
        try db.run("CREATE TABLE threads(id,rollout_path,created_at,title,thread_source,source)")
        try db.run("INSERT INTO threads VALUES('review',?,1700000000,'','guardian_review','vscode')", [review.path])
        let otherChild = dir.appendingPathComponent("rollout-nested.jsonl")
        try Data((worker + "\n" + visible).utf8).write(to: otherChild)
        try db.run("INSERT INTO threads VALUES('worker',?,1700000000,'',NULL,'vscode')", [otherChild.path])
        let index = SessionIndex()
        for _ in 0..<2 {
            let scan = try await index.scan(home: home)
            try check(scan.events.compactMap { $0.session?.id } == ["fork"] && scan.unavailable == 0,
                      "Internal task entered timeline or user fork was hidden")
        }
        try check(try SessionText.readLog(child, from: .codex) == nil, "Inherited child replay was imported")
        let session = try SessionText.readLog(fork, from: .codex)
        try check(session?.turns?.map(\.role) == ["user", "assistant"] && session?.turns?.last?.at != nil,
                  "User session lost roles or time")
        print("PASS  ignored Codex children and review tasks, retained user fork and speaker timestamps")
    }

    private static func continuations(_ store: LocalStore) async throws {
        let home = Library.support.appendingPathComponent("return-fixture").resolvingSymlinksInPath()
        let directory = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("rollout-return.jsonl")
        let first = """
            {"type":"session_meta","timestamp":"2026-01-31T12:00:00Z","payload":{"id":"return","timestamp":"2026-01-31T12:00:00Z","source":"vscode","thread_source":"user"}}
            {"type":"response_item","timestamp":"2026-01-31T12:02:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"a winter walk"}]}}
            {"type":"response_item","timestamp":"2026-01-31T12:04:00Z","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"try the forest"}]}}
            """
        let next = """

            {"type":"response_item","timestamp":"2026-01-31T16:03:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>only</environment_context>"}]}}
            {"type":"response_item","timestamp":"2026-01-31T16:08:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"tomorrow too"}]}}
            {"type":"response_item","timestamp":"2026-02-01T01:00:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"and the beach"}]}}
            {"type":"response_item","timestamp":"2026-02-02T02:00:00Z","payload":{"type":"function_call_output","output":"not-an-activity"}}
            """
        try Data(first.utf8).write(to: file)
        let index = SessionIndex()
        let initial = try await index.scan(home: home)
        guard let root = initial.events.first, let entry = root.session else { throw LocalFailure("Missing session root") }
        let preview = try await SessionReader(entry).conversation()
        try check(preview.map(\.role) == ["user", "assistant"] && preview.last?.text == "try the forest",
                  "Conversation view lost message boundaries")
        guard let version1 = try SessionText.readLog(file, from: .codex) else { throw LocalFailure("No original") }
        try await store.saveSession(version1)
        let original = try await store.one(root.id)
        try Data((first + next).utf8).write(to: file)
        let newer = try await index.scan(home: home)
        let readOnly = TimelineIndex(days: [], sessions: newer.events)
        try check(readOnly.days == ["2026-02-01","2026-01-31"] &&
                  readOnly.sessions["2026-02"]?.first?.clock == "00:08" && readOnly.sessions["2026-02"]?.count == 1,
                  "Activity timing or duplicate read-only session")
        guard let revised = try SessionText.readLog(file, from: .codex) else { throw LocalFailure("No revision") }
        try await store.saveSession(revised)
        try await store.saveSession(revised)
        let found = try await store.search("tomorrow too")
        try check(found.count == 1 && found.first?.capture?.itemID == original?.capture?.itemID, "Resume created a second Item")
        let timeline = try await store.timeline(around: "2026-02-01", filter: TimelineFilter(), sessions: [],
                                               reusing: nil, expanded: nil, anchor: nil)
        let merged = try await store.timelineSearch("tomorrow too", filter: .init(category: .session),
                                                    limit: 12, sessions: newer.events)
        try check(merged.map(\.id) == [root.id], "Search duplicated a saved session and its preview")
        let row = timeline.page(for: "2026-02-01")?.byDay["2026-02-01"]
        try check(row?.count == 1 && row?.first?.id == root.id && row?.first?.clock == "00:08"
            && row?.first?.timeSource == "继续会话" && !timeline.keys.contains("2026-02-02"),
            "Stored and read-only continuation diverged")
        let preferred = try await store.original(root.id, fallback: root)
        try check(preferred?.capture != nil && preferred?.session == nil, "Stale preview masked the saved conversation")
        try await store.remove(root.id)
        try check(try await store.original(root.id, fallback: root) == nil, "Deleted conversation reopened from a stale preview")
        let removed = try await store.timeline(around: "2026-02-01", filter: TimelineFilter(), sessions: [],
                                              reusing: nil, expanded: nil, anchor: nil)
        try check(!removed.keys.contains("2026-02-01"), "Deleted conversation left activity behind")
        print("PASS  AgentsView read, resumed conversation across months, time zone, duplicate import, shared ID, deletion")
    }

    private static func notesAndPermissions(_ store: LocalStore) async throws {
        let note = try await store.save("First draft\n草稿", file: nil)
        let edited = try await store.save("冬日记录\nAster's Walk", file: nil, prior: note.capture)
        try check(edited.id == note.id && edited.title == "冬日记录", "Edit changed identity or title")
        try check(try await store.search("aster's").map(\.id) == [note.id], "Quoted case-insensitive search")
        try check(try await store.search("草稿").isEmpty, "Stale draft remains searchable")
        try check(try await LocalStore().one(note.id)?.capture?.text == edited.capture?.text, "Reopen failed")

        let archive = try Archive()
        try check(note.capture?.itemID != nil && edited.capture?.itemVersion == 2 &&
                  edited.capture?.itemID == note.capture?.itemID, "Edited note lost its original")
        try check(try archive.get(note.id, browserOnly: true) == nil, "Browser read a private journal")
        let clip = Capture(
            id: "clip-01", kind: "web", url: "https://example.invalid/a",
            title: "Fixture", text: "明天的展览", source: "Browser")
        try archive.save(clip, channel: "browser")
        try check(try await store.one(clip.id)?.title == clip.title, "Other process write did not invalidate the reader")
        try await store.access("browser", enable: false)
        let write = Result { try archive.save(clip, channel: "browser") }
        guard case .failure(let denial) = write, denial is LocalFailure else {
            throw LocalFailure("Paused browser still accepted a write")
        }
        try check(try await store.search("展览").first?.id == clip.id, "Pausing erased an existing clip")

        try await store.access("chat", enable: false)
        try check(try await store.search("冬日").first?.id == note.id, "Revocation hid owner's notes")
        try await store.access("chat", enable: true)
        try await store.remove(note.id)
        try check(try await store.one(note.id) == nil, "Removed entry is still present")
        try check(
            try await store.accessLog().contains { $0["channel"] == "chat" && $0["action"] == "暂停" },
            "Revocation missing from audit")
        let file = Library.support.appendingPathComponent("fixture.jpg")
        try Data("synthetic".utf8).write(to: file)
        let attached = try await store.save("Photo note", file: file)
        let revised = try await store.save("Keep text", file: nil, prior: attached.capture, removeAttachment: true)
        try check(revised.path.isEmpty && FileManager.default.fileExists(atPath: file.path), "Removing a single attachment")
        try await store.remove(revised.id)
        let updated = try await store.annotate(clip.id, title: "Art", note: "Exhibit")
        try check(updated.capture?.text == clip.text && updated.capture?.url == clip.url && updated.capture?.note == "Exhibit",
                  "Editing a clip must preserve its original")
        print("PASS  journal, search, restart, browser isolation, external analysis revocation and audit")
    }

    private static func runImport(_ choice: ImportChoice, _ url: URL, into store: LocalStore) async throws -> Int {
        let batch = try await ImportPlan.prepare(choice, [url], store: store)
        if batch.total == 0 { return 0 }
        let result = try await batch.commit(store: store)
        try check(result.failed == 0, "Import failed: " + result.issue)
        return result.added + result.updated
    }

    private static func chatGPTExport(_ store: LocalStore) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("conversations.json")
        let record = """
            [{"conversation_id":"00000000-0000-4000-8000-000000000010","current_node":"end","create_time":1700000000,"mapping":{
             "q":{"message":{"author":{"role":"user"},"create_time":1700000001,"content":{"content_type":"text","parts":["紫薯面包"]}}},
             "old":{"parent":"q","message":{"author":{"role":"assistant"},"content":{"content_type":"text","parts":["old branch"]}}},
             "a":{"parent":"q","message":{"author":{"role":"assistant"},"create_time":1700000002,"content":{"content_type":"text","parts":["API_KEY=hidden-fixture"]}}},
             "end":{"parent":"a","message":{"author":{"role":"assistant"},"create_time":1700000003,"content":{"content_type":"text","parts":["烤好了"]}}}
            }}]
            """
        try record.write(to: path, atomically: true, encoding: .utf8)
        _ = try await runImport(.chatgpt, folder, into: store)
        let initial = try await store.search("紫薯面包")
        guard initial.count == 1, let clip = initial.first?.capture else { throw LocalFailure("Missing exported conversation") }
        try check(clip.text == "我\n紫薯面包\n\nChatGPT\n烤好了" && clip.occurred == 1700000000 &&
                  clip.url.hasPrefix("https://chatgpt.com/c/") && clip.source == "ChatGPT", "Bad export content or time")
        let revision = try KristalArchive().currentRevision()
        let dialogue = try await store.dialogue(clip.id)
        try check(dialogue.map(\.role) == ["user", "assistant"] && dialogue.last?.at == 1700000003 &&
                  dialogue.last?.text == "烤好了", "Imported conversation lost its speakers or timestamps")
        try check(try KristalArchive().currentRevision() == revision, "Reading a conversation changed the archive")
        try await store.access("agents", enable: false)
        let paused = try? await runImport(.chatgpt, folder, into: store)
        try await store.access("agents", enable: true)
        try check(paused == nil, "Paused ChatGPT import")
        print("PASS  ChatGPT export, role attribution, source time, filtering and pause")
    }

    private static func imageMessages(_ store: LocalStore) async throws {
        let file = Library.support.appendingPathComponent("rollout-images.jsonl")
        let log = """
            {"type":"session_meta","timestamp":"2026-02-24T11:33:33Z","payload":{"thread_source":"user","id":"photos","source":"vscode"}}
            """ + "\n" + [
                ##"{"type":"response_item","timestamp":"2026-02-24T11:33:34Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# Files mentioned by the user:\n\n## img.png: /tmp/img.png\nImage attachment: true\n\n## My request:\n看下布局"},{"type":"input_text","text":"<image name=[Image #1] path=\"/tmp/img.png\">"},{"type":"input_image","image_url":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="},{"type":"input_text","text":"</image>"}]}}"##,
                ##"{"type":"response_item","timestamp":"2026-02-24T11:33:35Z","payload":{"type":"message","role":"user","content":[{"type":"input_image","image_url":"https://example.invalid/x"},{"type":"input_image","image_url":"data:image/png;base64,YQ=="}]}}"##,
            ].joined(separator: "\n")
        try log.write(to: file, atomically: true, encoding: .utf8)
        guard let capture = try SessionText.readLog(file, from: .codex) else { throw LocalFailure("No photo messages") }
        try check(capture.title == "看下布局" && capture.text == "我\n看下布局\n[图片]\n\n我\n[2 张图片]",
                  "Image tags, paths or missing images in searchable context")
        let entry = LocalSession(agent: .codex, file: file, id: "photos", title: "", started: nil, origin: "")
        let reader = SessionReader(entry)
        let live = try await reader.conversation()
        try check(live.count == 2 && live[0].caption == "看下布局" && live[0].imageCount == 1 &&
                  live[0].images?.first?.hasPrefix("data:image/jpeg;base64,") == true &&
                  live[1].caption.isEmpty && live[1].imageCount == 2 && live[1].images?.isEmpty == true,
                  "Missing image preview or read an unavailable URL")
        let raw = try JSONEncoder().encode(live)
        try check(!String(decoding: raw, as: UTF8.self).contains("base64"), "Preview data leaked into archive")
        try await store.saveSession(capture)
        let fromStore = try await store.dialogue(capture.id)
        try check(fromStore.map(\.imageCount) == [1, 2] && fromStore[0].images == nil,
                  "Missing archived image metadata")
        let enhanced = try await reader.supplement(fromStore)
        try check(enhanced[0].images?.count == 1, "Cannot match local preview to saved dialogue")
        try check(try await store.search("/tmp/img.png").isEmpty, "Indexed temporary image paths")
        print("PASS  Codex image metadata, on-demand thumbnail and archive privacy")
    }

    private static func sessions(_ store: LocalStore) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic.jsonl")
        let text = """
            {"type":"session_meta","timestamp":"2020-02-02T05:30:00Z","payload":{"id":"fixture"}}
            {"type":"response_item","timestamp":"2020-02-02T05:30:02Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"茶叶笔记"}]}}
            {"type":"event_msg","payload":{"type":"user_message","message":"茶叶笔记"}}
            {"type":"response_item","payload":{"type":"function_call_output","output":"hidden-fixture"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"API_KEY=hidden-fixture"}}
            """
        let updated = text + "\n" + #"{"type":"event_msg","timestamp":"2020-02-02T05:30:05Z","payload":{"type":"agent_message","message":"试试乌龙茶"}}"#
        try updated.write(to: file, atomically: true, encoding: .utf8)
        _ = try await runImport(.log(.codex), file, into: store)
        let matches = try await store.search("茶叶笔记")
        try check(matches.count == 1 && matches[0].day == "2020-02-02", "Duplicate or misdated session")
        try check(try await store.events(month: matches[0].date).contains { $0.id == matches[0].id }, "Original month query")
        try check(matches[0].clock == "13:30", "Session did not use source timezone")
        try check(matches[0].capture?.text == "我\n茶叶笔记\n\nCodex\n试试乌龙茶", "Mirror or tool data leaked")
        _ = try await store.annotate(matches[0].id, title: "Drinks", note: "Taste")
        let claude = FileManager.default.temporaryDirectory.appendingPathComponent("claude.jsonl")
        let messages = """
            {"type":"user","sessionId":"fixture","message":{"role":"user","content":"午后茶点"}}
            {"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden-fixture"},{"type":"text","text":"杏仁酥"}]}}
            {"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"hidden-fixture"}]}}
            """
        try messages.write(to: claude, atomically: true, encoding: .utf8)
        _ = try await runImport(.log(.claude), claude, into: store)
        let answer = try await store.search("杏仁酥")
        try check(answer.count == 1 && answer[0].id != matches[0].id, "Providers shared a session ID")
        try check(!answer[0].dated, "File modification or import time became session time")
        let origin = #"{"type":"session_meta","timestamp":"2024-07-01T08:00:00Z","payload":{"id":"fixture","timestamp":"2020-02-01T15:01:00Z"}}"#
        let corrected = origin + "\n" + updated.split(separator: "\n").dropFirst().joined(separator: "\n")
        try corrected.write(to: file, atomically: true, encoding: .utf8)
        _ = try await runImport(.log(.codex), file, into: store)
        let revised = try await store.one(matches[0].id)
        try check(revised?.day == "2020-02-01" && revised?.clock == "23:01" &&
                  revised?.title == "Drinks" && revised?.capture?.note == "Taste",
                  "Correction of session start lost local edits or reused file time")
        try check(try await store.search("hidden-fixture").isEmpty, "Internal data was indexed")
        try await store.access("agents", enable: false)
        let paused = try? await runImport(.log(.codex), file, into: store)
        try check(paused == nil, "Agent pause did not block import")
        print("PASS  session identity, deduplication, source pause and text-only import")
    }

    @MainActor private static func browseLocalSession(_ item: Event) async throws {
        let model = PersonModel()
        model.selected = item.date
        model.showSessions(true)
        for _ in 0..<200 where model.checkingSessions || model.fetching { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.timelineRecords.byDay[item.day]?.contains(where: { $0.id == item.id }) == true,
                  "Session missing from folded timeline")
        model.open(item.id)
        for _ in 0..<200 where model.detail == nil { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.detail?.session?.id == item.session?.id && model.detail?.capture == nil, "Preview route failed")
        model.showSessions(false)
        try check(model.detail == nil && model.found.isEmpty && model.sessionPreviews.isEmpty && model.previewAgents.isEmpty,
                  "Disabling session preview left visible results")
        model.endSearch()
        print("PASS  read-only session visibility and dismissal on opt-out")
    }

    @MainActor private static func cloudConnections() async throws {
        let apps = CloudApp.catalog
        guard let gmail = apps.first(where: { $0.slug == "gmail" }) else { throw LocalFailure("Missing Gmail") }
        let suite = "CloudTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let cloud = CloudConnections(defaults: prefs, removeLogin: { _ in }, perform: { app, action, _, saved in
            saved()
            if app.direct != nil { throw LocalFailure("Missing tools") }
            switch action {
            case .connect: return CloudReply(pending: true)
            case .check: return CloudReply(connected: true)
            case .preview: return CloudReply(connected: true, lines: ["Example"])
            }
        })
        func finish() async throws {
            for _ in 0..<100 where cloud.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
            try check(cloud.busy == nil, "Cloud request stuck")
        }
        cloud.request(gmail, .preview)
        try check(cloud.busy == nil, "Preview without a connection")
        cloud.request(gmail, .connect)
        try check(cloud.authorizing, "Browser authentication should survive an automatic lock")
        try await finish()
        try check(!cloud.authorizing, "Authorization outlived the browser request")
        try check(cloud.pending == ["gmail"] && cloud.connected.isEmpty, "Pending is not connected")
        cloud.request(gmail, .check)
        try await finish()
        try check(cloud.connected == ["gmail"], "Missing verified Gmail connection")
        try check(CloudConnections(defaults: prefs).connected == ["gmail"], "Lost verified connection")
        var sample: [String] = []
        cloud.request(gmail, .preview, show: { sample = $0 })
        try await finish()
        try check(sample == ["Example"], "Preview not shown")
        cloud.forget(gmail)
        try check(CloudConnections(defaults: prefs).connected.isEmpty, "Removed account came back")
        guard let app = apps.first(where: { $0.direct != nil }) else { throw LocalFailure("No direct partner") }
        cloud.request(app, .connect)
        try await finish()
        try check(CloudConnections(defaults: prefs).logins == ["composio", app.direct!] && cloud.connected.isEmpty,
                  "Can't clear login after failed connection")
        try await cloudUpgrade(apps, prefs: prefs)
        print("PASS  cloud authorization, preview and local removal")
    }

    @MainActor private static func cloudUpgrade(_ apps: [CloudApp], prefs: UserDefaults) async throws {
        guard let jira = apps.first(where: { $0.slug == "jira" }),
              let wiki = apps.first(where: { $0.slug == "confluence" }),
              let list = apps.first(where: { $0.slug == "todoist" })
        else { throw LocalFailure("Missing direct connectors") }
        let key = "cloud." + Library.hash(Library.support.path)
        prefs.set(["jira", "confluence", "todoist", "notion", "gmail"], forKey: key)
        prefs.set(["composio", "mcp.notion.com"], forKey: key + ".logins")
        var removed: [String] = []
        var refuse = true
        let state = CloudConnections(defaults: prefs, removeLogin: { removed.append($0 ?? "composio") }) {
            app, action, _, saved in
            if action == .connect {
                guard app.direct != nil, !refuse else { throw LocalFailure("Declined") }
                saved()
            }
            return CloudReply(connected: true)
        }
        func finish() async throws {
            for _ in 0..<100 where state.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
            try check(state.busy == nil, "Cloud migration stuck")
        }
        try check(state.legacy == ["jira", "confluence", "todoist"], "Lost previous hosted apps")
        state.request(jira, .connect)
        try await finish()
        try check(!state.issue.isEmpty && state.route(jira).direct == nil, "Failed switch discarded account")
        refuse = false
        state.request(jira, .connect)
        try await finish()
        let saved = CloudConnections(defaults: prefs)
        try check(saved.route(jira).direct != nil && saved.route(wiki).direct == nil, "Shared login changed both routes")
        state.request(wiki, .connect)
        try await finish()
        state.forget(jira)
        try check(removed.isEmpty && state.connected.contains("confluence"), "Shared login revoked too early")
        state.signOut()
        try check(state.connected == ["notion", "confluence"] && state.route(list).direct != nil,
                  "Hosted logout removed direct apps or retained hosted accounts")
        state.forget(wiki)
        try check(removed == ["composio", "mcp.atlassian.com"] && state.connected == ["notion"],
                  "Last direct login was not cleared")
        print("PASS  legacy hosted accounts, failed switch, shared login and logout")
    }

    @MainActor private static func weChatConnection() async throws {
        final class LocalVault: WeChatVault {
            var saved: Data?
            func read() -> Data? { saved }
            func replace(_ data: Data) { saved = data }
            func remove() { saved = nil }
        }
        let server = Process(), pipe = Pipe()
        server.executableURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python")
        server.arguments = ["-IB", "Tests/test_wechat_sync.py", "serve"]
        server.standardOutput = pipe
        try server.run()
        defer { if server.isRunning { server.terminate() } }
        let text = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw LocalFailure("Missing test server")
        }
        let vault = LocalVault(), source = SourceDirectory(source: .wechat)
        let link = HiConnector(.wechat, vault: vault)
        let badPort = await link.checkWeFlow(port: 80)
        try check(badPort.issue != nil && badPort.available != true, "Invalid WeFlow port accepted")
        let probe = await link.checkWeFlow(port: port)
        try check(probe.available == true && vault.saved == nil && !link.connected, "Probe changed connection")
        await link.linkWeChat(WeChatSettings(port: port, token: "not-a-credential"))
        try check(!link.connected && vault.saved == nil && !link.issue.isEmpty, "Invalid credential sent")
        let config = WeChatSettings(port: port, token: "wfi_" + String(repeating: "a", count: 43))
        await link.linkWeChat(config)
        try check(link.connected && link.paused && !link.running && link.report.chats == 3 && link.issue.isEmpty,
                  "WeChat connection failed " + link.issue)
        let list = try source.load()
        try check(try list.count == 3 && WeChatMessage.page("", chat: nil, before: nil).isEmpty, "Premature read")
        let group = list.first { $0.kind == "2" }!
        try source.set(.excluded, for: group)
        try source.setScope(.service, enabled: false, settings: source.scopes()!)
        link.pauseWeChat(false)
        for _ in 0..<180 where link.report.busy != false || link.running {
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(link.report.lastSuccess != nil && !link.paused && link.issue.isEmpty, "WeChat sync failed " + link.issue)
        let recent = try WeChatMessage.page("", chat: nil, before: nil)
        try check(recent.count == 2 && recent.first?.body == "第二条" && recent.first?.sender == "我", "Wrong WeChat scope")
        try check(try WeChatMessage.page("第一", chat: nil, before: recent.first).first?.body == "第一条", "WeChat search failed")
        try check(try WeChatMessage.page("", chat: group, before: nil).isEmpty, "Excluded WeChat group")
        link.pauseWeChat(true)
        let restarted = HiConnector(.wechat, vault: vault)
        restarted.start()
        try check(restarted.paused && !restarted.running && restarted.report.port == port, "WeChat resumed after pause")
        try check(try source.load().first { $0.kind == "2" }?.mode == .excluded, "Lost WeChat exclusion")
        restarted.disconnect()
        try check(!restarted.connected && vault.saved == nil, "WeChat sign-out left a credential")
        print("PASS  WeChat local connection, scope, reader, restart and sign-out")
    }

    @MainActor private static func hiConnection() async throws {
        let fm = FileManager.default
        let bin = Library.agentHome.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let cli = bin.appendingPathComponent("hi")
        let code = #"""
        #!/bin/sh
        case "$1" in
          search:me) echo '{"xhsContactId":"example"}' ;;
          im:recent-chats)
            if [ "$4" = "--end-pos" ]; then echo '{"success":true,"result":[]}'
            else echo '{"success":true,"result":[{"id":"chat","name":"Sample","pos":"5","chatType":2}]}'
            fi ;;
          im:messages)
            if [ "$8" = "--end-seq" ]; then echo '{"success":true,"result":[]}'
            else echo '{"success":true,"result":[{"id":"msg","seq":"51","chatId":"chat","type":1,"creatorContactId":"example","abbrevContent":"Demo","sendTime":1780000000000}]}'
            fi ;;
          *) exit 1 ;;
        esac
        """#
        try Data(code.utf8).write(to: cli)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let hi = HiConnector()
        hi.start()
        try check(!hi.connected, "Hi enabled without a connection")
        hi.schedule()
        for _ in 0..<200 {
            if hi.report.messages != nil || !hi.issue.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(hi.connected && hi.report.messages == 1 && hi.report.chats == 1, "Hi read failed: " + hi.issue)
        try check(hi.report.lastSuccess != nil, "Missing Hi completion time")
        let token = Library.support.appendingPathComponent("Hi/connected")
        let account = try String(contentsOf: token, encoding: .utf8)
        let directory = SourceDirectory(source: .hi)
        guard let group = try directory.load().first else { throw LocalFailure("Missing Hi group") }
        try directory.set(.excluded, for: group)
        guard let scopes = try directory.scopes() else { throw LocalFailure("Missing scopes") }
        try check(scopes.enabled == [.direct, .groups], "Default scope should not include apps")
        try directory.setScope(.groups, enabled: false, settings: scopes)
        try check(try directory.load().isEmpty, "Disabled group leaked")
        try directory.setScope(.groups, enabled: true, settings: scopes)
        try check(try directory.load().first?.mode == .excluded, "Lost group exclusion on resume")
        hi.disconnect()
        try check(!hi.connected && !fm.fileExists(atPath: token.path), "Did not stop Hi")
        try check(fm.fileExists(atPath: Library.support.appendingPathComponent("Hi/\(account)/Kristal/kristal.db").path),
                  "Disconnect removed local Hi messages")
        print("PASS  Hi explicit connection, isolated library, summary and disconnect")
    }

    @MainActor private static func connectors() throws {
        let model = PersonModel()
        model.openMemoryInsights()
        model.deepLink(URL(string: "personos://chat")!)
        try check(model.actionPanel == .closed, "Retired URL opened a panel")
        model.deepLink(URL(string: "personos://search")!)
        try check(model.page == .memory && model.memoryTab == .insights && model.actionPanel == .search, "Link replaced the active page")
        model.actionPanel = .closed
        model.open("knowledge:example")
        try check(model.page == .memory && model.memoryTab == .knowledge && model.knowledge.targetCard == "example",
                  "Card citations must open the knowledge view in memory")
        for original in [Perspective.idea, .change, .cognition, .profile] {
            var item = MemoryEntry(original)
            item.latest.pending = "仅作解释"
            let data = try JSONEncoder().encode(item)
            let decoded = try JSONDecoder().decode(MemoryEntry.self, from: data)
            try check(decoded.category == original && decoded.category.tab == (original == .profile ? .profile : .cognition), "Lost old memory group")
        }
        model.deepLink(URL(string: "personos://health")!)
        try check(model.page == .sources && model.requestedConnector == .health, "Health must open its connector")
        let imports = ImportChoice.general + ImportChoice.conversations + ImportChoice.documents
        try check(Connector.Filter.hardware.items(matching: "").isEmpty, "Hardware cannot request access")
        let paused = ["agents": false, "browser": true, "files": false, "media": true]
        try check(!Connector.agent(.claude).enabled(paused) && Connector.browser.enabled(paused) &&
                  imports.compactMap(\.channel).allSatisfy { paused[$0] == false }, "Shared permissions")
        print("PASS  link routing, legacy memory groups and shared permissions")
    }

    private static func agentConnections(_ store: LocalStore) async throws {
        let home = Library.agentHome
        let fm = FileManager.default
        let directory = home.appendingPathComponent(LocalAgent.codex.directory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let initial = """
            {"type":"session_meta","payload":{"id":"sync-demo"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"pinecone-sync"}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":"pinecone-sync"}}
            """
        let original = directory.appendingPathComponent("rollout-demo.jsonl")
        try Data(initial.utf8).write(to: original)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("auth.jsonl"))
        try fm.createSymbolicLink(at: directory.appendingPathComponent("rollout-link.jsonl"), withDestinationURL: original)
        let old = home.appendingPathComponent(".codex/archived_sessions/rollout-archived.jsonl")
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = """
            {"type":"session_meta","timestamp":"2024-02-03T13:10:00Z","payload":{"id":"archived","timestamp":"2024-02-02T12:01:00Z"}}
            {"type":"event_msg","payload":{"message":"only-on-open","type":"user_message"}}
            """
        try Data(raw.utf8).write(to: old)
        let catalog = SessionIndex()
        let report = try await catalog.scan(home: home)
        let archived = report.events.first { $0.session?.id == "archived" }
        try check(archived?.day == "2024-02-02" && archived?.clock == "20:01", "Archive date or payload precedence")
        try check(archived?.capture == nil && archived?.subtitle == "" && archived?.media == false, "Preview loaded body")
        guard let archived, let originalSession = archived.session else { throw LocalFailure("Missing local session") }
        let messages = try await SessionReader(originalSession).conversation()
        try check(messages.count == 1 && messages.first?.text == "only-on-open" &&
                  messages.first?.role == "user", "Read-only view exposed a log envelope")
        try check(try await store.search("only-on-open").isEmpty, "Read-only session leaked into local archive")
        print("PASS  session metadata, archive, source time, message view and isolation")
        try check(try await store.activeAgents().isEmpty, "Unexpected opt-in")
        try await store.access("agents", enable: true)
        try await browseLocalSession(archived)
        try check(try await store.activeAgents().isEmpty, "Index browsing opted in to sync")
        let files = LocalAgent.codex.discover(home: home).files
        guard files.count == 1, let first = files.first else { throw LocalFailure("Symlink or unrelated file accepted") }
        let captures = try first.captures(from: .codex)
        let blocked = try? await store.commitAgentFile(first, captures: captures, for: .codex)
        try check(blocked == nil, "Disconnected agent wrote to archive")
        try await store.access(LocalAgent.codex.key, enable: true)
        let saved = try await store.commitAgentFile(first, captures: captures, for: .codex)
        try check(saved == 1, "Missing session")
        try check(try await LocalStore().pendingFiles(files, for: .codex).isEmpty, "Checkpoint lost after restart")
        let append = initial + "\n" + #"{"type":"event_msg","payload":{"type":"agent_message","message":"oakleaf-sync"}}"#
        try Data(append.utf8).write(to: original)
        let pending = try await store.pendingFiles(LocalAgent.codex.discover(home: home).files,for:.codex)
        try check(pending.count == 1, "Append not detected")
        let file = pending[0]
        let entries = try file.captures(from: .codex)
        try check(entries.count == 1 && entries[0].text.components(separatedBy:"pinecone-sync").count == 2, "Duplicate user message")
        try await store.access("agents",enable:false)
        let paused = try? await store.commitAgentFile(file,captures:entries,for:.codex)
        try check(paused == nil,"Pause raced with import")
        try await store.access("agents",enable:true)
        _ = try await store.commitAgentFile(file,captures:entries,for:.codex)
        try check(try await store.search("oakleaf-sync").count == 1,"Missing update")
        try await store.remove(entries[0].id)
        let restored = try await store.commitAgentFile(file,captures:entries,for:.codex)
        try check(restored == 0, "Explicitly removed entry came back")
        try Data("{".utf8).write(to:original)
        let invalid = try? file.captures(from:.codex)
        try check(invalid == nil,"Incomplete log accepted")
        try await store.access(LocalAgent.codex.key, enable: false)
        try await store.access("agents",enable:false)
        print("PASS  agent opt-in, deduplication, resume, pause, malformed logs, deletion and symlinks")
    }

    private static func media(_ store: LocalStore) async throws {
        let db = try SQL(Library.imported)
        try db.run(
            """
            CREATE TABLE timeline_media (
            id TEXT PRIMARY KEY, kind TEXT, local_time TEXT, path TEXT,
            live_path TEXT, width INTEGER, height INTEGER, duration_ms INTEGER)
            """)
        for (id, kind, stamp) in [
            ("a", "photo", "2024-01-31T23:59:59"),
            ("b", "photo", "2024-02-01T00:00:00"),
            ("c", "photo", "2024-02-29T08:15:00"),
            ("d", "video", "2024-02-29T23:59:59"),
            ("e", "video", "2024-03-01T00:00:00"),
        ] {
            let path = id + (kind == "video" ? ".mov" : ".jpg")
            try db.run(
                "INSERT INTO timeline_media VALUES(?,?,?,?,?,640,480,62000)",
                [id, kind, stamp, path, id == "c" ? "c.mov" : ""])
        }
        let date = Dates.sql.date(from: "2024-02-29T12:00:00")!
        func window(_ kind: PersonOSTestApp.Category, live: Bool = false, previous: TimelineWindow? = nil) async throws -> TimelineWindow {
            try await store.timeline(around: "2024-02-29", filter: TimelineFilter(category: kind, liveOnly: live),
                                     sessions: [], reusing: previous, expanded: nil, anchor: nil)
        }
        let pictures = try await window(.photo)
        try check(pictures.keys == ["2024-02-29", "2024-02-01", "2024-01-31"] &&
                  pictures.pages["2024-01"]?.events.map(\.id) == ["media-a"], "Missing previous month")
        let unchanged = try await window(.photo, previous: pictures)
        try check(unchanged.sameContent(as: pictures), "Unchanged unlock rebuilt the timeline")
        let external = try SQL(Library.database)
        try external.run("INSERT INTO media_edits VALUES('b','Edited elsewhere','',0)")
        let changed = try await window(.photo, previous: pictures)
        try check(changed.pages["2024-02"]?.events.last?.title == "Edited elsewhere",
                  "Cross-connection edit missed on unlock")
        try external.run("DELETE FROM media_edits WHERE media_id='b'")
        try db.run("UPDATE timeline_media SET path='new.jpg' WHERE id='b'")
        let imported = try await window(.photo, previous: changed)
        try check(imported.pages["2024-02"]?.events.last?.path == "new.jpg", "Edited photo index reused")
        try db.run("UPDATE timeline_media SET path='b.jpg' WHERE id='b'")
        let paired = try await window(.photo, live: true, previous: pictures)
        try check(paired.keys == ["2024-02-29"] && paired.pages["2024-02"]?.events.map(\.id) == ["media-c"],
                  "Live Photo index reused an unfiltered month")
        let movies = try await window(.video)
        try check(movies.keys == ["2024-03-01", "2024-02-29"] &&
                  movies.pages["2024-02"]?.events.map(\.id) == ["media-d"], "Missing next month")
        let month = try await store.events(month: date).filter(\.media)
        try check(month.map(\.id) == ["media-d", "media-c", "media-b"], "Month boundaries or order")
        let day = month.filter { $0.day == Dates.day(date) }
        try check(
            day.map(\.clock) == ["23:59", "08:15"] && day[0].isMovie && day[1].live == "c.mov",
            "Leap-day grouping, video, or Live Photo")
        try check(try await store.search("iPhone", limit: 1, category: .photo, liveOnly: true).first?.id == "media-c",
                  "Type and live filters must run before limiting")
        try check(try await store.search("iPhone", limit: 1, category: .video).first?.id == "media-e",
                  "Video search scope")
        let activePhotos = try await window(.photo)
        try await store.access("media", enable: false)
        try check(try await window(.photo, previous: activePhotos).keys.isEmpty, "Revoked photo dates in feed")
        try check(try await store.events(month: date).filter(\.media).isEmpty, "Paused media in timeline")
        try check(try await store.search("视频").filter(\.media).isEmpty, "Paused media in search")
        try check(try await store.one("media-d") == nil, "Paused media visible by ID")
        try await store.access("media", enable: true)
        try check(try await store.one("media-c")?.kind == .photo, "Media access not restored")
        _ = try await store.annotate("media-c", title: "Aster", note: "Evening")
        try check(try await LocalStore().one("media-c")?.title == "Aster", "Lost local edit on reopen")
        try check(try await store.search("Evening", category: .photo).first?.id == "media-c", "Lost media note")
        let edited = try await window(.photo)
        try await store.remove("media-c")
        let hidden = try await window(.photo, previous: edited)
        try check(!hidden.keys.contains("2024-02-29") && hidden.pages["2024-02"]?.events.count == 1,
                  "Hidden photo survived timeline reuse")
        try check(try await LocalStore().one("media-c") == nil, "Removed media reopened")
        try check(try await store.search("Aster", category: .photo).isEmpty, "Removed media in search")
        try check(try await store.events(month: date).filter(\.media).map(\.id) == ["media-d", "media-b"], "Removed media in month")
        try check(try db.run("SELECT path FROM timeline_media WHERE id='c'").first?["path"] == "c.jpg", "Source changed")
        print("PASS  month boundaries, leap-day order, Live Photos, video and media revocation")
    }

    private static func searchOriginals(_ store: LocalStore) async throws {
        try await store.access("chat", enable: false)
        let text = "海边路线\n" + String(repeating: "💡e\u{301}月", count: 799) +
            "灯塔 Z17 #海岸\n" + String(repeating: "晴天\n", count: 1500)
        let note = try await store.save(text, file: nil, syncJournal: false)
        let hits = try await store.timelineSearch("灯塔 z17", filter: .init(category: .journal), limit: 12, sessions: [])
        try check(hits.map(\.id) == [note.id] && hits.first?.searchExcerpt?.contains("灯塔 Z17") == true,
                  "Deep match missing from snippet")
        let filtered = try await store.timelineSearch("灯塔", filter: .init(category: .web), limit: 12, sessions: [])
        try check(!filtered.contains { $0.id == note.id }, "Category leak")
        let tagged = try await store.timelineSearch("#海岸", filter: .init(), limit: 1, sessions: [])
        try check(tagged.first?.id == note.id, "Tag match lost")
        try check(try await store.original(note.id, fallback: nil)?.capture?.text == text, "Truncated original")
        let sections = try await OriginalPassage.blocks(text, query: "灯塔 z17")
        let focused = sections.filter(\.focused)
        try check(sections.map(\.text).joined() == text && focused.count == 1 &&
                  focused.first?.text.contains("灯塔 Z17") == true, "Original or search focus lost during chunking")
        try await store.remove(note.id)
        try check(try await store.original(note.id, fallback: nil) == nil, "Removed result still readable")
        try check(!(await store.allowsExternalAnalysis()), "Search changed analysis settings")
        try await store.access("chat", enable: true)
        print("PASS  offline search, body excerpt, type, tag, full original and deletion")
    }

    @MainActor
    private static func assistantModels() throws {
        let sample = """
        {"providers":{"vendor":{"api":"openai-completions","baseUrl":"https://example.invalid/v1","models":[{"id":"c"}]}}}
        """
        let models = try PAModel.catalog(Data(sample.utf8))
        let insecure = sample.replacingOccurrences(of:"https://",with:"http://")
        try check((try? PAModel.catalog(Data(insecure.utf8))) == nil, "Insecure service accepted")
        let model = models[0]
        let moved = try PAModel.catalog(Data(sample.replacingOccurrences(of:"example.invalid",with:"moved.invalid").utf8))
        try check(moved[0].historyID != model.historyID, "Endpoint changes must isolate context")
        let config = """
        {"provider":{"local":{"npm":"@ai-sdk/anthropic","options":{"baseURL":"https://example.invalid/v1"},
          "models":{"m":{"limit":{"context":80000,"output":8192}}}}},"model":"local/m"}
        """
        let auth = #"{"local":{"type":"api","key":"test-only"}}"#
        let imported = try PAModel.catalog(OpenCodeCatalog.convert(Data(config.utf8),auth:Data(auth.utf8)))
        let prepared = try imported[0].openCodeModel()
        try check(imported.count == 1 && imported[0].contextWindow == 80000 &&
                  prepared["base"] as? String == "https://example.invalid" && (prepared["headers"] as? [String:String])?["x-api-key"] == "test-only",
                  "OpenCode import lost credentials or duplicated the API version")
        let loop = Library.support.appendingPathComponent("pico-loop.jsonl")
        let selfLog = """
        {"type":"session_meta","payload":{"id":"one","cwd":"\(Library.support.path)/Pico/test/work"}}
        {"type":"event_msg","payload":{"type":"user_message","message":"No echo"}}
        """
        try Data(selfLog.utf8).write(to:loop)
        try check(try SessionText.readLog(loop,from:.codex) == nil,"Pico echoed via agent sync")
        print("PASS  model import, endpoint isolation and session exclusion")
    }

    private static func snapshot() throws {
        let date = Dates.sql.date(from: "2024-02-29T12:00:00")!
        let times = [-13, -1, -2, -3, -4, 12].map { date.addingTimeInterval(Double($0 * 3600)) }
        let day = WidgetDay(date: date, dates: times)
        try check(day.count == 4 && day.hourly[11] == 1, "Included yesterday or tomorrow")
        let encoded = try JSONEncoder().encode(day)
        let fields = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        try check(Set(fields.keys) == ["day", "hourly"], "Widget may only publish anonymous counts")
        print("PASS  aggregate-only widget snapshot and local day")
    }
}
