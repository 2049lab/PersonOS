import Foundation
import Darwin

/// Scope modules are verified together with collect.py. Never infer a grant from a display name.
enum SnapshotScope: String, CaseIterable {
    case standard, directory, local, session, account

    init(_ files: [String: String]) {
        let names = Set(files.keys.map { ($0 as NSString).lastPathComponent })
        self = Self.allCases.first { $0 != .standard && names.contains($0.rawValue + "_scope.py") } ?? .standard
    }
}

extension HubEntry {
    var scope: SnapshotScope { snapshotProfile ? SnapshotScope(package.runtime?.files ?? [:]) : .standard }
    var snapshotUsesDirectory: Bool { scope == .directory }
    var supportsGitLabInstance: Bool {
        package.id == "gitlab" && snapshotProfile &&
            package.runtime?.files?["connectors/gitlab/gitlab_instance.py"] != nil
    }
    var supportsAgentHook: Bool {
        snapshotUsesDirectory && ["cursor", "trae"].contains(package.id) &&
            package.runtime?.files?.keys.contains { $0.hasSuffix("/setup_hook.py") } == true
    }
    var checkInterval: Int {
        if package.id == "zhihu" { return 86400 }
        return snapshotUsesFile || snapshotUsesDirectory ? 60 : 900
    }
}

/// Changing servers requires a new connection. Never send a self-hosted token to an older worker.
enum GitLabServer {
    static func normalized(_ raw: String) throws -> String {
        if raw.isEmpty { return "https://gitlab.com" }
        let error = LocalFailure(String(localized: "请填写 GitLab 的 HTTPS 实例地址，不含账号、查询参数或 /api/v4。"))
        guard raw.utf8.count <= 512, raw.utf8.allSatisfy({ (33...126).contains($0) }),
              raw.lowercased().hasPrefix("https://") else { throw error }
        var parts = raw.dropFirst(8).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let authority = parts.removeFirst().lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(authority.count), let host = authority.first, !host.isEmpty, host.count <= 253 else { throw error }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }) else { throw error }
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) ||
            ($0.hasPrefix("0x") && $0.count > 2 && $0.dropFirst(2).allSatisfy(\.isHexDigit)) }) {
            var address = in_addr()
            guard inet_pton(AF_INET, String(host), &address) == 1 else { throw error }
        }
        var origin = "https://" + host
        if authority.count == 2 {
            let port = authority[1]
            guard port.first != "0", port.allSatisfy(\.isNumber), UInt16(port) != nil else { throw error }
            if port != "443" { origin += ":" + port }
        }
        if parts.last == "" { parts.removeLast() }
        guard parts.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".." &&
                part.allSatisfy { $0.isLetter || $0.isNumber || "._~-".contains($0) }
        }) else { throw error }
        let result = ([String(origin)] + parts).joined(separator: "/")
        guard !result.lowercased().hasSuffix("/api/v4") else { throw error }
        return result
    }
}

/// Keep the instance address separate from its optional non-secret scope in the UI.
enum InstanceGrant {
    static let serverOnly: Set<String> = ["memos", "audiobookshelf"]
    static let supported = serverOnly.union(["linkding", "home-assistant"])

    static func account(_ slug: String, base: String, scope: String) -> String? {
        guard !base.isEmpty, let address = try? GitLabServer.normalized(base) else { return nil }
        if serverOnly.contains(slug) { return scope.isEmpty ? address : nil }
        if slug == "linkding", scope.range(of: "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$", options: .regularExpression) == nil {
            return nil
        }
        let parts = scope.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let limit = slug == "home-assistant" ? 8 : 1
        guard ["home-assistant", "linkding"].contains(slug), parts.count <= limit,
              Set(parts).count == parts.count, scope.utf8.count <= 1024,
              parts.allSatisfy({ $0.range(of: "^[a-zA-Z0-9._-]+$", options: .regularExpression) != nil }) else {
            return nil
        }
        return address + "#" + parts.joined(separator: ",")
    }
}

enum HubDirectory {
    // Check only an explicitly selected root. The worker still validates the
    // contents and directory identity each time it reads the library.
    static func recognizes(_ root: URL, as slug: String) -> Bool {
        func contains(_ name: String, _ type: FileAttributeType) -> Bool {
            let path = root.appendingPathComponent(name).path
            guard let info = try? FileManager.default.attributesOfItem(atPath: path),
                  info[.type] as? FileAttributeType == type else { return false }
            return type == .typeDirectory || (info[.referenceCount] as? NSNumber)?.intValue == 1
        }
        switch slug {
        case "obsidian": return contains(".obsidian", .typeDirectory)
        case "logseq":
            return contains("logseq", .typeDirectory) &&
                (contains("pages", .typeDirectory) || contains("journals", .typeDirectory))
        case "calibre": return contains("metadata.db", .typeRegular)
        case "zotero-local": return contains("zotero.sqlite", .typeRegular)
        default: return true
        }
    }

    static func fingerprint(_ path: String) throws -> String {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().path
        // A vault, .copilot and editor session folders are legitimate sources even though
        // the general-purpose folder importer excludes hidden folders and Library.
        let applicationSupport = home + "/Library/Application Support/"
        let editor = path.hasPrefix(applicationSupport) && path.hasSuffix("/chatSessions") &&
            path.contains("/User/workspaceStorage/")
        let events = ["cursor", "trae"].contains { path == applicationSupport + "PersonOS Agent Events/" + $0 }
        let vault = fm.fileExists(atPath: path + "/.obsidian")
        let specific = editor || events || path == home + "/.copilot/session-state" ||
            (vault && (path.hasPrefix(home + "/") || path.hasPrefix("/Volumes/")))
        guard path.hasPrefix("/"), url.standardizedFileURL.path == path, path != home,
              path != tmp, path != home + "/Library", path != home + "/Library/Application Support",
              path != "/Users/Shared", path != "/Applications",
              url.pathComponents.count > 2, !ImportChoice.isPrivateStore(url),
              url.resolvingSymlinksInPath().path == path,
              specific || ImportChoice.files.allowsSelection(url),
              let attrs = try? fm.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeDirectory,
              let disk = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber
        else { throw LocalFailure(String(localized: "请选择具体资料目录，避开链接、个人主目录和受保护的位置。")) }
        return Library.hash("\(path)/\(disk):\(inode)")
    }

    static func verify(_ payload: inout [String: String]) throws {
        guard let path = payload["input"], let grant = payload.removeValue(forKey: "directoryGrant"),
              try fingerprint(path) == grant else { throw LocalFailure(String(localized: "所选目录已变化，请重新连接。")) }
    }
}
