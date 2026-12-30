import SwiftUI

/// The current originals support goal discovery even without a historical projection.
struct MemoryFacet {
    let category: Perspective
    let mode: Int
    let hasHistory: Bool

    init?(_ category: Perspective, stats: [String: Int], localPeople: Bool = false) {
        let formal = stats["formal"] == 1
        hasHistory = category == .goal && formal && stats["goal", default: 0] > 0
        switch category {
        case .goal: mode = 3
        case .person where localPeople || (formal && stats["person", default: 0] > 0): mode = 4
        default: return nil
        }
        self.category = category
    }
}

enum MemoryScope: String { case saved, discovered, history }

struct MemoryScopePicker: View {
    let facet: MemoryFacet
    @Binding var selection: MemoryScope

    var body: some View {
        Picker(String(localized: "来源"), selection: $selection) {
            if facet.category == .goal {
                Text(String(localized: "自动发现")).tag(MemoryScope.discovered)
                Text(String(localized: "我保存的")).tag(MemoryScope.saved)
                if facet.hasHistory { Text(String(localized: "历史整理")).tag(MemoryScope.history) }
            } else {
                Text(String(localized: "我保存的")).tag(MemoryScope.saved)
                Text(String(localized: "从原件发现")).tag(MemoryScope.discovered)
            }
        }.labelsHidden().pickerStyle(.segmented)
    }
}

/// A saved memory holds a reference to its story. Reopening reads the current authorized projection.
struct MemoryTrail: Codable, Equatable {
    let id: String
    let kind: String

    var mode: Int {
        switch kind {
        case "matter": 1
        case "goal": 3
        case "person": 4
        default: 0
        }
    }

    var label: String {
        switch kind {
        case "matter": String(localized: "回看这件事")
        case "goal": String(localized: "回看目标原话")
        case "person": String(localized: "回看共同经历")
        default: String(localized: "回看关联主线")
        }
    }
}

extension StoryReply.Entry {
    func draft(_ category: Perspective, kind: String, steps: [StoryReply.Step]) -> MemoryEntry {
        var draft = MemoryEntry(category)
        draft.latest.name = title
        draft.latest.state = "待核对"
        draft.latest.trail = MemoryTrail(id: id, kind: kind)
        // The first-party statement is more useful than a generated summary for an unconfirmed goal.
        if kind == "goal", let claim = steps.first {
            draft.latest.focus = claim.body
        }
        var seen = Set<String>()
        draft.latest.links = steps.compactMap { step in
            guard let original = step.original, !original.isEmpty, seen.insert(original).inserted else { return nil }
            return POReference(POEvidence(id: original, title: step.title, text: "", source: step.name,
                                          date: Date(timeIntervalSince1970: step.at)))
        }
        return draft
    }
}

struct MemoryTrailButton: View {
    let trail: MemoryTrail
    @ObservedObject var model: TimeStories
    let open: (String) -> Void
    @State private var presented = false
    @State private var loaded: StoryReply?
    @State private var failed = false

    var body: some View {
        Button(trail.label, systemImage: "clock.arrow.circlepath") { presented = true }
            .buttonStyle(POSChoice())
            .sheet(isPresented: $presented) {
                VStack {
                    HStack {
                        Text(trail.label).font(.posControl).foregroundStyle(Color.muted)
                        Spacer()
                        Button(String(localized: "完成")) { presented = false }.keyboardShortcut(.cancelAction)
                    }
                    if failed || model.failed {
                        ContentUnavailableView(String(localized: "关联内容已变化或暂不可用"), systemImage: "clock.badge.exclamationmark")
                    } else if let stamp = model.stamp, loaded?.stamp == stamp, let entry = loaded?.items?.first {
                        StoryTimeline(entry: entry, mode: trail.mode, stamp: stamp,
                                      open: { presented = false; open($0) },
                                      invalidated: { failed = true; model.refresh() },
                                      personRevision: loaded?.personRevision).id(stamp)
                    } else {
                        ProgressView().frame(maxHeight: .infinity)
                    }
                }.padding(POS.posSpace24).frame(width: 720, height: 560)
                .watchPersonSources(loaded?.personRevision, stamp: model.stamp) { loaded = nil; failed = true }
                .task(id: model.stamp) {
                    failed = false
                    loaded = nil
                    guard let stamp = model.stamp else { model.refresh(); return }
                    do {
                        let local = trail.kind == "person" && model.localPeople
                        let result = try await StoryWorker.call(local ? "person_saved" : "saved_story", id: trail.id)
                        guard !Task.isCancelled else { return }
                        guard result.status == "ready", result.stamp == stamp,
                              (local || result.items?.first?.id == trail.id), result.items?.first?.kind == trail.kind else {
                            failed = true
                            model.refresh()
                            return
                        }
                        loaded = result
                    } catch { if !Task.isCancelled { failed = true } }
                }
            }
    }
}
