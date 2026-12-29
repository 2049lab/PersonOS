// Shared by the host and WidgetKit. Only an explicitly published snapshot crosses the sandbox.
import Foundation
import Security
import WidgetKit

struct WidgetDay: Codable, Equatable, Sendable {
    let day: Date
    private(set) var hourly = [Int](repeating: 0, count: 24)
    var count: Int { hourly.reduce(0, +) }

    init(date: Date, dates: [Date] = [], calendar: Calendar = .current) {
        day = calendar.startOfDay(for: date)
        for time in dates where calendar.isDate(time, inSameDayAs: date) {
            hourly[calendar.component(.hour, from: time)] += 1
        }
    }
}

enum WidgetBridge {
    static let kind = "com.personos.local.widget.today"

    private static let sharedGroup: String? = {
        // Only request a container granted to this signed process. An unsigned build
        // simply presents shortcuts, and never guesses a path in the user's home.
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(
                task, "com.apple.security.application-groups" as CFString, nil
              ) as? [String] else { return nil }
        return groups.first { $0.hasSuffix(".com.personos.local.widget") }
    }()

    // Entitlements are fixed for this process. Container availability can change.
    static var canPublish: Bool { sharedGroup != nil }

    private static var directory: URL? {
        guard let sharedGroup else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: sharedGroup)
    }

    private static var file: URL? {
        directory?.appendingPathComponent("today-v2.json")
    }

    static func read(at date: Date) -> WidgetDay? {
        guard let file,
              let bytes = try? Data(contentsOf: file),
              let day = try? JSONDecoder().decode(WidgetDay.self, from: bytes),
              day.hourly.count == 24 else { return nil }
        return day.day == Calendar.current.startOfDay(for: date) ? day : WidgetDay(date: date)
    }

    #if !PERSONOS_WIDGET_EXTENSION
    /// WidgetKit can keep a rendered timeline after the app locks. Never publish note text or IDs.
    static func removeLegacyPreviews() throws {
        guard let legacy = directory?.appendingPathComponent("today-v1.json") else { return }
        defer { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        do { try FileManager.default.removeItem(at: legacy) }
        catch CocoaError.fileNoSuchFile {}
    }

    @discardableResult
    static func publish(dates: [Date]) -> Bool {
        guard let file else { return false }
        let day = WidgetDay(date: Date(), dates: dates)
        do {
            let data = try JSONEncoder().encode(day)
            if let old = try? Data(contentsOf: file),
               (try? JSONDecoder().decode(WidgetDay.self, from: old)) == day {
                return true
            }
            try data.write(to: file, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
            return true
        } catch {
            clear()
            return false
        }
    }

    @discardableResult
    static func clear() -> Bool {
        guard let file else { return false }
        defer { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        do {
            try FileManager.default.removeItem(at: file)
            return true
        } catch CocoaError.fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }
    #endif
}
