import CryptoKit
import Foundation

/// An explicit user action registers the local bridge. The browser still owns extension loading and permissions.
struct BrowserExtension: Sendable {
    let app: URL
    let applicationSupport: URL
    private static let identifier = "fmiijgjgdlcnhfclofbhpmamhhjegbdn"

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
        return String(decoding: id, as: UTF8.self) == Self.identifier
    }

    func prepare() throws -> URL {
        let fm = FileManager.default
        let helper = app.appendingPathComponent("Contents/Helpers/PersonOSBridge")
        guard fm.isExecutableFile(atPath: helper.path),
              (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw Failure.missingHelper }
        guard !app.pathComponents.contains("AppTranslocation"),
              try app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true
        else { throw Failure.installFirst }
        let directories = [app.appendingPathComponent("Contents/Resources/Browser"),
                           applicationSupport.appendingPathComponent("PersonOS/Browser")]
        guard let directory = directories.first(where: validExtension) else { throw Failure.missingExtension }
        let config: NSDictionary = [
            "name": "com.personos.local", "description": "PersonOS for Mac",
            "type": "stdio", "path": helper.path,
            "allowed_origins": ["chrome-extension://\(Self.identifier)/"],
        ]
        let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        var pending = [URL]()
        // Inspect both destinations before writing either one. Never rewrite an existing manifest.
        for browser in ["Google/Chrome", "Dia/User Data"] {
            let host = applicationSupport.appendingPathComponent("\(browser)/NativeMessagingHosts/com.personos.local.json")
            if (try? fm.destinationOfSymbolicLink(atPath: host.path)) != nil { throw Failure.conflict }
            guard fm.fileExists(atPath: host.path) else {
                pending.append(host)
                continue
            }
            guard (try? host.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let existing = try? Data(contentsOf: host),
                  let actual = try? JSONSerialization.jsonObject(with: existing) as? NSDictionary,
                  actual == config else { throw Failure.conflict }
        }
        for host in pending {
            let folder = host.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Publish the complete file without replacing a host that appeared during preparation.
            let temporary = folder.appendingPathComponent(".personos.\(UUID().uuidString).tmp")
            try data.write(to: temporary, options: .withoutOverwriting)
            defer { try? fm.removeItem(at: temporary) }
            try fm.linkItem(at: temporary, to: host)
        }
        return directory
    }
}
