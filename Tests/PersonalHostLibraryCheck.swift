import Foundation

private final class TestVault: PAConfigurationStore {
    var data: Data?
    func read() -> Data? { data }
    func replace(_ data: Data) { self.data = data }
    func remove() { data = nil }
}

@main enum PersonalHostLibraryCheck {
    @MainActor private static func expectFailure(_ operation: () async throws -> Void) async throws {
        do { try await operation() } catch { return }
        throw LinkFailure("unexpected success")
    }

    @MainActor private static func transport() async throws {
        let listener = try LinkListener(bindAddress: "127.0.0.1")
        defer { listener.stop() }
        let ref = LibraryReference(id: "fixture", stamp: "revision")
        let offset = LibraryReader.blockSize
        let bytes = Data(repeating: 0x35, count: offset)
        let block = PersonalHostCall.library(.block(ref, .attachment, offset))
        var calls = [PersonalHostCall]()
        var pending: Task<PersonalHostReply, Error>?
        var replies: [PersonalHostReply?] = [nil, PersonalHostReply(library: .block(ref, .attachment, offset, bytes))]
        let link = try await listener.serve(host: "127.0.0.1", name: "Fixture", limit: LinkWire.maxRequest,
                                            lifetime: 5) { (request: PersonalHostCall) -> PersonalHostReply in
            calls.append(request)
            pending?.cancel()
            // Throwing here drops the authenticated connection before it can send a reply.
            guard !replies.isEmpty, let reply = replies.removeFirst() else { throw LinkFailure() }
            return reply
        }
        func send(_ request: PersonalHostCall) async throws -> PersonalHostReply {
            try await PersonalHostWire.call(request, address: link.host, port: link.port, key: link.key)
        }
        let result = try await send(block)
        guard case let .block(_, _, _, data) = result.library else { throw LinkFailure("missing block") }
        precondition(data == bytes && calls.count == 2)
        for request in calls {
            guard case let .library(.block(version, part, start)) = request else { throw LinkFailure("wrong retry") }
            precondition(version == ref && part == .attachment && start == offset)
        }
        calls.removeAll()
        try await expectFailure { _ = try await send(block) }
        precondition(calls.count == 2)
        for reply in [PersonalHostReply(error: "revoked"), PersonalHostReply(wire: 2)] {
            calls.removeAll()
            replies = [reply]
            try await expectFailure { _ = try await send(block) }
            precondition(calls.count == 1)
        }
        calls.removeAll()
        try await expectFailure { _ = try await send(.leave) }
        precondition(calls.count == 1)
        calls.removeAll()
        pending = Task { try await send(block) }
        do { _ = try await pending!.value; throw LinkFailure("unexpected success") }
        catch is CancellationError {}
        precondition(calls.count == 1)
        precondition(PersonalHostCall.library(.item(ref.id)).timeout == 90 && block.timeout == 45)
        precondition(PersonalHostCall.library(.search(scope: "web", term: "", limit: 1, offset: 0)).timeout == 90)
    }

    @MainActor static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LinkFailure("Isolate the test home.") }
        try await transport()
        let store = LocalStore()
        var sample = Capture(id: "library-sample", kind: "page", url: "https://example.invalid/story",
                             title: "Library Lanterns", text: "## Lanterns\n\n![][pos-1]\n" +
                                String(repeating: "灯", count: LibraryReader.blockSize / 3 + 3), source: "Journal")
        let pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let bytes = try WebArticle.prepare(["images": [["data":pixel]]], capture: &sample)
        let archive = try Archive()
        let saved = try archive.save(sample, channel: "browser", image: bytes)
        let note = Capture(id: "private-light", kind: "journal", url: "", title: "Personal", text: "Lanterns", source: "Me")
        _ = try archive.save(note, channel: "manual")
        try archive.setEnabled("local-journal:" + note.id, false)
        defer {
            try? archive.setEnabled("browser", true)
            try? archive.remove(saved.id)
            try? archive.remove(note.id)
        }

        let vault = TestVault()
        let host = PersonalHostGateway(vault: vault, local: store, name: "Archive")
        let node = PersonalHostGateway(vault: TestVault(), name: "Device")
        host.resume()
        node.resume()
        defer { node.lock(stopping: true) }
        try host.host(enabled: true, background: false, phone: false)
        try node.join(address: "127.0.0.1")
        try await host.approve(code: node.joining!.code, rights: [.collect])
        for _ in 0..<60 where node.config.upstream == nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let peer = node.config.upstream else { throw LinkFailure("pair failed") }
        let client = LibraryReader.remote(peer)
        let local = LibraryReader.local(store)
        try await expectFailure { _ = try await client.item(sample.id) }
        try await expectFailure { _ = try await client.search(term: "Lanterns") }
        var config = host.config
        host.lock(stopping: true)
        config.peers[0].readsLibrary = true
        vault.replace(try JSONEncoder().encode(config))
        let service = PersonalHostGateway(vault: vault, local: store, name: "Archive")
        service.resume()
        defer { service.lock(stopping: true) }
        for _ in 0..<60 where !service.active.contains(peer.id) { try await Task.sleep(for: .milliseconds(100)) }

        try await service.startLocalLibrary()
        guard let loop = service.config.localLibrary, loop.host == "127.0.0.1", loop.key != peer.key
        else { throw LinkFailure("local endpoint unavailable") }
        let resident = await LibraryReader.inbox(loop, store: store)
        let ownerHit = try await resident.item(sample.id)
        try await expectFailure {
            _ = try await PersonalHostWire.call(.leave, address: loop.host, port: loop.port, key: loop.key)
        }
        try await expectFailure { _ = try await resident.item(note.id) }
        let hits = try await client.search(term: "Lanterns")
        precondition(hits.map(\.id) == [sample.id])
        let remote = try await client.item(sample.id)
        let here = try await local.item(sample.id)
        precondition(remote.stamp == here.stamp && remote.article?.offline == 1)
        precondition(remote.stamp == ownerHit.stamp && hits.first?.created == remote.eventTime)
        let text = try await client.text(remote)
        let data = try await client.article(remote)
        precondition(text == sample.text && data == WebArticle.body(String(decoding: bytes, as: UTF8.self)))
        let target = Library.support.appendingPathComponent("exported.md")
        try await client.export(remote, to: target)
        defer { try? FileManager.default.removeItem(at: target) }
        try await expectFailure { try await client.export(remote, to: target) }
        let exported = try Data(contentsOf: target)
        precondition(exported == bytes && bytes.count > LibraryReader.blockSize)
        let encoded = String(decoding: try JSONEncoder().encode(remote), as: UTF8.self)
        precondition(!encoded.contains("files/blobs") && !encoded.contains("base64") && !encoded.contains(Library.support.path))
        try await expectFailure { _ = try await client.item(note.id) }
        try await expectFailure { _ = try await client.item("../invalid") }
        try await expectFailure { _ = try await client.search(term: "", limit: 500) }
        try await expectFailure { _ = try await peer.call(.page(scope: "all", term: "", offset: 0, limit: 1)) }
        try await expectFailure { _ = try await peer.call(.library(.block(remote.ref, .attachment, -1))) }

        try archive.setEnabled("browser", false)
        try await expectFailure { _ = try await client.article(remote) }
        try await expectFailure { _ = try await client.item(sample.id) }
        try archive.setEnabled("browser", true)
        var updated = saved
        updated.note = "Changed"
        _ = try archive.save(updated, channel: "browser", annotation: true)
        try await expectFailure { _ = try await client.article(remote) }
        let fresh = try await client.item(sample.id)
        precondition(fresh.note == "Changed" && fresh.stamp != remote.stamp)
        try service.revoke(peer.id)
        try await expectFailure { _ = try await client.article(fresh) }
        service.lock(stopping: true)
        try await expectFailure { _ = try await resident.item(sample.id) }
        let stopped = await LibraryReader.inbox(loop, store: store)
        let afterStop = try await stopped.item(sample.id)
        precondition(afterStop.stamp == fresh.stamp)
        print("PASS · opt-in library, TLS read, original visibility, version pin, revocation")
    }
}
