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
        for category in Perspective.allCases {
            let initial = InsightFact(date: midnight, name: "旧名称", summary: "旧简述", state: category.states[0],
                                      focus: "重点", context: "背景", pending: "待定")
            let single = MemoryEntry(category).corrected(initial)
            guard MemoryTimeline(single).days.isEmpty else {
                throw LocalFailure("A single, unlinked entry should not repeat its contents")
            }
            var amended = initial
            amended.links = [removed]
            let middle = single.corrected(amended)
            var unlinked = amended
            unlinked.links = []
            let retired = MemoryTimeline(middle.corrected(unlinked), calendar: calendar)
            guard retired.originalCount == 0, retired.days.count == 1,
                  retired.days[0].originals.isEmpty,
                  retired.days[0].revisions.map(\.fact.links) == [[], [removed], []],
                  retired.days[0].revisions.allSatisfy({ $0.preview == nil && $0.fromState == nil }) else {
                throw LocalFailure("Link-only edits must preserve old sources without inventing content changes")
            }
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
                  versions[0].preview == "重点", versions[1].preview == nil, versions[2].preview == nil,
                  versions[2].changes.contains(where: { $0.contains(category.focus) && $0.contains(category.titleLabel) }),
                  !versions.flatMap(\.changes).joined().contains(removed.title) else {
                throw LocalFailure("Backdating, same-day edits or a link replacement lost version provenance")
            }
            let fields = MemoryTimeline.Revision.fields(versions[0].fact, in: category)
            guard fields.map(\.text) == ["旧名称", "旧简述", "重点", "背景", "待定"],
                  fields.map(\.label) == [category.titleLabel, "简述", category.focus, category.context, category.pending],
                  versions[0].fact.links == [removed] else {
                throw LocalFailure("Expanded history must keep its category-specific text and original links")
            }
        }
        print("PASS  Memory chronology, local dates, full revisions and retired references")
    }
}
