import Foundation

// Compile with NodeLoginJob and NodeInstallation only. No live launchctl or credential calls.
enum NodeMain { static let label = "fixture.node" }
struct LinkFailure: Error { let reason: String; init(_ reason: String) { self.reason = reason } }

@main enum NodeLoginCheck {
    static func rejected(_ body: () throws -> Void) {
        do { try body(); preconditionFailure("Unexpected success") } catch {}
    }

    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture.plist")
        let standalone = folder.appendingPathComponent("Old worker/personos-node")
        let embedded = folder.appendingPathComponent("New App.app/Contents/Helpers/personos-node")
        precondition(NodeInstallation.root(for: standalone).path == standalone.deletingLastPathComponent().path)
        precondition(NodeInstallation.root(for: embedded).path.hasSuffix("New App.app/Contents"))
        let protected = ["identity", "node.json", "role.json", "queue.sqlite"].map { folder.appendingPathComponent($0) }
        for url in protected { try Data(url.lastPathComponent.utf8).write(to: url) }
        var loaded: [String]?, running = false, failure: Int32?, denied = false
        var failures = 0, boots = 0, stops = 0, elapsed: Double = 0
        var trusted = true, idle = true
        func plist() throws -> [String: Any] {
            try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: Any]
        }
        func job(_ image: URL, build: String? = nil) -> NodeLoginJob {
            NodeLoginJob(file: file, binary: image.path, build: build, run: { args in
                switch args[0] {
                case "print":
                    if let failure { return .init(code: failure) }
                    guard let loaded else { return .init(code: 113) }
                    return .init(code: 0, output: """
                        gui/0/fixture.node = {
                            path = \(file.path)
                            state = \(running ? "running" : "not running")
                            program = \(loaded[0])
                            arguments = {
                                \(loaded[0])
                                \(loaded[1])
                            }
                        }
                        """)
                case "bootout":
                    stops += 1
                    if denied { return .init(code: 1) }
                    loaded = nil
                    return .init(code: 0)
                case "bootstrap":
                    boots += 1
                    precondition(loaded == nil && args.last == file.path)
                    if failures > 0 { failures -= 1; return .init(code: EIO) }
                    loaded = try plist()["ProgramArguments"] as? [String]
                    return .init(code: 0)
                default: fatalError()
                }
            }, wait: { elapsed += $0 }, idle: { idle }, trusted: { _ in trusted })
        }

        let cli = job(standalone), app = job(embedded, build: "24")
        let next = job(embedded, build: "25")
        failure = 1
        rejected { try app.start(host: false, minutes: 5) }
        failure = nil
        loaded = [standalone.path, "sync"]
        rejected { try app.stop() }
        rejected { try app.start(host: false, minutes: 5) }
        loaded = nil
        idle = false
        rejected { try app.start(host: false, minutes: 5) }
        idle = true
        precondition(stops == 0 && boots == 0)
        failures = 20
        rejected { try app.start(host: true, minutes: 0) }
        precondition(!fm.fileExists(atPath: file.path) && boots == 6 && elapsed < 5)
        failures = 0
        try cli.start(host: true, minutes: 0)
        let original = try Data(contentsOf: file)
        let inbox = try cli.snapshot()
        precondition(inbox.command == "serve" && inbox.loaded)
        rejected { _ = try app.pauseInbox() }
        rejected { try app.start(host: true, minutes: 0) }
        rejected { try app.stop() }
        rejected { try app.start(host: false, minutes: 5, adopting: true, expected: inbox) }
        rejected { try app.start(host: true, minutes: 0, adopting: true) }
        rejected { try app.start(host: true, minutes: 0, adopting: true, expected: inbox) { throw LinkFailure("vault") } }
        trusted = false
        rejected { try app.start(host: true, minutes: 0, adopting: true, expected: inbox) }
        trusted = true
        loaded = [embedded.path, "serve"]
        rejected { try app.start(host: true, minutes: 0, adopting: true, expected: inbox) }
        loaded = [standalone.path, "serve"]
        precondition(stops == 0)
        let paused = try cli.pauseInbox()!
        precondition(loaded == nil)
        failures = 4
        try cli.resumeInbox(paused)
        let restored = try Data(contentsOf: file)
        precondition(restored == original && loaded == [standalone.path, "serve"])
        denied = true
        rejected { try app.start(host: true, minutes: 0, adopting: true, expected: inbox) }
        denied = false
        failures = 6
        rejected { try app.start(host: true, minutes: 0, adopting: true, expected: inbox) }
        let rollback = try cli.snapshot()
        precondition(rollback == inbox)
        try app.start(host: true, minutes: 0, adopting: true, expected: inbox)
        let bundled = try app.snapshot()
        precondition(bundled.build == "24" && bundled.loaded && loaded == [embedded.path, "serve"])
        let attempts = boots
        try app.start(host: true, minutes: 0)
        precondition(boots == attempts)
        try next.start(host: true, minutes: 0, expected: bundled)
        let updated = try next.snapshot()
        precondition(updated.build == "25" && updated.loaded && attempts + 1 == boots)
        rejected { try next.stop(expected: bundled) }
        rejected { try cli.stop() }
        try next.stop(expected: updated)
        precondition(loaded == nil && !fm.fileExists(atPath: file.path))

        try cli.start(host: false, minutes: 30)
        let schedule = try cli.snapshot()
        precondition(schedule.interval == 1800)
        rejected { _ = try cli.pauseInbox() }
        running = true
        rejected { try app.start(host: false, minutes: 30, adopting: true, expected: app.snapshot()) }
        running = false
        failures = 6
        rejected { try cli.start(host: false, minutes: 60) }
        let preserved = try cli.snapshot()
        precondition(preserved == schedule)
        loaded = nil
        let manual = try cli.snapshot()
        precondition(manual.revision(mode: "node") != schedule.revision(mode: "node"))
        failures = 6
        rejected { try app.start(host: false, minutes: 5, adopting: true, expected: manual) }
        let unloaded = try app.snapshot()
        precondition(unloaded == manual && loaded == nil)
        try app.start(host: false, minutes: 5, adopting: true, expected: manual)
        let migrated = try app.snapshot()
        precondition(migrated.interval == 1800 && migrated.loaded)
        var other = try plist()
        other["Program"] = "/fixture/unknown"
        let unexpected = try PropertyListSerialization.data(fromPropertyList: other, format: .xml, options: 0)
        try unexpected.write(to: file)
        rejected { try app.stop() }
        let untouched = try Data(contentsOf: file)
        precondition(untouched == unexpected && loaded != nil)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: protected[0])
        rejected { try app.stop() }
        for url in protected {
            let data = try Data(contentsOf: url)
            precondition(data == Data(url.lastPathComponent.utf8))
        }
        print("PASS · isolated ownership, confirmation, access preflight, delayed bootstrap, rollback, upgrade and queue")
    }
}
