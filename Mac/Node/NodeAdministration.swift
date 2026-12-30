import Foundation

extension NodeMain {
    static func paired() throws -> PersonalHostConfiguration {
        guard let bytes = try vault.read() else { throw LinkFailure("Pair this Mac first.") }
        return try JSONDecoder().decode(PersonalHostConfiguration.self, from: bytes)
    }

    /// A publisher must never claim incoming approval. Only the receiver can
    /// change the rights in its local Keychain. Reopen listeners after a change.
    @MainActor static func devices(_ args: [String]) throws {
        var state = try paired()
        guard state.hosting, state.upstream == nil, state.peers.allSatisfy({ $0.rights == [.collect] })
        else { throw LinkFailure("Manage upload access on the inbox Mac.") }
        if args.count != 1 {
            guard args.count == 4, ["read", "files", "connections", "clips"].contains(args[1]), args[2].count >= 8,
                  ["on", "off"].contains(args[3]) else { throw LinkFailure("Use devices read|files|connections|clips <id> on|off.") }
            let matches = state.peers.indices.filter { state.peers[$0].id.uuidString.hasPrefix(args[2].uppercased()) }
            guard matches.count == 1, let index = matches.first else { throw LinkFailure("Check the device ID.") }
            if args[1] == "read" { state.peers[index].readsLibrary = args[3] == "on" }
            else if args[1] == "files" { state.peers[index].acceptsFiles = args[3] == "on" }
            else if args[1] == "clips" {
                state.peers[index].acceptsClips = args[3] == "on"
                state.peers[index].acceptsClipRemovals = args[3] == "on"
            } else { state.peers[index].acceptsConnections = args[3] == "on" }
            try vault.replace(JSONEncoder().encode(state))
        }
        try NodeActivity.devices(state.peers)
        for peer in state.peers {
            let name = NodeSettings.printable(peer.name, limit: 256) ? peer.name : "Mac"
            print("  \(peer.id.uuidString)  \(name)  ·  sessions\(peer.acceptsFiles == true ? " + files" : "")\(peer.acceptsConnections == true ? " + connections" : "")\(peer.acceptsClips == true ? " + clips" : "")\(peer.readsLibrary == true ? " · library read" : "")")
        }
    }

    /// A running inbox keeps capabilities in memory. Stop it only after the
    /// current signed-in user has verified access, then restore the prior schedule.
    @MainActor static func maintainInbox(_ args: [String]) async throws {
        let existing = try vault.read().map { try JSONDecoder().decode(PersonalHostConfiguration.self, from: $0) }
        guard existing?.upstream == nil else { throw LinkFailure("Use the inbox Mac for this command.") }
        let lock = try NodeLogin.lock()
        defer { try? lock.close() }
        let job = NodeLogin.isolated ? nil : try NodeLogin.job()
        let paused = try job?.pauseInbox()
        do {
            try await withServiceLock {
                if args == ["accept"] { try await serve(approve: true) }
                else { try devices(args) }
            }
        } catch {
            if let paused { try job?.resumeInbox(paused) }
            throw error
        }
        if let paused { try job?.resumeInbox(paused) }
    }

    @MainActor static func withServiceLock(_ body: () async throws -> Void) async throws {
        let fd = open(root.appendingPathComponent("service.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw LinkFailure("Cannot open the service lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw LinkFailure("Already running. Try again after the current pass.") }
        try await body()
    }

    static func doctor() throws {
        let role = try NodeReport.Role.load()
        let worker = NodeInstallation.root
        print("\n  PersonOS   /   Diagnostics\n")
        print("  Role          \(role.mode)")
        print("  At login      \(NodeLogin.enabled ? "Enabled" : "Off")")
        let fm = FileManager.default
        switch role.mode {
        case "node":
            let settings = try NodeSettings.read()
            print("  Settings      Valid · every \(settings.minutes) min")
            let parser = worker.appendingPathComponent("Helpers/agentsview-reader")
            print("  Parser        \(fm.isExecutableFile(atPath: parser.path) ? "Ready" : "Missing · reinstall the worker with Helpers")")
            for agent in LocalAgent.allCases {
                let root = Library.agentHome.appendingPathComponent(agent.directory)
                let found = fm.isReadableFile(atPath: root.path) || (agent == .codex &&
                    fm.isReadableFile(atPath: Library.agentHome.appendingPathComponent(".codex/archived_sessions").path))
                let mode = settings.agents.contains(agent) ? "enabled" : "off"
                print("  \(agent.name)   ·   \(mode)   ·   \(found ? "found" : "not detected or inaccessible")")
            }
            for f in settings.folders ?? [] {
                let found = fm.isReadableFile(atPath: f.path)
                print("  Folder \(f.id.uuidString.prefix(8))   ·   \(f.enabled ? "enabled" : "off")   ·   \(found ? "readable" : "check path and permissions")")
            }
            let last = NodeReport.read()
            print("  Last scan     \(last.pending) pending · \(last.failures) errors")
            if last.connected == false { print("  Check Tailscale, the host address and the inbox service.") }
            if last.failures > 0 { print("  Check local file access, history scope and per-device permissions on the inbox.") }
        case "inbox":
            let runtime = worker.appendingPathComponent("Resources/Kristal/archive.py")
            print("  Archive       \(fm.isReadableFile(atPath: runtime.path) ? "Installed" : "Missing · install the inbox build")")
            print("  FileVault     \(FileVaultState.read()) · optional")
            print("  Devices       \(role.devices)")
        default: print("  Run personos to connect this Mac.")
        }
        print("\n  Local checks only. Run personos preview to count candidate files.\n")
    }
}
