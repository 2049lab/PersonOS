import Foundation

private let changed = LocalFailure("原件已经变化，请重新打开这篇剪藏。")

private func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number as? Int
}

private func attachment(_ entry: Capture) throws -> Data {
    guard let path = entry.blobPath, let url = Library.url(path, under: Library.kristal) else { throw changed }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    guard let data = try file.read(upToCount: WebArticle.fileByteLimit + 1), data.count <= WebArticle.fileByteLimit else { throw changed }
    return data
}

// Read exactly the generated definitions from the end. Matching Markdown in
// code examples or the body is never a target for an image replacement.
private func definition(_ index: Int, in bytes: inout Data) throws -> Data {
    let prefix = Data("[pos-\(index + 1)]: ".utf8)
    guard let split = bytes.lastIndex(of: 10), bytes[(split + 1)...].starts(with: prefix) else { throw changed }
    let value = bytes[(split + 1 + prefix.count)...]
    bytes = bytes[..<split]
    return value
}

private func repaired(_ document: Data, entry: Capture, info: WebArticle, images: [Int: String]) throws -> Data {
    var source = Data(entry.text.utf8)
    var file = document
    guard file.popLast() == 10 else { throw changed }
    var definitions = [Data](), offline = 0, size = 0
    for index in (0..<info.count).reversed() {
        let original = try definition(index, in: &source)
        var value = try definition(index, in: &file)
        if value.starts(with: "data:image/".utf8) {
            guard images[index] == nil else { throw LocalFailure("这张图片已保存到本机。") }
            offline += 1
        } else {
            guard value == original, value.first == UInt8(ascii: "<"), value.last == UInt8(ascii: ">") else {
                throw changed
            }
            if let data = images[index] {
                let address = String(decoding: original.dropFirst().dropLast(), as: UTF8.self)
                guard let url = URL(string: address), url.scheme == "https", url.host != nil,
                      url.user == nil, url.password == nil else { throw LocalFailure("只能补存 HTTPS 图片。") }
                value = Data(data.utf8)
            }
        }
        var line = Data("\n[pos-\(index + 1)]: ".utf8)
        size += line.count + value.count
        guard size <= WebArticle.definitionByteLimit else { throw LocalFailure("图片总大小超出离线保存上限。") }
        line.append(value)
        definitions.append(line)
    }
    guard offline == info.offline, file.starts(with: "---\n".utf8),
          let header = file.range(of: Data("\n---\n\n".utf8)), file[header.upperBound...] == source else {
        throw changed
    }
    for line in definitions.reversed() { file.append(line) }
    file.append(10)
    guard file.count <= WebArticle.fileByteLimit else { throw LocalFailure("文章过大，无法补存图片。") }
    return file
}

func repairArticle(_ request: Object, id: String, store: Archive) throws -> Int {
    guard let version = integer(request["version"]), let entry = try store.get(id, browserOnly: true),
          entry.itemVersion == version, let info = WebArticle.read(entry), (1...WebArticle.imageLimit).contains(info.count),
          let updates = request["images"] as? [Object], !updates.isEmpty, updates.count <= info.count else {
        throw changed
    }
    var images = [Int: String]()
    for update in updates {
        guard let index = integer(update["index"]), (0..<info.count).contains(index),
              images[index] == nil, let data = update["data"] as? String, WebArticle.raster(data) else {
            throw LocalFailure("图片编号重复或图片无效，请重新获取。")
        }
        images[index] = data
    }
    let bytes = try repaired(attachment(entry), entry: entry, info: info, images: images)
    var edited = entry
    // Leave metadata written by other versions of the app intact.
    guard var metadata = try JSONSerialization.jsonObject(with: Data(entry.anchor.utf8)) as? Object else {
        throw changed
    }
    let offline = info.offline + images.count
    metadata["offline"] = offline
    let anchor = try JSONSerialization.data(withJSONObject: metadata, options: .withoutEscapingSlashes)
    edited.anchor = String(decoding: anchor, as: UTF8.self)
    edited.updated = Date().timeIntervalSince1970
    // Archive.save checks both the item version and the archive revision at write time.
    let saved = try store.save(edited, channel: "browser", image: bytes)
    guard saved.itemID == entry.itemID, saved.itemVersion == version + 1, saved.anchor == edited.anchor,
          saved.note == entry.note, saved.tags == entry.tags, saved.text == entry.text,
          try attachment(saved) == bytes else { throw changed }
    return offline
}
