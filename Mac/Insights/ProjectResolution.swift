import Foundation

/// An owner decision binds two exact session contributions, never a display name.
/// See docs/project-resolution.md. Only Decision can leave the current snapshot.
enum ProjectResolution {
    typealias Change = SessionReadings.Change
    typealias Reference = SessionReadings.Reference
    typealias Lane = ProjectTimeline.Lane

    enum Action: String, Codable, Sendable {
        case confirm, reject, split, undo

        var title: String {
            switch self {
            case .confirm: "确认同一项目"
            case .reject: "不是同一项目"
            case .split: "拆分记录"
            case .undo: "撤回上次操作"
            }
        }
    }

    struct Decision: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let left, right: String
        let action: Action
        let savedAt: Date
        let previous: UUID?

        var pair: String { key(left, right) }
    }

    /// Use the owner's private Insights directory, separate from Memory.json.
    /// Reopen on save to reject stale edits from another window.
    @MainActor static func journal(appending decision: Decision? = nil,
                                   expected: [Decision] = []) throws -> [Decision] {
        let file = POInsightFile<[Decision]>("ProjectDecisions.json", empty: [])
        if let error = file.readFailure { throw LocalFailure(error) }
        guard let decision else { return file.value }
        guard expected == file.value else { throw LocalFailure("项目核对记录已更新，请重新打开。") }
        guard file.save(expected + [decision]) else { throw LocalFailure(file.issue ?? "无法保存项目核对记录。") }
        return file.value
    }

    struct Side {
        let title, fingerprint: String
        let refs: [Reference]
        let periods: Set<String>

        var session: String { refs[0].sessionID }

        init?(_ rows: [Change]) {
            guard let first = rows.first, let origin = first.refs.first else { return nil }
            let evidence = rows.flatMap(\.refs)
            guard rows.allSatisfy({ $0.kind == "project" && $0.path != nil && !$0.reviewed &&
                $0.refs.map(\.date).max() == $0.date && $0.topic == first.topic }),
                  evidence.allSatisfy({ $0.role == "user" && !$0.quote.isEmpty &&
                      $0.sessionID == origin.sessionID && $0.item == origin.item && $0.version == origin.version })
            else { return nil }
            title = first.topic
            refs = evidence.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            periods = Set(evidence.flatMap(periodsIn))
            // Length prefixes keep untrusted field boundaries distinct. A new
            // native version or changed quote cannot inherit the old decision.
            let parts = [first.topic, origin.item, String(origin.version), origin.sessionID]
                + rows.map(\.id).sorted() + refs.flatMap { [$0.id, $0.originalID, $0.pointer ?? "", $0.quote] }
            fingerprint = Library.hash(parts.map { "\($0.utf8.count):" + $0 }.joined())
        }
    }

    struct Review: Identifiable {
        let left, right: Side
        let first, second: Reference
        let object: String?
        let history: [Decision]
        var id: String { key(left.fingerprint, right.fingerprint) }
        var active: Decision? { current(history) }

        var actions: [Action] {
            switch active?.action {
            case .confirm: [.split, .undo]
            case .reject, .split: [.undo]
            default: object == nil ? [.split] : [.confirm, .reject]
            }
        }

        func decision(_ action: Action, at date: Date = Date()) throws -> Decision {
            guard actions.contains(action), left.refs.allSatisfy({ $0.date <= date }),
                  right.refs.allSatisfy({ $0.date <= date }),
                  history.last.map({ $0.savedAt <= date }) ?? true else {
                throw LocalFailure("记录已变化，请重新核对。")
            }
            return Decision(id: UUID(), left: left.fingerprint, right: right.fingerprint,
                            action: action, savedAt: date, previous: active?.id)
        }
    }

    private static func key(_ a: String, _ b: String) -> String { a < b ? a + b : b + a }

    private static func current(_ history: [Decision]) -> Decision? {
        var stack = [Decision]()
        for record in history where record.previous == stack.last?.id {
            if record.action == .undo { _ = stack.popLast() }
            else { stack.append(record) }
        }
        return stack.last
    }

    private static let period = try! NSRegularExpression(
        pattern: #"(?:19|20)\d{2}(?:年(?:\d{1,2}月(?:\d{1,2}[日号])?)?|[-/]\d{1,2}(?:[-/]\d{1,2})?)?|\d{1,2}月(?:\d{1,2}[日号])?|[Qq][1-4]|第[一二三四]季度|(?:今|明|去)年|[上本下这](?:周|月|季度)"#)
    private static let named = try! NSRegularExpression(
        pattern: #"[《「“"]([^》」”"\n]{4,36})[》」”"]|\b([A-Za-z]{3,16}[-_]\d{2,8})\b"#)
    private static let distinction = try! NSRegularExpression(
        pattern: #"同名不同|不同项目|另一个项目|并非同一|不是同一|子项目|隶属|分属|分别属于|separate projects?|subproject"#,
        options: [.caseInsensitive])

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            let index = (1..<match.numberOfRanges).first { match.range(at: $0).location != NSNotFound } ?? 0
            return Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }

    private static func periodsIn(_ ref: Reference) -> [String] {
        matches(period, ref.quote).map { value in
            if value.first?.isNumber == true && value.prefix(4).allSatisfy(\.isNumber) { return value }
            let calendar = MemoryLens.calendar
            let unit: Calendar.Component = value.hasSuffix("周") ? .weekOfYear :
                ["上月", "本月", "下月", "这月"].contains(value) ? .month :
                ["上季度", "本季度", "下季度", "这季度"].contains(value) ? .quarter : .year
            let start = calendar.dateInterval(of: unit, for: ref.date)?.start ?? ref.date
            return value + "/" + String(start.timeIntervalSince1970)
        }
    }

    private static func splitBySession(_ rows: [Change]) -> [Side] {
        Dictionary(grouping: rows, by: { $0.refs.first?.sessionID ?? "" }).values
            .compactMap(Side.init).sorted { ($0.refs[0].date, $0.fingerprint) < ($1.refs[0].date, $1.fingerprint) }
    }

    private static func incompatible(_ sides: [Side]) -> Bool {
        if Set(sides.map(\.periods)).count > 1 { return true }
        if sides.contains(where: { side in side.refs.contains { !matches(distinction, $0.quote).isEmpty } }) {
            return true
        }
        guard sides.count > 1 else { return false }
        var shared: Set<String>?
        for side in sides {
            let objects = Set(side.refs.flatMap { matches(named, $0.quote) })
            guard !objects.isEmpty else { continue }
            shared = shared?.intersection(objects) ?? objects
            if shared?.isEmpty == true { return true }
        }
        return false
    }

    /// Explicit contrary evidence and live rejections also veto alias chains.
    static func blockedAliases(_ rows: [Change], edges: [SessionReadings.Relation], decisions: [Decision]) -> Set<String> {
        let aliases = edges.filter { $0.kind == "alias" }
        guard !aliases.isEmpty else { return [] }
        var graph = [String: Set<String>]()
        for edge in aliases {
            let a = ProjectNames.key(edge.source), b = ProjectNames.key(edge.target)
            graph[a, default: []].insert(b)
            graph[b, default: []].insert(a)
        }
        let relevant = Dictionary(grouping: rows.filter {
            $0.kind == "project" && $0.path != nil && graph[ProjectNames.key($0.topic)] != nil
        }, by: { ProjectNames.key($0.topic) }).mapValues(splitBySession)
        let keys = Dictionary(grouping: relevant.values.flatMap { $0 }, by: \.fingerprint)
        var blocked = Set<String>()
        for history in Dictionary(grouping: decisions, by: \.pair).values {
            guard let active = current(history), active.action != .confirm,
                  let a = keys[active.left]?.first, let b = keys[active.right]?.first else { continue }
            blocked.formUnion([ProjectNames.key(a.title), ProjectNames.key(b.title)])
        }
        var family = [String: Set<String>]()
        for edge in edges where edge.kind == "partOf" {
            family[ProjectNames.key(edge.source), default: []].insert(ProjectNames.key(edge.target))
        }
        // A → B → C can otherwise erase the parent relationship A → C.
        var unseen = Set(graph.keys)
        while let root = unseen.popFirst() {
            var component: Set<String> = [root], pending = [root]
            while let id = pending.popLast() {
                for next in graph[id] ?? [] where unseen.remove(next) != nil {
                    component.insert(next)
                    pending.append(next)
                }
            }
            if !component.isDisjoint(with: blocked) ||
                component.contains(where: { family[$0]?.isDisjoint(with: component) == false }) ||
                incompatible(component.flatMap { relevant[$0] ?? [] }) {
                blocked.formUnion(component)
            }
        }
        return blocked
    }

    /// Only independent project lanes participate. An accepted pair is terminal,
    /// so it cannot silently pull a third project into the new history.
    static func apply(to lanes: inout [String: Lane], decisions: [Decision]) -> [String: [Review]] {
        let history = Dictionary(grouping: decisions, by: \.pair)
        let anchors = Set(history.values.compactMap { current($0) }.filter { $0.action == .split }.map(\.left))
        var reviews = [String: [Review]]()
        var index = [String: [(String, Side, Reference)]]()
        for lane in lanes.values where lane.entry == nil && lane.kind == .project && lane.hasPath &&
            lane.parents.isEmpty && lane.children.isEmpty && lane.links.allSatisfy({ $0.label == "关系待核对" }) {
            let rows = lane.steps.filter { !$0.isLink }.compactMap(\.change)
            guard rows.allSatisfy({ $0.path != nil }) else { continue }
            // Most single observations have no literal named object. Avoid
            // hashing them when the time cursor moves.
            if rows.count == 1, let row = rows.first, !row.refs.contains(where: {
                named.firstMatch(in: $0.quote, range: NSRange($0.quote.startIndex..., in: $0.quote)) != nil
            }) { continue }
            var sides = splitBySession(rows)
            if let anchor = sides.firstIndex(where: { anchors.contains($0.fingerprint) }) {
                sides.swapAt(0, anchor)
            }
            guard let first = sides.first, sides.reduce(0, { $0 + $1.refs.count }) ==
                    rows.reduce(0, { $0 + $1.refs.count }) else { continue }
            if sides.count > 1 {
                guard lane.links.isEmpty else { continue }
                let distinct = incompatible(sides)
                for side in sides.dropFirst() {
                    let pair = key(first.fingerprint, side.fingerprint)
                    let review = Review(left: first, right: side, first: first.refs[0], second: side.refs[0],
                                        object: nil, history: history[pair] ?? [])
                    let isolated = distinct || review.active?.action == .split
                    if isolated {
                        let id = lane.id + "/session/" + side.fingerprint
                        let steps = lane.steps.filter { $0.change?.refs.first?.sessionID == side.session }
                        lanes[lane.id]?.steps.removeAll { $0.change?.refs.first?.sessionID == side.session }
                        lanes[id] = Lane(id: id, title: lane.title + " · " + Dates.day(side.refs[0].date),
                                         kind: .project, steps: steps, hasPath: true)
                        if !distinct { reviews[id, default: []].append(review) }
                    }
                    if !distinct { reviews[lane.id, default: []].append(review) }
                }
                continue
            }
            var seen = Set<String>()
            guard !incompatible(sides) else { continue }
            for ref in first.refs {
                for object in matches(named, ref.quote) where seen.insert(object).inserted {
                    index[object, default: []].append((lane.id, first, ref))
                }
            }
        }
        var seen = Set<String>()
        var pairs = [(String, String, Review)]()
        let known = Set(decisions.flatMap { [$0.left, $0.right] })
        for object in index.keys.sorted() {
            guard let group = index[object], group.count > 1 else { continue }
            // Common labels offer weak evidence. A newly popular term must
            // not erase a previously reviewed pair.
            let common = group.count > 8
            let sorted = group.filter { !common || known.contains($0.1.fingerprint) }.sorted { $0.0 < $1.0 }
            for (i, (a, left, first)) in sorted.enumerated() {
                for (b, right, second) in sorted.dropFirst(i + 1) {
                    let pair = key(left.fingerprint, right.fingerprint)
                    guard (!common || history[pair] != nil), left.session != right.session, first.originalID != second.originalID,
                          first.item != second.item, first.date != second.date || first.quote != second.quote,
                          left.periods == right.periods, seen.insert(pair).inserted else { continue }
                    let item = Review(left: left, right: right, first: first, second: second,
                                      object: object, history: history[pair] ?? [])
                    // Keep a live veto reversible if a new alias points at
                    // this pair. Never offer a new join across a pending link.
                    if lanes[a]?.links.isEmpty == false || lanes[b]?.links.isEmpty == false {
                        guard item.active?.action == .reject || item.active?.action == .split else { continue }
                    }
                    pairs.append((a, b, item))
                }
            }
        }
        var joined = Set<String>()
        for (a, b, item) in pairs where item.active?.action == .confirm {
            guard !joined.contains(a), !joined.contains(b), let other = lanes.removeValue(forKey: b) else { continue }
            joined.formUnion([a, b])
            lanes[a]?.aliases.append(other.title)
            lanes[a]?.steps.append(contentsOf: other.steps)
            lanes[a]?.steps.sort(by: ProjectTimeline.Step.earlier)
            reviews[a] = [item]
        }
        for (a, b, item) in pairs where !joined.contains(a) && !joined.contains(b) {
            reviews[a, default: []].append(item)
            reviews[b, default: []].append(item)
        }
        return reviews
    }
}
