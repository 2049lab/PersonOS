import Foundation

@main enum ProjectDecisionCheck {
    static func main() {
        typealias Change = SessionReadings.Change
        let now = Date(timeIntervalSince1970: 1700000000)
        func decision(_ text: String, _ name: String = "松林", _ item: String = "1", role: String = "user") -> Change {
            let ref = SessionReadings.Reference(sessionID: item, originalID: item, agent: "Codex", label: "U1",
                quote: text, date: now, item: item, version: 1, pointer: nil, role: role)
            return Change(id: "ai-" + item, topic: name, kind: "决定", title: "保留离线模式", summary: "决定保留离线模式",
                          date: now, reviewed: false, refs: [ref])
        }
        func board(_ changes: [Change], _ paths: [Change] = [], before: Date? = nil) -> ProjectTimeline {
            ProjectTimeline(entries: [], snapshot: .init(sessions: [], changes: changes, perspectives: paths),
                            interval: before.map { DateInterval(start: .distantPast, end: $0) })
        }
        let first = decision("松林项目遇到了网络问题，我决定保留离线模式。")
        let second = decision("我负责的松林是一个长期项目，我已决定先做离线模式。", "松林", "2")
        let local = board([first])
        precondition(local.lanes.count == 1, "Missing cited decision")
        let lane = local.lanes.values.first!
        precondition(lane.isClue && !lane.hasPath && lane.steps.first?.change?.id == first.id)
        precondition(board([first, second]).lanes.count == 2)
        precondition(board([first], before: now).lanes.isEmpty && board([]).lanes.isEmpty)
        var path = Change(id: "path-1", topic: first.topic, kind: "project", title: first.title, summary: first.summary,
                          date: now, reviewed: false, refs: first.refs)
        path.path = .init(stage: "决定", background: "", next: "")
        precondition(board([first], [path]).lanes.count == 1)
        for bad in [decision("如果松林项目没有网络，我决定保留离线模式。"),
                    decision("松林项目我决定保留离线模式？"), decision("松林项目我决定保留离线模式。", role: "assistant"),
                    decision("松林项目建议保留离线模式。"), decision("我决定保留离线模式。"),
                    decision("举例，松林项目我决定保留离线模式。")] {
            precondition(board([bad]).lanes.isEmpty)
        }
        print("PASS  Project decision clues stay separate from milestones, expire with evidence and respect time")
    }
}
