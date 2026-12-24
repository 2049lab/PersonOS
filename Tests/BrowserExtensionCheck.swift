import Foundation

@main
enum BrowserExtensionCheck {
    static func main() throws {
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
        func expect(_ error: BrowserExtension.Failure) throws {
            do {
                _ = try installer.prepare()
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
        try fm.copyItem(at: URL(fileURLWithPath: "Browser"), to: legacy)
        try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: legacy, to: bundled)
        let selected = try installer.prepare()
        precondition(selected.path == bundled.path)
        let config = try Data(contentsOf: chrome)
        let expected: NSDictionary = [
            "name": "com.personos.local", "type": "stdio", "description": "PersonOS for Mac",
            "path": helper.path, "allowed_origins": ["chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/"],
        ]
        let chromeJSON = try JSONSerialization.jsonObject(with: config) as? NSDictionary
        let diaJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: dia)) as? NSDictionary
        precondition(chromeJSON == expected && diaJSON == expected)

        // A script installation can use different JSON formatting. Preserve it byte for byte.
        try fm.removeItem(at: bundled)
        let prior = try JSONSerialization.data(withJSONObject: expected, options: [.prettyPrinted, .sortedKeys])
        try prior.write(to: chrome)
        let fallback = try installer.prepare()
        let unchanged = try Data(contentsOf: chrome)
        precondition(fallback.path == legacy.path && unchanged == prior)

        try fm.removeItem(at: chrome)
        for key in ["path", "allowed_origins"] {
            let conflict = expected.mutableCopy() as! NSMutableDictionary
            if key == "path" { conflict[key] = "/other/helper" }
            else { conflict[key] = ["chrome-extension://other/"] }
            let other = try JSONSerialization.data(withJSONObject: conflict)
            try other.write(to: dia)
            try expect(.conflict)
            let protected = try Data(contentsOf: dia)
            precondition(other == protected && !fm.fileExists(atPath: chrome.path))
        }
        try Data("invalid".utf8).write(to: dia)
        try expect(.conflict)
        try fm.removeItem(at: dia)
        let outside = root.appendingPathComponent("outside")
        try fm.createSymbolicLink(at: dia, withDestinationURL: outside)
        try expect(.conflict)
        precondition(!fm.fileExists(atPath: chrome.path) && !fm.fileExists(atPath: outside.path))
        print("PASS  Browser extension selection, restricted hosts, idempotence and conflict protection")
    }
}
