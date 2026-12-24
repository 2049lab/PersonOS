import XCTest
@testable import PersonOS

final class JournalAttachmentTests: XCTestCase {
    private let library = NoteLibrary(folder: .temporaryDirectory.appending(path: UUID().uuidString))
    private let file = JournalImport(kind: .file, name: "读书笔记.txt", data: Data("notes".utf8))

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: library.folder.path) {
            try FileManager.default.removeItem(at: library.folder)
        }
    }

    @MainActor func testOldAndNewNotesReopenAndLockIndependently() throws {
        _ = try library.load()
        let id = UUID()
        let legacy = #"{"id":"\#(id.uuidString)","created":1,"text":"旧手记"}"#
        try Data(legacy.utf8).write(to: library.folder.appending(path: id.uuidString + ".json"))
        let key = PairingKey(service: UUID().uuidString)
        let session = PhoneSession(library: library, key: key)
        XCTAssertEqual(try XCTUnwrap(session.notes.first).title, "旧手记")
        XCTAssertNil(session.notes.first?.attachment)
        try session.save("", attachment: file)
        let note = try XCTUnwrap(session.notes.first)
        XCTAssertEqual(note.title, file.name)
        XCTAssertTrue(note.text.isEmpty)
        let url = try session.attachmentURL(note)
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertFalse(url.lastPathComponent.contains(file.name))
        XCTAssertEqual(try Data(contentsOf: url), file.data)
        session.close()
        XCTAssertThrowsError(try session.attachmentURL(note))
        XCTAssertThrowsError(try session.save("", attachment: file))
        let reopened = PhoneSession(library: library, key: key)
        XCTAssertEqual(reopened.notes.count, 2)
        XCTAssertEqual(try reopened.attachmentURL(note), url)
        try reopened.remove(note)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertThrowsError(try reopened.attachmentURL(note))
        XCTAssertEqual(try library.load().notes.map(\.id), [id])
        let removed = try XCTUnwrap(reopened.deleted.first)
        XCTAssertNil(removed.binding)
        try reopened.restore(removed)
        XCTAssertEqual(try reopened.attachmentURL(note), url)
        XCTAssertEqual(try Data(contentsOf: url), file.data)
        try reopened.remove(note)
        let deadline = try XCTUnwrap(reopened.deleted.first?.deletedAt) + JournalChange.retention
        XCTAssertEqual(try library.load(now: deadline - 1).deleted.count, 1)
        XCTAssertTrue(try library.load(now: deadline).deleted.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor func testEditAndRetagPreserveLocalFile() throws {
        let session = PhoneSession(library: library, key: PairingKey(service: UUID().uuidString))
        try session.save("初稿", attachment: file)
        let first = try XCTUnwrap(session.notes.first)
        let url = try session.attachmentURL(first)
        try session.save("整理 #阅读", replacing: first)
        XCTAssertThrowsError(try session.attachmentURL(first))
        let op = try TagOperation(kind: .rename, sources: ["阅读"], target: "#读书",
                                  directory: session.editableTagPaths)
        let result = try session.applyTags(TagPreview(op, documents: session.tagDocuments()))
        XCTAssertEqual(result.saved, 1)
        let updated = try XCTUnwrap(library.load().notes.first)
        XCTAssertEqual(updated.text, "整理 #读书")
        XCTAssertEqual(updated.attachment, first.attachment)
        XCTAssertEqual(try session.attachmentURL(updated), url)
        try Data([1]).write(to: url)
        XCTAssertThrowsError(try session.attachmentURL(updated))
        try session.remove(updated)
    }

    @MainActor func testInvalidImportAndDuplicateCannotOverwriteAnotherNote() throws {
        let session = PhoneSession(library: library, key: PairingKey(service: UUID().uuidString))
        XCTAssertThrowsError(try session.save("空附件", attachment: .init(kind: .audio, name: "录音.m4a", data: Data())))
        XCTAssertTrue(session.notes.isEmpty)
        let note = HandNote(id: UUID(), created: .now, text: "初稿")
        let saved = try library.save(note, importing: file)
        XCTAssertThrowsError(try library.save(note, importing: file))
        XCTAssertEqual(try library.load().notes, [saved])
        let entries = try FileManager.default.contentsOfDirectory(atPath: library.folder.path)
        XCTAssertEqual(entries.count, 1)
    }

    func testImportedNameCannotControlStoragePath() throws {
        let media = try JournalAttachment(.init(kind: .file, name: "../../阅读.invalid?path", data: Data([1])))
        XCTAssertEqual(media.name, "阅读.invalid?path")
        XCTAssertEqual(media.filename, media.id.uuidString + ".bin")
        XCTAssertThrowsError(try JournalAttachment(.init(kind: .file, name: "..", data: Data([1]))))
    }
}
