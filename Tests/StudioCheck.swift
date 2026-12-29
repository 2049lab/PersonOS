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
        try await network(newer)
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
        try host.host(enabled: true, background: false, phone: false, route: nil)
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
        try host.host(enabled: true, background: false, phone: false, route: nil, bindAddress: network.address)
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

    @MainActor static func pair(_ node: StudioGateway, with host: StudioGateway,
                               rights: Set<StudioRight>, phone: Bool = false) async throws -> StudioPeer {
        try node.join(address: "127.0.0.1")
        guard let code = node.joining?.code else { throw LinkFailure("missing setup code") }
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

    @MainActor static func checkProvider(_ host: StudioGateway, _ node: StudioGateway,
                                         _ peer: StudioPeer, _ service: StudioPeer) async throws {
        guard let port = ProcessInfo.processInfo.environment["PERSONOS_STUDIO_PROVIDER"].flatMap(UInt16.init)
        else { return }
        let catalog = """
        {"providers":{"test":{"baseUrl":"http://127.0.0.1:\(port)/v1","api":"openai-completions",
          "apiKey":"local-fixture","models":[{"id":"example","name":"Example"}]}}}
        """
        let model = try PAModel.catalog(Data(catalog.utf8))[0]
        host.resolve = { $0 == model.historyID ? model : nil }
        node.resolve = host.resolve
        var provider = service
        provider.offer = model.historyID
        try node.configure(provider)
        for _ in 0..<100 where host.models.choices.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        guard let shared = host.models.choices.first else { throw LinkFailure("Provider not ready") }
        try host.host(enabled: true, background: false, phone: false, route: model.historyID)
        precondition(host.models.choices.contains(shared), "A local setting discarded an unrelated provider")
        let status = try await peer.call(.status)
        guard let routes = status.models, routes.count == 2 else { throw LinkFailure("Model did not register") }
        let body = String(decoding: try JSONEncoder().encode(status), as: UTF8.self)
        precondition(!body.contains("local-fixture") && !body.contains("127.0.0.1"))
        for route in routes {
            let answer = try await peer.call(.ask(model: route.id, question: "Spring?", scope: "all", term: "",
                                                  offset: 0, references: []))
            precondition(answer.answer == "Ready")
        }
        node.lock()
        print("PASS · both Pico provider paths, no endpoint or key on the wire")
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
        try host.host(enabled: true, background: false, phone: true, route: nil)
        let peer = try await pair(mac, with: host, rights: [.browse, .collect], phone: true)
        let service = try await pair(worker, with: host, rights: [.provider])
        guard peer.key != service.key, peer.port != service.port else { throw LinkFailure() }
        try await expectFailure { _ = try await service.call(.page(scope: "all", term: "", offset: 0, limit: 1)) }
        try await expectFailure { _ = try await peer.call(.offer(route: "x", name: "Demo")) }
        try await expectFailure { _ = try await service.call(.upload(sample)) }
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
        let fetch = Task {
            do { return try await service.call(.offer(route: "demo", name: "Test LLM")) }
            catch { print("Offer failed", error); throw error }
        }
        for _ in 0..<40 where host.models.choices.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        guard let offered = try await peer.call(.status).models?.first else {
            print("available", host.models.choices.count, host.config.peers.map { $0.rights })
            _ = try await fetch.value
            throw LinkFailure("no model")
        }
        try await expectFailure {
            _ = try await peer.call(.ask(model: offered.id, question: "?", scope: "session", term: "Evergreen",
                                         offset: 0, references: ["stale"]))
        }
        let response = Task {
            try await peer.call(.ask(model: offered.id, question: "Colour?", scope: "session", term: "Evergreen",
                                     offset: 0, references: [items[0].studioReference]))
        }
        guard let prompt = try await fetch.value.prompt else { throw LinkFailure("missing prompt") }
        precondition(prompt.excerpts.count == 1 && prompt.excerpts[0].contains("Evergreen"))
        try await expectFailure { _ = try await peer.call(.answer(id: prompt.id, route: "demo", text: "spoof")) }
        _ = try await service.call(.answer(id: prompt.id, route: "demo", text: "blue"))
        let reply = try await response.value
        precondition(reply.answer == "blue")
        print("PASS · request → gateway → model node → answer, rejected stale and spoofed replies")
        try await checkProvider(host, worker, peer, service)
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
        try restored.host(enabled: true, background: true, phone: false, route: nil)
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
