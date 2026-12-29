import Foundation
import CryptoKit
import SQLite3

/// A local, user-selected WeFlow JSON export. Never write a subscription marker or access the vault.
enum WeChatImport {
    static let database = Library.support.appendingPathComponent("WeChat/Imported/messages.sqlite3")

    static var available: Bool {
        (try? database.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0
    }

    struct Summary: Sendable {
        let chats, messages: Int
        let first, last: Date?
    }

    private struct Export: Decodable {
        struct Conversation: Decodable {
            let id, displayName: String
            let kind: Int
        }
        struct Message: Decodable {
            let id, conversationId, category, senderId, senderName, displayText: String
            let sentAtUnixMs: Int64
            let direction: Int

            var author: String {
                if category == "system" || direction == 3 { return "系统" }
                if direction == 2 { return "我" }
                return senderName.isEmpty ? senderId : senderName
            }
        }
        let version: Int
        let accountId: String
        let conversation: Conversation
        let messages: [Message]
    }

    static func summary(at path: URL = database) throws -> Summary? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let db = try SQL(path, readOnly: true)
        guard try !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='messages'").isEmpty else { return nil }
        return try summary(db)
    }

    private static func summary(_ db: SQL, schema: String = "main") throws -> Summary {
        let rows = try db.run("""
            SELECT (SELECT count(*) FROM \(schema).chats) AS chats, count(*) AS messages,
                min(sent) AS first, max(sent) AS last FROM \(schema).messages
            """)
        guard let row = rows.first, let chats = Int(row["chats"]), let messages = Int(row["messages"]) else {
            throw LocalFailure("无法读取本机导入记录。")
        }
        func date(_ key: String) -> Date? {
            Double(row[key]).map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        return Summary(chats: chats, messages: messages, first: date("first"), last: date("last"))
    }

    // One export directory contains one folder per conversation. Do not follow links or walk media trees.
    private static func files(_ folder: URL) throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        func contents(_ url: URL) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                                                        options: .skipsHiddenFiles)
        }
        var files = [URL]()
        for entry in try contents(folder) {
            let info = try entry.resourceValues(forKeys: keys)
            guard info.isSymbolicLink != true else { continue }
            let candidates = info.isDirectory == true ? try contents(entry) : [entry]
            for file in candidates where file.pathExtension.lowercased() == "json" {
                let values = try file.resourceValues(forKeys: keys)
                if values.isSymbolicLink != true && values.isRegularFile == true { files.append(file) }
            }
        }
        guard !files.isEmpty else { throw LocalFailure("请选择一次 WeFlow「JSON 数据」导出的文件夹。") }
        return files.sorted { $0.path < $1.path }
    }

    struct Preview: Sendable, Equatable {
        let hash: Data
        let added, changed, duplicates, chats: Int
    }

    static func preview(_ folder: URL, comparing path: URL = database) throws -> Preview {
        let (db, input) = try stage(folder)
        let existing = FileManager.default.fileExists(atPath: path.path)
        try db.run("ATTACH DATABASE ? AS target", [existing ? path.path : ":memory:"])
        try db.run("PRAGMA query_only=ON")
        try db.run("BEGIN")
        defer { _ = try? db.run("ROLLBACK") }
        return try compare(db, input)
    }

    static func load(_ folder: URL, into path: URL = database, expected: Preview? = nil) throws -> Summary {
        let (db, input) = try stage(folder)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try db.run("ATTACH DATABASE ? AS target", [path.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        return try db.write {
            // BEGIN IMMEDIATE holds the destination write lock through validation and merge.
            let current = try compare(db, input)
            if let expected, current != expected {
                throw LocalFailure("导出文件或本机消息已变化，请重新预览。")
            }
            try Task.checkCancellation()
            try schema(db, "target")
            try db.run("INSERT OR IGNORE INTO target.owner SELECT * FROM main.owner")
            try db.run("""
                INSERT INTO target.chats SELECT * FROM main.chats WHERE 1
                ON CONFLICT(id) DO UPDATE SET title=excluded.title,kind=excluded.kind
                WHERE title!=excluded.title OR kind!=excluded.kind
                """)
            try db.run("""
                INSERT INTO target.messages SELECT * FROM main.messages WHERE 1
                ON CONFLICT(chat,mid) DO UPDATE SET sent=excluded.sent,sender=excluded.sender,
                    body=excluded.body,category=excluded.category,direction=excluded.direction
                WHERE sent!=excluded.sent OR sender!=excluded.sender OR body!=excluded.body
                    OR category!=excluded.category OR direction!=excluded.direction
                """)
            let result = try summary(db, schema: "target")
            try Task.checkCancellation()
            return result
        }
    }

    private static func compare(_ db: SQL, _ input: Data) throws -> Preview {
        let totals = try summary(db)
        var hash = SHA256()
        hash.update(data: input)
        var matches = 0, duplicates = 0, changedChats = 0
        let tables = try db.run("""
            SELECT name FROM target.sqlite_master WHERE type='table' AND name IN ('owner','chats','messages')
            """)
        if !tables.isEmpty {
            guard tables.count == 3 else { throw LocalFailure("本机微信导入库不完整，已停止合并。") }
            guard try db.run("SELECT account FROM target.owner").first?["account"]
                    == db.run("SELECT account FROM main.owner").first?["account"] else {
                throw LocalFailure("微信账号不同，无法合并。")
            }
            // Only affected records participate. A different chat can be imported concurrently.
            changedChats = try fingerprint(db, &hash, """
                SELECT c.id,c.title,c.kind,c.title!=i.title OR c.kind!=i.kind
                FROM main.chats i JOIN target.chats c USING(id) ORDER BY i.id
                """).flagged
            let messages = try fingerprint(db, &hash, """
                SELECT p.chat,p.mid,p.sent,p.sender,p.body,p.category,p.direction,
                    m.sent=p.sent AND m.sender=p.sender AND m.body=p.body
                    AND m.category=p.category AND m.direction=p.direction
                FROM main.messages m JOIN target.messages p USING(chat,mid) ORDER BY m.chat,m.mid
                """)
            matches = messages.count
            duplicates = messages.flagged
        }
        return Preview(hash: Data(hash.finalize()), added: totals.messages - matches,
                       changed: matches - duplicates + changedChats, duplicates: duplicates, chats: totals.chats)
    }

    // Stream length-prefixed fields, including embedded NULs. The last column is the comparison flag.
    private static func fingerprint(_ db: SQL, _ hash: inout SHA256, _ query: String) throws -> (count: Int, flagged: Int) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db.db, query, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw LocalFailure("无法核对本机微信记录。")
        }
        defer { sqlite3_finalize(statement) }
        let flag = sqlite3_column_count(statement) - 1
        var count = 0, flagged = 0
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return (count, flagged) }
            guard status == SQLITE_ROW else { throw LocalFailure("无法核对本机微信记录。") }
            if count.isMultiple(of: 512) { try Task.checkCancellation() }
            hash.update(data: [UInt8(flag)])
            for i in 0..<flag {
                guard let field = sqlite3_column_text(statement, i) else { throw LocalFailure("本机微信记录不完整。") }
                let size = sqlite3_column_bytes(statement, i)
                withUnsafeBytes(of: size.bigEndian) { hash.update(bufferPointer: $0) }
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: field, count: Int(size)))
            }
            count += 1
            flagged += Int(sqlite3_column_int(statement, flag))
        }
    }

    private static func schema(_ db: SQL, _ name: String) throws {
        try db.run("CREATE TABLE IF NOT EXISTS \(name).owner (id INTEGER PRIMARY KEY CHECK(id=1), account TEXT NOT NULL)")
        try db.run("CREATE TABLE IF NOT EXISTS \(name).chats (id TEXT PRIMARY KEY, title TEXT NOT NULL, kind INTEGER NOT NULL)")
        try db.run("""
            CREATE TABLE IF NOT EXISTS \(name).messages (
                chat TEXT NOT NULL, mid TEXT NOT NULL, sent INTEGER NOT NULL, sender TEXT NOT NULL,
                body TEXT NOT NULL, category TEXT NOT NULL, direction INTEGER NOT NULL, PRIMARY KEY(chat,mid))
            """)
        if name == "target" {
            try db.run("CREATE INDEX IF NOT EXISTS target.by_time ON messages(sent DESC,chat DESC,mid DESC)")
        }
    }

    private static func stage(_ folder: URL) throws -> (SQL, Data) {
        let db = try SQL(folder, inMemory: true)
        try db.run("PRAGMA temp_store=MEMORY")
        let inputs = try files(folder)
        var fingerprint = SHA256()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        try db.write {
            try schema(db, "main")
            var account: String?
            for input in inputs {
                try Task.checkCancellation()
                let data = try Data(contentsOf: input)
                fingerprint.update(data: Data(SHA256.hash(data: data)))
                guard let batch = try? decoder.decode(Export.self, from: data),
                      batch.version == 1, !batch.accountId.isEmpty else {
                    throw LocalFailure("文件格式不匹配。请选择 WeFlow「JSON 数据」导出的文件夹。")
                }
                let identity = Library.hash("weflow-import/" + batch.accountId)
                if account == nil {
                    try db.run("INSERT INTO owner VALUES(1,?)", [identity])
                    account = identity
                }
                guard account == identity else { throw LocalFailure("微信账号不同，已取消本次导入。") }
                try insert(batch, db)
            }
            try Task.checkCancellation()
        }
        return (db, Data(fingerprint.finalize()))
    }

    private static func insert(_ batch: Export, _ db: SQL) throws {
        let chat = batch.conversation
        guard [1, 2].contains(chat.kind), !chat.id.isEmpty else {
            throw LocalFailure("仅支持私聊和群聊。请在 WeFlow 排除公众号后重新导出。")
        }
        try db.run("""
            INSERT INTO chats(id,title,kind) VALUES(?,?,?)
            ON CONFLICT(id) DO UPDATE SET title=excluded.title,kind=excluded.kind
            """, [chat.id, chat.displayName.isEmpty ? chat.id : chat.displayName, String(chat.kind)])
        for (offset,row) in batch.messages.enumerated() {
            if offset.isMultiple(of: 512) { try Task.checkCancellation() }
            guard row.conversationId == chat.id, !row.id.isEmpty, (1..<100_000_000_000_000).contains(row.sentAtUnixMs) else {
                throw LocalFailure("消息编号、时间或所属会话异常，已取消本次导入。")
            }
            let body = row.displayText.isEmpty ? "[\(row.category)]" : row.displayText
            try db.run("""
                INSERT INTO messages(chat,mid,sent,sender,body,category,direction) VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(chat,mid) DO UPDATE SET sent=excluded.sent,sender=excluded.sender,
                    body=excluded.body,category=excluded.category,direction=excluded.direction
                """, [chat.id, row.id, String(row.sentAtUnixMs), row.author, body, row.category, String(row.direction)])
        }
    }
}
