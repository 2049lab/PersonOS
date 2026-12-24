import XCTest

/// Exercise the system prompt and the write-only editor without a test login or a real saved note.
final class QuickRecordTests: XCTestCase {
    @MainActor
    func testAutomaticUnlockOnLaunchAndCancellation() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        let auth = XCUIApplication(bundleIdentifier: "com.apple.LocalAuthenticationUIService")
        XCTAssertTrue(auth.staticTexts["解锁 PersonOS"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["解锁"].isEnabled)
        XCTAssertFalse(app.buttons["快速记录"].isEnabled)
        auth.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["未解锁，请重试。"].waitForExistence(timeout: 5))
        XCTAssertFalse(auth.staticTexts["解锁 PersonOS"].exists)
        XCTAssertTrue(app.buttons["解锁"].isEnabled)
        app.buttons["快速记录"].tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["验证并保存"].exists)
    }

    @MainActor
    func testRecordLinkOpensEditorWithoutLibrary() throws {
        let app = XCUIApplication()
        app.open(try XCTUnwrap(URL(string: "personos://record")))
        defer { app.terminate() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["打开", "Open"])).firstMatch
        if open.waitForExistence(timeout: 2) { open.tap() }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["验证并保存"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        editor.typeText("Week 19")
        app.buttons["插入标签"].tap()
        XCTAssertTrue((editor.value as? String)?.contains("#") == true)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        let auth = XCUIApplication(bundleIdentifier: "com.apple.LocalAuthenticationUIService")
        XCTAssertTrue(auth.staticTexts["解锁 PersonOS"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["解锁继续编辑"].waitForExistence(timeout: 6))
        XCTAssertFalse(editor.exists)
        XCTAssertFalse(app.buttons["快速记录"].exists)
    }
}
