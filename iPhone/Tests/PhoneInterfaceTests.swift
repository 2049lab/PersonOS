import XCTest
@testable import PersonOS

final class PhoneInterfaceTests: XCTestCase {
    func testSyncBeginsBeforeFirstPageAndEndsOnResponse() {
        XCTAssertEqual(FeedSync.mac(scope: .memory, contacted: false, received: 0), "正在连接 Mac")
        XCTAssertEqual(FeedSync.mac(scope: .memory, contacted: true, received: 0), "正在载入记忆")
        XCTAssertEqual(FeedSync.mac(scope: .knowledge, contacted: true, received: 0), "正在载入知识卡片")
        XCTAssertEqual(FeedSync.mac(scope: .memory, contacted: true, received: 40), "已显示 40 条，正在载入更多")
        XCTAssertFalse(FeedSync.canShowEmpty(hasRows: false, hasNotice: false, progress: "正在连接 Mac"))
        XCTAssertFalse(FeedSync.canShowEmpty(hasRows: false, hasNotice: true, progress: nil))
        XCTAssertTrue(FeedSync.canShowEmpty(hasRows: false, hasNotice: false, progress: nil))
    }

    @MainActor func testWorkspaceDestinationsPreserveTheRecordRoute() {
        XCTAssertEqual(PhoneTab.allCases, [.timeline, .memory, .approvals])
        let navigation = PhoneNavigation()
        navigation.composing = true
        navigation.select(.approvals)
        XCTAssertFalse(navigation.composing)
        XCTAssertEqual(navigation.tab, .approvals)
        navigation.open(.search("#旅行/周末"))
        XCTAssertEqual(navigation.tab, .timeline)
        XCTAssertEqual(navigation.intent, .search("#旅行/周末"))
        navigation.open(.write)
        XCTAssertEqual(navigation.intent, .write)
        navigation.present(.settings)
        XCTAssertEqual(navigation.sheet, .settings)
    }

    func testPendingAndReceiptsUseTheActualDecision() {
        XCTAssertTrue(AccessRow.State.pending(1).waiting)
        XCTAssertEqual(AccessRow.State.pending(1).symbol, "laptopcomputer")
        XCTAssertEqual(AccessRow.State.pending(1, cloud: true).symbol, "icloud")
        let receipt = AccessRow.State.receipt(outcome: "已拒绝", label: "拒绝", date: nil)
        XCTAssertFalse(receipt.waiting)
        XCTAssertEqual(receipt.symbol, "xmark.circle")
        let revoked = AccessRow.State.receipt(outcome: "已撤销", label: "已结束", date: nil)
        XCTAssertEqual(revoked.symbol, "minus.circle")
    }

    func testWriteOnlyCaptureAppendsAndDoesNotReplaceAnUnreadableFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = NoteLibrary(folder: folder)
        XCTAssertThrowsError(try library.capture("   \n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try library.capture("  读完第一章 #阅读/进度  ")
        let first = try XCTUnwrap(library.load().notes.first)
        let url = folder.appendingPathComponent(first.id.uuidString + ".json")
        XCTAssertEqual(try JSONDecoder().decode(HandNote.self, from: Data(contentsOf: url)), first)
        #if !targetEnvironment(simulator)
        // The simulator does not report the iPhone's per-file data protection class.
        let protection = try url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        XCTAssertEqual(protection, .complete)
        #endif
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let bad = folder.appendingPathComponent("unreadable.json")
        try Data("incomplete".utf8).write(to: bad)
        try library.capture("第二条")
        let result = try library.load()
        XCTAssertEqual(result.unreadable, 1)
        XCTAssertTrue(result.notes.contains(first))
        XCTAssertEqual(first.text, "读完第一章 #阅读/进度")
        XCTAssertEqual(Set(result.notes.map(\.id)).count, 2)
        XCTAssertEqual(try Data(contentsOf: bad), Data("incomplete".utf8))
    }

    func testHistoryUsesLocalDaysAndExactGrantIDs() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let midnight = try Date("2026-06-04T16:00:00Z", strategy: .iso8601)
        func local(_ id: String, _ grant: String, _ delta: Double) -> LinkedAudit {
            LinkedAudit(id: id, client: "Agent", purpose: "new project", query: "", scope: "note",
                        device: "Mac", outcome: "已允许", created: midnight.timeIntervalSince1970 + delta,
                        titles: [], grantID: grant)
        }
        func cloud(_ id: String, _ time: String) -> CloudDelivery {
            CloudDelivery(id: id, action: "read", caller: "Agent", createdAt: time, detail: "",
                          recordIds: [], sessionId: nil)
        }
        let localRows = [local("7", "one", 1), local("8", "one-more", -1)]
        let cloudRows = [cloud("7", "2026-06-04T16:00:02.100Z"), cloud("8", "2026-06-04T15:00:00Z"),
                         cloud("9", "unknown")]
        let groups = AuditEvent.grouped(mac: localRows, cloud: cloudRows, calendar: calendar)
        XCTAssertEqual(groups.map { $0.rows.map(\.id) }, [["cloud:7", "mac:7"], ["mac:8", "cloud:8"], ["cloud:9"]])
        XCTAssertEqual(groups.first?.id, midnight)
        XCTAssertNil(groups.last?.id)
        XCTAssertEqual(PhoneDay.title(midnight.addingTimeInterval(-1), now: midnight, calendar: calendar), "昨天")
        let related = AuditEvent.grouped(mac: localRows, cloud: cloudRows, grant: "one", calendar: calendar)
        XCTAssertEqual(related.flatMap(\.rows).map(\.id), ["mac:7"])
    }
}
