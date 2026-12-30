import CryptoKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// A selection is never re-opened by the archive worker after a user has reviewed it.
/// Copy one checked file at a time, in private storage, then let Kristal own its blob.
enum ImportFile {
    static let maximum = 200 * 1024 * 1024

    static func digest(_ url: URL, copyingTo copy: URL? = nil) throws -> String {
        let fd = open(FolderFiles.diskURL(url).path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFailure("文件已移动或无法读取。") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var initial = stat()
        guard fstat(fd, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG,
            initial.st_nlink == 1, initial.st_size > 0, initial.st_size <= maximum
        else {
            throw LocalFailure("只接受非空普通文件，单个文件不超过 200 MiB。")
        }
        var dest: FileHandle?
        if let copy {
            let out = open(copy.path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC, 0o600)
            guard out >= 0 else { throw LocalFailure("无法创建临时副本。") }
            dest = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        }
        var hash = SHA256()
        var size = 0
        while let bytes = try file.read(upToCount: 512 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            size += bytes.count
            guard size <= maximum else { throw LocalFailure("文件过大。") }
            hash.update(data: bytes)
            try dest?.write(contentsOf: bytes)
        }
        try dest?.close()
        var final = stat()
        guard size == initial.st_size, fstat(fd, &final) == 0, final.st_size == initial.st_size,
            initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec,
            initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec
        else {
            throw LocalFailure("读取时文件有改动，请重新选择。")
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// An excerpt is searchable. The complete file is retained separately.
    private static func excerpt(_ file: URL) -> String {
        let ext = file.pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: file), !doc.isLocked else { return "" }
            var text = ""
            for index in 0..<min(doc.pageCount, 80) where text.utf8.count < 96_000 {
                if let line = doc.page(at: index)?.string { text += line.prefix(32_000) + "\n" }
            }
            return String(text.prefix(32_000))
        }
        let type = UTType(filenameExtension: ext)
        guard
            type?.conforms(to: .text) == true
                || [
                    "md", "markdown", "log", "py", "swift", "rs", "go", "ts", "tsx", "js", "kt", "jsx", "json",
                    "yaml", "yml", "toml", "sql", "rst", "tex", "srt", "vtt",
                ].contains(ext),
            let handle = try? FileHandle(forReadingFrom: file)
        else { return "" }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 96_000), !bytes.contains(0) else { return "" }
        return String(String(decoding: bytes, as: UTF8.self).prefix(32_000))
    }

    static func capture(_ file: URL, name: String, id: String, source: String, time: OriginalTime?) -> Capture {
        let type = UTType(filenameExtension: file.pathExtension)
        let audio = type?.conforms(to: .audio) == true
        let media = audio || type?.conforms(to: .image) == true || type?.conforms(to: .movie) == true
        return Capture(
            id: id, kind: audio ? "audio" : "file", url: "", title: name,
            text: media ? "" : excerpt(file), source: source,
            occurred: time?.date.timeIntervalSince1970, timeSource: time?.label ?? "时间待定",
            duration: time?.duration)
    }

    static func commit(_ url: URL, id: String, source: String, digest: String, batch: String, store: LocalStore) async throws
        -> Bool
    {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        guard try self.digest(url, copyingTo: copy) == digest else { throw LocalFailure("文件已变化，请重新预览。") }
        let time = await OriginalTime.read(copy)
        let stamp: OriginalTime?
        if time?.label == "文件创建" {
            stamp = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate).map {
                OriginalTime(date: $0, label: "文件创建")
            }
        } else {
            stamp = time
        }
        let row = capture(copy, name: url.lastPathComponent, id: id, source: source, time: stamp)
        let added = try await store.storeImported(row, file: copy, digest: digest, batch: batch)
        if added, UTType(filenameExtension: copy.pathExtension)?.conforms(to: .image) == true {
            // Recognition reads the committed blob. Failure must not turn a saved original into a failed import.
            _ = try? await store.scanPhoto(id)
        }
        return added
    }
}

struct ImportReceipt: Identifiable, Sendable {
    let id, source: String
    let started: Date
    var state: String
    var added = 0, updated = 0, duplicates = 0, skipped = 0, failed = 0
    var issue = ""

    init(source: String) {
        self.source = source
        id = UUID().uuidString
        started = Date()
        state = "未完成"
    }
    init(_ row: DBRow) {
        id = row["id"]
        source = row["source"]
        state = row["state"]
        issue = row["issue"]
        started = Date(timeIntervalSince1970: Double(row["started"]) ?? 0)
        added = Int(row["added"]) ?? 0
        updated = Int(row["updated"]) ?? 0
        duplicates = Int(row["duplicates"]) ?? 0
        skipped = Int(row["skipped"]) ?? 0
        failed = Int(row["failed"]) ?? 0
    }
}

extension LocalStore {
    func folderImportAllowed() throws -> Bool {
        // A permission probe must not build the full timeline on cold launch.
        try sourcePermissions()["files"] == true
    }

    func importFolderFile(_ file: URL, id: String, title: String, digest: String) async throws -> Bool {
        guard id.hasPrefix("folder-"), !title.contains("/") else { throw LocalFailure(String(localized: "文件标识无效。")) }
        try checkImport("files")
        guard try archive().allowed("restore:" + id) else { return false }
        let row = try await Task.detached(priority: .utility) {
            guard try ImportFile.digest(file) == digest else { throw LocalFailure(String(localized: "同步副本发生了变化。")) }
            var time = await OriginalTime.read(file)
            if time?.label == "文件创建" {
                time = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    .map { OriginalTime(date: $0, label: "文件修改") }
            }
            return ImportFile.capture(file, name: title, id: id, source: "本地文件夹", time: time)
        }.value
        try Task.checkCancellation()
        guard try archive().allowed("restore:" + id) else { return false }
        let added = try storeImported(row, file: file, digest: digest, batch: nil)
        if added, UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true {
            _ = try? await scanPhoto(id)
        }
        return added
    }

    func importStatus(_ row: Capture, digest: String) throws -> ImportDisposition {
        let a = try archive()
        if row.id.hasPrefix("file-"),
            try !a.db.run(
                "SELECT 1 FROM import_marks m JOIN originals o ON o.id=m.item WHERE m.digest=? AND o.channel='files' LIMIT 1",
                [digest]
            ).isEmpty
        {
            return .duplicate
        }
        guard let old = try a.get(row.id) else { return .add }
        let mark = try a.db.run("SELECT digest FROM import_marks WHERE item=?", [row.id]).first?["digest"]
        if mark == digest { return .duplicate }
        if row.kind == "conversation", old.text == row.text, old.occurred == row.occurred,
            try row.turns == nil
                || (a.dialogue(row.id)).elementsEqual(
                    row.turns ?? [],
                    by: {
                        $0.role == $1.role && $0.text == $1.text && $0.at == $1.at
                    })
        {
            return .duplicate
        }
        guard let version = old.itemVersion else { throw LocalFailure("无法核对原件版本，请重新预览。") }
        return .update(version)
    }

    func storeImported(_ value: Capture, file: URL?, digest: String, batch: String?) throws -> Bool {
        try Task.checkCancellation()
        let channel = value.kind == "conversation" ? "agents" : "files"
        try checkImport(channel)
        let a = try archive()
        var row = value
        let previous = try a.get(value.id)
        if batch != nil {
            if try importStatus(row, digest: digest) == .duplicate { return false }
            guard previous?.itemVersion == value.itemVersion else { throw LocalFailure("预览后资料有变化，请重新预览。") }
        } else if previous == nil, value.id.hasPrefix("folder-"), try a.get("file-" + digest) != nil {
            // The one-off snapshot already holds these bytes. Track the first subsequent change separately.
            return false
        }
        if let old = previous {
            if batch == nil { row.itemVersion = old.itemVersion }
            row.note = old.note
            row.tags = old.tags
            if try !a.allowed("custom-title:" + row.id) { row.title = old.title }
            if row.id.hasPrefix("folder-"), old.title == row.title,
                try a.db.run("SELECT digest FROM import_marks WHERE item=?", [row.id]).first?["digest"] == digest
            {
                return false
            }
        }
        try a.save(row, channel: channel, file: file, imported: ImportMark(digest: digest, batch: batch))
        return true
    }

    func beginImport(_ receipt: ImportReceipt) throws {
        try archive().db.run(
            "INSERT INTO import_batches(id,source,started,state,duplicates,skipped) VALUES(?,?,?,?,?,?)",
            [
                receipt.id, receipt.source, String(receipt.started.timeIntervalSince1970),
                receipt.state, String(receipt.duplicates), String(receipt.skipped),
            ])
    }

    func finishImport(_ r: ImportReceipt) throws {
        try archive().db.run(
            """
            UPDATE import_batches SET state=?,added=?,updated=?,duplicates=?,skipped=?,failed=?,issue=? WHERE id=?
            """,
            [
                r.state, String(r.added), String(r.updated), String(r.duplicates), String(r.skipped), String(r.failed),
                r.issue, r.id,
            ])
    }

    func importHistory() throws -> [ImportReceipt] {
        try archive().db.run("SELECT * FROM import_batches ORDER BY started DESC LIMIT 100").map(ImportReceipt.init)
    }

    func importedTitles(_ id: String) throws -> [DBRow] {
        try archive().db.run(
            """
            SELECT o.id,o.title FROM import_items m JOIN originals o ON o.id=m.item WHERE m.batch=?
            ORDER BY o.title LIMIT 100
            """, [id])
    }
}
