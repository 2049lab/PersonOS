import Foundation

private extension PersonalHostClipSource {
    func items() throws -> [Item] {
        var result = [Item]()
        try scan { result += $0 }
        return result
    }
}

@main
enum PersonalHostClipCheck {
    static func require(_ ok: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        guard try ok() else { throw LocalFailure("Clip check failed on line \(line)") }
    }

    static func reject(_ body: () throws -> Void, line: UInt = #line) throws {
        do { try body() }
        catch { return }
        throw LocalFailure("Expected rejection on line \(line)")
    }

    static func main() throws {
        guard let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"], !home.isEmpty,
              !FileManager.default.fileExists(atPath: Library.database.path),
              !FileManager.default.fileExists(atPath: Library.kristal.path) else {
            throw LocalFailure("Run only in an empty isolated library.")
        }
        try reject { _ = try PersonalHostClipSource() }
        try require(!FileManager.default.fileExists(atPath: Library.database.path))
        let archive = try Archive()
        let connected = try PersonalHostClipSource()
        try require(try connected.revision.isEmpty && connected.items().isEmpty)
        let url = "https://sample.invalid/guide?q=apple"
        let page = Capture(id: "selection-article", kind: "page", url: url, title: "Example", text: "## Guide\n![][pos-1]",
                           source: "Example", note: "研究 #draft", tags: ["阅读"], created: 1750000000.125, updated: 1750000200)
        var article = page
        article.anchor = #"{"type":"TextQuoteSelector","exact":"Guide"}"#
        let pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let document = try WebArticle.prepare(["author":"A", "images":[["data":pixel]]], capture: &article)
        let saved = try archive.save(article, channel: "browser", image: document)
        let png = Data(base64Encoded: String(pixel.split(separator: ",")[1]))!
        let shot = Capture(id: "screenshot", kind: "screenshot", url: url, title: "Screenshot", text: "",
                           source: "Example", attachment: Library.hash(pixel) + ".png")
        let savedShot = try archive.save(shot, channel: "browser", image: png)
        let turns = [SessionTurn(role: "user", text: "Hello", at: nil),
                     SessionTurn(role: "assistant", text: "Hi\n\n我\nSame message", at: nil)]
        let chat = Capture(id: "chat", kind: "conversation", url: "https://chatgpt.com/c/fictional",
                           title: "Dialogue", text: AgentsView.transcript(turns, speaker: "ChatGPT"), source: "ChatGPT",
                           occurred: 1750000000, timeSource: "网页剪藏", turns: turns)
        try archive.save(chat, channel: "browser")
        for (id, channel) in [("manual", "manual"), ("visit-123", "browser"), ("clip-studio-old", "browser"),
                              ("thread-auto", "browser"), ("weread-auto", "browser"), ("bookmark-auto", "browser"),
                              ("video-clip-studio-old", "browser")] {
            var other = page
            other.id = id
            try archive.save(other, channel: channel)
        }
        try archive.remove("visit-123")
        try require(try PersonalHostClipSource().removals(since: 0).isEmpty)
        let source = try PersonalHostClipSource()
        let items = try source.items()
        try require(items.count == 3)
        func packet(_ id: String) throws -> PersonalHostClipPacket {
            try source.packet(for: items.first { $0.id == Library.hash(id) }!)
        }
        let original = try packet(article.id)
        let image = try packet(shot.id)
        let dialogue = try packet(chat.id)
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PersonalHostClipPacket.self, from: encoded)
        try decoded.validate()
        try require(original.digest == decoded.digest && original.id == decoded.id)
        let wire = String(decoding: encoded, as: UTF8.self)
        try require(!wire.contains("blobPath") && !wire.contains("itemID") && !wire.contains(article.id))
        func forged(_ change: (inout [String: Any]) -> Void) throws {
            var request = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            var clip = request["clip"] as! [String: Any]
            change(&clip)
            request["clip"] = clip
            let raw = try JSONSerialization.data(withJSONObject: request)
            let incoming = try JSONDecoder().decode(PersonalHostClipPacket.self, from: raw)
            try reject { _ = try archive.acceptClip(incoming, from: UUID()) }
        }
        try forged { $0["blobPath"] = "../fixture" }
        try forged { $0["itemVersion"] = 1 }
        try forged { $0["id"] = "unexpected" }
        try forged { $0["text"] = article.text.replacingOccurrences(of: "#pos-1", with: "<file:///forbidden>") }
        try archive.setEnabled("browser", false)
        try reject { _ = try packet(article.id) }
        try reject { _ = try archive.acceptClip(original, from: UUID()) }
        try archive.setEnabled("browser", true)

        let file = Library.url(savedShot.blobPath!, under: Library.kristal)!
        let backup = file.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: backup)
        try reject { _ = try packet(shot.id) }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)

        let device = UUID()
        var video = page
        video.id = "video-" + UUID().uuidString
        video.itemVersion = 1
        let moment = try PersonalHostClipPacket(video)
        try require(moment.hostID(for: device).hasPrefix("video-"))
        try require(try archive.acceptClip(moment, from: device))

        var simple = page
        simple.id = "page-without-images"
        simple.itemVersion = 1
        let textOnly = try WebArticle.prepare(["images":[[String: String]]()], capture: &simple)
        try require(try archive.acceptClip(PersonalHostClipPacket(simple, bytes: textOnly), from: device))
        var online = page
        online.id = "page-remote"
        online.itemVersion = 1
        let remote = try WebArticle.prepare(["images":[["url":"https://sample.invalid/photo"]]], capture: &online)
        try require(try archive.acceptClip(PersonalHostClipPacket(online, bytes: remote), from: device))
        try require(try archive.acceptClip(decoded, from: device))
        try reject { try source.check(items[0]) }
        try require(try !archive.acceptClip(original, from: device))
        try require(try archive.acceptClip(image, from: device))
        try require(try archive.acceptClip(dialogue, from: device))
        try require(try archive.acceptClip(original, from: UUID()))
        let hostID = original.hostID(for: device)
        let stored = try archive.get(hostID, browserOnly: true)!
        try require(stored.url == saved.url && stored.text == saved.text && stored.note == saved.note)
        try require(stored.tags == saved.tags && stored.anchor == saved.anchor && stored.title == saved.title)
        try require(stored.created == saved.created && stored.updated == saved.updated)
        try require(WebArticle.read(stored)?.offline == 1)
        try require(try Data(contentsOf: Library.url(stored.blobPath!, under: Library.kristal)!) == document)
        let received = try archive.get(image.hostID(for: device), browserOnly: true)!
        try require(try Data(contentsOf: Library.url(received.blobPath!, under: Library.kristal)!) == png)
        let messages = try archive.dialogue(dialogue.hostID(for: device))
        try require(messages.count == 2 && messages.last?.text == turns.last?.text)
        try require(try PersonalHostClipSource().items().count == 3)

        func annotate(_ id: String, _ note: String) throws {
            var value = try archive.get(id)!
            value.note = note
            value.updated += 10
            try archive.save(value, channel: "browser", annotation: true)
        }
        func revised() throws -> PersonalHostClipPacket {
            let current = try PersonalHostClipSource()
            return try current.packet(for: current.items().first { $0.id == original.id }!)
        }
        try annotate(article.id, "New source note")
        let update = try revised()
        try require(try archive.acceptClip(update, from: device))
        try require(try archive.get(hostID)?.note == "New source note")
        try reject { _ = try archive.acceptClip(original, from: device) }
        let stale = PersonalHostClipRemoval(id: original.id, video: false, through: original.version)
        try reject { _ = try archive.withdrawClip(stale, from: device) }
        try require(try !archive.withdrawClip(stale, from: UUID()))
        try require(try archive.get(hostID)?.note == "New source note")
        let current = PersonalHostClipRemoval(id: update.id, video: false, through: update.version)
        try annotate(hostID, "Keep this host edit")
        try reject { _ = try archive.withdrawClip(current, from: device) }
        try annotate(article.id, "Source changed again")
        let newer = try revised()
        try reject { _ = try archive.acceptClip(newer, from: device) }
        try require(try archive.get(hostID)?.note == "Keep this host edit")
        try archive.remove(hostID)
        try reject { _ = try archive.acceptClip(newer, from: device) }
        try require(try archive.get(hostID) == nil)

        try require(try !archive.withdrawClip(current, from: device))
        let withdrawal = PersonalHostClipRemoval(id: moment.id, video: true, through: moment.version)
        try archive.setEnabled("browser", false)
        try reject { _ = try archive.withdrawClip(withdrawal, from: device) }
        try archive.setEnabled("browser", true)
        try require(try archive.withdrawClip(withdrawal, from: device))
        try require(try !archive.withdrawClip(withdrawal, from: device))
        try require(try archive.get(moment.hostID(for: device)) == nil)
        try reject { _ = try archive.acceptClip(moment, from: device) }
        try reject { _ = try archive.withdrawClip(.init(id: "../invalid", video: false, through: 1), from: device) }
        let receivedFile = Library.url(received.blobPath!, under: Library.kristal)!
        try Data("broken".utf8).write(to: receivedFile)
        try reject { _ = try archive.acceptClip(image, from: device) }
        try png.write(to: receivedFile)
        try require(try !archive.acceptClip(image, from: device))

        func invalid(_ change: (inout Capture) -> Void, data: Data? = nil) throws {
            var value = page
            value.itemVersion = 1
            change(&value)
            try reject { try PersonalHostClipPacket(value, bytes: data).validate() }
        }
        try invalid { $0.url = "file:///forbidden" }
        try invalid { $0.url = "https://user:pass@example.invalid" }
        try invalid { $0.kind = "journal" }
        try invalid { $0.kind = "conversation" }
        try invalid { $0.updated = .infinity }
        try invalid { $0.text = String(repeating: "a", count: PersonalHostClipPacket.byteLimit) }
        try invalid({ $0.kind = "screenshot"; $0.attachment = "../image.png" }, data: png)
        try invalid({ $0.kind = "image"; $0.attachment = "image.png" }, data: Data("bad".utf8))
        try invalid({ $0.anchor = article.anchor; $0.attachment = "web.md" }, data: Data("bad".utf8))
        print("PASS  Browser-only clip transfer, offline originals, source policy, receipts, host edits and removal")
    }
}
