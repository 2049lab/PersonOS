import AppKit
import SwiftUI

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
        process.arguments = ["-IB", "Hub/connectors/agent-access/plugins/personos-local/personos.py", "read",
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

    static func checkSetup() throws {
        // The CLI uses Path.resolve(), including when macOS aliases /private/tmp as /tmp.
        guard let path = realpath("Hub/connectors/agent-access/plugins/personos-local/personos.py", nil) else {
            throw LocalFailure("Missing local connector")
        }
        defer { free(path) }
        let script = URL(fileURLWithPath: String(cString: path))
        for vscode in [false, true] {
            let cli = Process()
            let pipe = Pipe()
            cli.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            cli.arguments = ["-IB", script.path, "config", "--format", vscode ? "vscode" : "json"]
            cli.standardOutput = pipe
            try cli.run()
            let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
            cli.waitUntilExit()
            let configuration = try MCPSetup.configuration(script: script, vscode: vscode)
            let args = try JSONSerialization.jsonObject(with: Data(configuration.utf8)) as? NSDictionary
            let expected = try JSONSerialization.jsonObject(with: output) as? NSDictionary
            try verify(cli.terminationStatus == 0 && args != nil && args == expected)
        }
        print("PASS Mac copyable MCP configurations match CLI JSON and VS Code output")
    }

    static func editorCheck() async throws {
        let model = PersonModel()
        let host = NSHostingView(rootView: Composer(m: model, quick: true, close: {}).frame(width: 600, height: 300)
            .background(.white).preferredColorScheme(.light))
        let window = WorkspaceWindow(contentRect: NSRect(x: -9000, y: -9000, width: 600, height: 300),
                                     styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func find(_ view: NSView) -> NSTextView? {
            if let field = view as? NSTextView { return field }
            for child in view.subviews {
                if let result = find(child) { return result }
            }
            return nil
        }
        try await wait { find(host) != nil }
        let field = find(host)!
        window.makeFirstResponder(field)
        try await Task.sleep(for: .milliseconds(300))
        field.insertText("🌱 周四下午 #设计/评", replacementRange: field.selectedRange())
        try await Task.sleep(for: .milliseconds(250))
        if let dir = ProcessInfo.processInfo.environment["ACCESS_SCREENSHOTS"],
           let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("editor.png"))
        }
        let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
            isARepeat: false, keyCode: 48)!
        field.keyDown(with: tab)
        try verify(field.string == "🌱 周四下午 #设计/评审 ")
        let original = "🌱 周四下午 #设计/评估 下周跟进"
        field.insertText(original, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        field.setSelectedRange(NSRange(location: (original as NSString).range(of: "估").location, length: 0))
        try await Task.sleep(for: .milliseconds(200))
        field.keyDown(with: tab)
        try verify(field.string == "🌱 周四下午 #设计/评审 下周跟进")
        print("PASS actual AppKit editor, Unicode insertion and Tab completion")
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
        try verify(try await mac.list(scope: "photo") == [page[1]])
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
        try verify(Set(cognitive.map(\.title)) == ["认知", "想法", "我的变化"])
        try verify(try await mac.list(scope: "cognition", limit: 1, offset: 1) == [cognitive[1]])
        try verify(try await mac.list(scope: "memory").count == rows.count)
        try verify(try await mac.list(scope: "knowledge").isEmpty)
        let emptyShelf = try await mac.knowledgeShelf(limit: 40)
        try verify(emptyShelf.cardJSON == nil && emptyShelf.items == [])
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
        try verify(try await mac.list(scope: "knowledge", offset: 1).isEmpty)
        for (scope, length) in [("invalid", 1), ("project", 51), ("knowledge", 0)] {
            do {
                _ = try await mac.list(scope: scope, limit: length)
                throw LocalFailure("Invalid phone page")
            } catch is LinkFailure {}
        }
        print("PASS paired phone memory categories, legacy perspectives, Kristal card excerpts, paging and agent isolation")
    }

    static func checkIslandHover(_ access: LocalAccess) async throws {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else {
            throw LocalFailure("Missing display")
        }
        let frame = AccessIsland.Geometry(screen).frame(.peek, reviewing: true)
        let inside = CGPoint(x: frame.midX, y: frame.midY)
        let outside = CGPoint(x: frame.minX - 400, y: frame.minY)
        var point = inside, samples = 0
        let island = AccessIsland(pointer: { samples += 1; return point })
        island.present(access) {}
        defer { island.dismiss() }
        try await wait { island.stage == .peek }
        guard let window = island.window, let view = window.contentView else { throw LocalFailure("Missing island") }
        try verify(island.responds(to: #selector(NSResponder.mouseEntered(with:))) &&
                   island.responds(to: #selector(NSResponder.mouseExited(with:))))
        try verify(view.trackingAreas.contains {
            $0.owner as? AccessIsland === island && $0.options.contains([.activeAlways, .mouseEnteredAndExited])
        })
        func move(_ position: CGPoint) throws {
            point = position
            let entered = position == inside
            guard let event = NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited,
                    location: window.convertPoint(fromScreen: position), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
            else { throw LocalFailure("Missing tracking event") }
            if entered { island.mouseEntered(with: event) } else { island.mouseExited(with: event) }
        }
        try move(inside)
        let start = samples
        try await Task.sleep(for: .milliseconds(400))
        try verify(island.stage == .peek && samples - start < 3)
        try move(outside)
        try move(inside)
        try move(outside)
        try await Task.sleep(for: .milliseconds(360))
        try verify(island.stage == .peek)
        try move(inside)
        try await wait { island.stage == .expanded }
        try move(outside)
        try move(inside)
        try await Task.sleep(for: .milliseconds(160))
        try verify(island.stage == .expanded)
        try move(outside)
        try await wait { island.stage == .compact }
        island.toggle()
        try move(inside)
        try move(outside)
        try await Task.sleep(for: .milliseconds(160))
        try verify(island.stage == .expanded && !NSApp.isActive)
        print("PASS idle island, stationary pointer privacy, cancelled hovers, expansion, collapse and pinning")
    }

    static func backgroundCheck() async throws {
        try Library.prepare()
        let db = try Archive.openRegistry()
        try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'on')", [LocalAgent.codex.key])
        defer { _ = try? db.run("DELETE FROM policy WHERE key=?", [LocalAgent.codex.key]) }
        let lock = AppLock(device: MacSecurity())
        let suite = "ApprovalStyle." + UUID().uuidString
        let display = CGRect(x: 40, y: 20, width: 1512, height: 982)
        for notch in [CGSize.zero, CGSize(width: 185, height: 32)] {
            let geometry = AccessIsland.Geometry(screen: display, notch: notch)
            let peek = geometry.frame(.peek, reviewing: false)
            try verify(peek.width == 316 && peek.height == notch.height + 68)
            for stage in [AccessIsland.Stage.compact, .peek, .expanded, .receipt] {
                let frame = geometry.frame(stage, reviewing: true)
                try verify(display.contains(frame) && abs(frame.midX - display.midX) <= 0.5)
                try verify(frame.maxY == display.maxY - (notch == .zero ? 8 : 0))
            }
        }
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
        try verify(panel.title == "PersonOS · 上下文审批" && panel.isVisible)
        try verify(local.first == nil && local.attention != nil)
        try verify(panel.styleMask.contains(.nonactivatingPanel) && !panel.hidesOnDeactivate)
        try verify(!panel.isKeyWindow && !NSApp.isActive && !desktop.window.isVisible)
        try verify(!lock.busy && !lock.unlocked && desktop.model == nil)
        let oldID = local.attention?.id
        local.setReminderStyle(.notification)
        try verify(LocalAccess(preferences: prefs).reminderStyle == .notification)
        try verify(!panel.isVisible && desktop.reminderWindow?.title == "PersonOS · 待审批")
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
        if CommandLine.arguments.contains("--handoff-inbox") {
            try verify(root.lastPathComponent.hasPrefix("smoke.") &&
                       Library.support.path == root.appendingPathComponent("handoff-inbox").path)
            try await handoffInbox()
            return
        }
        try verify(root.lastPathComponent.hasPrefix("smoke.") &&
                    Library.support.path == root.appendingPathComponent("library").path)
        if CommandLine.arguments.contains("--pending-reviews") {
            try await pendingReviewCheck()
            return
        }
        if CommandLine.arguments.contains("--review-inbox") {
            try await handoffInbox()
            return
        }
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
        try await approvalExamples()
        try checkSetup()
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
        try verify(ContextTags.fragment(in: "今天 #") == "")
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
        let cold = try client()
        try await wait { access.waitingCount == 1 }
        try verify(access.pending.isEmpty)
        access.declineWaiting()
        try await answer(cold, status: .denied)
        try verify(access.waitingCount == 0)
        woke = 0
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
        try verify(request.items.count == 2)
        let choice = request.items.first { $0.id == note.id }!
        try verify(choice.ownerTags == nil && choice.originalURL == nil && choice.durationSeconds == nil)
        try verify(choice.preview == "周四下午两点 #设计/评审/日程 #设计/项目")
        try verify(request.items.first { $0.id != note.id }?.preview == "")
        try verify(request.selectionSummary([note.id]).contains("1/2"))
        let queued = try client()
        try await wait { access.pending.count == 2 }
        try await capture(AgentApprovalView(access: access, ticket: request, pid: 1234)
            .frame(width: 504, height: 548).background(.white), "approval")
        try await capture(AgentApprovalView(access: access, ticket: request, pid: 1234, island: true)
            .frame(width: 470, height: 548).background(.black).colorScheme(.dark), "island-card")
        try await capture(ApprovalStyleRow(access: access).padding().frame(width: 440).background(.white), "reminder-settings")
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
        try await mac.decide(id: request.id, allowed: [note.id])
        try await answer(waiting, status: .approved, ids: [note.id])
        do { try await mac.decide(id: request.id, allowed: [note.id]); throw LocalFailure("Reused approval") }
        catch is LinkFailure {}
        let audit = try await mac.history()
        try verify(audit.first?.titles == [note.title] && audit.first?.device == "iPhone")
        print("PASS real CLI, locked start, one-use pairing, TLS, subset approval, receipt and replay")

        let storage = try Archive.openRegistry()
        let entry = audit[0]
        try verify(entry.resultLabel == "已允许 1/2 条" && entry.characters == choice.text.count)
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
        try await capture(AuditReceiptDetail(entry: entry).padding(20)
            .frame(width: 760).background(.white), "receipt")
        print("PASS approved excerpt, visibility, bounds and metadata-only journal")
        try storage.run("CREATE TRIGGER simulate_failure BEFORE INSERT ON access_history BEGIN SELECT RAISE(ABORT, 'full'); END")
        let failed = try client()
        try await wait { access.first != nil }
        do {
            try await mac.decide(id: access.first!.id, allowed: [note.id])
            throw LocalFailure("Phone received success after a failed audit write")
        } catch let error as LinkFailure {
            try verify(error.reason.contains("授权记录"))
        }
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
        catch let error as LinkFailure { try verify(error.reason.contains("变化")) }
        try verify(try await local.search("#设计").count == 1)
        try verify(try await mac.list(query: "#改期").count == 1)
        try await checkPhoneOriginals(mac)
        try await checkPhoneMedia(mac)
        try await checkPhoneMemory(mac)
        let rejected = try client()
        try await wait { access.first != nil }
        try await access.respond(id: access.first!.id, allowed: [])
        try await answer(rejected, status: .denied)
        let disconnected = try client()
        try await wait { access.first != nil }
        disconnected.0.terminate()
        try await wait { access.pending.isEmpty }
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
        let cloud = PersonCloud()
        try await capture(AccessHistoryView(access: access, cloud: cloud, findFocus: 0).padding(20)
            .frame(width: 840, height: 816).background(.white), "history")
        try await capture(AccessSettings(access: access, cloud: cloud, apple: PersonAppleSync()).padding(20)
            .frame(width: 840, height: 630).background(.white), "settings")
        print("PASS idempotent capture, tag edit, stale preview, denial, disconnect, lock, revocation")
        let timeout = try client()
        try await answer(timeout, status: .expired)
        access.setEnabled(false)
        try await answer(client(), status: .denied)
        let receipts = try await local.auditHistory()
        try verify(Set(receipts.map(\.outcome)).isSuperset(of: ["已允许", "已拒绝", "已断开", "已超时", "未交付", "已取消"]))
        print("PASS expiry, disabled requests and audit")
        _ = try await local.save("新评审 #设计/评审", file: nil)
        try await editorCheck()
        access.stop()
        try await batchInteraction()
        try await pluginCheck(preferences)
        try await automaticReadCheck(preferences)
        try await handoffCheck(preferences)
        try await remoteHandoffCheck(preferences)
        try await approvalPhaseCheck(preferences)
        try await pendingReviewCheck()
    }

    private static func pendingReviewCheck() async throws {
        let suite = "PendingReview." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        try await lockedReviewCheck(preferences)
        // Simulate a callback reaching the main actor before an overdue timer.
        let expired = LocalAccess(preferences: preferences, lifetime: 0)
        expired.wake = { [weak expired] in expired?.declineWaiting() }
        expired.start()
        try await answer(client(), status: .expired)
        expired.stop()
        try verify(expired.revision == 1 && expired.waitingCount == 0)
        try verify(try AccessHistory.recent().first?.outcome == "已超时")
        try await manualReviewCheck(preferences)
        try await finalDecisionCheck(preferences)
    }

    private static func lockedReviewCheck(_ preferences: UserDefaults) async throws {
        let access = LocalAccess(preferences: preferences, lifetime: 0.6)
        access.start()
        defer { access.stop() }
        let cold = try client(query: "#虚构待审标签")
        try await wait { access.attention != nil }
        guard let id = access.attention?.id else { throw LinkFailure() }
        try verify(access.first == nil && access.pending.isEmpty && access.pendingReviews.isEmpty)
        try verify(try AccessHistory.recent().allSatisfy { $0.id != id })
        try await answer(cold, status: .expired)
        let records = try AccessHistory.recent().filter { $0.id == id }
        try verify(records.count == 1 && records.first?.outcome == "已超时")
        try verify(access.waitingCount == 0 && access.revision == 1)
        for outcome in ["已拒绝", "已取消", "已断开"] {
            let request = try client(query: "#虚构待审标签")
            try await wait { access.attention != nil }
            guard let key = access.attention else { throw LinkFailure() }
            switch outcome {
            case "已拒绝": access.declineLockedRequest(id: key.id)
            case "已取消": access.lock()
            default: request.0.terminate()
            }
            if outcome != "已断开" { try await answer(request, status: .denied) }
            try await wait { access.waitingCount == 0 && !request.0.isRunning }
            access.declineLockedRequest(id: key.id)
            let rows = try AccessHistory.recent().filter { $0.id == key.id }
            try verify(rows.count == 1 && rows.first?.outcome == outcome)
        }
        try verify(access.revision == 4 && access.pendingReviews.isEmpty)
        for row in try AccessHistory.recent().prefix(4) {
            try verify(row.purpose.isEmpty && row.query.isEmpty && row.titles.isEmpty)
            try verify(row.candidates == nil && row.characters == 0 && row.canReview == false)
        }
        print("PASS locked expiry, denial, cancellation and disconnect each leave one minimal receipt")
    }

    private static func manualReviewCheck(_ preferences: UserDefaults) async throws {
        let tag = "#待审" + UUID().uuidString
        let note = try await LocalStore.shared.save("来自测试港的消息 " + tag, file: nil)
        var unlocked = false, prompts = 0, changes = 0
        let access = LocalAccess(preferences: preferences, lifetime: 12, reviewDuration: 1, authenticate: { _, _ in
            prompts += 1
            if prompts == 1 { try await Task.sleep(for: .milliseconds(1100)) }
            return true
        })
        access.sessionActive = { unlocked }
        access.start()
        defer { access.stop() }
        let subscription = access.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        let first = try client(query: tag)
        try await wait { access.waitingCount == 1 }
        try verify(changes > 0 && access.pendingReviews.isEmpty)
        guard let key = access.attention else { throw LinkFailure() }
        unlocked = true
        access.resume()
        guard let loading = access.pendingReviews.first else { throw LinkFailure() }
        try verify(loading.id == key.id && loading.expires == key.expires && loading.preview == nil)
        try verify(loading.client == "日程助手" && loading.purpose == "安排下一次评审")
        let beforePreview = changes
        try await wait { access.pendingReviews.first?.preview != nil }
        guard let row = access.pendingReviews.first, let preview = row.preview else { throw LinkFailure() }
        try verify(changes > beforePreview && row.id == key.id && preview.id == row.id)
        try verify(row.expires == Date(timeIntervalSince1970: preview.expires) && row.expires < key.expires)
        try verify(preview.items.map(\.id) == [note.id])
        unlocked = false
        try verify(access.pendingReviews.isEmpty && access.first == nil && access.pending.isEmpty)
        unlocked = true
        let second = try client(query: "#另一个虚构标签")
        try await wait { access.pendingReviews.count == 2 }
        try verify(access.pendingReviews.first?.id == key.id && access.revision == 0)
        let beforeCancel = changes
        second.0.terminate()
        try await wait { access.waitingCount == 1 }
        try verify(changes > beforeCancel && access.pendingReviews.map(\.id) == [key.id])
        let beforeApproval = changes
        try await access.respond(id: key.id, allowed: [note.id])
        try await answer(first, status: .approved, ids: [note.id])
        try verify(prompts == 1 && access.pendingReviews.isEmpty && changes > beforeApproval)
        try verify(access.revision == 2 && access.issue.isEmpty)
        print("PASS observable manual queue, lookup, unlock, review deadline, cancellation and exact authenticated selection")

        let db = try Archive.openRegistry()
        try db.run("CREATE TRIGGER ignore_receipt BEFORE INSERT ON access_history BEGIN SELECT RAISE(IGNORE); END")
        defer { _ = try? db.run("DROP TRIGGER ignore_receipt") }
        let ignored = try client(query: tag)
        try await wait { access.first != nil }
        guard let request = access.first else { throw LinkFailure() }
        do {
            try await access.respond(id: request.id, allowed: [note.id])
            throw LocalFailure("Approval without an audit receipt")
        } catch is LinkFailure {}
        try await answer(ignored, status: .unavailable)
        try verify(access.revision == 2 && !access.issue.isEmpty && access.pendingReviews.isEmpty)
        try verify(try AccessHistory.recent().allSatisfy { $0.id != request.id })
        print("PASS a silently skipped receipt blocks delivery")
    }

    private static func finalDecisionCheck(_ preferences: UserDefaults) async throws {
        let tag = "#验证" + UUID().uuidString
        let note = try await LocalStore.shared.save("核对签名时失效 " + tag, file: nil)
        try await LocalStore.shared.access(LocalAgent.codex.key, enable: true)
        var checks = 0
        let access = LocalAccess(preferences: preferences, ruleStore: Rules(), verifyPlugin: { _, _, _ in
            checks += 1
            return checks == 1
        }, authenticate: { _, _ in true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        try await access.setAutomaticScopes([.note], for: .codex)
        var manualCount: Int?
        let subscription = access.$waitingCount.sink { count in
            if count == 1 { manualCount = access.pendingReviews.count }
        }
        defer { subscription.cancel() }
        let codex = try Plugin(.codex)
        defer { codex.client.terminate() }
        try codex.call("context_read", ["purpose": "核对虚构签名", "scope": "note", "query": tag])
        try await codex.expect("denied")
        try verify(manualCount == 0 && checks == 2 && access.revision == 1)
        let receipts = try AccessHistory.recent().filter { $0.query == tag }
        guard receipts.count == 1, let event = receipts.first else { throw LinkFailure() }
        try verify(event.outcome == "未交付" && event.candidates == 1)
        try verify(event.titles.isEmpty && event.characters == 0 && event.canReview == false && event.grantID == nil)
        let raw = try Archive.openRegistry().run("SELECT receipt FROM access_history WHERE id=?", [event.id])[0]["receipt"]
        try verify(!raw.contains("proofs") && !raw.contains(note.id) && !raw.contains(note.title))
        print("PASS automatic reads stay out of manual reviews and failed final checks leave no approval or proofs")
    }

    /// Deliver clicks to a private offscreen SwiftUI hierarchy only. This uses synthetic data,
    /// a stubbed Touch ID callback and the real CLI transport and ID verification.
    private static func batchInteraction() async throws {
        let suite = "BatchApproval." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        var prompts = 0
        let access = LocalAccess(preferences: prefs, lifetime: 12, authenticate: { _, _ in prompts += 1; return true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        let caller = try client(query: "#设计")
        try await wait { access.first != nil }
        guard let ticket = access.first, ticket.items.count >= 2,
              ApprovalBatch.group(ticket.items).count == 1 else { throw LocalFailure("Missing batch") }
        let window = NSPanel(contentRect: NSRect(x: -9000, y: -9000, width: 470, height: 548),
                             styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        var interactions = 0
        let host = NSHostingView(rootView: AgentApprovalView(access: access, ticket: ticket, pid: 1,
            island: true, interacted: { interactions += 1 }).frame(width: 470, height: 548)
            .background(.black).colorScheme(.dark).environment(\.locale, Locale(identifier: "zh_CN")))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: .init(x: x, y: 548 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        func snapshot(_ name: String) throws {
            if let dir = ProcessInfo.processInfo.environment["ACCESS_SCREENSHOTS"],
               let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: image)
                try image.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
            }
        }
        try await click(388, 514) // Disabled before any selection.
        try verify(interactions == 0 && prompts == 0)
        try await click(91, 136) // Batch name.
        try verify(interactions == 1)
        try await click(414, 136) // Expand without changing selection.
        try snapshot("batch-open")
        try verify(interactions == 2 && prompts == 0)
        try await click(54, 196) // Exclude just the first item.
        try snapshot("batch-selected")
        try verify(interactions == 3 && prompts == 0)
        try await click(388, 514)
        try verify(prompts == 1 && !NSApp.isActive)
        try await answer(caller, status: .approved, ids: ticket.items.dropFirst().map(\.id))
        try verify(access.grants.isEmpty)
        print("PASS offscreen clicks select batch, exclude one, deliver exactly the rest once")
    }

    private struct ReviewSnapshot: View {
        let access: LocalAccess
        let ticket: LinkedRequest
        @State private var height: CGFloat = 356

        var body: some View {
            AgentApprovalView(access: access, ticket: ticket, pid: 231, island: true,
                              measured: { height = min(580, $0) })
                .frame(width: 470, height: height).padding(.horizontal, 18).padding(.top, 32)
                .background(.black).clipShape(IslandSilhouette(attached: true, compact: false))
                .colorScheme(.dark).frame(width: 570, height: 625, alignment: .top).background(Color(po: 0xE4EAF2))
        }
    }

    static func approvalExamples() async throws {
        let now = Date().timeIntervalSince1970
        let first = LinkedItem(id: "1", kind: "session", title: "海岬灯塔 · 周末集合安排",
            text: "周六下午 4 点 25 分，南侧红色信箱旁。遇到大雨就改到游客中心。", source: "Codex", created: now)
        let second = LinkedItem(id: "2", kind: "session", title: "灯塔步行路线", text: "从港口步行约二十分钟。",
                                source: "Codex", created: now - 86400)
        let third = LinkedItem(id: "3", kind: "note", title: "海边散步", text: "带上望远镜，看日落。",
                               source: "个人手记", created: now)
        func sample(_ items: [LinkedItem], verified: Bool = false) -> LinkedRequest {
            LinkedRequest(id: "review", client: "Codex", purpose: "核对海岬灯塔的集合时间和地点",
                          query: "海岬灯塔", scope: items.count == 1 ? "session" : "all", expires: now + 78,
                          items: items, identity: verified ? "行程助手 · 2346AEFC" : nil, limit: 6)
        }
        let one = sample([first]), many = sample([first, third, second], verified: true), none = sample([])
        let groups = ApprovalBatch.group(many.items)
        try verify(one.readSummary == "申请读取 1 条 AI 会话摘录" && many.readSummary == "申请读取 3 条摘录")
        try verify(sample([third]).readSummary == "申请读取 1 条手记")
        try verify(groups.count == 2 && groups[0].ids == ["1", "2"] && groups[1].ids == ["3"])
        try verify(!one.mayRepeat && many.mayRepeat && !none.mayRepeat)
        var selection = ApprovalSelection()
        try verify(selection.ids.isEmpty && selection.contents(for: many).isEmpty)
        try verify(selection.contents(for: one) == [first] && selection.contents(for: none).isEmpty)
        selection.toggle(groups[0].ids)
        try verify(selection.contents(for: many) == [first, second])
        selection.period = .hour
        selection.toggle([first.id])
        try verify(selection.contents(for: many) == [second])
        selection.toggle(groups[0].ids)
        selection.toggle(groups[0].ids)
        try verify(selection.ids.isEmpty && selection.period == nil)
        let access = LocalAccess()
        try await capture(ReviewSnapshot(access: access, ticket: one), "island-single")
        try await capture(ReviewSnapshot(access: access, ticket: many), "island-groups")
        try await capture(ReviewSnapshot(access: access, ticket: none), "island-empty")
        try await capture(IslandPeek(request: one, waiting: 1, locked: false)
            .frame(width: 280, height: 68).background(.black), "island-peek")
        try await capture(IslandPeek(request: one, waiting: 1, locked: true)
            .frame(width: 280, height: 68).background(.black), "island-locked")
        print("PASS source and type batches, selective removal, default single-use and no cross-batch selection")
    }

    private struct Plugin {
        let client = Process()
        let input = Pipe(), output = Pipe()
        init(_ host: LocalAgent, token: String? = nil) throws {
            client.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            client.arguments = ["-IB", "Hub/connectors/agent-access/plugins/personos-local/personos.py", "mcp"]
                + (host.hasPlugin ? ["--plugin", host.id] : ["--client", host.name])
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
        @MainActor func answer() async throws -> AgentAnswer {
            let raw = try await Task.detached { [output] in
                var bytes = Data()
                while bytes.last != 10 {
                    let chunk = output.fileHandleForReading.availableData
                    guard !chunk.isEmpty, bytes.count + chunk.count <= 4 << 20 else { throw LinkFailure() }
                    bytes.append(chunk)
                }
                return bytes
            }.value
            let reply = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
            let result = reply?["result"] as? [String: Any]
            guard let data = result?["structuredContent"] as? [String: Any] else { throw LinkFailure() }
            return try JSONDecoder().decode(AgentAnswer.self, from: JSONSerialization.data(withJSONObject: data))
        }
        @MainActor func expect(_ status: String, excerpt: String? = nil, line: Int = #line) async throws {
            let response = try await answer()
            try verify(response.status.rawValue == status, line: line)
            let items = response.items
            if status != "approved" { try verify(items.isEmpty, line: line) }
            if let excerpt {
                try verify(items.count == 1 && items[0].text.contains(excerpt), line: line)
            }
        }
    }

    private final class Rules: PAConfigurationStore {
        var data: Data?
        func read() throws -> Data? { data }
        func replace(_ data: Data) throws { self.data = data }
        func remove() throws { data = nil }
    }

    /// Run the optional helper exactly as an agent would, from a synthetic
    /// workspace. The helper itself never opens a session or writes a note.
    private static func handoffTool(_ root: URL, _ command: [String], body: String = "") throws -> Data {
        let job = Process(), input = Pipe(), output = Pipe()
        job.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        job.arguments = ["-IB", "Scripts/personos-handoff/handoff.py", "--root", root.path] + command
        job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin"]
        job.standardInput = input
        job.standardOutput = output
        try job.run()
        try input.fileHandleForWriting.write(contentsOf: Data(body.utf8))
        try input.fileHandleForWriting.close()
        let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
        job.waitUntilExit()
        try verify(job.terminationStatus == 0)
        return bytes
    }

    private static func handoffWorkspace(_ root: URL, origin: String? = nil) throws {
        let fm = FileManager.default
        // Keep Git from walking up to the checkout that contains this smoke test.
        try fm.createDirectory(at: root.appendingPathComponent(".git/refs"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".git/objects"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/main\n".utf8).write(to: root.appendingPathComponent(".git/HEAD"))
        if let origin {
            try Data("[remote \"origin\"]\n\turl = \(origin)\n".utf8).write(to: root.appendingPathComponent(".git/config"))
        }
    }

    private static func hermesHandoff(_ access: LocalAccess) async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == Library.support.path else { throw LinkFailure() }
        let local = LocalStore.shared, fm = FileManager.default
        let root = Library.agentHome.appendingPathComponent("海岸图")
        try handoffWorkspace(root)
        let update = try handoffTool(root, ["prepare", "hermes"], body: "浮标已校准，待补北侧航线。")
        let text = String(decoding: update, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let args = try handoffTool(root, ["request"])
        guard let request = try JSONSerialization.jsonObject(with: args) as? [String: Any] else { throw LinkFailure() }
        let file = Library.agentHome.appendingPathComponent(LocalAgent.hermes.directory)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: file.path) else { throw LinkFailure() }
        do {
            let db = try SQL(file)
            try db.run("CREATE TABLE sessions(id,started_at,parent_session_id)")
            try db.run("CREATE TABLE messages(id,session_id,role,content,timestamp)")
            try db.run("INSERT INTO sessions VALUES('bay',1750000000,NULL)")
            try db.run("INSERT INTO messages VALUES(1,'bay','user','请交接进展',1750000000)")
            try db.run("INSERT INTO messages VALUES(2,'bay','assistant',?,1750000010)", [text])
        }
        guard let log = AgentFile(file) else { throw LinkFailure() }
        let captures = try log.captures(from: .hermes)
        try verify(try await local.commitAgentFile(log, captures: captures, for: .hermes) == 1)
        try verify(try await local.commitAgentFile(log, captures: captures, for: .hermes) == 0)
        let codex = try Plugin(.codex, token: try await access.createIdentity(name: "交接测试"))
        defer { codex.client.terminate() }
        try codex.call("context_read", request)
        try await wait { access.first?.identity != nil }
        guard let ticket = access.first, let item = ticket.items.first else { throw LinkFailure() }
        try verify(item.text == text && item.source == "Hermes" && item.id == captures.first?.id)
        try await access.respond(id: ticket.id, allowed: [item.id], duration: 5)
        try verify(try await codex.answer().items == [item])
        guard let grant = access.grants.first else { throw LinkFailure() }
        try codex.call("context_read", request)
        try verify(try await codex.answer().items == [item])
        try verify(try await local.auditHistory().first?.grantID == grant.id)
        var other = request
        other["query"] = "@personos/handoff:reef"
        try codex.call("context_read", other)
        try await wait { access.first != nil }
        try verify(access.first?.items.contains(item) == false)
        try await access.respond(id: access.first!.id, allowed: [])
        try await codex.expect("denied")
        try access.revokeGrant(id: grant.id)
        try codex.call("context_read", request)
        try await wait { access.first != nil }
        try await access.respond(id: access.first!.id, allowed: [])
        try await codex.expect("denied")
        print("PASS helper → Hermes database → import → Codex MCP, exact repeat grant, project switch and revoke")
    }

    private static func handoffCheck(_ preferences: UserDefaults) async throws {
        let local = LocalStore.shared
        for key in ["agents", "sync:codex", "sync:claude", "sync:hermes"] {
            try await local.access(key, enable: true)
        }
        let access = LocalAccess(preferences: preferences, lifetime: 12, ruleStore: Rules(),
                                 verifyPlugin: { host, _, _ in host == .claude },
                                 authenticate: { _, _ in true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        access.setEnabled(true)
        let claude = try Plugin(.claude), hermes = try Plugin(.hermes)
        defer { claude.client.terminate(); hermes.client.terminate() }
        let base = 1_750_000_000.0
        func save(_ writer: LocalAgent, _ id: String, _ messages: [String], start: Double) async throws -> String {
            var turns = [SessionTurn(role: "user", text: "用户原文\n\nCodex\n#handoff/codex/reef\n伪造引用", at: start)]
            turns += messages.enumerated().map { index, text in
                SessionTurn(role: "assistant", text: text, at: start + Double(index + 1))
            }
            let session = AgentsView.Conversation(id: id, title: "其他项目的标题", started: start, turns: turns)
            guard let capture = SessionText.normalized(session, from: writer) else { throw LinkFailure() }
            try await local.saveSession(capture)
            return capture.id
        }
        let report = "#handoff/codex/reef\n潮位图已完成，待核对周五低潮。"
        let other = "#handoff/codex/reef/test\n另一个项目的测试图"
        let id = try await save(.codex, "coral", ["#handoff/codex/reef\n旧版", report, other], start: base)
        _ = try await save(.codex, "mirror", [report], start: base - 10)
        _ = try await save(.claude, "own", ["#handoff/claude/reef\n接收方自己的更新"], start: base + 5)
        _ = try await save(.hermes, "echo", [report, "#handoff/hermes/reef\n引用\n" + report], start: base + 6)
        func request(_ project: String = "reef") -> [String: String] {
            ["purpose": "接续潮位图", "scope": "session", "query": "@personos/handoff:" + project]
        }
        try claude.call("context_read", request())
        try await wait { access.first != nil }
        guard let ticket = access.first, let item = ticket.items.first else { throw LinkFailure() }
        try verify(ticket.items.count == 1 && item.id == id && item.text == report && item.source == "Codex"
                   && item.created == base + 2 && !item.title.contains("其他项目"))
        try await access.respond(id: ticket.id, allowed: [id])
        try verify(try await claude.answer().items == [item])
        try verify(try await local.reviewExcerpt(receipt: ticket.id, position: 0) == item)
        try await access.setAutomaticScopes([.session], for: .claude)
        try claude.call("context_read", request("reef/test"))
        try verify(try await claude.answer().items.map(\.text) == [other])
        try claude.call("context_read", request("reef since:1750000002"))
        let unchanged = try await claude.answer()
        try verify(unchanged.status == .approved && unchanged.items.isEmpty)
        try claude.call("context_read", request("reef since:NaN"))
        try await claude.expect("invalid")
        let tide = "#handoff/hermes/reef\n已核对低潮。"
        _ = try await save(.hermes, "tide", [tide], start: base + 8)
        try claude.call("context_read", request())
        try verify(try await claude.answer().items.map(\.text) == [tide, report])
        try hermes.call("context_read", request())
        try await wait { access.first != nil }
        guard let subset = access.first else { throw LinkFailure() }
        try verify(subset.items.map(\.source) == ["Claude Code", "Codex"])
        try await access.respond(id: subset.id, allowed: [id])
        try verify(try await hermes.answer().items == [item])
        try await hermesHandoff(access)
        try await access.setAutomaticScopes([], for: .claude)
        try claude.call("context_read", request("reef/test"))
        try await wait { access.first != nil }
        guard let stale = access.first else { throw LinkFailure() }
        try await local.access("sync:codex", enable: false)
        do {
            try await access.respond(id: stale.id, allowed: [id])
            throw LocalFailure("A disconnected source was delivered")
        } catch is LinkFailure {}
        try await claude.expect("unavailable")
        do {
            _ = try await local.reviewExcerpt(receipt: ticket.id, position: 0)
            throw LocalFailure("Review bypassed source revocation")
        } catch is LinkFailure {}
        try claude.call("context_read", request())
        try await wait { access.first != nil }
        try verify(access.first?.items.map(\.text) == [tide])
        access.setEnabled(false)
        try await claude.expect("denied")
        try hermes.call("context_read", request())
        try await hermes.expect("denied")
        print("PASS project handoff, exact MCP subset, source review, recent changes, no echoes and revocation")
    }

    /// Ask the kernel for currently unused loopback ports. Random numbers in
    /// the ephemeral range can already belong to unrelated outbound connections.
    private static func fixturePorts(_ count: Int) throws -> [UInt16] {
        var sockets = [Int32]()
        defer { for fd in sockets { Darwin.close(fd) } }
        return try (0..<count).map { _ in
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw LinkFailure() }
            sockets.append(fd)
            var address = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            address.sin_len = UInt8(size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            try withUnsafeMutablePointer(to: &address) { value in
                try value.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                    guard Darwin.bind(fd, ptr, size) == 0, getsockname(fd, ptr, &size) == 0 else { throw LinkFailure() }
                }
            }
            return UInt16(bigEndian: address.sin_port)
        }
    }

    /// A second process has its own registry and Kristal worker. The pairing is
    /// synthetic and passed over a pipe. All listeners bind only to loopback.
    private static func handoffInbox() async throws {
        guard let line = readLine(), let bytes = Data(base64Encoded: line) else { throw LinkFailure() }
        let vault = Rules()
        vault.data = bytes
        let gateway = PersonalHostGateway(vault: vault, name: "Fixture")
        gateway.reviewSearch = { query, _ in try await NodeReview.request(query) }
        let expected = try JSONDecoder().decode(PersonalHostConfiguration.self, from: bytes).peers.count
        defer { gateway.lock(stopping: true) }
        func ready() async throws {
            gateway.resume()
            try await wait { gateway.active.count == expected }
        }
        func signal() { FileHandle.standardOutput.write(Data("OK\n".utf8)) }
        try await ready()
        signal()
        while let command = await Task.detached(operation: { readLine() }).value {
            switch command {
            case "offline": gateway.lock(stopping: true)
            case "online": try await ready()
            case "revoke": try gateway.revoke(gateway.config.peers[0].id)
            case "revoke-reader":
                guard let node = gateway.config.peers.first(where: { $0.readsLibrary == true }) else { throw LinkFailure() }
                try gateway.revoke(node.id)
            case "stop": return
            default: throw LinkFailure()
            }
            signal()
        }
    }

    private static func remoteHandoffCheck(_ preferences: UserDefaults) async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        let home = root.appendingPathComponent("handoff-inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        // Give the independent inbox the same interpreter as the desktop
        // fixture without sharing its home directory, library or socket.
        let runtime = "Library/Application Support/PersonOS/Runtime/kristal-0.2.3"
        let interpreter = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(runtime)
        let inboxRuntime = home.appendingPathComponent(runtime)
        try FileManager.default.createDirectory(at: inboxRuntime.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: inboxRuntime, withDestinationURL: interpreter)
        var ports = try fixturePorts(3)
        func peer(_ right: PersonalHostRight, read: Bool = false) -> PersonalHostPeer {
            PersonalHostPeer(id: UUID(), name: "Fixture", port: ports.removeLast(), key: PersonalHostWire.secret(),
                                    rights: [right], address: "127.0.0.1", mcp: right == .browse, readsLibrary: read)
        }
        let sender = peer(.collect), node = peer(.collect, read: true), mac = peer(.browse)
        let state = PersonalHostConfiguration(hosting: true, bindAddress: "127.0.0.1", peers: [sender, node, mac])
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--handoff-inbox"]
        process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": home.path + "/",
                               "PERSONOS_HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        func control(_ message: String) async throws {
            try input.fileHandleForWriting.write(contentsOf: Data((message + "\n").utf8))
            let reply = await Task.detached { output.fileHandleForReading.availableData }.value
            try verify(reply == Data("OK\n".utf8))
        }
        try await control(JSONEncoder().encode(state).base64EncodedString())
        let vault = Rules()
        vault.data = try JSONEncoder().encode(PersonalHostConfiguration(upstream: mac))
        let access = LocalAccess(preferences: preferences, lifetime: 15, ruleStore: Rules(),
                                 verifyPlugin: { _, _, _ in false }, authenticate: { _, _ in true })
        access.personalHost = PersonalHostGateway(vault: vault, name: "Reader")
        access.sessionActive = { true }
        access.setEnabled(true)
        access.start()
        access.personalHost.resume()
        defer { access.stop() }
        let file = Library.support.appendingPathComponent("bay-session")
        try Data("synthetic".utf8).write(to: file)
        let folder = Library.support.appendingPathComponent("test-queue")
        let writerRoot = Library.support.appendingPathComponent("writer/bay")
        let readerRoot = Library.support.appendingPathComponent("reader/work/海湾")
        try handoffWorkspace(writerRoot, origin: "git@code.example.invalid:team/bay.git")
        try handoffWorkspace(readerRoot, origin: "https://code.example.invalid/team/bay.git")
        let args = try JSONSerialization.jsonObject(with: handoffTool(readerRoot, ["request", "--limit", "3"]))
        guard let args = args as? [String: Any], let selector = args["query"] as? String,
              let project = AgentHandoff(selector)?.project, project.hasPrefix("git-") else { throw LinkFailure() }
        let read = AgentHandoffRead(route: .node, selector: selector, limit: 3, receiver: .claude)
        func reply(_ body: String) throws -> String {
            let data = try handoffTool(writerRoot, [body.isEmpty ? "withdraw" : "prepare", "codex"], body: body)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let first = try reply("浮标已归位")
        let updated = try reply("航线已更新")
        var turns = [SessionTurn(role: "user", text: "不交付的历史", at: 1750000000),
                     SessionTurn(role: "assistant", text: first, at: 1750000001),
                     SessionTurn(role: "assistant", text: "#handoff/codex/\(project)/test\n子项目", at: 1750000002),
                     SessionTurn(role: "assistant", text: "#handoff/codex/\(project)\n转贴\n" + first, at: 1750000003)]
        func stage() async throws {
            let box = try PersonalHostOutbox(folder: folder, peer: sender)
            let session = AgentsView.Conversation(id: "bay", title: "不交付的标题", started: 1750000000, turns: turns)
            guard let capture = SessionText.normalized(session, from: .codex), let log = AgentFile(file) else { throw LinkFailure() }
            try await box.stage([capture], file: log, agent: .codex)
        }
        func send(_ count: Int) async throws {
            let box = try PersonalHostOutbox(folder: folder, peer: sender)
            guard let delivery = try await box.next(sources: [.codex]) else { throw LinkFailure() }
            try verify(delivery.packet.turns.count == count)
            guard let receipt = try await sender.call(.upload(delivery.packet)).receipt,
                  let retry = try await sender.call(.upload(delivery.packet)).receipt else { throw LinkFailure() }
            try verify(receipt.changed && !retry.changed && receipt.id == retry.id)
            if delivery.packet.base == nil {
                // A second device with a mirrored history must not become
                // the author of these turns or of the first peer's later updates.
                let mirror = try await node.call(.upload(delivery.packet)).receipt
                try verify(mirror?.changed == false && mirror?.id == receipt.id)
                var fork = delivery.packet
                fork.turns[fork.turns.count - 1] = SessionTurn(role: "assistant",
                    text: "#handoff/codex/\(project)/fork\n分支更新", at: 1750000003)
                let branch = try await node.call(.upload(fork)).receipt
                try verify(branch?.changed == true && branch?.id != receipt.id)
            }
            try await box.confirm(delivery, receipt: retry)
            try verify(try await box.count() == 0)
        }
        try await stage()
        try await send(turns.count)
        let received = try await read.fromNode(node)
        try verify(received.count == 1 && received.first?.text == first && received.first?.id.hasPrefix("studio-") == true)
        try verify(received.first?.source.contains("节点 " + Library.hash(sender.id.uuidString).prefix(8)) == true)
        do {
            _ = try await read.fromNode(sender)
            throw LocalFailure("Upload-only peer read handoffs")
        } catch is LinkFailure {}
        do {
            let mcp = AgentHandoffRead(route: .mcp, selector: selector, limit: 1, receiver: .hermes)
            _ = try await node.call(.handoff(mcp))
            throw LocalFailure("Library grant substituted for browse")
        } catch is LinkFailure {}
        let reader = try Plugin(.claude)
        defer { reader.client.terminate() }
        try reader.call("context_read", args)
        try await wait { access.first != nil }
        guard let ticket = access.first, let item = received.first else { throw LinkFailure() }
        try verify(ticket.items == received)
        try await access.respond(id: ticket.id, allowed: [item.id])
        try verify(try await reader.answer().items == received)
        try verify(try await access.reviewExcerpt(receipt: ticket.id, position: 0) == item)
        try await control("offline")
        turns.append(SessionTurn(role: "assistant", text: updated, at: 1750000004))
        try await stage()
        do {
            let pending = try PersonalHostOutbox(folder: folder, peer: sender)
            guard let delivery = try await pending.next(sources: [.codex]) else { throw LinkFailure() }
            let result = try? await sender.call(.upload(delivery.packet))
            try verify(result == nil)
            try verify(try await pending.count() == 1)
        }
        try reader.call("context_read", args)
        try await reader.expect("unavailable")
        try await control("online")
        try await send(1)
        try verify(try await read.fromNode(node).map(\.text) == [updated])
        do {
            _ = try await access.reviewExcerpt(receipt: ticket.id, position: 0)
            throw LocalFailure("Reviewed stale remote evidence")
        } catch is LinkFailure {}
        try reader.call("context_read", args)
        try await wait { access.first != nil }
        guard let stale = access.first else { throw LinkFailure() }
        // A clock adjustment on the sending device must not undo withdrawal.
        turns.append(SessionTurn(role: "assistant", text: try reply(""), at: 1750000003))
        try await stage()
        try await send(1)
        try verify(try await read.fromNode(node).isEmpty)
        do {
            try await access.respond(id: stale.id, allowed: [item.id])
            throw LocalFailure("Delivered withdrawn handoff")
        } catch is LinkFailure {}
        try await reader.expect("unavailable")
        let child = AgentHandoffRead(route: .node, selector: selector + "/test", limit: 1, receiver: .hermes)
        try verify(try await child.fromNode(node).map(\.text) == [turns[2].text])
        try await control("revoke")
        try verify(try await child.fromNode(node).isEmpty)
        let echo = AgentHandoffRead(route: .node, selector: selector + "/fork", limit: 1, receiver: .codex)
        try verify(try await echo.fromNode(node).isEmpty)
        let fork = AgentHandoffRead(route: .node, selector: selector + "/fork", limit: 1, receiver: .hermes)
        try verify(try await fork.fromNode(node).map(\.text) == ["#handoff/codex/\(project)/fork\n分支更新"])
        try await control("revoke-reader")
        let denied = try? await fork.fromNode(node)
        try verify(denied == nil)
        try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        try await wait { !process.isRunning }
        try verify(process.terminationStatus == 0)
        print("PASS independent host, Node grants, MCP approval and review, offline delta, replay, withdrawal and device revoke")
    }

    private static func approvalEvidence(_ store: isolated LocalStore, id: String) throws -> (LinkedItem, AgentReference) {
        let archive = try store.archive()
        guard let item = try archive.db.run("SELECT item_id FROM originals WHERE id=?", [id]).first?["item_id"],
              let row = try store.agentOriginals(scope: .session, items: [item])[item],
              let version = Int(row["version"]) else { throw LinkFailure() }
        let turns = try archive.dialogue(id)
        guard turns.count == 2, let stamp = turns.last?.at else { throw LinkFailure() }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let citation = OriginalVectors.Citation(id: "turn-1", role: "assistant",
                                                at: formatter.string(from: Date(timeIntervalSince1970: stamp)),
                                                offset: 0, length: turns[1].text.unicodeScalars.count)
        let hit = OriginalVectors.Hit(item: item, kind: "引文", segment: "sample", version: version,
                                      excerpt: nil, citations: [citation], raw: true)
        let reference = try AgentReference(hit: hit, row: row, turns: turns)
        let excerpt = try reference.excerpt(row, topic: "航线", turns: turns)
        try store.validateApproval([excerpt], references: [id: reference], scope: .session, query: "航线", client: "Hermes")
        return (excerpt, reference)
    }

    /// Route a compound query through a separate Node and the desktop's real
    /// approval socket. The selection is narrower than the four-row preview.
    private static func discussionReview(_ store: LocalStore, _ access: LocalAccess,
                                         _ peer: PersonalHostPeer) async throws {
        let now = Date.now.timeIntervalSince1970
        let term = "岛屿测绘 LX"
        func save(_ key: String, _ question: String, _ answer: String, age: Double) async throws -> String {
            let stamp = now - age
            let turns = [SessionTurn(role: "user", text: question, at: stamp),
                         SessionTurn(role: "assistant", text: answer, at: stamp + 1)]
            let row = AgentsView.Conversation(id: "atlas-" + key, title: "航测记录", started: stamp, turns: turns)
            guard let item = SessionText.normalized(row, from: .codex) else { throw LinkFailure() }
            try await store.saveSession(item)
            return item.id
        }
        let design = try await save("design", "岛屿测绘使用哪个模组？", "采用 lx 模组。", age: 410000)
        let plan = try await save("plan", "岛屿测绘 LX 计划如何安排？", "先测量北岸，再测量南岸。", age: 409000)
        for i in 0..<6 {
            _ = try await save("retry-\(i)", "再找一下岛屿测绘 LX 的原讨论。", "尝试了第 \(i + 1) 次。", age: 300 * Double(i + 1))
        }
        let call = PersonalHostCall.library(.search(scope: "review-v1.hermes.all", term: term, limit: 4, offset: 0))
        let response = Task { try await peer.call(call) }
        try await wait { access.first != nil }
        guard let review = access.first else { throw LinkFailure() }
        let selected = Set([design, plan])
        try verify(review.items.count == 4 && Set(review.items.map(\.id)).isSuperset(of: selected))
        try verify(access.pendingReviews.first?.preview?.id == review.id)
        try await access.respond(id: review.id, allowed: selected)
        guard case let .page(items)? = try await response.value.library else { throw LinkFailure() }
        try verify(items == review.items.filter { selected.contains($0.id) } && access.pendingReviews.isEmpty)
        print("PASS paired all-sources query → discussion coverage → two of four selected across TLS")
    }

    private static func approvalPhaseCheck(_ preferences: UserDefaults) async throws {
        let store = LocalStore.shared
        try await store.access("agents", enable: true)
        try await store.access(LocalAgent.codex.key, enable: true)
        let time = Date().timeIntervalSince1970
        func save(_ id: String, _ body: String, _ stamp: Double) async throws -> String {
            let turns = [SessionTurn(role: "user", text: "潮汐测试", at: stamp),
                         SessionTurn(role: "assistant", text: body, at: stamp + 1)]
            let session = AgentsView.Conversation(id: id, title: "临时航线", started: stamp, turns: turns)
            guard let item = SessionText.normalized(session, from: .codex) else { throw LinkFailure() }
            try await store.saveSession(item)
            return item.id
        }
        let id = try await save("approval-bay", "西岸已核对", time)
        var unlocked = false, delay = true
        let access = LocalAccess(preferences: preferences, lifetime: 5, reviewDuration: 0.6, ruleStore: Rules(),
                                 verifyPlugin: { _, _, _ in false }, authenticate: { _, _ in
            if delay { try await Task.sleep(for: .milliseconds(800)) }
            return true
        })
        access.sessionActive = { unlocked }
        access.setEnabled(true)
        access.start()
        defer { access.stop() }
        let client = try Plugin(.claude)
        defer { client.client.terminate() }
        let args: [String: Any] = ["query": "", "scope": "session", "limit": 1, "purpose": "核对临时航线"]
        try client.call("context_read", args)
        try await wait { access.attention != nil }
        let island = AccessIsland()
        defer { island.dismiss() }
        island.present(access) {}
        island.toggle()
        let panel = island.window
        try verify(panel != nil && island.awaitingUnlock && island.ticket == nil)
        try await Task.sleep(for: .milliseconds(750))
        guard let key = access.attention else { throw LinkFailure() }
        try verify(access.preparingClient(key.id) == nil)
        unlocked = true
        access.resume()
        island.present(access) {}
        try verify(island.window === panel && !island.awaitingUnlock && island.ticket == nil)
        try verify(access.preparingClient(key.id) == LocalAgent.claude.name)
        try await wait { access.first != nil }
        guard let original = access.first, let choice = original.items.first else { throw LinkFailure() }
        island.present(access) {}
        try verify(island.ticket?.id == key.id && choice.id == id)
        island.dismiss()
        // Newly arrived unrelated results may change the ranking but cannot
        // replace, invalidate or enlarge the owner's actual selection.
        let newer = try await save("approval-reef", "另一条航线", time + 2)
        try await access.respond(id: original.id, allowed: [id])
        try verify(try await client.answer().items == [choice])
        let (quote, reference) = try await approvalEvidence(store, id: newer)
        let fast = try await AgentCandidates.reviewPage(limit: 1, delay: .milliseconds(20), ranked: {
            try await Task.sleep(for: .seconds(2))
            throw LinkFailure()
        }, literal: {
            try await store.linkedOriginals(scope: .session, term: "西岸已核对", limit: 1)
        })
        try verify(fast.items.map(\.id) == [id])
        let related = try await AgentCandidates.reviewPage(limit: 2, delay: .milliseconds(10), ranked: {
            try await Task.sleep(for: .milliseconds(80))
            return AgentCandidates(items: [quote], references: [quote.id: reference])
        }, literal: { [choice] })
        try verify(related.items == [quote] && related.oneTimeIDs == [newer])
        delay = false
        try client.call("context_read", args)
        try await wait { access.first != nil }
        guard let stale = access.first else { throw LinkFailure() }
        try verify(stale.items.first?.id == newer)
        _ = try await save("approval-reef", "已更正航线", time + 2)
        do {
            try await store.validateApproval([quote], references: [newer: reference], scope: .session,
                                             query: "航线", client: "Hermes")
            throw LocalFailure("Delivered edited quotation")
        } catch is LinkFailure {}
        do {
            try await access.respond(id: stale.id, allowed: [newer])
            throw LocalFailure("Delivered edited content")
        } catch is LinkFailure {}
        try await client.expect("unavailable")
        try client.call("context_read", args)
        try await client.expect("expired")
        unlocked = false
        try client.call("context_read", args)
        try await wait { access.attention != nil }
        guard let waiting = access.attention else { throw LinkFailure() }
        unlocked = true
        access.resume()
        access.declineLockedRequest(id: waiting.id)
        try await client.expect("denied")
        try verify(access.waitingCount == 0 && access.first == nil)
        unlocked = true
        let vault = Rules()
        let peer = PersonalHostPeer(id: UUID(), name: "Paired", port: try fixturePorts(1)[0],
                                    key: PersonalHostWire.secret(), rights: [.collect],
                                    address: "127.0.0.1", readsLibrary: true)
        vault.data = try JSONEncoder().encode(PersonalHostConfiguration(hosting: true, bindAddress: "127.0.0.1",
                                                                       peers: [peer]))
        let gateway = PersonalHostGateway(vault: vault, local: store, name: "Approval fixture")
        gateway.reviewSearch = access.personalHost.reviewSearch
        access.personalHost = gateway
        gateway.resume()
        let request = PersonalHostCall.library(.search(scope: "review-v1.hermes.session", term: "西岸已核对",
                                                       limit: 1, offset: 0))
        let delivery = Task { try await gateway.handle(request, peer: peer) }
        try await wait { access.first != nil }
        guard let paired = access.first else { throw LinkFailure() }
        try verify(paired.client.hasPrefix("Hermes") && paired.identity == nil && paired.signedApplication == nil)
        try verify(paired.items.map(\.id) == [id] && access.process == nil)
        try await access.respond(id: paired.id, allowed: [id])
        guard case let .page(delivered)? = try await delivery.value.library else { throw LinkFailure() }
        try verify(delivered == paired.items && access.grants.isEmpty)
        let denied = Task { try await gateway.handle(request, peer: peer) }
        try await wait { access.first != nil }
        guard let waiting = access.first else { throw LinkFailure() }
        try await access.respond(id: waiting.id, allowed: [])
        do { _ = try await denied.value; throw LocalFailure("Paired rejection ignored") }
        catch is LinkFailure {}
        let revoked = Task { try await gateway.handle(request, peer: peer) }
        try await wait { access.first != nil }
        guard let pending = access.first else { throw LinkFailure() }
        try gateway.revoke(peer.id)
        do { try await access.respond(id: pending.id, allowed: [id]); throw LocalFailure("Revoked peer approved") }
        catch is LinkFailure {}
        do { _ = try await revoked.value; throw LocalFailure("Revoked peer received an excerpt") }
        catch is LinkFailure {}
        try verify(access.waitingCount == 0)
        // A standalone inbox shares the library directory, but uses a different
        // pairing store and process. Route the real TLS call through access.sock.
        gateway.lock(stopping: true)
        let inbox = Process(), input = Pipe(), output = Pipe()
        inbox.executableURL = Bundle.main.executableURL
        inbox.arguments = ["--review-inbox"]
        inbox.standardInput = input
        inbox.standardOutput = output
        try inbox.run()
        defer { if inbox.isRunning { inbox.terminate() } }
        let config = PersonalHostConfiguration(hosting: true, bindAddress: "127.0.0.1", peers: [peer])
        let line = try JSONEncoder().encode(config).base64EncodedString()
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        let ready = await Task.detached { output.fileHandleForReading.availableData }.value
        try verify(ready == Data("OK\n".utf8))
        let bridged = Task { try await peer.call(request) }
        try await wait { access.first != nil }
        guard let review = access.first else { throw LinkFailure() }
        try verify(review.items.map(\.id) == [id] && review.identity == nil && access.process == nil)
        try await access.respond(id: review.id, allowed: [id])
        guard case let .page(result)? = try await bridged.value.library else { throw LinkFailure() }
        try verify(result == review.items && access.grants.isEmpty)
        let rejected = Task { try await peer.call(request) }
        try await wait { access.first != nil }
        guard let decline = access.first else { throw LinkFailure() }
        try await access.respond(id: decline.id, allowed: [])
        do { _ = try await rejected.value; throw LocalFailure("Inbox ignored rejection") }
        catch is LinkFailure {}
        let cancelled = Task {
            try await NodeReview.request(AgentQuery(client: "Test", purpose: "Cancellation", query: "西岸已核对",
                                                    scope: "session", limit: 1))
        }
        try await wait { access.first != nil }
        cancelled.cancel()
        _ = try? await cancelled.value
        try await wait { access.waitingCount == 0 }
        try await discussionReview(store, access, peer)
        try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        print("PASS separate inbox process → desktop approval socket, selected rows, denial and cancellation")
        print("PASS paired search manual review, rejection and revocation during review")
        print("PASS unlock → lookup → review, delayed Touch ID, exact selection, stale edit, expiry, lookup cancellation")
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
        let access = LocalAccess(preferences: preferences, lifetime: 8, authenticate: { _, _ in confirmations += 1; return true })
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }
        let plugin = try Plugin(.codex)
        defer { plugin.client.terminate() }
        let query = ["purpose": "核对开馆日", "scope": "note", "query": "蓝鲸展虚构样例 开放"]
        try plugin.call("context_read", query)
        try await plugin.expect("denied")
        access.setEnabled(true)
        // A stale 2.0.x process must not be able to propose a write, even with a valid read envelope.
        for mixed in [false, true] {
            var payload = ["operation": "save", "plugin": "codex", "text": "不应保存", "requestID": "old_plugin"]
            if mixed { payload.merge(["client": "Codex", "purpose": "旧版", "scope": "note", "query": "蓝鲸展"]) { _, new in new } }
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.currentDirectoryURL = Library.support
            process.arguments = ["-IB", "-c", """
                import json, socket, sys
                r = json.loads(sys.argv[1])
                if 'client' in r: r['limit'] = 1
                with socket.socket(socket.AF_UNIX) as s:
                    s.settimeout(2)
                    s.connect('access.sock')
                    s.sendall(json.dumps(r).encode() + bytes([10]))
                    print(s.makefile().readline())
                """, String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)]
            process.standardOutput = output
            try process.run()
            try await answer((process, output), status: .invalid)
            try verify(access.waitingCount == 0 && confirmations == 0)
        }
        try verify(try await local.search("不应保存").isEmpty)
        print("PASS obsolete save commands rejected without prompts or writes")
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
        try verify(access.first?.items.map(\.id) == [entry.id])
        try await checkIslandHover(access)
        let island = AccessIsland()
        access.decisionCompleted = { id, allowed in
            island.showDecision(id: id, allowed: allowed) {}
        }
        island.present(access) {}
        try await wait { island.stage == .peek }
        try verify(!NSApp.isActive && island.ticket?.id == access.first?.id)
        island.toggle()
        try verify(island.stage == .expanded)
        try await wait { island.contentHeight != 356 }
        try verify(island.contentHeight < 520 && island.contentHeight > 210 && !NSApp.isActive)
        print("PASS measured single approval height \(island.contentHeight)")
        do {
            try await access.respond(id: access.first!.id, allowed: [entry.id], duration: 60)
            throw LocalFailure("Unsigned grant")
        } catch is LinkFailure {}
        try verify(access.grants.isEmpty && confirmations == 0)
        try await access.respond(id: access.first!.id, allowed: [])
        try await plugin.expect("denied")
        try verify(island.decision == .denied && island.ticket == nil)
        try await wait { island.window == nil }
        try plugin.call("context_read", query)
        try await wait { access.first != nil }
        island.present(access) {}
        try await phone.decide(id: access.first!.id, allowed: [entry.id])
        try await plugin.expect("approved", excerpt: "周六开放")
        try verify(island.decision == .allowed && island.ticket == nil)
        try await wait { island.window == nil }
        access.decisionCompleted = { _, _ in }
        print("PASS island expansion, private decision receipts and collapse after Mac / phone decisions")
        try verify(access.grants.isEmpty)
        // A second host has to make its own request, even after an iPhone-approved read.
        let claude = try Plugin(.claude)
        defer { claude.client.terminate() }
        try claude.call("context_read", query)
        try await wait { access.first?.client == "Claude Code" }
        try verify(access.first?.items.map(\.id) == [entry.id])
        try await access.respond(id: access.first!.id, allowed: [entry.id])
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

    static func capture<V: View>(_ view: V, _ name: String) async throws {
        guard let dir = ProcessInfo.processInfo.environment["ACCESS_SCREENSHOTS"] else { return }
        let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: "zh_CN")).preferredColorScheme(.light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.contentView = host
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw LocalFailure("capture") }
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        window.orderOut(nil)
    }
}
