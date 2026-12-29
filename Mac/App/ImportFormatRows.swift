import Foundation

extension ImportFormat {
    // UTF-8 separators are single bytes. Keep embedded newlines, doubled quotes and empty cells.
    func parseRows(_ input: String, tab: Bool) throws -> [ImportedRecord] {
        let delimiter: UInt8 = tab ? 9 : 44
        var records: [ImportedRecord] = [], header: [String] = [], row: [String] = []
        var field: [UInt8] = []
        var quoted = false, closed = false
        func finishField() throws {
            guard row.count < 128, field.count <= Self.maxBytes else { throw Self.tooLarge }
            row.append(String(decoding: field, as: UTF8.self).importTrim)
            field.removeAll(keepingCapacity: true)
            closed = false
        }
        func finishRow() throws {
            defer { row.removeAll(keepingCapacity: true) }
            guard row.contains(where: { !$0.isEmpty }) else { return }
            if header.isEmpty {
                guard row.count >= 2, row.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
                      Set(row.map { $0.lowercased() }).count == row.count else {
                    throw ImportFormatError("请提供至少两列不重复的列名。")
                }
                header = row
                return
            }
            guard row.count == header.count else { throw ImportFormatError("表格列数不一致，请检查引号和分隔符。") }
            guard records.count < Self.maxRecords else { throw Self.tooLarge }
            func column(_ names: [String]) -> String {
                for name in names {
                    if let index = header.firstIndex(where: { $0.lowercased() == name }), !row[index].isEmpty {
                        return row[index]
                    }
                }
                return ""
            }
            let time = column(["date", "time", "timestamp", "datetime", "日期", "时间", "发送时间", "日期时间"])
            let date = Self.date(time)
            if self == .sms {
                let body = column(["body", "text", "message", "正文", "内容", "短信内容"])
                let party = column(["address", "phone", "number", "contact", "号码", "手机号", "电话号码", "联系人"])
                let direction = column(["type", "direction", "类型", "方向"])
                guard !body.isEmpty, !party.isEmpty, date != nil else {
                    throw ImportFormatError("短信 CSV 每行需有号码、可识别的时间和正文。")
                }
                var lines = ["号码：\(party)", "时间：\(time)"]
                if !direction.isEmpty { lines.append("方向：\(direction)") }
                let key = [party, time, direction, body].joined(separator: "\u{0}")
                records.append(try record("短信 · " + party, (lines + [body]).joined(separator: "\n"), date: date, identity: key))
            } else {
                let title = column(["title", "name", "标题", "名称"])
                let lines = zip(header, row).map { "\($0)：\($1)" }
                // A field may contain newlines that resemble subsequent column labels.
                let key = (header + row).joined(separator: "\u{0}")
                records.append(try record(title.isEmpty ? row[0] : title, lines.joined(separator: "\n"), date: date, identity: key))
            }
        }
        for byte in input.utf8 {
            if quoted {
                if byte == 34 { quoted = false; closed = true } else { field.append(byte) }
            } else if byte == delimiter || byte == 10 {
                try finishField()
                if byte == 10 { try finishRow() }
            } else if byte == 34 {
                if closed { field.append(34); closed = false }
                else if !field.isEmpty { throw ImportFormatError() }
                quoted = true
            } else {
                guard !closed else { throw ImportFormatError() }
                field.append(byte)
            }
        }
        guard !quoted else { throw ImportFormatError("表格中的引号尚未闭合。") }
        if !field.isEmpty || !row.isEmpty || closed { try finishField(); try finishRow() }
        return records
    }

    func parseCaptions(_ input: String, name: String, web: Bool) throws -> [ImportedRecord] {
        let timing = try NSRegularExpression(pattern: #"^((?:\d{2,}:)?[0-5]\d:[0-5]\d[.,]\d{3})[ \t]+-->[ \t]+((?:\d{2,}:)?[0-5]\d:[0-5]\d[.,]\d{3})(?:[ \t]+.*)?$"#)
        var cues: [String] = [], block: [String] = []
        var bytes = 0, awaitingHeader = web
        func consume() throws {
            defer { block.removeAll(keepingCapacity: true) }
            guard let first = block.first else { return }
            if awaitingHeader {
                guard first == "WEBVTT" || first.hasPrefix("WEBVTT ") else { throw ImportFormatError() }
                awaitingHeader = false
                return
            }
            if web && (first == "NOTE" || first.hasPrefix("NOTE ") || first == "STYLE" || first == "REGION") { return }
            let index = first.contains("-->") ? 0 : 1
            guard block.count >= index + 2 else { throw ImportFormatError() }
            let line = block[index]
            guard let match = timing.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let start = Range(match.range(at: 1), in: line),
                  let end = Range(match.range(at: 2), in: line) else { throw ImportFormatError("字幕时间轴格式不完整。") }
            let text = ImportMarkup.plain(block.dropFirst(index + 1).joined(separator: "\n"))
            guard !text.isEmpty else { return }
            let cue = "\(line[start]) --> \(line[end])\n\(text)"
            bytes += cue.utf8.count
            guard bytes <= Self.maxBytes else { throw Self.tooLarge }
            cues.append(cue)
        }
        for line in input.split(separator: "\n", omittingEmptySubsequences: false) {
            let value = String(line).importTrim
            if value.isEmpty { try consume() }
            else {
                guard block.count < 1000 else { throw Self.tooLarge }
                block.append(value)
            }
        }
        try consume()
        let text = cues.joined(separator: "\n\n")
        return [try record(name, text, identity: text)]
    }

    func parseCards(_ input: String) throws -> [ImportedRecord] {
        let calendar = self == .calendar
        let target = calendar ? "VEVENT" : "VCARD"
        let fields = calendar ? ["SUMMARY", "DTSTART", "DTEND", "LOCATION", "DESCRIPTION", "RRULE", "RECURRENCE-ID"]
                              : ["FN", "N", "ORG", "TEL", "EMAIL", "ADR"]
        var stack: [String] = [], values: [String: [String]] = [:], records: [ImportedRecord] = []
        var start: Date?, pending = "", bytes = 0
        func consume(_ line: String) throws {
            guard !line.isEmpty else { return }
            guard let colon = line.firstIndex(of: ":") else { throw ImportFormatError() }
            let property = String(line[..<colon])
            guard property.utf8.count <= 4096 else { throw Self.tooLarge }
            let parts = property.components(separatedBy: ";")
            let key = parts[0].components(separatedBy: ".").last!.uppercased()
            let value = String(line[line.index(after: colon)...])
            if key == "BEGIN" {
                let name = value.uppercased()
                guard stack.count < 16, !name.isEmpty else { throw ImportFormatError() }
                if name == target {
                    guard stack == (calendar ? ["VCALENDAR"] : []) else { throw ImportFormatError() }
                    values = [:]; start = nil; bytes = 0
                }
                stack.append(name)
                return
            }
            if key == "END" {
                guard stack.popLast() == value.uppercased() else { throw ImportFormatError() }
                guard value.uppercased() == target else { return }
                guard records.count < Self.maxRecords else { throw Self.tooLarge }
                let title = values[calendar ? "SUMMARY" : "FN"]?.first ?? values["N"]?.first ?? values["ORG"]?.first ?? self.title
                let lines = fields.flatMap { field in (values[field] ?? []).map { "\(field): \($0)" } }
                let text = lines.joined(separator: "\n")
                let uid = values["UID"]?.first ?? ""
                let key: String?
                if uid.isEmpty { key = nil }
                else if uid.contains("@") || UUID(uuidString: uid.replacingOccurrences(of: "urn:uuid:", with: "")) != nil {
                    key = [uid, values["RECURRENCE-ID"]?.first ?? ""].joined(separator: "\u{0}")
                } else {
                    // A short local ID such as "1" is not globally unique across exports.
                    key = [uid, text].joined(separator: "\u{0}")
                }
                records.append(try record(title, text, date: start, identity: key))
                return
            }
            guard stack.last == target, fields.contains(key) || key == "UID", !value.isEmpty else { return }
            guard !property.uppercased().contains("ENCODING=") else {
                throw ImportFormatError("请重新导出为 UTF-8 文字格式。")
            }
            bytes += value.utf8.count
            guard bytes <= Self.maxBytes else { throw Self.tooLarge }
            if key == "DTSTART" {
                var tz = TimeZone.current
                if let parameter = parts.first(where: { $0.uppercased().hasPrefix("TZID=") }) {
                    let name = String(parameter.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    guard let zone = TimeZone(identifier: name) else { throw ImportFormatError("无法识别日程时区。") }
                    tz = zone
                }
                start = Self.date(value, zone: tz)
                guard start != nil else { throw ImportFormatError("无法识别日程日期。") }
            }
            let text = value.replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\,", with: ",")
                .replacingOccurrences(of: "\\;", with: ";").replacingOccurrences(of: "\\\\", with: "\\")
            let label = key == "DTSTART" || key == "DTEND" ? parts.first(where: { $0.uppercased().hasPrefix("TZID=") }) : nil
            values[key, default: []].append(text + (label.map { " (\($0))" } ?? ""))
        }
        for raw in input.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.first == " " || raw.first == "\t" { pending += raw.dropFirst() }
            else { try consume(pending); pending = String(raw) }
        }
        try consume(pending)
        guard stack.isEmpty else { throw ImportFormatError() }
        return records
    }
}
