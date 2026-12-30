import Combine
import Foundation

/// One original per day. Keep the machine-readable totals with the original so
/// deleting it also erases the counters. No second activity database or event log.
struct AppActivityDay: Codable {
    struct Total: Codable {
        var name: String
        var seconds: Int
    }
    var apps = [String: Total]()
    var lastBatch: UUID?

    static func key(_ day: String) -> String { "app-activity-" + day }

    static func day(_ date: Date = Date()) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func read(_ record: Capture?) throws -> Self {
        guard let record else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(record.anchor.utf8))
    }

    func entries(_ day: String) -> [AppActivityUsage] {
        apps.map { id, value in
            AppActivityUsage(day: day, bundleID: id, name: value.name, seconds: value.seconds)
        }.sorted { lhs, rhs in
            lhs.seconds == rhs.seconds ? lhs.bundleID < rhs.bundleID : lhs.seconds > rhs.seconds
        }
    }

    mutating func add(_ rows: [AppActivityUsage], batch: UUID) {
        guard batch != lastBatch else { return }
        for row in rows where row.seconds > 0 {
            let accumulated = apps[row.bundleID]?.seconds ?? 0
            apps[row.bundleID] = Total(name: row.name, seconds: accumulated + row.seconds)
        }
        lastBatch = batch
    }

    func capture(day: String, previous: Capture?) throws -> Capture {
        let rows = entries(day)
        let total = rows.reduce(0) { $0 + $1.seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else {
            throw LocalFailure(String(localized: "无法识别使用日期。"))
        }
        let lines = rows.map { "\($0.name)   \(Self.duration($0.seconds))" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var entry = previous ?? Capture(id: Self.key(day), kind: "file", url: "",
                                        title: "Mac 应用使用时长 · " + day, text: "", source: "Mac 应用使用时长",
                                        occurred: date.timeIntervalSince1970, timeSource: "本地日期")
        entry.text = (["前台活跃时间合计 " + Self.duration(total), ""] + lines).joined(separator: "\n")
        entry.anchor = String(decoding: try encoder.encode(self), as: UTF8.self)
        entry.updated = Date().timeIntervalSince1970
        return entry
    }

    private static func duration(_ seconds: Int) -> String {
        let parts = [(seconds / 3600, "小时"), (seconds / 60 % 60, "分钟"), (seconds % 60, "秒")]
        return parts.compactMap { value, unit in value > 0 ? "\(value) \(unit)" : nil }.joined(separator: " ")
    }
}

extension LocalStore {
    func activityTotals(_ day: String) throws -> [AppActivityUsage] {
        try checkImport("files")
        return try AppActivityDay.read(archive().get(AppActivityDay.key(day))).entries(day)
    }

    @discardableResult
    func saveActivity(_ rows: [AppActivityUsage], batch: UUID) throws -> Bool {
        try checkImport("files")
        let library = try archive()
        var changed = false
        for (day, group) in Dictionary(grouping: rows, by: \.day) {
            let key = AppActivityDay.key(day)
            guard try library.allowed("restore:" + key) else { continue }
            let prior = try library.get(key)
            var summary = try AppActivityDay.read(prior)
            guard summary.lastBatch != batch else { continue }
            summary.add(group, batch: batch)
            try library.save(summary.capture(day: day, previous: prior), channel: "files")
            changed = true
        }
        return changed
    }
}

@MainActor final class AppActivityStore: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var excluded: [String: String]
    @Published private(set) var today = [AppActivityUsage]()
    @Published private(set) var issue = ""
    var onChanged: (() -> Void)?
    private let defaults: UserDefaults
    private let key: String
    private var unlocked = false
    private var permission: Task<Void, Never>?
    private var writing: Task<Void, Never>?
    private lazy var monitor = AppActivityMonitor(consoleUnlocked: MacConsole.isUnlocked) { [weak self] rows in
        self?.enqueue(rows)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "appActivity." + Library.hash(Library.support.path)
        enabled = defaults.bool(forKey: key + ".enabled")
        excluded = defaults.dictionary(forKey: key + ".excluded") as? [String: String] ?? [:]
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        if !value { monitor.stop() }
        enabled = value
        defaults.set(value, forKey: key + ".enabled")
        refreshPermission()
    }

    func exclude(bundleID: String, name: String) {
        excluded[bundleID.lowercased()] = name
        updateExclusions()
    }

    func include(bundleID: String) {
        excluded.removeValue(forKey: bundleID.lowercased())
        updateExclusions()
    }

    private func updateExclusions() {
        defaults.set(excluded, forKey: key + ".excluded")
        monitor.setExcludedBundleIDs(Set(excluded.keys))
    }

    func resume() {
        unlocked = true
        refreshPermission()
    }

    func suspend() {
        permission?.cancel()
        unlocked = false
        monitor.stop()
        today = []
    }

    func refreshPermission() {
        permission?.cancel()
        monitor.stop()
        issue = ""
        guard unlocked, enabled else { today = []; return }
        permission = Task { [weak self] in
            do {
                let rows = try await LocalStore.shared.activityTotals(AppActivityDay.day())
                guard let self, !Task.isCancelled, self.unlocked, self.enabled else { return }
                self.today = rows
                self.monitor.setExcludedBundleIDs(Set(self.excluded.keys))
                self.monitor.start()
            } catch {
                guard !Task.isCancelled else { return }
                self?.today = []
                self?.issue = String(localized: "已暂停，请检查「访问权限」中的「文件与录音」和原件库状态。")
            }
        }
    }

    private func enqueue(_ rows: [AppActivityUsage]) {
        let previous = writing
        let batch = UUID()
        writing = Task { [weak self] in
            await previous?.value
            do {
                let changed = try await LocalStore.shared.saveActivity(rows, batch: batch)
                if changed { self?.onChanged?() }
                let totals = try await LocalStore.shared.activityTotals(AppActivityDay.day())
                guard let self, self.enabled, self.unlocked else { return }
                self.today = totals
                self.issue = ""
            } catch {
                guard let self, self.enabled, self.unlocked else { return }
                self.issue = String(localized: "未能保存本次统计，请检查原件库和文件访问权限。")
            }
        }
    }
}
