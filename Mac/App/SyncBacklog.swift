/// Keep one pending pass per source. A busy source cannot block the next ready one.
struct SyncBacklog<Key: Hashable> {
    private var order: [Key] = []
    private var keys: Set<Key> = []

    func contains(_ key: Key) -> Bool { keys.contains(key) }

    mutating func insert(_ key: Key) {
        if keys.insert(key).inserted { order.append(key) }
    }

    mutating func remove(_ key: Key) {
        if keys.remove(key) != nil { order.removeAll { $0 == key } }
    }

    func next<Job>(running: [Key: Job]) -> Key? {
        guard running.count < 2 else { return nil }
        return order.first { running[$0] == nil }
    }
}
