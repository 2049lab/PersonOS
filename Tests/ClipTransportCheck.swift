import Foundation

/// Run two independent libraries over loopback. There is no discovery, pairing,
/// login service, external address or persistent credential in this fixture.
@MainActor enum ClipTransportCheck {
    private final class Vault: PAConfigurationStore {
        var bytes: Data?
        init(_ config: PersonalHostConfiguration) throws { bytes = try JSONEncoder().encode(config) }
        func read() -> Data? { bytes }
        func replace(_ data: Data) { bytes = data }
        func remove() { bytes = nil }
    }

    private static func check(_ ok: Bool, line: UInt = #line) throws {
        guard ok else { throw LocalFailure("Clip transport failed on line \(line)") }
    }

    private static let pixel = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    private static func shot(_ id: String) -> Capture {
        Capture(id: id, kind: "screenshot", url: "https://example.org/sample", title: "Test",
                text: "Local fixture", source: "Browser", attachment: "pixel.png")
    }

    private enum LegacyRequest: Codable, Sendable { case status }
    private struct LegacyReply: Codable, Sendable { var wire = 1; var acceptsFiles = true }

    // The child only consumes synthetic commands on its private pipe.
    static func inbox() async throws {
        setbuf(stdout, nil)
        guard let line = readLine(), let bytes = Data(base64Encoded: line) else { throw LinkFailure() }
        let peer = try JSONDecoder().decode(PersonalHostPeer.self, from: bytes)
        try check(peer.clipScope == nil && peer.clipApproval == nil && peer.acceptsClips == nil)
        let vault = try Vault(.init(hosting: true, bindAddress: "127.0.0.1", peers: [peer]))
        let host = PersonalHostGateway(vault: vault, name: "Fixture inbox")
        let store = try Archive(browserOnly: true)
        defer { host.lock(stopping: true) }
        while let command = await Task.detached(operation: { readLine() }).value {
            switch command {
            case "online":
                host.resume()
                for _ in 0..<100 where !host.active.contains(peer.id) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try check(host.active.contains(peer.id))
            case "offline": host.lock(stopping: true)
            case "allow": try host.allowClips(from: peer.id, enabled: true)
            case "deny": try host.allowClips(from: peer.id, enabled: false)
            case "paused": try store.setEnabled("browser", false)
            case "resume": try store.setEnabled("browser", true)
            case "one", "empty":
                try store.refresh()
                let rows = try store.db.run("SELECT * FROM originals")
                try check(rows.count == (command == "one" ? 1 : 0))
                if let row = rows.first {
                    try check(PersonalHostClipPacket.isImport(row["id"]) && row["version"] == "1")
                    try check(try PersonalHostClipSource.readBlob(row["blob_path"]) == pixel)
                }
            case "exit": return
            default: throw LinkFailure()
            }
            print("ok")
        }
    }

    static func run() async throws {
        let store = try Archive(browserOnly: true)
        let key = PersonalHostWire.secret()
        let peer = PersonalHostPeer(id: UUID(), name: "Fixture", port: UInt16.random(in: 49152...65535),
                                    key: key, rights: [.collect, .browse], address: "127.0.0.1")
        let host = Process(), input = Pipe(), output = Pipe()
        host.executableURL = Bundle.main.executableURL
        host.arguments = ["--clip-inbox"]
        var env = ProcessInfo.processInfo.environment
        env["PERSONOS_HOME"] = Library.support.appendingPathComponent("receiver").path
        host.environment = env
        host.standardInput = input
        host.standardOutput = output
        try host.run()
        defer {
            try? input.fileHandleForWriting.close()
            if host.isRunning { host.terminate() }
        }
        func write(_ line: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }
        func command(_ line: String) throws {
            try write(line)
            try check(output.fileHandleForReading.availableData == Data("ok\n".utf8))
        }
        try write(JSONEncoder().encode(peer).base64EncodedString())
        try command("empty")
        let sender = try await PersonalHostClipSync.preparing(.new, for: peer)
        let item = try store.save(shot("isolated"), channel: "browser", image: pixel)
        let packet = try PersonalHostClipPacket(item, bytes: pixel)
        func scan(_ call: PersonalHostClipSync.Call) async throws -> PersonalHostClipSync.Result {
            try await PersonalHostClipSync.sync(.new, peer: sender, root: PersonalHostClipSync.desktop, call: call)
        }
        let offline = try await scan(sender.call)
        try check(offline.pending == 1 && offline.issue == .offline)

        let legacy = try LinkListener(bindAddress: "127.0.0.1")
        defer { legacy.stop() }
        let old = try await legacy.serve(host: "127.0.0.1", name: "Fixture", limit: 4096, lifetime: 10) {
            (_: LegacyRequest) -> LegacyReply in LegacyReply()
        }
        let denied = try await scan { request in
            guard case .status = request else { throw LocalFailure("Disclosed to legacy host") }
            return try await PersonalHostWire.call(request, address: old.host, port: old.port, key: old.key)
        }
        try check(denied.pending == 1 && denied.issue == .permission)
        try command("online")
        let unapproved = try await scan(sender.call)
        try check(unapproved.issue == .permission)
        try command("allow")
        try command("paused")
        try check(try await sender.call(.status).acceptsClips != true)
        try command("resume")
        let current = try await sender.call(.status)
        try check(current.acceptsClips == true && current.acceptsClipRemovals == true)
        try check(try JSONDecoder().decode(LegacyReply.self, from: JSONEncoder().encode(current)).wire == 1)
        try command("deny")
        do {
            _ = try await sender.call(.clip(packet))
            throw LocalFailure("Revoked grant accepted")
        } catch is LinkFailure {}
        try command("empty")
        try command("allow")
        let lost = try await scan { request in
            let reply = try await sender.call(request)
            if case .clip = request { throw LinkFailure() }
            return reply
        }
        try check(lost.pending == 1 && lost.confirmed == 0)
        try command("one")
        let replay = try await scan { request in
            let reply = try await sender.call(request)
            if case .clip = request { try check(reply.clipReceipt?.changed == false) }
            return reply
        }
        try check(replay.confirmed == 1 && replay.pending == 0 && replay.lastReceipt != nil)
        try command("one")
        try command("offline")
        try store.remove(item.id)
        let removal = try await scan(sender.call)
        try check(removal.pending == 1 && removal.issue == .offline)
        try command("online")
        let unsupported = try await scan { request in
            guard case .status = request else { throw LinkFailure() }
            return PersonalHostReply(acceptsClips: true)
        }
        try check(unsupported.pending == 1 && unsupported.issue == .withdrawal)
        let retracted = try await scan(sender.call)
        try check(retracted.pending == 0 && retracted.withdrawn == 1 && retracted.confirmed == 0)
        try command("empty")
        do {
            _ = try await sender.call(.clip(packet))
            throw LocalFailure("Late delivery restored deleted copy")
        } catch is LinkFailure {}

        // If the sender never saw the original receipt, the preflight record
        // still authorizes a withdrawal for this grant and version.
        let lostItem = try store.save(shot("lost"), channel: "browser", image: pixel)
        let uncertain = try await scan { request in
            let reply = try await sender.call(request)
            if case .clip = request { throw LinkFailure() }
            return reply
        }
        try check(uncertain.pending == 1 && uncertain.confirmed == 0)
        try command("one")
        try store.remove(lostItem.id)
        let recovered = try await scan(sender.call)
        try check(recovered.withdrawn == 1 && recovered.pending == 0)
        try command("empty")

        // The desktop scheduler must pick up a save on resume, independently
        // of AI session subscriptions. Locking clears its status and stops it.
        try store.save(shot("scheduled"), channel: "browser", image: pixel)
        let vault = try Vault(.init(upstream: sender))
        let desktop = PersonalHostGateway(vault: vault, name: "Sender")
        desktop.resume()
        defer { desktop.lock(stopping: true) }
        for _ in 0..<300 where desktop.clipStatus[sender.id] == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(desktop.clipStatus[sender.id]?.confirmed == 1)
        try command("one")
        desktop.lock()
        try check(desktop.clipStatus.isEmpty)
        let disabled = try await PersonalHostClipSync.preparing(nil, for: sender)
        try check(disabled.clipApproval == nil && disabled.clipScope == nil)
        try write("exit")
        host.waitUntilExit()
        try check(host.terminationStatus == 0)
        print("PASS · two isolated archives, legacy wire, revocation, lost ACK, offline withdrawal and desktop scheduler")
    }
}
