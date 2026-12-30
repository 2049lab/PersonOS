import Foundation

/// The lens describes the time being viewed. A goal's horizon is assigned explicitly by its owner.
enum MemoryScale: String, CaseIterable, Codable, Sendable {
    case all, year, month, week, day

    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .year: String(localized: "年")
        case .month: String(localized: "月")
        case .week: String(localized: "周")
        case .day: String(localized: "日")
        }
    }

    var goalLabel: String {
        switch self {
        case .all: String(localized: "人生目标")
        case .year: String(localized: "年目标")
        case .month: String(localized: "月目标")
        case .week: String(localized: "周目标")
        case .day: String(localized: "日目标")
        }
    }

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
    private(set) var selection: DateInterval?
    // Scroll gestures use a continuous viewport. The shared filter stays on civil days.
    private(set) var chartWindow: DateInterval?

    init(scale: MemoryScale = .all, anchor: Date = Date()) {
        self.scale = scale
        self.anchor = anchor
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    /// The ruler stays in place when the reader brushes a smaller interval.
    var viewport: DateInterval? {
        scale.component.flatMap { Self.calendar.dateInterval(of: $0, for: anchor) }
    }
    private var displayedDays: DateInterval? {
        guard let chartWindow else { return viewport }
        let cal = Self.calendar
        let first = cal.startOfDay(for: chartWindow.start)
        let last = chartWindow.end.addingTimeInterval(-0.001)
        return cal.dateInterval(of: .day, for: last).map { DateInterval(start: first, end: $0.end) }
    }
    var interval: DateInterval? { selection ?? displayedDays }
    /// The unfiltered feed still has a visible day. Interpretations follow that cursor.
    var axisInterval: DateInterval? {
        interval ?? Self.calendar.dateInterval(of: .day, for: anchor)
    }
    var isPoint: Bool {
        guard let interval else { return false }
        return interval == Self.calendar.dateInterval(of: .day, for: interval.start)
    }

    mutating func selectDay(_ date: Date) {
        selectRange(from: date, through: date)
    }

    mutating func selectRange(from a: Date, through b: Date) {
        let cal = Self.calendar
        let first = cal.startOfDay(for: min(a, b))
        let last = max(a, b)
        guard let end = cal.dateInterval(of: .day, for: last)?.end else { return }
        if let chartWindow, let days = displayedDays, first < days.start || end > days.end {
            let duration = max(chartWindow.duration, end.timeIntervalSince(first))
            self.chartWindow = DateInterval(start: end.addingTimeInterval(-duration), end: end)
        }
        anchor = last
        // A week can straddle two months. Find the nearest containing scale.
        while let window = viewport, first < window.start || end > window.end {
            guard let larger = MemoryScale.allCases.last(where: { $0.narrower.contains(scale) }) else { break }
            scale = larger
        }
        selection = DateInterval(start: first, end: end)
    }

    mutating func resetSelection() {
        selection = nil
        if let chartWindow, chartWindow.duration > 86400 {
            anchor = chartWindow.end.addingTimeInterval(-0.001)
        }
    }

    mutating func setScale(_ value: MemoryScale) {
        chartWindow = nil
        scale = value
        resetSelection()
    }

    mutating func frame(_ window: DateInterval, focus: Date) {
        scale = .all
        chartWindow = window
        if let selection, window.duration > 86400, let days = displayedDays,
           selection.start >= days.start, selection.end <= days.end {
            return
        }
        selection = nil
        anchor = window.duration <= 86400 ? focus : window.end.addingTimeInterval(-0.001)
    }

    var key: String {
        guard let interval else { return scale.rawValue }
        return "\(scale.rawValue)/\(interval.start.timeIntervalSince1970)/\(interval.end.timeIntervalSince1970)"
    }
    /// Only presentation uses localized civil dates. Feed keys and comparisons stay in ISO order.
    static func dateRange(from first: Date, through last: Date) -> String {
        if calendar.isDate(first, inSameDayAs: last) {
            return first.formatted(.dateTime.year().month().day())
        }
        return (min(first, last)..<max(first, last)).formatted(.interval.year().month().day())
    }

    var title: String {
        if let selection = selection ?? (chartWindow != nil ? displayedDays : nil) {
            return Self.dateRange(from: selection.start, through: selection.end.addingTimeInterval(-0.001))
        }
        switch scale {
        case .all: return String(localized: "全部时间")
        case .year: return anchor.formatted(.dateTime.year())
        case .month: return anchor.formatted(.dateTime.year().month(.wide))
        case .week:
            guard let interval else { return anchor.formatted(.dateTime.year().month().day()) }
            return Self.dateRange(from: interval.start, through: interval.end.addingTimeInterval(-0.001))
        case .day: return anchor.formatted(.dateTime.year().month().day())
        }
    }

    mutating func move(_ amount: Int) {
        guard let unit = scale.component else { return }
        let cal = Self.calendar
        if let selection,
           let start = cal.date(byAdding: unit, value: amount, to: selection.start),
           let end = cal.date(byAdding: unit, value: amount, to: selection.end.addingTimeInterval(-1)) {
            selectRange(from: start, through: end)
        } else if let date = cal.date(byAdding: unit, value: amount, to: anchor) {
            anchor = date
        }
    }

    func includes(_ date: Date) -> Bool {
        guard let interval else { return true }
        return interval.start <= date && date < interval.end
    }

    func feedDays(_ keys: [String]) -> [String] {
        guard let range = interval else { return keys }
        let first = Dates.day(range.start), last = Dates.day(range.end.addingTimeInterval(-1))
        return keys.filter { first <= $0 && $0 <= last }
    }

    // The knowledge catalog records first collection, not a revision for every day.
    var collectionInterval: DateInterval? {
        guard let interval else { return nil }
        return DateInterval(start: .distantPast, end: interval.end)
    }

    func matches(_ entry: MemoryEntry) -> Bool {
        guard let interval else { return true }
        if let horizon = entry.latest.horizon, entry.category == .goal {
            if selection == nil && horizon.scale != scale && !scale.narrower.contains(horizon.scale) { return false }
            return horizon.overlaps(interval)
        }
        // The caller has already projected saved versions at the exclusive end.
        // Unchanged facts remain visible even when nothing was posted on that day.
        return true
    }
}

struct GoalHorizon: Codable, Equatable {
    var scale: MemoryScale
    var anchor: Date

    var lens: MemoryLens { MemoryLens(scale: scale, anchor: anchor) }
    var title: String { scale == .all ? scale.goalLabel : scale.goalLabel + " · " + lens.title }

    // Companion payloads include the original horizon string in their content digest.
    var storageTitle: String {
        let day = Dates.day(anchor)
        switch scale {
        case .all: return "人生目标"
        case .year: return "年目标 · " + String(day.prefix(4)) + "年"
        case .month: return "月目标 · " + day.prefix(7).replacingOccurrences(of: "-", with: "年") + "月"
        case .week:
            guard let interval = lens.interval else { return "周目标 · " + day }
            let first = Dates.day(interval.start), last = Dates.day(interval.end.addingTimeInterval(-1))
            return "周目标 · " + first + " – " + (first.prefix(4) == last.prefix(4) ? String(last.suffix(5)) : last)
        case .day: return "日目标 · " + day
        }
    }

    func overlaps(_ interval: DateInterval) -> Bool {
        guard let own = lens.interval else { return true }
        return own.start < interval.end && own.end > interval.start
    }
}
