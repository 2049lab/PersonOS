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

    func sourceMedia(_ source: SourceEvidence, term: String, filter: TimelineFilter) throws -> Event {
        guard let item = source.item else { throw LocalFailure(String(localized: "无法核对图库原件。")) }
        return try verifiedMedia(source, term: term, filter: filter, item: item).0
    }

    /// Rebuild precisely one passage from the current gallery and Vision projection.
    /// A receipt identifies a row by hash so neither paths nor source IDs have to be stored.
    func verifiedMedia(_ source: SourceEvidence, term: String, filter: TimelineFilter,
                       item: String) throws -> (Event, String) {
        let failure = LocalFailure(String(localized: "图库原件已变化或不再可见。"))
        let replay = source.isLocator(for: item)
        guard source.imported == nil, source.chat == nil, source.mid == nil, source.pin == nil,
              let scope = filter.mediaPredicate, let sha = source.sha, !sha.isEmpty, let id = source.id,
              replay || (source.item == item && source.text != nil),
              let kind = SourceEvidence.labels.first(where: { $0.value == source.label })?.key,
              SourceEvidence.safeDatabase(Library.imported, under: Library.media) else { throw failure }
        let (_, photos, version) = try timelineSources(filter: filter, sessions: nil)
        guard let photos else { throw failure }
        // The gallery's date index narrows a replay when its raw ID is no longer available.
        let predicate = "sha256=? AND " + (replay ? "local_time=?" : "id=?") + (scope.isEmpty ? "" : " AND " + scope)
        let rows = try photos.cancellableRead("SELECT * FROM temp.visible_media WHERE " + predicate,
                                             [sha, replay ? source.clock ?? "" : id])
        guard let row = rows.first(where: { "gm-" + Library.hash($0["id"]) == item }),
              ["photo", "video"].contains(row["kind"]), SourceEvidence.safePath(row["path"], under: Library.media)
        else { throw failure }
        let published = MediaMatch.publicationStamp()
        let file = "TiMem/vision.sqlite3"
        var generation: String?
        let parts: [DBRow]
        if kind == "title" || kind == "note" {
            guard source.publication == nil, source.seconds == nil else { throw failure }
            parts = [DBRow(values: ["match_kind": kind, "match_text": row["custom_" + kind]])]
        } else {
            let cache = Library.support.appendingPathComponent(file)
            guard let stamp = MediaMatch.stamp(file),
                  SourceEvidence.safeDatabase(cache, under: Library.support) else { throw failure }
            generation = stamp
            let vision = try SQL(cache, readOnly: true, noFollow: true)
            parts = try vision.cancellableRead("""
                SELECT json_extract(p.value,'$.kind') AS match_kind,
                       json_extract(p.value,'$.text') AS match_text,
                       json_extract(p.value,'$.lines') AS match_lines,
                       json_extract(p.value,'$.seconds') AS seconds,
                       json_extract(p.value,'$.end') AS end_seconds,
                       json_extract(p.value,'$.publication') AS publication
                FROM (SELECT ? AS id, ? AS kind) m
                JOIN frames f ON f.id=m.id AND f.sha=?
                \(MediaMatch.galleryPassages)
                \(MediaMatch.galleryPublication)
                  AND json_extract(p.value,'$.kind')=?
                """, [row["id"], row["kind"], sha, published ?? "", published ?? "", kind])
        }
        for part in parts {
            let text = part["match_text"]
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  source.text.map({ $0.utf8.elementsEqual(text.utf8) }) ?? replay,
                  source.digest.map({ Library.hash(text) == $0 }) ?? !replay else { continue }
            let values = row.values.merging(part.values) { _, value in value }
            guard let match = MediaMatch(DBRow(values: values), words: LinkedItem.searchWords(term),
                                         publication: published, generation: generation),
                  match.publication == source.publication, match.seconds == source.seconds else { continue }
            guard generation == nil || generation == MediaMatch.stamp(file),
                  match.publication == nil || match.publication == MediaMatch.publicationStamp(),
                  try timelineSources(filter: filter, sessions: nil).2 == version else { throw failure }
            var event = Event(row)
            event.mediaMatch = match
            event.searchExcerpt = match.heading + "  " + match.excerpt
            return (event, text)
        }
        throw failure
    }

    /// Join the existing local Vision cache only while searching the visible gallery.
    /// Older imports have no SHA column and remain searchable by their metadata.
    func mediaContent(_ term: String, filter: TimelineFilter, limit: Int) throws -> [Event] {
        let file = "TiMem/vision.sqlite3"
        guard let scope = filter.mediaPredicate, SourceEvidence.safeDatabase(Library.imported, under: Library.media),
              let db = try mediaDB(), let generation = MediaMatch.stamp(file),
              SourceEvidence.safeDatabase(Library.support.appendingPathComponent(file), under: Library.support),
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
                guard let match = MediaMatch(row, words: words, publication: current, generation: generation),
                      SourceEvidence.safePath(row["path"], under: Library.media) else { return nil }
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
        guard match.id == id, SourceEvidence.safeDatabase(Library.imported, under: Library.media),
              let db = try mediaDB(),
              match.generation == nil || match.generation == MediaMatch.stamp("TiMem/vision.sqlite3"),
              match.publication == nil || match.publication == MediaMatch.publicationStamp(),
              try db.run("PRAGMA table_info(timeline_media)").contains(where: { $0["name"] == "sha256" })
        else { return false }
        guard let row = try db.run("SELECT path,custom_title,custom_note FROM temp.visible_media WHERE id=? AND sha256=? LIMIT 1",
                                   [String(id.dropFirst(6)), match.sha]).first,
              SourceEvidence.safePath(row["path"], under: Library.media) else { return false }
        if match.generation != nil { return true }
        return Library.hash(row[match.kind == "title" ? "custom_title" : "custom_note"]) == match.digest
    }
}
