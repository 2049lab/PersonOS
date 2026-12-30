import Darwin
import Foundation

/// A published interpretation is a candidate. Only a human on this Mac can approve
/// it together with every supporting quotation from the same current original.
struct AgentReading: Sendable {
    let id: String
    let title, detail, category: String
    let date: Date
    let refs: [SessionReadings.Reference]

    static func topic(_ query: String, scope: ContextScope, manualMac: Bool, literalOnly: Bool) -> String? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard manualMac, !literalOnly, [.memory, .matter, .goal].contains(scope),
              !term.isEmpty, !term.hasPrefix("#"), !term.hasPrefix("＃"), !(term as NSString).isAbsolutePath
        else { return nil }
        return term
    }

    static func matches(_ snapshot: SessionReadings.Snapshot, scope: ContextScope, topic: String,
                        onlyID: String? = nil) -> [AgentReading] {
        guard !topic.isEmpty else { return [] }
        var result = [AgentReading]()
        func append(_ id: String, _ title: String, _ fields: [String], _ category: String, _ date: Date,
                    _ refs: [SessionReadings.Reference]) {
            guard let first = refs.first, (1...7).contains(refs.count),
                  Set(refs.compactMap(\.pointer)).count == refs.count,
                  refs.allSatisfy({ $0.item == first.item && $0.version == first.version &&
                      $0.originalID == first.originalID && $0.sessionID == first.sessionID && $0.role == "user" })
            else { return }
            let detail = fields.filter { !$0.isEmpty }.joined(separator: "\n")
            guard ([title, detail] + refs.map(\.quote)).contains(where: {
                $0.range(of: topic, options: [.literal, .caseInsensitive]) != nil
            }) else { return }
            let key = "reading-" + Library.hash(id)
            guard onlyID == nil || onlyID == key else { return }
            result.append(AgentReading(id: key, title: title, detail: detail, category: category, date: date, refs: refs))
        }
        if scope == .memory {
            for change in snapshot.changes where !change.reviewed && change.id.hasPrefix("ai-") {
                append(change.id, change.title, [change.topic, change.summary], "变化 · " + change.kind,
                       change.date, change.refs)
            }
            for method in snapshot.methods {
                append(method.id, method.title, [method.topic, method.purpose] + method.steps + method.checks,
                       "研究方法", method.date, method.refs)
            }
        }
        for entry in snapshot.perspectives where !entry.reviewed && entry.id.hasPrefix("path-") {
            guard let path = entry.path, entry.kind == "project" || entry.kind == "goal",
                  scope == .memory || scope == (entry.kind == "project" ? .matter : .goal) else { continue }
            let category = entry.kind == "project" ? "项目" : "目标"
            append(entry.id, entry.title, [entry.topic, entry.summary], category + " · " + path.stage,
                   entry.date, entry.refs)
        }
        return result.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    private func evidence(_ ref: SessionReadings.Reference, turns: [SessionTurn]) -> AgentReference.Evidence? {
        guard let pointer = ref.pointer, let index = Int(pointer.dropFirst(5)), turns.indices.contains(index),
              pointer == String(format: "turn-%09d", index), ref.label == "U\(index + 1)",
              let at = turns[index].at, abs(at - ref.date.timeIntervalSince1970) < 0.001,
              ref.role == "user", turns[index].role == "user", !ref.quote.isEmpty else { return nil }
        let body = turns[index].text
        guard let range = body.range(of: ref.quote, options: .literal),
              range == body.range(of: ref.quote, options: [.literal, .backwards]),
              !turns.indices.contains(where: { other in
                  guard other != index, turns[other].role == "user", let time = turns[other].at,
                        floor(time) == floor(at) else { return false }
                  return turns[other].text.range(of: ref.quote, options: .literal) != nil
              }) else { return nil }
        let scalars = body.unicodeScalars
        let start = scalars.distance(from: scalars.startIndex, to: range.lowerBound)
        return AgentReference.Evidence(index: index, role: ref.role, at: at, digest: Library.hash(body),
                                       quote: start..<(start + ref.quote.unicodeScalars.count))
    }

    func verified(in row: DBRow, turns: [SessionTurn], scope: ContextScope) -> (LinkedItem, AgentReference)? {
        guard let first = refs.first, row["channel"] == "agents", row["kind"] == "conversation",
              row["id"] == first.originalID, row["item_id"] == first.item, Int(row["version"]) == first.version
        else { return nil }
        let citations = refs.compactMap { evidence($0, turns: turns) }
        guard citations.count == refs.count,
              citations.allSatisfy({ row["body"].range(of: turns[$0.index].text, options: .literal) != nil })
        else { return nil }
        let clock = ISO8601DateFormatter()
        let quotes = refs.map { "【本人 · \(clock.string(from: $0.date))】\n\($0.quote)" }
        let text = ([detail] + quotes).joined(separator: "\n\n")
        guard text.unicodeScalars.count <= LinkedItem.excerptLimit, title.count <= 320 else { return nil }
        let item = LinkedItem(id: id, kind: scope.rawValue, title: title, text: text,
                              source: category + " · 自动候选，待核对", created: date.timeIntervalSince1970)
        let binding = Library.hash([id, first.sessionID, first.originalID].joined(separator: "\n"))
        return (item, AgentReference(reading: binding, item: first.item, version: first.version, evidence: citations))
    }
}

extension LocalStore {
    /// Compare markers and managed consent on both sides of a suspended read.
    /// The projection checks private files, publication contents and the SQLite ledger.
    private func readingPublication() throws -> [String]? {
        let folder = Library.support.appendingPathComponent("TiMem/sessions")
        var stamp = [String]()
        for name in ["timeline.enabled", "l3.enabled", "timeline.js", "changes.js"] {
            var info = stat()
            guard lstat(folder.appendingPathComponent(name).path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
                  info.st_nlink == 1 else { return nil }
            stamp.append("\(info.st_dev)/\(info.st_ino)/\(info.st_ctimespec.tv_sec)/\(info.st_ctimespec.tv_nsec)")
        }
        let db = try archive().db
        let rules = try db.run("""
            SELECT key,value FROM policy WHERE key IN
                ('agents','session_memory_generation','session_memory_l2','session_memory_l3')
            """)
        let policy = Dictionary(uniqueKeysWithValues: rules.map { ($0["key"], $0["value"]) })
        guard policy["agents"] != "off" else { return nil }
        if let generation = policy["session_memory_generation"] {
            guard policy["session_memory_l2"] == "on", policy["session_memory_l3"] == "on" else { return nil }
            stamp.append(generation)
        }
        return stamp
    }

    func agentReadings(scope: ContextScope, topic: String, limit: Int, onlyID: String? = nil,
                       canPresent: @MainActor @Sendable () -> Bool) async throws -> AgentCandidates {
        var result = AgentCandidates()
        guard (1...20).contains(limit), [.memory, .matter, .goal].contains(scope),
              let before = try readingPublication() else { return result }
        let library = try archive()
        let revision = library.revision
        let snapshot = await SessionReadings.load(forAgent: true, canPresent: canPresent)
        try Task.checkCancellation()
        let matches = AgentReading.matches(snapshot, scope: scope, topic: topic, onlyID: onlyID)
        guard !matches.isEmpty, try archive().revision == revision else { return result }
        let predicate = agentScope(.session)
        // One batch of original rows at a time. Never load dialogue for an unshared or stale item.
        for start in stride(from: 0, to: matches.count, by: 20) {
            let page = matches[start...].prefix(20)
            let ids = Array(Set(page.compactMap { $0.refs.first?.item }))
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            let rows = try library.db.cancellableRead("""
                SELECT id,channel,kind,item_id,version,body FROM originals
                WHERE \(predicate) AND channel='agents' AND kind='conversation' AND item_id IN (\(marks))
                """, ids)
            let visible = Dictionary(uniqueKeysWithValues: rows.map { ($0["item_id"], $0) })
            var cache = [String: [SessionTurn]]()
            for candidate in page {
                try Task.checkCancellation()
                guard let ref = candidate.refs.first, let row = visible[ref.item], ref.originalID == row["id"],
                      ref.version == Int(row["version"]) else { continue }
                if cache[ref.item] == nil { cache[ref.item] = try library.dialogue(ref.originalID) }
                guard let turns = cache[ref.item], let (item, proof) = candidate.verified(in: row, turns: turns, scope: scope)
                else { continue }
                result.items.append(item)
                result.references[item.id] = proof
                if result.items.count == limit { break }
            }
            if result.items.count == limit { break }
        }
        guard try archive().revision == revision, try readingPublication() == before else {
            throw LinkFailure("记忆已变化，请重新申请。")
        }
        return result
    }
}
