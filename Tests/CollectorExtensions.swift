import Foundation

@main enum CollectorExtensions {
    static func check(_ value: Bool, _ reason: String) throws {
        if !value { throw LocalFailure(reason) }
    }

    static func repositoryGrants() throws {
        try check(HubRepositories.validAuthors("dev@example.org, code+me@localhost", multiple: true), "Two authors")
        for invalid in ["a@b, a@B", "one", "a@b,", "a@b,@abc", "a@b, c@d,e@f,g@h,i@j,k@l", "a b@c"] {
            try check(!HubRepositories.validAuthors(invalid, multiple: true), "Invalid author set")
        }
        try check(!HubRepositories.validAuthors("a@b,c@d", multiple: false), "Legacy accepts one address")
        try check(InstanceGrant.account("audiobookshelf", base: "https://audio.example.org/listen", scope: "") ==
                  "https://audio.example.org/listen", "Audiobookshelf needs a server only")
        try check(InstanceGrant.account("audiobookshelf", base: "https://audio.example.org", scope: "user") == nil,
                  "Audiobookshelf must derive the account from the signed-in listener")
        try check(InstanceGrant.account("linkding", base: "https://Example.org:443/sub/", scope: "desk") ==
            "https://example.org/sub#desk", "Normalized instance and label")
        for base in ["", "https://abc#new", "http://host", "https://user@server", "https://host/?secret"] {
            try check(InstanceGrant.account("memos", base: base, scope: "") == nil, "Invalid address")
        }
        try check(InstanceGrant.account("home-assistant", base: "https://example.org", scope: "") == nil,
                  "No implicit access to all entities")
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

    @MainActor private static func plannerPreferences(_ defaults: UserDefaults) throws {
        let planner = PlannerStore(defaults: defaults)
        try check(!planner.enabled && planner.selections.values.allSatisfy { $0.isEmpty },
                  "A fresh profile must not select any calendars or lists")
        for kind in PlannerKind.allCases { planner.select(kind, ids: []) }
        let reopened = PlannerStore(defaults: defaults)
        try check(!reopened.enabled && reopened.selections.values.allSatisfy { $0.isEmpty },
                  "Empty planner selections must remain disabled after restart")

        let visible = [PlannerCalendar(id: "kept", name: "Team"), PlannerCalendar(id: "new", name: "Garden"),
                       PlannerCalendar(id: "other", name: "Garden")]
        let saved: Set<String> = ["gone", "kept"]
        try check(PlannerView.updatedSelection(saved, lists: visible, id: "new", enabled: true) == ["kept", "new"],
                  "A deleted list blocked a new selection or silently selected a same-named list")
        try check(PlannerView.updatedSelection(saved, lists: visible, id: "kept", enabled: false) == [],
                  "A deleted list blocked deselecting the last visible list")
        try check(PlannerView.updatedSelection(["gone"], lists: visible, id: "new", enabled: true) == ["new"],
                  "An entirely obsolete selection could not be replaced")
        try check(PlannerView.updatedSelection(saved, lists: visible, id: "gone", enabled: true) == nil,
                  "A stale checkbox must not change the saved selection")
    }

    // Exercise the production mapping without asking EventKit for access to the host Mac.
    private static func plannerRecords(_ store: LocalStore) async throws {
        let now = Date(timeIntervalSince1970: 1_767_312_000)
        let window = try PlannerWindow(ids: ["garden"], now: now, zone: TimeZone(secondsFromGMT: 0)!)
        func event(at start: Date) -> PlannerRecord? {
            window.event(list: "garden", item: "spring", title: "Seed exchange", from: start,
                         to: start.addingTimeInterval(3600), allDay: false, occurrence: nil)
        }
        let due = window.calendar.dateComponents([.year, .month, .day], from: now.addingTimeInterval(86400))
        guard let original = event(at: now), let moved = event(at: now.addingTimeInterval(7200)),
              let pending = window.reminder(list: "garden", item: "spring", title: "Order seeds",
                                            due: due, completed: false, finished: nil),
              let completed = window.reminder(list: "garden", item: "spring", title: "Order seeds",
                                              due: due, completed: true, finished: now) else {
            throw LocalFailure("Missing in-window planner fixtures")
        }
        try check(original.archiveID == moved.archiveID && pending.archiveID == completed.archiveID &&
                  original.archiveID != pending.archiveID, "Planner identity changed or crossed kinds")
        try check(try await store.savePlanner([original, original], kind: .events) == 1, "Duplicate event in first batch")
        try check(try await store.savePlanner([pending], kind: .reminders) == 1, "First reminder")
        let fresh = LocalStore()
        try check(try await fresh.savePlanner([original], kind: .events) == 0, "Replayed event")
        try check(try await fresh.savePlanner([pending], kind: .reminders) == 0, "Replayed reminder")
        try check(try await fresh.savePlanner([moved], kind: .events) == 1, "Missed event reschedule")
        try check(try await fresh.savePlanner([completed], kind: .reminders) == 1, "Missed reminder completion")
        let updated = try await store.one(original.archiveID)?.capture
        let finished = try await store.one(pending.archiveID)?.capture
        try check(updated?.occurred == moved.occurred.timeIntervalSince1970 && updated?.text == moved.text,
                  "Event retained an obsolete time")
        try check(finished?.occurred == now.timeIntervalSince1970 && finished?.text == completed.text &&
                  completed.text.contains("已完成"), "Reminder did not move from due time to completion")
        try await fresh.access("files", enable: false)
        do {
            _ = try await fresh.savePlanner([original], kind: .events)
            throw CancellationError()
        } catch is LocalFailure {}
        try await fresh.access("files", enable: true)
        try check(try await fresh.one(original.archiveID)?.capture?.text == moved.text,
                  "Planner write reached the archive after access was disabled")
        try await fresh.remove(original.archiveID)
        try await fresh.remove(pending.archiveID)
        let reopened = LocalStore()
        try check(try await reopened.savePlanner([original], kind: .events) == 0, "Deleted event was restored")
        try check(try await reopened.savePlanner([pending], kind: .reminders) == 0, "Deleted reminder was restored")
        try check(try await reopened.one(original.archiveID) == nil, "Deleted event retained")
        try check(try await reopened.one(pending.archiveID) == nil, "Deleted reminder retained")
        print("PASS native planner opt-in, replay, reschedule, completion, permission and deletion")
    }

    @MainActor static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try repositoryGrants()
        try plannerPreferences(defaults)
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
        try await plannerRecords(store)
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
