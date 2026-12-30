import Foundation

/// Let launchd schedule short-lived scans. The receiver alone needs a resident process.
enum NodeLogin {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    static let file = folder.appendingPathComponent(NodeMain.label + ".plist")
    static var enabled: Bool { !isolated && FileManager.default.fileExists(atPath: file.path) }
    private static var isolated: Bool { ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil }
    static func update(_ value: String) throws {
        let original = try NodeSettings.read()
        var next = original
        next.interval = value
        try next.save()
        if enabled {
            do { try start(host: false) }
            catch {
                try? original.save()
                try? start(host: false)
                throw error
            }
        }
        print("  PersonOS   /   Every \(next.minutes) minutes")
    }
    private static func run(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private static func job() throws -> NodeLoginJob {
        guard !isolated, let binary = Bundle.main.executableURL?.resolvingSymlinksInPath().path
        else { throw LinkFailure("Start from the installed binary.") }
        return NodeLoginJob(file: file, binary: binary, run: run, wait: Thread.sleep(forTimeInterval:))
    }

    static func pauseInbox() throws -> NodeLoginJob? {
        guard !isolated else { return nil }
        let item = try job()
        return try item.pauseInbox() ? item : nil
    }

    static func isLoaded() throws -> Bool { try !isolated && job().loaded() }

    static func start(host: Bool) throws {
        let item = try job()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let minutes = host ? 0 : try NodeSettings.read().minutes
        try item.start(host: host, minutes: minutes)
        print("  PersonOS   /   " + (host ? "Inbox enabled · Tailscale only" : "Capture enabled · every \(minutes) min"))
    }

    static func stop() throws {
        guard !isolated else { return }
        _ = try job().unload()
        if enabled { try FileManager.default.removeItem(at: file) }
        print("  PersonOS   /   Stopped")
    }
}

/// Keep a registered job's exact installation and schedule through maintenance.
struct NodeLoginJob {
    let file: URL
    let binary: String
    let run: ([String]) throws -> Int32
    let wait: (TimeInterval) -> Void
    private var domain: String { "gui/\(getuid())" }
    private var service: String { domain + "/" + NodeMain.label }

    func loaded() throws -> Bool { try run(["print", service]) == 0 }

    private func existing(host: Bool) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else {
            guard try !loaded() else { throw LinkFailure("A different login item is loaded. Stop it first.") }
            return nil
        }
        let data = try Data(contentsOf: file)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard plist?["Label"] as? String == NodeMain.label,
              plist?["ProgramArguments"] as? [String] == [binary, host ? "serve" : "sync"] else {
            throw LinkFailure("Another installation exists. Use that copy or stop it first.")
        }
        return data
    }

    func pauseInbox() throws -> Bool {
        guard try existing(host: true) != nil else { return false }
        return try unload()
    }

    func resumeInbox() throws {
        guard try existing(host: true) != nil else { throw LinkFailure("Inbox login item was removed.") }
        try bootstrap()
    }

    func unload() throws -> Bool {
        guard try loaded() else { return false }
        guard try run(["bootout", service]) == 0 else { throw LinkFailure("Unable to stop the login item.") }
        return true
    }

    private func bootstrap() throws {
        // launchd can still be retiring the old job after bootout returns. A
        // successful print at that point can refer to the departing process.
        for delay in [0.0, 0.1, 0.2, 0.4, 0.8, 1.2] {
            if delay > 0 { wait(delay) }
            let result = try run(["bootstrap", domain, file.path])
            if result == 0 { return }
            if result != EIO { break }
        }
        throw LinkFailure("Cannot load the login item. Check the signed-in session and run personos start again.")
    }

    func start(host: Bool, minutes: Int) throws {
        let original = try existing(host: host)
        var plist: [String: Any] = [
            "Label": NodeMain.label, "ProgramArguments": [binary, host ? "serve" : "sync"],
            "RunAtLoad": true, "ThrottleInterval": 30,
        ]
        if host {
            // Interactive library reads race a network deadline. Only scheduled scans can wait for idle I/O.
            plist["KeepAlive"] = true
        } else {
            plist["ProcessType"] = "Background"
            plist["StartInterval"] = minutes * 60
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        if original == data {
            if try !loaded() { try bootstrap() }
            return
        }
        if let original {
            let restart = try unload()
            do {
                try data.write(to: file, options: .atomic)
                try bootstrap()
            } catch {
                try original.write(to: file, options: .atomic)
                if restart { try bootstrap() }
                throw error
            }
        } else {
            try data.write(to: file, options: .withoutOverwriting)
            do { try bootstrap() }
            catch {
                try FileManager.default.removeItem(at: file)
                throw error
            }
        }
    }
}
