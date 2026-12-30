import Foundation

@main
enum ImportCheck {
    static func main() async {
        do { try await check() }
        catch {
            FileHandle.standardError.write(Data("Import check failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func check() async throws {
        let fm = FileManager.default
        let stage = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let home = stage.appendingPathComponent("home")
        let fixtures = home.appendingPathComponent("fixtures")
        guard Library.support.path == stage.appendingPathComponent("library").path,
              Library.kristal.path == Library.support.appendingPathComponent(".kristal").path,
              FolderFiles.diskURL(fm.homeDirectoryForCurrentUser).path == home.path,
              fm.fileExists(atPath: stage.appendingPathComponent("Resources/Runtime/Archive/bin/python3.11").path)
        else { throw LocalFailure("Expected an isolated library and Archive runtime") }

        let item = try JSONDecoder().decode(HubEntry.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard item.snapshotUsesFile, item.installed, item.checkInterval == 60, HubSnapshot.grant(item) == nil else {
            throw LocalFailure("Expected an inactive selected-file installation")
        }
        let input = fixtures.appendingPathComponent("input.json")
        let account = Library.hash("default")
        let options = ["input": input.path, "account": account]

        // Compare fresh archive reads to the fixture using the Mac's opaque account label.
        func readBack(_ file: String) throws -> Capture {
            let url = fixtures.appendingPathComponent(file)
            let expected = try ImportFormat.taskFeed.parse(url)
            let archive = try Archive()
            guard expected.count == 1, let record = expected.first,
                  try archive.db.run("SELECT id FROM originals").count == 1,
                  let saved = try archive.get("record-" + Library.hash("taskFeed/" + record.identifier)),
                  saved.itemID != nil, saved.itemVersion != nil,
                  saved.title == record.title, saved.text == record.text,
                  saved.occurred == record.date?.timeIntervalSince1970
            else { throw LocalFailure("Archive differs from \(file) or contains extra items") }
            return saved
        }

        if CommandLine.arguments.dropFirst().first == "removed" {
            _ = try readBack("updated.posfeed")
            print("PASS  Saved item survived uninstall and process restart")
            return
        }

        try HubSnapshot.allow(item, options: options, credentials: [:])
        guard let job = HubSnapshot.grant(item), !job.secret, job.grantID != nil else {
            throw LocalFailure("Missing file-only grant")
        }
        let first = try await job.scan(item)
        let saved = try readBack("expected.posfeed")
        guard first.checked == 1, first.writes == 1 else { throw LocalFailure("Expected one initial write") }
        print("PASS  First import wrote one item")

        let replay = try await job.scan(item)
        let same = try readBack("expected.posfeed")
        guard replay.checked == 1, replay.writes == 0, same.itemID == saved.itemID,
              same.itemVersion == saved.itemVersion else { throw LocalFailure("Replay changed the item") }
        print("PASS  Replay checked one item and wrote zero")

        let initial = try Data(contentsOf: input)
        try Data(contentsOf: fixtures.appendingPathComponent("updated.json")).write(to: input, options: .atomic)
        let edit = try await job.scan(item)
        let updated = try readBack("updated.posfeed")
        let history = try await LocalStore.shared.importHistory()
        guard edit.checked == 1, edit.writes == 1, updated.itemID == saved.itemID,
              let before = saved.itemVersion, let after = updated.itemVersion, after > before, history.count == 2,
              history.contains(where: { $0.added == 1 && $0.updated == 0 }),
              history.contains(where: { $0.added == 0 && $0.updated == 1 })
        else { throw LocalFailure("Expected one update on the original item") }
        print("PASS  One add and one update with the same item ID and a higher version")

        try HubSnapshot.revoke(item, hadSecret: job.secret)
        guard HubSnapshot.grant(item) == nil else { throw LocalFailure("Grant survived disconnect") }
        try initial.write(to: input, options: .atomic)
        func rejectStaleScan() async throws {
            do {
                _ = try await job.scan(item)
                throw LocalFailure("A stale grant could scan")
            } catch is CancellationError {}
        }
        try await rejectStaleScan()
        // Leave an active grant so the package manager must remove it on uninstall.
        try HubSnapshot.allow(item, options: options, credentials: [:])
        try await rejectStaleScan()
        let retained = try readBack("updated.posfeed")
        guard retained.itemID == updated.itemID, retained.itemVersion == updated.itemVersion else {
            throw LocalFailure("Disconnect or stale scan changed the archive")
        }
        print("PASS  Old grant rejected after disconnect and after a new connection")
    }
}
