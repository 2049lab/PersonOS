import Foundation
import SQLite3

enum ContextScope: String, CaseIterable {
    case all, note, web, file, audio, session, memory, library, matter, goal, person, day

    var title: String {
        switch self {
        case .all: "所有原件"
        case .note: "手记"
        case .web: "网页剪藏"
        case .file: "文件"
        case .audio: "录音"
        case .session: "AI 会话"
        case .memory: "记忆"
        case .library: "连接器资料"
        case .matter: "事项"
        case .goal: "目标"
        case .person: "人物"
        case .day: "按天回顾"
        }
    }

    var category: Category {
        switch self {
        case .all, .memory, .library, .matter, .goal, .person, .day: .all
        case .note: .journal
        case .web: .web
        case .file: .file
        case .audio: .audio
        case .session: .session
        }
    }
}

extension LinkedItem {
    static let excerptLimit = 8_000

    // Bound the number of text scans. Tags have their own exact-path semantics.
    static func searchWords(_ term: String) -> [String] {
        let words = term.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...6).contains(words.count), !term.hasPrefix("#"), !term.hasPrefix("＃") else { return [term] }
        return words
    }

    private static func match(_ value: String, query: String) -> Range<String.Index>? {
        guard !query.isEmpty else { return nil }
        if let hit = value.range(of: query, options: .caseInsensitive) { return hit }
        let words = searchWords(query)
        guard words.count > 1 else { return nil }
        // The project or source is often in the title. Anchor on a word actually in the text.
        for word in words.reversed() {
            if let hit = value.range(of: word, options: .caseInsensitive) { return hit }
        }
        return nil
    }

    func preview(matching query: String) -> String {
        let body = preview
        guard let hit = Self.match(body, query: query) else { return body }
        let start = body.index(hit.lowerBound, offsetBy: -24, limitedBy: body.startIndex) ?? body.startIndex
        return (start == body.startIndex ? "" : "…") +
            body[start...].prefix(180).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// Use the exact same bounded text on the approval screen and on the wire.
    static func excerpt(_ value: String, matching query: String, limit: Int = excerptLimit) -> String {
        let scalars = value.unicodeScalars
        guard scalars.index(scalars.startIndex, offsetBy: limit + 1, limitedBy: scalars.endIndex) != nil
        else { return value }
        let match = Self.match(value, query: query)
        let start = match.flatMap { scalars.index($0.lowerBound, offsetBy: -min(1200, limit / 4), limitedBy: scalars.startIndex) }
            ?? scalars.startIndex
        let end = scalars.index(start, offsetBy: limit - 2, limitedBy: scalars.endIndex) ?? scalars.endIndex
        return (start == scalars.startIndex ? "" : "…") + String(scalars[start..<end]) +
            (end == scalars.endIndex ? "" : "…")
    }
}

extension LocalStore {
    private func searchTerm(_ query: String, limit: Int, offset: Int) throws -> String {
        guard (1...50).contains(limit), (0...1_000_000).contains(offset), query.unicodeScalars.count <= 256,
              !query.utf8.contains(0) else { throw LinkFailure(String(localized: "请缩短搜索词或缩小范围。")) }
        return query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func linkedItems(scope: ContextScope, query: String, limit: Int, offset: Int = 0, sharedOnly: Bool = false) async throws -> [LinkedItem] {
        let term = try searchTerm(query, limit: limit, offset: offset)
        if scope == .memory { return try await linkedMemories(term, limit: limit, offset: offset, literalOnly: sharedOnly) }
        let modes: [ContextScope: Int] = [.library: 2, .matter: 1, .goal: 3, .person: 4, .day: 6]
        if let mode = modes[scope] {
            let reply = try await StoryWorker.call(scope == .library ? "library" : "facet", mode: mode,
                                                   query: term, offset: offset, literalOnly: sharedOnly)
            guard reply.status == "ready" else { throw LinkFailure(String(localized: "本机索引尚未就绪，请在 Mac 的「记忆」中检查进度。")) }
            return (reply.items ?? []).prefix(limit).map { entry in
                LinkedItem(id: scope.rawValue + "-" + entry.id, kind: scope.rawValue,
                           title: String(entry.title.prefix(320)), text: LinkedItem.excerpt(entry.summary ?? "", matching: term),
                           source: scope == .library ? entry.names : scope.title + " · 自动整理", created: entry.at)
            }
        }
        if !sharedOnly, let topic = AgentQuery.hybridTopic(term, in: scope) {
            return try await hybridCandidates(scope: scope, topic: topic, limit: limit, offset: offset).items
        }
        return try originalPage(scope: scope, term: term, limit: limit, offset: offset, originalID: nil,
                                phone: false, sharedOnly: sharedOnly)
    }

    /// Use the same visibility checks and excerpt bounds when verifying an earlier approval.
    func linkedOriginals(scope: ContextScope, term: String, limit: Int, offset: Int = 0,
                         originalID: String? = nil) throws -> [LinkedItem] {
        try originalCandidates(scope: scope, term: term, limit: limit, offset: offset, originalID: originalID,
                               phone: false, sharedOnly: false, context: AgentCandidates(), review: true).items
    }

    /// Apply the same URL validation to search and display before paging. A rejected URL
    /// must not be discoverable by searching for credentials, file names or local paths.
    static func registerLibraryURL(in db: SQL) throws {
        let status = sqlite3_create_function(db.db, "phone_url", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_DIRECTONLY,
                                             nil, { context, _, args in
            guard let value = args?[0], let text = sqlite3_value_text(value),
                  (1...2048).contains(sqlite3_value_bytes(value)) else { return }
            let raw = String(cString: text)
            guard raw.utf8.count == sqlite3_value_bytes(value),
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil else { return }
            sqlite3_result_value(context, value)
        }, nil, nil)
        guard status == SQLITE_OK else { throw LinkFailure(String(localized: "无法核对剪藏链接。")) }
    }

    static let visibleSource = "NOT EXISTS (SELECT 1 FROM policy WHERE key=originals.channel AND value='off')"
    static let sharedOriginal = "NOT EXISTS (SELECT 1 FROM policy WHERE key='local-journal:'||originals.id AND value='off')"

    private func originalPage(scope: ContextScope, term: String, limit: Int, offset: Int,
                              originalID: String?, phone: Bool, sharedOnly: Bool = false) throws -> [LinkedItem] {
        try originalCandidates(scope: scope, term: term, limit: limit, offset: offset, originalID: originalID,
                               phone: phone, sharedOnly: sharedOnly, context: AgentCandidates()).items
    }

    func originalCandidates(scope: ContextScope, term: String, limit: Int, offset: Int, originalID: String? = nil,
                            phone: Bool, sharedOnly: Bool, context: AgentCandidates,
                            review: Bool = false) throws -> AgentCandidates {
        try originalCandidates(scope: scope, term: term, limit: limit, offset: offset, originalID: originalID,
                               phone: phone, sharedOnly: sharedOnly, rankedIDs: context.items.map(\.id),
                               review: review) { _ in context }
    }

    func originalCandidates(scope: ContextScope, term: String, limit: Int, offset: Int, originalID: String? = nil,
                            phone: Bool, sharedOnly: Bool, rankedIDs: [String], review: Bool,
                            resolve: (Set<String>) throws -> AgentCandidates) throws -> AgentCandidates {
        try Task.checkCancellation()
        let archive = try archive()
        if phone { try Self.registerLibraryURL(in: archive.db) }
        let predicate = TimelineFilter(category: scope.category, liveOnly: false).capturePredicate ?? "0"
        var terms = [Self.visibleSource]
        var values = [String]()
        var phrase = "0"
        if phone || sharedOnly {
            terms.append(Self.sharedOriginal)
        }
        if !predicate.isEmpty { terms.append(predicate) }
        let visibility = terms.joined(separator: " AND ")
        let shortlist = review && originalID == nil && AgentShortlist.applies(to: term, scope: scope, phone: phone)
        if let originalID {
            terms.append("id=?")
            values.append(originalID)
        }
        if let tag = ContextTags.filter(term) {
            terms.append(Archive.tagPredicate)
            values.append(tag.lowercased())
        } else if !shortlist && !term.isEmpty {
            let text = "instr(lower(title||' '||source||' '||body||' '||note),lower(?))>0"
            if phone && [.all, .web, .session].contains(scope) {
                let link = "channel='browser' AND instr(lower(url),lower(?))>0 AND phone_url(url) IS NOT NULL"
                terms.append("(\(text) OR (\(link)))")
                values += [term, term]
            } else if !phone {
                // Every word must be present in the same visible original. No wider fallback.
                let words = LinkedItem.searchWords(term)
                terms += Array(repeating: text, count: words.count)
                values += words
                if words.count > 1 {
                    phrase = text
                    values.insert(term, at: 0)
                }
            } else {
                terms.append(text)
                values.append(term)
            }
        }
        let metadata = phone ? ",phone_url(url) AS original_url,tags,duration" : ""
        // Rank only row IDs, keeping multi-megabyte bodies out of the page sorter.
        // Without a search anchor one extra scalar suffices to detect truncation.
        let prefix = LinkedItem.excerptLimit + 1
        let content = term.isEmpty
            ? "substr(body,1,\(prefix)) AS body,substr(note,1,\(prefix)) AS note"
            : "body,note"
        try Task.checkCancellation()
        // Merge IDs before paging. A related result on page one must neither
        // duplicate an original nor push the last literal of that page out of reach.
        let direct: Set<String>, page: [String]
        if shortlist {
            let selected = try AgentShortlist.select(in: archive.db, visibility: visibility, term: term,
                                                     rankedIDs: rankedIDs, end: limit + offset)
            direct = selected.direct
            page = Array(selected.ordered.dropFirst(offset))
        } else {
            struct Key: Identifiable { let id: String }
            let skip = rankedIDs.isEmpty ? offset : 0
            let end = limit + offset - skip
            let ids = try archive.db.cancellableRead("""
                SELECT id,coalesce(\(Archive.eventTime),created) AS at,\(phrase) AS exact_phrase
                FROM originals WHERE \(terms.joined(separator: " AND "))
                ORDER BY exact_phrase DESC,at DESC,id LIMIT ? OFFSET ?
                """, values + [String(end), String(skip)]).map { Key(id: $0["id"]) }
            let ordered = OriginalResults.ordered(literal: ids, context: rankedIDs.map { Key(id: $0) }, limit: end)
            page = ordered.dropFirst(offset - skip).map(\.id)
            direct = Set(ids.map(\.id))
        }
        let selected = Set(page)
        let revision = archive.revision
        let context = try resolve(selected)
        guard archive.revision == revision,
              !direct.contains(where: { context.references[$0]?.source != nil }) else { throw LinkFailure() }
        let visible = page.filter { direct.contains($0) && context.references[$0]?.evidence == nil }
        var items = Dictionary(uniqueKeysWithValues: context.items.map { ($0.id, $0) })
        var references = context.references.filter { selected.contains($0.key) }
        if !visible.isEmpty {
            let marks = Array(repeating: "?", count: visible.count).joined(separator: ",")
            let rows = try archive.db.cancellableRead("""
                SELECT id,kind,substr(title,1,320) AS title,substr(source,1,120) AS source,
                       \(content),coalesce(\(Archive.eventTime),created) AS at \(metadata)
                FROM originals WHERE id IN (\(marks)) AND \(visibility)
                """, visible)
            guard rows.count == visible.count else { throw LinkFailure() }
            for row in rows {
                items[row["id"]] = try Self.originalItem(row, term: term, phone: phone)
                references[row["id"]] = nil
            }
        }
        let resolved = page.compactMap { items[$0] }
        guard resolved.count == page.count else { throw LinkFailure() }
        return AgentCandidates(items: resolved, references: references)
    }

    static func originalText(_ row: DBRow) -> String {
        [row["note"], row["body"]].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func originalItem(_ row: DBRow, term: String, phone: Bool, passage: String? = nil) throws -> LinkedItem {
        let kind: ContextScope = switch row["kind"] {
        case "journal": .note
        case "conversation": .session
        case "audio": .audio
        case "file": .file
        default: .web
        }
        let text = passage ?? originalText(row)
        var item = LinkedItem(id: row["id"], kind: kind.rawValue, title: row["title"],
                              text: LinkedItem.excerpt(text, matching: term), source: row["source"],
                              created: Double(row["at"]) ?? 0)
        if phone {
            item.originalURL = row.values["original_url"]
            // Archive.index has already combined explicit tags and owner-authored annotations.
            let tags = try JSONDecoder().decode([String].self, from: Data(row["tags"].utf8))
            item.ownerTags = Array(tags.lazy.filter { !$0.isEmpty && $0.utf16.count <= 256 }.prefix(16))
            if let seconds = Double(row["duration"]), seconds.isFinite, seconds > 0 {
                item.durationSeconds = seconds
            }
        }
        return item
    }

    private func memoryEntries() throws -> [MemoryEntry] {
        let file = Library.support.appendingPathComponent("Insights/Memory.json")
        return FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([MemoryEntry].self, from: Data(contentsOf: file)) : []
    }

    private func manualPage(_ query: String, category: Perspective? = nil, literalOnly: Bool) async throws -> [MemoryEntry] {
        let all = try memoryEntries()
        let entries = all.filter { category == nil || $0.category.tab == category }
        let literal = entries.filter { entry in
            let fact = entry.latest
            let fields = [fact.name, fact.summary, fact.state, fact.focus, fact.context, fact.pending]
            if category != nil {
                return query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) }
            }
            return query.isEmpty || (fact.name + " " + Self.manualBody(fact)).localizedCaseInsensitiveContains(query)
        }
        let matches = category == nil ? literal.sorted { $0.latest.date > $1.latest.date } : literal
        guard !literalOnly, !query.isEmpty, matches.count < min(50, entries.count) else { return matches }
        let seen = Set(matches.map(\.id))
        let eligible = entries.prefix(500)
        let rows = eligible.map { entry in
            StoryWorker.Manual(id: entry.id.uuidString, title: String(entry.latest.name.prefix(320)),
                               summary: String(Self.manualBody(entry.latest).prefix(2_000)),
                               at: entry.latest.date.timeIntervalSince1970)
        }
        let reply: StoryReply?
        do {
            let excluded = eligible.filter { seen.contains($0.id) }.map { $0.id.uuidString }
            reply = try await StoryWorker.call("manual", query: query, excluded: excluded, manual: rows)
        } catch is LocalFailure {
            reply = nil
        }
        try Task.checkCancellation()
        let current = try memoryEntries()
        guard current.map(\.id) == all.map(\.id), current.map(\.latest) == all.map(\.latest),
              current.map(\.category) == all.map(\.category) else { throw LinkFailure(String(localized: "记忆已变化，请重新查询。")) }
        var result = matches
        var used = seen
        for hit in reply?.items ?? [] where result.count < 50 {
            guard let entry = eligible.first(where: { $0.id.uuidString == hit.id }),
                  used.insert(entry.id).inserted else { throw LinkFailure() }
            result.append(entry)
        }
        return result
    }

    private static func manualBody(_ fact: InsightFact) -> String {
        [fact.state, fact.summary, fact.focus, fact.context, fact.pending]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func linkedMemories(_ query: String, limit: Int, offset: Int, literalOnly: Bool) async throws -> [LinkedItem] {
        let matches = try await manualPage(query, literalOnly: literalOnly)
        var page = matches.dropFirst(offset).prefix(limit).map { entry in
            let fact = entry.latest
            return LinkedItem(id: "memory-" + entry.id.uuidString, kind: "memory",
                              title: String(fact.name.prefix(320)), text: LinkedItem.excerpt(Self.manualBody(fact), matching: query),
                              source: entry.category.storageName, created: fact.date.timeIntervalSince1970)
        }
        let index = Library.support.appendingPathComponent("TiMem/engine")
        guard page.count < limit, ["atlas.sqlite3", "index.sqlite3"].contains(where: {
            FileManager.default.fileExists(atPath: index.appendingPathComponent($0).path)
        }) else { return page }
        let reply = try await StoryWorker.call("threads", query: query, offset: max(0, offset - matches.count),
                                               literalOnly: literalOnly)
        if reply.status == "ready" {
            page += (reply.items ?? []).prefix(limit - page.count).map {
                LinkedItem(id: "thread-" + $0.id, kind: "memory", title: String($0.title.prefix(320)),
                           text: LinkedItem.excerpt($0.summary ?? $0.names, matching: query),
                           source: "主线 · 自动整理", created: $0.at)
            }
        }
        return page
    }

    /// Phone-only projections must never become new scopes for AgentQuery.
    private func phoneLibrary(_ term: String, limit: Int, offset: Int, allowRefresh: Bool, literalOnly: Bool) async throws -> [LinkedItem] {
        var result = try await StoryWorker.call("phone_library", mode: 2, query: term, offset: offset, literalOnly: literalOnly)
        // The desktop refresh timer pauses while its window is concealed. A paired read may
        // refresh the same local index, but must recheck visibility before returning any rows.
        if allowRefresh && (result.status == "waiting" || result.status == "changed") {
            let refresh = try await StoryWorker.call("sync")
            for attempt in 0..<4 {
                try Task.checkCancellation()
                if attempt > 0 || refresh.status == "waiting" { try await Task.sleep(for: .seconds(1)) }
                result = try await StoryWorker.call("phone_library", mode: 2, query: term, offset: offset, literalOnly: literalOnly)
                if result.status != "waiting" { break }
            }
        }
        guard result.status == "ready" else { throw LinkFailure(String(localized: "Mac 暂未完成索引更新，请稍后重试。")) }
        return (result.items ?? []).prefix(limit).map { row in
            LinkedItem(id: "library-" + row.id, kind: "library", title: String(row.title.prefix(320)),
                       text: LinkedItem.excerpt(row.summary ?? "", matching: term), source: row.names,
                       created: row.at, speakerNames: row.speakerNames)
        }
    }

    func phonePage(scope: String, query: String, limit: Int, offset: Int, allowRefresh: Bool = true,
                   literalOnly: Bool = false) async throws -> (title: String, items: [LinkedItem], oneTimeIDs: Set<String>) {
        let term = try searchTerm(query, limit: limit, offset: offset)
        if !literalOnly, let shared = ContextScope(rawValue: scope), let topic = AgentQuery.hybridTopic(term, in: shared) {
            let result = try await hybridCandidates(scope: shared, topic: topic, limit: limit, offset: offset,
                                                    sharedOnly: true, phone: true)
            return (shared.title, result.items, result.oneTimeIDs)
        }
        let page = try await phoneProjection(scope: scope, term: term, limit: limit, offset: offset,
                                             allowRefresh: allowRefresh, literalOnly: literalOnly)
        return (page.title, page.items, [])
    }

    private func phoneProjection(scope: String, term: String, limit: Int, offset: Int, allowRefresh: Bool,
                                 literalOnly: Bool) async throws -> (title: String, items: [LinkedItem]) {
        if ["media", "photo", "movie"].contains(scope) {
            return ("图库", try phoneMedia(scope: scope, query: term, limit: limit, offset: offset))
        }
        if scope == "library" {
            return (ContextScope.library.title, try await phoneLibrary(term, limit: limit, offset: offset, allowRefresh: allowRefresh, literalOnly: literalOnly))
        }
        if let shared = ContextScope(rawValue: scope) {
            if [.all, .note, .web, .file, .audio, .session].contains(shared) {
                return (shared.title, try originalPage(scope: shared, term: term, limit: limit, offset: offset,
                                                       originalID: nil, phone: true))
            }
            return (shared.title, try await linkedItems(scope: shared, query: term, limit: limit, offset: offset, sharedOnly: literalOnly))
        }
        if let category = Self.phoneCategories[scope] {
            let page = try await manualPage(term, category: category, literalOnly: literalOnly)
                .dropFirst(offset).prefix(limit)
            return (category.storageName, page.map { $0.phoneItem(scope: scope, term: term) })
        }
        if scope == "knowledge" {
            return ("知识", try await phoneKnowledge(term, limit: limit, offset: offset))
        }
        guard let section = Self.phoneStories[scope] else { throw LinkFailure(String(localized: "请检查记忆分类或更新 Mac 上的 PersonOS。")) }
        let excluded = scope == "storyOriginals" ? try hiddenOriginals() : nil
        let reply = try await StoryWorker.call(section.action, mode: section.mode, query: term,
                                               offset: offset, excluded: excluded, literalOnly: literalOnly)
        guard reply.status == "ready" else { throw LinkFailure(String(localized: "本机索引尚未就绪，请在 Mac 的「记忆」中检查进度。")) }
        if let excluded, excluded != (try hiddenOriginals()) { throw LinkFailure(String(localized: "可见资料已变化，请重新读取。")) }
        return (section.title, (reply.items ?? []).prefix(limit).map { row in
            LinkedItem(id: scope + "-" + row.id, kind: scope, title: String(row.title.prefix(320)),
                       text: LinkedItem.excerpt(row.summary ?? row.names, matching: term),
                       source: scope == "storyOriginals" ? row.names : section.title + " · 自动整理", created: row.at)
        })
    }

    private static let phoneCategories: [String: Perspective] = [
        "project": .project, "manualGoal": .goal, "manualPerson": .person, "cognition": .cognition, "profile": .profile
    ]
    private static let phoneStories: [String: (title: String, action: String, mode: Int)] = [
        "thread": ("主线", "phone_threads", 0), "mixed": ("跨来源主线", "phone_threads", 7),
        "storyOriginals": ("全部原件", "phone_originals", 2),
        "video": ("视频", "facet", 5), "storySession": ("AI 会话", "facet", 8)
    ]

    func hiddenOriginals() throws -> [String] {
        try archive().db.run("""
            SELECT id FROM originals WHERE channel IN (SELECT key FROM policy WHERE value='off')
               OR 'local-journal:'||id IN (SELECT key FROM policy WHERE value='off') ORDER BY id
            """).map { $0["id"] }
    }

    private func phoneKnowledge(_ term: String, limit: Int, offset: Int) async throws -> [LinkedItem] {
        let manifest = Library.support.appendingPathComponent("Kristal/knowledge.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        let input = KristalLibrary.Input(action: "phone_cards", query: term, limit: limit, offset: offset)
        guard let rows = try await KristalLibrary.read(input).phoneCards else {
            throw LinkFailure(String(localized: "无法读取知识卡片，请在 Mac 上重新载入。"))
        }
        return rows.map { row in
            LinkedItem(id: "knowledge-" + row.id, kind: "knowledge", title: String(row.title.prefix(320)),
                       text: LinkedItem.excerpt(row.content, matching: term), source: "知识卡片", created: row.created)
        }
    }

    func savePhoneNote(id: UUID, text: String, created: Double) throws {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, text.unicodeScalars.count <= 8000, !text.utf8.contains(0),
              created > 0, created <= Date().timeIntervalSince1970 + 86400 else {
            throw LinkFailure(String(localized: "请检查手记时间和长度，最多保存 8000 字。"))
        }
        let a = try archive()
        let key = "iphone-" + id.uuidString
        if let existing = try a.get(key) {
            guard existing.kind == "journal", existing.text == text else {
                throw LinkFailure(String(localized: "这条手记在 Mac 上有其他版本。"))
            }
            return
        }
        let title = String(body.prefix(500).split(whereSeparator: \.isNewline).first?.prefix(75) ?? "")
        let capture = Capture(id: key, kind: "journal", url: "", title: title, text: text, source: "iPhone",
                              tags: ContextTags.paths(in: text), created: created, updated: Date().timeIntervalSince1970)
        _ = try a.save(capture, channel: "manual")
    }

    func logDeviceAccess(_ action: String) throws {
        try archive().log("access", action, "")
    }
}

private extension MemoryEntry {
    func phoneItem(scope: String, term: String) -> LinkedItem {
        let fields = [(category.storageFocus, latest.focus), (category.storageContext, latest.context),
                      (category.storagePending, latest.pending)]
        let lines = [latest.state, latest.horizon?.storageTitle ?? "", latest.summary] + fields.compactMap { label, value in
            value.isEmpty ? nil : label + "\n" + value
        }
        let text = lines.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return LinkedItem(id: "memory-" + id.uuidString, kind: scope, title: String(latest.name.prefix(320)),
                          text: LinkedItem.excerpt(text, matching: term), source: category.storageName,
                          created: latest.date.timeIntervalSince1970)
    }
}
