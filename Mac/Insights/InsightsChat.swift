import AppKit
import SwiftUI

@MainActor
struct InsightsChatView: View {
  @ObservedObject var m: PersonModel
  @ObservedObject var file: POInsightFile<[Discussion]>
  @ObservedObject var memory: POInsightFile<[MemoryEntry]>
  @ObservedObject var desk: PicoDesk
  var maxReplyHeight: CGFloat = 390
  @EnvironmentObject private var pa: PASettings
  @State private var replyHeight: CGFloat = 90
  @State private var showPicker = false
  @State private var editing: MemoryEntry?
  @State private var undoEntry: MemoryEntry?
  @State private var failed = false

  private var turns: [Turn] { file.value.first?.turns ?? [] }
  private var pending: String? { desk.pending }
  private var needsModel: Bool { pending == nil && !pa.hasSelection }
  private var placeholder: String {
    if needsModel { return "选择模型后即可提问" }
    return turns.isEmpty && pending == nil ? "想问什么？" : "继续提问…"
  }
  private var search: POInsightSearch { { await m.local.assistantSearch($0) } }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !turns.isEmpty || pending != nil {
        if failed {
          Button("重新加载回答") { failed = false }.padding(18)
        } else {
          ChatSurface(
            historyKey: "\(file.revision)-\(memory.revision)-\(undoEntry?.id.uuidString ?? "")",
            history: historyRows,
            state: ["pending": pending ?? "", "partial": desk.partial, "status": desk.status],
            receive: receive
          )
          .frame(height: min(replyHeight, maxReplyHeight))
        }
        Divider().padding(.horizontal, 18)
      }

      VStack(alignment: .leading, spacing: 8) {
        ForEach(desk.pinned) { item in
          HStack {
            Label(item.title, systemImage: "paperclip").lineLimit(1)
            Button { desk.pinned.removeAll { $0.id == item.id } } label: {
              Image(systemName: "xmark.circle.fill")
            }.accessibilityLabel("移除引用").disabled(pending != nil)
          }.font(.posControl).foregroundStyle(Color.hint)
        }
        if let issue = desk.failure ?? memory.issue {
          Text(issue).font(.posControl).lineLimit(3).foregroundStyle(POS.posTextDanger)
        }
        QuickField(text: desk.draft, placeholder: placeholder,
                   canSubmit: m.askOriginal == nil &&
                     !desk.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   stopping: pending != nil, configureModel: modelSetup,
                   change: { desk.draft = $0; desk.failure = nil },
                   submit: submit, leave: { m.actionPanel = .closed },
                   switchMode: { m.actionPanel = .record })
          .contextMenu {
            Button("引用原件…") { showPicker = true }
              .disabled(pending != nil || desk.pinned.count >= 4)
          }
      }
      .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 12)
    }
    .onExitCommand { m.actionPanel = .closed }
    .sheet(isPresented: $showPicker) {
      POReferencePicker(search: search, alreadySelected: Set(desk.pinned.map(\.id))) {
        desk.attach(POReference($0))
      }
    }
    .sheet(item: $editing) { entry in
      MemoryEditor(original: entry, search: search) { revised in
        guard memory.save([revised] + memory.value.filter { $0.id != revised.id }) else {
          return memory.issue
        }
        m.notify("已更新记忆")
        return nil
      }
    }
    .task(id: m.askOriginal) {
      guard let id = m.askOriginal else { return }
      let original = try? await m.local.assistantOriginals([id]).first
      guard !Task.isCancelled, m.askOriginal == id else { return }
      m.askOriginal = nil
      guard let item = original else {
        desk.failure = "引用的原件已不可用"
        return
      }
      guard desk.pinned.count < 4, pending == nil else {
        desk.failure = "请先完成当前提问或移除一份引用"
        return
      }
      desk.attach(POReference(item))
    }
  }

  private func openWorkspace(_ action: () -> Void) {
    m.actionPanel = .closed
    m.revealResult?()
    action()
  }

  private var modelSetup: (() -> Void)? {
    guard needsModel else { return nil }
    return {
      desk.failure = nil
      openWorkspace {
        m.settingsKey = ControlCenterView.assistantIndex
        m.route(.settings)
      }
    }
  }

  private func submit() {
    if pending != nil {
      desk.cancel()
      return
    }
    let text = desk.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, m.askOriginal == nil else { return }
    desk.send(text, m: m, chats: file, memory: memory, pa: pa)
    if pending != nil { m.actionPanel = .expanded }
  }

  private func finish(_ entry: MemoryEntry) {
    guard entry.followUp != nil,
      let current = memory.value.first(where: { $0.id == entry.id }),
      current.latest.id == entry.latest.id
    else { return }
    let revised = entry.completeNextStep()
    if memory.save([revised] + memory.value.filter { $0.id != entry.id }) {
      undoEntry = revised
      m.notify("已完成这次跟进")
    }
  }
  private func undoFinish(_ entry: MemoryEntry) {
    guard undoEntry?.latest.id == entry.latest.id,
      memory.value.contains(where: { $0.id == entry.id && $0.latest.id == entry.latest.id }),
      let old = entry.prior.first
    else { return }
    if memory.save([entry.corrected(old)] + memory.value.filter { $0.id != entry.id }) {
      undoEntry = nil
    }
  }

  private func historyRows() -> [[String: Any]] {
    let entries = Dictionary(
      memory.value.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return turns.map { item in
      var row: [String: Any] = [
        "id": item.id.uuidString, "question": item.question, "reply": item.reply,
        "plain": item.modelID == nil || item.localAction == true,
      ]
      row["citations"] = item.citations.map { ["id": $0.id, "title": $0.title] }
      row["memories"] =
        item.memoryIDs?.compactMap { id -> [String: Any]? in
          guard !item.citations.contains(where: { $0.id == "memory-" + id.uuidString }) else { return nil }
          guard let entry = entries[id] else { return nil }
          return [
            "id": id.uuidString, "name": entry.latest.name, "todo": entry.followUp ?? "",
            "undo": undoEntry?.latest.id == entry.latest.id,
          ]
        } ?? []
      return row
    }
  }

  private func receive(_ type: String, _ value: String) {
    switch type {
    case "height":
      if let height = Int(value) { replyHeight = CGFloat(max(60, min(2048, height))) }
    case "collapse": m.actionPanel = .closed
    case "failed": failed = true
    default:
      guard pending == nil else { return }
      handleInput(type, value)
    }
  }

  private func handleInput(_ type: String, _ value: String) {
    switch type {
    case "source":
      guard let ref = turns.lazy.flatMap(\.citations).first(where: { $0.id == value }) else { return }
      if value.hasPrefix("story:") {
        openWorkspace { m.questionStory = ref }
        return
      }
      if value.hasPrefix("memory-") {
        editing = memory.value.first { "memory-" + $0.id.uuidString == value }
        return
      }
      openWorkspace { m.open(value) }
    case "finish", "undo", "edit":
      guard let entry = memory.value.first(where: { $0.id.uuidString == value }),
        turns.contains(where: { $0.memoryIDs?.contains(entry.id) == true })
      else { return }
      if type == "finish" {
        finish(entry)
      } else if type == "undo" {
        undoFinish(entry)
      } else {
        editing = entry
      }
    default: return
    }
  }
}
