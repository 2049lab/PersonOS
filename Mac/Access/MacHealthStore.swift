import CryptoKit
import Foundation
import Security

/// The health database is deliberately outside originals, FTS and the agent store.
/// Indexes are keyed tokens. The day, type name and each reading have authenticated encryption.
actor MacHealthStore {
    static let shared = MacHealthStore(root: Library.support, isolated: ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil)
    private let root: URL
    private let isolated: Bool
    private var secret: SymmetricKey?
    private var partial: (peer: UUID, batch: UUID, total: Int, data: Data)?
    private var db: SQL?
    private var lastContact: Date?
    private var liveProgress: HealthSyncProgress?
    private var cachedSummary: Summary?
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()

    init(root: URL, isolated: Bool) {
        self.root = root.appending(path: "AppleHealth", directoryHint: .isDirectory)
        self.isolated = isolated
    }

    private func key() throws -> SymmetricKey {
        if let secret { return secret }
        if isolated {
            let temporary = SymmetricKey(size: .bits256)
            secret = temporary
            return temporary
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.personos.local.health",
            kSecAttrAccount as String: "apple-health-v1"
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, value in value } as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            let k = SymmetricKey(data: data)
            secret = k
            return k
        }
        guard status == errSecItemNotFound, !FileManager.default.fileExists(atPath: file.path) else {
            throw LinkFailure(String(localized: "无法打开本机健康记录密钥。"))
        }
        let k = SymmetricKey(size: .bits256)
        var entry = query
        entry[kSecValueData as String] = k.withUnsafeBytes { Data($0) }
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else {
            throw LinkFailure(String(localized: "无法保存健康记录密钥。"))
        }
        secret = k
        return k
    }

    private var file: URL { root.appending(path: "Health.sqlite3") }

    private func database() throws -> SQL {
        if let db { return db }
        var folder = root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        _ = try key()
        let sql = try SQL(file)
        try sql.run("PRAGMA secure_delete=ON")
        try sql.run("CREATE TABLE IF NOT EXISTS destination(id TEXT PRIMARY KEY)")
        try sql.run("CREATE TABLE IF NOT EXISTS receipt(id INTEGER PRIMARY KEY, received TEXT NOT NULL)")
        try sql.run("CREATE TABLE IF NOT EXISTS kinds(code TEXT PRIMARY KEY, title TEXT NOT NULL)")
        try sql.run("CREATE TABLE IF NOT EXISTS days(day TEXT PRIMARY KEY, date TEXT NOT NULL)")
        try sql.run("CREATE TABLE IF NOT EXISTS samples(id TEXT PRIMARY KEY, code TEXT NOT NULL, day TEXT NOT NULL, body TEXT NOT NULL)")
        try sql.run("CREATE INDEX IF NOT EXISTS by_type_day ON samples(code,day)")
        try sql.run("INSERT INTO destination SELECT ? WHERE NOT EXISTS (SELECT 1 FROM destination)", [UUID().uuidString])
        db = sql
        return sql
    }

    private func token(_ value: String) throws -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: try key())).base64EncodedString()
    }

    private func seal(_ value: Data, context: String) throws -> String {
        guard let box = try AES.GCM.seal(value, using: key(), authenticating: Data(context.utf8)).combined else {
            throw LinkFailure(String(localized: "健康记录加密失败。"))
        }
        return box.base64EncodedString()
    }

    private func open(_ value: String, context: String) throws -> Data {
        guard let bytes = Data(base64Encoded: value) else { throw LinkFailure(String(localized: "健康记录不完整。")) }
        return try AES.GCM.open(.init(combined: bytes), using: key(), authenticating: Data(context.utf8))
    }

    private func destination(_ sql: SQL) throws -> UUID {
        guard let text = try sql.run("SELECT id FROM destination").first?["id"], let id = UUID(uuidString: text) else {
            throw LinkFailure(String(localized: "健康资料库无法打开。"))
        }
        return id
    }

    func receive(_ piece: HealthPiece?, peer: UUID, progress: HealthSyncProgress? = nil,
                 writeOnly: Bool = false) throws -> LinkReply {
        guard progress?.valid != false else { throw LinkFailure() }
        defer { if writeOnly && !isolated { secret = nil } }
        let sql = try database()
        let id = try destination(sql)
        guard let piece else {
            liveProgress = progress
            lastContact = .now
            return LinkReply(healthGeneration: id)
        }
        guard piece.generation == id, !piece.bytes.isEmpty, piece.bytes.count <= HealthPiece.size,
              (1...HealthPiece.maximum).contains(piece.total), piece.offset >= 0,
              piece.offset <= piece.total - piece.bytes.count else { throw LinkFailure() }
        if piece.offset == 0 { partial = (peer, piece.batch, piece.total, Data()) }
        guard partial?.peer == peer, partial?.batch == piece.batch, partial?.total == piece.total,
              partial?.data.count == piece.offset else { throw LinkFailure(String(localized: "请从头重试本批健康数据。")) }
        partial?.data.append(piece.bytes)
        let count = piece.offset + piece.bytes.count
        if count == piece.total, let data = partial?.data {
            partial = nil
            let delta = try decoder.decode(HealthDelta.self, from: data)
            try delta.validate()
            try sql.write {
                guard try destination(sql) == id else { throw LinkFailure() }
                try apply(delta, sql)
                let stamp = try seal(encoder.encode([Date.now]), context: "receipt")
                try sql.run("INSERT OR REPLACE INTO receipt VALUES(1,?)", [stamp])
            }
            cachedSummary = nil
            liveProgress = progress
        }
        lastContact = .now
        return LinkReply(healthGeneration: id, received: count)
    }

    private func apply(_ delta: HealthDelta, _ sql: SQL) throws {
        let code = try token("type:" + delta.type)
        let title = try seal(Data(delta.title.utf8), context: code)
        try sql.run("INSERT OR REPLACE INTO kinds VALUES(?,?)", [code, title])
        if delta.replace { try sql.run("DELETE FROM samples WHERE code=?", [code]) }
        var days = Set<Int>()
        for row in delta.added {
            let id = try token(code + row.id)
            let date = Int(floor(row.start / 86400))
            let day = try token("day:\(date)")
            if days.insert(date).inserted {
                let value = try seal(Data(String(date).utf8), context: day)
                try sql.run("INSERT OR IGNORE INTO days VALUES(?,?)", [day, value])
            }
            let value = try seal(encoder.encode(row), context: id + code + day)
            try sql.run("INSERT OR REPLACE INTO samples VALUES(?,?,?,?)", [id, code, day, value])
        }
        for id in delta.deleted {
            try sql.run("DELETE FROM samples WHERE id=?", [token(code + id)])
        }
    }

    struct Summary: Equatable, Sendable {
        var hasRecords = false
        var lastReceived: Date?
        var lastContact: Date?
        var batch: HealthSyncProgress?
        var receiving: Bool { lastReceived.map { Date.now.timeIntervalSince($0) < 6 } ?? false }
    }

    /// The gallery never needs to decrypt a sample or display the names of health conditions.
    func summary() throws -> Summary {
        guard FileManager.default.fileExists(atPath: file.path) else { return Summary() }
        if cachedSummary == nil {
            let sql = try database()
            var value = Summary(hasRecords: try !sql.run("SELECT 1 FROM samples LIMIT 1").isEmpty)
            if let row = try sql.run("SELECT received FROM receipt WHERE id=1").first {
                let data = try open(row["received"], context: "receipt")
                value.lastReceived = try decoder.decode([Date].self, from: data).first
            }
            cachedSummary = value
        }
        var value = cachedSummary ?? Summary()
        value.lastContact = lastContact
        if let lastContact, Date.now.timeIntervalSince(lastContact) < 15 { value.batch = liveProgress }
        return value
    }

    struct Group: Identifiable, Sendable {
        let id: String
        let name: String
        let count: Int
    }

    func groups() throws -> [Group] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let rows = try database().run("""
            SELECT s.code,k.title,COUNT(*) AS n FROM samples s JOIN kinds k ON s.code=k.code GROUP BY s.code
            """)
        return try rows.map { row in
            let name = try open(row["title"], context: row["code"])
            return Group(id: row["code"], name: String(decoding: name, as: UTF8.self), count: Int(row["n"]) ?? 0)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func dates(_ code: String) throws -> [Int] {
        let sql = try database()
        let days = try sql.run("SELECT day,date FROM days WHERE day IN (SELECT DISTINCT day FROM samples WHERE code=?)", [code])
        return try days.map { row in
            let bytes = try open(row["date"], context: row["day"])
            guard let day = Int(String(decoding: bytes, as: UTF8.self)) else { throw LinkFailure() }
            return day
        }.sorted(by: >)
    }

    func readings(_ code: String, day: Int) throws -> [HealthReading] {
        let date = try token("day:\(day)")
        return try database().run("SELECT id,body FROM samples WHERE code=? AND day=?", [code, date]).map { row in
            let data = try open(row["body"], context: row["id"] + code + date)
            return try decoder.decode(HealthReading.self, from: data)
        }.sorted { $0.start > $1.start }
    }

    func lock() {
        partial = nil
        lastContact = nil
        liveProgress = nil
        cachedSummary = nil
        if !isolated { secret = nil }
    }

    func clear() throws {
        partial = nil
        let sql = try database()
        try sql.write {
            try sql.run("DELETE FROM samples")
            try sql.run("DELETE FROM receipt")
            try sql.run("DELETE FROM kinds")
            try sql.run("DELETE FROM days")
            try sql.run("UPDATE destination SET id=?", [UUID().uuidString])
        }
        lastContact = nil
        liveProgress = nil
        cachedSummary = nil
    }
}
