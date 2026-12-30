import CryptoKit
import Foundation

/// The attachment ID and digest stay fixed across retries. No note, name or library query.
struct JournalPhoto: Codable, Equatable, Sendable {
    static let chunk = 46 * 1024
    let id: UUID
    let count: Int
    let digest: Data

    init(id: UUID, bytes: Data) throws {
        guard (1...32 * 1024 * 1024).contains(bytes.count) else { throw LinkFailure(String(localized: "照片为空或超过 32 MB。")) }
        self.id = id
        count = bytes.count
        digest = Data(SHA256.hash(data: bytes))
    }
}

struct PhotoRequest: Codable, Sendable {
    enum Step: String, Codable, Sendable { case probe, append, save }
    let photo: JournalPhoto
    let step: Step
    var offset = 0
    var bytes = Data()
}

struct PhotoReceipt: Codable, Sendable {
    let photo: JournalPhoto
    let received: Int
    let saved: Bool
}

extension LinkedMac {
    /// A separate byte-free probe keeps legacy peers from ever receiving image data.
    @MainActor func sendPhoto(_ photo: JournalPhoto, bytes: Data, check: () throws -> Void) async throws {
        guard try JournalPhoto(id: photo.id, bytes: bytes) == photo else { throw LinkFailure(String(localized: "照片已变化，请重新选择。")) }
        func exchange(_ request: PhotoRequest) async throws -> PhotoReceipt {
            try Task.checkCancellation()
            try check()
            let reply = try await photoRequest(request)
            try Task.checkCancellation()
            try check()
            guard let receipt = reply.photo, receipt.photo == photo, (0...photo.count).contains(receipt.received),
                  !receipt.saved || receipt.received == photo.count else {
                throw LinkFailure(String(localized: "Mac 未确认照片，请检查两端版本。"))
            }
            return receipt
        }

        let initial = try await exchange(.init(photo: photo, step: .probe))
        if initial.saved { return }
        var offset = initial.received
        while offset < photo.count {
            let end = min(offset + JournalPhoto.chunk, photo.count)
            let ack = try await exchange(.init(photo: photo, step: .append, offset: offset,
                                               bytes: bytes.subdata(in: offset..<end)))
            guard !ack.saved, ack.received == end else { throw LinkFailure(String(localized: "照片进度未确认。")) }
            offset = end
        }
        let ack = try await exchange(.init(photo: photo, step: .save))
        guard ack.saved else { throw LinkFailure(String(localized: "Mac 尚未确认保存。")) }
    }
}
