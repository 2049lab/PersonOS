import SwiftUI

/// The opening is the last saved version before the first day. A save exactly at
/// midnight belongs to that day. Keep the opening to explain the first change.
struct MemoryPeriod {
    let opening: InsightFact?
    let saves: [InsightFact]

    init(_ entry: MemoryEntry, during interval: DateInterval) {
        // PersonalContext has already ordered these by save time, newest first.
        let facts = [entry.latest] + entry.prior
        opening = facts.first { ($0.savedAt ?? .distantFuture) < interval.start }
        saves = facts.filter {
            guard let date = $0.savedAt else { return false }
            return interval.start <= date && date < interval.end
        }
    }

    var closing: InsightFact? { saves.first ?? opening }
    var versions: [InsightFact] { saves + [opening].compactMap { $0 } }
    var revisionCount: Int { max(0, saves.count - (opening == nil ? 1 : 0)) }
}

extension MemoryEntry {
    func matchesText(_ term: String, during interval: DateInterval?) -> Bool {
        guard !term.isEmpty else { return true }
        let facts = interval.map { MemoryPeriod(self, during: $0).versions } ?? [latest]
        return facts.contains { fact in
            [fact.name, fact.summary, fact.state, fact.focus, fact.context, fact.pending]
                .contains { $0.localizedStandardContains(term) }
                || fact.links.contains { $0.title.localizedStandardContains(term) }
        }
    }
}

struct MemoryPeriodSummary: View {
    let entry: MemoryEntry
    let interval: DateInterval

    var body: some View {
        let period = MemoryPeriod(entry, during: interval)
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if period.saves.isEmpty {
                Text(String(localized: "区间内没有修订，沿用期初版本。"))
                    .font(.posControl).foregroundStyle(POS.posTextSecond)
            } else {
                boundary(String(localized: "期初"), date: interval.start, fact: period.opening)
                boundary(String(localized: "期末"), date: interval.end.addingTimeInterval(-1), fact: period.closing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(POS.posSpace12)
        .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
    }

    private func boundary(_ label: String, date: Date, fact: InsightFact?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
            Text(label).font(.posMeta).foregroundStyle(POS.posTextMuted)
            Text(date, format: .dateTime.year().month().day()).font(.posTime)
                .foregroundStyle(POS.posTextSecond).frame(width: 104, alignment: .leading)
            if let fact {
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(verbatim: fact.name == entry.latest.name ? fact.displayState : fact.name + " · " + fact.displayState)
                        .font(.posControl.weight(.medium))
                    let excerpt = fact.focus.isEmpty ? fact.summary : fact.focus
                    if !excerpt.isEmpty {
                        Text(verbatim: excerpt).font(.posBody).foregroundStyle(POS.posTextSecond)
                            .lineLimit(2).help(excerpt)
                    }
                }
            } else {
                Text(String(localized: "尚无可核对的版本")).font(.posControl).foregroundStyle(POS.posTextMuted)
            }
        }
    }
}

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
            [(category.titleLabel, fact.name), (String(localized: "简述"), fact.summary), (category.focus, fact.focus),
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
                if changed.count > 2 {
                    details.append(String(localized: "更新了\(first)等 \(changed.count.formatted()) 项"))
                } else {
                    let names = changed.formatted(.list(type: .and, width: .short))
                    details.append(String(localized: "更新了\(names)"))
                }
            }
            if let step = fact.completedStep, previous.completedStep != step {
                details.append(String(localized: "完成跟进 · \(step)"))
            }
            if previous.horizon != fact.horizon { details.append(fact.horizon?.title ?? String(localized: "取消目标周期")) }
            if previous.relations != fact.relations { details.append(String(localized: "调整了关联")) }
            let oldIDs = Set(previous.links.map(\.id))
            let newIDs = Set(fact.links.map(\.id))
            let added = newIDs.subtracting(oldIDs).count
            let removed = oldIDs.subtracting(newIDs).count
            if added > 0 { details.append(String(localized: "关联 \(added.formatted()) 份原件")) }
            if removed > 0 { details.append(String(localized: "移除 \(removed.formatted()) 份关联")) }
            changes = details
        }
    }

    let days: [Day]
    let originalCount: Int
    let revisionCount: Int

    init(_ entry: MemoryEntry, calendar: Calendar = .current, historical: Bool = false,
         interval: DateInterval? = nil) {
        let period = interval.map { MemoryPeriod(entry, during: $0) }
        let versions = period?.versions ?? ([entry.latest] + entry.prior)
        revisionCount = period?.revisionCount ?? entry.prior.count
        var seen = Set<String>()
        let originals = (versions.first?.links ?? []).filter { seen.insert($0.id).inserted }
        originalCount = originals.count
        guard versions.count > 1 || !originals.isEmpty else {
            days = []
            return
        }
        var groups = [Date: Day]()
        for (index, fact) in versions.enumerated() {
            let date = historical ? fact.savedAt ?? fact.date : fact.date
            let day = calendar.startOfDay(for: date)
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
    var interval: DateInterval?
    @Environment(\.calendar) private var calendar

    var body: some View {
        let timeline = MemoryTimeline(entry, calendar: calendar, historical: historical, interval: interval)
        if !timeline.days.isEmpty {
            VStack(alignment: .leading, spacing: POS.posSpace16) {
                Rule()
                HStack {
                    Text(historical ? String(localized: "保存记录与原件") : String(localized: "沿时间回看")).font(.posTitle).foregroundStyle(POS.posTextMain)
                    Spacer()
                    if timeline.revisionCount > 0 { Text(String(localized: "\(timeline.revisionCount.formatted()) 次修订")) }
                    if timeline.originalCount > 0 { Text(String(localized: "\(timeline.originalCount.formatted()) 份原件")) }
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
                    MemoryRevision(revision: revision, category: entry.category, open: open, historical: historical,
                                   interval: interval)
                }
                ForEach(day.originals) { original in
                    Button { open(original.id) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                            Text(verbatim: original.displaySource).font(.posMeta).foregroundStyle(POS.posTextMuted)
                                .lineLimit(1).help(original.displaySource)
                            Text(verbatim: original.displayTitle).font(.posControl).lineLimit(2)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right").font(.posMeta).foregroundStyle(POS.posTextMuted)
                        }.multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(String(localized: "打开原件 · \(original.displayTitle)"))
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
    var interval: DateInterval?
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
                }.buttonStyle(.plain).help(expanded ? String(localized: "收起旧版") : String(localized: "查看旧版"))
                    .accessibilityValue(expanded ? String(localized: "已展开") : String(localized: "已收起"))
                    .accessibilityHint(expanded ? String(localized: "收起旧版") : String(localized: "查看旧版内容和原件"))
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
                Text(interval != nil ? String(localized: "期末") : historical ? String(localized: "当时") : String(localized: "当前")).foregroundStyle(POS.posTextAccent)
            } else if revision.position == .first {
                if let interval, let date = revision.fact.savedAt {
                    Text(date < interval.start ? String(localized: "期初") : String(localized: "首次保存")).foregroundStyle(POS.posTextMuted)
                } else {
                    Text(String(localized: "起点")).foregroundStyle(POS.posTextMuted)
                }
            }
            if let previous = revision.fromState {
                Text(verbatim: InsightFact.displayState(previous)).foregroundStyle(POS.posTextMuted)
                Image(systemName: "arrow.right").font(.posMeta).foregroundStyle(POS.posTextMuted)
            }
            Text(verbatim: revision.fact.displayState).fontWeight(.medium)
            Spacer(minLength: 0)
        }.font(.posControl)
    }

    private var previousVersion: some View {
        let fact = revision.fact
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            if historical, let saved = fact.savedAt {
                let timestamp = saved.formatted(.dateTime.year().month().day().hour().minute())
                Text(String(localized: "保存于 \(timestamp)"))
                    .font(.posTime).foregroundStyle(POS.posTextMuted)
            }
            let timestamp = fact.date.formatted(.dateTime.year().month().day().hour().minute())
            Text(String(localized: "记录日期 \(timestamp)"))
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
                Text(String(localized: "当时关联的原件")).font(.posMeta).foregroundStyle(POS.posTextMuted)
                POReferenceCards(sources: fact.links, open: open)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(POS.posSpace12)
            .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
    }
}
