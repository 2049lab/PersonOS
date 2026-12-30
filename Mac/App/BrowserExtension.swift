import CryptoKit
import Foundation

/// Shared by the Mac app, installer and native host. Never derive trust from a browser
/// profile, environment variable or loose plist next to the executable.
struct BrowserExtension: Sendable {
    let app: URL
    let applicationSupport: URL
    static let storeID = "kcfaekcoilogeijnbcdoimegpgaapcip"
    static let developmentID = "fmiijgjgdlcnhfclofbhpmamhhjegbdn"
    static let origins = [developmentID, storeID].map { "chrome-extension://\($0)/" }
    static let storePage = URL(string: "https://chromewebstore.google.com/detail/\(storeID)")!
    static let extensionsPage = URL(string: "chrome://extensions/")!

    enum Browser: String, CaseIterable, Sendable {
        case chrome = "Chrome", dia = "Dia"

        var bundleIdentifier: String {
            switch self {
            case .chrome: "com.google.Chrome"
            case .dia: "company.thebrowser.dia"
            }
        }

        var profileDirectory: String {
            switch self {
            case .chrome: "Google/Chrome"
            case .dia: "Dia/User Data"
            }
        }

        // A successful ping is evidence of a past connection, never a permanent "installed" flag.
        // Only the timestamp of an empty file persists. No tab, profile or clip metadata.
        private func receipt(in support: URL) -> URL {
            support.appendingPathComponent("browser-\(rawValue).ping")
        }

        func confirm(in support: URL) throws {
            try Data().write(to: receipt(in: support), options: .atomic)
        }

        func lastContact(in support: URL, since: Date = .distantPast) -> Date? {
            let url = receipt(in: support)
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  info.isRegularFile == true, let date = info.contentModificationDate,
                  date >= since, date <= Date() else { return nil }
            return date
        }
    }

    enum Route { case store, preview, check }
    struct Destination: Sendable {
        let page: URL?
        let folder: URL?
    }

    enum Failure: LocalizedError {
        case installFirst, missingHelper, missingExtension, conflict

        var errorDescription: String? {
            switch self {
            case .installFirst: return String(localized: "请先将 PersonOS 拖到「应用程序」，再从那里打开。")
            case .missingHelper: return String(localized: "找不到可运行的本机连接器，请重新安装 PersonOS。")
            case .missingExtension: return String(localized: "预览版文件缺失或无效，请从商店安装扩展或重新安装 PersonOS。")
            case .conflict: return String(localized: "已有不同的本机连接器，未覆盖。请检查是否有另一份 PersonOS，优先在原位置更新。")
            }
        }
    }

    private func validExtension(_ directory: URL) -> Bool {
        let files = ["panel.html", "panel.css", "panel.js", "core.mjs", "native.mjs",
                     "extract.js", "worker.js", "watch.js", "article.js", "images.mjs",
                     "reader.js", "reader.css", "reader.html", "vendor/markdown-it.js", "vendor/defuddle.js",
                     "i18n.mjs", "_locales/en/messages.json", "_locales/zh_CN/messages.json"]
        guard files.allSatisfy({ FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path) }),
              let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              manifest["manifest_version"] as? Int == 3, manifest["optional_permissions"] as? [String] == ["bookmarks"],
              let key = manifest["key"] as? String, let bytes = Data(base64Encoded: key) else { return false }
        // Chromium uses the first 128 bits of the public key hash, encoded with the letters a…p.
        let id = SHA256.hash(data: bytes).prefix(16).flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }
        return [Self.storeID, Self.developmentID].contains(String(decoding: id, as: UTF8.self))
    }

    private var helper: URL { app.appendingPathComponent("Contents/Helpers/PersonOSBridge") }

    func host(for browser: Browser) -> URL {
        applicationSupport.appendingPathComponent(
            "\(browser.profileDirectory)/NativeMessagingHosts/com.personos.local.json")
    }

    enum Registration { case missing, legacy, current }

    private func config(_ origins: [String]) -> NSDictionary {
        ["name": "com.personos.local", "description": "PersonOS for Mac",
         "type": "stdio", "path": helper.path, "allowed_origins": origins]
    }

    func registration(for browser: Browser) throws -> Registration {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: helper.path),
              (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw Failure.missingHelper }
        guard !app.pathComponents.contains("AppTranslocation"),
              try app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true
        else { throw Failure.installFirst }

        let url = host(for: browser)
        var component = url
        for _ in 0..<4 { // Manifest, NativeMessagingHosts and the two browser-specific folders.
            if (try? fm.destinationOfSymbolicLink(atPath: component.path)) != nil { throw Failure.conflict }
            component.deleteLastPathComponent()
        }
        guard fm.fileExists(atPath: url.path) else { return .missing }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: url),
              let actual = try? JSONSerialization.jsonObject(with: data) as? NSDictionary
        else { throw Failure.conflict }
        if actual == config(Self.origins) { return .current }
        // Only migrate the exact developer registration for this same helper.
        if actual == config([Self.origins[0]]) { return .legacy }
        throw Failure.conflict
    }

    /// Called only on explicit user action. Loading and permissions remain browser decisions.
    func prepare(for browser: Browser, route: Route) throws -> Destination {
        let registration = try registration(for: browser)
        let destination: Destination
        switch route {
        case .check: destination = Destination(page: nil, folder: nil)
        case .store: destination = Destination(page: Self.storePage, folder: nil)
        case .preview:
            let paths = [app.appendingPathComponent("Contents/Resources/Browser"),
                         applicationSupport.appendingPathComponent("PersonOS/Browser")]
            guard let directory = paths.first(where: validExtension) else { throw Failure.missingExtension }
            destination = Destination(page: Self.extensionsPage, folder: directory)
        }
        if registration == .current { return destination }

        let fm = FileManager.default
        let host = host(for: browser)
        let data = try JSONSerialization.data(withJSONObject: config(Self.origins), options: [.sortedKeys])
        if registration == .legacy {
            try data.write(to: host, options: .atomic)
        } else {
            let folder = host.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Publish the complete file without replacing a host that appeared during preparation.
            let temporary = folder.appendingPathComponent(".personos.\(UUID().uuidString).tmp")
            try data.write(to: temporary, options: .withoutOverwriting)
            defer { try? fm.removeItem(at: temporary) }
            try fm.linkItem(at: temporary, to: host)
        }
        return destination
    }
}
