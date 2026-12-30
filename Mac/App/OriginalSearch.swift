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

/// Pin the literal default action, then show Kristal's leading results in their
/// returned order. The remaining literal rows retain their original order.
enum OriginalResults {
    static let highlights = 3

    /// Only a revalidated original may replace its copies. Local-only items and
    /// provisional rows absent from the worker keep their direct search priority.
    static func originals(literal: [Event], context: [Event], query: String, limit: Int) -> [Event] {
        var copies = [String: (version: Int, representative: Event)]()
        for event in context {
            for (item, version) in event.searchMatch?.copies ?? [:] {
                copies[item] = (version, event)
            }
        }
        var direct = literal.map { event -> Event in
            guard let capture = event.capture, let item = capture.itemID,
                  let copy = copies[item], copy.version == capture.itemVersion else { return event }
            return copy.representative
        }
        // A literal hit on an older draft can arrive before its revision. Only
        // promote an exact raw match when the first result is also in scope.
        if let first = direct.first, let best = context.first, best.id != first.id,
           best.searchMatch?.focus?.caseInsensitiveCompare(query) == .orderedSame,
           context.contains(where: { $0.id == first.id }) {
            direct.insert(best, at: 0)
        }
        return ordered(literal: direct, context: context, limit: limit)
    }

    static func ordered<T: Identifiable>(literal: [T], context: [T], limit: Int) -> [T] {
        guard limit > 0 else { return [] }
        var evidence = [T.ID: T]()
        var leading = [T]()
        for row in context where evidence[row.id] == nil {
            evidence[row.id] = row
            if row.id != literal.first?.id, leading.count < highlights { leading.append(row) }
        }
        var seen = Set<T.ID>()
        var result = [T]()
        for group in [Array(literal.prefix(1)), leading, literal, context] {
            for row in group where seen.insert(row.id).inserted {
                result.append(evidence[row.id] ?? row)
                if result.count == limit { return result }
            }
        }
        return result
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
            var fields = ["title", "source", "body", "note", "url", "tags"]
            if excerpts { fields.append("attachment") }
            conditions.append(text.predicate(in: fields))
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
                event.searchExcerpt = [row["note_hit"], row["body_hit"], row["attachment"]].first { line in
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

    /// A full literal page is still provisional. Send all eligible originals so
    /// even an exact match can receive its citations from the shared context.
    func timelineSearch(_ term: String, filter: TimelineFilter, limit: Int, sessions: [Event],
                        onLiteral: (@MainActor ([Event]) -> Void)? = nil) async throws -> [Event] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !query.isEmpty || filter.category == .session else { return [] }
        var hits = try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        if filter.category == .photo, !filter.liveOnly, !query.isEmpty, ContextTags.filter(query) == nil,
           (try? archive().pendingPhotos(limit: 1).isEmpty) == false {
            if !hits.isEmpty { await onLiteral?(hits) }
            // Older file imports predate local Vision. Bound the first pass to a few
            // originals and keep the already-visible literal results on cache failure.
            _ = try? await scanPhotoPage(limit: 4)
            try Task.checkCancellation()
            // Access may have changed while recognition ran, even if no rows were published.
            hits = try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        }
        guard !query.isEmpty, ContextTags.filter(query) == nil else { return hits }
        let predicate = filter.capturePredicate ?? "0"
        let sources: [String]
        switch filter.category {
        case .all where !filter.liveOnly: sources = ["wechat", "photo", "video"]
        case .all, .photo: sources = ["photo"]
        case .video where !filter.liveOnly: sources = ["video"]
        default: sources = []
        }
        let words = OriginalText.components(query)
        if predicate != "0", hits.count < limit, !words.isEmpty {
            let seen = Set(hits.map(\.id))
            let matches = try matchingOriginals(words, tag: nil, predicate: predicate, limit: limit, excerpts: true)
            hits += matches.lazy.filter { !seen.contains($0.id) }.prefix(limit - hits.count)
        }
        guard query.unicodeScalars.count <= 256, let revision = try archive().revision else { return hits }
        let mediaVersion = try hits.contains { $0.media || $0.mediaMatch != nil }
            ? timelineSources(filter: filter, sessions: nil).2 : nil
        try Task.checkCancellation()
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
            related = try await vectors.context(query, allowed: allowed, readings: readings, excluded: [],
                                                limit: max(limit, OriginalResults.highlights + 1), sources: sources)
        } catch is IndexRevisionChanged {
            return try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        } catch let error as LocalFailure {
            try Task.checkCancellation()
            if sources.contains("wechat") {
                let messages = await WeChatSearch.search(query, limit: limit)
                try Task.checkCancellation()
                let current = try literalMatches(query, filter: filter, limit: limit, sessions: sessions, mediaFallback: true)
                return OriginalResults.ordered(literal: current, context: messages.map(Event.init), limit: limit)
            }
            if filter.mediaPredicate != nil {
                return try literalMatches(query, filter: filter, limit: limit, sessions: sessions, mediaFallback: true)
            }
            guard !hits.isEmpty else { throw error }
            related = []
        }
        try Task.checkCancellation()
        let library = try archive()
        guard library.revision == revision else {
            return try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
        }
        if let mediaVersion {
            let generation = MediaMatch.stamp("TiMem/vision.sqlite3")
            let publication = MediaMatch.publicationStamp()
            let changed = hits.compactMap(\.mediaMatch).contains {
                $0.file == nil && ($0.generation != generation || ($0.publication != nil && $0.publication != publication))
            }
            if try changed || timelineSources(filter: filter, sessions: nil).2 != mediaVersion {
                return try literalMatches(query, filter: filter, limit: limit, sessions: sessions)
            }
        }
        guard !related.isEmpty else { return hits }
        let scope = predicate.isEmpty ? "" : " AND " + predicate
        let originals = related.filter { $0.source == nil }.map(\.item)
        let placeholders = Array(repeating: "?", count: originals.count).joined(separator: ",")
        // Preferences can change while the worker is reading, independently of an archive edit.
        let rows = originals.isEmpty ? [] : try library.db.cancellableRead("""
            SELECT \(Archive.summary) FROM originals WHERE item_id IN (\(placeholders))\(scope)
            AND \(Self.visibleSource) AND \(Self.sharedOriginal)
            AND NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')
            """, originals)
        let current = Dictionary(uniqueKeysWithValues: rows.map { ($0["item_id"], $0) })
        var excerpts = [String: String]()
        var mediaMatches = [String: MediaMatch]()
        for row in hits {
            excerpts[row.id] = row.searchExcerpt
            mediaMatches[row.id] = row.mediaMatch
        }
        var context = [Event]()
        for hit in related {
            if let source = hit.source {
                try Task.checkCancellation()
                if source.imported != nil {
                    if source.item == hit.item, let message = try? sourceMessage(source, term: query) {
                        context.append(Event(message))
                    }
                } else if let event = try? sourceMedia(source, term: query, filter: filter),
                          hit.kind == (event.kind == .video ? "video" : "photo") {
                    context.append(event)
                }
                continue
            }
            guard let row = current[hit.item], Int(row["version"]) == hit.version,
                  !hit.segment.isEmpty else { continue }
            if hit.citations != nil {
                guard row["kind"] == "conversation", hit.raw == true || readings else { continue }
            }
            var event = Event(Archive.decode(row))
            event.searchMatch = hit
            event.mediaMatch = mediaMatches[event.id]
            event.searchExcerpt = hit.raw == true && hit.citations != nil
                ? hit.excerpt : excerpts[event.id] ?? hit.excerpt
            context.append(event)
        }
        try Task.checkCancellation()
        return OriginalResults.originals(literal: hits, context: context, query: query, limit: limit)
    }
}
