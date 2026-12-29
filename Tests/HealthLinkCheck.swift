import Foundation

@main enum HealthLinkCheck {
    @MainActor static func main() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = MacHealthStore(root: root, isolated: true)
        let peer = UUID()
        let listener = try LinkListener()
        defer { listener.stop() }
        let link = try await listener.start(host: "127.0.0.1", name: "Fixture") { call in
            guard call.action == .health else { throw LinkFailure() }
            return try await archive.receive(call.health, peer: peer)
        }
        let fresh = try await archive.summary()
        precondition(!fresh.hasRecords && fresh.lastReceived == nil && fresh.lastContact == nil)
        let generation = try await link.healthDestination()
        let hello = try await archive.summary()
        precondition(hello.lastContact != nil && hello.lastReceived == nil)
        let record = HealthReading(id: "synthetic-uuid-1", start: 10000, end: 10100, source: "fixture-watch",
                                   value: "sample-one", number: 0.93, unit: "%", document: Data(repeating: 250, count: 210000))
        var delta = HealthDelta(type: "synthetic-type", title: "Synthetic", added: [record])
        let chunks = try HealthPiece.encode(delta, generation: generation)
        precondition(chunks.count > 1)
        _ = try await archive.receive(chunks[0], peer: peer)
        do { _ = try await archive.receive(chunks[1], peer: UUID()); fatalError("wrong peer") } catch is LinkFailure {}
        let pending = try await archive.groups()
        precondition(pending.isEmpty)
        try await link.sendHealth(delta, generation: generation)
        try await link.sendHealth(delta, generation: generation)
        let summary = try await archive.summary()
        precondition(summary.hasRecords && summary.lastReceived != nil)
        let groups = try await archive.groups()
        precondition(groups.count == 1 && groups[0].count == 1)
        let days = try await archive.dates(groups[0].id)
        let readings = try await archive.readings(groups[0].id, day: days[0])
        precondition(days == [0] && readings == [record])
        let bytes = try Data(contentsOf: root.appending(path: "AppleHealth/Health.sqlite3"))
        for word in ["sample-one", "fixture-watch", "synthetic-type", "Synthetic", "synthetic-uuid-1"] {
            precondition(bytes.range(of: Data(word.utf8)) == nil)
        }
        delta.added = []
        delta.deleted = [record.id]
        try await link.sendHealth(delta, generation: generation)
        let deleted = try await archive.groups()
        precondition(deleted.isEmpty)
        delta.added = [record]
        delta.deleted = []
        try await link.sendHealth(delta, generation: generation)
        try await archive.clear()
        let cleared = try await archive.summary()
        precondition(!cleared.hasRecords && cleared.lastReceived == nil && cleared.lastContact == nil)
        let empty = try await archive.groups()
        precondition(empty.isEmpty)
        do { try await link.sendHealth(delta, generation: generation); fatalError("stale destination") } catch is LinkFailure {}
        print("Health TLS, fragments, peer isolation, replay, encryption, deletion and reset passed")
    }
}
