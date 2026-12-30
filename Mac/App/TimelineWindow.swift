import Foundation
import Combine

/// A cold archive can already be loading when the window opens. Replay only
/// the current batch, never a previous launch, an old generation or full bodies.
@MainActor final class TimelineStartup {
    nonisolated init() {}
    // nil ends the replay. An empty array explicitly withdraws a failed batch.
    @Published private(set) var recent: [Event]?

    nonisolated func finish() {
        DispatchQueue.main.async { self.recent = nil }
    }

    nonisolated func publish(_ summaries: [Capture]) {
        let events = summaries.map(Event.init).filter(\.dated).sorted(by: Event.newest)
        DispatchQueue.main.async { self.recent = events }
    }
}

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

    // An attachment can match a media search while keeping its journal or file identity.
    var searchCapturePredicate: String? {
        guard !liveOnly, category == .photo || category == .video else { return capturePredicate }
        let type = category == .photo ? "image" : "video"
        return "kind IN ('journal','file') AND attachment<>'' AND mime_type LIKE '\(type)/%'"
    }

    func acceptsSearch(_ event: Event) -> Bool {
        if event.message != nil { return category == .all && !liveOnly }
        if accepts(event) { return true }
        guard !liveOnly, [.journal, .file].contains(event.kind), let mime = event.capture?.mimeType else { return false }
        return (category == .photo && mime.hasPrefix("image/")) || (category == .video && mime.hasPrefix("video/"))
    }
}

/// The scroll extent is independent of which months are resident. Empty months cost no rows.
struct TimelineIndex: Sendable {
    let days: [String]
    let dayCounts: [String: Int]
    let activity: [ContextDay]
    let series: [TimelineSeries]
    let sessions: [String: [Event]]
    let filter: TimelineFilter
    private let monthRanges: [String: Range<Int>]

    init(days: Set<String>, sessions: [Event] = [], filter: TimelineFilter = TimelineFilter(),
         counts: [String: Int] = [:], series: [TimelineSeries] = []) {
        self.filter = filter
        self.series = series
        var keys = days
        var totals = counts
        var byMonth = [String: [Event]]()
        if !filter.liveOnly && (filter.category == .all || filter.category == .session) {
            for item in sessions where item.dated {
                for activity in [item] + item.continuations(item.session?.userTimes ?? []) {
                    keys.insert(activity.day)
                    totals[activity.day, default: 0] += 1
                    byMonth[String(activity.stamp.prefix(7)), default: []].append(activity)
                }
            }
        }
        self.sessions = byMonth
        self.days = keys.sorted(by: >)
        self.dayCounts = totals
        self.activity = self.days.reversed().compactMap { day in
            guard let date = Dates.sql.date(from: day + "T00:00:00") ?? Dates.sql.date(from: day + "T12:00:00") else { return nil }
            return ContextDay(at: date.timeIntervalSince1970, count: totals[day] ?? 1)
        }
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

/// Valid only within one LocalStore and one imported photo index. No source content is cached here.
struct TimelineVersion: Equatable, Sendable {
    let library: String?
    let changes: Int64
    let external: String?
    let media: UUID?
    let mediaChanges: String?
    let store: UUID
    let sessions: UUID?
    let zone: TimeZone
}

struct TimelineWindow {
    let version: TimelineVersion?
    let index: TimelineIndex
    let pages: [String: TimelineRecords]
    let center: String
    let keys: [String]

    init(index: TimelineIndex, pages: [String: TimelineRecords], center: String, anchor: String?,
         version: TimelineVersion? = nil) {
        self.version = version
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
        let counts = Dictionary(grouping: events, by: \.day).mapValues(\.count)
        self.init(index: TimelineIndex(days: Set(counts.keys), counts: counts), pages: groups.mapValues(TimelineRecords.init),
                  center: groups.keys.max() ?? "", anchor: nil)
    }

    static let empty = TimelineWindow(index: TimelineIndex(days: []), pages: [:], center: "", anchor: nil)

    func page(for day: String) -> TimelineRecords? { pages[String(day.prefix(7))] }

    func sameContent(as other: TimelineWindow) -> Bool {
        version == other.version && index.filter == other.index.filter && center == other.center
            && keys == other.keys && pages.count == other.pages.count
            && pages.allSatisfy { other.pages[$0.key] === $0.value }
    }

    // Keep only the explicitly requested empty day as a destination. Following a scroll
    // does not insert or remove rows above the reader.
    func anchored(at day: String) -> TimelineWindow {
        TimelineWindow(index: index, pages: pages, center: center, anchor: day, version: version)
    }
}

extension LocalStore {
    func original(_ id: String, fallback: Event?, media: MediaMatch? = nil) throws -> Event? {
        try Task.checkCancellation()
        if var stored = try one(id) {
            if let media, try currentMediaMatch(media, for: id) { stored.mediaMatch = media }
            return stored
        }
        guard let fallback, fallback.id == id, fallback.session != nil else { return nil }
        let library = try archive()
        guard try library.allowed("agents"), try library.allowed("restore:" + id) else { return nil }
        return fallback
    }

    func literalMatches(_ term: String, filter: TimelineFilter, limit: Int, sessions: [Event],
                        mediaFallback: Bool = false) throws -> [Event] {
        var hits = try search(term, limit: limit, category: filter.category, liveOnly: filter.liveOnly, forTimeline: true)
        if !term.isEmpty, ContextTags.filter(term) == nil {
            var media: [Event] = []
            if mediaFallback, filter.mediaPredicate != nil { media = try mediaContent(term, filter: filter, limit: limit) }
            media += try fileMediaContent(term, filter: filter, limit: limit)
            if !media.isEmpty {
                hits = OriginalResults.ordered(literal: hits, context: media.sorted(by: Event.newest), limit: limit)
            }
        }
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
    private func timelineIndex(filter: TimelineFilter, sessions: [Event], library: Archive, media: SQL?) throws -> TimelineIndex {
        var counts: [String: Int] = [:]
        var times = [Category: [Double]]()
        // Keep the query result to one row per kind and day, even in large photo libraries.
        func collect(_ row: DBRow, kind: Category) throws {
            try Task.checkCancellation()
            let day = row["day"]
            guard day.count == 10 else { return }
            counts[day, default: 0] += Int(row["total"]) ?? 0
            let lane = filter.category == .all ? kind : filter.category
            times[lane, default: []].append(contentsOf: row["times"].split(separator: ",").compactMap { Double($0) })
        }
        if let predicate = filter.capturePredicate {
            let query = """
                SELECT date(\(Archive.eventTime),'unixepoch','localtime') AS day, kind, COUNT(*) AS total,
                       group_concat(\(Archive.eventTime)) FILTER (
                           WHERE NOT (channel='agents' AND kind='conversation' AND user_times IS NOT NULL)
                       ) AS times
                FROM originals WHERE \(Archive.eventTime) IS NOT NULL
                """
            for row in try library.db.cancellableRead(query + (predicate.isEmpty ? "" : " AND " + predicate) + " GROUP BY 1,2") {
                let kind: Category = switch row["kind"] {
                case "conversation": .session
                case "audio": .audio
                case "journal": .journal
                case "file": .file
                default: .web
                }
                try collect(row, kind: kind)
            }
        }
        try Task.checkCancellation()
        if let predicate = filter.mediaPredicate, let db = media {
            let query = """
                SELECT substr(local_time,1,10) AS day, COUNT(*) AS total,
                       group_concat(unixepoch(substr(local_time,1,19),'utc')) AS times
                FROM temp.visible_media WHERE local_time IS NOT NULL
                """
            for row in try db.cancellableRead(query + (predicate.isEmpty ? "" : " AND " + predicate) + " GROUP BY 1") {
                try collect(row, kind: .photo)
            }
        }
        var displayed = sessions
        if !filter.liveOnly && (filter.category == .session || filter.category == .all) {
            if !displayed.isEmpty {
                if try library.allowed("agents") {
                    var excluded = try hiddenSessionIDs(using: library)
                    displayed.removeAll { !excluded.insert($0.id).inserted }
                    for item in displayed where item.dated {
                        guard let preview = item.session, let start = preview.started else { continue }
                        times[.session, default: []] += preview.userTimes.isEmpty ? [start.timeIntervalSince1970] : preview.userTimes
                    }
                } else { displayed = [] }
            }
            // The feed counts a session once per active day. The chart counts
            // its inputs individually and never adds the generated continuations.
            let rows = try library.db.cancellableRead("""
                SELECT id,title,source,occurred,user_times FROM originals
                WHERE channel='agents' AND kind='conversation' AND occurred IS NOT NULL AND user_times IS NOT NULL
                """)
            let decoder = JSONDecoder()
            for row in rows {
                try Task.checkCancellation()
                let inputs = try decoder.decode([Double].self, from: Data(row["user_times"].utf8))
                guard !inputs.isEmpty else {
                    if let start = Double(row["occurred"]) { times[.session, default: []].append(start) }
                    continue
                }
                times[.session, default: []] += inputs
                let original = Event(Capture(id: row["id"], kind: "conversation", url: "", title: row["title"],
                    text: "", source: row["source"], occurred: Double(row["occurred"])))
                displayed += original.continuations(inputs)
            }
        }
        let series = Category.allCases.compactMap { kind -> TimelineSeries? in
            guard let values = times[kind], !values.isEmpty else { return nil }
            return TimelineSeries(kind: .original(kind), times: values)
        }
        return TimelineIndex(days: Set(counts.keys), sessions: displayed, filter: filter, counts: counts, series: series)
    }

    /// Reuse timeline data only after rechecking the library, media and session versions.
    /// A filtered feed is never the source of the overall memory distribution.
    func memorySeries(sessions: [Event], version: UUID, previous: TimelineWindow) throws -> [TimelineSeries] {
        let all = TimelineFilter()
        let (library, media, current) = try timelineSources(filter: all, sessions: sessions.isEmpty ? nil : version)
        if previous.index.filter == all && previous.version == current { return previous.index.series }
        return try timelineIndex(filter: all, sessions: sessions, library: library, media: media).series
    }

    func timeline(around day: String, filter: TimelineFilter, sessions: [Event],
                  reusing previous: TimelineWindow?, expanded: String?, anchor: String?,
                  sessionVersion: UUID? = nil) throws -> TimelineWindow {
        try Task.checkCancellation()
        let preview = sessions.isEmpty ? nil : (sessionVersion ?? UUID())
        let (library, media, version) = try timelineSources(filter: filter, sessions: preview)
        try Task.checkCancellation()
        let previous = previous?.index.filter == filter && previous?.version == version ? previous : nil
        let index = try previous?.index ?? timelineIndex(filter: filter, sessions: sessions, library: library, media: media)
        let center = String(day.prefix(7))
        var wanted = index.neighbors(of: center)
        if let expanded { wanted.insert(String(expanded.prefix(7))) }
        var pages = previous?.pages.filter { wanted.contains($0.key) } ?? [:]
        let missing = wanted.subtracting(pages.keys)
        let starts = missing.compactMap { Dates.sql.date(from: $0 + "-01T00:00:00") }
        let raw = try events(months: starts, filter: filter, library: library, media: media)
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
        return TimelineWindow(index: index, pages: pages, center: center, anchor: anchor, version: version)
    }
}
