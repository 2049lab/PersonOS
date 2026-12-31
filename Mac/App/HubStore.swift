import Combine
import Foundation

struct HubSource: Codable, Hashable, Sendable, Identifiable {
    let id, name, address: String
    let isDefault: Bool
    let issue: String
}

struct HubEntry: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let package: HubPackage
    let source: HubSource
    let installed, bundled, canInstall, updateAvailable: Bool
    let reason, digest: String
    let isLocal: Bool
    let installedDigest, installedVersion: String?
    let installedExtensions: [String]?
    var active: Bool
    var folder: String?
    var status: String
    var disclosure: HubDisclosure? = nil
    var listing, installedListing: HubPublication?
    var listingDigest: String?
    var publisherUnknown: Bool?
    var publicationIssue: String?
    var installedPermissions: [String]?
    var installedDisclosure: HubDisclosure?
    var contributor: String?
    var unlisted: Bool?

    // Existing grants remain valid, but these receipts are only reachable in Installed.
    var managementOnly: Bool { unlisted == true }
}

private struct HubReply: Decodable, Sendable {
    let sources: [HubSource]?
    var entries: [HubEntry]?
    let issue: String
    let preview: HubEntry?
}

@MainActor final class HubStore: ObservableObject {
    static let shared = HubStore()
    nonisolated static let willChange = Notification.Name("com.personos.hub.willChange")
    nonisolated static let didChange = Notification.Name("com.personos.hub.didChange")
    nonisolated static let root = Library.support.appendingPathComponent("Hub")
    @Published private(set) var sources: [HubSource] = []
    @Published private(set) var entries: [HubEntry] = []
    @Published private(set) var busy = false
    @Published private(set) var issue = ""
    @Published private(set) var checkingUpdates = false
    @Published var updatesRequested = false
    private static let bookmarksKey = "PersonOS.Hub.Bookmarks.v1"
    @Published private var bookmarks = Set(UserDefaults.standard.stringArray(forKey: HubStore.bookmarksKey) ?? [])

    func isBookmarked(_ key: String) -> Bool {
        bookmarks.contains(key)
    }

    var bookmarkedEntries: [HubEntry] {
        guard !bookmarks.isEmpty else { return [] }
        return entries.filter { $0.bookmarkKey.map(isBookmarked) == true }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func toggleBookmark(_ key: String) {
        if bookmarks.remove(key) == nil { bookmarks.insert(key) }
        UserDefaults.standard.set(bookmarks.sorted(), forKey: Self.bookmarksKey)
    }

    private static let settingsKey = "PersonOS.Hub.Updates.v1"
    @Published private var policy = HubUpdatePolicy.read(from: .standard, key: HubStore.settingsKey) {
        didSet {
            if oldValue != policy { policy.save(to: .standard, key: Self.settingsKey) }
        }
    }
    private var updateTimer: Task<Void, Never>?
    private var monitoring = false
    private var catalogRevision = 0
    private var startup: Task<Void, Never>?
    private var selected: (digest: String, url: URL)?
    private var profiles = [String: Task<Void, Never>]()
    private var onImported: (() -> Void)?

    nonisolated static var script: URL {
        let base = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        return Bundle.main.url(forResource: "hub", withExtension: "py", subdirectory: "Kristal")
            ?? base.appendingPathComponent("Resources/Kristal/hub.py")
    }

    /// Process and pipe waits can block a thread. Keep them off both MainActor and the cooperative pool.
    private nonisolated static func call(_ request: [String: String]) async throws -> HubReply {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try runWorker(request) })
            }
        }
    }

    private nonisolated static func runWorker(_ request: [String: String]) throws -> HubReply {
        let worker = Process(), input = Pipe(), output = Pipe()
        worker.executableURL = WorkerRuntime.python(for: script)
        worker.arguments = ["-IB", script.path, root.path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        worker.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                              "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let requestData = try JSONEncoder().encode(request)
        try worker.run()
        let timeout = DispatchWorkItem { if worker.isRunning { worker.terminate() } }
        let operation = request["op"]
        if operation == "list" || operation == "checkUpdates" {
            let budget: TimeInterval = operation == "list" ? 30 : 180
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + budget, execute: timeout)
        }
        defer {
            timeout.cancel()
            if worker.isRunning { worker.terminate() }
        }
        try input.fileHandleForWriting.write(contentsOf: requestData)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        worker.waitUntilExit()
        guard worker.terminationStatus == 0 else { throw LocalFailure(String(localized: "无法运行插件管理组件。")) }
        var reply = try JSONDecoder().decode(HubReply.self, from: data)
        reply.entries = reply.entries?.filter(\.listed).map { item in
            var item = item
            if HubSnapshot.grant(item) != nil {
                item.active = true
            } else if let grant = HubFolder.grant(item) {
                item.folder = grant.path
                item.active = true
            }
            return item
        }
        return reply
    }

    private func load(_ reply: HubReply, background: Bool = false) {
        catalogRevision += 1
        if !background { issue = HubCatalogLabels.message(reply.issue) }
        if let next = reply.sources { sources = next }
        if var next = reply.entries {
            if !entries.isEmpty {
                let previous = Dictionary(uniqueKeysWithValues: entries.filter(\.active).map { ($0.id, $0.status) })
                for index in next.indices where next[index].active {
                    next[index].status = previous[next[index].id] ?? ""
                }
            }
            entries = next
            if monitoring && unseenUpdateCount == 0 { HubUpdateNotifications.shared.clear() }
        }
    }

    /// Unlock, onboarding and the market can appear together. Only readers needing the catalog wait.
    @discardableResult
    func start() -> Task<Void, Never>? {
        if let startup { return startup }
        guard sources.isEmpty, !busy else { return nil }
        busy = true
        let task = Task {
            defer { startup = nil; busy = false }
            do {
                load(try await Self.call(["op": "list"]))
                if onImported != nil { resumeProfiles() }
            } catch { issue = String(localized: "无法打开本机插件目录，请检查 PersonOS 安装。") }
        }
        startup = task
        return task
    }

    func clearIssue() { issue = "" }
    func refresh() async { _ = await perform(["op": "refresh"]) }
    func addSource(_ address: String) async { _ = await perform(["op": "add", "address": address]) }

    func removeSource(_ source: HubSource) async {
        _ = await perform(["op": "forget", "source": source.id])
    }

    func local(_ url: URL) async -> HubEntry? {
        guard url.isFileURL else { issue = String(localized: "请选择本机文件。"); return nil }
        let preview = await perform(["op": "preview", "path": url.path])
        selected = preview.map { ($0.digest, url) }
        return preview
    }

    func install(_ entry: HubEntry) async {
        var request = ["op": "install", "id": entry.id, "digest": entry.digest]
        if entry.listing != nil {
            guard let digest = entry.listingDigest, !digest.isEmpty else {
                issue = String(localized: "请刷新市场，重新确认发布者。")
                return
            }
            request["listingDigest"] = digest
        }
        if entry.isLocal {
            guard let selected, selected.digest == entry.digest else {
                issue = String(localized: "请重新选择插件文件。")
                return
            }
            request["path"] = selected.url.path
        }
        _ = await perform(request, changing: entry)
    }

    func remove(_ entry: HubEntry) async {
        _ = await perform(["op": "remove", "id": entry.id, "digest": entry.digest], changing: entry)
    }

    private func perform(_ request: [String: String], changing item: HubEntry? = nil) async -> HubEntry? {
        if let startup { await startup.value }
        guard !busy else { return nil }
        busy = true
        issue = ""
        let initialLoad = sources.isEmpty
        let action = request["op"] ?? ""
        let oldSnapshot = item.flatMap { HubSnapshot.grant($0) }
        if let item {
            NotificationCenter.default.post(name: Self.willChange, object: item.package.id, userInfo: ["action": action])
            await stop(item.id)
        }
        defer {
            busy = false
            if let item {
                NotificationCenter.default.post(name: Self.didChange, object: item.package.id,
                                                userInfo: ["action": issue.isEmpty ? action : "failed"])
            }
            if item != nil || (initialLoad && onImported != nil) { resumeProfiles() }
        }
        do {
            if let item, let oldSnapshot, oldSnapshot.options["managedHook"] == "yes" {
                try await oldSnapshot.changeHook(item, install: false)
                try HubSnapshot.revoke(item, hadSecret: false)
                setSnapshot(item.id, active: false, status: "")
            }
            let reply = try await Self.call(request)
            if item != nil, reply.issue.isEmpty { selected = nil }
            load(reply)
            if action == "refresh" {
                recordCheck(reply.sources)
                scheduleUpdateCheck()
            }
            if let item, let oldSnapshot, reply.issue.isEmpty {
                do { try HubSnapshot.revoke(item, hadSecret: oldSnapshot.secret) }
                catch { issue = String(localized: "采集已停止，请在钥匙串中清除插件凭证。") }
            }
            return reply.preview
        } catch {
            issue = String(localized: "插件操作未完成，请检查本机组件和文件权限。")
            return nil
        }
    }

    nonisolated static func hasWorker(_ id: String) -> Bool {
        WorkerSource(packageID: id)?.hasReceipt(in: root) == true
    }

    nonisolated static func worker(_ id: String) -> URL? {
        WorkerSource(packageID: id)?.installedWorker(in: root, resources: script.deletingLastPathComponent())
    }

    func startProfiles(_ model: PersonModel) {
        onImported = { [weak model] in model?.reload() }
        if !monitoring {
            monitoring = true
            scheduleUpdateCheck(minimumDelay: 30)
        }
        if sources.isEmpty { start() }
        else if !busy { resumeProfiles() }
    }

    // Scans recheck this policy. Never persist a new grant or register a hook while paused.
    private func collectionAllowed() async -> Bool {
        do {
            try await LocalStore.shared.checkImport("files")
            return !Task.isCancelled
        } catch {
            issue = (error as? LocalFailure)?.message ?? String(localized: "无法读取来源，请检查目录和文件访问权限。")
            return false
        }
    }

    func connect(_ item: HubEntry, folder: URL) async {
        guard !busy, let current = entries.first(where: { $0.id == item.id && $0.digest == item.digest }),
              current.installed, current.folderProfile, let digest = current.installedDigest else {
            issue = String(localized: "请先安装当前版本。")
            return
        }
        busy = true
        defer { busy = false }
        guard await collectionAllowed() else { return }
        issue = ""
        do {
            let permission = try HubFolder(folder: folder, digest: digest)
            await stop(item.id)
            try permission.save(item)
            update(item.id, folder: permission.path, status: String(localized: "正在检查文件夹…"))
        } catch {
            issue = String(localized: "请选择可读取的本机普通文件夹，避开链接、软件包和受保护目录。")
        }
        resumeProfiles()
    }

    func connectHook(_ item: HubEntry) async {
        guard !busy, item.supportsAgentHook, item.installed, !item.active,
              item.installedDigest == item.digest,
              entries.contains(where: { $0.id == item.id && $0.digest == item.digest && !$0.active && $0.installed && !$0.managementOnly }) else {
            issue = String(localized: "插件状态已变化，请重试。")
            return
        }
        busy = true
        defer { busy = false }
        guard await collectionAllowed() else { return }
        do {
            let fm = FileManager.default
            let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/PersonOS Agent Events/" + item.package.id)
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let options = ["input": root.path, "account": "local", "managedHook": "yes",
                           "directoryGrant": try HubDirectory.fingerprint(root.path)]
            try HubSnapshot.allow(item, options: options, credentials: [:])
            guard let grant = HubSnapshot.grant(item) else { throw LocalFailure(String(localized: "无法核对会话记录授权。")) }
            do {
                try await grant.changeHook(item, install: true)
            } catch {
                try HubSnapshot.revoke(item, hadSecret: false)
                throw error
            }
            issue = ""
            setSnapshot(item.id, active: true, status: String(localized: "正在准备同步…"))
            resumeProfiles()
        } catch {
            issue = (error as? LocalFailure)?.message ?? String(localized: "无法配置会话记录，请检查目录权限。")
        }
    }

    func connectSnapshot(_ item: HubEntry, options: [String: String], credentials: [String: String]) async {
        guard !busy, let current = entries.first(where: { $0.id == item.id && $0.digest == item.digest }),
              !current.active, current.installed, !current.managementOnly else {
            issue = String(localized: "插件状态已变化，请重新打开连接设置。")
            return
        }
        busy = true
        defer { busy = false }
        guard await collectionAllowed() else { return }
        do {
            try HubSnapshot.allow(current, options: options, credentials: credentials)
            issue = ""
            setSnapshot(current.id, active: true, status: String(localized: "正在准备同步…"))
            resumeProfiles()
        } catch {
            issue = (error as? LocalFailure)?.message ?? String(localized: "无法保存连接设置。")
        }
    }

    private func setSnapshot(_ id: String, active: Bool, status: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].active = active
        entries[index].status = status
    }

    func disconnect(_ item: HubEntry) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await stop(item.id)
        do {
            if let snapshot = HubSnapshot.grant(item) {
                try await snapshot.changeHook(item, install: false)
                setSnapshot(item.id, active: false, status: "")
                try HubSnapshot.revoke(item, hadSecret: snapshot.secret)
            } else {
                try HubFolder.revoke(item)
            }
            issue = ""
            update(item.id, folder: nil, status: "")
        } catch {
            issue = (error as? LocalFailure)?.message ?? String(localized: "请检查目录、会话配置和钥匙串权限，确认授权已清除。")
        }
    }

    private func update(_ id: String, folder: String?, status: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].folder = folder
        entries[index].active = folder != nil
        entries[index].status = status
    }

    private func stop(_ id: String) async {
        guard let task = profiles.removeValue(forKey: id) else { return }
        task.cancel()
        await task.value
    }

    private func report(_ id: String, status: String, writes: Int = 0) {
        guard !Task.isCancelled, let index = entries.firstIndex(where: { $0.id == id && $0.active }) else { return }
        entries[index].status = status
        if writes > 0 { onImported?() }
    }

    private func resumeProfiles() {
        for item in entries where item.active && profiles[item.id] == nil {
            // Resolving grants and checking a selected file can touch a remote volume.
            profiles[item.id] = Task.detached(priority: .utility) { [weak self] in
                if let snapshot = HubSnapshot.grant(item) {
                    var lastStamp: String?
                    while !Task.isCancelled {
                        var interval = item.checkInterval
                        do {
                            let stamp = item.snapshotUsesFile ? snapshot.inputStamp : nil
                            let wait = try snapshot.nextCheck(item)
                            if wait > 0 {
                                await self?.report(item.id, status: String(localized: "已限制为每天一次，稍后自动检查"))
                                try await Task.sleep(for: .seconds(wait))
                                continue
                            }
                            if stamp == nil || stamp != lastStamp {
                                let report = try await snapshot.scan(item)
                                try Task.checkCancellation()
                                if report.moreMail { interval = 30 }
                                lastStamp = stamp
                                let time = Date().formatted(date: .omitted, time: .shortened)
                                await self?.report(item.id, status: "\(time) \(report.summary)", writes: report.writes)
                            }
                        } catch is CancellationError { return }
                        catch {
                            let message = (error as? LocalFailure)?.message ?? String(localized: "同步未完成，稍后重试。")
                            await self?.report(item.id, status: message)
                        }
                        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                    }
                    return
                }
                guard let grant = HubFolder.grant(item) else { return }
                var checkpoint = [String: String]()
                while !Task.isCancelled {
                    do {
                        let result = try await grant.scan(item, previous: checkpoint)
                        try Task.checkCancellation()
                        checkpoint = result.checkpoint
                        await self?.report(item.id, status: result.summary, writes: result.writes)
                    } catch is CancellationError { return }
                    catch {
                        let message = (error as? LocalFailure)?.message ?? String(localized: "同步失败，请检查原目录与访问权限。")
                        await self?.report(item.id, status: message)
                    }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
        }
    }
}

extension HubStore {
    var availableUpdateCount: Int { HubUpdatePolicy.releases(in: entries).count }
    var unseenUpdateCount: Int { policy.unseen(HubUpdatePolicy.releases(in: entries)).count }
    var lastUpdateCheck: Date? { policy.lastCheck }
    var notificationsEnabled: Bool { policy.notifications }

    var automaticChecks: Bool {
        get { policy.automatic }
        set {
            guard newValue != policy.automatic else { return }
            policy.automatic = newValue
            if !newValue { HubUpdateNotifications.shared.clear() }
            scheduleUpdateCheck()
        }
    }

    var updateIntervalHours: Int {
        get { policy.intervalHours }
        set {
            guard HubUpdatePolicy.periods.contains(newValue) else { return }
            policy.intervalHours = newValue
            scheduleUpdateCheck()
        }
    }

    func setNotificationsEnabled(_ enabled: Bool) async {
        if !enabled {
            policy.notifications = false
            HubUpdateNotifications.shared.clear()
            return
        }
        let allowed = await HubUpdateNotifications.shared.requestPermission()
        policy.notifications = allowed
        if !allowed { issue = String(localized: "请在系统设置的「通知」中允许 PersonOS 发送通知。") }
    }

    func markUpdatesSeen() { markUpdatesSeen(in: entries) }

    func markUpdatesSeen(in visible: [HubEntry]) {
        let unread = policy.unseen(HubUpdatePolicy.releases(in: visible))
        guard !unread.isEmpty else { return }
        policy.markSeen(unread)
        if unseenUpdateCount == 0 { HubUpdateNotifications.shared.clear() }
    }

    /// Use the same deadline on launch, on returning to the market and after sleep.
    func checkOnMarketOpen() {
        guard monitoring, policy.delay(at: Date()) == 0 else { return }
        scheduleUpdateCheck()
    }

    private func scheduleUpdateCheck(minimumDelay: TimeInterval = 0) {
        updateTimer?.cancel()
        updateTimer = nil
        guard monitoring, !checkingUpdates, let delay = policy.delay(at: Date()) else { return }
        updateTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(minimumDelay, delay))) }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.checkForUpdates()
        }
    }

    private func recordCheck(_ results: [HubSource]?) {
        let healthy = results?.filter { $0.issue.isEmpty }.count ?? 0
        policy.checked(at: Date(), success: healthy > 0, partialFailure: healthy < (results?.count ?? 0))
    }

    /// Run without holding the UI's busy flag. A competing install or source edit takes precedence.
    private func checkForUpdates() async {
        updateTimer = nil
        guard automaticChecks, !checkingUpdates else { return }
        guard !busy else { scheduleUpdateCheck(minimumDelay: 15); return }
        checkingUpdates = true
        defer {
            checkingUpdates = false
            scheduleUpdateCheck()
        }
        let revision = catalogRevision
        do {
            let result = try await Self.call(["op": "checkUpdates"])
            guard automaticChecks else { return }
            guard result.issue.isEmpty, let results = result.sources else { recordCheck(nil); return }
            if revision == catalogRevision && !busy {
                load(result, background: true)
            } else {
                // Read the worker's merged cache. Never replay stale receipts or grants.
                for _ in 0..<20 {
                    guard busy && automaticChecks else { break }
                    try await Task.sleep(for: .milliseconds(250))
                }
                guard automaticChecks else { return }
                guard !busy else { recordCheck(nil); return }
                let current = catalogRevision
                let fresh = try await Self.call(["op": "list"])
                guard automaticChecks else { return }
                guard current == catalogRevision, !busy, fresh.issue.isEmpty else { recordCheck(nil); return }
                load(fresh, background: true)
            }
            recordCheck(results)
            let healthy = Set(results.filter { $0.issue.isEmpty }.map(\.id))
            let releases = HubUpdatePolicy.releases(in: entries.filter { healthy.contains($0.source.id) })
            let pending = policy.pendingAlerts(releases)
            guard !pending.isEmpty else { return }
            if await HubUpdateNotifications.shared.send(count: policy.unseen(releases).count) {
                policy.markNotified(pending)
            }
        } catch {
            recordCheck(nil)
        }
    }
}
