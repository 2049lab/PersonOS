import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One bounded, volatile partial per unlocked pairing. Only an explicit save can publish it.
@MainActor final class PhonePhotoInbox {
    private var current: JournalPhoto?
    private var buffer = Data()
    private var expiry: Task<Void, Never>?

    func clear() {
        expiry?.cancel()
        expiry = nil
        current = nil
        buffer = Data()
    }

    func receive(_ request: PhotoRequest,
                 store: (JournalPhoto, Data?) async throws -> Bool) async throws -> LinkReply {
        let photo = request.photo
        guard (1...32 * 1024 * 1024).contains(photo.count), photo.digest.count == 32 else { throw LinkFailure() }
        func reply(saved: Bool) -> LinkReply {
            LinkReply(photo: PhotoReceipt(photo: photo, received: saved ? photo.count : buffer.count, saved: saved))
        }
        switch request.step {
        case .probe:
            guard request.bytes.isEmpty, request.offset == 0 else { throw LinkFailure() }
            if try await store(photo, nil) { return reply(saved: true) }
            if current != photo { clear(); current = photo }
        case .append:
            guard current == photo, request.offset == buffer.count, !request.bytes.isEmpty,
                  request.bytes.count <= JournalPhoto.chunk, request.bytes.count <= photo.count - buffer.count
            else { throw LinkFailure(String(localized: "照片进度已变化，请重试。")) }
            buffer.append(request.bytes)
        case .save:
            guard current == photo, request.bytes.isEmpty, request.offset == 0, buffer.count == photo.count
            else { throw LinkFailure() }
            let data = buffer
            clear()
            guard try JournalPhoto(id: photo.id, bytes: data) == photo,
                  try await store(photo, data) else { throw LinkFailure(String(localized: "照片尚未保存。")) }
            return reply(saved: true)
        }
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.clear()
        }
        return reply(saved: false)
    }

    nonisolated static func filename(for data: Data) throws -> String {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(image) == .statusComplete, CGImageSourceGetCount(image) > 0,
              let identifier = CGImageSourceGetType(image), let type = UTType(identifier as String),
              [UTType.jpeg, .png, .heic, .heif, .gif, .webP, .tiff].contains(type),
              let ext = type.preferredFilenameExtension else { throw LinkFailure(String(localized: "不支持的照片格式。")) }
        return "Photo." + ext
    }
}
