import Foundation

/// A text-only reader. Never instantiate a browser, HTML renderer or resource loader.
enum ImportMarkup {
    private static let breaks: Set<String> = ["br", "p", "div", "li", "tr", "h1", "h2", "h3"]
    private static let hidden: Set<String> = ["script", "style", "head", "en-crypt", "template"]
    private static let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]

    static func decode(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var rest = value[...], result = ""
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            rest = rest[rest.index(after: amp)...]
            guard let end = rest.prefix(14).firstIndex(of: ";") else { result += "&"; continue }
            let name = String(rest[..<end])
            if let decoded = names[name] { result += decoded }
            else if name.hasPrefix("#") {
                let hex = name.lowercased().hasPrefix("#x")
                if let number = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                   let scalar = Unicode.Scalar(number), number >= 32 {
                    result.unicodeScalars.append(scalar)
                }
            } else { result += "&\(name);" }
            rest = rest[rest.index(after: end)...]
        }
        result += rest
        return result
    }

    // Advance monotonically, skipping comments and non-visible sections and ignoring attributes by default.
    static func visit(_ html: String, text: (Substring) -> Void, tag: (String, Substring) throws -> Void) rethrows {
        var rest = html[...], skip: String?
        while let start = rest.firstIndex(of: "<") {
            if skip == nil { text(rest[..<start]) }
            rest = rest[rest.index(after: start)...]
            if rest.hasPrefix("!--") {
                guard let end = rest.range(of: "-->") else { return }
                rest = rest[end.upperBound...]
                continue
            }
            guard let end = rest.firstIndex(where: { $0 == ">" || $0 == "<" }), rest[end] == ">" else {
                if skip == nil { text("<") }
                continue
            }
            let body = rest[..<end]
            rest = rest[rest.index(after: end)...]
            let name = body.prefix(32).prefix { !$0.isWhitespace }.lowercased()
            if let hiddenTag = skip {
                if name == "/" + hiddenTag { skip = nil }
            } else if hidden.contains(name) { skip = name }
            else { try tag(name, body) }
        }
        if skip == nil { text(rest) }
    }

    static func plain(_ html: String) -> String {
        var result = ""
        visit(html) { result += $0 } tag: { name, _ in
            if breaks.contains(name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
               !result.isEmpty, result.last != "\n" { result.append("\n") }
        }
        return decode(result).importTrim
    }
}

extension ImportFormat {
    func parseBookmarks(_ input: String) throws -> [ImportedRecord] {
        let pattern = try NSRegularExpression(pattern: #"(?i)\s+(href|add_date)\s*=\s*("[^"]*"|'[^']*'|[^\s"']+)"#)
        var rows: [ImportedRecord] = [], url: String?, date: Date?, title = ""
        try ImportMarkup.visit(input) { fragment in
            if url != nil { title += fragment }
        } tag: { name, body in
            if name == "a" {
                title = ""; url = nil; date = nil
                // An exported favicon can make an anchor large. Never decode or retain it.
                let source = String(body.prefix(16_384))
                for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                    guard let key = Range(match.range(at: 1), in: source), let raw = Range(match.range(at: 2), in: source) else { continue }
                    let value = ImportMarkup.decode(String(source[raw]).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")))
                    if source[key].lowercased() == "add_date" { date = Self.date(value) }
                    else if let parsed = URLComponents(string: value), ["https", "http"].contains(parsed.scheme?.lowercased()),
                            parsed.host?.isEmpty == false, parsed.user == nil, parsed.password == nil {
                        url = value
                    }
                }
            } else if name == "/a", let address = url {
                guard rows.count < Self.maxRecords else { throw Self.tooLarge }
                let label = ImportMarkup.decode(title).importTrim
                rows.append(try record(label.isEmpty ? address : label, address, date: date, identity: address))
                url = nil
            }
        }
        return rows
    }
}
