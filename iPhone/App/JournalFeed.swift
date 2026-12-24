import Foundation

/// A bounded, display-only interpretation of the chat.im excerpt produced by story_sources.py.
/// Only use names supplied by the originating group. A chat title never identifies a speaker.
struct JournalConversation {
    struct Message: Identifiable {
        let id: Int
        let sent: Date
        let mine: Bool
        let speaker: String?
        var text: String
    }

    /// Display placeholders as media labels. The source transcript is kept separately.
    struct Line: Identifiable {
        let id: Int
        let mine: Bool
        let speaker: String?
        var displayName: String
        var text: String
        var images = 0
        var attachmentSymbol: String?
        var hidden = false
        var symbol: String? { hidden ? "lock" : attachmentSymbol }
        var isProse: Bool { symbol == nil }
        private static let attachments = [
            "[图片]": ("photo", "图片"), "[sticker]": ("face.smiling", "表情"), "[表情]": ("face.smiling", "表情"),
            "[文件]": ("doc", "文件"), "[视频]": ("video", "视频"), "[语音]": ("waveform", "语音"),
            "[卡片]": ("rectangle.on.rectangle", "卡片")
        ]

        init(_ message: Message) {
            id = message.id
            mine = message.mine
            speaker = message.speaker
            let original = message.mine ? "我" : message.speaker ?? ""
            displayName = original.replacing(/^([^（(]+?)\s*[（(][^()（）]+[）)]$/, with: { String($0.1) })
            let body = message.text.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            if let attachment = Self.attachments[body] {
                images = body == "[图片]" ? 1 : 0
                (attachmentSymbol, text) = attachment
            } else if body.contains(/(?i:验证码|校验码|动态口令|verification code|one[ -]time (?:code|passcode)|\botp\b)/)
                        && body.contains(/[0-9]{4,}/) {
                hidden = true
                text = "验证码消息已隐藏"
            } else {
                text = body
            }
        }

        static func compact(_ messages: [Message]) -> [Self] {
            var lines = [Self]()
            for (index, message) in messages.enumerated() {
                let line = Line(message)
                if line.images > 0, let last = lines.last, last.images > 0,
                   last.speaker == line.speaker, last.mine == line.mine,
                   abs(message.sent.timeIntervalSince(messages[index - 1].sent)) < 600,
                   Calendar.current.isDate(message.sent, inSameDayAs: messages[index - 1].sent) {
                    let count = last.images + 1
                    lines[lines.count - 1].images = count
                    lines[lines.count - 1].text = "\(count) 张图片"
                } else {
                    lines.append(line)
                }
            }
            let byName = Dictionary(grouping: lines, by: \.displayName)
            for (name, group) in byName where Set(group.compactMap(\.speaker)).count > 1 || name == "我" {
                for i in lines.indices where lines[i].displayName == name && !lines[i].mine {
                    lines[i].displayName = lines[i].speaker ?? ""
                }
            }
            return lines
        }
    }

    let messages: [Message]
    let transcript: [Line]
    let preview: [Line]
    let expandedPreview: [Line]
    let excerpt: Bool
    let hasMore: Bool

    init?(_ item: LinkedItem, query: String) {
        guard item.kind == "library", ["Hi", "飞书", "Sayver"].contains(item.source) else { return nil }
        var turns = [Message]()
        var partial = false
        for line in item.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if let message = Self.parse(line, index: turns.count, item: item) {
                turns.append(message)
            } else if !turns.isEmpty {
                turns[turns.count - 1].text += "\n" + line
            } else if !line.isEmpty {
                // A search window may begin in the middle of an earlier message.
                guard !query.isEmpty else { return nil }
                partial = true
            }
        }
        guard !turns.isEmpty else { return nil }
        messages = turns
        excerpt = partial || item.text.unicodeScalars.count >= 8000
        let lines = Line.compact(turns)
        transcript = lines
        let match = query.isEmpty ? nil : lines.firstIndex {
            $0.text.localizedStandardContains(query) || turns[$0.id].text.localizedStandardContains(query)
        }
        if let match {
            preview = Array(lines[match...].prefix(2))
        } else {
            let prose = lines.lazy.filter(\.isProse).prefix(2)
            preview = prose.isEmpty ? Array(lines.prefix(1)) : Array(prose)
        }
        let start = min(max(0, (match ?? 0) - 2), max(0, lines.count - 8))
        expandedPreview = Array(lines.dropFirst(start).prefix(8))
        hasMore = lines.count > expandedPreview.count || excerpt
    }

    private static func parse(_ line: Substring, index: Int, item: LinkedItem) -> Message? {
        guard line.first?.isNumber == true, let split = line.firstIndex(of: " ") else { return nil }
        let stamp = line[..<split]
        guard (20...35).contains(stamp.utf8.count), stamp.contains("T") else { return nil }
        let payload = line[split...].drop(while: \.isWhitespace)
        guard let end = payload.firstIndex(of: " ") else { return nil }
        let role = payload[..<end]
        guard role == "user" || role == "participant", let sent = CloudTimestamp.parse(String(stamp)) else { return nil }
        var speaker: String?
        if role == "participant", item.source == "Hi", let names = item.speakerNames {
            let offset = item.text.unicodeScalars.distance(from: item.text.startIndex, to: line.startIndex)
            speaker = names[String(offset)]
        }
        return Message(id: index, sent: sent, mine: role == "user", speaker: speaker,
                       text: String(payload[end...].drop(while: \.isWhitespace)))
    }
}

extension JournalRow {
    var cameraPhoto: Bool {
        guard case .mac = id, item.kind == "photo", item.source == "照片", item.text.isEmpty else { return false }
        return item.title.wholeMatch(of: /(?i:IMG_[0-9]+\.(?:png|jpe?g|heic|heif|dng))/) != nil
    }

    var feedTime: String {
        guard date != .distantPast else { return "" }
        return String(timestamp.suffix(5))
    }

    var feedSource: String {
        switch id {
        case .phone: return "手记"
        case .apple: return "iCloud"
        case .cloud: return item.source.isEmpty ? "PersonOS 云" : item.source
        case .mac: return item.source.isEmpty ? (ItemScope(rawValue: item.kind)?.name ?? "Mac") : item.source
        }
    }

    /// Reduce imported document markup only in the card. Selection, search and copying use the original.
    func documentPreview(_ text: String, title: String, expanded: Bool) -> String {
        guard case .mac = id, item.kind == "library", ["REDoc", "飞书", "Sayver"].contains(item.source) else {
            return text
        }
        let source = String(text.prefix(expanded ? 8000 : 2400))
        var result = [String]()
        for raw in source.split(whereSeparator: \.isNewline) {
            let clean = item.source == "Sayver" ? raw.replacingOccurrences(of: "{{me}}", with: "我") : String(raw)
            var line = clean.trimmingCharacters(in: .whitespaces)
                .replacing(/<\/?redoc-[a-z-]+(?:\s[^>]*)?\/?>/, with: "")
                .replacing(/<br\s*\/?>/, with: " ")
                .replacing(/^#{1,6}\s+/, with: "")
                .replacing(/!\[([^\]]*)\]\([^)]+\)/, with: "[图片]")
                .replacing(/\[([^\]]+)\]\(https?:\/\/[^)]+\)/, with: { String($0.1) })
                .replacing(/^\[(https?:\/\/[^\s\]\)]+)[\]\)]$/, with: { URL(string: String($0.1))?.host ?? String($0.1) })
                .replacing(/\*\*([^*]+)\*\*/, with: { String($0.1) })
            if line.hasPrefix("|") {
                if line.allSatisfy({ "|-: ".contains($0) }) { continue }
                line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || (result.isEmpty && line == title) { continue }
            result.append(line)
        }
        if !expanded, result.contains(where: { $0 != "[图片]" }) { result.removeAll { $0 == "[图片]" } }
        return result.joined(separator: "\n")
    }
}

/// Fold repeated untitled connector placeholders for display. Keep every ID, date and page offset.
struct JournalGroup: Identifiable {
    let first: JournalRow
    let day: Date?
    private(set) var members: [JournalRow]
    var id: JournalID { first.id }

    static func timeline(_ rows: [JournalRow], fold: Bool, calendar: Calendar = .current) -> [Self] {
        struct Key: Hashable {
            let source, title, text: String
        }
        var groups = [Self]()
        var slots = [Key: Int]()
        var lastDay: Date?
        for row in rows {
            let day = calendar.startOfDay(for: row.date)
            let start = lastDay != day
            if start { slots.removeAll(keepingCapacity: true); lastDay = day }
            let item = row.item
            if fold, !start, row.cameraPhoto, groups.last?.first.cameraPhoto == true {
                groups[groups.count - 1].members.append(row)
                continue
            }
            if fold, case .mac = row.id, item.kind == "library", row.conversation == nil,
               !item.source.isEmpty, item.title.hasPrefix(item.source + " · 未命名"),
               item.text.utf8.count <= 80, item.originalURL == nil, item.ownerTags?.isEmpty != false {
                let key = Key(source: item.source, title: item.title, text: item.text)
                if let index = slots[key] {
                    groups[index].members.append(row)
                    continue
                }
                slots[key] = groups.count
            }
            groups.append(Self(first: row, day: start ? row.date : nil, members: [row]))
        }
        return groups
    }
}
