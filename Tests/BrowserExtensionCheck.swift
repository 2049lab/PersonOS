import Foundation

@main
enum BrowserExtensionCheck {
    static func main() throws {
        let developmentID = "fmiijgjgdlcnhfclofbhpmamhhjegbdn"
        let storeID = "abcdefghijklmnopabcdefghijklmnop"
        let defaultOrigins = ["chrome-extension://\(developmentID)/"]
        let storeOrigins = defaultOrigins + ["chrome-extension://\(storeID)/"]
        let key = "PersonOSBrowserStoreID"
        for value: Any in ["", "*", " \(storeID)", "\(storeID)\n", String(storeID.dropLast()),
                            storeID.uppercased(), String(repeating: "q", count: 32), ["id": storeID]] {
            let invalid = BrowserExtension.Identity(info: [key: value])
            precondition(invalid.storePage == nil && invalid.origins == defaultOrigins)
        }
        let duplicate = BrowserExtension.Identity(info: [key: developmentID])
        precondition(duplicate.storePage != nil && duplicate.origins == defaultOrigins)
        let release = BrowserExtension.Identity(info: [key: storeID])
        precondition(release.origins == storeOrigins)
        precondition(release.storePage?.absoluteString == "https://chromewebstore.google.com/detail/\(storeID)")
        precondition(BrowserExtension.Identity.application.storePage == nil)
        precondition(BrowserExtension.Browser.dia.bundleIdentifier == "company.thebrowser.dia")
        precondition(BrowserExtension.Browser.chrome.bundleIdentifier == "com.google.Chrome")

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
        let storeInstaller = BrowserExtension(app: app, applicationSupport: support, identity: release)
        func expect(_ error: BrowserExtension.Failure, using target: BrowserExtension? = nil) throws {
            do {
                _ = try (target ?? installer).prepare(for: .dia)
                preconditionFailure("Unexpected registration")
            } catch let issue as BrowserExtension.Failure {
                precondition(issue == error)
            }
        }
        try Data("test helper".utf8).write(to: helper)
        try expect(.missingHelper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        try expect(.missingExtension)
        precondition(!fm.fileExists(atPath: support.path))

        try fm.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = CommandLine.arguments.dropFirst().first ?? ".build/PersonOS.app/Contents/Resources/Browser"
        try fm.copyItem(at: URL(fileURLWithPath: source), to: legacy)
        try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: legacy, to: bundled)
        let selected = try installer.prepare(for: .chrome)
        precondition(selected.folder?.path == bundled.path && selected.page.absoluteString == "chrome://extensions/")
        precondition(!fm.fileExists(atPath: dia.path))
        let expected: NSDictionary = [
            "name": "com.personos.local", "type": "stdio", "description": "PersonOS for Mac",
            "path": helper.path, "allowed_origins": defaultOrigins,
        ]
        let chromeJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: chrome)) as? NSDictionary
        precondition(chromeJSON == expected)

        // A script installation can use different JSON formatting. Preserve it byte for byte.
        try fm.removeItem(at: bundled)
        let prior = try JSONSerialization.data(withJSONObject: expected, options: [.prettyPrinted, .sortedKeys])
        try prior.write(to: chrome)
        let fallback = try installer.prepare(for: .chrome)
        let unchanged = try Data(contentsOf: chrome)
        precondition(fallback.folder?.path == legacy.path && unchanged == prior)

        // A signed store build can upgrade an exact previous dev-only registration in place.
        try fm.removeItem(at: legacy)
        let store = try storeInstaller.prepare(for: .chrome)
        precondition(store.page == release.storePage && store.folder == nil)
        let upgraded = try JSONSerialization.jsonObject(with: Data(contentsOf: chrome)) as? NSDictionary
        let releaseConfig = expected.mutableCopy() as! NSMutableDictionary
        releaseConfig["allowed_origins"] = storeOrigins
        precondition(upgraded == releaseConfig && !fm.fileExists(atPath: dia.path))
        _ = try storeInstaller.prepare(for: .dia)
        let diaJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: dia)) as? NSDictionary
        precondition(diaJSON == releaseConfig)

        try fm.removeItem(at: chrome)
        for key in ["path", "allowed_origins", "type", "unknown"] {
            let conflict = expected.mutableCopy() as! NSMutableDictionary
            if key == "allowed_origins" { conflict[key] = ["chrome-extension://other/"] }
            else { conflict[key] = "/other/helper" }
            let other = try JSONSerialization.data(withJSONObject: conflict)
            try other.write(to: dia)
            try expect(.conflict, using: storeInstaller)
            let protected = try Data(contentsOf: dia)
            precondition(other == protected && !fm.fileExists(atPath: chrome.path))
        }
        try Data("invalid".utf8).write(to: dia)
        try expect(.conflict, using: storeInstaller)
        try fm.removeItem(at: dia)
        let outside = root.appendingPathComponent("outside")
        try fm.createSymbolicLink(at: dia, withDestinationURL: outside)
        try expect(.conflict, using: storeInstaller)
        precondition(!fm.fileExists(atPath: chrome.path) && !fm.fileExists(atPath: outside.path))
        print("PASS  Browser choice, store and local routes, exact origins, upgrade and conflict protection")
    }
}
