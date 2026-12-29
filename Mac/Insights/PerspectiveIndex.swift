import Foundation

/// Built once per authorized snapshot on the reading queue. Moving the cursor
/// slices the existing histories, without grouping or copying individual changes.
struct PerspectiveIndex: Sendable {
    typealias Change = SessionReadings.Change

    struct Track: Identifiable, Sendable {
        let id, label: String
        let steps: ArraySlice<Change>

        init(id: String, label: String, steps: [Change]) {
            self.init(id: id, label: label, slice: steps.sorted { ($0.date, $0.id) > ($1.date, $1.id) }[...])
        }

        private init(id: String, label: String, slice: ArraySlice<Change>) {
            self.id = id
            self.label = label
            steps = slice
        }

        /// Histories are newest first. The end is exclusive, including for search.
        func visible(in span: DateInterval?) -> ArraySlice<Change> {
            guard let span, let latest = steps.first, latest.date >= span.end else { return steps }
            var low = steps.startIndex, high = steps.endIndex
            while low < high {
                let mid = low + (high - low) / 2
                if steps[mid].date >= span.end { low = mid + 1 } else { high = mid }
            }
            return steps[low...]
        }

        func restricted(to span: DateInterval?, matching term: String) -> Track? {
            let subset = visible(in: span)
            guard !subset.isEmpty, term.isEmpty || id.localizedStandardContains(term) ||
                    subset.contains(where: { $0.title.localizedStandardContains(term) ||
                        $0.summary.localizedStandardContains(term) }) else { return nil }
            return Track(id: id, label: label, slice: subset)
        }

        /// Include one earlier observation as a baseline when comparing a range.
        func path(in span: DateInterval?) -> ArraySlice<Change> {
            let known = visible(in: span)
            guard let span, !span.isSingleCalendarDay else { return known }
            let count = known.prefix { $0.date >= span.start }.count
            return known.prefix(count + 1)
        }

        static func grouped(_ changes: [Change]) -> [Track] {
            let prefixes = ["我的画像 · ", "画像 · ", "项目 · ", "目标 · "]
            return Dictionary(grouping: changes, by: \.topic).map { topic, rows in
                let label = prefixes.first(where: topic.hasPrefix).map { String(topic.dropFirst($0.count)) } ?? topic
                return Track(id: topic, label: label.isEmpty ? topic : label, steps: rows)
            }.sorted(by: newest)
        }

        static func newest(_ a: Track, _ b: Track) -> Bool {
            (a.steps.first?.date ?? .distantPast, a.id) > (b.steps.first?.date ?? .distantPast, b.id)
        }
    }

    private let suggested: [String: [Track]]
    private let reviewed: [String: [Track]]
    let activity: TimelineSeries

    init(perspectives: [Change], changes: [Change]) {
        let groups = Dictionary(grouping: perspectives, by: \.kind)
        suggested = groups.mapValues(Track.grouped)
        let kinds: [String: Set<String>] = [
            "profile": ["取舍", "反馈", "权衡", "要求", "收窄"],
            "project": ["方案", "分工", "委托", "决定", "叫停", "构想", "设想"],
            "goal": ["意向", "要求", "委托"]
        ]
        reviewed = kinds.mapValues { allowed in
            Track.grouped(changes.filter { $0.reviewed && allowed.contains($0.kind) })
        }
        let types = kinds["project", default: []].union(kinds["goal", default: []])
        let observed = changes.filter { $0.reviewed && types.contains($0.kind) }
        let views = perspectives.filter { $0.kind == "goal" || $0.kind == "project" }
        activity = TimelineSeries(kind: .activity, times: (observed + views).map { $0.date.timeIntervalSince1970 })
    }

    func tracks(for kind: String, reviewedOnly: Bool, in span: DateInterval?, query: String,
                newestFirst: Bool = true) -> [Track] {
        let source = (reviewedOnly ? reviewed : suggested)[kind] ?? []
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if span == nil && term.isEmpty { return source }
        let result = source.compactMap { $0.restricted(to: span, matching: term) }
        // A past revision can change the relative order of two topics.
        return span != nil && newestFirst ? result.sorted(by: Track.newest) : result
    }
}

extension DateInterval {
    var isSingleCalendarDay: Bool {
        MemoryLens.calendar.isDate(start, inSameDayAs: end.addingTimeInterval(-0.001))
    }
}
