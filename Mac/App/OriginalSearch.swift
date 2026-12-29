import Foundation

/// Byte offsets are sufficient for the scan. Only the short list of results needs
/// character offsets for substr(), including text after emoji and combining marks.
struct OriginalText {
    static func components(_ term: String) -> [String] {
        let parts = term.split(maxSplits: 6, whereSeparator: \.isWhitespace)
        return (2...6).contains(parts.count) && ContextTags.filter(term) == nil ? parts.map(String.init) : []
    }

    let words: [String]

    func predicate(in fields: [String]) -> String {
        words.enumerated().map { index, word in
            // SQLite lower() folds ASCII only. Skip the allocation for Chinese queries.
            let fold = word.utf8.contains { (65...90).contains($0) || (97...122).contains($0) }
            func bytes(_ value: String) -> String {
                fold ? "CAST(lower(\(value)) AS BLOB)" : "CAST(\(value) AS BLOB)"
            }
            // Preserve phrases spanning adjacent fields, without joining every field for a single word.
            let columns = word.contains(" ") ? [fields.joined(separator: "||' '||")] : fields
            let needle = bytes("?\(index + 1)")
            return "(" + columns.map { "instr(\(bytes($0)),\(needle))" }.joined(separator: " OR ") + ")"
        }.joined(separator: " AND ")
    }

    func excerpt(_ column: String) -> String {
        let positions = words.indices.map { "nullif(instr(lower(\(column)),lower(?\($0 + 1))),0)" }
        let start = "coalesce(" + positions.joined(separator: ",") + ",1)"
        return "substr(\(column),max(1,\(start)-20),200) AS \(column)_hit"
    }
}

extension LocalStore {
    func matchingOriginals(_ words: [String], tag: String?, predicate: String, limit: Int,
                           excerpts: Bool) throws -> [Event] {
        let text = OriginalText(words: words)
        var conditions = predicate.isEmpty ? [] : [predicate]
        if tag != nil {
            conditions.append(Archive.tagPredicate)
        } else if !words.isEmpty {
            conditions.append(text.predicate(in: ["title", "source", "body", "note", "url", "tags"]))
        }
        let clause = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
        let snippet = excerpts && tag == nil && !words.isEmpty
        let extra = snippet ? ", " + text.excerpt("body") + ", " + text.excerpt("note") : ""
        let hits = try archive().db.cancellableRead(
            "SELECT " + Archive.summary + extra + " FROM originals" + clause
                + " ORDER BY \(Archive.eventTime) DESC, id DESC LIMIT \(limit)",
            tag.map { [$0.lowercased()] } ?? words)
        return hits.map { row in
            var event = Event(Archive.decode(row))
            if snippet {
                event.searchExcerpt = [row["note_hit"], row["body_hit"]].first { line in
                    words.contains { line.localizedCaseInsensitiveContains($0) }
                }
            } else if excerpts, tag != nil {
                event.searchExcerpt = event.capture?.tags.map { "#" + $0 }.joined(separator: "  ")
            }
            return event
        }
    }

    func mediaTextPredicate(_ term: String) -> String {
        OriginalText(words: [term]).predicate(in: ["path", "coalesce(local_time,'')", "'iPhone'", "custom_title", "custom_note"])
    }

    /// All desktop entry points use the same ordering. Publish literal hits before
    /// loading the local language model, and only ever append to an existing selection.
    func timelineSearch(_ term: String, filter: TimelineFilter, limit: Int, sessions: [Event],
                        onLiteral: (@MainActor ([Event]) -> Void)? = nil) async throws -> [Event] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !query.isEmpty || filter.category == .session else { return [] }
        var hits = try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        guard hits.count < limit, !query.isEmpty, ContextTags.filter(query) == nil,
              let predicate = filter.capturePredicate else { return hits }
        let words = OriginalText.components(query)
        if !words.isEmpty {
            let seen = Set(hits.map(\.id))
            let matches = try matchingOriginals(words, tag: nil, predicate: predicate, limit: limit, excerpts: true)
            hits += matches.lazy.filter { !seen.contains($0.id) }.prefix(limit - hits.count)
        }
        guard hits.count < limit, (2...160).contains(query.count),
              !["图片", "照片", "视频"].contains(query), let revision = try archive().revision else { return hits }
        if !hits.isEmpty { await onLiteral?(hits) }
        try Task.checkCancellation()
        let sessionsInScope = filter.category == .all || filter.category == .session
        let readings = try sessionsInScope && archive().allowed("agents") && FileManager.default.fileExists(
            atPath: Library.support.appendingPathComponent("TiMem/sessions/reading.sqlite3").path)
        let related: [OriginalVectors.Hit]
        do {
            let scope = predicate.isEmpty ? "" : " WHERE " + predicate
            let eligible = try archive().db.cancellableRead("SELECT item_id,version FROM originals" + scope)
            let allowed = Dictionary(uniqueKeysWithValues: eligible.map { ($0["item_id"], Int($0["version"]) ?? 0) })
            related = try await vectors.context(query, allowed: allowed, readings: readings,
                                                excluded: hits.compactMap { $0.capture?.itemID },
                                                limit: min(3, limit - hits.count))
        } catch is IndexRevisionChanged {
            return try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        } catch is LocalFailure where !hits.isEmpty {
            // Keep usable literal matches when the separate context worker is unavailable.
            try Task.checkCancellation()
            related = []
        }
        try Task.checkCancellation()
        let library = try archive()
        guard library.revision == revision else {
            return try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        }
        guard !related.isEmpty else { return hits }
        let scope = predicate.isEmpty ? "" : " AND " + predicate
        let placeholders = Array(repeating: "?", count: related.count).joined(separator: ",")
        let rows = try library.db.cancellableRead(
            "SELECT " + Archive.summary + " FROM originals WHERE item_id IN (\(placeholders))" + scope,
            related.map(\.item))
        let current = Dictionary(uniqueKeysWithValues: rows.map { ($0["item_id"], $0) })
        var seen = Set(hits.map(\.id))
        for hit in related where hits.count < limit {
            guard let row = current[hit.item], Int(row["version"]) == hit.version,
                  seen.insert(row["id"]).inserted, !hit.segment.isEmpty else { continue }
            if hit.citations != nil {
                guard readings, row["kind"] == "conversation", try library.allowed("agents"),
                      try library.allowed("restore:" + row["id"]) else { continue }
            }
            var event = Event(Archive.decode(row))
            event.searchMatch = hit
            event.searchExcerpt = hit.excerpt
            hits.append(event)
        }
        return hits
    }
}
