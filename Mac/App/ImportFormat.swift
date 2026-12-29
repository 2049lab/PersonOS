import CryptoKit
import Darwin
import Foundation

struct ImportedRecord: Sendable {
    let identifier: String
    let title: String
    let text: String
    let date: Date?
}

struct ImportFormatError: LocalizedError {
    let message: String
    init(_ message: String = "文件格式不匹配或内容不完整，请使用原始导出文件。") { self.message = message }
    var errorDescription: String? { message }
}

enum ImportFormat: String, CaseIterable, Sendable {
    case mail, sms, notes, bookmarks, calendar, contacts, transcript, health, table

    private var metadata: (title: String, extensions: [String], symbol: String, instructions: String) {
        switch self {
        case .mail:
            return ("邮件", ["eml", "mbox"], "envelope", "选择 EML 或 MBOX。保留主题、发件人、收件人和正文，跳过附件。")
        case .sms:
            return ("短信", ["csv"], "message", "选择 UTF-8 CSV，首行需有号码、时间和正文。仅导入文字。")
        case .notes:
            return ("笔记", ["md", "markdown", "enex"], "note.text", "选择 Markdown 或印象笔记 ENEX。仅保留文字，不导入附件。")
        case .bookmarks:
            return ("浏览器书签", ["html", "htm"], "bookmark", "选择浏览器导出的书签 HTML。保留网页标题和网址，不访问网页。")
        case .calendar:
            return ("日历", ["ics"], "calendar", "选择日历导出的 ICS。按日程保存，重复规则不展开。")
        case .contacts:
            return ("通讯录", ["vcf", "vcard"], "person.crop.rectangle", "选择 vCard 文件。保留姓名、机构、电话、邮箱和地址，不导入照片与备注。")
        case .transcript:
            return ("会议转写", ["srt", "vtt"], "captions.bubble", "选择 SRT 或 WebVTT 字幕文件。每个文件保留一份带时间的文字。")
        case .health:
            return ("健康记录", ["xml"], "heart", "选择解压后的 Apple 健康 export.xml。按日汇总所选指标，不保存设备和个人资料。多设备记录可能重复。")
        case .table:
            return ("表格", ["csv", "tsv"], "tablecells", "选择含列名的 UTF-8 CSV 或 TSV，每行保存为一条文字记录。")
        }
    }
    var title: String { metadata.title }
    var extensions: [String] { metadata.extensions }
    var symbol: String { metadata.symbol }
    var instructions: String { metadata.instructions }

    func parse(_ file: URL) throws -> [ImportedRecord] {
        try parse(file, healthDays: 7)
    }

    func parse(_ file: URL, healthDays: Int, healthMetrics: Set<HealthMetric> = [.steps],
               healthThrough: Date? = nil) throws -> [ImportedRecord] {
        try Task.checkCancellation()
        let ext = file.pathExtension.lowercased()
        guard extensions.contains(ext) else { throw ImportFormatError("文件扩展名与所选类型不符。") }
        let data = try readLocal(file)
        let records: [ImportedRecord]
        if self == .health || ext == "enex" {
            records = try ImportFormatXML.read(data, health: self == .health, days: healthDays,
                                               metrics: healthMetrics, through: healthThrough)
        } else if self == .mail {
            records = try parseMail(data, mbox: ext == "mbox")
        } else {
            let input = try Self.utf8(data)
            let name = file.deletingPathExtension().lastPathComponent
            switch self {
            case .sms, .table: records = try parseRows(input, tab: ext == "tsv")
            case .calendar, .contacts: records = try parseCards(input)
            case .transcript: records = try parseCaptions(input, name: name, web: ext == "vtt")
            case .bookmarks: records = try parseBookmarks(input)
            case .notes:
                let first = input.split(separator: "\n").first.map(String.init) ?? ""
                let heading = first.hasPrefix("# ") ? String(first.dropFirst(2)) : name
                records = [try record(heading, input, identity: input)]
            case .mail, .health: throw ImportFormatError()
            }
        }
        try Task.checkCancellation()
        guard !records.isEmpty else { throw ImportFormatError("未找到符合条件的\(title)，请检查导出文件和选择范围。") }
        return records
    }

    // Bound the opened descriptor, including a concurrent append. No archives, aliases or linked paths.
    private func readLocal(_ file: URL) throws -> Data {
        guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost",
              !file.path.utf8.contains(0) else { throw ImportFormatError("请选择本机普通文件。") }
        // Foundation spells the two OS-owned temporary roots using their aliases.
        let path = file.path.hasPrefix("/var/") || file.path.hasPrefix("/tmp/") ? "/private" + file.path : file.path
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ImportFormatError("无法打开文件，请检查读取权限或符号链接。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let mib = self == .health ? 128 : 20
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0 else { throw ImportFormatError("请选择非空普通文件，不支持链接。") }
        guard info.st_size <= mib * 1024 * 1024 else { throw ImportFormatError("单个文件不能超过 \(mib) MiB。请先分批导出。") }
        var after = stat()
        guard let data = try handle.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size,
              fstat(fd, &after) == 0, after.st_size == info.st_size,
              after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else {
            throw ImportFormatError("文件在读取时发生变化，请稍后重新导入。")
        }
        return data
    }

    static func utf8(_ data: Data) throws -> String {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ImportFormatError("请使用 UTF-8 编码的文字文件。")
        }
        let value = String(text.dropFirst(text.first == "\u{feff}" ? 1 : 0))
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Limit allocations when a later parser separates an input made of millions of blank lines.
        if value.utf8.count > 150_000 {
            var lines = 1
            for byte in value.utf8 where byte == 10 {
                lines += 1
                if lines > 150_000 { throw tooLarge }
            }
        }
        return value
    }

    static let maxRecords = 2_000
    static let maxBytes = 512 * 1024
    static let tooLarge = ImportFormatError("文件内容过多，请拆分后导入。")

    // Namespace hashes across adapters. No paths, phone numbers or email addresses in identifiers.
    func record(_ rawTitle: String, _ rawText: String, date: Date? = nil,
                identity: String? = nil) throws -> ImportedRecord {
        try Task.checkCancellation()
        let text = rawText.importTrim
        let title = String(rawTitle.importTrim.prefix(180)).replacingOccurrences(of: "\n", with: " ")
        guard !text.isEmpty, !text.utf8.contains(0) else { throw ImportFormatError() }
        guard text.utf8.count <= Self.maxBytes else { throw Self.tooLarge }
        let fields = identity.map { [rawValue, "id", $0] } ?? [rawValue, "body", title, text]
        let digest = SHA256.hash(data: try JSONEncoder().encode(fields))
        let id = digest.map { String(format: "%02x", $0) }.joined()
        return ImportedRecord(identifier: id, title: title.isEmpty ? self.title : title, text: text, date: date)
    }

    static func date(_ raw: String, zone: TimeZone = .current) -> Date? {
        let value = raw.importTrim
        guard !value.isEmpty, value.utf8.count <= 96 else { return nil }
        if [10, 13].contains(value.count), value.allSatisfy(\.isNumber), let seconds = Double(value) {
            return Date(timeIntervalSince1970: seconds / (value.count == 13 ? 1000 : 1))
        }
        if value.contains("T"), let iso = ISO8601DateFormatter().date(from: value) { return iso }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.isLenient = false
        for pattern in ["yyyyMMdd'T'HHmmssZ", "yyyyMMdd'T'HHmmss", "yyyyMMdd", "yyyy-MM-dd HH:mm:ss",
                        "yyyy-MM-dd", "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
                        "yyyy-MM-dd'T'HH:mm:ss.SSSZ"] {
            format.dateFormat = pattern
            if let date = format.date(from: value) { return date }
        }
        return nil
    }
}

extension String {
    var importTrim: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
