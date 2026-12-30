import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The index holds searchable Markdown and source links. The managed attachment is
/// a portable Markdown file with front matter and offline image definitions.
struct WebArticle: Codable, Sendable {
    let type: String
    let author, published, site, description: String
    let count, offline: Int

    static func read(_ entry: Capture) -> WebArticle? {
        guard entry.kind == "page", entry.attachment.hasSuffix(".md"),
              let info = try? JSONDecoder().decode(Self.self, from: Data(entry.anchor.utf8)),
              info.type == "WebArticle" else { return nil }
        return info
    }

    static func raster(_ uri: String) -> Bool {
        let parts = uri.split(separator: ",", maxSplits: 1)
        guard parts.count == 2, let mime = parts.first?.lowercased(),
              ["png","jpeg","jpg","gif","webp","avif"].contains(where: { mime == "data:image/\($0);base64" }),
              let bytes = Data(base64Encoded: String(parts[1])),
              let image = CGImageSourceCreateWithData(bytes as CFData, nil),
              let uti = CGImageSourceGetType(image) as String?,
              let format = UTType(uti)?.preferredMIMEType,
              mime == "data:\(format);base64" || (format == "image/jpeg" && mime == "data:image/jpg;base64"),
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 80_000_000 / height else { return false }
        return true
    }

    static func prepare(_ input: [String: Any], capture: inout Capture) throws -> Data {
        guard capture.kind == "page", !capture.text.isEmpty, capture.html.isEmpty,
              let images = input["images"] as? [[String:String]], images.count <= 2000 else {
            throw LocalFailure(String(localized: "网页格式无效或图片太多，请重新预览。"))
        }
        var sources = "", local = "", offline = 0
        var known = [String: String]()
        for (i, image) in images.enumerated() {
            let key = "pos-\(i+1)"
            let source = image["url"] ?? ""
            if !source.isEmpty {
                guard source.utf8.count <= 8192, !source.contains(where: { $0.isWhitespace || "<>".contains($0) }),
                      let url = URL(string: source), ["http","https"].contains(url.scheme),
                      url.host != nil, url.user == nil, url.password == nil else { throw LocalFailure(String(localized: "图片地址无效。")) }
            }
            let ref = "\n[\(key)]: "
            sources += ref + (source.isEmpty ? "#\(key)" : "<\(source)>")
            if let data = image["data"] ?? known[source], raster(data), local.utf8.count + data.utf8.count < 12_000_000 {
                if !source.isEmpty { known[source] = data }
                local += ref + data
                offline += 1
            } else if !source.isEmpty {
                local += ref + "<\(source)>"
            } else {
                throw LocalFailure(String(localized: "第 \(String(i + 1)) 张内嵌图片无法读取，请刷新原文后再试。"))
            }
        }
        func field(_ key: String) -> String { String((input[key] as? String ?? "").prefix(512)) }
        let info = Self(type: "WebArticle", author: field("author"), published: field("published"),
                        site: field("site"), description: field("description"), count: images.count, offline: offline)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        capture.anchor = String(decoding: try encoder.encode(info), as: UTF8.self)
        let created = Date(timeIntervalSince1970: capture.created).ISO8601Format()
        let fields = [("title", capture.title), ("source", capture.url), ("site", info.site), ("author", info.author),
                      ("published", info.published), ("created", created), ("description", info.description)]
        var document = "---\n"
        for (key, value) in fields where !value.isEmpty {
            document += key + ": " + String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
        }
        document += "---\n\n" + capture.text + "\n" + local + "\n"
        if !sources.isEmpty { capture.text += "\n" + sources }
        let name = capture.title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        capture.attachment = String((name.isEmpty ? "Article" : name).prefix(48)) + ".md"
        return Data(document.utf8)
    }

    static func body(_ document: String) -> String {
        guard document.hasPrefix("---\n"), let end = document.range(of: "\n---\n\n") else { return document }
        return String(document[end.upperBound...])
    }
}
