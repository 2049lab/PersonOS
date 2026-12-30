import Foundation

extension LocalStore {
  func activeAgents() throws -> Set<LocalAgent> {
    try agentSyncSettings().0
  }
  func allowedForSync(_ agent: LocalAgent, entries: [Capture]) throws -> [Capture] {
    let a = try archive()
    guard try a.allowed("agents"), try activeAgents().contains(agent) else { throw CancellationError() }
    return try entries.filter { try a.allowed("restore:" + $0.id) }
  }
  // The foreground store only reads policy. File hashing, checkpoint comparison and
  // waits on the source's SQLite writer must not serialize timeline and detail reads.
  nonisolated func pendingFiles(_ candidates: [AgentFile], for agent: LocalAgent, remote: Bool = false) async throws -> [AgentFile] {
    try Task.checkCancellation()
    let (active, allowed) = try await agentSyncSettings()
    guard allowed, active.contains(agent) else { throw CancellationError() }
    guard !candidates.isEmpty else { return [] }
    let changed: [AgentFile]
    if remote {
      // The host outbox already compared its own checkpoints.
      changed = candidates
    } else {
      let rows = try SQL(Library.database, readOnly: true).run(
        "SELECT path_hash,stamp FROM agent_files WHERE source=?", [agent.rawValue])
      let stamps = Dictionary(uniqueKeysWithValues: rows.lazy.map { ($0["path_hash"], $0["stamp"]) })
      changed = try candidates.filter {
        try Task.checkCancellation()
        return stamps[$0.key] != $0.stamp
      }
    }
    try Task.checkCancellation()
    guard agent == .codex, !changed.isEmpty else { return changed }
    let hidden = SessionIndex.internalCodexPaths(home: Library.agentHome, matching: Set(changed.lazy.map { $0.url.path }))
    try Task.checkCancellation()
    return changed.filter { !hidden.contains($0.url.path) }
  }
  func commitAgentFile(_ file: AgentFile, captures: [Capture], for agent: LocalAgent) throws -> Int
  {
    let a = try archive()
    guard try a.allowed("agents"), try activeAgents().contains(agent) else {
      throw CancellationError()
    }
    var count = 0
    for entry in captures {
      try Task.checkCancellation()
      guard try a.allowed("restore:" + entry.id) else { continue }
      if try saveChangedSession(entry, in: a) { count += 1 }
    }
    try a.db.run(
      "INSERT OR REPLACE INTO agent_files VALUES(?,?,?)", [agent.rawValue, file.key, file.stamp])
    return count
  }
  private func saveChangedSession(_ entry: Capture, in archive: Archive) throws -> Bool {
    let existing = try archive.get(entry.id)
    guard existing?.text != entry.text || (entry.occurred != nil && existing?.occurred != entry.occurred)
    else { return false }
    try saveSession(entry)
    return true
  }
}

extension LocalStore {
  private func checkOpenCodeScope() throws {
    try Task.checkCancellation()
    let (sources, allowed) = try agentSyncSettings()
    guard allowed && sources.contains(.opencode) else { throw CancellationError() }
  }

  private func openCodeCheckpoints(_ file: AgentFile) throws -> [DBRow] {
    try checkOpenCodeScope()
    let db = try policyDB()
    try db.run("""
      CREATE TABLE IF NOT EXISTS opencode_checkpoints(
        file_hash TEXT NOT NULL, session_hash TEXT NOT NULL, stamp TEXT NOT NULL,
        digest TEXT NOT NULL, PRIMARY KEY(file_hash,session_hash))
      """)
    return try db.run("SELECT session_hash,stamp,digest FROM opencode_checkpoints WHERE file_hash=?", [file.key])
  }

  // Only mark an individual session after the archive has accepted and read back its contents.
  private func commitOpenCode(_ entry: OpenCodeSessions.Entry, file: AgentFile) throws -> Bool {
    try checkOpenCodeScope()
    let db = try policyDB()
    var saved = false
    if let capture = entry.capture {
      let a = try archive()
      guard try a.allowed("restore:" + capture.id) else {
        try db.run("DELETE FROM opencode_checkpoints WHERE file_hash=? AND session_hash=?", [file.key, entry.key])
        return false
      }
      saved = try saveChangedSession(capture, in: a)
    }
    try db.run("INSERT OR REPLACE INTO opencode_checkpoints VALUES(?,?,?,?)",
               [file.key, entry.key, file.stamp, entry.digest])
    return saved
  }

  private func completeOpenCode(_ file: AgentFile) throws {
    try checkOpenCodeScope()
    let db = try policyDB()
    try db.write {
      try db.run("DELETE FROM opencode_checkpoints WHERE file_hash=? AND stamp<>?", [file.key, file.stamp])
      try db.run("INSERT OR REPLACE INTO agent_files VALUES(?,?,?)", [LocalAgent.opencode.id, file.key, file.stamp])
    }
  }

  /// Release the read transaction before waiting for the archive, including on malformed JSON.
  private nonisolated func openCodePage(_ ids: [String], file: AgentFile, previous: [String: String]) throws
    -> (entries: [OpenCodeSessions.Entry], failed: Int)
  {
    try Task.checkCancellation()
    let db = try SQL.sessionDatabase(file.url)
    let source = try OpenCodeSessions(db)
    do {
      return (try source.page(selecting: ids, previous: previous), 0)
    } catch is CancellationError {
      throw CancellationError()
    } catch let failure as LocalFailure where failure.databaseBusy {
      throw failure
    } catch {
      guard ids.count > 1 else { return ([], 1) }
      let halves = ids.count / 2
      let left = try openCodePage(Array(ids.prefix(halves)), file: file, previous: previous)
      let right = try openCodePage(Array(ids.dropFirst(halves)), file: file, previous: previous)
      return (left.entries + right.entries, left.failed + right.failed)
    }
  }

  /// A single OpenCode file can include thousands of sessions. Never materialize the whole
  /// transcript set or keep the store actor occupied for an entire backfill.
  nonisolated func syncOpenCode(_ file: AgentFile, report: @Sendable (AgentProgress) async -> Void) async throws
    -> AgentProgress
  {
    guard file.url == Library.agentHome.appendingPathComponent(LocalAgent.opencode.directory) else {
      throw LocalFailure(String(localized: "OpenCode 会话目录已变化。"))
    }
    let checkpoints = try await openCodeCheckpoints(file)
    let complete = Set(checkpoints.lazy.filter { $0["stamp"] == file.stamp }.map { $0["session_hash"] })
    let previous = Dictionary(uniqueKeysWithValues: checkpoints.map { ($0["session_hash"], $0["digest"]) })
    let ids = try OpenCodeSessions(SQL.sessionDatabase(file.url)).ids().filter { !complete.contains(Library.hash($0)) }
    var state = AgentProgress(pending: ids.count)
    await report(state)
    let pageSize = 8
    for start in stride(from: 0, to: ids.count, by: pageSize) {
      try await checkOpenCodeScope()
      let batch = Array(ids[start..<min(start + pageSize, ids.count)])
      let result = try openCodePage(batch, file: file, previous: previous)
      state.failed += result.failed
      if result.failed > 0 { state.issue = String(localized: "部分 OpenCode 会话无法解析，将单独重试") }
      for entry in result.entries {
        do {
          if try await commitOpenCode(entry, file: file) { state.saved += 1 }
        } catch is CancellationError {
          throw CancellationError()
        } catch let failure as LocalFailure where failure.databaseBusy {
          throw failure
        } catch {
          state.failed += 1
          state.issue = String(localized: "部分 OpenCode 会话未保存，将单独重试")
        }
      }
      state.pending -= batch.count
      await report(state)
    }
    if state.failed == 0 { try await completeOpenCode(file) }
    return state
  }
}
