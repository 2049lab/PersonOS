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
    private static var domain: String { "gui/\(getuid())" }
    private static var service: String { domain + "/" + NodeMain.label }

    private static func run(_ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    static func start(host: Bool) throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil,
              let binary = Bundle.main.executableURL?.resolvingSymlinksInPath().path
        else { throw LinkFailure("Start from the installed binary.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let minutes = host ? 0 : try NodeSettings.read().minutes
        var plist: [String: Any] = [
            "Label": NodeMain.label, "ProgramArguments": [binary, host ? "serve" : "sync"],
            "ProcessType": "Background", "RunAtLoad": true, "ThrottleInterval": 30,
        ]
        if host { plist["KeepAlive"] = true } else { plist["StartInterval"] = minutes * 60 }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        if enabled, try Data(contentsOf: file) != data {
            let previous = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
            guard previous?["ProgramArguments"] as? [String] == plist["ProgramArguments"] as? [String] else {
                throw LinkFailure("Another installation exists. Stop it first.")
            }
            try stop()
        }
        if !enabled { try data.write(to: file, options: .withoutOverwriting) }
        if try !run(["print", service]) && !run(["bootstrap", domain, file.path]) {
            throw LinkFailure("Sign in to the desktop and allow the login item, then run start again.")
        }
        print("  PersonOS   /   " + (host ? "Inbox enabled · Tailscale only" : "Capture enabled · every \(minutes) min"))
    }

    static func stop() throws {
        guard !isolated else { return }
        if try run(["print", service]) && !run(["bootout", service]) {
            throw LinkFailure("Unable to stop the login item.")
        }
        if enabled { try FileManager.default.removeItem(at: file) }
        print("  PersonOS   /   Stopped")
    }
}
