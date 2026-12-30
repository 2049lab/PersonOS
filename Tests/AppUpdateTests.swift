import AppKit
#if PERSONOS_SPARKLE
import Sparkle
#endif

@main enum AppUpdateTests {
    @MainActor static func main() {
        do { try runChecks() }
        catch { failCheck("Unexpected error (\(type(of: error)))") }
    }

    @MainActor private static func runChecks() throws {
        func accepts(_ installed: AppUpdateChannel, _ item: String?, _ release: String,
                     version: String = "0.3.0", build: String = "25", url: String? = nil) -> Bool {
            let base = "https://github.com/2049lab/PersonOS/releases/download/v\(release)"
            return installed.accepts(currentBuild: "24", currentVersion: "0.2.0", build: build, version: version,
                channel: item, download: URL(string: url ?? "\(base)/PersonOS-\(release)-arm64.dmg")!)
        }
        requireCheck(accepts(.stable, nil, "0.3.0"))
        requireCheck(accepts(.stable, "stable", "0.10.0", version: "0.10.0"))
        requireCheck(accepts(.preview, "preview", "0.2.0-preview.5", version: "0.2.0"))
        requireCheck(accepts(.preview, "preview", "0.3.0-beta.1"))
        requireCheck(accepts(.preview, "preview", "0.3.0-rc.2"))
        requireCheck(!accepts(.preview, nil, "0.3.0-rc.2"))
        requireCheck(!accepts(.preview, "preview", "0.3.0"))
        requireCheck(!accepts(.stable, "preview", "0.3.0"))
        requireCheck(!accepts(.stable, nil, "0.3.0-beta.1"))
        requireCheck(!accepts(.stable, nil, "0.2.1"))
        requireCheck(!accepts(.stable, nil, "0.1.9", version: "0.1.9"))
        for invalid in ["24", "23", "01", "+30", "26.0", "-5", "18446744073709551616"] {
            requireCheck(!accepts(.stable, nil, "0.3.0", build: invalid))
        }
        for invalid in ["", "a.b.c", "1.0", "1..0", "1.0.0a", "1.0.0.0"] {
            requireCheck(!accepts(.stable, nil, invalid, version: invalid))
        }
        let path = "/2049lab/PersonOS/releases/download/v0.3.0/PersonOS-0.3.0-arm64.dmg"
        for invalid in ["http://github.com" + path, "https://example.invalid" + path,
                        "https://github.com" + path + "?new=1", "https://github.com" + path + ".pkg"] {
            requireCheck(!accepts(.stable, nil, "0.3.0", url: invalid))
        }
        let now = Date()
        requireCheck(AppUpdatePolicy.shouldCheck(automatic: true, busy: false, lastCheck: nil))
        requireCheck(!AppUpdatePolicy.shouldCheck(automatic: false, busy: false, lastCheck: nil))
        requireCheck(!AppUpdatePolicy.shouldCheck(automatic: true, busy: true, lastCheck: nil))
        requireCheck(!AppUpdatePolicy.shouldCheck(automatic: true, busy: false, lastCheck: now, now: now + 299))
        requireCheck(AppUpdatePolicy.shouldCheck(automatic: true, busy: false, lastCheck: now, now: now + 300))

        let app = Bundle.main.bundleURL
        let prefix = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOMEBREW_PREFIX"]!)
        let other = prefix.appendingPathComponent("Other copy.app")
        let files = FileManager.default
        let link = prefix.appendingPathComponent("Caskroom/personos/0.2.0-preview.5/PersonOS.app")
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        requireCheck(!AppUpdatePolicy.homebrewManages(app, prefixes: [prefix.path]))
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: app)
        requireCheck(AppUpdatePolicy.homebrewManages(app, prefixes: [prefix.path]))
        if CommandLine.arguments[1] != "brew" { try files.removeItem(at: link) }

        let updates = AppUpdates.shared
        updates.start()
        updates.start()
        requireCheck(!updates.checkAfterNotification())
        updates.didWake()
        requireCheck(!updates.automatic)
        let menu = NSMenu()
        updates.addCheckItem(to: menu)
        if updates.source == .local {
            requireCheck(menu.items.isEmpty)
        } else {
            requireCheck(menu.items.count == 1 && menu.items[0].target === updates)
            requireCheck(menu.items[0].action == #selector(AppUpdates.checkForUpdates))
            requireCheck(updates.validateMenuItem(menu.items[0]))
        }
        #if PERSONOS_SPARKLE
        switch CommandLine.arguments[1] {
        case "brew":
            requireCheck(updates.source == .homebrew && !updates.canCheck)
        case "invalid":
            requireCheck(updates.source == .unavailable && !updates.canCheck)
        case "isolated":
            requireCheck(updates.source == .local && !updates.canCheck)
        default:
            let channel = AppUpdateChannel(rawValue: CommandLine.arguments[1])!
            requireCheck(updates.source == .direct(channel) && updates.canCheck)
            let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
            let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: updates)
            requireCheck(updates.feedURLString(for: updater) == channel.feed)
            requireCheck(updates.allowedChannels(for: updater) == [channel.rawValue])
            requireCheck(!updater.allowsAutomaticUpdates && !updater.automaticallyDownloadsUpdates)
            requireCheck(updater.updateCheckInterval == 3600)
            do {
                try updates.updater(updater, shouldProceedWithUpdate: .empty(), updateCheck: .updates)
                failCheck("An unsigned item passed the updater delegate.")
            } catch { requireCheck((error as NSError).domain == "com.personos.local.updates") }
            updates.setAutomatic(true)
            requireCheck(updates.automatic)
            // The harness denies network access. A second hint must not launch a parallel session.
            requireCheck(updates.checkAfterNotification())
            requireCheck(!updates.checkAfterNotification())
            updates.setAutomatic(false)
            requireCheck(!updates.automatic)
        }
        #else
        requireCheck(updates.source == .local && !updates.canCheck)
        #endif
        print("PASS  App updates (\(CommandLine.arguments[1]))")
    }
}
