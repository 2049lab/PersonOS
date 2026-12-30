import Foundation

/// A disposable index over a single authorized reading. Shared citations
/// establish co-occurrence only, never a derivation or a transitive link.
struct SessionFlowEvidence: Sendable {
    typealias Reference = SessionReadings.Reference

    enum Layer: String, CaseIterable, Sendable {
        case change, profile, project, goal, relation, method

        var title: String {
            switch self {
            case .change: "变化"
            case .profile: "画像线索"
            case .project: "项目"
            case .goal: "目标"
            case .relation: "关系"
            case .method: "研究方法"
            }
        }
    }

    struct Group: Identifiable, Sendable {
        let layer: Layer
        let rows: [Row]
        var id: String { layer.rawValue }
        var title: String { layer.title }
    }

    struct Row: Identifiable, Hashable, Sendable {
        fileprivate let snapshotID: UUID
        let id: String
        let layer: Layer
        let title, topic, detail: String
        fileprivate(set) var stage = "", background = "", next = ""
        fileprivate(set) var steps = [String](), checks = [String]()
        let date: Date
        fileprivate(set) var reviewed = false
        fileprivate(set) var refs: [Reference]
    }

    private struct Source {
        let original, item: String
        let version: Int
        let first, last: Date

        init?(_ session: SessionReadings.Session) {
            guard !session.id.isEmpty, !session.originalID.isEmpty, let firstRef = session.refs.first,
                  !firstRef.item.isEmpty, session.refs.allSatisfy({
                      $0.sessionID == session.id && $0.originalID == session.originalID &&
                      $0.item == firstRef.item && $0.version == firstRef.version
                  }) else { return nil }
            original = session.originalID
            item = firstRef.item
            version = firstRef.version
            // Historical citations use the original second, without fractions.
            first = Date(timeIntervalSince1970: floor(session.first.timeIntervalSince1970))
            last = session.end
        }

        func contains(_ ref: Reference) -> Bool {
            ref.originalID == original && ref.item == item && ref.version == version &&
                first <= ref.date && ref.date <= last
        }
    }

    private struct Passage: Hashable, Sendable {
        let session, original, item: String
        let version: Int
        let date: Date
        let text: Data

        init?(_ ref: Reference) {
            guard ref.role == "user", ref.label.first == "U", let number = Int(ref.label.dropFirst()), number > 0,
                  ref.label == "U" + String(number), ref.pointer?.isEmpty != true,
                  !ref.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ref.quote != "此处仅保留引用位置。" else { return nil }
            session = ref.sessionID
            original = ref.originalID
            item = ref.item
            version = ref.version
            date = ref.date
            text = Data(ref.quote.utf8)
        }
    }

    let snapshotID: UUID
    private let byOriginal: [String: [Group]]
    private let citations: [Passage: [(Reference, Row)]]

    init(snapshot: SessionReadings.Snapshot) {
        let id = snapshot.id
        snapshotID = id
        let unique = Dictionary(grouping: snapshot.sessions, by: \.originalID).mapValues(\.count)
        let sources = Dictionary(grouping: snapshot.sessions, by: \.id).compactMapValues { values -> Source? in
            guard values.count == 1, let session = values.first, unique[session.originalID] == 1 else { return nil }
            return Source(session)
        }
        var rows = [String: [Layer: [Row]]]()
        var links = [Passage: [(Reference, Row)]]()
        func insert(_ row: Row) {
            guard !row.id.isEmpty, row.refs.map(\.date).max() == row.date,
                  row.refs.allSatisfy({ sources[$0.sessionID]?.contains($0) == true && Passage($0) != nil })
            else { return }
            // Reviewed changes may span sessions. All sources must still be
            // available, but each page receives just its own citations.
            let originals = Dictionary(grouping: row.refs, by: \.originalID)
            guard row.reviewed || originals.count == 1 else { return }
            for (original, refs) in originals {
                var local = row
                local.refs = refs
                rows[original, default: [:]][local.layer, default: []].append(local)
                for ref in refs {
                    if let key = Passage(ref) { links[key, default: []].append((ref, local)) }
                }
            }
        }
        func add(_ change: SessionReadings.Change, layer: Layer) {
            insert(Row(snapshotID: id, id: change.id, layer: layer, title: change.title, topic: change.topic,
                       detail: change.summary, stage: change.path?.stage ?? (layer == .change ? change.kind : ""),
                       background: change.path?.background ?? "", next: change.path?.next ?? "",
                       date: change.date, reviewed: change.reviewed, refs: change.refs))
        }
        for change in snapshot.changes { add(change, layer: .change) }
        for view in snapshot.perspectives {
            guard let layer = Layer(rawValue: view.kind), [.project, .goal, .profile].contains(layer) else { continue }
            add(view, layer: layer)
        }
        for relation in snapshot.relations {
            let verb: String
            switch relation.kind {
            case "alias": verb = "又称"
            case "partOf": verb = "属于"
            case "serves": verb = "支持"
            default: continue
            }
            insert(Row(snapshotID: id, id: relation.id, layer: .relation,
                       title: relation.source + " " + verb + " " + relation.target, topic: relation.source,
                       detail: relation.reason, stage: verb, date: relation.date, refs: relation.refs))
        }
        for method in snapshot.methods {
            insert(Row(snapshotID: id, id: method.id, layer: .method, title: method.title, topic: method.topic,
                       detail: method.purpose, steps: method.steps, checks: method.checks,
                       date: method.date, refs: method.refs))
        }
        citations = links
        byOriginal = rows.mapValues { layers in
            Layer.allCases.compactMap { layer in
                layers[layer].map { Group(layer: layer, rows: $0.sorted(by: Self.ordered)) }
            }
        }
    }

    private static func ordered(_ a: Row, _ b: Row) -> Bool {
        a.date == b.date ? a.id < b.id : a.date > b.date
    }

    func groups(for originalID: String) -> [Group] { byOriginal[originalID] ?? [] }
    func rows(for originalID: String) -> [Row] { groups(for: originalID).flatMap(\.rows) }

    func related(to ref: Reference) -> [Row] {
        guard let key = Passage(ref), let matches = citations[key] else { return [] }
        // A summary can renumber labels. Native pointers take precedence.
        // An ambiguous legacy label cannot bridge conflicting native turns.
        var pointers = Set(matches.compactMap { $0.0.label == ref.label ? $0.0.pointer : nil })
        if let pointer = ref.pointer { pointers.insert(pointer) }
        var found = Set<String>()
        return matches.compactMap { candidate, row in
            if let a = ref.pointer, let b = candidate.pointer {
                guard a == b else { return nil }
            } else {
                guard candidate.label == ref.label, pointers.count <= 1 else { return nil }
            }
            return found.insert(row.id).inserted ? row : nil
        }.sorted(by: Self.ordered)
    }

    func related(to row: Row) -> [Row] {
        guard row.snapshotID == snapshotID else { return [] }
        var found: Set<String> = [row.id]
        return row.refs.flatMap { related(to: $0) }.filter { found.insert($0.id).inserted }.sorted(by: Self.ordered)
    }
}
