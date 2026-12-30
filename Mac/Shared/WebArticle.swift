import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The index holds searchable Markdown and source links. The managed attachment is
/// a portable Markdown file with front matter and offline image definitions.
struct WebArticle: Codable, Sendable {
    static let imageLimit = 2_000
    static let definitionByteLimit = 12_000_000
    static let fileByteLimit = 16_000_000

    let type: String
    let author, published, site, description: String
    let count: Int
    let offline: Int
    var selector: String?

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
        // ImageIO can render a partial preview of a truncated download.
        switch format {
        case "image/png":
            guard bytes.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]) else { return false }
        case "image/jpeg":
            guard bytes.suffix(2).elementsEqual([255, 217]) else { return false }
        case "image/gif":
            guard bytes.last == 59 else { return false }
        case "image/webp":
            guard bytes.count > 12, bytes[4..<8].reversed().reduce(0, { $0 * 256 + Int($1) }) == bytes.count - 8
            else { return false }
        default: break
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 16]
        return CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) != nil
            && CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete
    }

    static func prepare(_ input: [String: Any], capture: inout Capture) throws -> Data {
        guard capture.kind == "page", !capture.text.isEmpty, capture.html.isEmpty,
              let images = input["images"] as? [[String:String]], images.count <= imageLimit else {
            throw LocalFailure("网页格式无效或图片太多，请重新预览。")
        }
        var sources = "", local = "", offline = 0
        var known = [String: String]()
        for (i, image) in images.enumerated() {
            let key = "pos-\(i+1)"
            let source = image["url"] ?? ""
            if !source.isEmpty {
                guard source.utf8.count <= 8192, !source.contains(where: { $0.isWhitespace || "<>".contains($0) }),
                      let url = URL(string: source), ["http","https"].contains(url.scheme),
                      url.host != nil, url.user == nil, url.password == nil else { throw LocalFailure("图片地址无效。") }
            }
            let ref = "\n[\(key)]: "
            sources += ref + (source.isEmpty ? "#\(key)" : "<\(source)>")
            if let data = image["data"] ?? known[source], raster(data), local.utf8.count + data.utf8.count < definitionByteLimit {
                if !source.isEmpty { known[source] = data }
                local += ref + data
                offline += 1
            } else if !source.isEmpty {
                local += ref + "<\(source)>"
            } else {
                throw LocalFailure("第 \(i+1) 张内嵌图片无法读取，请刷新原文后再试。")
            }
        }
        func field(_ key: String) -> String { String((input[key] as? String ?? "").prefix(512)) }
        var info = Self(type: "WebArticle", author: field("author"), published: field("published"),
                        site: field("site"), description: field("description"), count: images.count, offline: offline)
        if capture.id.hasPrefix("selection-"), !capture.anchor.isEmpty {
            let raw = Data(capture.anchor.utf8)
            guard raw.count <= 32 * 1024,
                  let quote = try? JSONDecoder().decode([String: String].self, from: raw),
                  quote["type"] == "TextQuoteSelector", quote["exact"]?.isEmpty == false else {
                throw LocalFailure("选区定位信息无效，请重新选择。")
            }
            info.selector = capture.anchor
        }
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
