import Foundation

extension LocalStore {
    /// This narrow projection remains usable while the desktop UI is locked.
    /// Never call the general reader or permit writes to a non-journal item.
    func pairedJournals(change: JournalChange?, after: Int64?) throws -> (rows: [JournalChange], changed: Bool) {
        guard (change == nil) != (after == nil) else { throw LinkFailure() }
        let store = try archive()
        guard try store.allowed("manual") else { throw LinkFailure(String(localized: "Mac 已暂停手记同步。")) }
        try purgeDeletedJournals()
        if let after {
            guard after >= 0 else { throw LinkFailure() }
            return (try journalRows(store, after: after), false)
        }
        guard let change, change.version >= 0, change.purged == nil else { throw LinkFailure() }
        let current = try journalRows(store, matching: change.id).first
        if let current, current.removed == true {
            // Only an explicit restore of this exact deletion can revive a journal.
            guard let deleted = current.deletedAt, change.restoreFrom == deleted,
                  change.removed != true, change.version <= current.version else { return ([current], false) }
            try restoreJournal(current.id, deletedAt: deleted)
            return (try journalRows(store, matching: change.id), true)
        }
        if let current, change.removed == true {
            guard change.version == current.version else { return ([current], false) }
            guard let deleted = change.deletedAt, deleted.isFinite, deleted > 0,
                  deleted <= Date().timeIntervalSince1970 + 300,
                  let record = try store.get(current.id), record.kind == "journal" else { throw LinkFailure() }
            try trashJournal(record, in: store, at: deleted)
            try purgeDeletedJournals()
            return (try journalRows(store, matching: current.id), true)
        }
        if let current, change.restoreFrom != nil { return ([current], false) }
        guard change.removed == nil, change.deletedAt == nil,
              !change.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              change.text.unicodeScalars.count <= JournalChange.maxLength, !change.text.utf8.contains(0),
              change.created.isFinite, change.created > 0,
              change.created <= Date().timeIntervalSince1970 + 86_400 else {
            throw LinkFailure(String(localized: "手记内容或时间无效。"))
        }
        if let current {
            if current.version != change.version || current.text == change.text {
                return ([current], false)
            }
            guard let capture = try store.get(change.id), capture.kind == "journal", capture.text == current.text else {
                throw LinkFailure(String(localized: "Mac 上的手记已变化。"))
            }
            _ = try save(change.text, file: nil, prior: capture)
        } else {
            guard change.version == 0, change.id.hasPrefix("iphone-"),
                  let uuid = UUID(uuidString: String(change.id.dropFirst(7))),
                  change.id == "iphone-" + uuid.uuidString, try store.get(change.id) == nil else {
                throw LinkFailure(String(localized: "找不到可同步的手记。"))
            }
            try savePhoneNote(id: uuid, text: change.text, created: change.created)
        }
        guard let saved = try journalRows(store, matching: change.id).first else { throw LinkFailure() }
        return ([saved], true)
    }

    private func journalRows(_ store: Archive, matching id: String? = nil, after: Int64 = 0) throws -> [JournalChange] {
        let predicate = id == nil ? "j.seq > ?" : "j.item = ?"
        let rows = try store.db.run("""
            SELECT j.seq, j.item, j.removed, o.body, o.created, b.deleted, b.folder
            FROM paired_journals j LEFT JOIN originals o ON o.id=j.item AND o.channel='manual' AND o.kind='journal'
            LEFT JOIN journal_bin b ON b.item=j.item
            WHERE \(predicate) AND (j.removed<>0 OR (o.id IS NOT NULL AND length(o.body) BETWEEN 1 AND \(JournalChange.maxLength)))
            ORDER BY j.seq LIMIT \(JournalChange.pageSize)
            """, [id ?? String(after)])
        return try rows.map { row in
            guard let version = Int64(row["seq"]) else { throw LinkFailure() }
            if row["removed"] == "1", !row["folder"].isEmpty {
                let saved = try deletedJournal(row)
                let text = saved.record.text
                return JournalChange(id: saved.id, version: version,
                                     text: text.unicodeScalars.count <= JournalChange.maxLength ? text : "",
                                     created: saved.record.created, removed: true, deletedAt: saved.deletedAt)
            }
            let removed = row["removed"] != "0"
            return JournalChange(id: row["item"], version: version, text: removed ? "" : row["body"],
                                 created: Double(row["created"]) ?? 0, removed: removed ? true : nil,
                                 purged: row["removed"] == "2" ? true : nil)
        }
    }
}
