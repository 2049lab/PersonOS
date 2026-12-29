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

/// The calendar chart groups the current original index by local day.
struct ContextMap {
    struct Column {
        let date: Date
        let position: Double
        let count: Int
        let changed: Bool
    }

    let columns: [Column]
    let changes: [Column]
    let counts: [Date: Int]
    let interval: DateInterval

    init(lens: MemoryLens, days: [ContextDay], changeDays: [Date] = []) {
        let window = lens.viewport
        let calendar = MemoryLens.calendar
        var daily = [Date: Int]()
        for day in days where day.count > 0 && day.at.isFinite {
            let date = calendar.startOfDay(for: Date(timeIntervalSince1970: day.at))
            if let window, date < window.start || date >= window.end { continue }
            daily[date, default: 0] += day.count
        }
        let changed = Set(changeDays.map { calendar.startOfDay(for: $0) })
        let dates = changed.union(daily.keys)
        let first = [dates.min(), lens.selection?.start].compactMap { $0 }.min()
        let last = [dates.max(), lens.selection?.end.addingTimeInterval(-1)].compactMap { $0 }.max()
        let start = calendar.startOfDay(for: first ?? lens.anchor)
        let end = calendar.dateInterval(of: .day, for: last ?? lens.anchor)?.end ?? lens.anchor
        let range = window ?? DateInterval(start: start, end: max(start.addingTimeInterval(1), end))
        interval = range
        counts = daily
        columns = dates.sorted().compactMap { day in
            guard day >= range.start && day < range.end,
                  let span = calendar.dateInterval(of: .day, for: day) else { return nil }
            let center = day.timeIntervalSince(range.start) + span.duration / 2
            return Column(date: day, position: center / range.duration,
                          count: daily[day] ?? 0, changed: changed.contains(day))
        }
        changes = columns.filter(\.changed)
    }

    func date(at fraction: Double) -> Date {
        let offset = min(interval.duration - 0.001, max(0, fraction * interval.duration))
        return interval.start.addingTimeInterval(offset)
    }

    func position(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(interval.start) / interval.duration))
    }

    func center(of date: Date) -> Double {
        guard let day = MemoryLens.calendar.dateInterval(of: .day, for: date) else { return position(date) }
        return position(day.start.addingTimeInterval(day.duration / 2))
    }

    func zoom(_ lens: MemoryLens, at fraction: Double, inward: Bool) -> MemoryLens {
        let scales = MemoryScale.allCases
        guard let old = scales.firstIndex(of: lens.scale) else { return lens }
        let next = old + (inward ? 1 : -1)
        guard scales.indices.contains(next) else { return lens }
        return MemoryLens(scale: scales[next], anchor: date(at: fraction))
    }
}
