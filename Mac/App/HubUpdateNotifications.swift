import Foundation
import UserNotifications

/// Keep private market names, plugin IDs and versions out of the lock screen.
@MainActor final class HubUpdateNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = HubUpdateNotifications()
    private static let identifier = "com.personos.hub.updates"
    private var center: UNUserNotificationCenter?
    private var openUpdates: (() -> Void)?
    private var desiredCount: Int?

    /// Bind before launch completes so a cold-start click follows the usual app lock.
    func bind(openUpdates: @escaping () -> Void) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let notifications = UNUserNotificationCenter.current()
        guard notifications.delegate == nil || notifications.delegate === self else { return }
        self.openUpdates = openUpdates
        center = notifications
        notifications.delegate = self
    }

    /// Only the explicit opt-in from the market is allowed to trigger a system prompt.
    func requestPermission() async -> Bool {
        guard let center else { return false }
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            do {
                guard try await center.requestAuthorization(options: [.alert]) else { return false }
            } catch { return false }
        }
        return await canDeliver(center)
    }

    private func canDeliver(_ center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        let granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        return granted && (settings.alertSetting == .enabled || settings.notificationCenterSetting == .enabled)
    }

    static func request(count: Int) -> UNNotificationRequest? {
        guard count > 0 else { return nil }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "采集器有更新")
        content.body = String(localized: "\(count.formatted()) 个采集器可更新，点按查看。")
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    func send(count: Int) async -> Bool {
        guard let request = Self.request(count: count) else { clear(); return false }
        guard let center, center.delegate === self else { return false }
        desiredCount = count
        guard await canDeliver(center), !Task.isCancelled, desiredCount == count else { return false }
        do {
            try await center.add(request)
        } catch { return false }
        // Revocation or an installation can race an in-flight add.
        if desiredCount == nil { clear() }
        return desiredCount == count
    }

    func clear() {
        desiredCount = nil
        center?.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        center?.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        guard notification.request.identifier == Self.identifier, desiredCount != nil else { return [] }
        return [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.identifier == Self.identifier,
              response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        clear()
        openUpdates?()
    }
}
