import CryptoKit
import Darwin
import Foundation

/// A versioned read protocol for paired libraries. Identifiers are not capabilities.
/// The host re-evaluates visibility for each request, including continuation blocks.
enum LibraryRequest: Codable, Sendable {
    // Older receivers must reject an explicit review instead of treating it as a direct read.
    case review(scope: String, term: String, limit: Int, context: AgentContext)
    case search(scope: String, term: String, limit: Int, offset: Int)
    case item(String)
    case block(LibraryReference, LibraryPart, Int)
}

enum LibraryPart: String, Codable, Sendable { case text, attachment }

struct LibraryReference: Codable, Sendable, Equatable {
    let id, stamp: String
}

struct LibraryAttachment: Codable, Sendable {
    let name: String
    let size: Int
    let mime: String
}

struct LibraryItem: Codable, Sendable {
    let id, stamp: String
    let version: Int
    let kind, title, source, note: String
    let url: String?
    let tags: [String]
    let created, updated, eventTime: Double
    let textBytes: Int
    let attachment: LibraryAttachment?
    let article: WebArticle?

    var ref: LibraryReference { LibraryReference(id: id, stamp: stamp) }
}

enum LibraryResult: Codable, Sendable {
    case page([LinkedItem])
    case item(LibraryItem)
    case block(LibraryReference, LibraryPart, Int, Data)
}

/// Both the window and the CLI use this client. No offline fallback to a different
/// archive, no host file names in requests, no persistent replica on a reader.
struct LibraryReader: Sendable {
    static let blockSize = 1024 * 1024
    static let maximum = 200 * 1024 * 1024
    private let request: @Sendable (LibraryRequest) async throws -> LibraryResult
    private static let invalid = LinkFailure(String(localized: "资料回复不完整，请重新打开。"))

    static func local(_ store: LocalStore) -> Self {
        Self { try await store.readLibrary($0, reader: "local") }
    }

    /// Select the local path once, before any data is requested. A failed
    /// transfer or denied read never retries against a different endpoint.
    static func inbox(_ link: LinkedMac?, store: LocalStore) async -> Self {
        guard let link, link.valid, link.host == "127.0.0.1", link.privateHost == nil, link.relay == nil,
              (try? await PersonalHostWire.call(.status, address: link.host, port: link.port, key: link.key)) != nil
        else { return .local(store) }
        return Self { call in
            let reply = try await PersonalHostWire.call(.library(call), address: link.host, port: link.port, key: link.key)
            guard let result = reply.library else { throw invalid }
            return result
        }
    }

    static func remote(_ peer: PersonalHostPeer) -> Self {
        Self { call in
            let reply = try await peer.call(.library(call))
            guard let result = reply.library else { throw invalid }
            return result
        }
    }

    func search(scope: String = "all", term: String, limit: Int = 20, offset: Int = 0,
                context: AgentContext? = nil) async throws -> [LinkedItem] {
        let call: LibraryRequest
        if let context {
            guard context.valid, scope.hasPrefix("review-v1."), offset == 0 else { throw Self.invalid }
            call = .review(scope: scope, term: term, limit: limit, context: context)
        } else {
            call = .search(scope: scope, term: term, limit: limit, offset: offset)
        }
        guard case let .page(rows) = try await request(call), rows.count <= limit else { throw Self.invalid }
        if let context, rows.reduce(0, { $0 + $1.text.unicodeScalars.count }) > context.maxChars { throw Self.invalid }
        return rows
    }

    func item(_ id: String) async throws -> LibraryItem {
        guard case let .item(item) = try await request(.item(id)), item.id == id, item.version > 0,
              (0...Self.maximum).contains(item.textBytes),
              (0...Self.maximum).contains(item.attachment?.size ?? 0) else { throw Self.invalid }
        return item
    }

    private func transfer(_ item: LibraryItem, part: LibraryPart, write: (Data) throws -> Void) async throws {
        let size: Int
        switch part {
        case .text: size = item.textBytes
        case .attachment:
            guard let attachment = item.attachment else { throw LinkFailure(String(localized: "此原件没有可下载的附件。")) }
            size = attachment.size
        }
        var offset = 0
        while offset < size {
            try Task.checkCancellation()
            guard case let .block(ref, kind, start, bytes) = try await request(.block(item.ref, part, offset)),
                  ref == item.ref, kind == part, start == offset, bytes.count == min(size - offset, Self.blockSize)
            else { throw Self.invalid }
            try Task.checkCancellation()
            try write(bytes)
            offset += bytes.count
        }
    }

    func text(_ item: LibraryItem) async throws -> String {
        var bytes = Data()
        try await transfer(item, part: .text) { bytes.append($0) }
        guard let text = String(data: bytes, encoding: .utf8) else { throw Self.invalid }
        return text
    }

    func article(_ item: LibraryItem) async throws -> String {
        guard item.article != nil, let file = item.attachment, file.size <= 16_000_000
        else { throw LinkFailure(String(localized: "此原件没有可阅读的图文附件。")) }
        var bytes = Data()
        try await transfer(item, part: .attachment) { bytes.append($0) }
        guard let markdown = String(data: bytes, encoding: .utf8) else { throw Self.invalid }
        return WebArticle.body(markdown)
    }

    func digest(_ item: LibraryItem, part: LibraryPart) async throws -> String {
        var hash = SHA256()
        try await transfer(item, part: part) { hash.update(data: $0) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Publish only a complete file. No preview file, no caller-supplied host path,
    /// and no overwrite even if another export finishes during the transfer.
    func export(_ item: LibraryItem, to destination: URL) async throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".personos-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw LinkFailure(String(localized: "无法在目标目录创建文件。")) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); _ = unlink(temporary.path) }
        try await transfer(item, part: .attachment) { try file.write(contentsOf: $0) }
        try file.synchronize()
        try file.close()
        try Task.checkCancellation()
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw LinkFailure(String(localized: "请指定一个可写的新文件名，已有文件不会覆盖。"))
        }
    }
}
