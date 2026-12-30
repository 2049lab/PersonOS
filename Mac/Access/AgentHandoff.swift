import Foundation

/// An opt-in, literal session read over the existing context_read transport.
/// Never infer a project from a title, a working directory or a nearby turn.
struct AgentHandoff {
    private static let prefix = "@personos/handoff:"
    static let writers: [LocalAgent] = [.codex, .claude, .hermes]
    let project: String
    let since: Double

    static func reserved(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(prefix)
    }

    init?(_ query: String) {
        let parts = query.components(separatedBy: " ")
        guard (1...2).contains(parts.count), parts[0].hasPrefix(Self.prefix) else { return nil }
        let path = String(parts[0].dropFirst(Self.prefix.count))
        guard !path.isEmpty, path.utf16.count <= 160, ContextTags.filter("#" + path) == path else { return nil }
        project = path
        if parts.count == 2 {
            guard parts[1].hasPrefix("since:"),
                  let stamp = Double(parts[1].dropFirst("since:".count)),
                  stamp.isFinite, stamp >= 0, stamp < 253402300800 else { return nil }
            since = stamp
        } else {
            since = 0
        }
    }

    func header(_ agent: LocalAgent) -> String { "#handoff/\(agent.id)/\(project)" }

    /// A disconnect or removal may race an archive read or a contended audit
    /// write. Check the durable policy once more before releasing any text.
    static func stillShared(_ items: [LinkedItem]) -> Bool {
        guard !items.isEmpty else { return true }
        var sources = Set<String>(), keys = ["agents"]
        for item in items {
            if item.id.hasPrefix("session-") {
                guard let writer = writers.first(where: { $0.name == item.source }) else { return false }
                sources.insert(writer.key)
            } else if !item.id.hasPrefix("studio-") { return false }
            keys += ["restore:" + item.id, "local-journal:" + item.id]
        }
        keys += sources
        let marks = Array(repeating: "?", count: keys.count).joined(separator: ",")
        guard let policy = try? SQL(Library.database, readOnly: true).run(
            "SELECT key,value FROM policy WHERE key IN (\(marks))", keys
        ) else { return false }
        return !policy.contains { $0["value"] == "off" }
            && sources.isSubset(of: policy.filter { $0["value"] == "on" }.map { $0["key"] })
    }

    /// A copied response cannot become a new handoff when imported by another
    /// client. Only the original speaker's explicitly marked, dated turn counts.
    private func latest(_ turns: [SessionTurn], writer: LocalAgent, row: DBRow) -> LinkedItem? {
        let marker = header(writer)
        let origin = row["node"].isEmpty ? "" : " · 节点 " + Library.hash(row["node"]).prefix(8)
        var newest: LinkedItem?
        for (index, turn) in turns.enumerated() {
            guard turn.role == "assistant", let stamp = turn.at, stamp.isFinite, stamp > since,
                  stamp >= (newest?.created ?? 0), turn.text.hasPrefix(marker),
                  turn.text.unicodeScalars.count <= LinkedItem.excerptLimit,
                  let newline = turn.text.firstIndex(where: \.isNewline),
                  turn.text[..<newline] == marker else { continue }
            let body = turn.text[turn.text.index(after: newline)...]
            guard !body.allSatisfy(\.isWhitespace), !body.contains("#handoff/") else { continue }
            // Do not disclose the original title (often the first user prompt).
            // The receipt and a repeat grant bind the original version and ordinal
            // as well as the exact text, source, time and unchanged session ID.
            newest = LinkedItem(id: row["id"], kind: "session",
                                title: "\(project) · 第 \(index + 1) 条 · v\(row["version"])",
                                text: turn.text, source: writer.name + origin, created: stamp)
        }
        // An explicit follow-up in this same project, session and source can
        // withdraw its earlier handoff without deleting any original turns.
        if let text = newest?.text, text.drop(while: { !$0.isNewline })
            .trimmingCharacters(in: .whitespacesAndNewlines) == "!withdraw" { return nil }
        return newest
    }

    fileprivate func read(in archive: Archive, visibility: String, client: String, limit: Int,
                          originalID: String?, devices: Set<UUID>, reader: UUID?) throws -> [LinkedItem] {
        guard (1...20).contains(limit) else { throw LinkFailure() }
        let revision = archive.revision
        // The client label is only a negative filter. It never confers a right.
        let name = client.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A received session has no local sync:<agent> setting. Its authority
        // comes from a still-paired uploader recorded by ingest, never a label.
        var join = ""
        var node = "NULL"
        var clauses = [String](), parameters = [String]()
        if !devices.isEmpty, try !archive.db.run(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='studio_origins'"
        ).isEmpty {
            parameters = devices.map(\.uuidString).sorted()
            let marks = Array(repeating: "?", count: parameters.count).joined(separator: ",")
            join = """
                LEFT JOIN (SELECT item,min(device) AS node FROM studio_origins
                           WHERE device IN (\(marks)) GROUP BY item) ON item=originals.id
                """
            node = "node"
        }
        for writer in Self.writers {
            let same = writer.name.lowercased() == name || writer.id == name
            let local = same && reader == nil ? "0" : "EXISTS (SELECT 1 FROM policy WHERE key=? AND value='on')"
            clauses.append("""
                (source=? AND ((id GLOB 'session-*' AND \(local))
                    OR (id GLOB 'studio-*' AND \(node) IS NOT NULL AND \(node)<>?))
                 AND (instr(body,?)>0 OR instr(body,?)>0))
                """)
            parameters.append(writer.name)
            if local != "0" { parameters.append(writer.key) }
            parameters += [same ? reader?.uuidString ?? "" : "", header(writer) + "\n", header(writer) + "\r\n"]
        }
        if let originalID { parameters.append(originalID) }
        // Bound dialogue loads. Only the structured archive can distinguish an
        // actual assistant turn from a quoted speaker label in a user's message.
        let rows = try archive.db.cancellableRead("""
            SELECT id,source,version,\(node) AS node FROM originals \(join)
            WHERE \(visibility) AND channel='agents'
              AND (\(clauses.joined(separator: " OR "))) \(originalID == nil ? "" : "AND id=?")
            ORDER BY updated DESC,id LIMIT 40
            """, parameters)
        var items = [LinkedItem]()
        for row in rows {
            try Task.checkCancellation()
            guard let writer = Self.writers.first(where: { $0.name == row["source"] }) else { continue }
            let turns = try archive.dialogue(row["id"])
            guard archive.revision == revision else { throw LinkFailure("会话已变化，请重新申请。") }
            if let item = latest(turns, writer: writer, row: row) { items.append(item) }
        }
        try archive.refresh()
        guard archive.revision == revision else { throw LinkFailure("会话已变化，请重新申请。") }
        let ordered = items.sorted { $0.created == $1.created ? $0.id < $1.id : $0.created > $1.created }
        var seen = Set<String>(), result = [LinkedItem]()
        for item in ordered {
            let body = item.text.drop(while: { !$0.isNewline }).trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.insert(body).inserted { result.append(item) }
            if result.count == limit { break }
        }
        return result
    }
}

extension LocalStore {
    func agentHandoffs(_ request: AgentHandoff, client: String, limit: Int,
                       originalID: String? = nil, devices: Set<UUID> = [], reader: UUID? = nil) throws -> [LinkedItem] {
        try request.read(in: archive(), visibility: agentScope(.session), client: client,
                         limit: limit, originalID: originalID, devices: devices, reader: reader)
    }
}
