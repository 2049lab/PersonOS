import Foundation

/// These in-memory projections are fictional and use no reader, app or archive.
@main enum SessionFlowEvidenceCheck {
    static func main() {
        typealias Reading = SessionReadings
        typealias Ref = Reading.Reference
        typealias Change = Reading.Change
        let instant = Date(timeIntervalSince1970: 1_735_689_600)
        func ref(_ label: String, pointer: String? = nil, session: String = "a", version: Int = 1,
                 original: String? = nil, item: String? = nil, role: String = "user", text: String = "先看潮汐表。",
                 date: Date? = nil) -> Ref {
            .init(sessionID: session, originalID: original ?? "source-" + session, agent: "Test",
                  label: label, quote: text, date: date ?? instant, item: item ?? "item-" + session,
                  version: version, pointer: pointer, role: role)
        }
        func session(_ id: String, _ refs: [Ref]) -> Reading.Session {
            .init(id: id, originalID: "source-" + id, agent: "Test", title: "Weekend", summary: "Trip",
                  first: instant, end: instant.addingTimeInterval(60), count: 8, refs: refs)
        }
        func event(_ id: String, _ refs: [Ref], kind: String = "决定", stage: String? = nil,
                   reviewed: Bool = false) -> Change {
            .init(id: id, topic: "海岸", kind: kind, title: "路线", summary: "改走西线。", date: instant,
                  reviewed: reviewed, refs: refs, path: stage.map { .init(stage: $0, background: "原定东线", next: "看天气") })
        }
        let summary = ref("U1", pointer: "turn-000000006")
        let native = ref("U7", pointer: summary.pointer)
        let legacy = ref("U8", text: "确认最后一班船。")
        let other = ref("U7", pointer: summary.pointer, session: "b")
        let a = session("a", [summary]), b = session("b", [other])
        let shared = event("review", [native, other], reviewed: true)
        let changes = [event("change", [native, legacy]), shared, event("other", [other])]
        let paths = [event("route", [native], kind: "project", stage: "调整"),
                     event("goal", [native], kind: "goal", stage: "目标"),
                     event("profile", [legacy], kind: "profile")]
        let link = Reading.Relation(id: "relation", kind: "partOf", source: "线路", target: "海岸",
                                     reason: "地图", date: instant, refs: [legacy])
        let method = Reading.Method(id: "method", title: "出行", topic: "海岸", purpose: "选择路线",
                                    steps: ["看潮汐", "查班次"], checks: ["是否通航"], date: instant,
                                    refs: [native, legacy])
        let snapshot = Reading.Snapshot(sessions: [a, b], changes: changes, perspectives: paths,
                                        relations: [link], methods: [method])
        let flow = SessionFlowEvidence(snapshot: snapshot)
        let groups = flow.groups(for: a.originalID)
        precondition(flow.snapshotID == snapshot.id && groups.map(\.layer) == [.change, .profile, .project, .goal, .relation, .method])
        precondition(flow.rows(for: "missing").isEmpty && flow.groups(for: "a").isEmpty)
        let rows = flow.rows(for: a.originalID)
        precondition(rows.count == 7 && rows.allSatisfy { $0.refs.allSatisfy { $0.originalID == a.originalID } })
        precondition(flow.rows(for: b.originalID).map(\.id).sorted() == ["other", "review"])
        let project = rows.first { $0.id == "route" }!
        precondition(project.stage == "调整" && project.background == "原定东线" && project.next == "看天气")
        precondition(rows.last?.steps == method.steps && rows.last?.checks == method.checks)
        precondition(rows.first { $0.id == "review" }?.reviewed == true)
        precondition(Set(flow.related(to: summary).map(\.id)) == ["change", "review", "route", "goal", "method"])
        precondition(Set(flow.related(to: project).map(\.id)) == ["change", "review", "goal", "method"])
        precondition(Set(flow.related(to: legacy).map(\.id)) == ["change", "profile", "relation", "method"])
        precondition(flow.related(to: rows.last!).count == 6)
        for bad in [ref("U7", pointer: "turn-000000005"), ref("U7", role: "assistant"), ref("U7", version: 2),
                    ref("U7", original: "source-b"), ref("U7", item: "item-b"), ref("U7", text: "先看潮汐"),
                    ref("U7", date: instant.addingTimeInterval(1)), ref("U1"), ref("U7", session: "missing")] {
            precondition(flow.related(to: bad).isEmpty)
        }
        let invalid = [ref("U7", role: "assistant"), ref("U7", version: 2), ref("U7", original: "other"),
                       ref("U7", item: ""), ref("U7", session: "missing"), ref(""), ref("U7", text: ""),
                       ref("U7", date: instant.addingTimeInterval(-100))]
        for bad in invalid {
            let broken = Reading.Snapshot(sessions: [a], changes: [event("broken", [native, bad], reviewed: true)])
            precondition(SessionFlowEvidence(snapshot: broken).rows(for: a.originalID).isEmpty)
        }
        let withdrawn = SessionFlowEvidence(snapshot: .init(sessions: [a], changes: changes))
        precondition(withdrawn.rows(for: a.originalID).map(\.id) == ["change"] && withdrawn.related(to: project).isEmpty)
        let duplicate = SessionFlowEvidence(snapshot: .init(sessions: [a, a], changes: changes))
        precondition(duplicate.groups(for: a.originalID).isEmpty)
        let first = event("first", [native]), second = event("second", [ref("U7", pointer: "turn-000000003")])
        let conflict = SessionFlowEvidence(snapshot: .init(sessions: [a], changes: [first, second]))
        precondition(conflict.related(to: ref("U7")).isEmpty)
        precondition(conflict.related(to: native).map(\.id) == ["first"])
        let legacyOnly = SessionFlowEvidence(snapshot: .init(sessions: [a], changes: [event("old", [ref("U7")])]))
        precondition(legacyOnly.related(to: native).map(\.id) == ["old"])
        precondition(legacyOnly.related(to: summary).isEmpty)
        let malformed = [event("mask", [ref("U5", text: "此处仅保留引用位置。")]),
                         event("crossed", [native, other]), event("late", [ref("U5", date: instant.addingTimeInterval(1))])]
        let incomplete = SessionFlowEvidence(snapshot: .init(sessions: [a, b], changes: malformed))
        precondition(incomplete.rows(for: a.originalID).isEmpty && incomplete.rows(for: b.originalID).isEmpty)
        print("PASS  Session flow layers, exact citations, isolated originals, version checks and withdrawal")
    }
}
