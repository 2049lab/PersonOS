import Foundation

/// A single, visible preview. File identity and the rendered turn sequence
/// both have to match on confirmation. Never mark a source file as synced.
struct SaveSessionPreview: Sendable {
    typealias IsOpen = @MainActor @Sendable () -> Bool
    let turns: [SessionTurn]
    private let entry: LocalSession
    private let version: SourceVersion
    private let scope: Scope
    private let isOpen: IsOpen

    fileprivate struct Scope: Equatable, Sendable {
        let generation: String
        let legacy, l2, history, l3, paused, chat: Bool

        init(_ policy: SessionPolicy) {
            generation = policy.generation
            legacy = policy.legacy
            l2 = policy.l2
            history = policy.history
            l3 = policy.l3
            paused = policy.paused
            chat = policy.chat
        }
    }

    var explanation: String {
        let local = "将当前会话的 \(turns.count.formatted()) 条发言保存到本机原件库，不保存图片。不会开启持续同步或导入其他会话。"
        let analysis: String
        if scope.legacy {
            analysis = "独立整理任务可能按已有设置向模型发送这条会话的内容。"
        } else if scope.l2 {
            let limit = scope.history ? "现有授权包括历史会话。" : "只有开启摘要后新建的会话才可发送。"
            let contents = scope.l3 ? "对话片段、摘要和本人发言摘录" : "对话片段"
            let status = scope.paused || !scope.chat ? "目前已暂停，恢复后" : ""
            analysis = "\(limit)\(status)符合范围的\(contents)会发送给已授权的模型，可能产生费用。"
        } else {
            analysis = "会话摘要未开启。保存不会开启模型发送。"
        }
        return local + "\n\n" + analysis
    }

    @MainActor static func open(_ entry: LocalSession, isOpen: @escaping IsOpen) async throws -> Self {
        try Task.checkCancellation()
        guard isOpen(), let scope = try await LocalStore.shared.previewScope(entry), isOpen() else {
            throw LocalFailure("这条预览已不可用，请重新打开会话。")
        }
        let (turns, version) = try await SessionReader(entry).preview()
        try Task.checkCancellation()
        guard isOpen(), try await LocalStore.shared.previewScope(entry) == scope, isOpen() else {
            throw LocalFailure("会话或权限已变化，请重新打开会话。")
        }
        return Self(turns: turns, entry: entry, version: version, scope: scope, isOpen: isOpen)
    }

    @MainActor func save() async throws -> Bool {
        try Task.checkCancellation()
        guard isOpen() else { throw CancellationError() }
        guard let current = try await LocalStore.shared.previewScope(entry) else { return false }
        guard current == scope, isOpen() else { throw Self.changed }
        let capture = try await SessionReader(entry).confirmedCapture(version, matching: turns)
        try Task.checkCancellation()
        guard isOpen() else { throw CancellationError() }
        return try await LocalStore.shared.savePreview(capture, entry: entry, version: version, scope: scope, isOpen: isOpen)
    }

    fileprivate static var changed: LocalFailure { LocalFailure("来源或授权已变化，请重新加载后核对。") }

    fileprivate struct SourceVersion: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let stamp: String

        static func read(_ entry: LocalSession) throws -> (AgentFile, Self) {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: entry.file.path)
            let root = Library.agentHome.appendingPathComponent(entry.agent.directory).path
            let archived = Library.agentHome.appendingPathComponent(".codex/archived_sessions").path
            let inSource = entry.agent == .hermes ? url.path == root : url.path.hasPrefix(root + "/")
            var info = stat()
            guard !entry.isInternal, !entry.id.isEmpty,
                  inSource || (entry.agent == .codex && url.path.hasPrefix(archived + "/")),
                  url.resolvingSymlinksInPath().path == url.path,
                  lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  let file = AgentFile(url) else { throw SaveSessionPreview.changed }
            return (file, Self(device: info.st_dev, inode: info.st_ino, stamp: file.stamp))
        }
    }
}

private extension SessionReader {
    func preview() throws -> ([SessionTurn], SaveSessionPreview.SourceVersion) {
        let (_, version) = try SaveSessionPreview.SourceVersion.read(entry)
        let turns = try conversation()
        guard !turns.isEmpty, try SaveSessionPreview.SourceVersion.read(entry).1 == version else {
            throw SaveSessionPreview.changed
        }
        return (turns, version)
    }

    func confirmedCapture(_ version: SaveSessionPreview.SourceVersion, matching turns: [SessionTurn]) throws -> Capture {
        let (file, current) = try SaveSessionPreview.SourceVersion.read(entry)
        guard current == version else { throw SaveSessionPreview.changed }
        let entries = try file.captures(from: entry.agent, selecting: entry.id)
        guard entries.count == 1, let capture = entries.first, capture.id == entry.key,
              let messages = capture.turns, messages.elementsEqual(turns, by: {
                  $0.role == $1.role && $0.at == $1.at && $0.text == $1.text && $0.imageCount == $1.imageCount
              }) else { throw SaveSessionPreview.changed }
        return capture
    }
}

private extension LocalStore {
    func previewScope(_ entry: LocalSession) throws -> SaveSessionPreview.Scope? {
        try Task.checkCancellation()
        let library = try archive()
        let policy = try SessionPolicy(library.db)
        guard policy.agents, try library.allowed("restore:" + entry.key),
              try library.allowed("local-journal:" + entry.key) else {
            throw LocalFailure("会话访问已暂停或原件已移除。")
        }
        guard try library.db.run("SELECT 1 FROM originals WHERE id=?", [entry.key]).isEmpty else { return nil }
        return SaveSessionPreview.Scope(policy)
    }

    func savePreview(_ capture: Capture, entry: LocalSession, version: SaveSessionPreview.SourceVersion,
                     scope: SaveSessionPreview.Scope, isOpen: SaveSessionPreview.IsOpen) async throws -> Bool {
        let library = try archive()
        guard await isOpen() else { throw CancellationError() }
        guard let current = try previewScope(entry) else { return false }
        guard scope == current, capture.id == entry.key,
              try SaveSessionPreview.SourceVersion.read(entry).1 == version else { throw SaveSessionPreview.changed }
        try Task.checkCancellation()
        try library.save(capture, channel: "agents")
        return true
    }
}
