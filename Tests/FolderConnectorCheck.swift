import Foundation

/// Runs without PersonOS or its databases. Only synthetic files are used.
@main @MainActor
struct FolderConnectorCheck {
    @MainActor final class Sink {
        var enabled = true, reject = false, delay = false
        var writes = [(key: String, name: String, text: String)]()
        func save(_ url: URL, _ id: String, _ name: String, _ digest: String) async throws -> Bool {
            if delay { try await Task.sleep(for: .seconds(2)) }
            try Task.checkCancellation()
            if reject { throw FolderFiles.Failure.changed }
            let text = try String(contentsOf: url, encoding: .utf8)
            precondition(digest == FolderFiles.hash(text) && url.lastPathComponent == name)
            precondition(id.hasPrefix("folder-") && id.count == 71)
            writes.append((id, name, text))
            return true
        }
    }

    static func until(_ message: String, _ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw NSError(domain: "FolderConnector", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func main() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent("storage")
        let root = home.appendingPathComponent("project"), other = home.appendingPathComponent("papers")
        let scope = FolderFiles(home: home, stores: [directory, root.appendingPathComponent("own-store")])
        let sink = Sink()
        func build() -> FolderConnector {
            FolderConnector(directory: directory, scope: scope, allowed: { await sink.enabled },
                save: { try await sink.save($0, $1, $2, $3) })
        }
        func put(_ name: String, _ text: String) throws {
            let file = root.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file, options: .atomic)
        }
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try put("main.swift", "one")
        try put("docs/test.md", "two")
        for path in ["Demo.app/ignore.txt","node_modules/ignore.js","dist/ignore.ts",".hidden/data.txt",
                     "private_key.txt","secrets.txt","auth.json","unrelated.bin","own-store/skip.md"] {
            try put(path, "not for import")
        }
        let outside = other.appendingPathComponent("separate.txt")
        try Data("separate".utf8).write(to: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: other)
        try fm.linkItem(at: outside, to: root.appendingPathComponent("hard.txt"))
        for forbidden in [home, directory, root.appendingPathComponent(".hidden"), root.appendingPathComponent("escape")] {
            precondition((try? scope.validate(forbidden)) == nil)
        }
        let c = build()
        c.start()
        try await until("Permission check") { !c.paused }
        c.addFolder(root)
        precondition(c.pending != nil && sink.writes.isEmpty && c.folders.isEmpty)
        c.connect(root)
        try await until("Initial scan") { c.progress.isEmpty }
        precondition(c.issue.isEmpty && c.problems.isEmpty && c.folders.count == 1, "\(c.issue) \(c.problems)")
        precondition(Set(sink.writes.map(\.text)) == ["one","two"], "\(sink.writes)")
        let id = c.folders[0].id, key = sink.writes.first { $0.name == "main.swift" }!.key
        c.connect(root.appendingPathComponent("docs"))
        precondition(!c.issue.isEmpty && c.folders.count == 1)
        for _ in 0..<6 { c.enqueue(id) }
        try await until("Unchanged scan") { c.progress.isEmpty }
        precondition(sink.writes.count == 2)
        try put("main.swift", "three")
        try await until("Live event") { sink.writes.last?.text == "three" && c.progress.isEmpty }
        precondition(sink.writes.last?.key == key)
        let moved = root.appendingPathComponent("docs/moved.swift")
        try fm.moveItem(at: root.appendingPathComponent("main.swift"), to: moved)
        c.enqueue(id)
        try await until("Move") { c.progress.isEmpty }
        precondition(sink.writes.last?.key == key && sink.writes.last?.name == "moved.swift")
        try fm.removeItem(at: moved)
        c.enqueue(id)
        try await until("Deletion") { c.progress.isEmpty }
        precondition(c.folders[0].missing == 1 && sink.writes.count == 4)
        c.setEnabled(id, false)
        try put("later.py", "four")
        c.refresh()
        try await Task.sleep(for: .milliseconds(850))
        precondition(sink.writes.count == 4)
        c.stop()
        let restored = build()
        restored.start()
        try await until("Reload") { !restored.paused }
        precondition(restored.folders.first?.enabled == false)
        restored.setEnabled(id, true)
        try await until("Catch up") { restored.progress.isEmpty }
        precondition(sink.writes.count == 5 && sink.writes.last?.text == "four")
        sink.enabled = false
        restored.resume()
        try put("another.kt", "five")
        try await Task.sleep(for: .milliseconds(850))
        precondition(restored.paused && sink.writes.count == 5)
        sink.enabled = true
        sink.reject = true
        restored.resume()
        try await until("Failed import") { restored.folders.first?.failed == 1 }
        sink.reject = false
        restored.enqueue(id)
        try await until("Retry") { restored.progress.isEmpty }
        precondition(sink.writes.last?.text == "five" && restored.folders[0].failed == 0)
        try fm.removeItem(at: root.appendingPathComponent("hard.txt"))
        restored.connect(other)
        try await until("Second directory") { restored.progress.isEmpty }
        precondition(restored.folders.count == 2 && sink.writes.count == 7)
        let count = sink.writes.count
        sink.delay = true
        try put("later.go", "discard")
        restored.enqueue(id)
        try await Task.sleep(for: .milliseconds(100))
        restored.disconnect(id)
        try await Task.sleep(for: .milliseconds(900))
        precondition(sink.writes.count == count && restored.folders.count == 1)
        restored.stop()
        let previousRoot = home.appendingPathComponent("previous")
        try fm.moveItem(at: root, to: previousRoot)
        try put("unrelated.go", "not authorized")
        do {
            _ = try await scope.reconcile(root, id: id, records: [:], save: { _, _, _, _ in
                preconditionFailure("A replacement directory inherited old consent")
            }, progress: { _, _, _ in })
            preconditionFailure("Expected a changed directory identity")
        } catch FolderFiles.Failure.moved {}
        print("PASS explicit approval, exclusions, real file events, rename, replacement, retention, permissions and restart")
    }
}
