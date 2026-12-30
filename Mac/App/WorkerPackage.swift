import CryptoKit
import Foundation

struct HubRuntime: Codable, Hashable, Sendable {
    let type: String
    let extensions: [String]?
    let files: [String: String]?
}

struct HubPackage: Codable, Hashable, Sendable, Identifiable {
    let id, name, version: String
    let platforms, permissions, sources, collection, capabilities: [String]
    let runtime: HubRuntime?
}

private struct HubReceipt: Decodable {
    let digest: String
    let package: HubPackage
}

/// Stable account directory and wire names remain valid for existing archives.
/// Only a verified package can provide an optional connector to a new installation.
enum WorkerSource: String, CaseIterable, Sendable {
    case wechat = "WeChat"
    case hi = "Hi"
    case redoc = "REDoc"

    var timelineLabel: String { self == .wechat ? "微信" : rawValue }
    var isChat: Bool { self != .redoc }
    var connectionID: String { rawValue.lowercased() }
    var packageID: String { self == .wechat ? "weflow" : connectionID }
    var requiresInstallation: Bool { self != .wechat }

    init?(packageID: String) {
        guard let source = Self.allCases.first(where: { $0.packageID == packageID }) else { return nil }
        self = source
    }

    static let labels = Dictionary(uniqueKeysWithValues: allCases.map { ($0.connectionID, $0.rawValue) })

    private func receiptURL(in root: URL) -> URL {
        root.appendingPathComponent("installed/\(packageID).json")
    }

    func hasReceipt(in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: receiptURL(in: root).path)
    }

    private func read(_ file: URL) -> Data? {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 1_048_576 else {
            return nil
        }
        return try? Data(contentsOf: file)
    }

    /// The manifest provides digests. The host alone chooses the launch path.
    func installedWorker(in root: URL, resources: URL) -> URL? {
        let id = packageID
        let main = connectionID + "_sync.py"
        let paths = requiresInstallation
            ? ["connectors/\(id)/\(main)", "shared/sync_catalog.py"]
            : ["connectors/weflow/worker/wechat_sync.py", "connectors/weflow/worker/wechat_reader.py"]
        let names = Set(paths.map { URL(fileURLWithPath: $0).lastPathComponent } +
                        (requiresInstallation ? ["sync_defaults.json"] : []))
        guard let data = read(receiptURL(in: root)),
              let receipt = try? JSONDecoder().decode(HubReceipt.self, from: data),
              receipt.package.id == id, receipt.package.runtime?.type == "python-worker-v1",
              let files = receipt.package.runtime?.files, Set(files.keys) == Set(paths),
              receipt.digest.count == 64, receipt.digest.allSatisfy(\.isHexDigit) else { return nil }
        let folder = root.appendingPathComponent("packages/\(id)/\(receipt.digest)")
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              Set(contents) == names else { return nil }
        for name in names {
            guard let bytes = read(folder.appendingPathComponent(name)) else { return nil }
            if name == "sync_defaults.json" {
                guard bytes == (try? Data(contentsOf: resources.appendingPathComponent(name))) else {
                    return nil
                }
            } else {
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                guard files.contains(where: { $0.key.hasSuffix("/" + name) && $0.value == digest }) else { return nil }
            }
        }
        return folder.appendingPathComponent(main)
    }
}
