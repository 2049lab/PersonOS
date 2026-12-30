import Foundation

/// The disposable worker owns the fixtures and rubric. No archive, file path,
/// credential or permission snapshot is accepted here.
enum RetrievalLab {
    struct Request: Encodable, Equatable, Sendable {
        let action: String
        var suite = "both"
        var options = RetrievalOptions()
        var source = "all"
        var compare = true
        var question: String?
        var budget = 0
        var compact = false
        var replay: [String: String]?
        var comparison: RetrievalOptions?
    }

    struct Profile: Codable, Identifiable, Sendable {
        let id: String
        let options: RetrievalOptions
    }

    struct Excerpt: Codable, Identifiable, Sendable, Equatable {
        struct Quote: Codable, Sendable, Equatable {
            let index, offset: Int
            let role, text: String
        }
        let id, title, source, at: String
        let excerpt: String?
        let quotes: [Quote]?

        var characters: Int {
            quotes?.reduce(0) { $0 + $1.text.unicodeScalars.count } ?? excerpt?.unicodeScalars.count ?? 0
        }
    }

    struct Example: Codable, Identifiable, Sendable {
        let id, suite, question: String
        let profile: String?
    }

    struct Job: Codable, Sendable {
        let instructions, prompt: String
    }

    struct Candidate: Codable, Identifiable, Sendable {
        let id, title, source, at, origin, reason, excerpt: String
        let strength: Double
        let priority, state: Int
        let rank: Int?
        let representative: String?
    }

    struct Probe: Codable, Sendable {
        let origin: String
        let count: Int
        let ms: Double
    }

    struct Trace: Codable, Sendable {
        let question: String
        let terms, returned: [String]
        let visible, limit, characters: Int
        let excerpts: [Excerpt]
        let contextType: AgentContext.Kind?
        let intent: AgentContext.Intent?
        let maxChars: Int?
        let ms: Double
        let vectors, readings, isQuestion, multiple, current, history: Bool
        let probes: [Probe]
        let candidates: [Candidate]
    }

    struct Summary: Codable, Sendable {
        struct Flag: Codable, Sendable { let results, questions, first: Int }
        let questions, answerable, hit, complete, multi, multi_complete: Int
        let insufficient, insufficient_nonempty, results: Int
        let flags: [String: Flag]
        let sources: [String: Int]
    }

    struct Hit: Codable, Identifiable, Sendable {
        let id, excerpt, source, at, group: String
        let supports: Bool
        let flags: [String]
        let version, rank: Int
    }

    struct Grade: Codable, Sendable {
        struct Citation: Codable, Sendable {
            let id: String
            let errors: [String]
        }
        struct Facts: Codable, Sendable {
            let correct, end_to_end: Bool
            let uncited, errors: [String]
            let citations: [Citation]
        }
        let status, raw: String
        let correct: Bool
        let errors: [String]
        let facts: Facts
    }

    struct Row: Codable, Identifiable, Sendable {
        let id, question, key, support, suite: String
        let missing: [String]
        let need, excerpts: [String: String]
        let why: String?
        let hits: [Hit]
        let defaultHits: [String]?
        let grade: Grade?

        var needsReview: Bool {
            (!need.isEmpty && support != "sufficient") || !missing.isEmpty || hits.contains { !$0.flags.isEmpty } ||
            (grade.map { !$0.correct || !$0.facts.end_to_end || !$0.facts.uncited.isEmpty } ?? false)
        }
    }

    struct Strict: Codable, Sendable {
        let correct, insufficient, abstained, negative_cases, negative_abstained: Int
    }

    struct Facts: Codable, Sendable {
        let version, evaluated, correct, end_to_end, answers, answered_correct: Int
        let citations, bad_citations, incomplete_sources: Int
        let errors: [String: Int]
    }

    struct Runtime: Codable, Sendable {
        let engine, kristal, timem: String
        let vectors, readings: Bool
    }

    struct Capabilities: Codable, Sendable {
        let hybrid, installed: Bool
        let model: String
        let dimension: Int
        let provider: String?
        let configurationError: Bool?
    }

    struct Report: Codable, Sendable {
        let capabilities: Capabilities?
        let cases, trials: [Example]?
        let profiles: [Profile]?
        let corpora: [String: String]?
        let runtime: Runtime?
        let options, comparison: RetrievalOptions?
        let budget: Int?
        let compact: Bool?
        let source: String?
        let trace, defaultTrace: Trace?
        let summary, baseline, delivered: Summary?
        let pinned: Bool?
        let rows: [Row]?
        let jobs: [String: Job]?
        let strict: Strict?
        let facts: Facts?
        var provider: String?
    }

    static func run(_ request: Request) async throws -> Report {
        try Task.checkCancellation()
        let report = try await Task.detached(priority: .userInitiated) {
            let pipe = KristalJSONPipe(script: "retrieval_lab", arguments: ["stdio"], timeout: 60)
            defer { pipe.disconnect() }
            switch try pipe.send(request, as: Report.self) {
            case .success(let report): return report
            case .failure(let reason, _):
                if request.replay != nil {
                    throw LocalFailure(String(localized: "回答与当前评测输入不匹配，请核对题库、参数和摘录。"))
                }
                throw LocalFailure(String(localized: "本地评测未完成（\(reason)）。"))
            }
        }.value
        try Task.checkCancellation()
        return report
    }

    /// Only fixed evaluation jobs can reach the stateless provider. Debug
    /// queries have no jobs and cannot be included in a generation request.
    @MainActor static func generate(_ report: Report, replies: [String: String] = [:],
                         send: (Job) async throws -> String,
                         progress: ([String: String]) -> Void) async throws -> [String: String] {
        guard report.pinned == true, report.trace == nil, let jobs = report.jobs,
              let rows = report.rows, (1...58).contains(rows.count), rows.count == jobs.count,
              Set(rows.map(\.key)) == Set(jobs.keys), Set(replies.keys).isSubset(of: jobs.keys) else {
            throw LocalFailure(String(localized: "仅内置合成题库可以调用分析模型。"))
        }
        var answers = replies
        for row in rows where answers[row.key] == nil {
            try Task.checkCancellation()
            guard let job = jobs[row.key] else { continue }
            answers[row.key] = try await send(job)
            progress(answers)
        }
        return answers
    }
}
