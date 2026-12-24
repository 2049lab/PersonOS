import XCTest
@testable import PersonOS

final class TagMoveTests: XCTestCase {
    @MainActor func testMoveWithStaleRevisionAndReadback() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = NoteLibrary(folder: folder)
        let session = PhoneSession(library: library, key: PairingKey(service: UUID().uuidString))
        try session.save("🌳 #项目/新书/排版 #项目/新书/封面")
        try session.save("留存 #项目组/新书 ＃项目/新书")
        let op = try TagOperation(kind: .move, sources: ["项目/新书"], target: "#归档",
                                  directory: session.editableTagPaths)
        let preview = try TagPreview(op, documents: session.tagDocuments())
        XCTAssertEqual(preview.edits.count, 2)
        let old = try XCTUnwrap(session.notes.first)
        try session.save(old.text + " 变化", replacing: old)
        XCTAssertThrowsError(try session.applyTags(preview))
        let next = try TagPreview(op, documents: session.tagDocuments())
        let result = try session.applyTags(next)
        XCTAssertEqual(result.saved, 2)
        XCTAssertTrue(session.editableTagPaths.contains("归档/新书/封面"))
        XCTAssertTrue(session.notes.contains { $0.text.contains("#项目组/新书 ＃归档/新书") })
        XCTAssertFalse(session.notes.contains { $0.exportID == old.exportID })
        XCTAssertEqual(try library.load().notes, session.notes)
        XCTAssertThrowsError(try session.applyTags(next))
        session.close()
        XCTAssertThrowsError(try session.applyTags(next))
    }

    func testMergeAndBounds() throws {
        let paths = ["a", "a/b", "old", "new"]
        let op = try TagOperation(kind: .merge, sources: ["a", "old"], target: "new", directory: paths)
        XCTAssertEqual(try op.rewrite(text: "#A/b #old #abc https://example.org/#a"), "#new/b #new #abc https://example.org/#a")
        XCTAssertThrowsError(try TagOperation(kind: .move, sources: ["a"], target: "a/b", directory: paths))
        XCTAssertThrowsError(try TagOperation(kind: .rename, sources: ["a"], target: "new", directory: paths))
    }
}
