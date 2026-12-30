import Foundation

/// Sparkle verifies the signed appcast, archive and code. Also enforce the public release contract.
enum AppUpdateChannel: String {
    case stable, preview

    var title: String { self == .stable ? String(localized: "正式版") : String(localized: "预览版") }
    var feed: String { "https://raw.githubusercontent.com/2049lab/PersonOS/main/updates/\(rawValue).xml" }

    func accepts(currentBuild: String, currentVersion: String, build: String, version: String,
                 channel: String?, download: URL) -> Bool {
        guard (channel ?? "stable") == rawValue,
              let installed = UInt64(currentBuild), let proposed = UInt64(build),
              proposed > installed, String(proposed) == build,
              let old = Self.components(currentVersion), let new = Self.components(version),
              !new.lexicographicallyPrecedes(old) else { return false }

        // Use the same versioned DMG names as Scripts/release.py. A preview cannot be a stable update.
        let tag = download.deletingLastPathComponent().lastPathComponent
        let release = String(tag.dropFirst())
        switch self {
        case .stable:
            guard release == version else { return false }
        case .preview:
            let parts = release.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, parts[0] == version,
                  parts[1].wholeMatch(of: #/(preview|beta|rc)\.[1-9][0-9]*/#) != nil else { return false }
        }
        let base = "https://github.com/2049lab/PersonOS/releases/download/v\(release)"
        return download.absoluteString == "\(base)/PersonOS-\(release)-arm64.dmg"
    }

    private static func components(_ version: String) -> [UInt64]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt64($0) }
        guard parts.count == 3, numbers.count == 3,
              numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }
}

enum AppUpdatePolicy {
    static func shouldCheck(automatic: Bool, busy: Bool, lastCheck: Date?, now: Date = Date()) -> Bool {
        guard automatic, !busy else { return false }
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed < 0 || elapsed >= 300
    }

    // Homebrew links each staged cask app back to the moved .app. Match this copy, not just a receipt.
    static func homebrewManages(_ app: URL, prefixes: [String]) -> Bool {
        let files = FileManager.default
        let bundle = app.resolvingSymlinksInPath().standardizedFileURL
        for prefix in prefixes where prefix.hasPrefix("/") {
            let cask = URL(fileURLWithPath: prefix).appendingPathComponent("Caskroom/personos")
            guard let versions = try? files.contentsOfDirectory(
                at: cask, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
            for version in versions {
                let installed = version.appendingPathComponent("PersonOS.app", isDirectory: true)
                if installed.resolvingSymlinksInPath().standardizedFileURL.path == bundle.path { return true }
            }
        }
        return false
    }
}
