import CryptoKit
import Foundation

struct PersonalHostReceipt: Codable, Sendable {
    let id: String
    let changed: Bool
    var count = 0
    var digest = ""
}

/// Only the selected conversation crosses the network. Captures can contain local paths,
/// annotations and embedded media, none of which is part of this protocol.
struct PersonalHostTranscript: Codable, Sendable {
    let id: String
    let agent: LocalAgent
    let title: String
    var turns: [SessionTurn]
    var base: PersonalHostReceipt?
    var started: Double?

    static func digest(_ turns: ArraySlice<SessionTurn>) -> String {
        var hash = SHA256()
        for turn in turns {
            let time = turn.at.map { Int64(($0 * 1000).rounded()) } ?? -1
            hash.update(data: Data("\(turn.role):\(time):\(turn.text.utf8.count):".utf8))
            hash.update(data: Data(turn.text.utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func delta(since receipt: PersonalHostReceipt?) -> Self {
        guard let receipt, receipt.count > 0, receipt.count <= turns.count,
              Self.digest(turns.prefix(receipt.count)) == receipt.digest else { return self }
        var result = self
        result.base = receipt
        result.turns = Array(turns.dropFirst(receipt.count))
        return result
    }

    func validate() throws {
        let bound = Date().timeIntervalSince1970 + 86400
        guard id.wholeMatch(of: #/session-[0-9a-f]{64}/#) != nil,
              !title.utf8.contains(0), title.utf8.count <= 4096,
              started.map({ $0 > 0 && $0 <= bound }) ?? true,
              (!turns.isEmpty || base != nil), turns.count <= 50000,
              turns.allSatisfy({ t in
                  ["user", "assistant"].contains(t.role) && t.images == nil && !t.text.isEmpty
                      && !t.text.utf8.contains(0) && (t.at.map { $0 > 0 && $0 <= bound } ?? true)
              }) else { throw LinkFailure(String(localized: "会话格式不受支持。")) }
    }
}

extension LocalStore {
    /// The original plus the last acknowledged prefix suffice to repair a lost receipt.
    /// Never accept an arbitrary base item supplied by another device.
    func ingest(_ packet: PersonalHostTranscript, from device: UUID) throws -> PersonalHostReceipt {
        try packet.validate()
        let a = try archive()
        guard try a.allowed("agents") else { throw LinkFailure(String(localized: "主机已暂停本地 AI 会话。")) }
        try a.db.run("""
            CREATE TABLE IF NOT EXISTS studio_origins(
            device TEXT, source TEXT, item TEXT, PRIMARY KEY(device,source,item))
            """)
        let source = Library.hash(packet.agent.rawValue + "/" + packet.id)
        var turns = packet.turns
        if let base = packet.base {
            let known = try a.db.run("SELECT 1 FROM studio_origins WHERE device=? AND source=? AND item=?",
                                     [device.uuidString, source, base.id])
            guard !known.isEmpty, base.count > 0, base.count <= 50000,
                  try a.allowed("restore:" + base.id), try a.get(base.id) != nil else {
                throw LinkFailure(String(localized: "主机已移除此会话或无法核对版本。"))
            }
            let history = try a.dialogue(base.id)
            guard history.count >= base.count, PersonalHostTranscript.digest(history.prefix(base.count)) == base.digest else {
                throw LinkFailure(String(localized: "主机的历史已变化，请重新同步。"))
            }
            turns = Array(history.prefix(base.count)) + turns
        }
        guard !turns.isEmpty, turns.count <= 50000 else { throw LinkFailure(String(localized: "会话过长。")) }
        let structured = turns.allSatisfy { $0.at != nil }
        let digest = structured ? PersonalHostTranscript.digest(turns[...]) : ""
        let text = AgentsView.transcript(turns, speaker: packet.agent.name)
        guard text.utf8.count <= 8 * 1024 * 1024 else { throw LinkFailure(String(localized: "单次会话超过 8 MiB。")) }
        // A divergent continuation gets its own stable branch. Replaying a shorter
        // prefix or retrying a lost response must never truncate either conversation.
        var key = "studio-" + source
        var inheritedCount = 0
        for _ in 0..<16 {
            guard try a.allowed("restore:" + key) else { throw LinkFailure(String(localized: "主机已移除此会话。")) }
            let old = try a.get(key)
            var changed = true
            var previousCount = 0
            if let old {
                guard old.kind == "conversation", old.source == packet.agent.name else { throw LinkFailure() }
                let history = try a.dialogue(key)
                let common = min(turns.count, history.count)
                let split = (0..<common).first { index in
                    let lhs = turns[index], rhs = history[index]
                    let a = ((lhs.at ?? 0) * 1000).rounded()
                    let b = ((rhs.at ?? 0) * 1000).rounded()
                    return lhs.role != rhs.role || lhs.text != rhs.text || a != b
                }
                if let split {
                    inheritedCount = max(inheritedCount, split)
                    key = "studio-" + Library.hash(key + "/" + PersonalHostTranscript.digest(turns.prefix(split + 1)))
                    continue
                }
                changed = turns.count > history.count
                previousCount = history.count
            }
            if changed {
                let entry = Capture(id: key, kind: "conversation", url: "", title: packet.title,
                                    text: text, source: packet.agent.name,
                                    occurred: packet.started ?? turns.first?.at, turns: turns)
                try saveSession(entry)
                try AgentHandoff.recordOrigins(in: a.db, id: key, agent: packet.agent, device: device,
                                               appended: turns.dropFirst(previousCount), inheritedCount: inheritedCount)
            }
            try a.db.run("INSERT OR IGNORE INTO studio_origins VALUES(?,?,?)", [device.uuidString, source, key])
            if changed { try a.log("access", "Mac 同步 · " + device.uuidString, key) }
            return PersonalHostReceipt(id: key, changed: changed, count: structured ? turns.count : 0, digest: digest)
        }
        throw LinkFailure(String(localized: "会话分支过多，请在主机核对原件。"))
    }
}

/// Pending snapshots and input checkpoints move together. Encryption is independent of
/// TLS. A new pairing gets a separate namespace and can never drain an old destination.
actor PersonalHostOutbox {
    private let db: SQL
    private let cipher: SymmetricKey

    init(folder: URL, peer: PersonalHostPeer) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let store = StoreUpgrade(file: folder.appendingPathComponent(peer.id.uuidString + ".sqlite3"),
                                 applicationID: 0x504F5351, columns: [
            "checkpoint": "agent,path,stamp", "baseline": "agent,token",
            "pending": "seq,agent,id,payload", "receipts": "id,object,turns,digest",
            "receipt_sources": "id,agent",
        ], primaryKeys: ["checkpoint": "agent,path", "baseline": "agent,token"])
        db = try store.open { db in
            try db.run("CREATE TABLE IF NOT EXISTS checkpoint(agent TEXT,path TEXT,stamp TEXT,PRIMARY KEY(agent,path))")
            try db.run("CREATE TABLE IF NOT EXISTS baseline(agent TEXT,token TEXT,PRIMARY KEY(agent,token))")
            try db.run("CREATE TABLE IF NOT EXISTS pending(seq INTEGER PRIMARY KEY AUTOINCREMENT,agent TEXT,id TEXT UNIQUE,payload TEXT)")
            try db.run("CREATE TABLE IF NOT EXISTS receipts(id TEXT PRIMARY KEY, object TEXT, turns INTEGER, digest TEXT)")
            // Older receipts cannot safely be attributed to a particular agent.
            try db.run("CREATE TABLE IF NOT EXISTS receipt_sources(id TEXT PRIMARY KEY, agent TEXT NOT NULL)")
        }
        cipher = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: peer.key),
                                       info: Data("PersonOS Studio Outbox v1".utf8), outputByteCount: 32)
        try db.run("PRAGMA cache_size=-1024")
    }

    /// A marker distinguishes an empty initial inventory from a source that has
    /// never been enabled. Store only opaque identifiers, scoped to this pairing.
    func baseline(for agent: LocalAgent) throws -> Set<String>? {
        let records = try db.run("SELECT token FROM baseline WHERE agent=?", [agent.id])
        guard !records.isEmpty else { return nil }
        return Set(records.map { $0["token"] }.filter { !$0.isEmpty })
    }

    func initializeBaseline(_ tokens: Set<String>, for agent: LocalAgent) throws {
        try db.write {
            guard try db.run("SELECT 1 FROM baseline WHERE agent=? LIMIT 1", [agent.id]).isEmpty else { return }
            try db.run("INSERT INTO baseline VALUES(?,'')", [agent.id])
            for token in tokens {
                try Task.checkCancellation()
                try db.run("INSERT INTO baseline VALUES(?,?)", [agent.id, token])
            }
        }
    }

    func includeHistory(for agent: LocalAgent) throws {
        guard try !db.run("SELECT 1 FROM baseline WHERE agent=? LIMIT 1", [agent.id]).isEmpty else { return }
        try db.write {
            try db.run("DELETE FROM baseline WHERE agent=?", [agent.id])
            // One agent database contains both included and excluded sessions.
            // Keep its per-session fingerprints when rescanning historical rows.
            if agent.usesDatabase {
                try db.run("DELETE FROM checkpoint WHERE agent=? AND path NOT LIKE 'session-%'", [agent.id])
            }
        }
    }

    func pending(_ files: [AgentFile], agent: LocalAgent) throws -> [AgentFile] {
        let rows = try db.run("SELECT path,stamp FROM checkpoint WHERE agent=? AND path NOT LIKE 'session-%'", [agent.id])
        let known = Dictionary(uniqueKeysWithValues: rows.map { ($0["path"], $0["stamp"]) })
        return files.filter { known[$0.key] != $0.stamp }
    }

    @discardableResult
    func stage(_ entries: [Capture], file: AgentFile, agent: LocalAgent) throws -> Int {
        try db.write {
            var staged = 0
            let encoder = JSONEncoder()
            if agent.usesDatabase { encoder.outputFormatting = .sortedKeys }
            for entry in entries {
                try Task.checkCancellation()
                // Codex can include local preview slots even on a non-preview read.
                // Keep the normalized caption and count. Never stage pixels or file URLs.
                let turns = (entry.turns ?? []).map { turn in
                    SessionTurn(role: turn.role, text: turn.text, at: turn.at, imageCount: turn.imageCount)
                }
                let packet = PersonalHostTranscript(id: entry.id, agent: agent, title: entry.title,
                                              turns: turns, started: entry.occurred)
                try packet.validate()
                let bytes = try encoder.encode(packet)
                // A single WAL write can change just one out of thousands of
                // sessions. Never enqueue another copy of an unchanged packet.
                if agent.usesDatabase {
                    let mac = Data(HMAC<SHA256>.authenticationCode(for: bytes, using: cipher)).base64EncodedString()
                    let values = [agent.id, entry.id, mac]
                    guard try db.run("SELECT 1 FROM checkpoint WHERE agent=? AND path=? AND stamp=?", values).isEmpty
                    else { continue }
                    try db.run("INSERT OR REPLACE INTO checkpoint VALUES(?,?,?)", values)
                }
                guard bytes.count <= 9 * 1024 * 1024,
                      let sealed = try AES.GCM.seal(bytes, using: cipher, authenticating: Data(entry.id.utf8)).combined
                else { throw LocalFailure(String(localized: "会话过大，原件保留在本机。")) }
                try db.run("INSERT OR REPLACE INTO pending(agent,id,payload) VALUES(?,?,?)",
                           [agent.id, entry.id, sealed.base64EncodedString()])
                staged += 1
            }
            try db.run("INSERT OR REPLACE INTO checkpoint VALUES(?,?,?)", [agent.id, file.key, file.stamp])
            return staged
        }
    }

    struct Delivery: Sendable {
        let seq: String
        let packet: PersonalHostTranscript
    }

    func next(sources: Set<LocalAgent>, after: Int = 0) throws -> Delivery? {
        let placeholders = sources.map { _ in "?" }.joined(separator: ",")
        guard !sources.isEmpty, let row = try db.run("""
            SELECT seq,id,payload FROM pending WHERE seq>? AND agent IN (\(placeholders)) ORDER BY seq LIMIT 1
            """, [String(after)] + sources.map(\.id)).first else { return nil }
        guard let sealed = Data(base64Encoded: row["payload"]) else { throw LocalFailure(String(localized: "待同步的会话无法打开。")) }
        let bytes = try AES.GCM.open(.init(combined: sealed), using: cipher, authenticating: Data(row["id"].utf8))
        let entry = try JSONDecoder().decode(PersonalHostTranscript.self, from: bytes)
        guard sources.contains(entry.agent), entry.id == row["id"] else { throw LocalFailure(String(localized: "会话来源不符。")) }
        let receipt = try db.run("SELECT * FROM receipts WHERE id=?", [entry.id]).first.map {
            PersonalHostReceipt(id: $0["object"], changed: false, count: Int($0["turns"]) ?? 0, digest: $0["digest"])
        }
        return Delivery(seq: row["seq"], packet: entry.delta(since: receipt))
    }

    func confirm(_ delivery: Delivery, receipt: PersonalHostReceipt) throws {
        try db.write {
            try db.run("INSERT OR REPLACE INTO receipts VALUES(?,?,?,?)",
                       [delivery.packet.id, receipt.id, String(receipt.count), receipt.digest])
            try db.run("INSERT OR REPLACE INTO receipt_sources VALUES(?,?)",
                       [delivery.packet.id, delivery.packet.agent.id])
            try db.run("DELETE FROM pending WHERE seq=?", [delivery.seq])
        }
    }

    func confirmed() throws -> Int {
        Int(try db.run("SELECT count(*) AS n FROM receipts").first?["n"] ?? "") ?? 0
    }

    struct Totals: Sendable {
        var pending = [LocalAgent: Int]()
        var delivered = [LocalAgent: Int]()
        var unattributed = 0
        var confirmed: Int { delivered.values.reduce(unattributed, +) }

        func receipts(for agent: LocalAgent) -> Int? {
            // Do not show a false zero or a partial count as the lifetime total.
            unattributed == 0 ? delivered[agent, default: 0] : nil
        }
    }

    /// One consistent view of acknowledgements and pending revisions. No
    /// decryption or transcript reads are needed to display the queue.
    func totals() throws -> Totals {
        var result = Totals()
        for row in try db.run("""
            SELECT agent, count(*) AS n, 0 AS sent FROM pending GROUP BY agent
            UNION ALL
            SELECT s.agent, count(*), 1 FROM receipts r
            LEFT JOIN receipt_sources s ON s.id=r.id GROUP BY s.agent
            """) {
            guard let count = Int(row["n"]) else { throw LocalFailure(String(localized: "无法读取同步统计。")) }
            if let agent = LocalAgent(rawValue: row["agent"]) {
                if row["sent"] == "1" { result.delivered[agent] = count }
                else { result.pending[agent] = count }
            } else if row["sent"] == "1" {
                result.unattributed += count
            }
        }
        return result
    }

    func count() throws -> Int { Int(try db.run("SELECT count(*) AS n FROM pending").first?["n"] ?? "") ?? 0 }

    func count(sources: Set<LocalAgent>) throws -> Int {
        guard !sources.isEmpty else { return 0 }
        let placeholders = sources.map { _ in "?" }.joined(separator: ",")
        return Int(try db.run("SELECT count(*) AS n FROM pending WHERE agent IN (\(placeholders))",
                              sources.map(\.id)).first?["n"] ?? "") ?? 0
    }
}
