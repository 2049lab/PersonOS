import Foundation

enum HubChecks {
    @MainActor static func run() async throws {
        let hub = HubStore.shared
        hub.start()
        try LocalSmoke.check(hub.sources.count == 1 && hub.sources[0].isDefault, "Hub default \(hub.issue)")
        guard let profile = hub.entries.first(where: { $0.package.id == "note-exports" && $0.canInstall })
        else { throw LocalFailure("Missing offline profile") }
        await hub.install(profile)
        guard let entry = hub.entries.first(where: { $0.id == profile.id && $0.installed && !$0.active })
        else { throw LocalFailure("Install must not start a scan " + hub.issue) }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("exports-\(UUID().uuidString)")
        let child = folder.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for path in ["note.md", ".hidden.md", "other.csv", "child/nested.md"] {
            try Data("# Synthetic \(path)\nTest note.".utf8).write(to: folder.appendingPathComponent(path))
        }
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link.md"),
                                  withDestinationURL: child.appendingPathComponent("nested.md"))
        await hub.connect(entry, folder: folder)
        for _ in 0..<200 {
            if hub.entries.first(where: { $0.id == entry.id })?.status.contains("已检查") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let status = hub.entries.first(where: { $0.id == entry.id })?.status ?? ""
        try LocalSmoke.check(status.contains("新增或更新 1 条"), "Profile import \(status) \(hub.issue)")
        guard let grant = HubFolder.grant(entry) else { throw LocalFailure("Missing grant") }
        let replay = try await grant.scan(entry, previous: [:])
        try LocalSmoke.check(replay.writes == 0 && Array(replay.checkpoint.keys) == ["note.md"], "Replay/filter")
        try Data("# New\nScheduled entry".utf8).write(to: folder.appendingPathComponent("new.markdown"))
        let next = try await grant.scan(entry, previous: replay.checkpoint)
        try LocalSmoke.check(next.writes == 1 && next.checkpoint.count == 2, "Incremental collection")
        await hub.disconnect(entry)
        try LocalSmoke.check(HubFolder.grant(entry) == nil, "Folder grant survived disconnect")
        do {
            _ = try await grant.scan(entry, previous: [:])
            throw LocalFailure("Stale grant still active")
        } catch let error as LocalFailure where error.message.contains("授权") {}
        await hub.remove(entry)
        try LocalSmoke.check(hub.entries.contains { $0.id == profile.id && !$0.installed }, "Uninstall")
        guard let task = hub.entries.first(where: { $0.package.id == "task-feed" }) else {
            throw LocalFailure("Missing scheduled job collector")
        }
        await hub.install(task)
        let feed = folder.appendingPathComponent("tasks.posfeed")
        let batch = #"[{"source":"calendar","account":"sample","id":"one","title":"Meet","text":"Garden","timestamp":"2026-05-01T08:00:00Z"}]"#
        try Data(batch.utf8).write(to: feed)
        await hub.connect(task, folder: folder)
        for _ in 0..<200 {
            if hub.entries.first(where: { $0.id == task.id })?.status.contains("已检查") == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let active = hub.entries.first(where: { $0.id == task.id }),
              let permission = HubFolder.grant(active), active.status.contains("新增或更新 1 条") else {
            throw LocalFailure("Scheduled task ingestion " + hub.issue)
        }
        try Data(batch.replacingOccurrences(of: "Garden", with: "Park").utf8).write(to: feed)
        let edited = try await permission.scan(active, previous: [:])
        try LocalSmoke.check(edited.writes == 1, "Task update")
        try Data("[]".utf8).write(to: feed)
        let empty = try await permission.scan(active, previous: [:])
        try LocalSmoke.check(empty.writes == 0 && empty.failures == 0, "Empty task window")
        await hub.remove(active)
        try LocalSmoke.check(HubFolder.grant(active) == nil, "Uninstalled task retained a grant")
        print("PASS  Offline Hub, install, consent, scheduled import, task updates, scope and disconnect")
    }
}
