import Foundation
import NaturalLanguage

// Run once per projection. Only word boundaries and grammatical categories
// come from the system. Ownership and the evidence itself stay in the reader.
private func terms(_ text: String, using tagger: NLTagger) -> [String] {
    tagger.string = text
    defer { tagger.string = nil }
    var result = [String]()
    var previous: Range<String.Index>?
    tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word,
                         scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
        guard tag == .noun || tag == .verb || tag == .adjective else {
            previous = nil
            return true
        }
        if tag == .noun, (2...28).contains(text[range].count) {
            result.append(String(text[range]))
        }
        if let last = previous, last.upperBound == range.lowerBound {
            let phrase = text[last.lowerBound..<range.upperBound]
            if (4...10).contains(phrase.count), phrase.allSatisfy({ $0.isLetter }) {
                result.append(String(phrase))
            }
        }
        previous = range
        return true
    }
    return result
}

func extractTerms() throws {
    let tagger = NLTagger(tagSchemes: [.lexicalClass])
    let decoder = JSONDecoder(), encoder = JSONEncoder()
    while let line = readLine() {
        try autoreleasepool {
            let text = try decoder.decode(String.self, from: Data(line.utf8))
            var data = try encoder.encode(terms(text, using: tagger))
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}
