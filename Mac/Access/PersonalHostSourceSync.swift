import CryptoKit
import Darwin
import Foundation

struct PersonalHostSourceExport: Sendable {
    let content: PersonalHostSourceContent
    let file: FileHandle?
    let size: Int
    let expectedHash: String

    init(content: PersonalHostSourceContent, attachment: (file: FileHandle, info: stat)?, expectedHash: String = "") {
        self.expectedHash = expectedHash
        self.content = content
        file = attachment?.file
        size = Int(attachment?.info.st_size ?? 0)
    }

    func manifest(for item: PersonalHostSourceItem, sequence: Int) throws -> (PersonalHostSourceManifest, Data) {
        try content.validate(for: item.source, hasFile: file != nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try encoder.encode(content)
        var digest = ""
        if let file {
            var hash = SHA256()
            var remaining = size
            while remaining > 0 {
                try Task.checkCancellation()
                guard let data = try file.read(upToCount: min(remaining, LibraryReader.blockSize)), !data.isEmpty
                else { throw LinkFailure() }
                hash.update(data: data)
                remaining -= data.count
            }
            digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard try file.seekToEnd() == UInt64(size), expectedHash.isEmpty || expectedHash.lowercased() == digest
            else { throw LinkFailure(String(localized: "附件已变化。")) }
        }
        let manifest = PersonalHostSourceManifest(source: item.source, id: item.key, sequence: sequence,
            contentBytes: body.count, fileBytes: size, contentHash: PersonalHostSourceManifest.hash(body), fileHash: digest)
        try manifest.validate()
        return (manifest, body)
    }

    func packet(_ manifest: PersonalHostSourceManifest, body: Data, offset: Int) throws -> PersonalHostSourcePacket {
        let end = min(offset + PersonalHostSourcePacket.chunk, manifest.size)
        var data = offset < body.count ? body[offset..<min(end, body.count)] : Data()
        if end > body.count {
            guard let file else { throw LinkFailure() }
            let start = max(0, offset - body.count)
            let count = end - body.count - start
            try file.seek(toOffset: UInt64(start))
            guard let bytes = try file.read(upToCount: count), bytes.count == count else { throw LinkFailure() }
            data.append(bytes)
        }
        return PersonalHostSourcePacket(manifest: manifest, offset: offset, data: data)
    }
}

extension LocalStore {
    func sourceExport(_ item: PersonalHostSourceItem) throws -> PersonalHostSourceExport {
        let row = try checkSource(item)
        if item.media {
            let path = row[item.motion ? "live_path" : "path"]
            let filename = (path as NSString).lastPathComponent
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  PersonalHostSource.fileType(filename) == (item.motion ? .videos : item.source),
                  let time = Dates.sql.date(from: row["local_time"])?.timeIntervalSince1970
            else { throw LinkFailure(String(localized: "照片原件不可用。")) }
            let url = FolderFiles.diskURL(Library.media.resolvingSymlinksInPath()).appendingPathComponent(path)
            let attachment = try LibrarySnapshot.openOriginal(url)
            let event = Event(row)
            let content = PersonalHostSourceContent(title: event.title + (item.motion ? " · 实况视频" : ""),
                text: "", note: event.mediaNote, tags: [], created: time, updated: time, occurred: time,
                duration: event.duration, timeSource: event.timeSource, filename: filename, motion: item.motion)
            return .init(content: content, attachment: attachment, expectedHash: item.motion ? "" : row["sha256"])
        }
        let a = try archive()
        guard let c = try a.get(item.original), c.itemID == row["item_id"], c.itemVersion == Int(row["version"]),
              c.url.isEmpty, c.attachment.isEmpty == (c.blobPath ?? "").isEmpty else { throw LinkFailure() }
        let content = PersonalHostSourceContent(title: c.title, text: c.text, note: c.note, tags: c.tags,
            created: c.created, updated: c.updated, occurred: c.occurred, duration: c.duration,
            timeSource: c.timeSource, filename: c.attachment)
        return try .init(content: content, attachment: c.attachment.isEmpty ? nil : LibrarySnapshot.openBlob(c.blobPath ?? ""))
    }
}

enum PersonalHostSourceSync {
    struct Interrupted: Error {}
    struct Denied: Error {}
    typealias Send = @Sendable (PersonalHostSourcePacket) async throws -> PersonalHostSourceReceipt

    static func deliver(_ item: PersonalHostSourceItem, to peer: UUID, store: LocalStore,
                        send: Send) async throws -> Date {
        let sequence = try await store.beginSource(item, peer: peer)
        let original = try await store.sourceExport(item)
        defer { try? original.file?.close() }
        let (manifest, body) = try original.manifest(for: item, sequence: sequence)
        var offset = 0
        // A retry starts at zero and the authenticated receiver returns its
        // actual contiguous offset. Bound rewinds even for a faulty receiver.
        var rewinds = 0
        while offset < manifest.size {
            try Task.checkCancellation()
            let packet = try original.packet(manifest, body: body, offset: offset)
            _ = try await store.checkSource(item)
            try Task.checkCancellation()
            let receipt = try await send(packet)
            try Task.checkCancellation()
            try receipt.check(packet)
            if receipt.committed {
                return try await store.confirmSource(item, peer: peer, sequence: sequence)
            }
            if receipt.next < offset {
                guard rewinds == 0 else { throw LinkFailure() }
                rewinds += 1
            }
            offset = receipt.next
        }
        throw LinkFailure()
    }

    static func run(peer: PersonalHostPeer, accepted: Set<PersonalHostSource>?, store: LocalStore,
                    publish: @MainActor @Sendable ([PersonalHostSource: PersonalHostSourceStatus]) -> Void,
                    send: Send) async throws {
        let plans = try await store.sourcePlans(for: peer)
        var statuses = plans.mapValues(\.status)
        var enabled = Set<PersonalHostSource>()
        for (source, plan) in plans where plan.status.issue.isEmpty {
            if accepted?.contains(source) == true { enabled.insert(source) }
            else { statuses[source]?.issue = accepted == nil ? String(localized: "请升级主机或检查连接。") : String(localized: "请在主机开放此设备的接收权限。") }
        }
        await publish(statuses)

        // Interleave source batches without rescanning an entire gallery for
        // each batch. The source and its revision are still checked per block.
        let count = enabled.compactMap { plans[$0]?.queue.count }.max() ?? 0
        for start in stride(from: 0, to: count, by: 16) {
            for source in PersonalHostSource.allCases where enabled.contains(source) {
                guard let plan = plans[source] else { continue }
                for item in plan.queue.dropFirst(start).prefix(16) {
                    try Task.checkCancellation()
                    do {
                        let date = try await deliver(item, to: peer.id, store: store, send: send)
                        statuses[source]?.pending? -= 1
                        statuses[source]?.confirmed? += 1
                        statuses[source]?.lastReceipt = date
                    } catch is Interrupted {
                        try? await store.retrySourceFirst(item, peer: peer.id)
                        statuses[source]?.issue = String(localized: "主机连接中断，将自动续传。")
                        await publish(statuses)
                        return
                    } catch is Denied {
                        statuses[source]?.issue = String(localized: "主机已停止接收此来源。")
                        enabled.remove(source)
                        await publish(statuses)
                        break
                    } catch {
                        try Task.checkCancellation()
                        statuses[source]?.issue = String(localized: "部分原件未送达，请检查附件和主机副本。将自动重试。")
                    }
                    await publish(statuses)
                }
            }
        }
    }
}
