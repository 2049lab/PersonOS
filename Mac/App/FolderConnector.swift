import Combine
import CoreServices
import Foundation

/// A changed subtree only requests reconciliation. Event paths are never trusted for file access.
private final class FolderWatch {
    private final class Callback {
        let call: @Sendable () -> Void
        init(_ call: @escaping @Sendable () -> Void) { self.call = call }
    }
    let url: URL
    private let stream: FSEventStreamRef
    init?(_ url: URL, changed: @escaping @Sendable () -> Void) {
        self.url = url
        let callback = Callback(changed)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        guard let stream = withExtendedLifetime(callback, {
            FSEventStreamCreate(nil, { _, context, _, _, _, _ in
                if let context { Unmanaged<Callback>.fromOpaque(context).takeUnretainedValue().call() }
            }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.7, flags)
        }) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else { return nil }
    }
    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// The bookmark registry and each manifest are published separately by the main actor.
private struct FolderDisk: Sendable {
    let directory: URL
    func read<T: Decodable>(_ key: String, fallback: T) throws -> T {
        let file = directory.appendingPathComponent(key)
        guard FolderFiles.diskURL(file.resolvingSymlinksInPath()).path == FolderFiles.diskURL(file).path else { throw FolderFiles.Failure.unavailable }
        guard FileManager.default.fileExists(atPath: file.path) else { return fallback }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
    }
    func stage(_ data: Data) throws -> URL {
        let fm = FileManager.default
        guard FolderFiles.diskURL(directory).path == FolderFiles.diskURL(directory.resolvingSymlinksInPath()).path else { throw FolderFiles.Failure.unavailable }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent(UUID().uuidString)
        guard fm.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            try? fm.removeItem(at: file)
            throw FolderFiles.Failure.unavailable
        }
        return file
    }
    func publish(_ file: URL, _ key: String) throws {
        guard FolderFiles.diskURL(directory).path == FolderFiles.diskURL(directory.resolvingSymlinksInPath()).path,
              rename(file.path, directory.appendingPathComponent(key).path) == 0 else { throw FolderFiles.Failure.unavailable }
    }
    func write(_ data: Data, _ key: String) throws {
        let file = try stage(data)
        defer { try? FileManager.default.removeItem(at: file) }
        try publish(file, key)
    }
}

@MainActor
final class FolderConnector: ObservableObject {
    struct Entry: Codable, Identifiable, Sendable {
        let id: String
        var name: String
        var bookmark: Data
        var enabled = true
        var lastSuccess: Date?
        var total = 0, skipped = 0, missing = 0, failed = 0

        func resolved() throws -> URL {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            guard url.isFileURL else { throw FolderFiles.Failure.moved }
            // A renamed folder can leave a stale bookmark. The original identity must still match.
            return FolderFiles.diskURL(url.standardizedFileURL)
        }
    }
    typealias Permission = @Sendable () async throws -> Bool
    private let disk: FolderDisk
    private let scope: FolderFiles
    private let allowed: Permission
    private let save: FolderFiles.Import
    private var timer: Task<Void, Never>?
    private var permission: Task<Void, Never>?
    private var watchers: [String: FolderWatch] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]
    private var queued = SyncBacklog<String>()
    private var lastNotice = Date.distantPast
    private var loaded = false
    @Published private(set) var folders: [Entry] = []
    // A failed read and an explicit opt-out both block work, but only one is a user choice.
    @Published private var permitted: Bool? = false
    var paused: Bool { permitted != true }
    @Published private(set) var progress: [String: String] = [:]
    @Published private(set) var problems: [String: String] = [:]
    @Published private(set) var pending: URL?
    @Published private var folderIssue = ""
    var issue: String { permitted == nil ? String(localized: "暂时无法核对文件访问权限，将自动重试。") : folderIssue }
    var onChanged: (() -> Void)?

    init(directory: URL, scope: FolderFiles, allowed: @escaping Permission, save: @escaping FolderFiles.Import) {
        self.disk = FolderDisk(directory: directory)
        self.scope = scope
        self.allowed = allowed
        self.save = save
    }

    deinit {
        timer?.cancel()
        permission?.cancel()
        for job in jobs.values { job.cancel() }
    }

    nonisolated static func excludes(_ url: URL) -> Bool { FolderFiles.excludes(url) }

    var status: String {
        if !issue.isEmpty { return issue }
        if paused && !folders.isEmpty { return String(localized: "文件访问已暂停") }
        if let work = folders.compactMap({ progress[$0.id] }).first { return work }
        if !problems.isEmpty { return String(localized: "有文件夹需要检查") }
        let active = folders.filter(\.enabled).count
        if folders.isEmpty { return String(localized: "选择文件夹，自动保存新增和修改的文件") }
        return active == 0 ? String(localized: "已暂停") : String(localized: "\(active.formatted()) 个文件夹自动同步")
    }

    func start() {
        guard timer == nil else { return }
        do {
            let stored = try disk.read("folders.json", fallback: [Entry]())
            guard Set(stored.map(\.id)).count == stored.count,
                  stored.allSatisfy({ $0.id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil })
            else { throw FolderFiles.Failure.unavailable }
            folders = stored
            loaded = true
            folderIssue = ""
        } catch { folderIssue = String(localized: "无法读取文件夹设置，未启动同步。"); return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                self?.refresh()
            }
        }
        refresh()
    }

    func refresh() {
        guard loaded else { return }
        permission?.cancel()
        permission = Task { [weak self, allowed] in
            let result = try? await allowed()
            guard let self, !Task.isCancelled else { return }
            permitted = result
            if paused { cancelAll(); return }
            for entry in folders where entry.enabled { enqueue(entry.id) }
        }
    }

    func resume() {
        permitted = false
        cancelAll()
        refresh()
    }

    func stop() {
        permission?.cancel()
        timer?.cancel()
        timer = nil
        loaded = false
        permitted = false
        pending = nil
        cancelAll()
    }

    private func cancelAll() {
        for entry in folders { cancel(entry.id) }
    }

    private func cancel(_ id: String) {
        generations[id] = nil
        watchers[id] = nil
        jobs.removeValue(forKey: id)?.cancel()
        progress[id] = nil
        queued.remove(id)
        problems[id] = nil
        startPending()
    }

    func addFolder(_ url: URL) {
        guard loaded else { return }
        pending = url.standardizedFileURL
    }

    func dismissSelection() { pending = nil }

    func connect(_ url: URL) {
        pending = nil
        guard permitted != nil else { return }
        guard loaded, !paused else { folderIssue = String(localized: "请先允许文件导入。"); return }
        do {
            let root = FolderFiles.diskURL(url.standardizedFileURL)
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            let id = try scope.validate(root).identity
            for other in folders where other.id != id {
                guard let old = try? other.resolved() else { continue }
                if old.path == root.path || old.path.hasPrefix(root.path + "/") || root.path.hasPrefix(old.path + "/") {
                    throw FolderFiles.Failure.overlap
                }
            }
            let mark = try root.bookmarkData(options: .minimalBookmark)
            var next = folders
            if let index = next.firstIndex(where: { $0.id == id }) {
                next[index].bookmark = mark
                next[index].name = root.lastPathComponent
                next[index].enabled = true
            } else { next.append(Entry(id: id, name: root.lastPathComponent, bookmark: mark)) }
            try persist(next)
            cancel(id)
            enqueue(id)
        } catch { folderIssue = (error as? FolderFiles.Failure)?.displayMessage ?? String(localized: "文件夹不可用，请重新选择。") }
    }

    private func persist(_ next: [Entry]) throws {
        try disk.write(JSONEncoder().encode(next), "folders.json")
        folders = next
        folderIssue = ""
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard loaded, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var next = folders
        next[index].enabled = enabled
        do {
            try persist(next)
            cancel(id)
            if enabled { enqueue(id) }
        } catch { folderIssue = String(localized: "未能更新同步开关，请检查本机存储。") }
    }

    func disconnect(_ id: String) {
        guard loaded, folders.contains(where: { $0.id == id }) else { return }
        do {
            try persist(folders.filter { $0.id != id })
            cancel(id)
            let index = disk.directory.appendingPathComponent(id)
            if FileManager.default.fileExists(atPath: index.path) { try FileManager.default.removeItem(at: index) }
        } catch { folderIssue = folders.contains(where: { $0.id == id }) ? String(localized: "断开失败，请检查本机存储。") : String(localized: "已断开，文件清单未能清除。") }
    }

    func enqueue(_ id: String) {
        guard loaded, !paused, folders.contains(where: { $0.id == id && $0.enabled }), !queued.contains(id) else { return }
        queued.insert(id)
        if jobs[id] == nil { progress[id] = String(localized: "已排队") }
        startPending()
    }

    private func startPending() {
        guard loaded, !paused else { return }
        while let id = queued.next(running: jobs) {
            queued.remove(id)
            guard let entry = folders.first(where: { $0.id == id && $0.enabled }) else { continue }
            scan(entry)
        }
    }

    private func scan(_ entry: Entry) {
        let id = entry.id
        let generation = UUID()
        generations[id] = generation
        progress[id] = String(localized: "正在核对目录")
        jobs[id] = Task.detached(priority: .utility) { [weak self, scope, disk, save, allowed] in
            do {
                try Task.checkCancellation()
                let access = try? await allowed()
                try Task.checkCancellation()
                guard access == true else {
                    await self?.pause(id, generation, access)
                    return
                }
                let root = try entry.resolved()
                let scoped = root.startAccessingSecurityScopedResource()
                defer { if scoped { root.stopAccessingSecurityScopedResource() } }
                guard try scope.validate(root).identity == id else { throw FolderFiles.Failure.moved }
                let mark = try root.bookmarkData(options: .minimalBookmark)
                try Task.checkCancellation()
                try await self?.watch(root, id, generation)
                let records = try disk.read(id, fallback: [String: FolderFiles.Record]())
                let result = try await scope.reconcile(root, id: id, records: records, save: save) { [weak self] done, total, saved in
                    Task { @MainActor in
                        guard let self, self.generations[id] == generation else { return }
                        self.progress[id] = total == 0 ? String(localized: "已发现 \(done.formatted()) 个文件") : String(localized: "已核对 \(done.formatted()) / \(total.formatted())，写入 \(saved.formatted())")
                        if saved > 0 && Date().timeIntervalSince(self.lastNotice) > 4 { self.notify() }
                    }
                }
                // Stage the large manifest on the worker. Only the atomic rename needs
                // to share the main actor with generation checks and disconnect.
                try Task.checkCancellation()
                let index = records == result.records ? nil : try disk.stage(JSONEncoder().encode(result.records))
                defer { if let index { try? FileManager.default.removeItem(at: index) } }
                let missing = result.missing
                try Task.checkCancellation()
                try await self?.finish(id, generation, root, mark, result, missing, index)
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? FolderFiles.Failure)?.displayMessage ?? String(localized: "目录或文件清单不可用，请重新授权。")
                await self?.fail(id, generation, message)
            }
        }
    }

    private func pause(_ id: String, _ generation: UUID, _ result: Bool?) {
        guard generations[id] == generation else { return }
        permitted = result
        cancelAll()
    }

    private func watch(_ root: URL, _ id: String, _ generation: UUID) throws {
        guard generations[id] == generation else { throw CancellationError() }
        for (other, watcher) in watchers where other != id {
            if watcher.url.path.hasPrefix(root.path + "/") || root.path.hasPrefix(watcher.url.path + "/") {
                throw FolderFiles.Failure.overlap
            }
        }
        if watchers[id]?.url.path != root.path {
            watchers[id] = FolderWatch(root) { [weak self] in
                Task { @MainActor in self?.enqueue(id) }
            }
        }
    }

    private func notify() {
        lastNotice = Date()
        onChanged?()
    }

    private func finish(_ id: String, _ generation: UUID, _ root: URL, _ mark: Data,
                        _ result: FolderFiles.Result, _ missing: Int, _ index: URL?) throws {
        guard generations[id] == generation, let slot = folders.firstIndex(where: { $0.id == id })
        else { throw CancellationError() }
        if let index { try disk.publish(index, id) }
        var next = folders
        next[slot].bookmark = mark
        next[slot].name = root.lastPathComponent
        next[slot].failed = result.failed
        next[slot].skipped = result.skipped
        next[slot].missing = missing
        next[slot].total = result.records.count - missing
        if result.failed == 0 { next[slot].lastSuccess = Date() }
        try persist(next)
        problems[id] = result.failed > 0 ? String(localized: "\(result.failed.formatted()) 项未能处理，将自动重试。") :
            watchers[id] == nil ? String(localized: "目录监听不可用，仍会定期核对。") : nil
        if result.saved > 0 { notify() }
        complete(id)
    }

    private func fail(_ id: String, _ generation: UUID, _ message: String) {
        guard generations[id] == generation else { return }
        watchers[id] = nil
        problems[id] = message
        complete(id)
    }

    private func complete(_ id: String) {
        jobs[id] = nil
        generations[id] = nil
        progress[id] = nil
        startPending()
    }
}

private extension FolderFiles.Failure {
    var displayMessage: String {
        switch self {
        case .scope: String(localized: "请选择个人目录或本机磁盘上的具体资料子目录，避开系统、应用及私密位置。")
        case .moved: String(localized: "目录已移走或权限已失效。请重新选择原目录，已保存的文件会保留。")
        case .limit: String(localized: "超过 10,000 个候选文件，请改选较小的子目录。")
        case .changed: String(localized: "文件已变化，将在下次检查时重试。")
        case .overlap: String(localized: "该目录或其上、下级目录已连接。")
        case .unavailable: String(localized: "无法读取同步清单。请检查本机存储与权限。")
        }
    }
}
