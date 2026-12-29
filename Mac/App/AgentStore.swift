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
      // The Studio outbox already compared its own checkpoints.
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
      let existing = try a.get(entry.id)
      guard existing?.text != entry.text || (entry.occurred != nil && existing?.occurred != entry.occurred)
      else { continue }
      try saveSession(entry)
      count += 1
    }
    try a.db.run(
      "INSERT OR REPLACE INTO agent_files VALUES(?,?,?)", [agent.rawValue, file.key, file.stamp])
    return count
  }
}
