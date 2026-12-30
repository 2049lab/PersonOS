import AppKit
import SwiftUI

/// Use a disposable library and a real pending CLI request. No window is activated.
@main @MainActor enum AuditNavigationCheck {
    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        guard root.lastPathComponent.hasPrefix("smoke."),
              Library.support.path == root.appendingPathComponent("library").path,
              !FileManager.default.fileExists(atPath: Library.database.path) else { throw LinkFailure() }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = PersonModel()
        let prefs = UserDefaults(suiteName: "Review." + UUID().uuidString)!
        prefs.set(false, forKey: "compactSidebar")
        let access = LocalAccess(preferences: prefs)
        model.localAccess = access
        access.sessionActive = { true }
        access.start()
        defer { access.stop() }

        let tag = "#春季展览"
        _ = try await LocalStore.shared.save("核对周五的布展安排 " + tag, file: nil)
        for (i, item) in [("Hermes", "整理展览策划会议的决定", "已允许"),
                          ("Claude Code", "核对版本发布计划", "已拒绝"),
                          ("Codex", "查找界面评审记录", "已超时")].enumerated() {
            let event = LinkedAudit(id: UUID().uuidString, client: item.0, purpose: item.1, query: "",
                scope: "session", device: "Mac", outcome: item.2,
                created: Date.now.timeIntervalSince1970 - Double(i + 1) * 1800, titles: i == 0 ? ["展览安排"] : [])
            try AccessHistory.record(event, items: [])
        }

        model.route(.audit)
        let rect = NSRect(x: -9000, y: -9000, width: 1120, height: 760)
        let window = WorkspaceWindow(contentRect: rect, styleMask: [.titled, .resizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: POShell(m: model).defaultAppStorage(prefs))
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.setContentSize(rect.size)
        window.setFrameOrigin(rect.origin)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func snapshot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(650))
            guard let path = ProcessInfo.processInfo.environment["POS_LIBRARY_SCREENSHOTS"],
                  let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }

        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        reader.arguments = ["-IB", "Hub/connectors/agent-access/plugins/personos-local/personos.py", "read",
                            "--client", "Hermes", "--purpose", "回顾春季展览的布展安排", "--query", tag, "--limit", "4"]
        reader.standardOutput = FileHandle.nullDevice
        try reader.run()
        defer { if reader.isRunning { reader.terminate() } }
        for _ in 0..<200 where access.first == nil { try await Task.sleep(for: .milliseconds(40)) }
        guard let request = access.first, request.items.count == 1 else { throw LinkFailure() }
        try await snapshot("audit")
        model.openSettings(.devices)
        guard model.page == .settings, model.settingsPane == .devices else { throw LinkFailure() }
        try await snapshot("settings-devices")
        model.openSettings(.permissions)
        guard model.page == .settings, model.settingsPane == .permissions else { throw LinkFailure() }
        try await snapshot("settings-permissions")
        prefs.set(true, forKey: "compactSidebar")
        model.showingAccessLog = true
        model.route(.audit)
        guard !model.showingAccessLog, access.pendingReviews.map(\.id) == [request.id] else { throw LinkFailure() }
        try await snapshot("audit-compact")
        reader.terminate()
        for _ in 0..<100 where access.waitingCount > 0 { try await Task.sleep(for: .milliseconds(30)) }
        guard access.pendingReviews.isEmpty, access.revision == 1 else { throw LinkFailure() }
        try await snapshot("audit-history")
        print("PASS  live request across Audit and Settings, compact return, cancellation and receipt")
    }
}
