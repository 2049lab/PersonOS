import Foundation

/// A span summarizes observed activity. Its endpoints say nothing about how long a commitment is valid.
struct ContextSpan: Identifiable, Decodable, Sendable {
    let id, title, kind: String
    let start, end: Double
    let parent: String?
}

struct ContextDay: Decodable, Sendable {
    let at: Double
    let count: Int
}

/// Keep an interval (a commitment), a series of observations and a point (one occurrence) distinct.
struct ContextMap {
    struct Mark: Identifiable {
        enum Group: Int { case story, activity, goal }
        let id: String
        let name: String
        let group: Group
        let start: Date
        let end: Date
        let owner: MemoryEntry?
        let story: ContextSpan?
        let parents: [String]
        let duration: Bool
        var observations: [Date] = []

        var label: String {
            if let period = owner?.latest.horizon { return period.title + " · " + name }
            let first = Dates.day(start), last = Dates.day(end)
            return (first == last ? first : first + " – " + last) + " · " + name
        }
    }

    let marks: [Mark]
    let days: [ContextDay]
    let interval: DateInterval
    let focus: String?
    let related: Set<String>

    init(lens: MemoryLens, entries: [MemoryEntry], selected: UUID?, spans: [ContextSpan], days: [ContextDay]) {
        var marks = [Mark]()
        for span in spans {
            let group: Mark.Group = span.kind == "goal" ? .goal : span.kind == "thread" ? .story : .activity
            marks.append(Mark(id: span.id, name: span.title, group: group,
                              start: Date(timeIntervalSince1970: span.start), end: Date(timeIntervalSince1970: span.end),
                              owner: nil, story: span, parents: [span.parent].compactMap { $0 }, duration: false))
        }
        let window = lens.interval
        for item in entries {
            let f = item.latest
            let horizon = f.horizon
            let declared = horizon?.lens.interval
            let dates = [f.date] + f.links.map(\.date) + item.prior.map(\.date)
            let activity = window.map { span in
                dates.filter { span.start <= $0 && $0 < span.end }
            } ?? dates
            if horizon == nil && activity.isEmpty { continue }
            let first = declared?.start ?? activity.min() ?? f.date
            let last = declared?.end.addingTimeInterval(-0.001) ?? activity.max() ?? f.date
            if let range = window, horizon?.scale != .all && (last < range.start || first >= range.end) { continue }
            let group: Mark.Group = item.category == .goal ? .goal : item.category == .project ? .story : .activity
            let parents = (f.relations ?? []).map { $0.target.uuidString } + [f.trail?.id].compactMap { $0 }
            marks.append(Mark(id: item.id.uuidString, name: f.name, group: group,
                              start: first, end: last, owner: item, story: nil, parents: parents, duration: horizon != nil, observations: activity))
        }
        let first = [marks.map(\.start).min(), days.first.map { Date(timeIntervalSince1970: $0.at) }].compactMap { $0 }.min()
        let last = [marks.map(\.end).max(), days.last.map { Date(timeIntervalSince1970: $0.at) }].compactMap { $0 }.max()
        let calendar = MemoryLens.calendar
        let start = calendar.startOfDay(for: first ?? lens.anchor)
        let end = calendar.dateInterval(of: .day, for: last ?? lens.anchor)?.end ?? lens.anchor
        interval = window ?? DateInterval(start: start, end: max(start.addingTimeInterval(1), end))
        self.marks = marks
        self.days = days
        let id = selected?.uuidString
        focus = id
        if let id, let node = marks.first(where: { $0.id == id }) {
            related = Set(node.parents + marks.filter { $0.parents.contains(id) }.map(\.id))
        } else {
            related = []
        }
    }

    func date(at fraction: Double) -> Date {
        interval.start.addingTimeInterval(min(0.999999, max(0, fraction)) * interval.duration)
    }

    /// A calendar boundary may cut through a week. Partition without assuming a constant day length.
    func subperiods(for scale: MemoryScale) -> [DateInterval] {
        guard let component = scale.narrower.first?.component else { return [] }
        var result = [DateInterval]()
        var start = interval.start
        let calendar = MemoryLens.calendar
        while start < interval.end, let period = calendar.dateInterval(of: component, for: start) {
            guard result.count < 120, period.end > start else { return [] }
            let end = min(period.end, interval.end)
            result.append(DateInterval(start: start, end: end))
            start = end
        }
        return result
    }

    func zoom(_ lens: MemoryLens, at fraction: Double, inward: Bool) -> MemoryLens {
        let scales = MemoryScale.allCases
        guard let old = scales.firstIndex(of: lens.scale) else { return lens }
        let next = old + (inward ? 1 : -1)
        guard scales.indices.contains(next) else { return lens }
        return MemoryLens(scale: scales[next], anchor: date(at: fraction))
    }
}
