import AppKit
import SwiftUI
import Synchronization
import WebKit

/// Inject events only into an isolated control in this process, with no global mouse movement.
@main
struct TabHitTests {
    @MainActor static func main() {
        // AppKit menus use nested event tracking. Keep dispatching after their run loop exits.
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
        exit(1)
    }

    @MainActor private static func run() async throws {
        var failures = 0
        if let menu = Mark.menuImage, menu.isTemplate, menu.isValid,
           NSImage(named: "PersonMark")?.isTemplate == false, NSImage(named: "PersonWord")?.isValid == true {
            print("PASS  full-color mark, wordmark and menu template")
        } else {
            print("Missing PersonOS artwork or menu template modified the full-color mark")
            failures += 1
        }
        if !checkConnectorIcons() { failures += 1 }
        let groups: [([String], CGFloat, String, String)] = [
            (InsightsMemoryView.tabs, InsightsMemoryView.tabWidth(compact: false), SectionID.memory.rawValue, "添加目标"),
            (ControlCenterView.accessTabs, ControlCenterView.tabWidth, SectionID.access.rawValue, "查看审计"),
            (ControlCenterView.auditTabs, ControlCenterView.tabWidth, SectionID.audit.rawValue, "管理授权"),
            (["发现", "已安装"], Connector.Filter.width, SectionID.sources.rawValue, "授权"),
        ]
        for panelWidth in [CGFloat(760), 1020] {
            for (labels, regularWidth, title, action) in groups {
                let width = title == SectionID.memory.rawValue ? InsightsMemoryView.tabWidth(compact: panelWidth < 940) : regularWidth
                let n = CGFloat(labels.count)
                let gallery = title == SectionID.sources.rawValue
                let start = gallery ? POS.posSpace32 : (panelWidth - n * width) / 2
                let bounds = NSRect(x: 0, y: 0, width: panelWidth, height: POS.posSizeHeader + 20)
                let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                var actions = [Int]()
                let tabs = POSSegments(labels: labels, selected: 0, width: width, capsule: gallery) { actions.append($0) }
                let control = Group {
                    if gallery {
                        HStack {
                            tabs.padding(.leading, POS.posSpace32)
                            Spacer()
                            Button(action) { actions.append(-1) }.buttonStyle(POSChoice())
                        }
                    } else {
                        POSPageHeader(title) { tabs } actions: {
                            Button(action) { actions.append(-1) }.buttonStyle(POSChoice())
                        }
                    }
                }
                window.contentView = NSHostingView(rootView: control.frame(width: bounds.width, height: bounds.height))
                window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(150))

                func send(_ x: CGFloat, _ y: CGFloat, _ type: NSEvent.EventType) {
                    let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x + start, y: y + 10),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    window.sendEvent(event)
                }

                var hits = 0
                let ys = [CGFloat(2), 5, POS.posSizeHeader / 2, POS.posSizeHeader - 2]
                for i in labels.indices {
                    for dx in [CGFloat(2), width / 2, width - 2] {
                        for y in ys {
                            let x = CGFloat(i) * width + dx
                            actions.removeAll()
                            send(x, y, .leftMouseDown)
                            send(x, y, .leftMouseUp)
                            try await Task.sleep(for: .milliseconds(12))
                            if actions == [i] { hits += 1 } else { failures += 1 }
                        }
                    }
                }
                actions.removeAll()
                send(width / 2, 22, .leftMouseDown)
                send(width * n / 2, 22, .leftMouseDragged)
                send(width * (n - 0.5), 22, .leftMouseDragged)
                send(width * (n - 0.5), 22, .leftMouseUp)
                try await Task.sleep(for: .milliseconds(40))
                if actions != [labels.count - 1] { failures += 1 }
                print(labels[0], panelWidth, "hits", hits, "/", labels.count * 3 * ys.count, "drag", actions)
                actions.removeAll()
                let trailing = panelWidth - start - POS.posSpace24
                send(trailing, 22, .leftMouseDown)
                send(trailing, 22, .leftMouseUp)
                try await Task.sleep(for: .milliseconds(40))
                if actions != [-1] { failures += 1 }
                window.orderOut(nil)
            }
        }
        for width in [CGFloat(760), 1020] {
            if try await !checkTimeline(width: width) { failures += 1 }
        }
        try await checkEmptySearch()
        if try await !checkConnectors() { failures += 1 }
        if try await !checkContinuousFeed() { failures += 1 }
        if try await !checkComposerBlur() { failures += 1 }
        if try await !checkTranscript() { failures += 1 }
        try await checkTitlebar()
        if failures > 0 { print("FAIL", failures); exit(1) }
    }

    @MainActor private static func renderer(_ view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews { if let web = renderer(child) { return web } }
        return nil
    }

    @MainActor private static func checkTranscript() async throws -> Bool {
        let reply = """
            **One** short answer.

            ## Details

            - red
            - blue

            | Time | Place |
            | --- | --- |
            | 12:00 | North |

            ```text
            ## This is code

            ---
            ```
            """
        let sample = try Data(contentsOf: Bundle.main.url(forResource: "Pico", withExtension: "png")!)
        guard let thumbnail = SessionImage.thumbnail("data:image/png;base64," + sample.base64EncodedString()) else { return false }
        var lines = [
            SessionTurn(role: "user", text: "Hello\n[图片]", at: 1700000000, imageCount: 1, images: [thumbnail]),
            SessionTurn(role: "user", text: "One more question", at: 1700000001),
            SessionTurn(role: "assistant", text: reply, at: 1700000010),
            SessionTurn(role: "assistant", text: "Separate message", at: 1700000011),
            SessionTurn(role: "user", text: "Next day", at: 1700086400),
            SessionTurn(role: "assistant", text: String(repeating: "a", count: 340) + "\n\nNext paragraph", at: nil),
        ]
        lines.append(SessionTurn(role: "user", text: "[2 张图片]", at: nil, imageCount: 2))
        lines += (0..<45).map { SessionTurn(role: "user", text: "Later message \($0)", at: nil) }
        let rect = NSRect(x: 0, y: 0, width: 480, height: 440)
        let w = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ConversationTranscript(turns: lines, source: "Sample") {})
        w.contentView = host
        w.setContentSize(rect.size)
        w.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        w.orderBack(nil)
        defer { w.orderOut(nil) }
        let start = ContinuousClock.now
        while start.duration(to: .now) < .seconds(6) {
            if let web = renderer(host),
               try await web.evaluateJavaScript("!!document.querySelector('.reply-bubble pre') && !!document.querySelector('.transcript-images img')?.naturalWidth") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let web = renderer(host) else { print("Transcript did not load"); return false }
        guard try await web.evaluateJavaScript("""
            (() => {
              const viewport = document.querySelector('.transcript .viewport')
              const rows = document.querySelectorAll('.messages > .question, .messages > .answer')
              const reply = rows[2]
              if (!reply || !viewport || rows.length !== 40 || viewport.scrollTop > 0) return false
              const left = reply.querySelector('.reply-bubble')
              const right = rows[0].querySelector('.question-bubble')
              const image = right.querySelector('.transcript-images > button img')
              if (!image?.naturalWidth || right.textContent !== 'Hello' || !rows[6].textContent.includes('2 张图片暂不可用')) return false
              image.click()
              const dialog = right.querySelector('dialog')
              if (!dialog.open) return false
              dialog.querySelector('button').click()
              if (dialog.open) return false
              return right.getBoundingClientRect().left > left.getBoundingClientRect().left
                && rows[1].textContent === 'One more question' && rows[3].textContent === 'Separate message'
                && reply.querySelectorAll('.reply-bubble').length === 2
                && reply.querySelector('strong')?.textContent === 'One'
                && reply.querySelector('h2')?.textContent === 'Details'
                && reply.querySelectorAll('li').length === 2 && reply.querySelectorAll('table').length === 1
                && reply.querySelector('pre')?.textContent.includes('## This is code')
                && rows[4].querySelector('time') && rows[5].querySelectorAll('.reply-bubble').length === 2
                && viewport.scrollWidth === viewport.clientWidth
                && !document.querySelector('textarea, .actions, .activity, .proposal')
            })()
            """) as? Bool == true else {
            print("Transcript bubbles, layout, Markdown or read-only state failed")
            return false
        }
        _ = try await web.evaluateJavaScript("document.querySelector('.viewport').scrollTop = 100000")
        try await Task.sleep(for: .milliseconds(500))
        guard try await web.evaluateJavaScript("document.querySelector('.messages > :last-child').textContent") as? String
                == "Later message 44" else { print("Transcript did not load its next page"); return false }
        host.rootView = ConversationTranscript(turns: lines, source: "Sample", query: "later message 43") {}
        for _ in 0..<50 {
            if try await web.evaluateJavaScript("CSS.highlights.has('match')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        guard try await web.evaluateJavaScript("""
            (() => {
                const highlight = CSS.highlights.get('match')
                if (!highlight?.size) return false
                const range = [...highlight][0]
                const top = range.getBoundingClientRect().top
                return range.toString() === 'Later message 43' && top >= 0 && top < window.innerHeight
                  && document.querySelector('.earlier')?.textContent === '查看更早消息'
            })()
            """) as? Bool == true else { print("Search lost a match past the first page"); return false }
        print("PASS  deep transcript search, case-insensitive highlight and earlier messages")
        print("PASS  transcript images, preview, fallback, consecutive speakers, split replies, rich text, day break and pagination")
        return true
    }

    @MainActor private static func checkConnectorIcons() -> Bool {
        guard SmartHardware.allCases.map(\.name) == ["Looki L1", "Rokid Glasses", "理想 Livis", "雷鸟 RayNeo"]
        else { print("Hardware placeholders changed"); return false }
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
        guard SmartHardware.allCases.allSatisfy({ $0.logo?.isValid == true }),
              AppIcon.image(at: "AgentIcons/chatgpt.png")?.isValid == true
        else { print("Missing hardware or conversation icons"); return false }
        print("PASS  connector icons", Connector.all.count, "and hardware icons", SmartHardware.allCases.count)
        return true
    }

    @MainActor private static func checkConnectors() async throws -> Bool {
        let m = PersonModel()
        m.page = .sources
        let home = Library.support.appendingPathComponent("fixture")
        let dir = home.appendingPathComponent(LocalAgent.dsh.directory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rect = NSRect(x: 0, y: 0, width: 1120, height: 760)
        let w = WorkspaceWindow(contentRect: rect, styleMask: [.titled, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        let preferences = UserDefaults(suiteName: "ConnectorTests")!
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
        guard m.agents.available(.dsh), m.agents.connected.isEmpty else { print("Discovery failed"); return false }
        // The market shares the gallery's canvas and search. Browsing never starts collection.
        func screenshot(_ name: String, window: NSWindow? = nil) throws {
            guard let directory = ProcessInfo.processInfo.environment["POS_LIBRARY_SCREENSHOTS"],
                  let content = (window ?? w).contentView,
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        let tabStart = POS.posSpace12 + POS.posSizeSidebar + POS.posSpace16 + POS.posSpace32
        func browse(installed: Bool = false) async throws {
            let offset: CGFloat = installed ? 1.5 : 0.5
            try await click(w, x: tabStart + offset * Connector.Filter.width, top: 134)
        }
        func enterSearch(_ value: String) async throws {
            m.connectorFindFocus += 1
            try await Task.sleep(for: .milliseconds(200))
            guard let editor = w.firstResponder as? NSTextView else { throw LocalFailure("Missing search focus") }
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await Task.sleep(for: .milliseconds(200))
        }
        func chooseMarketItem(_ title: String, category: Bool = false) async throws {
            // Exercise the actual SwiftUI menu without moving the mouse or opening another app.
            let center = NotificationCenter.default
            let selected = Mutex(false)
            let observer = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                              queue: .main) { note in
                guard let menu = note.object as? NSMenu else { return }
                let index = menu.indexOfItem(withTitle: title)
                RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTrackingWithoutAnimation() }
                guard index >= 0 else { return }
                selected.withLock { $0 = true }
                menu.performActionForItem(at: index)
            }
            defer { center.removeObserver(observer) }
            try await click(w, x: category ? rect.width - 150 : tabStart + 42, top: category ? 134 : 80)
            guard selected.withLock({ $0 }) else { throw LocalFailure("Missing menu item " + title) }
        }
        // No extra tab click is required to reach the default market.
        let hub = HubStore.shared
        await hub.start()?.value
        let homeList = HubBrowser().listing(hub.entries, query: "")
        let cards = homeList.groups.values.flatMap { $0 } + homeList.updates + homeList.unavailable
        guard homeList.agents.count == LocalAgent.allCases.count, homeList.devices.count == 4,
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
        try await click(w, x: tabStart + 44, top: 184)
        try screenshot("market-category")
        try await browse()
        // A row's add control opens review. Installing it still requires a separate folder grant.
        try await enterSearch("calendar-exports")
        try await click(w, x: 622, top: 244)
        guard let confirmation = w.attachedSheet, !HubStore.shared.entries.contains(where: \.installed)
        else { print("Package review missing or install ran before consent"); return false }
        try await click(confirmation, x: 440, top: confirmation.contentView!.bounds.height - 40)
        for _ in 0..<50 where HubStore.shared.busy { try await Task.sleep(for: .milliseconds(100)) }
        guard let installed = HubStore.shared.entries.first(where: \.installed),
              installed.package.id == "calendar-exports", installed.folderProfile, !installed.active, installed.folder == nil else {
            print("Unexpected package activation", HubStore.shared.issue); return false
        }
        try screenshot("market-installed")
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
              privateList.standalone.isEmpty, privateList.agents.isEmpty, privateList.devices.isEmpty,
              privateList.updates.isEmpty, privateList.unavailable.isEmpty else {
            print("Market contains unrelated entries"); return false
        }
        try await chooseMarketItem(source.name)
        try screenshot("market-additional")
        try await click(w, x: 622, top: 244)
        guard let review = w.attachedSheet else { print("Market did not switch or clear search"); return false }
        try screenshot("market-review", window: review)
        try await click(review, x: 440, top: review.contentView!.bounds.height - 40)
        for _ in 0..<50 where hub.busy { try await Task.sleep(for: .milliseconds(100)) }
        guard let custom = hub.entries.first(where: { $0.installed && $0.source.id == source.id }),
              custom.package.id == "sample", custom.snapshotProfile, !custom.active,
              HubSnapshot.grant(custom) == nil else {
            print("Wrong market selected", hub.issue); return false
        }
        try screenshot("market-snapshot")
        try await click(w, x: rect.width - 94, top: rect.height - 48)
        guard let setup = w.attachedSheet, HubSnapshot.grant(custom) == nil else {
            print("Missing separate collector setup or unexpected authorization"); return false
        }
        try screenshot("market-setup", window: setup)
        try await click(setup, x: 327, top: setup.contentView!.bounds.height - 40)
        guard w.attachedSheet == nil, HubSnapshot.grant(custom) == nil else {
            print("Cancelling setup did not leave the collector inactive"); return false
        }
        try await chooseMarketItem("PersonOS Hub")
        await hub.removeSource(source)
        try await browse(installed: true)
        try await enterSearch("sample")
        try await click(w, x: 356, top: 240)
        guard w.attachedSheet == nil, HubBrowser(installedOnly: true).listing(hub.entries, query: "sample")
            .groups.values.joined().contains(where: { $0.id == custom.id }) else {
            print("Removed market hid installed plugin"); return false
        }
        try screenshot("market-retained")
        await hub.remove(custom)
        await hub.remove(installed)
        try await browse()
        try await enterSearch("浏览器剪藏")
        try screenshot("market-search")
        try await click(w, x: 356, top: 240)
        guard let connection = w.attachedSheet, connection.contentView!.bounds.width < 760,
              m.cloud.busy == nil, try await m.local.activeAgents().isEmpty else {
            print("Market did not route to browser settings"); return false
        }
        try await click(connection, x: 482, top: 46)
        guard w.attachedSheet == nil else { print("Browser settings did not close"); return false }
        try await enterSearch("dsh")
        try screenshot("connectors")
        print("PASS  default market, switching, source removal, local installs, search and native settings")
        try await click(w, x: 356, top: 240)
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
        let center = (rect.width + POS.posSpace12 + POS.posSizeSidebar + POS.posSpace16 - POS.posSpace20) / 2
        let snapshotIDs = Set(hub.entries.filter(\.snapshotProfile).map(\.id))
        let snapshots = Set(homeList.groups.values.joined().filter(\.snapshotProfile).map(\.id))
        let assistants = HubBrowser(category: .assistant).listing(hub.entries, query: "")
        let devices = HubBrowser(category: .devices).listing(hub.entries, query: "")
        let mail = HubBrowser().listing(hub.entries, query: "读取邮件正文")
        guard snapshots == snapshotIDs, assistants.agents.count == LocalAgent.allCases.count,
              assistants.groups.keys.allSatisfy({ $0 == .assistant }), assistants.devices.isEmpty,
              devices.devices.count == 4, devices.agents.isEmpty, devices.groups.values.joined().isEmpty,
              mail.groups.values.joined().contains(where: { $0.package.id == "mail-exports" })
        else { print("Missing app, category or Chinese summary search", snapshots.count, snapshotIDs.count); return false }
        print("PASS  snapshot applications", snapshots.count, "and Chinese summary search")
        let slack = HubBrowser().listing(hub.entries, query: "Slack")
        guard slack.groups[.messages]?.contains(where: { $0.package.id == "slack-live" }) == true,
              slack.groups[.imports]?.contains(where: { $0.package.id == "slack" }) == true,
              let microsoft = hub.entries.first(where: { $0.snapshotUsesGraph })
        else { print("Missing direct and file routes"); return false }
        try await enterSearch("Slack")
        try screenshot("market-slack")
        let graphView = NSHostingView(rootView: MicrosoftSetup(item: microsoft, hub: hub).preferredColorScheme(.light))
        let graph = NSWindow(contentRect: CGRect(origin: .zero, size: graphView.fittingSize),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        graph.contentView = graphView
        graph.layoutIfNeeded()
        try screenshot("market-microsoft", window: graph)
        guard graphView.fittingSize.height < 610 && HubSnapshot.grant(microsoft) == nil else {
            print("Microsoft setup was oversized or initiated a grant"); return false
        }
        try await enterSearch("Clockify")
        try screenshot("market-apps")
        try await enterSearch("WeFlow")
        try await click(w, x: 356, top: 240)
        guard let local = w.attachedSheet, m.cloud.busy == nil, m.cloud.managedApps.isEmpty, m.cloud.logins.isEmpty else {
            print("Local app tile failed or began authorization on open"); return false
        }
        try await click(local, x: 482, top: 46)
        try await enterSearch("浏览器剪藏")
        try await click(w, x: 356, top: 236)
        guard let browser = w.attachedSheet else { print("Browser search failed"); return false }
        try await click(browser, x: 482, top: 46)
        let railY = POS.posSizeTitlebar + POS.posSpace4 + POS.posSizeTile / 2
        let step = POS.posSizeTile + POS.posSpace8
        try await browse()
        try await chooseMarketItem("智能硬件", category: true)
        try screenshot("market-hardware")
        for point in [(356,240), (812,240), (356,308), (812,308)] {
            try await click(w, x: CGFloat(point.0), top: CGFloat(point.1))
        }
        guard w.attachedSheet == nil, m.page == .sources, m.cloud.busy == nil,
              try await m.local.activeAgents() == [.dsh] else { print("Hardware started a connection"); return false }
        try await browse()
        try screenshot("market-discover")
        for (row, page) in [(4, SectionID.access), (5, .audit), (2, .memory)] {
            try await click(w, x: 96, top: railY + step * CGFloat(row))
            guard m.page == page else { print("Unreachable sidebar row", page); return false }
        }
        let tabWidth = InsightsMemoryView.tabWidth(compact: rect.width - POS.posSizeSidebar - 48 < 940)
        for (index, tab) in MemoryTab.all.enumerated() {
            let offset = (CGFloat(index) - CGFloat(MemoryTab.all.count - 1) / 2) * tabWidth
            try await click(w, x: center + offset, top: 54)
            guard m.page == .memory && m.memoryTab == tab else { print("Unreachable tab", tab); return false }
        }
        m.openMemoryInsights()
        guard m.memoryTab == .insights else { print("Missing insights shortcut"); return false }
        try await click(w, x: center - 1.5 * tabWidth, top: 54)
        guard m.memoryTab == .manual(.project) else { print("Memory category did not switch back"); return false }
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
        print("PASS  connector discovery, opt-in, pause, resume, hardware state, search and disconnect")
        return try await m.local.activeAgents().isEmpty
    }

    /// The calendar and the hour chart both navigate the same scroll view.
    @MainActor private static func checkTimeline(width: CGFloat) async throws -> Bool {
        let model = PersonModel()
        let selected = Dates.sql.date(from: "2026-12-16T12:00:00")!
        model.selected = selected
        model.category = .photo
        let rect = NSRect(x: 0, y: 0, width: width, height: 620)
        let window = WorkspaceWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Timeline(m: model).frame(width: width, height: rect.height))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))

        func click(x: CGFloat, top: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: rect.height - top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        try await click(x: width / 2, top: POS.posSizeHeader / 2)
        guard model.selected == selected else { return false }
        let day = Dates.at(selected, day: 8)
        let index = MonthGrid.weekday(Dates.month(day)) + 7
        let panel = width - POS.posSizeDirectory + POS.posSpace16
        let inner = POS.posSizeDirectory - 2 * POS.posSpace16
        let column = inner / 7
        let x = panel + (CGFloat(index % 7) + 0.5) * column
        let y = CGFloat(156 + (index / 7) * 36)
        model.timeline = TimelineWindow([selected, day].flatMap { date in
            (0..<20).reversed().map { hour in
                Event(DBRow(values: ["id": "\(Dates.day(date))-\(hour)", "kind": "photo",
                    "local_time": Dates.day(date) + String(format: "T%02d:00:00", hour)]))
            }
        })
        try await Task.sleep(for: .milliseconds(300))
        func offsets(_ root: NSView) -> CGFloat {
            let here = (root as? NSScrollView)?.contentView.bounds.origin.y ?? 0
            return max(here, root.subviews.map(offsets).max() ?? 0)
        }
        func feedTop(_ view: NSView) -> CGFloat? {
            if view is NSScrollView, view.bounds.height > 220 {
                return rect.height - view.convert(view.bounds, to: nil).maxY
            }
            return view.subviews.compactMap(feedTop).first
        }
        // Header, page gutter, collapsed editor and a fixed gap above the scrolling content.
        let expectedTop = POS.posSizeHeader + POS.posSpace12 + 106 + POS.posSpace12
        guard let origin = feedTop(window.contentView!), origin >= expectedTop - 1 else {
            print("Missing editor gap", feedTop(window.contentView!) ?? 0)
            return false
        }
        guard model.expandedDay == nil && offsets(window.contentView!) < 5 else {
            print("Timeline should start folded")
            return false
        }
        try await click(x: 170, top: 212)
        guard model.expandedDay == Dates.day(selected) else { print("Day card did not expand"); return false }
        try await click(x: 170, top: 212)
        guard model.expandedDay == nil else { print("Day card did not collapse"); return false }
        try await click(x: x, top: y)
        let top = offsets(window.contentView!)
        guard Dates.day(model.selected) == Dates.day(day), model.category == .photo, model.expandedDay == Dates.day(day), top > 45 else {
            print("Calendar failed", width, Dates.day(model.selected), top)
            return false
        }
        try await click(x: panel + inner * 8.5 / 24, top: 470)
        let morning = offsets(window.contentView!)
        guard feedTop(window.contentView!) == origin, morning > top + 100, Dates.day(model.selected) == Dates.day(day) else {
            print("Hour jump failed", width, top, morning, Dates.day(model.selected))
            return false
        }
        model.fetching = true
        try await Task.sleep(for: .milliseconds(150))
        model.timeline = TimelineWindow(model.timelineRecords.events)
        model.fetching = false
        try await Task.sleep(for: .milliseconds(350))
        guard abs(offsets(window.contentView!) - morning) < POS.posSpace16 else {
            print("Refresh lost reading position", width, morning, offsets(window.contentView!))
            return false
        }
        model.fetching = true
        try await click(x: x, top: y)
        model.fetching = false
        try await Task.sleep(for: .milliseconds(400))
        let returned = offsets(window.contentView!)
        guard returned < morning - 100, Dates.day(model.selected) == Dates.day(day) else {
            print("Repeated date tap failed", width, returned)
            return false
        }
        try await click(x: x + column, top: y)
        guard Dates.day(model.selected) == "2026-12-09", model.timelineRecords.byDay.count == 2 else {
            print("Empty day dropped adjacent records")
            return false
        }
        print("PASS  date, hourly bar, refresh, same-day return and empty date", width, top, morning, returned)
        return true
    }

    @MainActor private static func checkContinuousFeed() async throws -> Bool {
        let model = PersonModel()
        let today = Dates.sql.date(from: "2027-01-09T10:30:00")!
        model.selected = today
        let archive = try Archive()
        // Leave a gap in autumn and enough older rows to put the end of June at the top.
        let june = Dates.sql.date(from: "2024-06-30T12:00:00")!
        let recent = (Array(0..<75) + [180, 270, 365]).map { Dates.shift(today, -$0) }
        let older = (3...16).map { Dates.shift(june, -$0) }
        for (day, date) in (recent + older).enumerated() {
            try archive.save(Capture(id: "fixture-\(day)", kind: "journal", url: "", title: "Entry \(day)",
                                     text: "Synthetic", source: "Test", created: date.timeIntervalSince1970), channel: "manual")
        }
        let rect = NSRect(x: 0, y: 0, width: 960, height: 620)
        let window = WorkspaceWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Timeline(m: model).frame(width: rect.width, height: rect.height))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        model.reload()
        try await Task.sleep(for: .milliseconds(650))
        func list(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.height > 250 { return scroll }
            return view.subviews.compactMap(list).first
        }
        guard let scroll = list(window.contentView!), let document = scroll.documentView else { return false }
        let stride = POS.posSizeDaySummary + POS.posSpace12
        guard document.bounds.height >= 75 * stride else {
            print("List stops at the end of the month", document.bounds.height)
            return false
        }
        func wheel(_ pixels: Int32) async throws {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                             wheel1: pixels, wheel2: 0, wheel3: 0)!
            scroll.scrollWheel(with: NSEvent(cgEvent: cg)!)
            try await Task.sleep(for: .milliseconds(350))
        }
        for step in [11, 21, 22, -22, -21, -11] {
            try await wheel(-Int32(stride) * Int32(step))
            let row = Int((scroll.contentView.bounds.minY + 12) / stride)
            let expected = Dates.day(Dates.shift(today, -row))
            guard Dates.day(model.selected) == expected && model.timelineRecords.byDay[expected]?.first?.id == "fixture-\(row)" else {
                print("Scroll and calendar diverged", expected, Dates.day(model.selected), scroll.contentView.bounds.minY)
                return false
            }
            print("Wheel", step, "reading day", row)
        }
        model.choose(Dates.shift(today, -35), expand: false)
        try await Task.sleep(for: .milliseconds(550))
        guard abs(scroll.contentView.bounds.minY - stride * 35) < 2 else {
            print("Calendar jump lost its target", scroll.contentView.bounds.minY)
            return false
        }
        print("PASS  continuous wheel scrolling, year boundary, reverse scroll and calendar jump")

        // Include both an exact return and a wheel movement clamped at the top.
        for distance in [35, 43, 35] {
            if Dates.day(model.selected) == Dates.day(today) {
                model.choose(Dates.shift(today, -35), expand: false)
                try await Task.sleep(for: .milliseconds(550))
            }
            try await wheel(Int32(stride * CGFloat(distance)))
            guard abs(scroll.contentView.bounds.minY) < 2, Dates.day(model.selected) == Dates.day(today) else {
                print("Could not return to the start of the list", distance, scroll.contentView.bounds.minY,
                      Dates.day(model.selected), Dates.day(today))
                return false
            }
        }
        model.choose(june, expand: false)
        try await Task.sleep(for: .milliseconds(550))
        let top = scroll.contentView.bounds.minY
        guard let index = model.timeline.keys.firstIndex(of: Dates.day(june)),
              abs(top - stride * CGFloat(index)) < 2 else {
            print("Month jump missed the empty day", top)
            return false
        }
        let point = document.convert(NSPoint(x: 120, y: top + stride * 1.5), to: nil)
        let hover = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        window.contentView!.mouseMoved(with: hover)
        try await Task.sleep(for: .milliseconds(180))
        guard abs(scroll.contentView.bounds.minY - top) < 2 else {
            print("Hover moved the list", top, scroll.contentView.bounds.minY)
            return false
        }
        model.reload()
        try await Task.sleep(for: .milliseconds(550))
        guard abs(scroll.contentView.bounds.minY - top) < 2, Dates.day(model.selected) == Dates.day(june) else {
            print("Calendar position lost on hover and refresh", top, scroll.contentView.bounds.minY, Dates.day(model.selected))
            return false
        }
        try await wheel(-Int32(stride))
        guard Dates.day(model.selected) == Dates.day(Dates.shift(june, -3)) else {
            print("Scroll after month jump followed a stale day", Dates.day(model.selected))
            return false
        }
        print("PASS  jump to June 2024, hover, refresh and resume scrolling")
        return true
    }

    @MainActor private static func checkComposerBlur() async throws -> Bool {
        let model = PersonModel()
        model.compose()
        let window = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 440),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Composer(m: model, quick: false) {}
            .frame(width: 600).frame(width: 760, height: 440, alignment: .top))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        guard let editor = window.firstResponder as? NSTextView else {
            print("Composer did not focus")
            return false
        }
        editor.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: eventType, location: NSPoint(x: 20, y: 24),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        try await Task.sleep(for: .milliseconds(300))
        let blurred = window.firstResponder !== editor
        model.compose()
        try await Task.sleep(for: .milliseconds(250))
        let restored = window.firstResponder === editor && editor.string == "draft"
        print("Composer outside click", blurred, "refocus with draft", restored)
        return blurred && restored
    }

    @MainActor private static func wait(_ reason: String, until ready: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while try await !ready() {
            guard ContinuousClock.now < deadline else { throw LocalFailure(reason) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor private static func show(_ host: NSView, width: CGFloat, height: CGFloat,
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

    @MainActor private static func child<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let result = child(type, in: subview) { return result }
        }
        return nil
    }

    @MainActor private static func checkEmptySearch() async throws {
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

    @MainActor private static func checkTitlebar() async throws {
        let m = PersonModel()
        let archive = try Archive()
        for (index, title) in ["灯塔边的栈道", "看灯塔日落"].enumerated() {
            try archive.save(Capture(id: "coast-\(index)", kind: "journal", url: "", title: title,
                                     text: title, source: "手记", created: Date().timeIntervalSince1970 - Double(index * 60)),
                             channel: "manual")
        }
        m.page = .memory
        let host = NSHostingView(rootView: POShell(m: m))
        host.sizingOptions = []
        let window = show(host, width: 1000, height: 660, style: [.titled, .resizable, .fullSizeContentView])
        defer { window.orderOut(nil) }
        try await wait("Missing titlebar field") { child(NSSearchField.self, in: host) != nil }
        let field = child(NSSearchField.self, in: host)!
        let frame = field.convert(field.bounds, to: nil)
        let top = host.bounds.height - frame.midY
        precondition(abs(frame.midX - host.bounds.midX) < 1 && top > 0 && top <= POS.posSizeTitlebar)
        window.makeFirstResponder(nil)
        // AppKit tracks the matching mouse-up synchronously inside NSTextField.mouseDown.
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: frame.midX, y: frame.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
        window.sendEvent(mouse(.leftMouseDown))
        try await wait("Clicking the titlebar did not focus the field") { field.currentEditor() != nil }
        let editor = field.currentEditor() as! NSTextView
        let caret = NSRange(location: NSNotFound, length: 0)
        func key(_ code: UInt16, _ value: String) {
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!)
        }
        func hasMatches(_ view: NSView) -> Bool {
            if let scroll = view as? NSScrollView, scroll.bounds.width > 500,
               scroll.bounds.height == 2 * 59 { return true }
            return view.subviews.contains { hasMatches($0) }
        }
        editor.setMarkedText("灯塔", selectedRange: .init(location: 2, length: 0), replacementRange: caret)
        try await Task.sleep(for: .milliseconds(240))
        precondition(editor.hasMarkedText() && !hasMatches(host))
        editor.setMarkedText("", selectedRange: .init(location: 0, length: 0), replacementRange: caret)
        editor.unmarkText()
        editor.insertText(" 　", replacementRange: caret)
        try await Task.sleep(for: .milliseconds(240))
        precondition(!hasMatches(host) && m.page == .memory && !m.showingSearch && m.actionPanel == .closed)
        editor.selectAll(nil)
        editor.insertText("灯塔", replacementRange: caret)
        try await wait("Titlebar matches did not appear") { hasMatches(host) }
        precondition(m.page == .memory && m.query.isEmpty)
        let cell = field.cell as! NSSearchFieldCell
        cell.cancelButtonCell?.performClick(field)
        try await wait("Clearing the titlebar left matches") { !hasMatches(host) }
        key(36, "\r")
        precondition(m.page == .memory && m.detail == nil)
        editor.insertText("灯塔", replacementRange: caret)
        try await wait("Retyping the same query failed") { hasMatches(host) }
        key(125, "\u{f701}")
        key(36, "\r")
        try await wait("Opening the second titlebar hit failed") { m.detail?.title == "看灯塔日落" }
        precondition(m.page == .timeline && m.query == "灯塔" && m.actionPanel == .closed)
        m.detail = nil
        try await wait("Detail did not close") { window.attachedSheet == nil }
        m.findFocus += 1
        try await wait("Titlebar did not select the result query") { field.currentEditor()?.selectedRange.length == 2 }
        field.currentEditor()?.deleteBackward(nil)
        try await wait("Clearing the result query did not restore the timeline") { !m.showingSearch && m.found.isEmpty }
        print("PASS  titlebar clicks, IME composition, blank queries, keyboard selection and clearing all results")
    }
}
