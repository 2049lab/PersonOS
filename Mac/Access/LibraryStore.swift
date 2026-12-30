import Darwin
import Foundation

/// Reuse the paired-device projection for search. A caller who knows an ID
/// still has to pass both visibility predicates on every detail and block read.
extension LocalStore {
    func prepareLibrary() throws { _ = try archive() }

    func readLibrary(_ request: LibraryRequest, reader: String) async throws -> LibraryResult {
        let actor = "Mac \(reader) · 资料库"
        switch request {
        case .review:
            throw LinkFailure()  // Reviews require the owner's approval gateway.
        case let .search(scope, term, limit, offset):
            guard (1...24).contains(limit), scope.utf8.count <= 64 else { throw LinkFailure(String(localized: "请缩小检索范围。")) }
            let page = try await phonePage(scope: scope, query: term, limit: limit, offset: offset, allowRefresh: false)
            try Task.checkCancellation()
            let a = try archive()
            var rows = page.items
            // Speaker name mappings are specific to the paired phone projection.
            for index in rows.indices { rows[index].speakerNames = nil }
            if ["all", "note", "web", "session", "audio", "file"].contains(scope), !rows.isEmpty {
                try Self.checkVisible(rows.map(\.id), in: a)
            }
            try a.log("access", "\(actor) · 检索 · \(page.items.count) 条", "")
            return .page(rows)
        case let .item(id):
            let a = try archive()
            let snapshot = try LibrarySnapshot(id: id, archive: a)
            try a.log("access", "\(actor) · 读取原件", id)
            return .item(snapshot.item)
        case let .block(ref, part, offset):
            guard offset >= 0, offset < LibraryReader.maximum, ref.stamp.utf8.count == 64
            else { throw LibrarySnapshot.unavailable }
            let a = try archive()
            let snapshot = try LibrarySnapshot(id: ref.id, archive: a)
            guard snapshot.item.ref == ref else { throw LinkFailure(String(localized: "资料已更新，请重新打开。")) }
            let bytes = try snapshot.bytes(part: part, offset: offset)
            try Task.checkCancellation()
            try a.refresh()
            try Self.checkVisible([ref.id], in: a, version: snapshot.item.version)
            try a.log("access", "\(actor) · \(part == .text ? "正文" : "附件") · \(offset) + \(bytes.count)", ref.id)
            return .block(ref, part, offset, bytes)
        }
    }

    private static func checkVisible(_ ids: [String], in archive: Archive, version: Int? = nil) throws {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try archive.db.run("""
            SELECT version FROM originals WHERE id IN (\(placeholders))
              AND \(Self.visibleSource) AND \(Self.sharedOriginal)
            """, ids)
        guard rows.count == ids.count, version == nil || Int(rows.first?["version"] ?? "") == version
        else { throw LibrarySnapshot.unavailable }
    }
}

/// The stored relative path never crosses the wire. Open only immutable archive
/// blobs. Pin the file identity as well as the Kristal item version across blocks.
struct LibrarySnapshot {
    static let unavailable = LinkFailure(String(localized: "原件不存在或已停止共享。"))
    let item: LibraryItem
    private let file: FileHandle?
    private let text: String
    private let initial: stat?

    init(id: String, archive: Archive) throws {
        guard id.wholeMatch(of: #/[a-zA-Z0-9_-]{1,128}/#) != nil else { throw Self.unavailable }
        try LocalStore.registerLibraryURL(in: archive.db)
        guard let row = try archive.db.run("""
            SELECT id,kind,phone_url(url) AS url,title,body,source,note,tags,anchor,attachment,
                   created,updated,coalesce(\(Archive.eventTime),created) AS at,blob_path,mime_type,item_id,version
            FROM originals WHERE id=? AND \(LocalStore.visibleSource) AND \(LocalStore.sharedOriginal)
            """, [id]).first else { throw Self.unavailable }
        let capture = Archive.decode(row)
        guard let version = capture.itemVersion, let identity = capture.itemID, !identity.isEmpty
        else { throw Self.unavailable }
        var stamp = "\(id)/\(identity)/\(version)"
        var attachment: LibraryAttachment?
        if let path = capture.blobPath, !path.isEmpty {
            let opened = try Self.openBlob(path)
            file = opened.file
            initial = opened.info
            attachment = LibraryAttachment(name: URL(fileURLWithPath: capture.attachment).lastPathComponent,
                                           size: Int(opened.info.st_size), mime: capture.mimeType ?? "")
            let modified = opened.info.st_mtimespec
            stamp += "/\(opened.info.st_ino)/\(opened.info.st_size)/\(modified.tv_sec)/\(modified.tv_nsec)"
        } else { file = nil; initial = nil }
        text = capture.text
        item = LibraryItem(id: id, stamp: Library.hash(stamp), version: version, kind: capture.kind,
                           title: capture.title, source: capture.source, note: capture.note, url: row.values["url"],
                           tags: capture.tags, created: capture.created, updated: capture.updated,
                           eventTime: Double(row["at"]) ?? capture.created, textBytes: text.utf8.count,
                           attachment: attachment, article: WebArticle.read(capture))
    }

    static func openBlob(_ path: String) throws -> (file: FileHandle, info: stat) {
        guard path.wholeMatch(of: #/files\/blobs\/[A-Za-z0-9_-]+/#) != nil else { throw unavailable }
        let url = Library.kristal.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent(path)
        return try openOriginal(url)
    }

    static func openOriginal(_ url: URL) throws -> (file: FileHandle, info: stat) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= LibraryReader.maximum else { throw unavailable }
        return (file, info)
    }

    func bytes(part: LibraryPart, offset: Int) throws -> Data {
        switch part {
        case .text:
            guard offset < item.textBytes else { throw Self.unavailable }
            return Data(text.utf8.dropFirst(offset).prefix(LibraryReader.blockSize))
        case .attachment:
            guard let file, let size = item.attachment?.size, offset < size else { throw Self.unavailable }
            let count = min(size - offset, LibraryReader.blockSize)
            try file.seek(toOffset: UInt64(offset))
            var checked = stat()
            guard let initial, let data = try file.read(upToCount: count), data.count == count,
                  fstat(file.fileDescriptor, &checked) == 0, checked.st_size == initial.st_size,
                  checked.st_ino == initial.st_ino, checked.st_nlink == 1,
                  checked.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
                  checked.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec else { throw Self.unavailable }
            return data
        }
    }
}
