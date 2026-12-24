import Foundation

/// Codex describes one image in the file header, text delimiters and an input_image block.
/// Only the block can supply pixels. None of the path strings are file access grants.
enum CodexPrompt {
    static let heading = "# Files mentioned by the user:"
    private static let delimiter = "## My request:"
    private static let marker = #"<image name=\[Image #[0-9]+\](?: path="[^"\r\n]*")?>"#
    private static let pair = #"(?m)^[ \t]*"# + marker + #"[ \t]*\n?[ \t]*</image>[ \t]*(?:\n|$)"#
    private static let quoted = #"(?:\\\n)?\\<image name=\[Image #[0-9]+\] path="[^"\r\n]*/codex-clipboard-[0-9a-fA-F-]+\.[a-zA-Z]+">\\?\s*\\</image>"#
    private static let delimiters = try! NSRegularExpression(pattern: "(" + pair + ")|" + quoted)

    static func label(_ count: Int) -> String { count == 1 ? "[图片]" : "[\(count) 张图片]" }

    static func clean(_ turn: SessionTurn) -> SessionTurn {
        guard turn.role == "user", turn.imageCount == nil else { return turn }
        var text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let supplied = turn.images?.count ?? 0
        guard supplied > 0 || text.hasPrefix(heading) || text.contains("<image name=") else { return turn }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var files = [String]()
        var listed = 0
        if text.hasPrefix(heading), let end = text.range(of: "\n" + delimiter) {
            let header = text[..<end.lowerBound]
            for entry in header.components(separatedBy: "\n## ").dropFirst() {
                guard let separator = entry.range(of: ": ") else { continue }
                let name = String(entry[..<separator.lowerBound])
                guard !name.contains("/"), !name.contains("\n") else { continue }
                if entry.contains("\nImage attachment: true") || name.hasPrefix("codex-clipboard-") {
                    listed += 1
                } else {
                    files.append("[文件：\(name)]")
                }
            }
            text = String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty && files.isEmpty && listed == 0 && supplied == 0 { files.append("[文件]") }
        }
        let pairs = extractMarkers(from: &text)
        let count = max(listed, pairs, supplied)
        if count > 0 { files.append(label(count)) }
        let rendered = ([text.trimmingCharacters(in: .whitespacesAndNewlines)] + files)
            .filter { !$0.isEmpty }.joined(separator: "\n")
        return SessionTurn(role: turn.role, text: rendered, at: turn.at,
                           imageCount: count > 0 ? count : nil, images: turn.images)
    }

    // Keep code examples intact. An escaped clipboard marker quoted in prose
    // describes the protocol, not another attachment.
    private static func extractMarkers(from text: inout String) -> Int {
        guard text.contains("<image name=") else { return 0 }
        var fence: String?
        var count = 0
        var cursor = text.startIndex
        var result = ""
        for match in delimiters.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let preceding = text[cursor..<range.lowerBound]
            result += preceding
            for line in preceding.split(separator: "\n") {
                let prefix = String(line.drop(while: { $0.isWhitespace }).prefix(3))
                if prefix == fence { fence = nil }
                else if fence == nil && (prefix == "```" || prefix == "~~~") { fence = prefix }
            }
            if fence != nil {
                result += text[range]
            } else if match.range(at: 1).location == NSNotFound {
                result += "「图片标记」"
            } else {
                count += 1
            }
            cursor = range.upperBound
        }
        result += text[cursor...]
        text = result
        return count
    }

    static func title(_ value: String) -> String {
        guard value.contains("<image name=") || value.contains(heading) else { return value }
        let prompt = clean(SessionTurn(role: "user", text: value, at: nil))
        let first = prompt.caption.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard !first.contains("<image name="), !first.contains(heading) else { return "" }
        return first.isEmpty && prompt.imageCount != nil ? "图片" : first
    }
}

extension SessionTurn {
    var caption: String {
        guard let imageCount, imageCount > 0 else { return text }
        let label = CodexPrompt.label(imageCount)
        if text == label { return "" }
        return text.hasSuffix("\n" + label) ? String(text.dropLast(label.count + 1)) : text
    }
}
