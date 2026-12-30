import Darwin
import Foundation

/// A separate login item for machines without the desktop app. Its Keychain
/// identity has only the device capabilities granted on the host. It cannot unlock the desktop.
@main enum NodeMain {
    static let root = Library.support.appendingPathComponent("Node")
    static let label = "com.personos.node"
    private static let identity = root.appendingPathComponent("identity")

    // Older installations use v1. A replacement profile must never overwrite its predecessor's keys.
    static var vault: PAKeychain {
        get throws {
            var account = ProcessInfo.processInfo.environment["PERSONOS_HOME"] ?? "v1"
            do {
                let value = try String(contentsOf: identity, encoding: .utf8)
                guard let id = UUID(uuidString: value) else { throw LinkFailure("Invalid pairing identity.") }
                account += "/" + id.uuidString
            } catch CocoaError.fileReadNoSuchFile {
                // The original profile predates separate identities.
            }
            return PAKeychain(account: account, service: "com.personos.collector", label: "PersonOS · Node")
        }
    }
    static let usage = """
      PersonOS   /   Node                                          v1

      Switch    personos-node new-profile  Start with an empty Node folder and a separate Keychain entry
      Pair      personos-node pair         Use ~/.config/personos/node.json
      Quick     personos-node pair <host> codex claude
      Approve   personos-node accept       Read a two-minute request from stdin
      Inspect   personos-node status       Show sources and delivery totals
      Check     personos-node doctor       Check local installation and permissions
      Preview   personos-node preview      Count configured files without uploading
      Sources   personos-node source enable|disable <agent>
      History   personos-node history <agent> all|new
      Folders   personos-node folder add <path> [--exclude <pattern>] [--yes]
                personos-node folder list | enable|disable|remove <id>
      Mirror    personos-node connection enable|disable <source>
      Clips     personos-node clips enable [--include-history]  New manual browser clips by default
                personos-node clips disable | status [--json]
      Devices   personos-node devices [read|files|connections|clips <id> on|off]
      Read      personos-node library [search|get|open|save|verify]
      Settings  personos-node host <host> | name <display-name>
      Send      personos-node sync         Run one incremental pass
      Receive   personos-node serve        Run a Tailscale-only inbox
      Start     personos-node start        Enable at login for this user
      Interval  personos-node every 30m    Set 5m–24h, default 5m
      Stop      personos-node stop         Pause without losing queued work
      Forget    personos-node forget       Remove this service's pairing

      Add --json to status for scripts. Only your own devices should see a request.
    """

    @MainActor static func main() async {
        umask(0o077)
        setbuf(stdout, nil)
        let argv = Array(CommandLine.arguments.dropFirst())
        do {
            if argv.isEmpty || argv == ["help"] || argv == ["--help"] { print(usage); return }
            if argv.first == "manage" {
                do { try await NodeManagement.run(Array(argv.dropFirst())) }
                catch {
                    let message = (error as? LinkFailure)?.reason ?? "同步组件无法读取本机配置，请检查权限。"
                    if let data = try? JSONEncoder().encode(["error": message]) { FileHandle.standardOutput.write(data) }
                    exit(1)
                }
                return
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if argv == ["status"] || argv == ["status", "--json"] {
                try NodeReport.read().show(NodeReport.Role.load(), json: argv.count == 2)
                return
            }
            if argv == ["clips", "status"] || argv == ["clips", "status", "--json"] {
                try NodeReport.read().showClips(json: argv.count == 3)
                return
            }
            if argv == ["doctor"] { try doctor(); return }
            if argv == ["check-access"] {
                let state = try paired()
                let role = try NodeReport.Role.load()
                guard role.mode == "node" ? state.upstream != nil : role.mode == "inbox" && state.hosting
                else { throw LinkFailure("The stored pairing does not match this installation.") }
                print("Pairing accessible.")
                return
            }
            if argv == ["stop"] { try NodeLogin.stop(); return }
            if argv == ["start"] {
                let role = try NodeReport.Role.load()
                guard ["node", "inbox"].contains(role.mode) else { throw LinkFailure("Pair first.") }
                if role.mode == "node" { _ = try NodeSettings.read() }
                try NodeLogin.start(host: role.mode == "inbox")
                return
            }
            // Reads can overlap the resident inbox or a scheduled scan.
            if argv.first == "library" {
                try await NodeLibrary.run(Array(argv.dropFirst()))
                return
            }
            if argv == ["devices"] { try devices(argv); return }
            if argv == ["accept"] || argv.first == "devices" {
                try await maintainInbox(argv)
                return
            }
            if argv == ["forget"] {
                _ = try paired()
                try NodeLogin.stop()
                try vault.remove()
                try NodeReport.Role(mode: "unpaired", devices: 0).save()
                try NodeActivity.clear()
                print("  PersonOS   /   Disconnected. Archived sessions are unchanged.")
                return
            }
            try await withServiceLock { try await run(argv) }
            if argv.first == "setup" { try NodeLogin.start(host: false) }
        } catch {
            let message = (error as? LinkFailure)?.reason ?? (error as? LocalFailure)?.message ?? "Operation failed."
            FileHandle.standardError.write(Data(("  PersonOS   /   " + message + "\n").utf8))
            exit(1)
        }
    }

    @MainActor private static func run(_ argv: [String]) async throws {
        if argv == ["new-profile"] {
            let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
            guard !NodeLogin.enabled, files.allSatisfy({ ["service.lock", "login.lock"].contains($0) }) else {
                throw LinkFailure("Stop the service and set aside the entire previous Node folder first.")
            }
            try Data(UUID().uuidString.utf8).write(to: identity, options: .withoutOverwriting)
            print("  PersonOS   /   Ready to pair with a new host.")
        } else if argv.first == "every", argv.count == 2 {
            guard try NodeReport.Role.load().mode == "node" else { throw LinkFailure("Pair a capture node first.") }
            try NodeLogin.update(argv[1])
        } else if NodeCommands.operations.contains(argv[0]) {
            try await NodeCommands.run(argv)
        } else if argv[0] == "pair" || argv[0] == "setup" {
            guard try vault.read() == nil else { throw LinkFailure("Already paired. Check personos status.") }
            let settings: NodeSettings
            if argv == ["pair"] { settings = try NodeSettings.read() }
            else {
                let quick = argv[0] == "setup"
                let start = quick ? 3 : 2
                guard argv.count >= start else { throw LinkFailure("Supply a host.") }
                let selected = argv.dropFirst(start)
                let ids = selected.map { $0.hasSuffix("=new") ? String($0.dropLast(4)) : $0 }
                var history: [String: NodeHistory] = [:]
                for (id, value) in zip(ids, selected) where id != value { history[id] = .new }
                settings = NodeSettings(host: argv[1], sources: ids, interval: quick ? argv[2] : "5m",
                                        history: history.isEmpty ? nil : history)
                try settings.save()
            }
            try await pair(settings)
        } else if argv == ["serve"] {
            try await serve(approve: false)
        } else if argv == ["sync"] {
            guard let peer = try paired().upstream else { throw LinkFailure("Pair a capture node first.") }
            let settings = try NodeSettings.read()
            try NodeCommands.remember(peer)
            try await NodeReport.sync(settings.applying(to: peer), settings: settings)
        } else { throw LinkFailure("Check the command with personos help.") }
    }

    @MainActor static func pair(_ settings: NodeSettings, firstRun: Bool = false) async throws {
        let gateway = try PersonalHostGateway(vault: vault, name: settings.displayName)
        gateway.resume()
        defer { gateway.lock(stopping: true) }
        try gateway.join(address: settings.host)
        guard let request = gateway.joining else { throw LinkFailure("Unable to create request.") }
        if isatty(STDOUT_FILENO) == 1 {
            print("  On the host, run personos accept and paste this private request within two minutes.\n")
        }
        print(request.code)
        while gateway.joining != nil { try await Task.sleep(for: .milliseconds(200)) }
        guard var peer = gateway.config.upstream, peer.rights == [.collect] else {
            if gateway.config.upstream != nil { try gateway.disconnect(); try vault.remove() }
            throw LinkFailure("Pairing expired or the host granted more than upload access.")
        }
        if firstRun { try settings.save(onlyIfMissing: true) }
        peer.sources = settings.agents
        peer.newSessionsOnly = Set(settings.agents.filter { settings.history?[$0.id] == .new })
        try gateway.configure(peer)
        try NodeCommands.remember(peer)
        try NodeReport.Role(mode: "node", devices: 0).save()
        // Wait for the durable listener to confirm possession before closing the
        // short-lived process. Its background heartbeat may never have run.
        _ = try await peer.call(.status)
        try await NodeAgents.prepare(settings, peer: peer)
        FileHandle.standardError.write(Data("  PersonOS   /   Paired for upload only.\n".utf8))
    }

    private static func readRequest() throws -> String {
        guard isatty(STDIN_FILENO) == 1 else {
            guard let line = readLine() else { throw LinkFailure("Supply a request via stdin.") }
            return line
        }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard readpassphrase("  Paste the private pairing request (hidden) and press Return: ", &buffer, 4096, 0) != nil
        else { throw LinkFailure("No request received.") }
        return String(cString: buffer)
    }

    @MainActor static func serve(approve: Bool) async throws {
        // Validate a persisted listener before resume can start accepting connections.
        if let bytes = try vault.read() {
            let saved = try JSONDecoder().decode(PersonalHostConfiguration.self, from: bytes)
            guard saved.upstream == nil, !saved.phoneAdmin, saved.peers.allSatisfy({ $0.rights == [.collect] }),
                  !saved.hosting || saved.bindAddress.map(PersonalHostNetwork.isTailIP) == true
            else { throw LinkFailure("Invalid receiver configuration.") }
        }
        let gateway = try PersonalHostGateway(vault: vault)
        gateway.resume()
        defer { gateway.lock(stopping: true) }
        guard gateway.issue.isEmpty, gateway.config.upstream == nil,
              gateway.config.peers.allSatisfy({ $0.rights == [.collect] }),
              gateway.config.phoneAdmin == false
        else { throw LinkFailure("Invalid receiver configuration.") }
        if !approve { try NodeActivity.devices(gateway.config.peers) }
        if approve {
            let address = try await PersonalHostNetwork.discover().address
            let input = try readRequest()
            let request = try ComputerRequest.parse(input)
            try gateway.host(enabled: true, background: false, phone: false, bindAddress: address)
            try await gateway.approve(code: input, rights: [.collect])
            while request.expires > Date() {
                if gateway.seen[request.id] != nil {
                    try NodeActivity.devices(gateway.config.peers)
                    try NodeReport.Role(mode: "inbox", devices: gateway.config.peers.count).save()
                    try await Task.sleep(for: .milliseconds(500))
                    print("  PersonOS   /   Approved · upload only · Tailscale")
                    return
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            throw LinkFailure("No confirmation from node.")
        }
        guard let address = gateway.config.bindAddress, PersonalHostNetwork.isTailIP(address) else {
            throw LinkFailure("This receiver requires a Tailscale address.")
        }
        do { try await gateway.startLocalLibrary() }
        catch { FileHandle.standardError.write(Data("Local reader unavailable. Direct access remains enabled.\n".utf8)) }
        if gateway.config.peers.contains(where: { $0.readsLibrary == true }) {
            // Build the inbox's volatile projection once. Other readers join the
            // same store actor. An interrupted startup can retry on first access.
            do { try await gateway.local.prepareLibrary() }
            catch { FileHandle.standardError.write(Data("Library will reload on first access.\n".utf8)) }
        }
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
}
