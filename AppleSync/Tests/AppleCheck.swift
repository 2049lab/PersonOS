import CryptoKit
import Foundation

@main struct AppleCheck {
    @MainActor static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        let temp = URL(fileURLWithPath: environment["PERSONOS_HOME"]!, isDirectory: true)
        let sync = PersonAppleSync()
        sync.start()
        sync.enable()
        precondition(!sync.enabled && !sync.ready && !sync.busy && !AppleCloudKit.available)
        precondition((try? AppleCloudKit()) == nil)
        sync.stop()

        let item = AppleNote(id: UUID(), title: "Fiction", text: "Never write in plaintext #读书/小说", source: "Test",
                             created: Date(), updated: Date())
        let paths = CloudTagIndex.collect([item.text, "child #读书/科普 #读书/小说"])
        precondition(paths.contains("读书") && paths.contains("读书/小说"))
        precondition(ContextTags.matches("读书", in: item.text))
        precondition(!ContextTags.matches("读", in: item.text))
        precondition(ContextTags.suggestions(for: "读书/", paths: paths).count == 2)

        var replica = AppleReplica()
        let first = AppleRevision(id: item.id, note: item)
        try replica.enqueue(first)
        precondition(replica.notes == [item] && replica.ready.count == 1)
        let cache = AppleCache(folder: temp.appendingPathComponent("sealed"), owner: "owner", key: SymmetricKey(size: .bits256))
        try cache.save(replica)
        let saved = try cache.load()
        precondition(saved == replica)
        let path = cache.folder.appendingPathComponent("owner.bin")
        let encrypted = try Data(contentsOf: path)
        precondition(encrypted.range(of: Data(item.text.utf8)) == nil)
        let wrong = AppleCache(folder: cache.folder, owner: "owner", key: SymmetricKey(size: .bits256))
        precondition((try? wrong.load()) == nil)
        var corrupt = encrypted
        corrupt[corrupt.startIndex] ^= 1
        try corrupt.write(to: path)
        precondition((try? cache.load()) == nil)
        replica.merge([first])
        precondition(replica.queue.isEmpty && replica.notes == [item])
        var copy = item
        copy.text = "Offline revision"
        let local = AppleRevision(id: item.id, note: copy)
        try replica.enqueue(local)
        replica.cursor = Data([1, 2, 3])
        try cache.save(replica)
        let resumed = try cache.load()
        precondition(resumed == replica && resumed.ready.first?.base == first.version)
        var cancelling = resumed
        try cancelling.cancel(resumed.ready[0])
        precondition(cancelling.notes == [item] && cancelling.ready.isEmpty)
        try cancelling.enqueue(AppleRevision(id: item.id, note: nil))
        precondition((try? cancelling.cancel(resumed.ready[0])) == nil)
        try cancelling.cancel(cancelling.ready[0])
        precondition(cancelling.notes == [item])
        var other = item
        other.text = "Update on a second device"
        let second = AppleRevision(id: item.id, note: other)
        replica.merge([second])
        guard let pending = replica.conflicts.first else { fatalError("Expected a conflict") }
        precondition(replica.ready.isEmpty && replica.notes == [copy])
        precondition((try? replica.resolve(pending, against: first.version, using: .local)) == nil)

        precondition((try? replica.cancel(pending)) == nil)
        var localWins = replica
        try localWins.resolve(pending, against: second.version, using: .local)
        precondition(localWins.ready.first?.base == second.version)
        localWins.merge([local])
        precondition(localWins.notes == [copy] && localWins.queue.isEmpty)
        var remoteWins = replica
        try remoteWins.resolve(pending, against: second.version, using: .remote)
        precondition(remoteWins.notes == [other] && remoteWins.queue.isEmpty)
        try replica.resolve(pending, against: second.version, using: .both)
        precondition(replica.notes.count == 2 && replica.ready.count == 1 && replica.ready.first?.base == nil)
        let deletion = AppleRevision(id: item.id, note: nil)
        // A deletion on the other device must not drop the offline text, even on a full re-fetch.
        var deletedElsewhere = resumed
        deletedElsewhere.merge([deletion], full: true)
        precondition(deletedElsewhere.notes == [copy] && deletedElsewhere.conflicts == [pending])
        precondition((try? deletedElsewhere.resolve(pending, against: second.version, using: .remote)) == nil)
        precondition(deletedElsewhere.notes == [copy])
        try deletedElsewhere.resolve(pending, against: deletion.version, using: .local)
        precondition(deletedElsewhere.notes == [copy] && deletedElsewhere.ready.first?.base == deletion.version)
        var physicallyRemoved = resumed
        physicallyRemoved.merge([], removed: [item.id])
        precondition(physicallyRemoved.notes == [copy] && physicallyRemoved.conflicts == [pending])
        try physicallyRemoved.resolve(pending, against: nil, using: .remote)
        precondition(physicallyRemoved.queue.isEmpty && physicallyRemoved.notes.isEmpty)

        try localWins.enqueue(deletion)
        precondition(localWins.notes.isEmpty && localWins.ready.first?.next.note == nil)
        localWins.merge([second])
        precondition(localWins.conflicts.first?.next == deletion)
        localWins.merge([deletion])
        precondition(localWins.notes.isEmpty && localWins.queue.isEmpty)
        remoteWins.merge([], removed: [item.id])
        precondition(remoteWins.notes.isEmpty)
        try await testFolder(temp: temp, item: item)
        print("Apple sync passed: disabled build, tags, sealed queue restart and cancellation, replay, concurrent edits, deletion conflicts and 3 resolutions.")
    }

    @MainActor private static func testFolder(temp: URL, item: AppleNote) async throws {
        let directory = temp.appendingPathComponent("Selected", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let unrelated = directory.appendingPathComponent("other.json")
        try Data("Nothing here".utf8).write(to: unrelated)
        let folder = try AppleDrive(selected: directory)
        try folder.remember()
        let other = try AppleDrive.restore()
        try folder.add(item)
        let after = try other.list()
        precondition(after.notes == [item] && after.incomplete == 0)
        precondition((try? folder.add(item)) == nil)
        var changed = item
        changed.text = "changed"
        precondition((try? other.remove(changed)) == nil)
        let location = directory.appendingPathComponent("PersonOS-\(item.id.uuidString).json")
        let saved = try Data(contentsOf: location)
        precondition(String(decoding: saved, as: UTF8.self).contains(item.text))
        try other.remove(item)
        precondition(!FileManager.default.fileExists(atPath: location.path))
        try FileManager.default.createSymbolicLink(at: location, withDestinationURL: unrelated)
        let linked = try folder.list()
        precondition(linked.notes.isEmpty && linked.incomplete == 1)
        try FileManager.default.removeItem(at: location)
        let model = PersonAppleSync()
        func settle() async throws {
            for _ in 0..<100 {
                if !model.busy { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            fatalError("folder refresh timeout")
        }
        model.start()
        try await settle()
        precondition(model.ready && model.usingFolder && model.enabled && model.records.isEmpty && model.lastSync != nil)
        try await model.change(item, replacing: nil)
        precondition(model.records == [item])
        model.stop()
        precondition(model.records.isEmpty)
        model.start()
        try await settle()
        precondition(model.records == [item] && model.paths.contains("读书/小说"))
        let copy = AppleNote(id: UUID(), title: item.title, text: "Save a second copy", source: "Fiction",
                             created: Date(), updated: Date())
        try await model.change(copy, replacing: item)
        let copies = try other.list()
        precondition(copies.notes.count == 2 && copies.notes.contains(item) && copies.notes.contains(copy))
        try other.remove(item)
        model.refresh()
        try await settle()
        precondition(model.records == [copy])
        try await model.change(nil, replacing: copy)
        precondition(model.records.isEmpty)
        model.disable()
        precondition(!model.enabled && !AppleDrive.linked && FileManager.default.fileExists(atPath: unrelated.path))
        print("Folder tests passed: security-scoped bookmark, coordinated reads and writes, version checks, links, restart, new copy, refresh, deletion and disconnection.")
    }
}
