import Foundation

/// The quote always comes from the current message. Generated summaries are never quotations.
struct ChatEvidence: Sendable {
    let index: Int
    let text: String

    static func sentence(_ text: String, matching term: String) -> String {
        let range = text.range(of: term, options: .caseInsensitive)
            ?? OriginalText.components(term).reversed().lazy.compactMap {
                text.range(of: $0, options: .caseInsensitive)
            }.first
        guard let range else { return String(text.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let boundary: (Character) -> Bool = { $0.isNewline || "。！？；!?;.".contains($0) }
        let prior = text[..<range.lowerBound].suffix(40)
        let start = prior.lastIndex(where: boundary).map { text.index(after: $0) } ?? prior.startIndex
        let after = text[range.upperBound...].prefix(120)
        let end = text[range].last.map(boundary) == true ? range.upperBound :
            after.firstIndex(where: boundary).map { text.index(after: $0) } ?? after.endIndex
        return String(text[start..<end].prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @concurrent static func locate(in turns: [SessionTurn], query: String, hit: OriginalVectors.Hit?,
                                   reading: SessionReadings.Reference?) async -> [Self] {
        find(in: turns, query: query, hit: hit, reading: reading)
    }

    static func find(in turns: [SessionTurn], query: String, hit: OriginalVectors.Hit?,
                     reading: SessionReadings.Reference? = nil) -> [Self] {
        if let reading, let index = reading.citedTurn(in: turns) {
            return [Self(index: index, text: sentence(turns[index].text, matching: reading.quote))]
        }
        var result = [Self]()
        if let hit {
            for (index, citation) in hit.citedSources(in: turns) {
                let message = turns[index].text
                let text: String
                if hit.raw == true {
                    guard let span = citation.rawRange(in: message) else { continue }
                    let scalars = message.unicodeScalars
                    let start = scalars.index(scalars.startIndex, offsetBy: span.lowerBound)
                    text = String(scalars[start..<scalars.index(start, offsetBy: span.count)])
                } else {
                    text = message
                }
                let quote = hit.kind == "引文" ? hit.excerpt : nil
                let match = hit.focus.flatMap { text.contains($0) ? $0 : nil }
                let focus = match ?? (!query.isEmpty && text.localizedCaseInsensitiveContains(query) ? query : quote ?? query)
                result.append(Self(index: index, text: sentence(text, matching: focus)))
            }
        }
        // Bounded retrieval windows can miss a literal match in the middle of a session.
        guard !query.isEmpty, ContextTags.filter(query) == nil else { return result }
        func matches(_ words: [String]) -> [Self] {
            guard !words.isEmpty else { return [] }
            var selected = [Self]()
            for (index, turn) in turns.enumerated() {
                if Task.isCancelled { return [] }
                guard words.allSatisfy({ turn.text.range(of: $0, options: .caseInsensitive) != nil }) else { continue }
                selected.append(Self(index: index, text: sentence(turn.text, matching: query)))
                if selected.count == 20 { break }
            }
            return selected
        }
        let literal = matches([query])
        // The first verified raw turn may be a correction to an earlier literal.
        if hit?.raw == true, !result.isEmpty {
            let seen = Set(result.map(\.index))
            return result + literal.filter { !seen.contains($0.index) }
        }
        if !literal.isEmpty || !result.isEmpty {
            let seen = Set(literal.map(\.index))
            return literal + result.filter { !seen.contains($0.index) }
        }
        // Browser captures can have exact raw text but no stable message ordinal or time.
        // Never guess which speaker authored a repeated or synthesized passage.
        if hit?.raw == true, hit?.citations == nil,
           let quote = hit?.excerpt, !quote.isEmpty {
            let matches = turns.indices.lazy.filter {
                turns[$0].text.range(of: quote, options: .literal) != nil
            }.prefix(2)
            if matches.count == 1, let index = matches.first {
                return [Self(index: index, text: sentence(turns[index].text, matching: quote))]
            }
        }
        return matches(OriginalText.components(query))
    }
}

extension OriginalVectors.Citation {
    /// Python indexes untrimmed raw messages by Unicode scalar, including leading whitespace.
    func rawRange(in message: String) -> Range<Int>? {
        guard let offset, let length, offset >= 0, length > 0 else { return nil }
        let count = message.unicodeScalars.count
        guard offset < count, length <= count - offset else { return nil }
        return offset..<(offset + length)
    }
}
