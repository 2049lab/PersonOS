import AppKit
import Darwin
import SwiftUI

/// Link with Tests/compile-app.py. Only a synthetic progress record and
/// off-screen views in this process participate. No worker or provider runs.
@main @MainActor enum SessionActivityCheck {
    static func main() throws {
        // AppKit can end the current loop while a native control tracks input.
        // Keep running until every asynchronous assertion has completed.
        var outcome: Result<Void, Error>?
        Task {
            do { try await check(); outcome = .success(()) }
            catch { outcome = .failure(error) }
            CFRunLoopStop(CFRunLoopGetMain())
        }
        while outcome == nil { CFRunLoopRun() }
        try outcome?.get()
    }

    private static func check() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil &&
                     Library.support.resolvingSymlinksInPath().path == root.appendingPathComponent("library").resolvingSymlinksInPath().path)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = Library.support.appendingPathComponent("TiMem/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("progress.json")
        precondition(!FileManager.default.fileExists(atPath: file.path))
        defer { try? FileManager.default.removeItem(at: file) }
        func sample(_ stage: String = "l2", total: Int = 80, active: Int = 2) throws -> SessionProgress {
            let row: [String: Any] = [
                "version": 1, "pid": getpid(), "state": "running", "stage": stage,
                "completed": total / 2, "total": total, "pending": total / 2,
                "retry": 0, "blocked": 0, "in_flight": active,
                "started_at": 100, "updated_at": 181, "elapsed": 81
            ]
            try JSONSerialization.data(withJSONObject: row).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            guard let progress = SessionProgress.read() else { throw LocalFailure("Missing progress fixture") }
            return progress
        }
        var activity = SessionActivity(title: "整理会话摘要", progress: try sample(), phase: .active,
                                       canPause: true, legacy: false, hasResults: true)
        precondition(activity.resultTab == .summaries && activity.count == "40 / 80")
        precondition(activity.accessibilityValue.contains("40") && activity.accessibilityValue.contains("80"))
        try await checkTitlebar(activity, localTimeline: true)
        try await checkTitlebar(activity, localTimeline: false)
        try await render(activity, "active", root)
        activity.progress = try sample("changes")
        precondition(activity.resultTab == .changes)
        activity.title = "正在暂停"
        activity.phase = .pausing
        precondition(activity.pauseTarget == nil && activity.explanation?.contains("2") == true)
        try await render(activity, "pausing", root)
        activity.progress = try sample("paths", active: 0)
        activity.title = "已暂停"
        activity.phase = .paused
        precondition(activity.pauseTarget == false && activity.resultTab == .manual(.project))
        try await render(activity, "paused", root)
        activity.legacy = true
        precondition(activity.pauseTarget == nil)
        activity.legacy = false
        activity.phase = .active
        activity.progress = try sample(total: 0, active: 0)
        precondition(activity.count == nil && activity.pauseTarget == true)
        activity.progress = try sample("assignments", total: 999_998)
        activity.title = "正在整理项目与目标之间的关联记录"
        try await render(activity, "narrow", root)
        print("PASS · session titlebar click, progress, pause controls, accessibility and result routes")
    }

    private static func checkTitlebar(_ activity: SessionActivity, localTimeline: Bool) async throws {
        var presses = 0
        let model = PersonModel()
        let content = Color.white.overlay(alignment: .topTrailing) {
            if localTimeline {
                WorkspaceSearchSlot()
                    .padding(.top, POS.posSizeTitlebar)
                    .padding(.trailing, POS.posSpace20)
            }
        }.workspaceSearch(model, localTimeline: localTimeline) {
            SessionActivityButton(activity: activity, expanded: false) { presses += 1 }
        }.ignoresSafeArea(.container, edges: .top)
        let rect = NSRect(x: -8500, y: -8500, width: 1000, height: 650)
        let window = WorkspaceWindow(contentRect: rect, styleMask: [.titled, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: content)
        window.setContentSize(rect.size)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        let edge = localTimeline ? rect.width : rect.width - POS.posSpace20 - POS.posSizeSearch
        let top = rect.height - POS.posSizeTitlebar / 2 - (localTimeline ? 0 : POS.posSpace12)
        try await click(window, x: edge - POS.posSpace56, y: top)
        guard presses == 1 else { throw LocalFailure("Titlebar progress is not clickable") }
    }

    private static func render(_ activity: SessionActivity, _ name: String, _ root: URL) async throws {
        let title = SessionActivityButton(activity: activity, expanded: false) {}
        var actions = [SessionActivity.Action]()
        let panel = SessionActivityPanel(activity: activity) { actions.append($0) }
        let stack = VStack(alignment: .trailing, spacing: 12) {
            title.frame(width: 238, height: POS.posSizeTitlebar, alignment: .trailing)
            title.frame(width: 96, height: POS.posSizeTitlebar, alignment: .trailing)
            panel.background(Color.white)
        }.padding(16).environment(\.locale, Locale(identifier: "zh_CN"))
            .background(Color.soft).preferredColorScheme(.light)
        let host = NSHostingView(rootView: stack)
        let size = host.fittingSize
        precondition(size.width < 390 && size.height < 405 && size.height > 180)
        let rect = NSRect(origin: .init(x: -8000, y: -8000), size: size)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw LocalFailure("Cannot capture isolated hosting view")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let bytes = bitmap.representation(using: .png, properties: [:]), !bytes.isEmpty else {
            throw LocalFailure("Cannot render progress panel")
        }
        if ProcessInfo.processInfo.environment["POS_ACTIVITY_SCREENSHOTS"] == "1" {
            try bytes.write(to: root.appendingPathComponent(name + ".png"), options: .atomic)
        }
        if name != "narrow" {
            try await click(window, x: size.width - 55, y: size.height - 130)
            try await click(window, x: 69, y: 40)
            try await click(window, x: size.width - 56, y: 40)
            let expected = activity.pauseTarget.map { [SessionActivity.Action.pause($0)] } ?? []
            guard actions == expected + [.results(.flow), .results(activity.resultTab)] else {
                throw LocalFailure("Unexpected \(name) panel actions: \(actions)")
            }
        }
    }

    private static func click(_ window: NSWindow, x: CGFloat, y: CGFloat) async throws {
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        // Native controls may synchronously track the matching mouse-up.
        NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
        window.sendEvent(mouse(.leftMouseDown))
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            precondition(up.windowNumber == window.windowNumber)
            window.sendEvent(up)
        }
        try await Task.sleep(for: .milliseconds(40))
    }
}
