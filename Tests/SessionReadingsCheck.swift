import Foundation

/// Synthetic projections only. Never point a test reader at the user's archive.
@main enum SessionReadingsCheck {
    private static func checkResearchMethods() {
        typealias Method = SessionReadings.Method
        func example(_ id: String, _ day: Int, _ topic: String, _ text: String) -> Method {
            let date = Date(timeIntervalSince1970: Double(day) * 86_400)
            let ref = SessionReadings.Reference(sessionID: id, originalID: "note-" + id, agent: "Notes",
                label: "U1", quote: "Evidence " + id, date: date, item: id, version: 1, pointer: nil, role: "user")
            return Method(id: id, title: "Test exposure", topic: topic, purpose: "Photograph at dusk",
                          steps: ["Measure the light", text], checks: ["Compare shadows"], date: date, refs: [ref])
        }
        let old = example("early", 1, "Coast", "Use a tripod")
        let latest = example("latest", 3, "coast", "Shield the lens")
        let other = example("unrelated", 2, "Mountain", "Use a timer")
        let source = [latest, other, old]
        let methods = ResearchMethods(source, before: nil)
        guard methods.series.count == 2, let first = methods.series.first,
              first.versions.map(\.id) == [latest.id, old.id],
              first.versions.first?.steps == latest.steps,
              methods.matches("TRIPOD").first?.preferred == old,
              methods.matches("tripod").first?.versions.count == 2,
              methods.matches("Evidence early").first?.preferred == old,
              methods.matches("Mountain").map(\.preferred) == [other],
              methods.matches("dusk").count == 2, methods.matches("shadows").count == 2 else {
            fatalError("Research methods must keep order, sources, topic boundaries and matching revisions")
        }
        let past = ResearchMethods(source, before: latest.date)
        guard past.matches("shield").isEmpty, past.matches("Coast").first?.versions == [old],
              ResearchMethods([], before: nil).matches("").isEmpty else {
            fatalError("A future or withdrawn method was visible")
        }
    }

    static func main() async throws {
        checkResearchMethods()
        let locked = await SessionReadings.load(canPresent: { false })
        precondition(locked.sessions.isEmpty && locked.changes.isEmpty)
        let sid = "0123456789abcdef", first = "2025-04-01 23:59:00", last = "2025-04-02 00:01:00"
        let firstRef = [sid, first, "U5", "周末走东边的路线"]
        let lastRef = [sid, last, "U7", "最后改走西边的路线"]
        let turns = [Array(firstRef.dropFirst()), Array(lastRef.dropFirst())]
        let reading: [String: Any] = [
            "id": sid, "key": "session-example", "agent": "Test", "title": "周末路线",
            "item": "item-example", "version": 3,
            "summary": "最后选了西边。", "count": 2, "first": 1743523140, "end": 1743523260,
            "refs": [["label": "U1", "at": 1743523260, "quote": "最后改走西边的路线", "pointer": "turn-1", "role": "user"]],
            "turns": turns
        ]
        func event(_ id: String, _ refs: [[String]]) -> [String: Any] {
            ["id": id, "kind": "决定", "topic": "出行", "title": "周末路线", "summary": "路线调整。", "refs": refs]
        }
        func project(_ rows: [[String: Any]], _ refs: [[String]],
                     paths: [[String: Any]] = []) throws -> SessionReadings.Snapshot {
            var perspective = event("topic-reading", [lastRef])
            perspective["kind"] = "profile"
            let data = try JSONSerialization.data(withJSONObject: [
                "sessions": rows, "reviewed": [event("checked", refs)],
                "perspectives": [perspective] + paths,
                "automatic": [event("candidate", [lastRef]), event("older", [firstRef])]
            ])
            return try SessionReadings.decode(data)
        }

        let result = try project([reading], [lastRef, firstRef])
        guard let item = result.sessions.first, let change = result.changes.first else {
            fatalError("Missing current session or reviewed change")
        }
        precondition(item.originalID == "session-example" && item.end.timeIntervalSince(item.first) == 120)
        precondition(item.date == item.end && item.refs.first?.label == "U1")
        precondition(result.changes.count == 1 && change.reviewed && change.date == item.end)
        precondition(change.refs.map(\.label) == ["U5", "U7"])
        precondition(change.refs.allSatisfy { $0.originalID == item.originalID && $0.sessionID == sid })
        var refreshed = reading
        refreshed["turns"] = [["2025-04-01 11:59:00-04:00", "U5", firstRef[3]],
                              ["2025-04-01 16:01:00+00:00", "U7", lastRef[3]]]
        let migrated = try project([refreshed], [lastRef, firstRef])
        precondition(migrated.changes == result.changes && migrated.sessions == result.sessions)
        let source = [SessionTurn(role: "user", text: firstRef[3], at: 1743523140),
                      SessionTurn(role: "user", text: lastRef[3], at: 1743523260)]
        precondition(item.refs[0].citedTurn(in: source) == 1)
        precondition(change.refs[1].citedTurn(in: source) == 1)
        precondition(change.refs[1].citedTurn(in: source + [source[1]]) == nil)
        precondition(result.perspectives.count == 1 && !result.perspectives[0].reviewed)
        precondition(result.perspectives[0].path == nil && change.path == nil)
        var path = event("path-trip", [lastRef, firstRef])
        path["kind"] = "project"
        path["stage"] = "调整"
        path["background"] = "原定东线。"
        path["next"] = "确认西线。"
        var goal = event("path-goal", [firstRef])
        goal["kind"] = "goal"
        goal["stage"] = "目标"
        goal["background"] = ""
        goal["next"] = ""
        let paths = try project([reading], [lastRef, firstRef], paths: [path, goal, path])
        let link: [String: Any] = ["id": "structure-1", "kind": "serves", "source": "周末路线", "target": "周末路线",
            "reason": "完成周末路线规划", "refs": [lastRef, firstRef]]
        let method: [String: Any] = ["id": "structure-2", "kind": "method", "title": "路线调研", "topic": "出行",
            "purpose": "确定徒步线路", "steps": ["查看东线", "比较西线"], "checks": ["确认方向"], "refs": [lastRef]]
        func structure(_ links: [[String:Any]], _ methods: [[String:Any]]) throws -> SessionReadings.Snapshot {
            try SessionReadings.decode(JSONSerialization.data(withJSONObject: [
                "sessions": [reading], "reviewed": [], "automatic": [], "relations": links, "methods": methods
            ] as [String: Any]))
        }
        let graph = try structure([link, link], [method, method])
        precondition(graph.relations.count == 1 && graph.relations.first?.date == item.end)
        precondition(graph.methods.count == 1 && graph.methods.first?.steps == ["查看东线", "比较西线"])
        for evidence in [[], [firstRef, firstRef], [firstRef, ["removed", last, "U7", lastRef[3]]],
                         [[sid, last, "U7", "错引的依据"]]] {
            var badLink = link, badMethod = method
            badLink["refs"] = evidence
            badMethod["refs"] = evidence
            let rejected = try structure([badLink], [badMethod])
            precondition(rejected.methods.isEmpty && rejected.relations.isEmpty)
        }
        var cyclic = link, emptyStep = method
        cyclic["kind"] = "partOf"
        emptyStep["steps"] = ["查看东线", " "]
        let invalid = try structure([cyclic], [emptyStep])
        precondition(invalid.relations.isEmpty && invalid.methods.isEmpty)
        precondition(paths.perspectives.count == 3 && paths.changes == result.changes)
        guard let step = paths.perspectives.first(where: { $0.id == "path-trip" }) else {
            fatalError("Missing project path")
        }
        precondition(!step.reviewed && step.date == item.end && step.refs.map(\.label) == ["U5", "U7"])
        precondition(step.path == SessionReadings.PathInfo(stage: "调整", background: "原定东线。", next: "确认西线。"))
        let earlier = DateInterval(start: item.first, end: item.end)
        precondition(paths.directory.tracks(for: "project", reviewedOnly: false, in: earlier, query: "").isEmpty)
        precondition(paths.directory.tracks(for: "goal", reviewedOnly: false, in: earlier, query: "")
            .first?.steps.first?.path?.stage == "目标")
        var other = reading
        other["id"] = "another-session"
        other["key"] = "another-key"
        other["item"] = "another-item"
        for refs in [[], [firstRef, firstRef], [firstRef, lastRef, firstRef, lastRef],
                     [firstRef, ["another-session", last, "U7", lastRef[3]]],
                     [firstRef, [sid, last, "U7", "已修改的原文"]], [firstRef, [sid]]] {
            var bad = path
            bad["refs"] = refs
            let rejected = try project([reading, other], [lastRef, firstRef], paths: [bad])
            precondition(rejected.perspectives == result.perspectives)
        }
        for field in ["stage", "background", "next"] {
            var missing = goal
            missing.removeValue(forKey: field)
            let rejected = try project([reading], [lastRef], paths: [missing])
            precondition(rejected.perspectives == result.perspectives)
        }
        for (key, value) in [("kind", "profile"), ("stage", "未知"), ("summary", " ")] {
            var bad = goal
            bad[key] = value
            let rejected = try project([reading], [lastRef], paths: [bad])
            precondition(rejected.perspectives == result.perspectives)
        }
        precondition(item.activityTimes == [item.first, item.end])
        precondition(item.readingDate(in: nil) == item.first)
        precondition(item.readingDate(in: DateInterval(start: item.end, duration: 60)) == item.end)
        precondition(item.readingDate(in: DateInterval(start: item.first.addingTimeInterval(1), end: item.end)) == nil)
        let continuation = DateInterval(start: item.end, duration: 60)
        let summaries = try ReadingIndex(.init(revision: result.id, layer: .summaries, interval: continuation,
                                               term: "test"), snapshot: result)
        precondition(summaries.rows.map(\.date) == [item.end])
        precondition(result.sessions[summaries.rows[0].offset].id == sid)
        let mixed = try project([reading], [firstRef])
        let pending = try ReadingIndex(.init(revision: mixed.id, layer: .changes, interval: continuation,
                                            term: "出行"), snapshot: mixed)
        precondition(pending.rows.isEmpty && pending.pending.map(\.id) == ["candidate"])
        let reviewed = try ReadingIndex(.init(revision: mixed.id, layer: .changes,
                                             interval: DateInterval(start: item.first, end: item.end),
                                             term: "调整"), snapshot: mixed)
        precondition(reviewed.rows.map(\.id) == ["checked"] && reviewed.pending.isEmpty)
        let track = PerspectiveReader.Track(id: "topic", label: "Topic", steps: result.perspectives)
        let before = DateInterval(start: item.first, end: item.end)
        let quiet = DateInterval(start: item.end.addingTimeInterval(86400), duration: 86400)
        precondition(track.visible(in: before).isEmpty && track.visible(in: quiet).count == 1)
        let future = SessionReadings.Change(id: "newer", topic: track.steps[0].topic, kind: track.steps[0].kind,
                                           title: "Future revision", summary: "Unpublished",
                                           date: quiet.end, reviewed: false, refs: [])
        let revisions = Array(track.steps) + [future]
        let directory = PerspectiveIndex(perspectives: revisions, changes: [])
        func tracks(_ span: DateInterval?, _ query: String) -> [PerspectiveIndex.Track] {
            directory.tracks(for: future.kind, reviewedOnly: false, in: span, query: query)
        }
        let now = tracks(nil, "")
        precondition(now.count == 1 && now.first?.steps.first == future)
        let past = tracks(quiet, "")
        precondition(past.count == 1 && past.first?.steps == track.steps)
        precondition(tracks(quiet, "Unpublished").isEmpty)
        let revisionDay = DateInterval(start: Dates.cal.startOfDay(for: future.date), duration: 86400)
        let history = now[0].path(in: revisionDay)
        precondition(history.first == future && history.last == track.steps.first)
        let decisions = SessionReadings.Snapshot(sessions: [], changes: [future])
        precondition(decisions.changeSeries == nil)
        precondition(decisions.directory.tracks(for: "project", reviewedOnly: true, in: nil, query: "").isEmpty)
        // Scrolling an unfiltered feed moves the cursor without filtering the feed.
        var lens = MemoryLens(anchor: Dates.shift(item.end, -1))
        precondition(lens.interval == nil && track.visible(in: lens.axisInterval).isEmpty)
        lens.anchor = item.end
        precondition(track.visible(in: lens.axisInterval).count == 1)
        lens.selectRange(from: item.first, through: item.end)
        precondition(lens.axisInterval == lens.interval)

        // A current surviving reference must never expose a summary with a second revoked one.
        for missing in [["removed", last, "U7", lastRef[3]], [sid, first, "U7", lastRef[3]],
                        [sid, last, "U1", lastRef[3]], [sid, last, "U7", "旧版已更改的文字"],
                        [sid, last, "U7", ""], [sid, last, "A7", lastRef[3]], [sid]] {
            let pruned = try project([reading], [firstRef, missing])
            precondition(pruned.changes.map(\.id) == ["candidate", "older"])
            precondition(pruned.changes.allSatisfy { !$0.reviewed })
        }
        var ambiguous = reading
        ambiguous["turns"] = turns + [turns[1]]
        let exact = try project([ambiguous], [lastRef])
        precondition(exact.changes.map(\.id) == ["older"])
        precondition(exact.perspectives.isEmpty)

        var incomplete = reading
        incomplete["refs"] = []
        for rows in [[], [incomplete], [reading, reading]] {
            let hidden = try project(rows, [firstRef])
            precondition(hidden.sessions.isEmpty && hidden.changes.isEmpty && hidden.perspectives.isEmpty)
        }
        print("PASS  scoped readings, original identity, cross-day evidence, stale and ambiguous references")
    }
}
