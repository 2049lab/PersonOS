import Foundation
import ImageIO

// Use the production archive without starting the desktop UI or any collectors.
actor LocalStore {
    let library: Archive
    init() throws { library = try Archive() }
    func archive() throws -> Archive { library }
    func rows() throws -> [DBRow] { try library.db.run("SELECT id, version, body FROM originals") }
    func pairedRows() throws -> [DBRow] { try library.db.run("SELECT * FROM paired_journals") }
}

@main enum PhotoLinkCheck {
    static func pixels() -> Data {
        let data = Data((0..<(256 * 256 * 3)).map { _ in UInt8.random(in: 0...255) })
        let image = CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 24,
                            bytesPerRow: 256 * 3, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: [], provider: CGDataProvider(data: data as CFData)!,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let bytes = NSMutableData()
        let out = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, image, nil)
        precondition(CGImageDestinationFinalize(out))
        return bytes as Data
    }

    @MainActor static func main() async throws {
        guard let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"], !home.isEmpty,
              !FileManager.default.fileExists(atPath: home) else { fatalError("Require a fresh isolated home") }
        let bytes = pixels(), photo = try JournalPhoto(id: UUID(), bytes: bytes)
        precondition(bytes.count > 2 * JournalPhoto.chunk)
        let store = try LocalStore()
        let inbox = PhonePhotoInbox()
        let listener = try LinkListener(bindAddress: "127.0.0.1")
        defer { listener.stop() }
        var legacy = true, loseChunk = true, loseSave = true, writes = 0
        var offsets: [Int] = []
        let link = try await listener.start(host: "127.0.0.1", name: "Fixture") { call in
            guard call.action == .journalPhoto, let request = call.photo else { throw LinkFailure() }
            precondition(call.directTransfer)
            if legacy {
                precondition(request.step == .probe && request.bytes.isEmpty)
                return LinkReply()
            }
            if request.step == .append { offsets.append(request.offset) }
            let reply = try await inbox.receive(request) { photo, bytes in
                if bytes != nil { writes += 1 }
                return try await store.pairedPhoto(photo, bytes: bytes, peer: "fixture")
            }
            if request.step == .append && loseChunk { loseChunk = false; throw LinkFailure() }
            if request.step == .save && loseSave { loseSave = false; throw LinkFailure() }
            return reply
        }
        do { try await link.sendPhoto(photo, bytes: bytes) {}; fatalError("legacy") } catch is LinkFailure {}
        legacy = false
        do { try await link.sendPhoto(photo, bytes: bytes) {}; fatalError("lost chunk") } catch is LinkFailure {}
        precondition(offsets == [0] && writes == 0)
        do {
            try await link.sendPhoto(photo, bytes: bytes) {
                if offsets.count == 2 { throw CancellationError() }
            }
            fatalError("cancelled")
        } catch is CancellationError {}
        precondition(offsets == [0, JournalPhoto.chunk] && writes == 0)
        do { try await link.sendPhoto(photo, bytes: bytes) {}; fatalError("lost receipt") } catch is LinkFailure {}
        precondition(writes == 1 && offsets == Array(stride(from: 0, to: bytes.count, by: JournalPhoto.chunk)))
        inbox.clear()
        let sent = offsets
        try await link.sendPhoto(photo, bytes: bytes) {}
        let rows = try await store.rows(), paired = try await store.pairedRows()
        precondition(rows.count == 1 && rows[0]["body"].isEmpty && paired.isEmpty && writes == 1 && offsets == sent)
        let another = try await store.pairedPhoto(photo, bytes: nil, peer: "other")
        precondition(!another)
        var changed = bytes
        changed[0] ^= 1
        do { try await link.sendPhoto(photo, bytes: changed) {}; fatalError("changed") } catch is LinkFailure {}
        do { _ = try PhonePhotoInbox.filename(for: Data("not a photo".utf8)); fatalError("type") } catch is LinkFailure {}
        do {
            _ = try await link.photoRequest(.init(photo: photo, step: .append, offset: 2, bytes: Data([1])))
            fatalError("stale chunk")
        } catch is LinkFailure {}
        print("PASS photo TLS, capability, cancellation, resume, archive readback, replay, peer isolation and data checks")
    }
}
