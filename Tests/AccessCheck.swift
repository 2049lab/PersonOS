import AppKit

@main @MainActor enum AccessCheck {
    static func verify(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Access check failed at line \(line)") }
    }

    static func wait(_ ready: () -> Bool, line: Int = #line) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw LocalFailure("Timed out at line \(line)")
    }

    static func client(query: String = "#设计", directory: URL = Library.support) throws -> (Process, Pipe) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.environment = ProcessInfo.processInfo.environment.merging(["PERSONOS_HOME": directory.path]) { _, new in new }
        process.arguments = ["-IB", "Connectors/plugins/personos-local/personos.py", "read",
                             "--client", "日程助手", "--purpose", "安排下一次评审", "--query", query, "--limit", "5"]
        process.standardOutput = pipe
        try process.run()
        return (process, pipe)
    }

    static func longSocketCheck() async throws {
        let root = Library.support.appendingPathComponent(String(repeating: "长", count: 40))
        let path = root.appendingPathComponent("access.sock").path
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socket = AgentSocket()
        socket.received = { [weak socket] id, _, _, _ in socket?.answer(id, AgentAnswer(status: .denied)) }
        try socket.start(directory: root)
        defer { socket.stop() }
        var info = stat()
        try verify(lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK &&
                   info.st_uid == getuid() && (info.st_mode & 0o777) == 0o600)
        let duplicate = AgentSocket()
        do {
            try duplicate.start(directory: root)
            duplicate.stop()
            throw LinkFailure()
        } catch is LocalFailure {}
        try await answer(client(directory: root), status: .denied)
        socket.stop()
        try verify(!fm.fileExists(atPath: path))
        print("PASS long UTF-8 approval path, unchanged permissions, exclusive lease, CLI reply and cleanup")
    }

    static func answer(_ client: (Process, Pipe), status: AgentAnswer.Status, ids: [String] = []) async throws {
        try await wait { !client.0.isRunning }
        let data = try client.1.fileHandleForReading.readToEnd() ?? Data()
        let result = try JSONDecoder().decode(AgentAnswer.self, from: data)
        try verify(result.status == status && result.items.map(\.id) == ids)
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func checkJournalSync(_ mac: LinkedMac) async throws {
        let key = "iphone-" + UUID().uuidString
        let original = JournalChange(id: key, version: 0, text: "Offline journal", created: Date().timeIntervalSince1970)
        let first = try await mac.putJournal(original)
        let replay = try await mac.putJournal(original)
        try verify(first == replay && first.version > 0)
        var update = first
        update.text = "Revised in place #One"
        let edited = try await mac.putJournal(update)
        try verify(edited.id == first.id && edited.version > first.version)
        let refreshed = try await LocalStore.shared.one(key)
        try verify(refreshed?.capture?.text == update.text)
        let desktop = try await LocalStore.shared.save("Edited on Mac", file: nil, prior: refreshed?.capture)
        let stale = try await mac.putJournal(update)
        try verify(stale.text == "Edited on Mac" && stale.version > edited.version)
        let delta = try await mac.journalChanges(after: edited.version)
        try verify(delta.filter { $0.id == key } == [stale])
        let privateNote = try await LocalStore.shared.save("Desktop only", file: nil, syncJournal: false)
        _ = try await LocalStore.shared.save("Still private", file: nil, prior: privateNote.capture)
        let other = try await LocalStore.shared.save("Mac to iPhone", file: nil)
        let fresh = try await mac.journalChanges(after: stale.version)
        try verify(fresh.count == 1 && fresh[0].id == other.id && fresh[0].text == "Mac to iPhone")
        try await LocalStore.shared.remove(desktop.id)
        let gone = try await mac.putJournal(update)
        try verify(gone.removed == true && gone.deletedAt != nil && gone.text == "Edited on Mac")
        try verify(try await LocalStore.shared.one(key) == nil)
        let recovered = try await mac.putJournal(gone.restoring())
        try verify(recovered.id == key && recovered.text == gone.text && recovered.removed != true)
        let again = try await mac.putJournal(gone.restoring())
        try verify(again == recovered)
        let now = Date().timeIntervalSince1970
        let removed = try await mac.putJournal(recovered.deleting(at: now))
        try verify(removed.removed == true && removed.deletedAt == now)
        let repeated = try await mac.putJournal(recovered.deleting(at: now + 10))
        try verify(repeated.version == removed.version && repeated.deletedAt == now)
        let bin = try await LocalStore.shared.deletedJournals()
        try verify(bin.contains { $0.id == key })
        try await LocalStore.shared.restoreJournal(key, deletedAt: now)
        let after = try await mac.journalChanges(after: removed.version)
        try verify(after.count == 1 && after[0].id == key && after[0].removed != true)
        let late = try await mac.putJournal(recovered.deleting(at: now))
        try verify(late == after[0])
        try await checkJournalExpiry()
        do { _ = try await mac.list(scope: "note"); throw LocalFailure("Unlocked by journal sync") }
        catch is LinkFailure {}
        print("PASS paired journals on lock, replay, edits, conflict and deletion")
    }

    private static func checkJournalExpiry() async throws {
        let local = LocalStore.shared
        let file = Library.support.appendingPathComponent("retained.txt")
        try Data("retained".utf8).write(to: file)
        let event = try await local.save("Fixture attachment", file: file)
        try await local.remove(event.id)
        let row = try await local.deletedJournals().first { $0.id == event.id }!
        try await local.restoreJournal(event.id, deletedAt: row.deletedAt)
        let restored = try await local.one(event.id)!
        try verify(try Data(contentsOf: restored.url!) == Data("retained".utf8))
        try await local.remove(event.id)
        let next = try await local.deletedJournals().first { $0.id == event.id }!
        try await local.purgeDeletedJournals(now: next.deletedAt + JournalChange.retention - 1)
        try verify(try await local.deletedJournals().contains { $0.id == event.id })
        try await local.purgeDeletedJournals(now: next.deletedAt + JournalChange.retention)
        try verify(try await !local.deletedJournals().contains { $0.id == event.id })
        do { try await local.restoreJournal(event.id, deletedAt: next.deletedAt); throw LocalFailure("Revived expired journal") }
        catch is LinkFailure {}
        print("PASS paired trash attachment restore, retention and final purge")
    }

    /// Exercise the real paired protocol with a throwaway Mac home. No user credentials or records.
    static func journalRoundTrip(invitation: String, host: String) async throws {
        let access = LocalAccess()
        var unlocked = true
        access.sessionActive = { unlocked }
        access.start()
        defer { access.stop() }
        let local = LocalStore.shared
        let original = try await local.save("Mac seed", file: nil)
        try await access.phone.invite(host: host)
        guard let code = access.phone.code else { throw LocalFailure("Missing journal invitation") }
        try code.write(toFile: invitation, atomically: true, encoding: .utf8)
        var locked = false, edited = false
        var phoneID: String?
        var restoredOnce = false
        for _ in 0..<1200 {
            guard FileManager.default.fileExists(atPath: invitation) else { throw CancellationError() }
            if access.phone.paired && !locked {
                unlocked = false
                access.lock()
                locked = true
            }
            if locked {
                let matches = try await local.search("Roundtrip")
                if !edited, let note = matches.first(where: { $0.capture?.text == "Roundtrip offline" }) {
                    _ = try await local.save("Roundtrip Mac edit", file: nil, prior: note.capture)
                    edited = true
                }
                if edited, phoneID == nil, matches.count == 1, matches[0].capture?.text == "Roundtrip iPhone edit",
                   let note = try await local.one(original.id), note.capture?.text == "iPhone edited the Mac seed" {
                    phoneID = matches[0].id
                    try await local.remove(original.id)
                    try verify(try await local.one(original.id) == nil)
                }
                if let phoneID, let entry = try await local.deletedJournals().first(where: { $0.id == phoneID }) {
                    try verify(try await local.one(original.id)?.capture?.text == "iPhone edited the Mac seed")
                    try verify(try await local.one(phoneID) == nil)
                    try verify(entry.record.text == "Roundtrip iPhone edit")
                    try await local.restoreJournal(phoneID, deletedAt: entry.deletedAt)
                    let changes = try await local.pairedJournals(change: nil, after: 0).rows
                    try verify(changes.count == 2 && Set(changes.map(\.id)) == [phoneID, original.id])
                    try verify(try await local.deletedJournals().isEmpty)
                    if !restoredOnce {
                        restoredOnce = true
                        continue
                    }
                    print("PASS physical paired journals, two stable IDs, locked desktop, bidirectional trash and restore, lost receipt")
                    // Let the final TLS reply reach the test client.
                    try await Task.sleep(for: .seconds(3))
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw LocalFailure("Journal test timed out")
    }

    /// A simulator joins this isolated copy of the actual Mac queue, archive, TLS listener and CLI.
    static func phoneRoundTrip(invitation: String) async throws {
        let suite = "PhoneRoundTrip." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let access = LocalAccess(preferences: preferences)
        var saved = false
        access.sessionActive = { true }
        access.saved = { saved = true }
        access.start()
        defer { access.stop() }
        try verify(access.issue.isEmpty)
        _ = try await LocalStore.shared.save("材料待确认 #设计/原型", file: nil)
        _ = try await LocalStore.shared.save("不在范围内 #设计师", file: nil)
        let cardSource = Library.support.appendingPathComponent("garden.jsonl")
        let garden = ["id": "canopy", "title": "树冠", "content": "树冠由枝叶构成。"]
        try JSONEncoder().encode(garden).write(to: cardSource)
        let library = try await KristalLibrary.read(.init(action: "import_cards", path: cardSource.path))
        try verify(library.count == 1)
        try await access.phone.invite(host: "127.0.0.1")
        guard let code = access.phone.code else { throw LocalFailure("Missing invitation") }
        let url = URL(fileURLWithPath: invitation)
        try code.write(to: url, atomically: true, encoding: .utf8)
        let env = ProcessInfo.processInfo.environment
        var enrolled = false
        for _ in 0..<1200 {
            if let server = env["PERSONOS_TEST_RELAY"], access.phone.paired, !enrolled {
                try await access.phone.enableRemote(server: server, invitation: env["PERSONOS_TEST_RELAY_INVITE"]!)
                try await wait { access.phone.relay.online }
                enrolled = true
            }
            if saved { break }
            guard FileManager.default.fileExists(atPath: invitation) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
        try verify(saved && (enrolled || env["PERSONOS_TEST_RELAY"] == nil))
        let fromPhone = try await LocalStore.shared.search("#设计/评审")
        try verify(fromPhone.count == 1 && fromPhone[0].id.hasPrefix("iphone-"))
        let read = try client()
        try await answer(read, status: .approved, ids: [fromPhone[0].id])
        let second = try client()
        try await answer(second, status: .denied)
        try await wait { !access.phone.paired }
        if enrolled {
            try await Task.sleep(for: .milliseconds(600))
            print("PASS relay enrollment, handoff and remote disconnection")
        }
        let events = try AccessHistory.recent()
        try verify(events.map(\.outcome) == ["已拒绝", "已允许"] && events.allSatisfy { $0.device == "iPhone" })
        print("PASS iOS simulator to isolated Mac, tagged capture, CLI subset, audit review and rejection")
    }

    static func checkPhoneOriginals(_ mac: LinkedMac) async throws {
        let archive = try Archive()
        let clip = Capture(id: "clip", kind: "page", url: "https://example.org/phone-link-only",
                           title: "Cedar clipping", text: "Article #imported", source: "Browser",
                           note: "My note #book/notes", tags: ["book/research"])
        try archive.save(clip, channel: "browser")
        let audio = Capture(id: "sound", kind: "audio", url: "", title: "Audio", text: "Speech #imported",
                            source: "Recorder", duration: 5.75)
        try archive.save(audio, channel: "files")
        let paths = (0..<18).map { "folder/item\($0)" }
        let invalid = ["file:///private/hidden-url.txt", "https:///hidden-url", "https://user:secret@example.org/hidden-url",
                       "https://example.org/hidden-url" + String(repeating: "a", count: 2049)]
        for (index, url) in invalid.enumerated() {
            try archive.save(Capture(id: "limit\(index)", kind: "page", url: url, title: "Rejected",
                                     text: "Body", source: "Browser", tags: [String(repeating: "x", count: 257)] + paths,
                                     duration: -1), channel: "browser")
        }
        for scope in ["all", "web"] {
            let clips = try await mac.list(scope: scope, query: "PHONE-link-ONLY")
            try verify(clips.count == 1 && clips[0].id == clip.id && clips[0].originalURL == clip.url)
            try verify(clips[0].ownerTags == ["book/research", "book/notes"])
            try verify(try await mac.list(scope: scope, query: "hidden-url").isEmpty)
        }
        let rejected = try await mac.list(scope: "web", query: "Rejected")
        try verify(rejected.count == invalid.count && rejected.allSatisfy {
            $0.originalURL == nil && $0.durationSeconds == nil && $0.ownerTags == Array(paths.prefix(16))
        })
        let sound = try await mac.list(scope: "audio")
        try verify(sound.count == 1 && sound[0].durationSeconds == 5.75 && sound[0].ownerTags == [])
        try verify(try await mac.list(scope: "note", query: "#改期").first?.ownerTags == ["改期"])
        let local = LocalStore.shared
        try verify(try await local.linkedItems(scope: .web, query: "phone-link-only", limit: 5).isEmpty)
        let agent = try await local.linkedItems(scope: .all, query: "", limit: 20)
        try verify(agent.contains { $0.id == clip.id } && agent.contains { $0.id == audio.id })
        try verify(agent.allSatisfy { $0.originalURL == nil && $0.ownerTags == nil && $0.durationSeconds == nil })
        try archive.setEnabled("browser", false)
        try verify(try await mac.list(query: "phone-link-only").isEmpty)
        try archive.setEnabled("browser", true)
        print("PASS paired clip URL search, owner tags, duration, visibility, bounds and agent isolation")

        let long = String(repeating: "𐐀字", count: 32_000) + "lake alder"
        try archive.save(Capture(id: "phrase", kind: "page", url: "https://example.org/phrase",
                                 title: "Lake trail", text: long, source: "Browser", note: "A note",
                                 created: 1_740_000_000), channel: "browser")
        try archive.save(Capture(id: "words", kind: "page", url: "https://example.org/words",
                                 title: "Lake trail", text: "lake with alder", source: "Browser",
                                 created: 1_740_000_001), channel: "browser")
        let plain = try await mac.list(scope: "web", limit: 20)
        let expected = "A note\n\n" + long
        try verify(plain.first { $0.id == "phrase" }?.text == LinkedItem.excerpt(expected, matching: ""))
        let ranked = try await local.linkedItems(scope: .web, query: "lake alder", limit: 1)
        try verify(ranked.first?.id == "phrase" && ranked.first?.text == LinkedItem.excerpt(expected, matching: "lake alder"))
        let next = try await local.linkedItems(scope: .web, query: "lake alder", limit: 1, offset: 1)
        try verify(next.first?.id == "words")
        print("PASS long Unicode excerpts, late matches, phrase ranking and paging")
    }

    static func checkPhoneMedia(_ mac: LinkedMac) async throws {
        try verify(try await mac.list(scope: "media").isEmpty)
        let db = try SQL(Library.imported)
        try db.run("""
            CREATE TABLE timeline_media (
                id TEXT PRIMARY KEY, kind TEXT, local_time TEXT, path TEXT,
                live_path TEXT, width INTEGER, height INTEGER, duration_ms INTEGER)
            """)
        for (id, kind, day) in [("hidden", "photo", 3), ("film", "video", 2), ("still", "photo", 1)] {
            try db.run("INSERT INTO timeline_media VALUES(?,?,?,?,'',240,160,2500)",
                       [id, kind, "2024-03-0\(day)T12:00:00", "private-gallery/\(id).sample"])
        }
        let archive = try Archive()
        try archive.db.run("INSERT INTO media_edits VALUES('hidden','Cedar','Restricted',1)")
        try archive.db.run("INSERT INTO media_edits VALUES('still','Cedar','At the lake',0)")
        let page = try await mac.list(scope: "media")
        try verify(page.map(\.id) == ["media-film", "media-still"] && page.map(\.kind) == ["video", "photo"])
        try verify(page[0].durationSeconds == 2.5 && page[1].durationSeconds == nil)
        try verify(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).contains("private-gallery"))
        try verify(try await mac.list(scope: "media", limit: 1, offset: 1) == [page[1]])
        try verify(try await mac.list(scope: "photo", query: "cedar") == [page[1]])
        try verify(try await mac.list(scope: "movie") == [page[0]])
        try verify(try await mac.list(scope: "media", query: "private-gallery").isEmpty)
        try archive.setEnabled("media", false)
        for scope in ["media", "photo", "movie"] {
            try verify(try await mac.list(scope: scope).isEmpty)
            try verify(!AgentQuery(client: "Example", purpose: "test", query: "", scope: scope, limit: 1).valid)
        }
        try archive.setEnabled("media", true)
        print("PASS paired gallery metadata, media filters, paging, hidden assets, paths and disabled source")
    }

    static func checkPhoneMemory(_ mac: LinkedMac) async throws {
        for scope in ["project", "manualGoal", "manualPerson", "cognition", "profile",
                      "thread", "knowledge", "mixed", "video", "storySession", "storyOriginals"] {
            try verify(!AgentQuery(client: "Example", purpose: "test", query: "", scope: scope, limit: 1).valid)
        }
        let file = POInsightFile<[MemoryEntry]>("Memory.json", empty: [])
        let rows = Perspective.allCases.enumerated().map { index, perspective in
            var entry = MemoryEntry(perspective)
            entry.latest.date = Date(timeIntervalSince1970: Double(index + 1))
            entry.latest.name = perspective.name
            entry.latest.focus = "Cedar"
            return entry
        }
        try verify(file.save(rows))
        for (scope, kind) in [("project", Perspective.project), ("manualGoal", .goal),
                              ("manualPerson", .person), ("profile", .profile)] {
            let page = try await mac.list(scope: scope, query: "cedar")
            try verify(page.count == 1 && page.first?.title == kind.name && page.first?.kind == scope)
        }
        let cognitive = try await mac.list(scope: "cognition")
        let expected = [Perspective.cognition, .idea, .change].map(\.name)
        try verify(Set(cognitive.map(\.title)) == Set(expected))
        try verify(try await mac.list(scope: "cognition", limit: 1, offset: 1) == [cognitive[1]])
        try verify(try await mac.list(scope: "memory").count == rows.count)
        let source = Library.support.appendingPathComponent("cards.jsonl")
        let card = ["id": "cedar", "title": "Cedar", "content": String(repeating: "Tree ", count: 2000) + "Canopy"]
        try JSONEncoder().encode(card).write(to: source)
        let imported = try await KristalLibrary.read(.init(action: "import_cards", path: source.path))
        try verify(imported.count == 1)
        let reader = try await mac.knowledgeShelf(limit: 40)
        try verify(reader.cardJSON == imported.cardJSON && reader.cardJSON != nil && reader.items == nil)
        let cards = try await mac.list(scope: "knowledge", query: "canopy")
        try verify(cards.count == 1 && cards[0].id == "knowledge-cedar" && cards[0].title == "Cedar")
        try verify(cards[0].text.hasSuffix("Canopy") && cards[0].text.unicodeScalars.count <= 8_000)
        for (scope, length) in [("invalid", 1), ("project", 51), ("knowledge", 0)] {
            do {
                _ = try await mac.list(scope: scope, limit: length)
                throw LocalFailure("Invalid phone page")
            } catch is LinkFailure {}
        }
        print("PASS paired phone memory categories, legacy perspectives, Kristal card excerpts, paging and agent isolation")
    }

    static func backgroundCheck() async throws {
        try Library.prepare()
        let db = try SQL(Library.database)
        try db.run("CREATE TABLE IF NOT EXISTS policy(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'on')", [LocalAgent.codex.key])
        defer { _ = try? db.run("DELETE FROM policy WHERE key=?", [LocalAgent.codex.key]) }
        let lock = AppLock(device: MacSecurity())
        let suite = "ApprovalStyle." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let local = LocalAccess(preferences: prefs)
        let desktop = Desktop(lock: lock, access: local)
        let event = Notification(name: NSApplication.didFinishLaunchingNotification)
        desktop.applicationDidFinishLaunching(event)
        defer { desktop.applicationWillTerminate(event) }
        try verify(local.issue.isEmpty && local.reminderStyle == .island)
        try verify(!desktop.window.isVisible && !NSApp.isActive && !lock.busy)
        let reader = try Plugin(.codex)
        defer { if reader.client.isRunning { reader.client.terminate() } }
        try reader.call("context_read", ["purpose": "测试后台提醒", "query": "虚构记录", "scope": "session", "limit": 1])
        try await wait { local.waitingCount == 1 }
        guard let panel = desktop.reminderWindow else { throw LocalFailure("No reminder") }
        try verify(panel.isVisible)
        try verify(local.first == nil && local.attention != nil)
        try verify(panel.styleMask.contains(.nonactivatingPanel) && !panel.hidesOnDeactivate)
        try verify(!panel.isKeyWindow && !NSApp.isActive && !desktop.window.isVisible)
        try verify(!lock.busy && !lock.unlocked && desktop.model == nil)
        let oldID = local.attention?.id
        local.setReminderStyle(.notification)
        try verify(LocalAccess(preferences: prefs).reminderStyle == .notification)
        try verify(!panel.isVisible)
        try verify(desktop.reminderWindow?.isVisible == true && desktop.reminderWindow?.isKeyWindow == false)
        try verify(local.attention?.id == oldID && local.waitingCount == 1)
        local.declineLockedRequest(id: "stale")
        try verify(local.waitingCount == 1)
        local.declineLockedRequest(id: oldID!)
        try await reader.expect("denied")
        try verify(!lock.unlocked && local.waitingCount == 0)
        local.setReminderStyle(.island)
        try reader.call("context_read", ["purpose": "验证撤回", "query": "虚构记录", "scope": "session", "limit": 1])
        try await wait { desktop.reminderWindow != nil }
        reader.client.terminate()
        try await wait { desktop.reminderWindow == nil }
        try verify(!desktop.window.isVisible && !NSApp.isActive)
        print("PASS background plugin request shows only a nonactivating reminder and clears on cancellation")
    }

    static func run() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        try verify(root.lastPathComponent.hasPrefix("smoke.") &&
                    Library.support.path == root.appendingPathComponent("library").path)
        if CommandLine.arguments.contains("--personos-background") {
            NSApplication.shared.setActivationPolicy(.accessory)
            try await backgroundCheck()
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        if let path = ProcessInfo.processInfo.environment["PERSONOS_JOURNAL_FILE"],
           let host = ProcessInfo.processInfo.environment["PERSONOS_JOURNAL_HOST"] {
            try await journalRoundTrip(invitation: path, host: host)
            return
        }
        if let path = ProcessInfo.processInfo.environment["PERSONOS_ROUNDTRIP_FILE"] {
            try await phoneRoundTrip(invitation: path)
            return
        }
        try checkApprovalSelection()
        let launch = Process()
        launch.executableURL = Bundle.main.executableURL!
        launch.arguments = ["--personos-background"]
        try launch.run()
        await Task.detached { launch.waitUntilExit() }.value
        try verify(launch.terminationStatus == 0)
        try await longSocketCheck()
        try verify(ContextTags.paths(in: "🌱 #设计/原型/交互 #设计/原型/交互 ＃产品 #demo #Demo #design-1 #A/B_C") ==
            ["设计/原型/交互", "产品", "demo", "design-1", "A/B_C"])
        try verify(ContextTags.paths(in: "C#dev # 标题 https://example.org/#tag #foo//bad #bad/").isEmpty)
        try verify(ContextTags.suggestions(for: "评", paths: ["设计/评审", "评论", "设计/评论", "设计/评审"]) ==
                   ["评论", "设计/评审", "设计/评论"])
        try verify(ContextTags.directoryTerm(" ＃设计/评 ") == "设计/评")
        try verify(ContextTags.fragment(in: "今天 #设计/") == "设计/")
        let draft = "🌱 周四下午 #设计/评估 下周跟进" as NSString
        let edit = ContextTags.completion(in: draft as String, replacing: draft.range(of: "#设计/评"), with: "设计/评审")
        try verify(draft.replacingCharacters(in: edit.range, with: edit.replacement) == "🌱 周四下午 #设计/评审 下周跟进")
        try verify(!ContextTags.matches("原型", in: "#原型图"))
        try verify(!AgentQuery(client: "A\u{202e}", purpose: "x", query: "", scope: "all", limit: 1).valid)
        let local = LocalStore.shared
        let note = try await local.save("设计评审\n周四下午两点 #设计/评审/日程 #设计/项目", file: nil)
        _ = try await local.save("材料待确认 #设计/原型", file: nil)
        _ = try await local.save("不在范围内 #设计师", file: nil)
        let dirs = try await local.tagDirectory()
        try verify(dirs.first(where: { $0.path == "设计" })?.count == 2)
        try verify(try await local.search("#设计/评审").map(\.id) == [note.id])
        try verify(try await local.search("#设计").count == 2)
        try verify(try await LocalStore().tagDirectory().count == dirs.count)
        print("PASS parent paths, counts, duplicates, malformed input, search and archive refresh")

        let suite = "AccessCheck." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let access = LocalAccess(local: local, preferences: preferences, lifetime: 4)
        var active = false
        var woke = 0
        access.sessionActive = { active }
        access.wake = { woke += 1 }
        access.start()
        defer { access.stop() }
        try verify(access.issue.isEmpty && access.enabled)
        let waiting = try client()
        try await wait { woke == 1 || !waiting.0.isRunning }
        if woke == 0 {
            let reply = try waiting.1.fileHandleForReading.readToEnd() ?? Data()
            throw LocalFailure("Unexpected CLI result " + String(decoding: reply, as: UTF8.self))
        }
        try verify(access.pending.isEmpty)
        active = true
        access.resume()
        try await wait { access.first != nil }
        guard let request = access.first else { throw LinkFailure() }
        guard request.items.count == 2, let choice = request.items.first(where: { $0.id == note.id }),
              let other = request.items.first(where: { $0.id != note.id }) else { throw LocalFailure("Missing batch") }
        try verify(choice.ownerTags == nil && choice.originalURL == nil && choice.durationSeconds == nil)
        try verify(choice.preview == "周四下午两点 #设计/评审/日程 #设计/项目")
        try verify(other.preview.isEmpty)
        let queued = try client()
        try await wait { access.pending.count == 2 }
        try verify(access.first?.id == request.id)
        queued.0.terminate()
        try await wait { access.waitingCount == 1 }
        try await access.phone.invite(host: "127.0.0.1")
        let code = access.phone.code!
        let mac = try await LinkedMac.pair(code: code)
        try verify(access.phone.paired && access.phone.code == nil)
        do { _ = try await LinkedMac.pair(code: code); throw LocalFailure("Pairing code replay") }
        catch is LinkFailure {}
        let pending = try await mac.pending()
        try verify(pending.first?.id == request.id)
        do { try await mac.decide(id: request.id, allowed: ["unrelated"]); throw LocalFailure("Overshared") }
        catch is LinkFailure {}
        do { try await mac.reportEmpty(id: request.id); throw LocalFailure("Invalid empty report") }
        catch is LinkFailure {}
        let batches = ApprovalBatch.group(request.items)
        try verify(batches.count == 1)
        var selected = ApprovalSelection()
        selected.toggle(batches[0].ids)
        selected.toggle([other.id])
        try await mac.decide(id: request.id, allowed: selected.contents(for: request).map(\.id))
        try await answer(waiting, status: .approved, ids: [note.id])
        do { try await mac.decide(id: request.id, allowed: [note.id]); throw LocalFailure("Reused approval") }
        catch is LinkFailure {}
        let audit = try await mac.history()
        try verify(audit.first?.titles == [note.title] && audit.first?.device == "iPhone")
        print("PASS real CLI, locked start, one-use pairing, TLS, subset approval, receipt and replay")

        let storage = try SQL(Library.database)
        let entry = audit[0]
        try verify(entry.outcome == "已允许" && entry.candidates == 2 && entry.characters == choice.text.count)
        try verify(entry.canReview == true)
        try verify(try await mac.review(receipt: entry.id, position: 0) == choice)
        for index in [-1, 1] {
            do { _ = try await mac.review(receipt: entry.id, position: index); throw LocalFailure("Unapproved index") }
            catch is LinkFailure {}
        }
        let raw = try storage.run("SELECT receipt FROM access_history WHERE id=?", [entry.id])[0]["receipt"]
        try verify(!raw.contains("周四下午") && !raw.contains("材料待确认"))
        try verify(!String(decoding: try JSONEncoder().encode(entry), as: UTF8.self).contains("proofs"))
        try storage.run("INSERT OR REPLACE INTO policy VALUES('manual','off')")
        do { _ = try await mac.review(receipt: entry.id, position: 0); throw LocalFailure("Hidden original") }
        catch is LinkFailure {}
        try storage.run("DELETE FROM policy WHERE key='manual'")
        print("PASS approved excerpt, visibility, bounds and metadata-only journal")
        try storage.run("CREATE TRIGGER simulate_failure BEFORE INSERT ON access_history BEGIN SELECT RAISE(ABORT, 'full'); END")
        let failed = try client()
        try await wait { access.first != nil }
        do {
            try await mac.decide(id: access.first!.id, allowed: [note.id])
            throw LocalFailure("Phone received success after a failed audit write")
        } catch is LinkFailure {}
        try await answer(failed, status: .unavailable)
        try storage.run("DROP TRIGGER simulate_failure")
        try verify(try await mac.history().count == audit.count)
        print("PASS audit failure stops delivery and reports failure to phone")

        let noMatches = try client(query: "#暂缺")
        try await wait { access.first != nil }
        try await mac.reportEmpty(id: access.first!.id)
        try await answer(noMatches, status: .approved)
        try verify(try await mac.history().first?.outcome == "已告知无结果")
        let staleEmpty = try client(query: "#工具")
        try await wait { access.first != nil }
        try verify(access.first?.items.isEmpty == true)
        let id = UUID(), text = "加入清单 #工具/园艺"
        for _ in 0..<2 { try await mac.save(id: id, text: text, created: Date().timeIntervalSince1970) }
        do { try await mac.reportEmpty(id: access.first!.id); throw LocalFailure("Stale empty report") }
        catch is LinkFailure {}
        try await answer(staleEmpty, status: .unavailable)
        print("PASS explicit empty report and change while deciding")
        try verify(try await mac.tags().contains("工具"))
        try verify(try await mac.list(query: "#工具").map(\.id) == ["iphone-" + id.uuidString])
        let outdated = try client()
        try await wait { access.first != nil }
        _ = try await local.save("重新安排时间 #改期", file: nil, prior: note.capture)
        do { try await mac.decide(id: access.first!.id, allowed: [note.id]); throw LocalFailure("Stale approval") }
        catch is LinkFailure {}
        try await answer(outdated, status: .unavailable)
        do { _ = try await mac.review(receipt: entry.id, position: 0); throw LocalFailure("Replayed edited content") }
        catch is LinkFailure {}
        try verify(try await local.search("#设计").count == 1)
        try verify(try await mac.list(query: "#改期").count == 1)
        try await checkPhoneOriginals(mac)
        try await checkPhoneMedia(mac)
        try await checkPhoneMemory(mac)
        let rejected = try client()
        try await wait { access.first != nil }
        try await access.respond(id: access.first!.id, allowed: [])
        try await answer(rejected, status: .denied)
        let locked = try client()
        try await wait { access.first != nil }
        active = false
        access.lock()
        try await answer(locked, status: .denied)
        do { _ = try await mac.pending(); throw LocalFailure("Locked phone read") } catch is LinkFailure {}
        do { _ = try await mac.list(scope: "project"); throw LocalFailure("Locked memory read") } catch is LinkFailure {}
        let healthDestination = try await mac.healthDestination()
        let fixture = HealthReading(id: "fixture-sleep", start: 1000, end: 1100, source: "fixture", value: "example")
        let change = HealthDelta(type: "demo", title: "Example", added: [fixture])
        let batch = HealthSyncProgress(completed: 2, total: 7, changes: 1)
        try await mac.sendHealth(change, generation: healthDestination, progress: batch)
        try await mac.sendHealth(change, generation: healthDestination, progress: batch)
        let latest = try await MacHealthStore.shared.summary()
        try verify(latest.batch == batch)
        let received = try await MacHealthStore.shared.groups()
        try verify(received.count == 1 && received.first?.count == 1)
        do { _ = try await mac.history(); throw LocalFailure("Health upload unlocked history") } catch is LinkFailure {}
        do { _ = try await mac.list(); throw LocalFailure("Health upload unlocked browsing") } catch is LinkFailure {}
        try await MacHealthStore.shared.clear()
        print("PASS paired write-only health sync on a locked desktop, replay and read isolation")
        try await checkJournalSync(mac)
        active = true
        try access.phone.revoke()
        try await access.phone.invite(host: "127.0.0.1")
        let second = try await LinkedMac.pair(code: access.phone.code!)
        try await second.disconnect()
        try verify(!access.phone.paired)
        do { _ = try await second.list(); throw LocalFailure("Revoked phone read") } catch is LinkFailure {}
        do { _ = try await second.healthDestination(); throw LocalFailure("Revoked health upload") } catch is LinkFailure {}
        print("PASS idempotent capture, tag edit, stale preview, denial, disconnect, lock, revocation")
        access.stop()
        try await checkExpiry(preferences)
        try await pluginCheck(preferences)
        try await automaticReadCheck(preferences)
    }

    private static func checkExpiry(_ preferences: UserDefaults) async throws {
        // Shorten only the idle request. Pairing and manual approvals have their own time budget.
        let access = LocalAccess(preferences: preferences, lifetime: 1)
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        try await answer(client(), status: .expired)
        access.setEnabled(false)
        try await answer(client(), status: .denied)
        let receipts = try await LocalStore.shared.auditHistory()
        try verify(Set(receipts.map(\.outcome)).isSuperset(of: ["已允许", "已拒绝", "已断开", "已超时", "未交付", "已取消"]))
        print("PASS expiry, disabled requests and audit")
    }

    private static func checkApprovalSelection() throws {
        let first = LinkedItem(id: "1", kind: "session", title: "集合", text: "周六", source: "Codex", created: 1)
        let second = LinkedItem(id: "2", kind: "session", title: "返程", text: "周日", source: "Codex", created: 2)
        let note = LinkedItem(id: "3", kind: "note", title: "备注", text: "集合点", source: "手记", created: 3)
        var request = LinkedRequest(id: "review", client: "Codex", purpose: "核对行程", query: "集合", scope: "all",
                                    expires: 90, items: [first, note, second], limit: 6)
        let groups = ApprovalBatch.group(request.items)
        try verify(groups.map(\.ids) == [["1", "2"], ["3"]])
        var selection = ApprovalSelection()
        try verify(!request.mayRepeat && selection.contents(for: request).isEmpty)
        request.identity = "行程助手"
        try verify(request.mayRepeat)
        selection.toggle(groups[0].ids)
        try verify(selection.contents(for: request) == [first, second])
        selection.period = .hour
        selection.toggle(groups[0].ids)
        try verify(selection.ids.isEmpty && selection.period == nil)
        let wire = try JSONEncoder().encode(StudioReply(items: [first, note], oneTimeIDs: [note.id]))
        let reply = try JSONDecoder().decode(StudioReply.self, from: wire)
        let mixed = try AgentCandidates.studio(reply, term: request.query, scope: .all)
        request = LinkedRequest(id: "remote", client: "Codex", purpose: "核对行程", query: "集合", scope: "all",
                                expires: 90, items: mixed.items, identity: "行程助手", limit: 6)
        let literal = request.items[0].id
        let related = request.items[1].id
        try verify(mixed.oneTimeIDs == [related] && related != note.id)
        selection.toggle([literal])
        try verify(request.permitsRepeat(selection.ids, oneTimeIDs: mixed.oneTimeIDs))
        selection.period = .hour
        selection.toggle([related])
        try verify(selection.period == nil && !request.permitsRepeat(selection.ids, oneTimeIDs: mixed.oneTimeIDs))
        selection.toggle([literal])
        try verify(!request.permitsRepeat(selection.ids, oneTimeIDs: mixed.oneTimeIDs))
        let old = try JSONDecoder().decode(StudioReply.self, from: JSONEncoder().encode(StudioReply(items: [first, note])))
        let missing = try AgentCandidates.studio(old, term: request.query, scope: .all)
        try verify(!request.permitsRepeat([], oneTimeIDs: missing.oneTimeIDs))
        try verify(!request.permitsRepeat([literal], oneTimeIDs: missing.oneTimeIDs))
        try verify(try AgentCandidates.studio(old, term: "#行程", scope: .all).oneTimeIDs.isEmpty)
        do {
            _ = try AgentCandidates.studio(StudioReply(items: [first], oneTimeIDs: [note.id]), term: "集合", scope: .all)
            throw LocalFailure("Accepted a one-time restriction for an item outside this page")
        } catch is LinkFailure {}
        print("PASS Studio selection, mixed one-time evidence, legacy host and repeat reset")
    }

    private struct Plugin {
        let client = Process()
        let input = Pipe(), output = Pipe()
        init(_ host: LocalAgent, token: String? = nil) throws {
            client.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            client.arguments = ["-IB", "Connectors/plugins/personos-local/personos.py", "mcp", "--plugin", host.id]
            client.environment = ["PERSONOS_HOME": Library.support.path, "HOME": Library.support.path]
            if let token { client.environment?["PERSONOS_CODEX_TOKEN"] = token }
            client.standardInput = input
            client.standardOutput = output
            try client.run()
        }
        func call(_ name: String, _ args: [String: Any]) throws {
            let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                       "io.modelcontextprotocol/clientCapabilities": [:]]
            let request: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                "params": ["name": name, "arguments": args, "_meta": meta]]
            try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data([10]))
        }
        @MainActor func expect(_ status: String, excerpt: String? = nil, line: Int = #line) async throws {
            let raw = await Task.detached { [output] in output.fileHandleForReading.availableData }.value
            let reply = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
            let result = reply?["result"] as? [String: Any]
            let data = result?["structuredContent"] as? [String: Any]
            try verify(data?["status"] as? String == status, line: line)
            let items = data?["items"] as? [[String: Any]] ?? []
            if status != "approved" { try verify(items.isEmpty, line: line) }
            if let excerpt {
                try verify(items.count == 1 && (items[0]["text"] as? String)?.contains(excerpt) == true, line: line)
            }
        }
    }

    private final class Rules: PAConfigurationStore {
        var data: Data?
        func read() throws -> Data? { data }
        func replace(_ data: Data) throws { self.data = data }
        func remove() throws { data = nil }
    }

    private static func checkSemanticReference() throws {
        let anchor = "住宿发票交给财务"
        let body = String(repeating: "🐳云", count: 5200) + anchor
        let hit = OriginalVectors.Hit(item: "demo", kind: "语义相近", segment: "segment-1", version: 3,
                                      excerpt: anchor, citations: nil)
        let row = DBRow(values: ["id": "note", "item_id": "demo", "version": "3", "kind": "journal", "body": body])
        let ref = try AgentReference(hit: hit, text: body, hint: hit.excerpt, turn: nil)
        let recovered = try JSONDecoder().decode(AgentReference.self, from: JSONEncoder().encode(ref))
        let excerpt = try recovered.excerpt(row, topic: "报销").text
        try verify(excerpt.contains(anchor) && excerpt.unicodeScalars.count <= 8000)
        let quote = OriginalVectors.Hit(item: "demo", kind: "引文", segment: "segment-1", version: 3,
                                        excerpt: anchor, citations: [.init(id: "turn-2", role: "user", at: "2026-01-01T00:00:00Z")])
        var session = row.values
        session["kind"] = "conversation"
        let quoteRef = try AgentReference(hit: quote, text: body, hint: body, turn: 2)
        let saved = try JSONDecoder().decode(AgentReference.self, from: JSONEncoder().encode(quoteRef))
        try verify(try saved.excerpt(DBRow(values: session), topic: "报销").text == anchor)
        let otherTurn = String(body.dropLast(anchor.count))
        let other = try AgentReference(hit: quote, text: body, hint: otherTurn, turn: 1)
        try verify(try !other.excerpt(DBRow(values: session), topic: "报销").text.contains(anchor))
        let unverified = try AgentReference(hit: hit, text: body, hint: "未授权的模型摘要", turn: nil)
        try verify(try !unverified.excerpt(row, topic: "报销").text.contains("未授权的模型摘要"))
        do {
            _ = try AgentReference(hit: hit, text: body, hint: "不在原件里的引文", turn: 2)
            throw LocalFailure("Accepted a citation missing from the original")
        } catch is LinkFailure {}
        var revised = row.values
        revised["version"] = "4"
        do {
            _ = try recovered.excerpt(DBRow(values: revised), topic: "报销")
            throw LocalFailure("Replayed a semantic receipt against a different version")
        } catch is LinkFailure {}
        let time = 1_767_225_600.0
        let reply = "财务已核准" + String(repeating: "🪴", count: 9_000)
        let turns = [SessionTurn(role: "user", text: body, at: time),
                     SessionTurn(role: "assistant", text: reply, at: time + 1),
                     SessionTurn(role: "user", text: "无关内容", at: time + 2)]
        session["body"] = turns.map(\.text).joined(separator: "\n")
        let material = DBRow(values: session)
        let multi = OriginalVectors.Hit(item: "demo", kind: "引文", segment: "segment-2", version: 3,
            excerpt: anchor, citations: [.init(id: "turn-0", role: "user", at: "2026-01-01T00:00:00Z"),
                                        .init(id: "turn-0", role: "user", at: "2026-01-01T00:00:00Z"),
                                        .init(id: "turn-1", role: "assistant", at: "2026-01-01T00:00:01Z"),
                                        .init(id: "turn-2", role: "assistant", at: "2026-01-01T00:00:02Z")])
        let bound = try AgentReference(hit: multi, row: material, turns: turns)
        let proof = try JSONEncoder().encode(bound)
        try verify(!String(decoding: proof, as: UTF8.self).contains(anchor))
        let checked = try JSONDecoder().decode(AgentReference.self, from: proof)
        let output = try checked.excerpt(material, topic: "报销", turns: turns).text
        try verify(output.unicodeScalars.count <= 8000 && output.contains(anchor) && output.contains("财务已核准"))
        try verify(output.contains("user · 2026-01-01T00:00:00") && output.contains("assistant · 2026-01-01T00:00:01"))
        try verify(checked.evidence?.map(\.index) == [0, 1] && !output.contains("无关内容"))
        let raw = OriginalVectors.Hit(item: "demo", kind: "引文", segment: "segment-3", version: 3,
            excerpt: anchor, citations: [
                .init(id: "turn-0000", role: "user", at: "2026-01-01T00:00:00Z",
                      offset: 10400, length: anchor.unicodeScalars.count),
                .init(id: "turn-0001", role: "assistant", at: "2026-01-01T00:00:01Z", offset: 0, length: 5)
            ], raw: true)
        let located = try AgentReference(hit: raw, row: material, turns: turns)
        let slices = try located.excerpt(material, topic: "报销", turns: turns).text
        try verify(slices.contains(anchor) && slices.contains("财务已核准") && !slices.contains("🪴"))
        for changed in [SessionTurn(role: "assistant", text: reply + "改", at: time + 1),
                        SessionTurn(role: "user", text: reply, at: time + 1),
                        SessionTurn(role: "assistant", text: reply, at: time + 2)] {
            do {
                _ = try checked.excerpt(material, topic: "报销", turns: [turns[0], changed])
                throw LocalFailure("Replayed a changed secondary citation")
            } catch is LinkFailure {}
        }
        print("PASS Unicode anchors, multi-turn roles, timestamps, scalar budget and receipt revalidation")
    }

    private static func semanticReadCheck(_ access: LocalAccess, _ plugin: Plugin) async throws {
        let local = LocalStore.shared
        func request(_ text: String, scope: String = "note") -> AgentQuery {
            AgentQuery(client: "Codex", purpose: "核对差旅", query: text, scope: scope, limit: 5)
        }
        try verify(request("报销").valid && AgentQuery.hybridTopic("报销", in: .note) == "报销")
        try verify(AgentQuery.hybridTopic("", in: .all) == nil && AgentQuery.hybridTopic("#计划", in: .all) == nil)
        try verify(AgentQuery.hybridTopic("/Documents/Invoice", in: .file) == nil)
        try checkSemanticReference()
        guard ProcessInfo.processInfo.environment["PERSONOS_TEST_ENCODER"] == "1" else {
            print("SKIP optional semantic approval fixture without the local model")
            return
        }
        let text = "出差的费用可以凭发票找财务拿回来。"
        let original = try await local.save(text, file: nil)
        let privateNote = try await local.save(text + " 仅本机", file: nil, syncJournal: false)
        let query = ["purpose": "核对差旅", "scope": "note", "query": "报销"]
        try verify(try await local.linkedItems(scope: .note, query: "报销", limit: 5, sharedOnly: true).allSatisfy { $0.id != original.id })
        try verify(try await local.linkedItems(scope: .web, query: "报销", limit: 5).allSatisfy { $0.id != original.id })
        // Earlier checks populate a larger archive. Let the first background sync finish
        // before starting an approval ticket with a short expiry.
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while true {
            let ready = try await local.linkedItems(scope: .note, query: "报销", limit: 5)
            if ready.contains(where: { $0.id == original.id }) { break }
            guard ContinuousClock.now < deadline else { throw LocalFailure("No semantic match after initial indexing") }
            try await Task.sleep(for: .milliseconds(250))
        }
        let page = try await local.phonePage(scope: "note", query: "报销", limit: 5, offset: 0)
        try verify(page.oneTimeIDs.contains(original.id) && !page.oneTimeIDs.contains(privateNote.id))
        // The same query must not silently expand a signed application's automatic read.
        try plugin.call("context_read", query)
        try await plugin.expect("approved")
        try verify(try await local.auditHistory().first?.titles.isEmpty == true)
        try await access.setAutomaticScopes([], for: .codex)
        try plugin.call("context_read", query)
        try await wait { access.first != nil }
        guard let ticket = access.first, let shown = ticket.items.first(where: { $0.id == original.id }) else {
            throw LocalFailure("Missing semantic approval candidate")
        }
        try verify(!ticket.mayRepeat && !ticket.items.contains { $0.id == privateNote.id })
        try verify(!access.canRepeat(ticket.id, selected: [original.id]))
        try verify(shown.text == text && shown.originalURL == nil && shown.ownerTags == nil)
        try await access.respond(id: ticket.id, allowed: [original.id])
        try await plugin.expect("approved", excerpt: text)
        try verify(try await local.reviewExcerpt(receipt: ticket.id, position: 0) == shown)

        let signed = try Plugin(.codex, token: try await access.createIdentity(name: "差旅测试"))
        defer { signed.client.terminate() }
        try signed.call("context_read", query)
        try await wait { access.first?.identity != nil }
        let verified = access.first!
        try verify(verified.items.contains { $0.id == original.id })
        do {
            try await access.respond(id: verified.id, allowed: [original.id], duration: 5)
            throw LocalFailure("Allowed a timed grant on a related-only match")
        } catch is LinkFailure {}
        try verify(access.grants.isEmpty)
        try await access.respond(id: verified.id, allowed: [])
        try await signed.expect("denied")

        let direct = try await local.save("报销流程", file: nil)
        let secondDirect = try await local.save("报销清单", file: nil)
        let supplement = AgentCandidates(items: [shown])
        func mergedPage(_ offset: Int) async throws -> [LinkedItem] {
            try await local.originalCandidates(scope: .note, term: "报销", limit: 2, offset: offset,
                                               phone: false, sharedOnly: true, context: supplement).items
        }
        let firstPage = try await mergedPage(0)
        let secondPage = try await mergedPage(2)
        try verify(firstPage.count == 2 && firstPage[1].id == original.id && secondPage.count == 1)
        try verify(Set((firstPage + secondPage).map(\.id)) == [direct.id, secondDirect.id, original.id])
        try await local.remove(direct.id)
        try await local.remove(secondDirect.id)
        try plugin.call("context_read", query)
        try await wait { access.first != nil }
        let second = access.first!
        try await local.access("local-journal:" + original.id, enable: false)
        do {
            try await access.respond(id: second.id, allowed: [original.id])
            throw LocalFailure("Delivered a withdrawn semantic match")
        } catch is LinkFailure {}
        try await plugin.expect("unavailable")
        do {
            _ = try await local.reviewExcerpt(receipt: ticket.id, position: 0)
            throw LocalFailure("Recovered a withdrawn semantic match")
        } catch is LinkFailure {}
        try await local.remove(original.id)
        try await local.remove(privateNote.id)
        try await access.setAutomaticScopes([.note], for: .codex)
        print("PASS hybrid approval, literal automatic reads, private journals, source verification and withdrawal")
    }

    private static func automaticReadCheck(_ preferences: UserDefaults) async throws {
        let local = LocalStore.shared
        try await local.access(LocalAgent.codex.key, enable: true)
        let entry = try await local.save("栀子计划 周日下午开放", file: nil)
        let rules = Rules()
        var signed = false, biometrics = false, active = true
        let access = LocalAccess(preferences: preferences, lifetime: 4, ruleStore: rules,
            verifyPlugin: { host, pid, fd in signed && host == .codex && pid > 0 && fd >= 0 },
            authenticate: { _, _ in biometrics })
        access.sessionActive = { active }
        var wakes = 0
        access.wake = { wakes += 1 }
        access.start()
        defer { access.stop() }
        access.setEnabled(true)
        let codex = try Plugin(.codex)
        defer { codex.client.terminate() }
        let query = ["purpose": "核对时间", "scope": "note", "query": "栀子计划"]
        try verify(access.automaticReads.isEmpty)
        do {
            try await access.setAutomaticScopes([.note], for: .codex)
            throw LocalFailure("Unauthenticated expansion")
        } catch is LinkFailure {}
        biometrics = true
        try await access.setAutomaticScopes([.note], for: .codex)
        try verify(access.automaticScopes(for: .claude).isEmpty && rules.data != nil)
        func manual(_ request: [String:String]) async throws {
            try codex.call("context_read", request)
            try await wait { access.first != nil }
            try await access.respond(id: access.first!.id, allowed: [])
            try await codex.expect("denied")
        }
        try await manual(query)
        try verify(try await local.auditHistory().first?.signedApplication == nil)
        signed = true
        try await manual(["purpose":"跨范围", "scope":"all", "query":"栀子计划"])
        try verify(try await local.auditHistory().first?.signedApplication == "Codex")
        try await semanticReadCheck(access, codex)
        let before = wakes
        try codex.call("context_read", query)
        try await codex.expect("approved", excerpt: "周日下午开放")
        try verify(wakes == before && access.waitingCount == 0)
        let receipt = try await local.auditHistory().first
        try verify(receipt?.outcome == "自动允许" && receipt?.signedApplication == "Codex")
        try await local.access("local-journal:" + entry.id, enable: false)
        let denied = try await local.linkedItems(scope: .note, query: "栀子计划", limit: 5, sharedOnly: true)
        try verify(denied.isEmpty)
        try codex.call("context_read", query)
        try await codex.expect("approved")
        try verify(try await local.auditHistory().first?.titles.isEmpty == true)
        active = false
        access.lock()
        try codex.call("context_read", query)
        try await wait { access.waitingCount == 1 }
        try verify(access.first == nil)
        access.declineWaiting()
        try await codex.expect("denied")
        active = true
        access.resume()
        try verify(access.automaticScopes(for: .codex) == [.note])
        try await access.setAutomaticScopes(Set(ContextScope.allCases).subtracting([.all]), for: .codex)
        try codex.call("context_read", ["purpose":"跨类别", "scope":"all", "query":"栀子计划"])
        try await codex.expect("approved")
        biometrics = false
        try await access.setAutomaticScopes([], for: .codex)
        try await manual(query)
        try verify(access.automaticReads.isEmpty)
        biometrics = true
        try await access.setAutomaticScopes([.web], for: .codex)
        access.stop()
        let restored = LocalAccess(preferences: preferences, ruleStore: rules)
        restored.sessionActive = { true }
        restored.start()
        defer { restored.stop() }
        try verify(restored.automaticScopes(for: .codex) == [.web])
        restored.disconnect(.codex)
        try verify(restored.automaticReads.isEmpty)
        print("PASS signed application rules, scope separation, private journals, lock, persisted policy and revocation")
    }

    static func pluginCheck(_ preferences: UserDefaults) async throws {
        let local = LocalStore.shared
        var confirmations = 0
        let access = LocalAccess(preferences: preferences, lifetime: 3, authenticate: { _, _ in confirmations += 1; return true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        let plugin = try Plugin(.codex)
        defer { plugin.client.terminate() }
        let query = ["purpose": "核对开馆日", "scope": "note", "query": "蓝鲸展虚构样例 开放"]
        try plugin.call("context_read", query)
        try await plugin.expect("denied")
        access.setEnabled(true)
        // A write hidden in an otherwise valid read must be rejected at the socket.
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.currentDirectoryURL = Library.support
        process.arguments = ["-IB", "-c", """
            import json, socket
            request = dict(operation="save", plugin="codex", text="不应保存", requestID="old_plugin",
                           client="Codex", purpose="读写边界", scope="note", query="蓝鲸展", limit=1)
            with socket.socket(socket.AF_UNIX) as s:
                s.settimeout(2)
                s.connect('access.sock')
                s.sendall(json.dumps(request).encode() + bytes([10]))
                print(s.makefile().readline())
            """]
        process.standardOutput = output
        try process.run()
        try await answer((process, output), status: .invalid)
        try verify(access.waitingCount == 0 && confirmations == 0)
        try verify(try await local.search("不应保存").isEmpty)
        print("PASS write rejected without a prompt or save")
        try await access.phone.invite(host: "127.0.0.1")
        let phone = try await LinkedMac.pair(code: access.phone.code!)
        let entry = try await local.save("蓝鲸展虚构样例\n周六开放 #海洋", file: nil, syncJournal: false)
        try verify(try await local.linkedItems(scope: .note, query: "蓝鲸展虚构样例 不存在", limit: 3).isEmpty)
        try verify(try await local.linkedItems(scope: .session, query: "蓝鲸展虚构样例 开放", limit: 3).isEmpty)
        let long = String(repeating: "纸", count: 10500) + "周六开放"
        let excerpt = LinkedItem.excerpt(long, matching: "蓝鲸展 开放")
        try verify(excerpt.contains("周六开放") && excerpt.unicodeScalars.count <= 8000)
        let hit = LinkedItem(id: "example", kind: "note", title: "蓝鲸展", text: excerpt, source: "示例", created: 0)
        try verify(hit.preview(matching: "蓝鲸展 开放").contains("周六开放"))
        try plugin.call("context_read", query)
        try await wait { access.first != nil }
        guard let ticket = access.first else { throw LocalFailure("Missing approval request") }
        try verify(ApprovalSelection().contents(for: ticket).map(\.id) == [entry.id])
        do {
            try await access.respond(id: ticket.id, allowed: [entry.id], duration: 60)
            throw LocalFailure("Unsigned grant")
        } catch is LinkFailure {}
        try verify(access.grants.isEmpty && confirmations == 0)
        try await access.respond(id: ticket.id, allowed: [])
        try await plugin.expect("denied")
        try plugin.call("context_read", query)
        try await wait { access.first != nil }
        try await phone.decide(id: access.first!.id, allowed: [entry.id])
        try await plugin.expect("approved", excerpt: "周六开放")
        try verify(access.grants.isEmpty)
        // A second host has to make its own request, even after an iPhone-approved read.
        let claude = try Plugin(.claude)
        defer { claude.client.terminate() }
        try claude.call("context_read", query)
        try await wait { access.first?.client == "Claude Code" }
        try verify(access.first?.items.map(\.id) == [entry.id])
        try await access.respond(id: access.first!.id, allowed: [entry.id])
        try verify(confirmations == 1 && access.grants.isEmpty)
        try await claude.expect("approved", excerpt: "周六开放")
        print("PASS approved excerpt delivered to Codex and separately approved for Claude Code")
        try await syncedLookup(local, access, plugin, claude)
        let signed = try Plugin(.codex, token: try await access.createIdentity(name: "插件测试"))
        defer { signed.client.terminate() }
        try signed.call("context_read", query)
        try await wait { access.first?.identity != nil }
        try await access.respond(id: access.first!.id, allowed: [entry.id], duration: 60)
        try await signed.expect("approved")
        try verify(try await phone.grants().count == 1)
        try signed.call("context_read", query)
        try await signed.expect("approved")
        access.disconnect(.codex)
        try verify(try await phone.grants().isEmpty)
        try await phone.disconnect()
        print("PASS plugin phone approval, signed plugin grant and scoped revocation")
        try plugin.call("context_read", query)
        try await wait { access.first != nil }
        try await local.access(LocalAgent.codex.key, enable: false)
        access.disconnect(.codex)
        try await plugin.expect("denied")
        try plugin.call("context_read", query)
        try await plugin.expect("denied")
        try verify(access.waitingCount == 0)
        try claude.call("context_read", query)
        try await wait { access.first?.client == "Claude Code" }
        access.disconnect(.claude)
        try await claude.expect("denied")
        print("PASS disconnect rejects running and future plugin reads and preserves other hosts")
    }

    private static func syncedLookup(_ local: LocalStore, _ access: LocalAccess, _ codex: Plugin, _ claude: Plugin) async throws {
        let samples: [(LocalAgent, String, String, Plugin)] = [
            (.codex, "灯塔", """
            {"type":"session_meta","payload":{"id":"trip-demo"}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"海岬灯塔 · 联调样例 F47K。本周六的参观集合时间改到下午四点二十五分，集合地点是南侧红色信箱旁。"}]}}
            """, claude),
            (.claude, "书店", """
            {"type":"user","sessionId":"trip-demo","message":{"role":"user","content":"海岬书店 · 联调样例 F47K。周日中午在北门集合。"}}
            """, codex)
        ]
        for (host, place, transcript, _) in samples {
            let url = Library.support.appendingPathComponent("rollout-" + place + ".jsonl").resolvingSymlinksInPath()
            try Data(transcript.utf8).write(to: url)
            guard let file = AgentFile(url) else { throw LocalFailure("Missing sample") }
            let records = try file.captures(from: host)
            try await local.access(host.key, enable: true)
            try verify(try await local.commitAgentFile(file, captures: records, for: host) == 1)
            try verify(try await local.commitAgentFile(file, captures: records, for: host) == 0)
        }
        for (host, place, _, reader) in samples {
            try reader.call("context_read", ["purpose": "核对集合地点", "scope": "session",
                                             "query": "海岬" + place + " F47K", "limit": 1])
            try await wait { access.first != nil }
            try verify(access.first?.items.count == 1 && access.first?.items.first?.source == host.name)
            guard let ticket = access.first, let item = ticket.items.first else { throw LocalFailure("No result") }
            try await access.respond(id: ticket.id, allowed: [item.id])
            try await reader.expect("approved", excerpt: host == .codex ? "下午四点二十五分，集合地点是南侧红色信箱旁" : "周日中午在北门")
        }
        print("PASS Codex and Claude Code transcript import, duplicate suppression, two-term retrieval and exact answers")
    }
}
