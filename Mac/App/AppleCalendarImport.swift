import EventKit
import Foundation

/// Keep exactly the fields visible in the preview. Never persist account IDs,
/// attendees, descriptions, meeting links, alarms or the raw EventKit object.
struct AppleCalendarEvent: Equatable, Identifiable, Sendable {
    let id, calendar, title: String
    let start, end: Date
    let allDay: Bool

    init(calendarID: String, eventID: String, occurrence: Date?, calendar: String,
         title: String, start: Date, end: Date, allDay: Bool) {
        let series = occurrence.map { String($0.timeIntervalSince1970) } ?? ""
        id = "record-" + Library.hash(["eventkit", calendarID, eventID, series].joined(separator: "\u{0}"))
        self.calendar = String(calendar.importTrim.prefix(180))
        self.title = title.importTrim.isEmpty ? "未命名日程" : String(title.importTrim.prefix(180))
        self.start = start
        self.end = end
        self.allDay = allDay
    }

    var when: String {
        if allDay {
            let first = start.formatted(date: .numeric, time: .omitted)
            let last = max(start, end.addingTimeInterval(-1)).formatted(date: .numeric, time: .omitted)
            return (first == last ? first : first + " – " + last) + " · 全天"
        }
        return start.formatted(date: .numeric, time: .shortened) + " – "
            + end.formatted(date: Calendar.current.isDate(start, inSameDayAs: end) ? .omitted : .numeric, time: .shortened)
    }

    var digest: String {
        Library.hash([id, calendar, title, String(start.timeIntervalSince1970), String(end.timeIntervalSince1970),
                      String(allDay)].joined(separator: "\u{0}"))
    }

    var capture: Capture {
        Capture(id: id, kind: "file", url: "", title: title, text: "\(title)\n\(calendar)\n\(when)",
                source: "Apple 日历", occurred: start.timeIntervalSince1970, timeSource: "日程开始")
    }

    // EventKit queries are synchronous. Build and consume the store off the main
    // actor, passing only immutable display values across the boundary.
    static func read(_ window: DateInterval) async throws -> [Self] {
        try Task.checkCancellation()
        guard AppleCalendarAccess.status() == "fullAccess" else { throw LocalFailure("日历访问权限已变化。") }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
        return try store.events(matching: predicate).compactMap { event in
            try Task.checkCancellation()
            guard event.status != .canceled, let calendar = event.calendar,
                  let identifier = event.eventIdentifier, !identifier.isEmpty,
                  let start = event.startDate, let end = event.endDate, end >= start else { return nil }
            if (event.hasRecurrenceRules || event.isDetached) && event.occurrenceDate == nil { return nil }
            return Self(calendarID: calendar.calendarIdentifier, eventID: identifier,
                        occurrence: event.occurrenceDate, calendar: calendar.title,
                        title: event.title ?? "", start: start, end: end, allDay: event.isAllDay)
        }
    }
}

/// One explicit preview followed by one user-selected batch. Reuse the same
/// version checks, import receipts and source permission as the ICS importer.
@MainActor struct AppleCalendarImport {
    struct Row: Identifiable {
        let event: AppleCalendarEvent
        let version: Int?
        var id: String { event.id }
    }

    struct Preview {
        let range: DateInterval
        var rows: [Row] = []
        var duplicates = 0
    }

    let store: LocalStore
    let unlocked: () -> Bool
    let status: () -> String
    let read: (DateInterval) async throws -> [AppleCalendarEvent]

    init(store: LocalStore, unlocked: @escaping () -> Bool, status: @escaping () -> String = AppleCalendarAccess.status,
         read: @escaping (DateInterval) async throws -> [AppleCalendarEvent] = AppleCalendarEvent.read) {
        self.store = store
        self.unlocked = unlocked
        self.status = status
        self.read = read
    }

    static func range(from first: Date, through last: Date) throws -> DateInterval {
        let clock = Calendar.current
        let start = clock.startOfDay(for: first)
        guard let end = clock.date(byAdding: .day, value: 1, to: clock.startOfDay(for: last)),
              let days = clock.dateComponents([.day], from: start, to: end).day, (1...90).contains(days)
        else { throw LocalFailure("请按先后顺序选择日期，每次最多 90 天。") }
        return DateInterval(start: start, end: end)
    }

    private func requireAccess() throws {
        try Task.checkCancellation()
        guard unlocked(), status() == "fullAccess" else { throw LocalFailure("请解锁 PersonOS，并检查日历访问权限。") }
    }

    private func snapshot(_ window: DateInterval) async throws -> [String: AppleCalendarEvent] {
        try requireAccess()
        guard try Self.range(from: window.start, through: window.end.addingTimeInterval(-1)) == window else {
            throw LocalFailure("请重新选择日历日期。")
        }
        try await store.checkImport("files")
        try requireAccess()
        let events = try await read(window)
        try requireAccess()
        var result = [String: AppleCalendarEvent]()
        for event in events where event.start >= window.start && event.start < window.end {
            if let prior = result[event.id], prior != event { throw LocalFailure("日程版本不一致，请重新预览。") }
            result[event.id] = event
            guard result.count <= ImportFormat.maxRecords else { throw LocalFailure("日程太多，请缩短日期范围。") }
        }
        return result
    }

    func preview(_ window: DateInterval) async throws -> Preview {
        let events = try await snapshot(window)
        var plan = Preview(range: window)
        for event in events.values.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            try requireAccess()
            switch try await store.importStatus(event.capture, digest: event.digest) {
            case .duplicate: plan.duplicates += 1
            case .add: plan.rows.append(Row(event: event, version: nil))
            case .update(let version): plan.rows.append(Row(event: event, version: version))
            }
        }
        try requireAccess()
        return plan
    }

    func commit(_ plan: Preview, selected: Set<String>) async throws -> ImportReceipt {
        let rows = plan.rows.filter { selected.contains($0.id) }
        guard !rows.isEmpty, rows.count == selected.count else { throw LocalFailure("请勾选预览中的日程。") }
        let current = try await snapshot(plan.range)
        guard rows.allSatisfy({ current[$0.id] == $0.event }) else { throw LocalFailure("所选日程有变化，请重新预览。") }
        var receipt = ImportReceipt(source: "Apple 日历")
        try await store.beginImport(receipt)
        do {
            for row in rows {
                try requireAccess()
                var capture = row.event.capture
                capture.itemVersion = row.version
                if try await !store.storeImported(capture, file: nil, digest: row.event.digest, batch: receipt.id) {
                    receipt.duplicates += 1
                } else if row.version != nil { receipt.updated += 1 } else { receipt.added += 1 }
            }
            receipt.state = "已完成"
        } catch {
            receipt.state = "已停止"
            receipt.issue = "已保留先前成功导入的日程，请核对权限或重新预览。"
            try await store.finishImport(receipt)
            throw error
        }
        try await store.finishImport(receipt)
        return receipt
    }
}
