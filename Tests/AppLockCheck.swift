import AppKit
import LocalAuthentication
import SwiftUI
import WebKit

@MainActor private final class TestDevice: DeviceSecurity {
    var disk = FileVaultState.enabled
    var finger = FingerprintState.ready
    var success = true
    var cancelled = false
    var prompts = 0
    var completion: CheckedContinuation<Bool, Never>?
    var delay = false

    func inspect() async -> SecurityRequirements {
        SecurityRequirements(fileVault: disk, touchID: finger)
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
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(FileVaultState.parse(exit: 0, output: "true\n") == .enabled)
        precondition(FileVaultState.parse(exit: 1, output: "false\n") == .disabled)
        for (code, output) in [(1, "true"), (0, "false"), (0, ""), (0, "not true"), (2, "false")] {
            precondition(FileVaultState.parse(exit: Int32(code), output: output) == .unknown)
        }
        let actual = await MacSecurity().inspect()
        print("Read-only system check:", actual.fileVault, actual.touchID, "unlocked console", MacConsole.isUnlocked())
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
        for disk in [FileVaultState.disabled, .unknown] {
            device.disk = disk
            lock.unlock()
            try await wait { !lock.busy }
            precondition(!lock.unlocked && device.prompts == 0 && reveals == 0)
        }
        device.disk = .enabled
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
        device.disk = .disabled
        device.completion?.resume(returning: true)
        device.completion = nil
        try await wait { !lock.busy }
        precondition(!lock.unlocked && reveals == 0)
        device.disk = .enabled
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
        device.disk = .disabled
        desktop.showTimeline()
        desktop.newNote()
        desktop.search()
        desktop.settings()
        desktop.application(NSApp, open: [URL(string: "personos://chat")!])
        try await wait { !lock.busy }
        precondition(desktop.model == nil && desktop.panel == nil && window.contentView === screen)
        precondition(!FileManager.default.fileExists(atPath: Library.database.path))
        precondition(device.prompts == beforeLaunch + 1 && lock.requirements?.fileVault == .disabled)
        try await capture(screen, name: "setup")
        device.disk = .enabled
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
        precondition(shell !== screen && desktop.model?.page == .timeline && desktop.model?.actionPanel == .input)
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
        model.setupStage = .welcome
        try await capture(shell, name: "welcome")
        desktop.settings()
        guard model.setupStage == nil, model.page == .settings else {
            throw LocalFailure("Settings remained hidden behind the welcome screen")
        }
        model.setupStage = .select
        try await wait { !model.agents.scanning && model.agents.discoveries.count == LocalAgent.allCases.count }
        precondition(model.agents.connected.isEmpty)
        try await capture(shell, name: "agent-selection")
        desktop.search()
        guard model.setupStage == nil, model.page == .timeline, model.showingSearch else {
            throw LocalFailure("Search remained hidden behind agent setup")
        }
        model.endSearch()
        print("PASS  first-run navigation opens settings and search without connecting any agent")
        desktop.settings()
        desktop.model?.settingsKey = 3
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
        // 2 seconds have already elapsed. Neither returning, leaving nor hiding resets the clock.
        time += 28
        desktop.applicationWillResignActive(notification)
        time += 10
        desktop.applicationWillHide(notification)
        time += 20
        device.cancelled = true
        desktop.applicationDidBecomeActive(notification)
        precondition(window.contentView === screen && shell.window == nil)
        precondition(desktop.model?.canPresent == false)
        try await wait { !lock.busy }
        precondition(device.prompts == firstCount + 1)
        try await capture(screen, name: "locked")
        device.cancelled = false
        desktop.togglePanel()
        precondition(desktop.panel?.isVisible == false)
        try await wait { lock.unlocked }
        precondition(window.contentView === shell && desktop.panel?.isVisible == true)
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
        desktop.applicationWillResignActive(notification)
        device.disk = .disabled
        desktop.applicationDidBecomeActive(notification)
        try await wait { lock.phase == .locked }
        precondition(window.contentView === screen)
        device.disk = .enabled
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
        device.disk = .disabled
        precondition(lock.resumeWithDevice())
        try await wait { !lock.suspendedForDevice }
        precondition(!lock.unlocked && !lock.resumeWithDevice())
        print("PASS  same device, delayed unlock, repeated sleep, 8-hour boundary, always, manual override and FileVault recheck")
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
        let host = panel.contentView!
        func child<T: NSView>(_ view: NSView, _ type: T.Type) -> T? {
            if let found = view as? T { return found }
            for subview in view.subviews {
                if let result = child(subview, type) { return result }
            }
            return nil
        }
        func field() -> NSTextView? { child(host, NSTextView.self) }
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
        func press(_ code: UInt16, _ characters: String) async throws {
            guard let editor = field() else { throw LocalFailure("No focused input") }
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)!)
            try await Task.sleep(for: .milliseconds(150))
        }
        try await wait { field() != nil }
        try await Task.sleep(for: .milliseconds(230))
        precondition(m.actionPanel == .record && panel.frame.height < 120)
        try await capture(host, name: "quick-record")
        precondition(panel.firstResponder === field())
        try await press(124, "\u{f703}")
        precondition(m.actionPanel == .input && desktop.panel === panel && panel.contentView === host)
        precondition(field() != nil && child(host, WKWebView.self) == nil)
        try await capture(host, name: "quick-ask")
        precondition(panel.firstResponder === field())
        try await checkPreedit("ask")
        field()?.setMarkedText("chun", selectedRange: NSRange(location: 4, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(field()?.hasMarkedText() == true)
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .input)
        field()?.unmarkText()
        field()?.selectAll(nil)
        field()?.insertText("春天", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .input && m.desk.draft == "春天" && field()?.selectedRange().location == 1)
        field()?.selectAll(nil)
        field()?.deleteBackward(nil)
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .record && m.desk.draft.isEmpty)
        try await checkPreedit("record")
        print("PASS  no placeholder under pinyin during composition, restored on cancellation in both modes")
        field()?.insertText("记录草稿", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(150))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 80, y: panel.frame.height - 22),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        try await wait { m.actionPanel == .input && field()?.string.isEmpty == true }
        try await press(123, "\u{f702}")
        precondition(m.actionPanel == .record && field()?.string == "记录草稿")
        field()?.selectAll(nil)
        field()?.deleteBackward(nil)
        try await press(124, "\u{f703}")
        // A missing engine must not turn typed text into a UI command or make an external call.
        struct EmptyCatalog: PAConfigurationStore {
            func read() throws -> Data? { nil }
            func replace(_ data: Data) throws { throw LocalFailure("Unexpected write") }
            func remove() throws { throw LocalFailure("Unexpected deletion") }
        }
        desktop.togglePanel()
        m.replies = PASettings(vault: EmptyCatalog(), availableAgents: [])
        try await m.local.access("chat", enable: false)
        let excerpt = try await m.local.save("输入框引用样例", file: nil)
        m.openActions(original: excerpt.id)
        try await wait { panel.contentView.flatMap { child($0, NSTextView.self) } != nil }
        try await Task.sleep(for: .milliseconds(200))
        guard m.desk.pinned.first?.id == excerpt.id, m.desk.failure == nil else {
            throw LocalFailure("Owner attachment blocked by chat permission")
        }
        let fieldAfterReopen = child(panel.contentView!, NSTextView.self)!
        fieldAfterReopen.insertText("搜索原件 春天", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(150))
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        try await wait { m.desk.failure != nil }
        precondition(m.query.isEmpty && m.desk.draft == "搜索原件 春天" && panel.isVisible)
        precondition(m.desk.failure == "当前没有可用的回答服务。" && m.desk.permission == nil)
        try await m.local.remove(excerpt.id)
        try await m.local.access("chat", enable: true)
        print("PASS  in-app attachment and submit need no chat approval even with legacy opt-out")
        m.desk.draft = ""
        desktop.togglePanel()
        m.openActions()
        try await wait { panel.isVisible && panel.contentView != nil }
        let sameWindow = panel.contentView!
        let top = panel.frame.maxY
        m.actionPanel = .expanded
        m.answers.save([Discussion(turns: [
            Turn(question: "摄影入门先学什么？", reply: "先练构图。试着用三个不同的角度拍同一个物体。"),
            Turn(question: "用手机也可以吗？", reply: "可以。用手机的主摄镜头，保持焦距不变，走近或后退来调整画面。")
        ])])
        try await wait { panel.frame.height > 210 && child(sameWindow, WKWebView.self) != nil }
        try await Task.sleep(for: .milliseconds(250))
        precondition(panel.frame.maxY == top && panel.contentView === sameWindow && desktop.panel === panel)
        try await capture(sameWindow, name: "quick-answer")
        m.desk.draft = "保留草稿"
        desktop.togglePanel()
        precondition(m.answers.value.isEmpty && !panel.isVisible && m.desk.draft == "保留草稿")
        m.openActions()
        try await wait { panel.contentView.flatMap { child($0, NSTextView.self) }?.string == "保留草稿" }
        precondition(m.actionPanel == .input && child(panel.contentView!, WKWebView.self) == nil)
        m.desk.draft = ""
        try await Task.sleep(for: .milliseconds(150))
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
              context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
              isARepeat: false, keyCode: 53)!
        panel.sendEvent(escape)
        try await wait { !panel.isVisible }
        print("PASS  marked text, autofocus and Escape from the panel responder")
        print("PASS  same quick window, arrows, caret movement, no command interception, auto-height, follow-up, fresh start and draft")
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
