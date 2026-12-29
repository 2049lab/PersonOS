import Foundation

enum PersonalContextCheck {
    static func run() throws {
        func check(_ valid: Bool, _ failure: String) throws {
            if !valid { throw LocalFailure(failure) }
        }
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
        let map = ContextMap(lens: week, entries: records, selected: walk.id, spans: [], days: [])
        let slots = map.subperiods(for: .week)
        try check(slots.count == 7 && slots.first?.start == week.interval?.start &&
                  slots.last?.end == week.interval?.end, "Zoom targets must partition the calendar week")
        try check(map.zoom(week, at: 0.99, inward: true).includes(date(2024, 3, 3)), "Zoom moved past the focal day")
        try check(map.related.contains(album.id.uuidString) && !map.related.contains(unrelated.id.uuidString),
                  "Only supported adjacencies are highlighted")
        var gap = MemoryEntry(.project)
        gap.latest.name = "A long pause"
        gap.latest.date = date(2024, 1, 15)
        var progress = gap.latest
        progress.date = date(2024, 3, 15)
        gap = gap.corrected(progress)
        let emptyMonth = ContextMap(lens: MemoryLens(scale: .month, anchor: now), entries: [gap],
                                    selected: nil, spans: [], days: [])
        try check(emptyMonth.marks.isEmpty, "A gap in activity was drawn as continuous work")
        let original = POReference(POEvidence(id: "example", title: "Field note", text: "", source: "note", date: now))
        let extended = PersonalContext.appending([original, original], to: today, at: now)
        try check(extended.latest.links.count == 1 && extended.prior.count == 1 &&
                  extended.latest.relations == today.latest.relations && extended.latest.state == today.latest.state &&
                  PersonalContext.appending([original], to: extended, at: end).latest.id == extended.latest.id,
                  "New evidence must not silently change a goal or duplicate a revision")
        let restored = try JSONDecoder().decode([MemoryEntry].self, from: JSONEncoder().encode(records))
        try check(PersonalContext(restored).upstream(of: today.id).count == 4, "Round trip lost relationships")
        print("PASS  Personal context hierarchy, multiple goals, corrections, explicit periods and zoom boundaries")
    }
}
