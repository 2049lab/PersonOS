import CloudKit
import Combine
import Foundation

/// The draft and the server version must both be the versions the user reviewed.
struct AppleConflict: Identifiable, Equatable {
    let edit: AppleEdit
    let other: AppleRevision?
    var id: UUID { edit.id }
}

@MainActor final class PersonAppleSync: ObservableObject {
    private static let preference = "poAppleSyncAccountV1"
    @Published private(set) var enabled = false
    @Published private(set) var records: [AppleNote] = []
    @Published private(set) var conflicts: [AppleConflict] = []
    @Published private(set) var busy = false
    @Published private(set) var issue: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var pendingItems = [AppleEdit]()
    var pending: Int { pendingItems.count + conflicts.count }
    private(set) var paths = [String]()
    private var active = false
    private var cache: AppleCache?
    private var drive: AppleDrive?
    @Published private(set) var usingFolder = false
    @Published private(set) var folderName = ""
    private var snapshot = AppleReplica()
    private var generation = 0
    private var poll: Task<Void, Never>?
    private var transfer: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var retryAfter = Date.distantPast
    let available = AppleCloudKit.available

    var ready: Bool { enabled && active && (usingFolder ? drive != nil : cache != nil) }
    var status: String {
        if busy { return usingFolder ? String(localized: "读取文件夹") : String(localized: "同步中") }
        if !enabled { return String(localized: "未开启") }
        if usingFolder && issue != nil { return String(localized: "文件夹读取异常") }
        if usingFolder { return folderName.isEmpty ? String(localized: "请检查文件夹") : String(localized: "文件夹 · \(folderName)") }
        if !conflicts.isEmpty { return String(localized: "\(conflicts.count.formatted()) 条冲突") }
        if pending > 0 { return String(localized: "\(pending.formatted()) 条待同步") }
        if issue != nil { return String(localized: "已暂停") }
        if let lastSync {
            let time = lastSync.formatted(date: .omitted, time: .shortened)
            return String(localized: "上次同步 \(time)")
        }
        return String(localized: "等待同步")
    }

    init() {
        usingFolder = AppleDrive.linked
        enabled = usingFolder || (available && UserDefaults.standard.string(forKey: Self.preference) != nil)
    }

    func start() {
        guard !active else { return }
        active = true
        guard enabled else { return }
        observe()
        refresh()
    }

    func stop() {
        active = false
        clear()
    }

    func disable() {
        if usingFolder {
            do { try AppleDrive.forget() }
            catch { issue = String(localized: "未能移除文件夹授权，请重试。"); return }
            usingFolder = false
        } else {
            UserDefaults.standard.removeObject(forKey: Self.preference)
        }
        enabled = false
        clear()
    }

    private func clear() {
        generation += 1
        poll?.cancel()
        poll = nil
        transfer?.cancel()
        transfer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        busy = false
        issue = nil
        lastSync = nil
        cache = nil
        drive = nil
        folderName = ""
        apply(AppleReplica())
    }

    private func observe() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                let seconds = self?.usingFolder == true ? 30 : 60
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self else { return }
                self.refresh()
            }
        }
        guard !usingFolder else { return }
        observer = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in
                guard let self, self.enabled && self.active else { return }
                self.clear()
                self.issue = AppleSyncError.switched.localizedDescription
                self.observe()
                self.refresh()
            }
        }
    }

    func enable() {
        guard active, !enabled, !busy, available else { return }
        observe()
        refresh(enabling: true)
    }

    func refresh(enabling: Bool = false) {
        guard active, enabled || enabling, !busy else { return }
        if usingFolder {
            readFolder()
            return
        }
        guard available else { return }
        guard Date() >= retryAfter else {
            issue = String(localized: "iCloud 请求受限，请稍后重试。")
            return
        }
        busy = true
        let ticket = generation
        transfer = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == ticket {
                    self.busy = false
                    self.transfer = nil
                }
            }
            do { try await self.synchronize(enabling: enabling) }
            catch {
                if ticket == self.generation, !Task.isCancelled {
                    self.report(error)
                    if !self.enabled {
                        self.poll?.cancel()
                        self.poll = nil
                        if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
                        self.observer = nil
                    }
                }
            }
        }
    }

    /// Selecting a folder grants access to that folder only. Folder contents are never sent to CloudKit.
    func readFolder(selected: URL? = nil) {
        guard active, !busy, selected == nil ? usingFolder : !enabled else { return }
        let ticket = generation
        busy = true
        issue = nil
        transfer = Task { [weak self] in
            guard let self else { return }
            defer {
                if ticket == self.generation { self.busy = false; self.transfer = nil }
            }
            do {
                let folder = try selected.map { try AppleDrive(selected: $0) } ?? AppleDrive.restore()
                let contents = try await folder.contents()
                guard ticket == self.generation, !Task.isCancelled else { return }
                if selected != nil { try folder.remember() }
                self.drive = folder
                self.usingFolder = true
                self.enabled = true
                self.folderName = contents.name
                self.paths = CloudTagIndex.collect(contents.notes.map { $0.title + "\n" + $0.text })
                self.records = contents.notes
                self.lastSync = Date()
                if contents.incomplete > 0 {
                    self.issue = String(localized: "\(contents.incomplete.formatted()) 份文件无法读取。请检查下载状态、格式或文件冲突。")
                }
                self.observe()
            } catch {
                guard ticket == self.generation else { return }
                self.drive = nil
                self.folderName = ""
                self.paths = []
                self.records = []
                self.issue = (error as? AppleDrive.Failure)?.localizedDescription ?? AppleDrive.Failure.io.localizedDescription
            }
        }
    }

    private func synchronize(enabling: Bool) async throws {
        let kit = try AppleCloudKit()
        let owner = try await kit.owner()
        try Task.checkCancellation()
        if !enabling && owner != UserDefaults.standard.string(forKey: Self.preference) {
            throw AppleSyncError.switched
        }
        let storage: AppleCache
        var next: AppleReplica
        if let cache {
            guard cache.owner == owner else { throw AppleSyncError.switched }
            storage = cache
            next = snapshot
        } else {
            do {
                storage = try AppleCache.open(owner: owner)
                next = try storage.load()
            } catch { throw AppleSyncError.locked }
            if enabled { cache = storage; apply(next) }
        }
        next = try await kit.pull(next)
        try Task.checkCancellation()
        while !next.ready.isEmpty {
            let batch = Array(next.ready.prefix(20))
            let receipts = try await kit.push(batch, account: owner)
            try Task.checkCancellation()
            next.merge(receipts)
            guard !Set(batch.map(\.id)).isSubset(of: next.ready.map(\.id)) else { throw AppleSyncError.changed }
        }
        guard try await kit.owner() == owner else { throw AppleSyncError.switched }
        try Task.checkCancellation()
        if next != snapshot || cache == nil { try storage.save(next) }
        if enabling {
            UserDefaults.standard.set(owner, forKey: Self.preference)
            enabled = true
        }
        cache = storage
        if next != snapshot { apply(next) }
        lastSync = Date()
        issue = nil
    }

    private func report(_ error: Error) {
        if let problem = error as? AppleSyncError {
            switch problem {
            case .account, .switched: cache = nil; apply(AppleReplica())
            default: break
            }
            issue = problem.localizedDescription
        } else if let failure = error as? CKError {
            if let wait = failure.retryAfterSeconds { retryAfter = Date().addingTimeInterval(wait) }
            switch failure.code {
            case .notAuthenticated, .accountTemporarilyUnavailable:
                cache = nil
                apply(AppleReplica())
                issue = AppleSyncError.account.localizedDescription
            case .zoneNotFound, .userDeletedZone: issue = AppleSyncError.staleZone.localizedDescription
            case .quotaExceeded: issue = String(localized: "iCloud 空间不足。请清理空间后重试。")
            case .permissionFailure, .missingEntitlement, .badContainer, .badDatabase:
                issue = String(localized: "无法访问 iCloud，请核对容器和签名。")
            default: issue = enabled ? String(localized: "iCloud 暂不可用，恢复连接后将自动重试。") : String(localized: "暂时无法连接 iCloud。")
            }
        } else {
            issue = String(localized: "未能完成 iCloud 同步，请检查连接和本机存储空间。")
        }
    }

    private func apply(_ value: AppleReplica) {
        snapshot = value
        let notes = value.notes
        paths = CloudTagIndex.collect(notes.map { $0.title + "\n" + $0.text })
        records = notes
        pendingItems = value.ready
        conflicts = value.conflicts.map { AppleConflict(edit: $0, other: value.remote[$0.id]) }
    }

    func queuedTitle(_ edit: AppleEdit) -> String {
        edit.next.note?.title ?? snapshot.remote[edit.id]?.note?.title ?? String(localized: "未命名资料")
    }

    func cancel(_ edit: AppleEdit) throws {
        try write { try $0.cancel(edit) }
    }

    func queued(_ id: UUID) -> Bool { snapshot.queue[id] != nil }

    func change(_ value: AppleNote?, replacing original: AppleNote?) async throws {
        guard let id = original?.id ?? value?.id, records.first(where: { $0.id == id }) == original else {
            throw AppleSyncError.changed
        }
        if usingFolder {
            guard let drive, ready, !busy else { throw AppleSyncError.changed }
            let ticket = generation
            busy = true
            defer { if generation == ticket { busy = false } }
            do {
                try await drive.submit(value, replacing: original)
            } catch let error as AppleDrive.Failure { throw error }
            catch { throw AppleDrive.Failure.io }
            guard generation == ticket else { throw CancellationError() }
            if let value { records = [value] + records }
            else { records.removeAll { $0.id == id } }
            paths = CloudTagIndex.collect(records.map { $0.title + "\n" + $0.text })
            return
        }
        try write { try $0.enqueue(AppleRevision(id: id, note: value)) }
    }

    func resolve(_ conflict: AppleConflict, using choice: AppleReplica.Resolution) throws {
        try write { try $0.resolve(conflict.edit, against: conflict.other?.version, using: choice) }
    }

    private func write(_ change: (inout AppleReplica) throws -> Void) throws {
        guard ready, !busy, let cache else { throw AppleSyncError.changed }
        var next = snapshot
        try change(&next)
        do { try cache.save(next) } catch { throw AppleSyncError.locked }
        apply(next)
        refresh()
    }
}

extension PersonAppleSync {
    /// This is a display-only join. Never copy cloud content into the local timeline or agent index.
    func projectItems(_ path: String, hosted cloud: PersonCloud) -> [TagProjectItem] {
        let apple = records.compactMap { row -> TagProjectItem? in
            guard ContextTags.matches(path, in: row.title + "\n" + row.text) else { return nil }
            return TagProjectItem(id: "apple-" + row.id.uuidString, title: row.title,
                                  source: usingFolder ? String(localized: "文件夹 · \(folderName)") : "iCloud", text: row.text)
        }
        let hosted = cloud.records.compactMap { row -> TagProjectItem? in
            guard ContextTags.matches(path, in: row.title + "\n" + row.body) else { return nil }
            let level = cloudLevel(row.level)
            return TagProjectItem(id: "hosted-" + row.id, title: row.title, source: String(localized: "PersonOS 云 · \(level)"),
                                  text: row.body)
        }
        return apple + hosted
    }
}
