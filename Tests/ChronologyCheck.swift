import Foundation

enum ChronologyCheck {
    static func run() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let midnight = Date(timeIntervalSince1970: 16 * 3600)
        func original(_ id: String, _ seconds: Double) -> POReference {
            POReference(POEvidence(id: id, title: "手记 \(id)", text: "", source: "手记",
                                   date: midnight.addingTimeInterval(seconds)))
        }

        let removed = original("removed", -172800)
        let first = original("one", -1)
        let second = original("two", 1)
        let third = original("three", 2)
        let category = Perspective.goal
        let initial = InsightFact(date: midnight, name: "旧名称", summary: "旧简述", state: category.states[0],
                                  focus: "重点", context: "背景", pending: "待定")
        let single = MemoryEntry(category).corrected(initial)
        var amended = initial
        amended.links = [removed]
        let middle = single.corrected(amended)
        var current = amended
        current.name = "新名称"
        current.focus = "另一个重点"
        current.date = midnight.addingTimeInterval(-3600)
        current.state = category.states[1]
        current.links = [second, first, third, first]
        let entry = middle.corrected(current)
        let timeline = MemoryTimeline(entry, calendar: calendar)

        guard timeline.days.count == 2, timeline.days[0].id == midnight,
              timeline.days[0].originals == [third, second], timeline.days[1].originals == [first],
              timeline.originalCount == 3 else {
            throw LocalFailure("Local-day grouping exposed a retired link or duplicated an original")
        }
        let versions = timeline.days.flatMap(\.revisions)
        guard versions.map(\.fact) == [middle.latest, single.latest, entry.latest],
              versions.map(\.position) == [.intermediate, .first, .latest],
              versions[0].fromState == nil, versions[2].fromState == initial.state,
              versions[0].fact.links == [removed],
              !versions.flatMap(\.changes).joined().contains(removed.title) else {
            throw LocalFailure("Backdating, same-day edits or a link replacement lost version provenance")
        }
        print("PASS  Memory chronology, local dates, full revisions and retired references")
    }
}
