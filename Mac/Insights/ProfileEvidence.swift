import Foundation

/// A disposable index over the published projection. Only an automatic L3
/// reference can establish an observation. See docs/perspective-evolution.md.
struct ProfileEvidence: Sendable {
    typealias Ref = SessionReadings.Reference
    enum Basis: Sendable { case statement, request }

    struct Observation: Identifiable, Sendable {
        let ref: Ref
        let basis: Basis
        let negative: Bool
        let available: Date
        var id: String { ref.id }
    }

    struct Candidate: Identifiable, Sendable {
        let label: String
        let days: Int
        let support, counterexamples: [Observation]
        let assistant: [Ref]
        let date: Date
        var id: String { support.last!.id }
        var negative: Bool { support[0].negative }
    }

    private let groups: [String: [Observation]]
    private let context: [String: [Ref]]
    private let ends: [String: Date]

    init(events: [SessionReadings.Change], sessions: [SessionReadings.Session]) {
        guard !events.isEmpty else {
            groups = [:]
            context = [:]
            ends = [:]
            return
        }
        let byID = Dictionary(grouping: sessions, by: \.id).compactMapValues { $0.count == 1 ? $0.first : nil }
        var indexed: [String: [String: Observation]] = [:]
        var context: [String: [Ref]] = [:]
        var ends: [String: Date] = [:]
        for event in events where !event.reviewed {
            guard !event.refs.isEmpty, event.refs.allSatisfy({ ref in
                guard ref.role == "user", ref.label.hasPrefix("U"), ref.date <= event.date,
                      let session = byID[ref.sessionID], session.originalID == ref.originalID,
                      ref.date.timeIntervalSince1970 >= floor(session.first.timeIntervalSince1970),
                      ref.date <= session.end, !session.refs.isEmpty else { return false }
                return session.refs.allSatisfy { $0.item == ref.item && $0.version == ref.version }
            }) else { continue }
            for ref in event.refs {
                guard let (label, basis, negative) = Self.expression(ref.quote),
                      let session = byID[ref.sessionID] else { continue }
                if let saved = indexed[label]?[ref.id], saved.available <= event.date { continue }
                indexed[label, default: [:]][ref.id] = Observation(ref: ref, basis: basis,
                    negative: negative, available: event.date)
                if ends[ref.sessionID] == nil {
                    ends[ref.sessionID] = session.end
                    context[ref.sessionID] = session.refs.filter {
                        $0.role == "assistant" && $0.label.hasPrefix("A") && $0.sessionID == session.id &&
                        $0.originalID == session.originalID && $0.date >= session.first && $0.date <= session.end
                    }
                }
            }
        }
        groups = indexed.compactMapValues { observations in
            guard observations.count > 1 else { return nil }
            return observations.values.sorted { ($0.ref.date, $0.id) < ($1.ref.date, $1.id) }
        }
        self.context = context
        self.ends = ends
    }

    // Deliberately narrow. Match one complete, affirmative or negative request
    // or first-person preference. Never mine a title, paraphrase or quoted reply.
    private static let forms: [(Basis, Bool, [String])] = [
        (.statement, true, ["我不再喜欢", "我不再希望", "我不喜欢", "我不希望", "我不习惯", "我不想要", "我不想"]),
        (.statement, false, ["我更喜欢", "我偏好", "我喜欢", "我习惯", "我希望", "我想要", "我倾向于", "我更想"]),
        (.request, true, ["以后请不要", "以后不要", "请不要再", "请不要", "请别再", "请别", "不要再", "不要"]),
        (.request, false, ["以后请", "请帮我", "请", "帮我"])
    ]

    private static func expression(_ quote: String) -> (String, Basis, Bool)? {
        var value = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.last == "。" || value.last == "." { value.removeLast() }
        for (basis, negative, prefixes) in forms {
            guard let prefix = prefixes.first(where: value.hasPrefix) else { continue }
            let subject = value.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard (3...32).contains(subject.count),
                  subject.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
                  !["不", "别", "没", "无", "禁止", "问", "告诉我"].contains(where: subject.hasPrefix),
                  !["如果", "假设", "比如", "举例", "除非", "但是", "还是", "能否", "是否", "吗", "扮演", "行不行",
                    "能不能", "可不可以", "怎么样", "如何", "什么", "为什么", "转述", "代写", "示例",
                    "诊断", "确诊", "疾病", "患有", "人格", "病史", "抑郁", "焦虑", "自闭", "障碍"]
                    .contains(where: subject.contains) else { return nil }
            return (subject, basis, negative)
        }
        return nil
    }

    func candidates(before end: Date?, query: String) -> [Candidate] {
        let cutoff = end ?? .distantFuture
        let calendar = MemoryLens.calendar
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return groups.compactMap { label, group -> Candidate? in
            let rows = group.filter { $0.available < cutoff }
            guard let latest = rows.last, rows.count > 1,
                  term.isEmpty || label.localizedStandardContains(term) ||
                    rows.contains(where: { $0.ref.quote.localizedStandardContains(term) }) else { return nil }
            // Keep the first direction to recur across days as the baseline,
            // even when a later exception is the most recent visible evidence.
            var days = [Bool: Set<Date>]()
            var baseline: Bool?
            for row in rows {
                days[row.negative, default: []].insert(calendar.startOfDay(for: row.ref.date))
                if baseline == nil && days[row.negative, default: []].count >= 2 { baseline = row.negative }
            }
            guard let baseline else { return nil }
            let sessions = Set(rows.map(\.ref.sessionID))
            let assistant = sessions.flatMap { key -> [Ref] in
                guard let completed = ends[key], completed < cutoff else { return [] }
                return (context[key] ?? []).filter { $0.quote.range(of: label, options: .literal) != nil }
            }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
            return Candidate(label: label, days: days[baseline, default: []].count,
                support: rows.reversed().filter { $0.negative == baseline },
                counterexamples: rows.reversed().filter { $0.negative != baseline },
                assistant: assistant, date: latest.ref.date)
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }
}
