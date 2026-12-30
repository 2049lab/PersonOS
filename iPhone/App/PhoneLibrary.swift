import Foundation
import Security

struct HandNote: Identifiable, Codable, Equatable {
    let id: UUID
    let created: Date
    var text: String
    // Retrying an export reuses the same key. An edit never overwrites another device's copy.
    var revision: UUID?
    var binding: JournalBinding?
    var deletedAt: Double?
    var attachment: JournalAttachment?
    var photoDelivery: PhotoDelivery?
    var exportID: UUID { revision ?? id }

    var title: String {
        guard let first = text.split(whereSeparator: \.isNewline).first else { return attachment?.name ?? "" }
        return String(first.prefix(44))
    }
    var item: LinkedItem {
        LinkedItem(id: id.uuidString, kind: "note", title: title, text: text,
                   source: "此 iPhone", created: created.timeIntervalSince1970)
    }
}

/// The private journal and its paired notes. General search results are never persisted.
struct NoteLibrary {
    let folder: URL
    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Journal", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    private func prepareDirectory() throws {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
    }

    /// The locked editor can append one newly typed note without listing existing files.
    func capture(_ text: String, paired: LinkedMac? = nil) throws {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw LinkFailure("请先输入内容。") }
        try prepareDirectory()
        var note = HandNote(id: UUID(), created: .now, text: body)
        if let paired, try !checkpoint(for: paired.journalPeer).paused { note.enroll(paired) }
        try save(note)
    }

    func load(now: Double = Date().timeIntervalSince1970) throws -> (notes: [HandNote], deleted: [HandNote], unreadable: Int) {
        try prepareDirectory()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var notes: [HandNote] = []
        var deleted: [HandNote] = []
        var seen = Set<UUID>()
        var unreadable = 0
        for file in files where file.pathExtension == "json" || file.pathExtension == "entry" {
            do {
                if file.pathExtension == "entry" {
                    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
                    guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                        unreadable += 1
                        continue
                    }
                }
                let record = metadata(file)
                let values = try record.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    unreadable += 1
                    continue
                }
                let note = try JSONDecoder().decode(HandNote.self, from: Data(contentsOf: record))
                guard file.lastPathComponent == location(note).lastPathComponent,
                      seen.insert(note.id).inserted else {
                    unreadable += 1
                    continue
                }
                if let stamp = note.deletedAt {
                    if stamp + JournalChange.retention <= now {
                        try expire(note)
                    } else {
                        deleted.append(note)
                    }
                } else {
                    notes.append(note)
                }
            } catch {
                // Isolate an unreadable note without replacing it or hiding the rest of the journal.
                unreadable += 1
            }
        }
        return (notes.sorted { $0.created > $1.created },
                deleted.sorted { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }, unreadable)
    }

    func save(_ note: HandNote) throws {
        try JSONEncoder().encode(note).write(to: metadata(location(note)), options: [.atomic, .completeFileProtection])
    }

    func delete(_ note: HandNote) throws { try FileManager.default.removeItem(at: location(note)) }

    func location(_ note: HandNote) -> URL {
        if note.attachment != nil {
            return folder.appending(path: note.id.uuidString + ".entry", directoryHint: .isDirectory)
        }
        return folder.appending(path: note.id.uuidString + ".json")
    }

    private func metadata(_ file: URL) -> URL {
        file.pathExtension == "entry" ? file.appending(path: "note.json") : file
    }
}

struct PairingKey {
    var service = "com.personos.ios.local-link"
    private var attributes: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: "pairedMac",
         kSecAttrService as String: service]
    }

    func load() throws -> LinkedMac? {
        var query = attributes
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let mac = try? JSONDecoder().decode(LinkedMac.self, from: data), mac.valid else {
            throw LinkFailure("无法读取配对信息，请移除后重新连接。")
        }
        return mac
    }

    func store(_ mac: LinkedMac) throws {
        var record = attributes
        record[kSecValueData as String] = try JSONEncoder().encode(mac)
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else {
            throw LinkFailure("无法保存到钥匙串，请检查锁屏密码和配对状态。")
        }
    }

    /// Rotate only the route returned by the authenticated Mac. Never recreate a removed pairing.
    func replace(_ previous: LinkedMac, relay: LinkRelay?) throws -> LinkedMac {
        try update(previous) { $0.relay = relay }
    }

    func replace(_ previous: LinkedMac, privateHost: String?) throws -> LinkedMac {
        try update(previous) { $0.privateHost = privateHost }
    }

    private func update(_ previous: LinkedMac, change: (inout LinkedMac) -> Void) throws -> LinkedMac {
        guard let saved = try load(), saved.key == previous.key, saved.relay == previous.relay,
              saved.privateHost == previous.privateHost else {
            throw LinkFailure("配对已经变化，请重新解锁。")
        }
        var updated = saved
        change(&updated)
        guard updated.valid else { throw LinkFailure("无法使用新的跨网络地址。") }
        let changes = [kSecValueData as String: try JSONEncoder().encode(updated)]
        guard SecItemUpdate(attributes as CFDictionary, changes as CFDictionary) == errSecSuccess else {
            throw LinkFailure("无法更新配对信息，请稍后重试。")
        }
        return updated
    }

    func remove() throws {
        let status = SecItemDelete(attributes as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw LinkFailure("无法移除配对信息，请重试。")
        }
    }
}
