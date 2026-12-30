import LocalAuthentication
import Observation
import Foundation

/// Scoped to one unlock. A late network reply must not affect the next device or session.
@MainActor @Observable
final class PhoneSession {
    let health = HealthConnection()
    private let library: NoteLibrary
    private let key: PairingKey
    private(set) var notes: [HandNote] = []
    private(set) var deleted: [HandNote] = []
    private(set) var tagPaths: [String] = []
    private(set) var tagError: String?
    private var macTags: [String] = []
    private(set) var mac: LinkedMac?
    private(set) var pairingError: String?
    private(set) var storageError: String?
    private(set) var journalsPaused = false
    var journalProblem: String?
    var journalContact = false
    private(set) var journalWake = UUID()
    private(set) var photoWake = UUID()
    private(set) var photoIssues: [UUID: String] = [:]
    private var unpairing = false
    var syncsNotes: Bool { mac != nil && !journalsPaused }
    var journalPeer: String? { mac?.journalPeer }
    var pendingJournals: Int {
        guard let journalPeer else { return 0 }
        return notes.filter { $0.binding?.peer == journalPeer && $0.binding?.dirty == true }.count
            + deleted.filter { $0.change(for: journalPeer) != nil }.count
    }
    private var canSave = false
    private(set) var requests: [LinkedRequest] = []
    private(set) var connectionError: String?
    private(set) var lastContact: Date?
    private(set) var viaRelay = false
    private(set) var viaPrivateHost = false
    private(set) var closed = false
    private(set) var device = UUID()
    private var pollID = UUID()
    private var auth: LAContext?

    init(library: NoteLibrary = .init(), key: PairingKey = .init()) {
        self.library = library
        self.key = key
        do {
            let snapshot = try library.load()
            notes = snapshot.notes
            deleted = snapshot.deleted
            canSave = true
            if snapshot.unreadable > 0 {
                storageError = "有 \(snapshot.unreadable) 条手记无法读取，原文件仍保留。"
            }
        } catch { storageError = "本机手记读取失败，请检查设备存储空间后重新解锁。" }
        updateTags()
        do {
            mac = try key.load()
            if let mac { journalsPaused = try library.checkpoint(for: mac.journalPeer).paused }
        } catch {
            journalsPaused = true
            pairingError = error.localizedDescription
        }
    }

    func reloadNotes() throws {
        guard !closed else { throw CancellationError() }
        let snapshot = try library.load()
        notes = snapshot.notes
        deleted = snapshot.deleted
        updateTags()
    }

    func setJournalSync(_ enabled: Bool) throws {
        guard !closed, let mac else { throw CancellationError() }
        var state = try library.checkpoint(for: mac.journalPeer)
        state.paused = !enabled
        try library.checkpoint(state)
        journalsPaused = state.paused
        journalWake = UUID()
        journalProblem = nil
    }

    func resolve(_ note: HandNote, useMac: Bool) throws {
        guard !closed, let index = notes.firstIndex(of: note), var link = note.binding,
              link.peer == journalPeer, let remote = link.conflict else { throw LinkFailure("手记已变化，请重新查看。") }
        var chosen = note
        if useMac { chosen.text = remote; chosen.revision = UUID() }
        link.conflict = nil
        link.dirty = !useMac
        chosen.binding = link
        try library.save(chosen)
        notes[index] = chosen
        journalWake = UUID()
        updateTags()
    }

    func save(_ text: String, replacing original: HandNote? = nil, attachment: JournalImport? = nil,
              localOnly: Bool = false) throws {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !closed, canSave, !body.isEmpty || attachment != nil || original?.attachment != nil else {
            throw LinkFailure("未能保存手记。")
        }
        if let original {
            guard attachment == nil else { throw LinkFailure("请新建手记保存附件。") }
            guard let index = notes.firstIndex(where: { $0.id == original.id && $0.revision == original.revision }) else {
                throw LinkFailure("手记已变化，请先保留草稿并重新查看。")
            }
            var updated = notes[index]
            updated.text = body
            updated.revision = UUID()
            updated.binding?.dirty = true
            if updated.binding?.restoreFrom != nil { updated.binding?.pendingDraft = true }
            try library.save(updated)
            notes[index] = updated
        } else {
            var note = HandNote(id: UUID(), created: .now, text: body)
            if !localOnly, syncsNotes, let mac { note.enroll(mac) }
            if let attachment { note = try library.save(note, importing: attachment) }
            else { try library.save(note) }
            notes.insert(note, at: 0)
        }
        updateTags()
        if syncsNotes && !localOnly { journalWake = UUID() }
    }

    func attachmentURL(_ note: HandNote) throws -> URL {
        guard !closed, notes.contains(note) else { throw LinkFailure("请解锁后重新查看手记。") }
        return try library.attachmentURL(note)
    }

    func remove(_ note: HandNote) throws {
        guard !closed else { throw CancellationError() }
        guard notes.contains(note) else { throw LinkFailure("手记已变化，请重新查看。") }
        var copy = note
        if let link = copy.binding { copy.binding?.pendingDraft = link.dirty && link.restoreFrom == nil || link.pendingDraft == true }
        if copy.photoDelivery?.saved == false { copy.photoDelivery = nil; photoWake = UUID() }
        copy.deletedAt = Date().timeIntervalSince1970
        copy.binding?.dirty = true
        copy.binding?.restoreFrom = nil
        try library.save(copy)
        try reloadNotes()
        journalWake = UUID()
    }

    func restore(_ note: HandNote) throws {
        guard !closed, let stamp = note.deletedAt, deleted.contains(note),
              stamp + JournalChange.retention > Date().timeIntervalSince1970 else {
            throw LinkFailure("手记已恢复或已到保留期限。")
        }
        var copy = note
        copy.deletedAt = nil
        copy.binding?.dirty = true
        if let link = copy.binding, link.version > 0 { copy.binding?.restoreFrom = stamp }
        try library.save(copy)
        try reloadNotes()
        journalWake = UUID()
    }

    func close() {
        closed = true
        health.close()
        auth?.invalidate()
        clearDevice()
        notes.removeAll()
        deleted.removeAll()
        tagPaths = []
    }

    private func clearDevice() {
        photoWake = UUID()
        photoIssues = [:]
        device = UUID()
        requests = []
        mac = nil
        journalsPaused = false
        journalWake = UUID()
        journalContact = false
        journalProblem = nil
        lastContact = nil
        viaRelay = false
        viaPrivateHost = false
        connectionError = nil
        pairingError = nil
        macTags = []
        tagError = nil
        updateTags()
    }

    func allowComputer(_ request: ComputerRequest, browse: Bool, collect: Bool) async throws {
        let identity = device
        guard let mac, auth == nil, !closed, browse || collect else { throw LinkFailure() }
        let context = LAContext()
        auth = context
        defer { context.invalidate(); auth = nil }
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                    localizedReason: "允许这台 Mac 连接个人主机"),
              !closed, device == identity, !Task.isCancelled, request.expires > Date()
        else { throw LinkFailure("配对请求已过期或取消。") }
        try await mac.linkComputer(request.code, rights: (browse ? ["browse"] : []) + (collect ? ["collect"] : []))
        guard !closed, device == identity else { throw CancellationError() }
    }

    func pair(_ code: String) async throws {
        let identity = device
        guard mac == nil, !closed else { throw CancellationError() }
        let linked = try await LinkedMac.pair(code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            guard !closed, identity == device, !Task.isCancelled else { throw CancellationError() }
            try key.store(linked)
        } catch {
            try? await linked.disconnect()
            throw error
        }
        clearDevice()
        mac = linked
    }

    /// Offline removal forgets the credential here. The user is told to revoke the other end.
    func unpair() async throws -> Bool {
        guard !closed, !unpairing else { throw CancellationError() }
        unpairing = true
        photoWake = UUID()
        defer { unpairing = false; photoWake = UUID() }
        // Stop before the first network suspension. A fresh pairing always has a different peer.
        for note in notes where note.photoDelivery?.peer == journalPeer && note.photoDelivery?.saved == false {
            do { try choosePhoto(note, device: device, send: false) }
            catch { storageError = "未能清理旧配对的发送记录，新配对不会接收这些照片。" }
        }
        let identity = device
        let revoked: Bool
        if let mac {
            do { try await mac.disconnect(); revoked = true }
            catch { revoked = false }
        } else { revoked = false }
        guard !closed, identity == device else { throw CancellationError() }
        try key.remove()
        clearDevice()
        return revoked
    }

    private func updateTags() {
        let paths = notes.flatMap { ContextTags.paths(in: $0.text) } + macTags
        var known: Set<String> = []
        tagPaths = paths.flatMap(ContextTags.lineage).filter { known.insert($0.lowercased()).inserted }.sorted()
    }

    func refreshTags() async {
        guard let mac, !closed else { return }
        let identity = device
        do {
            let paths = try await mac.tags()
            guard !Task.isCancelled, identity == device else { return }
            macTags = paths
            tagError = nil
        } catch {
            guard !Task.isCancelled, identity == device else { return }
            macTags = []
            tagError = error.localizedDescription
        }
        updateTags()
    }

    func setPrivateHost(_ address: String?) async throws {
        guard let mac, !closed else { throw CancellationError() }
        if let address, !LinkedMac.acceptsPrivateHost(address) {
            throw LinkFailure("请填写有效的内网或 VPN IPv4 地址。")
        }
        self.mac = try key.replace(mac, privateHost: address)
        pollID = UUID()
        await refresh()
    }

    func refresh() async {
        guard let mac, !closed else { return }
        let identity = device, poll = UUID()
        pollID = poll
        do {
            let result = try await mac.status()
            guard !Task.isCancelled, identity == device, poll == pollID else { return }
            if mac.relay != result.relay {
                self.mac = try key.replace(mac, relay: result.relay)
            }
            viaRelay = result.remote
            viaPrivateHost = result.viaPrivateHost
            requests = result.requests.filter { $0.expires > Date.now.timeIntervalSince1970 }
            connectionError = nil
            lastContact = .now
        } catch {
            guard !Task.isCancelled, identity == device, poll == pollID else { return }
            requests = []
            if !macTags.isEmpty {
                macTags = []
                updateTags()
            }
            tagError = error.localizedDescription
            connectionError = error.localizedDescription
        }
    }

    func respond(_ request: LinkedRequest, selected: Set<String>, reportEmpty: Bool = false) async throws {
        let identity = device
        guard let mac, auth == nil, !closed else { throw LinkFailure("无法处理这条请求。") }
        let choice = try ApprovalChoice(request, selected: selected, reportEmpty: reportEmpty)
        if choice.requiresAuthentication {
            let context = LAContext()
            context.localizedFallbackTitle = ""
            context.touchIDAuthenticationAllowableReuseDuration = 0
            auth = context
            defer { context.invalidate(); auth = nil }
            let allowed = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reportEmpty ? "告知申请方没有匹配的资料" : "允许本次读取勾选的 \(choice.allowed.count) 条资料")
            guard allowed else { throw LinkFailure("验证未通过。") }
        }
        guard !Task.isCancelled, identity == device, !closed, choice.isCurrent(in: requests) else {
            throw LinkFailure("请求已变化、过期或由其他设备处理。")
        }
        if reportEmpty {
            try await mac.reportEmpty(id: request.id)
        } else {
            try await mac.decide(id: request.id, allowed: choice.allowed)
        }
        guard identity == device else { return }
        pollID = UUID()
        requests.removeAll { $0.id == request.id }
    }
}

/// A selection is tied to the exact preview, including its text, not just to a request ID.
struct ApprovalChoice {
    let request: LinkedRequest
    let allowed: [String]
    let requiresAuthentication: Bool

    init(_ request: LinkedRequest, selected: Set<String>, reportEmpty: Bool = false) throws {
        self.request = request
        let ids = request.items.map(\.id)
        guard !reportEmpty || ids.isEmpty, selected.isSubset(of: ids), ids.count == Set(ids).count else {
            throw LinkFailure("资料列表已变化，请重新查看。")
        }
        allowed = ids.filter(selected.contains)
        requiresAuthentication = reportEmpty || !allowed.isEmpty
    }

    func isCurrent(in requests: [LinkedRequest], now: Date = .now) -> Bool {
        guard request.expires > now.timeIntervalSince1970 else { return false }
        return requests.contains {
            $0.id == request.id && $0.items == request.items && $0.client == request.client &&
            $0.purpose == request.purpose && $0.expires == request.expires &&
            $0.query == request.query && $0.scope == request.scope &&
            $0.identity == request.identity && $0.limit == request.limit
        }
    }
}

extension PhoneSession {
    var editableTagPaths: [String] {
        CloudTagIndex.collect(notes.map(\.text))
    }

    func tagDocuments() -> [TagDocument] {
        notes.map { note in
            TagDocument(id: note.id.uuidString, revision: note.exportID.uuidString, title: note.title,
                        source: "此 iPhone", text: note.text)
        }
    }

    /// The preview cannot grant write access to a paired Mac, shared folder or hosted account.
    func applyTags(_ preview: TagPreview) throws -> TagOutcome {
        guard canSave, !closed else { throw LinkFailure("请解锁后重新整理。") }
        try preview.revalidate(documents: tagDocuments(), directory: editableTagPaths)
        let indexes = Dictionary(uniqueKeysWithValues: notes.indices.map { (notes[$0].id.uuidString, $0) })
        let disk = try library.load()
        let expected = Set(preview.edits.map(\.id))
        let originals = disk.notes.filter { expected.contains($0.id.uuidString) }
        guard originals.count == expected.count,
              originals.allSatisfy({ note in indexes[note.id.uuidString].map { notes[$0] == note } == true }) else {
            throw LinkFailure("本机文件已变化，请重新解锁后再试。")
        }
        var count = 0
        defer { updateTags() }
        for edit in preview.edits {
            guard let index = indexes[edit.id], !Task.isCancelled else {
                return TagOutcome(saved: count, problem: "已停止，其他手记尚未修改。")
            }
            let old = notes[index]
            var item = old
            item.text = edit.after.text
            item.revision = UUID()
            item.binding?.dirty = true
            do { try library.save(item) }
            catch { return TagOutcome(saved: count, problem: "写入中断，请检查存储空间并重新预览。") }
            notes[index] = item
            count += 1
        }
        return TagOutcome(saved: count, problem: nil)
    }

    func hasPairedTag(_ path: String) -> Bool {
        macTags.contains { $0.lowercased() == path.lowercased() }
    }
}

extension PhoneSession {
    func choosePhoto(_ note: HandNote, device expected: UUID, send: Bool) throws {
        guard !closed, expected == device, let mac, let media = note.attachment, media.kind == .image,
              let index = notes.firstIndex(where: { $0.id == note.id && $0.attachment == media &&
                  $0.photoDelivery == note.photoDelivery && $0.deletedAt == nil }),
              !send || !unpairing else { throw LinkFailure("设备或手记已变化，请重新选择。") }
        // Preserve text edits and journal receipts that arrived while the dialog was open.
        var copy = notes[index]
        if send {
            let bytes = try Data(contentsOf: library.attachmentURL(note))
            copy.photoDelivery = try PhotoDelivery(peer: mac.journalPeer, photo: JournalPhoto(id: media.id, bytes: bytes))
        } else {
            guard note.photoDelivery?.peer == mac.journalPeer, note.photoDelivery?.saved == false else { return }
            copy.photoDelivery = nil
        }
        try library.save(copy)
        notes[index] = copy
        photoIssues[media.id] = nil
        photoWake = UUID()
    }

    func deliverPhotos() async {
        guard let mac, !closed, !unpairing else { return }
        let peer = mac.journalPeer, wake = photoWake, identity = device
        while !Task.isCancelled && !closed && wake == photoWake && !unpairing {
            let queued = notes.filter { $0.photoDelivery?.peer == peer && $0.photoDelivery?.saved == false }
            if queued.isEmpty { return }
            for note in queued {
                guard let delivery = note.photoDelivery, let attachment = note.attachment,
                      attachment.id == delivery.photo.id, attachment.kind == .image else { continue }
                func check() throws {
                    try Task.checkCancellation()
                    guard !closed, !unpairing, identity == device, photoWake == wake, journalPeer == peer,
                          notes.contains(where: { $0.id == note.id && $0.photoDelivery == delivery &&
                              $0.attachment == attachment && $0.deletedAt == nil }) else { throw CancellationError() }
                }
                do {
                    try check()
                    guard try key.load()?.journalPeer == peer else { return }
                    let bytes = try Data(contentsOf: library.attachmentURL(note))
                    try await mac.sendPhoto(delivery.photo, bytes: bytes, check: check)
                    try check()
                    guard let index = notes.firstIndex(where: { $0.id == note.id }) else { return }
                    var updated = notes[index]
                    updated.photoDelivery?.saved = true
                    try library.save(updated)
                    notes[index] = updated
                    photoIssues[attachment.id] = nil
                } catch {
                    guard !closed, wake == photoWake, !Task.isCancelled else { return }
                    photoIssues[attachment.id] = "等待直连，确认两端已解锁并更新。可取消发送。"
                }
            }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }
}
