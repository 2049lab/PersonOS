import SwiftUI

/// A period belongs to the intention. The date at the top of the editor records when it was written.
struct GoalPeriodEditor: View {
    @Binding var horizon: GoalHorizon?
    let anchor: Date
    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            Text(String(localized: "目标周期")).font(.posControl.weight(.medium))
            Picker(String(localized: "目标周期"), selection: Binding(get: { horizon?.scale }, set: { scale in
                horizon = scale.map { GoalHorizon(scale: $0, anchor: horizon?.anchor ?? anchor) }
            })) {
                Text(String(localized: "未定")).tag(nil as MemoryScale?)
                ForEach(MemoryScale.allCases, id: \.self) { scale in
                    Text(scale.goalLabel).tag(Optional(scale))
                }
            }.labelsHidden().pickerStyle(.segmented)
            if let current = horizon, current.scale != .all {
                HStack {
                    DatePicker(String(localized: "所在日期"), selection: Binding(get: { current.anchor }, set: { date in
                        var changed = current
                        changed.anchor = date
                        horizon = changed
                    }), displayedComponents: .date)
                    Spacer()
                    Text(current.lens.title).font(.posMeta).foregroundStyle(Color.hint)
                }
            }
        }
    }
}

struct ContextLinkEditor: View {
    let entry: MemoryEntry
    let records: [MemoryEntry]
    @Binding var links: [ContextRelation]?

    var body: some View {
        let existing = links ?? []
        let selected = Set(existing.map(\.target))
        let options = records.filter { $0.id != entry.id && !selected.contains($0.id) }
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            ForEach(existing, id: \.target) { relation in
                HStack {
                    Text(relation.kind.label).foregroundStyle(Color.muted)
                    Text(records.first { $0.id == relation.target }?.latest.name ?? String(localized: "已移除")).lineLimit(1)
                    Spacer()
                    POSIconButton(symbol: "xmark", label: String(localized: "取消关联")) {
                        links = existing.filter { $0.target != relation.target }
                    }
                }
            }
            HStack {
                ForEach([ContextRelation.Kind.partOf, .serves], id: \.self) { kind in
                    let choices = options.filter { PersonalContext.accepts(kind, from: entry.category, to: $0.category) }
                    if !choices.isEmpty {
                        Menu(kind == .partOf ? (entry.category == .goal ? String(localized: "关联上级目标") : String(localized: "关联上级项目")) : String(localized: "关联推动的目标")) {
                            ForEach(choices) { item in
                                Button(item.latest.name) {
                                    links = existing + [ContextRelation(kind: kind, target: item.id)]
                                }
                            }
                        }.fixedSize()
                    }
                }
            }
        }
    }
}

struct ContextRelationsView: View {
    let entry: MemoryEntry
    let context: PersonalContext
    let readOnly: Bool
    let select: (MemoryEntry) -> Void
    let create: (MemoryScale?) -> Void

    var body: some View {
        let neighbors = context.neighbors(of: entry.id)
        if entry.category == .goal || (entry.category == .project && !readOnly) || !neighbors.isEmpty {
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                HStack {
                    if entry.category == .goal {
                        Text(entry.latest.horizon?.title ?? String(localized: "未定周期"))
                            .font(.posControl.weight(.medium)).foregroundStyle(Color.iris)
                    } else {
                        Text(String(localized: "关联")).font(.posControl.weight(.medium))
                    }
                    Spacer()
                    if !readOnly && entry.category == .goal {
                        Menu(String(localized: "添加子目标")) {
                            ForEach(MemoryScale.allCases, id: \.self) { scale in
                                Button(scale.goalLabel) { create(scale) }
                            }
                        }.fixedSize()
                    } else if !readOnly && entry.category == .project {
                        Button(String(localized: "添加子项目")) { create(nil) }.buttonStyle(POSChoice())
                    }
                }
                ForEach(neighbors) { link in
                    Button { select(link.entry) } label: {
                        HStack(spacing: POS.posSpace8) {
                            Image(systemName: link.incoming ? "arrow.down.right" : "arrow.up.left")
                            Text(link.label).font(.posMeta).fixedSize()
                            Text(verbatim: link.entry.latest.name).font(.posControl).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(link.entry.latest.horizon?.title ?? link.entry.latest.displayState)
                                .font(.posMeta).foregroundStyle(Color.iris)
                        }.foregroundStyle(Color.hint).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(link.entry.latest.name)
                }
            }
        }
    }
}
