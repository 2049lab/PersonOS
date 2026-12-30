import AppKit
import EventKit

/// Both setup and the connector ask only from an explicit user action.
/// Authorization never fetches calendars or schedules an import.
@MainActor enum AppleCalendarAccess {
    nonisolated static func state(_ value: EKAuthorizationStatus) -> String {
        switch value {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .writeOnly: "writeOnly"
        case .fullAccess: "fullAccess"
        @unknown default: "unknown"
        }
    }

    nonisolated static func status() -> String {
        state(EKEventStore.authorizationStatus(for: .event))
    }

    static func label(_ value: String) -> String {
        switch value {
        case "fullAccess": "已授权 · 手动导入"
        case "writeOnly": "仅允许写入，无法预览"
        case "denied": "已拒绝访问"
        case "restricted": "受系统限制"
        case "notDetermined": "尚未授权"
        default: "无法确认权限"
        }
    }

    static func request() async throws -> String {
        try Task.checkCancellation()
        let current = status()
        guard current == "notDetermined" || current == "writeOnly" else { return current }
        let store = EKEventStore()
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            let latest = status()
            if latest == "denied" || latest == "restricted" { return latest }
            throw error
        }
        return status()
    }

    @discardableResult static func openSettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }
}
