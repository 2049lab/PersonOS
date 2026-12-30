import Foundation

@main
enum BrowserExtensionCheck {
    static func main() throws {
        typealias Browser = BrowserExtension.Browser
        let dev = "chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/"
        let store = "chrome-extension://kcfaekcoilogeijnbcdoimegpgaapcip/"
        precondition(BrowserExtension.origins == [dev, store])
        precondition(Browser.chrome.bundleIdentifier == "com.google.Chrome")
        precondition(Browser.dia.bundleIdentifier == "company.thebrowser.dia")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Test Apps/PersonOS.app")
        let helper = app.appendingPathComponent("Contents/Helpers/PersonOSBridge")
        let bundled = app.appendingPathComponent("Contents/Resources/Browser")
        let support = root.appendingPathComponent("Application Support")
        let legacy = support.appendingPathComponent("PersonOS/Browser")
        let chrome = support.appendingPathComponent("Google/Chrome/NativeMessagingHosts/com.personos.local.json")
        let dia = support.appendingPathComponent("Dia/User Data/NativeMessagingHosts/com.personos.local.json")
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let installer = BrowserExtension(app: app, applicationSupport: support)
        func expect(_ error: BrowserExtension.Failure, _ browser: Browser = .chrome,
                    using target: BrowserExtension? = nil) throws {
            do {
                _ = try (target ?? installer).prepare(for: browser, route: .preview)
                preconditionFailure("Unexpected registration")
            } catch let issue as BrowserExtension.Failure {
                precondition(issue == error)
            }
        }
        try Data("test helper".utf8).write(to: helper)
        try expect(.missingHelper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let moved = root.appendingPathComponent("AppTranslocation/PersonOS.app")
        try fm.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: app, to: moved)
        try expect(.installFirst, using: BrowserExtension(app: moved, applicationSupport: support))
        try expect(.missingExtension)
        let initial = try installer.registration(for: .chrome)
        precondition(initial == .missing && !fm.fileExists(atPath: support.path))

        // A store install does not require an unpacked folder or register the other browser.
        let page = try installer.prepare(for: .chrome, route: .store)
        precondition(page.page?.absoluteString == "https://chromewebstore.google.com/detail/kcfaekcoilogeijnbcdoimegpgaapcip")
        precondition(page.folder == nil && !fm.fileExists(atPath: dia.path))
        let expected: NSDictionary = [
            "name": "com.personos.local", "type": "stdio", "description": "PersonOS for Mac",
            "path": helper.path, "allowed_origins": [dev, store],
        ]
        func read(_ path: URL) throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! NSDictionary
        }
        let chromeJSON = try read(chrome)
        precondition(chromeJSON == expected)

        let source = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first
                         ?? ".build/PersonOS.app/Contents/Resources/Browser")
        try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: bundled)
        let selected = try installer.prepare(for: .dia, route: .preview)
        let diaJSON = try read(dia)
        precondition(selected.folder?.path == bundled.path && selected.page?.absoluteString == "chrome://extensions/")
        precondition(diaJSON == expected)
        precondition(Browser.dia.lastContact(in: root) == nil && Browser.chrome.lastContact(in: root) == nil)
        let began = Date()
        try Browser.dia.confirm(in: root)
        precondition(Browser.dia.lastContact(in: root, since: began) != nil && Browser.chrome.lastContact(in: root) == nil)
        precondition(Browser.dia.lastContact(in: root, since: began.addingTimeInterval(60)) == nil)

        // Only the exact same helper's old registration can be migrated.
        let old = expected.mutableCopy() as! NSMutableDictionary
        old["allowed_origins"] = [dev]
        try JSONSerialization.data(withJSONObject: old).write(to: chrome)
        let legacyState = try installer.registration(for: .chrome)
        precondition(legacyState == .legacy)
        let check = try installer.prepare(for: .chrome, route: .check)
        let upgraded = try read(chrome)
        precondition(check.folder == nil && check.page == nil && upgraded == expected)
        let prior = try JSONSerialization.data(withJSONObject: expected, options: [.prettyPrinted, .sortedKeys])
        try prior.write(to: chrome)
        _ = try installer.prepare(for: .chrome, route: .store)
        let unchanged = try Data(contentsOf: chrome)
        precondition(unchanged == prior)

        try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: bundled, to: legacy)
        // The development installer preserves the Hub public key in its unpacked copy.
        let oldManifest = legacy.appendingPathComponent("manifest.json")
        let developer = try read(oldManifest).mutableCopy() as! NSMutableDictionary
        developer["key"] = try read(URL(fileURLWithPath: "Hub/connectors/browser/manifest.json"))["key"]
        try JSONSerialization.data(withJSONObject: developer).write(to: oldManifest)
        let manifest = bundled.appendingPathComponent("manifest.json")
        let changed = try read(manifest).mutableCopy() as! NSMutableDictionary
        changed["key"] = Data("unknown".utf8).base64EncodedString()
        try JSONSerialization.data(withJSONObject: changed).write(to: manifest)
        let fallback = try installer.prepare(for: .chrome, route: .preview)
        precondition(fallback.folder?.path == legacy.path)
        try fm.removeItem(at: legacy.appendingPathComponent("i18n.mjs"))
        try expect(.missingExtension)

        for key in ["path", "allowed_origins", "extra"] {
            let conflict = expected.mutableCopy() as! NSMutableDictionary
            if key == "path" { conflict[key] = "/other/helper" }
            else if key == "allowed_origins" { conflict[key] = [dev, "chrome-extension://other/"] }
            else { conflict[key] = true }
            let other = try JSONSerialization.data(withJSONObject: conflict)
            try other.write(to: dia)
            try expect(.conflict, .dia)
            let protected = try Data(contentsOf: dia)
            precondition(other == protected)
            _ = try installer.prepare(for: .chrome, route: .check)
        }
        try Data("invalid".utf8).write(to: dia)
        try expect(.conflict, .dia)
        try fm.removeItem(at: dia)
        let outside = root.appendingPathComponent("outside")
        try fm.createSymbolicLink(at: dia, withDestinationURL: outside)
        try expect(.conflict, .dia)
        try fm.removeItem(at: dia.deletingLastPathComponent())
        try fm.createSymbolicLink(at: dia.deletingLastPathComponent(), withDestinationURL: outside)
        try expect(.conflict, .dia)
        precondition(!fm.fileExists(atPath: outside.path))
        try fm.removeItem(at: dia.deletingLastPathComponent())
        _ = try installer.prepare(for: .dia, route: .check)
        let repaired = try read(dia)
        precondition(repaired == expected)
        print("PASS  Store, preview, per-browser registration, confirmation, migration and conflict recovery")
    }
}
