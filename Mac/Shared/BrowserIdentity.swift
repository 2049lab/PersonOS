import CryptoKit
import Darwin
import Foundation

enum ClipBrowser: String, CaseIterable, Codable, Sendable {
    case chrome, dia

    var title: String { self == .chrome ? "Chrome" : "Dia" }
    var directory: String { self == .chrome ? "Google/Chrome" : "Dia/User Data" }
    var bundle: String { self == .chrome ? "com.google.Chrome" : "company.thebrowser.dia" }
}

/// The helper runs outside the application bundle. Always resolve the installation
/// from the helper's enclosing app, never from argv[0] or an inherited data path.
struct BrowserIdentity: Sendable {
    static let standardID = "fmiijgjgdlcnhfclofbhpmamhhjegbdn"
    let library: String?
    let extensionID: String
    let host: String
    var origin: String { "chrome-extension://\(extensionID)/" }
    var notification: Notification.Name { .init((library.map { "com.personos.library." + $0 } ?? host) + ".didChange") }
    enum Error: Swift.Error { case invalid }

    init(app: URL, separate: Bool) throws {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let info = (try? Data(contentsOf: plist)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        let prefix = "com.personos.library."
        let name = info?["CFBundleIdentifier"] as? String
        if separate {
            guard let name, name.hasPrefix(prefix),
                  let uuid = UUID(uuidString: String(name.dropFirst(prefix.count)))?.uuidString.lowercased(),
                  name == prefix + uuid, plist.resolvingSymlinksInPath().path == plist.path,
                  let identifier = info?["PersonOSBrowserExtensionID"] as? String,
                  identifier != Self.standardID, identifier.utf8.count == 32,
                  identifier.utf8.allSatisfy({ (97...112).contains($0) }) else { throw Error.invalid }
            library = uuid
            extensionID = identifier
            host = prefix + uuid.replacingOccurrences(of: "-", with: "")
        } else {
            guard name?.hasPrefix(prefix) != true, info?["PersonOSBrowserExtensionID"] == nil else { throw Error.invalid }
            library = nil
            extensionID = Self.standardID
            host = "com.personos.local"
        }
    }

    static func identifier(key: String) -> String? {
        guard let bytes = Data(base64Encoded: key), !bytes.isEmpty else { return nil }
        let id = SHA256.hash(data: bytes).prefix(16).flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }
        return String(decoding: id, as: UTF8.self)
    }

    func version(in directory: URL) -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              manifest["manifest_version"] as? Int == 3, let key = manifest["key"] as? String,
              Self.identifier(key: key) == extensionID,
              let version = manifest["version"] as? String, !version.isEmpty else { return nil }
        if library != nil {
            guard let native = try? String(contentsOf: directory.appendingPathComponent("native.mjs"), encoding: .utf8),
                  native.contains("const host = '\(host)';") else { return nil }
        }
        return version
    }

    /// The desktop creates the library. The helper is never its creator.
    func root(home: URL) throws -> URL {
        guard let library else { throw Error.invalid }
        let base = home.appendingPathComponent("Library/Application Support/PersonOS Libraries")
        let root = base.appendingPathComponent(library)
        for path in [base, root, root.appendingPathComponent(".kristal"), root.appendingPathComponent("Media")] {
            var info = stat()
            guard path.resolvingSymlinksInPath().path == path.path,
                  lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o077 == 0, info.st_uid == getuid() else { throw Error.invalid }
        }
        let databases = ["PersonOS.sqlite3", ".kristal/kristal.db"]
        let files = databases.flatMap { name in ["", "-journal", "-shm", "-wal"].map { name + $0 } }
        for name in files + ["Attachments"] {
            let file = root.appendingPathComponent(name)
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil,
                  file.resolvingSymlinksInPath().path == file.path else { throw Error.invalid }
        }
        return root
    }
}

/// A short-lived local receipt for a successful browser-originated ping.
/// No page, profile, history or browsing data is included.
struct BrowserHandshake: Codable, Sendable {
    let browser: ClipBrowser
    let pid: Int32
    let origin, version: String
    let enabled: Bool
    let time: Date

    static func path(_ browser: ClipBrowser, under root: URL) -> URL {
        root.appendingPathComponent("browser-" + browser.rawValue + "-ping.json")
    }

    func connected(to expected: String, allowed: Bool) -> Bool {
        enabled && allowed && !version.isEmpty && version == expected
    }

    func save(under root: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.path(browser, under: root), options: .atomic)
    }

    static func recent(_ browser: ClipBrowser, under root: URL, origin: String, now: Date = Date()) -> Self? {
        let url = path(browser, under: root)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size < 2048,
              let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(Self.self, from: data),
              value.browser == browser, value.origin == origin, (0...180).contains(now.timeIntervalSince(value.time))
        else { return nil }
        return value
    }
}
