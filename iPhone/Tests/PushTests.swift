import XCTest
import UserNotifications
@testable import PersonOS

final class PushTests: XCTestCase {
    private let channel = String(repeating: "a1", count: 32)
    private let id = UUID()
    private var payload: [AnyHashable: Any] {
        ["personos_request": id.uuidString.lowercased(), "personos_device": channel]
    }

    func testRealAppLaunchRegistersBothActions() async throws {
        let categories = await UNUserNotificationCenter.current().notificationCategories()
        let category = try XCTUnwrap(categories.first { $0.identifier == ApprovalNotice.categoryID })
        XCTAssertEqual(category.actions.map(\.identifier), [ApprovalNotice.reviewID, ApprovalNotice.rejectID])
    }

    func testCredentialAndLimitArePartOfConsent() throws {
        var request = LinkedRequest(id: id.uuidString, client: "应用", purpose: "计划", query: "", scope: "all",
                                    expires: Date().timeIntervalSince1970 + 60, items: [])
        request.limit = 8
        request.identity = "本机凭据"
        let choice = try ApprovalChoice(request, selected: [])
        XCTAssertTrue(choice.isCurrent(in: [request]))
        request.identity = nil
        XCTAssertFalse(choice.isCurrent(in: [request]))
        request.identity = "本机凭据"
        request.limit = 12
        XCTAssertFalse(choice.isCurrent(in: [request]))
    }

    func testLockedActionsCannotApprove() {
        let category = ApprovalNotice.category
        XCTAssertEqual(category.identifier, "PERSONOS_APPROVAL")
        XCTAssertEqual(category.actions.map(\.identifier), [ApprovalNotice.reviewID, ApprovalNotice.rejectID])
        XCTAssertTrue(category.actions.allSatisfy { $0.options.contains(.authenticationRequired) })
        XCTAssertTrue(category.actions[0].options.contains(.foreground))
        XCTAssertTrue(category.actions[1].options.contains(.destructive))
        XCTAssertEqual(ApprovalNotice.action(category: category.identifier,
                                             identifier: UNNotificationDefaultActionIdentifier), .review)
        XCTAssertNil(ApprovalNotice.action(category: category.identifier, identifier: "approve"))
        XCTAssertNil(ApprovalNotice.action(category: "other", identifier: ApprovalNotice.rejectID))
    }

    func testInvalidOrUnrelatedPayloadFailsClosed() {
        var value = payload
        XCTAssertNotNil(ApprovalNotice(value))
        value["personos_request"] = "approve"
        XCTAssertNil(ApprovalNotice(value))
        value = payload
        value["personos_device"] = channel.uppercased()
        XCTAssertNil(ApprovalNotice(value))
        value["personos_device"] = "https://example.org"
        XCTAssertNil(ApprovalNotice(value))
        value["personos_device"] = String(channel.dropLast())
        XCTAssertNil(ApprovalNotice(value))
        XCTAssertNil(ApprovalNotice([:]))
    }

    func testNoticeOpensOnlyTheCurrentTicket() throws {
        let notice = try XCTUnwrap(ApprovalNotice(payload))
        let now = Date()
        func request(_ id: UUID, after: Double) -> LinkedRequest {
            LinkedRequest(id: id.uuidString, client: "应用", purpose: "计划", query: "", scope: "all",
                          expires: now.timeIntervalSince1970 + after, items: [])
        }
        let other = request(UUID(), after: 15)
        let ticket = request(id, after: 10)
        XCTAssertEqual(notice.target(in: [other, ticket], channel: channel, now: now)?.id, ticket.id)
        XCTAssertNil(notice.target(in: [ticket], channel: channel, now: now.addingTimeInterval(10)))
        XCTAssertNil(notice.target(in: [ticket], channel: "other", now: now))
        XCTAssertNil(notice.target(in: [other], channel: channel, now: now))
        XCTAssertNil(notice.target(in: [ticket, ticket], channel: channel, now: now))
    }

    @MainActor func testRejectionIsBoundToLiveIDsAndCurrentPairing() async throws {
        let notice = try XCTUnwrap(ApprovalNotice(payload))
        var sent: [String] = []
        var bound: String? = channel
        let expired = try await notice.reject(current: { bound }, identifiers: { [UUID().uuidString] },
                                              submit: { sent.append($0) })
        XCTAssertFalse(expired)
        let switched = try await notice.reject(current: { bound }, identifiers: {
            bound = nil
            return [id.uuidString]
        }, submit: { sent.append($0) })
        XCTAssertFalse(switched)
        XCTAssertTrue(sent.isEmpty)
        bound = channel
        let accepted = try await notice.reject(current: { bound }, identifiers: { [UUID().uuidString, id.uuidString] },
                                               submit: { sent.append($0) })
        XCTAssertTrue(accepted)
        XCTAssertEqual(sent, [id.uuidString])
    }

    func testRotatingChannelOrOriginNeverCarriesNotificationConsent() throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = PushConsent(preferences: preferences)
        let current = LinkRelay(server: "https://example.org", channel: channel)
        let rotated = LinkRelay(server: current.server, channel: String(repeating: "4", count: 64))
        let moved = LinkRelay(server: "https://example.net", channel: channel)
        store.enable(current.pushScope)
        XCTAssertFalse(store.reconcile(with: current.pushScope))
        XCTAssertTrue(store.reconcile(with: rotated.pushScope))
        XCTAssertNil(store.enabled)
        store.enable(current.pushScope)
        XCTAssertTrue(store.reconcile(with: moved.pushScope))
        store.enable(current.pushScope)
        store.revoke(current.pushScope)
        XCTAssertNil(store.enabled)
        XCTAssertEqual(store.pendingRemoval, current.pushScope)
        XCTAssertTrue(store.reconcile(with: nil))
        XCTAssertNil(store.pendingRemoval)
    }

    func testKeychainRotationDoesNotCreatePairingsOrOverwriteLaterChanges() throws {
        let key = PairingKey(service: UUID().uuidString)
        let mac = LinkedMac(name: "模拟电脑", host: "127.0.0.1", port: 4443, key: Data(repeating: 7, count: 32))
        let relay = LinkRelay(server: "https://example.org", channel: channel)
        XCTAssertThrowsError(try key.replace(mac, relay: relay))
        try key.store(mac)
        defer { try? key.remove() }
        let updated = try key.replace(mac, relay: relay)
        XCTAssertEqual(try key.load()?.relay, relay)
        XCTAssertEqual(try key.load()?.key, mac.key)
        XCTAssertThrowsError(try key.replace(mac, relay: nil))
        _ = try key.replace(updated, relay: nil)
        XCTAssertNil(try key.load()?.relay)
    }
}
