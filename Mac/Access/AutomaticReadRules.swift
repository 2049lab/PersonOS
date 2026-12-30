import Foundation

/// The combined request must never widen a partial set. New scopes are opt-in,
/// even for users who explicitly selected every scope in a previous release.
enum AutomaticReadRules {
    private static let originals: Set<ContextScope> = [.note, .web, .audio, .file, .session]

    static func permits(_ name: String, within scopes: Set<ContextScope>) -> Bool {
        guard let scope = ContextScope(rawValue: name) else { return false }
        return scope == .all ? originals.isSubset(of: scopes) : scopes.contains(scope)
    }

    static func encode(_ choices: [LocalAgent: Set<ContextScope>]) throws -> Data {
        let rules = Dictionary(uniqueKeysWithValues: choices.map { ($0.key.id, $0.value.map(\.rawValue).sorted()) })
        return try JSONEncoder().encode(rules)
    }

    static func decode(_ data: Data) throws -> [LocalAgent: Set<ContextScope>] {
        let rules = try JSONDecoder().decode([String:[String]].self, from: data)
        var choices = [LocalAgent: Set<ContextScope>]()
        for (name, values) in rules {
            guard let plugin = LocalAgent(rawValue: name), plugin.hasPlugin else { continue }
            let scopes = Set(values.compactMap(ContextScope.init(rawValue:))).subtracting([.all])
            if !scopes.isEmpty { choices[plugin] = scopes }
        }
        return choices
    }
}
