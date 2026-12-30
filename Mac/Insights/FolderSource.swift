import Foundation
import CryptoKit
import PDFKit
import Darwin

/// A disposable, bounded local snapshot. Only selected relative paths and excerpts are exposed to tools.
struct FolderSource: Encodable, Sendable, Identifiable {
    struct Part: Encodable, Sendable {
        let title: String
        let offset: Int
    }
    let id: Int
    let path, title, text: String
    let pathID, digest: String
    let headings, records: [Part]
    let partial: Bool
}

struct FolderSnapshot: Sendable {
    let root: URL
    let files: [FolderSource]
    let ignored: Int
    let unreadable: Int
    let omitted: Int
    var key: String { Library.hash(root.path) }

    private static let excluded: Set<String> = [
        "node_modules", "vendor", "build", "dist", "target", "cache", "caches", "logs", "runs", "__pycache__",
        "library", "system", "applications", "private", "volumes", "venv", "secrets", "credentials", "backup"
    ]
    private static let formats: Set<String> = ["md", "markdown", "txt", "html", "htm", "json", "jsonl", "ts", "pdf", "pptx"]
    private static let anchors = ["readme", "index", "volumes", "course", "overview", "目录", "说明", "导读"]
    static func scan(_ selected: URL, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> Self {
        guard selected.isFileURL, let raw = realpath(selected.path, nil) else { throw LocalFailure(String(localized: "目录已不可用。")) }
        defer { free(raw) }
        let root = URL(fileURLWithFileSystemRepresentation: raw, isDirectory: true, relativeTo: nil)
        let fm = FileManager.default
        guard root.isFileURL, root.path != "/", root.path != fm.homeDirectoryForCurrentUser.path,
              !excluded.contains(root.lastPathComponent.lowercased()), !root.lastPathComponent.hasPrefix("."),
              (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { throw LocalFailure(String(localized: "请选择具体的资料目录。")) }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
                                         .isAliasFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        var ignored = 0, unreadable = 0, omitted = 0
        struct Entry {
            let url: URL
            let path: String
            let priority, size: Int
            var rank = 0
        }
        var paths: [Entry] = []
        guard let it = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in unreadable += 1; return true }) else { throw LocalFailure(String(localized: "无法读取目录。")) }
        for case let url as URL in it {
            try Task.checkCancellation()
            let name = url.lastPathComponent.lowercased()
            guard let info = try? url.resourceValues(forKeys: keys) else { unreadable += 1; continue }
            if info.isSymbolicLink == true || info.isAliasFile == true || excluded.contains(name) ||
                name.contains(".backup") || name.contains("credential") || name.contains("secret") ||
                name.contains("password") || name.contains("token") && name.hasSuffix(".json") {
                if info.isDirectory == true { it.skipDescendants() }
                ignored += 1
                continue
            }
            guard info.isRegularFile == true, formats.contains(url.pathExtension.lowercased()),
                  !["package-lock.json", "tsconfig.json", "package.json", "models.json", "auth.json"].contains(name),
                  !name.hasSuffix(".d.ts"), !name.hasSuffix(".config.ts") else {
                if info.isDirectory != true { ignored += 1 }
                continue
            }
            let size = info.fileSize ?? 0
            guard size > 0, size <= 24 * 1024 * 1024,
                  info.isUbiquitousItem != true || info.ubiquitousItemDownloadingStatus != .notDownloaded
            else { omitted += 1; continue }
            guard url.path.hasPrefix(root.path + "/") else { ignored += 1; continue }
            let path = String(url.path.dropFirst(root.path.count + 1))
            let priority = anchors.contains(url.deletingPathExtension().lastPathComponent.lowercased()) ? 0 :
                (path.contains("/") ? 2 : 1)
            paths.append(Entry(url: url, path: path, priority: priority, size: size))
        }

        // Keep navigation files first. Interleave subtrees before the excerpt budget can run out.
        var ranks: [String: Int] = [:]
        paths.sort { $0.path < $1.path }
        for i in paths.indices where paths[i].priority == 2 {
            let subtree = String(paths[i].path.prefix { $0 != "/" })
            paths[i].rank = ranks[subtree, default: 0]
            ranks[subtree, default: 0] += 1
        }
        paths.sort { ($0.priority, $0.rank, $0.path) < ($1.priority, $1.rank, $1.path) }
        // Allocate excerpts across the set instead of consuming the budget on a handful of long files.
        let bytes = 12 * 1024 * 1024
        let width = min(48_000, max(500, bytes / max(1, paths.count) / 2))
        var remaining = bytes
        var files: [FolderSource] = []
        for (i, row) in paths.enumerated() {
            try Task.checkCancellation()
            if i % 40 == 0 { progress(i, paths.count) }
            if remaining < 300 { omitted += 1; continue }
            do {
                let data = try read(row.url, size: row.size)
                guard let file = try autoreleasepool(invoking: {
                    try describe(data, path: row.path, id: files.count+1, width: min(remaining / 3, width))
                }) else { ignored += 1; continue }
                remaining -= file.text.utf8.count
                files.append(file)
            } catch { unreadable += 1 }
        }
        guard !files.isEmpty else { throw LocalFailure(String(localized: "没有找到可读取的文档。")) }
        return Self(root: root, files: files, ignored: ignored, unreadable: unreadable, omitted: omitted)
    }

    private static func read(_ url: URL, size: Int) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFailure(String(localized: "无法打开文件。")) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size == size, let data = try handle.read(upToCount: size), data.count == size
        else { throw LocalFailure(String(localized: "文件不可用或已变更。")) }
        return data
    }

    private static func parts(_ text: String, _ pattern: String, limit: Int = 128) throws -> [FolderSource.Part] {
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(limit).compactMap { hit in
            let raw = ns.substring(with: hit.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : FolderSource.Part(title: String(raw.prefix(140)), offset: hit.range.location)
        }
    }

    // Only accept recognizable cards. Never present arbitrary chat or trace JSONL to the model.
    private static func cardIndex(_ raw: String, width: Int) throws -> String? {
        let rows = raw.split(whereSeparator: \.isNewline)
        guard !rows.isEmpty else { return nil }
        var index = ""
        for row in rows {
            try Task.checkCancellation()
            guard let card = try JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any],
                  let title = card["title"] as? String, !title.isEmpty, card["id"] != nil,
                  let summary = (card["definition"] ?? card["takeaway"] ?? card["lead"]) as? String
            else { return nil }
            let label = String(title.prefix(140)).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            let budget = min(160, max(0, width / rows.count - label.count - 6))
            let excerpt = String(summary.prefix(budget)).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            index += "## " + label + "\n" + excerpt + "\n"
            if index.utf8.count > width * 4 { break }
        }
        return index
    }

    static func describe(_ data: Data, path: String, id: Int, width: Int) throws -> FolderSource? {
        let filename = path as NSString
        let ext = filename.pathExtension.lowercased()
        var body = ""
        var limited = false
        switch ext {
        case "pdf":
            guard let pdf = PDFDocument(data: data), !pdf.isLocked else { return nil }
            for i in 0..<min(pdf.pageCount, 5) {
                body += "\n" + (pdf.page(at: i)?.string ?? "")
            }
            limited = pdf.pageCount > 5
        case "pptx":
            body = try slideText(data)
            limited = true
        default:
            guard let raw = String(data: data, encoding: .utf8), !raw.contains("\0") else { return nil }
            body = raw
            if ext == "jsonl" {
                guard let index = try cardIndex(raw, width: width) else { return nil }
                body = index
                limited = true
            } else if ext == "ts" {
                // Only declarative strings in data modules. Never import, compile or transmit source code.
                let fields = try parts(raw, #"(?m)^[ \t]*((?:title|subtitle|name|theme|desc|dictum|heading|scene|mirror|question|problem|mechanism|workplace|caseStudy|story|moves|practice|layers)\s*:\s*(?:"[^"\r\n]{1,420}"|[\[\{]))"#)
                guard fields.count > 1 else { return nil }
                // Keep nested keys distinguishable from the module's root title.
                let ns = raw as NSString
                body = fields.map { part in
                    let start = ns.lineRange(for: NSRange(location: part.offset, length: 0)).location
                    let indent = ns.substring(from: start).prefix { $0 == " " }.count
                    return String(repeating: " ", count: min(indent, 12)) + part.title
                }.joined(separator: "\n")
                limited = true
            } else if ext == "html" || ext == "htm" {
                for (pattern, replacement) in [
                    (#"(?is)<(style|script|svg)\b[^>]*>.*?</\1\s*>"#, " "),
                    (#"(?i)<h[1-6]\b[^>]*>"#, "\n## "),
                    (#"(?i)</(?:p|h[1-6]|div|li|tr)>"#, "\n"),
                    (#"<[^>]{1,5242880}>"#, " "), (#"[ \t]+"#, " ")
                ] { body = body.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
            }
        }
        guard !body.contains("PRIVATE KEY-----") else { return nil }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        if body.utf8.count > width {
            let excerpt = body.prefix(width)
            limited = limited || excerpt.endIndex != body.endIndex
            body = String(excerpt)
        }
        body = body.replacingOccurrences(of: #"(?i)(?:api[_-]?key|password|authorization|access[_-]?token|secret)["']?\s*[:=][^\r\n]*"#,
                                         with: "[已隐藏]", options: .regularExpression)
        let headings = try parts(body, #"(?m)^#{1,6}[ \t]+([^\r\n]{1,180})"#, limit: ext == "jsonl" ? width : 128)
        let records = ext == "jsonl" ? headings : try parts(body, ext == "ts" ? #"(?m)^ {0,2}title:\s*"([^"\r\n]+)""# :
            #""title"\s*:\s*"([^"\r\n]{1,150})""#)
        let stem = (filename.lastPathComponent as NSString).deletingPathExtension
        let title = records.first?.title ?? headings.first?.title ?? stem
        return .init(id: id, path: path, title: String(title.prefix(140)), text: body,
                     pathID: Library.hash("folder-v2\n" + path),
                     digest: Data(SHA256.hash(data: data)).base64EncodedString(),
                     headings: headings, records: records, partial: limited)
    }
}

extension FolderSnapshot {
    // Read only the slide XML from the captured bytes. No extraction of embedded files or links.
    private static func slideText(_ data: Data) throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pptx")
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw LocalFailure(String(localized: "无法准备演示文稿。")) }
        defer { try? FileManager.default.removeItem(at: file) }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", file.path, "ppt/slides/slide[0-9]*.xml"]
        p.environment = ["PATH": "/usr/bin:/bin"]
        p.standardOutput = pipe
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
        defer {
            timeout.cancel()
            try? pipe.fileHandleForReading.close()
            if p.isRunning { p.terminate() }
        }
        var xml = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard xml.count + chunk.count <= 8_388_608 else { throw LocalFailure(String(localized: "演示文稿过大。")) }
            xml.append(chunk)
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw LocalFailure(String(localized: "无法读取演示文稿。")) }
        return try parts(String(decoding: xml, as: UTF8.self), #"<a:t(?: [^>]*)?>([^<]+)</a:t>"#)
            .map(\.title).joined(separator: "\n")
    }
}
