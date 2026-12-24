import Foundation

/// Read access exists only for a question sent from the unlocked PersonOS panel.
/// The model supplies search parameters. No user phrasing is interpreted here.
@MainActor
final class QuestionSources {
  nonisolated static let name = "search_personos"
  private let store: LocalStore
  private let memory: POInsightFile<[MemoryEntry]>
  private let sessions: @MainActor () -> [Event]
  let library: KristalLibrary.Choice?
  private var calls = 0
  private(set) var usedProfile = false
  private(set) var references: [POReference] = []
  private(set) var memoryIDs: [UUID] = []

  init(store: LocalStore, memory: POInsightFile<[MemoryEntry]>, sessions: @escaping @MainActor () -> [Event],
       library: KristalLibrary.Choice? = nil, initial: [POEvidence] = []) {
    self.store = store
    self.memory = memory
    self.sessions = sessions
    self.library = library
    self.references = initial.map(POReference.init)
  }

  var definition: [String: Any] {
    if library != nil {
      let schema: [String: Any] = [
        "type": "object", "required": ["query"], "additionalProperties": false,
        "properties": ["query": ["type": "string", "description": "一个关键词、概念名或别名。"]],
      ]
      return ["name": Self.name, "inputSchema": schema,
              "description": "仅查本人选定的知识库。每轮最多四次，不可查询其他资料。"]
    }
    let fields: [String: Any] = [
      "overview": [
        "type": "string", "enum": ["profile", "threads", "goals"],
        "description": "无需关键词。profile 查本人账号显示名和自述，threads 查近期项目与主线，goals 查本人表达过的目标。",
      ] as [String: Any],
      "query": ["type": "string", "description": "单个具体主题词。搜索记忆主线、事项、目标、手写记忆、时间线和知识卡。"],
      "date": ["type": "string", "description": "按本地日期查看时间线，格式 YYYY-MM-DD。"],
    ]
    let schema: [String: Any] = [
      "type": "object", "properties": fields, "additionalProperties": false,
    ]
    return [
      "name": Self.name, "inputSchema": schema,
      "description": "本人资料的只读查询。每次只提供 overview、query、date 之一，每轮最多四次。当前本地日期 \(Dates.day(Date()))，时区 \(TimeZone.current.identifier)。",
    ]
  }

  func search(_ args: [String: Any]) async throws -> ChatConnectors.Reply {
    try Task.checkCancellation()
    guard calls < 4 else { return .error("本轮已查找四次，请结合已有资料回答。") }
    guard args.count == 1, let (field, raw) = args.first, let value = raw as? String,
          value.utf8.count <= 512, !value.contains("\0") else {
      return .error("查询只能提供 overview、query 或 date 中的一项。")
    }
    let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
    var hits: [POEvidence]
    var summary = ""
    var account: [String: String] = [:]
    var availability = ""
    var relationships = [String]()
    switch (field, term) {
    case _ where library != nil:
      guard let library, field == "query", !term.isEmpty else {
        return .error("当前只能用非空 query 查询选中的知识库。")
      }
      calls += 1
      guard await store.allowsExternalAnalysis() else { throw LocalFailure("外部资料分析已暂停") }
      hits = try await KristalLibrary.evidence(term, in: library)
      guard await store.allowsExternalAnalysis() else { throw LocalFailure("外部资料分析已暂停") }
    case ("date", _):
      guard term.count == 10, let day = Dates.sql.date(from: term + "T12:00:00"), Dates.day(day) == term
      else { return .error("日期应为有效的 YYYY-MM-DD。") }
      calls += 1
      let events = try await store.questionTimeline(day: term, sessions: sessions())
      hits = events.prefix(4).map(\.evidence)
      let titles = events.dropFirst(4).prefix(20).map { "\($0.clock) · \($0.source) · \($0.title.prefix(80))" }
      summary = (["\(term) 时间线共 \(events.count) 条，最多列出 24 条。"] + titles).joined(separator: "\n")
    case ("overview", "profile"):
      calls += 1
      let profile = try? await StoryWorker.call("profile")
      if profile?.status != "ready" {
        availability = "账号资料暂不可用。"
      } else if let label = profile?.displayName {
        account = ["app": "Hi", "displayName": label]
        usedProfile = true
      }
      hits = entries(.profile)
    case ("overview", "threads"), ("overview", "goals"):
      calls += 1
      let goals = term == "goals"
      let stories = await store.questionStories(mode: goals ? 3 : 0)
      availability = stories.notice
      hits = Self.mix([entries(goals ? .goal : .project), stories.evidence])
    case ("query", _) where !term.isEmpty:
      calls += 1
      async let stories = store.questionStories(query: term)
      async let cards = KristalLibrary.excerpts(term)
      let timeline = try await store.questionSearch(term, sessions: sessions())
      let memories = Array(memory.value.lazy.map(\.evidence).filter { $0.text.localizedCaseInsensitiveContains(term) }.prefix(2))
      let found = await stories
      availability = found.notice
      hits = Self.mix([memories, found.evidence, timeline, await cards])
    default:
      return .error("请提供 overview（profile、threads、goals）、非空 query 或 date。")
    }

    try Task.checkCancellation()
    let count = hits.count + (account.isEmpty ? 0 : 1)
    try await store.logQuestionRead(count)
    var excerpts: [String] = []
    for hit in hits {
      if hit.id.hasPrefix("memory-"), let id = UUID(uuidString: String(hit.id.dropFirst(7))),
         !memoryIDs.contains(id) { memoryIDs.append(id) }
      let index = references.firstIndex { $0.id == hit.id } ?? references.count
      if index == references.count { references.append(POReference(hit)) }
      excerpts.append(PersonalAgent.render([hit], query: field == "query" ? term : "", offset: index))
    }
    // Never add a neighbor's name just because another memory matched. Edges only join two returned citations.
    let citations = Set(hits.map(\.id))
    let included = memory.value.filter { citations.contains("memory-" + $0.id.uuidString) }
    if included.count > 1 {
      let graph = PersonalContext(included)
      func index(_ entry: MemoryEntry) -> Int? {
        references.firstIndex { $0.id == "memory-" + entry.id.uuidString }.map { $0 + 1 }
      }
      for entry in included {
        guard let source = index(entry) else { continue }
        for edge in graph.neighbors(of: entry.id) where !edge.incoming {
          if let target = index(edge.entry) { relationships.append("[\(source)] \(edge.label) [\(target)]") }
        }
      }
    }
    var result: [String: Any] = ["count": count, "excerpts": excerpts.joined(separator: "\n\n")]
    if !relationships.isEmpty { result["relations"] = relationships }
    if !summary.isEmpty { result["timeline"] = summary }
    if !account.isEmpty { result["account"] = account }
    if !availability.isEmpty { result["notice"] = availability }
    return try .data(result)
  }

  private func entries(_ category: Perspective) -> [POEvidence] {
    memory.value.filter { $0.category == category && $0.latest.isValid }
      .sorted { $0.latest.date > $1.latest.date }.prefix(4).map(\.evidence)
  }

  // Give each source one place before taking a second match from any one source.
  private static func mix(_ groups: [[POEvidence]]) -> [POEvidence] {
    var seen = Set<String>()
    var hits: [POEvidence] = []
    for i in 0..<(groups.map(\.count).max() ?? 0) {
      for group in groups where i < group.count && seen.insert(group[i].id).inserted {
        hits.append(group[i])
        if hits.count == 4 { return hits }
      }
    }
    return hits
  }
}

struct QuestionStories: Sendable {
  let reply: StoryReply?

  var notice: String {
    switch reply?.status {
    case "ready": return ""
    case "changed", "waiting": return "自动记忆正在更新，本次未能核对。"
    default: return "本次无法查询自动记忆。"
    }
  }

  var evidence: [POEvidence] {
    guard let reply, reply.status == "ready" else { return [] }
    let labels = ["thread": "主线", "matter": "事项", "goal": "历史目标"]
    return (reply.items ?? []).compactMap { item in
      guard let kind = item.kind, let label = labels[kind] else { return nil }
      return POEvidence(id: "story:" + item.id, title: item.title, text: item.summary ?? "",
                        source: label + " · 自动整理", date: Date(timeIntervalSince1970: item.at))
    }
  }
}

extension LocalStore {
  private func pausedStorySources() throws -> [String] {
    let sources = ["agents": ["AI 会话"], "manual": ["手记", "PersonOS"], "media": ["照片", "视频"],
                   "files": ["PersonOS"], "browser": ["PersonOS", "网页剪藏"]]
    return try archive().db.run("SELECT key FROM policy WHERE value='off' ORDER BY key")
      .flatMap { sources[$0["key"]] ?? [] }
  }

  func questionStories(mode: Int = 0, query: String = "", id: String? = nil) async -> QuestionStories {
    let index = Library.support.appendingPathComponent("TiMem/engine")
    guard ["atlas.sqlite3", "index.sqlite3"].contains(where: {
      FileManager.default.fileExists(atPath: index.appendingPathComponent($0).path)
    }) else { return QuestionStories(reply: nil) }
    do {
      let excluded = try pausedStorySources()
      var reply: StoryReply?
      // Opening the panel starts a refresh. A large library can take several seconds.
      for delay in [0, 500, 1_000, 2_000, 4_000] {
        try Task.checkCancellation()
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        let page = try await StoryWorker.call("question", mode: mode, query: query, id: id, excluded: excluded)
        reply = page
        if page.status != "waiting" && page.status != "changed" { break }
      }
      guard try pausedStorySources() == excluded else { return QuestionStories(reply: nil) }
      return QuestionStories(reply: reply)
    } catch { return QuestionStories(reply: nil) }
  }

  func questionTimeline(day: String, sessions: [Event]) throws -> [Event] {
    let visible = try archive().allowed("agents") ? sessions : []
    let window = try timeline(around: day, filter: TimelineFilter(), sessions: visible,
                              reusing: nil, expanded: nil, anchor: nil)
    return try visibleQuestionEvents(window.page(for: day)?.byDay[day] ?? [])
  }

  func questionSearch(_ query: String, sessions: [Event]) throws -> [POEvidence] {
    let matches = try timelineSearch(query, filter: TimelineFilter(), limit: 24, sessions: sessions)
    return try visibleQuestionEvents(matches).prefix(4).map { event in
      guard let text = event.searchExcerpt else { return event.evidence }
      return POEvidence(id: event.id, title: event.title, text: text, source: event.source, date: event.date)
    }
  }

  /// A paused input source may still be browsable in the owner's timeline.
  private func visibleQuestionEvents(_ events: [Event]) throws -> [Event] {
    let db = try archive().db
    let blocked = try db.run("SELECT key FROM policy WHERE value='off' AND key IN ('agents','files','browser','manual','media')")
    guard !blocked.isEmpty else { return events }
    let disabled = Set(blocked.map { $0["key"] })
    let ids = events.filter { !$0.media && $0.session == nil }.map(\.id)
    var hidden = Set<String>()
    for start in stride(from: 0, to: ids.count, by: 400) {
      let batch = Array(ids.dropFirst(start).prefix(400))
      let marks = Array(repeating: "?", count: batch.count).joined(separator: ",")
      let rows = try db.run("SELECT id,channel FROM originals WHERE id IN (\(marks))", batch)
      hidden.formUnion(rows.filter { disabled.contains($0["channel"]) }.map { $0["id"] })
    }
    return events.filter { !hidden.contains($0.id) && ($0.session == nil || !disabled.contains("agents")) }
  }
}
