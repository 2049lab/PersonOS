import Foundation

extension ImportFormat {
    func parseMail(_ data: Data, mbox: Bool) throws -> [ImportedRecord] {
        let source = try Self.utf8(data)
        if !mbox { return [try mailRecord(source)] }
        let envelope = try NSRegularExpression(pattern: #"(?m)^From \S+ [^\n]*\d{1,2}:\d{2}[^\n]*\n"#)
        let separators = envelope.matches(in: source, range: NSRange(source.startIndex..., in: source))
        guard !separators.isEmpty, separators.first?.range.location == 0 else { throw ImportFormatError() }
        guard separators.count <= Self.maxRecords else { throw Self.tooLarge }
        let archive = source as NSString
        return try separators.enumerated().map { index, marker in
            let start = NSMaxRange(marker.range)
            let end = index + 1 < separators.count ? separators[index+1].range.location : archive.length
            let body = archive.substring(with: NSRange(location: start, length: end - start))
            return try mailRecord(body.replacingOccurrences(of: #"(?m)^>(?=>*From )"#, with: "", options: .regularExpression))
        }
    }

    private func mailRecord(_ input: String) throws -> ImportedRecord {
        let mail = try MailPart(input)
        let fields = mail.headers
        guard fields["from"] != nil || fields["subject"] != nil || fields["message-id"] != nil else {
            throw ImportFormatError()
        }
        let title = try MailPart.decodeHeader(fields["subject"] ?? "邮件")
        var budget = 256
        guard let content = try mail.body(depth: 0, budget: &budget), !content.text.isEmpty else {
            throw ImportFormatError("邮件缺少可读取的文字正文，或仅包含附件。")
        }
        var lines: [String] = []
        for (key, label) in [("from", "发件人"), ("to", "收件人"), ("date", "时间")] {
            if let value = fields[key] { lines.append(label + "：" + (try MailPart.decodeHeader(value))) }
        }
        let stamp = fields["date"]?.components(separatedBy: " (").first ?? ""
        let identifier = fields["message-id"].flatMap { id in
            id.hasPrefix("<") && id.hasSuffix(">") && id.contains("@") ? id : nil
        }
        return try record(title, (lines + ["", content.text]).joined(separator: "\n"),
                          date: Self.date(stamp), identity: identifier)
    }
}

/// Only inline text parts. MIME filenames, HTML resources, attachments and nested messages are never opened.
private struct MailPart {
    let headers: [String: String]
    let payload: String

    init(_ source: String) throws {
        guard let split = source.range(of: "\n\n"), source[..<split.lowerBound].utf8.count <= 65_536 else {
            throw ImportFormatError("无法识别邮件头或邮件正文。")
        }
        var values: [String: String] = [:], key = ""
        for line in source[..<split.lowerBound].split(separator: "\n") {
            if line.first == " " || line.first == "\t" {
                guard !key.isEmpty else { throw ImportFormatError() }
                values[key, default: ""] += " " + String(line).importTrim
            } else {
                guard let colon = line.firstIndex(of: ":") else { throw ImportFormatError() }
                key = line[..<colon].lowercased()
                values[key] = String(line[line.index(after: colon)...]).importTrim
            }
        }
        headers = values
        payload = String(source[split.upperBound...])
    }

    private static func parameter(_ name: String, in value: String) -> String? {
        for part in value.split(separator: ";").dropFirst() {
            let parts = part.split(separator: "=", maxSplits: 1)
            if parts.count == 2, String(parts[0]).importTrim.lowercased() == name {
                return String(parts[1]).importTrim.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    func body(depth: Int, budget: inout Int) throws -> (text: String, html: Bool)? {
        budget -= 1
        guard depth <= 8, budget >= 0 else { throw ImportFormat.tooLarge }
        let type = headers["content-type"] ?? "text/plain"
        let mime = (type.components(separatedBy: ";").first ?? "").importTrim.lowercased()
        let disposition = (headers["content-disposition"] ?? "").lowercased()
        guard !disposition.hasPrefix("attachment"), !disposition.contains("filename"),
              Self.parameter("name", in: type) == nil else { return nil }
        if mime.hasPrefix("multipart/") {
            guard let boundary = Self.parameter("boundary", in: type), !boundary.isEmpty, boundary.utf8.count <= 70
            else { throw ImportFormatError() }
            let marker = "--" + boundary
            var active = false, closed = false, part = ""
            var bodies: [(text: String, html: Bool)] = []
            for line in payload.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.hasPrefix(marker) && (String(line).importTrim == marker || String(line).importTrim == marker + "--") {
                    if active, let parsed = try MailPart(part).body(depth: depth + 1, budget: &budget) {
                        bodies.append(parsed)
                    }
                    if String(line).importTrim == marker + "--" { closed = true; break }
                    active = true
                    part = ""
                } else if active {
                    part += line
                    part += "\n"
                }
            }
            guard closed else { throw ImportFormatError("邮件的多段正文不完整。") }
            if mime == "multipart/alternative" { return bodies.first(where: { !$0.html }) ?? bodies.first }
            return bodies.isEmpty ? nil : (bodies.map(\.text).joined(separator: "\n\n"), bodies.allSatisfy(\.html))
        }
        guard mime == "text/plain" || mime == "text/html" else { return nil }
        let encoding = (headers["content-transfer-encoding"] ?? "").lowercased()
        let charset = Self.parameter("charset", in: type) ?? "utf-8"
        let value = try Self.decode(payload, encoding: encoding, charset: charset)
        let text = mime == "text/html" ? ImportMarkup.plain(value) : value.importTrim
        return text.isEmpty ? nil : (text, mime == "text/html")
    }

    static func decodeHeader(_ input: String) throws -> String {
        let pattern = try NSRegularExpression(pattern: #"=\?([^?\s]+)\?([BbQq])\?([^?]+)\?="#)
        var text = "", start = input.startIndex
        for match in pattern.matches(in: input, range: NSRange(input.startIndex..., in: input)) {
            guard let all = Range(match.range, in: input), let charset = Range(match.range(at: 1), in: input),
                  let encoding = Range(match.range(at: 2), in: input), let value = Range(match.range(at: 3), in: input)
            else { throw ImportFormatError() }
            let gap = String(input[start..<all.lowerBound])
            if !gap.importTrim.isEmpty { text += gap }
            let quoted = input[encoding].lowercased() == "q"
            let part = quoted ? String(input[value]).replacingOccurrences(of: "_", with: " ") : String(input[value])
            text += try decode(part, encoding: quoted ? "quoted-printable" : "base64", charset: String(input[charset]))
            start = all.upperBound
        }
        return text + input[start...]
    }

    private static func decode(_ value: String, encoding: String, charset: String) throws -> String {
        let bytes: Data
        switch encoding {
        case "", "7bit", "8bit":
            guard ["utf-8", "utf8", "us-ascii", "ascii"].contains(charset.lowercased()) || value.utf8.allSatisfy({ $0 < 128 })
            else { throw ImportFormatError("请将原始邮件转为 UTF-8 后导入。") }
            return value
        case "base64":
            guard let data = Data(base64Encoded: value.filter { !$0.isWhitespace }) else { throw ImportFormatError() }
            bytes = data
        case "quoted-printable":
            var data = Data()
            let raw = Array(value.utf8)
            var i = 0
            while i < raw.count {
                if raw[i] == 61 {
                    if i + 1 < raw.count, raw[i+1] == 10 { i += 2; continue }
                    guard i + 2 < raw.count,
                          let byte = UInt8(String(decoding: raw[(i+1)...(i+2)], as: UTF8.self), radix: 16)
                    else { throw ImportFormatError() }
                    data.append(byte)
                    i += 3
                } else { data.append(raw[i]); i += 1 }
            }
            bytes = data
        default: throw ImportFormatError("不支持这封邮件的传输编码。")
        }
        let charsets: [String: String.Encoding] = ["utf-8": .utf8, "utf8": .utf8, "us-ascii": .ascii, "ascii": .ascii,
                                                   "iso-8859-1": .isoLatin1, "windows-1252": .windowsCP1252]
        guard let charset = charsets[charset.lowercased()], let text = String(data: bytes, encoding: charset),
              !text.utf8.contains(0) else { throw ImportFormatError("无法解码邮件，请重新导出为 UTF-8。") }
        return text
    }
}
