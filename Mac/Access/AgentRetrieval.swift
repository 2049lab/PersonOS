import Foundation

/// An opt-in request for related originals. A path such as ~/Documents stays literal.
extension AgentQuery {
    static func topic(_ query: String) -> String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.hasPrefix("~"), !term.hasPrefix("~/") else { return nil }
        return term.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var topic: String? { Self.topic(query) }

    static func permitsTopic(_ topic: String, in scope: ContextScope) -> Bool {
        [.all, .note, .web, .file, .audio, .session].contains(scope)
            && !topic.isEmpty && !topic.hasPrefix("#") && !topic.hasPrefix("＃")
    }
}

/// Keep only versioned scalar offsets on the Mac. The ranking and generated text
/// can disappear without invalidating a receipt for an unchanged, visible original.
struct AgentReference: Codable, Equatable, Sendable {
    let item: String
    let version: Int
    let turn: Int?
    let anchor: Range<Int>?

    init(hit: OriginalVectors.Hit, text: String, hint: String?, turn: Int?) throws {
        item = hit.item
        version = hit.version
        self.turn = turn
        if let hint, !hint.isEmpty, let match = text.range(of: hint, options: .literal) {
            // A long turn can be larger than the approval excerpt. Only narrow it to
            // a quotation we can verify inside that turn, never to a generated claim.
            let focus: Range<String.Index>
            if turn != nil, hit.kind == "引文", let quote = hit.excerpt, !quote.isEmpty,
               let span = text.range(of: quote, options: .literal, range: match) {
                focus = span
            } else {
                focus = match
            }
            let scalars = text.unicodeScalars
            let start = scalars.distance(from: scalars.startIndex, to: focus.lowerBound)
            anchor = start..<(start + scalars.distance(from: focus.lowerBound, to: focus.upperBound))
        } else {
            // A title-only match has no body anchor. A cited turn must exist verbatim.
            guard turn == nil else { throw LinkFailure() }
            anchor = nil
        }
    }

    func excerpt(_ row: DBRow, topic: String) throws -> LinkedItem {
        guard row["item_id"] == item, Int(row["version"]) == version else { throw LinkFailure() }
        let text = LocalStore.originalText(row)
        var focus = topic
        if let anchor {
            let scalars = text.unicodeScalars
            guard anchor.lowerBound >= 0, !anchor.isEmpty,
                  let start = scalars.index(scalars.startIndex, offsetBy: anchor.lowerBound, limitedBy: scalars.endIndex),
                  let end = scalars.index(start, offsetBy: anchor.count, limitedBy: scalars.endIndex)
            else { throw LinkFailure() }
            focus = String(scalars[start..<end])
        }
        if turn != nil {
            guard row["kind"] == "conversation", anchor != nil else { throw LinkFailure() }
            return try LocalStore.originalItem(row, term: topic, phone: false, passage: focus)
        }
        return try LocalStore.originalItem(row, term: focus, phone: false, passage: text)
    }
}

struct AgentCandidates: Sendable {
    var items = [LinkedItem]()
    var references = [String: AgentReference]()
}

extension LocalStore {
    /// The desktop includes local-only records, media and session previews. An agent may
    /// rank only the currently shared, stored originals in the requested category.
    private func agentScope(_ scope: ContextScope) -> String {
        let kind = TimelineFilter(category: scope.category).capturePredicate ?? "0"
        return [
            Self.visibleSource, Self.sharedOriginal,
            "NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')",
            kind
        ].filter { !$0.isEmpty }.joined(separator: " AND ")
    }

    func semanticCandidates(scope: ContextScope, topic: String, limit: Int) async throws -> AgentCandidates {
        guard AgentQuery.permitsTopic(topic, in: scope), (1...20).contains(limit) else { throw LinkFailure() }
        let library = try archive()
        let rows = try library.db.cancellableRead("SELECT id,item_id,version FROM originals WHERE " + agentScope(scope))
        var allowed = [String: Int]()
        var ids = [String: String]()
        for row in rows {
            guard !row["item_id"].isEmpty, let version = Int(row["version"]) else { throw LinkFailure() }
            allowed[row["item_id"]] = version
            ids[row["item_id"]] = row["id"]
        }
        guard !allowed.isEmpty else { return AgentCandidates() }
        let readings = try (scope == .all || scope == .session) && library.allowed("agents")
            && FileManager.default.fileExists(atPath: Library.support.appendingPathComponent("TiMem/sessions/reading.sqlite3").path)
        let hits = try await vectors.context(topic, allowed: allowed, readings: readings, excluded: [], limit: limit)
        try Task.checkCancellation()
        guard !hits.isEmpty else { return AgentCandidates() }
        guard hits.count <= limit else { throw LinkFailure() }
        let visible = try agentOriginals(scope: scope, items: hits.map(\.item))
        var result = AgentCandidates()
        for hit in hits {
            guard !hit.segment.isEmpty, allowed[hit.item] == hit.version, let row = visible[hit.item],
                  ids[hit.item] == row["id"], result.references[row["id"]] == nil else { throw LinkFailure() }
            var turn: Int?
            var hint = hit.excerpt
            if hit.citations != nil {
                guard readings, row["kind"] == "conversation" else { throw LinkFailure() }
                let turns = try library.dialogue(row["id"])
                guard let index = hit.citedTurn(in: turns) else { throw LinkFailure() }
                hint = turns[index].text
                turn = index
            }
            let ref = try AgentReference(hit: hit, text: Self.originalText(row), hint: hint, turn: turn)
            result.items.append(try ref.excerpt(row, topic: topic))
            result.references[row["id"]] = ref
        }
        return result
    }

    /// Approval, delivery and receipt review read from the same current projection.
    func agentOriginals(scope: ContextScope, items: [String]) throws -> [String: DBRow] {
        guard (1...20).contains(items.count) else { throw LinkFailure() }
        let marks = Array(repeating: "?", count: items.count).joined(separator: ",")
        let rows = try archive().db.cancellableRead("""
            SELECT id,item_id,version,kind,substr(title,1,320) AS title,substr(source,1,120) AS source,
                   body,note,coalesce(\(Archive.eventTime),created) AS at
            FROM originals WHERE \(agentScope(scope)) AND item_id IN (\(marks))
            """, items)
        guard rows.count == items.count else { throw LinkFailure("原件已变化或已停止共享。") }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["item_id"], $0) })
    }
}
