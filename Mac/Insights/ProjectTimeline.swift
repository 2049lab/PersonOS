import Foundation

/// A timeline of what was known at a given cutoff. Links are explicit, and
/// topic matches group observations without making them owner assertions.
struct ProjectTimeline {
    struct Step: Identifiable {
        let id: String
        let date: Date?
        let label, detail: String
        let change: SessionReadings.Change?
        let fact: InsightFact?

        init(_ fact: InsightFact) {
            self.fact = fact
            id = fact.id.uuidString
            date = fact.savedAt
            label = fact.state
            detail = [fact.summary, fact.focus, fact.context].first { !$0.isEmpty } ?? fact.name
            change = nil
        }

        init(_ row: SessionReadings.Change) {
            id = row.id
            date = row.date
            label = row.path?.stage ?? (row.reviewed ? row.kind : row.title)
            detail = row.path != nil && !row.summary.isEmpty ? row.summary : row.title
            change = row
            fact = nil
        }

        var displayLabel: String {
            if let fact { return fact.displayState }
            if let change { return change.path?.displayStage ?? (change.reviewed ? change.displayKind : label) }
            return label
        }

        func matches(_ term: String) -> Bool {
            if let fact {
                return [fact.name, fact.state, fact.displayState, fact.summary, fact.focus, fact.context, fact.pending,
                        fact.completedStep ?? ""].contains { $0.localizedStandardContains(term) } ||
                    fact.links.contains { $0.title.localizedStandardContains(term) }
            }
            guard let change else { return false }
            if let path = change.path, path.background.localizedStandardContains(term)
                || path.next.localizedStandardContains(term) { return true }
            return label.localizedStandardContains(term) || displayLabel.localizedStandardContains(term) ||
                change.title.localizedStandardContains(term) ||
                change.summary.localizedStandardContains(term) ||
                change.refs.contains { $0.quote.localizedStandardContains(term) }
        }
    }

    struct Lane: Identifiable {
        let id, title: String
        let kind: Perspective?
        let steps: [Step]
        var entry: MemoryEntry?
        var hasPath = false
        var parents: [String] = []
        var relations: [String] = []
        var supports = false
        var children: [String] = []
        var firstDate: Date { steps.first?.date ?? .distantPast }
        var isTopic: Bool { kind == nil }
        var isClue: Bool { entry == nil && kind != nil }

        func matchingStep(_ query: String) -> Step? {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, !title.localizedStandardContains(term) else { return nil }
            return steps.last { $0.matches(term) }
        }
    }

    struct Row: Identifiable {
        let lane: Lane
        let depth: Int
        let expandable: Bool
        var id: String { lane.id }
    }

    private(set) var lanes = [String: Lane]()
    private(set) var roots = [String]()
    private(set) var count = 0
    private(set) var saved = 0
    let cutoff: Date?

    init(entries: [MemoryEntry], snapshot: SessionReadings.Snapshot, interval: DateInterval?) {
        cutoff = interval?.end
        let records = PersonalContext(entries, knownAt: interval?.end).entries.filter {
            $0.category == .project || $0.category == .goal
        }
        let visible = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for entry in records {
            let edges = (entry.latest.relations ?? []).filter { link in
                guard let target = visible[link.target], target.id != entry.id else { return false }
                return PersonalContext.accepts(link.kind, from: entry.category, to: target.category)
            }
            let links = edges.filter { $0.kind == .partOf } + edges.filter { $0.kind == .serves }
            let labels = links.compactMap { edge in visible[edge.target].map { edge.kind.label + " " + $0.latest.name } }
            let versions = entry.prior.reversed().map(Step.init) + [Step(entry.latest)]
            let id = entry.id.uuidString
            lanes[id] = Lane(id: id, title: entry.latest.name, kind: entry.category, steps: versions, entry: entry,
                             parents: links.map { $0.target.uuidString }, relations: labels,
                             supports: links.first?.kind == .serves)
        }
        saved = lanes.count
        // Pick one placement for a multi-parent node. The inspector lists every
        // valid relation. A support link gets its own visual treatment.
        for id in lanes.keys.sorted() {
            guard let parent = lanes[id]?.parents.first else { continue }
            var visited: Set<String> = [id]
            var current: String? = parent
            while let key = current, visited.insert(key).inserted { current = lanes[key]?.parents.first }
            if current == nil { lanes[parent]?.children.append(id) }
            else { lanes[id]?.parents = [] }
        }

        addClues(snapshot.directory, interval: interval)
        var observations = Set<String>()
        for lane in lanes.values where !lane.isTopic { observations.formUnion(lane.steps.lazy.map(\.id)) }
        count = observations.count
        let ids = Array(lanes.keys)
        for id in ids {
            guard let children = lanes[id]?.children, children.count > 1 else { continue }
            let sorted = children.sorted(by: earlier)
            lanes[id]?.children = sorted
        }
        // Count days once per visible history. Many turns on one day shouldn't
        // bury a project that has been developing across multiple sessions.
        let calendar = MemoryLens.calendar
        let top = ids.filter { lanes[$0]?.parents.isEmpty == true }
        var days = [String: Int]()
        for id in top {
            guard let lane = lanes[id], lane.hasPath, lane.steps.count > 1 else { continue }
            days[id] = Set(lane.steps.compactMap { $0.date.map(calendar.startOfDay(for:)) }).count
        }
        roots = top.sorted { a, b in
            if let left = days[a], let right = days[b], left != right { return left > right }
            return earlier(a, b)
        }
    }

    private func earlier(_ a: String, _ b: String) -> Bool {
        guard let left = lanes[a], let right = lanes[b] else { return a < b }
        func rank(_ lane: Lane) -> Int {
            if lane.entry != nil { return lane.kind == .goal ? 0 : 1 }
            guard lane.steps.count > 1 else { return 4 }
            return lane.hasPath ? 2 : 3
        }
        if rank(left) != rank(right) { return rank(left) < rank(right) }
        // Keep the order stable within each group as histories grow.
        if left.firstDate != right.firstDate { return left.firstDate < right.firstDate }
        return (left.title, a) < (right.title, b)
    }

    private mutating func addClues(_ index: PerspectiveIndex, interval: DateInterval?) {
        var byTopic = [String: [String]]()
        for reviewed in [false, true] {
            for kind in [Perspective.goal, .project] {
                let tracks = index.tracks(for: kind.rawValue, reviewedOnly: reviewed, in: interval,
                                          query: "", newestFirst: false)
                for track in tracks {
                    let topic = (reviewed ? "change/" : "view/") + track.id
                    let id = kind.rawValue + "/" + topic
                    let steps = track.steps.reversed().map(Step.init)
                    lanes[id] = Lane(id: id, title: track.label, kind: kind, steps: steps,
                                     hasPath: track.steps.contains { $0.path != nil })
                    byTopic[topic, default: []].append(id)
                }
            }
        }
        for (topic, ids) in byTopic where ids.count > 1 {
            guard let first = ids.first.flatMap({ lanes[$0] }) else { continue }
            var seen = Set<String>()
            let events = ids.compactMap { lanes[$0] }.flatMap(\.steps).filter { seen.insert($0.id).inserted }
                .sorted { ($0.date ?? .distantPast, $0.id) < ($1.date ?? .distantPast, $1.id) }
            lanes[topic] = Lane(id: topic, title: first.title, kind: nil, steps: events,
                                hasPath: ids.contains { lanes[$0]?.hasPath == true }, children: ids)
            for id in ids { lanes[id]?.parents = [topic] }
        }
    }

    func rows(collapsed: Set<String>, query: String) -> [Row] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = [Row]()
        func append(_ id: String, depth: Int, matched: Bool) {
            guard let lane = lanes[id] else { return }
            let matches = matched || lane.title.localizedStandardContains(term) ||
                lane.steps.contains { $0.matches(term) }
            let start = result.count
            result.append(Row(lane: lane, depth: depth, expandable: !lane.children.isEmpty))
            if !term.isEmpty || !collapsed.contains(id) {
                for child in lane.children { append(child, depth: depth + 1, matched: matches) }
            }
            if !matches && result.count == start + 1 { result.removeLast() }
        }
        for id in roots { append(id, depth: 0, matched: term.isEmpty) }
        return result
    }
}
