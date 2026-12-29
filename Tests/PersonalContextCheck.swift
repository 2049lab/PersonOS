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
        var lens = MemoryLens(scale: .day, anchor: now)
        lens.selectRange(from: date(2025, 1, 3), through: date(2024, 12, 29))
        try check(lens.scale == .all && !lens.isPoint && lens.includes(date(2024, 12, 29)) &&
                  !lens.includes(date(2025, 1, 4)), "Cross-year brushing is inclusive in either direction")
        try check(lens.feedDays(["2025-01-04", "2024-12-29"]) == ["2024-12-29"], "Feed bounds")
        lens.selectDay(now)
        let day = lens
        lens.selectRange(from: now, through: now)
        try check(day == lens && lens.feedDays(["2024-02-29", "2024-03-01"]) == ["2024-02-29"] &&
                  lens.collectionInterval!.contains(older), "One day uses the same selection as every other range")
        lens.setScale(.month)
        try check(lens.selection == nil && lens.includes(now) && !lens.includes(older), "Zoom retains focus")
        try check(MemoryTab.sections.map(\.title) == ["画像", "项目", "目标", "知识", "摘要", "变化", "回顾"] &&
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
        try check(MemoryTab.sections.map { $0.title } == ["画像", "项目", "目标", "知识", "摘要", "变化", "回顾"] &&
                  MemoryTab.stories.section == MemoryTab.insights.section &&
                  MemoryTab.manual(.profile).section == MemoryTab.manual(.person).section &&
                  MemoryTab.knowledge.section == MemoryTab.manual(.cognition).section,
                  "Grouped memory navigation lost a secondary destination")
        print("PASS  Personal context hierarchy, multiple goals, corrections, explicit periods and evidence")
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
