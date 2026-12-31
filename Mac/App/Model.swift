import AppKit
import SwiftUI
import SQLite3
import UniformTypeIdentifiers

enum ActionPanelMode { case closed, record, search }

enum SectionID: String, CaseIterable, Identifiable {
    case timeline = "时间线"
    case memory = "记忆"
    case sources = "连接器"
    case audit = "审计"
    case settings = "设置"
    init?(storedTitle: String) {
        switch storedTitle {
        case "采集来源", "智能硬件": self = .sources
        case "知识库", "洞察": self = .memory
        case "使用与授权", "授权": self = .settings
        default: self.init(rawValue: storedTitle)
        }
    }
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .timeline: return "clock"
        case .memory: return "square.2.layers.3d"
        case .sources: return "powerplug"
        case .audit: return "checkmark.shield"
        case .settings: return "gearshape"
        }
    }
}

enum Category: String, CaseIterable, Identifiable {
    case all = "全部"
    case journal = "手记"
    case web = "剪藏"
    case session = "AI 会话"
    case photo = "图片"
    case video = "视频"
    case file = "文件"
    case audio = "录音"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .journal: return "square.and.pencil"
        case .web: return "globe"
        case .session: return "bubble.left.and.bubble.right"
        case .photo: return "photo"
        case .video: return "film"
        case .file: return "doc"
        case .audio: return "waveform"
        case .all: return "square.stack.3d.up"
        }
    }
    var marker: Color {
        switch self {
        case .journal: return POS.posMarkerNote
        case .web: return POS.posMarkerClip
        case .session: return POS.posMarkerChat
        case .photo: return POS.posMarkerPhoto
        case .video: return POS.posMarkerVideo
        case .audio: return POS.posMarkerAudio
        case .file, .all: return POS.posMarkerFile
        }
    }
    var fill: Color {
        switch self {
        case .journal, .file, .all: return POS.posEventNote
        case .web: return POS.posEventClip
        case .session: return POS.posEventChat
        case .photo: return POS.posEventImage
        case .video, .audio: return POS.posEventAudio
        }
    }
}
enum Dates {
    static var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }
    static let sql: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()
    static func day(_ date: Date) -> String { String(sql.string(from: date).prefix(10)) }
    static func month(_ date: Date) -> Date { cal.date(from: cal.dateComponents([.year, .month], from: date))! }
    static func shift(_ date: Date, _ n: Int, _ unit: Calendar.Component = .day) -> Date {
        cal.date(byAdding: unit, value: n, to: date) ?? date
    }
    static func at(_ date: Date, day: Int) -> Date {
        shift(month(date), min(day, cal.range(of: .day, in: .month, for: date)!.count) - 1)
    }
}
struct Event: Identifiable, Sendable {
    let id: String
    let kind: Category
    let source: String
    let title: String
    let subtitle: String
    private(set) var stamp: String
    var path: String = ""
    var live: String = ""
    var capture: Capture?
    var session: LocalSession?
    var timeSource = ""
    var dated: Bool { !stamp.isEmpty }
    static func newest(_ a: Event, _ b: Event) -> Bool {
        a.stamp == b.stamp ? a.id > b.id : a.stamp > b.stamp
    }
    var message: WeChatSearch.Hit?
    init(_ hit: WeChatSearch.Hit) {
        message = hit
        id = "wc-" + hit.id
        kind = .session
        source = "微信"
        stamp = Dates.sql.string(from: hit.date)
        title = hit.title
        subtitle = hit.sender
        searchExcerpt = hit.sender.isEmpty ? hit.excerpt : hit.sender + " · " + hit.excerpt
    }
    init(_ entry: LocalSession) {
        session = entry
        id = entry.key
        kind = .session
        source = entry.agent.name
        stamp = entry.started.map(Dates.sql.string(from:)) ?? ""
        timeSource = entry.started != nil ? entry.origin : "时间待定"
        title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名会话" : entry.title
        subtitle = ""
    }
    /// Reuse the same record identity for every day, including edit, delete, and open.
    func continuations(_ times: [Double]) -> [Event] {
        guard dated, kind == .session, !times.isEmpty else { return [] }
        let origin = day, calendar = Dates.cal
        var nextDay = -Double.infinity
        var result = [Event]()
        // Only the first turn on a later local day contributes a row. A day can be 23 or 25 hours.
        for time in times.sorted() where time >= nextDay {
            let instant = Date(timeIntervalSince1970: time)
            let stamp = Dates.sql.string(from: instant)
            nextDay = calendar.dateInterval(of: .day, for: instant)?.end.timeIntervalSince1970 ?? time
            let key = String(stamp.prefix(10))
            guard key > origin, result.last?.day != key else { continue }
            var activity = self
            activity.stamp = stamp
            activity.timeSource = "继续会话"
            result.append(activity)
        }
        return result
    }
    var clock: String { String(stamp.dropFirst(11).prefix(5)) }
    var day: String { String(stamp.prefix(10)) }
    var date: Date { Dates.sql.date(from: String(stamp.prefix(19))) ?? .distantPast }
    var media: Bool { capture == nil && session == nil && message == nil }
    var viewingAttachment = false
    var mediaNote = ""
    var searchExcerpt: String?
    var searchMatch: OriginalVectors.Hit?
    var mediaMatch: MediaMatch?
    var readingCitation: SessionReadings.Reference?
    var inGallery: Bool { viewingAttachment || media || (kind == .file && (isImage || isMovie)) }
    var isVideoMoment: Bool { capture?.kind == "page" && id.hasPrefix("video-") }
    var momentLink: URL? {
        guard isVideoMoment, let c = capture, let base = URLComponents(string: c.url),
            base.scheme == "https", ["youtube.com", "m.youtube.com", "www.youtube.com"].contains(base.host ?? ""),
            base.path == "/watch", let key = base.queryItems?.first(where: { $0.name == "v" })?.value,
            key.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil,
            let top = c.text.split(separator: "\n").first, top.hasPrefix("视频此刻 · ")
        else { return nil }
        let clock = top.dropFirst("视频此刻 · ".count).split(separator: ":").compactMap { Int($0) }
        guard clock.count == 3, (0...9999).contains(clock[0]), (0..<60).contains(clock[1]),
            (0..<60).contains(clock[2])
        else { return nil }
        let seconds = clock[0] * 3600 + clock[1] * 60 + clock[2]
        return URL(string: "https://www.youtube.com/watch?v=\(key)&t=\(seconds)s")
    }
    var videoTime: String?
    // Only use a span if the source provides both an original timestamp and duration.
    private(set) var duration: TimeInterval?
    var url: URL? {
        if media { return Library.url(path, under: Library.media) }
        guard let relative = capture?.blobPath, !relative.isEmpty else { return nil }
        return Library.url(relative, under: Library.kristal)
    }
    var isMovie: Bool {
        kind == .video || UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .movie) == true
    }
    var isImage: Bool {
        kind == .photo || UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) == true
    }
    var evidence: POEvidence {
        POEvidence(
            id: id, title: title,
            text: capture.map { String(($0.note + "\n" + $0.text + "\n" + $0.url).prefix(3500)) } ?? subtitle,
            source: source, date: date)
    }
    init(_ c: Capture) {
        self.id = c.id
        self.kind =
            switch c.kind {
            case "conversation": .session
            case "journal": .journal
            case "file": .file
            case "audio": .audio
            default: .web
            }
        self.title = c.title.isEmpty ? String(c.text.prefix(50)) : c.title
        self.source = c.source
        let lines = c.text.prefix(300).split(whereSeparator: \.isNewline)
        if c.id.hasPrefix("video-") && c.kind == "page" {
            self.subtitle = lines.first.map(String.init) ?? ""
        } else {
            self.subtitle = String(
                (!c.note.isEmpty
                    ? c.note
                    : (kind == .journal
                        ? lines.dropFirst().joined(separator: " ")
                        : (!c.url.isEmpty ? c.url : String(c.text.prefix(180))))).prefix(170))
        }
        self.capture = c
        self.timeSource = c.timeSource ?? ""
        let instant = c.occurred ?? (c.timeSource == nil ? c.created : nil)
        self.stamp = instant.map { Dates.sql.string(from: Date(timeIntervalSince1970: $0)) } ?? ""
        self.duration = c.duration
        self.path = c.attachment
    }
    init(_ r: DBRow) {
        id = "media-" + r["id"]
        kind = r["kind"] == "video" ? .video : .photo
        path = r["path"]
        live = r["live_path"]
        stamp = r["local_time"]
        source = "iPhone"
        switch r["po_time_source"] {
        case "file_created": timeSource = "文件创建"
        case "file_modified": timeSource = "文件修改"
        case "exif_local", "exif_with_offset": timeSource = "拍摄时间"
        case "quicktime_local", "quicktime_with_offset": timeSource = "视频创建"
        default: timeSource = "原件时间"
        }
        title = r["custom_title"].isEmpty ? (path as NSString).lastPathComponent : r["custom_title"]
        mediaNote = r["custom_note"]
        let milliseconds = max(0, Int(r["duration_ms"]) ?? 0)
        let secs = milliseconds / 1000
        if kind == .video, milliseconds > 0 {
            if !timeSource.hasPrefix("文件") { duration = TimeInterval(milliseconds) / 1000 }
            videoTime = String(format: "%d:%02d", secs / 60, secs % 60)
        }
        let label =
            kind == .video ? (videoTime ?? "视频") : (!live.isEmpty ? "实况照片" : "照片")
        subtitle = mediaNote.isEmpty ? label + "  ·  " + r["width"] + " × " + r["height"] : String(mediaNote.prefix(170))
    }
}

extension SQL {
    /// These connections are confined to LocalStore. Scope the handler to a single read so a
    /// cancelled search releases the actor promptly without interrupting a subsequent write.
    func cancellableRead(_ sql: String, _ parameters: [String] = []) throws -> [DBRow] {
        try Task.checkCancellation()
        sqlite3_progress_handler(db, 2048, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        do {
            let rows = try run(sql, parameters)
            try Task.checkCancellation()
            return rows
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }
}

actor LocalStore {
    static let shared = LocalStore()
    private var local: Archive?
    // A status refresh only consults the projection already open in this session.
    func syncInventory() throws -> SyncInventory? {
        guard let local, local.revision != nil else { return nil }
        return try SyncInventory(local.db)
    }

    // A lightweight inbox should not have to initialize an archive just to
    // answer a heartbeat. A missing or unreadable policy remains unknown.
    func sessionPolicyForStatus() throws -> Bool {
        if let local { return try local.allowed("agents") }
        let db = try SQL(Library.database, readOnly: true)
        return try db.run("SELECT value FROM policy WHERE key='agents'").first?["value"] != "off"
    }
    let vectors = OriginalVectors()

    /// A speculative warm-up must never open or rebuild an archive for itself.
    func hasSearchSources() -> Bool {
        guard let local, local.revision != nil, !Task.isCancelled else { return false }
        let rows = try? local.db.run("""
            SELECT 1 FROM originals WHERE \(Self.visibleSource) AND \(Self.sharedOriginal)
            AND NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')
            LIMIT 1
            """)
        if rows?.isEmpty == false { return true }
        // Only the worker checks account, visibility and whether any evidence
        // is present. Missing or disabled sources never start its encoder.
        return [WeChatImport.database, WorkerSource.wechat.folder.appendingPathComponent("enabled"), Library.imported]
            .contains { FileManager.default.fileExists(atPath: $0.path) }
    }
    private var photos: SQL?
    private var mediaTime: Date?
    private var mediaFile: AnyHashable?
    private var mediaGeneration = UUID()

    /// Source preferences live in the durable database and do not need a refreshed search index.
    func policyDB() throws -> SQL { try preparedArchive().db }

    private func preparedArchive() throws -> Archive {
        if let local { return local }
        let fresh = try Archive(loadOriginals: false)
        local = fresh
        return fresh
    }

    nonisolated let startup = TimelineStartup()

    func archive() throws -> Archive {
        let library = try preparedArchive()
        // Background work can build the previous revision before a window
        // opens. Offer the current first page on any rebuild, never on cache hits.
        var published = false
        defer { if published { startup.finish() } }
        try library.refresh { summaries in
            published = true
            self.startup.publish(summaries)
        }
        return library
    }
    func mediaDB(using library: Archive? = nil) throws -> SQL? {
        let file = Library.imported
        guard FileManager.default.fileExists(atPath: file.path), try (library ?? archive()).allowed("media") else { return nil }
        let attributes = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileResourceIdentifierKey])
        let identity = attributes.fileResourceIdentifier as? AnyHashable
        let modified = attributes.contentModificationDate
        if photos == nil || mediaTime != modified || mediaFile != identity {
            // Keep the imported index read-only. Apply local edits before counting, sorting or limiting.
            let db = try SQL(file, readOnly: true, noFollow: true)
            try db.run("ATTACH DATABASE ? AS library", [Library.database.path])
            let fields = try db.run("PRAGMA table_info(timeline_media)").map { $0["name"] }
            let origin = fields.contains("time_source") ? "t.time_source" : "''"
            try db.run("""
                CREATE TEMP VIEW visible_media AS
                SELECT t.*, \(origin) AS po_time_source, coalesce(e.title,'') AS custom_title, coalesce(e.note,'') AS custom_note
                FROM main.timeline_media t LEFT JOIN library.media_edits e ON t.id=e.media_id
                WHERE coalesce(e.hidden,0)=0
                """)
            photos = db
            mediaTime = modified
            mediaFile = identity
            mediaGeneration = UUID()
        }
        return photos
    }
    /// SQLite's data_version only compares commits from other connections. Count our own
    /// writes too, and never compare counters across reopened stores or replaced photo files.
    func timelineSources(filter: TimelineFilter, sessions: UUID?) throws -> (Archive, SQL?, TimelineVersion) {
        let library = try archive()
        let db = library.db
        let media = try filter.mediaPredicate == nil ? nil : mediaDB(using: library)
        let version = TimelineVersion(
            library: library.revision, changes: sqlite3_total_changes64(db.db),
            external: try db.run("PRAGMA main.data_version").first?["data_version"],
            media: media == nil ? nil : mediaGeneration,
            mediaChanges: try media?.run("PRAGMA main.data_version").first?["data_version"],
            store: storeID, sessions: sessions, zone: TimeZone.current)
        return (library, media, version)
    }
    private let storeID = UUID()
    private let fields = "id,kind,local_time,path,live_path,width,height,duration_ms,custom_title,custom_note,po_time_source"

    /// Pairing shares only the visible timeline metadata, never gallery paths or media bytes.
    func phoneMedia(scope: String, query: String, limit: Int, offset: Int) throws -> [LinkedItem] {
        guard ContextTags.filter(query) == nil, let db = try mediaDB() else { return [] }
        var filters = ["kind IN ('photo','video')"]
        var parameters = [String]()
        if scope != "media" {
            filters.append("kind=?")
            parameters.append(scope == "movie" ? "video" : "photo")
        }
        if !query.isEmpty {
            filters.append("instr(lower(custom_title||' '||custom_note||' '||coalesce(local_time,'')),lower(?))>0")
            parameters.append(query)
        }
        let rows = try db.run("""
            SELECT \(fields) FROM temp.visible_media WHERE \(filters.joined(separator: " AND "))
            ORDER BY local_time DESC,id DESC LIMIT ? OFFSET ?
            """, parameters + [String(limit), String(offset)])
        return rows.map { row in
            let event = Event(row)
            return LinkedItem(id: event.id, kind: row["kind"], title: String(event.title.prefix(320)),
                              text: LinkedItem.excerpt(event.mediaNote, matching: query),
                              source: event.kind == .video ? "视频" : "照片", created: event.date.timeIntervalSince1970,
                              durationSeconds: event.duration)
        }
    }

    func events(month: Date) throws -> [Event] {
        try events(months: [Dates.month(month)], filter: TimelineFilter())
    }

    /// Batch the missing pages into one query per source, including widely separated months.
    func events(months: [Date], filter: TimelineFilter) throws -> [Event] {
        guard !months.isEmpty else { return [] }
        let library = try archive()
        let media = try filter.mediaPredicate == nil ? nil : mediaDB(using: library)
        return try events(months: months, filter: filter, library: library, media: media)
    }

    func events(months: [Date], filter: TimelineFilter, library: Archive, media: SQL?) throws -> [Event] {
        guard !months.isEmpty else { return [] }
        let bounds = months.flatMap { [$0, Dates.shift($0, 1, .month)] }
        func clause(_ column: String, _ predicate: String) -> String {
            let range = "(\(column) >= ? AND \(column) < ?)"
            let time = Array(repeating: range, count: months.count).joined(separator: " OR ")
            return " WHERE (" + time + ")" + (predicate.isEmpty ? "" : " AND " + predicate)
        }
        var result = [Event]()
        if let predicate = filter.capturePredicate {
            let notes = try library.db.cancellableRead(
                "SELECT " + Archive.summary + " FROM originals" + clause(Archive.eventTime, predicate),
                bounds.map { String($0.timeIntervalSince1970) })
            result = notes.map { Event(Archive.decode($0)) }
        }
        try Task.checkCancellation()
        if let predicate = filter.mediaPredicate, let m = media {
            let images = try m.cancellableRead("SELECT " + fields + " FROM temp.visible_media" + clause("local_time", predicate),
                                   bounds.map(Dates.day))
            result += images.map { Event($0) }
        }
        return result.sorted(by: Event.newest)
    }
    func one(_ id: String) throws -> Event? {
        if id.hasPrefix("media-"), let m = try mediaDB(),
            let row = try m.run(
                "SELECT " + fields + " FROM temp.visible_media WHERE id=? LIMIT 1", [String(id.dropFirst(6))]
            ).first
        {
            return Event(row)
        }
        return try archive().get(id).map(Event.init)
    }
    func search(_ query: String, limit: Int = 80, category: Category = .all, liveOnly: Bool = false,
                forTimeline: Bool = false) throws -> [Event] {
        try Task.checkCancellation()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = ContextTags.filter(q)
        var result = [Event]()
        // Apply the same type constraint before each limit, including the web fallback in Event.init.
        let scope = TimelineFilter(category: category, liveOnly: liveOnly)
        if let predicate = forTimeline ? scope.searchCapturePredicate : scope.capturePredicate {
            result = try matchingOriginals(q.isEmpty ? [] : [q], tag: tag, predicate: predicate, limit: limit,
                                           excerpts: forTimeline)
        }
        if tag == nil, (forTimeline || !q.isEmpty), let predicate = scope.mediaPredicate, let m = try mediaDB() {
            var terms = predicate.isEmpty ? [] : [predicate]
            var values = [String]()
            if ["图片", "照片", "视频"].contains(q) {
                terms.append("kind=?")
                values.append(q == "视频" ? "video" : "photo")
            } else if !q.isEmpty {
                terms.append(mediaTextPredicate(q))
                values.append(q)
            }
            let clause = terms.isEmpty ? "" : " WHERE " + terms.joined(separator: " AND ")
            result += try m.cancellableRead(
                "SELECT " + fields + " FROM temp.visible_media" + clause
                    + " ORDER BY local_time DESC, id DESC LIMIT \(limit)", values
            ).map { Event($0) }
        }
        return Array(result.sorted(by: Event.newest).prefix(limit < 0 ? result.count : limit))
    }
    func evidence(_ query: String) -> [POEvidence] {
        do {
            var list = try search(query, limit: 25)
            if list.isEmpty && !query.isEmpty && ContextTags.filter(query) == nil {
                let terms = query.split(whereSeparator: { $0.isPunctuation || $0.isWhitespace }).map(String.init)
                let parts = terms.flatMap { t -> [String] in
                    guard t.count > 3 else { return [t] }
                    return (0..<min(12, t.count - 1)).map { String(t.dropFirst($0).prefix(2)) }
                }
                for item in parts.filter({ $0.count >= 2 }).prefix(12) {
                    let hits = try archive().db.cancellableRead(
                        "SELECT " + Archive.summary
                            + " FROM originals WHERE instr(lower(title||body||note||tags),lower(?))>0 ORDER BY created DESC LIMIT 8",
                        [item])
                    for r in hits where !list.contains(where: { $0.id == r["id"] }) {
                        list.append(Event(Archive.decode(r)))
                    }
                }
            }
            return list.prefix(20).map(\.evidence)
        } catch { return [] }
    }
    func save(
        _ text: String, file: URL?, prior: Capture? = nil, removeAttachment: Bool = false,
        source: String = "个人手记", channel: String = "manual", originalTime: OriginalTime? = nil, syncJournal: Bool = true
    ) throws -> Event {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = try archive()
        guard !body.isEmpty || file != nil || (!removeAttachment && prior?.attachment.isEmpty == false) else {
            throw LocalFailure(String(localized: "请写点什么或添加附件"))
        }
        if let prior, try a.get(prior.id) == nil { throw LocalFailure(String(localized: "手记已删除")) }
        var c =
            prior ?? Capture(id: UUID().uuidString, kind: "journal", url: "", title: "", text: "", source: source)
        c.title =
            body.isEmpty
            ? (file?.lastPathComponent ?? c.title)
            : String(body.prefix(500).split(whereSeparator: \.isNewline).first?.prefix(75) ?? "")
        if c.kind == "journal", channel == "manual" {
            let old = Set(ContextTags.paths(in: c.text).map { $0.lowercased() })
            let retained = c.tags.filter { !old.contains($0.lowercased()) }
            c.tags = retained + ContextTags.paths(in: text).filter { !retained.contains($0) }
        }
        c.text = text
        c.updated = Date().timeIntervalSince1970
        if removeAttachment { c.attachment = "" }
        if let file {
            let type = UTType(filenameExtension: file.pathExtension)
            if channel != "manual" {
                c.kind = type?.conforms(to: .audio) == true ? "audio" : "file"
                c.occurred = originalTime?.date.timeIntervalSince1970
                c.timeSource = originalTime?.label ?? "时间待定"
                c.duration = originalTime?.duration
            }
        }
        return Event(try a.save(c, channel: channel, file: file, syncJournal: syncJournal))
    }
    func annotate(_ id: String, title: String, note: String) throws -> Event {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw LocalFailure(String(localized: "请输入标题")) }
        guard let item = try one(id), item.kind != .journal else { throw LocalFailure(String(localized: "找不到这条记录")) }
        let a = try archive()
        if item.media {
            try a.db.write {
                try a.db.run("""
                    INSERT INTO media_edits(media_id,title,note,hidden) VALUES(?,?,?,0)
                    ON CONFLICT(media_id) DO UPDATE SET title=excluded.title,note=excluded.note
                    """, [String(id.dropFirst(6)), title, note])
                try a.log("media", "更新", id)
            }
        } else {
            guard var record = item.capture,
                  let channel = try a.db.run("SELECT channel FROM originals WHERE id=?", [id]).first?["channel"]
            else { throw LocalFailure(String(localized: "记录已移除")) }
            record.title = title
            let priorTags = Set(ContextTags.paths(in: record.note).map { $0.lowercased() })
            record.tags.removeAll { priorTags.contains($0.lowercased()) }
            record.note = note
            record.updated = Date().timeIntervalSince1970
            try a.save(record, channel: channel, annotation: true)
        }
        guard let saved = try one(id) else { throw LocalFailure(String(localized: "记录已移除")) }
        return saved
    }

    func remove(_ id: String) throws {
        let a = try archive()
        guard id.hasPrefix("media-"), try one(id)?.media == true else {
            if let journal = try a.get(id), journal.kind == "journal",
               try !a.db.run("SELECT 1 FROM originals WHERE id=? AND channel='manual'", [id]).isEmpty {
                try trashJournal(journal, in: a, at: Date().timeIntervalSince1970)
            } else {
                try a.remove(id)
            }
            return
        }
        try a.db.write {
            try a.db.run("INSERT OR REPLACE INTO media_edits(media_id,title,note,hidden) VALUES(?,'','',1)",
                         [String(id.dropFirst(6))])
            try a.log("media", "移除", id)
        }
    }
    func widget() throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil, WidgetBridge.canPublish else { return }
        try Task.checkCancellation()
        let rows = try archive().db.cancellableRead(
            "SELECT created FROM originals WHERE kind='journal' AND created >= ?",
            [String(Dates.cal.startOfDay(for: Date()).timeIntervalSince1970)])
        let dates = rows.compactMap { Double($0["created"]).map(Date.init(timeIntervalSince1970:)) }
        try Task.checkCancellation()
        WidgetBridge.publish(dates: dates)
    }
    func access(_ key: String, enable: Bool) throws { try archive().setEnabled(key, enable) }
    func hiddenSessionIDs(using library: Archive? = nil) throws -> Set<String> {
        let rows = try (library ?? archive()).db.run("""
            SELECT substr(key,9) AS id FROM policy WHERE key LIKE 'restore:%' AND value='off'
            UNION SELECT id FROM originals WHERE channel='agents' AND occurred IS NOT NULL
            """)
        return Set(rows.map { $0["id"] })
    }
    func sourcePermissions() throws -> [String: Bool] {
        let keys = ["browser", "media", "agents", "files", "chat"]
        let placeholders = keys.map { _ in "?" }.joined(separator: ",")
        let paused = try policyDB().run("SELECT key FROM policy WHERE value='off' AND key IN (\(placeholders))", keys)
        var active = Dictionary(uniqueKeysWithValues: keys.map { ($0, true) })
        for row in paused { active[row["key"]] = false }
        return active
    }

    func accessLog() throws -> [DBRow] {
        try policyDB().run("SELECT rowid AS id, stamp, channel, action, item FROM audit ORDER BY stamp DESC LIMIT 150")
    }

}

/// Calendar, hour bars and the feed use the same filtered set of originals.
final class TimelineRecords: Sendable {
    let events: [Event]
    let byDay: [String: [Event]]
    let activity: [String: DayActivity]
    let cards: [String: DayCardData]
    let sources: Int

    init(_ events: [Event]) {
        self.events = events
        byDay = Dictionary(grouping: events, by: \.day)
        cards = byDay.mapValues(DayCardData.init)
        sources = Set(events.map(\.source)).count
        activity = byDay.mapValues(DayActivity.init)
    }

    static let empty = TimelineRecords([])

    func rows(for key: String) -> [TimelineRow] {
        TimelineRow.rows(byDay[key] ?? [], columns: 5)
    }
}

@MainActor
final class PersonModel: ObservableObject {
    var setupChanged: (() -> Void)?
    @Published var setupStage: AgentSetupStage? {
        didSet {
            if (oldValue == nil) != (setupStage == nil) { setupChanged?() }
        }
    }
    func finishSetup() {
        if Library.separateInstall || ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
            UserDefaults.standard.set(true, forKey: AgentSetupStage.preference)
        }
        setupStage = nil
        prepareSearch()
    }
    let agents = AgentSync()
    let folders = FolderConnector()
    let appActivity = AppActivityStore()
    let planner = PlannerStore()
    let connections = ConnectedStore()
    @Published var showImport = false
    let cloud = CloudConnections()
    let hosted = PersonCloud()
    let appleSync = PersonAppleSync()
    lazy var localAccess = LocalAccess()
    let knowledge = KnowledgeShelf()
    let timeStories = TimeStories()
    let hi = LibraryConnector()
    let wechat = LibraryConnector(.wechat)
    let redoc = LibraryConnector(.redoc)
    @Published var page: SectionID = .timeline {
        didSet {
            if page == .timeline, timelineDeferred { refreshVisibleTimeline() }
        }
    }
    private var timelineDeferred = false
    @Published var readingLens = MemoryLens()
    @Published var memoryTab: MemoryTab = .manual(.project)
    @Published var timelineSource: String?
    let timelineContext = TimelineContextStore()
    let sessionReadingStore = TimelineReadingStore()
    @Published var memoryFindFocus = 0
    lazy var memory = POInsightFile<[MemoryEntry]>("Memory.json", empty: [], deferred: true)
    lazy var analysisSettings = PASettings()
    var panelChanged: (() -> Void)?
    var revealResult: (() -> Void)?
    @Published var quickRecordingEnabled = UserDefaults.standard.bool(forKey: "poQuickRecordingEnabled") {
        didSet {
            UserDefaults.standard.set(quickRecordingEnabled, forKey: "poQuickRecordingEnabled")
            if !quickRecordingEnabled && actionPanel == .record { openSearch() }
        }
    }
    func openQuickPanel() {
        if quickRecordingEnabled { actionPanel = .record }
        else { openSearch() }
    }

    @Published var actionPanel: ActionPanelMode = .closed {
        didSet {
            guard oldValue != actionPanel else { return }
            panelChanged?()
            if actionPanel == .search { prepareSearch(onFocus: true) }
        }
    }
    // The originals list follows the visible day independently of the memory reader.
    @Published var selected = Date()
    @Published private(set) var dateJump = 0
    @Published private(set) var expandedDay: String? {
        didSet {
            cachedRows = nil
            cachedItems = nil
        }
    }
    private(set) var jumpHour: Int?
    private let index = SessionIndex()
    private var scan: Task<Void, Never>?
    @Published private(set) var showsSessions = UserDefaults.standard.bool(forKey: "showLocalSessionIndex")
    private(set) var previewAgents = Set<LocalAgent>()
    private(set) var previewRevision = 0
    private var sessionVersion = UUID()
    @Published private(set) var sessionPreviews = [Event]() {
        didSet {
            previewRevision += 1
            sessionVersion = UUID()
            previewAgents = Set(sessionPreviews.lazy.compactMap { $0.session?.agent })
            if category == .all || category == .session { refreshVisibleTimeline() }
        }
    }
    @Published private(set) var unreadableSessions = 0
    @Published private(set) var checkingSessions = false
    @Published private(set) var sessionLastSuccess = UserDefaults.standard.object(forKey: "sessionIndex.lastSuccess") as? Date
    private var indexStarted = false
    func showSessions(_ state: Bool) {
        showsSessions = state
        UserDefaults.standard.set(state, forKey: "showLocalSessionIndex")
        refreshSessions()
    }
    private func clearSessionPreviews() {
        if category == .all || category == .session { timeline = .empty }
        sessionPreviews = []
    }
    func refreshSessions() {
        guard appLock == nil || canPresent else { indexStarted = false; return }
        indexStarted = true
        scan?.cancel()
        checkingSessions = showsSessions
        if !showsSessions {
            if !sessionPreviews.isEmpty { clearSessionPreviews() }
            if detail?.session != nil { detail = nil }
            if showingSearch { lookup() }
            return
        }
        scan = Task {
            defer { if !Task.isCancelled { checkingSessions = false } }
            do {
                guard try await SQL.retryRead({ try await local.agentsAllowed() }) else {
                    if !Task.isCancelled {
                        if !sessionPreviews.isEmpty { clearSessionPreviews() }
                        if detail?.session != nil { detail = nil }
                        if showingSearch { lookup() }
                    }
                    return
                }
                for quick in [true, false] {
                    let report = try await index.scan(home: Library.agentHome, deferHistory: quick)
                    try Task.checkCancellation()
                    let excluded = try await SQL.retryRead { try await local.hiddenSessionIDs() }
                    guard !Task.isCancelled, showsSessions else { return }
                    let incoming = try await index.changes(in: report, excluding: excluded, since: sessionPreviews)
                    try Task.checkCancellation()
                    if unreadableSessions != report.unavailable { unreadableSessions = report.unavailable }
                    if let incoming {
                        sessionPreviews = incoming
                    }
                    if !report.pendingHistory {
                        if report.unavailable == 0 {
                            sessionLastSuccess = Date()
                            UserDefaults.standard.set(sessionLastSuccess, forKey: "sessionIndex.lastSuccess")
                        }
                        break
                    }
                }
            } catch { reportReadFailure(error) }
        }
    }
    func browseSessions() {
        route(.timeline)
        endSearch()
        category = .session
        browsingCategory = true
        lookup()
    }
    // Only an explicit “View all” can list originals without a keyword.
    @Published private var browsingCategory = false
    @Published var collapsed = false
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            browsingCategory = false
            lookup()
        }
    }
    var showingSearch: Bool { browsingCategory || !searchTerm.isEmpty }
    var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    @Published private(set) var finding = false
    @Published private(set) var hasMoreSearch = false
    @Published var category: Category = .all {
        didSet {
            guard category != oldValue else { return }
            if timelineSource != nil { timelineSource = nil }
            if category != .photo && liveOnly { liveOnly = false } else { loadTimeline(refresh: true) }
            if showingSearch { lookup() }
        }
    }
    @Published var liveOnly = false {
        didSet {
            if liveOnly != oldValue {
                loadTimeline(refresh: true)
                if showingSearch { lookup() }
            }
        }
    }
    weak var mainWindow: NSWindow?
    private var currentFilter: TimelineFilter { TimelineFilter(category: category, liveOnly: liveOnly) }
    func accepts(_ event: Event) -> Bool { currentFilter.accepts(event) }

    @Published var timeline = TimelineWindow.empty {
        didSet {
            if let key = expandedDay, oldValue.page(for: key) !== timeline.page(for: key) {
                cachedRows = nil
                cachedItems = nil
            }
            if oldValue.keys != timeline.keys { cachedItems = nil }
        }
    }
    var loadingFirstWindow: Bool { fetching && timeline.version == nil }
    var timelineRecords: TimelineRecords { timeline.page(for: Dates.day(selected)) ?? .empty }
    private var cachedRows: (day: String, rows: [TimelineRow])?
    var expandedRows: [TimelineRow] {
        guard let day = expandedDay else { return [] }
        if let cachedRows, cachedRows.day == day { return cachedRows.rows }
        let rows = timeline.page(for: day)?.rows(for: day) ?? []
        cachedRows = (day, rows)
        return rows
    }
    private var cachedItems: [FeedItem]?
    var feedItems: [FeedItem] {
        if let cachedItems { return cachedItems }
        let keys = timeline.keys
        var items = [FeedItem]()
        for (i, key) in keys.enumerated() {
            let boundary = i > 0 && keys[i - 1].prefix(7) != key.prefix(7)
            items.append(FeedItem(id: .day(key), day: key, monthBoundary: boundary))
            if expandedDay == key {
                for (index, row) in expandedRows.enumerated() {
                    items.append(FeedItem(id: .record(row.id), day: key, row: index))
                }
            }
        }
        cachedItems = items
        return items
    }
    private var emptyAnchor: String?
    private var activeRequest: String?
    private var refreshing = false
    private var pendingReload = false
    private var requestedFilter: TimelineFilter?

    private var searchWarmup: Task<Void, Never>?

    func prepareSearch(onFocus: Bool = false) {
        guard canPresent, setupStage == nil else { return }
        searchWarmup?.cancel()
        searchWarmup = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: onFocus ? .milliseconds(160) : .seconds(2)) }
            catch { return }
            guard let self, canPresent, setupStage == nil, !finding,
                  await local.hasSearchSources(), !Task.isCancelled, canPresent, setupStage == nil,
                  !finding, localAccess.waitingCount == 0 else { return }
            local.vectors.warm()
        }
    }

    func suspendReads() {
        archiveIssue = nil
        wechatDetail = nil
        searchWarmup?.cancel()
        searchWarmup = nil
        local.vectors.clear()
        timelineContext.clear()
        timelineSource = nil
        sessionReadingStore.clear()
        pendingReload = false
        activeRequest = nil
        if checkingSessions {
            scan?.cancel()
            checkingSessions = false
            indexStarted = false
        }
        request?.cancel()
        if timeline.version == nil { timeline = .empty }
        detailRefresh?.cancel()
        opening?.cancel()
        find?.cancel()
        widgetRefresh?.cancel()
        stopFollowing()
        if fetching { fetching = false }
        if finding { finding = false }
    }

    /// A new source or filter invalidates the date index. Moving between days only
    /// fills missing pages and never clears the records still on screen.
    private func loadTimeline(refresh: Bool = false) {
        let day = Dates.day(selected)
        let month = String(day.prefix(7))
        if !refresh, activeRequest == month || (activeRequest == nil && timeline.center == month) { return }
        let filter = currentFilter
        if refresh, activeRequest == month, requestedFilter == filter {
            // One follow-up validates everything written during an in-flight read.
            pendingReload = true
            return
        }
        request?.cancel()
        if timeline.version == nil && !timeline.pages.isEmpty { timeline = .empty }
        pendingReload = false
        requestedFilter = filter
        refreshing = refresh || refreshing || timeline.center.isEmpty || timeline.index.filter != filter
        let previous = timeline
        activeRequest = month
        if !fetching && (refreshing || timeline.pages[month] == nil) { fetching = true }
        if refresh { emptyAnchor = day }
        let anchor = emptyAnchor
        request = Task {
            let preview = observeStartup(filter: filter, month: month)
            defer { preview?.cancel() }
            do {
                try Task.checkCancellation()
                var candidate = previous
                repeat {
                    pendingReload = false
                    let inputs = sessionVersion
                    candidate = try await SQL.retryRead {
                        try await local.timeline(around: day, filter: filter, sessions: sessionPreviews,
                                                 reusing: candidate, expanded: expandedDay, anchor: anchor,
                                                 sessionVersion: sessionVersion)
                    }
                    try Task.checkCancellation()
                    // A refresh can arrive while reading. Publish each complete window
                    // without waiting for a quiet period, unless previews were withdrawn.
                    if pendingReload && inputs != sessionVersion { continue }
                    let updated = anchor == emptyAnchor ? candidate : candidate.anchored(at: Dates.day(selected))
                    if !timeline.sameContent(as: updated) { timeline = updated }
                    if fetching { fetching = false }
                    refreshing = false
                } while pendingReload
                archiveIssue = nil
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                if timeline.version == nil { timeline = .empty }
                reportReadFailure(error)
            }
            activeRequest = nil
            if pendingReload { loadTimeline(refresh: true) }
            else if fetching { fetching = false }
        }
    }

    private func observeStartup(filter: TimelineFilter, month: String) -> Task<Void, Never>? {
        guard timeline.version == nil, filter == TimelineFilter(), month == String(Dates.day(Date()).prefix(7)) else {
            return nil
        }
        return Task {
            for await events in local.startup.$recent.values {
                guard !Task.isCancelled, fetching, activeRequest == month, currentFilter == filter,
                      timeline.version == nil, appLock == nil || canPresent else { return }
                guard let events else { continue }
                if events.isEmpty {
                    if !timeline.pages.isEmpty { timeline = .empty }
                } else if page == .timeline && timelineSource == nil {
                    timeline = TimelineWindow(events)
                }
            }
        }
    }

    private var pendingFollow: Task<Void, Never>?

    func stopFollowing() {
        pendingFollow?.cancel()
        pendingFollow = nil
    }

    // Keep the page buffer ahead of the reader, but don't redraw the calendar
    // and histogram for every intermediate row during a fling.
    func track(_ day: String) {
        stopFollowing()
        let current = Dates.day(selected)
        guard day != current, let date = Dates.sql.date(from: day + "T12:00:00") else { return }
        if day.prefix(7) != current.prefix(7) {
            follow(date)
        } else {
            pendingFollow = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                if !Task.isCancelled { self?.follow(date) }
            }
        }
    }

    private func follow(_ date: Date) {
        guard !Dates.cal.isDate(date, inSameDayAs: selected) else { return }
        selected = date
        loadTimeline()
    }
    @Published var found = [Event]() {
        didSet { cachedSearchRows = nil }
    }
    private var cachedSearchRows: (filter: TimelineFilter, columns: Int, rows: [TimelineRow])?

    // A page stays valid through unrelated updates to the window. Keep only the current layout.
    func searchRows(columns: Int) -> [TimelineRow] {
        let filter = currentFilter
        if let cachedSearchRows, cachedSearchRows.filter == filter, cachedSearchRows.columns == columns {
            return cachedSearchRows.rows
        }
        let rows = TimelineRow.grouped(found.filter(filter.acceptsSearch), columns: columns)
        cachedSearchRows = (filter, columns, rows)
        return rows
    }

    private var opening: Task<Void, Never>?
    @Published var wechatDetail: WeChatSearch.Hit?
    @Published var detail: Event? {
        didSet {
            opening?.cancel()
            opening = nil
            if detail != nil { wechatDetail = nil }
        }
    }
    @Published var editor: Capture?
    @Published var composeFocus = 0
    @Published var error = ""
    @Published var feedback = ""
    @Published var archiveIssue: String?
    @Published var findFocus = 0
    @Published var connectorFindFocus = 0
    @Published var requestedConnector: Connector?
    @Published var auditFindFocus = 0
    @Published var settingsPane: SettingsPane = .general
    @Published var showingAccessLog = false
    @Published var revision = 0
    @Published var shortcuts = 0
    @Published var fetching = false
    let local = LocalStore.shared
    weak var appLock: AppLock?
    var canPresent: Bool { appLock?.unlocked == true }
    var lockNow: (() -> Void)?
    var setHotKey: ((Int) -> Void)?
    private var request: Task<Void, Never>?
    private var detailRefresh: Task<Void, Never>?
    private var widgetRefresh: Task<Void, Never>?
    private var find: Task<Void, Never>?
    private var toast: Task<Void, Never>?
    func notify(_ msg: String) {
        feedback = msg
        toast?.cancel()
        toast = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { feedback = "" }
        }
    }
    private func reportReadFailure(_ failure: Error) {
        guard !Task.isCancelled, !(failure is CancellationError) else { return }
        if let unavailable = failure as? ArchiveUnavailable {
            archiveIssue = unavailable.localizedDescription
        } else if (failure as? LocalFailure)?.databaseBusy == true || failure is IndexRevisionChanged {
            notify(failure.localizedDescription)
        } else {
            error = failure.localizedDescription
        }
    }
    private func refreshVisibleTimeline() {
        let personalHost = localAccess.personalHost
        timelineDeferred = page != .timeline || (personalHost.remoteView && (personalHost.browsing || personalHost.config.hosting))
        guard !timelineDeferred else { return }
        loadTimeline(refresh: true)
        if showingSearch { lookup() }
    }

    func reload() {
        if canPresent { timeStories.schedule(self) }
        guard appLock == nil || canPresent else { return }
        if !indexStarted && showsSessions { refreshSessions() }
        revision += 1
        detailRefresh?.cancel()
        if let opened = detail, opened.kind == .journal {
            detailRefresh = Task {
                do {
                    let current = try await SQL.retryRead { try await local.one(opened.id) }
                    if !Task.isCancelled, detail?.id == opened.id { detail = current }
                } catch { reportReadFailure(error) }
            }
        }
        refreshVisibleTimeline()
        widgetRefresh?.cancel()
        guard WidgetBridge.canPublish else { return }
        widgetRefresh = Task(priority: .utility) {
            do { try await SQL.retryRead { try await local.widget() } }
            catch { reportReadFailure(error) }
        }
    }
    func lookup(more: Bool = false) {
        guard !more || (hasMoreSearch && !finding) else { return }
        find?.cancel()
        let term = searchTerm, filter = currentFilter
        if !more {
            found = []
            hasMoreSearch = false
        }
        let limit = found.count + 80
        finding = showingSearch
        guard finding else { return }
        find = Task {
            defer { if !Task.isCancelled { finding = false } }
            do {
                if !more && !term.isEmpty { try await Task.sleep(for: .milliseconds(120)) }
                try Task.checkCancellation()
                let rows = try await SQL.retryRead {
                    try await local.timelineSearch(term, filter: filter, limit: limit + 1, sessions: sessionPreviews) { [self] hits in
                        guard !Task.isCancelled, searchTerm == term, currentFilter == filter else { return }
                        found = hits
                    }
                }
                guard !Task.isCancelled, searchTerm == term, currentFilter == filter else { return }
                hasMoreSearch = rows.count > limit
                found = Array(rows.prefix(limit))
            } catch { reportReadFailure(error) }
        }
    }
    func toggleDay(_ date: Date) {
        stopFollowing()
        follow(date)
        expandedDay = expandedDay == Dates.day(date) ? nil : Dates.day(date)
        jumpHour = nil
    }

    func returnToTimelineList() {
        if timelineSource != nil {
            timelineSource = nil
            choose(selected, expand: expandedDay == Dates.day(selected))
        } else if expandedDay != nil {
            choose(selected, expand: false)
        }
    }

    func memoryDistribution() async throws -> [TimelineSeries] {
        try await SQL.retryRead {
            try await local.memorySeries(sessions: sessionPreviews, version: sessionVersion, previous: timeline)
        }
    }

    func showOriginals(on date: Date) {
        endSearch()
        timelineSource = nil
        choose(date)
        // Setting category clears live-only too. Start the load at the requested date.
        if category != .all || liveOnly {
            timelineDeferred = false
            if category != .all { category = .all }
            else { liveOnly = false }
        }
        route(.timeline)
    }

    func choose(_ date: Date, expand: Bool = true, hour: Int? = nil) {
        stopFollowing()
        selected = date
        expandedDay = expand ? Dates.day(date) : nil
        jumpHour = hour
        dateJump += 1
        emptyAnchor = Dates.day(date)
        if !timeline.keys.contains(Dates.day(date)) || timeline.keys.count != timeline.index.days.count {
            timeline = timeline.anchored(at: Dates.day(date))
        }
        if page == .timeline { loadTimeline() }
        else { timelineDeferred = true }
    }
    func adjacentMedia(_ direction: Int) -> Event? {
        guard let current = detail, current.inGallery, direction == 1 || direction == -1 else { return nil }
        let records = showingSearch ? found : timeline.page(for: current.day)?.events ?? []
        guard var i = records.firstIndex(where: { $0.id == current.id }) else { return nil }
        i += direction
        while records.indices.contains(i) {
            let candidate = records[i]
            if candidate.inGallery && (showingSearch ? currentFilter.acceptsSearch(candidate) : accepts(candidate)) {
                return candidate
            }
            i += direction
        }
        return nil
    }
    func moveMedia(_ direction: Int) {
        guard let next = adjacentMedia(direction) else { return }
        if showingSearch { open(next.id, attachment: false, media: next.mediaMatch) }
        else { detail = next }
    }
    func open(_ id: String) {
        if id.hasPrefix("knowledge:") {
            let target = String(id.dropFirst("knowledge:".count))
            knowledge.showCard(target)
            if let interval = readingLens.collectionInterval,
               !KnowledgeCardWindow(interval, catalog: knowledge.catalog, library: nil).ids.contains(target) {
                showCurrentMemory()
            }
            memoryTab = .knowledge
            route(.memory)
        } else {
            open(id, attachment: false)
        }
    }

    func open(_ id: String, attachment: Bool, match: OriginalVectors.Hit? = nil, media: MediaMatch? = nil,
              citation: SessionReadings.Reference? = nil) {
        if let message = found.first(where: { $0.id == id })?.message {
            revealWeChat(message)
            return
        }
        let origin = match ?? found.first { $0.id == id }?.searchMatch
        let mediaOrigin = media ?? found.first { $0.id == id }?.mediaMatch
        opening?.cancel()
        opening = Task {
            do {
                // An indexed session may have been saved or removed since the last source scan.
                let preview = sessionPreviews.first { $0.id == id }
                let event = try await SQL.retryRead { try await local.original(id, fallback: preview, media: mediaOrigin) }
                guard !Task.isCancelled, appLock == nil || canPresent else { return }
                guard var e = event, e.session == nil || (showsSessions && sessionPreviews.contains { $0.id == id }) else {
                    notify(String(localized: "原件已移除或未接入"))
                    return
                }
                if let citation {
                    guard citation.originalID == id, e.capture?.itemID == citation.item,
                          e.capture?.itemVersion == citation.version else {
                        notify(String(localized: "原件已更新，请重新核对引用"))
                        return
                    }
                    e.readingCitation = citation
                } else if let origin, e.capture?.itemID == origin.item, e.capture?.itemVersion == origin.version {
                    e.searchMatch = origin
                }
                e.viewingAttachment = attachment && e.isImage
                detail = e
            } catch { reportReadFailure(error) }
        }
    }
    func openOriginals() {
        if !NSWorkspace.shared.open(Library.kristal) { error = String(localized: "无法打开 Kristal 本机原件库。") }
    }
    func openMedia() {
        if !NSWorkspace.shared.open(Library.media) { error = String(localized: "无法打开照片目录，请检查本机导入位置。") }
    }
    func openSettings(_ pane: SettingsPane) {
        settingsPane = pane
        route(.settings)
    }

    func route(_ p: SectionID) {
        // Menu commands and deep links can navigate while the walkthrough is open.
        if setupStage != nil { setupStage = nil }
        stopFollowing()
        detail = nil
        wechatDetail = nil
        editor = nil
        if p == .audit { showingAccessLog = false }
        page = p
    }
    @Published private(set) var searchFocus = 0
    func openSearch() {
        if actionPanel == .search { searchFocus += 1 }
        else { actionPanel = .search }
    }

    func revealWeChat(_ hit: WeChatSearch.Hit) {
        guard appLock == nil || canPresent else { return }
        actionPanel = .closed
        revealResult?()
        localAccess.personalHost.remoteView = false
        route(.timeline)
        endSearch()
        wechatDetail = hit
    }

    func revealSearch(_ term: String, category: Category, original: Event? = nil) {
        guard appLock == nil || canPresent else { return }
        actionPanel = .closed
        revealResult?()
        localAccess.personalHost.remoteView = false
        route(.timeline)
        endSearch()
        liveOnly = false
        self.category = category
        query = term
        if let original { open(original.id, attachment: false, match: original.searchMatch, media: original.mediaMatch) }
    }

    func compose(_ prior: Capture? = nil) {
        timelineSource = nil
        route(.timeline)
        endSearch()
        editor = prior
        composeFocus += 1
    }
    func edit(_ c: Capture) { compose(c) }
    func saved(_ e: Event) {
        stopFollowing()
        timelineSource = nil
        endSearch()
        category = .all
        editor = nil
        choose(e.date)
        page = .timeline
        reload()
        notify(String(localized: "已保存到这台 Mac"))
    }
    func endSearch() {
        browsingCategory = false
        query = ""
        find?.cancel()
        found = []
        hasMoreSearch = false
        finding = false
    }
    func quickFind() {
        route(.timeline)
        findFocus += 1
    }
    func deepLink(_ url: URL) {
        guard url.scheme == "personos" else { return }
        switch url.host {
        case "record":
            if quickRecordingEnabled { actionPanel = .record }
            else { compose() }
        case "search": openSearch()
        case "health" where url.absoluteString == "personos://health":
            route(.sources)
            requestedConnector = .health
        case "item":
            route(.timeline)
            if let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                $0.name == "id"
            })?.value {
                open(id)
            }
        case "timeline":
            route(.timeline)
            endSearch()
            timelineSource = nil
            category = .all
            let today = Date()
            let sameMonth = Dates.month(today) == Dates.month(selected)
            choose(today)
            if sameMonth { reload() }
        default: return
        }
    }
}
