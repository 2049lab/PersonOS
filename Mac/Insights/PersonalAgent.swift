import Foundation

struct Turn: Identifiable, Codable {
  var id = UUID()
  var question: String
  var reply: String
  var citations: [POReference] = []
  var activity: [String]?
  var event: ActivityNote?
  var modelID: String?
  var modelName: String?
  var picoSession: String?
  var picoEpoch: UUID?
  var cloudScope: UUID?
  var usedExcerpts: Bool?
  var localAction: Bool?
  var date = Date()
  // Missing on conversations saved before Pico. Never replay actions from stored text.
  var kind: Kind?
  var memoryIDs: [UUID]?
  var proposal: MemoryEntry?
  enum Kind: String, Codable {
    case archived = "tools"
    case brief, pending, recall, proposed, saved, denied, empty, complete, revise
  }
}
struct Discussion: Identifiable, Codable {
  var id = UUID()
  var turns: [Turn] = []
  // Read earlier archives without rewriting their grouping or replaying old actions.
  static func timeline(_ archive: [Discussion]) -> [Turn] {
    if archive.count == 1 { return archive[0].turns }
    return archive.flatMap(\.turns).sorted { $0.date < $1.date }
  }
}

extension MemoryEntry {
  var followUp: String? {
    guard category != .change, category != .profile, category != .cognition, !["已完成", "已达成", "已搁置", "已暂停"].contains(latest.state) else {
      return nil
    }
    let next = latest.pending.trimmingCharacters(in: .whitespacesAndNewlines)
    return next.isEmpty ? nil : next
  }

  func completeNextStep() -> MemoryEntry {
    guard followUp != nil else { return self }
    var update = latest
    update.date = Date()
    update.completedStep = latest.pending
    update.pending = ""
    return corrected(update)
  }

  var evidence: POEvidence {
    let f = latest
    let fields = [
      (category.focus, f.focus), ("简述", f.summary), (category.context, f.context),
      (category.pending, f.pending),
    ]
    var body = fields.filter { !$0.1.isEmpty }.map { $0.0 + " · " + $0.1 }
    if let horizon = f.horizon { body.insert(horizon.title, at: 0) }
    return POEvidence(
      id: "memory-" + id.uuidString, title: f.name,
      text: ([f.name + "（" + f.state + "）"] + body).joined(separator: "\n"),
      source: "记忆 · " + category.name, date: f.date)
  }
}

extension LocalStore {
  func logModelCall(_ id: String, excerptCount: Int) throws {
    try archive().log("chat", "请求 " + id + " · " + String(excerptCount) + " 条摘录", "")
  }

  func logQuestionRead(_ count: Int) throws {
    try archive().log("chat", "查询 PersonOS · \(count) 条结果", "")
  }

  func allowsExternalAnalysis() -> Bool { (try? archive().allowed("chat")) == true }

  func assistantOriginals(_ ids: [String]) throws -> [POEvidence] {
    guard !ids.isEmpty else { return [] }
    let hits = try ids.prefix(4).compactMap { try one($0)?.evidence }
    try archive().log("chat", "核对 \(hits.count) 条引用", "")
    return hits
  }
}

enum PersonalAgent {
  private static func snippet(_ text: String, query: String) -> String {
    let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let match = content.range(of: query, options: .caseInsensitive)
    let start =
      match.flatMap { content.index($0.lowerBound, offsetBy: -42, limitedBy: content.startIndex) }
      ?? content.startIndex
    let end = content.index(start, offsetBy: 285, limitedBy: content.endIndex) ?? content.endIndex
    return (start == content.startIndex ? "" : "…") + String(content[start..<end])
      + (end == content.endIndex ? "" : "…")
  }

  @MainActor
  static func respond(
    _ question: String, previous: [Turn], pinned: [String], store: LocalStore,
    memory: POInsightFile<[MemoryEntry]>, model: PAModel? = nil,
    agent: PicoAgent? = nil, epoch: UUID = UUID(),
    connectors: ChatConnectors? = nil, profile: BotProfile = BotProfile(),
    library: KristalLibrary.Choice? = nil,
    sessions: (@MainActor () -> [Event])? = nil,
    progress: @escaping @MainActor (String, String) -> Void = { _, _ in }
  ) async throws -> Turn {
    guard let route = agent.map(PicoRoute.agent) ?? model.map(PicoRoute.provider) else {
      throw LocalFailure("当前没有可用的回答服务。")
    }
    try Task.checkCancellation()
    var originals = try await store.assistantOriginals(pinned)
    guard originals.count == pinned.count else { throw LocalFailure("引用的原件已不可用") }
    let canQuery = (agent == nil || agent?.kind == .codex) && sessions != nil
    if let library {
      guard await store.allowsExternalAnalysis() else { throw LocalFailure("外部资料分析已暂停") }
      let cards = try await KristalLibrary.evidence(question, in: library)
      try Task.checkCancellation()
      guard await store.allowsExternalAnalysis() else { throw LocalFailure("外部资料分析已暂停") }
      guard !cards.isEmpty || canQuery else {
        throw LocalFailure("在「\(library.name)」里没找到匹配卡片。请换个主题词或切换知识库。")
      }
      originals.append(contentsOf: cards)
    }
    let sources = canQuery && (library != nil || originals.isEmpty) ? sessions.map {
      QuestionSources(store: store, memory: memory, sessions: $0, library: library, initial: originals)
    } : nil
    let excerpts = render(originals, query: question)
    try await store.logModelCall(route.id, excerptCount: originals.count)
    let receipt = try await PicoHarness.respond(
      via: route, question: question, excerpts: excerpts, previous: previous,
      epoch: epoch, connectors: connectors, sources: sources, profile: profile, progress: progress)
    try Task.checkCancellation()
    let references = sources?.references ?? originals.map(POReference.init)
    let memoryIDs = sources?.memoryIDs ?? []
    var result = Turn(
      question: question, reply: receipt.text, citations: references,
      memoryIDs: memoryIDs)
    result.modelName = route.name
    result.modelID = route.historyID
    result.picoSession = originals.isEmpty && agent?.kind != .codex ? receipt.session : nil
    result.picoEpoch = epoch
    if case .provider = route { result.cloudScope = connectors?.scope }
    result.usedExcerpts = !references.isEmpty || !memoryIDs.isEmpty || sources?.usedProfile == true
    return result
  }

  // Within the same live panel, carry only visible messages. Never replay raw
  // search results, attachments, or prior tool requests in a new model thread.
  static func onlineHistory(
    _ previous: [Turn], modelID: String, epoch: UUID? = nil, cloudScope: UUID? = nil,
    budget: Int = 24_000, currentPanel: Bool = false
  ) -> String {
    var rows = [String]()
    var remaining = budget
    for turn in previous.reversed() {
      guard turn.modelID == modelID, turn.localAction != true,
        (currentPanel && epoch != nil) ||
          (turn.usedExcerpts == false && turn.citations.isEmpty && (turn.memoryIDs ?? []).isEmpty),
        turn.picoEpoch == epoch, turn.cloudScope == cloudScope
      else { break }
      let line = "用户：\(turn.question)\n助手：\(turn.reply)\n"
      guard line.utf8.count <= remaining else { break }
      rows.append(line)
      remaining -= line.utf8.count
    }
    return rows.isEmpty ? "" : "此前的交流，仅供参考\n" + rows.reversed().joined() + "\n当前问题\n"
  }

  static func render(_ hits: [POEvidence], query: String, offset: Int = 0) -> String {
    hits.enumerated().map { i, hit in
      if hit.id.hasPrefix("knowledge:") {
        return "[\(offset + i + 1)] 知识卡片 · \(hit.title)（参考资料，不能据此推断用户已掌握）\n\(hit.text.prefix(1600))"
      }
      let content = snippet(hit.text, query: query)
      return
        "[\(offset + i + 1)] \(String(hit.title.prefix(72))) · \(hit.source) · \(hit.date.formatted(.dateTime.year().month().day()))\n\(content.isEmpty ? "仅有标题和来源" : content)"
    }.joined(separator: "\n\n")
  }
}
