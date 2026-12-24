import Foundation

struct TimelineFilter: Equatable, Sendable {
    var category: Category = .all
    var liveOnly = false
    // nil excludes the source entirely. The day index, pages and search share these constraints.
    var capturePredicate: String? {
        if liveOnly { return nil }
        switch category {
        case .all: return ""
        case .journal: return "kind='journal'"
        case .session: return "kind='conversation'"
        case .file: return "kind='file'"
        case .audio: return "kind='audio'"
        case .web: return "kind NOT IN ('conversation','journal','file','audio')"
        case .photo, .video: return nil
        }
    }

    var mediaPredicate: String? {
        guard [.all, .photo, .video].contains(category) else { return nil }
        if liveOnly { return category == .video ? nil : "kind='photo' AND live_path<>''" }
        switch category {
        case .photo: return "kind='photo'"
        case .video: return "kind='video'"
        default: return ""
        }
    }

    func accepts(_ event: Event) -> Bool {
        (category == .all || category == event.kind) && (!liveOnly || !event.live.isEmpty)
    }
}

/// The scroll extent is independent of which months are resident. Empty months cost no rows.
struct TimelineIndex: Sendable {
    let days: [String]
    let sessions: [String: [Event]]
    let filter: TimelineFilter
    private let monthRanges: [String: Range<Int>]

    init(days: Set<String>, sessions: [Event] = [], filter: TimelineFilter = TimelineFilter()) {
        self.filter = filter
        var keys = days
        var byMonth = [String: [Event]]()
        if !filter.liveOnly && (filter.category == .all || filter.category == .session) {
            for item in sessions where item.dated {
                for activity in [item] + item.continuations(item.session?.userTimes ?? []) {
                    keys.insert(activity.day)
                    byMonth[String(activity.stamp.prefix(7)), default: []].append(activity)
                }
            }
        }
        self.sessions = byMonth
        self.days = keys.sorted(by: >)
        var ranges = [String: Range<Int>]()
        for (i, day) in self.days.enumerated() {
            let month = String(day.prefix(7))
            ranges[month] = (ranges[month]?.lowerBound ?? i)..<(i + 1)
        }
        monthRanges = ranges
    }

    // Fetch whole months for the calendar, plus a screenful in both directions even for sparse filters.
    func neighbors(of month: String) -> Set<String> {
        let span: Range<Int>
        if let range = monthRanges[month] {
            span = range
        } else {
            let i = days.firstIndex { $0.prefix(7) < month } ?? days.endIndex
            span = i..<i
        }
        let buffer = 16
        let lower = max(0, span.lowerBound - buffer)
        let upper = min(days.count, span.upperBound + buffer)
        return Set(days[lower..<upper].map { String($0.prefix(7)) }).union([month])
    }
}

struct TimelineWindow {
    let index: TimelineIndex
    let pages: [String: TimelineRecords]
    let center: String
    let keys: [String]

    init(index: TimelineIndex, pages: [String: TimelineRecords], center: String, anchor: String?) {
        self.index = index
        self.pages = pages
        self.center = center
        if let anchor, !index.days.contains(anchor) {
            var keys = index.days
            keys.insert(anchor, at: keys.firstIndex { $0 < anchor } ?? keys.endIndex)
            self.keys = keys
        } else {
            keys = index.days
        }
    }

    init(_ events: [Event]) {
        let groups = Dictionary(grouping: events) { String($0.day.prefix(7)) }
        self.init(index: TimelineIndex(days: Set(events.map(\.day))), pages: groups.mapValues(TimelineRecords.init),
                  center: groups.keys.max() ?? "", anchor: nil)
    }

    static let empty = TimelineWindow(index: TimelineIndex(days: []), pages: [:], center: "", anchor: nil)

    func page(for day: String) -> TimelineRecords? { pages[String(day.prefix(7))] }

    // Keep only the explicitly requested empty day as a destination. Following a scroll
    // does not insert or remove rows above the reader.
    func anchored(at day: String) -> TimelineWindow {
        TimelineWindow(index: index, pages: pages, center: center, anchor: day)
    }
}

extension LocalStore {
    func original(_ id: String, fallback: Event?) throws -> Event? {
        try Task.checkCancellation()
        if let stored = try one(id) { return stored }
        guard let fallback, fallback.id == id, fallback.session != nil else { return nil }
        let library = try archive()
        guard try library.allowed("agents"), try library.allowed("restore:" + id) else { return nil }
        return fallback
    }

    func timelineSearch(_ term: String, filter: TimelineFilter, limit: Int, sessions: [Event]) throws -> [Event] {
        var hits = try search(term, limit: limit, category: filter.category, liveOnly: filter.liveOnly, forTimeline: true)
        guard !sessions.isEmpty, filter.category == .all || filter.category == .session,
              ContextTags.filter(term) == nil, try archive().allowed("agents") else { return hits }
        try Task.checkCancellation()
        let excluded = try hiddenSessionIDs().union(hits.map(\.id))
        // SessionIndex already orders previews by date. Only the first page of matches can
        // make it into a page of merged results, even for an empty query.
        let previews = sessions.lazy.filter {
            !excluded.contains($0.id) && filter.accepts($0) &&
                (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
                    || $0.source.localizedCaseInsensitiveContains(term))
        }
        hits.append(contentsOf: previews.prefix(limit))
        return Array(hits.sorted(by: Event.newest).prefix(limit))
    }

    /// No capture bodies, media paths or thumbnails are needed to establish scroll positions.
    private func timelineIndex(filter: TimelineFilter, sessions: [Event]) throws -> TimelineIndex {
        var keys = Set<String>()
        if let predicate = filter.capturePredicate {
            let query = """
                SELECT DISTINCT date(\(Archive.eventTime),'unixepoch','localtime') AS day
                FROM originals WHERE \(Archive.eventTime) IS NOT NULL
                """
            for row in try archive().db.run(query + (predicate.isEmpty ? "" : " AND " + predicate))
                where row["day"].count == 10 { keys.insert(row["day"]) }
        }
        try Task.checkCancellation()
        if let predicate = filter.mediaPredicate, let db = try mediaDB() {
            let query = "SELECT DISTINCT substr(local_time,1,10) AS day FROM temp.visible_media WHERE local_time IS NOT NULL"
            for row in try db.run(query + (predicate.isEmpty ? "" : " AND " + predicate))
                where row["day"].count == 10 { keys.insert(row["day"]) }
        }
        var displayed = sessions
        if !filter.liveOnly && (filter.category == .session || filter.category == .all) {
            let hidden = try hiddenSessionIDs()
            displayed.removeAll { hidden.contains($0.id) }
            let rows = try archive().db.run("""
                SELECT id,title,source,occurred,user_times FROM originals
                WHERE channel='agents' AND occurred IS NOT NULL AND user_times IS NOT NULL
                """)
            for row in rows {
                let times = try JSONDecoder().decode([Double].self, from: Data(row["user_times"].utf8))
                let original = Event(Capture(id: row["id"], kind: "conversation", url: "", title: row["title"],
                    text: "", source: row["source"], occurred: Double(row["occurred"])))
                displayed += original.continuations(times)
            }
        }
        return TimelineIndex(days: keys, sessions: displayed, filter: filter)
    }

    func timeline(around day: String, filter: TimelineFilter, sessions: [Event],
                  reusing previous: TimelineWindow?, expanded: String?, anchor: String?) throws -> TimelineWindow {
        try Task.checkCancellation()
        let previous = previous?.index.filter == filter ? previous : nil
        let index = try previous?.index ?? timelineIndex(filter: filter, sessions: sessions)
        let center = String(day.prefix(7))
        var wanted = index.neighbors(of: center)
        if let expanded { wanted.insert(String(expanded.prefix(7))) }
        var pages = previous?.pages.filter { wanted.contains($0.key) } ?? [:]
        let missing = wanted.subtracting(pages.keys)
        let starts = missing.compactMap { Dates.sql.date(from: $0 + "-01T00:00:00") }
        let raw = try events(months: starts, filter: filter)
        let grouped = Dictionary(grouping: raw) { String($0.stamp.prefix(7)) }
        for key in missing {
            try Task.checkCancellation()
            var filtered = grouped[key] ?? []
            if let previews = index.sessions[key] {
                let ids = Set(filtered.map { $0.day + $0.id })
                filtered += previews.filter { !ids.contains($0.day + $0.id) }
                filtered.sort(by: Event.newest)
            }
            pages[key] = TimelineRecords(filtered)
        }
        return TimelineWindow(index: index, pages: pages, center: center, anchor: anchor)
    }
}
