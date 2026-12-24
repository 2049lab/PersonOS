import SwiftUI

/// Dates can be backfilled. Compare revisions in save order before grouping by local day.
struct MemoryTimeline {
    struct Day: Identifiable {
        let id: Date
        var revisions: [Revision] = []
        var originals: [POReference] = []
    }

    struct Revision: Identifiable {
        enum Position { case latest, intermediate, first }
        let fact: InsightFact
        let position: Position
        let fromState: String?
        let changes: [String]
        let preview: String?
        var id: UUID { fact.id }

        static func fields(_ fact: InsightFact, in category: Perspective) -> [(label: String, text: String)] {
            [(category.titleLabel, fact.name), ("简述", fact.summary), (category.focus, fact.focus),
             (category.context, fact.context), (category.pending, fact.pending)]
        }

        init(_ fact: InsightFact, previous: InsightFact?, next: InsightFact?, category: Perspective) {
            self.fact = fact
            position = next == nil ? .latest : previous == nil ? .first : .intermediate
            // A past entry shows one passage that changed, never a retired attachment title.
            if let next {
                let candidates = [\InsightFact.focus, \.summary, \.context, \.pending]
                preview = candidates.first { key in
                    !fact[keyPath: key].isEmpty && fact[keyPath: key] != next[keyPath: key]
                }.map { String(fact[keyPath: $0].prefix(160)) }
            } else {
                preview = nil
            }
            guard let previous else {
                fromState = nil
                changes = []
                return
            }
            fromState = previous.state == fact.state ? nil : previous.state
            let before = Self.fields(previous, in: category)
            let after = Self.fields(fact, in: category)
            let changed = zip(before, after).compactMap { old, new in old.text == new.text ? nil : new.label }
            var details = [String]()
            if let first = changed.first {
                details.append(changed.count > 2 ? "更新了\(first)等 \(changed.count) 项" :
                               "更新了" + changed.joined(separator: "、"))
            }
            if let step = fact.completedStep, previous.completedStep != step { details.append("完成跟进 · " + step) }
            if previous.horizon != fact.horizon { details.append(fact.horizon?.title ?? "取消目标周期") }
            if previous.relations != fact.relations { details.append("调整了关联") }
            let oldIDs = Set(previous.links.map(\.id))
            let newIDs = Set(fact.links.map(\.id))
            let added = newIDs.subtracting(oldIDs).count
            let removed = oldIDs.subtracting(newIDs).count
            if added > 0 { details.append("关联 \(added) 份原件") }
            if removed > 0 { details.append("移除 \(removed) 份关联") }
            changes = details
        }
    }

    let days: [Day]
    let originalCount: Int

    init(_ entry: MemoryEntry, calendar: Calendar = .current) {
        var seen = Set<String>()
        let originals = entry.latest.links.filter { seen.insert($0.id).inserted }
        originalCount = originals.count
        guard !entry.prior.isEmpty || !originals.isEmpty else {
            days = []
            return
        }
        var groups = [Date: Day]()
        let versions = [entry.latest] + entry.prior
        for (index, fact) in versions.enumerated() {
            let day = calendar.startOfDay(for: fact.date)
            let previous = index + 1 < versions.count ? versions[index + 1] : nil
            let next = index > 0 ? versions[index - 1] : nil
            groups[day, default: Day(id: day)].revisions.append(
                Revision(fact, previous: previous, next: next, category: entry.category))
        }
        // Superseded associations belong only inside their explicitly opened revision.
        for original in originals.sorted(by: { $0.date > $1.date }) {
            let day = calendar.startOfDay(for: original.date)
            groups[day, default: Day(id: day)].originals.append(original)
        }
        days = groups.values.sorted { $0.id > $1.id }
    }
}

struct MemoryChronology: View {
    let entry: MemoryEntry
    let open: (String) -> Void
    var historical = false
    @Environment(\.calendar) private var calendar

    var body: some View {
        let timeline = MemoryTimeline(entry, calendar: calendar)
        if !timeline.days.isEmpty {
            VStack(alignment: .leading, spacing: POS.posSpace16) {
                Rule()
                HStack {
                    Text("沿时间回看").font(.posTitle).foregroundStyle(POS.posTextMain)
                    Spacer()
                    if !entry.prior.isEmpty { Text("\(entry.prior.count) 次修订") }
                    if timeline.originalCount > 0 { Text("\(timeline.originalCount) 份原件") }
                }.font(.posMeta).foregroundStyle(POS.posTextMuted)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(timeline.days) { day in
                        row(day, last: day.id == timeline.days.last?.id)
                    }
                }.id(entry.latest.id)
            }
        }
    }

    private func row(_ day: MemoryTimeline.Day, last: Bool) -> some View {
        HStack(alignment: .top, spacing: POS.posSpace12) {
            Text(day.id, format: .dateTime.year().month().day())
                .font(.posTime).foregroundStyle(POS.posTextMuted)
                .frame(width: 106, alignment: .trailing).fixedSize()
            VStack(alignment: .leading, spacing: POS.posSpace12) {
                ForEach(day.revisions) { revision in
                    MemoryRevision(revision: revision, category: entry.category, open: open, historical: historical)
                }
                ForEach(day.originals) { original in
                    Button { open(original.id) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                            Text(verbatim: original.source).font(.posMeta).foregroundStyle(POS.posTextMuted)
                                .lineLimit(1).help(original.source)
                            Text(verbatim: original.title).font(.posControl).lineLimit(2)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right").font(.posMeta).foregroundStyle(POS.posTextMuted)
                        }.multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("打开原件 · " + original.title)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, POS.posSpace20).padding(.bottom, last ? 0 : POS.posSpace20)
            .background(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if !last { POS.posLineLight.frame(width: 1).offset(x: 3, y: 8) }
                    Circle().fill(day.revisions.isEmpty ? POS.posLineStrong : POS.posTextAccent)
                        .frame(width: 7, height: 7).offset(y: 5)
                }
            }
        }
    }
}

private struct MemoryRevision: View {
    let revision: MemoryTimeline.Revision
    let category: Perspective
    let open: (String) -> Void
    var historical = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if revision.position == .latest {
                heading
            } else {
                Button { expanded.toggle() } label: {
                    HStack {
                        heading
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.posMeta)
                            .foregroundStyle(POS.posTextMuted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(expanded ? "收起旧版" : "查看旧版")
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    .accessibilityHint(expanded ? "收起旧版" : "查看旧版内容和原件")
            }
            if !expanded, let preview = revision.preview {
                Text(verbatim: preview).font(.posBody).lineLimit(2).lineSpacing(POS.posSpace4)
                    .foregroundStyle(POS.posTextSecond)
            } else if !revision.changes.isEmpty {
                Text(verbatim: revision.changes.joined(separator: " · "))
                    .font(.posControl).foregroundStyle(POS.posTextSecond).lineSpacing(POS.posSpace4)
            }
            if expanded { previousVersion }
        }
    }

    private var heading: some View {
        HStack(spacing: POS.posSpace8) {
            if revision.position == .latest {
                Text(historical ? "当时" : "当前").foregroundStyle(POS.posTextAccent)
            } else if revision.position == .first {
                Text("起点").foregroundStyle(POS.posTextMuted)
            }
            if let previous = revision.fromState {
                Text(verbatim: previous).foregroundStyle(POS.posTextMuted)
                Image(systemName: "arrow.right").font(.posMeta).foregroundStyle(POS.posTextMuted)
            }
            Text(verbatim: revision.fact.state).fontWeight(.medium)
            Spacer(minLength: 0)
        }.font(.posControl)
    }

    private var previousVersion: some View {
        let fact = revision.fact
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(fact.date, format: .dateTime.year().month().day().hour().minute())
                .font(.posTime).foregroundStyle(POS.posTextMuted)
            ForEach(MemoryTimeline.Revision.fields(fact, in: category), id: \.label) { field in
                if !field.text.isEmpty {
                    VStack(alignment: .leading, spacing: POS.posSpace4) {
                        Text(verbatim: field.label).font(.posMeta).foregroundStyle(POS.posTextMuted)
                        Text(verbatim: field.text).font(.posReading).lineSpacing(POS.posSpace4).textSelection(.enabled)
                    }
                }
            }
            if !fact.links.isEmpty {
                Text("当时关联的原件").font(.posMeta).foregroundStyle(POS.posTextMuted)
                POReferenceCards(sources: fact.links, open: open)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(POS.posSpace12)
            .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
    }
}
