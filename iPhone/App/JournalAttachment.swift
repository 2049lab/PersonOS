import Foundation

/// Imported bytes never enter the JSON note or a text export.
struct JournalImport: Sendable {
    static let maxBytes = 32 * 1024 * 1024
    let kind: JournalAttachment.Kind
    let name: String
    let data: Data
}

struct JournalAttachment: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case image, audio, video, file }
    let id: UUID
    let kind: Kind
    let name: String
    let size: Int

    init(_ source: JournalImport) throws {
        guard (1...JournalImport.maxBytes).contains(source.data.count) else {
            throw LinkFailure("附件为空或超过 32 MB。")
        }
        let leaf = (source.name as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leaf.isEmpty, leaf != ".", leaf != "..", leaf.utf8.count <= 1024,
              leaf.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw LinkFailure("附件名称无效。")
        }
        id = UUID()
        kind = source.kind
        name = leaf
        size = source.data.count
    }

    /// Never use an imported filename as a path, including when reopening a decoded note.
    var filename: String {
        let ext = (name as NSString).pathExtension.lowercased()
        guard (1...12).contains(ext.utf8.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return id.uuidString + ".bin" }
        return id.uuidString + "." + ext
    }
}

extension NoteLibrary {
    /// Publish the note and media together. Editing only rewrites the small metadata file.
    func save(_ original: HandNote, importing source: JournalImport) throws -> HandNote {
        let media = try JournalAttachment(source)
        let manager = FileManager.default
        guard original.attachment == nil, !manager.fileExists(atPath: location(original).path) else {
            throw LinkFailure("此手记已保存。")
        }
        var note = original
        note.attachment = media
        let destination = location(note)
        let stage = folder.appending(path: ".import-" + media.id.uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        do {
            try source.data.write(to: stage.appending(path: media.filename), options: .completeFileProtection)
            try JSONEncoder().encode(note).write(to: stage.appending(path: "note.json"), options: .completeFileProtection)
            try manager.moveItem(at: stage, to: destination)
            return note
        } catch {
            try manager.removeItem(at: stage)
            throw error
        }
    }

    func attachmentURL(_ note: HandNote) throws -> URL {
        guard let media = note.attachment, (1...JournalImport.maxBytes).contains(media.size) else {
            throw LinkFailure("此手记没有可用附件。")
        }
        let package = location(note)
        let file = package.appending(path: media.filename)
        let directory = try FileManager.default.attributesOfItem(atPath: package.path)
        guard directory[.type] as? FileAttributeType == .typeDirectory else { throw LinkFailure("附件目录无效。") }
        let saved = try FileManager.default.attributesOfItem(atPath: file.path)
        guard saved[.type] as? FileAttributeType == .typeRegular, saved[.size] as? Int == media.size else {
            throw LinkFailure("附件不可用，请检查本机文件。")
        }
        return file
    }
}
