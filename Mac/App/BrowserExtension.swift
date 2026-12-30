import Foundation

/// Loading and permissions stay in the browser. Preparation registers only the
/// explicitly selected native host. Legacy two-browser setup remains standard-only.
struct BrowserExtension: Sendable {
    let app: URL
    let applicationSupport: URL
    let separate: Bool

    init(app: URL, applicationSupport: URL, separate: Bool = Library.separateInstall) {
        self.app = app
        self.applicationSupport = applicationSupport
        self.separate = separate
    }

    enum Failure: LocalizedError {
        case installFirst, missingHelper, missingExtension, conflict, selection

        var errorDescription: String? {
            switch self {
            case .installFirst: return "请先将 PersonOS 拖到「应用程序」，再从那里打开。"
            case .missingHelper: return "找不到可运行的本机连接器，请重新安装 PersonOS。"
            case .missingExtension: return "浏览器扩展文件缺失或无效，请重新安装 PersonOS。"
            case .conflict: return "已有不同的本机连接器，未覆盖。请检查是否安装了另一份 PersonOS。"
            case .selection: return "请先选定一个浏览器。"
            }
        }
    }

    struct Package {
        let directory: URL
        let identity: BrowserIdentity
        let version: String
        let config: NSDictionary
    }

    func package() throws -> Package {
        let fm = FileManager.default
        let helper = app.appendingPathComponent("Contents/Helpers/PersonOSBridge")
        guard fm.isExecutableFile(atPath: helper.path),
              (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              helper.resolvingSymlinksInPath().path == helper.path else { throw Failure.missingHelper }
        guard !app.pathComponents.contains("AppTranslocation"),
              try app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true
        else { throw Failure.installFirst }
        guard let identity = try? BrowserIdentity(app: app, separate: separate) else { throw Failure.missingExtension }
        var directories = [app.appendingPathComponent("Contents/Resources/Browser")]
        if !separate { directories.append(applicationSupport.appendingPathComponent("PersonOS/Browser")) }
        let files = ["panel.html", "panel.css", "panel.js", "core.mjs", "native.mjs",
                     "extract.js", "worker.js", "watch.js", "article.js", "images.mjs",
                     "reader.js", "reader.css", "reader.html", "vendor/markdown-it.js", "vendor/defuddle.js"]
        for directory in directories {
            guard let version = identity.version(in: directory),
                  files.allSatisfy({ fm.isReadableFile(atPath: directory.appendingPathComponent($0).path) }) else { continue }
            let config: NSDictionary = [
                "name": identity.host, "description": "PersonOS for Mac",
                "type": "stdio", "path": helper.path, "allowed_origins": [identity.origin]
            ]
            return Package(directory: directory, identity: identity, version: version, config: config)
        }
        throw Failure.missingExtension
    }

    func registration(_ browser: ClipBrowser, package: Package) throws -> URL? {
        let fm = FileManager.default
        let host = applicationSupport.appendingPathComponent(browser.directory)
            .appendingPathComponent("NativeMessagingHosts").appendingPathComponent(package.identity.host + ".json")
        guard host.deletingLastPathComponent().resolvingSymlinksInPath().path == host.deletingLastPathComponent().path,
              (try? fm.destinationOfSymbolicLink(atPath: host.path)) == nil else { throw Failure.conflict }
        guard fm.fileExists(atPath: host.path) else { return host }
        guard (try? host.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let existing = try? Data(contentsOf: host),
              let actual = try? JSONSerialization.jsonObject(with: existing) as? NSDictionary,
              actual == package.config else { throw Failure.conflict }
        return nil
    }

    func prepare(for browser: ClipBrowser? = nil) throws -> URL {
        guard browser != nil || !separate else { throw Failure.selection }
        let package = try package()
        let data = try JSONSerialization.data(withJSONObject: package.config, options: [.sortedKeys])
        let targets = browser.map { [$0] } ?? ClipBrowser.allCases
        let pending = try targets.compactMap { try registration($0, package: package) }
        for host in pending {
            let folder = host.deletingLastPathComponent()
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temporary = folder.appendingPathComponent(".personos.\(UUID().uuidString).tmp")
            try data.write(to: temporary, options: .withoutOverwriting)
            defer { try? fm.removeItem(at: temporary) }
            try fm.linkItem(at: temporary, to: host)
        }
        return package.directory
    }
}
