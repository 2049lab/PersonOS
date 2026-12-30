import CryptoKit
import Darwin
import Foundation

/// A single short-lived partial upload per authenticated peer. Only a verified
/// archive readback can yield a committed receipt, including after a lost reply.
actor PersonalHostSourceReceiver {
    private var transfers = [UUID: Transfer]()
    private var busy = Set<UUID>()

    private final class Transfer {
        let manifest: PersonalHostSourceManifest
        let folder: URL
        let metadata: FileHandle
        var file: FileHandle?
        var content: PersonalHostSourceContent?
        var url: URL?
        var length = 0
        var expiry: Task<Void, Never>?

        init(_ manifest: PersonalHostSourceManifest) throws {
            self.manifest = manifest
            folder = FolderFiles.diskURL(FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
                .appendingPathComponent("PersonOS-Source-" + UUID().uuidString, isDirectory: true)
            guard mkdir(folder.path, 0o700) == 0 else { throw LinkFailure() }
            let path = folder.appendingPathComponent(".record").path
            let fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
            guard fd >= 0 else {
                try? FileManager.default.removeItem(at: folder)
                throw LinkFailure()
            }
            metadata = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            unlink(path)
        }

        deinit {
            expiry?.cancel()
            try? metadata.close()
            try? file?.close()
            try? FileManager.default.removeItem(at: folder)
        }

        func append(_ data: Data) throws {
            let count = max(0, min(data.count, manifest.contentBytes - length))
            if count > 0 {
                try metadata.write(contentsOf: data.prefix(count))
                if length + count == manifest.contentBytes {
                    try metadata.seek(toOffset: 0)
                    guard let body = try metadata.readToEnd(), body.count == manifest.contentBytes,
                          PersonalHostSourceManifest.hash(body) == manifest.contentHash else { throw LinkFailure(String(localized: "正文校验失败。")) }
                    let value = try JSONDecoder().decode(PersonalHostSourceContent.self, from: body)
                    try value.validate(for: manifest.source, hasFile: manifest.fileBytes > 0)
                    content = value
                    if manifest.fileBytes > 0 {
                        let destination = folder.appendingPathComponent(value.filename, isDirectory: false)
                        let fd = open(destination.path, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY | O_NOFOLLOW_ANY, 0o600)
                        guard fd >= 0 else { throw LinkFailure() }
                        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                        url = destination
                    }
                }
            }
            if data.count > count {
                guard let file else { throw LinkFailure() }
                try file.write(contentsOf: data.dropFirst(count))
            }
            length += data.count
        }

        func finish() throws -> PersonalHostSourceContent {
            guard length == manifest.size, let content else { throw LinkFailure() }
            if let url {
                try file?.close()
                guard try ImportFile.digest(url) == manifest.fileHash else { throw LinkFailure(String(localized: "附件校验失败。")) }
            }
            return content
        }
    }

    func discard(_ device: UUID) { transfers[device] = nil }

    private func expire(_ device: UUID, _ transfer: Transfer) {
        if transfers[device] === transfer { discard(device) }
    }

    func receive(_ packet: PersonalHostSourcePacket, from device: UUID, into store: LocalStore,
                 authorize: @MainActor @Sendable () throws -> Void) async throws -> PersonalHostSourceReceipt {
        try packet.validate()
        guard busy.insert(device).inserted else { throw LinkFailure(String(localized: "上次上传尚未结束。")) }
        defer { busy.remove(device) }
        let manifest = packet.manifest
        func receipt(_ next: Int, changed: Bool = false) -> PersonalHostSourceReceipt {
            .init(source: manifest.source, id: manifest.id, digest: manifest.digest, next: next,
                  committed: next == manifest.size, changed: changed)
        }
        do {
            try await authorize()
            if try await store.sourceReceived(manifest, from: device) {
                try await authorize()
                return receipt(manifest.size)
            }
            try Task.checkCancellation()
            try await authorize()
            if transfers[device]?.manifest != manifest {
                guard packet.offset == 0 else { return receipt(0) }
                guard transfers[device] != nil || transfers.count < 12 else { throw LinkFailure() }
                transfers[device] = try Transfer(manifest)
            }
            guard let transfer = transfers[device] else { throw LinkFailure() }
            guard packet.offset == transfer.length else { return receipt(transfer.length) }
            transfer.expiry?.cancel()
            try transfer.append(packet.data)
            if transfer.length < manifest.size {
                transfer.expiry = Task { [weak self, weak transfer] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    if let transfer { await self?.expire(device, transfer) }
                }
                return receipt(transfer.length)
            }
            defer { discard(device) }
            let content = try transfer.finish()
            try Task.checkCancellation()
            try await authorize()
            let changed = try await store.commitSource(content, file: transfer.url, manifest: manifest, from: device)
            return receipt(manifest.size, changed: changed)
        } catch {
            discard(device)
            throw error
        }
    }
}

private extension LocalStore {
    /// Store the sender sequence, expected local version and receipt digest with
    /// the original itself. This survives an exit between the SDK put and reply.
    func sourceReceived(_ manifest: PersonalHostSourceManifest, from device: UUID) throws -> Bool {
        let id = manifest.target(device)
        let a = try archive()
        guard try a.allowed(manifest.source.channel), try a.allowed("restore:" + id),
              try !manifest.source.gallery || a.allowed("media") else { throw LinkFailure(String(localized: "主机已暂停接收或移除原件。")) }
        guard let row = try a.db.run("SELECT anchor,version FROM originals WHERE id=?", [id]).first else { return false }
        let mark = row["anchor"].split(separator: "/")
        guard mark.count == 3, let sequence = Int(mark[0]), row["version"] == mark[1],
              sequence <= manifest.sequence else { throw LinkFailure(String(localized: "主机原件已编辑，保留现有版本。")) }
        guard sequence == manifest.sequence else { return false }
        guard mark[2] == manifest.digest else { throw LinkFailure(String(localized: "同步版本冲突。")) }
        let snapshot = try LibrarySnapshot(id: id, archive: a)
        guard snapshot.item.attachment?.size ?? 0 == manifest.fileBytes else { throw LinkFailure() }
        if manifest.fileBytes > 0 {
            var hash = SHA256()
            for offset in stride(from: 0, to: manifest.fileBytes, by: LibraryReader.blockSize) {
                try Task.checkCancellation()
                hash.update(data: try snapshot.bytes(part: .attachment, offset: offset))
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == manifest.fileHash
            else { throw LinkFailure(String(localized: "主机附件读回校验失败。")) }
        }
        return true
    }

    func commitSource(_ content: PersonalHostSourceContent, file: URL?, manifest: PersonalHostSourceManifest,
                      from device: UUID) throws -> Bool {
        try Task.checkCancellation()
        if try sourceReceived(manifest, from: device) { return false }
        let id = manifest.target(device)
        let a = try archive()
        let previous = try a.get(id)
        let version = (previous?.itemVersion ?? 0) + 1
        let capture = Capture(id: id, kind: manifest.source.kind, url: "", title: content.title, text: content.text,
            source: "Mac · " + manifest.source.storageTitle, note: content.note, tags: content.tags,
            anchor: "\(manifest.sequence)/\(version)/\(manifest.digest)",
            created: content.created, updated: content.updated, occurred: content.occurred,
            timeSource: content.timeSource, duration: content.duration, itemVersion: previous?.itemVersion)
        try a.save(capture, channel: manifest.source.channel, file: file)
        guard try sourceReceived(manifest, from: device) else { throw LinkFailure(String(localized: "主机原件读回校验失败。")) }
        try a.log("access", "Mac 同步 · " + manifest.source.storageTitle + " · " + device.uuidString, id)
        return true
    }
}
