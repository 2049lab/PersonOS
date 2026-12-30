import Foundation

/// Fixtures live under a temporary home chosen by Tests/browser-isolation.sh.
/// There is no installed-browser lookup, LaunchServices action or real library read.
@main enum BrowserIsolationCheck {
    static func main() throws {
        umask(0o077)
        let fm = FileManager.default
        guard Library.separateInstall, CommandLine.arguments.count == 3 else { exit(64) }
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let app = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
        let support = home.appendingPathComponent("Library/Application Support")
        let installer = BrowserExtension(app: app, applicationSupport: support)
        let package = try installer.package()
        let identity = package.identity
        guard let library = identity.library else { fatalError("Expected independent library") }
        precondition(identity.extensionID != BrowserIdentity.standardID)
        precondition(identity.host == "com.personos.library." + library.replacingOccurrences(of: "-", with: ""))
        precondition((try? BrowserIdentity(app: app, separate: false)) == nil)
        precondition((try? installer.prepare()) == nil)
        let chrome = support.appendingPathComponent("Google/Chrome/NativeMessagingHosts")
        let dia = support.appendingPathComponent("Dia/User Data/NativeMessagingHosts")
        try fm.createDirectory(at: chrome, withIntermediateDirectories: true)
        let regular = chrome.appendingPathComponent("com.personos.local.json")
        let other = Data("daily fixture untouched".utf8)
        try other.write(to: regular)
        _ = try installer.prepare(for: .chrome)
        let chromeFile = chrome.appendingPathComponent(identity.host + ".json")
        let first = try Data(contentsOf: chromeFile)
        let json = try JSONSerialization.jsonObject(with: first) as! [String: Any]
        precondition(json["allowed_origins"] as? [String] == [identity.origin])
        precondition(json["name"] as? String == identity.host)
        precondition(!fm.fileExists(atPath: dia.path))
        _ = try installer.prepare(for: .chrome)
        let repeated = try Data(contentsOf: chromeFile)
        let retained = try Data(contentsOf: regular)
        precondition(first == repeated && other == retained)
        try fm.createDirectory(at: dia, withIntermediateDirectories: true)
        let diaFile = dia.appendingPathComponent(identity.host + ".json")
        try other.write(to: diaFile)
        precondition((try? installer.prepare(for: .dia)) == nil)
        let untouched = try Data(contentsOf: diaFile)
        precondition(other == untouched)
        try fm.removeItem(at: diaFile)
        _ = try installer.prepare(for: .dia)
        precondition(fm.fileExists(atPath: diaFile.path))
        precondition(!fm.fileExists(atPath: dia.appendingPathComponent("com.personos.local.json").path))

        let root = support.appendingPathComponent("PersonOS Libraries").appendingPathComponent(library)
        precondition((try? identity.root(home: home)) == nil)
        for path in ["Media", ".kristal"] {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        }
        let invalid = root.appendingPathComponent("Attachments")
        try fm.createSymbolicLink(at: invalid, withDestinationURL: chrome)
        precondition((try? identity.root(home: home)) == nil)
        try fm.removeItem(at: invalid)
        try BrowserRoute.activate(identity, home: home)
        precondition(Library.database.path == root.appendingPathComponent("PersonOS.sqlite3").path)
        precondition(Library.kristal.path == root.appendingPathComponent(".kristal").path)
        let store = try Archive(browserOnly: true, loadOriginals: false)
        try store.setEnabled("browser", false)
        let enabled = try store.allowed("browser")
        precondition(!enabled)
        precondition(!fm.fileExists(atPath: support.appendingPathComponent("PersonOS").path))
        let time = Date()
        precondition(BrowserHandshake.recent(.chrome, under: root, origin: identity.origin) == nil)
        let ping = BrowserHandshake(browser: .chrome, pid: 9, origin: identity.origin,
                                    version: package.version, enabled: true, time: time)
        precondition(ping.connected(to: package.version, allowed: true))
        precondition(!ping.connected(to: package.version, allowed: false))
        precondition(!ping.connected(to: "old", allowed: true))
        try ping.save(under: root)
        precondition(BrowserHandshake.recent(.chrome, under: root, origin: identity.origin)?.version == package.version)
        precondition(BrowserHandshake.recent(.dia, under: root, origin: identity.origin) == nil)
        precondition(BrowserHandshake.recent(.chrome, under: root, origin: "other") == nil)
        precondition(BrowserHandshake.recent(.chrome, under: root, origin: identity.origin,
                                             now: time.addingTimeInterval(181)) == nil)
        print("PASS  per-browser registration, independent library, receipt origin and expiry")
    }
}
