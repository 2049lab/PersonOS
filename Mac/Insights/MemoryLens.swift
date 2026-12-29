import Foundation

/// The lens describes the time being viewed. A goal's horizon is assigned explicitly by its owner.
enum MemoryScale: String, CaseIterable, Codable, Sendable {
    case all, year, month, week, day

    var title: String {
        switch self {
        case .all: "全部"
        case .year: "年"
        case .month: "月"
        case .week: "周"
        case .day: "日"
        }
    }

    var goalLabel: String { self == .all ? "人生目标" : title + "目标" }

    var component: Calendar.Component? {
        switch self {
        case .all: nil
        case .year: .year
        case .month: .month
        case .week: .weekOfYear
        case .day: .day
        }
    }

    var narrower: [Self] { Array(Self.allCases.drop(while: { $0 != self }).dropFirst()) }
}

struct MemoryLens: Equatable, Sendable {
    var scale: MemoryScale = .all
    var anchor: Date = Date()

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    var interval: DateInterval? {
        scale.component.flatMap { Self.calendar.dateInterval(of: $0, for: anchor) }
    }

    var key: String { scale.rawValue + "/" + String(interval?.start.timeIntervalSince1970 ?? 0) }
    var title: String {
        let day = Dates.day(anchor)
        switch scale {
        case .all: return "全部时间"
        case .year: return day.prefix(4) + "年"
        case .month: return day.prefix(7).replacingOccurrences(of: "-", with: "年") + "月"
        case .week:
            guard let interval else { return day }
            let first = Dates.day(interval.start), last = Dates.day(interval.end.addingTimeInterval(-1))
            return first + " – " + (first.prefix(4) == last.prefix(4) ? String(last.suffix(5)) : last)
        case .day: return day
        }
    }

    mutating func move(_ amount: Int) {
        guard let unit = scale.component, let date = Self.calendar.date(byAdding: unit, value: amount, to: anchor) else { return }
        anchor = date
    }

    func includes(_ date: Date) -> Bool {
        guard let interval else { return true }
        return interval.start <= date && date < interval.end
    }

    func matches(_ entry: MemoryEntry) -> Bool { matcher()(entry) }

    /// Resolve calendar boundaries once per directory pass, including all links and revisions.
    func matcher() -> (MemoryEntry) -> Bool {
        guard let interval else { return { _ in true } }
        let allowed = [scale] + scale.narrower
        func includes(_ date: Date) -> Bool { interval.start <= date && date < interval.end }
        return { entry in
            if let horizon = entry.latest.horizon, entry.category == .goal {
                return allowed.contains(horizon.scale) && horizon.overlaps(interval)
            }
            // Legacy goals have no declared horizon. Show activity without inferring a period.
            return includes(entry.latest.date) || entry.latest.links.contains { includes($0.date) }
                || entry.prior.contains { includes($0.date) }
        }
    }
}

struct GoalHorizon: Codable, Equatable {
    var scale: MemoryScale
    var anchor: Date

    var lens: MemoryLens { MemoryLens(scale: scale, anchor: anchor) }
    var title: String { scale == .all ? scale.goalLabel : scale.goalLabel + " · " + lens.title }

    func overlaps(_ interval: DateInterval) -> Bool {
        guard let own = lens.interval else { return true }
        return own.start < interval.end && own.end > interval.start
    }
}
