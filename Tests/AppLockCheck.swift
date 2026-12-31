import AppKit
import LocalAuthentication
import SwiftUI
import WebKit

@MainActor private final class TestDevice: DeviceSecurity {
    var finger = FingerprintState.ready
    var success = true
    var cancelled = false
    var prompts = 0
    var completion: CheckedContinuation<Bool, Never>?
    var delay = false

    func inspect() async -> FingerprintState { finger }
    weak var promptWindow: NSWindow?
    func verify(in window: NSWindow?) async throws -> Bool {
        promptWindow = window
        prompts += 1
        if cancelled { throw LAError(.userCancel) }
        if delay { return await withCheckedContinuation { completion = $0 } }
        return success
    }
    func cancel() {}
}

@main @MainActor enum AppLockCheck {
    static func wait(_ condition: () -> Bool, line: Int = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LocalFailure("Timed out at line \(line)")
    }

    private static func checkWelcomePlayback() {
        let pages = WelcomeStory.Chapter.allCases
        for page in pages {
            for next in pages where page != next {
                var film = WelcomePlayback(page: page, at: 0)
                film.turn(to: next, at: 10)
                let start = film.frame(at: 10)
                let mid = film.frame(at: 10.33)
                precondition(start.cursor(in: pages) == Double(page.rawValue))
                precondition(mid.leaving?.page == page && mid.current.page == next)
                precondition(mid.current.away > 0 && mid.current.away < 1)
                let reduced = film.frame(at: 10.33, reduce: true)
                precondition(reduced.layers.count == 1 && reduced.current.page == next)
                precondition(reduced.current.time == next.duration && reduced.current.away == 0)
                precondition(film.frame(at: 12).layers.count == 1)
                film.turn(to: page, at: 10.33)
                let reverse = film.frame(at: 10.33)
                precondition(abs(mid.cursor(in: pages) - reverse.cursor(in: pages)) < 0.000001)
                precondition(mid.current.away == reverse.leaving?.away)
                precondition(film.frame(at: 12).current.page == page)
            }
        }
        var film = WelcomePlayback(at: 0)
        film.turn(to: .capture, at: 6)
        film.turn(to: .agents, at: 6.1)
        let before = film.frame(at: 6.15)
        film.turn(to: .cloud, at: 6.15)
        precondition(film.frame(at: 6.15).cursor(in: pages) == before.cursor(in: pages))
        precondition(film.frame(at: 6.4).current.page == .cloud)
        film.turn(to: .ready, at: 8)
        film.settle()
        precondition(film.frame(at: 8).current.time == PaperBurst.duration)
        print("PASS  all onboarding cuts, reversal, queued jumps, reduced motion and settled return")
    }

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path)
        checkWelcomePlayback()
        var flow = SetupFlow()
        flow.turn(to: .agents, at: 3)
        let mid = flow.position(at: 3.55)
        precondition(mid.shift > 0 && mid.warm > 0 && mid.warm < 1)
        flow.turn(to: .opening, at: 3.55)
        let reverse = flow.position(at: 3.55)
        precondition(mid.shift == reverse.shift && mid.phase == reverse.phase && mid.warm == reverse.warm)
        precondition(flow.position(at: 4.3).shift < 0 && flow.position(at: 5).warm == 1)
        print("PASS  continuous background through interrupted forward and backward turns")
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(FileVaultState.parse(exit: 0, output: "true\n") == .enabled)
        precondition(FileVaultState.parse(exit: 1, output: "false\n") == .disabled)
        for (code, output) in [(1, "true"), (0, "false"), (0, ""), (0, "not true"), (2, "false")] {
            precondition(FileVaultState.parse(exit: Int32(code), output: output) == .unknown)
        }
        let actual = await MacSecurity().inspect()
        print("Read-only system check:", FileVaultState.read(), actual, "unlocked console", MacConsole.isUnlocked())
        let device = TestDevice()
        var time: TimeInterval = 10
        let suite = "AppLockCheck." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        // A stopped run can leave the test bundle opted into recording.
        UserDefaults.standard.removeObject(forKey: "poQuickRecordingEnabled")
        defer { UserDefaults.standard.removeObject(forKey: "poQuickRecordingEnabled") }
        UserDefaults.standard.set(false, forKey: AgentSetupStage.preference)
        defer { UserDefaults.standard.removeObject(forKey: AgentSetupStage.preference) }
        precondition(AutoLock(defaults: prefs).interval == .fiveMinutes)
        verifyPolicies()
        try await verifyDeviceUnlock()
        prefs.set(900, forKey: "security.lockAfterIdle")
        prefs.set(60, forKey: "security.lockAfterLeaving")
        var lastHardwareInput = time
        let timeout = AutoLock(defaults: prefs, now: { time }, idleTime: { time - lastHardwareInput })
        let lock = AppLock(device: device, timeout: timeout, consoleUnlocked: { true })
        precondition(timeout.interval == .fifteenMinutes && prefs.object(forKey: "security.lockAfterLeaving") == nil)
        try await verifyTimer()
        var reveals = 0
        lock.canReveal = { true }
        lock.didUnlock = { reveals += 1 }
        for finger in [FingerprintState.unavailable, .needsEnrollment, .lockedOut] {
            device.finger = finger
            lock.unlock()
            try await wait { !lock.busy }
            precondition(!lock.unlocked && device.prompts == 0 && reveals == 0)
        }
        device.finger = .ready
        device.success = false
        lock.unlock()
        try await wait { !lock.busy }
        precondition(!lock.unlocked && !lock.message.isEmpty && reveals == 0)
        device.cancelled = true
        lock.unlock()
        try await wait { !lock.busy }
        precondition(!lock.unlocked && lock.message.contains("取消") && reveals == 0)
        device.cancelled = false
        device.success = true
        device.delay = true
        lock.unlock()
        lock.unlock()
        try await wait { device.completion != nil }
        precondition(device.prompts == 3)
        device.finger = .lockedOut
        device.completion?.resume(returning: true)
        device.completion = nil
        try await wait { !lock.busy }
        precondition(!lock.unlocked && reveals == 0)
        device.finger = .ready
        lock.unlock()
        try await wait { device.completion != nil }
        lock.lock()
        device.completion?.resume(returning: true)
        device.completion = nil
        try await Task.sleep(for: .milliseconds(50))
        precondition(!lock.unlocked && reveals == 0)
        device.delay = false
        lock.canReveal = { false }
        lock.unlock()
        try await wait { !lock.busy }
        precondition(!lock.unlocked && reveals == 0)
        print("PASS  required security settings, cancellation, failure, stale callbacks and inactive windows")

        let beforeLaunch = device.prompts
        device.cancelled = true
        let desktop = Desktop(lock: lock)
        let notification = Notification(name: NSApplication.didFinishLaunchingNotification)
        desktop.application(NSApp, open: [URL(string: "personos://record")!])
        desktop.applicationDidFinishLaunching(notification)
        let window = desktop.window!
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.setContentSize(NSSize(width: 1000, height: 660))
        let screen = window.contentView!
        let becameKey = Notification(name: NSWindow.didBecomeKeyNotification, object: window)
        lock.canReveal = { false }
        desktop.applicationDidBecomeActive(notification)
        precondition(!lock.busy && device.prompts == beforeLaunch)
        lock.canReveal = { true }
        desktop.windowDidBecomeKey(becameKey)
        desktop.applicationDidBecomeActive(notification)
        try await wait { !lock.busy }
        guard device.promptWindow === window, device.prompts == beforeLaunch + 1, lock.message.contains("取消") else {
            throw LocalFailure("Expected one automatic unlock prompt on launch")
        }
        desktop.windowDidBecomeKey(becameKey)
        desktop.applicationDidBecomeActive(notification)
        try await wait { !lock.busy }
        precondition(device.prompts == beforeLaunch + 1)
        precondition(desktop.model == nil && desktop.panel == nil)
        device.cancelled = false
        device.finger = .needsEnrollment
        desktop.showTimeline()
        desktop.newNote()
        desktop.search()
        desktop.settings()
        desktop.application(NSApp, open: [URL(string: "personos://search")!])
        try await wait { !lock.busy }
        precondition(desktop.model == nil && desktop.panel == nil && window.contentView === screen)
        precondition(!FileManager.default.fileExists(atPath: Library.database.path))
        precondition(device.prompts == beforeLaunch + 1 && lock.touchID == .needsEnrollment)
        try await capture(screen, name: "setup")
        device.finger = .ready
        device.delay = true
        desktop.applicationWillResignActive(notification)
        desktop.applicationDidBecomeActive(notification)
        try await wait { device.completion != nil }
        precondition(desktop.model == nil)
        let panel = TouchIDPrompt(context: LAContext())
        panel.present(in: screen)
        for size in [NSSize(width: 1000, height: 660), NSSize(width: 1115, height: 730)] {
            window.setContentSize(size)
            screen.layoutSubtreeIfNeeded()
            let sensor = panel.fingerprint
            let frame = sensor.convert(sensor.bounds, to: screen)
            print("Prompt size", screen.bounds.size, "sensor", frame)
            guard sensor.window === window, !frame.isEmpty, abs(frame.midX - screen.bounds.midX) <= 1,
                  abs(panel.frame.midY - screen.bounds.midY) <= 1 else {
                throw LocalFailure("Misaligned Touch ID prompt: \(frame), \(screen.bounds)")
            }
        }
        try await capture(screen, name: "ready")
        panel.removeFromSuperview()
        window.setContentSize(NSSize(width: 1000, height: 660))
        desktop.applicationWillResignActive(notification)
        desktop.applicationDidBecomeActive(notification)
        precondition(device.prompts == beforeLaunch + 2)
        device.delay = false
        lock.canReveal = { false }
        device.completion?.resume(returning: true)
        device.completion = nil
        try await wait { lock.phase == .waitingForFocus }
        precondition(!lock.unlocked && desktop.model == nil && window.contentView === screen)
        lock.canReveal = { true }
        desktop.applicationDidBecomeActive(notification)
        precondition(lock.unlocked && device.prompts == beforeLaunch + 2)
        UserDefaults.standard.set(true, forKey: AgentSetupStage.preference)
        let shell = window.contentView!
        precondition(shell !== screen && desktop.model?.page == .timeline && desktop.model?.actionPanel == .search)
        guard window.initialFirstResponder === shell else {
            throw LocalFailure("Opening the workspace should leave search inactive")
        }
        precondition(!shell.isHidden)
        print("PASS  one automatic prompt on entry, cancellation, configuration changes and focus during verification")
        desktop.showTimeline()
        desktop.togglePanel()
        try await wait { desktop.panel?.isVisible == true }
        try await verifyQuickPanel(desktop)
        desktop.applicationWillResignActive(notification)
        precondition(lock.unlocked && desktop.model?.canPresent == true)
        precondition(window.contentView === shell && !shell.isHidden)
        let firstCount = device.prompts
        desktop.togglePanel()
        try await wait { desktop.panel?.isVisible == true }
        precondition(lock.unlocked && !shell.isHidden && device.prompts == firstCount)
        precondition(desktop.model?.actionPanel == .search)
        desktop.togglePanel()
        precondition(desktop.panel?.isVisible == false && desktop.panel?.contentView == nil)
        print("PASS  switching apps keeps the workspace visible and the global shortcut usable")
        try await capture(shell, name: "away")
        // Remain in other apps well beyond 15 minutes, with continuing Mac input.
        for _ in 0..<35 {
            time += 30
            lastHardwareInput = time - 2
            precondition(timeout.check())
        }
        desktop.applicationDidBecomeActive(notification)
        try await wait { lock.unlocked }
        precondition(device.prompts == firstCount && window.contentView === shell && !shell.isHidden)
        guard let model = desktop.model else { throw LocalFailure("Missing workspace") }
        // Keep onboarding independent from any installations on the host Mac.
        precondition(LocalSource.allCases.map(\.item) == [.folder, .browser, .health])
        await HubStore.shared.start()?.value
        let walkthrough = WelcomeStory()
        let catalog = walkthrough.catalog
        var separate = WelcomeStory(separateInstall: true)
        separate.populateCatalog(catalog.entries)
        precondition(separate.catalog.entries.isEmpty && separate.cloud == nil)
        precondition(separate.records == [.note, .file, .session] && walkthrough.records == [.note, .clip, .session])
        let connections: [WelcomeStory.Action] = [.agents, .sources, .personalHost, .configure(.browser),
                                                   .configure(.folder), .configure(.health)]
        for action in connections {
            precondition(walkthrough.allows(action) && !separate.allows(action))
        }
        let common: [WelcomeStory.Action] = [.skip, .compose, .importRecords, .timeline]
        for action in common { precondition(walkthrough.allows(action) && separate.allows(action)) }
        for page in walkthrough.chapters where !separate.chapters.contains(page) {
            separate.chapter = page
            precondition(separate.chapter == .opening)
        }
        precondition(walkthrough.local == .folder && walkthrough.cloud?.package.id == "gmail")
        precondition(catalog.featured.map { $0.package.id } ==
            ["gmail", "notion", "todoist", "readwise", "github", "googlecalendar"])
        precondition(catalog.featured.allSatisfy { catalog.entries.contains($0) })
        precondition(catalog.entries.contains { $0.package.id == "linear" && $0.matchesMarket("linear") })
        precondition(catalog.entries.allSatisfy {
            $0.source.isDefault && $0.snapshotProfile && !$0.needsExport && $0.package.permissions.contains("network") && ($0.installed || $0.canInstall)
        })
        desktop.showSetup()
        guard let welcome = desktop.setupPanel, let surface = welcome.contentView else {
            throw LocalFailure("Missing standalone onboarding panel")
        }
        precondition(welcome.parent === window && welcome.level == .floating && window.contentView === shell)
        precondition(abs(welcome.frame.midX - window.frame.midX) <= 1 && abs(welcome.frame.midY - window.frame.midY) <= 1)
        precondition(AppIcon.image(at: "PersonOS.icns") != nil)
        try await Task.sleep(for: .milliseconds(1350))
        try await capture(surface, name: "welcome")
        desktop.settings()
        guard model.setupStage == nil, model.page == .settings, !welcome.isVisible,
              welcome.contentView == nil, desktop.setupPanel == nil else {
            throw LocalFailure("Settings remained hidden behind the welcome screen")
        }
        desktop.showSetup()
        guard let guide = desktop.setupPanel, let preview = guide.contentView else {
            throw LocalFailure("The walkthrough did not reopen")
        }
        try await Task.sleep(for: .milliseconds(300))
        func clickGuide(_ x: CGFloat, _ top: CGFloat, delay: Int = 500) async throws {
            guard let guide = desktop.setupPanel, let preview = guide.contentView else {
                throw LocalFailure("Missing walkthrough for click")
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guide.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: preview.bounds.height - top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: guide.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(delay))
        }
        func closeConnector(_ name: String) async throws {
            try await wait { guide.attachedSheet?.isVisible == true }
            guard let sheet = guide.attachedSheet, let content = sheet.contentView else {
                throw LocalFailure("Missing onboarding connector sheet")
            }
            try await capture(content, name: name)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                sheet.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(
                    x: content.bounds.width - 40, y: content.bounds.height - 46),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await wait { guide.attachedSheet == nil }
            precondition(desktop.setupPanel === guide && model.setupStage == .welcome)
        }
        func searchCloud() async throws {
            try await clickGuide(641, 347, delay: 750)
            try await wait { guide.attachedSheet?.firstResponder is NSTextView }
            guard let sheet = guide.attachedSheet, let field = sheet.firstResponder as? NSTextView,
                  let content = sheet.contentView else { throw LocalFailure("Missing cloud search") }
            field.insertText("linear", replacementRange: NSRange(location: 0, length: 0))
            try await Task.sleep(for: .milliseconds(300))
            try await capture(content, name: "guide-cloud-search")
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                sheet.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 89, y: content.bounds.height - 105),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await wait { guide.attachedSheet == nil }
            try await Task.sleep(for: .milliseconds(400))
            try await capture(preview, name: "guide-linear")
        }
        let connected = model.cloud.connected
        let installed = HubStore.shared.entries.filter { $0.installed || $0.active }
        let permissions = try await model.local.sourcePermissions()
        try await Task.sleep(for: .milliseconds(1300))
        try await clickGuide(720, 501, delay: 120)
        try await clickGuide(316, 43, delay: 95)
        try await clickGuide(516, 43, delay: 95)
        try await clickGuide(316, 43, delay: 1350)
        precondition(guide.attachedSheet == nil && model.setupStage == .welcome)
        try await clickGuide(116, 198, delay: 1750) // Notion in the opening shot.
        try await searchCloud()
        try await clickGuide(151, 349, delay: 750)
        try await closeConnector("guide-linear-settings")
        try await clickGuide(316, 43, delay: 1100)
        if ProcessInfo.processInfo.environment["LOCK_SCREENSHOTS"] != nil {
            try await clickGuide(720, 501, delay: 180)
            try await capture(preview, name: "guide-unfold")
            try await Task.sleep(for: .milliseconds(3980))
        } else {
            try await clickGuide(720, 501, delay: 4510)
        }
        try await capture(preview, name: "guide-capture")
        try await clickGuide(510, 310, delay: 750)
        try await closeConnector("guide-browser-settings")
        try await clickGuide(720, 501, delay: 2100)
        try await clickGuide(141, 143)
        try await capture(preview, name: "guide-agents")
        try await clickGuide(720, 501, delay: 1500)
        try await capture(preview, name: "guide-local")
        try await clickGuide(170, 238)
        try await capture(preview, name: "guide-browser")
        try await clickGuide(170, 326)
        try await capture(preview, name: "guide-health")
        try await clickGuide(170, 150)
        try await capture(preview, name: "guide-folder")
        try await clickGuide(720, 501, delay: 1700)
        try await clickGuide(240, 133)
        try await capture(preview, name: "guide-cloud")
        try await clickGuide(153, 350, delay: 750)
        try await closeConnector("guide-notion-settings")
        let afterPreview = try await model.local.sourcePermissions()
        precondition(model.cloud.connected == connected && permissions == afterPreview)
        precondition(HubStore.shared.entries.filter { $0.installed || $0.active } == installed)
        try await clickGuide(720, 501, delay: 1600)
        try await capture(preview, name: "guide-timeline")
        try await clickGuide(410, 258, delay: 1500)
        try await capture(preview, name: "guide-memory")
        try await clickGuide(220, 331)
        try await clickGuide(720, 501, delay: 2300)
        try await capture(preview, name: "guide-devices")
        try await clickGuide(487, 127)
        try await capture(preview, name: "guide-host")
        if ProcessInfo.processInfo.environment["LOCK_SCREENSHOTS"] != nil {
            try await Task.sleep(for: .milliseconds(2300))
            try await capture(preview, name: "guide-host-idle")
        }
        // The final actions only accept clicks near the end of the 880 ms transition.
        try await clickGuide(720, 501, delay: 1200)
        try await capture(preview, name: "guide-finish")
        precondition(model.agents.connected.isEmpty && model.setupStage == .welcome)
        try await clickGuide(399, 432)
        try await wait {
            model.setupStage == .select && !model.agents.scanning
                && model.agents.discoveries.count == LocalAgent.allCases.count
        }
        precondition(model.agents.connected.isEmpty)
        try await capture(preview, name: "agent-selection")
        try await clickGuide(61, 42)
        precondition(model.setupStage == .welcome)
        try await clickGuide(567, 431)
        try await wait { desktop.setupPanel == nil && model.page == .timeline && model.setupStage == nil }
        // Exercise the separate tour against the same isolated model. Neither path picks or saves a file.
        func openSeparateTour() async throws {
            desktop.settings()
            desktop.showSetup()
            guard let panel = desktop.setupPanel else { throw LocalFailure("Missing separate walkthrough") }
            let view = NSHostingView(rootView: AgentSetupView(m: model, sync: model.agents, separateInstall: true))
            view.sizingOptions = []
            panel.contentView = view
            try await Task.sleep(for: .milliseconds(300))
        }
        try await openSeparateTour()
        try await clickGuide(490, 366)
        try await wait { desktop.setupPanel == nil && model.showImport && window.attachedSheet != nil }
        precondition(model.page == .timeline && !model.showingSearch && model.timelineSource == nil)
        model.showImport = false
        try await wait { window.attachedSheet == nil }
        try await openSeparateTour()
        try await clickGuide(350, 366)
        try await wait { desktop.setupPanel == nil && model.page == .timeline && window.firstResponder is NSTextView }
        precondition(!model.showImport && model.agents.connected.isEmpty)
        let afterRecordActions = try await model.local.sourcePermissions()
        precondition(permissions == afterRecordActions)
        desktop.showSetup()
        guard let cancellation = desktop.setupPanel else { throw LocalFailure("Missing guide for Escape") }
        try await Task.sleep(for: .milliseconds(200))
        cancellation.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: cancellation.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53)!)
        try await wait { desktop.setupPanel == nil && model.setupStage == nil }
        model.setupStage = .select
        desktop.showSearch()
        guard model.setupStage == nil, model.page == .timeline, model.actionPanel == .search else {
            throw LocalFailure("Search remained hidden behind agent setup")
        }
        model.actionPanel = .closed
        desktop.showSetup()
        desktop.setupPanel?.performClose(nil)
        precondition(desktop.setupPanel == nil && model.setupStage == nil)
        print("PASS  standalone walkthrough, connector sheets, device roles, replay and close")
        print("PASS  first-run navigation opens settings and search without connecting any agent")
        desktop.settings()
        desktop.model?.settingsPane = .privacy
        try await capture(shell, name: "privacy")
        if ProcessInfo.processInfo.environment["LOCK_SCREENSHOTS"] != nil {
            let preview = NSHostingView(rootView: LockPolicyEditor(current: timeout.policy, selection: .convenient) { _ in
                preconditionFailure("A preview must not change the policy")
            }.environment(\.locale, Locale(identifier: "zh_CN")))
            let offscreen = NSWindow(contentRect: NSRect(origin: .init(x: -9000, y: -9000), size: preview.fittingSize),
                                     styleMask: .borderless, backing: .buffered, defer: false)
            offscreen.contentView = preview
            offscreen.orderBack(nil)
            try await capture(preview, name: "lock-policy")
            offscreen.orderOut(nil)
            precondition(timeout.interval == .fifteenMinutes)
        }
        timeout.set(.minute)
        precondition(AutoLock(defaults: prefs).interval == .minute)
        desktop.showSetup()
        let privatePanel = desktop.setupPanel
        precondition(privatePanel?.contentView != nil)
        let setupSheet = NSPanel(contentRect: .init(x: 0, y: 0, width: 240, height: 120),
                                 styleMask: .titled, backing: .buffered, defer: false)
        privatePanel?.beginSheet(setupSheet, completionHandler: nil)
        try await wait { setupSheet.isVisible }
        // 2 seconds have already elapsed. Neither returning, leaving nor hiding resets the clock.
        time += 28
        desktop.applicationWillResignActive(notification)
        time += 10
        desktop.applicationWillHide(notification)
        time += 20
        device.cancelled = true
        desktop.applicationDidBecomeActive(notification)
        precondition(window.contentView === screen && shell.window == nil)
        precondition(desktop.setupPanel == nil && privatePanel?.contentView == nil)
        try await wait { !setupSheet.isVisible }
        precondition(desktop.model?.canPresent == false)
        try await wait { !lock.busy }
        precondition(device.prompts == firstCount + 1)
        try await capture(screen, name: "locked")
        device.cancelled = false
        desktop.togglePanel()
        precondition(desktop.panel?.isVisible == false)
        try await wait { lock.unlocked }
        precondition(window.contentView === shell && desktop.panel?.isVisible == true && model.actionPanel == .search)
        desktop.showWindow()
        let sheet = NSPanel(contentRect: .init(x: 0, y: 0, width: 240, height: 120),
                            styleMask: .titled, backing: .buffered, defer: false)
        window.beginSheet(sheet, completionHandler: nil)
        try await wait { sheet.isVisible }
        desktop.applicationWillResignActive(notification)
        precondition(sheet.contentView?.isHidden == false && !shell.isHidden && lock.unlocked)
        desktop.applicationDidBecomeActive(notification)
        try await wait { lock.unlocked }
        precondition(sheet.contentView?.isHidden == false && !shell.isHidden)
        let beforeManualLock = device.prompts
        desktop.lockNow()
        desktop.applicationDidBecomeActive(notification)
        try await wait { !sheet.isVisible && !lock.busy }
        precondition(!lock.unlocked && window.contentView === screen && device.prompts == beforeManualLock)
        desktop.applicationWillResignActive(notification)
        desktop.applicationDidBecomeActive(notification)
        try await wait { lock.unlocked }
        let pageBeforeFocus = model.page
        desktop.search()
        try await wait { desktop.panel?.firstResponder is NSTextView }
        let editor = desktop.panel!.firstResponder as! NSTextView
        precondition(model.actionPanel == .search && model.page == pageBeforeFocus)
        editor.insertText("回到海岸", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { editor.string == "回到海岸" }
        desktop.search()
        try await wait { editor.selectedRange().length == 4 }
        precondition(desktop.panel?.firstResponder === editor && model.query.isEmpty)
        time += 50
        lastHardwareInput = time
        precondition(timeout.check())
        time += 59
        precondition(lock.unlocked)
        time += 1
        lastHardwareInput = time
        precondition(!timeout.check())
        precondition(!lock.unlocked && window.contentView === screen)
        try await wait { !lock.busy }
        lock.unlock()
        try await wait { lock.unlocked }
        desktop.search()
        try await wait { (desktop.panel?.firstResponder as? NSTextView)?.string == "" }
        precondition(!model.showingSearch && model.actionPanel == .search && editor.window == nil)
        print("PASS  workspace shortcut reuses the quick panel and locking discards its preview")
        desktop.applicationWillResignActive(notification)
        device.finger = .lockedOut
        desktop.applicationDidBecomeActive(notification)
        try await wait { lock.phase == .locked }
        precondition(window.contentView === screen)
        device.finger = .ready
        lock.unlock()
        try await wait { lock.unlocked }
        desktop.applicationWillResignActive(notification)
        time += 59
        desktop.applicationDidBecomeActive(notification)
        // A pending recheck cannot admit a session once the original deadline passes.
        time += 1
        try await wait { lock.phase == .locked }
        precondition(window.contentView === screen)
        print("PASS  Mac idle time, cross-app use, expired input, no focus reset, security recheck, interval migration")
        for event in [desktop.windowWillMiniaturize, desktop.windowWillClose, desktop.applicationWillHide] {
            lock.unlock()
            try await wait { lock.unlocked }
            event(Notification(name: NSWindow.willCloseNotification, object: window))
            if lock.unlocked {
                precondition(!shell.isHidden)
                time += 60
                precondition(!timeout.check())
            }
            try await wait { !lock.busy }
            precondition(!lock.unlocked && window.contentView === screen)
        }
        lock.unlock()
        try await wait { lock.unlocked }
        timeout.apply(.convenient)
        let beforeSleep = device.prompts
        lock.canReveal = { false }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        precondition(!lock.unlocked && window.contentView === screen)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await wait { lock.unlocked }
        precondition(device.prompts == beforeSleep && window.contentView === shell)
        print("PASS  device return restores workspace without activation or a second prompt")
        lock.canReveal = { true }
        timeout.apply(.init(device: .off, idle: .fourHours))
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        precondition(!lock.unlocked && window.contentView === screen)
        device.delay = true
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        try await wait { device.completion != nil }
        lock.canReveal = { false }
        device.completion?.resume(returning: true)
        device.completion = nil
        try await wait { lock.phase == .waitingForFocus }
        desktop.lockNow()
        lock.canReveal = { true }
        desktop.applicationDidBecomeActive(notification)
        precondition(!lock.unlocked && window.contentView === screen && !timeout.valid)
        print("PASS  system session return, delayed focus and invalidation before reveal")
        desktop.applicationWillTerminate(notification)
        window.orderOut(nil)
        print("PASS  deferred model, menu, URL, hotkey, panel, sheet, deactivation, minimize, close and hide")
    }

    private static func verifyPolicies() {
        let suite = "LockPolicies." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        precondition(MacLockPolicy.presets.map(\.device) == [.always, .eightHours, .off])
        precondition(MacLockPolicy.presets.map(\.idle) == [.hour, .hour, .tenMinutes])
        prefs.set(3600, forKey: "security.lockAfterIdle")
        let old = AutoLock(defaults: prefs)
        precondition(old.interval == .hour && old.policy.device == .off)
        old.apply(.convenient)
        old.set(.twoHours)
        precondition(old.policy.preset == "自定义" && old.policy.device == .always)
        precondition(AutoLock(defaults: prefs).policy == old.policy)
        prefs.set("invalid", forKey: "security.unlockWithMac")
        precondition(AutoLock(defaults: prefs).policy.device == .off)
        for interval in LockInterval.allCases {
            var clock: TimeInterval = 0
            let timeout = AutoLock(defaults: prefs, now: { clock }, idleTime: { clock })
            timeout.set(interval)
            precondition(AutoLock(defaults: prefs).interval == interval)
            timeout.start()
            clock = Double(interval.rawValue) - 1
            precondition(timeout.valid && timeout.check())
            clock += 1
            timeout.set(.fourHours)
            precondition(!timeout.valid && timeout.interval == interval)
        }
        var time: TimeInterval = 0
        let timeout = AutoLock(defaults: prefs, now: { time }, idleTime: { time })
        timeout.set(.hour)
        timeout.start()
        time += 901
        timeout.set(.fifteenMinutes)
        precondition(!timeout.valid)
        prefs.set(0, forKey: "security.lockAfterIdle")
        precondition(AutoLock(defaults: prefs).interval == .fiveMinutes)
        print("PASS  idle presets, persistence, shorter intervals and no revival after expiry")
    }

    private static func verifyDeviceUnlock() async throws {
        let suite = "ReturnCheck." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let timeout = AutoLock(defaults: prefs, now: { 0 }, idleTime: { 0 })
        timeout.apply(.balanced)
        let device = TestDevice()
        let start = ContinuousClock.now
        var elapsed = 0
        var available = true
        let lock = AppLock(device: device, timeout: timeout, now: { start.advanced(by: .seconds(elapsed)) },
                           consoleUnlocked: { available })
        lock.canReveal = { true }
        precondition(!lock.resumeWithDevice())
        lock.unlock()
        try await wait { lock.unlocked }
        lock.lock(forDevice: true)
        lock.lock(forDevice: true)
        available = false
        elapsed = 7 * 3600
        precondition(lock.resumeWithDevice())
        try await Task.sleep(for: .milliseconds(180))
        precondition(!lock.unlocked && lock.suspendedForDevice)
        available = true
        try await wait { lock.unlocked }
        precondition(device.prompts == 1)
        lock.lock(forDevice: true)
        elapsed = 8 * 3600
        precondition(!lock.resumeWithDevice() && !lock.unlocked)
        timeout.apply(.convenient)
        lock.unlock()
        try await wait { lock.unlocked }
        elapsed += 9 * 24 * 3600
        lock.lock(forDevice: true)
        precondition(lock.resumeWithDevice())
        try await wait { lock.unlocked }
        precondition(device.prompts == 2)
        lock.lock(forDevice: true)
        precondition(lock.resumeWithDevice())
        lock.lock()
        lock.lock(forDevice: true)
        try await Task.sleep(for: .milliseconds(50))
        precondition(!lock.unlocked && !lock.resumeWithDevice())
        lock.unlock()
        try await wait { lock.unlocked }
        lock.lock(forDevice: true)
        device.finger = .unavailable
        precondition(lock.resumeWithDevice())
        try await wait { !lock.suspendedForDevice }
        precondition(!lock.unlocked && !lock.resumeWithDevice())
        print("PASS  same device, delayed unlock, repeated sleep, 8-hour boundary, always, manual override and Touch ID recheck")
    }

    private static func verifyTimer() async throws {
        let suite = "AutoLockTimer." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let start = ProcessInfo.processInfo.systemUptime
        var offset: TimeInterval = 0
        let elapsed = { ProcessInfo.processInfo.systemUptime - start + offset }
        let timer = AutoLock(defaults: prefs, now: elapsed, idleTime: elapsed)
        var expirations = 0
        timer.expired = { expirations += 1 }
        timer.set(.minute)
        timer.start()
        // Advance just before the first wakeup is scheduled. No foreground input calls check().
        offset = 59.95
        try await wait { expirations == 1 }
        precondition(!timer.valid && !timer.check() && expirations == 1)
        let invalid = AutoLock(defaults: prefs, idleTime: { .nan })
        invalid.start()
        precondition(!invalid.check() && !invalid.valid)
        print("PASS  automatic expiry without focus changes, invalid hardware idle reading")
    }

    private static func verifyQuickPanel(_ desktop: Desktop) async throws {
        let m = desktop.model!
        let panel = desktop.panel!
        func child<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
            if let found = view as? T { return found }
            for subview in view.subviews {
                if let result = child(subview, type) { return result }
            }
            return nil
        }
        func field() -> NSTextView? { panel.contentView.flatMap { child($0, NSTextView.self) } }
        func press(_ code: UInt16, _ characters: String) async throws {
            guard let editor = field() else { throw LocalFailure("No focused input") }
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)!)
            try await Task.sleep(for: .milliseconds(150))
        }
        func click(x: CGFloat, top: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: panel.frame.height - top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
        }
        func verifySearchShortcut() async throws {
            precondition(!m.quickRecordingEnabled)
            try await wait { panel.isVisible && field()?.string == "" && panel.firstResponder === field() }
            precondition(m.actionPanel == .search)
            try await press(123, "\u{f702}")
            precondition(m.actionPanel == .search && field()?.string == "" && panel.firstResponder === field())
            desktop.togglePanel()
            try await wait { !panel.isVisible && panel.contentView == nil && m.actionPanel == .closed }
        }
        try await verifySearchShortcut()
        m.quickRecordingEnabled = true
        desktop.togglePanel()
        try await wait { panel.isVisible && m.actionPanel == .record && panel.contentView != nil }
        let host = panel.contentView!
        // Count ink beyond the first letter. Uncommitted pinyin does not change the draft.
        func placeholderInk() -> Int {
            let rect = field()!.convert(field()!.bounds, to: host)
            let tail = NSRect(x: rect.minX + 28, y: rect.minY, width: 51, height: min(23, rect.height))
            let rep = host.bitmapImageRepForCachingDisplay(in: tail)!
            host.cacheDisplay(in: tail, to: rep)
            var ink = 0
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                       color.redComponent < 0.8 && color.alphaComponent > 0.5 { ink += 1 }
                }
            }
            return ink
        }
        func checkPreedit(_ name: String) async throws {
            let empty = placeholderInk()
            let current = NSRange(location: NSNotFound, length: 0)
            field()?.setMarkedText("j", selectedRange: NSRange(location: 1, length: 0), replacementRange: current)
            try await Task.sleep(for: .milliseconds(100))
            let composing = placeholderInk()
            try await capture(host, name: name + "-preedit")
            field()?.setMarkedText("", selectedRange: .init(location: 0, length: 0), replacementRange: current)
            field()?.unmarkText()
            try await Task.sleep(for: .milliseconds(100))
            let cleared = placeholderInk()
            guard empty > 20, composing == 0, cleared == empty, field()?.string == "" else {
                throw LocalFailure("Placeholder \(name) before / marked / cancelled: \(empty) / \(composing) / \(cleared)")
            }
        }
        try await wait { field() != nil }
        try await Task.sleep(for: .milliseconds(230))
        precondition(m.actionPanel == .record && panel.frame.height < 120)
        let recordInk = placeholderInk()
        try await capture(host, name: "quick-record")
        precondition(panel.firstResponder === field())
        try await press(124, "\u{f703}")
        precondition(m.actionPanel == .search && desktop.panel === panel && panel.contentView === host)
        precondition(field() != nil && child(host, WKWebView.self) == nil)
        try await capture(host, name: "quick-search-empty")
        precondition(panel.firstResponder === field())
        try await checkPreedit("search")
        field()?.setMarkedText("chun", selectedRange: NSRange(location: 4, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(field()?.hasMarkedText() == true)
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .search)
        field()?.unmarkText()
        field()?.selectAll(nil)
        field()?.insertText("春天", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .search && field()?.string == "春天" && field()?.selectedRange().location == 1)
        field()?.selectAll(nil)
        field()?.deleteBackward(nil)
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .search && field()?.string == "")
        click(x: panel.frame.width - 28, top: 26)
        try await wait { m.actionPanel == .record && field()?.string == "" && panel.firstResponder === field() }
        // The pencil can return focus before the editor finishes resizing.
        try await wait { placeholderInk() == recordInk }
        try await checkPreedit("record")
        print("PASS  no placeholder under pinyin during composition, restored on cancellation in both modes")
        field()?.insertText("记录草稿", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(150))
        field()?.setSelectedRange(NSRange(location: 1, length: 0))
        try await press(124, "\u{f703}")
        precondition(m.actionPanel == .record && field()?.selectedRange().location == 2)
        click(x: 80, top: 22)
        try await wait { m.actionPanel == .search && field()?.string.isEmpty == true }
        click(x: panel.frame.width - 28, top: 26)
        try await wait { m.actionPanel == .record && field()?.string == "记录草稿" && panel.firstResponder === field() }
        field()?.selectAll(nil)
        field()?.deleteBackward(nil)
        try await press(124, "\u{f703}")
        try await m.local.access("chat", enable: false)
        let older = try await m.local.save("周末的海边行程\n从北门沿海岸散步，傍晚到灯塔看日落。", file: nil)
        let newer = try await m.local.save("拍摄清单\n带上三脚架，记得拍一张灯塔的全景。", file: nil)
        let matches = try await m.local.timelineSearch("灯塔", filter: TimelineFilter(), limit: 10, sessions: [])
        precondition(matches.count == 2)
        try await wait { panel.frame.height < 100 }
        field()?.insertText(" 　", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(220))
        precondition(panel.frame.height < 100 && m.query.isEmpty)
        field()?.selectAll(nil)
        field()?.insertText("海岸", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { panel.frame.height > 100 }
        field()?.selectAll(nil)
        field()?.deleteBackward(nil)
        try await press(36, "\r")
        try await wait { panel.frame.height < 100 }
        precondition(m.query.isEmpty && m.detail == nil && panel.isVisible)
        print("PASS  whitespace and clearing a pending search keep the quick window compact")
        field()?.insertText("灯塔", replacementRange: NSRange(location: NSNotFound, length: 0))
        let filteredHeight = POS.posSizeRow + POS.posSizeHeader + 2 * POS.posSizeEntry + 2 * POS.posSpace8 + 2
        let groupedHeight = filteredHeight + POS.posSizeBadge
        let width = panel.frame.width
        func checkResults(height: CGFloat, caret: Int = 2) async throws {
            try await wait { abs(panel.frame.height - height) < 1 }
            precondition(panel.frame.width == width && panel.firstResponder === field())
            precondition(field()?.string == "灯塔" && field()?.selectedRange() == NSRange(location: caret, length: 0))
        }
        try await checkResults(height: groupedHeight)
        try await capture(host, name: "quick-search-grouped")
        try await press(123, "\u{f702}")
        try await checkResults(height: groupedHeight, caret: 1)
        try await press(124, "\u{f703}")
        try await checkResults(height: groupedHeight)
        // The journal filter stays directly below the input while results scroll.
        click(x: 82, top: POS.posSizeRow + 1 + POS.posSizeHeader / 2)
        try await checkResults(height: filteredHeight)
        desktop.search()
        try await wait { field()?.selectedRange().length == 2 }
        field()?.setSelectedRange(NSRange(location: 2, length: 0))
        try await Task.sleep(for: .milliseconds(260))
        precondition(m.query.isEmpty && m.actionPanel == .search && panel.contentView === host)
        try await press(125, "\u{f701}")
        try await capture(host, name: "quick-search")
        try await press(36, "\r")
        try await wait { m.detail?.id == matches[1].id && !panel.isVisible }
        precondition(m.query == "灯塔" && m.page == .timeline && m.category == .journal)
        m.detail = nil
        m.endSearch()
        m.category = .all
        try await m.local.remove(older.id)
        try await m.local.remove(newer.id)
        try await m.local.access("chat", enable: true)
        print("PASS  local search with external analysis off, keyboard selection and original")
        try await Task.sleep(for: .milliseconds(450))
        desktop.showSearch()
        try await wait { panel.contentView.flatMap { child($0, NSTextView.self) }?.string == "" }
        precondition(m.actionPanel == .search && child(panel.contentView!, WKWebView.self) == nil)
        try await Task.sleep(for: .milliseconds(150))
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
              context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
              isARepeat: false, keyCode: 53)!
        panel.sendEvent(escape)
        try await wait { !panel.isVisible }
        m.quickRecordingEnabled = false
        desktop.togglePanel()
        try await verifySearchShortcut()
        print("PASS  shortcut opens search by default and after disabling quick recording")
        print("PASS  marked text, autofocus and Escape from the panel responder")
        print("PASS  same quick window, arrows, caret movement, no command interception, auto-height, fresh search and draft")
    }

    private static func capture(_ view: NSView, name: String) async throws {
        guard let dir = ProcessInfo.processInfo.environment["LOCK_SCREENSHOTS"] else { return }
        try await Task.sleep(for: .milliseconds(350))
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}
