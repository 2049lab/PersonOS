import HealthKit
import Observation

struct HealthProgress: Codable {
    var enabled = Set<String>()
    var scopeVersion: Int?
    var destination: UUID?
    var peer: String?
    var paused = true
    var cursors = [String: Data]()
    var lastSync: Date?
    var resumeAt: String?
    private var finished: Set<String>?
    private var transferred: Int?

    var remaining: Set<String> { enabled.subtracting(finished ?? []) }
    var batch: HealthSyncProgress {
        HealthSyncProgress(completed: finished?.count ?? 0, total: enabled.count, changes: transferred ?? 0)
    }

    mutating func choose(_ selection: Set<String>) {
        if !selection.isSubset(of: enabled) { paused = true }
        if selection != enabled { endRound() }
        enabled = selection
        cursors = cursors.filter { selection.contains($0.key) }
        if let resumeAt, !selection.contains(resumeAt) { self.resumeAt = nil }
        if selection.isEmpty { self = .init() }
    }

    /// Persist the owner's intent before any network request. A new pairing never inherits it.
    mutating func enable(peer owner: String) {
        if peer != owner { resetHistory(); destination = nil }
        peer = owner
        paused = false
    }

    mutating func resetHistory() {
        cursors.removeAll()
        lastSync = nil
        endRound()
    }

    mutating func accept(_ id: UUID) -> Bool {
        guard destination == nil || destination == id else {
            // A cleared Mac copy must not repopulate without a new explicit enable.
            resetHistory()
            destination = nil
            paused = true
            return false
        }
        destination = id
        return true
    }

    mutating func confirm(_ type: String, cursor: Data?, changes: Int, more: Bool, next: String?) {
        cursors[type] = cursor
        if !more {
            if finished == nil { finished = [] }
            finished?.insert(type)
        }
        transferred = (transferred ?? 0) + changes
        resumeAt = next
    }

    mutating func endRound() {
        finished = nil
        transferred = nil
        resumeAt = nil
    }

    func connects(_ owner: String?) -> Bool {
        !paused && peer != nil && peer == owner && !enabled.isEmpty
    }
}

struct HealthPreferences {
    var folder = URL.applicationSupportDirectory.appending(path: "HealthConnection", directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "progress.plist") }

    func load() throws -> HealthProgress {
        guard FileManager.default.fileExists(atPath: file.path) else { return .init() }
        return try PropertyListDecoder().decode(HealthProgress.self, from: Data(contentsOf: file))
    }

    func save(_ progress: HealthProgress) throws {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
        try PropertyListEncoder().encode(progress).write(to: file, options: [.atomic, .completeFileProtection])
    }
}

/// Only lives inside an unlocked phone session. Changing scope cancels the old reader and sender.
@MainActor @Observable final class HealthConnection {
    private let preferences: HealthPreferences
    private(set) var progress = HealthProgress()
    private(set) var wake = UUID()
    private(set) var running = false
    private(set) var operation: String?
    var busy: Bool { operation != nil }
    private(set) var status = ""
    private(set) var offline = false
    var waiting: Bool { !progress.paused && (offline || progress.destination == nil) }
    private(set) var failure: String?
    private(set) var problems = [String]()
    private var closed = false
    @ObservationIgnored lazy var store = HKHealthStore()
    private static let scope = Set(PhoneHealthType.catalog.map(\.id))
    var configured: Bool { progress.enabled == Self.scope && !progress.enabled.isEmpty }
    var connected: [PhoneHealthType] { PhoneHealthType.catalog.filter { progress.enabled.contains($0.id) } }

    init(preferences: HealthPreferences = HealthPreferences()) {
        self.preferences = preferences
        do {
            var stored = try preferences.load()
            let retained = stored.enabled.intersection(Self.scope)
            // Older builds persisted pending special prompts. Never expand an existing sync on upgrade.
            if !stored.enabled.isEmpty && (stored.scopeVersion == nil || retained != stored.enabled) {
                stored.choose(retained)
                try update(stored)
            } else {
                progress = stored
            }
        } catch { failure = "无法读取健康连接设置。" }
    }

    func close() {
        closed = true
        wake = UUID()
    }

    private func update(_ state: HealthProgress) throws {
        guard !closed else { throw CancellationError() }
        var updated = state
        updated.scopeVersion = 1
        try preferences.save(updated)
        progress = updated
    }

    func restart() {
        running = false
        offline = false
        status = ""
        wake = UUID()
    }

    func pause(disconnect: Bool = false) {
        var state = disconnect ? HealthProgress() : progress
        state.paused = true
        saveIntent(state)
    }

    func enableSync(peer: String) {
        guard !closed, !busy, !progress.enabled.isEmpty else { return }
        var state = progress
        state.enable(peer: peer)
        saveIntent(state)
    }

    func reloadHistory() {
        guard !closed, !busy, !progress.paused else { return }
        var state = progress
        state.resetHistory()
        saveIntent(state)
    }

    private func saveIntent(_ state: HealthProgress) {
        do {
            try update(state)
            failure = nil
            problems = []
            restart()
        } catch { failure = "保存健康同步设置失败。" }
    }

    func authorize() async {
        guard !closed, !busy, !configured, HKHealthStore.isHealthDataAvailable() else { return }
        operation = "等待系统确认…"
        restart()
        defer { operation = nil; restart() }
        failure = nil
        problems = []
        do {
            try await store.requestAuthorization(toShare: [], read: PhoneHealthType.readTypes)
        } catch {
            failure = "未完成 Apple 健康授权，请重试。"
            return
        }
        guard !closed, !Task.isCancelled else { return }
        var state = progress
        state.choose(Self.scope)
        do { try update(state) }
        catch { failure = "无法保存健康连接设置。" }
    }

    func run(_ mac: LinkedMac) async {
        let token = wake
        guard !closed, !busy, progress.connects(mac.journalPeer), HKHealthStore.isHealthDataAvailable() else { return }
        while !Task.isCancelled, token == wake, !closed {
            await sync(mac, token: token)
            guard progress.connects(mac.journalPeer) else { return }
            do { try await Task.sleep(for: .seconds(offline ? 10 : failure == nil ? 180 : 45)) } catch { return }
        }
    }

    private func sync(_ mac: LinkedMac, token: UUID) async {
        running = true
        status = "正在连接 Mac"
        failure = nil
        problems = []
        defer { if wake == token { running = false } }
        do {
            let id = try await mac.healthDestination(progress: progress.batch)
            try check(token)
            offline = false
            var bound = progress
            let accepted = bound.accept(id)
            if bound.destination != progress.destination { try update(bound) }
            guard accepted else {
                status = ""
                failure = "Mac 健康资料库已更换或清空。如需重新同步，请再次开启。"
                return
            }
            let remaining = progress.remaining
            var queue = connected.filter { remaining.contains($0.id) }
            if let index = queue.firstIndex(where: { $0.id == progress.resumeAt }) {
                queue = Array(queue[index...]) + Array(queue[..<index])
            }
            while !queue.isEmpty {
                try check(token)
                let type = queue.removeFirst()
                status = type.title
                let page: HealthPage
                do {
                    page = try await type.page(store, after: progress.cursors[type.id])
                } catch {
                    try check(token)
                    problems.append(type.title)
                    continue
                }
                try check(token)
                if page.more { queue.append(type) }
                let changes = page.delta.added.count + page.delta.deleted.count
                var next = progress
                next.confirm(type.id, cursor: page.cursor, changes: changes, more: page.more, next: queue.first?.id)
                if changes > 0 {
                    try await mac.sendHealth(page.delta, generation: id, progress: next.batch)
                    try check(token)
                }
                // Only the acknowledged copy is durable, so a lost reply replays the same page.
                try update(next)
            }
            let remote = try await mac.healthDestination()
            try check(token)
            var state = progress
            guard state.accept(remote) else {
                try update(state)
                status = ""
                failure = "Mac 健康资料库已更换或清空。如需重新同步，请再次开启。"
                return
            }
            let count = state.batch.changes
            if problems.isEmpty { state.lastSync = .now }
            state.endRound()
            try update(state)
            status = count == 0 ? "没有新记录" : "本轮同步 \(count.formatted()) 条"
        } catch is CancellationError { return }
        catch {
            guard token == wake, !closed, !Task.isCancelled else { return }
            status = ""
            if error is LinkFailure { offline = true }
            else { failure = "未能保存同步进度，将自动重试。" }
        }
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard !closed, token == wake else { throw CancellationError() }
    }
}
