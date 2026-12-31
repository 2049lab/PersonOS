import Combine
import Foundation

/// Choices stay in memory until the user confirms the preview. Only the selected
/// names, opaque scope IDs and last successful cursor survive a restart.
@MainActor final class ConnectedStore: ObservableObject {
    private struct Grant: Codable {
        let scope: ConnectedSelection
        let choices: [ConnectedChoice]
        var cursor: String?
        var checked: Date?
    }

    @Published private var grants: [ConnectedSource: Grant] = [:]
    @Published private var messages: [ConnectedSource: String] = [:]
    @Published private var busy: Set<ConnectedSource> = []
    @Published private var pendingRemoval = Set<ConnectedSource>()
    @Published private var clearing = Set<ConnectedSource>()
    private var fixes: [ConnectedSource: URL] = [:]
    private var authorizing = Set<ConnectedSource>()
    private var offered: [ConnectedSource: [ConnectedChoice]] = [:]
    private var reviewed: [ConnectedSource: ConnectedSelection] = [:]
    private static let removalMarker = "remove-credentials"
    private var active = false
    private var generation = 0
    private var scheduler: Task<Void, Never>?
    private let defaults: UserDefaults
    private let key = "connections." + Library.hash(Library.support.path) + "."
    var onChanged: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        GoogleBrowserPrompt.shared.onChanged = { [weak self] in self?.objectWillChange.send() }
        for source in ConnectedSource.allCases {
            if source.google, defaults.string(forKey: key + source.id) == Self.removalMarker {
                pendingRemoval.insert(source)
                continue
            }
            guard let data = defaults.data(forKey: key + source.id),
                  let grant = try? JSONDecoder().decode(Grant.self, from: data),
                  Self.valid(source, grant.scope, in: grant.choices) else { continue }
            grants[source] = grant
        }
    }

    func settings(_ source: ConnectedSource) -> URL? { fixes[source] }
    func canReopen(_ source: ConnectedSource) -> Bool { GoogleBrowserPrompt.shared.pending[source] != nil }
    func reopen(_ source: ConnectedSource) -> Bool { GoogleBrowserPrompt.shared.reopen(source) }
    // Keep the cleanup action reachable even in a build without OAuth configuration.
    var linked: Set<ConnectedSource> { Set(grants.keys).union(pendingRemoval) }
    func isConnected(_ source: ConnectedSource) -> Bool { grants[source] != nil }
    func needsCleanup(_ source: ConnectedSource) -> Bool { pendingRemoval.contains(source) }
    func isBusy(_ source: ConnectedSource) -> Bool { busy.contains(source) || clearing.contains(source) }
    func selection(_ source: ConnectedSource) -> ConnectedSelection { grants[source]?.scope ?? ConnectedSelection() }
    func selectedChoices(_ source: ConnectedSource) -> [ConnectedChoice] { grants[source]?.choices ?? [] }
    func status(_ source: ConnectedSource) -> String {
        if needsCleanup(source) { return String(localized: "同步已停止，仍需移除这台 Mac 钥匙串中的 Google 授权。") }
        if let message = messages[source] { return message }
        guard let last = grants[source]?.checked else { return "" }
        return String(localized: "上次同步") + "  " + last.formatted(date: .abbreviated, time: .shortened)
    }

    private static func reader(_ source: ConnectedSource) -> any ConnectedReader {
        switch source {
        case .mail: ConnectedMail()
        case .contacts: ConnectedContacts()
        case .github: ConnectedGitHub()
        default: ConnectedGoogleAPI(source: source)
        }
    }

    private static func valid(_ source: ConnectedSource, _ selection: ConnectedSelection, in items: [ConnectedChoice]) -> Bool {
        !selection.ids.isEmpty && selection.ids.count <= source.limit &&
            selection.ids.isSubset(of: Set(items.map(\.id))) &&
            selection.options.isSubset(of: Set(source.options.map(\.key)))
    }

    private func check(_ session: Int) throws {
        try Task.checkCancellation()
        guard session == generation, active, MacConsole.isUnlocked() else { throw CancellationError() }
    }

    private func prepare(_ session: Int) async throws {
        try check(session)
        do { try await LocalStore.shared.checkImport("files") }
        catch { throw ConnectedFailure(error.localizedDescription) }
        try check(session)
    }

    private func begin(_ source: ConnectedSource, removing: Bool = false) throws -> Int {
        try check(generation)
        guard removing || !needsCleanup(source) else { throw ConnectedFailure(status(source)) }
        guard !isBusy(source) else { throw ConnectedFailure(String(localized: "正在同步")) }
        busy.insert(source)
        return generation
    }

    private static func explain(_ error: Error) -> ConnectedFailure {
        if let failure = error as? ConnectedFailure { return failure }
        if let error = error as? LocalizedError, let message = error.errorDescription {
            return ConnectedFailure(message)
        }
        return ConnectedFailure(String(localized: "本次读取未完成，请稍后重试。"))
    }

    func choices(_ source: ConnectedSource) async throws -> [ConnectedChoice] {
        let session = try begin(source)
        defer { busy.remove(source) }
        reviewed[source] = nil
        do {
            try await prepare(session)
            if source.google { authorizing.insert(source) }
            let choices = try await Self.reader(source).choices()
            try check(session)
            offered[source] = choices
            return choices
        } catch { throw Self.explain(error) }
    }

    func closePicker(_ source: ConnectedSource) {
        offered[source] = nil
        reviewed[source] = nil
        guard authorizing.remove(source) != nil, !isConnected(source) else { return }
        // A cancelled first connection may already have written a token.
        // Serialize deletion with the next grant, even while the picker task unwinds.
        markForRemoval(source)
        clearing.insert(source)
        Task {
            defer { clearing.remove(source) }
            do { try await removeCredentials(source) }
            catch { messages[source] = Self.explain(error).message }
        }
    }

    private func markForRemoval(_ source: ConnectedSource) {
        // Replace the entire grant before touching Keychain. On restart this single
        // marker permits deletion, never a read or a new authorization.
        defaults.set(Self.removalMarker, forKey: key + source.id)
        pendingRemoval.insert(source)
    }

    private func removeCredentials(_ source: ConnectedSource) async throws {
        do { try await Self.reader(source).disconnect() }
        catch { throw ConnectedFailure(String(localized: "无法读写本机钥匙串，请解锁后重试。")) }
        defaults.removeObject(forKey: key + source.id)
        pendingRemoval.remove(source)
    }

    func preview(_ source: ConnectedSource, selection: ConnectedSelection) async throws -> ConnectedBatch {
        let session = try begin(source)
        defer { busy.remove(source) }
        reviewed[source] = nil
        guard Self.valid(source, selection, in: offered[source] ?? []) else {
            throw ConnectedFailure(String(localized: "选中的内容已不可用，请重新选择。"))
        }
        do {
            try await prepare(session)
            let batch = try await Self.reader(source).read(selection, mode: .preview, cursor: nil)
            try check(session)
            reviewed[source] = selection
            return batch
        } catch { throw Self.explain(error) }
    }

    func connect(_ source: ConnectedSource, selection: ConnectedSelection) async throws {
        guard selection == reviewed[source], let items = offered[source],
              Self.valid(source, selection, in: items) else {
            throw ConnectedFailure(String(localized: "选中的内容已不可用，请重新选择。"))
        }
        let grant = Grant(scope: selection, choices: items.filter { selection.ids.contains($0.id) })
        do {
            try await sync(source, grant: grant, mode: .manual)
            reviewed[source] = nil
        } catch { throw Self.explain(error) }
    }

    func disconnect(_ source: ConnectedSource) async throws {
        let session = try begin(source, removing: true)
        defer { busy.remove(source) }
        if source.google { markForRemoval(source) }
        else { defaults.removeObject(forKey: key + source.id) }
        authorizing.remove(source)
        fixes[source] = nil
        grants[source] = nil
        offered[source] = nil
        reviewed[source] = nil
        messages[source] = nil
        try check(session)
        if source.google { try await removeCredentials(source) }
        else { try await Self.reader(source).disconnect() }
    }

    func syncNow(_ source: ConnectedSource) async {
        await syncExisting(source, mode: .manual)
    }

    func resume() {
        active = true
        schedule()
    }

    func suspend() {
        active = false
        generation += 1
        scheduler?.cancel()
        scheduler = nil
        for source in Set(offered.keys).union(authorizing) { closePicker(source) }
        messages.removeAll()
    }

    func refreshPermission() {
        generation += 1
        schedule()
    }

    private func schedule() {
        scheduler?.cancel()
        guard active else { return }
        scheduler = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                for source in ConnectedSource.allCases {
                    if Task.isCancelled { return }
                    await self?.syncExisting(source, mode: .background)
                }
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
            }
        }
    }

    private func syncExisting(_ source: ConnectedSource, mode: ConnectedMode) async {
        guard active, let grant = grants[source], !isBusy(source), MacConsole.isUnlocked(),
              mode != .background || offered[source] == nil else { return }
        do { try await sync(source, grant: grant, mode: mode) }
        catch is CancellationError { return }
        catch {
            if active && !Task.isCancelled {
                let failure = Self.explain(error)
                messages[source] = failure.message
                fixes[source] = failure.settings
            }
        }
    }

    private func sync(_ source: ConnectedSource, grant: Grant, mode: ConnectedMode) async throws {
        let session = try begin(source)
        defer { busy.remove(source) }
        let reader = Self.reader(source)
        var saved = grant
        var writes = 0
        defer { if writes > 0 { onChanged?() } }
        // Bound catch-up. A subsequent pass resumes at the last committed page.
        for step in 0..<10 {
            do {
                try await prepare(session)
                let batch = try await reader.read(saved.scope, mode: mode, cursor: saved.cursor)
                try check(session)
                for start in stride(from: 0, to: batch.records.count, by: 50) {
                    let page = Array(batch.records[start..<min(start + 50, batch.records.count)])
                    try check(session)
                    writes += try await LocalStore.shared.saveConnected(page, source: source)
                    await Task.yield()
                }
                try check(session)
                saved.cursor = batch.cursor
                saved.checked = Date()
                defaults.set(try JSONEncoder().encode(saved), forKey: key + source.id)
                fixes[source] = nil
                grants[source] = saved
                let result = writes == 0 ? String(localized: "已同步，无新内容") : String(localized: "新增或更新 \(writes.formatted()) 条")
                messages[source] = [Date().formatted(date: .omitted, time: .shortened), result, batch.notice]
                    .compactMap { $0 }.joined(separator: " · ")
                if !batch.hasMore { break }
            } catch {
                try check(session)
                guard step > 0 else { throw error }
                let failure = Self.explain(error)
                messages[source] = String(localized: "已保存部分记录，下次将继续同步。") + " " + failure.message
                fixes[source] = failure.settings
                return
            }
        }
    }
}

extension LocalStore {
    func saveConnected(_ records: [ConnectedRecord], source: ConnectedSource) throws -> Int {
        try checkImport("files")
        guard !records.isEmpty else { return 0 }
        let library = try archive()
        let keys = records.map { "connected-" + source.id + "-" + Library.hash($0.id) }
        let marks = Array(repeating: "?", count: keys.count).joined(separator: ",")
        let rows = try library.db.run("SELECT id,anchor FROM originals WHERE id IN (\(marks))", keys)
        var anchors = Dictionary(uniqueKeysWithValues: rows.map { ($0["id"], $0["anchor"]) })
        var written = 0
        for (id, row) in zip(keys, records) {
            try Task.checkCancellation()
            let fingerprint = Library.hash([row.title, row.text, row.date.map { String($0.timeIntervalSince1970) } ?? ""]
                .joined(separator: "\u{0}"))
            guard anchors[id] != fingerprint, try library.allowed("restore:" + id) else { continue }
            let prior = try library.get(id)
            var capture = prior ?? Capture(id: id, kind: "file", url: row.url, title: row.title,
                                           text: row.text, source: source.name)
            if try library.allowed("custom-title:" + id) { capture.title = row.title }
            capture.text = row.text
            capture.occurred = row.date?.timeIntervalSince1970
            capture.anchor = fingerprint
            capture.updated = Date().timeIntervalSince1970
            try library.save(capture, channel: "files")
            anchors[id] = fingerprint
            written += 1
        }
        return written
    }
}
