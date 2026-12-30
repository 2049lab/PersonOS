import Foundation

@main enum SourceEvidenceCheck {
    static func main() async throws {
        let fixture = try SourceEvidenceFixtures()
        let local = LocalStore()
        try await local.access("media", enable: true)
        let term = "开幕式在哪里"
        let hit = try await local.sourceMessage(fixture.message, term: term)
        precondition(hit.excerpt == fixture.message.text)
        let neighbors = try await WeChatSearch.context(hit)
        precondition(neighbors.contains { $0.mid == "demo-mid" })
        let clip = try await local.sourceMedia(fixture.video, term: term, filter: .init(category: .video))
        precondition(clip.mediaMatch?.seconds == 13.5 && clip.id == "media-clip")
        let wrong = try? await local.sourceMedia(fixture.video, term: term, filter: .init(category: .photo))
        precondition(wrong == nil)
        let matches = try await local.mediaContent(fixture.term, filter: .init(), limit: 5)
        precondition(Set(matches.map(\.id)) == ["media-still", "media-clip"])
        let edits = try Archive.openRegistry()
        try edits.run("INSERT INTO media_edits(media_id,title,note,hidden) VALUES('still','展览海报','大厅入口',0)")
        var note = fixture.photo
        note.label = "备注"
        note.text = "大厅入口"
        let (annotation, location) = try await local.sourceCandidate(note, term: term, item: note.item!)
        precondition(annotation.text == note.text)
        try edits.run("UPDATE media_edits SET note='南侧入口' WHERE media_id='still'")
        let prior = try? await local.sourceItem(location, term: term, item: note.item!)
        precondition(prior == nil)
        var forged = fixture.message
        forged.text = "伪造的引用"
        let invented = try? await local.sourceMessage(forged, term: term)
        precondition(invented == nil)
        var mistimed = fixture.video
        mistimed.seconds = 20
        let changed = try? await local.sourceMedia(mistimed, term: term, filter: .init())
        precondition(changed == nil)
        var receipts = [(SourceEvidence, String)]()
        for source in [fixture.message, fixture.photo, fixture.video] {
            let item = source.item!
            let (candidate, locator) = try await local.sourceCandidate(source, term: term, item: item)
            precondition(candidate.text == source.text && locator.isLocator(for: item))
            let data = try JSONEncoder().encode(locator)
            let raw = String(decoding: data, as: UTF8.self)
            for value in ["琥珀", "展览组", "demo-chat", "demo-mid", "still", "clip", "a.jpg", "b.mov"] {
                precondition(!raw.contains(value))
            }
            let stored = try JSONDecoder().decode(SourceEvidence.self, from: data)
            let approved = try await local.sourceItem(stored, term: term, item: item)
            precondition(approved == candidate)
            receipts.append((stored, item))
        }
        try fixture.live.run("UPDATE messages SET sender='替换'")
        let retitled = try? await local.sourceMessage(fixture.message, term: term)
        precondition(retitled == nil)
        try fixture.live.run("UPDATE messages SET sender='杉' WHERE mid='demo-mid'")
        try fixture.live.run("ALTER TABLE messages ADD COLUMN deleted_ms INTEGER")
        try fixture.live.run("UPDATE messages SET deleted_ms=1200 WHERE mid='demo-mid'")
        let deleted = try? await local.sourceMessage(fixture.message, term: term)
        precondition(deleted == nil)
        try fixture.live.run("UPDATE messages SET deleted_ms=NULL")
        let file = Library.media.appendingPathComponent("a.jpg")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: fixture.publication)
        let redirected = try? await local.sourceMedia(fixture.photo, term: term, filter: .init())
        precondition(redirected == nil)
        try FileManager.default.removeItem(at: file)
        try fixture.withdraw()
        let removed = try await local.mediaContent(fixture.term, filter: .init(), limit: 5)
        precondition(removed.isEmpty)
        for (locator, item) in receipts {
            let stale = try? await local.sourceItem(locator, term: term, item: item)
            precondition(stale == nil)
        }
        print("PASS  current source evidence, exact passages, text-free receipts, revocation and replacement")
    }
}
