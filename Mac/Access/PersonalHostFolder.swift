import Darwin
import Foundation

/// One verified, single-component name is sent with an opaque file identity.
/// Independent chunks fit inside the existing authenticated host RPC limit.
struct PersonalHostFolderPacket: Codable, Sendable {
    struct File: Codable, Sendable, Equatable {
        let id: String
        let name: String
        let digest: String
        let size: Int
        let modified: TimeInterval

        func target(for device: UUID) -> String {
            "folder-studio-" + Library.hash(device.uuidString + "/" + id)
        }
    }

    static let chunk = 2 * 1024 * 1024
    let file: File
    let offset: Int
    let data: Data

    func validate() throws {
        guard file.id.wholeMatch(of: #/folder-[a-f0-9]{64}/#) != nil,
              file.digest.wholeMatch(of: #/[a-f0-9]{64}/#) != nil,
              FolderFiles.acceptsFilename(file.name),
              (1...Int(FolderFiles.maxBytes)).contains(file.size),
              (0...253402300799).contains(file.modified),
              (0..<file.size).contains(offset), offset.isMultiple(of: Self.chunk),
              data.count == min(Self.chunk, file.size - offset)
        else { throw LinkFailure(String(localized: "文件名、大小或分块无效。")) }
    }
}

struct PersonalHostFolderReceipt: Codable, Sendable {
    let id: String
    let digest: String
    let next: Int
    let committed: Bool
    let changed: Bool
}

/// At most one private, time-limited partial file per authenticated device.
/// A checkpoint on the sender is advanced only after the archive transaction.
actor PersonalHostFolderReceiver {
    static let shared = PersonalHostFolderReceiver()
    private var transfers = [UUID: Transfer]()
    private var busy = Set<UUID>()

    private final class Transfer {
        let file: PersonalHostFolderPacket.File
        let folder: URL
        let url: URL
        let output: FileHandle
        var length = 0
        var expiry: Task<Void, Never>?

        init(_ file: PersonalHostFolderPacket.File) throws {
            self.file = file
            folder = FolderFiles.diskURL(FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
                .appendingPathComponent("PersonOS-Inbox-" + UUID().uuidString, isDirectory: true)
            url = folder.appendingPathComponent(file.name, isDirectory: false)
            guard mkdir(folder.path, 0o700) == 0 else { throw LinkFailure() }
            let fd = open(url.path, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY | O_NOFOLLOW_ANY, 0o600)
            guard fd >= 0 else {
                try? FileManager.default.removeItem(at: folder)
                throw LinkFailure()
            }
            output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }

        deinit {
            expiry?.cancel()
            try? output.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func expire(_ device: UUID, transfer: Transfer) {
        if transfers[device] === transfer { transfers[device] = nil }
    }

    func receive(_ packet: PersonalHostFolderPacket, from device: UUID, into store: LocalStore,
                 authorize: @MainActor @Sendable () throws -> Void) async throws -> PersonalHostFolderReceipt {
        try packet.validate()
        guard busy.insert(device).inserted else { throw LinkFailure(String(localized: "上次文件上传尚未结束。")) }
        defer { busy.remove(device) }
        let file = packet.file
        let id = file.target(for: device)
        func reply(_ next: Int, changed: Bool = false) -> PersonalHostFolderReceipt {
            PersonalHostFolderReceipt(id: file.id, digest: file.digest, next: next, committed: next == file.size, changed: changed)
        }
        if transfers[device]?.file != file {
            // Lost final responses are safe to retry, including after a restart.
            if try await store.hasReceived(file, id: id) { return reply(file.size) }
            guard packet.offset == 0 else { return reply(0) }
            guard transfers[device] != nil || transfers.count < 12 else { throw LinkFailure() }
            transfers[device] = try Transfer(file)
        }
        guard let transfer = transfers[device] else { throw LinkFailure() }
        guard packet.offset == transfer.length else { return reply(transfer.length) }

        transfer.expiry?.cancel()
        do {
            try Task.checkCancellation()
            try transfer.output.write(contentsOf: packet.data)
            transfer.length += packet.data.count
            if transfer.length < file.size {
                transfer.expiry = Task { [weak transfer] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    if let transfer { self.expire(device, transfer: transfer) }
                }
                return reply(transfer.length)
            }
            try transfer.output.close()
            guard try ImportFile.digest(transfer.url) == file.digest else { throw LinkFailure(String(localized: "文件校验失败。")) }
            let time = OriginalTime(date: Date(timeIntervalSince1970: file.modified), label: "文件修改")
            let row = ImportFile.capture(transfer.url, name: file.name, id: id, source: "Mac 文件夹", time: time)
            try Task.checkCancellation()
            try await authorize()
            let changed = try await store.commitReceived(row, at: transfer.url, digest: file.digest, from: device)
            transfers[device] = nil
            return reply(file.size, changed: changed)
        } catch {
            transfers[device] = nil
            throw error
        }
    }
}

private extension LocalStore {
    /// An import mark and the indexed original are written together by Archive.save.
    /// A retry can only check the exact digest under this device's own namespace.
    func hasReceived(_ file: PersonalHostFolderPacket.File, id: String) throws -> Bool {
        let a = try archive()
        guard try a.allowed("files"), try a.allowed("restore:" + id) else { throw LinkFailure(String(localized: "文件接收已暂停。")) }
        return try !a.db.run("""
            SELECT 1 FROM originals o JOIN import_marks m ON o.id=m.item
            WHERE o.channel='files' AND o.id=? AND m.digest=? AND
              (o.title=? OR EXISTS (SELECT 1 FROM policy WHERE key=? AND value='off'))
            LIMIT 1
            """, [id, file.digest, file.name, "custom-title:" + id]).isEmpty
    }

    func commitReceived(_ row: Capture, at file: URL, digest: String, from device: UUID) throws -> Bool {
        let a = try archive()
        guard try a.allowed("files"), try a.allowed("restore:" + row.id) else { throw LinkFailure(String(localized: "文件接收已暂停。")) }
        if try a.get(row.id) != nil {
            guard try storeImported(row, file: file, digest: digest, batch: nil) else { return false }
        } else {
            // A one-off local import with identical bytes is outside this peer's
            // namespace. It must neither satisfy nor influence a remote receipt.
            try a.save(row, channel: "files", file: file, imported: ImportMark(digest: digest, batch: nil))
        }
        try a.log("access", "Mac 同步 · " + device.uuidString, row.id)
        return true
    }
}
