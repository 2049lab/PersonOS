import Foundation

/// Only an opaque identity and a version fingerprint are persisted. No second
/// copy of a body, filename or gallery location is kept in the sender's queue.
struct PersonalHostSourceItem: Sendable {
    let source: PersonalHostSource
    let original: String
    let media: Bool
    let motion: Bool
    let stamp: String
    var key: String { Library.hash((media ? (motion ? "motion/" : "media/") : "original/") + original) }

    init?(original row: DBRow) {
        guard let source = PersonalHostSource.classify(row) else { return nil }
        self.source = source
        original = row["id"]
        media = false
        motion = false
        stamp = Library.hash(row["item_id"] + "/" + row["version"])
    }

    init(media row: DBRow, motion: Bool) {
        source = row["kind"] == "photo" ? .photos : .videos
        original = row["id"]
        media = true
        self.motion = motion
        stamp = Library.hash(row.values.keys.sorted().map { "\(row[$0].utf8.count):\(row[$0])" }.joined())
    }
}

struct PersonalHostSourcePlan: Sendable {
    var status: PersonalHostSourceStatus
    var queue = [PersonalHostSourceItem]()
}

extension LocalStore {
    private func sourceDatabase() throws -> Archive {
        let a = try archive()
        try a.db.run("""
            CREATE TABLE IF NOT EXISTS host_source_baseline(
            token TEXT, item TEXT, PRIMARY KEY(token,item))
            """)
        try a.db.run("""
            CREATE TABLE IF NOT EXISTS host_source_outbox(
            peer TEXT, source TEXT, item TEXT, stamp TEXT, sequence INTEGER, tried REAL, receipt REAL,
            PRIMARY KEY(peer,source,item))
            """)
        return a
    }

    private static let sourceColumns = "id,channel,kind,source,attachment,mime_type,item_id,version"
    private static let sourceVisibility = """
        channel IN ('files','manual') AND \(visibleSource) AND \(sharedOriginal)
        AND NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')
        """

    private func sourceMedia(id: String? = nil) throws -> [DBRow] {
        guard let db = try mediaDB() else { return [] }
        let hash = try db.run("PRAGMA table_info(timeline_media)").contains { $0["name"] == "sha256" }
        return try db.cancellableRead("""
            SELECT id,kind,local_time,path,live_path,duration_ms,custom_title,custom_note,po_time_source
                   \(hash ? ",sha256" : "")
            FROM temp.visible_media WHERE kind IN ('photo','video') \(id == nil ? "" : "AND id=?")
            """, id.map { [$0] } ?? [])
    }

    private func sourceItems(_ sources: Set<PersonalHostSource>, in a: Archive) throws -> [PersonalHostSource: [PersonalHostSourceItem]] {
        var index = [PersonalHostSource: [PersonalHostSourceItem]]()
        let channels = Array(Set(sources.map(\.channel)))
        guard !channels.isEmpty else { return index }
        let slots = Array(repeating: "?", count: channels.count).joined(separator: ",")
        let rows = try a.db.cancellableRead("""
            SELECT \(Self.sourceColumns) FROM originals WHERE channel IN (\(slots)) AND \(Self.sourceVisibility)
            """, channels)
        for row in rows {
            try Task.checkCancellation()
            if let item = PersonalHostSourceItem(original: row), sources.contains(item.source) {
                index[item.source, default: []].append(item)
            }
        }
        if sources.contains(where: \.gallery) {
            for row in try sourceMedia() {
                try Task.checkCancellation()
                let item = PersonalHostSourceItem(media: row, motion: false)
                guard sources.contains(item.source) else { continue }
                index[item.source, default: []].append(item)
                if item.source == .photos, !row["live_path"].isEmpty {
                    index[item.source, default: []].append(.init(media: row, motion: true))
                }
            }
        }
        return index
    }

    private func sourceEnabled(_ source: PersonalHostSource, in a: Archive) throws -> Bool {
        try a.allowed(source.channel) && (!source.gallery || a.allowed("media"))
    }

    /// Freeze identities at the authorization boundary, never event times.
    /// An old photo imported tomorrow is new. An edit to an old note is not.
    func sourceSelections(_ scopes: [PersonalHostSource: PersonalHostSourceScope],
                          keeping previous: [PersonalHostSource: PersonalHostSourceSelection]) throws
        -> [PersonalHostSource: PersonalHostSourceSelection] {
        var result = [PersonalHostSource: PersonalHostSourceSelection]()
        var fresh = Set<PersonalHostSource>()
        for (source, scope) in scopes where scope != .off {
            if scope == .new && previous[source]?.scope != .new { fresh.insert(source) }
            result[source] = .init(scope: scope, baseline: scope == .new ? previous[source]?.baseline : nil)
        }
        guard !fresh.isEmpty else { return result }
        let a = try sourceDatabase()
        for source in fresh where try !sourceEnabled(source, in: a) {
            throw LinkFailure(String(localized: "请先恢复\(source.title)的本机访问权限，再设置仅新增。"))
        }
        let index = try sourceItems(fresh, in: a)
        try a.db.write {
            for source in fresh {
                let token = UUID()
                let insert = "INSERT OR IGNORE INTO host_source_baseline VALUES(?,?)"
                for item in index[source] ?? [] {
                    try Task.checkCancellation()
                    try a.db.run(insert, [token.uuidString, item.key])
                }
                // A missing baseline must never silently expand a grant to all history.
                try a.db.run(insert, [token.uuidString, source.rawValue])
                result[source] = .init(scope: .new, baseline: token)
            }
        }
        return result
    }

    func sourcePlans(for peer: PersonalHostPeer) throws -> [PersonalHostSource: PersonalHostSourcePlan] {
        let a = try sourceDatabase()
        let selections = peer.sourceSelections ?? [:]
        let available = try Set(selections.keys.filter { try sourceEnabled($0, in: a) })
        let index: [PersonalHostSource: [PersonalHostSourceItem]]
        var galleryIssue = false
        do {
            index = try sourceItems(available, in: a)
        } catch {
            // An unavailable external photo index must not stop journals and documents.
            try Task.checkCancellation()
            guard available.contains(where: \.gallery) else { throw error }
            galleryIssue = true
            index = try sourceItems(available.filter { !$0.gallery }, in: a)
        }
        var plans = [PersonalHostSource: PersonalHostSourcePlan]()
        for (source, selection) in selections where selection.scope != .off {
            var status = PersonalHostSourceStatus(scope: selection.scope)
            guard available.contains(source), !galleryIssue || !source.gallery else {
                status.issue = available.contains(source) ? String(localized: "照片索引暂时不可用。") : String(localized: "本机来源已暂停。")
                plans[source] = .init(status: status)
                continue
            }
            var skipped = Set<String>()
            if selection.scope == .new {
                if let token = selection.baseline {
                    skipped = Set(try a.db.run("SELECT item FROM host_source_baseline WHERE token=?", [token.uuidString]).map { $0["item"] })
                }
                guard skipped.contains(source.rawValue) else {
                    status.issue = String(localized: "无法核对新增范围，请关闭后重新选择。")
                    plans[source] = .init(status: status)
                    continue
                }
            }
            let receipts = try a.db.run("SELECT * FROM host_source_outbox WHERE peer=? AND source=?",
                                        [peer.id.uuidString, source.rawValue])
            let known = Dictionary(uniqueKeysWithValues: receipts.map { ($0["item"], $0) })
            let items = index[source] ?? []
            var pending = [(item: PersonalHostSourceItem, tried: Double)]()
            var confirmed = 0
            for item in items {
                let key = item.key
                guard !skipped.contains(key) else { continue }
                let old = known[key]
                if old?["stamp"] == item.stamp, old?.values["receipt"] != nil { confirmed += 1 }
                else { pending.append((item, Double(old?["tried"] ?? "") ?? 0)) }
            }
            status.local = items.count
            status.confirmed = confirmed
            status.pending = pending.count
            status.lastReceipt = receipts.compactMap { Double($0["receipt"]) }.max().map(Date.init(timeIntervalSince1970:))
            // Rotate unreadable entries to the back without advancing their checkpoints.
            plans[source] = .init(status: status, queue: pending.sorted { $0.tried < $1.tried }.map(\.item))
        }
        return plans
    }

    func beginSource(_ item: PersonalHostSourceItem, peer: UUID) throws -> Int {
        let db = try archive().db
        let values = [peer.uuidString, item.source.rawValue, item.key, item.stamp, String(Date().timeIntervalSince1970)]
        guard let row = try db.run("""
            INSERT INTO host_source_outbox VALUES(?,?,?,?,1,?,NULL)
            ON CONFLICT(peer,source,item) DO UPDATE SET
            sequence=sequence+(stamp<>excluded.stamp),stamp=excluded.stamp,tried=excluded.tried,receipt=NULL
            RETURNING sequence
            """, values).first, let sequence = Int(row["sequence"]) else { throw LinkFailure() }
        return sequence
    }

    func retrySourceFirst(_ item: PersonalHostSourceItem, peer: UUID) throws {
        try archive().db.run("""
            UPDATE host_source_outbox SET tried=-1 WHERE peer=? AND source=? AND item=? AND stamp=? AND receipt IS NULL
            """, [peer.uuidString, item.source.rawValue, item.key, item.stamp])
    }

    func confirmSource(_ item: PersonalHostSourceItem, peer: UUID, sequence: Int) throws -> Date {
        let now = Date()
        let rows = try archive().db.run("""
            UPDATE host_source_outbox SET receipt=? WHERE peer=? AND source=? AND item=? AND stamp=? AND sequence=?
            RETURNING sequence
            """, [String(now.timeIntervalSince1970), peer.uuidString, item.source.rawValue,
                  item.key, item.stamp, String(sequence)])
        guard rows.count == 1 else { throw LinkFailure() }
        return now
    }

    /// Re-check both the publication policy and the exact source revision for
    /// every block. No stale path is opened when an item is hidden or withdrawn.
    func checkSource(_ item: PersonalHostSourceItem) throws -> DBRow {
        let a = try archive()
        guard try sourceEnabled(item.source, in: a) else { throw LinkFailure(String(localized: "来源已暂停。")) }
        if item.media {
            if let row = try sourceMedia(id: item.original).first,
               PersonalHostSourceItem(media: row, motion: item.motion).stamp == item.stamp { return row }
        } else if let row = try a.db.run("""
            SELECT \(Self.sourceColumns) FROM originals WHERE id=? AND \(Self.sourceVisibility)
            """, [item.original]).first,
            let current = PersonalHostSourceItem(original: row), current.stamp == item.stamp, current.source == item.source {
            return row
        }
        throw LinkFailure(String(localized: "原件已更新或停止共享。"))
    }
}
