import XCTest
@testable import PersonOS

final class JournalSyncTests: XCTestCase {
    private let library = NoteLibrary(folder: .temporaryDirectory.appending(path: UUID().uuidString))
    private let key = PairingKey(service: "test.journals." + UUID().uuidString)
    private let mac = LinkedMac(name: "Fixture", host: "127.0.0.1", port: 3000, key: Data(repeating: 6, count: 32))

    override func tearDownWithError() throws {
        try key.remove()
        if FileManager.default.fileExists(atPath: library.folder.path) {
            try FileManager.default.removeItem(at: library.folder)
        }
    }

    @MainActor func testPairScopeOfflineReopenAndPrivateSaves() throws {
        try library.capture("Before pairing")
        try key.store(mac)
        let session = PhoneSession(library: library, key: key)
        try session.save("Private", localOnly: true)
        try session.save("Automatic")
        let first = try XCTUnwrap(session.notes.first)
        try session.save("Edited offline", replacing: first)
        try session.setJournalSync(false)
        try session.save("Paused")
        session.close()
        let next = PhoneSession(library: library, key: key)
        XCTAssertTrue(next.journalsPaused)
        try next.setJournalSync(true)
        try library.capture("Locked", paired: mac)
        let notes = try library.load().notes
        let queued = notes.compactMap { $0.change(for: mac.journalPeer) }
        XCTAssertEqual(queued.map(\.text), ["Locked", "Edited offline"])
        XCTAssertEqual(queued.last?.id, "iphone-" + first.id.uuidString)
        XCTAssertTrue(notes.compactMap { $0.change(for: "different") }.isEmpty)
    }

    @MainActor func testConflictKeepsBothTextsAndConvergesWithoutCopies() throws {
        try key.store(mac)
        let phone = PhoneSession(library: library, key: key)
        let peer = mac.journalPeer
        let seed = JournalChange(id: "fixture", version: 1, text: "Shared", created: 120)
        XCTAssertTrue(try library.receive([seed], peer: peer))
        try phone.reloadNotes()
        let first = try XCTUnwrap(phone.notes.first)
        try phone.save("Mine", replacing: first)
        let other = JournalChange(id: seed.id, version: 2, text: "Theirs", created: 120)
        XCTAssertTrue(try library.receive([other], peer: peer))
        XCTAssertFalse(try library.receive([other], peer: peer))
        try phone.reloadNotes()
        let conflict = try XCTUnwrap(phone.notes.first)
        XCTAssertEqual(conflict.text, "Mine")
        XCTAssertEqual(conflict.binding?.conflict, "Theirs")
        XCTAssertNil(conflict.change(for: peer))
        let row = LinkedItem(id: seed.id, kind: "note", title: "", text: "Theirs", source: "Mac", created: 120)
        XCTAssertEqual(JournalRow.rows(notes: phone.notes, results: [row], filter: .all, query: "").count, 1)
        try phone.resolve(conflict, useMac: false)
        XCTAssertEqual(phone.notes.first?.change(for: peer)?.version, 2)
        let third = JournalChange(id: seed.id, version: 3, text: "Newest", created: 120)
        _ = try library.receive([third], peer: peer)
        try phone.reloadNotes()
        try phone.resolve(try XCTUnwrap(phone.notes.first), useMac: true)
        XCTAssertEqual(phone.notes.map(\.text), ["Newest"])
        XCTAssertEqual(phone.notes.first?.id, first.id)
        XCTAssertEqual(phone.pendingJournals, 0)
        try phone.remove(try XCTUnwrap(phone.notes.first))
        let fourth = JournalChange(id: seed.id, version: 4, text: "Updated remotely", created: 120)
        XCTAssertTrue(try library.receive([fourth], peer: peer, sent: fourth))
        XCTAssertTrue(try library.load().notes.isEmpty)
        let pending = try XCTUnwrap(library.load().deleted.first?.change(for: peer))
        XCTAssertEqual(pending.version, 4)
        XCTAssertTrue(pending.text.isEmpty)
        let ack = JournalChange(id: seed.id, version: 5, text: fourth.text, created: 120, removed: true, deletedAt: pending.deletedAt)
        _ = try library.receive([ack], peer: peer, sent: pending)
        XCTAssertNil(try library.load().deleted.first?.change(for: peer))
        let restored = JournalChange(id: seed.id, version: 6, text: fourth.text, created: 120)
        _ = try library.receive([restored], peer: peer)
        XCTAssertFalse(try library.receive([ack], peer: peer, sent: pending))
        XCTAssertEqual(try library.load().notes.map(\.id), [first.id])
        XCTAssertEqual(try library.load().notes.first?.text, fourth.text)
    }

    @MainActor func testOfflineRestoreAndLateDeletionReceipt() throws {
        try key.store(mac)
        let peer = mac.journalPeer
        let seed = JournalChange(id: "shared", version: 1, text: "Journal", created: 100)
        _ = try library.receive([seed], peer: peer)
        let phone = PhoneSession(library: library, key: key)
        let note = try XCTUnwrap(phone.notes.first)
        try phone.remove(note)
        let deletion = try XCTUnwrap(phone.deleted.first?.change(for: peer))
        try phone.restore(try XCTUnwrap(phone.deleted.first))
        let restore = try XCTUnwrap(phone.notes.first?.change(for: peer))
        XCTAssertEqual(restore.restoreFrom, deletion.deletedAt)
        let late = JournalChange(id: seed.id, version: 2, text: seed.text, created: 100, removed: true, deletedAt: deletion.deletedAt)
        _ = try library.receive([late], peer: peer, sent: deletion)
        XCTAssertEqual(try library.load().notes.first?.change(for: peer)?.restoreFrom, deletion.deletedAt)
        let ack = JournalChange(id: seed.id, version: 3, text: seed.text, created: 100)
        _ = try library.receive([ack], peer: peer, sent: restore)
        try phone.reloadNotes()
        XCTAssertEqual(phone.pendingJournals, 0)
        XCTAssertEqual(phone.notes.map(\.id), [note.id])
        try phone.remove(try XCTUnwrap(phone.notes.first))
        let stamp = try XCTUnwrap(phone.deleted.first?.deletedAt)
        XCTAssertTrue(try library.load(now: stamp + JournalChange.retention).deleted.isEmpty)
        let pending = try XCTUnwrap(library.retirements(for: peer).first?.1)
        XCTAssertEqual(pending.text, "")
        XCTAssertEqual(pending.deletedAt, stamp)
        XCTAssertTrue(try library.retirements(for: "other").isEmpty)
    }

    @MainActor func testLostDeleteReceiptCannotRemoveAMacRestoreAgain() throws {
        try key.store(mac)
        let peer = mac.journalPeer
        let seed = JournalChange(id: "seed", version: 1, text: "Original", created: 100)
        _ = try library.receive([seed], peer: peer)
        let phone = PhoneSession(library: library, key: key)
        let note = try XCTUnwrap(phone.notes.first)
        try phone.remove(note)
        let retry = try XCTUnwrap(phone.deleted.first?.change(for: peer))
        // Desktop accepted the delete at v2, then restored before the phone saw v2.
        let active = JournalChange(id: seed.id, version: 3, text: seed.text, created: seed.created)
        _ = try library.receive([active], peer: peer, sent: retry)
        _ = try library.receive([active], peer: peer)
        try phone.reloadNotes()
        XCTAssertEqual(phone.notes.map(\.id), [note.id])
        XCTAssertTrue(phone.deleted.isEmpty)
        XCTAssertEqual(phone.pendingJournals, 0)
    }

    @MainActor func testMacTrashImportAndFinalPurge() throws {
        let now = Date().timeIntervalSince1970
        let peer = mac.journalPeer
        let gone = JournalChange(id: "gone", version: 7, text: "Trash", created: 120, removed: true, deletedAt: now)
        XCTAssertTrue(try library.receive([gone], peer: peer))
        XCTAssertTrue(try library.load().notes.isEmpty)
        XCTAssertEqual(try library.load().deleted.first?.deletedAt, now)
        let final = JournalChange(id: gone.id, version: 8, text: "", created: 0, removed: true, purged: true)
        XCTAssertTrue(try library.receive([final], peer: peer))
        XCTAssertFalse(try library.receive([gone], peer: peer))
        XCTAssertTrue(try library.load().deleted.isEmpty)
        XCTAssertTrue(try library.load().notes.isEmpty)
    }

    @MainActor func testAcknowledgementCannotOverwriteNewerEditOrAttachment() throws {
        try key.store(mac)
        let phone = PhoneSession(library: library, key: key)
        let file = JournalImport(kind: .file, name: "notes.txt", data: Data("on device".utf8))
        try phone.save("First", attachment: file)
        let first = try XCTUnwrap(phone.notes.first)
        let sent = try XCTUnwrap(first.change(for: mac.journalPeer))
        try phone.save("Second", replacing: first)
        let ack = JournalChange(id: sent.id, version: 8, text: sent.text, created: sent.created)
        _ = try library.receive([ack], peer: mac.journalPeer, sent: sent)
        _ = try library.receive([ack], peer: mac.journalPeer)
        let reopened = try library.load().notes
        let note = try XCTUnwrap(reopened.first)
        XCTAssertEqual(reopened.count, 1)
        XCTAssertEqual(note.change(for: mac.journalPeer)?.version, 8)
        XCTAssertEqual(note.text, "Second")
        XCTAssertEqual(note.attachment, first.attachment)
        XCTAssertEqual(try Data(contentsOf: library.attachmentURL(note)), file.data)
        let removed = JournalChange(id: sent.id, version: 9, text: "", created: 0, removed: true)
        _ = try library.receive([removed], peer: mac.journalPeer)
        XCTAssertNil(try library.load().notes.first?.binding)
    }

    func testNoOpAckClearsQueueAndDoesNotRollBackNewerContent() {
        let peer = mac.journalPeer
        var note = HandNote(id: UUID(), created: .now, text: "Same")
        note.enroll(mac)
        note.binding?.version = 8
        let ack = JournalChange(id: note.binding!.remoteID, version: 8, text: "Same", created: 100)
        note.merge(ack, sent: ack)
        XCTAssertNil(note.change(for: peer))
        note.text = "Updated"
        note.binding?.dirty = true
        note.merge(ack, sent: ack)
        XCTAssertEqual(note.change(for: peer)?.text, "Updated")
    }

    @MainActor func testPairedRoundTrip() async throws {
        guard let code = ProcessInfo.processInfo.environment["PERSONOS_JOURNAL_INVITE"] else {
            throw XCTSkip("Requires the isolated journal fixture")
        }
        let linked = try await LinkedMac.pair(code: code)
        try key.store(linked)
        let initial = PhoneSession(library: library, key: key)
        try initial.save("Roundtrip offline")
        let local = try XCTUnwrap(initial.notes.first)
        initial.close()
        let restored = PhoneSession(library: library, key: key)
        XCTAssertEqual(restored.pendingJournals, 1)
        try await Task.sleep(for: .milliseconds(700))
        do { _ = try await linked.pending(); XCTFail("Desktop should be locked") } catch is LinkFailure {}
        // No unlocked phone session is supplied during the first push and pull.
        try await JournalSync.exchange(mac: linked, library: library, key: key, session: nil)
        try restored.reloadNotes()
        XCTAssertEqual(restored.pendingJournals, 0)
        for _ in 0..<8 {
            if restored.notes.contains(where: { $0.text == "Roundtrip Mac edit" }) { break }
            try await Task.sleep(for: .milliseconds(400))
            try await JournalSync.exchange(mac: linked, library: library, key: key, session: restored)
        }
        XCTAssertEqual(restored.notes.count, 2)
        let updated = try XCTUnwrap(restored.notes.first { $0.id == local.id })
        XCTAssertEqual(updated.text, "Roundtrip Mac edit")
        let seed = try XCTUnwrap(restored.notes.first { $0.text == "Mac seed" })
        try restored.save("iPhone edited the Mac seed", replacing: seed)
        try restored.save("Roundtrip iPhone edit", replacing: updated)
        for _ in 0..<24 {
            try await JournalSync.exchange(mac: linked, library: library, key: key, session: restored)
            if restored.deleted.contains(where: { $0.id == seed.id }) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(restored.notes.map(\.id), [local.id])
        let trash = try XCTUnwrap(restored.deleted.first)
        XCTAssertEqual(trash.id, seed.id)
        XCTAssertEqual(trash.created, seed.created)
        XCTAssertEqual(trash.text, "iPhone edited the Mac seed")
        try restored.restore(trash)
        try await JournalSync.exchange(mac: linked, library: library, key: key, session: restored)
        XCTAssertEqual(restored.pendingJournals, 0)
        try restored.remove(try XCTUnwrap(restored.notes.first { $0.id == local.id }))
        restored.close()
        let next = PhoneSession(library: library, key: key)
        XCTAssertEqual(next.deleted.map(\.id), [local.id])
        XCTAssertEqual(next.pendingJournals, 1)
        for _ in 0..<24 {
            try await JournalSync.exchange(mac: linked, library: library, key: key, session: nil)
            try next.reloadNotes()
            if next.deleted.isEmpty { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(next.notes.count, 2)
        XCTAssertEqual(next.pendingJournals, 0)
        XCTAssertEqual(Set(next.notes.map(\.id)), [seed.id, local.id])
        XCTAssertEqual(next.notes.first { $0.id == local.id }?.created, local.created)
        // Drop a real delete acknowledgement and retry after the desktop has restored it.
        try next.remove(try XCTUnwrap(next.notes.first { $0.id == local.id }))
        let pending = try XCTUnwrap(next.deleted.first?.change(for: linked.journalPeer))
        let lost = try await linked.putJournal(pending)
        XCTAssertEqual(lost.removed, true)
        for _ in 0..<20 {
            let page = try await linked.journalChanges(after: lost.version)
            if page.contains(where: { $0.id == pending.id && $0.removed != true }) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await JournalSync.exchange(mac: linked, library: library, key: key, session: next)
        try await JournalSync.exchange(mac: linked, library: library, key: key, session: next)
        XCTAssertTrue(next.deleted.isEmpty)
        XCTAssertEqual(next.pendingJournals, 0)
        XCTAssertEqual(Set(next.notes.map(\.id)), [seed.id, local.id])
        let remote = try await linked.journalChanges(after: 0)
        XCTAssertEqual(remote.count, 2)
        XCTAssertTrue(remote.allSatisfy { $0.removed != true })
        XCTAssertEqual(Set(remote.map(\.text)), ["Roundtrip iPhone edit", "iPhone edited the Mac seed"])
    }
}
