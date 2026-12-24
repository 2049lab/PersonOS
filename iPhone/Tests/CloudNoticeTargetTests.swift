import XCTest
@testable import PersonOS

final class CloudNoticeTargetTests: XCTestCase {
    private func entry(_ id: String, status: String = "pending", operation: String = "read") -> CloudReadRequest {
        CloudReadRequest(id: id, caller: "书架", purpose: "整理", status: status, createdAt: "2025-05-12T18:00:00Z",
                         operation: operation, query: nil, sessionId: nil, principalId: nil, hostSessionId: nil,
                         recordIds: ["demo"])
    }

    func testNoticeSelectsOnlyAnExactPendingRead() {
        let rows = [entry("first"), entry("other")]
        XCTAssertEqual(CloudNoticeTarget.find(id: "other", authorized: true, requests: rows), rows[1])
        XCTAssertNil(CloudNoticeTarget.find(id: "other", authorized: false, requests: rows))
        XCTAssertNil(CloudNoticeTarget.find(id: "old", authorized: true, requests: rows))
        XCTAssertNil(CloudNoticeTarget.find(id: "first", authorized: true, requests: rows + [rows[0]]))
        XCTAssertNil(CloudNoticeTarget.find(id: "first", authorized: true, requests: [entry("first", status: "closed")]))
        XCTAssertNil(CloudNoticeTarget.find(id: "first", authorized: true, requests: [entry("first", operation: "write")]))
    }
}
