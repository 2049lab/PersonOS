import Foundation

// Compile only with Mac/Node/NodeLogin.swift. Keep all launchd calls in memory.
enum NodeMain { static let label = "fixture.node" }
struct LinkFailure: Error { let reason: String; init(_ reason: String) { self.reason = reason } }
struct NodeSettings {
    var interval = "5m"
    let minutes = 5
    static func read() throws -> Self { fatalError("no live settings") }
    func save() throws { fatalError("no live settings") }
}

@main enum NodeLoginCheck {
    static func rejected(_ body: () throws -> Void) {
        do { try body(); preconditionFailure("unexpected success") } catch {}
    }

    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture.plist")
        var loaded = false, failures = 0, boots = 0, stops = 0, elapsed: Double = 0
        func job(_ path: String = "/fixture/current") -> NodeLoginJob {
            NodeLoginJob(file: file, binary: path, run: { args in
                switch args[0] {
                case "print": return loaded ? 0 : 113
                case "bootout": stops += 1; loaded = false; return 0
                case "bootstrap":
                    boots += 1
                    if failures > 0 { failures -= 1; return 5 }
                    loaded = true
                    return 0
                default: fatalError()
                }
            }, wait: { elapsed += $0 })
        }
        let inbox = job()
        try inbox.start(host: true, minutes: 0)
        let original = try Data(contentsOf: file)
        let plist = try PropertyListSerialization.propertyList(from: original, format: nil) as! [String: Any]
        precondition(plist["KeepAlive"] as? Bool == true && plist["ProcessType"] == nil)
        rejected { _ = try job("/fixture/other").pauseInbox() }
        rejected { try job("/fixture/other").start(host: true, minutes: 0) }
        rejected { try inbox.start(host: false, minutes: 5) }
        precondition(stops == 0 && loaded)
        let restart = try inbox.pauseInbox()
        precondition(restart && !loaded)
        failures = 4
        try inbox.resumeInbox()
        let restored = try Data(contentsOf: file)
        precondition(loaded && boots == 6 && elapsed >= 1 && restored == original)
        loaded = false
        let resume = try inbox.pauseInbox()
        precondition(!resume && !loaded)
        failures = 100
        rejected { try inbox.resumeInbox() }
        precondition(!loaded && boots < 20 && elapsed < 10)
        let preserved = try Data(contentsOf: file)
        precondition(preserved == original)
        try FileManager.default.removeItem(at: file)
        rejected { try inbox.start(host: true, minutes: 0) }
        precondition(!FileManager.default.fileExists(atPath: file.path))
        failures = 0
        try inbox.start(host: false, minutes: 5)
        let schedule = try Data(contentsOf: file)
        let scan = try PropertyListSerialization.propertyList(from: schedule, format: nil) as! [String: Any]
        precondition(scan["StartInterval"] as? Int == 300 && scan["ProcessType"] as? String == "Background")
        rejected { _ = try inbox.pauseInbox() }
        failures = 6
        rejected { try inbox.start(host: false, minutes: 30) }
        let previous = try Data(contentsOf: file)
        precondition(loaded && previous == schedule)
        print("PASS · isolated login job identity, manual pause, delayed restart, failed bootstrap and schedule rollback")
    }
}
