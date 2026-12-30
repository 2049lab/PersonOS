import Foundation

/// Isolated CLI entry point. The queue, checkpoints and confirmations use real
/// encrypted outboxes. The transport and elapsed time never need a live host.
/// Compile with the node-agents test sources, replacing NodeAgentsCheck.swift
/// with this file and adding NodeReport, NodeActivity, NodeLogin, NodeMirror
/// and NodeFolders. Set PERSONOS_HOME to a fresh, nonexistent test directory.
@main enum NodeMain {
    static let label = "test.personos.delivery"
    static let root = Library.support.appendingPathComponent("Node")
    static let peer = StudioPeer(id: UUID(), name: "PrivateFixture", port: 4040,
                                 key: StudioWire.secret(), rights: [.collect], sources: [.codex])

    static func check(_ ok: Bool, _ label: String) throws {
        guard ok else { throw LocalFailure("Delivery check failed: " + label) }
    }

    enum Result { case accepted, rejected, timeout, noReceipt, offline }

    static func simulate(_ box: StudioOutbox, _ replies: [Result]) async throws -> NodeReport {
        var report = NodeReport()
        report.sources["codex"] = .init(rejected: 1)
        report.failures = 1
        var clock = ContinuousClock.now
        var index = 0, online = true
        try await report.send(box, sources: [.codex], now: { clock }) { call in
            switch call {
            case .status:
                guard online else { throw LinkFailure("private network error") }
                return StudioReply()
            case .upload(let packet):
                precondition(index < replies.count, "Unexpected upload")
                defer { index += 1 }
                switch replies[index] {
                case .accepted:
                    return StudioReply(receipt: StudioReceipt(id: packet.id, changed: false))
                case .timeout:
                    clock = clock.advanced(by: .seconds(call.timeout))
                    throw LinkFailure("private error")
                case .rejected: throw LinkFailure("private error")
                case .noReceipt: return StudioReply()
                case .offline: online = false; throw LinkFailure("private error")
                }
            default: preconditionFailure("Unexpected RPC")
            }
        }
        try check(index == replies.count, "remaining packets were starved")
        return report
    }

    static func outbox(_ count: Int, folder: URL) async throws -> StudioOutbox {
        let box = try StudioOutbox(folder: folder, peer: peer)
        let url = folder.appendingPathComponent("private-path")
        try Data("fixture".utf8).write(to: url)
        let captures = (0..<count).map { index in
            Capture(id: "session-" + Library.hash(String(index)), kind: "conversation", url: "",
                    title: "private title", text: "", source: "Codex",
                    turns: [.init(role: "user", text: "private message", at: 1700000000)])
        }
        try await box.stage(captures, file: AgentFile(url)!, agent: .codex)
        return box
    }

    static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"]?.isEmpty == false,
              !FileManager.default.fileExists(atPath: Library.support.path)
        else { throw LocalFailure("Use a new isolated PERSONOS_HOME") }
        let settings = NodeSettings(host: "127.0.0.1", sources: ["codex"])
        try settings.save()
        try await NodeReport.sync(peer, settings: settings)
        let data = try Data(contentsOf: root.appendingPathComponent("status.json"))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let pass = json?["sessionDelivery"] as? [String: Any]
        try check(pass?["attempted"] as? Int == 0 && pass?["scanRejected"] as? Int == 0 &&
                  pass?["reachable"] == nil && json?["elapsedMs"] as? Int != nil, "idle pass diagnostics")

        let folder = root.appendingPathComponent("queued")
        let queue = try await outbox(7, folder: folder)
        var paused = NodeReport()
        try await paused.send(queue, sources: [.claude]) { _ in preconditionFailure("Paused source contacted host") }
        try check(paused.pending == 0 && paused.connected == nil, "paused source stays local")
        do {
            var cancelled = NodeReport()
            try await cancelled.send(queue, sources: [.codex]) { call in
                if case .status = call { return StudioReply() }
                throw CancellationError()
            }
            throw LocalFailure("Cancellation was swallowed")
        } catch is CancellationError {}
        try check(try await queue.count() == 7, "cancellation preserves queue")
        var delayed = try await simulate(queue, [.timeout, .timeout])
        let progress = delayed.sessionDelivery!
        try check(progress.reachable == true && delayed.connected == true && progress.scanRejected == 1 &&
                  progress.attempted == 2 && progress.receipts == 0 && progress.confirmed == 0 &&
                  progress.deadlineFailures == 2 && progress.stoppedAfterTimeouts && progress.uploadMs == 90_000 &&
                  delayed.failures == 3 && delayed.pending == 7, "two deadlines leave every packet pending")
        let cold = try StudioOutbox(folder: folder, peer: peer)
        let mixed = try await simulate(cold, [.timeout, .rejected, .timeout, .accepted, .timeout, .noReceipt, .accepted])
        try check(mixed.sessionDelivery?.deadlineFailures == 3 && mixed.sessionDelivery?.confirmed == 2 &&
                  mixed.sessionDelivery?.stoppedAfterTimeouts == false && mixed.pending == 5 && mixed.delivered == 2,
                  "only consecutive deadlines pause uploads")
        let offline = try await simulate(cold, [.offline])
        try check(offline.connected == false && offline.sessionDelivery?.reachable == false &&
                  offline.pending == 5 && offline.sessionDelivery?.attempted == 1, "failed probe stops the pass")
        let retry = try await simulate(cold, Array(repeating: .accepted, count: 5))
        try check(retry.pending == 0 && retry.delivered == 7 && retry.sessionDelivery?.confirmed == 5, "retry after restart")

        let blocked = root.appendingPathComponent("blocked")
        let local = try await outbox(1, folder: blocked)
        let db = try SQL(blocked.appendingPathComponent(peer.id.uuidString + ".sqlite3"))
        try db.run("CREATE TRIGGER block_delete BEFORE DELETE ON pending BEGIN SELECT RAISE(ABORT,'private'); END")
        let failed = try await simulate(local, [.accepted])
        try check(failed.sessionDelivery?.receipts == 1 && failed.sessionDelivery?.confirmed == 0 &&
                  failed.sessionDelivery?.deadlineFailures == 0 && failed.connected == true &&
                  failed.pending == 1 && failed.delivered == 0 && failed.failures == 2, "local confirmation rollback")
        try db.run("DROP TRIGGER block_delete")
        try check(try await simulate(local, [.accepted]).pending == 0, "retry after local recovery")

        let changed = root.appendingPathComponent("changed")
        let updated = try await outbox(1, folder: changed)
        var raced = NodeReport()
        var first = true
        try await raced.send(updated, sources: [.codex]) { call in
            guard case .upload(let packet) = call else { return StudioReply() }
            guard first else { throw LinkFailure("defer the replacement") }
            first = false
            let file = AgentFile(changed.appendingPathComponent("private-path"))!
            let next = Capture(id: packet.id, kind: "conversation", url: "", title: packet.title, text: "",
                               source: "Codex", turns: packet.turns + [.init(role: "assistant", text: "new", at: 1700000001)])
            try await updated.stage([next], file: file, agent: .codex)
            return StudioReply(receipt: StudioReceipt(id: packet.id, changed: true))
        }
        try check(try await updated.next(sources: [.codex])?.packet.turns.last?.text == "new",
                  "delayed receipt cannot remove a later revision")

        let legacy = #"{"date":123,"delivered":1,"pending":0,"staged":1,"failures":0}"#
        let history = root.appendingPathComponent("activity.json")
        try Data(("[\(legacy)]").utf8).write(to: history)
        delayed.lastPass = Date()
        delayed.elapsedMs = 90_001
        NodeActivity.record(delayed)
        NodeActivity.record(delayed)
        let saved = try Data(contentsOf: history)
        let rows = try JSONDecoder().decode([NodeScanRecord].self, from: saved)
        let historyJSON = try JSONSerialization.jsonObject(with: saved) as! [[String: Any]]
        let prior = historyJSON[1]["sessionDelivery"] as? [String: Any]
        try check(rows.count == 3 && rows.last?.delivered == 1 && prior?["attempted"] as? Int == 2 &&
                  historyJSON[1]["elapsedMs"] as? Int == 90_001, "mixed history and legacy reader")
        let old = #"{"delivered":2,"pending":0,"failures":0,"sources":{}}"#
        let decoded = try JSONDecoder().decode(NodeReport.self, from: Data(old.utf8))
        try check(decoded.sessionDelivery == nil && decoded.elapsedMs == nil, "legacy status")
        let output = String(decoding: try saved + JSONEncoder().encode(delayed), as: UTF8.self)
        for marker in ["private", "session-", "127.0.0.1", peer.id.uuidString, peer.key.base64EncodedString()] {
            try check(!output.lowercased().contains(marker.lowercased()), "aggregate diagnostics only")
        }
        print("PASS · deadline handling, independent rejection, queue recovery, aggregate diagnostics and legacy JSON")
    }
}
