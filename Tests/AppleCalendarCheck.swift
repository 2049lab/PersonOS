import EventKit
import Foundation

/// No EventKit store, access request, system settings or user calendars in this check.
@main enum AppleCalendarCheck {
    @MainActor static func reject(_ action: () async throws -> Void) async throws {
        do { try await action(); throw TestError.expectedRejection } catch is LocalFailure {}
    }
    enum TestError: Error { case expectedRejection }

    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["PERSONOS_HOME"], let home = env["HOME"],
              root.hasSuffix("/library"), home.hasSuffix("/home"), env["CFFIXED_USER_HOME"] == home,
              URL(fileURLWithPath: home).deletingLastPathComponent() == URL(fileURLWithPath: root).deletingLastPathComponent(),
              Library.support.path == root, !FileManager.default.fileExists(atPath: Library.database.path)
        else { throw LocalFailure("Fresh synthetic home required") }
        precondition(AppleCalendarAccess.state(.fullAccess) == "fullAccess")
        precondition(AppleCalendarAccess.state(.writeOnly) == "writeOnly")
        precondition(AppleCalendarAccess.state(.denied) == "denied")
        precondition(AppleCalendarAccess.state(.restricted) == "restricted")
        precondition(AppleCalendarAccess.state(.notDetermined) == "notDetermined")
        precondition(Connector.Filter.apps.items(matching: "Apple 日历").contains(.calendar))
        precondition(ImportChoice.documents.contains(.format(.calendar)))

        let today = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_783_818_000))
        let later = today.addingTimeInterval(86_400)
        let range = try AppleCalendarImport.range(from: today, through: later)
        precondition(range.start == today && range.end > later)
        try await reject { _ = try AppleCalendarImport.range(from: later, through: today) }
        try await reject { _ = try AppleCalendarImport.range(from: today, through: today.addingTimeInterval(366 * 86_400)) }
        func occurrence(_ date: Date, _ title: String) -> AppleCalendarEvent {
            AppleCalendarEvent(calendarID: "private-calendar-id", eventID: "private-event-id", occurrence: date,
                               calendar: "项目", title: title, start: date, end: date.addingTimeInterval(1800), allDay: false)
        }
        let first = occurrence(today, "文稿初审")
        let second = occurrence(later, "第二轮初审")
        let outside = occurrence(range.end, "超出日期")
        precondition(first.id != second.id && !first.id.contains("private-event-id"))
        let store = LocalStore()
        var unlocked = true, permission = "writeOnly", reads = 0
        var events = [first, first, second, outside]
        let source = AppleCalendarImport(store: store, unlocked: { unlocked }, status: { permission }) { window in
            precondition(window == range)
            reads += 1
            return events
        }
        try await reject { _ = try await source.preview(range) }
        precondition(reads == 0)
        permission = "fullAccess"
        try await store.access("files", enable: false)
        try await reject { _ = try await source.preview(range) }
        precondition(reads == 0)
        try await store.access("files", enable: true)
        let plan = try await source.preview(range)
        precondition(plan.rows.map(\.event.id) == [first.id, second.id])
        let history = try await store.importHistory()
        precondition(history.isEmpty)
        try await reject { _ = try await source.commit(plan, selected: []) }
        try await reject { _ = try await source.commit(plan, selected: [outside.id]) }
        unlocked = false
        try await reject { _ = try await source.commit(plan, selected: [first.id]) }
        unlocked = true
        permission = "denied"
        try await reject { _ = try await source.commit(plan, selected: [first.id]) }
        precondition(reads == 1)
        permission = "fullAccess"
        events = [second]
        try await reject { _ = try await source.commit(plan, selected: [first.id]) }
        events = [occurrence(today, "发生变化")]
        try await reject { _ = try await source.commit(plan, selected: [first.id]) }
        let noWrites = try await store.importHistory()
        precondition(noWrites.isEmpty)
        events = [first, second]
        let imported = try await source.commit(plan, selected: [first.id])
        precondition(imported.added == 1 && imported.updated == 0)
        let titles = try await store.importedTitles(imported.id)
        precondition(titles.count == 1 && titles.first?["title"] == first.title)
        let again = try await source.preview(range)
        precondition(again.rows.map(\.event.id) == [second.id] && again.duplicates == 1)
        events = [occurrence(today, "文稿终审")]
        let edited = try await source.preview(range)
        precondition(edited.rows.first?.version != nil && edited.rows.count == 1)
        let result = try await source.commit(edited, selected: [first.id])
        precondition(result.updated == 1 && result.added == 0)
        let final = try await source.preview(range)
        precondition(final.duplicates == 1 && final.rows.isEmpty)
        events = [first, occurrence(today, "文稿终审")]
        try await reject { _ = try await source.preview(range) }
        print("PASS  EventKit states, scope, consent, preview, revalidation, selected import and stable recurrences")
    }
}
