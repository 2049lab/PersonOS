import Foundation

extension LocalStore {
  func activeAgents() throws -> Set<LocalAgent> {
    let rows = try archive().db.run("SELECT key FROM policy WHERE value='on' AND key LIKE 'sync:%'")
    return Set(rows.compactMap { LocalAgent(rawValue: String($0["key"].dropFirst(5))) })
  }
  func allowedForSync(_ agent: LocalAgent, entries: [Capture]) throws -> [Capture] {
    let a = try archive()
    guard try a.allowed("agents"), try activeAgents().contains(agent) else { throw CancellationError() }
    return try entries.filter { try a.allowed("restore:" + $0.id) }
  }
  func pendingFiles(_ candidates: [AgentFile], for agent: LocalAgent, remote: Bool = false) throws -> [AgentFile] {
    try checkImport("agents")
    guard try activeAgents().contains(agent) else { throw CancellationError() }
    let rows: [DBRow] = remote ? [] : try archive().db.run(
      "SELECT path_hash,stamp FROM agent_files WHERE source=?", [agent.rawValue])
    let stamps = Dictionary(uniqueKeysWithValues: rows.map { ($0["path_hash"], $0["stamp"]) })
    let changed = candidates.filter { stamps[$0.key] != $0.stamp }
    guard agent == .codex, !changed.isEmpty else { return changed }
    let threads = SessionIndex.codexThreads(home: Library.agentHome)
    return changed.filter { threads[$0.url.path]?.isInternal != true }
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
