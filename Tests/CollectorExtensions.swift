import Foundation

@main enum CollectorExtensions {
    static func check(_ value: Bool, _ reason: String) throws {
        if !value { throw LocalFailure(reason) }
    }

    static func repositoryGrants() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let git = root.appendingPathComponent(".git")
        try fm.createDirectory(at: git, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let grant = try HubRepositories.fingerprint([root.path])
        let request = ["account": "test@example.org", "repositoryGrant": grant,
                       "repositories": String(decoding: try JSONEncoder().encode([root.path]), as: UTF8.self)]
        var payload = request
        try HubRepositories.verify(&payload)
        try check(payload == request.filter { $0.key != "repositoryGrant" }, "Unexpected repository payload")
        let moved = root.appendingPathComponent("elsewhere")
        try fm.moveItem(at: git, to: moved)
        try fm.createDirectory(at: git, withIntermediateDirectories: false)
        var stale = request
        do {
            try HubRepositories.verify(&stale)
            throw CancellationError()
        } catch is LocalFailure {}
        try fm.removeItem(at: git)
        try fm.createSymbolicLink(at: git, withDestinationURL: moved)
        do {
            _ = try HubRepositories.fingerprint([root.path])
            throw CancellationError()
        } catch is LocalFailure {}
        print("PASS repository selection, scoped payload, checkout replacement and link rejection")
    }

    @MainActor static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try repositoryGrants()
        let config = AppActivityStore(defaults: defaults)
        try check(!config.enabled && config.today.isEmpty, "Activity must be opt-in")
        config.exclude(bundleID: "org.example.Test", name: "Test")
        let loaded = AppActivityStore(defaults: defaults)
        try check(loaded.excluded["org.example.test"] == "Test", "Persist app exclusions")
        loaded.include(bundleID: "org.example.Test")
        try check(loaded.excluded.isEmpty, "Remove exclusion")
        let hub = HubStore.shared
        await hub.start()?.value
        let directory = HubBrowser(category: .automation).listing(hub.entries, query: "屏幕使用时间")
        try check(directory.groups[.automation]?.contains { $0.native == .appActivity && $0.bundled } == true,
                  "Native activity entry is not discoverable")
        try check(hub.entries.allSatisfy { !$0.snapshotUsesCLIAccount }, "Unexpected custom CLI authorization")
        let fixture = Data(#"""
        {"id":"sample","source":{"id":"sample","name":"Team","address":"","isDefault":false,"issue":""},
         "package":{"id":"example","name":"Calendar","version":"0.1.0","platforms":["macos"],
           "permissions":["local-client","network"],"sources":["calendar"],"collection":["scheduled"],
           "capabilities":["sync"],"runtime":{"type":"python-worker-v1","files":{
           "connectors/example/collect.py":"test","connectors/example/cli_account.py":"test"}}},
         "installed":true,"bundled":false,"canInstall":false,"updateAvailable":false,
         "reason":"","digest":"fixture","isLocal":true,"active":false,"status":""}
        """#.utf8)
        let sample = try JSONDecoder().decode(HubEntry.self, from: fixture)
        try check(sample.snapshotUsesCLIAccount && !sample.needsExport
                  && HubCategory.category(for: sample) == .organize, "CLI calendar profile")
        print("PASS native activity opt-in, exclusions, local CLI and catalog routing")

        let store = LocalStore()
        let day = "2026-01-02"
        let row = AppActivityUsage(day: day, bundleID: "org.example.garden", name: "Garden", seconds: 120)
        let batch = UUID()
        try check(try await store.saveActivity([row], batch: batch), "First activity")
        try check(try await !store.saveActivity([row], batch: batch), "Retry double-counted")
        let tomorrow = AppActivityUsage(day: "2026-01-03", bundleID: row.bundleID, name: row.name, seconds: 10)
        try await store.saveActivity([row, tomorrow], batch: UUID())
        let fresh = LocalStore()
        let entries = try await fresh.activityTotals(day)
        try check(entries.count == 1 && entries.first?.seconds == 240, "Daily totals after reopen")
        try check(try await fresh.activityTotals(tomorrow.day) == [tomorrow], "Midnight split")
        let original = try await fresh.one(AppActivityDay.key(day))
        try check(original != nil, "Missing timeline entry")
        try await fresh.access("files", enable: false)
        do {
            try await fresh.saveActivity([row], batch: UUID())
            throw CancellationError()
        } catch is LocalFailure {}
        try await fresh.access("files", enable: true)
        try check(try await fresh.activityTotals(day) == entries, "Write after revocation")
        try await fresh.remove(AppActivityDay.key(day))
        try check(try await !fresh.saveActivity([row], batch: UUID()), "Recreated a deleted day")
        try check(try await fresh.activityTotals(day).isEmpty, "Counters survived deletion")
        print("PASS day aggregation, retries, archive reopen, time boundaries, permission and deletion")
    }
}
