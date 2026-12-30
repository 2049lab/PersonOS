import Foundation
import Darwin

private final class TestVault: PAConfigurationStore {
    var data: Data?
    func read() -> Data? { data }
    func replace(_ data: Data) { self.data = data }
    func remove() { data = nil }
}

@main enum StudioCheck {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        if ProcessInfo.processInfo.environment["PERSONOS_STUDIO_BENCH"] == "1" {
            try await benchmark()
        }
        try await discovery()
        let key = "session-" + Library.hash("sample")
        let agent = StudioTranscript(id: key, agent: .codex, title: "Clouds",
            turns: [.init(role: "user", text: "hello", at: 1780201100)])
        let peer = UUID()
        let first = try await LocalStore.shared.ingest(agent, from: peer)
        var newer = agent
        newer.turns.append(.init(role: "assistant", text: "blue", at: 1780201101))
        let second = try await LocalStore.shared.ingest(newer, from: peer)
        let replay = try await LocalStore.shared.ingest(agent, from: peer)
        precondition(first.changed && second.changed && !replay.changed && second.id == first.id)
        var fork = newer
        fork.turns[1] = .init(role: "assistant", text: "violet", at: 1780201101)
        let branch = try await LocalStore.shared.ingest(fork, from: UUID())
        precondition(branch.id != first.id)
        let blue = try await LocalStore.shared.linkedItems(scope: .session, query: "blue", limit: 5)
        precondition(blue.count == 1 && blue[0].id == first.id)
        print("PASS · receipt, replay and fork")
        try await sessionRevisions()
        try await network(newer)
    }

    private static func sessionRevisions() async throws {
        let store = LocalStore.shared
        let peer = UUID()
        let turns = [SessionTurn(role: "user", text: "sample", at: 1780201100),
                     SessionTurn(role: "assistant", text: "Quoted\n\n我\nStill quoted", at: nil)]
        let mixed = StudioTranscript(id: "session-" + Library.hash("mixed"), agent: .codex, title: "Mixed", turns: turns)
        let first = try await store.ingest(mixed, from: peer)
        let retry = try await store.ingest(mixed, from: peer)
        var continuation = mixed
        continuation.turns.append(.init(role: "user", text: "next", at: 1780201110))
        let more = try await store.ingest(continuation, from: peer)
        let kept = try await store.one(first.id)?.capture
        let noFork = retry.id == first.id && !retry.changed && more.id == first.id && more.changed
            && kept?.text == AgentsView.transcript(continuation.turns, speaker: "Codex")

        let id = "session-" + Library.hash("metadata")
        let original = StudioTranscript(id: id, agent: .codex, title: "Original", turns: [turns[0]], started: 1780201000)
        let receipt = try await store.ingest(original, from: peer)
        let renamed = StudioTranscript(id: id, agent: .codex, title: "Renamed", turns: original.turns, started: original.started)
        let rename = try await store.ingest(renamed.delta(since: receipt), from: peer)
        let retimed = StudioTranscript(id: id, agent: .codex, title: renamed.title, turns: original.turns, started: 1780200900)
        let retime = try await store.ingest(retimed.delta(since: rename), from: peer)
        let replay = try await store.ingest(retimed, from: peer)
        let current = try await store.one(receipt.id)?.capture
        let titleOK = rename.changed && current?.title == renamed.title
        let timeOK = retime.changed && current?.occurred == retimed.started
        guard noFork, titleOK, timeOK, !replay.changed else {
            throw LocalFailure("Session retry preserved branch=\(noFork), title=\(titleOK), start=\(timeOK)")
        }
        _ = try await store.annotate(receipt.id, title: "My title", note: "Keep this")
        let edited = try await store.ingest(retimed, from: peer)
        let preserved = try await store.one(receipt.id)?.capture
        precondition(!edited.changed && preserved?.title == "My title" && preserved?.note == "Keep this")

        // A paragraph added inside a prior message is a fork, even if the
        // untimed transcript looks like a prefix. An appended turn is not.
        let unclockedID = "session-" + Library.hash("unclocked")
        let untimed = StudioTranscript(id: unclockedID, agent: .codex, title: "Original",
                                       turns: [.init(role: "user", text: "Original", at: nil)])
        let before = try await store.ingest(untimed, from: peer)
        var variant = untimed
        variant.turns[0] = .init(role: "user", text: "Original\n\nmore", at: 1780201101)
        let variantReceipt = try await store.ingest(variant, from: peer)
        let prior = try await store.one(before.id)?.capture
        precondition(before.id != variantReceipt.id && prior?.text == "我\nOriginal")
        var extended = untimed
        extended.turns = [.init(role: "user", text: "Original", at: 1780201101),
                          .init(role: "assistant", text: "Next", at: nil)]
        let appended = try await store.ingest(extended, from: peer)
        let repeated = try await store.ingest(extended, from: peer)
        precondition(appended.id == before.id && appended.changed && repeated.id == before.id && !repeated.changed)
        print("PASS · mixed session clocks, deltas, title, start and host edits")
    }

    private static func usage() -> (cpu: Double, peak: Double) {
        var data = rusage()
        getrusage(RUSAGE_SELF, &data)
        let cpu = [data.ru_utime, data.ru_stime].reduce(0.0) {
            $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1e6
        }
        return (cpu, Double(data.ru_maxrss) / 1048576)
    }

    @MainActor static func benchmark() async throws {
        let start = usage()
        let host = StudioGateway(vault: TestVault(), name: "Benchmark")
        let client = StudioGateway(vault: TestVault(), name: "Client")
        host.resume()
        client.resume()
        defer { host.lock(stopping: true); client.lock(stopping: true) }
        try host.host(enabled: true, background: false, phone: false)
        let peer = try await pair(client, with: host, rights: [.collect])
        try await Task.sleep(for: .milliseconds(350))
        let before = usage()
        try await Task.sleep(for: .seconds(3))
        let idle = usage()
        let box = try StudioOutbox(folder: Library.support.appendingPathComponent("Bench"), peer: peer)
        let file = Library.support.appendingPathComponent("sample.jsonl")
        try Data("demo".utf8).write(to: file)
        let turns = (0..<128).map { index in
            SessionTurn(role: index.isMultiple(of: 2) ? "user" : "assistant",
                        text: String(repeating: "abcd ", count: 410), at: 1780201100 + Double(index))
        }
        var entry = Capture(id: "session-" + Library.hash("bench"), kind: "conversation", url: "", title: "Demo",
                            text: "", source: "Codex", turns: turns)
        func upload() async throws -> Int {
            try await box.stage([entry], file: AgentFile(file)!, agent: .codex)
            let delivery = try await box.next(sources: [.codex])!
            let call = StudioCall.upload(delivery.packet)
            let receipt = try await peer.call(call).receipt!
            try await box.confirm(delivery, receipt: receipt)
            return try JSONEncoder().encode(call).count
        }
        let full = try await upload()
        entry.turns?.append(.init(role: "user", text: "Updated.", at: 1780201300))
        let delta = try await upload()
        precondition(delta < full / 100)
        print(String(format: "Harness · CPU (3 s idle) %.2f ms · peak RSS (start, paired, synced) %.1f, %.1f, %.1f MiB",
                     (idle.cpu - before.cpu) * 1000, start.peak, idle.peak, usage().peak))
        print("JSON bytes · first \(full), continuation \(delta)")
    }

    @MainActor static func discovery() async throws {
        let json = """
        {"BackendState":"Running","Self":{"TailscaleIPs":["100.81.0.1"]},"Peer":{
          "a":{"DNSName":"studio.network.ts.net.","TailscaleIPs":["fd7a::1","100.81.0.2"],"Online":true},
          "b":{"HostName":"other","TailscaleIPs":["192.168.0.1"]}}}
        """
        let discovery = try StudioNetwork(status: Data(json.utf8))
        precondition(discovery.peers.count == 1 && discovery.peers.first?.name == "studio")
        precondition(StudioWire.accepts("studio.network.ts.net") && StudioWire.accepts("studio.local"))
        for bad in ["192.168.00.1", "100.128.0.1", "1.2.3.4", "a..ts.net", "a.b.ts.net:123", "https://a.b.ts.net"] {
            precondition(!StudioWire.accepts(bad))
        }
        guard ProcessInfo.processInfo.environment["PERSONOS_TEST_TAILNET"] == "1" else { return }
        let network = try await StudioNetwork.discover()
        let host = StudioGateway(vault: TestVault(), name: "Test")
        host.resume()
        defer { host.lock(stopping: true) }
        try host.host(enabled: true, background: false, phone: false, bindAddress: network.address)
        let setup = ComputerRequest(id: UUID(), name: "Guest", expires: Date().addingTimeInterval(90),
                                    secret: StudioWire.secret(), port: UInt16.random(in: 49152...65535))
        try await host.approve(code: setup.code, rights: [.browse])
        try await expectFailure {
            _ = try await StudioWire.call(.join(setup.id), address: "127.0.0.1", port: setup.port, key: setup.secret)
        }
        print("PASS · Tailscale discovery, private interface bind and loopback denial")
        // macOS can reject connections to its own utun address. A test runner may
        // return a loopback port that connects from another Mac on the tailnet.
        guard ProcessInfo.processInfo.environment["PERSONOS_TEST_RETURN_PATH"] == "1" else { return }
        func returnedPort(_ port: UInt16) throws -> UInt16 {
            print("return-path \(port)")
            guard let line = readLine(), let port = UInt16(line) else { throw LinkFailure("missing route") }
            return port
        }
        let reply = try await StudioWire.call(.join(setup.id), address: "127.0.0.1",
                                              port: returnedPort(setup.port), key: setup.secret)
        guard let peer = reply.joined else { throw LinkFailure("missing peer") }
        try await expectFailure {
            _ = try await StudioWire.call(.status, address: "127.0.0.1", port: peer.port, key: peer.key)
        }
        let state = try await StudioWire.call(.status, address: "127.0.0.1", port: returnedPort(peer.port), key: peer.key)
        precondition(state.name == "Test")
        print("PASS · Tailscale pairing and encrypted RPC via external return path")
    }

    @MainActor static func expectFailure(_ operation: () async throws -> Void) async throws {
        do { try await operation() } catch { return }
        throw LinkFailure("unexpected success")
    }

    @MainActor static func waitForOutbox(_ client: StudioClient) async throws {
        for _ in 0..<100 {
            if client.box != nil || !client.issue.isEmpty { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw LinkFailure("outbox did not finish opening")
    }

    @MainActor static func contendedUnlock(_ node: StudioGateway, peer: StudioPeer) async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LinkFailure("missing test home") }
        node.lock()
        let folder = Library.support.appendingPathComponent("Studio")
        let blocker = try SQL(folder.appendingPathComponent(peer.id.uuidString + ".sqlite3"))
        try blocker.run("BEGIN EXCLUSIVE")
        var refreshes = 0
        node.refreshSources = {
            precondition(node.current && node.client.box != nil)
            refreshes += 1
        }
        defer { node.refreshSources = {} }
        let start = ContinuousClock.now
        node.resume()
        precondition(node.config.upstream?.id == peer.id && node.remoteView && node.current)
        // A synchronous open waits for SQLite's four-second busy timeout.
        try await Task.sleep(for: .milliseconds(50))
        precondition(start.duration(to: .now) < .seconds(2))
        precondition(node.client.box == nil && node.client.issue.isEmpty && refreshes == 0)
        node.lock()
        try blocker.run("ROLLBACK")
        node.resume()
        try await waitForOutbox(node.client)
        precondition(node.client.box != nil && refreshes == 1)
        print("PASS · unlock stays responsive under outbox contention and stale opens cannot reroute sources")
    }

    @MainActor static func pair(_ node: StudioGateway, with host: StudioGateway,
                               rights: Set<StudioRight>, phone: Bool = false,
                               beforeApproval: (UUID) throws -> Void = { _ in }) async throws -> StudioPeer {
        try node.join(address: "127.0.0.1")
        guard let request = node.joining else { throw LinkFailure("missing setup code") }
        try beforeApproval(request.id)
        let code = request.code
        try await host.approve(code: code, rights: rights, viaPhone: phone)
        for _ in 0..<100 {
            if let peer = node.config.upstream {
                try await expectFailure { try await host.approve(code: code, rights: rights) }
                return peer
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw LinkFailure("pair failed: " + host.issue + node.issue)
    }

    @MainActor static func outboxRecovery(_ node: StudioGateway, with host: StudioGateway) async throws -> StudioPeer {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LinkFailure("missing test home") }
        let folder = Library.support.appendingPathComponent("Studio")
        // A directory at this new pairing's database path forces a deterministic open failure.
        let peer = try await pair(node, with: host, rights: [.collect]) { id in
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(id.uuidString + ".sqlite3"),
                                                    withIntermediateDirectories: true)
        }
        let client = node.client
        try await waitForOutbox(client)
        precondition(client.box == nil && !client.issue.isEmpty && !client.connected && client.lastContact == nil)
        var refreshes = 0
        node.refreshSources = {
            precondition(client.box != nil && node.current)
            refreshes += 1
        }
        defer { node.refreshSources = {} }
        client.flush()
        node.lock()
        node.resume()
        try await waitForOutbox(client)
        precondition(client.box == nil && !client.issue.isEmpty)
        guard rmdir(folder.appendingPathComponent(peer.id.uuidString + ".sqlite3").path) == 0 else {
            throw LinkFailure("unable to remove test blocker")
        }
        client.flush()
        client.flush()
        for _ in 0..<100 where !client.connected { try await Task.sleep(for: .milliseconds(50)) }
        precondition(client.box != nil && client.connected && client.issue.isEmpty && refreshes == 1)
        print("PASS · outbox open failure, cancellation and source recovery")
        return peer
    }

    @MainActor static func network(_ sample: StudioTranscript) async throws {
        let store = TestVault(), computer = TestVault()
        let host = StudioGateway(vault: store, name: "Home")
        let mac = StudioGateway(vault: computer, name: "Notebook")
        let worker = StudioGateway(vault: TestVault(), name: "Work")
        host.resume()
        mac.resume()
        worker.resume()
        defer { worker.lock(stopping: true); mac.lock(stopping: true); host.lock(stopping: true) }
        try host.host(enabled: true, background: false, phone: true)
        let peer = try await pair(mac, with: host, rights: [.browse, .collect], phone: true)
        try await waitForOutbox(mac.client)
        precondition(mac.client.box != nil)
        try await contendedUnlock(mac, peer: peer)
        let service = try await outboxRecovery(worker, with: host)
        guard peer.key != service.key, peer.port != service.port else { throw LinkFailure() }
        try await expectFailure { _ = try await service.call(.page(scope: "all", term: "", offset: 0, limit: 1)) }
        print("PASS · TLS pairing, replay rejection, per-device grants")

        let folder = Library.support.appendingPathComponent("UploadCheck")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("demo.jsonl")
        try Data("marker".utf8).write(to: file)
        let source = AgentFile(file)!
        let outbox = try StudioOutbox(folder: folder, peer: peer)
        let id = "session-" + Library.hash("distinct")
        let entry = Capture(id: id, kind: "conversation", url: "", title: "Sky", text: "",
                            source: "Codex", turns: sample.turns)
        var imageEntry = entry
        imageEntry.turns?[0].imageCount = 1
        imageEntry.turns?[0].images = ["local-preview-only"]
        try await outbox.stage([imageEntry], file: source, agent: .codex)
        let cold = try StudioOutbox(folder: folder, peer: peer)
        let waiting = try await cold.next(sources: [.codex])!
        precondition(waiting.packet.turns[0].images == nil && waiting.packet.turns[0].imageCount == 1)
        let replay = try await peer.call(.upload(waiting.packet)).receipt!
        let confirmation = try await peer.call(.upload(waiting.packet)).receipt!
        precondition(replay.changed && !confirmation.changed)
        var follow = entry
        follow.turns?.append(.init(role: "user", text: "Evergreen", at: 1780201102))
        try await cold.stage([follow], file: source, agent: .codex)
        try await cold.confirm(waiting, receipt: confirmation)
        let delta = try await cold.next(sources: [.codex])!
        precondition(delta.packet.turns.count == 1 && delta.packet.base?.count == 2)
        let saved = try await peer.call(.upload(delta.packet)).receipt!
        try await cold.confirm(delta, receipt: saved)
        let empty = try await cold.count()
        precondition(empty == 0 && saved.id == replay.id)
        let query = StudioCall.page(scope: "session", term: "Evergreen", offset: 0, limit: 24)
        let items = try await mac.request(query).items!
        precondition(items.count == 1)
        print("PASS · offline queue, lost acknowledgement, delta and remote search")
        let status = try await peer.call(.status)
        let json = String(decoding: try JSONEncoder().encode(status), as: UTF8.self)
        precondition(!json.contains("models") && !json.contains("prompt"))
        let decoder = JSONDecoder()
        for call in [#"{"ask":{"model":"x","question":"?","scope":"all","term":"","offset":0,"references":[]}}"#,
                     #"{"offer":{"route":"x","name":"demo"}}"#] {
            precondition((try? decoder.decode(StudioCall.self, from: Data(call.utf8))) == nil)
        }
        let oldRights = try decoder.decode(Set<StudioRight>.self, from: Data(#"["browse","provider"]"#.utf8))
        precondition(oldRights.intersection(StudioRight.allCases) == [.browse])
        print("PASS · retired calls rejected, legacy browsing preserved")
        var times = [Double]()
        for _ in 0..<30 {
            let start = Date()
            _ = try await peer.call(query)
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        times.sort()
        print("Loopback TLS + search, ms · median \(times[15]) / p95 \(times[28])")
        host.lock()
        try await expectFailure { _ = try await peer.call(query) }
        let restored = StudioGateway(vault: store, name: "Home")
        restored.resume()
        defer { restored.lock(stopping: true) }
        for _ in 0..<50 where restored.active.count < 2 { try await Task.sleep(for: .milliseconds(80)) }
        let reloaded = try await peer.call(query)
        precondition(reloaded.items == items)
        try restored.host(enabled: true, background: true, phone: false)
        for _ in 0..<50 where restored.active.count < 2 { try await Task.sleep(for: .milliseconds(80)) }
        restored.lock(forDevice: true)
        _ = try await peer.call(query)
        restored.lock()
        try await expectFailure { _ = try await peer.call(query) }
        restored.resume()
        for _ in 0..<50 where restored.active.count < 2 { try await Task.sleep(for: .milliseconds(80)) }
        try restored.revoke(peer.id)
        try await expectFailure { _ = try await peer.call(query) }
        _ = try await service.call(.status)
        try await LocalStore.shared.remove(saved.id)
        try await expectFailure { _ = try await LocalStore.shared.ingest(waiting.packet, from: peer.id) }
        print("PASS · lock, restart, independent revocation and withdrawal")
    }
}
