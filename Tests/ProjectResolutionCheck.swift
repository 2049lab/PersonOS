import Foundation

/// Resolve only fictional statements. No model, installed archive or network is needed.
@main @MainActor enum ProjectResolutionCheck {
    static func main() {
        do {
            try check()
            print("PASS  Project evidence, reversible decisions, time, editions and withdrawals")
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func check() throws {
        typealias Change = SessionReadings.Change
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        func event(_ id: String, _ title: String, _ text: String, day: Int = 0, version: Int = 1,
                   role: String = "user") -> Change {
            let at = Dates.shift(start, day)
            let ref = SessionReadings.Reference(sessionID: id, originalID: "source-" + id, agent: "Notes",
                label: "U1", quote: text, date: at, item: "item-" + id, version: version, pointer: id, role: role)
            return .init(id: "path-" + id, topic: title, kind: "project", title: "Similar wording",
                         summary: "A shared machine summary", date: at, reviewed: false, refs: [ref],
                         path: .init(stage: "决定", background: "", next: ""))
        }
        let left = event("a", "海岸摄影", "我决定编辑《海岸摄影手册》的第一章。")
        let right = event("b", "海边图鉴", "我要把《海岸摄影手册》交给编辑。", day: 1)
        let annual = event("c", left.topic, "2028年改版《海岸摄影手册》。", day: 2)
        let past = event("d", left.topic, "2027年初版《海岸摄影手册》。")
        let namesakes = ProjectTimeline(entries: [], snapshot: .init(sessions: [], changes: [],
            perspectives: [annual, past]), interval: nil)
        guard namesakes.lanes.count == 2 else { throw LocalFailure("Different editions collapsed by name") }
        typealias Decision = ProjectResolution.Decision
        func timeline(_ rows: [Change], _ log: [Decision] = [], before: Date? = nil,
                      edges: [SessionReadings.Relation] = [], entries: [MemoryEntry] = []) -> ProjectTimeline {
            .init(entries: entries, snapshot: .init(sessions: [], changes: [], perspectives: rows, relations: edges),
                  interval: before.map { DateInterval(start: start, end: $0) }, decisions: log)
        }
        let pair = [left, right]
        let draft = timeline(pair)
        guard draft.lanes.count == 2, let review = draft.reviews.values.first?.first,
              review.object == "海岸摄影手册", review.first.sessionID != review.second.sessionID,
              draft.reviews.count == 2 else { throw LocalFailure("Missing bilateral quote evidence") }
        let date = Dates.shift(start, 4)
        let accepted = try review.decision(.confirm, at: date)
        let rejected = try review.decision(.reject, at: date)
        let joined = timeline(pair.reversed(), [accepted])
        guard joined.lanes.count == 1, let lane = joined.lanes.values.first,
              lane.steps.map(\.id) == [left.id, right.id], joined.count == 2,
              joined.rows(collapsed: [], query: right.topic).count == 1,
              joined.rows(collapsed: [], query: left.topic).count == 1,
              let confirmed = joined.reviews[lane.id]?.first, confirmed.active?.action == .confirm,
              timeline(pair, [accepted], before: date).lanes.count == 2,
              timeline(pair, [accepted], before: date.addingTimeInterval(1)).lanes.count == 1,
              timeline(pair, [accepted], before: right.date).reviews.isEmpty else {
            throw LocalFailure("A confirmation lost evidence or rewrote historical knowledge")
        }
        let split = try confirmed.decision(.split, at: date.addingTimeInterval(10))
        let separated = timeline(pair, [accepted, split])
        guard separated.lanes.count == 2, let splitReview = separated.reviews.values.first?.first,
              splitReview.actions == [.undo], splitReview.active?.previous == accepted.id,
              timeline(pair, [rejected]).reviews.values.first?.first?.actions == [.undo] else {
            throw LocalFailure("A rejected or split pair was proposed again")
        }
        let undo = try splitReview.decision(.undo, at: date.addingTimeInterval(20))
        let log = [accepted, split, undo]
        guard timeline(pair, log).lanes.count == 1,
              timeline(pair, log, before: undo.savedAt).lanes.count == 2,
              timeline([left], log).reviews.isEmpty, timeline([right], log).reviews.isEmpty,
              timeline([left, event("b", right.topic, right.refs[0].quote, day: 1, version: 2)], log).lanes.count == 2,
              timeline([left, event("b", right.topic, right.refs[0].quote, role: "assistant")]).reviews.isEmpty,
              timeline([left, event("b", right.topic, left.refs[0].quote)]).reviews.isEmpty,
              timeline([left, event("b", right.topic, "无关的话。", day: 1)], log).reviews.isEmpty,
              timeline([left, event("b", right.topic, "这是另一个项目《海岸摄影手册》。", day: 1)]).reviews.isEmpty,
              timeline([left, event("b", right.topic, "2027年再做《海岸摄影手册》。", day: 1)]).reviews.isEmpty else {
            throw LocalFailure("Undo, changed evidence, or an incompatible edition was ignored")
        }
        func edge(_ kind: String) -> SessionReadings.Relation {
            .init(id: kind, kind: kind, source: left.topic, target: right.topic, reason: "Source",
                  date: right.date, refs: right.refs)
        }
        let parent = edge("partOf")
        let chain = [SessionReadings.Relation(id: "ab", kind: "alias", source: left.topic, target: "汇编",
            reason: "First rename", date: left.date, refs: left.refs),
            .init(id: "bc", kind: "alias", source: "汇编", target: right.topic,
                  reason: "Second rename", date: right.date, refs: right.refs)]
        guard timeline(pair, [accepted], edges: [parent]).lanes.count == 2,
              timeline(pair, [rejected], edges: [edge("alias")]).lanes.count == 2,
              timeline(pair, [rejected], edges: [edge("alias")]).reviews.values.first?.first?.actions == [.undo],
              timeline(pair, edges: [parent] + chain).lanes.count == 3,
              timeline(pair, edges: [parent, edge("alias")]).lanes.count == 2 else {
            throw LocalFailure("A parent or owner veto became an alias")
        }
        let common = pair + (1...7).map { event("r\($0)", "展区\($0)", "另见《海岸摄影手册》", day: $0) }
        guard timeline(common).reviews.isEmpty, timeline(common, [accepted]).lanes.count == common.count - 1,
              timeline(Array(common.prefix(3)), [accepted]).reviews.count == 1,
              timeline([left, event("b", left.topic, "这是另一个项目。")]).lanes.count == 2,
              timeline([left, event("b", left.topic, "更新《草原露营图鉴》。")]).lanes.count == 2,
              timeline([event("d1", left.topic, "2027年2月1日截止。"),
                        event("d2", left.topic, "2027年2月2日截止。")]).lanes.count == 2 else {
            throw LocalFailure("A common reference or contradictory deadline changed project identity")
        }
        let different = event("b", left.topic, "同名的旅行计划。", day: 1)
        let same = [left, different]
        guard let option = timeline(same).reviews.values.first?.first, option.actions == [.split] else {
            throw LocalFailure("A shared heading needs a separation control")
        }
        let correction = try option.decision(.split, at: date)
        let isolated = timeline(same, [correction])
        guard isolated.lanes.count == 2, isolated.count == 2, isolated.reviews.count == 2,
              timeline(same + [event("older", left.topic, "更早的背景。", day: -1)], [correction]).lanes.count == 2,
              timeline([left], [correction]).reviews.isEmpty else { throw LocalFailure("Namesake split lost a source") }
        var saved = MemoryEntry(.project)
        saved.latest.name = left.topic
        saved.latest.state = "Owner chose"
        let manual = timeline(pair, log, entries: [saved])
        guard manual.saved == 1, manual.lanes.count == 2,
              manual.lanes[saved.id.uuidString]?.entry?.latest == saved.latest else {
            throw LocalFailure("Resolution changed an owner record")
        }
        let encoded = try JSONEncoder().encode(log)
        let text = String(decoding: encoded, as: UTF8.self)
        guard !text.contains(left.topic), !text.contains(right.topic), !text.contains("source-"),
              !text.contains("海岸摄影手册"), try JSONDecoder().decode([Decision].self, from: encoded) == log else {
            throw LocalFailure("The correction log exposed source data")
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = ProcessInfo.processInfo.environment["PERSONOS_HOME"]
        guard setenv("PERSONOS_HOME", temporary.path, 1) == 0,
              ProcessInfo.processInfo.environment["PERSONOS_HOME"] == temporary.path else {
            throw LocalFailure("Could not isolate project decision storage")
        }
        defer {
            if let previous { setenv("PERSONOS_HOME", previous, 1) } else { unsetenv("PERSONOS_HOME") }
            try? FileManager.default.removeItem(at: temporary)
        }
        do {
            let first = try ProjectResolution.journal(appending: accepted)
            guard try ProjectResolution.journal() == [accepted] else { throw LocalFailure("Missing saved decision") }
            do {
                _ = try ProjectResolution.journal(appending: rejected)
                throw LocalFailure("Stale edit replaced an existing decision")
            } catch let issue as LocalFailure where issue.message.contains("已更新") {}
            let second = try ProjectResolution.journal(appending: split, expected: first)
            guard try ProjectResolution.journal(appending: undo, expected: second) == log else {
                throw LocalFailure("History changed after reopening the private archive")
            }
        }
    }
}
