import SwiftUI

/// The quick panel owns a single, temporary exchange.
@MainActor
final class PicoDesk: ObservableObject {
  @Published var draft = ""
  @Published var failure: String?
  @Published var pinned: [POReference] = []
  @Published var pending: String?
  @Published private(set) var partial = ""
  @Published private(set) var status = ""
  @Published private(set) var knowledgeChoice: KristalLibrary.Choice?

  func chooseKnowledge(_ choice: KristalLibrary.Choice?) {
    guard pending == nil, knowledgeChoice != choice else { return }
    // A model session can retain earlier results even when the new query is scoped.
    resetSession()
    knowledgeChoice = choice
    failure = nil
  }

  private var session = UUID()
  private var settingsRevision: UUID?
  private var unread = false

  private func resetSession() {
    resetReads()
    if settingsRevision != nil { PASettings.discardSession(session) }
    session = UUID()
    settingsRevision = nil
  }

  // A reply arriving while the panel is hidden remains available until it is seen.
  func didOpen() { unread = false }

  func endIfFinished(_ chats: POInsightFile<[Discussion]>) {
    guard pending == nil else { return }
    guard !unread else { resetReads(); return }
    resetSession()
    if !chats.value.isEmpty { chats.save([]) }
    if draft.isEmpty { pinned = []; failure = nil }
  }

  private var task: Task<Void, Never>?
  private var token = UUID()

  struct ReadPermission {
    let app: CloudApp
    let model: String
    let answer: AsyncStream<Bool>.Continuation
    var message: String {
      let scope = app.slug == "gmail" ? "邮件搜索结果和按需读取的正文，不含附件" : app.chatScope
      return "查询范围为\(scope)。结果将发给 \(model)，可用于后续对话。只读，不会修改数据。切换模型、变更连接或退出应用后，新的读取需重新允许。"
    }
  }
  @Published private(set) var permission: ReadPermission?
  @Published private(set) var granted = Set<String>()
  private var grantEpoch: UUID?
  private var grantVersion: UUID?

  func resolveRead(_ allow: Bool, remember: Bool = false) {
    guard let permission else { return }
    if remember && allow { granted.insert(permission.app.slug) }
    permission.answer.yield(allow)
    permission.answer.finish()
    self.permission = nil
  }

  func resetReads() {
    granted.removeAll()
    resolveRead(false)
  }

  func approveRead(_ app: CloudApp, model: String, epoch: UUID, version: UUID) async -> Bool {
    guard !Task.isCancelled, permission == nil else { return false }
    if grantEpoch != epoch || grantVersion != version {
      resetReads()
      grantEpoch = epoch
      grantVersion = version
    }
    if granted.contains(app.slug) { return true }
    let (answers, continuation) = AsyncStream<Bool>.makeStream()
    permission = ReadPermission(app: app, model: model, answer: continuation)
    let timeout = Task {
      try await Task.sleep(for: .seconds(60))
      continuation.finish()
    }
    defer { timeout.cancel(); permission = nil }
    for await answer in answers { return answer }
    return false
  }

  func attach(_ ref: POReference) {
    guard pinned.count < 4, !pinned.contains(where: { $0.id == ref.id }) else { return }
    pinned.append(ref)
  }
  func cancel() {
    token = UUID()
    task?.cancel()
    resetSession()
    partial = ""
    status = ""
    pending = nil
    task = nil
  }
  func send(
    _ raw: String, m: PersonModel, chats: POInsightFile<[Discussion]>,
    memory: POInsightFile<[MemoryEntry]>, pa: PASettings
  ) {
    let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !question.isEmpty, pending == nil else { return }
    guard pa.hasSelection else {
      failure = pa.failure ?? "当前没有可用的回答服务。"
      return
    }
    var discussion = chats.value.first ?? Discussion()
    let revision = pa.revision
    let model = pa.active
    let agent = pa.agent
    let profile = pa.profile
    let library = knowledgeChoice
    if let settingsRevision, settingsRevision != revision { resetSession() }
    settingsRevision = revision
    let epoch = session
    let stamp = UUID()
    token = stamp
    let ids = pinned.map(\.id)
    partial = ""
    failure = nil
    status = "正在回答…"
    pending = question
    draft = ""
    task = Task { [self] in
      do {
        let external = model != nil ? await m.local.allowsExternalAnalysis() : false
        try Task.checkCancellation()
        let connectors = (external && library == nil ? model : nil).map { provider in
          ChatConnectors(cloud: m.cloud, store: m.local) { [weak self] app in
            guard let self, self.token == stamp, revision == pa.revision else { return false }
            let target = provider.providerName + " · " + provider.name
            return await self.approveRead(app, model: target, epoch: epoch, version: m.cloud.sessionID)
          }
        }
        guard let route = agent.map(PicoRoute.agent) ?? model.map(PicoRoute.provider) else { return }
        // Never recover an older topic or cross a change of model, permissions or account.
        let previous = discussion.turns.reversed().prefix {
          $0.modelID == route.historyID && $0.picoEpoch == epoch &&
          $0.cloudScope == connectors?.scope
        }.reversed()
        let result = try await PersonalAgent.respond(
          question, previous: Array(previous), pinned: ids,
          store: m.local, memory: memory, model: model,
          agent: agent, epoch: epoch, connectors: connectors, profile: profile,
          library: library, sessions: { m.sessionPreviews }
        ) { type, text in
          guard stamp == self.token, revision == pa.revision else { return }
          if type == "delta" { self.partial += text }
        }
        guard !Task.isCancelled, stamp == token else { return }
        guard revision == pa.revision else {
          cancel()
          return
        }
        guard connectors?.isCurrent != false else { throw LocalFailure("连接已变化，请重新提问。") }
        discussion.turns.append(result)
        chats.save([discussion])
        pinned = []
        unread = m.actionPanel == .closed || m.actionPanel == .record
        partial = ""
        status = ""
        pending = nil
        task = nil
      } catch {
        guard stamp == token else { return }
        failure = error.localizedDescription
        if draft.isEmpty { draft = question }
        cancel()
      }
    }
  }
}
