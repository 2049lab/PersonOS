import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// These grants authorize publication of saved originals only. They never
/// authorize a scan of Photos, an external folder, an account or a session log.
enum PersonalHostSource: String, CaseIterable, Codable, Sendable {
    case journals, imports, audio, photos, videos
    case notes, mail, sms, bookmarks, calendar, contacts, transcript, health, table
    case activity, events, reminders

    var title: String {
        switch self {
        case .journals: return String(localized: "手记")
        case .imports: return String(localized: "普通文件")
        case .audio: return String(localized: "录音")
        case .photos: return String(localized: "照片与实况照片")
        case .videos: return String(localized: "视频")
        case .activity: return String(localized: "应用使用时长")
        case .events: return String(localized: "Apple 日历")
        case .reminders: return String(localized: "Apple 提醒事项")
        default:
            let format = ImportFormat(rawValue: rawValue)?.displayTitle ?? rawValue
            return String(localized: "导入的\(format)")
        }
    }

    // Received records and access logs use the original source identifiers across locales.
    var storageTitle: String {
        switch self {
        case .journals: "手记"
        case .imports: "普通文件"
        case .audio: "录音"
        case .photos: "照片与实况照片"
        case .videos: "视频"
        case .activity: "应用使用时长"
        case .events: "Apple 日历"
        case .reminders: "Apple 提醒事项"
        default: "导入的" + (ImportFormat(rawValue: rawValue)?.title ?? rawValue)
        }
    }

    var channel: String { self == .journals ? "manual" : "files" }
    var gallery: Bool { self == .photos || self == .videos }
    var kind: String { self == .journals ? "journal" : self == .audio ? "audio" : "file" }

    static func fileType(_ name: String, mime: String = "") -> Self {
        let type = UTType(filenameExtension: (name as NSString).pathExtension)
        if mime.hasPrefix("image/") || type?.conforms(to: .image) == true { return .photos }
        if mime.hasPrefix("video/") || type?.conforms(to: .movie) == true { return .videos }
        if mime.hasPrefix("audio/") || type?.conforms(to: .audio) == true { return .audio }
        return .imports
    }

    static func classify(_ row: DBRow) -> Self? {
        let id = row["id"]
        guard !id.hasPrefix("source-studio-") else { return nil }
        if row["channel"] == "manual" { return row["kind"] == "journal" ? .journals : nil }
        guard row["channel"] == "files" else { return nil }
        if id.hasPrefix("app-activity-") { return .activity }
        if id.hasPrefix("apple-planner-") {
            return row["source"] == "Apple 日历" ? .events : row["source"] == "Apple 提醒事项" ? .reminders : nil
        }
        if id.hasPrefix("record-") {
            // taskFeed is a connector snapshot, never a one-off import.
            guard let format = ImportFormat.allCases.first(where: { $0.title == row["source"] }) else { return nil }
            return Self(rawValue: format.rawValue)
        }
        guard id.hasPrefix("file-") || UUID(uuidString: id) != nil else { return nil }
        if row["kind"] == "audio" { return .audio }
        guard row["kind"] == "file" else { return nil }
        return fileType(row["attachment"], mime: row["mime_type"])
    }
}

enum PersonalHostSourceScope: String, CaseIterable, Codable, Sendable {
    case off, new, all
    var title: String {
        switch self {
        case .off: String(localized: "关")
        case .new: String(localized: "仅新增")
        case .all: String(localized: "历史和新增")
        }
    }
}

struct PersonalHostSourceSelection: Codable, Equatable, Sendable {
    let scope: PersonalHostSourceScope
    let baseline: UUID?
}

struct PersonalHostSourceStatus: Sendable {
    let scope: PersonalHostSourceScope
    var local: Int?
    var pending: Int?
    var confirmed: Int?
    var lastReceipt: Date?
    var issue = ""
}

/// No Capture decoding from the wire. In particular, the receiver chooses
/// channel, kind, local ID, source label and storage location itself.
struct PersonalHostSourceContent: Codable, Sendable {
    let title, text, note: String
    let tags: [String]
    let created, updated: Double
    let occurred, duration: Double?
    let timeSource: String?
    let filename: String
    var motion = false

    func validate(for source: PersonalHostSource, hasFile: Bool) throws {
        guard hasFile == !filename.isEmpty, tags.count <= 4096,
              tags.allSatisfy({ $0.utf8.count <= 4096 && !$0.utf8.contains(0) }),
              [text, title, note, timeSource ?? ""].allSatisfy({ !$0.utf8.contains(0) }),
              title.utf8.count <= 65_536, (timeSource?.utf8.count ?? 0) <= 256,
              [created, updated, occurred].compactMap({ $0 }).allSatisfy({ (-62135510400...253402214399).contains($0) }),
              (0...315360000).contains(duration ?? 0), !motion || source == .photos
        else { throw LinkFailure(String(localized: "资料格式无效。")) }
        if hasFile {
            guard filename.utf8.count <= 255, !filename.hasPrefix("."),
                  !filename.contains("/"), !filename.contains(":"), !filename.contains("\\"),
                  !filename.unicodeScalars.contains(where: { $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) }),
                  source == .journals || PersonalHostSource.fileType(filename) == (motion ? .videos : source)
            else { throw LinkFailure(String(localized: "附件名称或类型无效。")) }
        } else if source.gallery || source == .audio || motion {
            throw LinkFailure(String(localized: "原件缺少附件。"))
        }
    }
}

/// The byte stream is a bounded JSON record followed by the original file.
/// Both are independently hashed. A receipt binds the full manifest, not just
/// the file bytes, so edits to a note or a title cannot reuse an old receipt.
struct PersonalHostSourceManifest: Codable, Equatable, Sendable {
    let source: PersonalHostSource
    let id: String
    let sequence: Int
    let contentBytes, fileBytes: Int
    let contentHash, fileHash: String
    var size: Int { contentBytes + fileBytes }
    var digest: String {
        Library.hash("\(source.rawValue)/\(id)/\(sequence)/\(contentBytes)/\(fileBytes)/\(contentHash)/\(fileHash)")
    }
    func target(_ device: UUID) -> String {
        "source-studio-" + Library.hash("\(device.uuidString)/\(source.rawValue)/\(id)")
    }
    func validate() throws {
        guard sequence > 0, (1...32 * 1024 * 1024).contains(contentBytes),
              (0...LibraryReader.maximum).contains(fileBytes),
              id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil,
              contentHash.wholeMatch(of: #/[a-f0-9]{64}/#) != nil,
              fileBytes == 0 ? fileHash.isEmpty : fileHash.wholeMatch(of: #/[a-f0-9]{64}/#) != nil
        else { throw LinkFailure(String(localized: "资料清单无效。")) }
    }
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct PersonalHostSourcePacket: Codable, Sendable {
    static let chunk = PersonalHostFolderPacket.chunk
    let manifest: PersonalHostSourceManifest
    let offset: Int
    let data: Data

    func validate() throws {
        try manifest.validate()
        guard (0..<manifest.size).contains(offset), offset.isMultiple(of: Self.chunk),
              data.count == min(Self.chunk, manifest.size - offset)
        else { throw LinkFailure(String(localized: "资料分块无效。")) }
    }
}

struct PersonalHostSourceReceipt: Codable, Sendable {
    let source: PersonalHostSource
    let id, digest: String
    let next: Int
    let committed, changed: Bool

    func check(_ packet: PersonalHostSourcePacket) throws {
        let file = packet.manifest
        guard source == file.source, id == file.id, digest == file.digest,
              committed == (next == file.size), committed || !changed,
              committed || ((0..<file.size).contains(next) && next.isMultiple(of: PersonalHostSourcePacket.chunk)),
              next != packet.offset else { throw LinkFailure(String(localized: "主机回执无效。")) }
    }
}
