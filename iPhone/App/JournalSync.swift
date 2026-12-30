import CryptoKit
import Foundation

extension LinkedMac {
    /// This opaque local identifier is never a credential or a network destination.
    var journalPeer: String { Data(SHA256.hash(data: key)).base64EncodedString() }
}

/// Keeping the pending flag in the note's atomic write makes offline saves durable even on termination.
struct JournalBinding: Codable, Equatable {
    let peer: String
    let remoteID: String
    var version: Int64 = 0
    var dirty = true
    var conflict: String?
    var restoreFrom: Double?
    var pendingDraft: Bool?
}

extension HandNote {
    mutating func enroll(_ mac: LinkedMac) {
        guard binding == nil, !text.isEmpty else { return }
        binding = JournalBinding(peer: mac.journalPeer, remoteID: "iphone-" + id.uuidString)
    }

    func change(for peer: String) -> JournalChange? {
        guard let link = binding, link.peer == peer, link.dirty else { return nil }
        let marker = JournalChange(id: link.remoteID, version: link.version, text: "", created: 0)
        if let deletedAt {
            return link.version > 0 ? marker.deleting(at: deletedAt) : nil
        }
        if let stamp = link.restoreFrom { return marker.deleting(at: stamp).restoring() }
        guard link.conflict == nil, !text.isEmpty, text.unicodeScalars.count <= JournalChange.maxLength else { return nil }
        return JournalChange(id: link.remoteID, version: link.version, text: text, created: created.timeIntervalSince1970)
    }

    mutating func merge(_ incoming: JournalChange, sent: JournalChange? = nil) {
        guard var link = binding, link.remoteID == incoming.id, incoming.version >= link.version else { return }
        if incoming.removed == true {
            // Pre-trash builds used an untimed removal to detach the surviving copy.
            guard let stamp = incoming.deletedAt else { binding = nil; return }
            if incoming.version == link.version && sent == nil { return }
            link.version = incoming.version
            if link.restoreFrom != stamp {
                if deletedAt == nil && link.restoreFrom == nil { link.pendingDraft = link.dirty }
                deletedAt = stamp
                if photoDelivery?.saved == false { photoDelivery = nil }
                link.restoreFrom = nil
                link.dirty = false
                if link.pendingDraft != true, !incoming.text.isEmpty, text != incoming.text {
                    text = incoming.text
                    revision = UUID()
                }
            }
            binding = link
            return
        }

        if deletedAt != nil {
            guard incoming.version > link.version else { return }
            // Only advance a pending deletion over our own earlier create/edit.
            // A newer Mac version can be a restore whose deletion receipt was lost.
            if link.dirty && (link.version == 0 || (sent?.text.isEmpty == false && sent?.text == incoming.text)) {
                link.version = incoming.version
                binding = link
                return
            }
            deletedAt = nil
            link.dirty = link.pendingDraft == true
        } else if let stamp = link.restoreFrom {
            guard sent?.restoreFrom == stamp || incoming.version > link.version else { return }
            link.restoreFrom = nil
            link.dirty = link.pendingDraft == true
        } else if incoming.version == link.version {
            if sent != nil, incoming.text == text {
                link.dirty = false
                link.conflict = nil
                binding = link
            }
            return
        }
        link.pendingDraft = nil
        link.version = incoming.version
        if text == incoming.text {
            link.dirty = false
            link.conflict = nil
        } else if sent?.text == incoming.text {
            link.dirty = true
        } else if link.dirty {
            link.conflict = incoming.text
        } else {
            text = incoming.text
            revision = UUID()
        }
        binding = link
    }
}

struct ExpiredJournal: Codable {
    let peer: String
    let change: JournalChange
}

struct JournalCheckpoint: Codable {
    let peer: String
    var version: Int64 = 0
    var paused = false
    var excluded = Set<String>()
}

extension NoteLibrary {
    /// Drop all content on expiry. An offline removal still needs a receipt from its own Mac.
    func expire(_ note: HandNote) throws {
        if let link = note.binding, let change = note.change(for: link.peer), change.removed == true {
            let marker = folder.appending(path: note.id.uuidString + ".tombstone")
            try JSONEncoder().encode(ExpiredJournal(peer: link.peer, change: change))
                .write(to: marker, options: [.atomic, .completeFileProtection])
        }
        try delete(note)
    }

    func retirements(for peer: String) throws -> [(URL, JournalChange)] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try files.filter { $0.pathExtension == "tombstone" }.compactMap { url in
            let entry = try JSONDecoder().decode(ExpiredJournal.self, from: Data(contentsOf: url))
            guard entry.peer == peer, entry.change.removed == true else { return nil }
            return (url, entry.change)
        }
    }

    private var checkpointURL: URL { folder.appending(path: ".paired-journals") }

    func checkpoint(for peer: String) throws -> JournalCheckpoint {
        if FileManager.default.fileExists(atPath: checkpointURL.path) {
            let saved = try JSONDecoder().decode(JournalCheckpoint.self, from: Data(contentsOf: checkpointURL))
            if saved.peer == peer { return saved }
        }
        return JournalCheckpoint(peer: peer)
    }

    func checkpoint(_ state: JournalCheckpoint) throws {
        try JSONEncoder().encode(state).write(to: checkpointURL, options: [.atomic, .completeFileProtection])
    }

    /// Persist each note first. Replaying a page after an interruption is harmless.
    func receive(_ changes: [JournalChange], peer: String, sent: JournalChange? = nil) throws -> Bool {
        var state = try checkpoint(for: peer)
        guard !state.paused else { return false }
        var changed = false
        let snapshot = try load()
        guard snapshot.unreadable == 0 else { throw LinkFailure("部分手记无法读取，同步已暂停。") }
        var notes = snapshot.notes + snapshot.deleted
        for row in changes {
            guard row.version > 0, !row.id.isEmpty, row.text.unicodeScalars.count <= JournalChange.maxLength,
                  row.removed == true || (!row.text.isEmpty && row.created > 0 && row.created.isFinite) else {
                throw LinkFailure("Mac 手记数据无效。")
            }
            if let stamp = row.deletedAt {
                guard row.removed == true, stamp > 0, stamp <= Date().timeIntervalSince1970 + 300 else {
                    throw LinkFailure("手记删除时间无效。")
                }
            }
            if sent == nil {
                guard row.version > state.version else { continue }
                state.version = row.version
            }
            guard !state.excluded.contains(row.id) else { continue }
            if let i = notes.firstIndex(where: { $0.binding?.peer == peer && $0.binding?.remoteID == row.id }) {
                var copy = notes[i]
                if row.purged == true, row.removed == true, row.version > (copy.binding?.version ?? 0) {
                    try delete(copy)
                    notes.remove(at: i)
                    changed = true
                    continue
                }
                copy.merge(row, sent: sent)
                if copy != notes[i] {
                    try save(copy)
                    notes[i] = copy
                    changed = true
                }
            } else if sent == nil, row.purged != true, !row.text.isEmpty, row.created > 0,
                      row.removed != true || (row.deletedAt ?? 0) + JournalChange.retention > Date().timeIntervalSince1970 {
                // A deliberate manual export from an older build can already exist locally.
                let prior = notes.firstIndex { $0.binding == nil && "iphone-" + $0.exportID.uuidString == row.id && $0.text == row.text }
                var note = prior.map { notes[$0] } ?? HandNote(id: UUID(), created: Date(timeIntervalSince1970: row.created), text: row.text)
                note.deletedAt = row.deletedAt
                note.binding = JournalBinding(peer: peer, remoteID: row.id, version: row.version, dirty: false)
                try save(note)
                if let prior { notes[prior] = note } else { notes.append(note) }
                changed = true
            }
        }
        if sent == nil { try checkpoint(state) }
        return changed
    }
}

/// Only the journal endpoint is used here. This runs independently of the UI's approval session.
@MainActor enum JournalSync {
    static func run(library: NoteLibrary, key: PairingKey, session: PhoneSession?) async {
        var delay = 2
        while !Task.isCancelled {
            do {
                guard let mac = try key.load() else { return }
                if try await exchange(mac: mac, library: library, key: key, session: session) { continue }
                delay = 4
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                session?.journalContact = false
                session?.journalProblem = error.localizedDescription
                delay = min(30, delay * 2)
            }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }

    /// Bound each wake. Every acknowledgement and page is committed before advancing.
    @discardableResult
    static func exchange(mac: LinkedMac, library: NoteLibrary, key: PairingKey, session: PhoneSession?) async throws -> Bool {
        let peer = mac.journalPeer
        let state = try library.checkpoint(for: peer)
        guard !state.paused else { return false }
        let notes: [HandNote]
        if let session {
            notes = session.notes + session.deleted
        } else {
            let snapshot = try library.load()
            notes = snapshot.notes + snapshot.deleted
        }
        let queued = notes.compactMap { $0.change(for: peer) }
        func check() throws {
            try Task.checkCancellation()
            guard session?.closed != true, try key.load()?.journalPeer == peer,
                  try !library.checkpoint(for: peer).paused else { throw CancellationError() }
        }
        let expired = try library.retirements(for: peer)
        for (url, update) in expired.prefix(12) {
            try check()
            let ack = try await mac.putJournal(update)
            try check()
            guard ack.id == update.id, ack.version >= update.version else { throw LinkFailure("手记删除未确认。") }
            try FileManager.default.removeItem(at: url)
        }
        for update in queued.prefix(12) {
            try check()
            let ack = try await mac.putJournal(update)
            try check()
            if try library.receive([ack], peer: peer, sent: update) { try session?.reloadNotes() }
        }
        try check()
        let rows = try await mac.journalChanges(after: state.version)
        try check()
        if !rows.isEmpty, try library.receive(rows, peer: peer) { try session?.reloadNotes() }
        session?.journalProblem = nil
        session?.journalContact = true
        return rows.count == JournalChange.pageSize || queued.count > 12 || expired.count > 12
    }
}
