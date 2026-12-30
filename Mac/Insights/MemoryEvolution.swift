import SwiftUI

/// A temporary interpretation of the visible evidence, independent of saved memories.
struct EvolutionGroup: Decodable, Identifiable, Sendable {
    struct Event: Decodable, Identifiable, Sendable {
        let id, source, name, kind, quote, horizon: String
        let at: Double
        let offset: Int
        let original: String?

        var citation: DecisionCitation {
            DecisionCitation(id: source, title: name, source: name, at: at, offset: offset,
                             original: original, anchor: quote)
        }
    }

    struct Stage: Decodable, Identifiable, Sendable {
        let id, title: String
        let start, end: Double
        let purpose: String?
        let events: [Event]
    }

    let id, title, state: String
    let start, end: Double
    let count: Int
    let stages: [Stage]

    var intention: Event? {
        for stage in stages.reversed() {
            if let event = stage.events.last(where: { $0.kind == "意向" }) { return event }
        }
        return nil
    }

    func draftGoal(from event: Event) -> MemoryEntry {
        var draft = MemoryEntry(.goal)
        draft.latest.name = title
        draft.latest.date = Date(timeIntervalSince1970: event.at)
        draft.latest.state = "待核对"
        draft.latest.focus = event.quote
        // Keep relative dates in their original sentence until the owner chooses a period.
        if let original = event.original, !original.isEmpty {
            draft.latest.links = [POReference(POEvidence(id: original, title: title, text: "",
                                                        source: event.name, date: draft.latest.date))]
        }
        return draft
    }

    func belongs(to interval: DateInterval?) -> Bool {
        func includes(_ time: Double) -> Bool {
            guard let interval else { return true }
            return interval.start.timeIntervalSince1970 <= time && time < interval.end.timeIntervalSince1970
        }
        return includes(start) && includes(end) && stages.allSatisfy { stage in
            includes(stage.start) && includes(stage.end) && stage.events.allSatisfy { includes($0.at) }
        }
    }
}

struct EvolutionRow: View {
    let group: EvolutionGroup
    let selected: Bool
    let goal: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                let intent = goal ? group.intention : nil
                Text(verbatim: group.title).font(.posControl.weight(selected ? .medium : .regular))
                    .lineLimit(2).help(group.title)
                HStack(spacing: POS.posSpace4) {
                    if let intent, !intent.horizon.isEmpty {
                        Text(verbatim: intent.horizon).lineLimit(1)
                    } else {
                        Text(verbatim: group.state == "已校正" ? AttributionText.value("已校正") : group.state)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(Date(timeIntervalSince1970: intent?.at ?? group.end), format: .dateTime.year(.twoDigits).month().day())
                        .fixedSize()
                }.font(.posMeta).foregroundStyle(POS.posTextMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(POS.posSpace12).posSelection(selected, sliding: true)
        }.buttonStyle(POSNavigationButton()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
struct EvolutionDetail: View {
    let group: EvolutionGroup
    let stamp: String
    let lens: MemoryLens
    let open: (String) -> Void
    let refresh: () -> Void
    let prepareGoal: ((MemoryEntry) -> Void)?
    @State private var selected: EvolutionGroup.Event?
    @State private var newest = false
    @State private var collapsed: Set<String> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: POS.posSpace20) {
                heading
                ForEach(newest ? group.stages.reversed() : group.stages) { stage in
                    section(stage)
                }
            }
            .frame(maxWidth: 740, alignment: .leading).frame(maxWidth: .infinity)
            .padding(.bottom, POS.posSpace20)
        }
        .sheet(item: $selected, onDismiss: refresh) { event in
            DecisionOriginal(citation: event.citation, stamp: stamp, period: lens.interval == nil ? nil : lens.title) {
                selected = nil
                open($0)
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: group.title).font(.posSection).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let prepareGoal, let event = group.intention {
                    Spacer(minLength: POS.posSpace8)
                    Button("整理为目标") { prepareGoal(group.draftGoal(from: event)) }
                        .buttonStyle(POSChoice()).fixedSize().help("先核对原话和时间，再决定是否保存")
                }
            }
            if prepareGoal != nil, let intent = group.intention {
                HStack(spacing: POS.posSpace8) {
                    Text(intent.horizon.isEmpty ? "未提及预期时间" : "预期时间 · " + intent.horizon)
                        .foregroundStyle(POS.posTextAccent)
                    Button { selected = intent } label: {
                        Label("查看原话", systemImage: "arrow.up.right")
                    }.buttonStyle(.plain).foregroundStyle(POS.posTextSecond)
                }.font(.posControl)
                if group.title != intent.quote {
                    Text(verbatim: intent.quote).font(.posBody).lineSpacing(4).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Text("\(group.stages.count) 个阶段 · \(group.count) 次表达")
                    .font(.posMeta).foregroundStyle(POS.posTextMuted)
                Spacer(minLength: POS.posSpace4)
                if group.count > 1 {
                    Picker("阅读顺序", selection: $newest) {
                        Text("从头看").tag(false)
                        Text("看最近").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                }
            }
            Group {
                if group.state == "已校正" {
                    Text(verbatim: AttributionText.value("你指定了这些原话的项目归属。可在「核对人物与项目」中修改。"))
                } else {
                    Text(prepareGoal == nil ? "根据你的表达推测关联，选取部分原话。方向和进展仍需你确认。" :
                         "从你的原话中发现的意向。是否仍想做、进展如何，都由你确认。")
                }
            }.font(.posMeta).foregroundStyle(POS.posTextMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section(_ stage: EvolutionGroup.Stage) -> some View {
        let hidden = collapsed.contains(stage.id)
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            Rule()
            Button {
                if !collapsed.insert(stage.id).inserted { collapsed.remove(stage.id) }
            } label: {
                HStack(spacing: POS.posSpace8) {
                    Image(systemName: hidden ? "chevron.right" : "chevron.down")
                        .font(.posMeta).foregroundStyle(POS.posTextMuted)
                    Text(verbatim: stage.title).font(.posTitle).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(verbatim: range(stage)).font(.posTime).foregroundStyle(POS.posTextMuted)
                        .lineLimit(1).fixedSize()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(hidden ? "已收起" : "已展开")
            if !hidden {
                if let purpose = stage.purpose, !purpose.isEmpty {
                    Text(verbatim: purpose).font(.posControl).foregroundStyle(POS.posTextSecond)
                        .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, POS.posSpace16)
                }
                ForEach(newest ? stage.events.reversed() : stage.events) { event in
                    evidence(event)
                }
            }
        }
    }

    private func range(_ stage: EvolutionGroup.Stage) -> String {
        let first = Dates.day(Date(timeIntervalSince1970: stage.start))
        let last = Dates.day(Date(timeIntervalSince1970: stage.end))
        guard first != last else { return first }
        return first + " – " + (first.prefix(4) == last.prefix(4) ? String(last.suffix(5)) : last)
    }

    private func evidence(_ event: EvolutionGroup.Event) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace4) {
            HStack(spacing: POS.posSpace8) {
                Text(verbatim: event.kind == "本人发言" ? AttributionText.value("本人发言") : event.kind)
                    .fontWeight(.medium).foregroundStyle(POS.posTextAccent)
                if !event.horizon.isEmpty { Text(verbatim: event.horizon).lineLimit(1) }
                Text(Date(timeIntervalSince1970: event.at), format: .dateTime.month().day().hour().minute())
                    .monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
                Button { selected = event } label: {
                    HStack(spacing: POS.posSpace4) {
                        Text(verbatim: AttributionText.sourceName(event.name)).lineLimit(1)
                        Image(systemName: "arrow.up.right")
                    }
                }.buttonStyle(.plain).foregroundStyle(POS.posTextAccent).help("查看原话和上下文")
                    .accessibilityLabel("查看\(event.name)原文")
            }.font(.posMeta).foregroundStyle(POS.posTextMuted)
            Text(verbatim: event.quote).font(.posBody).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, POS.posSpace16)
    }
}
