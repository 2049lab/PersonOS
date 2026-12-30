import Foundation

/// iCloud holds separate, explicitly selected text copies. Record names never contain local IDs.
struct AppleNote: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var title, text, source: String
    let created: Date
    var updated: Date
}

struct AppleRevision: Codable, Equatable, Identifiable, Sendable {
    let id, version: UUID
    let note: AppleNote?

    init(id: UUID, note: AppleNote?) {
        self.id = id
        self.version = UUID()
        self.note = note
    }

    func validate() throws {
        if let note {
            guard note.id == id, !note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  note.title.utf8.count <= 2048, note.source.utf8.count <= 2048,
                  note.text.utf8.count <= 400_000 else { throw AppleSyncError.invalid }
        }
    }
}

struct AppleEdit: Codable, Equatable, Identifiable, Sendable {
    var base: UUID?
    var next: AppleRevision
    var id: UUID { next.id }
}

/// Keep an independent remote shadow. Neither device clocks nor arrival order resolve conflicts.
struct AppleReplica: Codable, Equatable, Sendable {
    var cursor: Data?
    private(set) var remote = [UUID: AppleRevision]()
    private(set) var queue = [UUID: AppleEdit]()

    var notes: [AppleNote] {
        remote.merging(queue.mapValues(\.next)) { _, local in local }.values.compactMap(\.note)
            .sorted { ($0.updated, $0.id.uuidString) > ($1.updated, $1.id.uuidString) }
    }

    var conflicts: [AppleEdit] {
        queue.values.filter { remote[$0.id]?.version != $0.base }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    var ready: [AppleEdit] {
        queue.values.filter { remote[$0.id]?.version == $0.base }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    mutating func enqueue(_ revision: AppleRevision) throws {
        try revision.validate()
        let id = revision.id
        if var pending = queue[id] {
            guard pending.base == remote[id]?.version else { throw AppleSyncError.changed }
            pending.next = revision
            queue[id] = pending
        } else {
            queue[id] = AppleEdit(base: remote[id]?.version, next: revision)
        }
    }

    mutating func cancel(_ edit: AppleEdit) throws {
        guard queue[edit.id] == edit, remote[edit.id]?.version == edit.base else {
            throw AppleSyncError.changed
        }
        queue[edit.id] = nil
    }

    /// A tombstone erases the entire text and keeps only the IDs needed for conditional writes.
    mutating func merge(_ updates: [AppleRevision], removed: [UUID] = [], full: Bool = false) {
        if full { remote.removeAll() }
        for id in removed { remote[id] = nil }
        for value in updates { remote[value.id] = value }
        for (id, edit) in queue {
            if remote[id] == edit.next || (edit.next.note == nil && remote[id]?.note == nil) {
                queue[id] = nil
            }
        }
    }

    enum Resolution { case local, remote, both }

    mutating func resolve(_ conflict: AppleEdit, against version: UUID?, using choice: Resolution) throws {
        guard queue[conflict.id] == conflict, remote[conflict.id]?.version == version,
              conflict.base != version else { throw AppleSyncError.changed }
        switch choice {
        case .local:
            queue[conflict.id] = AppleEdit(base: version, next: conflict.next)
        case .remote:
            queue[conflict.id] = nil
        case .both:
            guard let note = conflict.next.note else { throw AppleSyncError.invalid }
            let copy = AppleNote(id: UUID(), title: note.title, text: note.text, source: note.source,
                                 created: note.created, updated: Date())
            try enqueue(AppleRevision(id: copy.id, note: copy))
            queue[conflict.id] = nil
        }
    }
}

enum AppleSyncError: LocalizedError {
    case unavailable, account, switched, invalid, changed, locked, staleZone

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "当前安装包未启用 iCloud 容器。")
        case .account: String(localized: "请登录 iCloud 并允许 PersonOS 使用 iCloud。")
        case .switched: String(localized: "iCloud 账号已变化。已暂停同步，原账号的待同步内容留在此设备。")
        case .invalid: String(localized: "无法读取这条资料，请检查标题、正文或应用版本。")
        case .changed: String(localized: "资料已变更，请重新查看。")
        case .locked: String(localized: "无法解锁或保存本机同步资料，请检查设备与钥匙串。")
        case .staleZone: String(localized: "iCloud 数据区已移除或密钥已重置，已保留本机改动。")
        }
    }
}
