import Foundation
import UserNotifications

/// The alert is a pointer. Caller, search text, excerpts and decisions come only from the paired Mac.
struct ApprovalNotice: Equatable, Sendable {
    static let categoryID = "PERSONOS_APPROVAL"
    static let reviewID = "PERSONOS_REVIEW"
    static let rejectID = "PERSONOS_REJECT"

    let request: UUID
    let channel: String

    init?(_ payload: [AnyHashable: Any]) {
        guard let id = payload["personos_request"] as? String, id.utf8.count == 36,
              let uuid = UUID(uuidString: id), id.uppercased() == uuid.uuidString,
              let scoped = payload["personos_device"] as? String,
              scoped.utf8.count == 64, scoped.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        request = uuid
        channel = scoped
    }

    static var category: UNNotificationCategory {
        let review = UNNotificationAction(identifier: reviewID, title: "核对并审批",
                                          options: [.authenticationRequired, .foreground])
        let reject = UNNotificationAction(identifier: rejectID, title: "拒绝这次申请",
                                          options: [.authenticationRequired, .destructive])
        return UNNotificationCategory(identifier: categoryID, actions: [review, reject],
                                      intentIdentifiers: [], options: [])
    }

    enum Action: Equatable { case review, reject }
    static func action(category: String, identifier: String) -> Action? {
        guard category == categoryID else { return nil }
        switch identifier {
        case reviewID, UNNotificationDefaultActionIdentifier: return .review
        case rejectID: return .reject
        default: return nil
        }
    }

    func target(in requests: [LinkedRequest], channel current: String?, now: Date = .now) -> LinkedRequest? {
        guard current == channel else { return nil }
        let found = requests.filter { UUID(uuidString: $0.id) == request }
        guard found.count == 1, let row = found.first, row.expires > now.timeIntervalSince1970 else { return nil }
        return row
    }

    /// After system unlock, recheck membership and the current pairing immediately before denial.
    /// Only the Mac can atomically decide which device won a concurrent approval.
    @MainActor func reject(current: () -> String?, identifiers: () async throws -> [String],
                           submit: (String) async throws -> Void) async throws -> Bool {
        guard current() == channel else { return false }
        let live = try await identifiers().filter { UUID(uuidString: $0) == request }
        guard !Task.isCancelled, live.count == 1, let id = live.first, current() == channel else { return false }
        try await submit(id)
        return true
    }
}

/// A cloud alert has no account field. Bind it locally when received and only
/// look up its opaque ID using the unlocked account's pending requests.
struct CloudApprovalNotice: Equatable, Sendable {
    static let categoryID = "CONTEXT_APPROVAL"
    static let reviewID = "PERSONOS_CLOUD_REVIEW"
    let requestID: String
    private let scope: String?

    init?(_ payload: [AnyHashable: Any], scope: String?) {
        guard let id = payload["requestId"] as? String,
              let checked = try? CloudAPI.identifier(id) else { return nil }
        requestID = checked
        self.scope = scope
    }

    static var category: UNNotificationCategory {
        let review = UNNotificationAction(identifier: reviewID, title: "核对并审批",
                                          options: [.authenticationRequired, .foreground])
        return UNNotificationCategory(identifier: categoryID, actions: [review],
                                      intentIdentifiers: [], options: [])
    }

    static func allowsReview(category: String, action: String) -> Bool {
        category == categoryID && (action == reviewID || action == UNNotificationDefaultActionIdentifier)
    }

    func matches(scope current: String?, enabled: Bool) -> Bool {
        guard enabled, let scope else { return false }
        return current == scope
    }
}

/// Only the subscription epoch and a digest of server + user ID are needed at cold launch.
/// Actual permission is held by the cloud account, never granted by these preferences.
struct CloudAlertWindow {
    let preferences: UserDefaults
    private let active = "personos.cloud.alert.v1"

    private var subscription: (scope: String, start: Date)? {
        guard let value = preferences.dictionary(forKey: active),
              let scope = value["scope"] as? String, let start = value["start"] as? Date else { return nil }
        return (scope, start)
    }

    func scope(at delivery: Date) -> String? {
        guard let current = subscription, delivery >= current.start else { return nil }
        return current.scope
    }

    @discardableResult func update(_ scope: String?, now: Date = .now) -> Bool {
        let previous = subscription?.scope
        guard previous != scope else { return false }
        if let scope {
            preferences.set(["scope": scope, "start": now], forKey: active)
        } else {
            preferences.removeObject(forKey: active)
        }
        return previous != nil
    }
}

/// Keep a single opt-in, never a history of devices. Switching channels never grants consent.
struct PushConsent {
    let preferences: UserDefaults
    private let active = "personos.approval.active.v1"
    private let revoking = "personos.approval.revoking.v1"

    var enabled: String? { preferences.string(forKey: active) }
    var pendingRemoval: String? { preferences.string(forKey: revoking) }

    func enable(_ channel: String) {
        preferences.removeObject(forKey: revoking)
        preferences.set(channel, forKey: active)
    }

    func revoke(_ channel: String) {
        guard channel == enabled else { return }
        preferences.removeObject(forKey: active)
        preferences.set(channel, forKey: revoking)
    }

    func forget() {
        preferences.removeObject(forKey: active)
        preferences.removeObject(forKey: revoking)
    }

    @discardableResult func reconcile(with channel: String?) -> Bool {
        guard let known = enabled ?? pendingRemoval, known != channel else { return false }
        forget()
        return true
    }
}
