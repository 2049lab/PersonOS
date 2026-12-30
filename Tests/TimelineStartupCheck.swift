import Foundation
import Combine

/// Cold launch against a disposable archive just larger than one worker reply.
@MainActor @main enum TimelineStartupCheck {
    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path)
        let today = Dates.cal.startOfDay(for: Date()).timeIntervalSince1970 + 3600
        let worker = KristalArchive()
        for i in 0..<129 {
            let note = Capture(id: "note-\(i)", kind: "journal", url: "", title: "Sample",
                               text: String(repeating: "x", count: 1500), source: "Notes",
                               created: today + Double(i), updated: today + Double(i))
            _ = try worker.call(.init(op: "put", channel: "manual", capture: note))
        }
        let store = LocalStore.shared
        try await store.purgeDeletedJournals()
        _ = try await store.sourcePermissions()
        let files = try await store.folderImportAllowed()
        precondition(files)
        try await store.policyDB().run("INSERT OR REPLACE INTO policy VALUES('files','off')")
        let paused = try await store.folderImportAllowed()
        precondition(!paused)
        let cold = try await store.policyDB().run("SELECT count(*) AS n FROM originals")
        guard cold.first?["n"] == "0" else {
            throw LocalFailure("Permission checks opened the full timeline before the first window")
        }

        let model = PersonModel()
        let day = Dates.day(model.selected)
        var batches: [Int] = []
        let observer = model.$timeline.sink { window in
            guard let items = window.page(for: day)?.byDay[day], !items.isEmpty else { return }
            if window.version == nil {
                precondition(items.first?.id == "note-128" && items.last?.id == "note-1")
                precondition(items.allSatisfy { $0.capture?.text.count == 1200 })
            }
            batches.append(items.count)
        }
        defer { observer.cancel() }
        model.reload()
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while model.fetching || model.timeline.version == nil {
            guard ContinuousClock.now < deadline else { throw LocalFailure("Cold timeline timed out") }
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(batches.first == 128 && batches.last == 129)
        precondition(model.timeline.index.dayCounts[day] == 129 && store.startup.recent == nil)
        precondition(model.timelineRecords.events.last?.id == "note-0")
        print("PASS  bounded first screen followed by the complete authorized timeline")

        // The worker releases its lease between pages. Simulate a deletion from
        // another process and check that the superseded preview is withdrawn.
        let reader = try Archive(loadOriginals: false)
        var counts = [Int]()
        var removal: Result<ArchiveReply, Error>?
        try reader.refresh { summaries in
            counts.append(summaries.count)
            if counts.count == 1 {
                removal = Result { try worker.call(.init(op: "remove", id: "note-128", channel: "manual")) }
            }
        }
        _ = try removal?.get()
        let removed = try reader.get("note-128")
        let remaining = try reader.db.run("SELECT count(*) AS n FROM originals")
        precondition(counts == [128, 0] && removed == nil && remaining.first?["n"] == "128")
        print("PASS  superseded preview withdrawn before retrying a concurrent deletion")

        // A background reader may already have a projection when another
        // process writes and a newly opened timeline requests its first window.
        let update = Capture(id: "note-129", kind: "journal", url: "", title: "Sample",
                             text: "New", source: "Notes", created: today + 129, updated: today + 129)
        _ = try worker.call(.init(op: "put", channel: "manual", capture: update))
        let reopened = PersonModel()
        var firstRows = [String]()
        let subscription = reopened.$timeline.sink { window in
            guard let first = window.page(for: day)?.byDay[day]?.first else { return }
            firstRows.append((window.version == nil ? "preview " : "complete ") + first.id)
        }
        defer { subscription.cancel() }
        reopened.reload()
        let retryDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while reopened.fetching || reopened.timeline.version == nil {
            guard ContinuousClock.now < retryDeadline else { throw LocalFailure("Reopened timeline timed out") }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard firstRows.first == "preview note-129", firstRows.last == "complete note-129",
              reopened.timeline.index.dayCounts[day] == 129 else {
            throw LocalFailure("Reopened timeline missed the new first page: \(firstRows)")
        }
        precondition(store.startup.recent == nil)
        print("PASS  first window after an external write gets the new preview")
    }
}
