import AppKit
import Darwin
import Foundation

// The parent identifies the browser for the setup UI only. It never grants access.
func confirmBrowserConnection() {
    var path = [CChar](repeating: 0, count: Int(PROC_PIDPATHINFO_SIZE))
    guard proc_pidpath(getppid(), &path, UInt32(path.count)) > 0 else { return }
    var container = URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent()
    while container.path != "/" {
        if container.pathExtension == "app", let id = Bundle(url: container)?.bundleIdentifier,
           let browser = BrowserExtension.Browser.allCases.first(where: { $0.bundleIdentifier == id }) {
            try? browser.confirm(in: Library.support)
            return
        }
        container.deleteLastPathComponent()
    }
}

typealias Object = [String: Any]
func message(_ entry: Capture, limit: Int) -> Object {
    [
        "id": entry.id, "kind": entry.kind, "url": entry.url, "title": String(entry.title.prefix(512)),
        "text": String(decoding: entry.text.utf8.prefix(limit), as: UTF8.self),
        "note": String(entry.note.prefix(500)),
        "source": String(entry.source.prefix(80)), "tags": entry.tags, "created": entry.created,
        "updated": entry.updated,
        "createdAt": Int(entry.created * 1000), "updatedAt": Int(entry.updated * 1000),
    ]
}
func handle(_ req: Object, store: Archive) throws -> Object {
    func field(_ k: String) -> String { req[k] as? String ?? "" }
    let action = field("action")
    let id = field("id")
    guard (req["v"] as? Int) == 1 else { throw LocalFailure(String(localized: "版本不匹配")) }
    if action == "ping" { return ["ok": true, "version": "1", "enabled": try store.allowed("browser")] }
    guard try store.allowed("browser") else {
        try store.log("browser", "拒绝访问", "")
        throw LocalFailure(String(localized: "浏览器连接已暂停"))
    }
    switch action {
    case "save", "saveDialogue", "saveArticle":
        let kind = field("kind")
        guard ["conversation", "bookmark", "page", "highlight", "image", "screenshot", "note"].contains(kind),
            field("url").utf8.count < 8192, field("title").utf8.count < 8192,
            field("note").utf8.count < 200000, field("source").utf8.count < 256,
            !id.isEmpty, let url = URL(string: field("url")), let scheme = url.scheme?.lowercased(),
            ["https", "http"].contains(scheme), url.host != nil, url.user == nil, url.password == nil
        else { throw LocalFailure(String(localized: "仅支持保存标准网页")) }
        let tags = (req["tags"] as? [String] ?? []).prefix(20).map { String($0.prefix(60)) }
        let src = String(field("source").prefix(64))
        var capture = Capture(
            id: id, kind: kind, url: field("url"), title: field("title"), text: field("text"),
            source: src.isEmpty ? (url.host ?? "浏览器") : src, note: field("note"), tags: tags,
            anchor: field("anchor"), html: field("html"))
        if action == "saveDialogue" {
            let sites = ["chatgpt.com": "ChatGPT", "chat.openai.com": "ChatGPT",
                         "claude.ai": "Claude", "gemini.google.com": "Gemini"]
            guard kind == "conversation", scheme == "https", sites[url.host?.lowercased() ?? ""] == src,
                  let rows = req["turns"] as? [[String: String]], !rows.isEmpty,
                  field("image").isEmpty, field("html").isEmpty, field("text").isEmpty else {
                throw LocalFailure(String(localized: "无法识别对话来源。"))
            }
            let input = try rows.map { row -> SessionTurn in
                guard let role = row["role"], let text = row["text"], row.count == 2 else {
                    throw LocalFailure(String(localized: "无法识别说话人或对话正文。"))
                }
                return SessionTurn(role: role, text: text, at: nil)
            }
            let turns = try AgentsView.browser(input)
            capture.text = AgentsView.transcript(turns, speaker: src)
            capture.turns = turns
            capture.timeSource = "网页剪藏"
            capture.occurred = capture.created
            if AgentsView.filtered(capture.title) == nil { capture.title = src }
        } else if kind == "conversation" {
            throw LocalFailure(String(localized: "请在扩展管理页重新加载 PersonOS，再刷新对话页。"))
        }
        var image: Data?
        if action == "saveArticle" {
            guard let input = req["article"] as? Object, field("image").isEmpty else {
                throw LocalFailure(String(localized: "请重新预览网页。"))
            }
            if let original = try store.get(id, browserOnly: true) {
                guard original.kind == "page", original.attachment.isEmpty, original.url == capture.url,
                      original.updated == req["previousUpdate"] as? Double else {
                    throw LocalFailure(String(localized: "原件已经变化，请另存。"))
                }
                capture.created = original.created
                capture.itemVersion = original.itemVersion
                capture.tags = original.tags
                capture.note = original.note
            }
            image = try WebArticle.prepare(input, capture: &capture)
        } else if !field("image").isEmpty {
            let parts = field("image").split(separator: ",", maxSplits: 1)
            guard parts.count == 2,
                let ext = [
                    "data:image/png;base64": "png", "data:image/jpeg;base64": "jpg",
                    "data:image/webp;base64": "webp",
                ][String(parts[0])], let bytes = Data(base64Encoded: String(parts[1])),
                bytes.count <= 9 * 1024 * 1024, CGImageSourceCreateWithData(bytes as CFData, nil) != nil
            else { throw LocalFailure(String(localized: "图片无效或体积过大")) }
            let name = Library.hash(field("image")) + "." + ext
            image = bytes
            capture.attachment = name
        }
        try store.save(capture, channel: "browser", image: image)
        if ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
            DistributedNotificationCenter.default().postNotificationName(
                Library.bus, object: nil, userInfo: nil, deliverImmediately: true)
        }
        if let info = WebArticle.read(capture) {
            return ["ok": true, "id": id, "offline": info.offline]
        }
        return ["ok": true, "id": id]
    case "list":
        try store.refresh()
        let filter = field("url")
        let rows = try store.db.run(
            "SELECT " + Archive.summary + " FROM originals WHERE channel='browser' "
                + (filter.isEmpty ? "" : "AND url=? ") + "ORDER BY updated DESC LIMIT 50",
            filter.isEmpty ? [] : [filter])
        var items = [Object]()
        var budget = 900_000
        for row in rows {
            let item = message(Archive.decode(row), limit: 4000)
            budget -= try JSONSerialization.data(withJSONObject: item).count + 2
            if budget < 0 { break }
            items.append(item)
        }
        try store.log("browser", "读取剪藏列表", "")
        return ["ok": true, "items": items]
    case "get":
        guard let entry = try store.get(id, browserOnly: true) else { throw LocalFailure(String(localized: "没有找到这条剪藏")) }
        try store.log("browser", "读取剪藏", id)
        var item = message(entry, limit: 780000)
        if WebArticle.read(entry) != nil {
            item["article"] = try JSONSerialization.jsonObject(with: Data(entry.anchor.utf8))
            item["version"] = entry.itemVersion
        }
        return ["ok": true, "item": item]
    case "articleChunk":
        // Native replies are capped at 1 MB. Only expose the saved browser article,
        // never a client-supplied file path or a different version mid-transfer.
        guard let entry = try store.get(id, browserOnly: true), WebArticle.read(entry) != nil,
              let version = req["version"] as? Int, entry.itemVersion == version,
              let offset = req["offset"] as? Int, offset >= 0,
              let path = entry.blobPath, let url = Library.url(path, under: Library.kristal)
        else { throw LocalFailure(String(localized: "请重新打开这篇剪藏。")) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard offset < size, size <= 16_000_000 else { throw LocalFailure(String(localized: "请在 Mac 上查看长文。")) }
        try file.seek(toOffset: UInt64(offset))
        guard let bytes = try file.read(upToCount: 600_000), !bytes.isEmpty else {
            throw LocalFailure(String(localized: "图片读取不完整。"))
        }
        return ["ok": true, "data": bytes.base64EncodedString(), "more": offset + bytes.count < size]
    case "open":
        if !id.isEmpty, try store.get(id, browserOnly: true) == nil { throw LocalFailure(String(localized: "这条剪藏不存在")) }
        let url = URL(string: id.isEmpty ? "personos://timeline" : "personos://item?id=" + id)!
        return ["ok": NSWorkspace.shared.open(url)]
    default: throw LocalFailure(String(localized: "未知指令"))
    }
}
func readExactly(_ size: Int) throws -> Data? {
    var data = Data()
    while data.count < size {
        guard let piece = try FileHandle.standardInput.read(upToCount: size - data.count), !piece.isEmpty else {
            return nil
        }
        data += piece
    }
    return data
}
umask(0o077)
guard let origin = CommandLine.arguments.dropFirst().first, BrowserExtension.origins.contains(origin) else { exit(64) }
// A cold Mac launch can hold the index writer past SQLite's first busy timeout.
// Retry opening once, before dispatch. Never replay a save after dispatch.
var connectedArchive: Archive?
func browserArchive() throws -> Archive {
    if let connectedArchive { return connectedArchive }
    let store: Archive
    do { store = try Archive(browserOnly: true) }
    catch let failure as LocalFailure where failure.databaseBusy {
        store = try Archive(browserOnly: true)
    }
    connectedArchive = store
    return store
}
while let head = try readExactly(4) {
    let len = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    guard len > 0, len <= 12 * 1024 * 1024, let data = try readExactly(len) else { exit(65) }
    var result: Object
    do {
        guard let req = try JSONSerialization.jsonObject(with: data) as? Object else { throw LocalFailure(String(localized: "格式错误")) }
        result = try handle(req, store: browserArchive())
        if req["action"] as? String == "ping", result["enabled"] as? Bool == true {
            confirmBrowserConnection()
        }
    } catch { result = ["ok": false, "error": error.localizedDescription] }
    var body = try JSONSerialization.data(withJSONObject: result)
    if body.count > 1_000_000 {
        body = try JSONSerialization.data(withJSONObject: ["ok": false, "error": String(localized: "内容过大，请在 PersonOS 中查看")])
    }
    var size = UInt32(body.count)
    try FileHandle.standardOutput.write(contentsOf: Data(bytes: &size, count: 4) + body)
}
