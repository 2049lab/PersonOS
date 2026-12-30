import Darwin
import Foundation

/// Resolve from the running image, including when the helper is invoked via a symlink.
/// Standalone workers keep Helpers and Resources beside the binary.
enum NodeInstallation {
    static let executable: URL = {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        precondition(_NSGetExecutablePath(&path, &size) == 0)
        return URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
    }()

    static func root(for image: URL) -> URL {
        let directory = image.deletingLastPathComponent()
        let parent = directory.deletingLastPathComponent()
        if directory.lastPathComponent == "Helpers", parent.lastPathComponent == "Contents",
           parent.deletingLastPathComponent().pathExtension == "app" { return parent }
        return directory
    }

    static let root = root(for: executable)
    static let embedded = root != executable.deletingLastPathComponent()
    static var build: String? {
        guard embedded, let bundle = Bundle(url: root.deletingLastPathComponent()),
              bundle.bundleIdentifier == "com.personos.local" else { return nil }
        return bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
}
