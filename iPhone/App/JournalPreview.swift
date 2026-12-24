import Foundation

/// Separate trailing tags from prose without rewriting the stored text or search index.
struct JournalPreview {
    let heading: String
    let summary: String
    let paths: [String]
    let clipped: Bool
    let links: [JournalLink]

    init(title: String, text: String, expanded: Bool = false, originalURL: String? = nil,
         ownerTags: [String]? = nil, detectLinks: Bool = false) {
        var tags = ownerTags ?? []
        let allowed = ownerTags.map { Set($0.map { $0.lowercased() }) }
        var seen = allowed ?? Set<String>()
        var addresses = [JournalLink(originalURL)].compactMap { $0 }
        func content(_ raw: String) -> String {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            var end = value.endIndex
            var suffix = [String]()
            for match in ContextTags.occurrences(in: value).reversed() {
                guard allowed?.contains(match.path.lowercased()) != false,
                      let range = Range(match.range, in: value),
                      value[range.upperBound..<end].allSatisfy(\.isWhitespace) else { break }
                suffix.append(match.path)
                end = range.lowerBound
            }
            for path in suffix.reversed() where seen.insert(path.lowercased()).inserted { tags.append(path) }
            let line = value[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if detectLinks { return JournalLink.separate(line, into: &addresses) }
            return line == originalURL ? "" : line
        }
        let titleLine = content(title)
        let excerpt = text.prefix(expanded ? 8000 : 640)
        clipped = excerpt.endIndex != text.endIndex
        let lines = String(excerpt).components(separatedBy: "\n")
        // A partial URL or tag at the clipping boundary must not become a tappable destination.
        let cutIndex = clipped ? lines.count - 1 : nil
        let body = lines.enumerated().map { index, line in
            if index == cutIndex { return line + "…" }
            return content(line)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if titleLine.isEmpty {
            heading = body
            summary = ""
        } else {
            heading = titleLine
            let rest = body.dropFirst(titleLine.count)
            summary = body.hasPrefix(titleLine) && (rest.first == nil || rest.first?.isNewline == true)
                ? rest.trimmingCharacters(in: .whitespacesAndNewlines) : body
        }
        paths = tags
        links = addresses
    }
}

extension JournalRow {
    /// Use the captured time in the user's time zone, with a stable four-digit year and 24-hour clock.
    var timestamp: String {
        if date == .distantPast { return "日期未知" }
        return date.formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: .autoupdatingCurrent, calendar: Calendar(identifier: .gregorian)))
    }

    var typeIcon: String? {
        switch item.kind {
        case "note", "journal": nil
        case "web", "bookmark", "article": "globe"
        case "file", "document": "doc.text"
        case "image", "photo": "photo"
        case "audio", "recording": "waveform"
        case "video": "video"
        case "session", "conversation", "chat": "bubble.left.and.bubble.right"
        case "library": "tray"
        case "memory": "square.stack.3d.up"
        case "identity": "person.crop.circle"
        case "todo": "checklist"
        default: "doc"
        }
    }

    func presentation(expanded: Bool) -> JournalPreview {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (level ?? 0) < 2 && conversation == nil ? documentPreview(item.text, title: title, expanded: expanded) : ""
        let autoHeading = local != nil || (item.kind == "note" && !text.isEmpty && text.hasPrefix(title))
            || (title == "未命名资料" && !text.isEmpty)
        let allowsPreview = (level ?? 0) < 2
        let sourceTags: [String]?
        switch id {
        case .mac: sourceTags = item.ownerTags ?? (item.kind == "note" ? nil : [])
        case .cloud: sourceTags = allowsPreview && ["note", "journal", "document", "memory", "todo"].contains(item.kind) ? nil : []
        case .phone, .apple: sourceTags = nil
        }
        let detect = allowsPreview && ["note", "journal", "document", "bookmark"].contains(item.kind)
        return JournalPreview(title: autoHeading ? "" : title, text: text, expanded: expanded,
                              originalURL: allowsPreview ? item.originalURL : nil, ownerTags: sourceTags,
                              detectLinks: detect && (item.originalURL == nil || item.kind == "note"))
    }
}
