import Foundation

/// A pointer into an available source. No message text is retained in the index.
struct LocalSession: Sendable, Equatable {
    let agent: LocalAgent
    let file: URL
    let id: String
    var title: String
    let started: Date?
    let origin: String
    var isInternal = false
    var needsOrigin = false
    var updated: Date?
    var userTimes: [Double] = []
    var key: String { "session-" + Library.hash(agent.rawValue + ":" + id) }
}

enum CodexOrigin {
    static func isInternal(_ threadSource: String?, _ source: Any?) -> Bool {
        let hidden = ["subagent", "sub_agent", "guardian_review", "memory_consolidation", "internal"]
        if let threadSource, hidden.contains(threadSource) { return true }
        if let name = source as? String {
            if hidden.contains(name) { return true }
            guard name.hasPrefix("{"), let decoded = try? JSONSerialization.jsonObject(with: Data(name.utf8))
            else { return false }
            return isInternal(nil, decoded)
        }
        guard let fields = source as? [String: Any] else { return false }
        return hidden.contains { fields.keys.contains($0) }
    }
}

enum SourceTime {
    static func parse(_ string: String) -> Date? {
        if let number = Double(string), number.isFinite, number > 0 {
            let seconds = number > 1e11 ? number / 1000 : number
            return seconds < 253402300800 ? Date(timeIntervalSince1970: seconds) : nil
        }
        return (try? Date(string, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(string, strategy: .iso8601))
    }
}

actor SessionIndex {
    struct Result: Sendable {
        var events = [Event]()
        var unavailable = 0
        var pendingHistory = false
    }
    private var cache = [URL: (String, LocalSession)]()

    /// Comparing every preview and its turn times can be as expensive as a cached directory scan.
    func changes(in report: Result, excluding hidden: Set<String>, since previous: [Event]) throws -> [Event]? {
        try Task.checkCancellation()
        let incoming = hidden.isEmpty ? report.events : report.events.filter { !hidden.contains($0.id) }
        try Task.checkCancellation()
        let unchanged = incoming.elementsEqual(previous) { $0.session == $1.session && $0.stamp == $1.stamp }
        return unchanged ? nil : incoming
    }

    func scan(home: URL, deferHistory: Bool = false) throws -> Result {
        var result = Result()
        var seen = Set<String>()
        var next = [URL: (String, LocalSession)]()
        var pending: [URL] = []
        for agent in LocalAgent.allCases {
            try Task.checkCancellation()
            let discovery = agent.discover(home: home, includingArchived: true)
            if discovery.unreadable { result.unavailable += 1 }
            guard !discovery.files.isEmpty else { continue }
            let titles = agent == .codex ? AgentsView.titles(home.appendingPathComponent(".codex")) : [:]
            let threads = agent == .codex ?
                Self.codexThreads(home: home, matching: Set(discovery.files.lazy.map { $0.url.path })) : [:]
            for file in discovery.files {
                try Task.checkCancellation()
                do {
                    let entries: [LocalSession]
                    if agent == .opencode {
                        entries = try OpenCodeSessions(SQL.sessionDatabase(file.url)).index(file: file.url)
                    } else if agent == .hermes {
                        entries = try hermes(file.url)
                    } else if var thread = threads[file.url.path] {
                        // Old Codex indexes lack thread_source. The rollout can still identify a worker.
                        if thread.needsOrigin {
                            if let (stamp, previous) = cache[file.url], stamp == file.stamp, previous.needsOrigin {
                                thread.isInternal = previous.isInternal
                            } else {
                                thread.isInternal = try header(file.url, agent: agent).isInternal
                            }
                        }
                        entries = [thread]
                    } else if let (stamp, item) = cache[file.url], stamp == file.stamp {
                        entries = [item]
                    } else {
                        entries = [try header(file.url, agent: agent)]
                    }
                    for var entry in entries {
                        guard !entry.isInternal else {
                            next[file.url] = (file.stamp, entry)
                            continue
                        }
                        guard seen.insert(entry.key).inserted else { continue }
                        if let title = titles[entry.id], !title.isEmpty { entry.title = title }
                        if agent == .codex { entry.title = CodexPrompt.title(entry.title) }
                        if agent.usesDatabase {
                            result.events.append(Event(entry))
                            continue
                        }
                        if let start = entry.started, !Calendar.current.isDate(start, inSameDayAs: entry.updated ?? file.changed) {
                            if let (stamp, old) = cache[file.url], stamp == file.stamp, old.id == entry.id,
                               !old.isInternal, old.updated == entry.updated {
                                entry.userTimes = old.userTimes
                            } else if deferHistory && !Calendar.current.isDateInToday(entry.updated ?? file.changed) {
                                result.pendingHistory = true
                                result.events.append(Event(entry))
                                continue
                            } else {
                                pending.append(file.url)
                            }
                        }
                        next[file.url] = (file.stamp, entry)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { result.unavailable += 1 }
            }
        }
        // The first pass renders today's activity promptly. Compressed history is read in
        // bounded batches on the second pass. No file mtime is used as an activity.
        for offset in stride(from: 0, to: pending.count, by: 12) {
            try Task.checkCancellation()
            let batch = pending[offset..<min(pending.count, offset + 12)]
            let times = try AgentsView.activity(batch.map { $0.path })
            for url in batch {
                if let values = times[url.path] { next[url]?.1.userTimes = values }
                else if let (_, entry) = next.removeValue(forKey: url) {
                    result.unavailable += 1
                    result.events.append(Event(entry))
                }
            }
        }
        for (_, entry) in next.values where !entry.isInternal { result.events.append(Event(entry)) }
        cache = next
        result.events.sort(by: Event.newest)
        return result
    }

    // Only paths matched to a discovered regular file can become a clickable result.
    static func codexThreads(home: URL, matching paths: Set<String>? = nil) -> [String: LocalSession] {
        var result = [String: LocalSession]()
        visitCodexThreads(home: home, matching: paths, includeDetails: true) { path, row, hidden in
            let date = SourceTime.parse(row["start"])
            guard date != nil || hidden else { return }
            result[path] = LocalSession(agent: .codex, file: URL(fileURLWithPath: path, isDirectory: false),
                id: row["id"], title: row["title"], started: date, origin: "会话创建", isInternal: hidden,
                needsOrigin: !hidden && row["thread_source"].isEmpty,
                updated: SourceTime.parse(row["updated_at_ms"]) ?? SourceTime.parse(row["updated_at"]))
        }
        return result
    }

    // Sync needs only the exclusion set. Avoid materializing every title, date and URL
    // when previously skipped child tasks are rediscovered alongside a changed log.
    static func internalCodexPaths(home: URL, matching paths: Set<String>) -> Set<String> {
        var hidden = Set<String>()
        visitCodexThreads(home: home, matching: paths, includeDetails: false) { path, _, isInternal in
            if isInternal { hidden.insert(path) }
        }
        return hidden
    }

    private static func visitCodexThreads(home: URL, matching paths: Set<String>?, includeDetails: Bool,
                                          visit: (String, DBRow, Bool) -> Void) {
        if paths?.isEmpty == true { return }
        let folder = home.appendingPathComponent(".codex")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let versions = names.filter { $0.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil }
        for name in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
            let url = folder.appendingPathComponent(name)
            guard url.resolvingSymlinksInPath().path == url.path,
                  let db = try? SQL(url, readOnly: true),
                  let columns = try? db.run("PRAGMA table_info(threads)").map({ $0["name"] }) else { continue }
            var fields = ["id", "rollout_path"] + ["thread_source", "source"].filter(columns.contains)
            if includeDetails {
                let title = columns.contains("name") ? "coalesce(nullif(name,''),title)" : "title"
                let start = columns.contains("created_at_ms") ? "coalesce(nullif(created_at_ms,0),created_at)" : "created_at"
                fields += ["updated_at_ms", "updated_at"].filter(columns.contains)
                fields += [title + " AS title", start + " AS start"]
            }
            let query = "SELECT \(fields.joined(separator: ",")) FROM threads"
            guard let rows = try? codexRows(db, query: query, paths: paths) else { continue }
            if rows.isEmpty { return }
            let ids = paths != nil && rows.count <= 800 ? rows.map { $0["id"] } : []
            let filter = ids.isEmpty ? "" :
                " WHERE child_thread_id IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")"
            let edges = try? db.run("SELECT child_thread_id FROM thread_spawn_edges" + filter, ids)
            let children = Set(edges?.map { $0["child_thread_id"] } ?? [])
            for row in rows where !row["id"].isEmpty {
                let path = row["rollout_path"]
                let compressed = path + ".zst"
                let matchPlain = paths?.contains(path) ?? true
                let matchCompressed = paths?.contains(compressed) ?? true
                guard matchPlain || matchCompressed else { continue }
                let hidden = children.contains(row["id"]) || CodexOrigin.isInternal(row["thread_source"], row["source"])
                if matchPlain { visit(path, row, hidden) }
                if matchCompressed { visit(compressed, row, hidden) }
            }
            return
        }
    }

    private static func codexRows(_ db: SQL, query: String, paths: Set<String>?) throws -> [DBRow] {
        // SQLite compares path bytes. For non-ASCII names, leave matching to Swift so a
        // decomposed filename cannot bypass a child exclusion stored in composed form.
        guard let paths, paths.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }) else {
            return try db.run(query)
        }
        // Codex can keep the uncompressed path after a rollout moves to its .zst file.
        let candidates = Array(paths) + paths.compactMap { $0.hasSuffix(".zst") ? String($0.dropLast(4)) : nil }
        if candidates.count <= 800 {
            let placeholders = Array(repeating: "?", count: candidates.count).joined(separator: ",")
            return try db.run(query + " WHERE rollout_path IN (\(placeholders))", candidates)
        }
        // Keep a large backfill below SQLite's parameter limit. Older builds may lack json_each.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let values = String(decoding: try encoder.encode(candidates), as: UTF8.self)
        do {
            return try db.run(query + " WHERE rollout_path IN (SELECT value FROM json_each(?))", [values])
        } catch let failure as LocalFailure where !failure.databaseBusy {
            return try db.run(query)
        }
    }

    private func hermes(_ file: URL) throws -> [LocalSession] {
        let db = try SQL.sessionDatabase(file)
        let columns = try db.run("PRAGMA table_info(sessions)").map { $0["name"] }
        let name = columns.contains("title") ? "title" : "''"
        let times = try db.run("""
            SELECT m.session_id, m.timestamp FROM messages m JOIN sessions s ON s.id=m.session_id
            WHERE s.parent_session_id IS NULL AND m.role='user'
            """)
        let groups = Dictionary(grouping: times) { $0["session_id"] }
        return try db.run("SELECT id, \(name) AS title, started_at FROM sessions WHERE parent_session_id IS NULL").map {
            LocalSession(agent: .hermes, file: file, id: $0["id"], title: $0["title"],
                         started: SourceTime.parse($0["started_at"]), origin: "会话创建",
                         userTimes: groups[$0["id"]]?.compactMap { SourceTime.parse($0["timestamp"])?.timeIntervalSince1970 } ?? [])
        }
    }

    // Decoding keys are intentionally limited to envelope metadata. Avoid reading the rest
    // of a large or compressed rollout once a timestamp has been located.
    private struct Envelope: Decodable {
        struct Metadata: Decodable { let id, timestamp: String? }
        struct Timestamp: Decodable {
            let value: Date?
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let number = try? value.decode(Double.self) { self.value = SourceTime.parse(String(number)) }
                else { self.value = SourceTime.parse(try value.decode(String.self)) }
            }
        }
        let type, id, sessionId, customTitle, title: String?
        let timestamp, createdAt: Timestamp?
        let payload: Metadata?
    }
    // These two providers use a different envelope. Keep transcript text out of the preview index.
    private struct CLIHeader: Decodable {
        let sessionId: String?
        let startTime, timestamp, time, created_at: Envelope.Timestamp?
    }

    private func cliHeader(_ url: URL, agent: LocalAgent) throws -> LocalSession {
        let decoder = JSONDecoder()
        var id = agent == .kimi ? LocalAgent.kimiSessionID(url) : nil
        var start: Date?
        if agent == .gemini && url.pathExtension == "json" {
            let record = try decoder.decode(CLIHeader.self, from: Data(contentsOf: url, options: .mappedIfSafe))
            id = record.sessionId
            start = record.startTime?.value
        } else {
            var lines = 0
            do {
                try AgentLog.read(url, chunkSize: 4096) { line in
                    lines += 1
                    guard lines <= 32 else { throw HeaderComplete() }
                    guard let record = try? decoder.decode(CLIHeader.self, from: line) else { return }
                    if agent == .gemini {
                        id = id ?? record.sessionId
                        start = record.startTime?.value ?? record.timestamp?.value
                    } else {
                        start = record.timestamp?.value ?? record.time?.value ?? record.created_at?.value
                    }
                    if id != nil && start != nil { throw HeaderComplete() }
                }
            } catch is HeaderComplete {}
        }
        guard let id, !id.isEmpty else { throw LocalFailure(String(localized: "缺少会话标识")) }
        return LocalSession(agent: agent, file: url, id: id, title: "", started: start,
                            origin: agent == .kimi ? "首条事件" : "会话创建")
    }

    private struct HeaderComplete: Error {}
    private func header(_ url: URL, agent: LocalAgent) throws -> LocalSession {
        if agent == .gemini || agent == .kimi { return try cliHeader(url, agent: agent) }
        let decoder = JSONDecoder()
        var id: String?
        var title = ""
        var start: Date?
        var origin = "会话创建"
        var lines = 0
        var hidden = false
        do {
            try AgentLog.read(url, chunkSize: 4096) { line in
                lines += 1
                guard lines <= 32 else { throw HeaderComplete() }
                guard let record = try? decoder.decode(Envelope.self, from: line) else { return }
                let meta = record.type == "session_meta" || record.type == "session"
                id = id ?? record.sessionId ?? (meta ? record.payload?.id ?? record.id : nil)
                if agent == .codex, meta,
                   let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   let payload = json["payload"] as? [String: Any] {
                    hidden = CodexOrigin.isInternal(payload["thread_source"] as? String, payload["source"])
                    if hidden { throw HeaderComplete() }
                }
                if let name = record.customTitle ?? (meta ? record.title : nil) { title = name }
                let created = record.createdAt?.value ?? (meta ? record.payload?.timestamp.flatMap(SourceTime.parse) : nil)
                start = created ?? record.timestamp?.value
                if start != nil {
                    if !meta && created == nil { origin = "首条事件" }
                    throw HeaderComplete()
                }
            }
        } catch is HeaderComplete {}
        guard let id, !id.isEmpty else { throw LocalFailure(String(localized: "缺少会话标识")) }
        return LocalSession(agent: agent, file: url, id: id, title: title, started: start, origin: origin, isInternal: hidden)
    }
}

extension SQL {
    /// A closed WAL database in a read-only source may lack its sidecars.
    static func sessionDatabase(_ file: URL) throws -> SQL {
        guard file.resolvingSymlinksInPath().path == file.path,
              LocalAgent.allCases.contains(where: {
                  $0.usesDatabase && Library.agentHome.appendingPathComponent($0.directory).path == file.path
              }), AgentFile(file) != nil else { throw LocalFailure(String(localized: "来源路径已变更")) }
        // macOS presents its own /var and /tmp aliases even after URL normalization.
        let disk = file.path.hasPrefix("/var/") || file.path.hasPrefix("/tmp/")
            ? URL(fileURLWithPath: "/private" + file.path) : file
        do {
            let db = try SQL(disk, readOnly: true, noFollow: true)
            try db.run("SELECT 1 FROM sqlite_master LIMIT 1")
            return db
        } catch let failure as LocalFailure where failure.databaseBusy {
            // A live writer can exist before a journal becomes visible.
            throw failure
        } catch {
            guard !["-wal", "-shm", "-journal"].contains(where: {
                FileManager.default.fileExists(atPath: file.path + $0)
            }) else { throw error }
            return try SQL(disk, readOnly: true, immutable: true, noFollow: true)
        }
    }
}
