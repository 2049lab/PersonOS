import Foundation
import SQLite3

extension StoreUpgrade {
    static let registry = StoreUpgrade(file: Library.database, applicationID: 0x504F5352, columns: [
        "media_edits": "media_id,title,note,hidden",
        "agent_files": "source,path_hash,stamp",
        "policy": "key,value",
        "import_marks": "item,digest",
        "import_batches": "id,source,started,state,added,updated,duplicates,skipped,failed,issue",
        "import_items": "batch,item",
        "audit": "stamp,channel,action,item",
        "paired_journals": "seq,item,removed",
        "journal_bin": "item,deleted,folder",
        "access_history": "id,stamp,receipt",
    ], primaryKeys: ["agent_files": "source,path_hash", "import_items": "batch,item", "audit": ""])
}

extension Archive {
    /// Access receipts, the browser bridge and the desktop all use this opener.
    /// No projection or Kristal worker is needed for an up-to-date registry.
    static func openRegistry() throws -> SQL {
        try Library.prepare()
        let db = try StoreUpgrade.registry.open { db in
            try createTables(db)
            try migrateCaptures(db)
        }
        guard try db.run("PRAGMA journal_mode=WAL").first?["journal_mode"] == "wal" else {
            throw LocalFailure(String(localized: "无法启用资料库日志，请检查磁盘和文件权限。"))
        }
        // The CLI can be the first reader after the app quits. On macOS a read-only
        // connection cannot create missing WAL sidecars, even on an empty database.
        var persist: Int32 = 1
        guard sqlite3_file_control(db.db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist) == SQLITE_OK else {
            throw LocalFailure(String(localized: "无法保留资料库日志，请检查文件权限。"))
        }
        try db.run("SELECT 1 FROM sqlite_master LIMIT 1")
        return db
    }

    private static func createTables(_ db: SQL) throws {
        try db.run("""
            CREATE TABLE IF NOT EXISTS media_edits (
            media_id TEXT PRIMARY KEY, title TEXT NOT NULL, note TEXT NOT NULL, hidden INTEGER NOT NULL DEFAULT 0)
            """)
        try db.run("CREATE TABLE IF NOT EXISTS agent_files(source TEXT, path_hash TEXT, stamp TEXT NOT NULL, PRIMARY KEY(source,path_hash))")
        try db.run("CREATE TABLE IF NOT EXISTS policy(key TEXT PRIMARY KEY,value TEXT NOT NULL)")
        try db.run("CREATE TABLE IF NOT EXISTS import_marks(item TEXT PRIMARY KEY,digest TEXT NOT NULL)")
        try db.run("CREATE INDEX IF NOT EXISTS import_digest ON import_marks(digest)")
        try db.run("""
            CREATE TABLE IF NOT EXISTS import_batches(
                id TEXT PRIMARY KEY, source TEXT NOT NULL, started REAL NOT NULL, state TEXT NOT NULL,
                added INTEGER DEFAULT 0, updated INTEGER DEFAULT 0, duplicates INTEGER DEFAULT 0,
                skipped INTEGER DEFAULT 0, failed INTEGER DEFAULT 0, issue TEXT DEFAULT '')
            """)
        try db.run("""
            CREATE TABLE IF NOT EXISTS import_items(
                batch TEXT NOT NULL, item TEXT NOT NULL, PRIMARY KEY(batch,item))
            """)
        try db.run(
            "CREATE TABLE IF NOT EXISTS audit(stamp REAL NOT NULL, channel TEXT NOT NULL, action TEXT NOT NULL, item TEXT NOT NULL)"
        )
        try db.run("CREATE INDEX IF NOT EXISTS audit_time ON audit(stamp DESC)")
        // Coalesced change log for paired hand notes. Text and attachments stay in Kristal.
        try db.run("""
            CREATE TABLE IF NOT EXISTS paired_journals(
                seq INTEGER PRIMARY KEY AUTOINCREMENT, item TEXT UNIQUE NOT NULL, removed INTEGER NOT NULL)
            """)
        try db.run("CREATE TABLE IF NOT EXISTS journal_bin(item TEXT PRIMARY KEY, deleted TEXT NOT NULL, folder TEXT NOT NULL)")
        try db.run("""
            CREATE TABLE IF NOT EXISTS access_history(
                id TEXT PRIMARY KEY, stamp REAL NOT NULL, receipt TEXT NOT NULL)
            """)
        try db.run("CREATE INDEX IF NOT EXISTS access_by_time ON access_history(stamp DESC)")
    }

    // Only the original release had a durable captures table. Keep it untouched for rollback.
    // The marker commits after verified SDK readbacks. Interrupted attempts reuse each external ID.
    private static func migrateCaptures(_ db: SQL) throws {
        let marker = "SELECT value FROM policy WHERE key='archive-v1'"
        if let existing = try db.run(marker).first {
            guard existing["value"] == "ready" else { throw StoreUpgrade.Failure.invalid }
            return
        }
        if try !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='captures'").isEmpty {
            let originals = KristalArchive()
            let fields = Set(try db.run("PRAGMA main.table_info(captures)").map { $0["name"] })
            guard fields.isSuperset(of: ["id", "channel", "kind", "url", "title", "body", "source", "created", "updated"]),
                  try db.run("SELECT 1 FROM captures WHERE id IS NULL OR id='' OR typeof(id)!='text' OR instr(id,char(0))>0 LIMIT 1").isEmpty,
                  try db.run("SELECT 1 FROM captures GROUP BY id HAVING count(*)>1 LIMIT 1").isEmpty else {
                throw StoreUpgrade.Failure.invalid
            }
            var cursor = ""
            while true {
                try Task.checkCancellation()
                let batch = try db.run("SELECT * FROM main.captures WHERE id>? ORDER BY id LIMIT 32", [cursor])
                guard !batch.isEmpty else { break }
                for row in batch {
                    try Task.checkCancellation()
                    let original = Self.decode(row)
                    var source: URL?
                    if !original.attachment.isEmpty {
                        guard let file = Library.url(original.attachment, under: Library.attachments) else {
                            throw LocalFailure(String(localized: "旧附件位置无效，原资料保留，迁移已暂停。"))
                        }
                        source = file
                    }
                    let reply = try originals.call(.init(op: "migrate", channel: row["channel"],
                                                          capture: original, path: source?.path))
                    guard reply.rows.first?.capture.id == original.id else { throw LocalFailure(String(localized: "旧资料迁移校验失败")) }
                    cursor = original.id
                }
            }
        }
        try db.run("INSERT INTO policy VALUES('archive-v1','ready')")
    }
}
