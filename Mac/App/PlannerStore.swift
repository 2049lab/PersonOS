import Combine
import Foundation

extension PlannerRecord {
    // The reader already hashes the source kind, calendar, item and recurrence.
    var archiveID: String { "apple-planner-" + id }
    var fingerprint: String {
        Library.hash([title, text, String(occurred.timeIntervalSince1970)].joined(separator: "\u{0}"))
    }
}

extension LocalStore {
    func savePlanner(_ rows: [PlannerRecord], kind: PlannerKind) throws -> Int {
        try checkImport("files")
        guard !rows.isEmpty else { return 0 }
        let library = try archive()
        // Each reader batch is bounded to 500. Skip unchanged originals with one index lookup.
        let slots = Array(repeating: "?", count: rows.count).joined(separator: ",")
        let stored = try library.db.run("SELECT id,anchor FROM originals WHERE id IN (\(slots))", rows.map(\.archiveID))
        var anchors = Dictionary(uniqueKeysWithValues: stored.map { ($0["id"], $0["anchor"]) })
        var written = 0
        for row in rows {
            try Task.checkCancellation()
            let id = row.archiveID
            let digest = row.fingerprint
            guard anchors[id] != digest, try library.allowed("restore:" + id) else { continue }
            let prior = try library.get(id)
            var capture = prior ?? Capture(id: id, kind: "file", url: "", title: row.title, text: row.text,
                                           source: kind == .events ? "Apple 日历" : "Apple 提醒事项")
            if try library.allowed("custom-title:" + id) { capture.title = row.title }
            capture.text = row.text
            capture.occurred = row.occurred.timeIntervalSince1970
            capture.timeSource = kind == .events ? "日程开始时间" : "提醒事项时间"
            capture.anchor = digest
            capture.updated = Date().timeIntervalSince1970
            try library.save(capture, channel: "files")
            anchors[id] = digest
            written += 1
        }
        return written
    }
}

@MainActor final class PlannerStore: ObservableObject {
    @Published private(set) var selections: [PlannerKind: Set<String>] = [:]
    @Published private(set) var lists: [PlannerKind: [PlannerCalendar]] = [:]
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    var enabled: Bool { selections.values.contains { !$0.isEmpty } }
    var onChanged: (() -> Void)?

    private let defaults: UserDefaults
    private let key: String
    private lazy var reader = PlannerReader()
    private var unlocked = false
    private var work: Task<Void, Never>?
    private var permission: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "applePlanner." + Library.hash(Library.support.path) + "."
        for kind in PlannerKind.allCases {
            selections[kind] = Set(defaults.stringArray(forKey: key + kind.rawValue) ?? [])
        }
    }

    func authorized(_ kind: PlannerKind) -> Bool { reader.authorized(kind) }

    func request(_ kind: PlannerKind) {
        guard unlocked, !busy else { return }
        busy = true
        permission = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                try await LocalStore.shared.checkImport("files")
                try Task.checkCancellation()
                let granted = try await reader.request(kind)
                try Task.checkCancellation()
                try await LocalStore.shared.checkImport("files")
                try Task.checkCancellation()
                status = granted ? "" : String(localized: "请在系统设置的「隐私与安全性」中允许完全访问。")
                refreshLists()
                if granted && enabled { schedule() }
            } catch {
                if !Task.isCancelled { status = Self.feedback(error) }
            }
        }
    }

    // The Hub reader exposes its private error type through LocalizedError.
    private static func feedback(_ error: Error) -> String {
        let message = error.localizedDescription
        switch message {
        case "请在系统设置中允许 PersonOS 读取所选来源。": return String(localized: "请在系统设置中允许 PersonOS 读取所选来源。")
        case "选中的日历或清单已不可用，请重新选择。": return String(localized: "选中的日历或清单已不可用，请重新选择。")
        case "本次读取未完成，请稍后重试。": return String(localized: "本次读取未完成，请稍后重试。")
        default: return message
        }
    }

    func refreshLists() {
        guard unlocked else { return }
        for kind in PlannerKind.allCases {
            lists[kind] = authorized(kind) ? reader.calendars(kind) : []
        }
    }

    func select(_ kind: PlannerKind, ids: Set<String>) {
        guard ids.isEmpty || (unlocked && authorized(kind) && ids.isSubset(of: (lists[kind] ?? []).map(\.id))) else { return }
        selections[kind] = ids
        defaults.set(ids.sorted(), forKey: key + kind.rawValue)
        schedule(debounce: true)
    }

    func resume() {
        unlocked = true
        schedule()
    }

    func suspend() {
        unlocked = false
        schedule()
        lists = [:]
    }

    func refreshPermission() {
        lists = [:]
        schedule()
    }

    func syncNow() { schedule() }

    private func schedule(debounce: Bool = false) {
        permission?.cancel()
        work?.cancel()
        busy = false
        status = ""
        guard unlocked && enabled else { return }
        work = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(400)) }
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.syncSelected()
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
            }
        }
    }

    private func syncSelected() async {
        guard !busy, unlocked, MacConsole.isUnlocked() else { return }
        busy = true
        defer { if !Task.isCancelled { busy = false } }
        let now = Date()
        var result = [String]()
        for kind in PlannerKind.allCases {
            guard let ids = selections[kind], !ids.isEmpty else { continue }
            let name = kind == .events ? String(localized: "日历") : String(localized: "提醒事项")
            do {
                try Task.checkCancellation()
                try await LocalStore.shared.checkImport("files")
                try Task.checkCancellation()
                let rows = try await reader.read(kind, ids: ids, now: now)
                try Task.checkCancellation()
                guard MacConsole.isUnlocked() else { return }
                let writes = try await LocalStore.shared.savePlanner(rows, kind: kind)
                try Task.checkCancellation()
                if writes > 0 { onChanged?() }
                let message = writes == 0 ? String(localized: "已检查 \(rows.count.formatted()) 条") : String(localized: "新增或更新 \(writes.formatted()) 条")
                result.append(name + " " + message)
            } catch is CancellationError { return }
            catch {
                if Task.isCancelled { return }
                if !authorized(kind) { lists[kind] = [] }
                result.append(name + " · " + Self.feedback(error))
            }
        }
        status = ([now.formatted(date: .omitted, time: .shortened)] + result).joined(separator: " · ")
    }
}
