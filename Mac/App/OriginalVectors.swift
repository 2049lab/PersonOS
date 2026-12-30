import Foundation

/// Both interactive search and approved Agent requests use the same Kristal worker.
/// Original searches supply only visible item IDs, versions and the query.
actor OriginalVectors {
    struct Hit: Decodable, Sendable {
        let item, kind, segment: String
        let version: Int
        let excerpt: String?
        let citations: [Citation]?
        var raw: Bool? = nil
        // A verbatim scalar span, including any space between the query words.
        var focus: String? = nil
        var copies: [String: Int]? = nil
        var source: SourceEvidence? = nil

        var label: String {
            if kind == "摘要" { return String(localized: "会话摘要") }
            if kind == "引文" { return citations?.first?.role == "user" ? String(localized: "用户引文") : String(localized: "助手引文") }
            return DesktopLabels.source(kind)
        }

        func citedTurn(in turns: [SessionTurn]) -> Int? {
            citedSources(in: turns).first?.index
        }

        func citedTurns(in turns: [SessionTurn]) -> [Int] {
            citedSources(in: turns).map(\.index)
        }

        /// Keep the worker's evidence order, skipping stale pointers and repeat references.
        func citedSources(in turns: [SessionTurn]) -> [(index: Int, citation: Citation)] {
            let date = ISO8601DateFormatter()
            var result = [(index: Int, citation: Citation)]()
            for citation in citations ?? [] {
                let ordinal = citation.id.dropFirst(5)
                guard citation.id.hasPrefix("turn-"), ordinal.utf8.allSatisfy({ (48...57).contains($0) }),
                      let i = Int(ordinal), turns.indices.contains(i), !result.contains(where: { $0.index == i }),
                      turns[i].role == citation.role, let at = turns[i].at else { continue }
                date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                var time = date.date(from: citation.at)
                if time == nil {
                    date.formatOptions = [.withInternetDateTime]
                    time = date.date(from: citation.at)
                }
                if let time, abs(time.timeIntervalSince1970 - at) < 0.001 { result.append((i, citation)) }
            }
            return result
        }
    }

    struct Citation: Decodable, Sendable {
        let id, role, at: String
        var offset: Int? = nil
        var length: Int? = nil
    }

    struct Request: Encodable, Sendable {
        let retrieval = RetrievalOptions.load()
        let term, archive: String
        let allowed: [String: Int]
        let excluded: [String]
        let readings: Bool
        let limit: Int
        let sources: [String]
        var context_type: AgentContext.Kind?
        var intent: AgentContext.Intent?
        var max_chars: Int?
        var source: AgentContext.Source?
    }

    private struct Reply: Decodable, Sendable {
        let hits: [Hit]
    }

    private struct StoryRequest: Encodable, Sendable {
        let story: StoryWorker.Request
        let archive = Library.kristal.path
        let media = Library.media.path
    }

    private let pipe = KristalSearchPipe()

    nonisolated func resume() { pipe.resume() }
    nonisolated func warm() { pipe.warm() }
    nonisolated func clear() { pipe.close() }

    func story(request: StoryWorker.Request) async throws -> StoryReply {
        let reply = try await pipe.call(StoryRequest(story: request), as: StoryReply.self)
        try Task.checkCancellation()
        return reply
    }

    func context(_ term: String, allowed: [String: Int], readings: Bool,
                 excluded: [String], limit: Int, sources: [String] = [],
                 context: AgentContext? = nil) async throws -> [Hit] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !allowed.isEmpty || !sources.isEmpty, limit > 0 else { return [] }
        let request = Request(term: query, archive: Library.kristal.path, allowed: allowed,
                              excluded: excluded, readings: readings, limit: min(limit, 20), sources: sources,
                              context_type: context?.type, intent: context?.intent, max_chars: context?.maxChars,
                              source: context?.source)
        let reply = try await pipe.call(request, as: Reply.self)
        try Task.checkCancellation()
        return reply.hits.filter { hit in
            guard !excluded.contains(hit.item), !hit.segment.isEmpty else { return false }
            if let source = hit.source {
                return sources.contains(hit.kind) && source.item == hit.item
                    && (source.imported != nil) == (hit.kind == "wechat")
            }
            return allowed[hit.item] == hit.version
        }
    }
}
