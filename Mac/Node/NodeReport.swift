import Foundation

/// Aggregate counters only. Do not write paths, prompts or pairing material to logs.
struct NodeReport: Codable {
    typealias Source = NodeAgents.Source
    /// Staging a session does not confirm delivery. Keep this pass's receipts
    /// separate from discovery and from the lifetime count of distinct IDs.
    struct Transfer: Codable {
        var sent = 0
        var pending: Int?
        var more = false
    }
    var transfers: [String: Transfer]?
    var hostHash: String?
    var sessionQueueUnavailable: Bool?
    var sessionPermissionDenied: Bool?
    var folders: [String: NodeFolders.Stats]?
    var clips: NodeClips.Result?
    var sentBytes: Int?
    var lastPass: Date?
    var sources = [String: Source]()
    var delivered = 0, pending = 0
    var connected: Bool?
    var failures = 0
    private static let url = NodeMain.root.appendingPathComponent("status.json")

    static func read() -> Self {
        guard let bytes = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(Self.self, from: bytes)
        else { return Self() }
        if let hash = value.hostHash {
            guard let settings = try? NodeSettings.read(), hash == Library.hash(settings.host) else { return Self() }
        }
        return value
    }

    static func sync(_ peer: StudioPeer, settings: NodeSettings) async throws {
        guard peer.rights == [.collect], settings.agents.isSubset(of: peer.sources)
        else { throw LinkFailure("This pairing does not allow collection.") }
        var report = Self(transfers: [:], hostHash: Library.hash(settings.host))
        report.sentBytes = 0
        if !settings.agents.isEmpty {
            do {
                let box = try StudioOutbox(folder: NodeMain.root, peer: peer)
                for agent in settings.agents {
                    let result: Source
                    do {
                        result = try await NodeAgents.scan(agent, history: settings.history?[agent.id] ?? .all, box: box)
                    } catch is CancellationError { throw CancellationError() }
                    catch { result = Source(rejected: 1) }
                    report.sources[agent.id] = result
                    report.failures += result.rejected
                    report.transfers?[agent.id] = Transfer()
                }
                try await report.send(box, to: peer, sources: settings.agents)
            } catch is CancellationError { throw CancellationError() }
            catch {
                // A local queue failure must not mask the pass or stop independent uploads.
                report.sessionQueueUnavailable = true
                report.failures += 1
            }
        }
        if let scope = settings.clips {
            let result = try await NodeClips.sync(scope, peer: peer, call: peer.call)
            report.clips = result
            report.transfers?["clips"] = Transfer(sent: result.sent, pending: result.pending)
            report.sources["clips"] = Source(eligible: result.eligible, staged: result.sent,
                                              skipped: result.eligible - (result.pending ?? 0) - result.sent,
                                              rejected: result.errors)
            report.delivered += result.confirmed ?? 0
            report.pending += result.pending ?? 0
            report.failures += result.errors
            if let connected = result.connected { report.connected = connected && report.connected != false }
        }
        let enabled = (settings.folders ?? []).filter(\.enabled)
        if !enabled.isEmpty {
            do {
                let result = try await NodeFolders.sync(enabled, peer: peer)
                report.folders = Dictionary(uniqueKeysWithValues: result.folders.map { ($0.key.uuidString, $0.value) })
                for (id, folder) in result.folders {
                    report.transfers?[id.uuidString] = Transfer(sent: folder.staged, pending: folder.pending)
                }
                report.pending += result.pending
                report.delivered += result.delivered
                report.failures += result.rejected
                if let connected = result.connected { report.connected = connected && report.connected != false }
            } catch is CancellationError { throw CancellationError() }
            catch {
                report.folders = Dictionary(uniqueKeysWithValues: enabled.map { ($0.id.uuidString, NodeFolders.Stats(rejected: 1)) })
                report.failures += enabled.count
            }
        }
        for id in settings.connections ?? [] {
            try await report.mirror(id, peer: peer)
        }
        report.lastPass = Date()
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
        NodeActivity.record(report)
        if isatty(STDOUT_FILENO) == 1 { try report.show(.init(mode: "node", devices: 0), json: false) }
        if report.failures > 0 || report.connected == false { throw LinkFailure("Delivery incomplete. Check status.") }
    }

    private mutating func send(_ box: StudioOutbox, to peer: StudioPeer, sources: Set<LocalAgent>) async throws {
        // Do not contact a peer for a paused source, even if it has queued sessions.
        if try await box.count(sources: sources) != 0 {
            sessionUpload: do {
                let status = try await peer.call(.status)
                connected = true
                // A legacy inbox has no flag. An explicit denial must stop
                // collection before any transcript reaches the network.
                if status.acceptsSessions == false {
                    sessionPermissionDenied = true
                    break sessionUpload
                }
                var cursor = 0
                var budget = NodeAgents.UploadBudget()
                for _ in 0..<256 {
                    try Task.checkCancellation()
                    let item: StudioOutbox.Delivery
                    do {
                        guard let next = try await box.next(sources: sources, after: cursor) else { break }
                        item = next
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        sessionQueueUnavailable = true
                        failures += 1
                        break
                    }
                    let request = StudioCall.upload(item.packet)
                    guard try budget.admit(request) else { break }
                    sentBytes = budget.bytes
                    cursor = Int(item.seq) ?? cursor
                    do {
                        guard let receipt = try await peer.call(request).receipt else { throw LinkFailure() }
                        try await box.confirm(item, receipt: receipt)
                        transfers?[item.packet.agent.id]?.sent += 1
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        failures += 1
                        self.sources[item.packet.agent.id]?.rejected += 1
                        _ = try await peer.call(.status)
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { connected = false }
        }
        for agent in sources {
            let count = try await box.count(sources: [agent])
            if count > 0 && sessionPermissionDenied == true {
                self.sources[agent.id]?.rejected += 1
                failures += 1
            }
            transfers?[agent.id]?.pending = count
            pending += count
        }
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

    func showClips(json: Bool) throws {
        guard try Role.load().mode == "node" else { throw LinkFailure("Pair a capture node first.") }
        let settings = try NodeSettings.read()
        if json {
            var fields: [String: Any] = ["enabled": settings.clips != nil, "scope": settings.clips?.rawValue ?? "off",
                                         "host": settings.host]
            if let clips, clips.scope == settings.clips, let lastPass {
                fields["lastPass"] = ISO8601DateFormatter().string(from: lastPass)
                fields["sync"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(clips))
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys), as: UTF8.self))
        } else {
            print("  Manual browser clips   \(NodeClips.label(settings.clips))   →   \(settings.host)")
            print("  Automatic visits, bookmarks, conversations and reading activity are excluded.")
            if let clips, clips.scope == settings.clips, let lastPass {
                print("  Last scan   \(lastPass.formatted())   ·   \(clips.summary)")
                if let issue = clips.issue { print("  \(issue.rawValue)") }
            } else if settings.clips != nil { print("  Waiting for the next scan.") }
        }
    }

    private var outcome: String {
        if failures > 0 { return "needs attention" }
        if connected == false { return "transfer interrupted" }
        if pending > 0 { return "delivery pending" }
        if transfers?.values.contains(where: \.more) == true { return "scan continues" }
        if let transfers, transfers.values.contains(where: { $0.sent > 0 }) { return "sent" }
        return connected == true ? "reached host" : "no changes"
    }

    private func showSources(_ settings: NodeSettings) {
        if sessionQueueUnavailable == true { print("  Sessions     Cannot read or update the local queue.") }
        if sessionPermissionDenied == true { print("  Sessions     The inbox has disabled session uploads.") }
        func line(_ id: String, _ label: String, _ rejected: Int, _ waiting: Int? = nil) {
            let transfer = transfers?[id]
            let sent = transfer.map { "\($0.sent) sent   " } ?? ""
            let queued = (transfer?.pending ?? waiting).map { "\($0) pending   " } ?? ""
            let more = transfer?.more == true ? "   ·   scan continues" : ""
            print("    \(label)   \(sent)\(queued)\(rejected) errors\(more)")
        }
        for id in settings.sources + (settings.connections ?? []) {
            if let source = sources[id] { line(id, id, source.rejected) }
        }
        for folder in settings.folders ?? [] where folder.enabled {
            let id = folder.id.uuidString
            if let result = folders?[id] { line(id, "Folder " + String(id.prefix(8)), result.rejected, result.pending) }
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
                fields["clipScope"] = settings?.clips?.rawValue ?? "off"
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
            if let scope = settings.clips {
                print("  Browser clips  " + NodeClips.label(scope))
                if let clips, clips.scope == scope {
                    print("                 " + clips.summary)
                    if let issue = clips.issue { print("                 " + issue.rawValue) }
                }
            }
            print("  Interval     Every \(minutes) min")
            print("  Last pass    " + (lastPass?.formatted() ?? "Not yet") + (lastPass == nil ? "" : "  ·  " + outcome))
            print("  Items        \(delivered) confirmed   \(pending) pending   \(failures) errors")
            showSources(settings)
            if let sentBytes { print("  Session JSON \(sentBytes) bytes attempted this scan") }
        } else { print("  Run personos-node help to get started.") }
        print()
    }
}
