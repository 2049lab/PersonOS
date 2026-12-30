import Foundation

enum PersonalHostClipScope: String, Codable, Sendable { case new, all }

/// The browser archive is the outbox. Only opaque IDs, versions, grant
/// baselines and receipts persist in the destination-specific manifest.
enum PersonalHostClipSync {
    static let desktop = Library.support.appendingPathComponent("Clips")

    static func configure(_ scope: PersonalHostClipScope?, peer: inout PersonalHostPeer, root: URL) throws {
        guard peer.rights.contains(.collect) else { throw LinkFailure(String(localized: "请先授权此设备向主机同步。")) }
        if let scope {
            let manifest = try Manifest(peer.id, root: root)
            if let token = peer.clipApproval, try manifest.read(scope, token) != nil {
                peer.clipScope = scope
                return // Repeating enable must retain work queued while offline.
            }
            let since = Date().timeIntervalSince1970
            let source = try PersonalHostClipSource()
            var excluded = [String]()
            if scope == .new { try source.scan { excluded += $0.map(\.id) } }
            peer.clipApproval = try manifest.approve(scope, since: since, excluded: excluded.sorted().joined(separator: "\n"))
        } else {
            peer.clipApproval = nil
        }
        peer.clipScope = scope
    }

    enum Issue: String, Codable, Sendable {
        case approval = "Check the clip grant and baseline. Use personos clips enable to authorize this scope."
        case archive = "Check browser access and the local archive runtime."
        case storage = "Cannot access the local receipt database."
        case permission = "Check the inbox version, browser access and this device’s clips permission."
        case offline = "Cannot reach the inbox. Pending clips will retry on the next scan."
        case invalid = "A clip changed, failed validation or exceeded the 8 MiB packet limit."
        case receipt = "The inbox did not confirm a clip. It will retry on the next scan."
        case withdrawal = "Update the inbox and renew the device’s clips permission for withdrawals."

        var message: String {
            switch self {
            case .approval: String(localized: "请重新选择剪藏同步范围。")
            case .archive: String(localized: "请检查本机的浏览器剪藏权限和原件库。")
            case .storage: String(localized: "无法打开剪藏回执库，请检查本机存储。")
            case .permission: String(localized: "请检查主机版本、浏览器剪藏开关和本设备的剪藏权限。")
            case .offline: String(localized: "主机暂时离线，恢复连接后自动重试。")
            case .invalid: String(localized: "剪藏已变化、附件无效或整条超过 8 MiB，其他剪藏会继续同步。")
            case .receipt: String(localized: "主机未确认，请检查主机连接及该剪藏是否已被编辑或删除。")
            case .withdrawal: String(localized: "撤回尚未获准，请更新主机并重新开启此设备的剪藏权限。")
            }
        }
    }

    struct Result: Codable, Sendable {
        let scope: PersonalHostClipScope
        var eligible = 0, sent = 0, errors = 0
        var confirmed: Int?
        var pending: Int?
        var connected: Bool?
        var issue: Issue?
        var lastReceipt: Date?
        var withdrawn: Int?

        var summary: String {
            "\(confirmed.map(String.init) ?? "?") confirmed   \(pending.map(String.init) ?? "?") pending   \(errors) errors"
        }

        mutating func fail(_ reason: Issue) {
            errors += 1
            issue = reason
        }
    }

    typealias Call = (PersonalHostCall) async throws -> PersonalHostReply

    private enum Work {
        case upload(PersonalHostClipSource.Item)
        case withdraw(PersonalHostClipRemoval)
        var id: String {
            switch self {
            case .upload(let item): item.id
            case .withdraw(let item): item.id
            }
        }
    }

    /// Keep at most one batch of originals. Rotate by stable ID so a refused
    /// withdrawal or a malformed item cannot permanently block later saves.
    private struct Batch {
        let cursor: String
        var work = [Work]()
        var eligible = 0, pending = 0, confirmed = 0

        mutating func add(_ page: [Work]) {
            pending += page.count
            work += page
            let cursor = self.cursor
            work.sort {
                if ($0.id > cursor) != ($1.id > cursor) { return $0.id > cursor }
                return $0.id < $1.id
            }
            if work.count > 32 { work.removeSubrange(32...) }
        }
    }

    static func sync(_ scope: PersonalHostClipScope, peer: PersonalHostPeer, root: URL, call: Call) async throws -> Result {
        var result = Result(scope: scope)
        guard peer.rights.contains(.collect), let token = peer.clipApproval else {
            result.fail(.approval)
            return result
        }
        do {
            try Task.checkCancellation()
            let manifest = try Manifest(peer.id, root: root)
            guard let row = try manifest.read(scope, token), let since = Double(row["since"]) else {
                result.fail(.approval)
                return result
            }
            result.lastReceipt = try manifest.lastReceipt(token)
            let source: PersonalHostClipSource
            do { source = try PersonalHostClipSource() }
            catch { result.fail(.archive); return result }
            if !row["revision"].isEmpty, source.revision == row["revision"], let count = Int(row["eligible"]) {
                result.eligible = count
                result.confirmed = count
                result.pending = 0
                return result
            }
            let receipts = try manifest.versions()
            let excluded = Set(row["excluded"].split(separator: "\n").map(String.init))
            var batch = Batch(cursor: row["cursor"])
            var removed = Set<String>()
            do {
                // Pre-upgrade node grants do not opt in to propagation of deletions.
                if peer.clipScope == scope { removed = try source.removals(since: since) }
                try source.scan { page in
                    var waiting = [Work]()
                    for item in page {
                        removed.remove(item.id)
                        guard scope == .all || (item.created >= since && !excluded.contains(item.id)) else { continue }
                        batch.eligible += 1
                        if receipts[item.id] == item.version { batch.confirmed += 1 }
                        else { waiting.append(.upload(item)) }
                    }
                    batch.add(waiting)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.fail(.archive); return result }
            if !removed.isEmpty {
                batch.add(try manifest.withdrawals(token, removed: removed).map(Work.withdraw))
            }
            result.eligible = batch.eligible
            result.pending = batch.pending
            result.confirmed = batch.confirmed
            if !batch.work.isEmpty {
                try await send(batch.work, source: source, manifest: manifest, token: token, call: call, result: &result)
            }
            if result.pending == 0 {
                try manifest.finish(token, revision: source.revision, eligible: batch.eligible)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { result.fail(.storage) }
        return result
    }

    private static func send(_ waiting: [Work], source: PersonalHostClipSource, manifest: Manifest, token: String,
                             call: Call, result: inout Result) async throws {
        let status: PersonalHostReply
        do {
            try Task.checkCancellation()
            status = try await call(.status)
            result.connected = true
            guard status.acceptsClips == true else { result.fail(.permission); return }
        } catch is CancellationError { throw CancellationError() }
        catch {
            result.connected = false
            result.fail(.offline)
            return
        }
        var remaining = 32 * 1024 * 1024
        for work in waiting {
            try Task.checkCancellation()
            let request: PersonalHostCall
            let digest: String
            do {
                switch work {
                case .upload(let item):
                    let packet = try source.packet(for: item)
                    request = .clip(packet)
                    digest = packet.digest
                case .withdraw(let removal):
                    guard status.acceptsClipRemovals == true else {
                        result.fail(.withdrawal)
                        try manifest.advance(token, id: work.id)
                        continue
                    }
                    request = .withdrawClip(removal)
                    digest = removal.digest
                }
                let bytes = try JSONEncoder().encode(request).count
                guard bytes <= remaining else { break }
                remaining -= bytes
                guard try PersonalHostClipSource.currentRevision() == source.revision else { throw IndexRevisionChanged() }
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.fail(.invalid)
                try manifest.advance(token, id: work.id)
                continue
            }
            // Remember before RPC so a lost upload reply followed by an
            // offline deletion can still retract the committed copy.
            if case .clip(let packet) = request { try manifest.attempt(token, packet: packet) }
            try Task.checkCancellation()
            let receipt: PersonalHostClipReceipt?
            do { receipt = try await call(request).clipReceipt }
            catch is CancellationError { throw CancellationError() }
            catch {
                result.fail(.receipt)
                try manifest.advance(token, id: work.id)
                return
            }
            try Task.checkCancellation()
            guard let receipt, receipt.committed, receipt.id == work.id, receipt.digest == digest else {
                result.fail(.receipt)
                try manifest.advance(token, id: work.id)
                continue
            }
            result.lastReceipt = try manifest.confirm(token, work: work, digest: digest)
            switch work {
            case .upload:
                result.sent += 1
                result.confirmed? += 1
            case .withdraw:
                result.withdrawn = (result.withdrawn ?? 0) + 1
            }
            result.pending? -= 1
        }
    }

    private struct Manifest {
        let peer: UUID
        let db: SQL

        init(_ peer: UUID, root: URL) throws {
            self.peer = peer
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            db = try SQL(root.appendingPathComponent(peer.uuidString + ".clips.sqlite3"), noFollow: true)
            try db.run("PRAGMA synchronous=FULL")
            try db.run("""
                CREATE TABLE IF NOT EXISTS scopes(
                    token TEXT PRIMARY KEY, since TEXT NOT NULL, excluded TEXT NOT NULL,
                    cursor TEXT NOT NULL DEFAULT '', revision TEXT, eligible INTEGER)
                """)
            try db.run("CREATE TABLE IF NOT EXISTS receipts(item TEXT PRIMARY KEY, version INTEGER NOT NULL, digest TEXT NOT NULL)")
            try db.run("""
                CREATE TABLE IF NOT EXISTS attempts(
                    item TEXT PRIMARY KEY, token TEXT NOT NULL, version INTEGER NOT NULL, video INTEGER NOT NULL)
                """)
            try db.run("CREATE TABLE IF NOT EXISTS progress(token TEXT PRIMARY KEY, stamp REAL NOT NULL)")
        }

        private func fingerprint(_ scope: PersonalHostClipScope, _ since: String, _ excluded: String) -> String {
            Library.hash(["clips/v1", peer.uuidString, scope.rawValue, since, excluded].joined(separator: "\n"))
        }

        func approve(_ scope: PersonalHostClipScope, since: Double, excluded: String) throws -> String {
            let token = fingerprint(scope, String(since), excluded)
            // Keep the previous baseline usable until the configuration commits.
            try db.run("INSERT INTO scopes(token,since,excluded) VALUES(?,?,?)", [token, String(since), excluded])
            return token
        }

        func read(_ scope: PersonalHostClipScope, _ token: String) throws -> DBRow? {
            guard let row = try db.run("SELECT * FROM scopes WHERE token=?", [token]).first,
                  fingerprint(scope, row["since"], row["excluded"]) == token else { return nil }
            return row
        }

        func versions() throws -> [String: Int] {
            var versions = [String: Int]()
            for row in try db.run("SELECT item,version FROM receipts") { versions[row["item"]] = Int(row["version"]) }
            return versions
        }

        func lastReceipt(_ token: String) throws -> Date? {
            guard let row = try db.run("SELECT stamp FROM progress WHERE token=?", [token]).first,
                  let time = Double(row["stamp"]) else { return nil }
            return Date(timeIntervalSince1970: time)
        }

        func withdrawals(_ token: String, removed: Set<String>) throws -> [PersonalHostClipRemoval] {
            try db.run("SELECT * FROM attempts WHERE token=?", [token]).compactMap { row in
                guard removed.contains(row["item"]), let version = Int(row["version"]) else { return nil }
                return PersonalHostClipRemoval(id: row["item"], video: row["video"] == "1", through: version)
            }
        }

        func attempt(_ token: String, packet: PersonalHostClipPacket) throws {
            try db.run("INSERT OR REPLACE INTO attempts VALUES(?,?,?,?)",
                       [packet.id, token, String(packet.version), packet.video ? "1" : "0"])
        }

        func advance(_ token: String, id: String) throws {
            try db.run("UPDATE scopes SET cursor=?, revision=NULL WHERE token=?", [id, token])
        }

        func confirm(_ token: String, work: Work, digest: String) throws -> Date {
            let stamp = Date()
            try db.write {
                switch work {
                case .upload(let item):
                    try db.run("INSERT OR REPLACE INTO receipts VALUES(?,?,?)", [item.id, String(item.version), digest])
                case .withdraw(let item):
                    try db.run("DELETE FROM receipts WHERE item=?", [item.id])
                    try db.run("DELETE FROM attempts WHERE item=? AND token=?", [item.id, token])
                }
                try db.run("INSERT OR REPLACE INTO progress VALUES(?,?)", [token, String(stamp.timeIntervalSince1970)])
                try advance(token, id: work.id)
            }
            return stamp
        }

        func finish(_ token: String, revision: String, eligible: Int) throws {
            try db.run("UPDATE scopes SET revision=?,eligible=? WHERE token=?", [revision, String(eligible), token])
        }
    }
}
