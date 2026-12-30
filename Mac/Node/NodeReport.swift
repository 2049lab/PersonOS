import Foundation

/// Aggregate counters only. Do not write paths, prompts or pairing material to logs.
struct NodeReport: Codable {
    typealias Source = NodeAgents.Source
    var folders: [String: NodeFolders.Stats]?
    var sentBytes: Int?
    var lastPass: Date?
    var sources = [String: Source]()
    var delivered = 0, pending = 0
    var connected: Bool?
    var failures = 0
    var elapsedMs: Int?
    var sessionDelivery: SessionDelivery?
    private static let url = NodeMain.root.appendingPathComponent("status.json")

    /// One pass of the session queue. A reachable inbox may still reject an
    /// upload, and a returned receipt may still fail to commit locally.
    struct SessionDelivery: Codable {
        var scanRejected: Int
        var reachable: Bool?
        var attempted = 0, receipts = 0, confirmed = 0
        var uploadMs = 0, deadlineFailures = 0, outboxFailures = 0
        var stoppedAfterTimeouts = false

        mutating func probe(_ call: (StudioCall) async throws -> StudioReply) async throws -> Bool {
            do {
                _ = try await call(.status)
                reachable = true
                return true
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                reachable = false
                return false
            }
        }

        mutating func upload(_ request: StudioCall, now: () -> ContinuousClock.Instant,
                             call: (StudioCall) async throws -> StudioReply) async throws
            -> (receipt: StudioReceipt?, expired: Bool) {
            attempted += 1
            let start = now()
            let receipt: StudioReceipt?
            do { receipt = try await call(request).receipt }
            catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                receipt = nil
            }
            let elapsed = start.duration(to: now())
            uploadMs += Int(elapsed / .milliseconds(1))
            // The wire collapses transport errors. Count failures that used the
            // full RPC budget without inferring a host cause.
            let expired = receipt == nil && elapsed >= .seconds(request.timeout)
            if expired { deadlineFailures += 1 }
            if receipt != nil { receipts += 1 }
            return (receipt, expired)
        }
    }

    static func read() -> Self {
        guard let bytes = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(Self.self, from: bytes)
        else { return Self() }
        return value
    }

    static func sync(_ peer: StudioPeer, settings: NodeSettings) async throws {
        let start = ContinuousClock.now
        guard peer.rights == [.collect], settings.agents.isSubset(of: peer.sources)
        else { throw LinkFailure("This pairing does not allow collection.") }
        var report = Self()
        report.sentBytes = 0
        if !settings.agents.isEmpty {
            let box = try StudioOutbox(folder: NodeMain.root, peer: peer)
            for agent in settings.agents {
                let result: Source
                do {
                    result = try await NodeAgents.scan(agent, history: settings.history?[agent.id] ?? .all, box: box)
                } catch is CancellationError { throw CancellationError() }
                catch { result = Source(rejected: 1) }
                report.sources[agent.id] = result
                report.failures += result.rejected
            }
            try await report.send(box, sources: settings.agents, call: peer.call)
        }
        let enabled = (settings.folders ?? []).filter(\.enabled)
        if !enabled.isEmpty {
            do {
                let result = try await NodeFolders.sync(enabled, peer: peer)
                report.folders = Dictionary(uniqueKeysWithValues: result.folders.map { ($0.key.uuidString, $0.value) })
                report.pending += result.pending
                report.delivered += result.delivered
                report.failures += result.rejected
                if let connected = result.connected { report.connected = connected && report.connected != false }
            } catch is CancellationError { throw CancellationError() }
            catch { report.failures += 1 }
        }
        for id in settings.connections ?? [] {
            try await report.mirror(id, peer: peer)
        }
        report.lastPass = Date()
        report.elapsedMs = Int(start.duration(to: .now) / .milliseconds(1))
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
        NodeActivity.record(report)
        if isatty(STDOUT_FILENO) == 1 { try report.show(.init(mode: "node", devices: 0), json: false) }
        if report.failures > 0 || report.connected == false { throw LinkFailure("Delivery incomplete. Check status.") }
    }

    mutating func send(_ box: StudioOutbox, sources enabled: Set<LocalAgent>,
                       now: () -> ContinuousClock.Instant = { .now },
                       call: (StudioCall) async throws -> StudioReply) async throws {
        var stats = SessionDelivery(scanRejected: sources.values.reduce(0) { $0 + $1.rejected })
        let queued = try await box.count(sources: enabled)
        var cursor = 0, consecutiveTimeouts = 0
        var budget = NodeAgents.UploadBudget()
        // Do not contact a peer for a paused source, even if it has queued sessions.
        if queued > 0, try await stats.probe(call) {
            do {
                for _ in 0..<256 {
                    try Task.checkCancellation()
                    guard let item = try await box.next(sources: enabled, after: cursor) else { break }
                    let request = StudioCall.upload(item.packet)
                    guard try budget.admit(request) else { break }
                    cursor = Int(item.seq) ?? cursor
                    let result = try await stats.upload(request, now: now, call: call)
                    guard let receipt = result.receipt else {
                        failures += 1
                        consecutiveTimeouts = result.expired ? consecutiveTimeouts + 1 : 0
                        guard try await stats.probe(call) else { break }
                        if consecutiveTimeouts >= 2 {
                            stats.stoppedAfterTimeouts = stats.attempted < queued
                            break
                        }
                        continue
                    }
                    consecutiveTimeouts = 0
                    do {
                        try await box.confirm(item, receipt: receipt)
                        stats.confirmed += 1
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        failures += 1
                        stats.outboxFailures += 1
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                failures += 1
                stats.outboxFailures += 1
            }
        }
        sessionDelivery = stats
        sentBytes = budget.bytes
        connected = stats.reachable
        pending = try await box.count(sources: enabled)
        delivered = try await box.confirmed()
    }

    // A health check (including over SSH) must never need to open the login Keychain.
    struct Role: Codable {
        var mode: String
        var devices: Int
        private static let file = NodeMain.root.appendingPathComponent("role.json")

        static func load() throws -> Self {
            guard FileManager.default.fileExists(atPath: file.path) else { return Self(mode: "unpaired", devices: 0) }
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        }

        func save() throws {
            try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
        }
    }

    func show(_ role: Role, json: Bool) throws {
        let mode = role.mode
        let settings = mode == "node" ? try NodeSettings.read() : nil
        let minutes = settings?.minutes ?? 0
        var counters = [String: Int]()
        if mode == "inbox", FileManager.default.fileExists(atPath: Library.database.path) {
            let db = try SQL(Library.database, readOnly: true)
            if try !db.run("SELECT name FROM sqlite_master WHERE type='table' AND name='studio_origins'").isEmpty {
                counters["accepted"] = Int(try db.run("SELECT COUNT(DISTINCT item) AS n FROM studio_origins").first?["n"] ?? "")
            }
        }
        if json {
            var fields: [String: Any] = ["mode": mode, "enabled": NodeLogin.enabled,
                                         "devices": role.devices, "totals": counters]
            if mode == "node" {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                fields["intervalMinutes"] = minutes
                fields["sync"] = try JSONSerialization.jsonObject(with: encoder.encode(self))
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys), as: UTF8.self))
            return
        }
        let color = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        let strong = color ? "\u{1B}[1m" : "", reset = color ? "\u{1B}[0m" : ""
        let heading = mode == "inbox" ? "Studio inbox" : mode == "node" ? "Capture node" : "Not paired"
        print("\n  \(strong)PersonOS\(reset)   /   \(heading)   ·   \(NodeLogin.enabled ? "At login" : "Manual")\n")
        if mode == "inbox" {
            print("  Network      Tailscale only")
            print("  Devices      \(role.devices) paired")
            print("  Accepted     \(counters["accepted"] ?? 0) sessions")
        } else if let settings {
            let names = settings.agents.map(\.name).sorted()
            let count = (settings.folders ?? []).filter(\.enabled).count
            print("  Sources      " + (names.isEmpty ? "No agents" : names.joined(separator: "  ·  ")))
            if count > 0 { print("  Folders      \(count) enabled") }
            if let links = settings.connections, !links.isEmpty {
                print("  Connections  " + links.joined(separator: "  ·  "))
            }
            print("  Interval     Every \(minutes) min")
            let outcome = connected.map { $0 ? "  ·  reached host" : "  ·  unreachable" } ?? ""
            let duration = elapsedMs.map { "  ·  \($0) ms" } ?? ""
            print("  Last pass    " + (lastPass?.formatted() ?? "Not yet") + outcome + duration)
            print("  Items        \(delivered) confirmed   \(pending) pending   \(failures) errors")
            if let s = sessionDelivery {
                print("  Sessions     \(s.scanRejected) scan errors   \(s.attempted) attempted   \(s.receipts) receipts   \(s.confirmed) confirmed this pass")
                print("  Uploads      \(s.uploadMs) ms   \(s.deadlineFailures) deadline failures   \(s.outboxFailures) local errors")
                if s.stoppedAfterTimeouts { print("               Remaining sessions will retry next pass.") }
            }
            if let sentBytes { print("  Session JSON \(sentBytes) bytes attempted this scan") }
        } else { print("  Run personos-node help to get started.") }
        print()
    }
}
