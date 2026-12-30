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

    /// studio_origins records *every* device that has ever uploaded a prefix.
    /// Replaying that prefix must not transfer authorship of a later handoff.
    /// Store only the first uploader of each new marked turn, never its text.
    static func recordOrigins(in db: SQL, id: String, agent: LocalAgent, device: UUID,
                              appended: ArraySlice<SessionTurn>, inheritedCount: Int) throws {
        guard writers.contains(agent) else { return }
        let marks = appended.indices.filter { index in
            let turn = appended[index]
            return turn.role == "assistant" && turn.text.hasPrefix("#handoff/\(agent.id)/")
        }
        guard !marks.isEmpty else { return }
        try db.write {
            try db.run("""
                CREATE TABLE IF NOT EXISTS handoff_origins(
                    item TEXT, ordinal INTEGER, device TEXT NOT NULL, PRIMARY KEY(item, ordinal))
                """)
            for mark in marks {
                // A fork repeats the original branch up to the split. Mark
                // those ordinals as inherited so the copy cannot outlive a
                // withdrawal on the original branch or acquire a new author.
                try db.run("INSERT OR IGNORE INTO handoff_origins VALUES(?,?,?)",
                           [id, String(mark), mark < inheritedCount ? "" : device.uuidString])
            }
        }
    }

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
    private func latest(_ turns: [SessionTurn], writer: LocalAgent) -> Int? {
        let marker = header(writer)
        // The transcript is append ordered. A clock correction must not
        // resurrect the previous update after a withdrawal or replacement.
        for index in turns.indices.reversed() {
            let turn = turns[index]
            guard turn.role == "assistant", let stamp = turn.at, stamp.isFinite, stamp > 0,
                  turn.text.hasPrefix(marker),
                  turn.text.unicodeScalars.count <= LinkedItem.excerptLimit,
                  let newline = turn.text.firstIndex(where: \.isNewline),
                  turn.text[..<newline] == marker else { continue }
            let body = turn.text[turn.text.index(after: newline)...]
            let value = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !value.contains("#handoff/") else { continue }
            // Only this session, writer and exact project can withdraw its handoff.
            return value == "!withdraw" || stamp <= since ? nil : index
        }
        return nil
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
        var imported = "0"
        var hasOrdinals = false
        var clauses = [String](), parameters = [String]()
        let tables = try devices.isEmpty ? [] : archive.db.run(
            "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('studio_origins','handoff_origins')"
        ).map { $0["name"] }
        if tables.contains("studio_origins") {
            hasOrdinals = tables.contains("handoff_origins")
            parameters = devices.map(\.uuidString).sorted()
            let marks = Array(repeating: "?", count: parameters.count).joined(separator: ",")
            // For earlier hosts, trust only a non-forked session with exactly
            // one uploader, including peers that are now revoked.
            join = """
                LEFT JOIN (SELECT item,CASE WHEN min(device)=max(device) AND item='studio-'||min(source)
                           THEN min(device) END AS node
                           FROM studio_origins GROUP BY item HAVING max(device IN (\(marks))))
                           AS uploads ON uploads.item=originals.id
                """
            imported = "id GLOB 'studio-*' AND uploads.item IS NOT NULL"
        }
        for writer in Self.writers {
            let same = writer.name.lowercased() == name || writer.id == name
            let allowLocal = !same || reader != nil
            let local = allowLocal ? "EXISTS (SELECT 1 FROM policy WHERE key=? AND value='on')" : "0"
            clauses.append("""
                (source=? AND ((id GLOB 'session-*' AND \(local)) OR (\(imported)))
                 AND (instr(body,?)>0 OR instr(body,?)>0))
                """)
            parameters.append(writer.name)
            if allowLocal { parameters.append(writer.key) }
            parameters += [header(writer) + "\n", header(writer) + "\r\n"]
        }
        if let originalID { parameters.append(originalID) }
        // Bound dialogue loads. Only the structured archive can distinguish an
        // actual assistant turn from a quoted speaker label in a user's message.
        let rows = try archive.db.cancellableRead("""
            SELECT id,source,version \(join.isEmpty ? "" : ",uploads.node") FROM originals \(join)
            WHERE \(visibility) AND channel='agents'
              AND (\(clauses.joined(separator: " OR "))) \(originalID == nil ? "" : "AND id=?")
            ORDER BY updated DESC,id LIMIT 40
            """, parameters)
        var items = [LinkedItem]()
        for row in rows {
            try Task.checkCancellation()
            guard let writer = Self.writers.first(where: { $0.name == row["source"] }) else { continue }
            let turns = try archive.dialogue(row["id"])
            guard archive.revision == revision else { throw LinkFailure(String(localized: "会话已变化，请重新申请。")) }
            guard let index = latest(turns, writer: writer), let stamp = turns[index].at else { continue }
            var source = writer.name
            if row["id"].hasPrefix("studio-") {
                let origin = try hasOrdinals ? archive.db.run(
                    "SELECT device FROM handoff_origins WHERE item=? AND ordinal=?", [row["id"], String(index)]
                ).first?["device"] : nil
                guard let device = UUID(uuidString: origin ?? row["node"]), devices.contains(device) else { continue }
                if device == reader && (writer.id == name || writer.name.lowercased() == name) { continue }
                source += " · 节点 " + Library.hash(device.uuidString).prefix(8)
            }
            // Never disclose a session title, which often quotes the first user prompt.
            items.append(LinkedItem(id: row["id"], kind: "session",
                                    title: "\(project) · 第 \(index + 1) 条 · v\(row["version"])",
                                    text: turns[index].text, source: source, created: stamp))
        }
        try archive.refresh()
        guard archive.revision == revision else { throw LinkFailure(String(localized: "会话已变化，请重新申请。")) }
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
        let items = try request.read(in: archive(), visibility: agentScope(.session), client: client,
                                     limit: limit, originalID: originalID, devices: devices, reader: reader)
        if let reader { try logDeviceAccess("Mac \(reader.uuidString.prefix(8)) · 项目交接 · \(items.count) 条") }
        return items
    }
}
