import AppKit
import SwiftUI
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
        try await checkWorkspace()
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
        let control = POSSegments(labels: ControlCenterView.accessTabs, selected: 0, width: width) { hits.append($0) }
        let window = show(NSHostingView(rootView: control), width: width * 2, height: height)
        defer { window.orderOut(nil) }
        click(window, x: width - 2, top: 3)
        try await wait("Tab edge did not respond") { !hits.isEmpty }
        click(window, x: width / 2, top: height / 2, dragTo: width * 1.5)
        try await wait("Tab drag did not commit") { hits.count >= 2 }
        precondition(hits == [0, 1])
        print("PASS  tab edge and drag dispatch one action each")
    }

    private static func checkWorkspace() async throws {
        let m = PersonModel()
        m.page = .sources
        let dir = Library.agentHome.appendingPathComponent(LocalAgent.dsh.directory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "Sidebar." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(false, forKey: "compactSidebar")
        let host = NSHostingView(rootView: POShell(m: m).defaultAppStorage(preferences))
        host.sizingOptions = [.minSize]
        let window = show(host, width: 1120, height: 760, style: [.titled, .resizable, .fullSizeContentView])
        defer { window.orderOut(nil) }

        func open(_ connector: Connector) async throws -> NSWindow {
            m.requestedConnector = connector
            try await wait("Connector detail did not open") { window.attachedSheet?.isVisible == true }
            guard let sheet = window.attachedSheet else { throw LocalFailure("Missing detail") }
            sheet.contentView?.layoutSubtreeIfNeeded()
            return sheet
        }
        func dismiss(_ sheet: NSWindow) async throws {
            click(sheet, x: sheet.contentView!.bounds.width - 38, top: 46)
            try await wait("Connector detail stayed open") { window.attachedSheet == nil }
        }

        try await wait("Fixture agent not discovered") { !m.agents.scanning && m.agents.available(.dsh) }
        let detail = try await open(.agent(.dsh))
        guard try await m.local.activeAgents().isEmpty else { throw LocalFailure("Opening detail enabled sync") }
        click(detail, x: 427, top: 166)
        try await wait("Opt-in failed") { m.agents.connected == [.dsh] }
        for paused in [true, false] {
            try await wait("Missing permission switch") {
                child(NSSwitch.self, in: detail.contentView!)?.isEnabled == true
            }
            child(NSSwitch.self, in: detail.contentView!)?.performClick(nil)
            try await wait("Permission did not change") { m.agents.paused == paused }
            guard try await m.local.agentsAllowed() != paused, m.agents.connected == [.dsh] else {
                throw LocalFailure("Pausing changed the selected agents")
            }
        }
        try await dismiss(detail)
        await m.agents.disconnect(.dsh)
        guard try await m.local.activeAgents().isEmpty else { throw LocalFailure("Disconnect failed") }
        guard let app = CloudApp.catalog.first else { throw LocalFailure("Missing cloud catalog") }
        let cloud = try await open(.cloud(app))
        precondition(m.cloud.busy == nil && m.cloud.logins.isEmpty)
        try await dismiss(cloud)
        m.connectorFindFocus += 1
        try await wait("Connector search did not focus") { window.firstResponder is NSTextView }

        func sidebar(_ row: Int) {
            let top = POS.posSizeTitlebar + POS.posSpace4 + POS.posSizeTile / 2
            click(window, x: POS.posSizeSidebar / 2, top: top + CGFloat(row) * (POS.posSizeTile + POS.posSpace8))
        }
        sidebar(1)
        try await wait("First sidebar item did not open the timeline") { m.page == .timeline }
        sidebar(2)
        try await wait("Memory was unreachable") { m.page == .memory }
        precondition(m.actionPanel == .closed && child(WKWebView.self, in: host) == nil)
        print("PASS  connector opt-in, pause, resume, disconnect and sidebar navigation")
    }

    private static func checkTitlebar() async throws {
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
        guard field.focusRingType == .none, !field.isBezeled, !field.drawsBackground else {
            throw LocalFailure("The titlebar search must not draw a second bezel or focus ring")
        }
        try await wait("Workspace search is not inset at the top right") {
            let rect = field.convert(field.bounds, to: nil)
            return rect.height == POS.posSizeInput && rect.width == POS.posSizeSearch
                && abs(host.bounds.width - rect.maxX - POS.posSpace20) < 1
                && abs(host.bounds.height - rect.maxY - POS.posSpace12) < 1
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
        let caret = NSRange(location: NSNotFound, length: 0)
        func key(_ code: UInt16, _ value: String) {
            editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!)
        }
        func hasMatches(_ view: NSView) -> Bool {
            if let scroll = view as? NSScrollView, scroll.bounds.width > POS.posSizeSearch,
               scroll.bounds.height == 2 * POS.posSizeEntry { return true }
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
        m.findFocus += 1
        try await wait("Refocusing the titlebar dismissed the active search") {
            field.currentEditor()?.selectedRange.length == 2 && hasMatches(host)
        }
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
        try await wait("Search did not align with the timeline toolbar") {
            let rect = field.convert(field.bounds, to: nil)
            return abs(host.bounds.height - rect.midY - POS.posSizeTitlebar - POS.posSizeHeader / 2) < 1
                && abs(host.bounds.width - rect.maxX - POS.posSpace20) < 1
        }
        m.findFocus += 1
        try await wait("Titlebar did not select the result query") { field.currentEditor()?.selectedRange.length == 2 }
        field.currentEditor()?.deleteBackward(nil)
        try await wait("Clearing the result query did not restore the timeline") { !m.showingSearch && m.found.isEmpty }
        print("PASS  titlebar clicks, IME composition, blank queries, keyboard selection and clearing all results")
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

    @MainActor private final class ProjectTestDevice: DeviceSecurity {
        func inspect() async -> FingerprintState { .ready }
        func verify(in window: NSWindow?) async throws -> Bool { true }
        func cancel() {}
    }

    private static func checkProjectRows() async throws {
        let m = PersonModel()
        // A locked or stale board presents the unavailable sheet instead of the lane history.
        let lock = AppLock(device: ProjectTestDevice(), timeout: AutoLock(idleTime: { 0 }), consoleUnlocked: { true })
        m.appLock = lock
        lock.canReveal = { true }
        defer { lock.lock() }
        lock.unlock()
        try await wait("Project test library did not unlock") { m.canPresent }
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
        let board = ProjectBoard(owner: m, snapshot: m.sessionReadingStore.snapshot, entries: [entry],
                                 preview: nil, query: .constant(""),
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
        guard board.current, let sheet = window.attachedSheet, let content = sheet.contentView else {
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
