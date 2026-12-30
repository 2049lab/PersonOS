import SwiftUI

struct Reference: Codable, Equatable {
    let id: String
    let version: Int
}

typealias Expected = [String: ImportedRecord]
typealias Saved = [String: Reference]

extension LocalStore {
    func verify(_ expected: Expected) throws -> Saved {
        let db = try archive()
        guard try db.db.run("SELECT id FROM originals").count == expected.count else {
            throw LocalFailure("Unexpected item count after import")
        }
        var saved = Saved()
        for (key, record) in expected {
            guard let row = try db.get("record-" + Library.hash(ImportFormat.taskFeed.rawValue + "/" + key)),
                  row.title == record.title, row.text == record.text,
                  row.occurred == record.date?.timeIntervalSince1970,
                  let id = row.itemID, let version = row.itemVersion else {
                throw LocalFailure("Archive does not match the expected scoped records")
            }
            saved[key] = Reference(id: id, version: version)
        }
        return saved
    }
}

struct Plan: Decodable {
    let slug, source, digest, upgradeDigest: String
    let disclosure: HubDisclosure
    let waitForPoll: Bool
}

@main @MainActor
struct ImportCheck {
    let plan: Plan
    let stage: URL
    let gallery = ConnectorGallery()
    var hub: HubStore { gallery.hub }
    var fixtures: URL { stage.appendingPathComponent("home/fixtures") }
    var input: URL { fixtures.appendingPathComponent("input.json") }
    var versions: URL { stage.appendingPathComponent("versions.json") }
    var installed: HubEntry? { hub.entries.first { $0.package.id == plan.slug && $0.installed } }

    static func main() async {
        do {
            let stage = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            let fm = FileManager.default
            guard Library.support.path == stage.appendingPathComponent("library").path,
                  Library.kristal.path == Library.support.appendingPathComponent(".kristal").path,
                  FolderFiles.diskURL(fm.homeDirectoryForCurrentUser).path == stage.appendingPathComponent("home").path,
                  fm.fileExists(atPath: stage.appendingPathComponent("Resources/Runtime/Archive/bin/python3.11").path)
            else { throw LocalFailure("Expected an isolated library and Archive runtime") }
            let plan = try JSONDecoder().decode(Plan.self, from: FileHandle.standardInput.readDataToEndOfFile())
            guard plan.source.hasPrefix("/") else { throw LocalFailure("Only local markets are supported") }
            let test = ImportCheck(plan: plan, stage: stage)
            await test.hub.start()?.value
            try await test.check(restarting: CommandLine.arguments.last == "restart")
        } catch {
            FileHandle.standardError.write(Data("Import check failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    func wait(_ action: String, seconds: Int = 30, until done: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if !hub.issue.isEmpty { throw LocalFailure("\(action) · \(hub.issue)") }
            if try await done() { return }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw LocalFailure("Timed out during \(action) · \(installed?.status ?? "")")
    }

    func expected(_ name: String) throws -> Expected {
        let rows = try ImportFormat.taskFeed.parse(fixtures.appendingPathComponent(name + ".posfeed"))
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.identifier, $0) })
    }

    func replaceInput(_ name: String) throws {
        try Data(contentsOf: fixtures.appendingPathComponent(name + ".json")).write(to: input, options: .atomic)
    }

    func check(restarting: Bool) async throws {
        let first = try expected("expected"), second = try expected("updated")
        let all = first.merging(second) { _, latest in latest }
        let store = LocalStore.shared
        guard hub.issue.isEmpty, installed == nil else { throw LocalFailure("Expected no installed copy") }
        if restarting {
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: versions))
            guard try await store.verify(all) == saved, try await store.importHistory().count == 2 else {
                throw LocalFailure("Uninstall or restart changed the saved records")
            }
            print("PASS  Reopened \(saved.count) originals with matching IDs and versions after uninstall")
            return
        }

        let item = try await installDirectory()
        let job = try await connect(item, checked: first.count, writes: first.count)
        let saved = try await store.verify(first)
        let replay = try await job.scan(item)
        guard replay.checked == first.count, replay.writes == 0, try await store.verify(first) == saved else {
            throw LocalFailure("Replay changed saved items")
        }
        print("PASS  \(saved.count) initial writes, replay checked \(replay.checked) and wrote zero")

        if FileManager.default.fileExists(atPath: fixtures.appendingPathComponent("invalid.json").path) {
            try replaceInput("invalid")
            var rejected = false
            do { _ = try await job.scan(item) } catch is LocalFailure { rejected = true }
            guard rejected, try await store.verify(first) == saved else { throw LocalFailure("Partial failed import") }
            print("PASS  Invalid export rejected without changing originals")
        }
        if FileManager.default.fileExists(atPath: fixtures.appendingPathComponent("empty.json").path) {
            try replaceInput("empty")
            let empty = try await job.scan(item)
            guard empty.checked == 0, empty.writes == 0, try await store.verify(first) == saved else {
                throw LocalFailure("An empty feed removed or changed originals")
            }
            print("PASS  Empty selection retained prior items")
        }

        try replaceInput("updated")
        if plan.waitForPoll {
            print("Waiting for the Mac scheduler to detect the new export…")
            fflush(stdout)
            try await wait("scheduled edit", seconds: 100) {
                try await store.importHistory().contains { $0.updated > 0 && $0.failed == 0 && $0.state == "已完成" }
            }
        } else {
            _ = try await job.scan(item)
        }
        let updated = try await store.verify(all)
        var changed = 0
        for (key, prior) in saved {
            guard let current = updated[key], prior.id == current.id, let a = first[key], let b = all[key] else {
                throw LocalFailure("A missing or edited record lost its identity")
            }
            let edited = a.title != b.title || a.text != b.text || a.date != b.date
            if edited { changed += 1 }
            guard edited ? current.version > prior.version : current.version == prior.version else {
                throw LocalFailure("Only edited records should advance in version")
            }
        }
        let added = all.count - first.count
        let unchanged = second.count - added - changed
        let history = try await store.importHistory()
        guard changed > 0, history.count == 2,
              history.contains(where: { $0.added == first.count && $0.updated == 0 }),
              history.contains(where: { $0.added == added && $0.updated == changed && $0.duplicates == unchanged }),
              history.allSatisfy({ $0.failed == 0 && $0.skipped == 0 }) else {
            throw LocalFailure("Unexpected import history")
        }
        print("PASS  Added \(added), updated \(changed), duplicate \(unchanged), retained \(all.count - second.count) absent")
        try JSONEncoder().encode(updated).write(to: versions)
        try await exerciseManagement(item, job: job, count: second.count)
        guard try await store.verify(all) == updated else { throw LocalFailure("Package changes altered the archive") }
    }
}
