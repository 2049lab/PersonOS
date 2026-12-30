import Foundation

@main struct WorkerRecovery {
    static func main() {
        do { try runChecks() }
        catch { failCheck("Unexpected error (\(type(of: error)))") }
    }

    private static func runChecks() throws {
        let home = Library.support
        func mode(_ name: String) throws {
            try name.write(to: home.appendingPathComponent("scenario"), atomically: true, encoding: .utf8)
        }
        func count(_ name: String) throws -> Int {
            Int(try String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? 0
        }
        let domain = "org.example.personos.worker." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        guard !WorkspaceRun.begin(defaults), WorkspaceRun.begin(defaults) else { exit(14) }
        WorkspaceRun.end(defaults)
        guard !WorkspaceRun.begin(defaults) else { exit(15) }
        let archive = KristalArchive()
        try mode("exit")
        do {
            let reply = try archive.call(.init(op: "page", revision: "private-token", page: 3))
            guard reply.revision == "private-token", try count("exit") == 2 else { exit(2) }
        } catch {
            print("FAIL unexpected exit did not reconnect:", error.localizedDescription)
            exit(1)
        }
        try mode("partial")
        _ = try archive.call(.init(op: "dialogue", id: "private-id"))
        guard try count("partial") == 2 else { exit(3) }

        try mode("slow")
        let slow = KristalArchive(timeout: 1)
        _ = try slow.call(.init(op: "page"))
        guard try count("slow") == 2 else { exit(4) }
        let recovered = ArchiveHealth.report()
        guard recovered.contains("timeout  recovered"), recovered.contains("closed  recovered") else { exit(5) }
        for (name, op) in [("permanent","page"), ("bad","page"), ("write","put"),
                           ("delete","remove"), ("migrate","migrate")] {
            try mode(name)
            do {
                _ = try archive.call(.init(op: op, id: "private-tag", path: "/private-file"))
                exit(6)
            } catch let error as ArchiveUnavailable {
                guard error.readOnly == (op == "page"), try count(name) == (op == "page" ? 2 : 1) else { exit(7) }
            }
        }
        try mode("changed")
        do { _ = try archive.call(.init(op: "page")); exit(8) } catch is IndexRevisionChanged {}
        try mode("error")
        do { _ = try archive.call(.init(op: "page")); exit(9) } catch is LocalFailure {}
        guard try count("changed") == 1, try count("error") == 1 else { exit(10) }
        let text = ArchiveHealth.report()
        guard !text.contains("private"), !text.contains(home.path), text.contains("save  closed  unconfirmed"),
              text.contains("invalidReply  failed") else { exit(11) }
        for _ in 0..<22 { ArchiveHealth.record(.page, .timeout, .recovered) }
        let url = home.appendingPathComponent("ArchiveHealth.json")
        let modeBits = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        guard ArchiveHealth.report().split(separator: "\n").count == 21, modeBits?.intValue == 0o600 else { exit(12) }
        ArchiveHealth.clear()
        guard !FileManager.default.fileExists(atPath: url.path) else { exit(13) }
        print("PASS · EOF, partial response, deadline, bounded retries, write/delete/migration never replayed")
        print("PASS · revision errors, worker errors, private diagnostics, 0600 permissions, capacity and deletion")
    }
}
