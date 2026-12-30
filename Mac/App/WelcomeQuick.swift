import CryptoKit
import Darwin
import Foundation
import ImageIO

/// Search only the unlocked, current library. The welcome panel cannot create records.
@MainActor final class WelcomeQuick {
    private weak var model: PersonModel?
    private var latest = UUID()
    private static let limit = 5

    init(model: PersonModel) { self.model = model }

    func handle(_ payload: [String: Any]) async throws -> [String: Any] {
        let model = try workspace()
        guard payload["act"] as? String == "search" else { throw LocalFailure("此处仅支持搜索。") }
        guard let input = payload["text"] as? String,
              input.utf16.count <= 200, !input.utf8.contains(0) else {
            throw LocalFailure("请输入 200 字以内的文字。")
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = UUID()
        latest = token
        // An empty onboarding field must not enumerate a person's library.
        guard !text.isEmpty else {
            return ["ok": true, "items": [String](), "rows": [[String: String]](), "count": 0, "more": false]
        }
        try await Task.sleep(for: .milliseconds(120))
        guard token == latest else { throw CancellationError() }
        _ = try workspace()
        let previews = model.showsSessions ? model.sessionPreviews : []
        let revision = model.previewRevision
        let results = try await SQL.retryRead {
            try await model.local.welcomeResults(text, sessions: previews, limit: Self.limit)
        }
        guard token == latest else { throw CancellationError() }
        _ = try workspace()
        let current = results.filter { !$0.preview || (model.showsSessions && model.previewRevision == revision) }
        let rows = current.prefix(Self.limit)
        return ["ok": true, "items": rows.map(\.item), "rows": rows.map(\.fields),
                "count": rows.count, "more": current.count > rows.count]
    }

    private func workspace() throws -> PersonModel {
        try Task.checkCancellation()
        guard let model, model.canPresent, model.setupStage == .welcome else { throw CancellationError() }
        try Library.requireWelcomeLibrary()
        return model
    }
}

extension Library {
    static func requireWelcomeLibrary() throws {
        guard separateInstall else { return }
        // LibraryInstallation sets these paths before the workspace opens.
        // Fail closed if the isolated root or one of its stores has moved.
        let parent = agentHome.appendingPathComponent("Library/Application Support/PersonOS Libraries")
        guard let id = UUID(uuidString: support.lastPathComponent)?.uuidString.lowercased(),
              Bundle.main.bundleIdentifier == "com.personos.library." + id,
              support.path == parent.appendingPathComponent(id).path,
              kristal.path == support.appendingPathComponent(".kristal").path,
              media.path == support.appendingPathComponent("Media").path,
              [parent, support, kristal, media].allSatisfy(welcomeStoreDirectory),
              [database, kristal.appendingPathComponent("kristal.db"), imported].allSatisfy(welcomeStoreFile)
        else { throw LocalFailure("当前资料库不可用，请重新打开应用。") }
    }

    private static func welcomeStoreDirectory(_ directory: URL) -> Bool {
        var info = stat()
        return lstat(directory.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == getuid() && info.st_mode & 0o077 == 0
            && directory.resolvingSymlinksInPath().path == directory.path
    }

    static func welcomeStoreFile(_ file: URL) -> Bool {
        // Resolving a dangling symlink can return the original path. A fresh
        // store may create a file, but it must never create one via a link.
        ["", "-journal", "-wal", "-shm"].allSatisfy { suffix in
            var info = stat()
            guard lstat(file.path + suffix, &info) == 0 else { return errno == ENOENT }
            return info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == getuid()
        }
    }
}

private struct WelcomeRow: Sendable {
    let item: String
    let fields: [String: String]
    let preview: Bool

    init(_ hit: Event, thumbnail: String?) {
        let excerpt = hit.searchExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = hit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        item = String((excerpt.isEmpty ? hit.title : excerpt).prefix(200))
        preview = hit.session != nil
        var values = ["title": String((title.isEmpty ? hit.source : title).prefix(120)),
                      "excerpt": String((excerpt.isEmpty ? hit.subtitle : excerpt).prefix(200)),
                      "kind": Self.kind(hit)]
        values["thumbnail"] = thumbnail
        fields = values
    }

    static func kind(_ hit: Event) -> String {
        if hit.kind == .session { return "conversation" }
        let mime = hit.capture?.mimeType ?? ""
        if hit.isMovie || hit.isVideoMoment || mime.hasPrefix("video/") { return "video" }
        if hit.isImage || mime.hasPrefix("image/") { return "image" }
        if hit.kind == .audio || mime.hasPrefix("audio/") { return "audio" }
        switch hit.kind {
        case .web: return "bookmark"
        case .file: return "document"
        case .journal: return "note"
        default: return "other"
        }
    }
}

private extension LocalStore {
    func welcomeResults(_ query: String, sessions: [Event], limit: Int) async throws -> [WelcomeRow] {
        // Use the first page from the timeline, including its extra pagination row.
        let hits = try await timelineSearch(query, filter: TimelineFilter(), limit: 81, sessions: sessions)
        try Task.checkCancellation()
        let library = try archive()
        var rows = [(Event, WelcomeRow, DBRow)]()
        for hit in hits {
            try Task.checkCancellation()
            guard let source = try welcomeSource(hit, library: library) else { continue }
            var thumbnail: String?
            if rows.count < limit, WelcomeRow.kind(hit) == "image" {
                thumbnail = autoreleasepool { WelcomeThumbnail.make(hit, sha: source["sha256"]) }
            }
            rows.append((hit, WelcomeRow(hit, thumbnail: thumbnail), source))
            if rows.count > limit { break }
        }
        // The user may have hidden an image or withdrawn a source during decoding.
        let current = try archive()
        return try rows.compactMap { hit, row, source in
            try Task.checkCancellation()
            guard let fresh = try welcomeSource(hit, library: current), fresh.values == source.values else { return nil }
            return row
        }
    }

    func welcomeSource(_ hit: Event, library: Archive) throws -> DBRow? {
        if let capture = hit.capture {
            guard let item = capture.itemID, let version = capture.itemVersion else { return nil }
            return try library.db.run("""
                SELECT 1 FROM originals WHERE id=? AND item_id=? AND version=? AND coalesce(blob_path,'')=?
                AND \(Self.visibleSource)
                AND NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')
                """, [hit.id, item, String(version), capture.blobPath ?? ""]).first
        }
        if hit.media {
            guard SourceEvidence.safeDatabase(Library.imported, under: Library.media),
                  let media = try mediaDB(using: library),
                  let row = try media.run("""
                    SELECT * FROM temp.visible_media WHERE id=? AND path=? AND kind=?
                    """, [String(hit.id.dropFirst(6)), hit.path, hit.kind == .photo ? "photo" : "video"]).first,
                  hit.mediaMatch.map({ $0.sha == row["sha256"] }) ?? true else { return nil }
            return row
        }
        if hit.session != nil {
            guard try library.allowed("agents"), try library.allowed("restore:" + hit.id) else { return nil }
        }
        return DBRow(values: [:])
    }
}

/// Decode a bounded local copy. Never pass an original URL, metadata or file
/// bytes to the web page, or let ImageIO reopen a path after validation.
private enum WelcomeThumbnail {
    static func make(_ hit: Event, sha: String) -> String? {
        let data: Data?
        if hit.media, hit.kind == .photo {
            data = read(hit.path, under: Library.media)
        } else if let blob = hit.capture?.blobPath, blob.hasPrefix("files/blobs/"),
                  blob.split(separator: "/").count == 3 {
            data = read(blob, under: Library.kristal)
        } else { return nil }
        guard let data, !Task.isCancelled else { return nil }
        if !sha.isEmpty {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == sha.lowercased() else { return nil }
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?,
              ["public.jpeg", "public.png", "public.heic", "public.heif", "org.webmproject.webp"].contains(type),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...12000).contains(width), (1...12000).contains(height), width * height <= 50_000_000,
              !Task.isCancelled,
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary), max(preview.width, preview.height) <= 128 else { return nil }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, preview, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(writer), output.length <= 64 * 1024 else { return nil }
        return "data:image/jpeg;base64," + output.base64EncodedString(options: [])
    }

    private static func read(_ relative: String, under root: URL) -> Data? {
        guard !relative.utf8.contains(0), !relative.contains("\\"),
              relative.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let folder = open(FolderFiles.diskURL(root).path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        var volume = statfs(), home = stat(), initial = stat()
        guard fstatfs(folder, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              fstat(folder, &home) == 0, home.st_uid == getuid(),
              fstatat(folder, relative, &initial, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              initial.st_mode & S_IFMT == S_IFREG, initial.st_flags & UInt32(SF_DATALESS) == 0,
              initial.st_dev == home.st_dev, initial.st_uid == getuid(), initial.st_nlink == 1,
              initial.st_size > 0, initial.st_size <= 16 * 1024 * 1024 else { return nil }
        let fd = openat(folder, relative, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        func unchanged() -> Bool {
            var file = stat()
            return fstat(fd, &file) == 0 && file.st_dev == initial.st_dev && file.st_ino == initial.st_ino
                && file.st_size == initial.st_size && file.st_nlink == 1
                && file.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec
                && file.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec
        }
        guard unchanged(), !Task.isCancelled,
              let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Int(initial.st_size)),
              bytes.count == initial.st_size, unchanged() else { return nil }
        return bytes
    }
}
