import Foundation

/// Read synthetic, already-authorized lanes. Never start a model or open an original.
@main enum ProjectBriefCheck {
    typealias Change = SessionReadings.Change

    static func main() {
        do {
            try check()
            print("PASS  Project evidence, overlapping stages, historical plans and cutoff")
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func check() throws {
        let start = Dates.cal.startOfDay(for: Date(timeIntervalSince1970: 1_735_689_600))
        let later = Dates.shift(start, 2).addingTimeInterval(3_600)
        let end = Dates.shift(start, 3)
        func event(_ id: String, _ stage: String, at date: Date, next: String = "",
                   kind: String = "project", summary: String = "") -> Change {
            let ref = SessionReadings.Reference(sessionID: id, originalID: "note-" + id, agent: "Notes",
                label: "U1", quote: "Evidence " + id, date: date, item: id, version: 1, pointer: nil, role: "user")
            return Change(id: id, topic: "Winter album", kind: kind, title: "Record " + id,
                          summary: summary.isEmpty ? "Detail " + id : summary, date: date,
                          reviewed: false, refs: [ref], path: .init(stage: stage, background: "", next: next))
        }
        func read(_ events: [Change], before cutoff: Date? = nil, shared: Bool = false) throws -> ProjectBrief {
            let snapshot = SessionReadings.Snapshot(sessions: [], changes: [], perspectives: events)
            let board = ProjectTimeline(entries: [], snapshot: snapshot,
                                        interval: cutoff.map { DateInterval(start: start, end: $0) })
            guard let lane = board.lanes.values.first(where: { shared ? $0.isTopic : $0.kind == .project }) else {
                throw LocalFailure("Expected a project history")
            }
            return ProjectBrief(lane: lane, timeline: board)
        }

        let plan = event("first", "决定", at: start, next: "Order prints")
        let revision = event("second", "调整", at: Dates.shift(start, 1), next: "Try drawings")
        let pause = event("pause", "暂停", at: later, summary: "Set aside the cover")
        let finish = event("finish", "完成", at: later, summary: "Printed the first page")
        let work = event("work", "进展", at: later, next: "Review the proof")
        let task = event("task", "待办", at: later)
        let another = event("other", "待办", at: later)
        let future = event("future", "调整", at: end, next: "Future plan")
        let inputs = [future, task, pause, finish, revision, work, another, plan]
        let past = try read(inputs, before: end)
        let ids = Set(past.fields.compactMap(\.stepID))
        guard ids.isSuperset(of: [pause.id, finish.id, work.id]),
              !ids.contains(future.id), past.sourceCount == 7,
              Set(past.fields.map(\.id)).count == past.fields.count else {
            throw LocalFailure("A simultaneous stage was hidden by another record or a future revision")
        }
        guard past.reviewNote?.contains(Dates.day(later)) == true,
              past.fields.contains(where: { $0.title == "完成记录" && $0.text == finish.summary }),
              past.fields.contains(where: { $0.title == "暂停记录" && $0.stepID == pause.id }),
              !past.fields.contains(where: { $0.title == "当时待办" }),
              Set(past.plansToCheck.compactMap(\.stepID)) == [plan.id, revision.id, work.id, task.id, another.id],
              Set(past.plansToCheck.map(\.id)).count == 5,
              past.plansToCheck.allSatisfy({ field in
                  inputs.contains { $0.id == field.stepID && $0.date == field.date && $0.date < end }
              }) else {
            throw LocalFailure("An arrangement was promoted, lost its source, or confused with project completion")
        }

        let current = try read(inputs.reversed())
        guard current.fields.contains(where: { $0.stepID == future.id && $0.text == "Future plan" }),
              current.plansToCheck.map(\.id) == past.plansToCheck.map(\.id),
              !current.fields.contains(where: { $0.text == "Try drawings" || $0.text == "Order prints" }) else {
            throw LocalFailure("Late input should affect only the visible evidence period")
        }
        let distinct = event("revised", "调整", at: later.addingTimeInterval(300))
        let sameDay = try read([task, distinct, finish])
        guard sameDay.reviewNote?.contains(Dates.day(later)) == true,
              Set(sameDay.fields.compactMap(\.stepID)) == [distinct.id, finish.id],
              sameDay.plansToCheck.first?.stepID == task.id else {
            throw LocalFailure("Later wording on the same day erased a different phase")
        }
        let goal = event("goal", "完成", at: end, next: "Goal only", kind: "goal")
        let shared = try read([goal, plan, revision, work], shared: true)
        guard shared.reviewNote == nil, shared.related.isEmpty,
              shared.fields.contains(where: { $0.text == "Review the proof" && $0.stepID == work.id }),
              !shared.plansToCheck.contains(where: { $0.stepID == goal.id }),
              !shared.question.contains(work.summary) else {
            throw LocalFailure("A namesake goal changed the project's progress or handoff")
        }
        let withdrawn = try read([plan, revision, work])
        guard withdrawn.reviewNote == nil, withdrawn.sourceCount == 3,
              withdrawn.plansToCheck.map(\.text) == ["Try drawings", "Order prints"] else {
            throw LocalFailure("A removed source still contributed to the summary")
        }
        let parallel = try read([task, another, revision])
        guard Set(parallel.fields.filter({ $0.title == "当时待办" }).compactMap(\.stepID)) == [task.id, another.id],
              Set(parallel.fields.map(\.id)).count == parallel.fields.count,
              parallel.plansToCheck.map(\.text) == ["Try drawings"] else {
            throw LocalFailure("Parallel arrangements were merged by their label")
        }
        let partial = try read([plan, revision, finish])
        guard partial.reviewNote != nil, partial.plansToCheck.count == 2,
              partial.fields.contains(where: { $0.title == "完成记录" && $0.text == finish.summary }),
              !partial.fields.contains(where: { $0.title == "当时待办" }) else {
            throw LocalFailure("A finished step was interpreted as the state of the whole project")
        }
    }
}
