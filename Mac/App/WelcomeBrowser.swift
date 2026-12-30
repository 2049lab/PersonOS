import AppKit
import Foundation

/// Shared by first-run setup and Settings. Status never writes a host, loads an
/// extension or reads a browser profile. Browser installation is independent of clipping.
@MainActor final class WelcomeBrowser {
    private let installer: BrowserExtension
    private let root: URL

    init() {
        let support: URL
        if Library.separateInstall || ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
            support = Library.agentHome.appendingPathComponent("Library/Application Support")
        } else {
            support = Library.support.appendingPathComponent("Application Support")
        }
        root = Library.support
        installer = BrowserExtension(app: Bundle.main.bundleURL, applicationSupport: support)
    }

    private func application(_ browser: ClipBrowser) -> URL? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundle),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func state(_ browser: ClipBrowser, package: BrowserExtension.Package?, allowed: Bool) -> [String: Any] {
        var value: [String: Any] = [
            "installed": application(browser) != nil, "prepared": false, "connected": false,
            "conflict": false, "paused": !allowed, "current": false, "version": "",
            "expectedVersion": package?.version ?? "", "needsReload": false, "verified": false,
        ]
        guard let package else { return value }
        do {
            guard try installer.registration(browser, package: package) == nil else { return value }
        } catch {
            value["conflict"] = true
            return value
        }
        value["prepared"] = true
        guard let ping = BrowserHandshake.recent(browser, under: root, origin: package.identity.origin),
              let running = NSRunningApplication(processIdentifier: ping.pid), !running.isTerminated,
              running.bundleIdentifier == browser.bundle, let launch = running.launchDate, launch <= ping.time
        else { return value }
        let current = ping.version == package.version
        value["verified"] = true
        value["version"] = ping.version
        value["current"] = current
        value["needsReload"] = !current
        value["connected"] = ping.connected(to: package.version, allowed: allowed)
        return value
    }

    func handle(_ payload: [String: Any]) async throws -> [String: Any] {
        let action = payload["act"] as? String
        var result = [String: Any]()
        if action != "status" {
            guard let browser = ClipBrowser(rawValue: payload["id"] as? String ?? "") else {
                throw BrowserExtension.Failure.selection
            }
            let address = browser == .chrome ? "chrome://extensions/" : "dia://extensions/"
            switch action {
            case "copyBrowserURL":
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.setString(address, forType: .string) else {
                    throw LocalFailure("未能复制扩展页地址。")
                }
                return ["copied": true]
            case "prepare":
                let installer = self.installer
                let directory = try await Task.detached(priority: .userInitiated) { try installer.prepare(for: browser) }.value
                result["path"] = directory.path
            case "reveal":
                let directory = try installer.package().directory
                NSWorkspace.shared.activateFileViewerSelecting([directory])
                result["path"] = directory.path
            case "open":
                guard let app = application(browser) else { throw LocalFailure("未找到 \(browser.title)。") }
                result["address"] = address
                do {
                    _ = try await NSWorkspace.shared.open([URL(string: address)!], withApplicationAt: app,
                                                          configuration: NSWorkspace.OpenConfiguration())
                } catch {
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
                    result["fallback"] = true
                }
            default: throw BrowserExtension.Failure.selection
            }
        }
        let package = try? installer.package()
        let allowed = await Task.detached(priority: .utility) {
            guard let db = try? SQL(Library.database, readOnly: true),
                  let rows = try? db.run("SELECT value FROM policy WHERE key='browser'") else { return false }
            return rows.first?["value"] != "off"
        }.value
        for browser in ClipBrowser.allCases {
            let info = state(browser, package: package, allowed: allowed)
            result[browser.rawValue] = info
            if info["prepared"] as? Bool == true { result["path"] = package?.directory.path }
        }
        return result
    }
}
