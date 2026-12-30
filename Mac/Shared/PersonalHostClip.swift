import CryptoKit
import Foundation

/// The source identity is opaque. No local file, SDK reference, database ID or
/// path is part of a clip. Attachments are transferred as bounded original bytes.
struct PersonalHostClipPacket: Codable, Sendable {
    static let byteLimit = 8 * 1024 * 1024
    // Native readers recognize video moments by ID, even when offline.
    private static let prefix = "clip-studio-"
    let video: Bool
    private static let invalid = LocalFailure(String(localized: "浏览器剪藏格式无效或体积过大。"))
    private let clip: Capture
    fileprivate let bytes: Data?
    let version: Int
    var id: String { clip.id }

    init(_ row: Capture, bytes: Data? = nil) throws {
        guard let version = row.itemVersion, Self.eligible(row) else { throw Self.invalid }
        self.version = version
        video = row.kind == "page" && row.id.hasPrefix("video-")
        self.bytes = bytes
        clip = Capture(id: Library.hash(row.id), kind: row.kind, url: row.url, title: row.title, text: row.text,
                       source: row.source, note: row.note, tags: row.tags, anchor: row.anchor, html: row.html,
                       attachment: row.attachment, created: row.created, updated: row.updated, occurred: row.occurred,
                       timeSource: row.timeSource, duration: row.duration, turns: row.turns)
        try validate()
    }

    static func isImport(_ id: String) -> Bool {
        id.hasPrefix(prefix) || id.hasPrefix("video-" + prefix)
    }

    // Only manual saves. Earlier extensions also recorded reading progress.
    // Never relay another device's imports or an automatic browser subscription.
    static func eligible(_ row: Capture) -> Bool {
        eligible(id: row.id, source: row.source)
    }

    static func eligible(id: String, source: String) -> Bool {
        !isImport(id) && !["visit-", "thread-", "bookmark-", "weread-"].contains(where: id.hasPrefix)
            && !["浏览器访问", "浏览器书签"].contains(source)
    }

    func hostID(for device: UUID) -> String {
        Self.hostID(id, video: video, for: device)
    }

    fileprivate static func hostID(_ id: String, video: Bool, for device: UUID) -> String {
        (video ? "video-" : "") + prefix + Library.hash(device.uuidString + "/" + id)
    }

    private func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    var digest: String {
        guard let data = try? encoded() else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func validate() throws {
        let c = clip
        let time = 0.0...253402300799.0
        guard version > 0, !video || c.kind == "page", id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil, Self.eligible(c),
              c.blobPath == nil, c.mimeType == nil, c.itemID == nil, c.itemVersion == nil, c.userTimes == nil,
              ["bookmark", "page", "highlight", "image", "screenshot", "note", "conversation"].contains(c.kind),
              c.url.utf8.count < 8192, let url = URL(string: c.url), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              c.title.utf8.count < 8192, c.source.utf8.count < 256, c.note.utf8.count < 200000,
              c.tags.count <= 256, c.tags.allSatisfy({ $0.utf16.count <= 256 && !$0.utf8.contains(0) }),
              [c.url, c.title, c.source, c.note, c.text, c.anchor, c.html, c.timeSource ?? ""].allSatisfy({ !$0.utf8.contains(0) }),
              time.contains(c.created), time.contains(c.updated), time.contains(c.occurred ?? 0),
              time.contains(c.duration ?? 0), (bytes?.count ?? 0) <= Self.byteLimit,
              try encoded().count <= Self.byteLimit else { throw Self.invalid }
        if c.kind == "conversation" {
            let sites = ["chatgpt.com": "ChatGPT", "chat.openai.com": "ChatGPT",
                         "claude.ai": "Claude", "gemini.google.com": "Gemini"]
            guard scheme == "https", sites[host.lowercased()] == c.source, c.html.isEmpty,
                  let turns = c.turns, (1...50000).contains(turns.count),
                  turns.allSatisfy({ ["user", "assistant"].contains($0.role) && $0.at == nil
                      && $0.imageCount == nil && $0.images == nil && AgentsView.filtered($0.text) == $0.text }),
                  AgentsView.transcript(turns, speaker: c.source) == c.text else { throw Self.invalid }
        } else if c.turns != nil { throw Self.invalid }
        try validateAttachment()
    }

    private func validateAttachment() throws {
        let name = clip.attachment
        guard let bytes else {
            guard name.isEmpty, !["screenshot", "image"].contains(clip.kind) else { throw Self.invalid }
            return
        }
        guard !bytes.isEmpty, !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil
        else { throw Self.invalid }
        if let article = WebArticle.read(clip) {
            guard clip.html.isEmpty, (0...2_000).contains(article.count),
                  (0...article.count).contains(article.offline),
                  let file = String(data: bytes, encoding: .utf8), !file.utf8.contains(0),
                  file.hasPrefix("---\n"), file.contains("\n---\n\n") else { throw Self.invalid }
            if let anchor = try JSONSerialization.jsonObject(with: Data(clip.anchor.utf8)) as? [String: Any],
               let selector = anchor["selector"] as? String {
                let raw = Data(selector.utf8)
                guard raw.count <= 32 * 1024,
                      let quote = try? JSONDecoder().decode([String: String].self, from: raw),
                      quote["type"] == "TextQuoteSelector", quote["exact"]?.isEmpty == false else { throw Self.invalid }
            }
            try validateArticle(article, body: WebArticle.body(file))
        } else {
            let ext = (name as NSString).pathExtension
            guard ["image", "screenshot"].contains(clip.kind),
                  let mime = ["png": "png", "jpg": "jpeg", "jpeg": "jpeg", "webp": "webp"][ext],
                  WebArticle.raster("data:image/\(mime);base64," + bytes.base64EncodedString()) else { throw Self.invalid }
        }
    }

    // The article body must match the indexed text. Only the trailing image
    // definitions can differ, and only by replacing a source with a raster.
    private func validateArticle(_ article: WebArticle, body: String) throws {
        var source = Data(clip.text.utf8), file = Data(body.utf8), offline = 0
        guard file.popLast() == 10 else { throw Self.invalid }
        for index in (0..<article.count).reversed() {
            let key = Data("[pos-\(index + 1)]: ".utf8)
            guard let a = source.lastIndex(of: 10), let b = file.lastIndex(of: 10),
                  source[(a + 1)...].starts(with: key), file[(b + 1)...].starts(with: key) else { throw Self.invalid }
            let link = source[(a + 1 + key.count)...], value = file[(b + 1 + key.count)...]
            let inline = link.elementsEqual("#pos-\(index + 1)".utf8)
            if !inline {
                let address = String(decoding: link.dropFirst().dropLast(), as: UTF8.self)
                guard link.first == 60, link.last == 62, address.utf8.count <= 8192,
                      !address.contains(where: { $0.isWhitespace || "<>".contains($0) }),
                      let url = URL(string: address), ["https", "http"].contains(url.scheme),
                      url.host != nil, url.user == nil, url.password == nil else { throw Self.invalid }
            }
            if value.starts(with: "data:image/".utf8) {
                guard WebArticle.raster(String(decoding: value, as: UTF8.self)) else { throw Self.invalid }
                offline += 1
            } else if inline || link != value { throw Self.invalid }
            source = source[..<a]
            file = file[..<b]
        }
        if article.count == 0 { source.append(10) }
        guard offline == article.offline, file == source else { throw Self.invalid }
    }

    fileprivate func checkReadback(_ saved: Capture) throws {
        guard saved.url == clip.url, saved.text == clip.text, saved.note == clip.note,
              saved.attachment == clip.attachment else { throw Self.invalid }
        if let bytes {
            guard let path = saved.blobPath, try PersonalHostClipSource.readBlob(path) == bytes else { throw Self.invalid }
        } else if saved.blobPath?.isEmpty == false { throw Self.invalid }
    }

    fileprivate func original(for device: UUID) -> Capture {
        var value = clip
        value.id = hostID(for: device)
        return value
    }
}

extension Archive {
    /// The mark is committed with the read-back host version. A local edit
    /// invalidates that version. A removal leaves a durable restore policy.
    func acceptClip(_ packet: PersonalHostClipPacket, from device: UUID) throws -> Bool {
        try packet.validate()
        var value = packet.original(for: device)
        guard try allowed("browser"), try allowed("restore:" + value.id) else { throw LocalFailure(String(localized: "剪藏导入已暂停。")) }
        let digest = packet.digest
        let existing = try get(value.id)
        let row = try db.run("SELECT digest FROM import_marks WHERE item=?", [value.id]).first
        if let old = existing {
            let parts = (row?["digest"] ?? "").split(separator: ":")
            guard parts.count == 3, let previous = Int(parts[0]), let version = Int(parts[1]),
                  old.itemVersion == version, old.url == value.url else {
                throw LocalFailure(String(localized: "主机剪藏已经修改，保留主机版本。"))
            }
            if previous == packet.version && parts[2] == digest {
                try packet.checkReadback(old)
                return false
            }
            guard previous < packet.version else { throw LocalFailure(String(localized: "剪藏版本冲突，保留主机版本。")) }
            value.itemVersion = version
        } else if row != nil {
            throw LocalFailure(String(localized: "主机剪藏已移除。"))
        }
        let mark = ImportMark(digest: digest, batch: nil, clipVersion: packet.version)
        let saved = try save(value, channel: "browser", image: packet.bytes, imported: mark)
        try packet.checkReadback(saved)
        try log("access", "Mac 同步剪藏 · " + device.uuidString, value.id)
        return true
    }
}

/// A paired device can withdraw only its own unedited copy, up through
/// the last version it attempted. No host ID or arbitrary path is accepted.
struct PersonalHostClipRemoval: Codable, Sendable {
    let id: String
    let video: Bool
    let through: Int
    var digest: String { Library.hash("withdraw/v1/\(id)/\(video)/\(through)") }
}

extension Archive {
    func recordClipRemoval(_ id: String) throws {
        try db.run("CREATE TABLE IF NOT EXISTS clip_removals(item TEXT PRIMARY KEY, removed REAL NOT NULL)")
        try db.run("INSERT OR REPLACE INTO clip_removals VALUES(?,?)",
                   [Library.hash(id), String(Date().timeIntervalSince1970)])
    }

    func withdrawClip(_ request: PersonalHostClipRemoval, from device: UUID) throws -> Bool {
        guard request.id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil, request.through > 0,
              try allowed("browser") else { throw LocalFailure(String(localized: "无法撤回剪藏。")) }
        let target = PersonalHostClipPacket.hostID(request.id, video: request.video, for: device)
        guard let old = try get(target, browserOnly: true) else {
            // The original upload may still be in flight after a lost reply.
            try db.write {
                guard try allowed("browser"),
                      try db.run("SELECT 1 FROM import_marks WHERE item=?", [target]).isEmpty else {
                    throw LocalFailure(String(localized: "主机剪藏已变化，请重试。"))
                }
                try db.run("INSERT OR REPLACE INTO policy VALUES(?, 'off')", ["restore:" + target])
            }
            return false
        }
        guard let mark = try db.run("SELECT digest FROM import_marks WHERE item=?", [target]).first?["digest"] else {
            throw LocalFailure(String(localized: "主机剪藏已修改，保留主机版本。"))
        }
        let parts = mark.split(separator: ":")
        guard parts.count == 3, let previous = Int(parts[0]), previous <= request.through,
              let version = Int(parts[1]), old.itemVersion == version else {
            throw LocalFailure(String(localized: "主机剪藏已修改，保留主机版本。"))
        }
        try remove(target, expectedClipMark: mark)
        try log("access", "Mac 撤回剪藏 · " + device.uuidString, target)
        return true
    }
}
