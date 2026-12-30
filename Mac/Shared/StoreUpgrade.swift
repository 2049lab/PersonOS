import CryptoKit
import Darwin
import Foundation
import SQLite3

/// Applies only to PersonOS-owned SQLite files. Never stamp the SDK, imported
/// media, or an external application's database with our format number.
struct StoreUpgrade {
    enum Failure: LocalizedError {
        case newer, invalid, space, backup, missing, interrupted

        var errorDescription: String? {
            switch self {
            case .newer: String(localized: "此资料由新版 PersonOS 管理。请更新应用后再打开。")
            case .invalid: String(localized: "资料格式或文件位置异常。请保留原文件，检查资料目录和权限。")
            case .space: String(localized: "可用空间不足，升级已暂停。请释放磁盘空间后重试。")
            case .backup: String(localized: "无法创建或核验升级备份。请检查磁盘空间和目录权限后重试。")
            case .missing: String(localized: "找不到原资料库。已暂停创建空库，请检查原目录及升级备份。")
            case .interrupted: String(localized: "未找到原资料库，可从本次中断前的备份恢复。")
            }
        }
    }

    let file: URL
    let applicationID: Int
    let columns: [String: String]
    let primaryKeys: [String: String]
    static let version = 1
    private let fm = FileManager.default
    private var folder: URL {
        file.deletingLastPathComponent().appendingPathComponent("Recovery").appendingPathComponent(file.lastPathComponent)
    }
    private var snapshot: URL { folder.appendingPathComponent("before-v1") }
    private var completed: URL { folder.appendingPathComponent("committed") }

    /// Never infer absence from a permission error, or follow a link to a file
    /// outside the library. SQLite's own no-follow flag protects the final open.
    private func exists(_ url: URL, directory: Bool = false, privateOnly: Bool = false) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw Failure.invalid
        }
        guard info.st_uid == getuid(),
              directory ? info.st_mode & S_IFMT == S_IFDIR : info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1,
              !privateOnly || info.st_mode & 0o077 == 0 else { throw Failure.invalid }
        return true
    }

    private func lease() throws -> FileHandle {
        guard try exists(file.deletingLastPathComponent(), directory: true) else { throw Failure.invalid }
        for path in [folder.deletingLastPathComponent(), folder] {
            guard mkdir(path.path, 0o700) == 0 || errno == EEXIST,
                  try exists(path, directory: true, privateOnly: true) else { throw Failure.backup }
        }
        let path = folder.appendingPathComponent("writers.lock")
        let fd = Darwin.open(path.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Failure.backup }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard try exists(path, privateOnly: true) else { throw Failure.invalid }
        return handle
    }

    private func lock(_ lease: FileHandle, _ mode: Int32) throws {
        guard flock(lease.fileDescriptor, mode | LOCK_NB) == 0 else {
            throw LocalFailure(String(localized: "资料库正在使用。请退出其他版本的 PersonOS 或稍后重试。"), databaseBusy: true)
        }
    }

    private func present() throws -> Bool {
        let main = try exists(file)
        for suffix in ["-wal", "-shm", "-journal"] {
            if try exists(URL(fileURLWithPath: file.path + suffix)), !main { throw Failure.missing }
        }
        if !main {
            if try exists(completed) { throw Failure.missing }
            if try exists(snapshot, directory: true, privateOnly: true) { throw Failure.interrupted }
        }
        return main
    }

    private func version(_ db: SQL) throws -> Int {
        guard let number = try Int(db.run("PRAGMA user_version").first?["user_version"] ?? ""),
              let id = try Int(db.run("PRAGMA application_id").first?["application_id"] ?? "") else { throw Failure.invalid }
        guard number <= Self.version else { throw Failure.newer }
        guard number >= 0, id == applicationID || (number == 0 && id == 0) else { throw Failure.invalid }
        return number
    }

    private func validate(_ db: SQL, legacy: Bool) throws {
        let tables = Set(try db.run("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").map { $0["name"] })
        if legacy && !tables.isEmpty && tables.isDisjoint(with: columns.keys)
            && !(applicationID == Self.registry.applicationID && tables.contains("captures")) { throw Failure.invalid }
        for (table, fields) in columns {
            if legacy && !tables.contains(table) { continue }
            let info = try db.run("PRAGMA main.table_info(\(table))")
            let keys = info.filter { $0["pk"] != "0" }.sorted { $0["pk"] < $1["pk"] }
            let expected = primaryKeys[table] ?? String(fields.prefix { $0 != "," })
            guard tables.contains(table), info.map({ $0["name"] }).joined(separator: ",") == fields,
                  keys.map({ $0["name"] }).joined(separator: ",") == expected else { throw Failure.invalid }
        }
        for (table, field) in [("pending", "id"), ("paired_journals", "item")]
            where columns[table] != nil && tables.contains(table) {
            guard try !db.run("""
                SELECT 1 FROM pragma_index_list(?) i
                WHERE i."unique"=1 AND i.partial=0
                  AND (SELECT group_concat(name) FROM pragma_index_info(i.name))=? LIMIT 1
                """, [table, field]).isEmpty else { throw Failure.invalid }
        }
        if !legacy && applicationID == Self.registry.applicationID {
            guard try db.run("SELECT value FROM policy WHERE key='archive-v1'").first?["value"] == "ready"
            else { throw Failure.invalid }
        }
    }

    /// Cheap read-only launch gate. Old or incomplete stores wait for Touch ID
    /// before starting any background work that might open them for writing.
    func isReady() throws -> Bool {
        guard try present() else { return true }
        let db = try SQL(file, readOnly: true, noFollow: true)
        sqlite3_busy_timeout(db.db, 0)
        guard try version(db) == Self.version, try exists(completed),
              try db.run("PRAGMA journal_mode").first?["journal_mode"] == "wal" else { return false }
        try validate(db, legacy: false)
        return true
    }

    /// The shared lease spans the connection, including SDK calls made between
    /// SQL statements. An upgrade needs exclusive ownership AND SQLite's writer
    /// reservation, since pre-lease clients and Python workers use SQLite alone.
    func open(availableBytes: Int64? = nil, migrate: (SQL) throws -> Void) throws -> SQL {
        if try present() {
            // Reject future formats without opening a writable connection
            // (even closing a writable SQLite connection can checkpoint WAL).
            let probe = try SQL(file, readOnly: true, noFollow: true)
            do { _ = try version(probe) }
            catch let failure as LocalFailure {
                let code = sqlite3_extended_errcode(probe.db)
                if code == SQLITE_CANTOPEN, sqlite3_system_errno(probe.db) == ENOENT,
                   try !exists(URL(fileURLWithPath: file.path + "-wal")),
                   try !exists(URL(fileURLWithPath: file.path + "-journal")) {
                    // A checkpointed legacy WAL database can be missing its shared-memory file.
                    // Only probe the header. Recheck on the normal connection under the lease.
                    _ = try version(SQL(file, readOnly: true, immutable: true, noFollow: true))
                } else {
                    // SQLite needs a writable handle to recover a hot journal.
                    guard code == (SQLITE_READONLY | (3 << 8)) || code == (SQLITE_READONLY | (1 << 8))
                    else { throw failure }
                }
            }
        }
        let handle = try lease()
        try lock(handle, LOCK_SH)
        _ = try present()
        let db = try SQL(file, noFollow: true)
        let number = try version(db)
        try db.run("PRAGMA synchronous=FULL")
        if number == Self.version {
            try validate(db, legacy: false)
            if try !exists(completed) { try markCommitted() }
            try db.enableWriter(holding: handle)
            return db
        }
        try lock(handle, LOCK_EX)
        try db.write {
            guard try version(db) == number, try !exists(completed) else { throw Failure.invalid }
            try validate(db, legacy: true)
            if try !db.run("SELECT 1 FROM sqlite_master LIMIT 1").isEmpty {
                try backup(db, availableBytes: availableBytes)
            } else if try exists(snapshot, directory: true) {
                throw Failure.missing
            }
            try Task.checkCancellation()
            try migrate(db)
            try validate(db, legacy: false)
            try db.run("PRAGMA application_id=\(applicationID)")
            try db.run("PRAGMA user_version=\(Self.version)")
            try protect(db)
            try Task.checkCancellation()
        }
        try markCommitted()
        try lock(handle, LOCK_SH)
        try db.enableWriter(holding: handle)
        return db
    }

    private func markCommitted() throws {
        try Data(String(Self.version).utf8).write(to: completed, options: .atomic)
    }

    /// Releases older than the first version gate don't inspect user_version.
    /// A missing writer function makes their DML fail at prepare time. Readers
    /// can still query the unchanged tables without installing an extension.
    private func protect(_ db: SQL) throws {
        for table in columns.keys {
            for op in ["INSERT", "UPDATE", "DELETE"] {
                try db.run("""
                    CREATE TRIGGER po_v1_\(table)_\(op) BEFORE \(op) ON \(table)
                    WHEN personos_writer_version() != \(Self.version)
                      OR (SELECT user_version FROM pragma_user_version) != \(Self.version)
                    BEGIN SELECT RAISE(ABORT,'Incompatible PersonOS writer'); END
                    """)
            }
        }
    }

    private func checkSpace(_ db: SQL, availableBytes: Int64?) throws {
        let attributes = try fm.attributesOfFileSystem(forPath: folder.path)
        guard let free = availableBytes ?? (attributes[.systemFreeSize] as? NSNumber)?.int64Value,
              let pages = try Int64(db.run("PRAGMA page_count").first?["page_count"] ?? ""),
              let size = try Int64(db.run("PRAGMA page_size").first?["page_size"] ?? ""),
              free >= pages * size * 2 + 16 * 1024 * 1024 else { throw Failure.space }
    }

    private func hash(_ url: URL) throws -> String {
        guard try exists(url, privateOnly: true) else { throw Failure.backup }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var digest = SHA256()
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A second read connection sees the committed WAL under BEGIN IMMEDIATE.
    /// Copying the main file alone can omit receipts or even entire tables.
    private func copy(_ source: SQL, to url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.backup }
        close(fd)
        let target = try SQL(url, noFollow: true)
        guard let job = sqlite3_backup_init(target.db, "main", source.db, "main") else { throw Failure.backup }
        let result = sqlite3_backup_step(job, -1)
        let finish = sqlite3_backup_finish(job)
        if result == SQLITE_FULL || finish == SQLITE_FULL { throw Failure.space }
        guard result == SQLITE_DONE, finish == SQLITE_OK,
              try target.run("PRAGMA journal_mode=DELETE").first?["journal_mode"] == "delete",
              try target.run("PRAGMA quick_check(1)").first?["quick_check"] == "ok",
              try version(target) == 0 else { throw Failure.backup }
    }

    private func backup(_ db: SQL, availableBytes: Int64?) throws {
        try checkSpace(db, availableBytes: availableBytes)
        let staging = folder.appendingPathComponent("staging")
        if try exists(staging, directory: true, privateOnly: true) { try fm.removeItem(at: staging) }
        guard mkdir(staging.path, 0o700) == 0 else { throw Failure.backup }
        defer { try? fm.removeItem(at: staging) }
        let data = staging.appendingPathComponent("original.sqlite3")
        try copy(SQL(file, readOnly: true, noFollow: true), to: data)
        let digest = try hash(data)
        try Data(digest.utf8).write(to: staging.appendingPathComponent("sha256"), options: .withoutOverwriting)
        let flags = try exists(snapshot, directory: true, privateOnly: true) ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(staging.path, snapshot.path, UInt32(flags)) == 0 else { throw Failure.backup }
    }

    private func requireInterruptedUpgrade() throws {
        do { _ = try present() } catch Failure.interrupted { return }
        throw Failure.invalid
    }

    /// Explicit, authenticated recovery only. Rollback handles existing files.
    /// Never replace a live file, discard a journal, or replay a stale snapshot
    /// after a successful upgrade (which might resurrect revoked permissions).
    func restoreMissing() throws {
        let handle = try lease()
        try lock(handle, LOCK_EX)
        defer { try? handle.close() }
        try requireInterruptedUpgrade()
        let data = snapshot.appendingPathComponent("original.sqlite3")
        let checksum = snapshot.appendingPathComponent("sha256")
        guard try exists(checksum, privateOnly: true),
              try hash(data) == String(contentsOf: checksum, encoding: .utf8) else { throw Failure.backup }
        let source = try SQL(data, readOnly: true, immutable: true, noFollow: true)
        try validate(source, legacy: true)
        try checkSpace(source, availableBytes: nil)
        let stage = folder.appendingPathComponent("restoring")
        if try exists(stage, directory: true, privateOnly: true) { try fm.removeItem(at: stage) }
        guard mkdir(stage.path, 0o700) == 0 else { throw Failure.backup }
        defer { try? fm.removeItem(at: stage) }
        let tmp = stage.appendingPathComponent("restoring.sqlite3")
        try copy(source, to: tmp)
        try Task.checkCancellation()
        try requireInterruptedUpgrade()
        guard renamex_np(tmp.path, file.path, UInt32(RENAME_EXCL)) == 0 else { throw Failure.backup }
    }
}
