import XCTest
import UserNotifications
@testable import PersonOS

final class CloudPushTests: XCTestCase {
    private let scope = String(repeating: "af", count: 32)
    private let payload: [AnyHashable: Any] = ["requestId": "request_A-42"]

    func testAppRegistersReviewOnlyCloudCategoryAlongsideMac() async throws {
        let categories = await UNUserNotificationCenter.current().notificationCategories()
        XCTAssertTrue(categories.contains { $0.identifier == ApprovalNotice.categoryID })
        let cloud = try XCTUnwrap(categories.first { $0.identifier == "CONTEXT_APPROVAL" })
        XCTAssertEqual(cloud.actions.map(\.identifier), [CloudApprovalNotice.reviewID])
        let review = try XCTUnwrap(cloud.actions.first)
        XCTAssertTrue(review.options.contains([.authenticationRequired, .foreground]))
        XCTAssertFalse(review.options.contains(.destructive))
    }

    func testOnlyDefaultAndAuthenticatedReviewOpenCloudRequests() {
        let category = "CONTEXT_APPROVAL"
        for action in [CloudApprovalNotice.reviewID, UNNotificationDefaultActionIdentifier] {
            XCTAssertTrue(CloudApprovalNotice.allowsReview(category: category, action: action))
            XCTAssertFalse(CloudApprovalNotice.allowsReview(category: "CONTEXT_DEVICE_ADMISSION", action: action))
            XCTAssertFalse(CloudApprovalNotice.allowsReview(category: ApprovalNotice.categoryID, action: action))
        }
        for action in ["approve", ApprovalNotice.rejectID, ApprovalNotice.reviewID, UNNotificationDismissActionIdentifier] {
            XCTAssertFalse(CloudApprovalNotice.allowsReview(category: category, action: action))
        }
        XCTAssertNil(ApprovalNotice.action(category: category, identifier: ApprovalNotice.rejectID))
    }

    func testOpaqueIdentifierIsPreservedAndMalformedPayloadsIgnored() throws {
        let notice = try XCTUnwrap(CloudApprovalNotice(payload, scope: scope))
        XCTAssertEqual(notice.requestID, "request_A-42")
        for invalid: Any in ["", "a/b", "../request", "a b", "a\n", String(repeating: "a", count: 201), [1], 42] {
            XCTAssertNil(CloudApprovalNotice(["requestId": invalid], scope: scope))
        }
        XCTAssertNil(CloudApprovalNotice(["pendingId": "request_A-42"], scope: scope))
        XCTAssertNil(CloudApprovalNotice(["personos_request": UUID().uuidString], scope: scope))
    }

    func testNoticeIsNeverReboundAcrossAnAccountChange() throws {
        let notice = try XCTUnwrap(CloudApprovalNotice(payload, scope: scope))
        XCTAssertTrue(notice.matches(scope: scope, enabled: true))
        XCTAssertFalse(notice.matches(scope: nil, enabled: true))
        XCTAssertFalse(notice.matches(scope: scope, enabled: false))
        XCTAssertFalse(notice.matches(scope: String(repeating: "0", count: 64), enabled: true))
        let unbound = try XCTUnwrap(CloudApprovalNotice(payload, scope: nil))
        XCTAssertFalse(unbound.matches(scope: scope, enabled: true))
        XCTAssertFalse(unbound.matches(scope: nil, enabled: true))
    }

    func testOldAlertsStayInvalidAfterLogoutEvenWithSameAccount() throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 1_000_000)
        let window = CloudAlertWindow(preferences: preferences)
        window.update(scope, now: now)
        let coldLaunch = CloudAlertWindow(preferences: preferences)
        XCTAssertNil(coldLaunch.scope(at: now.addingTimeInterval(-1)))
        XCTAssertEqual(coldLaunch.scope(at: now), scope)
        XCTAssertFalse(coldLaunch.update(scope, now: now.addingTimeInterval(1)))
        XCTAssertEqual(coldLaunch.scope(at: now), scope)
        XCTAssertTrue(coldLaunch.update(nil))
        XCTAssertNil(window.scope(at: now))
        window.update(scope, now: now.addingTimeInterval(2))
        XCTAssertNil(window.scope(at: now))
        let other = String(repeating: "b3", count: 32)
        XCTAssertTrue(window.update(other, now: now.addingTimeInterval(3)))
        XCTAssertNil(window.scope(at: now.addingTimeInterval(2)))
        XCTAssertEqual(window.scope(at: now.addingTimeInterval(4)), other)
    }

    func testStoppingOneSubscriptionLeavesTheOtherIntact() throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let window = CloudAlertWindow(preferences: preferences)
        let relay = PushConsent(preferences: preferences)
        window.update(scope)
        relay.enable("mac")
        relay.revoke("mac")
        relay.forget()
        XCTAssertEqual(window.scope(at: .now), scope)
        relay.enable("mac")
        window.update(nil)
        XCTAssertEqual(relay.enabled, "mac")
        XCTAssertNil(relay.pendingRemoval)
    }
}
