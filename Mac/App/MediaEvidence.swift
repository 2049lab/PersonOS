import Darwin
import Foundation

/// A locator in a specific gallery asset or archive version. Only reviewed text can be shared.
struct MediaMatch: Sendable {
    let id: String
    let kind: String
    let digest: String
    let sha: String
    let generation: String?
    let publication: String?
    let file: (item: String, version: Int)?
    let label: String
    let excerpt: String
    let seconds: Double?
    let end: Double?
    let highlights: [CGRect]
    let ocrWords: [String]
    let visionToken: String?

    var heading: String {
        guard let seconds else { return label }
        func time(_ value: Double) -> String {
            let ms = Int((value * 1000).rounded())
            let prefix = String(format: "%d:%02d", ms / 60_000, ms / 1000 % 60)
            return ms % 1000 == 0 ? prefix : prefix + String(format: ".%03d", ms % 1000)
        }
        return label + " · " + time(seconds) + (end.map { "–" + time($0) } ?? "")
    }

    static func stamp(_ relative: String) -> String? {
        let home = open(Library.support.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard home >= 0 else { return nil }
        defer { close(home) }
        let fd = openat(home, relative, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    static func publicationStamp() -> String? { stamp("TiMem/production/video.json") }

    static func displayLabel(_ kind: String) -> String? {
        switch kind {
        case "scene": String(localized: "画面分类")
        case "ocr": String(localized: "画面文字")
        case "speech": String(localized: "语音转写")
        case "color": String(localized: "主色")
        case "subtitle": String(localized: "字幕")
        case "description": String(localized: "画面描述")
        case "title": String(localized: "标题")
        case "note": String(localized: "备注")
        default: nil
        }
    }

    // Keep search and replay on the same visibility rules. 'm' is the visible
    // gallery row and 'f' the frame whose ID and checksum matched that row.
    static let galleryPassages = """
        JOIN json_each(CASE
            WHEN NOT json_valid(f.data) THEN '[]'
            WHEN json_extract(f.data,'$.id') IS NOT m.id OR json_extract(f.data,'$.withheld') THEN '[]'
            ELSE json_insert(CASE WHEN json_type(f.data,'$.passages')='array'
                THEN json_extract(f.data,'$.passages') ELSE '[]' END,
                '$[#]',json_object('legacy',1,'kind','ocr','text',json_extract(f.data,'$.text'),
                                   'seconds',json_extract(f.data,'$.frame')),
                '$[#]',json_object('legacy',1,'kind','ocr','text',CASE WHEN m.kind='photo'
                    THEN json_extract(f.data,'$.ocr') END),
                '$[#]',json_object('legacy',1,'kind','description','text',CASE WHEN m.kind='photo'
                    THEN json_extract(f.data,'$.description') END),
                '$[#]',json_object('legacy',1,'kind','scene','seconds',json_extract(f.data,'$.frame'),
                    'text',(SELECT group_concat(value,' ') FROM json_each(f.data,'$.labels'))))
            END) AS p
        WHERE p.type='object' AND json_type(p.value,'$.text')='text'
          AND NOT coalesce(json_extract(p.value,'$.withheld'),0)
          AND instr(json_extract(p.value,'$.text'),char(0))=0
          AND (json_extract(p.value,'$.legacy') IS NULL OR NOT EXISTS (
              SELECT 1 FROM json_each(f.data,'$.passages') hidden
              WHERE hidden.type='object' AND json_extract(hidden.value,'$.withheld')
                AND json_type(hidden.value,'$.text')='text' AND json_extract(hidden.value,'$.text')<>''
                AND instr(json_extract(p.value,'$.text'),json_extract(hidden.value,'$.text'))>0
          ))
          AND (json_extract(p.value,'$.kind') IN ('ocr','scene','color','description')
               OR (m.kind='video' AND json_extract(p.value,'$.kind') IN ('speech','subtitle')))
        """

    static let galleryPublication = """
          AND ((json_type(p.value,'$.publication') IS NULL
                AND (m.kind='photo' OR json_extract(p.value,'$.kind') NOT IN ('speech','description')))
               OR (m.kind='video' AND json_extract(p.value,'$.publication')=? AND ?<>''))
        """

    static func galleryQuery(predicate: String, raw: String, matching: String, limit: Int) -> String {
        // Keep index-only metadata, JSON keys and timestamps out of the matching text.
        // json_each preserves passage boundaries, including the locator of each video frame.
        return """
            WITH candidate AS (
                SELECT m.*, p.value AS passage, min(p.key) AS ordinal
                FROM (SELECT * FROM temp.visible_media WHERE \(predicate)) AS m
                JOIN vision.frames f ON f.id=m.id AND f.sha=m.sha256 AND length(f.sha)>0 AND \(raw)
                \(galleryPassages)
                  AND \(matching)
                  \(galleryPublication)
                GROUP BY m.id ORDER BY m.local_time DESC,m.id DESC LIMIT \(limit)
            )
            SELECT *,json_extract(passage,'$.kind') AS match_kind,
                   json_extract(passage,'$.text') AS match_text,
                   json_extract(passage,'$.lines') AS match_lines,
                   json_extract(passage,'$.seconds') AS seconds,
                   json_extract(passage,'$.end') AS end_seconds,
                   json_extract(passage,'$.publication') AS publication FROM candidate
            """
    }

    init?(_ row: DBRow, words: [String], publication: String? = nil, generation: String? = nil) {
        let kind = row["match_kind"]
        guard let label = Self.displayLabel(kind) else { return nil }
        let text = row["match_text"]
        guard !text.isEmpty else { return nil }
        // A ranked match can be semantic, with no literal occurrence of the search term.
        let hit = words.lazy.compactMap { text.range(of: $0, options: .caseInsensitive) }.first
        let start = hit.flatMap { text.index($0.lowerBound, offsetBy: -24, limitedBy: text.startIndex) } ?? text.startIndex
        self.kind = kind
        self.digest = Library.hash(text)
        self.label = label
        visionToken = row.values["vision_token"]
        ocrWords = row["match_kind"] == "ocr" ? words : []
        highlights = PhotoLine.highlights(row["match_lines"], words: ocrWords)
        self.excerpt = String(text[start...].prefix(220))
        self.generation = generation
        if generation == nil && !["title", "note"].contains(kind) {
            guard row["channel"] == "files", !row["item_id"].isEmpty, let version = Int(row["version"]) else { return nil }
            id = row["id"]
            file = (row["item_id"], version)
        } else {
            id = "media-" + row["id"]
            file = nil
        }
        sha = row["sha256"]
        self.publication = row["publication"].isEmpty ? nil : row["publication"]
        guard self.publication == nil || self.publication == publication else { return nil }
        if file != nil, row["kind"] == "audio", let time = Double(row["seconds"]),
           let stop = Double(row["end_seconds"]), time >= 0, stop > time, stop < 1_000_000_000 {
            seconds = time
            end = stop
        } else if row["kind"] == "video", let time = Double(row["seconds"]), time.isFinite,
           let duration = Int(row["duration_ms"]), time >= 0, time < 1_000_000_000, time < Double(duration) / 1000 {
            seconds = time
            if let stop = Double(row["end_seconds"]), stop > time, stop <= Double(duration) / 1000 + 0.05 {
                end = stop
            } else { end = nil }
        } else {
            seconds = nil
            end = nil
        }
    }
}

extension Archive {
    static func fileMediaQuery(scope: String, matching: String, limit: Int, indexed: Bool = false) -> String {
        let scanned = indexed ? """
            UNION ALL
            SELECT originals.id, p.value, p.key, v.token
            FROM eligible originals JOIN local_photo.images v ON \(photoIdentity)
            JOIN json_each(v.passages) p
            WHERE \(matching) AND NOT EXISTS (
                SELECT 1 FROM json_each(originals.media_passages) supplied
                WHERE json_extract(supplied.value,'$.kind')=json_extract(p.value,'$.kind'))
            """ : ""
        return """
        WITH eligible AS (
            SELECT id,item_id,version,blob_path,media_passages FROM originals
            WHERE \(visibleFileMedia) AND (\(scope.isEmpty ? "1" : scope))
        ), passages AS (
            SELECT m.id AS source_id, p.value AS passage, p.key AS ordinal, NULL AS vision_token
            FROM eligible m JOIN json_each(m.media_passages) p WHERE \(matching)
            \(scanned)
        ), matches AS (
            SELECT source_id,passage,vision_token,
                   min(CASE WHEN vision_token IS NULL THEN ordinal ELSE 1000000 + ordinal END) AS first_match
            FROM passages GROUP BY source_id
        )
        SELECT \(summary),vision_token,json_extract(passage,'$.kind') AS match_kind,
               json_extract(passage,'$.text') AS match_text,
               json_extract(passage,'$.lines') AS match_lines,
               json_extract(passage,'$.time_ms[0]')/1000.0 AS seconds,
               json_extract(passage,'$.time_ms[1]')/1000.0 AS end_seconds
        FROM originals JOIN matches ON source_id=id
        ORDER BY \(eventTime) DESC,id DESC LIMIT \(limit)
        """
    }

    func mediaKinds(id: String, item: String, version: Int) throws -> Set<String>? {
        try refresh()
        let rows = try db.run("""
            SELECT DISTINCT json_extract(p.value,'$.kind') AS evidence_kind
            FROM (SELECT media_passages FROM originals WHERE \(Self.visibleFileMedia)
                  AND id=? AND item_id=? AND version=?) current
            LEFT JOIN json_each(current.media_passages) p
            """, [id, item, String(version)])
        return rows.isEmpty ? nil : Set(rows.compactMap { $0.values["evidence_kind"] })
    }

    func editMedia(_ edit: MediaEdit, on capture: Capture) throws -> Capture {
        guard let item = capture.itemID, let version = capture.itemVersion,
              try mediaKinds(id: capture.id, item: item, version: version) != nil,
              var current = try get(capture.id), current.itemID == item, current.itemVersion == version
        else { throw LocalFailure(String(localized: "原件已变化或暂停访问，请重新打开。")) }
        current.updated = Date().timeIntervalSince1970
        return try save(current, channel: "files", annotation: true, mediaEdit: edit)
    }
}

extension MediaEdit {
    /// Import only the explicitly selected text. Never look for adjacent files or infer a speaker.
    static func read(_ file: URL, kind: String, duration: Double? = nil) throws -> MediaEdit {
        let ext = file.pathExtension.lowercased()
        if kind == "speech", ["srt", "vtt"].contains(ext) {
            guard let track = try ImportFormat.transcript.parse(file).first else { throw ImportFormatError() }
            let segments = try track.text.components(separatedBy: "\n\n").map { cue -> Segment in
                let lines = cue.split(separator: "\n", maxSplits: 1)
                let times = lines.first?.components(separatedBy: " --> ") ?? []
                guard lines.count == 2, times.count == 2,
                      let start = milliseconds(times[0]), let end = milliseconds(times[1]), start < end
                else { throw ImportFormatError(String(localized: "请检查每段转写的起止时间。")) }
                if let duration, duration.isFinite, duration > 0,
                   Double(start) >= duration * 1000 || Double(end) > duration * 1000 + 50 {
                    throw ImportFormatError(String(localized: "转写超出录音时长，请检查是否选对文件。"))
                }
                return Segment(text: String(lines[1]), time_ms: [start, end])
            }
            return MediaEdit(kind: kind, segments: segments)
        }
        guard file.isFileURL, ext == "txt", ["description", "ocr", "speech"].contains(kind) else {
            throw ImportFormatError(String(localized: "请选取 UTF-8 纯文本文件。"))
        }
        let fd = open(FolderFiles.diskURL(file).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw ImportFormatError(String(localized: "无法打开文字文件。")) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat(), after = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= ImportFormat.maxBytes,
              let data = try handle.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size,
              fstat(fd, &after) == 0, info.st_size == after.st_size,
              info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        else { throw ImportFormatError(String(localized: "请选取不超过 512 KiB 的非空普通文件。")) }
        let text = try ImportFormat.utf8(data).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImportFormatError(String(localized: "文件里没有可用的文字。")) }
        if kind == "speech" { return MediaEdit(kind: kind, segments: [Segment(text: text, time_ms: nil)]) }
        return MediaEdit(kind: kind, text: text)
    }

    // ImportFormat already validated HH:MM:SS,mmm and WebVTT MM:SS.mmm.
    private static func milliseconds(_ time: String) -> Int? {
        let parts = time.split { ":.,".contains($0) }
        guard (3...4).contains(parts.count), parts[0].count <= 6 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        let seconds = numbers.dropLast().reduce(0) { $0 * 60 + $1 }
        guard seconds < 1_000_000_000 else { return nil }
        return seconds * 1000 + numbers.last!
    }
}

/// One image at a time across imports, scoped search and manual retries.
actor PhotoRecognizer {
    static let shared = PhotoRecognizer()

    struct Output: Sendable {
        let status: String
        let passages: String
    }

    func locate(_ words: [String], in url: URL) -> [CGRect] {
        guard !Task.isCancelled else { return [] }
        let lines = autoreleasepool { PhotoVision.read(url).lines }
        return PhotoLine.highlights(lines, words: words)
    }

    func recognize(_ input: PhotoInput) throws -> Output {
        try Task.checkCancellation()
        guard let url = input.url else { return Output(status: "missing", passages: "[]") }
        let photo = autoreleasepool { PhotoVision.read(url) }
        try Task.checkCancellation()
        let status = !photo.readable ? "failed" : photo.lines.isEmpty ? "noText" : "ocr"
        return Output(status: status, passages: String(decoding: try JSONEncoder().encode(photo.passages), as: UTF8.self))
    }
}
