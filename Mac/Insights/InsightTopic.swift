import Foundation
import NaturalLanguage

extension InsightReading {
    var displayModel: String { model == "本机模型" ? DesktopLabels.source(model) : model }
}

/// A topic is a set of independent passages. Repetition alone says nothing about the owner's beliefs.
struct InsightTopic: Identifiable, Sendable {
    struct Sample: Identifiable, Sendable {
        let id, source, title, quote: String
        let original: String?
        let date: Date
        var anchor: String? = nil
        var citation: DecisionCitation {
            DecisionCitation(id: id, title: title, source: source, at: date.timeIntervalSince1970,
                             offset: 0, original: original, anchor: anchor ?? quote)
        }
    }
    let title: String
    let samples: [Sample]
    let count: Int
    let days: Int
    let sources: [String]
    var id: String { title.lowercased() }
    var first: Date { samples[0].date }
    var last: Date { samples[samples.count - 1].date }

    /// Hand off an editable draft. Only resolvable originals become durable links.
    func draft(_ category: Perspective, reading: InsightReading?) -> MemoryEntry {
        var entry = MemoryEntry(category)
        entry.latest.name = title
        entry.latest.state = "待核对"
        if let reading {
            entry.latest.summary = reading.observation
            entry.latest.interpretation = reading.question.isEmpty
                ? String(localized: "\(reading.displayModel) 生成")
                : String(localized: "\(reading.displayModel) 生成 · \(reading.question)")
        }
        var seen = Set<String>()
        entry.latest.links = (reading?.references ?? samples).compactMap { item in
            guard let original = item.original, !original.isEmpty, seen.insert(original).inserted else { return nil }
            return POReference(POEvidence(id: original, title: item.title, text: "", source: item.source, date: item.date))
        }
        entry.latest.citationCount = (reading?.references ?? samples).count
        return entry
    }

    /// Build a small inverted index off the UI thread. A shared mention must occur in distinct originals.
    static func discover(_ rows: [StoryReply.Step]) -> [Self] {
        let tokenizer = NLTokenizer(unit: .word)
        var seen = Set<String>()
        var originals = Set<String>()
        let records = rows.compactMap { row -> StoryReply.Step? in
            guard !Task.isCancelled else { return nil }
            var row = row
            if row.body.contains("T"), (["AI 会话", "飞书", "Sayver"].contains(row.name) || WorkerSource(rawValue: row.name)?.isChat == true) {
                let turns = ReviewUtterance.read(row.body)
                if !turns.isEmpty {
                    row.body = turns.map { $0.who.isEmpty ? $0.words : $0.who + "：" + $0.words }.joined(separator: "\n")
                }
            }
            let body = row.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, !seen.contains(body), !originals.contains(row.source) else { return nil }
            seen.insert(body)
            originals.insert(row.source)
            return row
        }.sorted { ($0.at, $0.source) < ($1.at, $1.source) }
        var matches = [String: [Int]]()
        var titles = [String: String]()
        var headings = [String: Int]()
        for (index, row) in records.enumerated() {
            if Task.isCancelled { return [] }
            tokenizer.string = row.body
            tokenizer.enumerateTokens(in: row.body.startIndex..<row.body.endIndex) { range, _ in
                let token = String(row.body[range])
                let key = token.lowercased()
                guard (2...32).contains(token.count), token.contains(where: \.isLetter),
                      !Self.noise.contains(key), matches[key]?.last != index else { return true }
                matches[key, default: []].append(index)
                titles[key] = titles[key] ?? token
                if row.title.range(of: token, options: .caseInsensitive) != nil { headings[key, default: 0] += 1 }
                return true
            }
        }
        let calendar = Calendar.current
        let dates = records.map { calendar.startOfDay(for: Date(timeIntervalSince1970: $0.at)) }
        var ranked = [(key: String, indices: [Int], score: Double, days: Int, sources: [String])]()
        for (key, indices) in matches where indices.count >= 2 {
            if Task.isCancelled { return [] }
            let days = Set(indices.map { dates[$0] }).count
            let sources = Set(indices.map { records[$0].name }).sorted()
            let heading = Double(headings[key] ?? 0) / Double(indices.count)
            let specificity = log(1 + Double(records.count) / Double(indices.count))
            let reach = log2(Double(1 + indices.count)) + Double(min(days, 5) + min(sources.count, 4))
            let score = reach * (1 + heading + min(1, Double(key.count) / 6)) * sqrt(specificity)
            ranked.append((key, indices, score, days, sources))
        }
        ranked.sort { $0.score == $1.score ? $0.key < $1.key : $0.score > $1.score }
        var output = [Self]()
        var groups = [Set<Int>]()
        for candidate in ranked {
            if Task.isCancelled { return [] }
            let ids = Set(candidate.indices)
            // Near-identical groups are alternate names for the same set of passages.
            guard !groups.contains(where: { 5 * $0.intersection(ids).count >= 4 * max($0.count, ids.count) }),
                  let title = titles[candidate.key] else { continue }
            groups.append(ids)
            let samples = exemplars(candidate.indices, records).map { i in
                let row = records[i]
                let quote = passage(row.body, around: title)
                let anchor = quote.split(separator: "\n").map(String.init)
                    .first { $0.localizedCaseInsensitiveContains(title) } ?? quote
                let role = ["我：", "助手：", "其他参与者："].first { anchor.hasPrefix($0) }
                let words = role.map { String(anchor.dropFirst($0.count)) } ?? anchor
                return Sample(id: row.source, source: row.name, title: row.title,
                              quote: quote, original: row.original, date: Date(timeIntervalSince1970: row.at),
                              anchor: words.isEmpty ? nil : words)
            }
            output.append(Self(title: title, samples: samples, count: ids.count,
                               days: candidate.days, sources: candidate.sources))
            if output.count == 24 { break }
        }
        return output
    }

    // Keep both ends of the timeline, then favor different sources over more of the same.
    private static func exemplars(_ ids: [Int], _ records: [StoryReply.Step]) -> [Int] {
        guard ids.count > 6, let first = ids.first, let last = ids.last else { return ids }
        var result = [first, last]
        var sources: Set<String> = [records[first].name, records[last].name]
        for id in ids.reversed() where result.count < 6 && sources.insert(records[id].name).inserted {
            result.append(id)
        }
        for id in ids.reversed() where result.count < 6 && !result.contains(id) { result.append(id) }
        return result.sorted()
    }

    private static func passage(_ text: String, around topic: String) -> String {
        let focus = text.range(of: topic, options: .caseInsensitive)?.lowerBound ?? text.startIndex
        let start = text.index(focus, offsetBy: -66, limitedBy: text.startIndex) ?? text.startIndex
        return String(text[start...].prefix(180)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let noise: Set<String> = [
        "assistant", "participant", "user", "system", "http", "https", "com", "www", "json", "html",
        "of", "the", "and", "for", "is", "it", "to", "on", "or", "in", "you", "can", "my", "with", "this",
        "助手", "其他", "参与者", "第一", "第二", "第三", "这里", "那里", "一次", "一些", "开始", "最后", "之后",
        "一个", "我们", "他们", "这个", "那个", "就是", "就是这样", "可以", "需要", "已经", "自己", "现在",
        "没有", "还有", "然后", "如果", "但是", "因为", "什么", "怎么", "今天", "明天", "一下", "还是",
        "进行", "这些", "这样", "时候", "帮我", "查看", "内容", "文件", "手记", "照片", "视频", "会话", "未命名"
    ]
}
