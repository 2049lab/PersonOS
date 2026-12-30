import Foundation

/// A grant belongs to the installed package version and to a particular directory inode.
struct HubFolder: Codable {
    let path, digest: String
    let device, inode: UInt64

    init(folder: URL, digest: String) throws {
        let canonical = FolderFiles.diskURL(folder.standardizedFileURL)
        let fm = FileManager.default
        guard folder.isFileURL, folder.path != "/", ImportChoice.folder.allowsSelection(folder),
              canonical.path != FolderFiles.diskURL(fm.homeDirectoryForCurrentUser).path,
              fm.isReadableFile(atPath: canonical.path) else { throw LocalFailure(String(localized: "请选择普通文件夹。")) }
        let info = try fm.attributesOfItem(atPath: canonical.path)
        guard (info[.type] as? FileAttributeType) == .typeDirectory,
              let dev = info[.systemNumber] as? NSNumber, let ino = info[.systemFileNumber] as? NSNumber
        else { throw LocalFailure(String(localized: "找不到文件夹。")) }
        path = canonical.path
        device = dev.uint64Value
        inode = ino.uint64Value
        self.digest = digest
    }

    private static func file(_ item: HubEntry) -> URL {
        HubStore.root.appendingPathComponent("grants/\(Library.hash(item.id)).json")
    }

    static func grant(_ item: HubEntry) -> HubFolder? {
        guard item.installed, item.folderProfile,
              let data = try? Data(contentsOf: file(item)),
              let grant = try? JSONDecoder().decode(Self.self, from: data),
              grant.digest == item.installedDigest else { return nil }
        return grant
    }

    func save(_ item: HubEntry) throws {
        let dest = Self.file(item)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: dest, options: .atomic)
    }

    static func revoke(_ item: HubEntry) throws {
        do { try FileManager.default.removeItem(at: file(item)) }
        catch CocoaError.fileNoSuchFile { return }
    }

    struct Report {
        var checkpoint = [String: String]()
        var writes = 0
        var failures = 0
        var summary: String {
            let time = Date().formatted(date: .omitted, time: .shortened)
            if failures > 0 {
                return String(localized: "\(time) 已检查 · 新增或更新 \(writes.formatted()) 条，\(failures.formatted()) 个文件需要检查")
            }
            return String(localized: "\(time) 已检查 · 新增或更新 \(writes.formatted()) 条")
        }
    }

    func scan(_ item: HubEntry, previous: [String: String], store: LocalStore = .shared) async throws -> Report {
        let folder = URL(fileURLWithPath: path)
        let current = try Self(folder: folder, digest: digest)
        guard current.device == device, current.inode == inode,
              Self.grant(item)?.digest == digest,
              let extensions = item.installedExtensions, !extensions.isEmpty,
              let format = ImportFormat.allCases.first(where: { candidate in
                  candidate != .sms && candidate != .health && Set(extensions).isSubset(of: candidate.extensions)
              }) else { throw LocalFailure(String(localized: "原文件夹或授权已变化，请重新选择。")) }
        try await store.checkImport("files")
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                               options: .skipsHiddenFiles)
        var report = Report()
        for file in files where extensions.contains(file.pathExtension.lowercased()) {
            try Task.checkCancellation()
            guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true, let changed = info.contentModificationDate else { continue }
            let key = file.lastPathComponent
            let stamp = "\(info.fileSize ?? 0)/\(changed.timeIntervalSince1970)"
            if previous[key] != stamp {
                do {
                    let plan = try await ImportPlan.prepare(.format(format), [file], store: store, singleFile: true)
                    if plan.total > 0 {
                        let receipt = try await plan.commit(store: store)
                        report.writes += receipt.added + receipt.updated
                        if receipt.failed > 0 || receipt.skipped > 0 { report.failures += 1; continue }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { report.failures += 1; continue }
            }
            report.checkpoint[key] = stamp
        }
        return report
    }
}
