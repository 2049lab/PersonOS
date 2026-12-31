import CryptoKit
import Foundation
import SQLite3

enum Library {
    #if PERSONOS_SEPARATE_LIBRARY
    static let separateInstall = true
    // Derive storage from this signed bundle even when launched without an environment.
    static let support: URL = {
        let prefix = "com.personos.library."
        guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix(prefix),
              let id = UUID(uuidString: String(bundle.dropFirst(prefix.count))),
              bundle == prefix + id.uuidString.lowercased() else { exit(78) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PersonOS Libraries")
            .appendingPathComponent(id.uuidString.lowercased())
    }()
    static let media = support.appendingPathComponent("Media")
    static let kristal = support.appendingPathComponent(".kristal")
    static let agentHome = support.appendingPathComponent("fixture")
    #else
    static let separateInstall = false
    static let support =
        ProcessInfo.processInfo.environment["PERSONOS_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/PersonOS")
    static let media =
        ProcessInfo.processInfo.environment["PERSONOS_MEDIA"].map { URL(fileURLWithPath: $0) }
        ?? (ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/PersonOS")
            : support.appendingPathComponent("Media"))
    // An isolated app home must never read or write the user's default Kristal library.
    static let kristal = (ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
        ? FileManager.default.homeDirectoryForCurrentUser : support).appendingPathComponent(".kristal")
    static let agentHome = (ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
        ? FileManager.default.homeDirectoryForCurrentUser : support.appendingPathComponent("fixture")).resolvingSymlinksInPath()
    #endif
    static var protectedStores: [URL] {
        let current = [support, media, kristal]
        guard separateInstall else { return current }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return current + [support.deletingLastPathComponent(), home.appendingPathComponent(".kristal"),
                          home.appendingPathComponent("Library/Application Support/PersonOS"),
                          home.appendingPathComponent("Pictures/PersonOS")]
    }
    static let database = support.appendingPathComponent("PersonOS.sqlite3")
    static let imported = media.appendingPathComponent("Photos.sqlite3")
    static let attachments = support.appendingPathComponent("Attachments")
    static let bus = NSNotification.Name(separateInstall ? (Bundle.main.bundleIdentifier ?? "") + ".didChange"
                                         : "com.personos.local.didChange")
    static func prepare() throws {
        try FileManager.default.createDirectory(
            at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    static func url(_ relative: String, under root: URL) -> URL? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else {
            return nil
        }
        let u = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        return u.path.hasPrefix(root.standardizedFileURL.resolvingSymlinksInPath().path + "/") ? u : nil
    }
    private static let hexadecimal = Array("0123456789abcdef".utf8)
    static func hash(_ string: String) -> String {
        // Session and file scans derive an ID for every candidate, including unchanged files.
        let digest = SHA256.hash(data: Data(string.utf8))
        var bytes = [UInt8]()
        bytes.reserveCapacity(SHA256.Digest.byteCount * 2)
        for byte in digest {
            bytes.append(hexadecimal[Int(byte >> 4)])
            bytes.append(hexadecimal[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

struct LocalFailure: LocalizedError {
    let message: String
    let databaseBusy: Bool
    init(_ message: String, databaseBusy: Bool = false) {
        self.message = message
        self.databaseBusy = databaseBusy
    }
    var errorDescription: String? { message }
}

struct DBRow {
    let values: [String: String]
    subscript(_ name: String) -> String { values[name] ?? "" }
}

final class SQL {
    let db: OpaquePointer
    private var lease: FileHandle?
    init(_ file: URL, readOnly: Bool = false, immutable: Bool = false, inMemory: Bool = false,
         noFollow: Bool = false) throws {
        var ptr: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
            | (noFollow ? SQLITE_OPEN_NOFOLLOW : 0)
        let frozen = immutable && readOnly
        let path = inMemory ? ":memory:" : frozen ? file.absoluteString + "?immutable=1" : file.path
        guard sqlite3_open_v2(path, &ptr, flags | SQLITE_OPEN_FULLMUTEX | (frozen ? SQLITE_OPEN_URI : 0), nil) == SQLITE_OK, let ptr else {
            sqlite3_close(ptr)
            throw LocalFailure(String(localized: "无法打开本地资料，请检查文件权限"))
        }
        db = ptr
        sqlite3_busy_timeout(db, 4000)
    }
    func enableWriter(holding handle: FileHandle) throws {
        guard sqlite3_create_function_v2(db, "personos_writer_version", 0, SQLITE_UTF8 | SQLITE_INNOCUOUS,
            nil, { ctx, _, _ in sqlite3_result_int(ctx, Int32(StoreUpgrade.version)) }, nil, nil, nil) == SQLITE_OK
        else { throw LocalFailure(String(localized: "无法检查资料库写入版本。")) }
        lease = handle
    }
    deinit { sqlite3_close(db) }
    @discardableResult func run(_ sql: String, _ args: [String] = []) throws -> [DBRow] {
        var q: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK, let q else { throw failure() }
        defer { sqlite3_finalize(q) }
        guard sqlite3_bind_parameter_count(q) == args.count else { throw LocalFailure(String(localized: "查询参数不完整")) }
        for (i, arg) in args.enumerated() {
            guard
                sqlite3_bind_text(
                    q, Int32(i + 1), arg, Int32(arg.utf8.count),
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw failure() }
        }
        var out = [DBRow]()
        let cols = (0..<sqlite3_column_count(q)).map { String(cString: sqlite3_column_name(q, $0)) }
        while true {
            let status = sqlite3_step(q)
            if status == SQLITE_DONE { return out }
            guard status == SQLITE_ROW else { throw failure() }
            var values = [String: String](minimumCapacity: cols.count)
            for (i, col) in cols.enumerated() {
                if let raw = sqlite3_column_text(q, Int32(i)) { values[col] = String(cString: raw) }
            }
            out.append(DBRow(values: values))
        }
    }
    private func failure() -> LocalFailure {
        let code = sqlite3_errcode(db)
        if code == SQLITE_FULL { return LocalFailure(String(localized: "磁盘空间不足，请释放空间后重试。")) }
        if code == SQLITE_BUSY { return LocalFailure(String(localized: "本机资料库正忙，请稍后重试。"), databaseBusy: true) }
        return LocalFailure(String(localized: "本地数据库错误（\(String(code))）"))
    }
    /// Only for repeatable reads. Never replay a capture, deletion, or access receipt.
    static func retryRead<T>(isolation: isolated (any Actor)? = #isolation, _ read: () async throws -> T) async throws -> T {
        for delay in [150, 450] {
            try Task.checkCancellation()
            do { return try await read() }
            catch let failure as LocalFailure where failure.databaseBusy {
                try await Task.sleep(for: .milliseconds(delay))
            }
        }
        try Task.checkCancellation()
        return try await read()
    }

    func write<T>(_ block: () throws -> T) throws -> T {
        try transaction("BEGIN IMMEDIATE") {
            // Recheck before the block can call the SDK or advance a queue.
            if lease != nil {
                guard try run("PRAGMA user_version").first?["user_version"] == String(StoreUpgrade.version)
                else { throw StoreUpgrade.Failure.newer }
            }
            return try block()
        }
    }

    /// A TEMP-only write must not reserve the writer on every attached database.
    func updateProjection<T>(_ block: () throws -> T) throws -> T {
        try transaction("BEGIN DEFERRED", block)
    }

    private func transaction<T>(_ begin: String, _ block: () throws -> T) throws -> T {
        try run(begin)
        do {
            let v = try block()
            try run("COMMIT")
            return v
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }
}

struct SessionTurn: Codable, Sendable {
    let role, text: String
    let at: Double?
    var imageCount: Int?
    // Images travel only from the selected local log to the reader, never into an archive request.
    var images: [String]?

    enum CodingKeys: String, CodingKey { case role, text, at, imageCount, images }
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(role, forKey: .role)
        try box.encode(text, forKey: .text)
        try box.encodeIfPresent(at, forKey: .at)
        try box.encodeIfPresent(imageCount, forKey: .imageCount)
    }
}

struct Capture: Codable, Sendable {
    var id: String
    var kind: String
    var url: String
    var title: String
    var text: String
    var source: String
    var note: String = ""
    var tags: [String] = []
    var anchor: String = ""
    var html: String = ""
    var attachment: String = ""
    var created: Double = Date().timeIntervalSince1970
    var updated: Double = Date().timeIntervalSince1970
    var savedAt: Double { created }
    var occurred: Double?
    var timeSource: String?
    var duration: Double?
    var turns: [SessionTurn]?
    var userTimes: [Double]?
    // This relative path exists only in the current process. It is resolved by the SDK from the Blob ID.
    var blobPath: String?
    var mimeType: String?
    var itemID: String?
    var itemVersion: Int?
}

struct ImportMark: Sendable {
    let digest: String
    let batch: String?
    var clipVersion: Int? = nil

    func mark(at version: Int) -> String {
        clipVersion.map { "\($0):\(version):" + digest } ?? digest
    }
}

final class Archive {
    let db: SQL
    private let originals = KristalArchive()
    private(set) var revision: String?
    private let browserOnly: Bool
    init(browserOnly: Bool = false, loadOriginals: Bool = true) throws {
        self.browserOnly = browserOnly
        db = try Self.openRegistry()
        // Reuse existing search and calendar queries without retaining a second archive.
        try db.run("PRAGMA temp_store=MEMORY")
        try db.run("""
            CREATE TEMP TABLE originals(
                id TEXT PRIMARY KEY, channel TEXT, kind TEXT, url TEXT, title TEXT, body TEXT, source TEXT,
                note TEXT, tags TEXT, anchor TEXT, html TEXT, attachment TEXT, created REAL, updated REAL,
                occurred REAL, time_source TEXT, duration REAL, blob_path TEXT, mime_type TEXT, item_id TEXT UNIQUE, version INTEGER,
                user_times TEXT, media_passages TEXT)
            """)
        try db.run("CREATE TEMP TABLE original_tags(item TEXT, path TEXT, folded TEXT, PRIMARY KEY(item,folded))")
        try db.run("CREATE INDEX temp.tag_match ON original_tags(folded,item)")
        try db.run("CREATE TEMP TRIGGER remove_tags AFTER DELETE ON originals BEGIN DELETE FROM original_tags WHERE item=old.id; END")
        try db.run("CREATE INDEX temp.original_time ON originals(" + Self.eventTime + ",id)")
        try db.run("CREATE INDEX temp.channel_time ON originals(channel, updated DESC)")
        if loadOriginals { try refresh() }
    }
    func allowed(_ key: String) throws -> Bool {
        try db.run("SELECT value FROM policy WHERE key=?", [key]).first?["value"] != "off"
    }
    func setEnabled(_ key: String, _ value: Bool) throws {
        try db.write {
            try db.run("INSERT OR REPLACE INTO policy VALUES(?,?)", [key, value ? "on" : "off"])
            try log(key, value ? "开启" : "暂停", "")
        }
        if !value, !browserOnly {
            if key == "files" { clearPhotoCache() }
            for prefix in ["restore:", "local-journal:"] where key.hasPrefix(prefix) {
                clearPhotoCache(id: String(key.dropFirst(prefix.count)))
            }
        }
    }
    func log(_ channel: String, _ action: String, _ id: String) throws {
        try db.run(
            "INSERT INTO audit VALUES(?,?,?,?)", [String(Date().timeIntervalSince1970), channel, action, id])
    }
    // Only a first screen can use a partial page. All other readers wait for the
    // complete transaction. Withdraw the preview before a retry or a failed read.
    func refresh(firstPage: (([Capture]) -> Void)? = nil) throws {
        guard try originals.currentRevision() != revision else { return }
        for attempt in 0...1 {
            do {
                revision = try rebuildIndex(firstPage)
                break
            } catch {
                firstPage?([])
                guard error is IndexRevisionChanged, attempt == 0 else { throw error }
                try Task.checkCancellation()
            }
        }
        if !browserOnly { clearPhotoCache() }
    }

    private func rebuildIndex(_ firstPage: (([Capture]) -> Void)?) throws -> String {
        try db.updateProjection {
            var readRevision: String?
            try db.run("DELETE FROM originals")
            var page = 1, count = 0
            while true {
                let result = try originals.call(.init(op: "page", revision: readRevision, page: page,
                                                       channel: browserOnly ? "browser" : nil))
                readRevision = result.revision
                for entry in result.rows { try index(entry) }
                count += result.rows.count
                if page == 1, result.more == true, let firstPage {
                    // Reuse the same cleaned, path-checked summaries as the final feed.
                    let summaries = try db.run("SELECT " + Self.summary + " FROM originals WHERE " +
                        Self.eventTime + " IS NOT NULL ORDER BY " + Self.eventTime + " DESC,id DESC")
                    guard try originals.currentRevision() == result.revision else { throw IndexRevisionChanged() }
                    firstPage(summaries.map(Self.decode))
                }
                if result.more != true {
                    guard result.total == count else { throw LocalFailure(String(localized: "原件索引不完整，请重试。")) }
                    guard try originals.currentRevision() == result.revision else { throw IndexRevisionChanged() }
                    return result.revision
                }
                guard let next = result.nextPage, next > page else { throw LocalFailure(String(localized: "原件分页异常，请重新安装 PersonOS。")) }
                page = next
            }
        }
    }

    private func index(_ entry: StoredOriginal) throws {
        guard !browserOnly || entry.channel == "browser" else { throw LocalFailure(String(localized: "剪藏来源异常")) }
        var c = entry.capture
        if entry.channel == "agents", c.source == "Codex" {
            if let legacy = c.turns, legacy.first?.role != "unknown" {
                c.text = AgentsView.transcript(legacy.map(CodexPrompt.clean), speaker: c.source)
            }
            c.title = CodexPrompt.title(c.title)
        }
        // Reproject older notes without altering their saved versions. Never interpret
        // code, imported transcripts or page bodies as owner-authored tags.
        if c.kind == "journal" || !c.note.isEmpty {
            c.tags += ContextTags.paths(in: (c.kind == "journal" ? c.text : "") + "\n" + c.note)
        }
        if c.tags.count > 1 {
            var seen = Set<String>()
            c.tags = c.tags.filter { seen.insert($0.lowercased()).inserted }
        }
        let tags = c.tags.isEmpty ? "[]" : String(decoding: try JSONEncoder().encode(c.tags), as: UTF8.self)
        var relative = ""
        if let path = entry.blobPath {
            let root = Library.kristal.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            guard let blobID = entry.blobID, resolved == root + "files/blobs/" + blobID else { throw LocalFailure(String(localized: "附件位置异常")) }
            relative = String(resolved.dropFirst(root.count))
        }
        try db.run("""
            INSERT INTO originals(id,channel,kind,url,title,body,source,note,tags,anchor,html,attachment,created,
                updated,occurred,time_source,duration,blob_path,mime_type,item_id,version,user_times,media_passages)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,nullif(?,''),nullif(?,''),nullif(?,''),?,?,?,?,nullif(?,''),nullif(?,''))
            """, [
                c.id, entry.channel, c.kind, c.url, c.title, c.text, c.source, c.note, tags, c.anchor, c.html,
                c.attachment, String(c.created), String(c.updated), c.occurred.map { String($0) } ?? "",
                c.timeSource ?? "", c.duration.map { String($0) } ?? "", relative, c.mimeType ?? "", entry.itemID, String(entry.version),
                try c.userTimes.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? "",
                entry.mediaPassages ?? "",
            ])
        for tag in c.tags where tag.utf16.count <= 256 {
            for path in ContextTags.lineage(tag) {
                try db.run("INSERT OR IGNORE INTO original_tags VALUES(?,?,?)", [c.id, path, path.lowercased()])
            }
        }
    }

    static let tagPredicate = "id IN (SELECT item FROM original_tags WHERE folded=?)"

    private static func tracksRemoval(_ id: String) -> Bool {
        PersonalHostClipPacket.isImport(id) || id.hasPrefix("source-studio-") || id.hasPrefix("folder-") || id.hasPrefix("connector-studio-")
            || id.hasPrefix("app-activity-") || id.hasPrefix("apple-planner-") || id.hasPrefix("connected-")
    }

    @discardableResult
    func save(_ c: Capture, channel: String, file: URL? = nil, image: Data? = nil,
              annotation: Bool = false, syncJournal: Bool = true, imported: ImportMark? = nil,
              mediaEdit: MediaEdit? = nil) throws -> Capture {
        guard !browserOnly || channel == "browser" else { throw LocalFailure(String(localized: "只允许写入剪藏")) }
        guard c.id.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil else {
            throw LocalFailure(String(localized: "标识无效"))
        }
        try refresh()
        do {
            let result: ArchiveReply = try db.write {
                if !annotation, channel != "manual", try !allowed(channel) { throw LocalFailure(String(localized: "该来源已暂停")) }
                if Self.tracksRemoval(c.id), !annotation, try !allowed("restore:" + c.id) {
                    throw LocalFailure(String(localized: "该原件已移除。"))
                }
                let old = try db.run("SELECT channel,url,title,version FROM originals WHERE id=?", [c.id]).first
                if imported?.batch != nil || imported?.clipVersion != nil, old?["version"] != c.itemVersion.map({ String($0) }) {
                    throw LocalFailure(String(localized: "预览后资料有变化，请重新预览。"))
                }
                if let old, old["channel"] != channel || old["url"] != c.url { throw LocalFailure(String(localized: "记录标识冲突")) }
                if let expected = c.itemVersion, old?["version"] != String(expected) {
                    throw LocalFailure(String(localized: "原件已变化，请重新打开后编辑。"))
                }
                if annotation && old == nil { throw LocalFailure(String(localized: "记录已移除")) }
                if mediaEdit != nil {
                    guard annotation, channel == "files", file == nil, image == nil, c.itemVersion != nil,
                          try allowed(channel), try allowed("restore:" + c.id), try allowed("local-journal:" + c.id)
                    else { throw LocalFailure(String(localized: "当前原件不可用。")) }
                }
                let result = try originals.call(.init(op: "put", revision: revision, channel: channel,
                                                       capture: c, path: file?.path, image: image, annotation: annotation,
                                                       mediaEdit: mediaEdit))
                guard let stored = result.rows.first, stored.capture.id == c.id else { throw LocalFailure(String(localized: "原件保存校验失败")) }
                try db.run("DELETE FROM originals WHERE id=?", [c.id])
                try index(stored)
                if let imported {
                    try db.run("INSERT OR REPLACE INTO import_marks VALUES(?,?)", [c.id, imported.mark(at: stored.version)])
                    if let batch = imported.batch {
                        try db.run("INSERT INTO import_items VALUES(?,?)", [batch, c.id])
                        let field = old == nil ? "added" : "updated"
                        try db.run("UPDATE import_batches SET \(field)=\(field)+1 WHERE id=?", [batch])
                    }
                } else if !annotation {
                    try db.run("DELETE FROM import_marks WHERE item=?", [c.id])
                }
                if annotation && (channel == "agents" || channel == "files") && old?["title"] != c.title {
                    try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'off')", ["custom-title:" + c.id])
                }
                if channel == "manual", c.kind == "journal" {
                    let policy = "local-journal:" + c.id
                    if !syncJournal, old == nil {
                        try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'off')", [policy])
                    }
                    let paired = !Library.separateInstall && (UserDefaults.standard.bool(forKey: "personos.phone.paired")
                        || ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil)
                    if paired, try allowed(policy) {
                        try db.run("INSERT OR REPLACE INTO paired_journals(item,removed) VALUES(?,0)", [c.id])
                    }
                }
                try log(channel, old == nil ? "保存" : "更新", c.id)
                return result
            }
            revision = result.revision
            if channel == "files" { clearPhotoCache(id: c.id) }
            guard let saved = try get(c.id) else { throw LocalFailure(String(localized: "无法读回新原件。")) }
            return saved
        } catch {
            revision = nil
            throw error
        }
    }

    func remove(_ id: String, keepingJournal: Bool = false, expectedClipMark: String? = nil) throws {
        try refresh()
        let next: String? = try db.write {
            guard let old = try db.run("SELECT channel,version,source FROM originals WHERE id=?", [id]).first else { return revision }
            if let expectedClipMark {
                guard old["channel"] == "browser", PersonalHostClipPacket.isImport(id),
                      try allowed("browser"), expectedClipMark.split(separator: ":").dropFirst().first.map(String.init) == old["version"],
                      try db.run("SELECT digest FROM import_marks WHERE item=?", [id]).first?["digest"] == expectedClipMark
                else { throw LocalFailure(String(localized: "主机剪藏已变化，保留主机版本。")) }
            } else if old["channel"] == "browser", PersonalHostClipPacket.eligible(id: id, source: old["source"]) {
                try recordClipRemoval(id)
            }
            if old["channel"] == "agents" || Self.tracksRemoval(id) {
                try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'off')", ["restore:" + id])
            }
            let result = try originals.call(.init(op: "remove", revision: revision, id: id, channel: old["channel"]))
            if !keepingJournal {
                try db.run("DELETE FROM policy WHERE key IN (?,?)", ["custom-title:" + id, "local-journal:" + id])
            }
            try db.run("DELETE FROM originals WHERE id=?", [id])
            try db.run("DELETE FROM import_marks WHERE item=?", [id])
            try db.run("DELETE FROM import_items WHERE item=?", [id])
            try db.run("INSERT OR REPLACE INTO paired_journals(item,removed) SELECT item,1 FROM paired_journals WHERE item=?", [id])
            try log(old["channel"], "移除", id)
            return result.revision
        }
        revision = next
        if !browserOnly { clearPhotoCache(id: id) }
    }
    static func decode(_ r: DBRow) -> Capture {
        let tags = r["tags"]
        return Capture(
            id: r["id"], kind: r["kind"], url: r["url"], title: r["title"], text: r["body"], source: r["source"],
            note: r["note"], tags: tags == "[]" ? [] : (try? JSONDecoder().decode([String].self, from: Data(tags.utf8))) ?? [],
            anchor: r["anchor"], html: r["html"], attachment: r["attachment"], created: Double(r["created"]) ?? 0,
            updated: Double(r["updated"]) ?? 0, occurred: Double(r["occurred"]),
            timeSource: r["time_source"].isEmpty ? (["files","agents"].contains(r["channel"]) ? "时间待定" : nil) : r["time_source"],
            duration: Double(r["duration"]), blobPath: r.values["blob_path"], mimeType: r.values["mime_type"], itemID: r.values["item_id"],
            itemVersion: Int(r["version"]))
    }
    static let eventTime = "CAST(CASE WHEN channel IN ('agents','files') THEN occurred ELSE created END AS REAL)"
    static let summary =
        "id,channel,kind,url,title,substr(body,1,1200) AS body,source,substr(note,1,500) AS note,tags,attachment,created,updated,occurred,time_source,duration,blob_path,mime_type,item_id,version"
    // Fetch roles and times only for the open item, outside the flattened search index.
    func dialogue(_ id: String) throws -> [SessionTurn] {
        try refresh()
        guard let row = try db.run("SELECT channel,source FROM originals WHERE id=? AND kind='conversation'", [id]).first,
              !browserOnly || row["channel"] == "browser" else { throw LocalFailure(String(localized: "找不到这段会话。")) }
        let turns = try originals.call(.init(op: "dialogue", revision: revision, id: id, channel: row["channel"])).turns ?? []
        return row["channel"] == "agents" && row["source"] == "Codex" ? turns.map(CodexPrompt.clean) : turns
    }

    func get(_ id: String, browserOnly: Bool = false) throws -> Capture? {
        try refresh()
        let clause = browserOnly ? " AND channel='browser'" : ""
        return try db.run("SELECT * FROM originals WHERE id=?" + clause, [id]).first.map(Self.decode)
    }
}
