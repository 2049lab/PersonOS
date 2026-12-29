import XCTest
import UIKit
@testable import PersonOS

final class PhoneTests: XCTestCase {
    private var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    @MainActor func testAppAndWidgetHaveBrandAssets() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let widget = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("PersonOSWidget.appex")))
        for bundle in [Bundle.main, widget] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                let mark = try XCTUnwrap(UIImage(named: "PersonMark", in: bundle, compatibleWith: traits))
                XCTAssertEqual(mark.size.width, mark.size.height)
                XCTAssertEqual(mark.renderingMode, .alwaysOriginal)
            }
        }
        XCTAssertEqual(UIImage(named: "PersonWord")?.renderingMode, .alwaysTemplate)
    }

    func testShortcutOnlyOpensScreens() {
        for route in [Shortcut.timeline, .record, .approvals, .health] {
            XCTAssertEqual(Shortcut(url: route.url), route)
        }
        for path in ["personos://health?sync=all", "personos://approvals?allow=all", "personos://record/body", "personos://allow", "https://timeline"] {
            XCTAssertNil(Shortcut(url: URL(string: path)!))
        }
    }

    @MainActor func testOfflineRetentionAndLock() throws {
        let library = NoteLibrary(folder: folder)
        let key = PairingKey(service: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: library.folder) }
        let session = PhoneSession(library: library, key: key)
        XCTAssertNil(session.storageError)
        XCTAssertThrowsError(try session.save(" \n  "))
        try session.save(" 新书\n第二章 ")
        let stored = try XCTUnwrap(session.notes.first)
        XCTAssertEqual(stored.title, "新书")
        XCTAssertEqual(stored.text, "新书\n第二章")
        XCTAssertEqual(try library.load().notes, [stored])
        session.close()
        XCTAssertTrue(session.notes.isEmpty)
        XCTAssertThrowsError(try session.remove(stored))
        XCTAssertThrowsError(try session.save("关闭后禁止保存"))
        let reopened = PhoneSession(library: library, key: key)
        XCTAssertEqual(reopened.notes, [stored])
        try reopened.remove(stored)
        XCTAssertTrue(try library.load().notes.isEmpty)
    }

    @MainActor func testDamagedFileDoesNotHideHealthyNotes() throws {
        let library = NoteLibrary(folder: folder)
        defer { try? FileManager.default.removeItem(at: library.folder) }
        let key = PairingKey(service: UUID().uuidString)
        let session = PhoneSession(library: library, key: key)
        try session.save("周一")
        let damaged = library.folder.appending(path: "damaged.json")
        try Data([0]).write(to: damaged)
        let reopened = PhoneSession(library: library, key: key)
        XCTAssertNotNil(reopened.storageError)
        XCTAssertEqual(reopened.notes, session.notes)
        try reopened.save("周二")
        XCTAssertEqual(try library.load().notes.count, 2)
        XCTAssertEqual(try Data(contentsOf: damaged), Data([0]))
    }

    @MainActor func testRevisionsPreserveDateAndNeverReplaceRemoteCopy() throws {
        let library = NoteLibrary(folder: folder)
        defer { try? FileManager.default.removeItem(at: library.folder) }
        let session = PhoneSession(library: library, key: PairingKey(service: UUID().uuidString))
        try session.save("周日 #生活/花园")
        let original = try XCTUnwrap(session.notes.first)
        try session.save("周一 #生活/外出", replacing: original)
        let edited = try XCTUnwrap(session.notes.first)
        XCTAssertEqual(original.id, edited.id)
        XCTAssertEqual(original.created, edited.created)
        XCTAssertNotEqual(original.exportID, edited.exportID)
        XCTAssertEqual(try library.load().notes, [edited])
        XCTAssertFalse(session.tagPaths.contains("生活/花园"))
        XCTAssertThrowsError(try session.save("过期内容", replacing: original))
        XCTAssertThrowsError(try session.remove(original))
    }

    func testTimelineDoesNotMixMemoryOrDuplicateMatchingCopies() {
        let note = HandNote(id: UUID(), created: Date(), text: "新书")
        let archived = LinkedItem(id: "iphone-" + note.id.uuidString, kind: "note", title: "新书",
                                  text: note.text, source: "iPhone", created: note.created.timeIntervalSince1970)
        let rows = JournalRow.rows(notes: [note], results: [archived, archived], filter: .all, query: "")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.local, note)
        XCTAssertEqual(rows.first?.onMac, true)
        let changed = HandNote(id: note.id, created: note.created, text: "新书第二版")
        XCTAssertEqual(JournalRow.rows(notes: [changed], results: [archived], filter: .all, query: "").count, 2)
        XCTAssertTrue(JournalRow.rows(notes: [note], results: [], filter: .memory, query: "").isEmpty)
        XCTAssertTrue(JournalRow.rows(notes: [note], results: [archived], filter: .phone, query: "其他").isEmpty)
    }

    func testComposerCompletesNestedTagsAtCursor() throws {
        let body = "整理笔记 #阅读/管理 待办"
        let offset = try XCTUnwrap(body.firstIndex(of: "管"))
        let editor = ComposerTags(body, range: offset..<offset)
        XCTAssertEqual(editor.prefix, "阅读/")
        let (text, caret) = editor.inserting("阅读/设计")
        XCTAssertEqual(text, "整理笔记 #阅读/设计 待办")
        XCTAssertEqual(String(text[caret...]), " 待办")
        XCTAssertEqual(ComposerTags("周末", range: nil).inserting(nil).0, "周末 #")
        XCTAssertEqual(ComposerTags("#旅行", range: nil).inserting("旅行/").0, "#旅行/")
        XCTAssertNil(ComposerTags("https://example.org/#阅读", range: nil).prefix)
    }

    func testTagInsertionDuringSelectionUpdate() {
        let old = "Page Three #work/docs"
        let end = old.endIndex
        let shortened = ComposerTags("Page Three", range: end..<end)
        XCTAssertEqual(shortened.inserting(nil).0, "Page Three #")
        let insideEmoji = old.index(after: old.startIndex)
        let changed = ComposerTags("🌱阅读", range: insideEmoji..<insideEmoji)
        XCTAssertEqual(changed.inserting(nil).0, "🌱阅读 #")
    }

    @MainActor func testNestedTagFilteringAndDeletion() throws {
        let library = NoteLibrary(folder: folder)
        defer { try? FileManager.default.removeItem(at: library.folder) }
        let session = PhoneSession(library: library, key: PairingKey(service: UUID().uuidString))
        try session.save("周日 #生活/花园/种子")
        try session.save("周三 #生活方式")
        let rows = JournalRow.rows(notes: session.notes, results: [], filter: .all, query: "#生活")
        XCTAssertEqual(rows.count, 1)
        let note = try XCTUnwrap(rows.first?.local)
        XCTAssertTrue(session.tagPaths.contains("生活/花园"))
        try session.remove(note)
        XCTAssertEqual(session.tagPaths, ["生活方式"])
    }

    func testApprovalPreviewAndEmptyReport() throws {
        let title = "新书"
        let body = title + "\n周末阅读"
        let item = LinkedItem(id: "1", kind: "note", title: title, text: body, source: "手记", created: 0)
        XCTAssertEqual(item.preview, "周末阅读")
        XCTAssertEqual(item.text, body)
        let request = LinkedRequest(id: "a", client: "c", purpose: "查书", query: "", scope: "all",
                                    expires: 30, items: [item])
        XCTAssertTrue(request.selectionSummary(["1"]).contains("1/1"))
        XCTAssertThrowsError(try ApprovalChoice(request, selected: [], reportEmpty: true))
        let empty = LinkedRequest(id: "b", client: "c", purpose: "查书", query: "", scope: "all",
                                  expires: 30, items: [])
        XCTAssertTrue(try ApprovalChoice(empty, selected: [], reportEmpty: true).requiresAuthentication)
        XCTAssertFalse(try ApprovalChoice(empty, selected: []).requiresAuthentication)
        XCTAssertTrue(try ApprovalChoice(request, selected: ["1"]).requiresAuthentication)
    }

    func testLegacyReceipt() throws {
        let old = #"{"id":"a","client":"test","purpose":"read","query":"","scope":"note","device":"iPhone","outcome":"已允许","created":1,"titles":["a"]}"#
        let event = try JSONDecoder().decode(LinkedAudit.self, from: Data(old.utf8))
        XCTAssertNil(event.canReview)
        XCTAssertEqual(event.resultLabel, "已允许")
    }

    func testEditMiddleOfTagAndKeepPunctuation() throws {
        let text = "🌱 #读书/管理/，今天"
        let point = try XCTUnwrap(text.firstIndex(of: "理"))
        let edit = ComposerTags(text, range: point..<point).inserting("读书/管理学")
        XCTAssertEqual(edit.0, "🌱 #读书/管理学，今天")
        XCTAssertEqual(String(edit.0[edit.1...]), "，今天")
        XCTAssertEqual(ContextTags.suggestions(for: "管", paths: ["读书/管理学", "管理", "读书/艺术"]), ["管理", "读书/管理学"])
    }

    func testAuditTitleAndOutcomeFilter() {
        let row = LinkedAudit(id: "demo", client: "Card", purpose: "复盘", query: "周会",
                              scope: "note", device: "iPhone", outcome: "允许", created: 1,
                              titles: ["周一的安排"])
        XCTAssertTrue(row.matches(term: "周一", outcome: "允许"))
        XCTAssertTrue(row.matches(term: "card", outcome: ""))
        XCTAssertFalse(row.matches(term: "card", outcome: "拒绝"))
        XCTAssertFalse(row.matches(term: "手记", outcome: "允许"))
    }

    func testApprovalMatchesPreviewAndExpires() throws {
        let now = Date()
        func request(_ body: String, purpose: String = "查书") -> LinkedRequest {
            let items = ["a", "b"].map {
                LinkedItem(id: $0, kind: "note", title: "书", text: body, source: "手记", created: 10)
            }
            return LinkedRequest(id: "job", client: "助手", purpose: purpose, query: "", scope: "note",
                                 expires: now.timeIntervalSince1970 + 30, items: items)
        }
        let original = request("原文")
        let choice = try ApprovalChoice(original, selected: ["b"])
        XCTAssertEqual(choice.allowed, ["b"])
        XCTAssertTrue(choice.isCurrent(in: [original], now: now))
        XCTAssertFalse(choice.isCurrent(in: [request("不同")], now: now))
        XCTAssertFalse(choice.isCurrent(in: [request("原文", purpose: "其他")], now: now))
        XCTAssertFalse(choice.isCurrent(in: [original], now: now.addingTimeInterval(30)))
        XCTAssertFalse(choice.isCurrent(in: [], now: now))
        XCTAssertThrowsError(try ApprovalChoice(original, selected: ["unknown"]))
        XCTAssertTrue(try ApprovalChoice(original, selected: []).allowed.isEmpty)
    }

    @MainActor func testPairingKeyIsolation() throws {
        let key = PairingKey(service: UUID().uuidString)
        let mac = LinkedMac(name: "测试", host: "127.0.0.1", port: 54000, key: Data(repeating: 1, count: 32))
        XCTAssertNil(try key.load())
        defer { try? key.remove() }
        try key.store(mac)
        XCTAssertThrowsError(try key.store(mac))
        XCTAssertEqual(try key.load()?.key, mac.key)
        try key.remove()
        XCTAssertNil(try key.load())
    }

    @MainActor private func roundTrip(_ session: PhoneSession, _ mac: LinkedMac) async throws {
        func next() async throws -> LinkedRequest {
            for _ in 0..<100 {
                await session.refresh()
                if let request = session.requests.first { return request }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw LinkFailure("No CLI request arrived")
        }
        func notice(_ request: LinkedRequest, relay: LinkRelay) async throws -> ApprovalNotice {
            guard relay.server.hasPrefix("http://127.0.0.1:"),
                  let url = URL(string: relay.server + "/test-inbox/" + request.id) else {
                throw LinkFailure("Expected a local notification fixture")
            }
            for _ in 0..<30 {
                let (data, response) = try await URLSession.shared.data(from: url)
                if (response as? HTTPURLResponse)?.statusCode == 200 {
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                    let notice = try XCTUnwrap(ApprovalNotice(payload))
                    XCTAssertEqual(notice.target(in: session.requests, channel: relay.channel)?.id, request.id)
                    return notice
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw LinkFailure("No notification from relay")
        }
        if mac.relay != nil {
            try await mac.updatePush(token: String(repeating: "a1", count: 32), sandbox: true)
        }
        let shelf = try await mac.knowledgeShelf(limit: 40)
        let json = try XCTUnwrap(shelf.cardJSON)
        let cards = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(cards.map { $0["id"] as? String }, ["canopy"])
        XCTAssertEqual(cards.first?["content"] as? String, "树冠由枝叶构成。")
        XCTAssertNil(shelf.items)
        try session.save("设计评审\n周五午后 #设计/评审/日程")
        let note = try XCTUnwrap(session.notes.first)
        try await mac.save(id: note.id, text: note.text, created: note.created.timeIntervalSince1970)
        let request = try await next()
        let live = try await mac.requestIDs()
        XCTAssertEqual(live, [request.id])
        if let relay = mac.relay {
            XCTAssertTrue(session.viaRelay)
            _ = try await notice(request, relay: relay)
        }
        XCTAssertEqual(request.query, "#设计")
        XCTAssertEqual(request.items.count, 2)
        let item = try XCTUnwrap(request.items.first { $0.id == "iphone-" + note.id.uuidString })
        XCTAssertEqual(item.text, note.text)
        // Wire-level grant from the isolated test peer. No fake biometric success in the app.
        let choice = try ApprovalChoice(request, selected: [item.id])
        XCTAssertTrue(choice.requiresAuthentication)
        try await mac.decide(id: request.id, allowed: choice.allowed)
        let events = try await mac.history()
        let receipt = try XCTUnwrap(events.first)
        XCTAssertEqual(receipt.resultLabel, "已允许 1/2 条")
        XCTAssertEqual(receipt.titles, [item.title])
        XCTAssertEqual(receipt.id, request.id)
        let verified = try await mac.review(receipt: receipt.id, position: 0)
        XCTAssertEqual(verified, item)
        let other = try await next()
        XCTAssertNotEqual(request.id, other.id)
        if let relay = mac.relay {
            let notification = try await notice(other, relay: relay)
            let denied = try await notification.reject(current: { session.mac?.relay?.channel },
                identifiers: { try await mac.requestIDs() },
                submit: { try await mac.decide(id: $0, allowed: []) })
            XCTAssertTrue(denied)
            let remaining = try await mac.requestIDs()
            XCTAssertTrue(remaining.isEmpty)
            try await mac.updatePush(token: nil, sandbox: true)
        } else {
            try await session.respond(other, selected: [])
        }
        let revoked = try await session.unpair()
        XCTAssertTrue(revoked)
    }

    /// Opt-in. test-link.sh injects a one-time invitation to the isolated test Mac.
    @MainActor func testSimulatorToMac() async throws {
        guard let code = ProcessInfo.processInfo.environment["PERSONOS_TEST_LINK"], !code.isEmpty else {
            throw XCTSkip("Use test-link.sh to start the isolated Mac fixture")
        }
        let library = NoteLibrary(folder: folder)
        let key = PairingKey(service: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: library.folder); try? key.remove() }
        let session = PhoneSession(library: library, key: key)
        try await session.pair(code)
        session.close()
        let reopened = PhoneSession(library: library, key: key)
        let mac = try XCTUnwrap(reopened.mac)
        if ProcessInfo.processInfo.environment["PERSONOS_FULL_LINK"] == "1" {
            if let value = ProcessInfo.processInfo.environment["PERSONOS_TEST_OFFLINE_PORT"],
               let port = UInt16(value) {
                for _ in 0..<100 {
                    await reopened.refresh()
                    if reopened.mac?.relay != nil { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                let relay = try XCTUnwrap(reopened.mac?.relay)
                XCTAssertFalse(reopened.viaRelay)
                reopened.close()
                let linked = try XCTUnwrap(key.load())
                XCTAssertEqual(linked.relay, relay)
                let outside = LinkedMac(name: mac.name, host: mac.host, port: port, key: mac.key, relay: relay)
                try key.remove()
                try key.store(outside)
                let remote = PhoneSession(library: library, key: key)
                await remote.refresh()
                XCTAssertTrue(remote.viaRelay, remote.connectionError ?? "No relay handoff")
                try await roundTrip(remote, outside)
            } else {
                try await roundTrip(reopened, mac)
            }
            XCTAssertNil(try key.load())
            return
        }
        let result = try await mac.list(scope: "note", query: "种子")
        XCTAssertEqual(result.map(\.id), ["demo"])
        await reopened.refreshTags()
        XCTAssertTrue(reopened.tagPaths.contains("生活/花园/种子"))
        let history = try await mac.history()
        XCTAssertEqual(history.first?.client, "日程助手")
        XCTAssertEqual(history.first?.titles.count, 2)
        let event = try XCTUnwrap(history.first)
        XCTAssertEqual(event.resultLabel, "已允许 2/4 条")
        let approved = try await mac.review(receipt: event.id, position: 0)
        XCTAssertEqual(approved, result.first)
        do {
            _ = try await mac.review(receipt: event.id, position: 1)
            XCTFail("Edited original returned")
        } catch let error as LinkFailure {
            XCTAssertTrue(error.reason.contains("变化"))
        }
        for scope in ItemScope.memories + [.library] {
            let records = try await mac.list(scope: scope.rawValue)
            XCTAssertTrue(records.isEmpty)
        }
        try reopened.save("明天浇花")
        let note = try XCTUnwrap(reopened.notes.first)
        try await mac.save(id: note.id, text: note.text, created: note.created.timeIntervalSince1970)
        let sent = try await mac.list(query: "浇花")
        XCTAssertEqual(sent.first?.id, "iphone-" + note.id.uuidString)
        await reopened.refresh()
        let request = try XCTUnwrap(reopened.requests.first)
        XCTAssertEqual(request.items, result)
        // Verify rejection through the production coordinator without impersonating a biometric match.
        try await reopened.respond(request, selected: [])
        let after = try await mac.pending()
        XCTAssertTrue(after.isEmpty)
        let revoked = try await reopened.unpair()
        XCTAssertTrue(revoked)
        XCTAssertNil(try key.load())
    }
}
