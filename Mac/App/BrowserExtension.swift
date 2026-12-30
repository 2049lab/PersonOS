import CryptoKit
import Foundation

/// An explicit user action registers the local bridge. The browser still owns extension loading and permissions.
struct BrowserExtension: Sendable {
    let app: URL
    let applicationSupport: URL
    let identity: Identity

    init(app: URL, applicationSupport: URL, identity: Identity = .application) {
        self.app = app
        self.applicationSupport = applicationSupport
        self.identity = identity
    }

    enum Browser: String, CaseIterable, Sendable {
        case dia = "Dia", chrome = "Chrome"

        var bundleIdentifier: String {
            switch self {
            case .dia: "company.thebrowser.dia"
            case .chrome: "com.google.Chrome"
            }
        }

        var profileDirectory: String {
            switch self {
            case .dia: "Dia/User Data"
            case .chrome: "Google/Chrome"
            }
        }
    }

    /// The app reads its signed Info.plist. The standalone bridge must only read its own
    /// executable's embedded plist, never a loose Resources/Info.plist beside the binary.
    struct Identity: Sendable {
        static let bundledID = "fmiijgjgdlcnhfclofbhpmamhhjegbdn"
        static let bundledOrigin = "chrome-extension://\(bundledID)/"
        static let application = Identity(info: Bundle.main.infoDictionary)
        static let bridge = Identity(info: Bundle.main.executableURL.flatMap {
            CFBundleCopyInfoDictionaryForURL($0 as CFURL) as? [String: Any]
        })

        let storePage: URL?
        let origins: [String]

        init(info: [String: Any]?) {
            guard let id = info?["PersonOSBrowserStoreID"] as? String,
                  id.utf8.count == 32, id.utf8.allSatisfy({ (97...112).contains($0) }) else {
                storePage = nil
                origins = [Self.bundledOrigin]
                return
            }
            storePage = URL(string: "https://chromewebstore.google.com/detail/\(id)")
            origins = [Self.bundledOrigin] + (id == Self.bundledID ? [] : ["chrome-extension://\(id)/"])
        }
    }

    struct Destination: Sendable {
        let page: URL
        let folder: URL?
    }

    enum Failure: LocalizedError {
        case installFirst, missingHelper, missingExtension, conflict

        var errorDescription: String? {
            switch self {
            case .installFirst: return "请先将 PersonOS 拖到「应用程序」，再从那里打开。"
            case .missingHelper: return "找不到可运行的本机连接器，请重新安装 PersonOS。"
            case .missingExtension: return "浏览器扩展文件缺失或无效，请重新安装 PersonOS。"
            case .conflict: return "已有不同的本机连接器，未覆盖。请检查是否安装了另一份 PersonOS。"
            }
        }
    }

    private func validExtension(_ directory: URL) -> Bool {
        let files = ["panel.html", "panel.css", "panel.js", "core.mjs", "native.mjs",
                     "extract.js", "worker.js", "watch.js", "article.js", "images.mjs",
                     "reader.js", "reader.css", "reader.html", "vendor/markdown-it.js", "vendor/defuddle.js"]
        guard files.allSatisfy({ FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path) }),
              let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              manifest["manifest_version"] as? Int == 3, let key = manifest["key"] as? String,
              let bytes = Data(base64Encoded: key) else { return false }
        // Chromium uses the first 128 bits of the public key hash, encoded with the letters a…p.
        let id = SHA256.hash(data: bytes).prefix(16).flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }
        return String(decoding: id, as: UTF8.self) == Identity.bundledID
    }

    func prepare(for browser: Browser) throws -> Destination {
        let fm = FileManager.default
        let helper = app.appendingPathComponent("Contents/Helpers/PersonOSBridge")
        guard fm.isExecutableFile(atPath: helper.path),
              (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw Failure.missingHelper }
        guard !app.pathComponents.contains("AppTranslocation"),
              try app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true
        else { throw Failure.installFirst }
        let destination: Destination
        if let page = identity.storePage {
            destination = Destination(page: page, folder: nil)
        } else {
            let directories = [app.appendingPathComponent("Contents/Resources/Browser"),
                               applicationSupport.appendingPathComponent("PersonOS/Browser")]
            guard let directory = directories.first(where: validExtension) else { throw Failure.missingExtension }
            destination = Destination(page: URL(string: "chrome://extensions/")!, folder: directory)
        }
        let host = applicationSupport.appendingPathComponent(
            "\(browser.profileDirectory)/NativeMessagingHosts/com.personos.local.json")
        try register(helper: helper, at: host)
        return destination
    }

    private func register(helper: URL, at host: URL) throws {
        let fm = FileManager.default
        func config(_ origins: [String]) -> NSDictionary {
            ["name": "com.personos.local", "description": "PersonOS for Mac",
             "type": "stdio", "path": helper.path, "allowed_origins": origins]
        }
        let expected = config(identity.origins)
        if (try? fm.destinationOfSymbolicLink(atPath: host.path)) != nil { throw Failure.conflict }
        if fm.fileExists(atPath: host.path) {
            guard (try? host.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let existing = try? Data(contentsOf: host),
                  let actual = try? JSONSerialization.jsonObject(with: existing) as? NSDictionary
            else { throw Failure.conflict }
            if actual == expected { return }
            // Only upgrade our exact pre-store registration for the same installed helper.
            guard actual == config([Identity.bundledOrigin]) else { throw Failure.conflict }
            try JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys]).write(to: host, options: .atomic)
            return
        }
        let folder = host.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Publish the complete file without replacing a host that appeared during preparation.
        let temporary = folder.appendingPathComponent(".personos.\(UUID().uuidString).tmp")
        let data = try JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys])
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: temporary) }
        try fm.linkItem(at: temporary, to: host)
    }
}
