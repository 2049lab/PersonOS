import Foundation

/// Only ranking preferences live here. Scope, grants and versions come from each caller.
struct RetrievalOptions: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case auto, text }
    enum Revision: String, Codable, Sendable { case auto, current, history }

    var version = 1
    var mode = Mode.auto
    var revision = Revision.auto
    var topK = 0  // Respect the caller's own page size unless a stricter limit is set.
    var rerank = true
    var deduplicate = true
    var readings = true

    private static let key = "PersonOS.Retrieval.v1"

    static func imported(_ data: Data) -> Self? {
        let fields: Set<String> = ["version", "mode", "revision", "topK", "rerank", "deduplicate", "readings"]
        guard data.count <= 4096, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(json.keys) == fields, let value = try? JSONDecoder().decode(Self.self, from: data),
              value.version == 1, (0...20).contains(value.topK) else { return nil }
        return value
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.version == 1, (0...20).contains(value.topK) else { return Self() }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        guard version == 1, (0...20).contains(topK), let data = try? JSONEncoder().encode(self) else { return }
        if self == Self() { defaults.removeObject(forKey: Self.key) }
        else { defaults.set(data, forKey: Self.key) }
    }
}
