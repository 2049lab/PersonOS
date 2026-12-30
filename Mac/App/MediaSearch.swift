import Darwin
import Foundation

/// A locator in a specific gallery asset. Only reviewed text can be shared.
struct MediaMatch: Sendable {
    static let labels = ["scene": "画面分类", "ocr": "画面文字", "speech": "语音转写",
                         "subtitle": "字幕", "description": "画面描述", "title": "标题", "note": "备注"]
    let id: String
    let sha: String
    let generation: String?
    let digest: String
    let publication: String?
    let label: String
    let excerpt: String
    let seconds: Double?

    var heading: String {
        guard let seconds else { return label }
        return label + String(format: " · %d:%02d", Int(seconds) / 60, Int(seconds) % 60)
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

    init?(_ row: DBRow, words: [String], publication: String?, generation: String?) {
        let kind = row["match_kind"]
        guard let label = Self.labels[kind],
              row["kind"] == "video" || ["title", "note", "ocr", "scene"].contains(kind),
              !["speech", "description"].contains(kind) || !row["publication"].isEmpty
        else { return nil }
        let text = row["match_text"]
        let hit = words.lazy.compactMap { text.range(of: $0, options: .caseInsensitive) }.first
        let start = hit.flatMap { text.index($0.lowerBound, offsetBy: -24, limitedBy: text.startIndex) } ?? text.startIndex
        self.label = label
        self.excerpt = String(text[start...].prefix(220))
        self.digest = Library.hash(text)
        self.id = "media-" + row["id"]
        self.generation = generation
        sha = row["sha256"]
        self.publication = row["publication"].isEmpty ? nil : row["publication"]
        guard self.publication == nil || self.publication == publication else { return nil }
        if row["kind"] == "video", let time = Double(row["seconds"]), time.isFinite,
           let duration = Int(row["duration_ms"]), time >= 0, time < Double(duration) / 1000 {
            seconds = time
        } else {
            seconds = nil
        }
    }
}

private struct VisionFrame: Decodable {
    struct Passage: Decodable {
        let kind, text: String
        var seconds: Double?
        var publication: String?
    }

    let id: String
    let text: String?
    let labels: [String]?
    let frame: Double?
    let passages: [Passage]?

    var all: [Passage] {
        var rows = passages ?? []
        if let text { rows.append(Passage(kind: "ocr", text: text, seconds: frame)) }
        if let labels { rows.append(Passage(kind: "scene", text: labels.joined(separator: " "), seconds: frame)) }
        return rows
    }
}

extension LocalStore {
    func sourceMedia(_ source: SourceEvidence, term: String, filter: TimelineFilter) throws -> Event {
        guard let item = source.item else { throw LocalFailure("无法核对图库原件。") }
        return try verifiedMedia(source, term: term, filter: filter, item: item).0
    }

    /// Rebuild precisely one passage from the current gallery and Vision projection.
    /// A receipt identifies a row by hash so neither paths nor source IDs have to be stored.
    func verifiedMedia(_ source: SourceEvidence, term: String, filter: TimelineFilter,
                       item: String) throws -> (Event, String) {
        let failure = LocalFailure("图库原件已变化或不再可见。")
        let replay = source.isLocator(for: item)
        guard source.imported == nil, source.chat == nil, source.mid == nil, source.pin == nil,
              let scope = filter.mediaPredicate, let sha = source.sha, !sha.isEmpty, let id = source.id,
              replay || (source.item == item && source.text != nil),
              let kind = MediaMatch.labels.first(where: { $0.value == source.label })?.key,
              SourceEvidence.safeDatabase(Library.imported, under: Library.media) else { throw failure }
        let (_, photos, version) = try timelineSources(filter: filter, sessions: nil)
        guard let photos else { throw failure }
        // The gallery's date index narrows a replay when its raw ID is no longer available.
        let predicate = "sha256=? AND " + (replay ? "local_time=?" : "id=?") + (scope.isEmpty ? "" : " AND " + scope)
        let rows = try photos.cancellableRead("SELECT * FROM temp.visible_media WHERE " + predicate,
                                             [sha, replay ? source.clock ?? "" : id])
        guard let row = rows.first(where: { "gm-" + Library.hash($0["id"]) == item }),
              ["photo", "video"].contains(row["kind"]), SourceEvidence.safePath(row["path"], under: Library.media)
        else { throw failure }
        let published = MediaMatch.publicationStamp()
        let file = "TiMem/vision.sqlite3"
        var generation: String?
        let parts: [VisionFrame.Passage]
        if kind == "title" || kind == "note" {
            parts = [.init(kind: kind, text: row["custom_" + kind])]
        } else {
            let video = row["kind"] == "video"
            guard video || ["ocr", "scene"].contains(kind),
                  source.publication == nil || (video && source.publication == published),
                  source.publication != nil || !["speech", "description"].contains(kind),
                  let stamp = MediaMatch.stamp(file) else { throw failure }
            generation = stamp
            let cache = Library.support.appendingPathComponent(file)
            guard SourceEvidence.safeDatabase(cache, under: Library.support) else { throw failure }
            let vision = try SQL(cache, readOnly: true)
            guard let data = try vision.cancellableRead("SELECT data FROM frames WHERE id=? AND sha=? LIMIT 1",
                                                        [row["id"], sha]).first?["data"],
                  let frame = try? JSONDecoder().decode(VisionFrame.self, from: Data(data.utf8)),
                  frame.id == row["id"] else { throw failure }
            parts = frame.all
        }
        for part in parts where part.kind == kind && part.publication == source.publication {
            guard !part.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !part.text.utf8.contains(0),
                  source.text.map({ $0.utf8.elementsEqual(part.text.utf8) }) ?? replay,
                  source.digest.map({ Library.hash(part.text) == $0 }) ?? !replay else { continue }
            var values = row.values
            values["match_kind"] = part.kind
            values["match_text"] = part.text
            values["seconds"] = part.seconds.map { String($0) }
            values["publication"] = part.publication
            guard let match = MediaMatch(DBRow(values: values), words: LinkedItem.searchWords(term),
                                         publication: published, generation: generation),
                  match.seconds == source.seconds else { continue }
            guard generation == nil || generation == MediaMatch.stamp(file),
                  match.publication == nil || match.publication == MediaMatch.publicationStamp(),
                  try timelineSources(filter: filter, sessions: nil).2 == version else { throw failure }
            var event = Event(row)
            event.mediaMatch = match
            event.searchExcerpt = match.heading + "  " + match.excerpt
            return (event, part.text)
        }
        throw failure
    }

    /// Join the existing local Vision cache only while searching the visible gallery.
    /// Older imports have no SHA column and remain searchable by their metadata.
    func mediaContent(_ term: String, filter: TimelineFilter, limit: Int) throws -> [Event] {
        let file = "TiMem/vision.sqlite3"
        guard let scope = filter.mediaPredicate, let db = try mediaDB(),
              let generation = MediaMatch.stamp(file),
              SourceEvidence.safeDatabase(Library.support.appendingPathComponent(file), under: Library.support),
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
                    WHEN json_extract(f.data,'$.id') IS NOT m.id THEN '[]'
                    ELSE json_insert(coalesce(json_extract(f.data,'$.passages'),'[]'),
                        '$[#]',json_object('kind','ocr','text',json_extract(f.data,'$.text'),
                                           'seconds',json_extract(f.data,'$.frame')),
                        '$[#]',json_object('kind','scene','seconds',json_extract(f.data,'$.frame'),
                            'text',(SELECT group_concat(value,' ') FROM json_each(f.data,'$.labels'))))
                    END) AS p
                WHERE p.type='object' AND \(text.predicate(in: ["json_extract(p.value,'$.text')"]))
                  AND (json_extract(p.value,'$.kind') IN ('ocr','scene')
                       OR (m.kind='video' AND json_extract(p.value,'$.kind') IN ('speech','subtitle','description')))
                  AND ((json_type(p.value,'$.publication') IS NULL
                        AND json_extract(p.value,'$.kind') NOT IN ('speech','description'))
                       OR (m.kind='video' AND json_extract(p.value,'$.publication')=nullif(?,'')))
                GROUP BY m.id ORDER BY m.local_time DESC,m.id DESC LIMIT \(limit)
            )
            SELECT *,json_extract(passage,'$.kind') AS match_kind,
                   json_extract(passage,'$.text') AS match_text,
                   json_extract(passage,'$.seconds') AS seconds,
                   json_extract(passage,'$.publication') AS publication FROM candidate
            """
        do {
            try db.run("ATTACH DATABASE ? AS vision", [Library.support.appendingPathComponent(file).path])
            defer { _ = try? db.run("DETACH DATABASE vision") }
            let rows = try db.cancellableRead(query, words + [publication ?? ""])
            guard generation == MediaMatch.stamp(file) else { return [] }
            let current = MediaMatch.publicationStamp()
            return rows.compactMap { row in
                guard let match = MediaMatch(row, words: words, publication: current, generation: generation),
                      SourceEvidence.safePath(row["path"], under: Library.media) else { return nil }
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
              match.generation == nil || match.generation == MediaMatch.stamp("TiMem/vision.sqlite3"),
              match.publication == nil || match.publication == MediaMatch.publicationStamp(),
              try db.run("PRAGMA table_info(timeline_media)").contains(where: { $0["name"] == "sha256" })
        else { return false }
        guard let row = try db.run("SELECT path,custom_title,custom_note FROM temp.visible_media WHERE id=? AND sha256=? LIMIT 1",
                                   [String(id.dropFirst(6)), match.sha]).first,
              SourceEvidence.safePath(row["path"], under: Library.media) else { return false }
        if match.generation != nil { return true }
        return Library.hash(row[match.label == "标题" ? "custom_title" : "custom_note"]) == match.digest
    }
}
