import Darwin
import Foundation

/// A locator in a specific gallery asset. It never becomes a shared Agent excerpt.
struct MediaMatch: Sendable {
    let id: String
    let sha: String
    let generation: String
    let publication: String?
    let label: String
    let excerpt: String
    let seconds: Double?
    let end: Double?

    var heading: String {
        guard let seconds else { return label }
        func time(_ value: Double) -> String {
            String(format: "%d:%02d", Int(value) / 60, Int(value) % 60)
        }
        return label + " · " + time(seconds) + (end.map { "–" + time($0) } ?? "")
    }

    static func stamp(_ relative: String) -> String? {
        let home = open(Library.support.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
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

    init?(_ row: DBRow, words: [String], publication: String?, generation: String) {
        guard let label = ["scene": "画面分类", "ocr": "画面文字", "speech": "语音转写",
                           "subtitle": "字幕", "description": "画面描述"][row["match_kind"]] else { return nil }
        let text = row["match_text"]
        guard let first = words.first, let hit = text.range(of: first, options: .caseInsensitive) else { return nil }
        let start = text.index(hit.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
        self.label = label
        self.excerpt = String(text[start...].prefix(220))
        self.id = "media-" + row["id"]
        self.generation = generation
        sha = row["sha256"]
        self.publication = row["publication"].isEmpty ? nil : row["publication"]
        guard self.publication == nil || self.publication == publication else { return nil }
        if row["kind"] == "video", let time = Double(row["seconds"]), time.isFinite,
           let duration = Int(row["duration_ms"]), time >= 0, time < Double(duration) / 1000 {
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

extension LocalStore {
    /// Join the existing local Vision cache only while searching the visible gallery.
    /// Older imports have no SHA column and remain searchable by their metadata.
    func mediaContent(_ term: String, filter: TimelineFilter, limit: Int) throws -> [Event] {
        let file = "TiMem/vision.sqlite3"
        guard let scope = filter.mediaPredicate, let db = try mediaDB(),
              let generation = MediaMatch.stamp(file),
              try db.run("PRAGMA table_info(timeline_media)").contains(where: { $0["name"] == "sha256" })
        else { return [] }
        let parts = OriginalText.components(term)
        let words = parts.isEmpty ? [term] : parts
        let text = OriginalText(words: words)
        let publication = MediaMatch.publicationStamp()
        let predicate = scope.isEmpty ? "1" : scope
        // Avoid decoding every frame for every keystroke. Escaped JSON needs the full comparison.
        let raw = words.contains { $0.contains("\"") || $0.contains("\\") || $0.contains("/") }
            ? "1" : "(\(text.predicate(in: ["f.data"])) OR instr(f.data,'\\u'))"
        // Keep index-only metadata, JSON keys and timestamps out of the matching text.
        // json_each preserves passage boundaries, including the locator of each video frame.
        let query = """
            WITH candidate AS (
                SELECT m.*, p.value AS passage, min(p.key) AS ordinal
                FROM (SELECT * FROM temp.visible_media WHERE \(predicate)) AS m
                JOIN vision.frames f ON f.id=m.id AND f.sha=m.sha256 AND length(f.sha)>0 AND \(raw)
                JOIN json_each(CASE
                    WHEN NOT json_valid(f.data) THEN '[]'
                    WHEN json_extract(f.data,'$.id') IS NOT m.id OR json_extract(f.data,'$.withheld') THEN '[]'
                    ELSE json_insert(CASE WHEN json_type(f.data,'$.passages')='array'
                        THEN json_extract(f.data,'$.passages') ELSE '[]' END,
                        '$[#]',json_object('kind','ocr','text',json_extract(f.data,'$.text'),
                                           'seconds',json_extract(f.data,'$.frame')),
                        '$[#]',json_object('kind','ocr','text',CASE WHEN m.kind='photo'
                            THEN json_extract(f.data,'$.ocr') END),
                        '$[#]',json_object('kind','description','text',CASE WHEN m.kind='photo'
                            THEN json_extract(f.data,'$.description') END),
                        '$[#]',json_object('kind','scene','seconds',json_extract(f.data,'$.frame'),
                            'text',(SELECT group_concat(value,' ') FROM json_each(f.data,'$.labels'))))
                    END) AS p
                WHERE p.type='object' AND json_type(p.value,'$.text')='text'
                  AND NOT coalesce(json_extract(p.value,'$.withheld'),0)
                  AND \(text.predicate(in: ["json_extract(p.value,'$.text')"]))
                  AND (json_type(p.value,'$.publication') IS NULL OR
                       (m.kind='video' AND json_extract(p.value,'$.publication')=? AND ?<>''))
                GROUP BY m.id ORDER BY m.local_time DESC,m.id DESC LIMIT \(limit)
            )
            SELECT *,json_extract(passage,'$.kind') AS match_kind,
                   json_extract(passage,'$.text') AS match_text,
                   json_extract(passage,'$.seconds') AS seconds,
                   json_extract(passage,'$.end') AS end_seconds,
                   json_extract(passage,'$.publication') AS publication FROM candidate
            """
        do {
            try db.run("ATTACH DATABASE ? AS vision", [Library.support.appendingPathComponent(file).path])
            defer { _ = try? db.run("DETACH DATABASE vision") }
            let rows = try db.cancellableRead(query, words + [publication ?? "", publication ?? ""])
            guard generation == MediaMatch.stamp(file) else { return [] }
            let current = MediaMatch.publicationStamp()
            return rows.compactMap { row in
                guard let match = MediaMatch(row, words: words, publication: current, generation: generation) else { return nil }
                var event = Event(row)
                event.mediaMatch = match
                event.searchExcerpt = match.heading + "  " + match.excerpt
                return event
            }
        } catch is LocalFailure {
            // The rebuildable cache can be missing its table or being replaced during a sync.
            try Task.checkCancellation()
            return []
        }
    }

    func currentMediaMatch(_ match: MediaMatch, for id: String) throws -> Bool {
        guard match.id == id, let db = try mediaDB(),
              match.generation == MediaMatch.stamp("TiMem/vision.sqlite3"),
              match.publication == nil || match.publication == MediaMatch.publicationStamp(),
              try db.run("PRAGMA table_info(timeline_media)").contains(where: { $0["name"] == "sha256" })
        else { return false }
        return try !db.run("SELECT id FROM temp.visible_media WHERE id=? AND sha256=? LIMIT 1",
                           [String(id.dropFirst(6)), match.sha]).isEmpty
    }
}
