import Foundation

/// The local archive is the retry queue. Only opaque IDs, versions and receipts
/// persist on the node. A missing baseline must never turn into a history grant.
enum NodeClips {
    static func scope(_ args: [String]) throws -> NodeHistory? {
        switch args {
        case ["clips", "enable"]: return .new
        case ["clips", "enable", "--include-history"]: return .all
        case ["clips", "disable"]: return nil
        default: throw LinkFailure("Use clips enable [--include-history], disable or status [--json].")
        }
    }

    static func label(_ scope: NodeHistory?) -> String {
        switch scope {
        case .new: "New only"
        case .all: "Including history"
        case nil: "Off"
        }
    }

    static func configure(_ scope: NodeHistory?, settings: inout NodeSettings, peer: inout StudioPeer) throws {
        guard peer.rights == [.collect] else { throw LinkFailure("Pair a capture node first.") }
        if let scope {
            let manifest = try Manifest(peer.id)
            if settings.clips == scope, let token = peer.clipApproval, try manifest.read(scope, token) != nil {
                return // Repeating enable must preserve work queued during a network outage.
            }
            let since = Date().timeIntervalSince1970
            let source = try StudioClipSource()
            var excluded = [String]()
            if scope == .new { try source.scan { excluded += $0.map(\.id) } }
            peer.clipApproval = try manifest.approve(scope, since: since, excluded: excluded.sorted().joined(separator: "\n"))
        } else { peer.clipApproval = nil }
        settings.clips = scope
    }

    enum Issue: String, Codable, Sendable {
        case approval = "Check the clip grant and baseline. Use personos clips enable to authorize this scope."
        case archive = "Check browser access and the local archive runtime."
        case storage = "Cannot access the local receipt database."
        case permission = "Check the inbox version, browser access and this device’s clips permission."
        case offline = "Cannot reach the inbox. Pending clips will retry on the next scan."
        case invalid = "A clip changed, failed validation or exceeded the 8 MiB packet limit."
        case receipt = "The inbox did not confirm a clip. It will retry on the next scan."
    }

    struct Result: Codable, Sendable {
        let scope: NodeHistory
        var eligible = 0, sent = 0, errors = 0
        var confirmed: Int?
        var pending: Int?
        var connected: Bool?
        var issue: Issue?

        var summary: String {
            "\(confirmed.map(String.init) ?? "?") confirmed   \(pending.map(String.init) ?? "?") pending   \(errors) errors"
        }

        mutating func fail(_ reason: Issue) {
            errors += 1
            issue = reason
        }
    }

    typealias Call = (StudioCall) async throws -> StudioReply

    /// Count all outstanding versions, but retain only one batch of originals.
    /// Rotate by stable ID so a failed item does not starve later clips.
    private struct Batch {
        let cursor: String
        var eligible = 0, pending = 0
        var items = [StudioClipSource.Item]()

        mutating func add(_ page: [StudioClipSource.Item], receipts: [String: Int]) {
            eligible += page.count
            let waiting = page.filter { receipts[$0.id] != $0.version }
            pending += waiting.count
            items += waiting
            let cursor = self.cursor
            items.sort {
                if ($0.id > cursor) != ($1.id > cursor) { return $0.id > cursor }
                return $0.id < $1.id
            }
            if items.count > 32 { items.removeSubrange(32...) }
        }
    }

    static func sync(_ scope: NodeHistory, peer: StudioPeer, call: Call) async throws -> Result {
        var result = Result(scope: scope)
        guard peer.rights == [.collect], let token = peer.clipApproval else {
            result.fail(.approval)
            return result
        }
        do {
            let manifest = try Manifest(peer.id)
            guard let row = try manifest.read(scope, token), let since = Double(row["since"]) else {
                result.fail(.approval)
                return result
            }
            result.confirmed = try manifest.count()
            let source: StudioClipSource
            do {
                source = try StudioClipSource()
            } catch {
                result.fail(.archive)
                return result
            }
            if !row["revision"].isEmpty, source.revision == row["revision"], let count = Int(row["eligible"]) {
                result.eligible = count
                result.pending = 0
                return result
            }
            let receipts = try manifest.versions()
            let excluded = Set(row["excluded"].split(separator: "\n").map(String.init))
            var batch = Batch(cursor: row["cursor"])
            do {
                try source.scan { page in
                    let items = page.filter { scope == .all || ($0.created >= since && !excluded.contains($0.id)) }
                    batch.add(items, receipts: receipts)
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.fail(.archive)
                return result
            }
            result.eligible = batch.eligible
            result.pending = batch.pending
            if !batch.items.isEmpty {
                try await send(batch.items, source: source, manifest: manifest, token: token, call: call, result: &result)
                result.confirmed = try manifest.count()
            }
            if result.pending == 0 {
                try manifest.finish(token, revision: source.revision, eligible: batch.eligible)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { result.fail(.storage) }
        return result
    }

    private static func send(_ waiting: [StudioClipSource.Item], source: StudioClipSource, manifest: Manifest, token: String,
                             call: Call, result: inout Result) async throws {
        do {
            guard try await call(.status).acceptsClips == true else {
                result.fail(.permission)
                return
            }
        } catch is CancellationError { throw CancellationError() }
        catch {
            result.connected = false
            result.fail(.offline)
            return
        }
        var remaining = 32 * 1024 * 1024
        for item in waiting {
            try Task.checkCancellation()
            let packet: StudioClipPacket
            do {
                packet = try source.packet(for: item)
                let bytes = try JSONEncoder().encode(StudioCall.clip(packet)).count
                guard bytes <= remaining else { break }
                remaining -= bytes
                try source.check(item)
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.fail(.invalid)
                try manifest.advance(token, item: item, digest: nil)
                continue
            }
            let receipt: StudioClipReceipt?
            do {
                try Task.checkCancellation()
                receipt = try await call(.clip(packet)).clipReceipt
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.connected = false
                result.fail(.receipt)
                try manifest.advance(token, item: item, digest: nil)
                return
            }
            guard let receipt, receipt.committed, receipt.id == packet.id, receipt.digest == packet.digest else {
                result.fail(.receipt)
                try manifest.advance(token, item: item, digest: nil)
                continue
            }
            try manifest.advance(token, item: item, digest: receipt.digest)
            result.sent += 1
            result.pending? -= 1
            result.connected = true
        }
    }

    private struct Manifest {
        let peer: UUID
        let db: SQL

        init(_ peer: UUID) throws {
            self.peer = peer
            db = try SQL(NodeMain.root.appendingPathComponent(peer.uuidString + ".clips.sqlite3"), noFollow: true)
            try db.run("PRAGMA synchronous=FULL")
            try db.run("""
                CREATE TABLE IF NOT EXISTS scopes(
                    token TEXT PRIMARY KEY, since TEXT NOT NULL, excluded TEXT NOT NULL,
                    cursor TEXT NOT NULL DEFAULT '', revision TEXT, eligible INTEGER)
                """)
            try db.run("CREATE TABLE IF NOT EXISTS receipts(item TEXT PRIMARY KEY, version INTEGER NOT NULL, digest TEXT NOT NULL)")
        }

        private func fingerprint(_ scope: NodeHistory, _ since: String, _ excluded: String) -> String {
            Library.hash(["clips/v1", peer.uuidString, scope.rawValue, since, excluded].joined(separator: "\n"))
        }

        func approve(_ scope: NodeHistory, since: Double, excluded: String) throws -> String {
            let token = fingerprint(scope, String(since), excluded)
            // Keep the preceding baseline usable until both Keychain and node.json commit.
            try db.run("INSERT INTO scopes(token,since,excluded) VALUES(?,?,?)", [token, String(since), excluded])
            return token
        }

        func read(_ scope: NodeHistory, _ token: String) throws -> DBRow? {
            guard let row = try db.run("SELECT * FROM scopes WHERE token=?", [token]).first,
                  fingerprint(scope, row["since"], row["excluded"]) == token else { return nil }
            return row
        }

        func versions() throws -> [String: Int] {
            var versions = [String: Int]()
            for row in try db.run("SELECT item,version FROM receipts") { versions[row["item"]] = Int(row["version"]) }
            return versions
        }

        func count() throws -> Int {
            Int(try db.run("SELECT count(*) AS n FROM receipts").first?["n"] ?? "") ?? 0
        }

        func advance(_ token: String, item: StudioClipSource.Item, digest: String?) throws {
            try db.write {
                if let digest {
                    try db.run("INSERT OR REPLACE INTO receipts VALUES(?,?,?)", [item.id, String(item.version), digest])
                }
                try db.run("UPDATE scopes SET cursor=?, revision=NULL WHERE token=?", [item.id, token])
            }
        }

        func finish(_ token: String, revision: String, eligible: Int) throws {
            try db.write {
                try db.run("DELETE FROM scopes WHERE token<>?", [token])
                try db.run("UPDATE scopes SET revision=?,eligible=? WHERE token=?", [revision, String(eligible), token])
            }
        }
    }
}
