import Foundation

struct DeletedJournal: Identifiable, Sendable {
    let record: Capture
    let deletedAt: Double
    var id: String { record.id }
    var expires: Date { Date(timeIntervalSince1970: deletedAt + JournalChange.retention) }
}

/// Keep a recoverable package outside the live Kristal library and its search indexes.
/// The durable directory and its marker precede withdrawal. A failed withdrawal stays live.
extension LocalStore {
    private var bin: URL { Library.support.appendingPathComponent("JournalBin", isDirectory: true) }

    private func package(_ name: String) throws -> URL {
        guard UUID(uuidString: name)?.uuidString == name,
              let url = Library.url(name, under: bin),
              url.path == bin.resolvingSymlinksInPath().appendingPathComponent(name).path,
              url.lastPathComponent == name else { throw LinkFailure(String(localized: "手记恢复目录不可用。")) }
        return url
    }

    private func attachment(_ record: Capture, in folder: URL) throws -> URL? {
        guard !record.attachment.isEmpty else { return nil }
        // Resolve the existing root first. Foundation cannot canonicalize an uncreated attachment.
        guard let url = Library.url("attachment/" + record.attachment, under: folder.resolvingSymlinksInPath()),
              url.lastPathComponent == record.attachment else { throw LinkFailure(String(localized: "附件名称无效。")) }
        return url
    }

    func trashJournal(_ original: Capture, in archive: Archive, at date: Double) throws {
        guard original.kind == "journal" else { throw LinkFailure() }
        let manager = FileManager.default
        let folder = bin.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var indexed = false
        defer { if !indexed { try? manager.removeItem(at: folder) } }
        var record = original
        if let target = try attachment(record, in: folder) {
            guard let path = record.blobPath, let file = Library.url(path, under: Library.kristal) else {
                throw LinkFailure(String(localized: "附件不可用，手记未删除。"))
            }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: file, to: target)
        }
        record.itemID = nil
        record.itemVersion = nil
        record.blobPath = nil
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("record.json"), options: .atomic)
        let previous = try archive.db.run("SELECT folder FROM journal_bin WHERE item=?", [original.id]).first
        try archive.db.run("INSERT OR REPLACE INTO journal_bin VALUES(?,?,?)",
                           [original.id, String(date), folder.lastPathComponent])
        indexed = true
        if let previous { try removePackage(previous["folder"]) }
        try archive.remove(original.id, keepingJournal: true)
    }

    private func removePackage(_ name: String) throws {
        let folder = try package(name)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func deletedJournal(_ row: DBRow) throws -> DeletedJournal {
        let folder = try package(row["folder"])
        let record = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: folder.appendingPathComponent("record.json")))
        guard let stamp = Double(row["deleted"]), stamp.isFinite, record.kind == "journal", record.id == row["item"] else {
            throw LinkFailure(String(localized: "无法读取已删除手记。"))
        }
        return DeletedJournal(record: record, deletedAt: stamp)
    }

    func deletedJournals() throws -> [DeletedJournal] {
        try purgeDeletedJournals()
        return try archive().db.run("""
            SELECT * FROM journal_bin b WHERE NOT EXISTS (SELECT 1 FROM originals WHERE id=b.item)
            ORDER BY CAST(deleted AS REAL) DESC
            """).map(deletedJournal)
    }

    func restoreJournal(_ id: String, deletedAt: Double) throws {
        let store = try archive()
        guard Date().timeIntervalSince1970 < deletedAt + JournalChange.retention,
              let row = try store.db.run("SELECT * FROM journal_bin WHERE item=?", [id]).first,
              Double(row["deleted"]) == deletedAt, try store.get(id) == nil else {
            throw LinkFailure(String(localized: "手记已恢复或已到保留期限。"))
        }
        let saved = try deletedJournal(row)
        let file = try attachment(saved.record, in: package(row["folder"]))
        var capture = saved.record
        capture.updated = Date().timeIntervalSince1970
        let linked = try store.db.run("SELECT item FROM paired_journals WHERE item=?", [id]).first != nil
        try store.save(capture, channel: "manual", file: file, syncJournal: linked)
        try removePackage(row["folder"])
        try store.db.run("DELETE FROM journal_bin WHERE item=?", [id])
    }

    func purgeDeletedJournals(now: Double = Date().timeIntervalSince1970) throws {
        let rows = try policyDB().run("SELECT * FROM journal_bin WHERE CAST(deleted AS REAL)<=?",
                                      [String(now - JournalChange.retention)])
        guard !rows.isEmpty else { return }
        let store = try archive()
        for row in rows {
            let id = row["item"]
            let gone = try store.get(id) == nil
            try removePackage(row["folder"])
            try store.db.write {
                if gone {
                    try store.db.run("""
                        INSERT OR REPLACE INTO paired_journals(item,removed)
                        SELECT item,2 FROM paired_journals WHERE item=? AND removed=1
                        """, [id])
                    try store.db.run("DELETE FROM policy WHERE key=?", ["local-journal:" + id])
                }
                try store.db.run("DELETE FROM journal_bin WHERE item=?", [id])
            }
        }
    }
}
