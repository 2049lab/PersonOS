import Foundation

/// Owner assertions belong to a specific revision. A shared date or source is never an assertion.
struct ContextRelation: Codable, Equatable, Hashable {
    enum Kind: String, Codable {
        case partOf, serves
        var label: String { self == .partOf ? String(localized: "属于") : String(localized: "服务于") }
        var inverse: String { self == .partOf ? String(localized: "包含") : String(localized: "由这些事情推进") }
    }
    let kind: Kind
    let target: UUID
}

/// A disposable view over the owner's visible records. No upstream records, deleted nodes or inferred
/// edges are copied into it.
struct PersonalContext {
    struct Neighbor: Identifiable {
        let entry: MemoryEntry
        let kind: ContextRelation.Kind
        let incoming: Bool
        var id: UUID { entry.id }
        var label: String { incoming ? kind.inverse : kind.label }
    }

    private let nodes: [UUID: MemoryEntry]
    private let incoming: [UUID: [UUID]]
    let entries: [MemoryEntry]

    init(_ source: [MemoryEntry], knownAt cutoff: Date? = nil) {
        var nodes = [UUID: MemoryEntry]()
        var incoming = [UUID: [UUID]]()
        var entries = [MemoryEntry]()
        for var entry in source where nodes[entry.id] == nil {
            if let cutoff {
                // Legacy revisions have no reliable save time and cannot answer "what did I know then?".
                let revisions = ([entry.latest] + entry.prior).compactMap { fact -> InsightFact? in
                    guard let saved = fact.savedAt, saved < cutoff else { return nil }
                    var visible = fact
                    visible.links.removeAll { $0.date >= cutoff }
                    return visible
                }.sorted { ($0.savedAt ?? .distantPast) > ($1.savedAt ?? .distantPast) }
                guard let current = revisions.first else { continue }
                entry.latest = current
                entry.prior = Array(revisions.dropFirst())
            }
            guard entry.latest.isValid else { continue }
            entries.append(entry)
            nodes[entry.id] = entry
            for link in entry.latest.relations ?? [] { incoming[link.target, default: []].append(entry.id) }
        }
        if cutoff != nil {
            entries.sort { ($0.latest.savedAt ?? .distantPast) > ($1.latest.savedAt ?? .distantPast) }
        }
        self.entries = entries
        self.nodes = nodes
        self.incoming = incoming
    }

    /// Direct evidence updates an existing thread through a normal revision, never a silent goal change.
    static func appending(_ sources: [POReference], to entry: MemoryEntry, at now: Date) -> MemoryEntry {
        var known = Set(entry.latest.links.map(\.id))
        let additions = sources.filter { known.insert($0.id).inserted }
        guard !additions.isEmpty else { return entry }
        var fact = entry.latest
        fact.date = now
        fact.links += additions
        return entry.corrected(fact, savedAt: now)
    }

    func neighbors(of id: UUID) -> [Neighbor] {
        guard let node = nodes[id] else { return [] }
        let parents = (node.latest.relations ?? []).compactMap { edge -> Neighbor? in
            guard let target = nodes[edge.target] else { return nil }
            return Neighbor(entry: target, kind: edge.kind, incoming: false)
        }
        let children = (incoming[id] ?? []).compactMap { source -> Neighbor? in
            guard let item = nodes[source], let edge = item.latest.relations?.first(where: { $0.target == id }) else { return nil }
            return Neighbor(entry: item, kind: edge.kind, incoming: true)
        }
        return parents + children
    }

    /// Follow only declared paths, retaining one visit when branches meet.
    func upstream(of id: UUID) -> [MemoryEntry] {
        var seen: Set<UUID> = [id]
        var queue = [id], result = [MemoryEntry]()
        var index = 0
        while index < queue.count {
            let next = queue[index]
            index += 1
            for link in nodes[next]?.latest.relations ?? [] {
                guard let target = nodes[link.target], seen.insert(link.target).inserted else { continue }
                result.append(target)
                queue.append(link.target)
            }
        }
        return result
    }

    static func accepts(_ kind: ContextRelation.Kind, from: Perspective, to: Perspective) -> Bool {
        switch kind {
        case .partOf: return from == to && (from == .goal || from == .project)
        case .serves: return (from == .project || from == .goal) && to == .goal
        }
    }

    func validate(_ candidate: MemoryEntry) -> String? {
        var targets = Set<UUID>()
        for edge in candidate.latest.relations ?? [] {
            guard let parent = nodes[edge.target], targets.insert(edge.target).inserted,
                  Self.accepts(edge.kind, from: candidate.category, to: parent.category) else {
                return String(localized: "关联对象已变化，请重新选择。")
            }
            if parent.id == candidate.id || upstream(of: parent.id).contains(where: { $0.id == candidate.id }) {
                return String(localized: "这条关联会形成循环，请换一个目标或项目。")
            }
        }
        return nil
    }

    /// Removing a record must detach live references in the same save. Retain the prior revision as history.
    func removing(_ id: UUID, at now: Date = Date()) -> [MemoryEntry] {
        entries.filter { $0.id != id }.map { entry in
            var fact = entry.latest
            guard fact.relations?.contains(where: { $0.target == id }) == true else { return entry }
            fact.relations?.removeAll { $0.target == id }
            return entry.corrected(fact, savedAt: now)
        }
    }
}
