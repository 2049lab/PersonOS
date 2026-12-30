import Foundation

/// Shared by the desktop and one-time approval checks in a fresh, isolated test home.
struct SourceEvidenceFixtures {
    let message, video, photo: SourceEvidence
    let live, photos, frames: SQL
    let enabled, publication: URL
    let term = "琥珀展览"

    init() throws {
        let pin = Library.hash("demo account")
        let directory = SourceDirectory(source: .wechat)
        let root = Library.support.appendingPathComponent("TiMem")
        let cache = root.appendingPathComponent("vision.sqlite3")
        let folder = WorkerSource.wechat.folder
        enabled = folder.appendingPathComponent("enabled")
        publication = root.appendingPathComponent("production/video.json")
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil,
              [Library.imported, cache, folder, publication].allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) })
        else { throw LocalFailure("Use a fresh PERSONOS_HOME and PERSONOS_MEDIA") }
        for path in [directory.database(pin), Library.imported, publication] {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data(pin.utf8).write(to: folder.appendingPathComponent("connected"))
        try Data(pin.utf8).write(to: enabled)
        live = try SQL(directory.database(pin))
        try live.run("CREATE TABLE chats(id TEXT PRIMARY KEY,title TEXT)")
        try live.run("INSERT INTO chats VALUES('demo-chat','展览组')")
        try live.run("CREATE VIEW eligible AS SELECT * FROM chats")
        try live.run("CREATE TABLE messages(chat TEXT,mid TEXT,sent INTEGER,sender TEXT,body TEXT,PRIMARY KEY(chat,mid))")
        try live.run("CREATE INDEX by_time ON messages(sent DESC,chat DESC,mid DESC)")
        let quote = "琥珀展览将在下周开幕。"
        let body = "🧩前文。\n" + quote + "不应发送的后文。"
        try live.run("INSERT INTO messages VALUES('demo-chat','demo-mid',1001,'杉',?),('demo-chat','other',1001,'林','其他消息')", [body])
        let digest = Library.hash(body)
        message = SourceEvidence(imported: false, pin: pin, chat: "demo-chat", mid: "demo-mid", digest: digest,
                                 sha: Library.hash("1001:9:展览组3:杉" + digest), text: quote, sent: 1001)
        photos = try SQL(Library.imported)
        try photos.run("""
            CREATE TABLE timeline_media(id TEXT PRIMARY KEY,kind TEXT,local_time TEXT,path TEXT,live_path TEXT,
                width INTEGER,height INTEGER,duration_ms INTEGER,sha256 TEXT)
            """)
        try photos.run("CREATE INDEX media_time ON timeline_media(local_time DESC,id DESC)")
        for (id, kind, file) in [("still", "photo", "a.jpg"), ("clip", "video", "b.mov")] {
            try photos.run("INSERT INTO timeline_media VALUES(?,?,'2024-01-02T11:12:00',?,'',640,480,62000,?)",
                           [id, kind, file, Library.hash(id)])
        }
        try Data("[]".utf8).write(to: publication)
        guard let token = MediaMatch.publicationStamp() else { throw LocalFailure("No publication token") }
        frames = try SQL(cache)
        try frames.run("CREATE TABLE frames(id TEXT PRIMARY KEY,sha TEXT,data TEXT)")
        try frames.run("INSERT INTO frames VALUES('still',?,?)", [Library.hash("still"),
            #"{"id":"still","text":"琥珀展览 A17","labels":["museum"]}"#])
        try frames.run("INSERT INTO frames VALUES('clip',?,?)", [Library.hash("clip"), """
            {"id":"clip","passages":[{"kind":"speech","text":"琥珀展览开幕","seconds":13.5,"publication":"\(token)"},
                                     {"kind":"ocr","text":"禁止分享的其他片段","seconds":54.25}]}
            """])
        photo = SourceEvidence(id: "still", sha: Library.hash("still"), label: "画面文字", text: "琥珀展览 A17")
        video = SourceEvidence(id: "clip", sha: Library.hash("clip"), label: "语音转写", text: "琥珀展览开幕",
                               publication: token, seconds: 13.5)
    }

    func withdraw() throws {
        try FileManager.default.removeItem(at: enabled)
        try FileManager.default.removeItem(at: publication)
        try photos.run("UPDATE timeline_media SET sha256='changed' WHERE id='still'")
    }
}
