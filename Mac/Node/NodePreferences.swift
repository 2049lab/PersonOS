import Foundation

enum NodeHistory: String, Codable, Sendable { case all, new }

/// Shared decoding keeps the terminal and worker on one configuration format.
/// These preferences cannot grant access to sources, folders or the receiver.
struct NodeSettings: Codable, Equatable, Sendable {
    struct Folder: Codable, Equatable, Sendable {
        var id: UUID
        var path: String
        var enabled: Bool
        var exclude: [String]
    }

    var host: String
    var sources: [String]
    var interval = "5m"
    var history: [String: NodeHistory]?
    var folders: [Folder]?
    var displayName: String?
    var connections: [String]?
    var clips: NodeHistory?
    // Decode historical selections even after uninstall so they can still be revoked.
    static let connectionIDs = Set(WorkerSource.labels.keys)

    static let agentsInOrder = ["codex", "claude", "dsh", "hermes", "openclaw", "opencode", "gemini", "kimi"]
    static let maxBytes = 65536

    var minutes: Int {
        guard let unit = interval.last, unit == "m" || unit == "h",
              let count = Int(interval.dropLast()), (1...1440).contains(count),
              interval.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) else { return 0 }
        return count * (unit == "h" ? 60 : 1)
    }

    static func printable(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.utf8.count <= limit && text.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl
        }
    }

    var valid: Bool {
        let allowed = Set(Self.agentsInOrder)
        let roots = folders ?? []
        return Self.printable(host, limit: 253) && (5...1440).contains(minutes)
            && Set(sources).count == sources.count && Set(sources).isSubset(of: allowed)
            && (history ?? [:]).keys.allSatisfy(allowed.contains)
            && Set(connections ?? []).isSubset(of: Self.connectionIDs)
            && Set(connections ?? []).count == (connections ?? []).count
            && (displayName.map { Self.printable($0, limit: 64) } ?? true)
            && roots.count <= 32 && Set(roots.map(\.id)).count == roots.count
            && Set(roots.map(\.path)).count == roots.count && roots.allSatisfy { folder in
                folder.path.hasPrefix("/") && Self.printable(folder.path, limit: 1024)
                    && folder.exclude.count <= 64 && folder.exclude.allSatisfy { Self.printable($0, limit: 256) }
            }
    }

    static func decode(_ data: Data) -> Self? {
        guard data.count <= maxBytes, let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys).isSubset(of: ["host", "sources", "interval", "history", "folders", "displayName", "connections", "clips"]),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return nil }
        if let folders = raw["folders"] as? [[String: Any]],
           folders.contains(where: { Set($0.keys) != ["id", "path", "enabled", "exclude"] }) { return nil }
        return value
    }
}

/// Public counters only. No transcripts, paths, authentication errors, or request codes.
struct NodeScanRecord: Codable, Equatable {
    var date: Date
    var delivered, pending, failures, staged: Int
    var connected: Bool?
    static let limit = 48
}

struct NodePeerInfo: Codable, Equatable {
    var id: String
    var name: String
    var allowFiles: Bool
    var allowConnections = false
    var readsLibrary: Bool?
    var allowClips: Bool?
}
