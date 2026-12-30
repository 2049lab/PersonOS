import Foundation

extension LocalStore {
    func fileMediaContent(_ term: String, filter: TimelineFilter, limit: Int) throws -> [Event] {
        guard [.all, .file, .audio, .photo].contains(filter.category),
              let scope = filter.searchCapturePredicate else { return [] }
        let parts = OriginalText.components(term)
        let words = parts.isEmpty ? [term] : parts
        let matching = OriginalText(words: words).predicate(in: ["json_extract(p.value,'$.text')"])
        let a = try archive()
        func query(_ indexed: Bool) throws -> [DBRow] {
            let sql = Archive.fileMediaQuery(scope: scope, matching: matching, limit: limit, indexed: indexed)
            return try a.db.cancellableRead(sql, words)
        }
        let rows: [DBRow]
        do { rows = try a.withPhotoCache { try query($0) } }
        catch {
            try Task.checkCancellation()
            rows = try query(false)
        }
        return rows.compactMap { row in
            guard let match = MediaMatch(row, words: words) else { return nil }
            var event = Event(Archive.decode(row))
            event.mediaMatch = match
            event.searchExcerpt = match.heading + "  " + match.excerpt
            return event
        }
    }

    /// Join the existing local Vision cache only while searching the visible gallery.
    /// Older imports have no SHA column and remain searchable by their metadata.
    func mediaContent(_ term: String, filter: TimelineFilter, limit: Int) throws -> [Event] {
        let file = "TiMem/vision.sqlite3"
        guard let scope = filter.mediaPredicate, let db = try mediaDB(),
              let generation = MediaMatch.stamp(file),
              try db.run("PRAGMA table_info(timeline_media)").contains(where: { $0["name"] == "sha256" })
        else { return [] }
        let parts = OriginalText.components(term)
        let words = parts.isEmpty ? [term] : parts
        let text = OriginalText(words: words)
        let publication = MediaMatch.publicationStamp()
        let predicate = scope.isEmpty ? "1" : scope
        // Avoid decoding every frame for every keystroke. Escaped JSON needs the full comparison.
        let raw = words.contains { $0.contains("\"") || $0.contains("\\") || $0.contains("/") }
            ? "1" : "(\(text.predicate(in: ["f.data"])) OR instr(f.data,'\\u'))"
        let matching = text.predicate(in: ["json_extract(p.value,'$.text')"])
        let query = MediaMatch.galleryQuery(predicate: predicate, raw: raw, matching: matching, limit: limit)
        do {
            try db.run("ATTACH DATABASE ? AS vision", [Library.support.appendingPathComponent(file).path])
            defer { _ = try? db.run("DETACH DATABASE vision") }
            let rows = try db.cancellableRead(query, words + [publication ?? "", publication ?? ""])
            guard generation == MediaMatch.stamp(file) else { return [] }
            let current = MediaMatch.publicationStamp()
            return rows.compactMap { row in
                guard let match = MediaMatch(row, words: words, publication: current, generation: generation) else { return nil }
                var event = Event(row)
                event.mediaMatch = match
                event.searchExcerpt = match.heading + "  " + match.excerpt
                return event
            }
        } catch is LocalFailure {
            // The rebuildable cache can be missing its table or being replaced during a sync.
            try Task.checkCancellation()
            return []
        }
    }

    func currentMediaMatch(_ match: MediaMatch, for id: String) throws -> Bool {
        if let file = match.file {
            guard match.id == id else { return false }
            if let token = match.visionToken {
                return try archive().photoState(id: id, item: file.item, version: file.version)?["token"] == token
            }
            return try archive().mediaKinds(id: id, item: file.item, version: file.version) != nil
        }
        guard match.id == id, let db = try mediaDB(),
              match.generation == MediaMatch.stamp("TiMem/vision.sqlite3"),
              match.publication == nil || match.publication == MediaMatch.publicationStamp(),
              try db.run("PRAGMA table_info(timeline_media)").contains(where: { $0["name"] == "sha256" })
        else { return false }
        return try !db.run("SELECT id FROM temp.visible_media WHERE id=? AND sha256=? LIMIT 1",
                           [String(id.dropFirst(6)), match.sha]).isEmpty
    }
}
