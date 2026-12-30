import Foundation

private final class SourceTestVault: PAConfigurationStore {
    var data: Data?
    init(_ configuration: PersonalHostConfiguration) throws {
        data = try JSONEncoder().encode(configuration)
    }
    func read() -> Data? { data }
    func replace(_ data: Data) { self.data = data }
    func remove() { data = nil }
}

/// Separate processes give both stores their own Kristal, policy DB, gallery
/// and projection. The simulated pairing exists only in memory and on pipes.
@main @MainActor enum PersonalHostSourcesCheck {
    static func require(_ result: Bool, _ message: String = #function, line: Int = #line) throws {
        guard result else { throw LinkFailure("Failed \(message) at \(line)") }
    }

    static func fails(_ action: () async throws -> Void, line: Int = #line) async throws {
        do { try await action() } catch { return }
        throw LinkFailure("Expected rejection at \(line)")
    }

    static func main() async throws {
        guard let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"], !home.isEmpty,
              let media = ProcessInfo.processInfo.environment["PERSONOS_MEDIA"], !media.isEmpty else {
            throw LinkFailure("Run with an isolated test home and media directory.")
        }
        setbuf(stdout, nil)
        if CommandLine.arguments.last == "--inbox" { try await serve(); return }
        try Library.prepare()
        try await test()
    }

    static func serve() async throws {
        guard let data = readLine()?.data(using: .utf8) else { throw LinkFailure() }
        let peer = try JSONDecoder().decode(PersonalHostPeer.self, from: data)
        let vault = try SourceTestVault(.init(hosting: true, bindAddress: "127.0.0.1", peers: [peer]))
        let host = PersonalHostGateway(vault: vault, local: LocalStore(), name: "Inbox")
        host.resume()
        defer { host.lock(stopping: true) }
        for _ in 0..<100 where !host.active.contains(peer.id) { try await Task.sleep(for: .milliseconds(50)) }
        try require(host.active.contains(peer.id), "listener")
        func reply() { FileHandle.standardOutput.write(Data([1])) }
        reply()
        while let command = await Task.detached(operation: { readLine() }).value {
            if command == "allow" { try host.acceptSources(Set(PersonalHostSource.allCases), from: peer) }
            else if command == "deny" { try host.acceptSources([], from: peer) }
            else if command == "pause" { try await host.local.access("files", enable: false) }
            else if command == "resume" { try await host.local.access("files", enable: true) }
            else if command.hasPrefix("delete ") { try await host.local.remove(String(command.dropFirst(7))) }
            else if command.hasPrefix("edit ") {
                _ = try await host.local.annotate(String(command.dropFirst(5)), title: "Host edit", note: "Retained")
            } else { throw LinkFailure("Invalid test command") }
            reply()
        }
    }

    static func test() async throws {
        let store = LocalStore()
        let host = Process(), input = Pipe(), output = Pipe()
        var env = ProcessInfo.processInfo.environment
        env["PERSONOS_HOME"] = Library.support.appendingPathComponent("inbox").path
        env["PERSONOS_MEDIA"] = Library.support.appendingPathComponent("inbox/Media").path
        host.environment = env
        host.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        host.arguments = ["--inbox"]
        host.standardInput = input
        host.standardOutput = output
        try host.run()
        defer {
            try? input.fileHandleForWriting.close()
            host.waitUntilExit()
        }
        func command(_ value: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((value + "\n").utf8))
            try require(try output.fileHandleForReading.read(upToCount: 1) == Data([1]), "inbox")
        }

        var peer = PersonalHostPeer(id: UUID(), name: "Fixture", port: .random(in: 49152...65535),
                                    key: PersonalHostWire.secret(), rights: [.browse], address: "127.0.0.1")
        peer.readsLibrary = true
        try command(String(decoding: JSONEncoder().encode(peer), as: UTF8.self))
        try require(try await peer.call(.status).acceptedSources?.isEmpty == true)
        let old = try await store.save("Before", file: nil)
        let scopes: [PersonalHostSource: PersonalHostSourceScope] = [
            .journals: .new, .photos: .all, .audio: .all, .videos: .all, .imports: .all, .notes: .all]
        peer.sourceSelections = try await store.sourceSelections(scopes, keeping: [:])
        _ = try await store.save("Edited old note", file: nil, prior: old.capture)
        _ = try await store.save("Unshared", file: nil, syncJournal: false)
        let archive = try Archive()
        try archive.save(Capture(id: "folder-fixture", kind: "file", url: "", title: "Folder",
                                 text: "Excluded", source: "Folder"), channel: "files")
        try archive.save(Capture(id: "record-task", kind: "file", url: "", title: "Task",
                                 text: "Excluded", source: ImportFormat.taskFeed.title), channel: "files")
        try archive.save(Capture(id: "record-note", kind: "file", url: "", title: "Imported",
                                 text: "Structured", source: ImportFormat.notes.title), channel: "files")
        let payload = Data(repeating: 0x41, count: 3 * PersonalHostSourcePacket.chunk + 337)
        let attached = Library.support.appendingPathComponent("sample.txt")
        try payload.write(to: attached)
        let journal = try await store.save("New note #morning", file: attached)
        let doc = try await store.save("Full original", file: attached, channel: "files")
        let audio = Library.support.appendingPathComponent("recording.wav")
        // One second of mono PCM silence. No microphone or playback is needed.
        var wave = Data([82, 73, 70, 70, 100, 31, 0, 0, 87, 65, 86, 69, 102, 109, 116, 32,
                         16, 0, 0, 0, 1, 0, 1, 0, 64, 31, 0, 0, 64, 31, 0, 0, 1, 0, 8, 0,
                         100, 97, 116, 97, 64, 31, 0, 0])
        wave.append(Data(repeating: 128, count: 8000))
        try wave.write(to: audio)
        _ = try await store.save("", file: audio, channel: "files",
                                 originalTime: OriginalTime(date: Date(timeIntervalSince1970: 1000000000),
                                                            label: "Test", duration: 1))
        let image = Library.support.appendingPathComponent("image.png")
        let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try pixel.write(to: image)
        _ = try await store.save("", file: image, channel: "files")
        try gallery()
        let plans = try await store.sourcePlans(for: peer)
        try require(plans[.journals]?.status.local == 2 && plans[.journals]?.queue.count == 1)
        try require(plans[.imports]?.queue.count == 1 && plans[.audio]?.queue.count == 1)
        try require(plans[.photos]?.queue.count == 3 && plans[.videos]?.queue.count == 1)
        try require(plans[.notes]?.queue.count == 1)
        try require(try await store.sourceSelections(scopes, keeping: peer.sourceSelections!) == peer.sourceSelections)
        var invalid = peer
        invalid.sourceSelections?[.journals] = .init(scope: .new, baseline: UUID())
        try require(try await store.sourcePlans(for: invalid)[.journals]?.status.pending == nil)
        print("PASS · baseline, local-only and hidden exclusions, independent source scopes")

        let note = plans[.journals]!.queue[0]
        let value = try await store.sourceExport(note)
        defer { try? value.file?.close() }
        let (manifest, body) = try value.manifest(for: note, sequence: 1)
        let first = try value.packet(manifest, body: body, offset: 0)
        let second = try value.packet(manifest, body: body, offset: PersonalHostSourcePacket.chunk)
        let target = manifest.target(peer.id)
        try require(!String(decoding: body, as: UTF8.self).contains(Library.support.path))
        try await fails { _ = try await peer.call(.source(first)) }
        try command("allow")
        try require(try await peer.call(.source(first)).sourceReceipt?.committed == false)
        try command("deny")
        try await fails { _ = try await peer.call(.source(second)) }
        try command("allow")
        let reader = LibraryReader.remote(peer)
        try await fails { _ = try await reader.item(target) }
        let restarted = try await peer.call(.source(second))
        try require(restarted.sourceReceipt?.next == 0)
        _ = try await peer.call(.source(first))
        _ = try await peer.call(.source(second))
        let rewind = try await peer.call(.source(first))
        try require(rewind.sourceReceipt?.next == 2 * PersonalHostSourcePacket.chunk)
        let third = try value.packet(manifest, body: body, offset: 2 * PersonalHostSourcePacket.chunk)
        _ = try await peer.call(.source(third))
        let last = try value.packet(manifest, body: body, offset: 3 * PersonalHostSourcePacket.chunk)
        var corrupt = last.data
        corrupt[corrupt.startIndex] ^= 1
        try await fails { _ = try await peer.call(.source(.init(manifest: manifest, offset: last.offset, data: corrupt))) }
        try await fails { _ = try await reader.item(target) }
        for packet in [first, second, third, last] { _ = try await peer.call(.source(packet)) }
        let replay = try await peer.call(.source(first))
        try require(replay.sourceReceipt?.committed == true && replay.sourceReceipt?.changed == false)
        try require(try await reader.digest(reader.item(target), part: .attachment) == manifest.fileHash)
        try require(try await store.sourcePlans(for: peer)[.journals]?.status.confirmed == 0)
        try await fails {
            try PersonalHostSourceReceipt(source: .audio, id: manifest.id, digest: manifest.digest,
                                          next: manifest.size, committed: true, changed: false).check(first)
        }
        print("PASS · real loopback grants, revocation, resume, corruption, lost final reply and readback")

        let gateway = PersonalHostGateway(vault: try SourceTestVault(.init(upstream: peer)), local: store, name: "Client")
        gateway.resume()
        defer { gateway.lock(stopping: true) }
        for _ in 0..<300 {
            let state = gateway.client.sourceStatus
            if state.count == scopes.count && state.values.allSatisfy({ $0.pending == 0 }) { break }
            if state.values.contains(where: { !$0.issue.isEmpty }) {
                throw LinkFailure("Unexpected state: \(state)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try require(gateway.client.sourceStatus.values.compactMap(\.confirmed).reduce(0, +) == 8)
        let audioHit = try await reader.search(scope: "audio", term: "recording")
        try require(audioHit.count == 1)
        let audioItem = try await reader.item(audioHit[0].id)
        try require(audioItem.attachment?.name == "recording.wav" && audioItem.eventTime == 1000000000)
        try require(try await reader.digest(audioItem, part: .attachment) == PersonalHostSourceManifest.hash(wave))
        let imageHit = try await reader.search(scope: "file", term: "image.png")
        try require(imageHit.count == 1)
        let photo = try await reader.item(imageHit[0].id)
        try require(try await reader.digest(photo, part: .attachment) == PersonalHostSourceManifest.hash(pixel))
        try require(try await reader.search(scope: "file", term: "实况视频").count == 1)
        try require(try await reader.search(scope: "note", term: "Unshared").isEmpty)
        try require(try await reader.search(scope: "file", term: "Excluded").isEmpty)
        try require(try await reader.text(reader.item(target)) == "New note #morning")
        try require(try await LocalStore().sourcePlans(for: peer).values.allSatisfy { $0.queue.isEmpty })
        print("PASS · desktop scheduler, separate Kristal archives, remote search and persistent checkpoints")

        gateway.lock(stopping: true)
        try require(gateway.client.sourceStatus.isEmpty)
        let destination = peer
        let upload: PersonalHostSourceSync.Send = { packet in
            guard let receipt = try await destination.call(.source(packet)).sourceReceipt else { throw LinkFailure() }
            return receipt
        }
        let updated = try await store.save("Updated note", file: nil, prior: journal.capture, removeAttachment: true)
        let edit = try await store.sourcePlans(for: peer)[.journals]!.queue[0]
        _ = try await PersonalHostSourceSync.deliver(edit, to: peer.id, store: store, send: upload)
        let revised = try await reader.item(target)
        try require(revised.attachment == nil && revised.version == 2)
        try await fails { _ = try await peer.call(.source(first)) }
        let fileHit = try await reader.search(scope: "file", term: "Full original")
        try require(fileHit.count == 1)
        try command("edit " + fileHit[0].id)
        _ = try await store.annotate(doc.id, title: "Child edit", note: "")
        let conflict = try await store.sourcePlans(for: peer)[.imports]!.queue[0]
        try await fails { _ = try await PersonalHostSourceSync.deliver(conflict, to: peer.id, store: store, send: upload) }
        try require(try await reader.item(fileHit[0].id).title == "Host edit")
        try command("delete " + target)
        _ = try await store.save("After deletion", file: nil, prior: updated.capture)
        let removed = try await store.sourcePlans(for: peer)[.journals]!.queue[0]
        try await fails { _ = try await PersonalHostSourceSync.deliver(removed, to: peer.id, store: store, send: upload) }
        try await fails { _ = try await reader.item(target) }
        try await store.remove(doc.id)
        try require(try await store.sourcePlans(for: peer)[.imports]?.queue.isEmpty == true)
        try require(try await reader.item(fileHit[0].id).title == "Host edit")
        try await store.access("files", enable: false)
        try require(try await store.sourcePlans(for: peer)[.audio]?.status.pending == nil)
        try await fails { _ = try await store.sourceExport(plans[.audio]!.queue[0]) }
        try require(try await store.sourceSelections([:], keeping: peer.sourceSelections!).isEmpty)
        print("PASS · updates, host edit protection, no resurrection, sender deletion and pause")
        try await store.access("files", enable: true)
        try await batches(peer, store: store, send: upload)
    }

    static func batches(_ destination: PersonalHostPeer, store: LocalStore,
                        send: PersonalHostSourceSync.Send) async throws {
        var peer = destination
        peer.sourceSelections = try await store.sourceSelections([.journals: .new, .photos: .all], keeping: [:])
        let attached = Library.support.appendingPathComponent("sample.txt")
        _ = try await store.save("Interrupted", file: attached)
        // Replace only the disposable gallery index. A broken gallery must
        // never become an empty baseline or block delivery of another source.
        try Data("Invalid database".utf8).write(to: Library.imported, options: .atomic)
        try await fails { _ = try await store.sourceSelections([.photos: .new], keeping: [:]) }
        var statuses = [PersonalHostSource: PersonalHostSourceStatus]()
        try await PersonalHostSourceSync.run(peer: peer, accepted: nil, store: store,
            publish: { statuses = $0 }, send: { _ in fatalError("Unsupported host was contacted") })
        try require(statuses[.journals]?.pending == 1 && statuses[.photos]?.pending == nil)
        try await PersonalHostSourceSync.run(peer: peer, accepted: [.journals], store: store,
            publish: { statuses = $0 }) { packet in
                if packet.offset > 0 { throw PersonalHostSourceSync.Interrupted() }
                return try await send(packet)
            }
        try require(statuses[.journals]?.pending == 1 && statuses[.journals]?.issue.isEmpty == false)
        for index in 0..<17 { _ = try await store.save("Batch fixture \(index)", file: nil) }
        let plans = try await store.sourcePlans(for: peer)
        try require(plans[.journals]?.queue.count == 18)
        let resumable = try await store.sourceExport(plans[.journals]!.queue[0])
        try require(resumable.content.text == "Interrupted")
        try resumable.file?.close()
        try await PersonalHostSourceSync.run(peer: peer, accepted: [.journals], store: store,
                                               publish: { statuses = $0 }, send: send)
        try require(statuses[.journals]?.pending == 0 && statuses[.journals]?.confirmed == 18)
        let results = try await LibraryReader.remote(peer).search(scope: "note", term: "Batch fixture")
        try require(results.count == 17)
        print("PASS · interrupted delivery, legacy denial, multi-batch history and invalid gallery isolation")
    }

    static func gallery() throws {
        try FileManager.default.createDirectory(at: Library.media, withIntermediateDirectories: true)
        let db = try SQL(Library.imported)
        try db.run("""
            CREATE TABLE timeline_media (
                id TEXT PRIMARY KEY, kind TEXT, local_time TEXT, path TEXT, live_path TEXT,
                width INTEGER, height INTEGER, duration_ms INTEGER)
            """)
        for name in ["a.jpg", "live.mov", "b.mp4", "hidden.jpg"] {
            try Data(("sample-" + name).utf8).write(to: Library.media.appendingPathComponent(name))
        }
        try db.run("""
            INSERT INTO timeline_media VALUES
              ('a','photo','2020-01-01T12:00:00','a.jpg','live.mov',20,20,0),
              ('b','video','2020-01-01T12:00:00','b.mp4','',20,20,1900),
              ('c','photo','2020-01-01T12:00:00','hidden.jpg','',20,20,0)
            """)
        try Archive.openRegistry().run("INSERT INTO media_edits VALUES('c','','',1)")
    }
}
