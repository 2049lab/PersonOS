import AppKit
#if PERSONOS_SPARKLE
import Sparkle
#endif

@main enum AppUpdateTests {
    @MainActor static func main() throws {
        func accepts(_ installed: AppUpdateChannel, _ item: String?, _ release: String,
                     version: String = "0.3.0", build: String = "25", url: String? = nil) -> Bool {
            let base = "https://github.com/2049lab/PersonOS/releases/download/v\(release)"
            return installed.accepts(currentBuild: "24", currentVersion: "0.2.0", build: build, version: version,
                channel: item, download: URL(string: url ?? "\(base)/PersonOS-\(release)-arm64.dmg")!)
        }
        precondition(accepts(.stable, nil, "0.3.0"))
        precondition(accepts(.stable, "stable", "0.10.0", version: "0.10.0"))
        precondition(accepts(.preview, "preview", "0.2.0-preview.5", version: "0.2.0"))
        precondition(accepts(.preview, "preview", "0.3.0-beta.1"))
        precondition(accepts(.preview, "preview", "0.3.0-rc.2"))
        precondition(!accepts(.preview, nil, "0.3.0-rc.2"))
        precondition(!accepts(.preview, "preview", "0.3.0"))
        precondition(!accepts(.stable, "preview", "0.3.0"))
        precondition(!accepts(.stable, nil, "0.3.0-beta.1"))
        precondition(!accepts(.stable, nil, "0.2.1"))
        precondition(!accepts(.stable, nil, "0.1.9", version: "0.1.9"))
        for invalid in ["24", "23", "01", "+30", "26.0", "-5", "18446744073709551616"] {
            precondition(!accepts(.stable, nil, "0.3.0", build: invalid))
        }
        for invalid in ["", "a.b.c", "1.0", "1..0", "1.0.0a", "1.0.0.0"] {
            precondition(!accepts(.stable, nil, invalid, version: invalid))
        }
        let path = "/2049lab/PersonOS/releases/download/v0.3.0/PersonOS-0.3.0-arm64.dmg"
        for invalid in ["http://github.com" + path, "https://example.invalid" + path,
                        "https://github.com" + path + "?new=1", "https://github.com" + path + ".pkg"] {
            precondition(!accepts(.stable, nil, "0.3.0", url: invalid))
        }
        let now = Date()
        precondition(AppUpdatePolicy.shouldCheck(automatic: true, busy: false, lastCheck: nil))
        precondition(!AppUpdatePolicy.shouldCheck(automatic: false, busy: false, lastCheck: nil))
        precondition(!AppUpdatePolicy.shouldCheck(automatic: true, busy: true, lastCheck: nil))
        precondition(!AppUpdatePolicy.shouldCheck(automatic: true, busy: false, lastCheck: now, now: now + 299))
        precondition(AppUpdatePolicy.shouldCheck(automatic: true, busy: false, lastCheck: now, now: now + 300))

        let app = Bundle.main.bundleURL
        let prefix = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOMEBREW_PREFIX"]!)
        let other = prefix.appendingPathComponent("Other copy.app")
        let files = FileManager.default
        let link = prefix.appendingPathComponent("Caskroom/personos/0.2.0-preview.5/PersonOS.app")
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        precondition(!AppUpdatePolicy.homebrewManages(app, prefixes: [prefix.path]))
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: app)
        precondition(AppUpdatePolicy.homebrewManages(app, prefixes: [prefix.path]))
        if CommandLine.arguments[1] != "brew" { try files.removeItem(at: link) }

        let updates = AppUpdates.shared
        updates.start()
        updates.start()
        precondition(!updates.checkAfterNotification())
        updates.didWake()
        precondition(!updates.automatic)
        let menu = NSMenu()
        updates.addCheckItem(to: menu)
        if updates.source == .local {
            precondition(menu.items.isEmpty)
        } else {
            precondition(menu.items.count == 1 && menu.items[0].target === updates)
            precondition(menu.items[0].action == #selector(AppUpdates.checkForUpdates))
            precondition(updates.validateMenuItem(menu.items[0]))
        }
        #if PERSONOS_SPARKLE
        switch CommandLine.arguments[1] {
        case "brew":
            precondition(updates.source == .homebrew && !updates.canCheck)
        case "invalid":
            precondition(updates.source == .unavailable && !updates.canCheck)
        case "isolated":
            precondition(updates.source == .local && !updates.canCheck)
        default:
            let channel = AppUpdateChannel(rawValue: CommandLine.arguments[1])!
            precondition(updates.source == .direct(channel) && updates.canCheck)
            let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
            let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: updates)
            precondition(updates.feedURLString(for: updater) == channel.feed)
            precondition(updates.allowedChannels(for: updater) == [channel.rawValue])
            precondition(!updater.allowsAutomaticUpdates && !updater.automaticallyDownloadsUpdates)
            precondition(updater.updateCheckInterval == 3600)
            do {
                try updates.updater(updater, shouldProceedWithUpdate: .empty(), updateCheck: .updates)
                preconditionFailure("An unsigned item passed the updater delegate.")
            } catch { precondition((error as NSError).domain == "com.personos.local.updates") }
            updates.setAutomatic(true)
            precondition(updates.automatic)
            // The harness denies network access. A second hint must not launch a parallel session.
            precondition(updates.checkAfterNotification())
            precondition(!updates.checkAfterNotification())
            updates.setAutomatic(false)
            precondition(!updates.automatic)
        }
        #else
        precondition(updates.source == .local && !updates.canCheck)
        #endif
        print("PASS  App updates (\(CommandLine.arguments[1]))")
    }
}
