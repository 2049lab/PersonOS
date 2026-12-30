import Foundation

/// Only retrieval preferences live here. Scope, grants and versions come from each caller.
struct RetrievalOptions: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case auto, text }
    enum Revision: String, Codable, Sendable { case auto, current, history }

    enum Ranking: String, Codable, CaseIterable, Sendable { case `default`, fusion, recent }

    var version = 1
    var mode = Mode.auto
    var revision = Revision.auto
    var topK = 0  // Respect the caller's own page size unless a stricter limit is set.
    var rerank = true
    var deduplicate = true
    var readings = true

    var contextType = AgentContext.Kind.auto
    var intent = AgentContext.Intent.auto
    var maxChars = 0  // No override. A caller may explicitly request more than the default.
    var ranking = Ranking.default

    var valid: Bool {
        version == 1 && (0...20).contains(topK) && (maxChars == 0 || AgentContext(maxChars: maxChars).valid)
    }

    func effectiveLimit(_ requested: Int) -> Int {
        maxChars == 0 ? requested : min(maxChars, requested)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, mode, revision, topK, rerank, deduplicate, readings, contextType, intent, maxChars, ranking
    }

    private static let key = "PersonOS.Retrieval.v1"

    static func imported(_ data: Data) -> Self? {
        guard data.count <= 4096, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(json.keys).isSubset(of: CodingKeys.allCases.map(\.rawValue)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key) else { return Self() }
        return imported(data) ?? Self()
    }

    func save(to defaults: UserDefaults = .standard) {
        guard valid, let data = try? JSONEncoder().encode(self) else { return }
        if self == Self() { defaults.removeObject(forKey: Self.key) }
        else { defaults.set(data, forKey: Self.key) }
    }
}

extension RetrievalOptions {
    // v1 originally required seven fields. New optional keys may be absent, never malformed.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        mode = try fields.decode(Mode.self, forKey: .mode)
        revision = try fields.decode(Revision.self, forKey: .revision)
        topK = try fields.decode(Int.self, forKey: .topK)
        rerank = try fields.decode(Bool.self, forKey: .rerank)
        deduplicate = try fields.decode(Bool.self, forKey: .deduplicate)
        readings = try fields.decode(Bool.self, forKey: .readings)
        if fields.contains(.contextType) { contextType = try fields.decode(AgentContext.Kind.self, forKey: .contextType) }
        if fields.contains(.intent) { intent = try fields.decode(AgentContext.Intent.self, forKey: .intent) }
        if fields.contains(.maxChars) { maxChars = try fields.decode(Int.self, forKey: .maxChars) }
        if fields.contains(.ranking) { ranking = try fields.decode(Ranking.self, forKey: .ranking) }
        guard valid else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid retrieval settings"))
        }
    }
}
