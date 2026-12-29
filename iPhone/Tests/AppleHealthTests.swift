import HealthKit
import XCTest
@testable import PersonOS

final class AppleHealthTests: XCTestCase {
    private let catalog = PhoneHealthType.catalog

    func testCoverageAndUnits() throws {
        XCTAssertEqual(catalog.count, Set(catalog.map(\.id)).count)
        var quantities = 120
        var categories = 68
        if #available(iOS 26.2, *) { categories += 1 }
        if #available(iOS 27, *) { quantities += 1; categories += 2 }
        XCTAssertEqual(catalog.filter { $0.object is HKQuantityType }.count, quantities)
        XCTAssertEqual(catalog.filter { $0.object is HKCategoryType }.count, categories)
        XCTAssertEqual(catalog.filter { $0.object is HKCharacteristicType }.count, 6)
        XCTAssertFalse(catalog.contains { $0.object is HKClinicalType || $0.object is HKDocumentType ||
            $0.object is HKPrescriptionType || $0.object.requiresPerObjectAuthorization() })
        XCTAssertEqual(catalog.count, quantities + categories + 17)
        for row in catalog {
            guard let type = row.object as? HKQuantityType else { continue }
            let unit = try XCTUnwrap(row.unit)
            XCTAssertTrue(type.is(compatibleWith: HKUnit(from: unit)), "\(row.id) \(unit)")
        }
        let request = PhoneHealthType.readTypes
        XCTAssertEqual(request, Set(catalog.filter { !$0.isCorrelation }.map(\.object)))
        XCTAssertFalse(request.contains { $0 is HKCorrelationType || $0.requiresPerObjectAuthorization() })
        XCTAssertTrue(request.contains(HKQuantityType(.bloodPressureSystolic)))
        XCTAssertTrue(request.contains(HKQuantityType(.bloodPressureDiastolic)))
        XCTAssertTrue(request.contains(HKQuantityType(.heartRateVariabilitySDNN)))
        XCTAssertTrue(request.contains(HKObjectType.workoutType()))
    }

    func testSyntheticSamples() async throws {
        let store = HKHealthStore()
        let date = Date(timeIntervalSince1970: 1800000000)
        let q = HKQuantitySample(type: HKQuantityType(.heartRate), quantity: .init(unit: HKUnit(from: "count/s"), doubleValue: 1),
                                 start: date, end: date)
        let type = try XCTUnwrap(catalog.first { $0.object == q.sampleType })
        let row = try await type.reading(q, store: store, expanded: true)
        XCTAssertEqual(row.number, 60)
        XCTAssertEqual(row.unit, "count/min")
        let s = HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                                 start: date, end: date.addingTimeInterval(600))
        let sleep = try XCTUnwrap(catalog.first { $0.object == s.sampleType })
        let stage = try await sleep.reading(s, store: store, expanded: false)
        XCTAssertEqual(stage.value, "深度睡眠 · 10 分钟")
        XCTAssertEqual(stage.end - stage.start, 600)
    }

    func testSingleSystemRequest() async throws {
        try XCTSkipUnless(HKHealthStore.isHealthDataAvailable())
        let scope = PhoneHealthType.readTypes
        XCTAssertTrue(scope.contains(HKCategoryType(.sleepAnalysis)))
        XCTAssertTrue(scope.contains(HKQuantityType(.heartRate)))
        if #available(iOS 26, *) {
            XCTAssertFalse(scope.contains(HKObjectType.medicationDoseEventType()))
            XCTAssertFalse(scope.contains(HKObjectType.userAnnotatedMedicationType()))
        }
        _ = try await HKHealthStore().statusForAuthorizationRequest(toShare: [], read: scope)
    }

    @MainActor func testUpgradeDropsSpecialPromptsWithoutLosingRegularHistory() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prefs = HealthPreferences(folder: folder)
        let sleep = HKCategoryTypeIdentifier.sleepAnalysis.rawValue
        let removed = "old-special-type"
        let all = Set(catalog.map(\.id))
        var progress = HealthProgress()
        progress.choose(all.union([removed]))
        progress.enable(peer: "fixture")
        XCTAssertTrue(progress.accept(UUID()))
        progress.resumeAt = removed
        progress.cursors = [sleep: Data([11]), removed: Data([12])]
        try prefs.save(progress)
        let file = folder.appending(path: "progress.plist")
        var legacy = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        legacy["pending"] = ["old-pending-type"]
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0).write(to: file)
        let connection = HealthConnection(preferences: prefs)
        XCTAssertTrue(connection.configured)
        XCTAssertTrue(connection.progress.connects("fixture"))
        XCTAssertEqual(connection.progress.enabled, all)
        XCTAssertEqual(connection.progress.cursors, [sleep: Data([11])])
        XCTAssertNil(connection.progress.resumeAt)
        let saved = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        XCTAssertNil(saved["pending"])
    }

    @MainActor func testEarlierSubsetDoesNotSilentlyExpand() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prefs = HealthPreferences(folder: folder)
        let sleep = HKCategoryTypeIdentifier.sleepAnalysis.rawValue
        var state = HealthProgress()
        state.choose([sleep])
        state.enable(peer: "fixture")
        XCTAssertTrue(state.accept(UUID()))
        try prefs.save(state)
        let connection = HealthConnection(preferences: prefs)
        XCTAssertFalse(connection.configured)
        XCTAssertEqual(connection.connected.map(\.id), [sleep])
        XCTAssertTrue(connection.progress.connects("fixture"))
    }

    @MainActor func testOfflineEnableSurvivesRelaunchAndPause() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prefs = HealthPreferences(folder: folder)
        var state = HealthProgress()
        state.choose(Set(catalog.map(\.id)))
        try prefs.save(state)
        let first = HealthConnection(preferences: prefs)
        first.enableSync(peer: "fixture-a")
        let restored = HealthConnection(preferences: prefs)
        XCTAssertTrue(restored.progress.connects("fixture-a"))
        XCTAssertFalse(restored.progress.connects("fixture-b"))
        XCTAssertNil(restored.progress.destination)
        XCTAssertTrue(restored.waiting)
        restored.pause()
        XCTAssertFalse(try prefs.load().connects("fixture-a"))
    }

    func testResumeFromLastAcknowledgedPage() throws {
        var progress = HealthProgress()
        progress.choose(["a","b","c"])
        let id = UUID()
        progress.enable(peer: "phone")
        XCTAssertTrue(progress.accept(id))
        progress.confirm("a", cursor: Data([1]), changes: 127, more: true, next: "b")
        XCTAssertEqual(progress.batch.completed, 0)
        progress.confirm("b", cursor: Data([2]), changes: 4, more: false, next: "c")
        progress = try PropertyListDecoder().decode(HealthProgress.self, from: PropertyListEncoder().encode(progress))
        XCTAssertEqual(progress.batch, HealthSyncProgress(completed: 1, total: 3, changes: 131))
        XCTAssertEqual(progress.remaining, ["a", "c"])
        XCTAssertTrue(progress.accept(id))
        XCTAssertEqual(progress.cursors["a"], Data([1]))
        XCTAssertEqual(progress.resumeAt, "c")
        progress.paused = true
        progress.enable(peer: "phone")
        XCTAssertEqual(progress.batch.completed, 1)
        XCTAssertFalse(progress.accept(UUID()))
        XCTAssertTrue(progress.paused)
        XCTAssertNil(progress.destination)
        XCTAssertTrue(progress.cursors.isEmpty)
        XCTAssertEqual(progress.batch.changes, 0)
        progress.enable(peer: "phone")
        XCTAssertTrue(progress.accept(UUID()))
        progress.confirm("a", cursor: Data([1]), changes: 1, more: false, next: "b")
        progress.enable(peer: "other")
        XCTAssertTrue(progress.cursors.isEmpty)
        XCTAssertEqual(progress.remaining, progress.enabled)
    }

    func testPairedDestinationAndStoredProgress() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prefs = HealthPreferences(folder: folder)
        var progress = try prefs.load()
        let first = UUID()
        progress.choose(["heart"])
        XCTAssertFalse(progress.connects("mac1"))
        progress.enable(peer: "mac1")
        XCTAssertTrue(progress.accept(first))
        progress.cursors["heart"] = Data([42])
        try prefs.save(progress)
        progress = try prefs.load()
        XCTAssertTrue(progress.connects("mac1"))
        XCTAssertFalse(progress.connects("mac2"))
        XCTAssertEqual(progress.cursors["heart"], Data([42]))
        progress.choose(["heart", "sleep"])
        XCTAssertFalse(progress.connects("mac1"))
        progress.enable(peer: "mac1")
        XCTAssertTrue(progress.accept(first))
        XCTAssertEqual(progress.cursors["heart"], Data([42]))
        progress.enable(peer: "mac1")
        XCTAssertFalse(progress.accept(UUID()))
        XCTAssertTrue(progress.cursors.isEmpty)
        progress.cursors["sleep"] = Data([43])
        progress.choose(["heart"])
        XCTAssertTrue(progress.cursors.isEmpty)
        progress.choose([])
        XCTAssertNil(progress.peer)
    }
}
