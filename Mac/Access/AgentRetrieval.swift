import Foundation

extension AgentQuery {
    static func hybridTopic(_ query: String, in scope: ContextScope) -> String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard permitsTopic(term, in: scope),
              !(term.contains("/") && (term as NSString).isAbsolutePath) else { return nil }
        return term
    }

    static func permitsTopic(_ topic: String, in scope: ContextScope) -> Bool {
        [.all, .note, .web, .file, .audio, .session].contains(scope)
            && !topic.isEmpty && !topic.hasPrefix("#") && !topic.hasPrefix("＃")
    }
}

/// Store locators and digests on the Mac. Ranking and generated text can
/// disappear without invalidating a receipt for an unchanged, visible original.
struct AgentReference: Codable, Equatable, Sendable {
    let item: String
    let version: Int
    let turn: Int?
    let anchor: Range<Int>?
    // Old receipts have just an absolute anchor. New citations also bind the
    // ordinal, speaker, time and unabridged text of every approved source turn.
    struct Evidence: Codable, Equatable, Sendable {
        let index: Int
        let role: String
        let at: Double
        let digest: String
        let quote: Range<Int>?
    }
    let evidence: [Evidence]?
    let source: SourceEvidence?
    // A candidate is reloaded from the current publication before every delivery.
    // The receipt stores only a digest of its identity and verified turn locators.
    private(set) var reading: String?
    var localOnly: Bool { source != nil || reading != nil }

    init(reading: String, item: String, version: Int, evidence: [Evidence]) {
        self.reading = reading
        self.item = item
        self.version = version
        self.evidence = evidence
        source = nil
        turn = nil
        anchor = nil
    }

    init(hit: OriginalVectors.Hit, locator: SourceEvidence, candidate: LinkedItem) throws {
        let prefix = candidate.kind == "wechat" ? "wc-" : "gm-"
        guard hit.source?.item == hit.item, hit.kind == candidate.kind,
              hit.item.hasPrefix(prefix), locator.isLocator(for: hit.item),
              candidate.id == "source-" + Library.hash(hit.item), candidate.localSourceTitle != nil,
              candidate.originalURL == nil, candidate.ownerTags == nil, candidate.speakerNames == nil,
              candidate.durationSeconds == nil, candidate.text.unicodeScalars.count <= LinkedItem.excerptLimit
        else { throw LinkFailure() }
        item = hit.item
        version = hit.version
        source = locator
        turn = nil
        anchor = nil
        evidence = nil
    }

    init(hit: OriginalVectors.Hit, row: DBRow, turns: [SessionTurn]) throws {
        guard row["kind"] == "conversation" else { throw LinkFailure() }
        var sources = [Evidence]()
        for (index, citation) in hit.citedSources(in: turns).prefix(8) {
            let source = turns[index]
            guard let at = source.at, !source.text.isEmpty, ["user", "assistant"].contains(source.role),
                  row["body"].range(of: source.text, options: .literal) != nil else { continue }
            var quote: Range<Int>?
            let scalars = source.text.unicodeScalars
            if hit.raw == true {
                guard let range = citation.rawRange(in: source.text) else { continue }
                if sources.isEmpty, let excerpt = hit.excerpt,
                   try Self.slice(source.text, range).range(of: excerpt, options: .literal) == nil { continue }
                quote = range
            } else if hit.kind == "引文", let text = hit.excerpt, !text.isEmpty,
                      let span = source.text.range(of: text, options: .literal) {
                let lower = scalars.distance(from: scalars.startIndex, to: span.lowerBound)
                quote = lower..<(lower + text.unicodeScalars.count)
            }
            sources.append(Evidence(index: index, role: source.role, at: at,
                                    digest: Library.hash(source.text), quote: quote))
        }
        guard !sources.isEmpty else { throw LinkFailure("无法核对会话引文。") }
        item = hit.item
        version = hit.version
        turn = nil
        anchor = nil
        evidence = sources
        source = nil
    }

    init(hit: OriginalVectors.Hit, text: String, hint: String?, turn: Int?) throws {
        item = hit.item
        version = hit.version
        self.turn = turn
        evidence = nil
        source = nil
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

    private func citedText(_ sources: [Evidence], in turns: [SessionTurn], row: DBRow, topic: String) throws -> String {
        guard row["kind"] == "conversation", (1...8).contains(sources.count),
              Set(sources.map(\.index)).count == sources.count else { throw LinkFailure() }
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let budget = LinkedItem.excerptLimit / sources.count
        return try sources.map { ref in
            guard turns.indices.contains(ref.index) else { throw LinkFailure() }
            let current = turns[ref.index]
            guard current.role == ref.role, current.at == ref.at, Library.hash(current.text) == ref.digest,
                  row["body"].range(of: current.text, options: .literal) != nil else { throw LinkFailure() }
            let header = sources.count == 1 ? "" :
                "【\(ref.role) · \(date.string(from: Date(timeIntervalSince1970: ref.at)))】\n"
            let size = budget - header.unicodeScalars.count - (sources.count == 1 ? 0 : 2)
            guard size > 2 else { throw LinkFailure() }
            let text = try ref.quote.map { try Self.slice(current.text, $0) } ?? current.text
            return header + LinkedItem.excerpt(text, matching: topic, limit: size)
        }.joined(separator: "\n\n")
    }

    private static func slice(_ text: String, _ anchor: Range<Int>) throws -> String {
        let scalars = text.unicodeScalars
        guard anchor.lowerBound >= 0, !anchor.isEmpty,
              let start = scalars.index(scalars.startIndex, offsetBy: anchor.lowerBound, limitedBy: scalars.endIndex),
              let end = scalars.index(start, offsetBy: anchor.count, limitedBy: scalars.endIndex)
        else { throw LinkFailure() }
        return String(scalars[start..<end])
    }

    func excerpt(_ row: DBRow, topic: String, turns: [SessionTurn] = [], phone: Bool = false) throws -> LinkedItem {
        guard reading == nil, row["item_id"] == item, Int(row["version"]) == version else { throw LinkFailure() }
        if let evidence {
            let text = try citedText(evidence, in: turns, row: row, topic: topic)
            return try LocalStore.originalItem(row, term: topic, phone: phone, passage: text)
        }
        let text = LocalStore.originalText(row)
        let focus = try anchor.map { try Self.slice(text, $0) } ?? topic
        if turn != nil {
            guard row["kind"] == "conversation", anchor != nil else { throw LinkFailure() }
            return try LocalStore.originalItem(row, term: topic, phone: phone, passage: focus)
        }
        return try LocalStore.originalItem(row, term: focus, phone: phone, passage: text)
    }
}

extension LinkedItem {
    /// The title in the receipt must not identify a conversation, contact or file.
    var localSourceTitle: String? {
        if id.hasPrefix("reading-") { return "自动整理候选" }
        guard id.hasPrefix("source-") else { return nil }
        switch kind {
        case "wechat": return "微信消息"
        case "photo": return "图库照片"
        case "video": return "图库视频"
        default: return nil
        }
    }
}

struct AgentCandidates: Sendable {
    var items = [LinkedItem]()
    var references = [String: AgentReference]()
    var remoteOneTime = Set<String>()

    var oneTimeIDs: Set<String> {
        remoteOneTime.union(references.keys).intersection(items.map(\.id))
    }

    static func studio(_ reply: StudioReply, term: String, scope: ContextScope) throws -> AgentCandidates {
        guard let rows = reply.items, !rows.contains(where: { $0.id.hasPrefix("reading-") }) else { throw LinkFailure() }
        let ids = Set(rows.map(\.id))
        let fallback = AgentQuery.hybridTopic(term, in: scope) == nil ? Set<String>() : ids
        let once = reply.oneTimeIDs ?? fallback
        guard ids.count == rows.count, once.isSubset(of: ids) else { throw LinkFailure() }
        var result = AgentCandidates()
        for row in rows {
            let id = "studio-" + Library.hash(row.id)
            result.items.append(LinkedItem(id: id, kind: row.kind, title: row.title, text: row.text,
                                           source: "个人主机 · " + row.source, created: row.created))
            if once.contains(row.id) { result.remoteOneTime.insert(id) }
        }
        return result
    }
}

extension LocalStore {
    /// For archived originals, rank only shared records in the requested category.
    /// WeChat and gallery evidence use separate live checks on the Mac.
    func agentScope(_ scope: ContextScope) -> String {
        let kind = TimelineFilter(category: scope.category).capturePredicate ?? "0"
        return [
            Self.visibleSource, Self.sharedOriginal,
            "NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')",
            kind
        ].filter { !$0.isEmpty }.joined(separator: " AND ")
    }

    /// Preserve direct matches and their approval text. Only an explicitly reviewed
    /// request (or a paired reader) may receive additional evidence from Kristal.
    func hybridCandidates(scope: ContextScope, topic: String, limit: Int, offset: Int = 0,
                          sharedOnly: Bool = false, phone: Bool = false,
                          manualMac: Bool = false) async throws -> AgentCandidates {
        guard AgentQuery.permitsTopic(topic, in: scope), (1...50).contains(limit) else { throw LinkFailure() }
        func page(_ context: AgentCandidates = AgentCandidates()) throws -> AgentCandidates {
            try originalCandidates(scope: scope, term: topic, limit: limit, offset: offset,
                                   phone: phone, sharedOnly: sharedOnly, context: context)
        }
        var result = AgentCandidates()
        let count = min(20, max(limit, OriginalResults.highlights + 1))
        let library = try archive()
        let revision = library.revision
        let rows = try library.db.cancellableRead("SELECT id,item_id,version FROM originals WHERE " + agentScope(scope))
        var allowed = [String: Int]()
        var ids = [String: String]()
        for row in rows {
            guard !row["item_id"].isEmpty, let version = Int(row["version"]) else { throw LinkFailure() }
            allowed[row["item_id"]] = version
            ids[row["item_id"]] = row["id"]
        }
        let sources = manualMac && scope == .all && !phone && !sharedOnly
            ? ["wechat", "photo", "video"] : []
        guard !allowed.isEmpty || !sources.isEmpty else { return try page() }
        let readings = try (scope == .all || scope == .session) && library.allowed("agents")
            && FileManager.default.fileExists(atPath: Library.support.appendingPathComponent("TiMem/sessions/reading.sqlite3").path)
        let hits: [OriginalVectors.Hit]
        do {
            hits = try await vectors.context(topic, allowed: allowed, readings: readings, excluded: [],
                                             limit: count, sources: sources)
        } catch is LocalFailure {
            try Task.checkCancellation()
            return try page()
        } catch is IndexRevisionChanged {
            return try page()
        }
        try Task.checkCancellation()
        // The actor can process edits and revocations during the context request.
        guard !hits.isEmpty, try archive().revision == revision else { return try page() }
        if phone { try Self.registerLibraryURL(in: library.db) }
        guard hits.count <= count else { throw LinkFailure() }
        let originals = hits.filter { $0.source == nil }.map(\.item)
        let visible = try originals.isEmpty ? [:] : agentOriginals(scope: scope, items: originals, phone: phone)
        for hit in hits {
            if let source = hit.source {
                guard !sources.isEmpty, !hit.segment.isEmpty, allowed[hit.item] == nil else { throw LinkFailure() }
                let (item, locator) = try sourceCandidate(source, term: topic, item: hit.item)
                guard sources.contains(item.kind), result.references[item.id] == nil else { throw LinkFailure() }
                result.references[item.id] = try AgentReference(hit: hit, locator: locator, candidate: item)
                result.items.append(item)
                continue
            }
            guard !hit.segment.isEmpty, allowed[hit.item] == hit.version, let row = visible[hit.item],
                  ids[hit.item] == row["id"], !result.items.contains(where: { $0.id == row["id"] })
            else { throw LinkFailure() }
            let ref: AgentReference
            var turns = [SessionTurn]()
            if hit.citations != nil {
                guard hit.raw == true || readings, row["kind"] == "conversation" else { throw LinkFailure() }
                turns = try library.dialogue(row["id"])
                ref = try AgentReference(hit: hit, row: row, turns: turns)
            } else {
                ref = try AgentReference(hit: hit, text: Self.originalText(row), hint: hit.excerpt, turn: nil)
            }
            result.items.append(try ref.excerpt(row, topic: topic, turns: turns, phone: phone))
            result.references[row["id"]] = ref
        }
        return try page(result)
    }

    /// Approval, delivery and receipt review read from the same current projection.
    func agentOriginals(scope: ContextScope, items: [String], phone: Bool = false) throws -> [String: DBRow] {
        guard (1...20).contains(items.count) else { throw LinkFailure() }
        let marks = Array(repeating: "?", count: items.count).joined(separator: ",")
        let metadata = phone ? ",phone_url(url) AS original_url,tags,duration" : ""
        let rows = try archive().db.cancellableRead("""
            SELECT id,item_id,version,kind,substr(title,1,320) AS title,substr(source,1,120) AS source,
                   body,note,coalesce(\(Archive.eventTime),created) AS at \(metadata)
            FROM originals WHERE \(agentScope(scope)) AND item_id IN (\(marks))
            """, items)
        guard rows.count == items.count else { throw LinkFailure("原件已变化或已停止共享。") }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["item_id"], $0) })
    }
}
