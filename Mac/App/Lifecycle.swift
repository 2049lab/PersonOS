import AppKit
import Carbon.HIToolbox
import Network
import SwiftUI

@MainActor final class HotKeys {
    static let names = ["⌥ 空格", "⌃ ⌥ 空格", "⌥ ⇧ 空格", "⌃ ⇧ N", "关闭"]
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var regularIndex: Int?
    private var demo: (index: Int, invoke: () -> Void)?
    // IDs 1...4 belong to the ordinary search shortcut. Give each frontmost
    // demonstration a distinct ID so a queued event can't open another panel.
    private var demoID: UInt32 = 4
    var invoke: (() -> Void)?
    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, ctx in
                guard let ctx, let event else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard status == noErr, key.signature == 0x5053_4f53 else { return OSStatus(eventNotHandledErr) }
                let target = Unmanaged<HotKeys>.fromOpaque(ctx).takeUnretainedValue()
                let id = key.id
                DispatchQueue.main.async {
                    if id == target.demoID, let demo = target.demo, id > 4 {
                        demo.invoke()
                    } else if id <= 4, target.demo == nil {
                        target.invoke?()
                    }
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func replace(_ i: Int) -> Bool {
        guard demo == nil, Self.names.indices.contains(i) else { return false }
        if i == 4 {
            regularIndex = nil
            release()
            return true
        }
        guard let replacement = Self.register(i) else { return false }
        release()
        registration = replacement
        regularIndex = i
        return true
    }

    // Carbon allows a temporary exclusive registration over other processes'
    // shared registrations, but never over this process's own registration.
    func beginDemo(preferred: Int, invoke: @escaping () -> Void) -> Int {
        if let demo { return demo.index }
        guard (0..<4).contains(preferred), handler != nil else { return 4 }
        release()
        demoID += 1
        for index in [preferred] + (0..<4).filter({ $0 != preferred }) {
            if let ref = Self.register(index, exclusiveID: demoID) {
                registration = ref
                demo = (index, invoke)
                return index
            }
        }
        // All combinations are occupied. Only offer the clickable keycap.
        demo = (4, invoke)
        return 4
    }

    func endDemo() {
        guard demo != nil else { return }
        demo = nil
        release()
        if let regularIndex { registration = Self.register(regularIndex) }
    }

    private static func register(_ i: Int, exclusiveID: UInt32? = nil) -> EventHotKeyRef? {
        let mods = [optionKey, optionKey | controlKey, optionKey | shiftKey, shiftKey | controlKey]
        var replacement: EventHotKeyRef?
        guard
            RegisterEventHotKey(
                UInt32(i == 3 ? kVK_ANSI_N : kVK_Space), UInt32(mods[i]),
                EventHotKeyID(signature: 0x5053_4f53, id: exclusiveID ?? UInt32(i + 1)), GetApplicationEventTarget(),
                exclusiveID == nil ? 0 : UInt32(kEventHotKeyExclusive),
                &replacement) == noErr
        else { return nil }
        return replacement
    }
    private func release() {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
    }
}
private final class QuickPanel: NSPanel {
    override func sendEvent(_ event: NSEvent) {
        Composer.endEditingOutsideText(event, in: self)
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let lock: AppLock
    private let access: LocalAccess
    private let approvals = AccessPanel()
    private let reminder = AccessReminder()
    private let island = AccessIsland()
    var reminderWindow: NSPanel? { island.window ?? reminder.window }
    private(set) var model: PersonModel?
    private var workspace: NSView?
    private var lockScreen: NSView!
    private var promptOnEntry = true
    private var inputMonitor: Any?
    private lazy var keys = HotKeys()
    private(set) var window: NSWindow!
    private(set) var panel: NSPanel?
    private(set) var setupPanel: SetupPanel?
    private var panelCheck: Task<Void, Never>?
    private var status: NSStatusItem?
    private var bus: NSObjectProtocol?
    private var pending: ((PersonModel) -> Void)?
    private var refreshWork: DispatchWorkItem?
    private var journalCleanup: Task<Void, Never>?
    private let network = NWPathMonitor()
    private var offline = false
    private var shortcutNotice: String?
    private var isTest: Bool { ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil }

    init(lock: AppLock, access: LocalAccess? = nil) {
        self.lock = lock
        self.access = access ?? LocalAccess()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        let w = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1336, height: 882),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        w.collectionBehavior.insert(.fullScreenPrimary)
        window = w
        w.isRestorable = false
        w.title = "PersonOS"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.appearance = NSAppearance(named: .aqua)
        let hosting = NSHostingView(rootView: LockScreen(lock: lock, access: access)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        lockScreen = hosting
        lock.presentationWindow = w
        lock.canReveal = { [weak self, weak w] in
            let active = self?.setupPanel ?? w
            return NSApp.isActive && !NSApp.isHidden && active?.isVisible == true && active?.isMiniaturized == false
        }
        lock.didUnlock = { [weak self] in self?.revealWorkspace() }
        lock.timeout.expired = { [weak self] in self?.lockUntilReturn() }
        inputMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
                       .leftMouseDragged, .magnify, .rotate, .swipe]
        ) { [weak self] event in
            guard let self else { return event }
            if self.lock.phase == .unlocked, !self.lock.timeout.valid, !self.lock.timeout.check() {
                self.promptIfNeeded()
                return nil
            }
            // The Mac may have gone idle with PersonOS still frontmost.
            if event.window === self.window, event.type == .keyDown || event.type == .leftMouseDown {
                self.promptIfNeeded()
            }
            return event
        }
        hosting.sizingOptions = [.minSize]
        w.contentView = hosting
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1400, height: 900)
        w.setContentSize(NSSize(width: min(1336, screen.width - 24), height: min(882, screen.height - 24)))
        w.minSize = NSSize(width: 1000, height: 660)
        w.center()
        if !isTest { w.setFrameAutosaveName("PersonOS.Main.1") }
        if !isTest || ProcessInfo.processInfo.environment["PO_KEYS"] == "1" {
            keys.invoke = { [weak self] in self?.togglePanel() }
            let old = UserDefaults.standard.integer(forKey: "poShortcut")
            if !keys.replace(old) {
                let alt = [1, 2, 3, 4].first { keys.replace($0) } ?? 4
                UserDefaults.standard.set(alt, forKey: "poShortcut")
                shortcutNotice = "原快捷键已被占用，全局搜索已设为 " + HotKeys.names[alt]
            }
        }
        if !isTest {
            createStatusItem()
            do { try WidgetBridge.removeLegacyPreviews() }
            catch { shortcutNotice = "未能清除旧版小组件预览，请先移除桌面小组件。" }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(secureSession), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(didSwitchApplication),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(secureSession), name: .init("com.apple.screenIsLocked"), object: nil,
            suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(sessionReturned), name: .init("com.apple.screenIsUnlocked"), object: nil,
            suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(sessionReturned),
                           name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(displayReturned),
                           name: NSWorkspace.screensDidWakeNotification, object: nil)
        access.sessionActive = { [weak lock] in lock?.unlocked == true }
        access.wake = { [weak self] in self?.updateApprovals() }
        access.changed = { [weak self] in self?.updateApprovals() }
        access.decisionCompleted = { [weak self] id, allowed in
            guard let self, self.access.waitingCount == 0, self.lock.unlocked else { return }
            self.island.showDecision(id: id, allowed: allowed) { [weak self] in self?.updateApprovals() }
        }
        access.saved = { [weak self] in self?.markChanged() }
        access.reportFailure = { [weak self] message in self?.model?.notify(message) }
        if !Library.separateInstall { access.start() }
        journalCleanup = Task {
            while !Task.isCancelled {
                if FileManager.default.fileExists(atPath: Library.support.appendingPathComponent("JournalBin").path) {
                    do { try await LocalStore.shared.purgeDeletedJournals() }
                    catch { NSLog("Journal cleanup failed. Will retry.") }
                }
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
        if !CommandLine.arguments.contains("--personos-background") {
            if (!isTest || Library.separateInstall), pending == nil, access.waitingCount == 0,
               !UserDefaults.standard.bool(forKey: AgentSetupStage.preference),
               FileManager.default.isReadableFile(atPath: AgentSetup.document.path) {
                presentSetup()
                NSApp.activate()
            } else {
                showWindow()
            }
        }
    }

    private func updateApprovals() {
        if model?.setupStage != nil, access.waitingCount > 0 || model?.hosted.pending != nil {
            model?.setupStage = nil
        }
        let visible = NSApp.isActive && !NSApp.isHidden && window?.isVisible == true && window?.isMiniaturized == false
        if access.reminderStyle == .island, let key = access.attention {
            approvals.conceal()
            reminder.dismiss()
            island.present(access) { [weak self] in
                guard let self, self.access.attention?.id == key.id, key.expires > Date() else { return }
                self.island.pin()
                self.showWindow()
            }
            return
        }
        if island.decision != nil && lock.unlocked && access.waitingCount == 0 && access.reminderStyle == .island {
            return
        }
        island.dismiss()
        if !visible, access.waitingCount > 0 {
            approvals.conceal()
            guard let key = access.attention else { reminder.dismiss(); return }
            reminder.show(until: key.expires) { [weak self] in
                guard let self, self.access.attention?.id == key.id, key.expires > Date() else { return }
                self.showWindow()
                self.updateApprovals()
            }
            return
        }
        reminder.dismiss()
        guard let model, lock.unlocked else { approvals.conceal(); return }
        approvals.show(access, model.hosted)
    }

    private func startWorkspace() {
        let m = PersonModel()
        model = m
        m.localAccess = access
        access.studio.refreshSources = { [weak m] in m?.agents.reroute() }
        m.hosted.pendingChanged = { [weak self] request in
            guard let self else { return }
            if request != nil && self.access.sessionActive() { self.showWindow() }
            self.updateApprovals()
        }
        m.mainWindow = window
        m.appLock = lock
        m.analysisSettings.onCatalogChanged = { [weak m] in
            m?.sessionOrganizer.catalogChanged()
        }
        m.quickAction = { [weak self] in self?.newNote() }
        m.setupChanged = { [weak self] in self?.updateSetup() }
        m.panelChanged = { [weak self] in self?.updatePanel() }
        m.revealResult = { [weak self] in self?.showWindow() }
        m.setHotKey = { [weak self] code in self?.setShortcut(code) }
        m.lockNow = { [weak self] in self?.lockNow() }
        if isTest, let start = ProcessInfo.processInfo.environment["PO_SCREEN"],
           let page = SectionID(storedTitle: start) {
            m.page = page
            if start == "知识库" {
                m.memoryTab = .knowledge
            } else if start == "洞察" {
                m.memoryTab = .insights
            }
        }
        if let shortcutNotice { m.notify(shortcutNotice) }
        let hosting = NSHostingView(rootView: POShell(m: m).environment(\.locale, Locale(identifier: "zh_CN")))
        hosting.sizingOptions = []
        workspace = hosting
        m.folders.onChanged = { [weak self] in self?.markChanged() }
        m.folders.start()
        m.hi.start()
        m.wechat.start()
        m.redoc.start()
        if !isTest {
            network.pathUpdateHandler = { [weak self] path in
                Task { @MainActor in
                    guard let self else { return }
                    let recovered = self.offline && path.status == .satisfied
                    self.offline = path.status != .satisfied
                    if recovered { self.checkConnectedSources() }
                }
            }
            network.start(queue: .main)
        }
        bus = DistributedNotificationCenter.default().addObserver(forName: Library.bus, object: nil, queue: .main)
        { [weak self] _ in
            Task { @MainActor in self?.markChanged() }
        }
    }

    private func revealWorkspace() {
        guard lock.unlocked else { return }
        let firstOpen = model == nil
        if firstOpen { startWorkspace() }
        guard lock.unlocked, let m = model else { return }
        m.local.vectors.resume()
        m.sessionOrganizer.resume()
        if !Library.separateInstall { access.studio.resume() }
        if window.contentView !== workspace {
            window.contentView = workspace
            // Opening the window should not put the search field into editing mode.
            window.initialFirstResponder = workspace
        }
        status?.button?.image = Mark.menuImage
        m.reload()
        let action = pending
        pending = nil
        if firstOpen, !isTest || Library.separateInstall, action == nil, access.waitingCount == 0,
           setupPanel != nil || !UserDefaults.standard.bool(forKey: AgentSetupStage.preference) {
            m.setupStage = .welcome
        }
        if action != nil, m.setupStage != nil { m.setupStage = nil }
        action?(m)
        updateSetup()
        if !firstOpen { m.agents.refreshAfterWake() }
        if !Library.separateInstall {
            access.resume()
            m.hosted.start()
            m.appleSync.start()
        }
        m.prepareSearch()
        updateApprovals()
    }

    private func presentSetup() {
        guard setupPanel == nil else { return }
        let panel = SetupPanel(parentFrame: window.frame, hotKeys: keys)
        setupPanel = panel
        lock.presentationWindow = panel
        panel.bridge.lock = lock
        panel.bridge.requestUnlock = { [weak self, weak panel] method in
            guard let self, let panel, self.setupPanel === panel else { throw CancellationError() }
            self.promptOnEntry = false
            self.lock.unlock(using: method, english: panel.bridge.english)
            while self.lock.busy {
                try await Task.sleep(for: .milliseconds(70))
                guard self.setupPanel === panel else { throw CancellationError() }
            }
            guard self.lock.unlocked else {
                let en = panel.bridge.english
                if self.lock.requiresSetup {
                    throw LocalFailure(en ? "App Lock is still off. Verify your identity again to turn it on."
                                         : "尚未开启应用锁，请重新验证身份。")
                }
                if method == .touchID && self.lock.touchID != .ready {
                    throw LocalFailure(en ? "Set up Touch ID in System Settings, then retry." : "请在系统设置中启用触控 ID，解锁后重试。")
                }
                throw LocalFailure(en ? "Still locked. Verify your identity again." : "资料库仍已锁定，请重新验证身份。")
            }
            panel.makeFirstResponder(panel.web)
        }
        panel.bridge.close = { [weak self, weak panel] in
            guard let self, let panel, self.setupPanel === panel else { return }
            if let m = self.model, self.lock.unlocked {
                let showConnections = panel.bridge.continueConnections
                let calendar = panel.bridge.continueCalendar
                m.finishSetup()
                if showConnections || calendar { m.route(.sources) }
                if calendar { m.requestedConnector = .calendar }
            } else {
                self.lock.lock()
                self.dismissSetup()
                self.promptOnEntry = true
            }
        }
        window.orderOut(nil)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.web)
    }

    private func dismissSetup() {
        guard let panel = setupPanel else { return }
        setupPanel = nil
        lock.presentationWindow = window
        dismissSheets(panel)
        panel.dismiss()
    }

    private func updateSetup() {
        guard let m = model, lock.unlocked, m.setupStage != nil, window.contentView === workspace else {
            guard setupPanel != nil else { return }
            dismissSetup()
            if lock.unlocked {
                window.makeKeyAndOrderFront(nil)
            }
            return
        }
        presentSetup()
        setupPanel?.bridge.connect(m)
    }

    @objc func showSetup() {
        if setupPanel != nil { showWindow(); return }
        enter { model in
            guard model.mainWindow?.attachedSheet == nil, model.localAccess.waitingCount == 0,
                  model.hosted.pending == nil else { return }
            model.setupStage = .welcome
        }
    }

    // Consume the request before LocalAuthentication can take and return focus.
    private func promptIfNeeded() {
        guard promptOnEntry, lock.phase == .locked, lock.canReveal() else { return }
        if lock.resumeWithDevice() { return }
        promptOnEntry = false
        lock.unlock()
    }

    private func returnToWorkspace(recheck: Bool = true) {
        guard let visible = setupPanel ?? window, visible.isVisible, !visible.isMiniaturized else { return }
        if setupPanel != nil && lock.phase == .locked { return }
        if lock.phase == .unlocked, lock.timeout.check() {
            if recheck { lock.recheck() }
        } else if lock.phase == .waitingForFocus {
            lock.revealIfActive()
        } else {
            promptIfNeeded()
        }
    }

    private func dismissSheets(_ host: NSWindow) {
        for sheet in host.sheets {
            dismissSheets(sheet)
            sheet.orderOut(nil)
            host.endSheet(sheet, returnCode: .cancel)
        }
    }

    @objc private func secureSession(_ notification: Notification) {
        concealWorkspace(forDevice: true)
        promptOnEntry = true
    }

    @objc private func sessionReturned(_ notification: Notification) {
        if !lock.resumeWithDevice() { promptIfNeeded() }
    }

    @objc private func displayReturned(_ notification: Notification) {
        lock.resumeWithDevice()
    }

    private func lockUntilReturn() {
        lockNow()
        promptOnEntry = true
    }

    @objc func lockNow() { concealWorkspace(forDevice: false) }

    private func concealWorkspace(forDevice: Bool) {
        promptOnEntry = false
        hideQuickPanel()
        let showingSetup = setupPanel != nil
        lock.lock(forDevice: forDevice)
        if model == nil, showingSetup {
            // Before authentication only static artwork exists. Keep the introduction
            // through a cancelled fingerprint prompt without exposing any workspace.
            return
        }
        updateSetup()
        approvals.reset()
        access.lock(forDevice: forDevice)
        reminder.dismiss()
        island.dismiss()
        model?.hosted.stop()
        model?.appleSync.stop()
        model?.timeStories.conceal()
        model?.suspendReads()
        pending = nil
        refreshWork?.cancel()
        guard let window, window.contentView !== lockScreen else { return }
        if let modal = NSApp.modalWindow {
            NSApp.abortModal()
            modal.orderOut(nil)
        }
        window.makeFirstResponder(nil)
        dismissSheets(window)
        model?.showImport = false
        model?.detail = nil
        window.initialFirstResponder = nil
        window.contentView = lockScreen
        if showingSetup { window.orderFront(nil) }
        window.displayIfNeeded()
        status?.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "PersonOS 已锁定")
    }

    @objc private func didSwitchApplication(_ notification: Notification) {
        guard lock.busy,
              let active = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              active.activationPolicy == .regular, active.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        lockUntilReturn()
    }

    @objc private func didWake(_ notification: Notification) {
        secureSession(notification)
        lock.resumeWithDevice()
        model?.agents.refreshAfterWake()
        if !Library.separateInstall { model?.localAccess.studio.client.flush() }
        model?.folders.refresh()
        checkConnectedSources()
    }
    private func checkConnectedSources() {
        guard let m = model else { return }
        for source in [m.hi, m.redoc, m.wechat] where source.connected && !source.running {
            source.schedule()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        lock.lock()
        model?.suspendReads()
        updateSetup()
        approvals.reset()
        journalCleanup?.cancel()
        access.stop()
        reminder.dismiss()
        island.dismiss()
        model?.hosted.stop()
        model?.appleSync.stop()
        model?.folders.stop()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        let center = DistributedNotificationCenter.default()
        center.removeObserver(self)
        if let bus { center.removeObserver(bus) }
        network.cancel()
    }
    func markChanged() {
        guard lock.unlocked else { return }
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lock.unlocked else { return }
            self.model?.reload()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
    func applicationWillResignActive(_ notification: Notification) {
        setupPanel?.suspendShortcut()
        if lock.phase == .locked { promptOnEntry = true }
    }

    private func hideWindow() {
        hideQuickPanel()
        if lock.busy { lockUntilReturn() }
        else if lock.phase == .locked { promptOnEntry = true }
    }

    func applicationWillHide(_ notification: Notification) { hideWindow() }
    func applicationDidResignActive(_ notification: Notification) { updateApprovals() }
    func applicationDidHide(_ notification: Notification) { updateApprovals() }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        setupPanel?.fitScreen()
        reminder.dismiss()
        updateApprovals()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        setupPanel?.refreshShortcut()
        returnToWorkspace()
        updateApprovals()
    }
    func applicationDidUnhide(_ notification: Notification) { returnToWorkspace() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last, url.scheme == "personos", let host = url.host,
              ["record", "search", "health", "item", "timeline"].contains(host) else { return }
        if url.host == "record" {
            newNote()
        } else {
            enter { $0.deepLink(url) }
        }
    }

    /// Menu, URL, widget and hotkey actions wait here without constructing a data model or a draft.
    private func enter(_ action: @escaping (PersonModel) -> Void) {
        if setupPanel != nil && model == nil { showWindow(); return }
        if window != nil { showWindow() }
        guard lock.unlocked, let model else {
            pending = action
            return
        }
        if model.setupStage != nil { model.setupStage = nil }
        action(model)
    }

    @objc func showWindow() {
        if lock.phase == .locked { promptOnEntry = true }
        hideQuickPanel()
        if NSApp.isHidden { NSApp.unhide(nil) }
        if let setupPanel {
            if setupPanel.isMiniaturized { setupPanel.deminiaturize(nil) }
            setupPanel.fitScreen()
            setupPanel.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        returnToWorkspace(recheck: false)
    }
    func setShortcut(_ n: Int) {
        guard !Library.separateInstall else { return }
        guard lock.unlocked, let m = model, n != UserDefaults.standard.integer(forKey: "poShortcut") else { return }
        guard keys.replace(n) else {
            m.error = "这个快捷键已被占用，请换一个。"
            return
        }
        UserDefaults.standard.set(n, forKey: "poShortcut")
        m.shortcuts += 1
    }
    private func hideQuickPanel() {
        panelCheck?.cancel()
        panelCheck = nil
        if let model, model.actionPanel != .closed { model.actionPanel = .closed }
    }

    @objc func togglePanel() {
        if let setupPanel {
            showWindow()
            setupPanel.shortcut("find")
            return
        }
        if panel?.isVisible == true || panelCheck != nil {
            if panel?.attachedSheet == nil { hideQuickPanel() }
            return
        }
        if !NSApp.isActive, lock.phase == .unlocked, let model, lock.timeout.check() {
            // Recheck device security without bringing the main window forward.
            panelCheck = Task { [weak self] in
                guard let self else { return }
                let ready = await self.lock.checkSession()
                guard !Task.isCancelled else { return }
                self.panelCheck = nil
                if ready { model.openSearch() }
                else if self.lock.phase == .locked { self.togglePanel() }
            }
        } else if lock.unlocked, let model {
            model.openSearch()
        } else {
            enter { $0.openSearch() }
        }
    }

    private func updatePanel() {
        guard let m = model else { return }
        if m.actionPanel == .closed {
            guard let panel else { return }
            dismissSheets(panel)
            panel.orderOut(nil)
            panel.contentView = nil
            return
        }
        guard panel?.isVisible != true, lock.unlocked else { return }
        if m.setupStage != nil { m.setupStage = nil }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 18, dy: 18)
        let width = min(568, bounds.width)
        let frame = NSRect(x: round(bounds.midX - width / 2), y: round(bounds.midY + bounds.height * 0.19 - QuickSurface.compactHeight),
                           width: width, height: QuickSurface.compactHeight)
        let p = panel ?? QuickPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                                    backing: .buffered, defer: false)
        p.isRestorable = false
        p.level = .floating
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.hasShadow = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.delegate = self
        p.setFrame(frame, display: false)
        let root = QuickSurface(m: m, availableHeight: bounds.height) { [weak p] height in
            guard let p, height >= QuickSurface.compactHeight else { return }
            let visible = p.screen?.visibleFrame.insetBy(dx: 18, dy: 18) ?? bounds
            var next = p.frame
            next.size.height = min(ceil(height), visible.height)
            next.origin.y = max(visible.minY, p.frame.maxY - next.height)
            if p.frame != next { p.setFrame(next, display: true) }
        }
        let host = NSHostingView(rootView: root.environment(\.locale, Locale(identifier: "zh_CN")))
        host.sizingOptions = []
        panel = p
        p.contentView = host
        p.makeKeyAndOrderFront(nil)
    }
    func windowWillMiniaturize(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === window {
            hideWindow()
        }
    }
    func windowDidDeminiaturize(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === window { returnToWorkspace(); updateApprovals() }
    }
    func windowDidMiniaturize(_ notification: Notification) { updateApprovals() }
    func windowWillClose(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === window { lockUntilReturn() }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        if let w = notification.object as? NSWindow, w === window {
            returnToWorkspace(recheck: false)
        }
    }
    func windowDidResignKey(_ notification: Notification) {
        if let w = notification.object as? NSPanel, w === panel, w.attachedSheet == nil { hideQuickPanel() }
    }
    @objc func newNote() { enter { $0.compose() } }
    @objc func importOriginals() { enter { $0.showImport = true } }
    @objc func showMemory() { enter { $0.route(.memory) } }
    @objc func showSearch() { enter { $0.openSearch() } }
    @objc func showTimeline() { enter { $0.route(.timeline) } }
    @objc func search() {
        if setupPanel != nil { return }
        if panel?.isVisible == true, let model {
            if panel?.attachedSheet == nil { model.openSearch() }
            return
        }
        enter { m in
            let studio = m.localAccess.studio
            if studio.remoteView && (studio.browsing || studio.config.hosting)
                && (m.page == .timeline || m.page == .memory) {
                studio.findFocus += 1
                return
            }
            switch m.page {
            case .sources: m.connectorFindFocus += 1
            case .memory: m.findInMemory()
            case .audit: m.auditFindFocus += 1
            default: m.findFocus += 1
            }
        }
    }
    @objc func showSources() { enter { $0.route(.sources) } }
    @objc func showAccess() { enter { $0.route(.access) } }
    @objc func showAudit() { enter { $0.route(.audit) } }
    @objc func settings() {
        enter { m in
            m.settingsKey = 0
            m.route(.settings)
        }
    }
    func menuEntry(_ text: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem
    {
        let v = NSMenuItem(title: text, action: action, keyEquivalent: key)
        v.target = target ?? self
        return v
    }
    private func addNavigation(to menu: NSMenu, shortcuts: Bool) {
        menu.addItem(menuEntry(SectionID.timeline.rawValue, #selector(showTimeline), shortcuts ? "1" : ""))
        menu.addItem(menuEntry("记忆", #selector(showMemory), shortcuts ? "2" : ""))
        menu.addItem(menuEntry(SectionID.sources.rawValue, #selector(showSources)))
        menu.addItem(menuEntry(SectionID.access.rawValue, #selector(showAccess)))
        menu.addItem(menuEntry(SectionID.audit.rawValue, #selector(showAudit)))
    }
    func buildMenu() {
        let main = NSMenu()
        func top(_ s: String) -> NSMenu {
            let a = NSMenuItem()
            let sub = NSMenu(title: s)
            a.submenu = sub
            main.addItem(a)
            return sub
        }
        let app = top("PersonOS")
        app.addItem(
            menuEntry("关于 PersonOS", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp))
        app.addItem(menuEntry("重新体验 PersonOS", #selector(showSetup)))
        app.addItem(menuEntry("设置…", #selector(settings), ","))
        app.addItem(menuEntry("立即锁定", #selector(lockNow), "l"))
        app.addItem(.separator())
        app.addItem(menuEntry("隐藏 PersonOS", #selector(NSApplication.hide(_:)), "h", target: NSApp))
        app.addItem(menuEntry("退出 PersonOS", #selector(NSApplication.terminate(_:)), "q", target: NSApp))
        let file = top("文件")
        file.addItem(menuEntry("写记录", #selector(newNote), "n"))
        file.addItem(menuEntry("导入资料…", #selector(importOriginals), "i"))
        file.addItem(menuEntry("查找", #selector(search), "f"))
        file.addItem(.separator())
        addNavigation(to: file, shortcuts: true)
        file.addItem(.separator())
        file.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        let edit = top("编辑")
        for (s, sel, key) in [
            ("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"),
            ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
        ] { edit.addItem(withTitle: s, action: Selector(sel), keyEquivalent: key) }
        let win = top("窗口")
        win.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }
    func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "PersonOS 已锁定")
        item.button?.toolTip = "PersonOS"
        let menu = NSMenu()
        menu.addItem(menuEntry("新建手记", #selector(newNote)))
        menu.addItem(menuEntry("搜索本机原件", #selector(showSearch)))
        menu.addItem(.separator())
        addNavigation(to: menu, shortcuts: false)
        menu.addItem(.separator())
        menu.addItem(menuEntry("立即锁定", #selector(lockNow)))
        menu.addItem(menuEntry("设置…", #selector(settings)))
        menu.addItem(menuEntry("退出 PersonOS", #selector(NSApplication.terminate(_:)), target: NSApp))
        item.menu = menu
        status = item
    }
}
#if !PERSONOS_NODE
@main enum PersonOSApp {
    @MainActor static func main() {
        umask(0o077)
        #if PERSONOS_SEPARATE_LIBRARY
        LibraryInstallation.prepare()
        #endif
        let app = NSApplication.shared
        let delegate = Desktop(lock: AppLock(device: MacSecurity(), firstUse: AppLock.isNewLibrary()))
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
