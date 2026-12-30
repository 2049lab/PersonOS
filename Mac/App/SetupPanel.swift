import AppKit
import WebKit

/// A normal, self-contained window. Only blank space in the header can
/// initiate a drag. The browser controls and form inputs own their events.
@MainActor final class SetupPanel: NSWindow, NSWindowDelegate {
    static let size = CGSize(width: 944, height: 644)
    let bridge = AgentSetup()
    private(set) var web: WKWebView?
    private var moving = false
    private let hotKeys: HotKeys?

    init(parentFrame: NSRect, hotKeys: HotKeys? = nil) {
        self.hotKeys = hotKeys
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: parentFrame.midX, y: parentFrame.midY)) }
        let bounds = Self.visible(screen)
        let frame = Self.fitted(in: bounds, centered: true)
        super.init(contentRect: frame, styleMask: [.borderless, .closable, .miniaturizable],
                   backing: .buffered, defer: false)
        title = "PersonOS"
        isRestorable = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        level = .normal
        delegate = self
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        host.layer?.cornerRadius = frame.width * 0.0345
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        host.layer?.backgroundColor = NSColor.white.cgColor
        contentView = host
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "welcome")
        let view = WKWebView(frame: host.bounds, configuration: config)
        view.navigationDelegate = bridge
        view.autoresizingMask = [.width, .height]
        view.allowsMagnification = false
        view.allowsBackForwardNavigationGestures = false
        host.addSubview(view)
        web = view
        bridge.shortcutForPage = { [weak self] in self?.shortcutForPage() ?? 4 }
        let file = AgentSetup.document
        view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }

    private static func visible(_ screen: NSScreen?) -> NSRect {
        (screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(origin: .zero, size: size))
            .insetBy(dx: 12, dy: 12)
    }
    static func fitted(in rect: NSRect, centered: Bool, current: NSRect = .zero) -> NSRect {
        let scale = min(1, rect.width / size.width, rect.height / size.height)
        let w = floor(size.width * scale), h = floor(size.height * scale)
        let x = centered ? rect.midX - w / 2 : current.minX
        let y = centered ? rect.midY - h / 2 : current.minY
        return NSRect(x: min(rect.maxX - w, max(rect.minX, x.rounded())),
                      y: min(rect.maxY - h, max(rect.minY, y.rounded())), width: w, height: h)
    }
    func fitScreen() {
        guard !moving else { return }
        let fitted = Self.fitted(in: Self.visible(screen), centered: screen == nil, current: frame)
        if fitted != frame { setFrame(fitted, display: true) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func performClose(_ sender: Any?) { bridge.close?() }
    override func cancelOperation(_ sender: Any?) {
        if !bridge.cancelVerification() { bridge.close?() }
    }
    // The trailing controls include translated labels and a download indicator.
    static func draggable(x: CGFloat, y: CGFloat) -> Bool {
        y < 0.035 || (y < 0.134 && x < 0.335)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, attachedSheet == nil, web != nil {
            let pt = event.locationInWindow
            let x = pt.x / frame.width, y = 1 - pt.y / frame.height
            if Self.draggable(x: x, y: y) {
                moving = true
                performDrag(with: event)
                moving = false
                fitScreen()
                return
            }
        }
        super.sendEvent(event)
    }
    func windowDidChangeScreen(_ notification: Notification) { fitScreen() }
    private var searchIsFrontmost: Bool {
        bridge.page == 3 && web != nil && isKeyWindow && isVisible && !isMiniaturized &&
            NSApp.isActive && !NSApp.isHidden && attachedSheet == nil
    }

    private func shortcutForPage() -> Int {
        let preferred = bridge.preferredShortcut
        guard searchIsFrontmost, let hotKeys else {
            suspendShortcut()
            return preferred
        }
        return hotKeys.beginDemo(preferred: preferred) { [weak self] in
            guard let self, self.searchIsFrontmost else { return }
            self.shortcut("find")
        }
    }

    func refreshShortcut() {
        let index = shortcutForPage()
        guard searchIsFrontmost else { return }
        web?.callAsyncJavaScript("window.welcomeShortcutChanged(index)", arguments: ["index": index],
                                 in: nil, in: .page, completionHandler: nil)
    }
    func suspendShortcut() { hotKeys?.endDemo() }
    func windowDidBecomeKey(_ notification: Notification) { refreshShortcut() }
    func windowDidResignKey(_ notification: Notification) { suspendShortcut() }
    func windowWillMiniaturize(_ notification: Notification) { suspendShortcut() }

    func shortcut(_ name: String) {
        guard bridge.page == 3 else { return }
        web?.callAsyncJavaScript("window.welcomeShortcut(name)", arguments: ["name": name],
                                 in: nil, in: .page, completionHandler: nil)
    }
    func dismiss() {
        suspendShortcut()
        bridge.stop()
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "welcome", contentWorld: .page)
        web?.stopLoading()
        web?.navigationDelegate = nil
        web = nil
        orderOut(nil)
        contentView = nil
        delegate = nil
    }
}
