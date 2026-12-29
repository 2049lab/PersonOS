import Foundation

/// Both interactive search and approved Agent requests use the same Kristal worker.
/// Only the visible item IDs, versions and the query cross the pipe.
actor OriginalVectors {
    struct Hit: Decodable, Sendable {
        let item, kind, segment: String
        let version: Int
        let excerpt: String?
        let citations: [Citation]?

        var label: String {
            if kind == "摘要" { return "会话摘要" }
            if kind == "引文" { return citations?.first?.role == "user" ? "用户引文" : "助手引文" }
            return kind
        }

        func citedTurn(in turns: [SessionTurn]) -> Int? {
            let date = ISO8601DateFormatter()
            for citation in citations ?? [] {
                guard citation.id.hasPrefix("turn-"), let i = Int(citation.id.dropFirst(5)),
                      turns.indices.contains(i), turns[i].role == citation.role, let at = turns[i].at else { continue }
                date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                var time = date.date(from: citation.at)
                if time == nil {
                    date.formatOptions = [.withInternetDateTime]
                    time = date.date(from: citation.at)
                }
                if let time, abs(time.timeIntervalSince1970 - at) < 0.001 { return i }
            }
            return nil
        }
    }

    struct Citation: Decodable, Sendable {
        let id, role, at: String
    }

    private struct Request: Encodable, Sendable {
        let term, archive: String
        let allowed: [String: Int]
        let excluded: [String]
        let readings: Bool
        let limit: Int
    }

    private struct Reply: Decodable, Sendable {
        let hits: [Hit]
    }

    private let pipe = KristalSearchPipe()

    func clear() { pipe.close() }

    func context(_ term: String, allowed: [String: Int], readings: Bool,
                 excluded: [String], limit: Int) async throws -> [Hit] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !allowed.isEmpty, limit > 0 else { return [] }
        let request = Request(term: query, archive: Library.kristal.path, allowed: allowed,
                              excluded: excluded, readings: readings, limit: min(limit, 20))
        let reply = try await pipe.call(request, as: Reply.self)
        try Task.checkCancellation()
        return reply.hits.filter { allowed[$0.item] == $0.version && !excluded.contains($0.item) }
    }
}
