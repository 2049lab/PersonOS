import Darwin
import Foundation

/// Use the browser worker's scoped pages. Opening a collector must never create
/// an archive, migrate a legacy store, or read a different channel.
final class PersonalHostClipSource {
    struct Item: Sendable {
        let id: String
        var version: Int { entry.version }
        var created: Double { entry.capture.created }
        var updated: Double { entry.capture.updated }
        fileprivate let entry: StoredOriginal
        fileprivate let revision: String
    }

    private static let unavailable = LocalFailure("Open PersonOS on this Mac and enable browser clipping first.")
    private static let invalid = LocalFailure("Invalid browser clip attachment.")
    let revision: String

    init() throws {
        revision = try Self.currentRevision()
    }

    private static let database = Library.kristal.appendingPathComponent("kristal.db")

    private static func present(_ url: URL, directory: Bool = false) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw unavailable
        }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { throw unavailable }
        return true
    }

    static func currentRevision() throws -> String {
        guard try present(Library.database) else { throw unavailable }
        let policy = try SQL(Library.database, readOnly: true, noFollow: true)
        guard try policy.run("SELECT value FROM policy WHERE key='browser'").first?["value"] != "off" else {
            throw unavailable
        }
        // A connected desktop may not have saved its first original yet.
        let root = Library.kristal
        guard try present(root, directory: true) else { return "" }
        let coordination = root.appendingPathComponent(".personos")
        guard try present(coordination, directory: true) else { return "" }
        let marker = coordination.appendingPathComponent("revision")
        guard try present(marker) else { return "" }
        guard try present(database), let value = try? KristalArchive().currentRevision(),
              value.wholeMatch(of: #/[0-9a-f]{32}/#) != nil else { throw unavailable }
        return value
    }

    /// Keep just one worker page and the selected candidates in memory. Only
    /// use a scan after the final revision and total have been verified.
    func scan(_ consume: ([Item]) throws -> Void) throws {
        guard try Self.currentRevision() == revision else { throw IndexRevisionChanged() }
        if revision.isEmpty, try !Self.present(Self.database) { return }
        let archive = KristalArchive()
        var seen = Set<String>(), page = 1
        while true {
            try Task.checkCancellation()
            let reply = try archive.call(.init(op: "page", revision: revision, page: page, channel: "browser"))
            guard reply.revision == revision else { throw IndexRevisionChanged() }
            var result = [Item]()
            for entry in reply.rows {
                guard entry.channel == "browser", entry.subtype == "doc", entry.version > 0,
                      seen.insert(entry.capture.id).inserted else { throw Self.unavailable }
                guard PersonalHostClipPacket.eligible(entry.capture) else { continue }
                result.append(Item(id: Library.hash(entry.capture.id), entry: entry, revision: revision))
            }
            try consume(result)
            if reply.more != true {
                guard reply.total == seen.count, try Self.currentRevision() == revision else { throw IndexRevisionChanged() }
                break
            }
            guard let next = reply.nextPage, next > page, !reply.rows.isEmpty else { throw Self.unavailable }
            page = next
        }
    }

    func check(_ item: Item) throws {
        guard item.revision == revision, try Self.currentRevision() == revision else { throw IndexRevisionChanged() }
    }

    func packet(for item: Item) throws -> PersonalHostClipPacket {
        try check(item)
        var row = item.entry.capture
        row.itemVersion = item.version
        let packet = try PersonalHostClipPacket(row, bytes: Self.attachment(item.entry))
        try check(item)
        return packet
    }

    // Only an explicit local deletion can retract an earlier delivery. An
    // incomplete scan, lost archive, or a change of filter is never a deletion.
    func removals(since: Double) throws -> Set<String> {
        let policy = try SQL(Library.database, readOnly: true, noFollow: true)
        guard try !policy.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='clip_removals'").isEmpty else {
            return []
        }
        let rows = try policy.run("SELECT item FROM clip_removals WHERE removed>=?", [String(since)])
        guard try Self.currentRevision() == revision else { throw IndexRevisionChanged() }
        return Set(rows.map { $0["item"] })
    }

    private static func attachment(_ entry: StoredOriginal) throws -> Data? {
        if entry.capture.attachment.isEmpty {
            guard entry.blobID == nil, entry.blobPath == nil else { throw invalid }
            return nil
        }
        // Resolve only a worker-issued blob ID, never a filename from browser
        // metadata. Reject symlinks at every level, including after a rename.
        let root = Library.kristal.standardizedFileURL.resolvingSymlinksInPath()
        guard let id = entry.blobID, id.wholeMatch(of: #/blob_[a-zA-Z0-9_-]{1,120}/#) != nil,
              entry.blobPath == root.appendingPathComponent("files/blobs/" + id).path else { throw invalid }
        return try readBlob("files/blobs/" + id)
    }

    static func readBlob(_ relative: String) throws -> Data {
        guard relative.wholeMatch(of: #/files\/blobs\/blob_[a-zA-Z0-9_-]{1,120}/#) != nil else { throw invalid }
        let root = Library.kristal.standardizedFileURL.resolvingSymlinksInPath()
        let fd = open(root.appendingPathComponent(relative).path,
                      O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= PersonalHostClipPacket.byteLimit,
              let data = try file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size else {
            throw invalid
        }
        return data
    }
}
