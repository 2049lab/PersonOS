// CLI regression checks. Run with Tests/run.sh in a disposable synthetic library.
import Foundation

@main
enum LocalSmoke {
    static func check(_ passed: Bool, _ message: String, file: String = #fileID, line: Int = #line) throws {
        if !passed { throw LocalFailure("\(file) (\(line)) \(message)") }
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
            // macOS can shorten a physical temporary path only after it exists.
            // Resolve each synthetic home consistently before comparing source paths.
            for name in ["origin-fixture", "return-fixture", "fixture"] {
                try FileManager.default.createDirectory(at: Library.support.appendingPathComponent(name),
                                                        withIntermediateDirectories: true)
            }
            try migration()
            try await concurrentRefresh()
            try await cancelLongRead()
            try await SyncBusyCheck.run()
            try await childSessions()
            let store = LocalStore()
            try await continuations(store)
            try await notesAndPermissions(store)
            try await originalReader(store)
            try await chatGPTExport(store)
            try await imageMessages(store)
            try await sessions(store)
            try connectors()
            try await InsightCheck.run()
            try ChronologyCheck.run()
            try PersonalContextCheck.run()
            try await HubChecks.run()
            #if PERSONOS_INTERNAL_HUB
            try await hiConnection()
            try await internalWorkers()
            #else
            try unavailableConnections()
            #endif
            try await weChatConnection()
            try await cloudConnections()
            try await agentConnections(store)
            try calendarNavigation()
            try await media(store)
            try await searchOriginals(store)
            try await assistantModels(store)
            if let port = ProcessInfo.processInfo.environment["PICO_TEST_PORT"] {
                try await picoProviderTest(store, port: port)
            }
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
        let native = try AgentsView.read(file, from: .codex)
        try check(native?.first?.turns.count == 2, "Native AgentsView result not used")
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

    private static func originalReader(_ store: LocalStore) async throws {
        let text = "海边\n" + String(repeating: "💡e\u{301}月", count: 799) + "BlueWhale" + String(repeating: "晴天\n", count: 1500)
        let saved = try await store.save(text, file: nil)
        let matches = try await store.timelineSearch("bluewhale", filter: TimelineFilter(), limit: 2, sessions: [])
        try check(matches.first?.id == saved.id && matches.first?.searchExcerpt?.contains("BlueWhale") == true,
                  "A hit beyond the summary was invisible in search results")
        let sections = try await OriginalPassage.blocks(text, query: "bluewhale")
        let matchesBySection = sections.filter(\.focused)
        try check(sections.count > 2 && sections.map(\.text).joined() == text, "Original was lost while chunking")
        try check(matchesBySection.count == 1 && matchesBySection.first?.text.contains("BlueWhale") == true,
                  "Search focus straddled a reader boundary")
        try await store.remove(saved.id)
        print("PASS  long original match, exact text reassembly and Unicode-safe focus")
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
        let lines = [SessionTurn(role: "user", text: "一段话\n\nChatGPT\n仍是引用", at: nil),
                     SessionTurn(role: "user", text: "再问一次", at: nil),
                     SessionTurn(role: "assistant", text: "好的", at: nil)]
        let thread = Capture(id: "web-dialogue", kind: "conversation", url: "https://example.invalid/chat",
                             title: "Conversation", text: AgentsView.transcript(lines, speaker: "ChatGPT"),
                             source: "ChatGPT", turns: lines)
        try archive.save(thread, channel: "browser")
        let saved = try await store.dialogue(thread.id)
        try check(saved.map(\.role) == lines.map(\.role) && saved.map(\.text) == lines.map(\.text),
                  "Web transcript lost boundaries around a quoted speaker")
        try archive.remove(thread.id)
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
        _ = try await store.annotate(clip.id, title: "Food", note: "Bread")
        _ = try await runImport(.chatgpt, folder, into: store)
        let again = try await store.search("紫薯面包")
        try check(again.count == 1 && again.first?.capture?.note == "Bread" && again.first?.title == "Food", "Lost local edits")
        try await store.access("agents", enable: false)
        let paused = try? await runImport(.chatgpt, folder, into: store)
        try await store.access("agents", enable: true)
        try check(paused == nil, "Paused ChatGPT import")
        print("PASS  ChatGPT export, role attribution, source time, filtering, pause and reimport")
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
        try check(live[0].caption == "看下布局" && live[0].imageCount == 1 &&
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
        let quoted = #"""
        有类似这种 \
        \<image name=[Image #1] path="/tmp/codex-clipboard-aaaa.png">\
        \</image> 在会话里
        """#
        let example = CodexPrompt.clean(SessionTurn(role: "user", text: quoted, at: nil))
        try check(example.text == "有类似这种 「图片标记」 在会话里" && example.imageCount == nil, "Fictitious attachment")
        let pair = #"<image name=[Image #1] path="/tmp/a.png">"# + "\n</image>"
        let code = "```xml\n" + pair + "\n" + quoted + "\n```"
        for role in ["user", "assistant"] {
            let input = role == "user" ? code : pair
            let cleaned = CodexPrompt.clean(SessionTurn(role: role, text: input, at: nil))
            try check(cleaned.text == input && cleaned.imageCount == nil, "Code or assistant answer changed")
        }
        let old = Capture(id: "old-codex", kind: "conversation", url: "", title: "Old", text: "我\n草稿\n" + pair,
                          source: "Codex", turns: [SessionTurn(role: "user", text: "草稿\n" + pair, at: 1700000000)])
        try await store.saveSession(old)
        let oldTurn = try await store.dialogue(old.id)
        try check(oldTurn[0].caption == "草稿" && oldTurn[0].imageCount == 1, "Missing legacy placeholder")
        let updated = try await store.annotate(old.id, title: "Renamed", note: "Review")
        try check(updated.capture?.text == "我\n草稿\n[图片]", "Old wrapper shown after annotation")
        try check(try await store.search("/tmp/a.png").isEmpty, "Indexed temporary image paths")
        print("PASS  Codex image metadata, on-demand thumbnail, quoted example and legacy search")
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
        try text.write(to: file, atomically: true, encoding: .utf8)
        _ = try await runImport(.log(.codex), file, into: store)
        let updated = text + "\n" + #"{"type":"event_msg","timestamp":"2020-02-02T05:30:05Z","payload":{"type":"agent_message","message":"试试乌龙茶"}}"#
        try updated.write(to: file, atomically: true, encoding: .utf8)
        _ = try await runImport(.log(.codex), file, into: store)
        let matches = try await store.search("茶叶笔记")
        try check(matches.count == 1 && matches[0].day == "2020-02-02", "Duplicate or misdated session")
        try check(try await store.events(month: matches[0].date).contains { $0.id == matches[0].id }, "Original month query")
        try check(matches[0].clock == "13:30", "Session did not use source timezone")
        try check(matches[0].capture?.text == "我\n茶叶笔记\n\nCodex\n试试乌龙茶", "Mirror or tool data leaked")
        _ = try await store.annotate(matches[0].id, title: "Drinks", note: "Taste")
        _ = try await runImport(.log(.codex), file, into: store)
        let renamed = try await store.one(matches[0].id)
        try check(renamed?.title == "Drinks" && renamed?.capture?.note == "Taste", "Sync erased a local edit")
        let wrapperFile = FileManager.default.temporaryDirectory.appendingPathComponent("wrapper.jsonl")
        let wrapped =
            ##"{"type":"event_msg","payload":{"type":"user_message","message":"# Files mentioned by the user:\n\n## example.png: /tmp/example.png\n\n## My request:\n日落的照片"}} "##
        try wrapped.write(to: wrapperFile, atomically: true, encoding: .utf8)
        _ = try await runImport(.log(.codex), wrapperFile, into: store)
        let match = try await store.search("日落的照片").first
        try check(
            match?.title == "日落的照片" && match?.capture?.text.contains("example.png") == true,
            "Attachment wrapper became the conversation title")
        guard let match else { throw LocalFailure("Missing attachment conversation") }
        let wrappedLines = try await store.dialogue(match.id)
        try check(wrappedLines.first?.text == "日落的照片\n[文件：example.png]",
                  "Conversation showed the Codex file wrapper")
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
        try check(revised?.day == "2020-02-01" && revised?.clock == "23:01" && revised?.title == "Drinks",
                  "Correction of session start lost local edits or reused file time")
        try check(try await store.search("hidden-fixture").isEmpty, "Internal data was indexed")
        try await store.access("agents", enable: false)
        let paused = try? await runImport(.log(.codex), file, into: store)
        try check(paused == nil, "Agent pause did not block import")
        print("PASS  session identity, deduplication, source pause and text-only import")
    }

    @MainActor
    private static func calendarNavigation() throws {
        for year in 2023...2028 {
            for month in 1...12 {
                let date = Dates.cal.date(from: DateComponents(year: year, month: month, day: 1))!
                let grid = MonthGrid(date)
                let actual = grid.slots.compactMap { $0 }
                let days = Dates.cal.range(of: .day, in: .month, for: date)!
                try check((4...6).contains(grid.weeks) && grid.slots.count == 7 * grid.weeks, "Partial week")
                try check(actual.map { Dates.cal.component(.day, from: $0) } == Array(days), "Dates repeated or omitted")
                for (offset, value) in grid.slots.enumerated() {
                    guard let value else { continue }
                    try check((Dates.cal.component(.weekday, from: value) + 5) % 7 == offset % 7, "Wrong weekday")
                }
            }
        }
        let model = PersonModel()
        try check(Dates.cal.isDateInToday(model.selected), "List must start today")
        let day = Dates.sql.date(from: "2024-02-29T12:00:00")!
        model.selected = day
        model.choose(day)
        try check(model.selected == day && model.dateJump == 1, "Selecting the same day must jump back")
        var photo = Event(DBRow(values: ["id": "p1", "kind": "photo", "local_time": "2024-02-29T05:00:00"]))
        model.timeline = TimelineWindow([photo])
        try check(model.timelineRecords.activity["2024-02-29"]?.peak == 1, "Missing first record")
        model.category = .photo
        model.liveOnly = true
        try check(!model.accepts(photo), "Stale live filter")
        photo.live = "demo.mov"
        model.timeline = TimelineWindow([photo])
        try check(model.timelineRecords.activity["2024-02-29"]?.periods[5].total == 1, "Stale paired image")
        model.category = .video
        try check(!model.accepts(photo), "Type change left stale peaks")
        model.category = .all
        try check(model.timelineRecords.events.count == 1, "Failed to clear filter")
        model.timeline = .empty
        try check(model.timelineRecords.byDay.isEmpty, "Old records visible after removal")
        model.route(.memory)
        model.query = "sample"
        model.compose()
        try check(model.page == .timeline && model.query.isEmpty &&
                  model.composeFocus > 0 && model.selected == day, "Inline record target")
        print("PASS  month grid 2023–2028, selected date and inline recording")
    }

    @MainActor private static func browseLocalSession(_ item: Event) async throws {
        let model = PersonModel()
        model.selected = item.date
        model.showSessions(true)
        for _ in 0..<200 where model.checkingSessions || model.fetching { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.timelineRecords.byDay[item.day]?.contains(where: { $0.id == item.id }) == true,
                  "Session missing from folded timeline")
        try check(model.expandedDay == nil && model.detail == nil, "Discovery opened a session")
        try check(model.previewAgents.contains(.codex) && model.agents.connected.isEmpty,
                  "Read-only Codex preview should be visible without sync")
        model.browseSessions()
        for _ in 0..<200 where model.finding { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.found.contains(where: { $0.id == item.id }), "Session missing from browse all")
        model.open(item.id)
        for _ in 0..<200 where model.detail == nil { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.detail?.session?.id == item.session?.id && model.detail?.capture == nil, "Preview route failed")
        model.showSessions(false)
        try check(model.detail == nil && model.found.isEmpty && model.sessionPreviews.isEmpty && model.previewAgents.isEmpty,
                  "Disabling session preview left visible results")
        model.endSearch()
        print("PASS  read-only session visibility, browse, open and dismiss on opt-out")
    }

    @MainActor private static func cloudConnections() async throws {
        let apps = CloudApp.catalog
        try check(Set(apps.map(\.slug)).count == apps.count, "Duplicate account metadata")
        guard let gmail = apps.first(where: { $0.slug == "gmail" }),
              let sayver = apps.first(where: { $0.slug == "sayver" }),
              let login = sayver.direct
        else { throw LocalFailure("Missing existing account metadata") }
        for term in ["Gmail", "谷歌 邮箱", "Slack", "Sayver", "GitHub", "Composio", "网盘"] {
            try check(Connector.Filter.apps.items(matching: term).isEmpty &&
                      Connector.Filter.all.items(matching: term).isEmpty, "Cloud candidate in catalog: " + term)
        }
        let suite = "CloudTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let key = "cloud." + Library.hash(Library.support.path)
        let clean = CloudConnections(defaults: prefs)
        try check(clean.managedApps.isEmpty && clean.unusedLogins.isEmpty, "New install has cloud accounts")
        prefs.set(["gmail"], forKey: key + ".pending")
        prefs.set(["composio", login], forKey: key + ".logins")
        var removed: [String] = []
        var calls = 0
        let cloud = CloudConnections(defaults: prefs, removeLogin: { removed.append($0 ?? "composio") }) {
            _, action, _, _ in
            calls += 1
            switch action {
            case .check: return CloudReply(connected: true)
            case .preview: return CloudReply(connected: true, lines: ["Example"])
            }
        }
        func finish() async throws {
            for _ in 0..<100 where cloud.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
            try check(cloud.busy == nil, "Cloud request stuck")
        }
        try check(cloud.managedApps == [gmail] && cloud.unusedLogins == [login], "Wrong accounts for management")
        cloud.request(sayver, .check)
        cloud.request(gmail, .preview)
        try check(cloud.busy == nil && calls == 0, "Started a new account or previewed a pending account")
        cloud.signOut(login)
        try check(removed == [login] && cloud.unusedLogins.isEmpty, "Cannot clear unused login")
        cloud.request(gmail, .check)
        try await finish()
        try check(cloud.connected == ["gmail"] && cloud.pending.isEmpty, "Lost verified account")
        try check(CloudConnections(defaults: prefs).connected == ["gmail"], "Lost verified connection")
        var sample: [String] = []
        cloud.request(gmail, .preview, show: { sample = $0 })
        try await finish()
        try check(sample == ["Example"], "Existing preview unavailable")
        cloud.forget(gmail)
        cloud.request(gmail, .check)
        cloud.request(gmail, .preview)
        try check(calls == 2 && cloud.busy == nil && CloudConnections(defaults: prefs).managedApps.isEmpty,
                  "Removed account came back")
        prefs.set(["gmail"], forKey: key + ".pending")
        let waiting = CloudConnections(defaults: prefs)
        waiting.forget(gmail)
        try check(CloudConnections(defaults: prefs).pending.isEmpty, "Cannot remove pending authorization")
        try await cloudUpgrade(apps, prefs: prefs)
        print("PASS  no cloud candidates, existing accounts only, verification and revocation")
    }

    @MainActor private static func cloudUpgrade(_ apps: [CloudApp], prefs: UserDefaults) async throws {
        guard let jira = apps.first(where: { $0.slug == "jira" }),
              let wiki = apps.first(where: { $0.slug == "confluence" }),
              let list = apps.first(where: { $0.slug == "todoist" })
        else { throw LocalFailure("Missing saved account metadata") }
        let key = "cloud." + Library.hash(Library.support.path)
        prefs.set(["direct/jira", "direct/confluence", "todoist", "notion", "gmail"], forKey: key)
        prefs.set(["composio", "mcp.notion.com", "mcp.atlassian.com"], forKey: key + ".logins")
        var removed: [String] = []
        let state = CloudConnections(defaults: prefs, removeLogin: { removed.append($0 ?? "composio") }) {
            app, action, selection, _ in
            if action == .preview {
                if app.direct == nil { return CloudReply(connected: true, lines: ["Hosted"]) }
                if selection == "two" { return CloudReply(connected: true, lines: ["Second"]) }
                return CloudReply(connected: true, options: [
                    CloudOption(id: "one", name: "One"), CloudOption(id: "two", name: "Two")
                ])
            }
            return CloudReply(connected: true)
        }
        func finish() async throws {
            for _ in 0..<100 where state.busy != nil { try await Task.sleep(for: .milliseconds(5)) }
            try check(state.busy == nil, "Cloud migration stuck")
        }
        try check(state.legacy == ["todoist"] && state.managedApps.count == 5, "Lost previous hosted apps")
        var lines: [String] = []
        state.request(list, .preview, show: { lines = $0 })
        try await finish()
        try check(lines == ["Hosted"], "Hosted preview lost")
        state.signOut("mcp.atlassian.com")
        try check(removed.isEmpty, "Shared login treated as unused")
        var options: [CloudOption] = []
        state.request(jira, .preview, choose: { options = $0 })
        try await finish()
        try check(options.count == 2, "Site choice omitted")
        state.request(jira, .preview, selection: "two", show: { lines = $0 })
        try await finish()
        try check(lines == ["Second"], "Site preference lost")
        state.forget(jira)
        try check(removed.isEmpty && state.connected.contains("confluence"), "Shared login revoked too early")
        state.signOut()
        try check(state.connected == ["notion", "confluence"] && state.route(list).direct != nil,
                  "Hosted logout removed direct apps or retained hosted accounts")
        state.forget(wiki)
        try check(removed == ["composio", "mcp.atlassian.com"] && state.connected == ["notion"],
                  "Last direct login was not cleared")
        print("PASS  legacy hosted accounts, site picker, shared login and logout")
    }

    @MainActor private static func installWorker(_ source: WorkerSource) async throws -> HubEntry {
        let hub = HubStore.shared
        await hub.start()?.value
        let folder = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("fixtures")
        let fixtures = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard let zip = fixtures.first(where: { $0.lastPathComponent.hasPrefix(source.packageID + "-") }),
              let preview = await hub.local(zip), preview.package.id == source.packageID, preview.canInstall else {
            throw LocalFailure("Missing local worker preview: " + hub.issue)
        }
        await hub.install(preview)
        guard let installed = hub.entries.first(where: { $0.package.id == source.packageID && $0.installed }),
              let script = source.worker, script != source.bundledWorker, script == HubStore.worker(source.packageID)
        else { throw LocalFailure("Local worker not active: " + hub.issue) }
        return installed
    }

    #if PERSONOS_INTERNAL_HUB
    @MainActor private static func internalWorkers() async throws {
        // Keep the intentionally modified preferences from hiConnection() separate.
        // Its synthetic CLI remains installed for this fresh-library test.
        for source in [WorkerSource.hi, .redoc] {
            let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: source.folder, to: archive)
            let link = LibraryConnector(source)
            link.start()
            let installed = try await installWorker(source)
            link.refreshDirectory()
            try check(!link.connected && !link.running, "Installing a worker granted it access")
            link.schedule()
            for _ in 0..<240 where link.running { try await Task.sleep(for: .milliseconds(50)) }
            try check(link.connected && link.report.updated != nil && link.issue.isEmpty,
                      "Installed worker did not complete a sync: " + link.issue)
            let directory = SourceDirectory(source: source)
            let database = try directory.database(directory.account())
            link.schedule(refresh: true)
            await HubStore.shared.remove(installed)
            try check(!link.connected && !link.running && !link.refreshRequested &&
                      !FileManager.default.fileExists(atPath: source.token.path) &&
                      FileManager.default.fileExists(atPath: database.path) && source.worker == source.bundledWorker,
                      "Removing an installed worker lost saved data or left a live connection")
        }
        print("PASS  installed account workers, independent sync, cancellation, bundled fallback")
    }
    #endif

    @MainActor private static func weChatConnection() async throws {
        final class LocalVault: WeChatVault {
            var saved: Data?
            var reads = 0
            func read() -> Data? { reads += 1; return saved }
            func replace(_ data: Data) { saved = data }
            func remove() { saved = nil }
        }
        let server = Process(), pipe = Pipe()
        server.executableURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python")
        server.arguments = ["-IB", "Hub/connectors/weflow/tests/test_wechat_sync.py", "serve"]
        server.standardOutput = pipe
        try server.run()
        defer { if server.isRunning { server.terminate() } }
        let text = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw LocalFailure("Missing test server")
        }
        let vault = LocalVault(), source = SourceDirectory(source: .wechat)
        let link = LibraryConnector(.wechat, vault: vault)
        let badPort = await link.checkWeFlow(port: 80)
        try check(badPort.issue != nil && badPort.available != true, "Invalid WeFlow port accepted")
        let probe = await link.checkWeFlow(port: port)
        try check(probe.available == true && vault.saved == nil && !link.connected, "Probe changed connection")
        await link.linkWeChat(WeChatSettings(port: port, token: "not-a-credential"))
        try check(!link.connected && vault.saved == nil && link.issue.contains("复制凭据"), "Invalid credential sent")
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
        // A pre-market bundled connection has no package binding.
        let root = WorkerSource.wechat.folder
        try FileManager.default.removeItem(at: root.appendingPathComponent("worker-grant"))
        let restarted = LibraryConnector(.wechat, vault: vault)
        restarted.start()
        try check(restarted.paused && !restarted.needsReconnect && !restarted.running && restarted.report.port == port,
                  "WeChat resumed after pause or rejected an older bundled authorization")
        restarted.disconnect()
        try check(!restarted.connected && vault.saved == nil, "WeChat sign-out left a credential")
        await restarted.linkWeChat(config)
        try check(try source.load().first { $0.kind == "2" }?.mode == .excluded, "Lost WeChat exclusion")
        print("PASS  WeChat local connection, scope, pause, reader, sign-out, restart and WeFlow pagination")
        let oldPin = try source.account()
        let entry = try await installWorker(.wechat)
        try check(!restarted.connected && !restarted.running && vault.saved == nil,
                  "Replacing WeFlow retained the previous authorization")

        // An old token must not grant access to an externally installed worker on startup or wake.
        let reads = vault.reads
        vault.saved = try JSONEncoder().encode(config)
        try Data(oldPin.utf8).write(to: WorkerSource.wechat.token)
        try Data(oldPin.utf8).write(to: root.appendingPathComponent("enabled"))
        let stale = LibraryConnector(.wechat, vault: vault)
        stale.start()
        stale.pauseWeChat(false)
        stale.refreshDirectory()
        stale.schedule(refresh: true)
        try check(stale.connected && stale.paused && stale.needsReconnect && !stale.running && vault.reads == reads,
                  "An installed worker inherited legacy credentials")
        stale.disconnect()
        await restarted.linkWeChat(config)
        try check(restarted.connected && restarted.paused, "Installed worker failed to connect: " + restarted.issue)
        let installed = LibraryConnector(.wechat, vault: vault)
        installed.start()
        try check(installed.connected && !installed.needsReconnect && installed.paused,
                  "A valid installed-worker grant did not survive restart")
        installed.pauseWeChat(false)
        try check(installed.running, "Could not enable installed worker")
        await HubStore.shared.remove(entry)
        try check(!installed.connected && !installed.running && !installed.refreshRequested && vault.saved == nil &&
                  !FileManager.default.fileExists(atPath: WorkerSource.wechat.token.path) &&
                  !FileManager.default.fileExists(atPath: root.appendingPathComponent("enabled").path) &&
                  WorkerSource.wechat.worker == WorkerSource.wechat.bundledWorker &&
                  FileManager.default.fileExists(atPath: source.database(oldPin).path),
                  "Removing WeFlow did not revoke the running account or preserve local records")
        print("PASS  WeFlow ZIP overrides bundled worker, explicit authorization, restart, withdrawal and fallback")
    }

    @MainActor private static func optionalCatalog(_ source: WorkerSource, _ item: Connector) throws {
        let id = source.packageID
        let digest = Library.hash("fixture " + id)
        let runtime = HubRuntime(type: "python-worker-v1", extensions: nil, files: nil)
        let package = HubPackage(id: id, name: source.rawValue, version: "1.0.0", platforms: ["macos"],
                                 permissions: [], sources: [id], collection: [], capabilities: [], runtime: runtime)
        func entry(_ isDefault: Bool, installed: Bool = false) -> HubEntry {
            let market = HubSource(id: "fixture", name: "Example", address: "", isDefault: isDefault, issue: "")
            return HubEntry(id: "fixture/" + id, package: package, source: market, installed: installed,
                            bundled: isDefault, canInstall: !installed, updateAvailable: false, reason: "",
                            digest: digest, isLocal: false, installedDigest: installed ? digest : nil,
                            installedVersion: nil, installedExtensions: nil, active: false, status: "")
        }
        let stale = entry(true)
        try check(stale.destination == nil && !stale.matchesMarket(item.name) &&
                  HubBrowser().listing([stale], query: item.name).groups.isEmpty,
                  "A stale default catalog advertised a private connector")
        let offered = entry(false)
        let market = HubBrowser(sourceID: offered.source.id).listing([offered], query: item.name)
        try check(market.groups.values.joined().contains(offered) && offered.destination == nil,
                  "A selected market must allow installation without opening native settings")
        try check(entry(false, installed: true).destination == nil,
                  "An installed flag without a verified worker opened settings")
    }

    @MainActor private static func unavailableConnections() throws {
        for (source, item) in [(WorkerSource.hi, Connector.hi), (.redoc, .redoc)] {
            let link = LibraryConnector(source)
            try check(source.worker == nil && !Connector.all.contains(item), "Unexpected optional worker")
            try optionalCatalog(source, item)
            link.schedule(refresh: true)
            try check(!link.running && !link.connected, "Started an unavailable worker")

            // Simulate switching from a local build with a connected account to a public build.
            try FileManager.default.createDirectory(at: source.folder, withIntermediateDirectories: true)
            let original = source.folder.appendingPathComponent("retained")
            try Data("saved".utf8).write(to: original)
            try Data(String(repeating: "a", count: 64).utf8).write(to: source.token)
            link.start()
            link.schedule()
            link.refreshDirectory()
            try check(link.connected && link.paused && !link.running && !link.refreshRequested,
                      "Scheduled a missing worker on restart or refresh")
            try check(Connector.all.contains(item), "Cannot revoke an existing connection")
            link.disconnect()
            try check(!link.connected && !Connector.all.contains(item), "Disconnected source remains available")
            try check(try Data(contentsOf: original) == Data("saved".utf8), "Lost local data after disconnect")
        }
        print("PASS  uninstalled workers stay inactive and old connections remain revocable")
    }

    @MainActor private static func connectors() throws {
        try check(SectionID(rawValue: "聊天") == nil && SectionID(storedTitle: "采集来源") == .sources,
                  "The action panel should not be a page")
        let model = PersonModel()
        try check(model.page == .timeline && model.actionPanel == .closed, "Unexpected initial workspace")
        model.openMemoryInsights()
        model.deepLink(URL(string: "personos://chat")!)
        try check(model.actionPanel == .closed, "Retired URL opened a panel")
        model.deepLink(URL(string: "personos://search")!)
        try check(model.page == .memory && model.memoryTab == .insights && model.actionPanel == .search, "Link replaced the active page")
        model.actionPanel = .closed
        try check(model.page == .memory && model.memoryTab == .insights && model.actionPanel == .closed, "Collapse changed the page")
        model.open("knowledge:example")
        try check(model.page == .memory && model.memoryTab == .knowledge && model.knowledge.targetCard == "example",
                  "Card citations must open the knowledge view in memory")
        try check(SectionID(storedTitle: "知识库") == .memory && SectionID(rawValue: "知识库") == nil &&
                  SectionID(storedTitle: "洞察") == .memory && SectionID(rawValue: "洞察") == nil &&
                  SectionID(storedTitle: "使用与授权") == .access &&
                  SectionID.allCases == [.timeline, .memory, .sources, .access, .audit, .settings] &&
                  MemoryTab.sections.map(\.title) == ["项目与目标","画像","知识"], "Memory and knowledge navigation")
        for original in [Perspective.idea, .change, .cognition, .profile] {
            var item = MemoryEntry(original)
            item.latest.pending = "仅作解释"
            let data = try JSONEncoder().encode(item)
            let decoded = try JSONDecoder().decode(MemoryEntry.self, from: data)
            try check(decoded.category == original && decoded.category.tab == (original == .profile ? .profile : .cognition), "Lost old memory group")
        }
        model.deepLink(URL(string: "personos://health")!)
        try check(model.page == .sources && model.requestedConnector == .health, "Health must open its connector")
        let catalog = Connector.all
        try check(Set(catalog).count == catalog.count, "Repeated connector")
        #if PERSONOS_INTERNAL_HUB
        let optional: [Connector] = [.hi, .redoc]
        #else
        let optional: [Connector] = []
        #endif
        let local: [Connector] = [.wechat, .browser, .folder, .health, .appActivity, .applePlanner] + optional
        let connections = LocalAgent.allCases.map(Connector.agent) + local
        try check(Set(catalog) == Set(connections), "One-time imports, hardware or shortcuts in connector catalog")
        try check(LocalAgent.allCases.allSatisfy { catalog.contains(.agent($0)) }, "Missing local Agent")
        let imports = ImportChoice.general + ImportChoice.conversations + ImportChoice.documents
        // The scheduled task feed is gated by a Hub install and a dedicated folder grant.
        try check(imports.count == Set(imports).count && ImportFormat.allCases.allSatisfy {
            imports.contains(.format($0)) == ($0 != .taskFeed)
        }, "Duplicated, missing or market-only import choices")
        try check(SectionID(storedTitle: "智能硬件") == .sources && SectionID(rawValue: "智能硬件") == nil,
                  "Hardware must live inside connectors")
        let native = HubBrowser().listing([], query: "")
        try check(Set(native.standalone) == Set(local) && native.agents == LocalAgent.allCases.map(Connector.agent),
                  "Native fallback must preserve existing connections without a catalog")
        let organizer = HubBrowser(category: .organize, installedOnly: true)
        try check(organizer.listing([], query: "提醒事项").standalone == [.applePlanner] &&
                  organizer.listing([], query: "Apple Calendar").standalone == [.applePlanner] &&
                  organizer.listing([], query: "iCloud Reminders").standalone == [.applePlanner],
                  "Missing native calendar and reminder settings without a catalog")
        try check(HubBrowser(category: .devices, installedOnly: true).listing([], query: "").isEmpty,
                  "Upcoming hardware surfaced as an installed connection")
        let apps = Connector.Filter.apps
        let groups = AppCategory.allCases.map { apps.items(matching: "", category: $0) }
        try check(groups.allSatisfy { !$0.isEmpty } && groups.flatMap { $0 }.count == local.count &&
                  Set(groups.flatMap { $0 }) == Set(apps.items(matching: "")), "Missing or repeated applications")
        try check(apps.items(matching: "Apple 健康", category: .lifestyle) == [.health] &&
                  apps.items(matching: "HealthKit") == [.health] && Connector.health.channel == nil, "Apple Health connector")
        try check(apps.items(matching: "微信", category: .communication) == [.wechat] &&
                  apps.items(matching: "WeFlow 群聊") == [.wechat] && Connector.wechat.name == "WeFlow" &&
                  apps.items(matching: "TraceMemo").isEmpty, "Missing WeChat")
        try check(apps.items(matching: "Hi 群聊", category: .communication).contains(.hi) == optional.contains(.hi),
                  "Optional chat visibility")
        try check(apps.items(matching: "沟通").contains(.wechat), "Communication category")
        try check(apps.items(matching: "文档", category: .documents).contains(.redoc) == optional.contains(.redoc),
                  "Optional document visibility")
        try check(apps.items(matching: "办公效率").contains(.folder), "Productivity alias")
        try check(apps.items(matching: "WeFlow", category: .documents).isEmpty, "App category leaked")
        try check(Connector.Filter.hardware.items(matching: "").isEmpty, "Hardware cannot request access")
        try check(Connector.Filter.hardware.devices(matching: "") == [.looki, .rokid, .livis, .rayneo] &&
                  Connector.Filter.all.devices(matching: "Rokit 眼镜") == [.rokid] &&
                  apps.devices(matching: "雷鸟").isEmpty, "Hardware directory or search")
        for term in ["iPhone", "手记", "旧版课程", "导入历史对话", "本机会话索引"] {
            try check(Connector.Filter.all.items(matching: term).isEmpty, "Unexpected connector " + term)
        }
        try check(Connector.Filter.all.items(matching: "chrome") == [.browser], "Browser alias")
        try check(Connector.Filter.agents.items(matching: "chrome").isEmpty, "Category leaked")
        let paused = ["agents": false, "browser": true, "files": false, "media": true]
        try check(!Connector.agent(.claude).enabled(paused) && Connector.browser.enabled(paused) &&
                  !Connector.applePlanner.enabled(paused) && Connector.applePlanner.enabled(["files": true]) &&
                  imports.compactMap(\.channel).allSatisfy { paused[$0] == false }, "Shared permissions")
        print("PASS  connector groups, discovery vs sync, hardware boundary, aliases and shared permissions")
    }

    private static func agentConnections(_ store: LocalStore) async throws {
        let home = Library.support.appendingPathComponent("fixture").resolvingSymlinksInPath()
        let fm = FileManager.default
        func fixture(_ agent: LocalAgent, _ name: String, _ line: String) throws -> URL {
            let url = home.appendingPathComponent(agent.directory).appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(line.utf8).write(to: url)
            return url
        }
        let initial = """
            {"type":"session_meta","payload":{"id":"sync-demo"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"pinecone-sync"}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":"pinecone-sync"}}
            """
        let original = try fixture(.codex, "2026/01/rollout-demo.jsonl", initial)
        _ = try fixture(.codex, "auth.jsonl","{}")
        try fm.createSymbolicLink(at: original.deletingLastPathComponent().appendingPathComponent("rollout-link.jsonl"),withDestinationURL: original)
        _ = try fixture(.claude, "a/subagents/test.jsonl","{}")
        _ = try fixture(.claude, "a/c.jsonl", #"{"type":"user","sessionId":"sync-demo","message":{"role":"user","content":"pinecone-sync"}}"#)
        _ = try fixture(.dsh, "demo.v3.jsonl", """
            {"type":"session","id":"sync-demo","createdAt":1700000000000}
            {"type":"user/message","data":{"content":"pinecone-sync"}}
            {"type":"assistant/message","data":{"message":{"content":[{"type":"text","text":"fern"},{"type":"thinking","text":"hidden-sync"}]}}}
            """)
        _ = try fixture(.openclaw, "main/sessions/demo.jsonl", """
            {"type":"session","id":"sync-demo"}
            {"type":"message","message":{"role":"user","content":[{"type":"text","text":"pinecone-sync"}]}}
            {"type":"message","message":{"role":"toolResult","content":"hidden-sync"}}
            """)
        _ = try fixture(.gemini, "project/chats/session-sync-demo.json", """
            {
              "sessionId": "sync-demo",
              "startTime": "2026-04-07T01:00:00Z",
              "messages": [
                {"type":"user","timestamp":"2026-04-07T01:00:01Z","content":"pinecone-sync"},
                {"type":"gemini","timestamp":"2026-04-07T01:00:02Z","content":"fern","thoughts":[{"subject":"hidden-sync"}]}
              ]
            }
            """)
        _ = try fixture(.kimi, "workspace/sync-demo/wire.jsonl", """
            {"timestamp":1704067200,"message":{"type":"TurnBegin","payload":{"user_input":[{"type":"text","text":"pinecone-sync"}]}}}
            {"timestamp":1704067201,"message":{"type":"ContentPart","payload":{"type":"text","text":"fern"}}}
            {"timestamp":1704067202,"message":{"type":"TurnEnd","payload":{}}}
            """)
        _ = try fixture(.kimi, "workspace/sync-demo/agents/worker/wire.jsonl", "hidden-sync")
        let database = home.appendingPathComponent(LocalAgent.hermes.directory)
        try fm.createDirectory(at: database.deletingLastPathComponent(),withIntermediateDirectories: true)
        let hermes = try SQL(database)
        try hermes.run("CREATE TABLE sessions(id,started_at,parent_session_id)")
        try hermes.run("CREATE TABLE messages(id,session_id,timestamp,role,content)")
        try hermes.run("INSERT INTO sessions VALUES('sync-demo',1700000000,NULL),('child',1700000000,'sync-demo')")
        try hermes.run("INSERT INTO messages VALUES(1,'sync-demo',1700000000,'user','pinecone-sync'),(2,'sync-demo',1700000001,'tool','hidden-sync'),(3,'child',1700000002,'user','hidden-sync')")
        let openCodePath = home.appendingPathComponent(LocalAgent.opencode.directory)
        try fm.createDirectory(at: openCodePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        let openCode = try SQL(openCodePath)
        try openCode.run("PRAGMA journal_mode=WAL")
        try openCode.run("CREATE TABLE session(id TEXT PRIMARY KEY,parent_id,title,time_created)")
        try openCode.run("CREATE TABLE message(id TEXT PRIMARY KEY,session_id,time_created,data)")
        try openCode.run("CREATE TABLE part(id TEXT PRIMARY KEY,session_id,message_id,time_created,data)")
        try openCode.run("INSERT INTO session VALUES('sync-demo',NULL,'Session',1700000000123),('child','sync-demo','Child',1)")
        try openCode.run("""
            INSERT INTO message VALUES ('m1','sync-demo',1700000000123,'{"role":"user"}'),
              ('m2','sync-demo',1700000001456,'{"role":"assistant"}'),('m3','child',1,'{"role":"user"}')
            """)
        try openCode.run("""
            INSERT INTO part VALUES
              ('a','sync-demo','m1',1,'{"type":"text","text":"pinecone-sync"}'),
              ('b','sync-demo','m1',2,'{"type":"text","synthetic":true,"text":"hidden-sync"}'),
              ('c','sync-demo','m1',3,'{"type":"text","ignored":true,"text":"hidden-sync"}'),
              ('d','sync-demo','m2',4,'{"type":"reasoning","text":"hidden-sync"}'),
              ('e','sync-demo','m2',5,'{"type":"tool","text":"hidden-sync"}'),
              ('f','sync-demo','m2',6,'{"type":"text","text":"fern"}'),
              ('g','child','m3',1,'{"type":"text","text":"hidden-sync"}')
            """)
        let old = home.appendingPathComponent(".codex/archived_sessions/rollout-archived.jsonl")
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        let raw = """
            {"type":"session_meta","timestamp":"2024-02-03T13:10:00Z","payload":{"id":"archived","timestamp":"2024-02-02T12:01:00Z"}}
            {"type":"event_msg","payload":{"message":"only-on-open","type":"user_message"}}
            """
        try Data(raw.utf8).write(to: old)
        let summaries = try SQL(home.appendingPathComponent(".codex/state_5.sqlite"))
        try summaries.run("CREATE TABLE threads(id,rollout_path,created_at,title)")
        try summaries.run("INSERT INTO threads VALUES(?,?,?,?)", ["sync-demo",original.path,"1700000000","Indexed title"])
        let catalog = SessionIndex()
        let report = try await catalog.scan(home: home)
        for agent in [LocalAgent.gemini, .kimi] {
            let previews = report.events.compactMap(\.session).filter { $0.agent == agent }
            guard let preview = previews.first, previews.count == 1, preview.started != nil else {
                throw LocalFailure("Missing \(agent.name) metadata")
            }
            let turns = try await SessionReader(preview).conversation()
            try check(turns.map(\.text) == ["pinecone-sync", "fern"] && turns.first?.at != nil,
                      "\(agent.name) preview lost visible turns")
        }
        let openCodeIndex = report.events.compactMap(\.session).filter { $0.agent == .opencode }
        try check(openCodeIndex.count == 1 && openCodeIndex[0].userTimes == [1700000000.123], "OpenCode root activity")
        let dialogue = try await SessionReader(openCodeIndex[0]).conversation()
        try check(dialogue.map(\.text) == ["pinecone-sync", "fern"] && dialogue.last?.at == 1700000001.456,
                  "OpenCode text visibility, order or timestamp")
        let archived = report.events.first { $0.session?.id == "archived" }
        try check(archived?.day == "2024-02-02" && archived?.clock == "20:01", "Archive date or payload precedence")
        try check(archived?.capture == nil && archived?.subtitle == "" && archived?.media == false, "Preview loaded body")
        try check(report.events.first { $0.session?.agent == .codex && $0.session?.id == "sync-demo" }?.title == "Indexed title",
                  "Local session title")
        guard let archived, let originalSession = archived.session else { throw LocalFailure("Missing local session") }
        let messages = try await SessionReader(originalSession).conversation()
        try check(messages.count == 1 && messages.first?.text == "only-on-open" &&
                  messages.first?.role == "user", "Read-only view exposed a log envelope")
        try check(try await store.search("only-on-open").isEmpty, "Read-only session leaked into local archive")
        print("PASS  session metadata, archive, source time, message view and isolation")
        if let zstd = ["/opt/homebrew/bin/zstd","/usr/local/bin/zstd"].first(where: fm.isExecutableFile(atPath:)) {
            let compressed = home.appendingPathComponent("example.jsonl.zst")
            let encode = Process()
            encode.executableURL = URL(fileURLWithPath: zstd)
            encode.arguments = ["-q",original.path,"-o",compressed.path]
            try encode.run()
            encode.waitUntilExit()
            let result = try SessionText.readLog(compressed,from:.codex)
            try check(result?.text.contains("pinecone-sync") == true,"Compressed archive did not decode")
        }
        try check(try await store.activeAgents().isEmpty, "Unexpected opt-in")
        try await store.access("agents", enable: true)
        try await browseLocalSession(archived)
        try check(try await store.activeAgents().isEmpty, "Index browsing opted in to sync")
        for agent in LocalAgent.allCases {
            let report = agent.discover(home: home)
            try check(report.files.count == 1,"Unexpected files from \(agent.name)")
            let file = report.files[0]
            let entries = try file.captures(from: agent)
            try check(entries.count == 1 && entries[0].text.contains("pinecone-sync"), "Missing messages from \(agent.name)")
            let blocked = try? await store.commitAgentFile(file, captures: entries, for: agent)
            try check(blocked == nil, "Disconnected agent wrote to archive")
            try await store.access(agent.key, enable: true)
            let saved = try await store.commitAgentFile(file,captures: entries,for: agent)
            try check(saved == 1, "Didn't save \(agent.name)")
            try check(try await LocalStore().pendingFiles(report.files, for: agent).isEmpty, "Checkpoint lost after restart")
        }
        try check(try await store.search("pinecone-sync").count == LocalAgent.allCases.count, "Agent identity collision")
        try check(try await store.search("hidden-sync").isEmpty, "Indexed non-chat content")
        let append = initial + "\n" + #"{"type":"event_msg","payload":{"type":"agent_message","message":"oakleaf-sync"}}"#
        try Data(append.utf8).write(to: original)
        let pending = try await store.pendingFiles(LocalAgent.codex.discover(home: home).files,for:.codex)
        try check(pending.count == 1, "Append not detected")
        let file = pending[0]
        let entries = try file.captures(from: .codex)
        try check(entries[0].text.components(separatedBy:"pinecone-sync").count == 2, "Duplicate user message")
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
        for agent in LocalAgent.allCases { try await store.access(agent.key,enable:false) }
        try await store.access("agents",enable:false)
        print("PASS  \(LocalAgent.allCases.count) agent readers, opt-in, deduplication, resume, pause, malformed logs, deletion and symlinks")
    }

    @MainActor
    private static func browseImages(_ db: SQL) async throws {
        let model = PersonModel()
        func settle() async throws {
            for _ in 0..<250 where model.finding { try await Task.sleep(for: .milliseconds(20)) }
            try check(!model.finding && model.error.isEmpty, "Image lookup did not finish")
        }
        model.category = .photo
        model.quickFind()
        try check(!model.finding && model.found.isEmpty, "Focus started an empty media search")
        model.query = "iPhone"
        try await settle()
        try check(model.found.map(\.id) == ["media-c", "media-b", "media-a"], "Photo search hid recent images")
        model.liveOnly = true
        try await settle()
        try check(model.found.map(\.id) == ["media-c"], "Blank live-only search reused non-live results")
        model.liveOnly = false
        model.query = "iPhone"
        model.category = .video
        try await settle()
        try check(model.found.map(\.id) == ["media-e", "media-d"], "A cancelled query overwrote the active type")
        try db.write {
            for i in 0..<91 {
                try db.run("INSERT INTO timeline_media VALUES(?,'photo','2024-06-11T10:15:00',?,'',640,480,0)",
                           ["batch-\(i)", "展会图片\(i).jpg"])
            }
        }
        defer { _ = try? db.run("DELETE FROM timeline_media WHERE id LIKE 'batch-%'") }
        model.category = .photo
        model.query = "展会图片"
        try await settle()
        let first = model.found.map(\.id)
        try check(first.count == 80 && model.hasMoreSearch, "First page or literal 图片 keyword lost")
        try check(model.searchRows(columns: 2).count == 40, "Incorrect two-column grouping")
        try check(model.searchRows(columns: 4).count == 20, "Search kept the old grid width")
        model.lookup(more: true)
        try await settle()
        let all = model.found.map(\.id)
        try check(all.starts(with: first) && Set(all).count == 91 && !model.hasMoreSearch, "Duplicate or missing next page")
        let visible = model.searchRows(columns: 4)
        try check(visible.count == 23 && visible.flatMap(\.items).map(\.id) == all, "Stale groups after pagination")
        model.found[0].searchExcerpt = "Updated excerpt"
        try check(model.searchRows(columns: 4).first?.first.searchExcerpt == "Updated excerpt",
                  "Search reused a stale result with the same ID")
        model.open(all[0])
        model.route(.settings)
        try await Task.sleep(for: .milliseconds(80))
        try check(model.detail == nil, "Pending open resurfaced after navigation")
        model.endSearch()
        try check(model.searchRows(columns: 4).isEmpty, "Closed search retained its result rows")
        print("PASS  recent media, empty live filter, literal keywords, stable pages and cancelled searches")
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
        func photo(_ id: String, _ time: String) -> Event {
            Event(DBRow(values: ["id": id, "local_time": "2024-02-29T\(time):00", "kind": "photo"]))
        }
        let burstPhotos = [photo("3", "09:16"), photo("2", "09:08"), photo("1", "09:06")]
        let samples = MonthMoment.sample(burstPhotos, capacity: 3)
        try check(samples.map(\.count) == [2, 1] && samples.first?.first.clock == "09:06", "Month burst grouping")
        let video = Event(
            Capture(
                id: "video-example", kind: "page", url: "https://www.youtube.com/watch?v=abcdefghijk",
                title: "Demo", text: "视频此刻 · 00:13:05\n片段", source: "YouTube"))
        let mixed = MonthMoment.sample([video] + burstPhotos, capacity: 2)
        try check(mixed.map(\.first.kind) == [.photo, .web], "An image burst hid another kind")
        try check(video.momentLink?.absoluteString.hasSuffix("&t=785s") == true, "Timestamp URL")
        let activity = DayActivity([photo("a", "23:59"), photo("b", "02:00"), photo("c", "01:59"),
                                 photo("d", "00:00")] + burstPhotos)
        try check(activity.periods.count == 24 && activity.periods[0].total == 1 && activity.periods[1].total == 1 && activity.periods[2].total == 1 && activity.periods[23].total == 1, "Local period boundaries")
        try check(activity.peak == 3 && activity.periods[9].counts[.photo] == 3, "Batches hid originals")
        try check(DayActivity([]).peak == 0 && DayActivity.period(at: 1) == 23, "Empty day or last slot")
        try check(DayActivity.period(at: 0) == 0 && DayActivity.period(at: 0.5) == 12, "Time scale mismatch")
        let overlap = DayActivity([video, photo("same", video.clock)])
        let bucket = overlap.periods.first { $0.total == 2 }
        try check(bucket?.counts == [.web: 1, .photo: 1], "Stacked categories lost events")
        try check([0, 1, 2, 4, 5, 9, 10, 1000].map(DayActivity.level) == [0, 1, 2, 2, 3, 3, 4, 4],
                  "Date density must not depend on a different day's burst")
        let records = TimelineRecords([photo("evening","20:00"), photo("morning","08:00"),
            Event(DBRow(values: ["id": "before", "kind": "photo", "local_time": "2024-02-27T10:30:00"]))])
        try check(TimelineWindow(records.events).anchored(at: "2024-02-28").keys == ["2024-02-29","2024-02-28","2024-02-27"],
                  "Jump to an empty date should preserve the surrounding days")
        try check(TimelineWindow(records.events).anchored(at: "2024-02-29").keys == ["2024-02-29","2024-02-27"],
                  "Duplicate date header")
        try check(records.rows(for: "2024-02-29").map(\.first.clock) == ["20:00","08:00"],
                  "Separate periods must remain individually reachable")
        let clip = Event(DBRow(values: ["id": "film", "kind": "video",
            "duration_ms": "900000", "local_time": "2024-02-29T09:00:00"]))
        let nested = Event(DBRow(values: ["id": "nested", "kind": "video",
            "duration_ms": "180000", "local_time": "2024-02-29T09:08:00"]))
        let sound = Event(Capture(id: "audio", kind: "audio", url: "", title: "Voice", text: "",
            source: "Audio", created: Dates.sql.date(from: "2024-02-29T09:10:25")!.timeIntervalSince1970))
        let sequence = [photo("end", "09:15"), sound, photo("a", "09:10"), photo("b", "09:10"),
                        nested, photo("alone", "09:03"), clip]
        var image = Event(Capture(id: "file", kind: "file", url: "", title: "Moon", text: "", source: "文件"))
        image.path = "moon.jpg"
        image.timeSource = "文件创建"
        let fileRow = TimelineRow(items: [image], showsClock: true)
        try check(image.inGallery && fileRow.displayLabel == "文件 · 文件创建",
                  "Gallery metadata should identify the file source only once")
        let moments = TimelineRow.rows(sequence, columns: 5)
        try check(moments.flatMap(\.items).map(\.id) == sequence.map(\.id), "Original order changed")
        try check(moments.map(\.items.count) == [1, 1, 2, 1, 1, 1], "Mixed media hid a distinct node")
        try check(moments.map(\.showsClock) == [true, true, false, true, true, true], "Repeated minute labels")
        try check(moments.map(\.spansAbove.count) == [0, 0, 2, 2, 1, 1] &&
                  moments.map(\.spansBelow.count) == [0, 2, 2, 1, 1, 0], "Overlap or exclusive end mismatch")
        let sampleTime = Dates.sql.date(from: "2024-02-29T09:06:00")!.timeIntervalSince1970
        let recording = Event(Capture(id: "span", kind: "audio", url: "", title: "Memo", text: "", source: "Recorder",
                                      occurred: sampleTime, timeSource: "媒体创建", duration: 600))
        let layers = TimelineRow.rows([sound, recording, clip], columns: 5)
        try check(layers[0].spansBelow == [.video, .audio] && layers[1].spansBelow == [.video],
                  "Recording and video rails must keep their own markers")
        let fallback = Event(DBRow(values: ["id": "export", "kind": "video", "local_time": "2024-02-29T09:08:00",
                                            "duration_ms": "600000", "po_time_source": "file_created"]))
        try check(fallback.duration == nil && fallback.timeSource == "文件创建", "File creation became recording time")
        print("PASS  concurrent nodes, grouped photos, minute labels and nested durations")
        print("PASS  date heat levels, local time boundaries, empty date, cross-day list and mixed types")
        let date = Dates.sql.date(from: "2024-02-29T12:00:00")!
        func window(_ kind: Category, live: Bool = false, previous: TimelineWindow? = nil) async throws -> TimelineWindow {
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
        let moved = try await store.timeline(around: "2024-03-01", filter: TimelineFilter(category: .video),
                                             sessions: [], reusing: movies, expanded: nil, anchor: nil)
        try check(moved.pages["2024-02"] === movies.pages["2024-02"], "Rebuilt adjacent month on scroll")
        let years = TimelineIndex(days: Set((2000...2050).map { "\($0)-01-01" }))
        let buffer = years.neighbors(of: "2025-01")
        try check(buffer.contains("2024-01") && buffer.contains("2026-01") &&
                  !buffer.contains("2000-01") && !buffer.contains("2050-01"), "Unbounded or missing sparse pages")
        print("PASS  cross-month filter, sparse dates, bounded cache and page reuse")
        let month = try await store.events(month: date).filter(\.media)
        try check(month.map(\.id) == ["media-d", "media-c", "media-b"], "Month boundaries or order")
        let day = month.filter { $0.day == Dates.day(date) }
        try check(
            day.map(\.clock) == ["23:59", "08:15"] && day[0].isMovie && day[1].live == "c.mov",
            "Leap-day grouping, video, or Live Photo")
        try await browseImages(db)
        try check(try await store.search("图片").filter(\.media).count == 3, "Image search")
        try check(try await store.one("media-d")?.subtitle.hasPrefix("1:02") == true, "Video details")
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
        let text = "海边路线\n" + String(repeating: "周末", count: 900) + "灯塔 Z17 #海岸"
        let note = try await store.save(text, file: nil, syncJournal: false)
        let hits = try await store.timelineSearch("灯塔 z17", filter: .init(category: .journal), limit: 12, sessions: [])
        try check(hits.map(\.id) == [note.id] && hits.first?.searchExcerpt?.contains("灯塔 Z17") == true,
                  "Deep match missing from snippet")
        let filtered = try await store.timelineSearch("灯塔", filter: .init(category: .web), limit: 12, sessions: [])
        try check(!filtered.contains { $0.id == note.id }, "Category leak")
        let tagged = try await store.timelineSearch("#海岸", filter: .init(), limit: 1, sessions: [])
        try check(tagged.first?.id == note.id, "Tag match lost")
        try check(try await store.original(note.id, fallback: nil)?.capture?.text == text, "Truncated original")
        let literal = try await store.timelineSearch("灯塔", filter: .init(), limit: 10, sessions: [])
        try check(literal.first(where: { $0.id == note.id })?.searchExcerpt?.contains("灯塔") == true,
                  "A CJK keyword lost its position after multibyte characters")
        let phrase = try await store.search("海边路线 个人手记", category: .journal)
        try check(phrase.contains { $0.id == note.id }, "Search lost phrases spanning title and source")
        let english = try await store.search("z17", category: .journal)
        try check(english.contains { $0.id == note.id }, "Search lost case-insensitive matches")
        let mismatch = try await store.search("灯塔' OR 1=1 --", category: .journal)
        try check(mismatch.isEmpty, "Search treated a literal as SQL")
        try await store.remove(note.id)
        try check(try await store.original(note.id, fallback: nil) == nil, "Removed result still readable")
        try check(!(await store.allowsExternalAnalysis()), "Search changed analysis settings")
        try await store.access("chat", enable: true)
        print("PASS  offline search, body excerpt, type, tag, full original and deletion")
    }

    @MainActor
    private static func assistantModels(_ store: LocalStore) async throws {
        let sample = """
        {"providers":{
          "vendor":{"baseUrl":"https://example.invalid/gw/","api":"anthropic-messages","apiKey":"test-only",
          "headers":{"x-test":"one"},"models":[
            {"id":"a","maxTokens":22},
            {"id":"b","api":"google-generative-ai","baseUrl":"https://other.invalid/v1beta"},
            {"id":"c","api":"openai-completions","headers":{"x-test":"two"},"compat":{"maxTokensField":"max_completion_tokens"}},
            {"id":"d","api":"openai-responses"}]},
          "other":{"api":"openai-completions","baseUrl":"https://example.invalid/v1","models":[{"id":"c"}]}
        },"thinkshaperDefaults":{"defaultProvider":"vendor","defaultModel":"c"}}
        """
        let models = try PAModel.catalog(Data(sample.utf8))
        try check(models.count == 5 && models[0].id == "vendor/c", "Import lost a model or default")
        for model in models where model.provider == "vendor" {
            let config = try model.openCodeModel()
            let headers = config["headers"] as! [String:String]
            try check(config["api"] as? String == model.api.rawValue, "Wrong SDK adapter")
            switch model.api {
            case .anthropic:
                try check(config["limit"] as? Int == 22 && headers["x-api-key"] == "test-only", "Anthropic fields")
            case .google:
                try check(config["base"] as? String == "https://other.invalid/v1beta" && headers["x-goog-api-key"] == "test-only", "Provider base override")
            case .chat:
                try check(config["maxField"] as? String == "max_completion_tokens" && headers["x-test"] == "two", "Compatibility and headers")
            case .responses:
                try check(headers["authorization"] == "Bearer test-only", "Responses authorization")
            }
        }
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
        let flashConfig = """
        {"provider":{"local":{"npm":"@ai-sdk/openai-compatible","options":{"baseURL":"https://example.invalid/v1"},
          "models":{"deepseek-v4.1-flash-1214":{},"deepseek-v4.1-flash-1017":{"limit":{"context":65536,"input":50000,"output":8192}}}}}}
        """
        let flashModels = try PAModel.catalog(OpenCodeCatalog.convert(Data(flashConfig.utf8),auth:Data(auth.utf8)))
        try check(flashModels.contains { $0.model.hasSuffix("1214") && $0.contextWindow == 262144 && $0.limit == 32768 },
                  "DeepSeek default model limits")
        try check(flashModels.contains { $0.model.hasSuffix("1017") && $0.contextWindow == 65536 &&
                  $0.maxInputTokens == 50000 && $0.limit == 8192 }, "Explicit provider limits take precedence")
        let loop = Library.support.appendingPathComponent("pico-loop.jsonl")
        let selfLog = """
        {"type":"session_meta","payload":{"id":"one","cwd":"\(Library.support.path)/Pico/test/work"}}
        {"type":"event_msg","payload":{"type":"user_message","message":"No echo"}}
        """
        try Data(selfLog.utf8).write(to:loop)
        try check(try SessionText.readLog(loop,from:.codex) == nil,"Pico echoed via agent sync")
        print("PASS  analysis model migration, protocol variants and session exclusion")
    }

    @MainActor
    private static func picoProviderTest(_ store: LocalStore, port: String) async throws {
        guard let port = UInt16(port) else { throw LocalFailure("Missing test service") }
        for format in ["openai-completions", "openai-responses", "anthropic-messages", "google-generative-ai"] {
            let catalog = """
            {"providers":{"demo":{"api":"\(format)","baseUrl":"http://127.0.0.1:\(port)",
              "apiKey":"fictional","headers":{"x-probe":"ok"},
              "models":[{"id":"pico-test","compat":{"maxTokensField":"max_completion_tokens"}}]}}}
            """
            let model = try PAModel.catalog(Data(catalog.utf8))[0]
            let original = format == "openai-completions"
            let route = PicoRoute.provider(model)
            let excerpts = [
                ("眼镜", "INSIGHT-FIXTURE 海边的蓝调时刻"),
                ("聊天", "LOCAL-INSIGHT-ONLY 未勾选的私人约定"),
                ("手记", "下次日落后多留十分钟拍海面")
            ].enumerated().map { index, item in
                InsightTopic.Sample(id: "LOCAL-INSIGHT-ID-\(index)", source: item.0,
                    title: "LOCAL-INSIGHT-TITLE", quote: item.1, original: "LOCAL-INSIGHT-ORIGINAL-\(index)",
                    date: Dates.shift(Date(timeIntervalSince1970: 1_700_000_000), index))
            }
            let selected = excerpts.filter { $0.id != excerpts[1].id }
            if original {
                try await store.access("chat", enable: false)
                let denied = (try? await store.authorizeInsight(route, samples: selected)) == nil
                try await store.access("chat", enable: true)
                try check(denied, "Paused analysis accepted an insight request")
            }
            try await store.authorizeInsight(route, samples: selected)
            let reading = try await InsightReading.generate(selected, via: route)
            try check(reading.references.map(\.id) == [excerpts[0].id, excerpts[2].id] &&
                      reading.observation == "两条记录都与海边的暮色有关。" && reading.model == route.name,
                      "Insight evidence did not map back to the two selected originals")
            let receipt = try await store.accessLog().first
            try check(receipt?["channel"] == "chat" && receipt?["action"] == "生成洞察 · \(route.name) · 2 条摘录" &&
                      receipt?["item"] == "", "Insight audit must record the selected count without content")
            print("PASS  \(format) insight generation, two selected excerpts, one withheld and verified citations")
            if original {
                let dir = Library.support.appendingPathComponent("fixture-course-912")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data("# 课程说明".utf8).write(to: dir.appendingPathComponent("README.md"))
                try Data("# 分工\n先明确交付范围，再选人。".utf8).write(to: dir.appendingPathComponent("demo.md"))
                let snapshot = try FolderSnapshot.scan(dir)
                let job = FolderWork(name: dir.lastPathComponent, files: snapshot.files, previous: nil)
                let result = try await PicoHarness.folderAnalysis(job, model: model) { _, _ in }
                try check(result.evidence == [1,2] && result.groups.first?.items.count == 2 &&
                          result.findings.first?.quote == "先明确交付范围" && result.findings.first?.offset == 5,
                          "Folder interpretation did not preserve exact excerpts")
                try check(result.requests == 4 && result.findings.first?.views == ["knowledge"], "Folder workflow")
                let available = Set(result.triage.map { $0.key })
                try check(Perspective.allCases.allSatisfy { available.contains($0.rawValue) } &&
                          result.triage.filter { $0.state != "unknown" }.map { $0.key } == ["knowledge"], "Missing perspective")
                let saved = result.plan(for: snapshot.files)
                let replay = FolderWork(name: job.name, files: snapshot.files, previous: saved)
                let cached = try await PicoHarness.folderAnalysis(replay, model: model) { _, _ in }
                try check(cached.status == "reused" && cached.requests == 0 && cached.findings.isEmpty, "Local replay")
                print("PASS  Swift folder snapshot, OpenCode tools, evidence, facets and local replay")
            }
        }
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
