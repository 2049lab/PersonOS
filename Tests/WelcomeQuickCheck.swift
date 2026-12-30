import AppKit
import CryptoKit
import ImageIO

@MainActor private final class WelcomeDevice: DeviceSecurity {
    func inspect() async -> FingerprintState { .ready }
    func verify(in window: NSWindow?) async throws -> Bool { true }
    func cancel() {}
}

/// No desktop window or system authentication. Only an empty synthetic library
/// beside this executable can receive the fixture notes.
@main @MainActor enum WelcomeQuickCheck {
    static func rejected(_ action: () async throws -> [String: Any]) async throws {
        do {
            _ = try await action()
            fatalError("Unexpected welcome action")
        } catch is LocalFailure {} catch is CancellationError {}
    }

    static func imageFixture(_ model: PersonModel) async throws {
        let media = Library.media
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let photo = media.appendingPathComponent("海岸相片.jpg")
        let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.7, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        let target = CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(target, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(target))
        let bytes = try Data(contentsOf: photo)
        let attachment = Library.support.appendingPathComponent("附件.jpg")
        try bytes.write(to: attachment)
        _ = try await model.local.save("图片附件测试", file: attachment, syncJournal: false)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let db = try SQL(Library.imported)
        try db.run("""
            CREATE TABLE timeline_media(id TEXT PRIMARY KEY,kind TEXT,local_time TEXT,path TEXT,
                live_path TEXT,width INTEGER,height INTEGER,duration_ms INTEGER,sha256 TEXT)
            """)
        func add(_ id: String, _ path: String, _ sha: String = "") throws {
            try db.run("INSERT INTO timeline_media VALUES(?,'photo','2024-01-02T11:12:00',?,'',640,480,0,?)",
                       [id, path, sha])
        }
        try add("p", photo.lastPathComponent, hash)
        let link = media.appendingPathComponent("软链接.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: photo)
        try add("link", link.lastPathComponent)
        let external = Library.support.appendingPathComponent("越界图片.jpg")
        try bytes.write(to: external)
        try add("outside", "../越界图片.jpg")
        let alias = media.appendingPathComponent("硬链接.jpg")
        try FileManager.default.linkItem(at: external, to: alias)
        try add("alias", alias.lastPathComponent)
        let huge = media.appendingPathComponent("过大图片.jpg")
        try bytes.write(to: huge)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: 100 * 1024 * 1024)
        try handle.close()
        try add("huge", huge.lastPathComponent)
        try bytes.write(to: media.appendingPathComponent("不符图片.jpg"))
        try add("mismatch", "不符图片.jpg", String(repeating: "a", count: 64))
    }

    static func checkImages(_ quick: WelcomeQuick, _ library: Archive) async throws {
        func rows(_ text: String) async throws -> [[String: String]] {
            let reply = try await quick.handle(["act": "search", "text": text])
            return reply["rows"] as! [[String: String]]
        }
        for query in ["海岸相片", "图片附件测试"] {
            let image = try await rows(query)
            guard let match = image.first, match["kind"] == "image", let uri = match["thumbnail"],
                  uri.hasPrefix("data:image/jpeg;base64,"), let bytes = Data(base64Encoded: String(uri.dropFirst(23))),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(source) as String? == "public.jpeg",
                  let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  max(cg.width, cg.height) <= 128 else { fatalError("Missing or invalid thumbnail for \(query)") }
        }
        for query in ["软链接", "硬链接", "越界图片", "过大图片", "不符图片"] {
            let results = try await rows(query)
            precondition(!results.isEmpty && results.allSatisfy { $0["thumbnail"] == nil })
        }
        try library.db.run("INSERT INTO media_edits VALUES('p','','',1)")
        let hidden = try await rows("海岸相片")
        precondition(!hidden.contains { $0["title"] == "海岸相片.jpg" })
        try library.db.run("DELETE FROM media_edits WHERE media_id='p'")
        try library.setEnabled("media", false)
        let revoked = try await rows("海岸相片")
        precondition(!revoked.contains { $0["title"] == "海岸相片.jpg" })
    }

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil &&
                     Library.support.standardizedFileURL.path == root.appendingPathComponent("library").path &&
                     Library.media.path == Library.support.appendingPathComponent("Media").path &&
                     Library.kristal.path == Library.support.appendingPathComponent(".kristal").path)
        precondition(!FileManager.default.fileExists(atPath: Library.support.path))
        let fixture = root.appendingPathComponent("store-" + UUID().uuidString)
        let link = fixture.appendingPathExtension("alias")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: fixture)
        }
        precondition(Library.welcomeStoreFile(fixture))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture)
        precondition(!Library.welcomeStoreFile(link))
        try Data().write(to: fixture)
        precondition(!Library.welcomeStoreFile(link) && Library.welcomeStoreFile(fixture))
        let suite = "WelcomeQuickCheck." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let timeout = AutoLock(defaults: prefs, now: { 42 }, idleTime: { 0 })
        let lock = AppLock(device: WelcomeDevice(), timeout: timeout, consoleUnlocked: { true })
        let model = PersonModel()
        model.page = .memory
        model.appLock = lock
        model.setupStage = .welcome
        let quick = WelcomeQuick(model: model)
        let save = ["act": "save", "text": "不可写入的内容"]
        let search = ["act": "search", "text": "湖畔"]
        try await rejected { try await quick.handle(save) }
        try await rejected { try await quick.handle(search) }
        lock.canReveal = { true }
        lock.unlock()
        for _ in 0..<100 where !lock.unlocked { try await Task.sleep(for: .milliseconds(10)) }
        precondition(model.canPresent)
        let revision = model.revision
        try await rejected { try await quick.handle(save) }
        try await rejected { try await quick.handle(["act": "save", "text": "  "]) }
        try await rejected { try await quick.handle(["act": "erase", "text": "x"]) }
        try await rejected { try await quick.handle(["act": "search", "text": 1]) }
        try await rejected { try await quick.handle(["act": "search", "text": String(repeating: "x", count: 201)]) }
        let empty = try await quick.handle(["act": "search", "text": " "])
        precondition(empty["count"] as? Int == 0 && empty["items"] as? [String] == [] && empty["more"] as? Bool == false)
        precondition((empty["rows"] as? [[String: String]])?.isEmpty == true)

        // Set up all content outside the read-only welcome API.
        _ = try await model.local.save("湖畔散步 🦆", file: nil, syncJournal: false)
        let outside = try await model.local.save("归还图书馆的书", file: nil, syncJournal: false)
        for i in 1...6 {
            _ = try await model.local.save("骑行路线 \(i)", file: nil, syncJournal: false)
        }
        try await imageFixture(model)
        let library = try Archive()
        let snapshot = "SELECT id,version,body FROM originals ORDER BY id"
        let before = try library.db.run(snapshot).map(\.values)
        precondition(before.count == 9)
        try await rejected { try await quick.handle(save) }
        let blank = try await quick.handle(["act": "search", "text": ""])
        precondition(blank["count"] as? Int == 0 && blank["items"] as? [String] == [])
        let result = try await quick.handle(search)
        precondition((result["items"] as? [String])?.first == "湖畔散步 🦆")
        let note = (result["rows"] as? [[String: String]])?.first
        precondition(note?["kind"] == "note" && note?["title"] == "湖畔散步 🦆" && note?["thumbnail"] == nil)
        try await checkImages(quick, library)
        let books = try await quick.handle(["act": "search", "text": "图书馆"])
        precondition((books["items"] as? [String])?.first?.contains("图书馆") == true)
        try library.db.run("INSERT OR REPLACE INTO policy VALUES(?,'off')", ["restore:" + outside.id])
        let hidden = try await quick.handle(["act": "search", "text": "图书馆"])
        precondition((hidden["items"] as? [String])?.contains { $0.contains("图书馆") } == false)
        let limited = try await quick.handle(["act": "search", "text": "骑行路线"])
        precondition(limited["count"] as? Int == 5 && limited["more"] as? Bool == true)
        precondition((limited["items"] as? [String])?.count == 5)
        let inFlight = Task { try await quick.handle(search) }
        try await Task.sleep(for: .milliseconds(10))
        model.setupStage = nil
        try await rejected { try await inFlight.value }
        try await rejected { try await quick.handle(search) }
        try await rejected { try await quick.handle(save) }
        model.setupStage = .welcome
        let imageQuery = Task { try await quick.handle(["act": "search", "text": "图片附件测试"]) }
        try await Task.sleep(for: .milliseconds(10))
        lock.lock()
        try await rejected { try await imageQuery.value }
        try await rejected { try await quick.handle(search) }
        try library.refresh()
        let after = try library.db.run(snapshot).map(\.values)
        let paired = try library.db.run("SELECT 1 FROM paired_journals")
        precondition(before == after && paired.isEmpty && model.revision == revision)
        model.suspendReads()
        print("PASS read-only welcome search, verified image previews, unchanged originals, lock and setup boundaries")
    }
}
