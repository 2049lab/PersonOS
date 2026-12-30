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
    var sourceFilter: AgentContext.Source?

    init(literal row: DBRow, source: AgentContext.Source) throws {
        guard !row["item_id"].isEmpty, let version = Int(row["version"]), version > 0 else { throw LinkFailure() }
        item = row["item_id"]
        self.version = version
        turn = nil
        anchor = nil
        evidence = nil
        self.source = nil
        sourceFilter = source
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
        guard !sources.isEmpty else { throw LinkFailure(String(localized: "无法核对会话引文。")) }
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
        guard row["item_id"] == item, Int(row["version"]) == version else { throw LinkFailure() }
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
    /// Never deliver phone-only metadata to an Agent.
    func limited(to limit: Int?, topic: String) -> Self {
        guard let limit, limit >= 3, text.unicodeScalars.count > limit else { return self }
        let term = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return LinkedItem(id: id, kind: kind, title: title, text: Self.excerpt(text, matching: term, limit: limit),
                          source: source, created: created)
    }

    /// The title in the receipt must not identify a conversation, contact or file.
    var localSourceTitle: String? {
        guard id.hasPrefix("source-") else { return nil }
        switch kind {
        case "wechat": return String(localized: "微信消息")
        case "photo": return String(localized: "图库照片")
        case "video": return String(localized: "图库视频")
        default: return nil
        }
    }
}

struct AgentCandidates: Sendable {
    var items = [LinkedItem]()
    var references = [String: AgentReference]()
    var remoteOneTime = Set<String>()
    var repeatable = Set<String>()
    var excerptLimits = [String: Int]()

    var oneTimeIDs: Set<String> {
        remoteOneTime.union(Set(references.keys).subtracting(repeatable)).intersection(items.map(\.id))
    }

    /// The approval, delivery and receipt must all use these exact excerpts.
    /// Bound Unicode scalars over the whole page, including turn labels.
    func bounded(to requested: Int, topic: String) -> Self {
        let limit = RetrievalOptions.load().effectiveLimit(requested)
        guard items.reduce(0, { $0 + $1.text.unicodeScalars.count }) > limit else { return self }
        var page = self
        page.items = []
        var remaining = limit
        for (index, item) in items.enumerated() {
            // Give a small page to the leading evidence rather than returning
            // many fragments too short to identify their source.
            guard remaining >= 3 else { break }
            let share = min(remaining, max(128, remaining / (items.count - index)))
            let excerpt = item.limited(to: share, topic: topic)
            if excerpt != item { page.excerptLimits[item.id] = share }
            page.items.append(excerpt)
            remaining -= excerpt.text.unicodeScalars.count
        }
        page.references = references.filter { key, _ in page.items.contains { $0.id == key } }
        return page
    }

    static func personalHost(_ reply: PersonalHostReply, term: String, scope: ContextScope) throws -> AgentCandidates {
        guard let rows = reply.items else { throw LinkFailure() }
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

/// Offline fallback for literal-only review. Never reorder a successful TiMem page.
enum AgentShortlist {
    static let window = 20

    static func applies(to topic: String, scope: ContextScope, phone: Bool) -> Bool {
        !phone && (scope == .all || scope == .session)
            && AgentQuery.hybridTopic(topic, in: scope) != nil
    }

    private struct Key: Identifiable {
        let id: String
        let at: Double
        let discussion: String?
        let onTopic: Bool

        init(id: String, at: Double, text: String?, opening: String? = nil, focus: [String] = []) {
            self.id = id
            self.at = at
            // Compare the question separately from the answer. Generic greetings
            // and shared agent instructions are poor identifiers for a discussion.
            let prompt = (opening ?? "").components(separatedBy: "\n\n").first ?? ""
            onTopic = !focus.isEmpty && focus.allSatisfy { prompt.localizedCaseInsensitiveContains($0) }
            let question = onTopic && prompt.count >= 8 ? prompt : nil
            discussion = text.map {
                let span = question ?? $0
                return String(span.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
            }
        }
    }

    /// Sample the opening discussion of each recent day alongside the newest
    /// matches. Both lists come from the same scoped scan. Compare short spans
    /// around the keyword so identical preambles do not hide different replies.
    static func select(in db: SQL, visibility: String, term: String, end: Int) throws -> [String] {
        let words = LinkedItem.searchWords(term)
        let keyword = OriginalText(words: words)
        let compound = words.count > 1
        let phrase = compound
            ? "instr(lower(title||' '||source||' '||body||' '||note),lower(?\(words.count + 1)))>0" : "1"
        let bindings = compound ? words + [term] : words
        // A short abbreviation may first appear in a later reply. All terms
        // still have to match the same original before sampling its first turn.
        let longer = words.filter { $0.count > 2 }
        let focus = compound && !longer.isEmpty ? longer : words
        let predicate = keyword.predicate(in: ["title", "source", "body", "note"])
        let rows = try db.cancellableRead("""
            WITH matches AS MATERIALIZED (
                SELECT id,kind,coalesce(\(Archive.eventTime),created) AS at,\(phrase) AS exact_phrase
                FROM originals WHERE \(visibility) AND \(predicate)
            ), openings AS (
                SELECT id FROM (
                    SELECT id,at,row_number() OVER (PARTITION BY CAST(at/86400 AS INTEGER) ORDER BY exact_phrase DESC,at,id) AS position
                    FROM matches WHERE kind='conversation'
                ) WHERE position=1 ORDER BY at DESC,id LIMIT \(window)
            ), recent AS (
                SELECT id FROM matches ORDER BY exact_phrase DESC,at DESC,id LIMIT \(window)
            ), candidates AS (
                SELECT id,at,kind,exact_phrase,(id IN recent OR id IN openings) AS sampled FROM matches
                ORDER BY sampled DESC,exact_phrase DESC,at DESC,id LIMIT ?
            )
            SELECT id,at,sampled,CASE WHEN sampled AND kind='conversation' THEN
                (SELECT \(keyword.excerpt("body")) FROM originals WHERE id=candidates.id) END AS sample,
                CASE WHEN sampled AND kind='conversation' THEN
                (SELECT substr(body,1,256) FROM originals WHERE id=candidates.id) END AS opening
            FROM candidates ORDER BY sampled DESC,exact_phrase DESC,at DESC,id
            """, bindings + [String(end + 2 * window)])
        let head = rows.prefix { $0["sampled"] == "1" }
        let literal = head.map {
            Key(id: $0["id"], at: Double($0["at"]) ?? 0, text: $0.values["sample"],
                opening: $0.values["opening"], focus: focus)
        }
        let ordered = diversify(literal).map(\.id) + rows.dropFirst(head.count).map { $0["id"] }
        return Array(ordered.prefix(end))
    }

    /// Defer copies and bursts without dropping any IDs from later literal pages.
    private static func diversify(_ keys: [Key]) -> [Key] {
        var seen = Set<String>()
        var times = [Double]()
        var leading = [Key](), nearby = [Key](), copies = [Key]()
        for key in keys {
            if let text = key.discussion, !text.isEmpty {
                if !seen.insert(text).inserted {
                    copies.append(key)
                    continue
                }
                if times.filter({ abs($0 - key.at) < 3600 }).count >= 2 {
                    nearby.append(key)
                    continue
                }
                times.append(key.at)
            }
            leading.append(key)
        }
        // When follow-ups repeat, prefer conversations about the topic to
        // incidental mentions. Preserve the pinned hit and non-session slots.
        if !copies.isEmpty, leading.count > 1 {
            let slots = leading.indices.dropFirst().filter { leading[$0].discussion != nil }
            let discussions = slots.map { leading[$0] }
            let ordered = discussions.filter(\.onTopic) + discussions.filter { !$0.onTopic }
            for (index, key) in zip(slots, ordered) { leading[index] = key }
        }
        // Even when the entire discussion fits in an hour, surface its
        // beginning before further variations of the latest follow-up.
        if let first = nearby.indices.min(by: { nearby[$0].at < nearby[$1].at }) {
            leading.append(nearby.remove(at: first))
        }
        return leading + nearby + copies
    }
}

extension AgentContext.Source {
    /// Closed constants only. Never use a caller-supplied display name as a SQL fragment.
    var predicate: String {
        switch self {
        case .browser, .manual, .files, .agents:
            return "channel='\(rawValue)'"
        case .wechat:
            return "0"  // Separate live source, available only to a manual Mac review.
        default:
            let name = self == .chatgpt ? "ChatGPT" : LocalAgent(rawValue: rawValue)?.name
            guard let name else { return "0" }
            let archive = "(channel='agents' AND source='\(name.replacingOccurrences(of: "'", with: "''"))')"
            let site: String? = switch self {
            case .chatgpt: "ChatGPT"
            case .claude: "Claude"
            case .gemini: "Gemini"
            default: nil
            }
            let browser = site.map { " OR (channel='browser' AND source='\($0)')" } ?? ""
            return "(kind='conversation' AND (\(archive)\(browser)))"
        }
    }
}

protocol AgentContextReader: Sendable {
    func context(_ term: String, allowed: [String: Int], readings: Bool,
                 excluded: [String], limit: Int, sources: [String], context: AgentContext?) async throws -> [OriginalVectors.Hit]
}

extension OriginalVectors: AgentContextReader {}

extension LocalStore {
    /// For archived originals, rank only shared records in the requested category.
    /// WeChat and gallery evidence use separate live checks on the Mac.
    func agentScope(_ scope: ContextScope, source: AgentContext.Source? = nil) -> String {
        let kind = TimelineFilter(category: scope.category).capturePredicate ?? "0"
        return [
            Self.visibleSource, Self.sharedOriginal,
            "NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')",
            kind, source?.predicate ?? ""
        ].filter { !$0.isEmpty }.joined(separator: " AND ")
    }

    /// Agent requests use the worker's page unchanged. A browsing client can
    /// still page through its separate literal archive beyond the ranked window.
    func hybridCandidates(scope: ContextScope, topic: String, limit: Int, offset: Int = 0,
                          sharedOnly: Bool = false, phone: Bool = false,
                          manualMac: Bool = false, context: AgentContext? = nil,
                          literalScope: Bool = false, reader: (any AgentContextReader)? = nil) async throws -> AgentCandidates {
        guard AgentQuery.permitsTopic(topic, in: scope), (1...50).contains(limit) else { throw LinkFailure() }
        func page() throws -> AgentCandidates {
            try originalCandidates(scope: scope, term: topic, limit: limit, offset: offset,
                                   phone: phone, sharedOnly: sharedOnly || context != nil, context: AgentCandidates(),
                                   review: true, source: context?.source)
        }
        if let context {
            guard context.valid, !phone, offset == 0, limit <= 20 else { throw LinkFailure() }
        }
        let count = context != nil ? limit : min(AgentShortlist.window, max(limit, OriginalResults.highlights + 1))
        let library = try archive()
        let revision = library.revision
        var predicate = agentScope(scope, source: context?.source)
        let words = literalScope ? LinkedItem.searchWords(topic) : []
        if literalScope {
            guard sharedOnly else { throw LinkFailure() }
            // Automatic application grants already allow these direct matches.
            // Constrain the input before ranking, even for an explicit intent.
            predicate += " AND " + OriginalText(words: words).predicate(in: ["title", "source", "body", "note"])
        }
        let rows = try library.db.cancellableRead("SELECT id,item_id,version FROM originals WHERE " + predicate, words)
        var allowed = [String: Int]()
        var ids = [String: String]()
        for row in rows {
            guard !row["item_id"].isEmpty, let version = Int(row["version"]) else { throw LinkFailure() }
            allowed[row["item_id"]] = version
            ids[row["item_id"]] = row["id"]
        }
        let sources: [String] = manualMac && scope == .all && !phone && !sharedOnly
            ? ["wechat", "photo", "video"].filter { context?.source == nil || context?.source?.rawValue == $0 } : []
        guard !allowed.isEmpty || !sources.isEmpty else { return context == nil ? try page() : AgentCandidates() }
        let readings = try !literalScope && (scope == .all || scope == .session) && library.allowed("agents")
            && FileManager.default.fileExists(atPath: Library.support.appendingPathComponent("TiMem/sessions/reading.sqlite3").path)
        let hits: [OriginalVectors.Hit]
        do {
            hits = try await (reader ?? vectors).context(topic, allowed: allowed, readings: readings, excluded: [],
                                                         limit: count, sources: sources, context: context)
        } catch is LocalFailure {
            try Task.checkCancellation()
            return try page()
        }
        try Task.checkCancellation()
        // The actor can process edits and revocations during the context request.
        guard try archive().revision == revision else { throw IndexRevisionChanged() }
        if hits.isEmpty { return context == nil ? try page() : AgentCandidates() }
        guard hits.count <= count else { throw LinkFailure() }
        let rankedIDs = try hits.map { hit -> String in
            guard !hit.segment.isEmpty else { throw LinkFailure() }
            if hit.source != nil {
                guard sources.contains(hit.kind), allowed[hit.item] == nil else { throw LinkFailure() }
                return "source-" + Library.hash(hit.item)
            }
            guard allowed[hit.item] == hit.version, let id = ids[hit.item] else { throw LinkFailure() }
            return id
        }
        guard Set(rankedIDs).count == hits.count else { throw LinkFailure() }
        let verified = try verifiedCandidates(hits, in: library, ids: ids, scope: scope, topic: topic,
                                              phone: phone, sources: sources, readings: readings, sourceFilter: context?.source)
        guard library.revision == revision else { throw IndexRevisionChanged() }
        if context != nil { return verified }
        return try originalCandidates(scope: scope, term: topic, limit: limit, offset: offset,
                                      phone: phone, sharedOnly: sharedOnly, context: verified)
    }

    private func verifiedCandidates(_ hits: [OriginalVectors.Hit], in library: Archive, ids: [String: String],
                                    scope: ContextScope, topic: String, phone: Bool, sources: [String],
                                    readings: Bool, sourceFilter: AgentContext.Source?) throws -> AgentCandidates {
        var result = AgentCandidates()
        let originals = hits.filter { $0.source == nil }.map(\.item)
        let visible = try originals.isEmpty ? [:] : agentOriginals(scope: scope, items: originals, phone: phone, source: sourceFilter)
        for hit in hits {
            try Task.checkCancellation()
            if let source = hit.source {
                let (item, locator) = try sourceCandidate(source, term: topic, item: hit.item)
                guard sources.contains(item.kind), result.references[item.id] == nil else { throw LinkFailure() }
                result.references[item.id] = try AgentReference(hit: hit, locator: locator, candidate: item)
                result.items.append(item)
                continue
            }
            guard let row = visible[hit.item], ids[hit.item] == row["id"],
                  Int(row["version"]) == hit.version else { throw LinkFailure() }
            var ref: AgentReference
            var turns = [SessionTurn]()
            if hit.citations != nil {
                guard hit.raw == true || readings, row["kind"] == "conversation" else { throw LinkFailure() }
                turns = try library.dialogue(row["id"])
                ref = try AgentReference(hit: hit, row: row, turns: turns)
            } else {
                ref = try AgentReference(hit: hit, text: Self.originalText(row), hint: hit.excerpt, turn: nil)
            }
            ref.sourceFilter = sourceFilter
            let item = try ref.excerpt(row, topic: topic, turns: turns, phone: phone)
            // Only an ordinary, reproducible literal excerpt can use a fixed
            // repeat grant. A cited turn or a related match stays one-time.
            if hit.raw == true, hit.citations == nil, hit.focus != nil, !phone,
               try item == Self.originalItem(row, term: topic, phone: false) {
                result.repeatable.insert(item.id)
            }
            result.items.append(item)
            result.references[item.id] = ref
        }
        return result
    }

    /// Approval, delivery and receipt review read from the same current projection.
    func agentOriginals(scope: ContextScope, items: [String], phone: Bool = false,
                        source: AgentContext.Source? = nil) throws -> [String: DBRow] {
        guard (1...20).contains(items.count) else { throw LinkFailure() }
        let marks = Array(repeating: "?", count: items.count).joined(separator: ",")
        let metadata = phone ? ",phone_url(url) AS original_url,tags,duration" : ""
        let rows = try archive().db.cancellableRead("""
            SELECT id,item_id,version,kind,substr(title,1,320) AS title,substr(source,1,120) AS source,
                   body,note,coalesce(\(Archive.eventTime),created) AS at \(metadata)
            FROM originals WHERE \(agentScope(scope, source: source)) AND item_id IN (\(marks))
            """, items)
        guard rows.count == items.count else { throw LinkFailure(String(localized: "原件已变化或已停止共享。")) }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["item_id"], $0) })
    }
}
