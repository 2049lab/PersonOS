import Foundation

/// All control paths share the same settings and approvals. Editing JSON can
/// pause a grant, but cannot enroll another agent or authorize a directory.
enum NodeCommands {
    static let operations = Set(["source", "history", "folder", "connection", "clips", "host", "name", "preview"])
    private static let usage = LinkFailure("Check the command with personos help.")
    private static let cache = NodeMain.root.appendingPathComponent("approvals.json")

    struct Grants: Codable, Equatable {
        var agents: Set<LocalAgent>
        var newOnly: Set<LocalAgent>
    }

    static func remember(_ peer: PersonalHostPeer) throws {
        let grants = Grants(agents: peer.sources, newOnly: peer.newSessionsOnly ?? [])
        if let data = try? Data(contentsOf: cache), (try? JSONDecoder().decode(Grants.self, from: data)) == grants { return }
        try JSONEncoder().encode(grants).write(to: cache, options: .atomic)
    }

    @MainActor static func run(_ args: [String]) async throws {
        guard try NodeReport.Role.load().mode == "node" else { throw LinkFailure("Pair a node first.") }
        var config = try NodeSettings.read()
        var update: PersonalHostConfiguration?
        switch args[0] {
        case "host", "name":
            guard args.count == 2 else { throw usage }
            if args[0] == "host" { config.host = args[1] }
            else { config.displayName = args[1] }
        case "preview":
            let counts = try NodeAgents.preview(config)
            for id in config.sources { print("  \(id)   \(counts[id] ?? 0) candidates") }
            for f in config.folders ?? [] where f.enabled {
                let stats = try NodeFolders.preview(f.path, excluding: f.exclude)
                print("  \(f.id.uuidString.prefix(8))   \(stats.files) files   \(size(stats.bytes))")
            }
            return
        case "source", "history":
            update = try await source(args, &config)
        case "connection":
            update = try connection(args, &config)
        case "clips":
            let scope = try NodeClips.scope(args)
            var state = try NodeMain.paired()
            guard var peer = state.upstream, peer.rights == [.collect] else { throw LinkFailure("Pair a node first.") }
            try NodeClips.configure(scope, settings: &config, peer: &peer)
            state.upstream = peer
            update = state
        case "folder":
            update = try folder(args, &config)
            if args.count == 2 && args[1] == "list" { return }
        default: throw usage
        }
        try config.validate()
        if let update, let peer = update.upstream {
            let original = try NodeMain.vault.read()
            try NodeMain.vault.replace(JSONEncoder().encode(update))
            do { try config.save() }
            catch {
                if let original { try NodeMain.vault.replace(original) }
                throw error
            }
            try remember(peer)
        } else { try config.save() }
        if args[0] == "clips" {
            print("  Manual browser clips   \(NodeClips.label(config.clips))   →   \(config.host)")
            if config.clips != nil {
                print("  Includes saved text, URLs, notes and attachments. Excludes automatic capture.")
                print("  The inbox must allow clips. Deleting a sent clip requests withdrawal of the unedited copy.")
            } else { print("  Archived copies are unchanged.") }
        }
        print("  PersonOS   /   Saved · applies on the next scan")
    }

    @MainActor private static func source(_ args: [String], _ config: inout NodeSettings) async throws -> PersonalHostConfiguration? {
        let changeScope = args.first == "history"
        guard args.count == 3, let agent = LocalAgent(rawValue: args[changeScope ? 1 : 2]) else { throw usage }
        let id = agent.id
        if changeScope {
            guard let scope = NodeHistory(rawValue: args[2]) else { throw usage }
            config.history = (config.history ?? [:]).merging([id: scope]) { _, new in new }
            if !config.agents.contains(agent) { return nil }
        } else if args[1] == "disable" {
            config.sources.removeAll { $0 == id }
            return nil
        } else if args[1] == "enable" {
            if !config.agents.contains(agent) { config.sources.append(id) }
        } else { throw usage }

        let newOnly = config.history?[id] == .new
        // This cache is a hint to avoid accessing credentials over SSH. The
        // worker always checks the Keychain grant again before reading files.
        if !changeScope && !newOnly, let data = try? Data(contentsOf: cache),
           let saved = try? JSONDecoder().decode(Grants.self, from: data),
           saved.agents.contains(agent), !saved.newOnly.contains(agent) { return nil }
        var state = try NodeMain.paired()
        guard var peer = state.upstream, peer.rights == [.collect] else { throw LinkFailure("Pair a capture node first.") }
        peer.sources.insert(agent)
        var limited = peer.newSessionsOnly ?? []
        if newOnly { limited.insert(agent) } else { limited.remove(agent) }
        peer.newSessionsOnly = limited
        if newOnly { try await NodeAgents.prepare(config, peer: config.applying(to: peer)) }
        state.upstream = peer
        return state
    }

    @MainActor private static func connection(_ args: [String], _ config: inout NodeSettings) throws -> PersonalHostConfiguration {
        guard args.count == 3, let label = WorkerSource.labels[args[2]], let connector = WorkerSource(rawValue: label),
              ["enable", "disable"].contains(args[1]) else { throw usage }
        let source = connector.connectionID
        if args[1] == "enable", connector.requiresInstallation && connector.worker == nil {
            throw LinkFailure("Install the connector and authorize it on this Mac first.")
        }
        var state = try NodeMain.paired()
        guard var peer = state.upstream, peer.rights == [.collect] else { throw LinkFailure("Pair a node first.") }
        var active = (config.connections ?? []).filter { $0 != source }
        var grants = peer.connectionApprovals ?? [:]
        if args[1] == "enable" {
            guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
                throw LinkFailure("Review this connection in the signed-in terminal.")
            }
            let preview = try NodeConnections.preview(source)
            guard preview.count > 0 else { throw LinkFailure("No eligible conversations or spaces.") }
            print("\n  \(source)   →   \(config.host)    ·    \(preview.count) approved scopes\n")
            print("  Upload text from existing, enabled local records as archive documents.")
            print("  Includes history and changes within these scopes. No remote deletion.")
            print("  A change of account or scope requires approval again.\n")
            print("  Allow this upload? [y/N] ", terminator: "")
            guard readLine()?.lowercased() == "y", try NodeSettings.read() == config else {
                throw LinkFailure("Cancelled or configuration changed.")
            }
            try NodeConnections.check(source, fingerprint: preview.fingerprint)
            grants[source] = preview.fingerprint
            active.append(source)
        } else { grants.removeValue(forKey: source) }
        peer.connectionApprovals = grants
        state.upstream = peer
        config.connections = active
        return state
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @MainActor private static func folder(_ args: [String], _ config: inout NodeSettings) throws -> PersonalHostConfiguration? {
        var roots = config.folders ?? []
        guard args.count >= 2 else { throw usage }
        if args[1] == "list", args.count == 2 {
            for f in roots { print("  \(f.id.uuidString)  \(f.enabled ? "on " : "off")  \(f.path)") }
            return nil
        }
        guard args.count >= 3 else { throw usage }
        if args[1] == "add" {
            var exclude = [String](), yes = false
            var rest = args.dropFirst(3)
            while let flag = rest.popFirst() {
                if flag == "--exclude", let rule = rest.popFirst() { exclude.append(rule) }
                else if flag == "--yes" { yes = true }
                else { throw usage }
            }
            let path = try NodeFolders.validate(args[2], excluding: exclude)
            guard NodeSettings.printable(path, limit: 1024), exclude.allSatisfy({ NodeSettings.printable($0, limit: 256) }),
                  roots.count < 32, !roots.contains(where: {
                      path == $0.path || path.hasPrefix($0.path + "/") || $0.path.hasPrefix(path + "/")
                  }) else { throw LinkFailure("Choose a separate subfolder. Check existing roots and exclusions.") }
            let identity = try NodeFolders.identity(path, excluding: exclude)
            let stats = try NodeFolders.preview(path, excluding: exclude)
            print("\n  PersonOS   /   Add folder\n\n  \(path)")
            print("  \(stats.files) eligible files · \(size(stats.bytes))   →   \(config.host)")
            if !exclude.isEmpty { print("  Exclude   " + exclude.joined(separator: "  ")) }
            print("  Copies complete files, including future changes. Filters cannot detect all secrets.")
            print("  The inbox must allow files for this device. Removing the source keeps archived copies.\n")
            if !yes {
                guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
                    throw LinkFailure("Review the scope interactively or pass --yes explicitly.")
                }
                print("  Add this folder? [y/N] ", terminator: "")
                guard readLine()?.lowercased() == "y" else { throw LinkFailure("Cancelled.") }
            }
            guard try NodeSettings.read() == config, try NodeFolders.identity(path, excluding: exclude) == identity else {
                throw LinkFailure("The folder or configuration changed. Review it again.")
            }
            var state = try NodeMain.paired()
            guard var peer = state.upstream, peer.rights == [.collect] else { throw LinkFailure("Pair a capture node first.") }
            let id = UUID()
            roots.append(.init(id: id, path: path, enabled: true, exclude: exclude))
            var grants = peer.folderApprovals ?? [:]
            grants[id.uuidString] = identity
            peer.folderApprovals = grants
            state.upstream = peer
            config.folders = roots
            return state
        }
        guard args.count == 3, args[2].count >= 8 else { throw usage }
        let match = roots.indices.filter { roots[$0].id.uuidString.hasPrefix(args[2].uppercased()) }
        guard match.count == 1, let index = match.first else { throw LinkFailure("Use a unique ID from personos folder list.") }
        switch args[1] {
        case "enable", "disable":
            roots[index].enabled = args[1] == "enable"
            config.folders = roots
            return nil
        case "remove":
            var state = try NodeMain.paired()
            let id = roots.remove(at: index).id.uuidString
            state.upstream?.folderApprovals?.removeValue(forKey: id)
            config.folders = roots
            return state
        default: throw usage
        }
    }
}
