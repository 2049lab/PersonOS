import AppKit
import LocalAuthentication
import WebKit

@MainActor private final class TestDevice: DeviceSecurity {
    var finger = FingerprintState.ready
    var success = true
    var cancelled = false
    var prompts = 0
    var supportsSystem = false
    var requested: [(AppLock.Method, Bool)] = []
    var lastReason: String?
    var completion: CheckedContinuation<Bool, Never>?
    var delay = false

    func inspect() async -> FingerprintState { finger }
    func systemAvailable() async -> Bool { supportsSystem }
    func verify(using method: AppLock.Method, in window: NSWindow?, prompt: LockPrompt) async throws -> Bool {
        requested.append((method, prompt.english))
        lastReason = prompt.reason
        return try await verify(in: window)
    }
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

    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path)
        precondition(LockPrompt(settingUp: true, english: false).reason == "开启应用锁")
        precondition(LockPrompt(settingUp: false, english: false).reason == "解锁资料库")
        precondition(LockPrompt(settingUp: true, english: true).reason == "enable App Lock")
        precondition(LockPrompt(settingUp: false, english: true).reason == "unlock your library")
        try await verifyFirstUse()
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(FileVaultState.parse(exit: 0, output: "true\n") == .enabled)
        precondition(FileVaultState.parse(exit: 1, output: "false\n") == .disabled)
        for (code, output) in [(1, "true"), (0, "false"), (0, ""), (0, "not true"), (2, "false")] {
            precondition(FileVaultState.parse(exit: Int32(code), output: output) == .unknown)
        }
        let device = TestDevice()
        var time: TimeInterval = 10
        let suite = "AppLockCheck." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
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
        precondition(!lock.unlocked && !lock.message.isEmpty && reveals == 0)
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
        await Task.yield()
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
        guard device.promptWindow === window, device.prompts == beforeLaunch + 1, !lock.message.isEmpty else {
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
        device.finger = .ready
        device.delay = true
        desktop.applicationWillResignActive(notification)
        desktop.applicationDidBecomeActive(notification)
        try await wait { device.completion != nil }
        precondition(desktop.model == nil)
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
        desktop.togglePanel()
        precondition(desktop.panel?.isVisible == false && desktop.panel?.contentView == nil)
        print("PASS  switching apps keeps the workspace visible and the global shortcut usable")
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
        model.sessionOrganizer.retry()
        try await wait { model.sessionOrganizer.running &&
            FileManager.default.fileExists(atPath: Library.support.appendingPathComponent("lease-running").path) }
        let permissions = try await model.local.sourcePermissions()
        let connected = model.cloud.connected
        desktop.showSetup()
        guard let welcome = desktop.setupPanel, welcome.parent == nil, welcome.level == .normal, !window.isVisible, window.contentView === shell else {
            throw LocalFailure("Missing onboarding panel")
        }
        desktop.settings()
        precondition(model.setupStage == nil && model.page == .settings && welcome.contentView == nil)
        desktop.showSetup()
        guard let reopened = desktop.setupPanel else { throw LocalFailure("Cannot reopen onboarding") }
        reopened.cancelOperation(nil)
        precondition(desktop.setupPanel == nil && model.setupStage == nil)
        model.setupStage = .welcome
        desktop.showSearch()
        precondition(model.setupStage == nil && model.actionPanel == .search)
        model.actionPanel = .closed
        let after = try await model.local.sourcePermissions()
        precondition(after == permissions && model.cloud.connected == connected && model.agents.connected.isEmpty)
        print("PASS  onboarding dismissal, settings and search without changing permissions")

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
        device.cancelled = false
        desktop.togglePanel()
        precondition(desktop.panel?.isVisible == false)
        try await wait { lock.unlocked }
        precondition(window.contentView === shell && desktop.panel?.isVisible == true)
        try await wait { desktop.panel?.firstResponder is NSTextView }
        precondition(model.actionPanel == .search && (desktop.panel?.firstResponder as? NSTextView)?.string == "")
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
        desktop.search()
        try await wait { window.firstResponder is NSTextView }
        let titlebar = window.firstResponder as! NSTextView
        precondition(model.actionPanel == .closed && model.page == .settings)
        titlebar.insertText("回到海岸", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait { titlebar.string == "回到海岸" }
        time += 50
        lastHardwareInput = time
        precondition(timeout.check())
        time += 59
        precondition(lock.unlocked)
        time += 1
        lastHardwareInput = time
        precondition(!timeout.check())
        precondition(!lock.unlocked && window.contentView === screen)
        try await wait { !model.sessionOrganizer.running && !model.sessionOrganizer.loaded &&
            FileManager.default.fileExists(atPath: Library.support.appendingPathComponent("lease-stopped").path) }
        print("PASS  locking interrupts an active local session worker and clears its state")
        try await wait { !lock.busy }
        lock.unlock()
        try await wait { lock.unlocked }
        desktop.search()
        try await wait { (window.firstResponder as? NSTextView)?.string == "" }
        precondition(!model.showingSearch && model.actionPanel == .closed)
        print("PASS  workspace shortcut focuses the titlebar and locking discards its preview")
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

    private static func verifyFirstUse() async throws {
        let suite = "FirstUseLock." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let device = TestDevice()
        device.finger = .unavailable
        device.supportsSystem = true
        let files = FileManager.default
        try files.createDirectory(at: Library.support, withIntermediateDirectories: true)
        precondition(AppLock.isNewLibrary(defaults: prefs))
        // The old onboarding flag alone is not evidence of an empty library.
        try Data("existing".utf8).write(to: Library.database, options: .withoutOverwriting)
        precondition(!AppLock.isNewLibrary(defaults: prefs))
        try files.removeItem(at: Library.database)
        prefs.set(true, forKey: AgentSetupStage.preference)
        precondition(!AppLock.isNewLibrary(defaults: prefs))
        prefs.removeObject(forKey: AgentSetupStage.preference)
        func make(_ first: Bool) -> AppLock {
            let timer = AutoLock(defaults: prefs, now: { 0 }, idleTime: { 0 })
            let lock = AppLock(device: device, firstUse: first, defaults: prefs, timeout: timer, consoleUnlocked: { true })
            timer.expired = { [weak lock] in lock?.lock() }
            lock.canReveal = { true }
            return lock
        }
        let legacy = make(false)
        let oldSetup = await legacy.setupAuthentication()
        precondition(oldSetup.method == .touchID && !oldSetup.available)
        let choices = await legacy.availableMethods()
        precondition(!choices.system && !legacy.requiresSetup && legacy.method == .touchID)
        legacy.unlock(using: .system, english: true)
        legacy.unlock()
        try await wait { !legacy.busy }
        precondition(!legacy.unlocked && device.prompts == 0)

        let fresh = make(true)
        device.finger = .ready
        let firstSetup = await fresh.setupAuthentication()
        precondition(firstSetup.method == .system && firstSetup.available)
        device.supportsSystem = false
        let blocked = await fresh.setupAuthentication()
        precondition(blocked.method == .system && !blocked.available)
        device.finger = .unavailable
        fresh.unlock(using: .system, english: true)
        try await wait { !fresh.busy }
        precondition(fresh.requiresSetup && !fresh.unlocked && device.prompts == 0)
        device.supportsSystem = true
        let available = await fresh.availableMethods()
        precondition(fresh.requiresSetup && !available.touchID && available.system)
        fresh.unlock()
        precondition(!fresh.unlocked && !fresh.busy && device.prompts == 0)
        device.cancelled = true
        fresh.unlock(using: .system, english: true)
        try await wait { !fresh.busy }
        precondition(fresh.requiresSetup && !fresh.unlocked && make(true).requiresSetup)
        precondition(device.requested.last?.0 == .system && device.requested.last?.1 == true)
        precondition(device.lastReason == "enable App Lock")
        device.cancelled = false
        device.delay = true
        fresh.unlock(using: .system, english: true)
        try await wait { device.completion != nil }
        fresh.lock()
        device.completion?.resume(returning: true)
        device.completion = nil
        await Task.yield()
        precondition(!fresh.unlocked && make(true).requiresSetup)
        fresh.unlock(using: .system, english: true)
        try await wait { device.completion != nil }
        device.supportsSystem = false
        device.completion?.resume(returning: true)
        device.completion = nil
        try await wait { !fresh.busy }
        precondition(!fresh.unlocked && make(true).requiresSetup)
        device.supportsSystem = true
        fresh.unlock(using: .system, english: false)
        try await wait { device.completion != nil }
        precondition(device.lastReason == "开启应用锁")
        fresh.canReveal = { false }
        device.completion?.resume(returning: true)
        device.completion = nil
        try await wait { fresh.phase == .waitingForFocus }
        precondition(make(true).requiresSetup)
        fresh.canReveal = { true }
        fresh.revealIfActive()
        precondition(fresh.unlocked && !fresh.requiresSetup && fresh.method == .system)
        fresh.lock()
        device.delay = false
        let reopened = make(false)
        let savedSetup = await reopened.setupAuthentication()
        precondition(savedSetup.method == .system && savedSetup.available)
        precondition(!reopened.requiresSetup && reopened.method == .system)
        reopened.unlock()
        try await wait { reopened.unlocked }
        let valid = await reopened.checkSession()
        precondition(valid && device.requested.last?.0 == .system)
        precondition(device.lastReason == "解锁资料库")
        print("PASS  macOS lock prompt wording for setup and return")
        reopened.timeout.apply(.balanced)
        reopened.lock(forDevice: true)
        precondition(reopened.resumeWithDevice())
        try await wait { reopened.unlocked }
        device.supportsSystem = false
        reopened.recheck()
        try await wait { !reopened.unlocked }
        precondition(!reopened.resumeWithDevice())
        device.supportsSystem = true
        reopened.unlock()
        try await wait { reopened.unlocked }
        reopened.lock(forDevice: true)
        device.supportsSystem = false
        precondition(reopened.resumeWithDevice())
        try await wait { !reopened.suspendedForDevice }
        precondition(!reopened.unlocked && !reopened.resumeWithDevice())

        prefs.removePersistentDomain(forName: suite)
        device.finger = .ready
        device.supportsSystem = true
        let fingerprint = make(true)
        fingerprint.unlock(using: .touchID, english: true)
        try await wait { fingerprint.unlocked }
        precondition(device.requested.last?.0 == .touchID && device.requested.last?.1 == true)
        fingerprint.lock()
        let committed = make(true)
        let count = device.prompts
        let oldFingerprint = await committed.setupAuthentication()
        precondition(oldFingerprint.method == .touchID && oldFingerprint.available)
        device.finger = .lockedOut
        committed.unlock(using: .system, english: false)
        committed.unlock()
        try await wait { !committed.busy }
        precondition(!committed.unlocked && !committed.requiresSetup && committed.method == .touchID && device.prompts == count)
        print("PASS  Explicit macOS setup, stale callbacks, durable selection, return checks and no Touch ID downgrade")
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
        precondition(old.policy == MacLockPolicy(device: .always, idle: .twoHours))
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
        var checks = 0
        let lock = AppLock(device: device, timeout: timeout, now: { start.advanced(by: .seconds(elapsed)) },
                           consoleUnlocked: { checks += 1; return available })
        lock.canReveal = { true }
        precondition(!lock.resumeWithDevice())
        lock.unlock()
        try await wait { lock.unlocked }
        lock.lock(forDevice: true)
        lock.lock(forDevice: true)
        available = false
        elapsed = 7 * 3600
        precondition(lock.resumeWithDevice())
        try await wait { checks > 0 }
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
        await Task.yield()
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
        let preference = "personos.search.showQuickNote"
        precondition(!UserDefaults.standard.bool(forKey: preference))
        defer { UserDefaults.standard.removeObject(forKey: preference) }
        let m = desktop.model!
        let panel = desktop.panel!
        let host = panel.contentView!
        func child<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
            if let found = view as? T { return found }
            for subview in view.subviews {
                if let result = child(subview, type) { return result }
            }
            return nil
        }
        func focused(_ mode: ActionPanelMode = .search, replacing old: NSTextView? = nil) async throws -> NSTextView {
            try await wait {
                guard let editor = panel.firstResponder as? NSTextView else { return false }
                return m.actionPanel == mode && editor !== old && editor.window === panel
            }
            guard let editor = panel.firstResponder as? NSTextView else { throw LocalFailure("Missing editor") }
            return editor
        }
        func key(_ code: UInt16, _ text: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }

        let caret = NSRange(location: NSNotFound, length: 0)
        let left = key(123, "\u{f702}")
        let right = key(124, "\u{f703}")
        let query = try await focused()
        precondition(query.string.isEmpty && query.accessibilityLabel() == "搜索本机原件")
        precondition(desktop.panel === panel && panel.contentView === host && child(host, WKWebView.self) == nil)
        query.setMarkedText("j", selectedRange: .init(location: 1, length: 0), replacementRange: caret)
        precondition(query.hasMarkedText())
        query.setMarkedText("", selectedRange: .init(location: 0, length: 0), replacementRange: caret)
        query.unmarkText()
        precondition(!query.hasMarkedText() && query.string.isEmpty)
        query.setMarkedText("chun", selectedRange: .init(location: 4, length: 0), replacementRange: caret)
        precondition(query.hasMarkedText())
        query.keyDown(with: left)
        precondition(m.actionPanel == .search && panel.firstResponder === query)
        query.unmarkText()
        query.selectAll(nil)
        query.insertText("春天", replacementRange: caret)
        query.keyDown(with: left)
        precondition(query.string == "春天" && query.selectedRange().location == 1)
        query.keyDown(with: right)
        precondition(query.selectedRange().location == 2)
        query.selectAll(nil)
        query.deleteBackward(nil)
        for arrow in [left, right] {
            query.keyDown(with: arrow)
            precondition(m.actionPanel == .search && panel.firstResponder === query && query.string.isEmpty)
        }
        print("PASS  shortcut focuses search, IME cancellation and arrows stay in the same field")

        try await m.local.access("chat", enable: false)
        let older = try await m.local.save("海岸散步，傍晚到灯塔看日落。", file: nil)
        let newer = try await m.local.save("拍一张灯塔的全景。", file: nil)
        let matches = try await m.local.timelineSearch("灯塔", filter: TimelineFilter(), limit: 10, sessions: [])
        precondition(matches.count == 2)
        // The results have their own scroll view, separate from the editor.
        func hasResults(_ view: NSView) -> Bool {
            if let scroll = view as? NSScrollView, scroll !== query.enclosingScrollView { return true }
            return view.subviews.contains { hasResults($0) }
        }
        func compact() -> Bool {
            panel.frame.height == 56 && !hasResults(host) && panel.firstResponder === query
        }
        try await wait { compact() }
        query.insertText(" 　", replacementRange: caret)
        try await Task.sleep(for: .milliseconds(200))
        precondition(compact())

        query.selectAll(nil)
        query.insertText("灯塔", replacementRange: caret)
        try await wait { hasResults(host) }
        query.selectAll(nil)
        query.deleteBackward(nil)
        query.keyDown(with: key(36, "\r"))
        try await wait { compact() }
        precondition(m.query.isEmpty && m.detail == nil && panel.isVisible)

        query.insertText("海岸", replacementRange: caret)
        try await wait { panel.frame.height > 100 }
        query.selectAll(nil)
        query.deleteBackward(nil)
        try await wait { compact() }
        try await Task.sleep(for: .milliseconds(200))
        precondition(compact() && m.query.isEmpty)
        print("PASS  blank and whitespace queries stay compact, clearing discards visible and pending hits")

        query.insertText("灯塔", replacementRange: caret)
        desktop.search()
        try await wait { query.selectedRange().length == 2 && hasResults(host) }
        precondition(m.query.isEmpty && panel.firstResponder === query)
        query.keyDown(with: key(125, "\u{f701}"))
        query.keyDown(with: key(36, "\r"))
        try await wait { m.detail?.id == matches[1].id && !panel.isVisible }
        precondition(m.query == "灯塔" && m.page == .timeline && panel.contentView == nil)
        m.detail = nil
        m.endSearch()
        try await m.local.remove(older.id)
        try await m.local.remove(newer.id)
        try await m.local.access("chat", enable: true)
        try await wait { desktop.window.attachedSheet == nil }
        desktop.showSearch()
        let fresh = try await focused(replacing: query)
        precondition(fresh.string.isEmpty)
        panel.sendEvent(key(53, "\u{1b}"))
        try await wait { !panel.isVisible && panel.contentView == nil }
        print("PASS  local search without analysis, keyboard selection, original and Escape")

        UserDefaults.standard.set(true, forKey: preference)
        desktop.togglePanel()
        let optional = try await focused(replacing: fresh)
        try await wait { panel.frame.height > 56 }
        precondition(optional.string.isEmpty)
        optional.setMarkedText("chun", selectedRange: .init(location: 4, length: 0), replacementRange: caret)
        optional.keyDown(with: left)
        precondition(m.actionPanel == .search && panel.firstResponder === optional)
        optional.unmarkText()
        optional.selectAll(nil)
        optional.deleteBackward(nil)
        optional.keyDown(with: left)
        let draft = try await focused(.record, replacing: optional)
        draft.insertText("记录草稿", replacementRange: caret)
        desktop.search()
        let empty = try await focused(replacing: draft)
        precondition(empty.string.isEmpty)
        empty.keyDown(with: left)
        let restored = try await focused(.record, replacing: empty)
        precondition(restored.string == "记录草稿")
        restored.selectAll(nil)
        restored.deleteBackward(nil)
        restored.keyDown(with: right)
        let search = try await focused(replacing: restored)
        search.keyDown(with: left)
        let note = try await focused(.record, replacing: search)
        UserDefaults.standard.set(false, forKey: preference)
        let compactSearch = try await focused(replacing: note)
        try await wait { panel.frame.height == 56 }
        compactSearch.keyDown(with: left)
        precondition(m.actionPanel == .search && panel.firstResponder === compactSearch)
        panel.sendEvent(key(53, "\u{1b}"))
        try await wait { !panel.isVisible && panel.contentView == nil }
        print("PASS  optional quick note still opens on search, preserves drafts and switches off immediately")
    }
}
