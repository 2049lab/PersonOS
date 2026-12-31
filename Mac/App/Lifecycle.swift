import AppKit
import Carbon.HIToolbox
import Network
import SwiftUI

@MainActor final class HotKeys {
    static let names = [String(localized: "⌥ 空格"), String(localized: "⌃ ⌥ 空格"), String(localized: "⌥ ⇧ 空格"), "⌃ ⇧ N", String(localized: "关")]
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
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
                DispatchQueue.main.async { target.invoke?() }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func replace(_ i: Int) -> Bool {
        guard Self.names.indices.contains(i) else { return false }
        if i == 4 {
            release()
            return true
        }
        let mods = [optionKey, optionKey | controlKey, optionKey | shiftKey, shiftKey | controlKey]
        var replacement: EventHotKeyRef?
        guard
            RegisterEventHotKey(
                UInt32(i == 3 ? kVK_ANSI_N : kVK_Space), UInt32(mods[i]),
                EventHotKeyID(signature: 0x5053_4f53, id: UInt32(i + 1)), GetApplicationEventTarget(), 0,
                &replacement) == noErr
        else { return false }
        release()
        registration = replacement
        return true
    }
    func release() {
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
    private var registryReady = false
    private var previousRunInterrupted = false
    private var libraryOpening: Task<Void, Never>?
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

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !isTest else { return }
        HubUpdateNotifications.shared.bind { [weak self] in
            self?.enter { model in
                model.route(.sources)
                HubStore.shared.updatesRequested = true
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !isTest {
            previousRunInterrupted = WorkspaceRun.begin()
            AppUpdates.shared.start()
        }
        buildMenu()
        if !isTest { ReleaseNotices.shared.start() }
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
            .environment(\.locale, .autoupdatingCurrent))
        lockScreen = hosting
        lock.presentationWindow = w
        lock.canReveal = { [weak w] in
            NSApp.isActive && !NSApp.isHidden && w?.isVisible == true && w?.isMiniaturized == false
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
        if !Library.separateInstall, !isTest || ProcessInfo.processInfo.environment["PO_KEYS"] == "1" {
            keys.invoke = { [weak self] in self?.togglePanel() }
            let old = UserDefaults.standard.integer(forKey: "poShortcut")
            if !keys.replace(old) {
                let alt = [1, 2, 3, 4].first { keys.replace($0) } ?? 4
                UserDefaults.standard.set(alt, forKey: "poShortcut")
                shortcutNotice = String(localized: "原快捷键已被占用，快捷浮窗已设为 \(HotKeys.names[alt])")
            }
        }
        if !isTest {
            createStatusItem()
            do { try WidgetBridge.removeLegacyPreviews() }
            catch { shortcutNotice = String(localized: "未能清除旧版小组件预览，请先移除桌面小组件。") }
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
        if (try? StoreUpgrade.registry.isReady()) == true { startAccess() }
        if pending != nil || !CommandLine.arguments.contains("--personos-background") { showWindow() }
    }

    private func startAccess() {
        registryReady = true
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
        HubStore.shared.start()
        let m = PersonModel()
        model = m
        m.localAccess = access
        access.personalHost.refreshSources = { [weak m] in m?.agents.reroute() }
        m.hosted.pendingChanged = { [weak self] request in
            guard let self else { return }
            if request != nil && self.access.sessionActive() { self.showWindow() }
            self.updateApprovals()
        }
        m.mainWindow = window
        m.appLock = lock
        m.setupChanged = { [weak self] in self?.updateSetup() }
        m.panelChanged = { [weak self] in self?.updatePanel() }
        m.revealResult = { [weak self] in self?.showWindow() }
        m.setHotKey = { [weak self] code in self?.setShortcut(code) }
        m.lockNow = { [weak self] in self?.lockNow() }
        if isTest, let start = ProcessInfo.processInfo.environment["PO_SCREEN"],
           let page = SectionID(storedTitle: start) {
            m.page = page
            if page == .settings, start != page.rawValue { m.settingsPane = .devices }
            if start == "知识库" {
                m.memoryTab = .knowledge
            } else if start == "洞察" {
                m.memoryTab = .insights
            }
        }
        if let shortcutNotice { m.notify(shortcutNotice) }
        let hosting = NSHostingView(rootView: POShell(m: m).environment(\.locale, .autoupdatingCurrent))
        hosting.sizingOptions = []
        workspace = hosting
        m.folders.onChanged = { [weak self] in self?.markChanged() }
        m.folders.start()
        m.appActivity.onChanged = { [weak self] in self?.markChanged() }
        m.connections.onChanged = { [weak self] in self?.markChanged() }
        m.planner.onChanged = { [weak self] in self?.markChanged() }
        HubStore.shared.startProfiles(m)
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

    private func prepareRegistry(restore: Bool = false) {
        guard lock.unlocked, libraryOpening == nil else { return }
        func display(_ error: Error?) {
            window.contentView = NSHostingView(rootView: LibraryRecovery(error: error, retry: { [weak self] restore in
                self?.prepareRegistry(restore: restore)
            }, lock: { [weak self] in self?.lockNow() }))
        }
        display(nil)
        libraryOpening = Task {
            let opening = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                if restore { try StoreUpgrade.registry.restoreMissing() }
                _ = try Archive.openRegistry()
            }
            let result = await withTaskCancellationHandler {
                await opening.result
            } onCancel: { opening.cancel() }
            guard !Task.isCancelled else { return }
            libraryOpening = nil
            guard lock.unlocked else { return }
            switch result {
            case .success:
                startAccess()
                revealWorkspace()
            case .failure(let error):
                display(error)
            }
        }
    }

    private func revealWorkspace() {
        guard lock.unlocked else { return }
        guard registryReady else { prepareRegistry(); return }
        let firstOpen = model == nil
        if firstOpen { startWorkspace() }
        guard lock.unlocked, let m = model else { return }
        if !isTest { m.appActivity.resume() }
        if !isTest {
            m.planner.resume()
            m.connections.resume()
        }
        m.local.vectors.resume()
        if !Library.separateInstall { access.personalHost.resume() }
        if firstOpen, !isTest, !access.personalHost.config.hosting {
            Task { await BundledNode.refreshInboxAfterUpgrade() }
        }
        if firstOpen, previousRunInterrupted {
            // Enter the regular unlocked home without replaying any pending write.
            previousRunInterrupted = false
            ArchiveHealth.record(.startup, .unexpectedQuit, .reopened)
            m.notify(String(localized: "上次未正常退出，已重新打开时间线。"))
        }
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
           !UserDefaults.standard.bool(forKey: AgentSetupStage.preference) {
            m.setupStage = .welcome
        }
        if action != nil, m.setupStage != nil { m.setupStage = nil }
        action?(m)
        updateSetup()
        if !Library.separateInstall { access.resume() }
        if !firstOpen { m.agents.refreshAfterWake() }
        if !Library.separateInstall {
            m.hosted.start()
            m.appleSync.start()
        }
        m.prepareSearch()
        updateApprovals()
    }

    private func updateSetup() {
        guard let m = model, lock.unlocked, m.setupStage != nil, window.contentView === workspace else {
            if let setupPanel {
                dismissSheets(setupPanel)
                setupPanel.dismiss()
                self.setupPanel = nil
            }
            return
        }
        guard setupPanel == nil else { return }
        let panel = SetupPanel(model: m, parent: window)
        setupPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    @objc func showSetup() {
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
        guard let window, window.isVisible, !window.isMiniaturized else { return }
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
        model?.appActivity.suspend()
        model?.planner.suspend()
        model?.connections.suspend()
        libraryOpening?.cancel()
        libraryOpening = nil
        lock.lock(forDevice: forDevice)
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
        window.displayIfNeeded()
        status?.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "PersonOS 已锁定"))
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
        AppUpdates.shared.didWake()
        lock.resumeWithDevice()
        model?.agents.refreshAfterWake()
        if !Library.separateInstall { model?.localAccess.personalHost.client.flush() }
        model?.folders.refresh()
        checkConnectedSources()
    }
    private func checkConnectedSources() {
        guard let m = model else { return }
        for source in [m.hi, m.redoc, m.wechat] where source.connected && !source.paused && !source.running {
            source.schedule()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        if !isTest { WorkspaceRun.end() }
        lock.lock()
        model?.suspendReads()
        updateSetup()
        approvals.reset()
        libraryOpening?.cancel()
        journalCleanup?.cancel()
        access.stop()
        reminder.dismiss()
        island.dismiss()
        model?.hosted.stop()
        model?.appleSync.stop()
        model?.appActivity.suspend()
        model?.planner.suspend()
        model?.connections.suspend()
        model?.folders.stop()
        model?.hi.stopWorker()
        model?.wechat.stopWorker()
        model?.redoc.stopWorker()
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
        reminder.dismiss()
        updateApprovals()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        returnToWorkspace()
        updateApprovals()
    }
    func applicationDidUnhide(_ notification: Notification) { returnToWorkspace() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !Library.separateInstall else { return }
        if !isTest, let url = urls.last, ReleaseSignal.accepts(url) {
            DispatchQueue.main.async { AppUpdates.shared.checkForUpdates() }
            return
        }
        guard let url = urls.last, url.scheme == "personos", let host = url.host,
              ["record", "search", "health", "item", "timeline"].contains(host) else { return }
        if url.host == "record", model?.quickRecordingEnabled == true {
            if panel?.isVisible != true { togglePanel() }
        } else {
            enter { $0.deepLink(url) }
        }
    }

    /// Menu, URL, widget and hotkey actions wait here without constructing a data model or a draft.
    private func enter(_ action: @escaping (PersonModel) -> Void) {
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
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        returnToWorkspace(recheck: false)
    }
    func setShortcut(_ n: Int) {
        guard !Library.separateInstall else { return }
        guard lock.unlocked, let m = model, n != UserDefaults.standard.integer(forKey: "poShortcut") else { return }
        guard keys.replace(n) else {
            m.error = String(localized: "这个快捷键已被占用，请换一个。")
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
                if ready { model.openQuickPanel() }
                else if self.lock.phase == .locked { self.togglePanel() }
            }
        } else if lock.unlocked, let model {
            model.openQuickPanel()
        } else {
            enter { $0.openQuickPanel() }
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
        let anchor = m.actionPanel == .search && window?.isKeyWindow == true ? window : nil
        guard let screen = anchor?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: POS.posSpace20, dy: POS.posSpace20)
        let width = min(POS.posSizeSearchPreview, bounds.width)
        let center = anchor?.frame ?? bounds
        let left = min(max(bounds.minX, center.midX - width / 2), bounds.maxX - width)
        let top = min(bounds.maxY, max(bounds.midY, center.midY + center.height * 0.30))
        let frame = NSRect(x: round(left), y: round(top - 89), width: width, height: 89)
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
            guard let p, height >= 60 else { return }
            let visible = p.screen?.visibleFrame.insetBy(dx: 18, dy: 18) ?? bounds
            var next = p.frame
            next.size.height = min(ceil(height), visible.height)
            next.origin.y = max(visible.minY, p.frame.maxY - next.height)
            if p.frame != next { p.setFrame(next, display: true) }
        }
        let host = NSHostingView(rootView: root.environment(\.locale, .autoupdatingCurrent))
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
        if panel?.isVisible == true, let model {
            if panel?.attachedSheet == nil { model.openSearch() }
            return
        }
        enter { m in
            let personalHost = m.localAccess.personalHost
            if personalHost.remoteView && (personalHost.browsing || personalHost.config.hosting)
                && (m.page == .timeline || m.page == .memory) {
                personalHost.findFocus += 1
                return
            }
            switch m.page {
            case .sources: m.connectorFindFocus += 1
            case .memory: m.findInMemory()
            case .audit: m.auditFindFocus += 1
            case .timeline where m.showingSearch: m.findFocus += 1
            default: m.openSearch()
            }
        }
    }
    @objc func showSources() { enter { $0.route(.sources) } }
    @objc func showAudit() { enter { $0.route(.audit) } }
    @objc func settings() {
        enter { $0.openSettings(.general) }
    }
    func menuEntry(_ text: String, _ action: Selector, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem
    {
        let v = NSMenuItem(title: text, action: action, keyEquivalent: key)
        v.target = target ?? self
        return v
    }
    private func addNavigation(to menu: NSMenu, shortcuts: Bool) {
        menu.addItem(menuEntry(SectionID.timeline.title, #selector(showTimeline), shortcuts ? "1" : ""))
        menu.addItem(menuEntry(SectionID.memory.title, #selector(showMemory), shortcuts ? "2" : ""))
        menu.addItem(menuEntry(SectionID.sources.title, #selector(showSources)))
        menu.addItem(menuEntry(SectionID.audit.title, #selector(showAudit)))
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
            menuEntry(String(localized: "关于 PersonOS"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp))
        AppUpdates.shared.addCheckItem(to: app)
        app.addItem(menuEntry(String(localized: "重新体验 PersonOS"), #selector(showSetup)))
        app.addItem(menuEntry(String(localized: "设置…"), #selector(settings), ","))
        app.addItem(menuEntry(String(localized: "立即锁定"), #selector(lockNow), "l"))
        app.addItem(.separator())
        app.addItem(menuEntry(String(localized: "隐藏 PersonOS"), #selector(NSApplication.hide(_:)), "h", target: NSApp))
        app.addItem(menuEntry(String(localized: "退出 PersonOS"), #selector(NSApplication.terminate(_:)), "q", target: NSApp))
        let file = top(String(localized: "文件"))
        file.addItem(menuEntry(String(localized: "写记录"), #selector(newNote), "n"))
        file.addItem(menuEntry(String(localized: "导入资料…"), #selector(importOriginals), "i"))
        file.addItem(menuEntry(String(localized: "查找"), #selector(search), "f"))
        file.addItem(.separator())
        addNavigation(to: file, shortcuts: true)
        file.addItem(.separator())
        file.addItem(NSMenuItem(title: String(localized: "关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        let edit = top(String(localized: "编辑"))
        for (s, sel, key) in [
            (String(localized: "撤销"), "undo:", "z"), (String(localized: "重做"), "redo:", "Z"), (String(localized: "剪切"), "cut:", "x"), (String(localized: "拷贝"), "copy:", "c"),
            (String(localized: "粘贴"), "paste:", "v"), (String(localized: "全选"), "selectAll:", "a"),
        ] { edit.addItem(withTitle: s, action: Selector(sel), keyEquivalent: key) }
        let win = top(String(localized: "窗口"))
        win.addItem(withTitle: String(localized: "最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }
    func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "PersonOS 已锁定"))
        item.button?.toolTip = "PersonOS"
        let menu = NSMenu()
        menu.addItem(menuEntry(String(localized: "新建手记"), #selector(newNote)))
        menu.addItem(menuEntry(String(localized: "搜索本机原件"), #selector(showSearch)))
        menu.addItem(.separator())
        addNavigation(to: menu, shortcuts: false)
        menu.addItem(.separator())
        menu.addItem(menuEntry(String(localized: "立即锁定"), #selector(lockNow)))
        menu.addItem(menuEntry(String(localized: "设置…"), #selector(settings)))
        AppUpdates.shared.addCheckItem(to: menu)
        menu.addItem(menuEntry(String(localized: "退出 PersonOS"), #selector(NSApplication.terminate(_:)), target: NSApp))
        item.menu = menu
        status = item
    }
}
#if !PERSONOS_NODE
@main enum PersonOSApp {
    @MainActor static func main() {
        umask(0o077)
        #if PERSONOS_SEPARATE_LIBRARY
        if CommandLine.arguments.contains("--personos-background") { exit(0) }
        LibraryInstallation.prepare()
        #else
        // A renamed production binary must never open the default store as a second desktop.
        if Bundle.main.bundleIdentifier?.hasPrefix("com.personos.library.") == true { exit(78) }
        #endif
        let app = NSApplication.shared
        let delegate = Desktop(lock: AppLock(device: MacSecurity()))
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
