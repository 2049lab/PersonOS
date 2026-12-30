import Darwin
import Foundation

/// The companion UI can be replaced independently of the signed collector.
/// Plain commands retain the worker's standard streams and exit status.
@main enum Console {
    private static let help = """
    PersonOS   /   Node & Inbox

      personos                 Open the dashboard in a terminal
      personos tui             Require an interactive terminal
      personos status --json   Read aggregate health for scripts
      personos sync            Request a scan or run once when paused
      personos every 30m       Set the scan interval (5m to 24h)
      personos doctor          Check local configuration and permissions
      personos doctor --link [--json]   Check the paired host and source permissions
      personos preview         Count candidates without uploading
      personos memory status   Check L1 statistics and L2 readings on the primary Mac
      personos memory l1 | l2  Read the current AI report or cited readings
      personos memory search   Read a search term from stdin and return local evidence
      personos memory show <id> | features [source] | days

      personos library         Open the library window on this Mac
      personos library search [query] [--scope web] [--limit 20] [--offset 0] [--json]
      personos library get <id> [--json]    Read the text and metadata
      personos library open <id>            Open an original in the reader
      personos library verify <id>          Check attachment size and SHA-256
      personos library save <id> <new-file> Export the archived attachment

      personos source enable|disable <agent>
      personos history <agent> all|new
      personos folder add <path> [--exclude <glob>] [--yes]
      personos folder list | enable|disable|remove <id>
      personos connection enable|disable hi|redoc|wechat
      personos clips enable [--include-history]   New manual browser clips by default
      personos clips disable | status [--json]
      personos devices [read|files|connections|clips <id> on|off]
      personos host <host> | name <display-name>

    Agents   \(NodeSettings.agentsInOrder.joined(separator: " · "))

      personos pair            Use ~/.config/personos/node.json
      personos pair <host>     Pair without collecting agent sessions
      personos accept          Read a private request from stdin
      personos start | stop    Enable at login or pause this service
      personos serve           Run a Tailscale inbox in the foreground
      personos new-profile     Start a separate pairing in an empty Node folder
      personos forget          Remove pairing and access to queued data

    With no terminal, personos prints status. Use ? in the dashboard for keys.
    """

    private static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data(("personos: " + reason + "\n").utf8))
        exit(1)
    }

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["help"] || args == ["--help"] || args == ["-h"] { print(help); return }
        if args.first == "memory" {
            let request = args.count == 1 ? ["status"] : Array(args.dropFirst())
            guard let action = request.first,
                  ["status", "l1", "l2", "days", "features", "search", "show"].contains(action) else {
                fail("Use personos memory status, l1, l2, days, features, search or show.")
            }
            let reader = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/PersonOS/Runtime/session-memory/current/personos-memory").path
            var argv = ([reader] + request).map { strdup($0) } + [nil]
            execv(reader, &argv)
            fail("Session memory is only available on a primary Mac with the reader installed.")
        }
        if args == ["tui"] || (args.isEmpty && Terminal.interactive) {
            guard Terminal.interactive else { fail("An interactive terminal is required. Use ssh -t or personos status.") }
            do { try run() }
            catch { fail("Cannot open the terminal. Use personos status.") }
            return
        }
        if args.first == "every", args.count == 2, DashboardSnapshot.load().running {
            fail("A scan is running. Change the interval when it finishes.")
        }
        if args == ["sync"] {
            let state = DashboardSnapshot.load()
            if state.mode == "node" && state.loaded {
                guard !state.running else { fail("A scan is already running.") }
                let result = Worker.perform(.sync, state)
                if result.error { fail(result.message) }
                print(result.message)
                return
            }
        }
        let command = [Worker.path] + (args.isEmpty ? ["status"] : args)
        var argv = command.map { strdup($0) } + [nil]
        execv(Worker.path, &argv)
        fail("Cannot run personos-node. Keep both executables together.")
    }

    private static func run() throws {
        let terminal = Terminal()
        var ui = Dashboard(DashboardSnapshot.load())
        let work = Worker()
        try terminal.open()
        defer { terminal.close() }
        var redraw = true
        var animating = false
        var pending = 0
        var next = ProcessInfo.processInfo.systemUptime + 10
        while true {
            if let (state, result) = work.take() {
                if let result { ui.complete(result.message, error: result.error) }
                redraw = true
                ui.update(state)
                pending -= 1
                next = ProcessInfo.processInfo.systemUptime + (state.mode == "node" && state.running ? 2 : 10)
            }
            if redraw {
                var view = Presentation(ui, size: terminal.size)
                animating = view.animating
                terminal.draw(view.render())
                redraw = false
            }
            let key = terminal.read(timeoutMS: pending > 0 ? 75 : animating ? 200 : 1000)
            if !Presentation.fits(terminal.size), key != .resize {
                if key == .quit || key == .interrupted || key == .character("q") { return }
                continue
            }
            redraw = key != .tick || animating
            let action = ui.handle(key)
            if action == .quit { return }
            if let action, let args = Worker.interactive(action) {
                terminal.close()
                let result = Worker.foreground(args, previous: ui.snapshot)
                let state = DashboardSnapshot.load(refreshJob: true)
                ui.update(state)
                ui.complete(result.message, error: result.error)
                try terminal.open()
                redraw = true
                continue
            }
            if action != nil || (pending == 0 && ProcessInfo.processInfo.systemUptime >= next) {
                work.start(action, ui.snapshot)
                pending += 1
            }
        }
    }
}

/// Serialize manual actions with background refreshes. Only the UI thread
/// touches termios. A passive refresh never opens the worker or its Keychain.
private final class Worker {
    struct Result {
        let message: String
        var error = false
    }
    static let path = Bundle.main.executableURL!.resolvingSymlinksInPath()
        .deletingLastPathComponent().appendingPathComponent("personos-node").path

    private let queue = DispatchQueue(label: "com.personos.terminal")
    private let lock = NSLock()
    private var output = [(DashboardSnapshot, Result?)]()

    func start(_ action: Dashboard.Action?, _ state: DashboardSnapshot) {
        queue.async {
            let result = action.map { Self.perform($0, state) }
            let snapshot = DashboardSnapshot.load(refreshJob: action != nil)
            self.lock.lock()
            self.output.append((snapshot, result))
            self.lock.unlock()
        }
    }

    func take() -> (DashboardSnapshot, Result?)? {
        lock.lock()
        defer { lock.unlock() }
        return output.isEmpty ? nil : output.removeFirst()
    }

    static func perform(_ action: Dashboard.Action, _ previous: DashboardSnapshot) -> Result {
        if action == .refresh { return Result(message: "Status refreshed") }
        let state = DashboardSnapshot.load(refreshJob: true)
        guard unchanged(state, previous) else {
            return Result(message: "Settings changed. Review the node before retrying.", error: true)
        }
        if state.mode == "node" && state.running { return Result(message: "A scan is already running.", error: true) }
        switch action {
        case .sync:
            if state.loaded && state.mode == "node" && ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
                // Reuse the login session on SSH. No -k, so a racing scan is not interrupted.
                let service = "gui/\(getuid())/com.personos.node"
                return launch("/bin/launchctl", ["kickstart", service], timeout: 10,
                              success: "Scan requested. Check the last scan time for completion.",
                              failure: "Cannot request a scan. Check the login item on this Mac.")
            }
            return launch(path, ["sync"], timeout: 1800, success: "Scan finished.",
                          failure: "Scan failed. Check status or run from the signed-in Mac.")
        case .interval(let minutes):
            return launch(path, ["every", "\(minutes)m"], timeout: 30,
                          success: "Interval saved · \(minutes) min", failure: "Cannot save the interval. Check node.json and the login item.")
        case .service(let active):
            return launch(path, [active ? "start" : "stop"], timeout: 20,
                          success: active ? "Service started" : "Service paused · queue preserved",
                          failure: "Check your login item and permissions on this Mac.")
        case .source(let id, let enabled):
            return change(["source", enabled ? "enable" : "disable", id], enabled ? "Source enabled" : "Source paused")
        case .history(let id, let all):
            return change(["history", id, all ? "all" : "new"], "History scope saved")
        case .folder(let id, let enabled):
            return change(["folder", enabled ? "enable" : "disable", id], enabled ? "Folder resumed" : "Folder paused")
        case .removeFolder(let id):
            return change(["folder", "remove", id], "Folder removed · archive retained")
        case .connection(let id, false):
            return change(["connection", "disable", id], "Connection disabled")
        case .grantConnections(let id, let allowed):
            return change(["devices", "connections", id, allowed ? "on" : "off"], allowed ? "Connections allowed" : "Connections revoked")
        case .grantReads(let id, let allowed):
            return change(["devices", "read", id, allowed ? "on" : "off"], allowed ? "Library reads allowed" : "Library reads revoked")
        case .files(let id, let allowed):
            return change(["devices", "files", id, allowed ? "on" : "off"], allowed ? "File uploads allowed" : "File uploads revoked")
        case .host(let value): return change(["host", value], "Destination saved")
        case .rename(let value): return change(["name", value], "Node name saved")
        case .diagnostics, .library, .pair, .accept, .addFolder, .connection(_, true), .refresh, .quit:
            return Result(message: "Open this command in an interactive terminal.", error: true)
        }
    }

    private static func unchanged(_ state: DashboardSnapshot, _ previous: DashboardSnapshot) -> Bool {
        state.mode == previous.mode && state.issue.isEmpty && state.host == previous.host
            && state.sources.map(\.preferences) == previous.sources.map(\.preferences)
            && state.interval == previous.interval && state.loaded == previous.loaded
            && state.peers == previous.peers && state.displayName == previous.displayName
    }

    private static func change(_ args: [String], _ success: String) -> Result {
        launch(path, args, timeout: 120, success: success,
               failure: "Could not save. Check permissions in the signed-in Mac terminal.")
    }

    static func interactive(_ action: Dashboard.Action) -> [String]? {
        switch action {
        case .diagnostics: return ["doctor"]
        case .library: return ["library"]
        case .connection(let id, true): return ["connection", "enable", id]
        case .pair(let host, let ids, let minutes, let newOnly):
            return ["setup", host, "\(minutes)m"] + ids.map { newOnly.contains($0) ? $0 + "=new" : $0 }
        case .accept: return ["accept"]
        case .addFolder(let dir, let patterns):
            return ["folder", "add", dir] + patterns.flatMap { ["--exclude", $0] }
        default: return nil
        }
    }

    /// Interactive commands use cooked input. Pairing material never passes
    /// through the renderer, scan history or the background command buffer.
    static func foreground(_ args: [String], previous: DashboardSnapshot) -> Result {
        if args != ["doctor"], !unchanged(DashboardSnapshot.load(refreshJob: true), previous) {
            return Result(message: "Settings changed. Review your choices again.", error: true)
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = args
        if args == ["accept"] { print("  Approve only a request from your own Mac.") }
        do { try child.run() }
        catch { return Result(message: "Cannot run personos-node.", error: true) }
        child.waitUntilExit()
        let success = child.terminationStatus == 0
        if args == ["doctor"] || !success {
            print("\n  Press Return to go back.", terminator: "")
            fflush(stdout)
            _ = readLine()
        }
        if success {
            if args == ["library"] { return Result(message: "Library closed") }
            if args.first == "setup" { return Result(message: "Paired · schedule enabled") }
            if args.first == "accept" {
                if previous.mode == "unpaired" {
                    return launch(path, ["start"], timeout: 20, success: "Device paired · inbox started",
                                  failure: "Paired. Run personos start in the login session.")
                }
                return Result(message: "Device paired · sessions only")
            }
            if args.first == "connection" { return Result(message: "Connection enabled · existing local scope only") }
            if args.first == "folder" { return Result(message: "Folder added · check file permission on the inbox") }
            return Result(message: "Diagnostics complete")
        }
        return Result(message: "Command cancelled or unavailable.", error: true)
    }

    private static func launch(_ path: String, _ args: [String], timeout: Int, success: String, failure: String) -> Result {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = args
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return Result(message: failure, error: true) }
        let deadline = DispatchWorkItem { if child.isRunning { child.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: deadline)
        defer { deadline.cancel() }
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { return Result(message: failure, error: true) }
        return Result(message: success)
    }
}
