import Foundation

/// A timeline of what was known at a given cutoff. Links are explicit, and
/// topic matches group observations without making them owner assertions.
struct ProjectTimeline {
    typealias Relation = SessionReadings.Relation

    struct Step: Identifiable {
        let id: String
        let date: Date?
        let label, detail: String
        let change: SessionReadings.Change?
        let fact: InsightFact?
        private(set) var isLink = false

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

        init(_ edge: Relation, label: String, title: String) {
            id = "link/" + edge.id
            date = edge.date
            self.label = label
            detail = edge.reason
            fact = nil
            isLink = true
            change = .init(id: id, topic: edge.source, kind: edge.kind, title: title, summary: edge.reason,
                           date: edge.date, reviewed: false, refs: edge.refs)
        }

        static func earlier(_ a: Step, _ b: Step) -> Bool {
            (a.date ?? .distantPast, a.id) < (b.date ?? .distantPast, b.id)
        }

        func matches(_ term: String) -> Bool {
            if let fact {
                return [fact.name, fact.state, fact.summary, fact.focus, fact.context, fact.pending,
                        fact.completedStep ?? ""].contains { $0.localizedStandardContains(term) } ||
                    fact.links.contains { $0.title.localizedStandardContains(term) }
            }
            guard let change else { return false }
            if let path = change.path, path.background.localizedStandardContains(term)
                || path.next.localizedStandardContains(term) { return true }
            return label.localizedStandardContains(term) || change.title.localizedStandardContains(term) ||
                change.summary.localizedStandardContains(term) ||
                change.refs.contains { $0.quote.localizedStandardContains(term) }
        }
    }

    struct Link: Identifiable {
        let label, title: String
        let destination: String?
        let stepID: String
        let date: Date
        var id: String { label + "/" + (destination ?? title) }
    }

    struct Lane: Identifiable {
        let id, title: String
        let kind: Perspective?
        var steps: [Step]
        var entry: MemoryEntry?
        var hasPath = false
        var parents: [String] = []
        var relations: [String] = []
        var supports = false
        var children: [String] = []
        var links: [Link] = []
        var aliases: [String] = []
        var levels = 1
        var descendants = 0
        var firstDate: Date { steps.first?.date ?? .distantPast }
        var isTopic: Bool { kind == nil }
        var isClue: Bool { entry == nil && kind != nil }
        var goalTitle: String? {
            guard isClue && kind == .goal else { return nil }
            let goal = steps.last { $0.change?.kind == "goal" && $0.change?.path?.stage == "目标" }
                ?? steps.last { $0.change?.kind == "goal" }
            guard let text = goal?.change else { return nil }
            return text.title == title ? text.summary : text.title
        }

        func matchesName(_ term: String) -> Bool {
            title.localizedStandardContains(term) || aliases.contains { $0.localizedStandardContains(term) }
        }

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
        // Only a collapsed strip rolls up descendants. The actual record and
        // its overview still describe this lane's own events.
        var origins: [String: String] = [:]
        var id: String { lane.id }
    }

    private(set) var lanes = [String: Lane]()
    private(set) var roots = [String]()
    private(set) var featured = [String]()
    private(set) var more = [String]()
    private(set) var isolated = [String]()
    private(set) var automaticGroups = Set<String>()
    private var overview = [String: Row]()
    private(set) var count = 0
    private(set) var saved = 0
    private(set) var reviews = [String: [ProjectResolution.Review]]()
    let cutoff: Date?

    init(entries: [MemoryEntry], snapshot: SessionReadings.Snapshot, interval: DateInterval?,
         decisions: [ProjectResolution.Decision] = []) {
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

        let available = decisions.filter { $0.savedAt < (interval?.end ?? .distantFuture) }
        addClues(snapshot, interval: interval, decisions: available)
        reviews = ProjectResolution.apply(to: &lanes, decisions: available)
        var observations = Set<String>()
        for lane in lanes.values where !lane.isTopic { observations.formUnion(lane.steps.lazy.map(\.id)) }
        count = observations.count
        let ids = Array(lanes.keys)
        for id in ids {
            guard let lane = lanes[id], !lane.children.isEmpty else { continue }
            if lane.entry == nil { automaticGroups.insert(id) }
            let sorted = lane.children.sorted(by: earlier)
            lanes[id]?.children = sorted
        }
        arrange(ids.filter { lanes[$0]?.parents.isEmpty == true })
        // The pointer and ruler update independently of this immutable snapshot.
        // Roll up the visible groups once, without retaining a second full graph.
        for id in featured where automaticGroups.contains(id) {
            if let lane = lanes[id] { overview[id] = folded(lane, depth: 0) }
        }
    }

    private mutating func arrange(_ top: [String]) {
        // Distinct days are for ordering only. A long single conversation
        // shouldn't displace a sustained project or imply more responsibility.
        let calendar = MemoryLens.calendar
        var days = [String: Int]()
        var latest = [String: Date]()
        func measure(_ id: String, into dates: inout Set<Date>) {
            guard let lane = lanes[id] else { return }
            for child in lane.children {
                measure(child, into: &dates)
                guard let subtree = lanes[child] else { continue }
                let levels = max(lanes[id]?.levels ?? 1, subtree.levels + 1)
                lanes[id]?.levels = levels
                lanes[id]?.descendants += 1 + subtree.descendants
            }
            for step in lane.steps {
                if let date = step.date { dates.insert(calendar.startOfDay(for: date)) }
            }
        }
        for id in top {
            var dates = Set<Date>()
            measure(id, into: &dates)
            days[id] = dates.count
            latest[id] = dates.max()
        }
        let manual = top.filter { lanes[$0]?.entry != nil }.sorted(by: earlier)
        let automatic = top.filter { lanes[$0]?.entry == nil }.sorted { a, b in
            if days[a] != days[b] { return days[a, default: 0] > days[b, default: 0] }
            if latest[a] != latest[b] { return (latest[a] ?? .distantPast) > (latest[b] ?? .distantPast) }
            return earlier(a, b)
        }
        roots = manual + automatic
        let initialCount = 12
        if automatic.count <= initialCount {
            featured = roots
        } else {
            let sustained = automatic.prefix { days[$0, default: 0] > 1 }.count
            let shown = sustained == 0 ? initialCount : min(initialCount, sustained)
            featured = manual + automatic.prefix(shown)
            more = Array(automatic.prefix(sustained).dropFirst(shown))
            isolated = Array(automatic.dropFirst(max(shown, sustained)))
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

    private mutating func addClues(_ snapshot: SessionReadings.Snapshot, interval: DateInterval?,
                                   decisions: [ProjectResolution.Decision]) {
        let edges = snapshot.relations.filter { edge in
            if let cutoff, edge.date >= cutoff { return false }
            return edge.refs.map(\.date).max() == edge.date &&
                ["alias", "partOf", "serves"].contains(edge.kind)
        }.sorted {
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            return ($0.date, $0.id) > ($1.date, $1.id)
        }
        let blocked = ProjectResolution.blockedAliases(
            snapshot.perspectives.filter { $0.date < (interval?.end ?? .distantFuture) },
            edges: edges, decisions: decisions)
        let names = ProjectNames(edges, blocked: blocked)
        var byTopic = [String: Set<String>]()
        for reviewed in [false, true] {
            for kind in [Perspective.goal, .project] {
                let tracks = snapshot.directory.tracks(for: kind.rawValue, reviewedOnly: reviewed, in: interval,
                                                       query: "", newestFirst: false)
                for track in tracks {
                    let name = names.resolve(track.label, kind: kind)
                    let topic = reviewed ? "change/" + track.id : "view/" + name.key
                    let id = kind.rawValue + "/" + topic
                    var lane = lanes[id] ?? Lane(id: id, title: reviewed ? track.label : name.title, kind: kind, steps: [])
                    if !reviewed && lane.title != track.label { lane.aliases.append(track.label) }
                    lane.steps += track.steps.reversed().map(Step.init)
                    lane.hasPath = lane.hasPath || track.steps.contains { $0.path != nil }
                    lanes[id] = lane
                    byTopic[topic, default: []].insert(id)
                }
            }
        }
        for edge in edges { connect(edge, names: names) }
        addDecisions(snapshot.directory.projectDecisions)
        for id in Array(lanes.keys) where lanes[id]?.entry == nil && (lanes[id]?.steps.count ?? 0) > 1 {
            lanes[id]?.steps.sort(by: Step.earlier)
        }
        // A matching name gives an unlinked goal and project a shared heading.
        // It never creates a parent or support edge between the two.
        for (topic, members) in byTopic where members.count > 1 {
            let ids = members.sorted()
            guard ids.allSatisfy({ lanes[$0]?.links.isEmpty == true }) else { continue }
            guard let first = ids.first.flatMap({ lanes[$0] }) else { continue }
            var seen = Set<String>()
            let events = ids.compactMap { lanes[$0] }.flatMap(\.steps).filter { seen.insert($0.id).inserted }
                .sorted(by: Step.earlier)
            lanes[topic] = Lane(id: topic, title: first.title, kind: nil, steps: events,
                                hasPath: ids.contains { lanes[$0]?.hasPath == true }, children: ids)
            for id in ids { lanes[id]?.parents = [topic] }
        }
    }

    /// A name alone must not attach a decision to an unrelated project. An
    /// existing path takes priority. A shared quote can attach it to a relation.
    private mutating func addDecisions(_ rows: [SessionReadings.Change]) {
        guard !rows.isEmpty else { return }
        var sources = [String: Set<String>]()
        for lane in lanes.values where lane.kind == .project && lane.entry == nil {
            for step in lane.steps {
                for ref in step.change?.refs ?? [] { sources[ref.id, default: []].insert(lane.id) }
            }
        }
        for row in rows where row.date < (cutoff ?? .distantFuture) {
            guard let first = row.refs.first else { continue }
            let name = row.topic.hasSuffix("项目") ? String(row.topic.dropLast(2)) : row.topic
            let matching = Set(row.refs.flatMap { sources[$0.id] ?? [] }).filter {
                lanes[$0]?.title == name || lanes[$0]?.title == row.topic
            }
            guard matching.count <= 1 else { continue }
            let key = matching.first ?? "project/decision/" + Library.hash(first.originalID + "\n" + name)
            if lanes[key]?.hasPath == true { continue }
            if lanes[key] == nil { lanes[key] = Lane(id: key, title: name, kind: .project, steps: []) }
            lanes[key]?.steps.append(Step(row))
        }
    }

    private mutating func endpoint(_ name: ProjectNames.Name, kind: Perspective) -> String {
        let id = kind.rawValue + "/view/" + name.key
        if lanes[id] == nil { lanes[id] = Lane(id: id, title: name.title, kind: kind, steps: []) }
        return id
    }

    private func reaches(_ target: String, from root: String) -> Bool {
        var pending = [root], visited = Set<String>()
        while let id = pending.popLast() {
            if id == target { return true }
            if visited.insert(id).inserted { pending += lanes[id]?.parents ?? [] }
        }
        return false
    }

    private mutating func connect(_ edge: Relation, names: ProjectNames) {
        let targetKind: Perspective = edge.kind == "serves" ? .goal : .project
        let from = names.resolve(edge.source, kind: .project)
        let to = names.resolve(edge.target, kind: targetKind)
        guard !from.key.isEmpty, !to.key.isEmpty, edge.kind != "partOf" || from.key != to.key else { return }
        let a = endpoint(from, kind: .project), b = endpoint(to, kind: targetKind)
        let alias = edge.kind == "alias", support = edge.kind == "serves"
        let blocked = alias ? a != b : reaches(a, from: b)
        let label = blocked ? "关系待核对" : alias ? "别名" : support ? "支持目标" : "上级项目"
        let reverse = blocked ? label : support ? "支持项目" : "子项目"
        let verb = alias ? " 又称 " : support ? " 支持 " : " 属于 "
        let title: String
        if blocked { title = edge.source + " 与 " + edge.target }
        else if support && from.key == to.key { title = edge.source + " 项目支持同名目标" }
        else { title = edge.source + verb + edge.target }
        let step = Step(edge, label: label, title: title)
        func record(_ id: String, _ role: String, _ title: String, destination: String?) {
            let link = Link(label: role, title: title, destination: destination, stepID: step.id, date: edge.date)
            lanes[id]?.steps.append(step)
            if lanes[id]?.links.contains(where: { $0.id == link.id }) == false {
                lanes[id]?.links.append(link)
                lanes[id]?.relations.append(role + " " + title)
            }
        }
        if a == b {
            if lanes[a]?.aliases.contains(edge.source) == false { lanes[a]?.aliases.append(edge.source) }
            record(a, label, edge.source, destination: nil)
            return
        }
        record(a, label, lanes[b]?.title ?? edge.target, destination: b)
        record(b, reverse, lanes[a]?.title ?? edge.source, destination: a)
        guard !blocked, lanes[a]?.parents.contains(b) == false else { return }
        // Process partOf ahead of serves. Other parents remain navigable in both dossiers.
        if lanes[a]?.parents.isEmpty == true {
            lanes[b]?.children.append(a)
            lanes[a]?.supports = support
        }
        lanes[a]?.parents.append(b)
    }

    private func folded(_ lane: Lane, depth: Int) -> Row {
        var result = lane
        var seen = Set(lane.steps.map(\.id)), origins = [String: String]()
        var pending = lane.children
        while let id = pending.popLast(), let child = lanes[id] {
            pending += child.children
            for step in child.steps where seen.insert(step.id).inserted {
                result.steps.append(step)
                origins[step.id] = id
            }
        }
        result.steps.sort(by: Step.earlier)
        return Row(lane: result, depth: depth, expandable: true, origins: origins)
    }

    func rows(collapsed: Set<String>, query: String, roots subset: [String]? = nil) -> [Row] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = [Row]()
        func append(_ id: String, depth: Int, matched: Bool) {
            guard let lane = lanes[id] else { return }
            if term.isEmpty && collapsed.contains(id) && automaticGroups.contains(id) {
                result.append(overview[id] ?? folded(lane, depth: depth))
                return
            }
            let matches = matched || lane.matchesName(term) ||
                lane.steps.contains { $0.matches(term) }
            let start = result.count
            result.append(Row(lane: lane, depth: depth, expandable: !lane.children.isEmpty))
            if !term.isEmpty || !collapsed.contains(id) {
                for child in lane.children { append(child, depth: depth + 1, matched: matches) }
            }
            if !matches && result.count == start + 1 { result.removeLast() }
        }
        for id in subset ?? roots { append(id, depth: 0, matched: term.isEmpty) }
        return result
    }
}

/// A directed alias resolves only when its destination is unambiguous and acyclic.
/// Goal names are normalized independently so a project rename cannot move a goal.
struct ProjectNames {
    struct Name {
        let key, title: String
    }

    private var names = [String: Name]()

    static func key(_ value: String) -> String { name(value).key }

    private static func name(_ value: String) -> Name {
        var title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = ["项目 · ", "目标 · "].first(where: title.hasPrefix) {
            title = String(title.dropFirst(prefix.count))
        }
        let key = title.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined()
        return Name(key: key, title: title)
    }

    init(_ edges: [ProjectTimeline.Relation], blocked: Set<String>) {
        var targets = [String: Set<String>]()
        var labels = [String: Name]()
        let veto = Set(blocked.map { Self.name($0).key })
        for edge in edges where edge.kind == "alias" {
            let from = Self.name(edge.source), to = Self.name(edge.target)
            guard !from.key.isEmpty, !to.key.isEmpty, !veto.contains(from.key), !veto.contains(to.key) else { continue }
            if labels[to.key] == nil { labels[to.key] = to }
            if from.key != to.key { targets[from.key, default: []].insert(to.key) }
        }
        for source in targets.keys {
            var cursor = source, seen = Set<String>()
            while let choices = targets[cursor], choices.count == 1, let next = choices.first,
                  seen.insert(cursor).inserted { cursor = next }
            if !seen.contains(cursor) { names[source] = labels[cursor] }
        }
        for (key, label) in labels where names[key] == nil { names[key] = label }
    }

    func resolve(_ title: String, kind: Perspective) -> Name {
        let raw = Self.name(title)
        return kind == .project ? names[raw.key] ?? raw : raw
    }
}
