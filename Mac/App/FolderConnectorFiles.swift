import CryptoKit
import Darwin
import Foundation

/// Paths and filenames are never needed in the durable, per-directory manifest.
struct FolderFiles: Sendable {
    typealias Import = @Sendable (URL, String, String, String) async throws -> Bool
    typealias Progress = @Sendable (Int, Int, Int) -> Void
    typealias Exclusion = @Sendable (String) -> Bool
    typealias Checkpoint = @Sendable (Record) async throws -> Void
    typealias Admission = @Sendable (Int64) async -> Bool
    let home: URL
    let stores: [URL]
    // Foundation shortens /private/var to /var, which is itself a symlink.
    // Use the physical prefix for directory enumeration and O_NOFOLLOW_ANY.
    static func diskURL(_ value: URL) -> URL {
        let path = value.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            return URL(fileURLWithPath: "/private" + path)
        }
        return value
    }

    init(home: URL, stores: [URL]) {
        self.home = Self.diskURL(home)
        self.stores = stores.map(Self.diskURL)
    }

    static let limit = 10_000
    static let maxBytes: Int64 = 64 * 1024 * 1024
    private static let formats = Set("""
        txt md markdown rst rtf csv tsv pdf doc docx ppt pptx xls xlsx odt ods odp
        jpg jpeg heic png webp gif tiff swift go py ts tsx js jsx mjs java rs c cpp h
        cc hpp m mm kt kts css scss html htm vue rb php sql
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let ignored = Set("""
        library system applications users private etc bin opt usr cores tmp temp var dev network
        node_modules vendor vendors third_party build builds dist target out deriveddata pods carthage
        cache caches logs runs coverage artifacts derived-data build-products __pycache__ venv env secrets credentials
        backup backups keychains keychain certificates certs tokens auth cookies passwords ssh
        vault wallets browser profiles migrations-lock userdata sessionstore application-support
        desktop.ini thumbs.db id_rsa id_dsa id_ecdsa id_ed25519 known_hosts authorized_keys
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    enum Failure: LocalizedError {
        case scope, moved, limit, changed, overlap, unavailable
        var errorDescription: String? {
            switch self {
            case .scope: "请选择个人目录或本机磁盘上的具体资料子目录，避开系统、应用及私密位置。"
            case .moved: "目录已移走或权限已失效。请重新选择原目录，已保存的文件会保留。"
            case .limit: "超过 10,000 个候选文件，请改选较小的子目录。"
            case .changed: "文件已变化，将在下次检查时重试。"
            case .overlap: "该目录或其上、下级目录已连接。"
            case .unavailable: "无法读取同步清单。请检查本机存储与权限。"
            }
        }
    }

    static func excludes(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.hasPrefix(".") || name.hasPrefix("~") || name.hasSuffix("~") || ignored.contains(name) { return true }
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if ["config","settings","auth","login","token","credentials","session","secrets","env","apikey","accounts"].contains(stem)
            || ["config.", "settings.", "environment.", "env."].contains(where: name.hasPrefix)
            || [".app",".bundle",".framework",".photoslibrary",".photolibrary",".xcodeproj",".xcworkspace",".playground",
                ".pkg",".keychain-db",".p12",".pfx",".pem",".der",".key",".mobileprovision",".kdbx",".min.js",".min.css"].contains(where: name.hasSuffix) { return true }
        return ["secret","credential","password","passwd","passphrase","keychain","private_key","private-key",
                "privatekey","token","api_key","api-key","apikey","oauth","cookie","密钥","密码","凭证"]
            .contains(where: name.contains)
    }

    static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func acceptsFilename(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 255, !name.contains("/"), !name.contains(":"),
              !name.contains("\\"), name.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl
              }) else { return false }
        let file = URL(fileURLWithPath: "/", isDirectory: true).appendingPathComponent(name, isDirectory: false)
        return !excludes(file) && formats.contains(file.pathExtension.lowercased())
    }

    struct Version: Equatable {
        let identity: String
        let stamp: String
        let size: Int64
        let device: dev_t
        init(_ info: stat) {
            let birth = info.st_birthtimespec
            identity = FolderFiles.hash("\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)")
            let m = info.st_mtimespec, c = info.st_ctimespec
            stamp = "\(info.st_size):\(m.tv_sec):\(m.tv_nsec):\(c.tv_sec):\(c.tv_nsec)"
            size = info.st_size
            device = info.st_dev
        }
    }

    func validate(_ url: URL) throws -> Version {
        let root = Self.diskURL(url.standardizedFileURL)
        let isHome = root.path.hasPrefix(home.path + "/")
        guard url.isFileURL, root.path == Self.diskURL(root.resolvingSymlinksInPath()).path,
              isHome || (root.path.hasPrefix("/Volumes/") && root.pathComponents.count > 3),
              !stores.contains(where: { root.path == $0.path || root.path.hasPrefix($0.path + "/") }),
              root.path != home.path else { throw Failure.scope }
        var parent = root
        while parent.pathComponents.count > (isHome ? home.pathComponents.count : 3) {
            let attrs = try parent.resourceValues(forKeys: [.isPackageKey, .isHiddenKey, .isAliasFileKey])
            guard !Self.excludes(parent), attrs.isPackage != true, attrs.isHidden != true, attrs.isAliasFile != true
            else { throw Failure.scope }
            parent.deleteLastPathComponent()
        }
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              try root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true,
              access(root.path, R_OK | X_OK) == 0 else { throw Failure.moved }
        return Version(info)
    }

    struct Item {
        let file: URL
        let key: String
        let version: Version
    }
    struct Record: Codable, Sendable, Equatable {
        let id, key, identity, stamp, digest: String
        var missing = false
    }
    struct Result: Sendable {
        var records: [String: Record]
        var saved = 0, skipped = 0, failed = 0, eligible = 0, deferred = 0
        var missing: Int { records.values.filter(\.missing).count }
    }

    private func discover(_ root: URL, version: Version, result: inout Result, excluding: Exclusion,
                          progress: Progress) throws -> [Item] {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
            .isPackageKey, .isAliasFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        var failures = 0
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in failures += 1; return true })
        else { throw Failure.moved }
        var files = [Item]()
        for case let url as URL in walk {
            try Task.checkCancellation()
            let relative = String(url.path.dropFirst(root.path.count + 1))
            if Self.excludes(url) || stores.contains(where: { url.path == $0.path }) || excluding(relative) {
                walk.skipDescendants()
                result.skipped += 1
                continue
            }
            var info = stat()
            guard let attrs = try? url.resourceValues(forKeys: keys), lstat(url.path, &info) == 0 else {
                walk.skipDescendants()
                failures += 1
                continue
            }
            if attrs.isPackage == true || attrs.isSymbolicLink == true || attrs.isAliasFile == true ||
                info.st_dev != version.device || (attrs.isUbiquitousItem == true && attrs.ubiquitousItemDownloadingStatus == .notDownloaded) {
                walk.skipDescendants()
                result.skipped += 1
                continue
            }
            if attrs.isDirectory == true { continue }
            guard attrs.isRegularFile == true, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size > 0, info.st_size <= Self.maxBytes, Self.formats.contains(url.pathExtension.lowercased()),
                  url.path.hasPrefix(root.path + "/") else { result.skipped += 1; continue }
            guard files.count < Self.limit else { throw Failure.limit }
            files.append(Item(file: url, key: Self.hash(relative), version: Version(info)))
            if files.count.isMultiple(of: 128) { progress(files.count, 0, 0) }
        }
        result.failed += failures
        return files
    }

    func preview(_ root: URL, excluding: Exclusion) throws -> (files: Int, bytes: Int64) {
        let version = try validate(root)
        var result = Result(records: [:])
        let files = try discover(root, version: version, result: &result, excluding: excluding) { _, _, _ in }
        guard result.failed == 0, try validate(root).identity == version.identity else { throw Failure.changed }
        return (files.count, files.reduce(0) { $0 + $1.version.size })
    }

    /// Stream a verified source descriptor into a private staging directory, never following links.
    private func stage(_ item: Item, at copy: URL) throws -> String {
        let fd = open(item.file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.changed }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              Version(info) == item.version else { throw Failure.changed }
        let target = open(copy.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_CREAT | O_EXCL, 0o600)
        guard target >= 0 else { throw Failure.unavailable }
        let output = FileHandle(fileDescriptor: target, closeOnDealloc: true)
        defer { try? output.close() }
        var hash = SHA256(), length: Int64 = 0
        while let block = try input.read(upToCount: 256 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            length += Int64(block.count)
            guard length <= item.version.size else { throw Failure.changed }
            hash.update(data: block)
            try output.write(contentsOf: block)
        }
        guard length == item.version.size, fstat(fd, &info) == 0, Version(info) == item.version,
              lstat(item.file.path, &info) == 0, Version(info) == item.version else { throw Failure.changed }
        var times = [info.st_atimespec, info.st_mtimespec]
        guard futimens(target, &times) == 0 else { throw Failure.changed }
        try output.close()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func reconcile(_ root: URL, id: String, records: [String: Record],
                   excluding: Exclusion = { _ in false }, admit: Admission? = nil, checkpoint: Checkpoint? = nil,
                   save: Import, progress: Progress) async throws -> Result {
        let version = try validate(root)
        guard version.identity == id else { throw Failure.moved }
        var result = Result(records: records)
        let files = try discover(root, version: version, result: &result, excluding: excluding, progress: progress)
        result.eligible = files.count
        let identities = Set(files.map { $0.version.identity })
        let byPath = Dictionary(records.values.filter { !$0.missing && !identities.contains($0.identity) }
            .map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let temporary = Self.diskURL(FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
            .appendingPathComponent("PersonOS-Folder-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        // A new directory at the old path does not inherit the original consent.
        guard try validate(root).identity == id else { throw Failure.moved }
        var seen = Set<String>(), last = Date.distantPast
        for (position, item) in files.enumerated() {
            try Task.checkCancellation()
            let identity = item.version.identity
            let old = records[identity] ?? byPath[item.key]
            let key = old?.id ?? "folder-" + Self.hash(id + ":" + identity)
            if Date().timeIntervalSince(last) > 0.25 {
                progress(position, files.count, result.saved)
                last = Date()
            }
            seen.insert(identity)
            if let old, !old.missing, old.identity == identity, old.key == item.key, old.stamp == item.version.stamp { continue }
            if let admit, !(await admit(item.version.size)) {
                result.deferred += 1
                continue
            }
            var parent = stat()
            guard lstat(root.path, &parent) == 0, Version(parent).identity == id else { throw Failure.moved }
            do {
                let copy = temporary.appendingPathComponent(item.file.lastPathComponent)
                defer { try? FileManager.default.removeItem(at: copy) }
                let digest = try stage(item, at: copy)
                try Task.checkCancellation()
                if old?.key != item.key || old?.digest != digest || old?.missing == true {
                    guard try validate(root).identity == id else { throw Failure.moved }
                    if try await save(copy, key, item.file.lastPathComponent, digest) { result.saved += 1 }
                }
                let record = Record(id: key, key: item.key, identity: identity,
                                    stamp: item.version.stamp, digest: digest)
                try await checkpoint?(record)
                if let old { result.records.removeValue(forKey: old.identity) }
                result.records[identity] = record
            } catch is CancellationError { throw CancellationError() }
            catch Failure.moved { throw Failure.moved }
            catch { result.failed += 1 }
        }
        try Task.checkCancellation()
        guard try validate(root).identity == id else { throw Failure.moved }
        if result.failed == 0 && result.deferred == 0 {
            for identity in records.keys where !seen.contains(identity) { result.records[identity]?.missing = true }
        }
        progress(files.count, files.count, result.saved)
        return result
    }
}
