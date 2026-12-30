import Foundation

private final class FolderVault: PAConfigurationStore {
    var data: Data?
    func read() -> Data? { data }
    func replace(_ data: Data) { self.data = data }
    func remove() { data = nil }
}

private extension LocalStore {
    func importedFolderFiles() throws -> [DBRow] {
        try archive().db.run("""
            SELECT o.id, o.title, m.digest FROM originals o JOIN import_marks m ON o.id=m.item
            WHERE o.channel='files' AND o.id LIKE 'folder-studio-%'
            """)
    }
    func allowFixtureFiles(_ enabled: Bool) throws { try archive().setEnabled("files", enabled) }

    func connectorFixtureCounts(_ device: UUID) throws -> (Int, Int) {
        let db = try archive().db
        let stored = try db.run("SELECT 1 FROM originals WHERE channel='files' AND id LIKE 'connector-studio-%'")
        let changed = try db.run("SELECT 1 FROM audit WHERE channel='access' AND action=? AND item LIKE 'connector-studio-%'",
                                 ["Mac 同步 · " + device.uuidString])
        return (stored.count, changed.count)
    }
}

@main @MainActor enum NodeFolderCheck {
    static func expectFailure(_ operation: () async throws -> Void) async {
        do { try await operation(); preconditionFailure("Expected rejection") }
        catch {}
    }

    static func main() async throws {
        setbuf(stdout, nil)
        let fm = FileManager.default
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil &&
                     !fm.fileExists(atPath: Library.database.path), "Use a fresh isolated PERSONOS_HOME")
        let home = Library.agentHome
        let root = home.appendingPathComponent("Notes")
        let excluded = ["drafts", "*.private.md", "nested/skip*", "**/review/**", "nested/**/notes.md"]
        func write(_ relative: String, _ text: String) throws {
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        }
        try write("sample.md", "first")
        for relative in ["drafts/ignore.md", "x.private.md", "nested/skip.md", "nested/.codex/sessions/item.md",
                         "review/file.md", "work/notes/review/later.md", "nested/notes.md", "nested/A/B/NOTES.md",
                         "token.txt", ".env", ".git/hidden.md", "node_modules/ignore.ts", "Unsupported.bin"] {
            try write(relative, "ignored")
        }
        let elsewhere = home.appendingPathComponent("outside.md")
        try Data("outside".utf8).write(to: elsewhere)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.md"), withDestinationURL: elsewhere)
        try fm.linkItem(at: elsewhere, to: root.appendingPathComponent("hardlink.md"))
        let location = try NodeFolders.validate("~/Notes", excluding: excluded)
        let preview = try NodeFolders.preview(location, excluding: excluded)
        precondition(preview.files == 1 && preview.bytes == 5)
        for path in [home.path, root.path + "/nested/.codex/sessions", "~/Notes/../Notes", Library.support.path] {
            await expectFailure { _ = try NodeFolders.validate(path, excluding: []) }
        }
        await expectFailure { _ = try NodeFolders.validate(location, excluding: ["../ignore"]) }
        print("PASS · explicit roots, safe preview, exclusions, hidden agent stores and links")

        let vault = FolderVault()
        let port = UInt16.random(in: 49152...65533)
        var receiver = StudioPeer(id: UUID(), name: "Fixture", port: port, key: StudioWire.secret(), rights: [.collect])
        receiver.acceptsFiles = true
        var sessions = StudioPeer(id: UUID(), name: "Sessions", port: port + 1, key: StudioWire.secret(), rights: [.collect])
        var connector = StudioPeer(id: UUID(), name: "Connector", port: port + 2, key: StudioWire.secret(), rights: [.collect])
        connector.acceptsConnections = true
        let configuration = StudioConfiguration(hosting: true, bindAddress: "127.0.0.1", peers: [receiver, sessions, connector])
        vault.replace(try JSONEncoder().encode(configuration))
        let host = StudioGateway(vault: vault, name: "Test inbox")
        host.resume()
        defer { host.lock(stopping: true) }
        for _ in 0..<100 where host.active.count < 3 { try await Task.sleep(for: .milliseconds(50)) }
        precondition(host.active.count == 3)
        var peer = receiver
        peer.acceptsFiles = nil
        peer.address = "127.0.0.1"
        sessions.address = peer.address
        connector.address = peer.address
        connector.acceptsConnections = nil
        try await checkConnector(connector, sessionOnly: sessions, fileOnly: peer, host: host)
        let id = UUID()
        var folder = NodeSettings.Folder(id: id, path: location, enabled: true, exclude: excluded)
        let approval = try NodeFolders.identity(location, excluding: excluded)
        let noGrant = try await NodeFolders.sync([folder], peer: peer)
        precondition(noGrant.rejected == 1 && noGrant.connected == nil)
        peer.folderApprovals = [id.uuidString: approval]
        folder.exclude = []
        let forged = try await NodeFolders.sync([folder], peer: peer)
        precondition(forged.rejected == 1 && forged.connected == nil)
        folder.exclude = excluded
        sessions.folderApprovals = peer.folderApprovals
        let denied = try await NodeFolders.sync([folder], peer: sessions)
        precondition(denied.pending == 1 && denied.delivered == 0 && denied.connected == false)
        var offline = peer
        offline.address = "invalid"
        let failed = try await NodeFolders.sync([folder], peer: offline)
        precondition(failed.pending == 1 && failed.delivered == 0)
        let first = try await NodeFolders.sync([folder], peer: peer)
        precondition(first.staged == 1 && first.delivered == 1 && first.pending == 0 && first.connected == true)
        let idle = try await NodeFolders.sync([folder], peer: offline)
        precondition(idle.staged == 0 && idle.delivered == 1 && idle.connected == nil)
        let initial = try await host.local.importedFolderFiles()
        precondition(initial.count == 1 && initial[0]["digest"] == FolderFiles.hash("first"))
        try write("sample.md", "second")
        let updated = try await NodeFolders.sync([folder], peer: peer)
        precondition(updated.staged == 1 && updated.delivered == 1)
        let renamed = root.appendingPathComponent("moved.md")
        try fm.moveItem(at: root.appendingPathComponent("sample.md"), to: renamed)
        let moved = try await NodeFolders.sync([folder], peer: peer)
        precondition(moved.staged == 1 && moved.delivered == 1)
        try fm.removeItem(at: renamed)
        let removed = try await NodeFolders.sync([folder], peer: peer)
        precondition(removed.eligible == 0 && removed.delivered == 1)
        let entries = try await host.local.importedFolderFiles()
        precondition(entries.count == 1 && entries[0]["id"] == initial[0]["id"] &&
                     entries[0]["title"] == "moved.md" && entries[0]["digest"] == FolderFiles.hash("second"))
        print("PASS · receiver opt-in, local grant binding, retry, unchanged scan, update, rename and retained deletion")

        try await checkPackets(peer: peer, denied: sessions, host: host)
        if ProcessInfo.processInfo.environment["PERSONOS_FOLDER_BULK_CHECK"] == "1" {
            for name in ["one.md", "two.md", "three.md"] {
                let file = root.appendingPathComponent(name)
                try Data().write(to: file)
                let handle = try FileHandle(forWritingTo: file)
                try handle.truncate(atOffset: UInt64(FolderFiles.maxBytes))
                try handle.close()
            }
            let capped = try await NodeFolders.sync([folder], peer: peer)
            precondition(capped.staged == 2 && capped.pending == 1 && capped.rejected == 0)
            let next = try await NodeFolders.sync([folder], peer: peer)
            precondition(next.staged == 1 && next.pending == 0 && next.rejected == 0)
            print("PASS · 64 MiB files, bounded first pass and subsequent catch-up")
        }
        try fm.moveItem(at: root, to: home.appendingPathComponent("Moved"))
        try write("replacement.md", "not approved")
        let replaced = try await NodeFolders.sync([folder], peer: peer)
        precondition(replaced.rejected == 1 && replaced.connected == nil)
        print("PASS · replacement folder does not inherit consent")
    }

    static func checkConnector(_ peer: StudioPeer, sessionOnly: StudioPeer, fileOnly: StudioPeer,
                               host: StudioGateway) async throws {
        let id = Library.hash("fixture-id")
        let document = StudioConnectionPacket(source: "hi", id: id, title: "Example", text: "Test", modified: 12345678)
        for denied in [sessionOnly, fileOnly] {
            let status = try await denied.call(.status)
            precondition(status.acceptsConnections == nil)
            await expectFailure { _ = try await denied.call(.connection(document)) }
            var spoof = denied
            spoof.acceptsConnections = true
            await expectFailure { _ = try await host.handle(.connection(document), peer: spoof) }
        }
        let status = try await peer.call(.status)
        precondition(status.acceptsConnections == true && status.acceptsFiles != true)
        for (badID, body) in [("../file", "text"), (id, ""), (id, "bad\u{0}body"), (id, String(repeating: "x", count: 524289))] {
            let invalid = StudioConnectionPacket(source: "hi", id: badID, title: "Example", text: body, modified: 12345678)
            await expectFailure { _ = try await peer.call(.connection(invalid)) }
        }
        try await host.local.allowFixtureFiles(false)
        let disabled = try await peer.call(.status)
        precondition(disabled.acceptsConnections != true)
        try await host.local.allowFixtureFiles(true)
        let accepted = try await peer.call(.connection(document)).fileReceipt!
        let replay = try await peer.call(.connection(document)).fileReceipt!
        precondition(accepted.committed && accepted.changed && accepted.id == id && accepted.digest == document.digest)
        precondition(replay.committed && !replay.changed && replay.next == document.text.utf8.count)
        let edited = StudioConnectionPacket(source: "hi", id: id, title: "Example", text: "Revised", modified: 12345679)
        let update = try await peer.call(.connection(edited)).fileReceipt!
        let duplicate = try await peer.call(.connection(edited)).fileReceipt!
        precondition(update.changed && update.committed && update.id == id && update.digest == edited.digest)
        precondition(!duplicate.changed && duplicate.committed && duplicate.digest == edited.digest)
        let counts = try await host.local.connectorFixtureCounts(peer.id)
        precondition(counts == (1, 2))
        let target = "connector-studio-" + Library.hash(peer.id.uuidString + "/hi/" + id)
        try await host.local.access("restore:" + target, enable: false)
        let removed = try await peer.call(.connection(edited))
        precondition(removed.removed == true && removed.fileReceipt == nil)
        try await host.local.access("restore:" + target, enable: true)
        print("PASS · independent connector grant, invalid packets, idempotent receipts and in-place update")
    }

    static func checkPackets(peer: StudioPeer, denied: StudioPeer, host: StudioGateway) async throws {
        let bytes = String(repeating: "a", count: StudioFolderPacket.chunk) + "tail"
        let file = StudioFolderPacket.File(id: "folder-" + Library.hash("synthetic"), name: "long.md",
                                           digest: FolderFiles.hash(bytes), size: bytes.utf8.count, modified: 1740000000)
        let first = StudioFolderPacket(file: file, offset: 0, data: Data(bytes.utf8.prefix(StudioFolderPacket.chunk)))
        let last = StudioFolderPacket(file: file, offset: StudioFolderPacket.chunk, data: Data("tail".utf8))
        await expectFailure { _ = try await denied.call(.folder(first)) }
        var spoof = denied
        spoof.acceptsFiles = true
        await expectFailure { _ = try await host.handle(.folder(first), peer: spoof) }
        try await host.local.allowFixtureFiles(false)
        let paused = try await peer.call(.status)
        precondition(paused.acceptsFiles == false && paused.acceptsConnections == nil)
        await expectFailure { _ = try await peer.call(.folder(first)) }
        try await host.local.allowFixtureFiles(true)
        let misplaced = try await peer.call(.folder(last)).fileReceipt!
        precondition(!misplaced.committed && misplaced.next == 0)
        let partial = try await peer.call(.folder(first)).fileReceipt!
        let duplicate = try await peer.call(.folder(first)).fileReceipt!
        precondition(!partial.committed && partial.next == StudioFolderPacket.chunk && duplicate.next == partial.next)
        let partialEntries = try await host.local.importedFolderFiles()
        precondition(partialEntries.count == 1)
        let corrupt = StudioFolderPacket(file: file, offset: last.offset, data: Data("oops".utf8))
        await expectFailure { _ = try await peer.call(.folder(corrupt)) }
        _ = try await peer.call(.folder(first))
        let complete = try await peer.call(.folder(last)).fileReceipt!
        let repeated = try await peer.call(.folder(last)).fileReceipt!
        precondition(complete.changed && complete.committed && repeated.committed && !repeated.changed)
        let rows = try await host.local.importedFolderFiles()
        precondition(rows.count == 2 && rows.contains { $0["digest"] == file.digest })
        for name in ["../escape.md", "dir/file.md", "private-key.md", ".hidden.md", "app.exe", "a\\b.md", "log\u{1b}.md"] {
            let unsafe = StudioFolderPacket.File(id: file.id, name: name, digest: file.digest, size: 1, modified: 1)
            await expectFailure { try StudioFolderPacket(file: unsafe, offset: 0, data: Data([1])).validate() }
        }
        print("PASS · paired TLS, session-only denial, file policy, chunks, digest mismatch and lost final receipt")
    }
}
