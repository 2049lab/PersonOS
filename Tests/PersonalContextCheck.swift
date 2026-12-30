import Foundation

enum PersonalContextCheck {
    private static func check(_ valid: Bool, _ failure: String) throws {
        if !valid { throw LocalFailure(failure) }
    }

    static func run() throws {
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            MemoryLens.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        }
        let now = date(2024, 2, 29), older = date(2023, 10, 1)
        let week = MemoryLens(scale: .week, anchor: now)
        try check(week.includes(date(2024, 3, 3)) && !week.includes(date(2024, 3, 4)), "Week boundary")
        let end = week.interval!.end
        try check(week.includes(end.addingTimeInterval(-0.1)) && !week.includes(end), "Half-open interval")
        let newYear = MemoryLens(scale: .week, anchor: date(2025, 1, 1))
        try check(newYear.includes(date(2024, 12, 30)), "A week can cross years")
        var lens = MemoryLens(scale: .day, anchor: now)
        lens.selectRange(from: date(2025, 1, 3), through: date(2024, 12, 29))
        try check(lens.scale == .all && !lens.isPoint && lens.includes(date(2024, 12, 29)) &&
                  !lens.includes(date(2025, 1, 4)), "Cross-year brushing is inclusive in either direction")
        try check(lens.feedDays(["2025-01-04", "2024-12-29"]) == ["2024-12-29"], "Feed bounds")
        lens.selectDay(now)
        let day = lens
        var midnight = MemoryLens(anchor: now)
        let crossDay = DateInterval(start: Dates.shift(now, 11, .hour), duration: 7200)
        midnight.frame(crossDay, focus: crossDay.start)
        try check(midnight.includes(now) && midnight.includes(Dates.shift(now, 1)),
                  "A short chart crossing midnight must include both visible dates")
        lens.selectRange(from: now, through: now)
        try check(day == lens && lens.feedDays(["2024-02-29", "2024-03-01"]) == ["2024-02-29"] &&
                  lens.collectionInterval!.contains(older), "One day uses the same selection as every other range")
        lens.setScale(.month)
        try check(lens.selection == nil && lens.includes(now) && !lens.includes(older), "Zoom retains focus")
        try check(MemoryTab.sections.map(\.title) == ["项目与目标", "画像", "知识"] &&
                  MemoryTab.manual(.project).section == 0 &&
                  MemoryTab.manual(.project).section == MemoryTab.manual(.goal).section &&
                  MemoryTab.manual(.person).section == MemoryTab.manual(.profile).section &&
                  MemoryTab.manual(.cognition).section == MemoryTab.knowledge.section, "Memory navigation")
        func goal(_ name: String, scale: MemoryScale, parents: [MemoryEntry] = []) -> MemoryEntry {
            let value = MemoryEntry(.goal)
            var fact = value.latest
            fact.name = name
            fact.date = older
            fact.horizon = GoalHorizon(scale: scale, anchor: now)
            fact.relations = parents.map { ContextRelation(kind: .partOf, target: $0.id) }
            return value.corrected(fact, savedAt: older)
        }
        let life = goal("Make time for family", scale: .all)
        let coast = goal("Learn about the coast", scale: .year, parents: [life])
        let album = goal("Print an album", scale: .year, parents: [life])
        let walk = goal("Photograph the cove", scale: .week, parents: [coast, album])
        let today = goal("Meet at the jetty", scale: .day, parents: [walk])
        let unrelated = goal("Tune a bike", scale: .day)
        var project = MemoryEntry(.project)
        project.latest.name = "February field visit"
        project.latest.relations = [ContextRelation(kind: .serves, target: walk.id)]
        let records = [life, coast, album, walk, today, unrelated, project]
        try checkProjectHistory(parent: walk, from: older, to: now)
        let overview = ProjectTimeline(entries: records, snapshot: .empty, interval: nil)
        let expanded = overview.rows(collapsed: [], query: "")
        try check(Set(expanded.map(\.id)).count == records.count && expanded.count == records.count,
                  "Multi-parent goals must have exactly one lane")
        try check(overview.lanes[walk.id.uuidString]?.relations.count == 2 &&
                  overview.lanes[project.id.uuidString]?.supports == true, "Lost explicit support or a second parent")
        let collapsed = overview.rows(collapsed: [life.id.uuidString], query: "")
        try check(Set(collapsed.map(\.id)) == Set([life, unrelated].map { $0.id.uuidString }),
                  "Folding should hide descendants without hiding other roots")
        let searchRows = overview.rows(collapsed: [life.id.uuidString], query: "field visit")
        try check(searchRows.map(\.id) == [life, coast, walk, project].map { $0.id.uuidString },
                  "Search must reveal a path through folded parents")
        var moved = walk.latest
        moved.relations = [.init(kind: .partOf, target: unrelated.id)]
        moved.name = "Newer name"
        let revision = walk.corrected(moved, savedAt: now)
        let past = ProjectTimeline(entries: [life, coast, album, revision, unrelated, project],
                                   snapshot: .empty, interval: DateInterval(start: older, end: now))
        try check(past.lanes[walk.id.uuidString]?.title == walk.latest.name &&
                  past.lanes[walk.id.uuidString]?.parents.first == coast.id.uuidString &&
                  past.lanes[project.id.uuidString] == nil, "Future name, relationship or undated entry leaked")
        var malformed = life
        malformed.latest.relations = [.init(kind: .partOf, target: coast.id)]
        let cyclic = ProjectTimeline(entries: [malformed, coast], snapshot: .empty, interval: nil)
        try check(cyclic.rows(collapsed: [], query: "").count == 2, "Cycle in historical data lost a lane")
        try checkClues(start: older, end: now)
        try checkAutomaticHistory(start: older, end: now)
        try checkAutomaticRelationships(start: older, end: now)
        let graph = PersonalContext(records)
        try check(graph.upstream(of: today.id).map(\.id) == [walk.id, coast.id, album.id, life.id],
                  "Two branches meeting at one goal should return it exactly once")
        try check(graph.neighbors(of: unrelated.id).isEmpty, "Overlap is not evidence of a relationship")
        try check(graph.neighbors(of: walk.id).contains { $0.kind == .serves && $0.incoming && $0.entry.id == project.id },
                  "A project can advance a goal without being its subgoal")
        try check(week.matches(walk) && week.matches(today) && !week.matches(life), "Zoom must preserve distinct horizons")
        try check(!MemoryLens(scale: .year, anchor: older).matches(today), "Observation time is not intended time")
        var cycle = life
        cycle.latest.relations = [ContextRelation(kind: .partOf, target: today.id)]
        try check(graph.validate(cycle) != nil && graph.validate(project) == nil, "Graph cycle guard")
        let removed = PersonalContext(graph.removing(coast.id))
        try check(!removed.upstream(of: today.id).contains { $0.id == coast.id }, "Deleted relation resurfaced")
        var changed = today.latest
        changed.relations = []
        changed.state = "已暂停"
        changed.date = older  // Backfilling the event date must not rewrite what we knew before the edit.
        let revised = today.corrected(changed, savedAt: now)
        let before = PersonalContext([revised, walk], knownAt: now.addingTimeInterval(-1))
        try check(before.upstream(of: today.id).count == 1 && PersonalContext([revised, walk]).upstream(of: today.id).isEmpty,
                  "Revision history must retain the previous graph")
        var completed = today.latest
        completed.completedStep = today.latest.pending
        completed.pending = ""
        try check(today.corrected(completed).latest.state == today.latest.state,
                  "A finished action does not prove goal completion")
        let original = POReference(POEvidence(id: "example", title: "Field note", text: "", source: "note", date: now))
        let extended = PersonalContext.appending([original, original], to: today, at: now)
        try check(extended.latest.links.count == 1 && extended.prior.count == 1 &&
                  extended.latest.relations == today.latest.relations && extended.latest.state == today.latest.state &&
                  PersonalContext.appending([original], to: extended, at: end).latest.id == extended.latest.id,
                  "New evidence must not silently change a goal or duplicate a revision")
        let restored = try JSONDecoder().decode([MemoryEntry].self, from: JSONEncoder().encode(records))
        try check(PersonalContext(restored).upstream(of: today.id).count == 4, "Round trip lost relationships")
        try checkHistory(in: week.interval!, edit: now, originalDate: older)
        try check(MemoryTab.tools == [.summaries, .changes, .stories, .insights] &&
                  MemoryTab.tools.allSatisfy { $0.section == nil } &&
                  MemoryTab.sections.enumerated().allSatisfy { i, group in group.tabs.allSatisfy { $0.section == i } },
                  "Grouped memory navigation lost a secondary destination")
        print("PASS  Personal context hierarchy, multiple goals, corrections, explicit periods and evidence")
    }

    private static func checkProjectHistory(parent: MemoryEntry, from start: Date, to end: Date) throws {
        let draft = MemoryEntry(.project)
        var first = draft.latest
        first.name = "Fieldwork"
        first.summary = "A first visit"
        first.context = "Before the rainy season"
        first.relations = [ContextRelation(kind: .serves, target: parent.id)]
        let saved = draft.corrected(first, savedAt: start)
        var next = saved.latest
        next.name = "Resurvey"
        next.context = "After the storm"
        next.pending = "Inspect the bridge"
        next.relations = []
        let revised = saved.corrected(next, savedAt: end)
        let past = ProjectTimeline(entries: [parent, revised], snapshot: .empty,
                                   interval: .init(start: start, end: end))
        guard let lane = past.lanes[draft.id.uuidString] else { throw LocalFailure("Missing past project") }
        let pastBrief = ProjectBrief(lane: lane, timeline: past)
        try check(lane.title == first.name && pastBrief.fields.contains { $0.text == first.context } &&
                  pastBrief.related.contains { $0.entry.id == parent.id } &&
                  !pastBrief.question.contains(next.name) && !pastBrief.question.contains(first.context) &&
                  pastBrief.question.contains(Dates.day(end.addingTimeInterval(-0.001))) &&
                  past.rows(collapsed: [], query: "Inspect").isEmpty, "Future detail in a historical brief")
        let current = ProjectTimeline(entries: [parent, revised], snapshot: .empty, interval: nil)
        let rows = current.rows(collapsed: [], query: "rainy season")
        try check(rows.count == 1 && rows.first?.lane.matchingStep("rainy season")?.id == saved.latest.id.uuidString,
                  "Find must locate the revision that supplies the background")
    }

    private static func checkClues(start: Date, end: Date) throws {
        let citation = SessionReadings.Reference(sessionID: "mock-session", originalID: "mock-origin",
            agent: "Notes", label: "U1", quote: "Before the ferry leaves", date: start,
            item: "mock-item", version: 1, pointer: nil, role: "user")
        func clue(_ id: String, _ kind: String, _ date: Date) -> SessionReadings.Change {
            .init(id: id, topic: "Field trip", kind: kind, title: "Observation " + id,
                  summary: "Short note", date: date, reviewed: true, refs: [citation])
        }
        let shared = clue("shared", "委托", start)
        let changes = [shared, clue("project", "决定", start.addingTimeInterval(10)), clue("goal", "意向", end)]
        let snapshot = SessionReadings.Snapshot(sessions: [], changes: changes)
        let period = DateInterval(start: start, end: end)
        let board = ProjectTimeline(entries: [], snapshot: snapshot, interval: period)
        let rows = board.rows(collapsed: [], query: "")
        try check(!board.rows(collapsed: [], query: "Short note").isEmpty, "Find a step by its summary")
        guard let topic = board.rows(collapsed: [], query: "ferry").first?.lane else {
            throw LocalFailure("Missing quote search result")
        }
        let brief = ProjectBrief(lane: topic, timeline: board)
        try check(brief.sourceCount == 1 && brief.related.isEmpty &&
                  !brief.question.contains(citation.quote) && !brief.question.contains(citation.originalID),
                  "Count each original once and keep the handoff free of citations and internal IDs")
        guard rows.count == 3, rows[0].lane.isTopic, rows[1].depth == 1, rows[2].depth == 1,
              board.count == 2, board.saved == 0, rows[0].lane.steps.count == 2,
              rows.allSatisfy({ $0.lane.relations.isEmpty }) else { throw LocalFailure("Topic or shared event counted as a saved link") }
        let plot = TimelinePlot(series: [], viewport: .init(window: period, domain: period),
                                width: 800, range: nil, hover: nil, compact: true)
        let marks = ProjectMark.positions(rows[0].lane.steps, in: plot)
        guard marks.count == 1, marks[0].steps.map(\.id) == ["shared", "project"],
              snapshot.directory.activity.count(in: period) == 2 else { throw LocalFailure("Dense or boundary event dropped") }
        print("PASS  nested project and goal lanes, rollups, shared changes, dated links, folding and search")
    }

    private static func checkAutomaticHistory(start: Date, end: Date) throws {
        typealias Change = SessionReadings.Change
        func event(_ id: String, _ stage: String, at date: Date, topic: String = "Field work",
                   kind: String = "project", background: String = "", next: String = "") -> Change {
            let source = SessionReadings.Reference(sessionID: id, originalID: "note-" + id, agent: "Notes",
                label: "U1", quote: "Excerpt " + id, date: date, item: id, version: 1, pointer: nil, role: "user")
            return Change(id: id, topic: topic, kind: kind, title: "Observation " + id,
                          summary: "Summary " + id, date: date, reviewed: false, refs: [source],
                          path: .init(stage: stage, background: background, next: next))
        }
        let origin = event("origin", "目标", at: start, background: "Unmapped beaches", next: "Check tides")
        let choice = event("choice", "决定", at: Dates.shift(start, 2), next: "Rent cameras")
        let update = event("update", "进展", at: Dates.shift(start, 5), next: "Print charts")
        let finished = event("future", "完成", at: end)
        let other = event("other", "约束", at: Dates.shift(start, -1), topic: "Harbor")
        let snapshot = SessionReadings.Snapshot(sessions: [], changes: [],
                                                perspectives: [finished, update, other, origin, choice])
        let past = ProjectTimeline(entries: [], snapshot: snapshot,
                                   interval: DateInterval(start: Dates.shift(start, 3), end: end))
        guard let lane = past.rows(collapsed: [], query: "").first?.lane else {
            throw LocalFailure("Missing project history")
        }
        let brief = ProjectBrief(lane: lane, timeline: past)
        let text = brief.fields.map(\.text)
        try check(lane.steps.map(\.id) == ["origin", "choice", "update"] &&
                  lane.steps.last?.label == "进展" && brief.sourceCount == 3 &&
                  brief.fields.allSatisfy { $0.stepID != nil } &&
                  Set(brief.fields.compactMap(\.stepID)) == ["origin", "choice", "update"],
                  "Order the visible path by evidence and point each field back to its step")
        try check(text.contains("Unmapped beaches") && text.contains("Print charts") &&
                  !text.contains("Rent cameras") && !text.contains("Check tides") &&
                  past.rows(collapsed: [], query: "future").isEmpty &&
                  lane.matchingStep("beaches")?.id == "origin" && lane.matchingStep("cameras")?.id == "choice",
                  "Keep historical actions searchable without promoting them to current work")
        let window = DateInterval(start: update.date, end: end)
        let plot = TimelinePlot(series: [], viewport: .init(window: window, domain: window),
                                width: 800, range: nil, hover: nil, compact: true)
        let marks = ProjectMark.positions(lane.steps, in: plot)
        try check(marks.count == 1 && marks[0].caption.hasPrefix("进展") &&
                  ProjectMark.previous(lane.steps, before: update.date)?.id == choice.id,
                  "Narrowed timeline must retain the prior event and show the stage at its left boundary")
        let current = ProjectTimeline(entries: [], snapshot: snapshot, interval: nil)
        let latest = ProjectBrief(lane: current.lanes[lane.id]!, timeline: current)
        try check(!latest.fields.contains { $0.text == "Print charts" } &&
                  latest.fields.contains { $0.stepID == "future" }, "An old next step survived completion")
        let goal = event("aim", "目标", at: start, kind: "goal")
        let grouped = ProjectTimeline(entries: [], snapshot: .init(sessions: [], changes: [],
                                      perspectives: [goal, origin, choice]), interval: nil)
        let topic = grouped.rows(collapsed: [], query: "")[0].lane
        try check(topic.isTopic && topic.children.count == 2 && grouped.saved == 0 &&
                  ProjectBrief(lane: topic, timeline: grouped).related.isEmpty,
                  "A shared topic must not create a project-to-goal relationship")
        let overview = ProjectBrief(lane: topic, timeline: grouped)
        try check(overview.fields.contains { $0.text == "Unmapped beaches" && $0.stepID == "origin" } &&
                  overview.fields.contains { $0.text == "Rent cameras" && $0.stepID == "choice" },
                  "A parent lane should explain the project without claiming the goal is its purpose")
        let sameDay = event("other-detail", "决定", at: other.date, topic: "Harbor")
        let board = ProjectTimeline(entries: [], snapshot: .init(sessions: [], changes: [],
                                    perspectives: [other, sameDay, goal, origin, choice]), interval: nil)
        try check(board.roots.first == topic.id && board.roots.count == 2,
                  "Keep sustained histories ahead of isolated conversations while retaining both")
    }

    private static func checkAutomaticRelationships(start: Date, end: Date) throws {
        typealias Source = SessionReadings.Reference
        typealias Edge = SessionReadings.Relation
        func source(_ id: String, _ date: Date) -> Source {
            Source(sessionID: id, originalID: "source-" + id, agent: "Notes", label: "U1",
                   quote: "Evidence for " + id, date: date, item: id, version: 1, pointer: nil, role: "user")
        }
        func edge(_ id: String, _ kind: String, _ a: String, _ b: String, at: Date) -> Edge {
            Edge(id: id, kind: kind, source: a, target: b, reason: "Reason for " + id,
                 date: at, refs: [source(id, at)])
        }
        func observation(_ title: String, kind: String = "project") -> SessionReadings.Change {
            let id = kind + "-" + title
            return .init(id: id, topic: title, kind: kind, title: "Record " + title, summary: "In progress",
                         date: start, reviewed: false, refs: [source(id, start)],
                         path: .init(stage: "进展", background: "", next: "Next " + title))
        }
        let old = observation("Cove"), visit = observation("Trip"), goal = observation("Trip", kind: "goal")
        let later = Dates.shift(start, 4)
        let edges = [
            edge("alias", "alias", "ＣＯＶＥ", "Sea View", at: later),
            edge("rename", "alias", "SeaView", "Trip", at: later),
            edge("parent", "partOf", "项目 · Trip", "Coast", at: later),
            edge("primary", "serves", "Coast", "目标 · Album", at: later),
            edge("extra", "serves", "Cove", "Archive", at: later),
            edge("later", "partOf", "Coast", "Future", at: end)
        ]
        let singleDay = (0..<40).map { observation("One-off \($0)") }
        let snapshot = SessionReadings.Snapshot(sessions: [], changes: [],
                                                perspectives: [old, visit, goal] + singleDay, relations: edges)
        let before = ProjectTimeline(entries: [], snapshot: snapshot, interval: .init(start: start, end: later))
        try check(before.rows(collapsed: [], query: "Coast").isEmpty &&
                  before.lanes.values.contains { $0.title == "Cove" }, "Alias or parent leaked before its evidence")
        let graph = ProjectTimeline(entries: [], snapshot: snapshot, interval: .init(start: start, end: end))
        guard let merged = graph.lanes.values.first(where: { $0.kind == .project && $0.title == "Trip" }),
              let album = graph.lanes.values.first(where: { $0.title == "Album" }),
              let archive = graph.lanes.values.first(where: { $0.title == "Archive" }) else {
            throw LocalFailure("Inferred relation-only endpoints missing")
        }
        let path = graph.rows(collapsed: graph.automaticGroups, query: "Cove")
        try check(Array(path.prefix(3)).map(\.lane.title) == ["Album", "Coast", "Trip"] &&
                  path.filter { $0.lane.id == merged.id }.count == 1 &&
                  merged.parents.count == 2 && merged.parents.contains(archive.id),
                  "Searching a folded alias should preserve ancestry and secondary goals")
        try check(merged.steps.contains { $0.id == old.id } && merged.steps.contains { $0.id == visit.id } &&
                  !merged.steps.contains { $0.id == goal.id } &&
                  ProjectBrief(lane: merged, timeline: graph).fields.contains { $0.text == "Next Trip" } &&
                  archive.steps.contains { $0.change?.refs.first?.originalID == "source-extra" } &&
                  graph.rows(collapsed: [], query: "Future").isEmpty,
                  "Preserve both histories, their actual evidence and the unrelated goal")
        let top = graph.rows(collapsed: graph.automaticGroups, query: "", roots: graph.featured)
        try check(top.first?.id == album.id && top.count < 15 && !graph.isolated.isEmpty &&
                  top.first?.origins[old.id] == merged.id &&
                  graph.rows(collapsed: graph.automaticGroups, query: "One-off 39").count == 1,
                  "Compact overview must retain searchable one-offs and folded child markers")
        let conflicts = [
            edge("a", "alias", "Cove", "Trip", at: later), edge("b", "alias", "Cove", "Dock", at: later),
            edge("c", "partOf", "Dock", "Pier", at: start), edge("d", "partOf", "Pier", "Dock", at: later)
        ]
        let unsafe = ProjectTimeline(entries: [], snapshot: .init(sessions: [], changes: [],
            perspectives: [old, visit], relations: conflicts), interval: nil)
        let all = unsafe.rows(collapsed: [], query: "")
        try check(all.count == unsafe.lanes.count && Set(all.map(\.id)).count == all.count &&
                  all.contains { $0.lane.title == "Cove" && $0.lane.steps.contains { $0.id == old.id } },
                  "Ambiguous aliases or circular parents lost a source")
        let support = edge("shared-name", "serves", "Trip", "Trip", at: later)
        let named = ProjectTimeline(entries: [], snapshot: .init(sessions: [], changes: [],
            perspectives: [visit, goal], relations: [support]), interval: nil)
        let pair = named.rows(collapsed: [], query: "")
        try check(pair.count == 2 && pair[0].lane.kind == .goal && pair[0].lane.goalTitle == goal.title &&
                  pair[1].lane.kind == .project && pair[1].lane.supports && pair[1].lane.parents == [pair[0].id] &&
                  pair[1].lane.steps.last?.change?.title != "Trip 支持 Trip" &&
                  named.rows(collapsed: named.automaticGroups, query: "").first?.lane.goalTitle == goal.title,
                  "Explicit namesake support needs two typed lanes and the goal's own wording")
    }

    private static func checkHistory(in interval: DateInterval, edit: Date, originalDate: Date) throws {
        // Every fact has the same backdated event date. Only the save clock distinguishes versions.
        var fact = InsightFact(date: originalDate, name: "Schedule", state: "Draft", focus: "Obsolete")
        let first = MemoryEntry(.profile).corrected(fact, savedAt: originalDate)
        fact.focus = "Morning"
        let baseline = first.corrected(fact, savedAt: interval.start.addingTimeInterval(-1))
        fact.focus = "Noon"
        let midnight = baseline.corrected(fact, savedAt: interval.start)
        fact.focus = "Evening"
        let later = POReference(POEvidence(id: "later", title: "Future source", text: "", source: "note", date: interval.end))
        fact.links = [later]
        let closing = midnight.corrected(fact, savedAt: edit)
        fact.focus = "Next week"
        let latest = closing.corrected(fact, savedAt: interval.end)
        var undated = MemoryEntry(.project)
        undated.latest.name = "Legacy entry"
        let records = [latest, undated]
        let snapshot = PersonalContext(records, knownAt: interval.end)
        guard snapshot.entries.count == 1, let entry = snapshot.entries.first,
              entry.latest.id == closing.latest.id, entry.latest.links.isEmpty,
              PersonalContext(records).entries.count == 2, latest.latest.links == [later] else {
            throw LocalFailure("A cutoff must hide future sources, later saves and undated entries without modifying them")
        }
        let comparison = MemoryPeriod(entry, during: interval)
        guard comparison.opening?.id == baseline.latest.id, comparison.closing?.id == closing.latest.id,
              comparison.revisionCount == 2, comparison.saves.map(\.id) == [closing.latest.id, midnight.latest.id],
              entry.matchesText("Morning", during: interval), entry.matchesText("Noon", during: interval),
              !entry.matchesText("Obsolete", during: interval), !entry.matchesText("Next week", during: interval),
              !entry.matchesText("Future source", during: interval) else {
            throw LocalFailure("An interval must include its opening version and only the changes before its exclusive end")
        }
        let calendar = MemoryLens.calendar
        let timeline = MemoryTimeline(entry, calendar: calendar, historical: true, interval: interval)
        guard timeline.days.map(\.id) == [calendar.startOfDay(for: edit), interval.start,
                                          calendar.startOfDay(for: baseline.latest.savedAt!)],
              timeline.revisionCount == 2, timeline.originalCount == 0 else {
            throw LocalFailure("Backdated edits must be grouped by save day in a historical view")
        }
        var lens = MemoryLens()
        lens.selectDay(calendar.date(byAdding: .day, value: 1, to: edit)!)
        guard lens.scale == .all, lens.isPoint, let day = lens.interval,
              let carried = PersonalContext(records, knownAt: day.end).entries.first,
              lens.matches(carried), carried.latest.id == closing.latest.id,
              MemoryPeriod(carried, during: day).saves.isEmpty,
              MemoryPeriod(carried, during: day).closing?.id == closing.latest.id else {
            throw LocalFailure("A quiet day must carry the last known version even at the all-time zoom level")
        }
        let created = MemoryPeriod(midnight, during: DateInterval(start: originalDate, end: interval.start))
        guard created.opening == nil, created.revisionCount == 1, created.closing?.id == baseline.latest.id else {
            throw LocalFailure("The initial save is not a revision and a midnight save belongs to the next interval")
        }
    }
}
