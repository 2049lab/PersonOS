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
    private let evidence: ProfileEvidence
    let activity: TimelineSeries
    let projectDecisions: [Change]

    init(perspectives: [Change], changes: [Change], sessions: [SessionReadings.Session] = []) {
        // History can survive disabling automatic L3. Restrict candidates to
        // the two lanes that the projection withdraws with that permission.
        let automatic = changes.filter { !$0.reviewed && $0.id.hasPrefix("ai-") }
        projectDecisions = automatic.filter(Self.explicitProjectChoice)
        let paths = perspectives.filter { $0.path != nil && $0.id.hasPrefix("path-") }
        evidence = ProfileEvidence(events: automatic + paths, sessions: sessions)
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
        activity = TimelineSeries(kind: .activity, times: (observed + views + projectDecisions).map { $0.date.timeIntervalSince1970 })
    }

    /// Navigation only. A cited change does not establish a project milestone or authorize Agent access.
    private static func explicitProjectChoice(_ row: Change) -> Bool {
        guard row.path == nil, ["决定", "修正"].contains(row.kind), let first = row.refs.first,
              row.refs.map(\.date).max() == row.date, row.refs.allSatisfy({
                  $0.role == "user" && $0.item == first.item && $0.sessionID == first.sessionID &&
                  $0.originalID == first.originalID && $0.version == first.version
              }) else { return false }
        let name = row.topic.hasSuffix("项目") ? String(row.topic.dropLast(2)) : row.topic
        guard (2...24).contains(name.count), !["这个","我的","当前","一个","我们","相关","测试"].contains(name) else { return false }
        let quotes = row.refs.map(\.quote)
        guard !quotes.contains(where: {
            $0.range(of: "如果|假设|假如|举例|示例|例如|转述|他说|她说|代写|扮演|是否|还没|尚未|没有决定|[?？]", options: .regularExpression) != nil
        }) else { return false }
        // Require an explicit first-person decision and a literal project description in its own evidence.
        return quotes.contains { $0.range(of: #"我(?:已经|已|今天|最终|现在)?决定"#, options: .regularExpression) != nil } &&
            quotes.contains { quote in
                let text = quote.replacingOccurrences(of: "「", with: "").replacingOccurrences(of: "」", with: "")
                return text.contains(name + "项目") ||
                    (text.contains("我负责的" + name) && text.contains("项目"))
            }
    }

    func profiles(before end: Date?, query: String) -> [ProfileEvidence.Candidate] {
        evidence.candidates(before: end, query: query)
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
