import AppKit
import SwiftUI
import Synchronization
import WebKit

/// Drive only windows created in this test process, with a disposable library.
@main @MainActor enum TabHitTests {
    static func main() throws {
        // AppKit can stop a run loop during native tracking. Wait for the last check explicitly.
        var outcome: Result<Void, Error>?
        Task {
            do { try await runChecks(); outcome = .success(()) }
            catch { outcome = .failure(error) }
            CFRunLoopStop(CFRunLoopGetMain())
        }
        while outcome == nil { CFRunLoopRun() }
        try outcome?.get()
    }

    private static func runChecks() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(root.lastPathComponent.hasPrefix("smoke.") &&
                     Library.support.path == root.appendingPathComponent("library").path)
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await checkEmptySearch()
        try await checkSegments()
        try checkAgentPackages()
        guard checkConnectorIcons(), try await checkConnectors() else { throw LocalFailure("Connector market") }
        try await checkTimeline()
        try await checkCalendar()
        try await checkProjectRows()
        try await checkTitlebar()
        try await checkComposer()
        try await checkTranscript()
    }

    private static func wait(_ reason: String, until ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while try await !ready() {
            guard ContinuousClock.now < deadline else { throw LocalFailure(reason) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func show(_ host: NSView, width: CGFloat, height: CGFloat,
                             style: NSWindow.StyleMask = .borderless) -> WorkspaceWindow {
        let rect = NSRect(x: -9000, y: -9000, width: width, height: height)
        let window = WorkspaceWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = host
        window.setContentSize(rect.size)
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        return window
    }

    private static func child<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let result = child(type, in: subview) { return result }
        }
        return nil
    }

    private static func click(_ window: NSWindow, x: CGFloat, top: CGFloat, dragTo: CGFloat? = nil) {
        let y = window.contentView!.bounds.height - top
        func send(_ type: NSEvent.EventType, _ x: CGFloat) {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        send(.leftMouseDown, x)
        if let dragTo {
            send(.leftMouseDragged, (x + dragTo) / 2)
            send(.leftMouseDragged, dragTo)
        }
        send(.leftMouseUp, dragTo ?? x)
    }

    private static func checkEmptySearch() async throws {
        let model = PersonModel()
        model.quickFind()
        guard !model.finding, !model.showingSearch else { throw LocalFailure("Focus started an empty search") }
        model.query = "  "
        guard !model.finding, !model.showingSearch else { throw LocalFailure("Whitespace started a search") }
        model.query = "sample"
        precondition(model.finding)
        model.query = ""
        guard !model.finding, !model.showingSearch, model.found.isEmpty, !model.hasMoreSearch else {
            throw LocalFailure("Clearing a search left results active")
        }
        model.browseSessions()
        precondition(model.showingSearch && model.category == .session && model.finding)
        model.query = "test"
        model.query = ""
        precondition(!model.showingSearch && !model.finding)
        print("PASS  empty search, clearing a pending query and explicit session browsing")
    }

    private static func checkSegments() async throws {
        let width = ControlCenterView.tabWidth
        let height = POS.posSizeHeader
        var hits = [Int]()
        let control = POSSegments(labels: ControlCenterView.auditTabs, selected: 0, width: width) { hits.append($0) }
        let window = show(NSHostingView(rootView: control), width: width * 2, height: height)
        defer { window.orderOut(nil) }
        click(window, x: width - 2, top: 3)
        try await wait("Tab edge did not respond") { !hits.isEmpty }
        click(window, x: width / 2, top: height / 2, dragTo: width * 1.5)
        try await wait("Tab drag did not commit") { hits.count >= 2 }
        precondition(hits == [0, 1])
        print("PASS  tab edge and drag dispatch one action each")
    }

    @MainActor private static func checkConnectorIcons() -> Bool {
        let missing = Connector.all.filter { item in
            switch item {
            case .agent:
                guard let image = item.logo, image.isValid else { return true }
                return image.cgImage(forProposedRect: nil, context: nil, hints: nil) == nil
            default:
                return NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) == nil
            }
        }
        guard missing.isEmpty else { print("Missing connector icons", missing.map(\.name)); return false }
        guard AppIcon.image(at: "AgentIcons/chatgpt.png")?.isValid == true
        else { print("Missing conversation icon"); return false }
        print("PASS  connector icons", Connector.all.count)
        return true
    }

    private static func checkAgentPackages() throws {
        let fm = FileManager.default
        let home = Library.support.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        func folder(_ path: String) throws {
            try fm.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        }
        func expect(_ ids: Set<String>) throws {
            guard AgentSessionPackage.detected(home: home) == ids else {
                throw LocalFailure("Unexpected editor detection, expected " + ids.sorted().joined(separator: ", "))
            }
        }

        let session = ".copilot/session-state/" + UUID().uuidString
        let events = home.appendingPathComponent(session + "/events.jsonl")
        let chats = "Library/Application Support/Code/User/workspaceStorage/sample/chatSessions"
        try folder(session)
        try folder(chats)
        try folder(".trae")
        let cursor = home.appendingPathComponent(".cursor")
        try fm.createSymbolicLink(at: cursor, withDestinationURL: home.appendingPathComponent(".trae"))
        try Data().write(to: events)
        try expect([])
        try fm.removeItem(at: cursor)
        try folder(".cursor")
        try fm.setAttributes([.posixPermissions: 0o770], ofItemAtPath: cursor.path)
        try expect([])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cursor.path)
        try folder(".trae-cn")
        try expect(["cursor", "trae"])
        try Data("{}".utf8).write(to: events)
        try expect(["cursor", "trae", "copilot"])
        try fm.removeItem(at: events)
        let file = home.appendingPathComponent(chats + "/" + UUID().uuidString + ".jsonl")
        try Data("{}".utf8).write(to: file)
        try expect(["cursor", "trae"])
        try folder(".vscode/extensions/github.copilot-chat-1.0.0")
        try expect(["cursor", "trae", "copilot"])
        try Data("{}".utf8).write(to: events)
        let matches = AgentSessionPackage.copilotFolders(home: home).map(\.path)
        let root = home.resolvingSymlinksInPath()
        guard matches == [".copilot/session-state", chats].map({ root.appendingPathComponent($0).path }) else {
            throw LocalFailure("Copilot must offer one grant per discovered session folder")
        }
        print("PASS  editor discovery from local directories and Copilot session metadata")
    }

    @MainActor private static func checkConnectors() async throws -> Bool {
        let m = PersonModel()
        m.page = .sources
        let home = Library.support.appendingPathComponent("fixture")
        let dir = home.appendingPathComponent(LocalAgent.dsh.directory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let rect = NSRect(x: 0, y: 0, width: 1120, height: 760)
        let w = WorkspaceWindow(contentRect: rect, styleMask: [.titled, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        let suite = "ConnectorTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(false, forKey: "compactSidebar")
        let host = NSHostingView(rootView: POShell(m: m).defaultAppStorage(preferences))
        host.sizingOptions = [.minSize]
        w.contentView = host
        w.setContentSize(rect.size)
        w.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        w.orderBack(nil)
        defer { w.orderOut(nil) }
        // A cold SDK start precedes the permission check. Wait for discovery before clicking.
        let start = ContinuousClock.now
        while m.agents.discoveries.count < LocalAgent.allCases.count || m.agents.scanning {
            guard start.duration(to: .now) < .seconds(8) else {
                print("Discovery timed out", m.agents.discoveries.count, m.agents.issue, m.error)
                return false
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Discovery complete", start.duration(to: .now))
        try await Task.sleep(for: .milliseconds(150))
        func click(_ window: NSWindow, x: CGFloat, top: CGFloat) async throws {
            let point = NSPoint(x: x, y: window.contentView!.bounds.height - top)
            func mouse(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            // AppKit switches use a synchronous tracking loop. Invoke the control in-process.
            if let control = window.contentView?.hitTest(point) as? NSControl {
                control.performClick(nil)
            } else {
                window.sendEvent(mouse(.leftMouseDown))
                window.sendEvent(mouse(.leftMouseUp))
            }
            try await Task.sleep(for: .milliseconds(450))
        }
        guard m.agents.available(.dsh), m.agents.available(packageID: "cursor"),
              !m.agents.available(packageID: "trae"), m.agents.connected.isEmpty else {
            print("Discovery failed"); return false
        }
        // Only the directory owns the search field and filters. Browsing never starts collection.
        func screenshot(_ name: String, window: NSWindow? = nil) throws {
            guard let directory = ProcessInfo.processInfo.environment["POS_LIBRARY_SCREENSHOTS"],
                  let content = (window ?? w).contentView,
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        let railY = POS.posSizeTitlebar + POS.posSpace4 + POS.posSizeTile / 2
        var marketLeading: CGFloat {
            let sidebar = preferences.bool(forKey: "compactSidebar") ? POS.posSizeRail : POS.posSizeSidebar
            return POS.posSpace12 + sidebar + POS.posSpace16 + POS.posSpace32
        }
        let marketHeader = POS.posSizeTitlebar + POS.posSpace20 + POS.posSpace32 + POS.posSizeButton / 2
        let marketTools = marketHeader + POS.posSizeButton / 2 + POS.posSpace16 + POS.posSizeHeader / 2
        var marketTrailing: CGFloat { host.bounds.width - POS.posSpace20 - POS.posSpace32 }
        var detailAction: NSPoint {
            NSPoint(x: marketTrailing - POS.posSpace40,
                    y: marketHeader + POS.posSizeButton / 2 + POS.posSpace20 + POS.posSpace48 / 2)
        }
        let categoryHeading = marketTools + POS.posSizeHeader / 2 + POS.posSpace20 + POS.posSpace24 / 2
        let firstRow = categoryHeading + POS.posSpace24 / 2 + POS.posSpace12 + POS.posSizeEntry / 2
        func browse(installed: Bool = false) async throws {
            let center = (marketLeading + marketTrailing) / 2
            let offset = Connector.Filter.width / 2
            try await click(w, x: center + (installed ? offset : -offset), top: marketHeader)
        }
        func focusSearch() async throws -> NSTextView {
            m.connectorFindFocus += 1
            try await wait("Missing market search focus") {
                guard let editor = w.firstResponder as? NSTextView else { return false }
                let position = editor.convert(editor.bounds, to: nil)
                return abs(host.bounds.height - position.midY - marketTools) < POS.posSizeHeader / 2
            }
            guard let editor = w.firstResponder as? NSTextView else { throw LocalFailure("Missing search editor") }
            return editor
        }
        func enterSearch(_ value: String) async throws {
            let editor = try await focusSearch()
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await Task.sleep(for: .milliseconds(200))
        }
        // The directory stays mounted behind the details to retain its scroll position.
        func marketScrollTop(_ view: NSView) -> CGFloat? {
            guard !view.isHidden, view.alphaValue > 0 else { return nil }
            if let scroll = view as? NSScrollView, scroll.bounds.width > host.bounds.width / 2 {
                return host.bounds.height - scroll.convert(scroll.bounds, to: nil).maxY
            }
            return view.subviews.compactMap { marketScrollTop($0) }.min()
        }
        func checkDetailPage() throws {
            guard w.attachedSheet == nil, let top = marketScrollTop(host),
                  abs(top - (marketHeader + POS.posSizeButton / 2)) < 1 else {
                throw LocalFailure("Plugin details did not replace the directory controls")
            }
        }
        func backToMarket() async throws {
            try checkDetailPage()
            try await click(w, x: marketLeading + 30, top: marketHeader)
        }
        func openBundledSettings() async throws {
            try await click(w, x: 356, top: firstRow)
            try checkDetailPage()
            try await click(w, x: detailAction.x, top: detailAction.y)
        }
        func chooseMarketItem(_ title: String, category: Bool = false) async throws {
            // Exercise the actual SwiftUI menu without moving the mouse or opening another app.
            let titles = Mutex<[String]>([])
            let center = NotificationCenter.default
            let observer = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                              queue: .main) { note in
                guard let menu = note.object as? NSMenu else { return }
                let index = menu.indexOfItem(withTitle: title)
                RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTrackingWithoutAnimation() }
                guard index >= 0 else { return }
                titles.withLock { $0 = menu.items.map(\.title) }
                menu.performActionForItem(at: index)
            }
            defer { center.removeObserver(observer) }
            try await click(w, x: category ? host.bounds.width - 150 : marketLeading + 42, top: category ? marketTools : marketHeader)
            let items = titles.withLock { $0 }
            guard items.contains(title) else { throw LocalFailure("Missing menu item " + title) }
            if category && items.contains("智能硬件") { throw LocalFailure("Retired hardware category is still visible") }
        }
        // No extra tab click is required to reach the default market.
        let hub = HubStore.shared
        await hub.start()?.value
        let homeList = HubBrowser().listing(hub.entries, query: "", forCategoryMenu: true)
        let cards = homeList.groups.values.flatMap { $0 } + homeList.updates + homeList.unavailable
        guard homeList.agents.count == LocalAgent.allCases.count,
              Set(cards.map(\.id)) == Set(hub.entries.filter { $0.package.id != "agent-sessions" }.map(\.id)),
              Set(cards.map(\.id)).count == cards.count else {
            print("Missing or duplicated market entries"); return false
        }
        try screenshot("market")
        guard w.attachedSheet == nil, HubStore.shared.sources.first?.isDefault == true,
              HubStore.shared.entries.contains(where: { $0.package.id == "browser" && $0.bundled }),
              !HubStore.shared.busy, m.cloud.busy == nil, try await m.local.activeAgents().isEmpty else {
            print("Market did not open offline or started collection", HubStore.shared.issue)
            return false
        }
        if ProcessInfo.processInfo.environment["POS_LIBRARY_SCREENSHOTS"] != nil {
            w.setContentSize(NSSize(width: 1000, height: 660))
            try await Task.sleep(for: .milliseconds(300))
            try screenshot("market-compact")
            w.setContentSize(rect.size)
            try await Task.sleep(for: .milliseconds(300))
        }
        let railX = POS.posSpace12 + POS.posSizeRail / 2
        let compactSize = NSSize(width: 1100, height: 730)
        w.setContentSize(compactSize)
        try await click(w, x: railX, top: railY)
        guard preferences.bool(forKey: "compactSidebar") else { throw LocalFailure("Missing compact sidebar") }
        try await enterSearch("Lichess")
        try await click(w, x: marketLeading + 44, top: categoryHeading)
        try await click(w, x: marketLeading + 74, top: firstRow)
        try screenshot("market-Lichess")
        guard host.bounds.size == compactSize else { throw LocalFailure("Lichess expanded the window") }
        guard w.attachedSheet == nil, !hub.entries.contains(where: \.installed) else {
            throw LocalFailure("Opening Lichess triggered installation")
        }
        guard var lichess = hub.entries.first(where: { $0.package.id == "lichess" }),
              lichess.browserLogin == .lichess, lichess.displayDisclosure != nil,
              hub.entries.first(where: { $0.package.id == "mastodon" })?.browserLogin == .mastodon else {
            throw LocalFailure("Official browser sign-in not available")
        }
        let challenge = "?response_type=code&code_challenge_method=S256&state=demo&code_challenge=fixture&redirect_uri=http%3A%2F%2F127.0.0.1%3A20000%2Fcallback"
        let login = HubBrowserLogin.lichess
        guard let signIn = login.authorizationURL("https://lichess.org/oauth" + challenge),
              login.authorizationURL("https://lichess.org.example.org/oauth" + challenge) == nil,
              login.authorizationURL(signIn.absoluteString + "&state=duplicate") == nil,
              login.authorizationURL(signIn.absoluteString.replacingOccurrences(of: "127.0.0.1", with: "example.org")) == nil,
              HubBrowserLogin.mastodon.authorizationURL(signIn.absoluteString) == nil else {
            throw LocalFailure("Browser sign-in destination check failed")
        }
        lichess.publisherUnknown = true
        guard lichess.browserLogin == nil else { throw LocalFailure("Unknown publisher launched sign-in") }
        lichess.publisherUnknown = false
        var opened = [URL]()
        var cancelled = false
        let browser = HubBrowserSetup(item: lichess, hub: hub) { show in
            show(signIn)
            defer { cancelled = true }
            try await Task.sleep(for: .seconds(10))
            throw LocalFailure("Pending login outlived sheet")
        }.environment(\.openURL, OpenURLAction { url in opened.append(url); return .handled })
        let browserView = NSHostingView(rootView: browser)
        let loginPanel = NSWindow(contentRect: CGRect(origin: .zero, size: browserView.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        loginPanel.contentView = browserView
        loginPanel.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        loginPanel.orderBack(nil)
        try await wait("Browser was not opened once") { opened == [signIn] }
        try await Task.sleep(for: .milliseconds(180))
        loginPanel.setContentSize(browserView.fittingSize)
        try screenshot("market-Lichess-login", window: loginPanel)
        try await click(loginPanel, x: 46, top: browserView.bounds.height - 40)
        try await wait("Manual login left a browser request running") { cancelled }
        loginPanel.setContentSize(browserView.fittingSize)
        loginPanel.layoutIfNeeded()
        try screenshot("market-Lichess-manual", window: loginPanel)
        guard opened == [signIn], !(loginPanel.firstResponder is NSTextView), HubSnapshot.grant(lichess) == nil else {
            throw LocalFailure("Unexpected login, grant or password focus in manual setup")
        }
        loginPanel.orderOut(nil)
        print("PASS  trusted browser login, cancel on manual switch, no default password focus")
        try await backToMarket()
        try screenshot("market-Lichess-return")
        let restored = try await focusSearch()
        guard restored.string == "Lichess" else { throw LocalFailure("Back discarded the market query") }
        // Obsidian is discoverable globally but not within the Lichess category.
        try await enterSearch("Obsidian")
        try await wait("Back discarded the category filter") { marketScrollTop(host) == nil }
        try await browse()
        try await click(w, x: railX, top: railY)
        w.setContentSize(rect.size)
        host.layoutSubtreeIfNeeded()
        print("PASS  compact Lichess details and return to the filtered directory")
        for service in ["Git", "Obsidian"] {
            try await enterSearch(service)
            try screenshot("market-" + service + "-list")
            try await click(w, x: marketLeading + 74, top: firstRow)
            try screenshot("market-" + service)
            guard w.attachedSheet == nil, !hub.entries.contains(where: \.installed) else {
                throw LocalFailure("Opening a code host must not install a collector")
            }
            try checkDetailPage()
            if service == "Git" {
                let back = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                    context: nil, characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33)!
                if !w.performKeyEquivalent(with: back) { w.sendEvent(back) }
                try await wait("Command-[ did not return to the directory") {
                    guard let top = marketScrollTop(host) else { return false }
                    return top > marketTools
                }
            }
            // Desktop.search routes Command-F to connectorFindFocus on the sources page.
            let editor = try await focusSearch()
            guard editor.string == service else { throw LocalFailure("Lost the code host query") }
        }
        try await browse()
        try await click(w, x: marketLeading + 44, top: categoryHeading)
        try screenshot("market-category")
        try await browse()
        // A row's Install button opens review. Installing it still requires a separate folder grant.
        try await enterSearch("calendar-exports")
        try await click(w, x: 606, top: firstRow)
        guard let confirmation = w.attachedSheet, !HubStore.shared.entries.contains(where: \.installed)
        else { print("Package review missing or install ran before consent"); return false }
        try screenshot("market-confirm", window: confirmation)
        try await click(confirmation, x: confirmation.contentView!.bounds.width - 52, top: confirmation.contentView!.bounds.height - 40)
        for _ in 0..<50 where HubStore.shared.busy { try await Task.sleep(for: .milliseconds(100)) }
        guard let installed = HubStore.shared.entries.first(where: \.installed),
              installed.package.id == "calendar-exports", installed.folderProfile, !installed.active, installed.folder == nil else {
            print("Unexpected package activation", HubStore.shared.issue); return false
        }
        try screenshot("market-installed")
        try await backToMarket()
        try await chooseMarketItem("管理市场…")
        guard let manager = w.attachedSheet else { print("Source manager missing"); return false }
        try await Task.sleep(for: .milliseconds(300))
        try screenshot("market-manager", window: manager)
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: manager.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        if !manager.performKeyEquivalent(with: escape) { manager.sendEvent(escape) }
        try await Task.sleep(for: .milliseconds(500))
        guard w.attachedSheet == nil else { print("Source manager did not close", manager.contentView!.bounds); return false }
        // Adding an isolated second market must not leak its entries into PersonOS Hub.
        let repo = home.appendingPathComponent("Example Hub")
        let script = "raise AssertionError('Installation cannot run the collector')"
        let file = repo.appendingPathComponent("connectors/sample/collect.py")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(script.utf8).write(to: file)
        let fixture = """
        {"format":1,"connectors":[{"format":1,"kind":"collector","id":"sample","name":"Example",
          "manifest":"connectors/sample/connector.json","version":"0.1.0","platforms":["macos"],
          "collection":["scheduled"],"capabilities":["sync"],"permissions":["local-client","network"],
          "sources":["sample"],"runtime":{"type":"python-worker-v1",
           "files":{"connectors/sample/collect.py":"\(Library.hash(script))"}}}]}
        """
        try Data(fixture.utf8).write(to: repo.appendingPathComponent("index.json"))
        await hub.addSource(repo.path)
        guard let source = hub.sources.first(where: { !$0.isDefault }),
              HubBrowser().listing(hub.entries, query: "sample").isEmpty else {
            print("Market isolation failed", hub.issue); return false
        }
        let privateList = HubBrowser(sourceID: source.id).listing(hub.entries, query: "")
        guard privateList.groups.values.flatMap({ $0 }).map(\.package.id) == ["sample"],
              privateList.standalone.isEmpty, privateList.agents.isEmpty,
              privateList.updates.isEmpty, privateList.unavailable.isEmpty else {
            print("Market contains unrelated entries"); return false
        }
        try await chooseMarketItem(source.name)
        try screenshot("market-additional")
        try await click(w, x: 606, top: firstRow)
        guard let review = w.attachedSheet else { print("Market did not switch or clear search"); return false }
        try screenshot("market-review", window: review)
        try await click(review, x: review.contentView!.bounds.width - 52, top: review.contentView!.bounds.height - 40)
        for _ in 0..<50 where hub.busy { try await Task.sleep(for: .milliseconds(100)) }
        guard let custom = hub.entries.first(where: { $0.installed && $0.source.id == source.id }),
              custom.package.id == "sample", custom.snapshotProfile, !custom.active,
              HubSnapshot.grant(custom) == nil else {
            print("Wrong market selected", hub.issue); return false
        }
        try screenshot("market-snapshot")
        try await click(w, x: detailAction.x, top: detailAction.y)
        guard let setup = w.attachedSheet, HubSnapshot.grant(custom) == nil else {
            print("Missing separate collector setup or unexpected authorization"); return false
        }
        try screenshot("market-setup", window: setup)
        try await click(setup, x: 327, top: setup.contentView!.bounds.height - 40)
        guard w.attachedSheet == nil, HubSnapshot.grant(custom) == nil else {
            print("Cancelling setup did not leave the collector inactive"); return false
        }
        try await backToMarket()
        try await chooseMarketItem("PersonOS Hub")
        await hub.removeSource(source)
        try await browse(installed: true)
        try await enterSearch("sample")
        try await click(w, x: 356, top: firstRow)
        guard w.attachedSheet == nil, HubBrowser(installedOnly: true).listing(hub.entries, query: "sample")
            .groups.values.joined().contains(where: { $0.id == custom.id }) else {
            print("Removed market hid installed plugin"); return false
        }
        try screenshot("market-retained")
        try await backToMarket()
        await hub.remove(custom)
        await hub.remove(installed)
        try await browse()
        try await enterSearch("浏览器剪藏")
        try screenshot("market-search")
        try await openBundledSettings()
        guard let connection = w.attachedSheet, connection.contentView!.bounds.width < 760,
              m.cloud.busy == nil, try await m.local.activeAgents().isEmpty else {
            print("Market did not route to browser settings"); return false
        }
        try await click(connection, x: 482, top: 46)
        guard w.attachedSheet == nil else { print("Browser settings did not close"); return false }
        try await backToMarket()
        try await enterSearch("dsh")
        try screenshot("connectors")
        print("PASS  default market, switching, source removal, local installs, search and native settings")
        try await click(w, x: 356, top: firstRow)
        try checkDetailPage()
        try screenshot("market-agent-sessions")
        guard try await m.local.activeAgents().isEmpty else { throw LocalFailure("Browsing enabled agent sync") }
        let firstAssistant = marketHeader + POS.posSizeButton / 2 + POS.posSpace20 + POS.posSpace48
        let assistantY = firstAssistant + POS.posSpace16 + POS.posSizeEntry / 2
        try await click(w, x: 356, top: assistantY + POS.posSizeEntry + POS.posSpace4)
        guard let editorReview = w.attachedSheet,
              !hub.entries.contains(where: { $0.package.id == "cursor" && $0.installed }) else {
            throw LocalFailure("A detected editor needs installation consent before setting up the hook")
        }
        try await click(editorReview, x: editorReview.contentView!.bounds.width - 52,
                        top: editorReview.contentView!.bounds.height - 40)
        try await wait("Editor did not continue to grant review") {
            if !hub.issue.isEmpty { throw LocalFailure(hub.issue) }
            return w.attachedSheet != nil && w.attachedSheet !== editorReview && !hub.busy
        }
        try await Task.sleep(for: .milliseconds(250))
        guard let grant = w.attachedSheet,
              let cursor = hub.entries.first(where: { $0.package.id == "cursor" && $0.installed }),
              !cursor.active, HubSnapshot.grant(cursor) == nil else {
            throw LocalFailure("Editor installation started collection")
        }
        try screenshot("market-agent-consent", window: grant)
        let cancelGrant = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: grant.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        if !grant.performKeyEquivalent(with: cancelGrant) { grant.sendEvent(cancelGrant) }
        try await wait("Editor approval did not close") { w.attachedSheet == nil }
        guard HubSnapshot.grant(cursor) == nil else { throw LocalFailure("Cancelling the editor granted access") }
        try await click(w, x: 356, top: assistantY)
        guard let detail = w.attachedSheet, try await m.local.activeAgents().isEmpty else {
            print("Expected detail with no sync", w.attachedSheet != nil, w.contentView!.bounds); return false
        }
        try await click(detail, x: 427, top: 166)
        guard try await m.local.activeAgents() == [.dsh] else { print("Single Agent opt-in failed"); return false }
        for expected in [false, true] {
            try await click(detail, x: 459, top: detail.contentView!.bounds.height - 50)
            guard try await m.local.agentsAllowed() == expected, m.agents.paused != expected,
                  m.agents.connected == [.dsh] else { print("Permission toggle failed", expected); return false }
        }
        try await click(detail, x: 482, top: 46)
        guard w.attachedSheet == nil else { print("Failed to close detail"); return false }
        try await backToMarket()
        let snapshotIDs = Set(hub.entries.filter(\.snapshotProfile).map(\.id))
        let snapshots = Set(homeList.groups.values.joined().filter(\.snapshotProfile).map(\.id))
        let assistants = HubBrowser(category: .assistant).listing(hub.entries, query: "")
        let mail = HubBrowser().listing(hub.entries, query: "读取邮件正文")
        guard snapshots == snapshotIDs, assistants.agents.count == LocalAgent.allCases.count,
              assistants.categories == [.assistant],
              mail.groups.values.joined().contains(where: { $0.package.id == "mail-exports" })
        else { print("Missing app, category or Chinese summary search", snapshots.count, snapshotIDs.count); return false }
        print("PASS  snapshot applications", snapshots.count, "and Chinese summary search")
        let network = hub.entries.filter { $0.isOfficial && $0.package.permissions.contains("network") }
        guard network.allSatisfy({ $0.browserLogin != nil }),
              Set(hub.entries.compactMap(\.browserLogin)) == [.lichess, .mastodon],
              SnapshotSetup.grantHelp.allSatisfy({ slug, link in
                  guard let url = URL(string: link.address), url.scheme == "https",
                        url.host != nil, url.user == nil, url.password == nil else { return false }
                  if let item = hub.entries.first(where: { $0.package.id == slug }) {
                      return item.isOfficial && item.snapshotProfile
                  }
                  // Previously installed workers can still point to their provider's setup page.
                  return FileManager.default.fileExists(atPath: "Hub/connectors/\(slug)/connector.json")
              }) else { throw LocalFailure("Login provider or setup link disagrees with the market") }
        let pickers: [String: LocalPickerSource] = ["things": .things, "apple-notes": .notes]
        for item in hub.entries where item.snapshotProfile && !item.snapshotUsesGraph {
            let setup = SnapshotSetup(item: item, hub: hub)
            guard setup.localPicker == pickers[item.package.id] else {
                throw LocalFailure("Unexpected local picker for \(item.package.id)")
            }
            if setup.localPicker != nil {
                var unverified = item
                unverified.publisherUnknown = true
                guard SnapshotSetup(item: unverified, hub: hub).localPicker == nil else {
                    throw LocalFailure("Unknown publisher enabled local app discovery")
                }
            }
            let form = NSHostingView(rootView: setup)
            let size = form.fittingSize
            guard size.width <= 500, size.height <= 610, HubSnapshot.grant(item) == nil else {
                throw LocalFailure("Unexpected initial setup for \(item.package.id) at \(size)")
            }
        }
        print("PASS  bounded connection forms and trusted setup destinations for the complete catalog")
        let slack = HubBrowser().listing(hub.entries, query: "Slack")
        let graphManifest = URL(fileURLWithPath: "Hub/connectors/microsoft-365/connector.json")
        guard slack.groups[.messages]?.contains(where: { $0.package.id == "slack-live" }) != true,
              slack.isEmpty,
              let microsoft = await hub.local(graphManifest), microsoft.isLocal, microsoft.snapshotUsesGraph
        else { print("Retired Slack reappeared or legacy Microsoft setup is missing"); return false }
        let graphView = NSHostingView(rootView: MicrosoftSetup(item: microsoft, hub: hub).preferredColorScheme(.light))
        let graph = NSWindow(contentRect: CGRect(origin: .zero, size: graphView.fittingSize),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        graph.contentView = graphView
        graph.layoutIfNeeded()
        try screenshot("market-microsoft", window: graph)
        guard graphView.fittingSize.height < 610 && HubSnapshot.grant(microsoft) == nil else {
            print("Microsoft setup was oversized or initiated a grant"); return false
        }
        try await enterSearch("Things")
        try screenshot("market-apps")
        try await enterSearch("WeFlow")
        try screenshot("market-weflow")
        try await openBundledSettings()
        guard let local = w.attachedSheet, m.cloud.busy == nil, m.cloud.managedApps.isEmpty, m.cloud.logins.isEmpty else {
            print("Local app tile failed or began authorization on open"); return false
        }
        try await click(local, x: 482, top: 46)
        try await backToMarket()
        try await enterSearch("浏览器剪藏")
        try await openBundledSettings()
        guard let browser = w.attachedSheet else { print("Browser search failed"); return false }
        try await click(browser, x: 482, top: 46)
        try await backToMarket()
        let step = POS.posSizeTile + POS.posSpace8
        try await browse()
        try await chooseMarketItem(HubCategory.life.title, category: true)
        try screenshot("market-life")
        try await enterSearch("HealthKit")
        try await wait("Apple Health missing from its category") { marketScrollTop(host) != nil }
        try await enterSearch("Obsidian")
        try await wait("Category menu did not filter the market") { marketScrollTop(host) == nil }
        guard w.attachedSheet == nil, m.page == .sources, m.cloud.busy == nil,
              try await m.local.activeAgents() == [.dsh] else { print("Browsing started a connection"); return false }
        try await browse()
        try screenshot("market-discover")
        for (row, page) in [(4, SectionID.audit), (2, .memory)] {
            try await click(w, x: 96, top: railY + step * CGFloat(row))
            guard m.page == page else { print("Unreachable sidebar row", page); return false }
        }
        m.openSettings(.devices)
        guard m.page == .settings, m.settingsPane == .devices else { return false }
        try await Task.sleep(for: .milliseconds(200))
        try screenshot("settings-devices")
        m.openSettings(.permissions)
        guard m.page == .settings, m.settingsPane == .permissions else { return false }
        try await Task.sleep(for: .milliseconds(200))
        try screenshot("settings-permissions")
        m.route(.audit)
        try await Task.sleep(for: .milliseconds(250))
        try screenshot("audit")
        m.showingAccessLog = true
        m.route(.audit)
        guard !m.showingAccessLog else { print("Audit did not return to approvals"); return false }
        m.route(.memory)
        for section in MemoryTab.sections {
            for tab in section.tabs {
                m.memoryTab = tab
                guard let section = tab.section, MemoryTab.sections[section].tabs.contains(tab) else { return false }
            }
        }
        m.openMemoryInsights()
        guard m.memoryTab == .insights else { print("Missing insights shortcut"); return false }
        if let directory = ProcessInfo.processInfo.environment["POS_LIBRARY_SCREENSHOTS"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            let folder = URL(fileURLWithPath: directory)
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("launcher.png"))
        }
        try await click(w, x: 96, top: railY + step)
        guard m.actionPanel == .closed, m.page == .timeline else { return false }
        print("PASS  first sidebar item opens the timeline without a search panel")
        await m.agents.disconnect(.dsh)
        print("PASS  connector discovery, opt-in, pause, resume, categories, device settings and disconnect")
        return try await m.local.activeAgents().isEmpty
    }


    private static func checkTitlebar() async throws {
        let m = PersonModel()
        let fixtures = ["journal", "file", "journal", "page", "file"].enumerated().map { index, kind in
            Event(Capture(id: "coast-\(index)", kind: kind, url: "", title: "灯塔 \(index)", text: "灯塔",
                          source: "手记", created: Double(index)))
        }
        let ordered = SearchSection.grouped(fixtures)
        precondition(ordered.map(\.id) == [0, 2, 1, 4, 3].map { fixtures[$0].id })
        m.page = .memory
        let host = NSHostingView(rootView: POShell(m: m))
        host.sizingOptions = []
        let window = show(host, width: 1000, height: 660, style: [.titled, .resizable, .fullSizeContentView])
        defer { window.orderOut(nil) }
        let right = host.bounds.width - POS.posSpace20
        let top = POS.posSpace12 + POS.posSizeInput / 2
        try await Task.sleep(for: .milliseconds(200))
        precondition(m.actionPanel == .closed)
        click(window, x: right - POS.posSizeSearch + POS.posSpace8, top: top)
        try await wait("The top-right button did not open quick search") { m.actionPanel == .search }
        precondition(m.page == .memory && !m.showingSearch)
        m.actionPanel = .closed
        m.route(.timeline)
        try await Task.sleep(for: .milliseconds(200))
        click(window, x: right - POS.posSpace12, top: POS.posSizeTitlebar + POS.posSizeHeader / 2)
        try await wait("Timeline search did not open the same panel") { m.actionPanel == .search }
        m.revealSearch("灯塔", category: .journal)
        precondition(m.page == .timeline && m.actionPanel == .closed)
        try await wait("Missing titlebar field") { child(NSSearchField.self, in: host) != nil }
        let field = child(NSSearchField.self, in: host)!
        guard field.focusRingType == .none, !field.isBezeled, !field.drawsBackground else {
            throw LocalFailure("The titlebar search must not draw a second bezel or focus ring")
        }
        try await wait("Search did not align with the timeline toolbar") {
            let rect = field.convert(field.bounds, to: nil)
            return rect.height == POS.posSizeInput && rect.width == POS.posSizeSearch
                && abs(host.bounds.height - rect.midY - POS.posSizeTitlebar - POS.posSizeHeader / 2) < 1
                && abs(host.bounds.width - rect.maxX - POS.posSpace20) < 1
        }
        let frame = field.convert(field.bounds, to: nil)
        window.makeFirstResponder(nil)
        // AppKit tracks the matching mouse-up synchronously inside NSTextField.mouseDown.
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: frame.midX, y: frame.maxY - 1),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
        window.sendEvent(mouse(.leftMouseDown))
        try await wait("Clicking the titlebar did not focus the field") { field.currentEditor() != nil }
        let editor = field.currentEditor() as! NSTextView
        let textFrame = editor.convert(editor.visibleRect, to: field)
        guard abs(textFrame.minX - field.searchTextBounds.minX) < 1,
              textFrame.minX >= field.searchButtonBounds.maxX - 1,
              textFrame.maxX <= field.cancelButtonBounds.minX + 2 else {
            throw LocalFailure("The titlebar editor overlaps a search icon")
        }
        editor.selectAll(nil)
        editor.setMarkedText("hai", selectedRange: .init(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(150))
        precondition(editor.hasMarkedText() && m.query == "灯塔")
        editor.insertText("海岸", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait("Committed text did not update results") { m.query == "海岸" }
        m.findFocus += 1
        try await wait("Titlebar did not select the result query") { field.currentEditor()?.selectedRange.length == 2 }
        field.currentEditor()?.deleteBackward(nil)
        try await wait("Clearing the result query did not restore the timeline") { !m.showingSearch && m.found.isEmpty }
        print("PASS  grouped hits, both quick-search buttons, IME composition and editing the full result query")
    }

    private static func checkTimeline() async throws {
        let model = PersonModel()
        let today = Dates.sql.date(from: "2027-01-09T10:30:00")!
        let june = Dates.sql.date(from: "2024-06-30T12:00:00")!
        model.selected = today
        let archive = try Archive()
        let recent = (0..<18).map { Dates.shift(today, -$0) }
        let dates = recent + (3...12).map { Dates.shift(june, -$0) }
        for (index, date) in dates.enumerated() {
            try archive.save(Capture(id: "fixture-\(index)", kind: "journal", url: "", title: "Entry \(index)",
                                     text: "Synthetic", source: "Test", created: date.timeIntervalSince1970), channel: "manual")
        }
        model.reload()
        try await wait("Timeline did not load") { !model.fetching && model.timeline.keys.count == dates.count }
        let host = NSHostingView(rootView: Timeline(m: model).frame(width: 960, height: 620))
        let window = show(host, width: 960, height: 620)
        // AppKit suppresses wheel updates on fully offscreen windows.
        window.ignoresMouseEvents = true
        window.alphaValue = 0.01
        window.setFrameOrigin(.zero)
        defer { window.orderOut(nil) }
        let stride = POS.posSizeDaySummary + POS.posSpace12
        func list(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.bounds.height >= stride * CGFloat(recent.count) { return scroll }
            return view.subviews.compactMap(list).first
        }
        try await wait("Timeline layout did not finish") { list(host) != nil }
        let scroll = list(host)!
        // Let AppKit commit the initial scroll position before dispatching the first wheel event.
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        func wheel(_ rows: Int, to date: Date) async throws {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: Int32(stride) * Int32(rows), wheel2: 0, wheel3: 0)!
            scroll.scrollWheel(with: NSEvent(cgEvent: event)!)
            let day = Dates.day(date)
            try await wait("Calendar did not follow scrolling to \(day)") {
                Dates.day(model.selected) == day && model.timeline.center == day.prefix(7) && !model.fetching
            }
        }
        try await wheel(-11, to: dates[11])
        try await wheel(15, to: today)
        model.choose(june, expand: false)
        try await wait("Missing empty day after a calendar jump") {
            !model.fetching && model.timeline.keys.contains(Dates.day(june))
                && model.timeline.center == Dates.day(june).prefix(7)
                && scroll.contentView.bounds.minY >= stride * CGFloat(recent.count)
        }
        model.reload()
        try await wait("Refresh lost the selected day") { !model.fetching && Dates.day(model.selected) == Dates.day(june) }
        try await wheel(-1, to: Dates.shift(june, -3))
        print("PASS  cross-year scrolling, return to top and scrolling after an empty-date jump")
        let days = model.feedItems.map(\.day)
        let cursor = model.selected
        model.route(.memory)
        precondition(model.memoryTab == .manual(.project) && model.readingLens.interval == nil)
        var legacy = MemoryEntry(.project)
        legacy.latest.name = "Early field notes"
        precondition(PersonalContext([legacy], knownAt: model.readingLens.interval?.end).entries.count == 1)
        model.memoryAsOf = dates[7]
        precondition(model.readingLens.isPoint && !model.readingLens.includes(today))
        precondition(PersonalContext([legacy], knownAt: model.readingLens.interval?.end).entries.isEmpty)
        model.showCurrentMemory()
        precondition(model.selected == cursor && model.readingLens.interval == nil)
        model.readingLens.selectRange(from: dates[11], through: today)
        let brushed = model.readingLens
        model.memoryTab = .summaries
        model.route(.timeline)
        precondition(model.feedItems.map(\.day) == days && model.selected == cursor)
        model.choose(dates[6])
        precondition(model.expandedDay == Dates.day(dates[6]))
        model.returnToTimelineList()
        precondition(model.expandedDay == nil && model.readingLens == brushed && model.memoryTab == .summaries)
        print("PASS  reading dates, legacy entries and day navigation preserve independent positions")
        precondition(model.timeline.index.activity.contains { Dates.day(Date(timeIntervalSince1970: $0.at)) == Dates.day(today) && $0.count == 1 })
        let samples = [0, 5, 65].enumerated().map { index, minutes in
            Event(Capture(id: "hour-\(index)", kind: "journal", url: "", title: "A note",
                          text: "Synthetic", source: "Test", created: today.timeIntervalSince1970 + Double(60 * minutes)))
        }
        let entries = TimelineRecords(samples.sorted(by: Event.newest))
        let grouped = IntradayHour.grouped(entries.rows(for: Dates.day(today)))
        precondition(grouped.map(\.id) == [11, 10] && grouped.map(\.count) == [1, 2])
        precondition(grouped.flatMap(\.rows).flatMap(\.items).map(\.id) == samples.reversed().map(\.id))
        let rows = entries.rows(for: Dates.day(today))
        for hour in grouped {
            precondition(IntradayHour.firstRow(at: hour.id, in: rows)?.id == hour.rows.first?.id)
        }
        precondition(IntradayHour.firstRow(at: 9, in: rows) == nil)
        model.category = .video
        try await wait("Filter not applied") { !model.fetching && model.timeline.index.filter.category == .video }
        model.route(.memory)
        let full = try await model.memoryDistribution()
        precondition(full.contains { $0.kind == .original(.journal) && !$0.times.isEmpty })
        precondition(model.timeline.index.filter.category == .video)
        model.timelineSource = "Hi"
        model.showOriginals(on: dates[6])
        try await wait("Originals did not clear stale filters") {
            model.page == .timeline && model.timelineSource == nil && !model.fetching &&
                model.timeline.index.filter == TimelineFilter() && model.expandedDay == Dates.day(dates[6])
        }
        print("PASS  date range, activity and reading layer across timeline and memory")
    }

    private static func checkCalendar() async throws {
        let model = PersonModel()
        let start = Dates.sql.date(from: "2027-01-05T12:00:00")!
        model.selected = start
        let width = POS.posSizeDirectory
        let calendar = MonthCalendar(m: model, records: .empty, selected: start, activity: [:])
            .frame(width: width, height: 420, alignment: .top)
        let window = show(NSHostingView(rootView: calendar), width: width, height: 420)
        defer { window.orderOut(nil) }
        let column = (width - POS.posSpace16 * 2) / 7
        let x = POS.posSpace16 + 1.5 * column
        let y = POS.posSpace8 + POS.posSizeButton + 2 * POS.posSpace4 + POS.posSpace20
            + 1.5 * POS.posSizeBadge + 1
        try await Task.sleep(for: .milliseconds(150))
        let before = model.readingLens
        let arrowX = width - POS.posSpace16 - POS.posSizeBadge / 2
        let arrowY = POS.posSpace8 + POS.posSizeButton / 2
        click(window, x: arrowX, top: arrowY)
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.selected == start && model.readingLens == before)
        click(window, x: x, top: y)
        try await wait("Calendar did not open the date from the next month") {
            model.expandedDay == Dates.day(Dates.shift(start, 35))
        }
        precondition(model.readingLens == before)
        print("PASS  calendar changes the open day without changing memory")
        var lens = MemoryLens(scale: .month, anchor: start)
        let chart = MemoryAxis(lens: Binding(get: { lens }, set: { lens = $0 }),
                               series: [TimelineSeries(kind: .activity, samples: [
                                   (start.timeIntervalSince1970, 3),
                                   (Dates.shift(start, -90).timeIntervalSince1970, 1),
                                   (Dates.shift(start, 90).timeIntervalSince1970, 1)]),
                                   TimelineSeries(kind: .change, times: [start.timeIntervalSince1970])])
        let axis = show(NSHostingView(rootView: chart.frame(width: 920)), width: 920, height: 198)
        defer { axis.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        func january(_ day: Int) -> CGFloat {
            let leading: CGFloat = 18
            return leading + (CGFloat(day) - 0.5) * (920 - leading - 18) / 31
        }
        click(axis, x: january(5), top: 78)
        try await wait("Change marker did not select its day") {
            lens.isPoint && lens.includes(start)
        }
        click(axis, x: january(5), top: 108, dragTo: january(8))
        try await wait("Moving the cursor should keep a single day") {
            lens.isPoint && lens.includes(Dates.shift(start, 3))
        }
        click(axis, x: january(12), top: 108, dragTo: january(5))
        try await wait("Dragging on the ruler should select a range") {
            !lens.isPoint && lens.includes(start) && lens.includes(Dates.shift(start, 6))
                && !lens.includes(Dates.shift(start, -1)) && !lens.includes(Dates.shift(start, 8))
        }
        guard let surface = child(TimelineSurface.Surface.self, in: axis.contentView!) else {
            throw LocalFailure("Missing timeline wheel surface")
        }
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: 60, wheel2: 0, wheel3: 0)!
        surface.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        try await wait("Vertical scroll did not zoom the axis") {
            guard let span = lens.chartWindow else { return false }
            return span.duration < 31 * 86400 && span.duration > 7 * 86400
        }
        let zoomed = lens.chartWindow!
        let pan = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                          wheel1: 0, wheel2: -36, wheel3: 0)!
        surface.scrollWheel(with: NSEvent(cgEvent: pan)!)
        try await wait("Horizontal scroll did not pan at a stable scale") {
            guard let span = lens.chartWindow else { return false }
            return span.start != zoomed.start && abs(span.duration - zoomed.duration) < 0.001
        }
        let viewport = TimelineViewport(window: zoomed, domain: MemoryLens.calendar.dateInterval(of: .year, for: start)!)
        let projected = viewport.transform(scale: 0.3, at: 0.75)
        let middle = TimelineViewport(window: projected, domain: viewport.domain)
        precondition(abs(middle.date(0.75).timeIntervalSince(viewport.date(0.75))) < 0.0001)
        precondition(viewport.transform(scale: 0.00001, at: 0.5).duration == 900)
        var focus = MemoryLens(anchor: start)
        let visible = TimelineViewport.initial(focus)
        focus.frame(visible, focus: start)
        focus.selectDay(Dates.shift(start, -2))
        focus.frame(visible, focus: start)
        precondition(focus.isPoint && focus.includes(Dates.shift(start, -2)))
        focus.resetSelection()
        precondition(focus.chartWindow == visible && focus.interval == visible && focus.selection == nil)
        focus.selectRange(from: start, through: Dates.shift(start, 5))
        precondition(focus.chartWindow?.end == focus.selection?.end && focus.chartWindow?.duration == visible.duration)
        focus.frame(visible, focus: start)
        precondition(focus.selection == nil && focus.interval == visible)
        focus.frame(DateInterval(start: start, duration: 3600), focus: start)
        precondition(focus.isPoint && focus.selection == nil && focus.includes(start))
        focus.frame(visible, focus: start)
        precondition(!focus.isPoint && focus.interval == visible)
        print("PASS  browsing, clearing and zooming preserve the appropriate time range")
        let lane = TimelineSeries(kind: .connector("Hi"), samples: [(100,2), (101,1), (110,4), (120,10)])
        let span = DateInterval(start: Date(timeIntervalSince1970: 100), duration: 20)
        precondition(lane.count(in: span) == 7 && lane.bins(in: span, columns: 2) == [3,4])
        let cell = DateInterval(start: span.start, duration: 10)
        let plot = TimelinePlot(series: [lane], viewport: .init(window: span, domain: span),
                                width: 720, range: cell, hover: nil)
        precondition(plot.legendPeriod == cell && lane.count(in: plot.legendPeriod) == 3)
        let selected = DateInterval(start: start, duration: 3600)
        let detail = TimelinePlot(series: [lane], viewport: .init(window: selected, domain: selected),
                                  width: 720, range: nil, hover: CGPoint(x: 0, y: 50))
        precondition(detail.legendPeriod.duration == 60 && detail.legendLabel.contains("12:00"))
        print("PASS  changes, single cursor, range, continuous wheel zoom, pan, anchor and half-open source bins")
    }

    private static func checkProjectRows() async throws {
        let m = PersonModel()
        m.page = .memory
        m.memoryTab = .manual(.goal)
        let day = Dates.sql.date(from: "2026-03-30T12:00:00")!
        var lens = MemoryLens(anchor: day)
        let span = TimelineViewport.initial(lens)
        lens.frame(span, focus: day)
        m.readingLens = lens
        var entry = MemoryEntry(.goal)
        for offset in [-60, -15] {
            var fact = entry.latest
            fact.name = "Field trip"
            fact.state = offset == -60 ? "Plan" : "Visit"
            entry = entry.corrected(fact, savedAt: Dates.shift(day, offset))
        }
        var focus = ProjectFocus()
        let board = ProjectBoard(owner: m, snapshot: .empty, entries: [entry], preview: nil, query: .constant(""),
                                 focus: .init(get: { focus }, set: { focus = $0 }), select: { _ in }, discover: {})
        let chart = MemoryAxis(lens: .init(get: { m.readingLens }, set: { m.readingLens = $0 }),
                               series: board.series, board: board)
        let host = NSHostingView(rootView: chart.frame(width: 1000, height: 550))
        let window = show(host, width: 1000, height: 550, style: [.titled, .resizable, .fullSizeContentView])
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(160))
        guard let surface = child(TimelineSurface.Surface.self, in: host) else { throw LocalFailure("Missing shared ruler") }
        let frame = surface.convert(surface.bounds, to: nil)
        let top = host.frame.height - frame.minY + 30
        let first = entry.prior.first!
        let x = frame.minX + frame.width * first.savedAt!.timeIntervalSince(span.start) / span.duration
        click(window, x: frame.minX - 100, top: top)
        try await wait("Lane name should open its history") { window.attachedSheet != nil }
        guard let sheet = window.attachedSheet, let content = sheet.contentView else {
            throw LocalFailure("Project history not presented")
        }
        try await Task.sleep(for: .milliseconds(300))
        click(sheet, x: content.bounds.width - 39, top: 41)
        try await wait("History should close over the same chart") { window.attachedSheet == nil }
        precondition(m.readingLens == lens && focus.lane == nil)
        click(window, x: x, top: top)
        try await wait("Lane marker missed its dated observation") {
            focus.lane == entry.id.uuidString && focus.step == first.id.uuidString
        }
        guard let lane = board.timeline.lanes[entry.id.uuidString] else { throw LocalFailure("Missing goal") }
        board.step(in: lane, by: 1)
        precondition(focus.step == entry.latest.id.uuidString && m.readingLens == lens)
        click(window, x: frame.midX, top: top)
        try await wait("Empty space in a lane should seek a day") { m.readingLens.isPoint }
        precondition(m.readingLens.includes(span.start.addingTimeInterval(span.duration * 0.5)))
        print("PASS  shared project and goal ruler, marker hit, step navigation and day seeking")
    }

    private static func checkComposer() async throws {
        let model = PersonModel()
        model.compose()
        let host = NSHostingView(rootView: Composer(m: model, quick: false) {}
            .frame(width: 600).frame(width: 760, height: 440, alignment: .top))
        let window = show(host, width: 760, height: 440)
        defer { window.orderOut(nil) }
        try await wait("Composer did not focus") { window.firstResponder is NSTextView }
        let editor = window.firstResponder as! NSTextView
        editor.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        click(window, x: 20, top: host.bounds.height - 24)
        try await wait("Click outside did not blur the editor") { window.firstResponder !== editor }
        model.compose()
        try await wait("Draft did not regain focus") { window.firstResponder === editor && editor.string == "draft" }
        print("PASS  composer blur and refocus preserve the draft")
    }

    private static func checkTranscript() async throws {
        let sample = try Data(contentsOf: Bundle.main.url(forResource: "Pico", withExtension: "png")!)
        guard let thumbnail = SessionImage.thumbnail("data:image/png;base64," + sample.base64EncodedString()) else {
            throw LocalFailure("Missing transcript preview")
        }
        var lines = [
            SessionTurn(role: "user", text: "Hello\n[图片]", at: 1700000000, imageCount: 1, images: [thumbnail]),
            SessionTurn(role: "assistant", text: "**Answer**", at: 1700000010)
        ]
        lines += (0..<45).map { SessionTurn(role: "user", text: "Later message \($0)", at: nil) }
        let host = NSHostingView(rootView: ConversationTranscript(turns: lines, source: "Sample") {})
        let window = show(host, width: 480, height: 440)
        defer { window.orderOut(nil) }
        try await wait("Transcript did not load") { child(WKWebView.self, in: host) != nil }
        let web = child(WKWebView.self, in: host)!
        func rendered(_ condition: String) async throws -> Bool {
            try await web.evaluateJavaScript(condition) as? Bool == true
        }
        try await wait("Image or Markdown did not render") {
            try await rendered("!!document.querySelector('.transcript-images img')?.naturalWidth && !!document.querySelector('strong')")
        }
        guard try await rendered("""
            (() => {
                if (document.querySelector('textarea, .actions, .proposal')) return false
                const images = document.querySelector('.transcript-images')
                images.querySelector('img').click()
                const dialog = images.querySelector('dialog')
                if (!dialog.open) return false
                dialog.querySelector('button').click()
                return !dialog.open
            })()
            """) else { throw LocalFailure("Transcript is editable or the preview did not close") }
        _ = try await web.evaluateJavaScript("const v = document.querySelector('.viewport'); v.scrollTop = v.scrollHeight")
        try await wait("Missing next transcript page") { try await rendered("document.body.innerText.includes('Later message 44')") }
        host.rootView = ConversationTranscript(turns: lines, source: "Sample", query: "later message 43") {}
        try await wait("Deep transcript search lost the match or earlier messages") {
            try await rendered("""
                (() => {
                    const hit = CSS.highlights.get('match')?.values().next().value
                    if (!hit || hit.toString() !== 'Later message 43') return false
                    const rect = hit.getBoundingClientRect()
                    return rect.bottom > 0 && rect.top < innerHeight && !!document.querySelector('.messages > .earlier')
                })()
                """)
        }
        print("PASS  read-only transcript, image preview, pagination and deep search")
    }
}
