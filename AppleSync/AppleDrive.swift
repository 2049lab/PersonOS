import Darwin
import Foundation

/// A folder is a separate, explicitly chosen destination, including when CloudKit is unavailable.
/// Every save produces an independent document. No shared index or mutable version file can race.
struct AppleDrive: Sendable {
    struct Contents: Sendable {
        let name: String
        let notes: [AppleNote]
        let incomplete: Int
    }
    private struct Document: Codable {
        let format: String
        let note: AppleNote
    }
    enum Failure: LocalizedError {
        case access, invalid, changed, io
        var errorDescription: String? {
            switch self {
            case .access: String(localized: "文件夹授权已失效，请先断开再重新选择目录。")
            case .invalid: String(localized: "无法读取所选文件夹。")
            case .changed: String(localized: "文件已经变更或存在其他版本，请刷新后核对。")
            case .io: String(localized: "文件操作未完成，请检查文件夹、下载状态与可用空间。")
            }
        }
    }

    private static let format = "personos.text.v1"
    private static let prefix = "PersonOS-"
    private let bookmark: Data
    private static var location: URL {
        if let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"] {
            return URL(fileURLWithPath: home).appendingPathComponent("Drive.bookmark")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PersonOS/Drive.bookmark")
    }

    private init(bookmark: Data) { self.bookmark = bookmark }

    init(selected url: URL) throws {
        guard url.isFileURL else { throw Failure.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(iOS)
        guard scoped else { throw Failure.access }
        #endif
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.invalid }
        bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static var linked: Bool { FileManager.default.fileExists(atPath: location.path) }

    static func restore() throws -> Self {
        do { return try Self(bookmark: Data(contentsOf: location)) }
        catch { throw Failure.access }
    }

    func remember() throws {
        let destination = Self.location
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try bookmark.write(to: destination, options: [.atomic, .completeFileProtection])
        #else
        try bookmark.write(to: destination, options: .atomic)
        #endif
    }

    static func forget() throws {
        if linked { try FileManager.default.removeItem(at: location) }
    }

    private func scoped<T>(_ operation: (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        var stale = false
        let directory: URL
        do { directory = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) }
        catch { throw Failure.access }
        guard directory.isFileURL, !stale else { throw Failure.access }
        let acquired = directory.startAccessingSecurityScopedResource()
        defer { if acquired { directory.stopAccessingSecurityScopedResource() } }
        #if os(iOS)
        guard acquired else { throw Failure.access }
        #endif
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.access }
        return try operation(directory)
    }

    private static func filename(_ id: UUID) -> String { prefix + id.uuidString + ".json" }

    private static func matches(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(prefix), name.hasSuffix(".json"),
              let id = UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(5))) else { return false }
        return name == filename(id)
    }

    private static func read<T>(_ url: URL, _ operation: (URL) throws -> T) throws -> T {
        var problem: NSError?
        var value: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &problem) { resource in
            value = Result { try operation(resource) }
        }
        guard problem == nil, let value else { throw Failure.io }
        return try value.get()
    }

    /// A user-chosen directory may also contain unrelated files, links or externally edited data.
    private static func decode(_ url: URL) throws -> AppleNote {
        guard try url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey])
            .ubiquitousItemHasUnresolvedConflicts != true else { throw Failure.changed }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.io }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 2_600_000,
              let bytes = try stream.read(upToCount: Int(info.st_size)), bytes.count == info.st_size else {
            throw Failure.invalid
        }
        let document = try JSONDecoder().decode(Document.self, from: bytes)
        guard document.format == format, url.lastPathComponent == filename(document.note.id) else {
            throw Failure.invalid
        }
        try AppleRevision(id: document.note.id, note: document.note).validate()
        return document.note
    }

    func list() throws -> Contents {
        try scoped { directory in
            let files = try Self.read(directory) {
                try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.isSymbolicLinkKey])
            }
            var notes = [AppleNote]()
            var missing = 0
            for file in files {
                try Task.checkCancellation()
                guard Self.matches(file) else {
                    if file.lastPathComponent.hasPrefix(".PersonOS-") && file.pathExtension == "icloud" {
                        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                        missing += 1
                    }
                    continue
                }
                guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    missing += 1
                    continue
                }
                do { notes.append(try Self.read(file, Self.decode)) }
                catch { missing += 1 }
            }
            return Contents(name: directory.lastPathComponent,
                            notes: notes.sorted { $0.updated > $1.updated }, incomplete: missing)
        }
    }

    func add(_ note: AppleNote) throws {
        try AppleRevision(id: note.id, note: note).validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let bytes = try encoder.encode(Document(format: Self.format, note: note))
        try write(note.id, options: []) { file in
            try bytes.write(to: file, options: .withoutOverwriting)
        }
    }

    func remove(_ expected: AppleNote) throws {
        try write(expected.id, options: .forDeleting) { file in
            guard try Self.decode(file) == expected else { throw Failure.changed }
            try FileManager.default.removeItem(at: file)
        }
    }

    private func write(_ id: UUID, options: NSFileCoordinator.WritingOptions,
                       _ operation: (URL) throws -> Void) throws {
        try scoped { directory in
            let destination = directory.appendingPathComponent(Self.filename(id))
            var problem: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: destination, options: options, error: &problem) { file in
                result = Result {
                    try Task.checkCancellation()
                    guard file.standardizedFileURL == destination.standardizedFileURL else { throw Failure.changed }
                    try operation(file)
                }
            }
            guard problem == nil, let result else { throw Failure.io }
            try result.get()
        }
    }
}

extension AppleDrive {
    func contents() async throws -> Contents { try list() }

    func submit(_ value: AppleNote?, replacing original: AppleNote?) async throws {
        try Task.checkCancellation()
        if let value {
            guard value.id != original?.id else { throw Failure.changed }
            try add(value)
        } else if let original {
            try remove(original)
        } else { throw Failure.invalid }
    }
}
