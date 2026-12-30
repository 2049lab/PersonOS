import Foundation

/// Metadata-only selection and discovery. The approved parser and encrypted
/// outbox are the same ones used by the desktop app.
enum NodeAgents {
    struct Source: Codable, Sendable {
        var eligible = 0, staged = 0, skipped = 0, rejected = 0
    }

    /// Count the encoded session RPCs attempted in this pass. This excludes
    /// transport framing, replies, probes and the independent file queue.
    struct UploadBudget {
        static let limit = 32 * 1024 * 1024
        private(set) var bytes = 0

        mutating func admit(_ request: PersonalHostCall) throws -> Bool {
            let size = try JSONEncoder().encode(request).count
            guard size <= Self.limit - bytes else { return false }
            bytes += size
            return true
        }
    }

    static func preview(_ settings: NodeSettings) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for agent in settings.agents {
            let found = agent.discover(home: Library.agentHome, includingArchived: true)
            guard !found.unreadable else { throw LinkFailure("Cannot inspect \(agent.name). Check file access.") }
            if agent.usesDatabase, let file = found.files.first {
                counts[agent.id] = try roots(file, agent).count
            } else {
                counts[agent.id] = found.files.count
            }
        }
        return counts
    }

    static func prepare(_ settings: NodeSettings, peer: PersonalHostPeer) async throws {
        let agents = settings.agents.filter { settings.history?[$0.id] == .new }
        guard !agents.isEmpty else { return }
        guard peer.rights == [.collect], agents.isSubset(of: peer.sources)
        else { throw LinkFailure("This pairing does not allow these sources.") }
        let box = try PersonalHostOutbox(folder: NodeMain.root, peer: peer)
        for agent in agents where try await box.baseline(for: agent) == nil {
            let found = agent.discover(home: Library.agentHome, includingArchived: true)
            try await initialize(agent, found, box)
        }
    }

    private static func roots(_ file: AgentFile, _ agent: LocalAgent) throws -> [String] {
        guard AgentFile(file.url) != nil else { throw LinkFailure("Cannot inspect \(agent.name).") }
        let db = try SQL.sessionDatabase(file.url)
        if agent == .opencode { return try OpenCodeSessions(db).ids() }
        return try db.run("SELECT id FROM sessions WHERE parent_session_id IS NULL").map { $0["id"] }
    }

    private static func token(_ file: AgentFile, _ agent: LocalAgent) -> String {
        // A format or location migration must not make an existing session eligible as new.
        if agent == .gemini { return Library.hash(file.url.deletingPathExtension().path) }
        if agent == .kimi, let id = LocalAgent.kimiSessionID(file.url) {
            return Library.hash(id.replacingOccurrences(of: ":main:", with: ":"))
        }
        // Codex rollouts move to archived_sessions and may be compressed in place.
        // The filename still identifies the same session after either operation.
        guard agent == .codex || agent == .dsh else { return file.key }
        var url = file.url
        if ["zst", "zstd"].contains(url.pathExtension) { url.deletePathExtension() }
        return Library.hash(url.lastPathComponent)
    }

    private static func initialize(_ agent: LocalAgent, _ found: LocalAgent.Discovery,
                                   _ box: PersonalHostOutbox) async throws {
        try Task.checkCancellation()
        guard !found.unreadable else { throw LinkFailure("Cannot identify existing \(agent.name) sessions.") }
        let excluded: Set<String>
        if agent.usesDatabase, let file = found.files.first {
            excluded = Set(try roots(file, agent).map(Library.hash))
        } else {
            excluded = Set(found.files.map { token($0, agent) })
        }
        try await box.initializeBaseline(excluded, for: agent)
    }

    static func scan(_ agent: LocalAgent, history: NodeHistory, box: PersonalHostOutbox) async throws -> Source {
        let found = agent.discover(home: Library.agentHome, includingArchived: true)
        var excluded: Set<String> = []
        if history == .new {
            if let baseline = try await box.baseline(for: agent) {
                excluded = baseline
            } else {
                try await initialize(agent, found, box)
                excluded = try await box.baseline(for: agent) ?? []
            }
        } else {
            try await box.includeHistory(for: agent)
        }

        let files = found.files.filter { agent.usesDatabase || excluded.isEmpty || !excluded.contains(token($0, agent)) }
        let changed = try await box.pending(files, agent: agent)
        let threads = agent == .codex && !changed.isEmpty ? SessionIndex.codexThreads(home: Library.agentHome) : [:]
        var result = Source(eligible: files.count, rejected: found.unreadable ? 1 : 0)
        for file in changed {
            try Task.checkCancellation()
            do {
                let entries = try autoreleasepool {
                    if threads[file.url.path]?.isInternal == true { return [Capture]() }
                    if agent.usesDatabase && !excluded.isEmpty {
                        // Do not open the transcript of an excluded session just
                        // because another row in this SQLite database changed.
                        return try roots(file, agent).filter { !excluded.contains(Library.hash($0)) }.flatMap { id in
                            try Task.checkCancellation()
                            return try file.captures(from: agent, selecting: id)
                        }
                    }
                    return try file.captures(from: agent)
                }
                result.staged += try await box.stage(entries, file: file, agent: agent)
                if entries.isEmpty { result.skipped += 1 }
            } catch is CancellationError { throw CancellationError() }
            catch { result.rejected += 1 }
        }
        return result
    }
}
