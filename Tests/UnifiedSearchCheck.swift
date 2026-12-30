import Foundation

/// Run one query from both consumers. The worker must resolve real per-source
/// evidence even when the owner has never captured an ordinary archive item.
@main enum UnifiedSearchCheck {
    static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Unified retrieval failed at line \(line)") }
    }
    static func main() async throws {
        let fixture = try SourceEvidenceFixtures()
        let local = LocalStore()
        try await local.access("media", enable: true)
        let term = fixture.term
        func desktop(_ query: String, _ filter: TimelineFilter = .init()) async throws -> [Event] {
            try await local.timelineSearch(query, filter: filter, limit: 12, sessions: [])
        }
        func reviewed(_ query: String) async throws -> [LinkedItem] {
            try await local.hybridCandidates(scope: .all, topic: query, limit: 12, manualMac: true).items
        }
        try check(try await desktop("").isEmpty)
        try check(try await desktop(term, .init(category: .session)).isEmpty)
        let events = try await desktop(term)
        let agent = try await reviewed(term)
        try check(events.count == 3 && agent.count == 3)
        try check(events.map { $0.message == nil ? ($0.kind == .photo ? "photo" : "video") : "wechat" } == agent.map(\.kind))
        try check(events.first { $0.message != nil }?.message?.excerpt == agent.first { $0.kind == "wechat" }?.text)
        try check(events.first { $0.kind == .video }?.mediaMatch?.seconds == 13.5)
        try check(try await desktop(term, .init(category: .photo)).map(\.id) == ["media-still"])
        try check(try await desktop(term, .init(category: .video)).map(\.id) == ["media-clip"])
        if ProcessInfo.processInfo.environment["PERSONOS_TEST_ENCODER"] == "1" {
            let semantic = "琥珀展什么时候开始"
            let related = try await desktop(semantic)
            let passages = try await reviewed(semantic)
            try check(!related.isEmpty && related.count == passages.count)
            try check(related.contains { $0.message != nil } && passages.contains { $0.kind == "wechat" })
            print("PASS  real encoder retrieves a paraphrased message on both surfaces")
        }
        try fixture.withdraw()
        try check(try await desktop(term).isEmpty)
        try check(try await reviewed(term).isEmpty)
        print("PASS  one ordered desktop and Agent result set, sentence, media timestamp and filtering")
    }
}
