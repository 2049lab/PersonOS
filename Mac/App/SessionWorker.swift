import Darwin
import Foundation
import SQLite3
import os

/// An atomic, numeric projection of one worker pass. Never load conversation
/// text or infer an overall percentage by adding unlike stage counters.
struct SessionProgress: Decodable, Equatable, Sendable {
    let version: Int
    let pid: Int32
    private(set) var state: String
    let stage: String
    let completed, total, pending, retry, blocked: Int
    let l1Sessions, l2Sessions: Int?
    private(set) var inFlight: Int
    let startedAt, updatedAt, elapsed: Double

    var fraction: Double? {
        guard total > 0, completed <= total else { return nil }
        return Double(completed) / Double(total)
    }

    private static let titles = [
        "inventory": "核对会话原件", "l1": "本机统计", "l2": "生成会话摘要", "changes": "梳理变化",
        "paths": "提取项目与目标", "structure": "提取关系与研究方法", "assignments": "核对项目与目标的关系",
        "publishing": "核对并发布结果"
    ]
    var stageTitle: String { Self.titles[stage] ?? "会话整理" }
    var unitTitle: String { stage == "l2" ? "片段" : stage == "l1" ? "统计范围" : "会话" }

    fileprivate static func directory() -> Int32? {
        let home = open(Library.support.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard home >= 0 else { return nil }
        defer { close(home) }
        let fd = openat(home, "TiMem/sessions", O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    fileprivate static func isPrivate(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    static func read(pid: Int32? = nil) -> Self? {
        guard let folder = directory() else { return nil }
        defer { close(folder) }
        let fd = openat(folder, "progress.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, isPrivate(info) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? input.read(upToCount: 16_385), data.count <= 16_384,
              var value = try? decoder.decode(Self.self, from: data),
              value.version == 1, value.pid > 0, pid == nil || value.pid == pid,
              ["running", "paused", "waiting", "completed", "failed", "interrupted"].contains(value.state),
              titles[value.stage] != nil, value.startedAt >= 0, value.updatedAt >= value.startedAt,
              value.elapsed >= 0, value.elapsed < Double(Int.max),
              (value.l1Sessions ?? 0) >= 0, (value.l2Sessions ?? 0) >= 0,
              [value.completed, value.total, value.pending, value.blocked, value.retry, value.inFlight].allSatisfy({ $0 >= 0 })
        else { return nil }
        if value.state == "running", kill(value.pid, 0) == -1, errno == ESRCH {
            value.state = "interrupted"
            value.inFlight = 0
        }
        return value
    }
}

/// One managed pass. The input pipe remains open as an authorization lease.
/// On cancellation the child is signalled even if it is waiting on a provider.
enum SessionWorker {
    /// Validate the native library identity without starting Codex. The worker
    /// receives a CLI home only for an explicit probe or a granted Codex pass.
    static func codexHome() -> String? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CFFIXED_USER_HOME"] == nil, let user = getpwuid(getuid()) else { return nil }
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        guard FileManager.default.homeDirectoryForCurrentUser.path == home.path,
              home.resolvingSymlinksInPath().path == home.path,
              environment["HOME"].map({ $0 == home.path }) ?? true else { return nil }
        if Library.separateInstall {
            let prefix = "com.personos.library."
            guard let bundle = Bundle.main.bundleIdentifier, bundle.hasPrefix(prefix),
                  let id = UUID(uuidString: String(bundle.dropFirst(prefix.count))),
                  bundle == prefix + id.uuidString.lowercased() else { return nil }
            let parent = home.appendingPathComponent("Library/Application Support/PersonOS Libraries")
            let root = parent.appendingPathComponent(id.uuidString.lowercased())
            guard environment["PERSONOS_HOME"] == root.path, Library.support.path == root.path,
                  environment["PERSONOS_MEDIA"] == root.appendingPathComponent("Media").path,
                  Library.kristal.path == root.appendingPathComponent(".kristal").path else { return nil }
            for dir in [parent, root, Library.kristal] {
                var info = stat()
                guard dir.resolvingSymlinksInPath().path == dir.path,
                      lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                      info.st_mode & 0o077 == 0, info.st_uid == getuid() else { return nil }
            }
        } else {
            guard environment["PERSONOS_HOME"] == nil,
                  Library.support.path == home.appendingPathComponent("Library/Application Support/PersonOS").path,
                  Library.kristal.path == home.appendingPathComponent(".kristal").path else { return nil }
        }
        let path = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        guard FileManager.default.isExecutableFile(atPath: path),
              VerifiedPlugin.signedCodex(at: URL(fileURLWithPath: path)) else { return nil }
        return home.path
    }

    struct Request: Encodable, Sendable {
        let action: String
        let support = Library.support.path
        let archive = Library.kristal.path
        let generation: String?
        var modelID, model, endpoint, apiKey, provider: String?
        var history, l3: Bool?

        /// No source access, policy generation or provider key for a login probe.
        init() {
            action = "codex_probe"
            generation = nil
        }

        init(policy: SessionPolicy, selected: PAModel?) throws {
            guard !policy.legacy else { throw LocalFailure("已由独立任务托管。") }
            generation = policy.generation.isEmpty ? nil : policy.generation
            guard policy.canSend, let selected, selected.id == policy.modelID,
                  selected.sessionRoute == policy.route, let url = selected.sessionEndpoint,
                  selected.sessionCompatible else {
                action = "index"
                return
            }
            action = "run"
            modelID = selected.id
            model = selected.model
            endpoint = url.absoluteString
            if selected.api == .codex { provider = "codex" }
            else { apiKey = selected.sessionKey }
            history = policy.history
            l3 = policy.l3
        }
    }

    struct Reply: Decodable, Sendable {
        let state: String
        let model: String?
        let l1_sessions, l2_sessions, pending, blocked, empty: Int?
        let paths: [String: Int]?
        let issue: String?
        let paused: Bool?
    }

    struct Counts: Sendable {
        let total, summaries, pending, blocked: Int
    }

    /// Older standalone workers have no progress publisher. Read their durable
    /// counters without taking the writer lock or reading any returned text.
    static func storedCounts(legacy: Bool = SessionPolicy.independentWorker) throws -> Counts? {
        // Closing an independent descriptor to an SQLite file can release
        // other connections' process-wide POSIX locks. Inspect metadata only.
        guard let folder = SessionProgress.directory() else { return nil }
        defer { close(folder) }
        var info = stat()
        var directory = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(folder, F_GETPATH, &directory) == 0,
              fstatat(folder, "reading.sqlite3", &info, AT_SYMLINK_NOFOLLOW) == 0,
              SessionProgress.isPrivate(info) else { return nil }
        let path = URL(fileURLWithPath: String(cString: directory)).appendingPathComponent("reading.sqlite3")
        let db = try SQL(path, readOnly: true)
        do {
            return try counts(db)
        } catch {
            // macOS SQLite returns CANTOPEN while preparing a SELECT on some
            // checkpointed WAL files. Never opt a standalone installation in.
            guard sqlite3_errcode(db.db) == SQLITE_CANTOPEN, !legacy, !SessionPolicy.independentWorker,
                  ["-wal", "-shm"].allSatisfy({ suffix in
                      fstatat(folder, "reading.sqlite3" + suffix, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
                  }) else { throw error }
            return try counts(SQL(path, existingQueryOnly: true))
        }
    }

    private static func counts(_ db: SQL) throws -> Counts? {
        guard let row = try db.run("""
            WITH counts AS (
                SELECT s.id, count(p.id) n, count(p.answer) done,
                    sum(p.id IS NOT NULL AND p.answer IS NULL AND p.retry IS NULL) failed
                FROM sessions s LEFT JOIN parts p USING (id) GROUP BY s.id
            )
            SELECT count(*) AS total, coalesce(sum(n > 0 AND n = done), 0) AS summaries,
                coalesce(sum(n > done AND failed = 0), 0) AS pending, coalesce(sum(failed), 0) AS blocked FROM counts
            """).first, let total = Int(row["total"]), let summaries = Int(row["summaries"]),
              let pending = Int(row["pending"]), let blocked = Int(row["blocked"]) else { return nil }
        return Counts(total: total, summaries: summaries, pending: pending, blocked: blocked)
    }

    typealias Monitor = @MainActor @Sendable (SessionProgress) -> Void

    static func run(_ request: Request, progress: Monitor? = nil) async throws -> Reply {
        let job = Process()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let watcher = progress.map { update in
            Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    if job.isRunning, let current = SessionProgress.read(pid: job.processIdentifier) {
                        await MainActor.run { if !Task.isCancelled { update(current) } }
                    }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
        defer { watcher?.cancel() }
        let reply: Reply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try execute(request, job: job, cancelled: cancelled)
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if job.isRunning { job.terminate() }
        }
        watcher?.cancel()
        if let progress, !Task.isCancelled, let last = SessionProgress.read(pid: job.processIdentifier) {
            await progress(last)
        }
        return reply
    }

    private static func execute(_ request: Request, job: Process,
                                cancelled: OSAllocatedUnfairLock<Bool>) throws -> Reply {
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let folder = "SessionMemory/Scripts/session_memory"
        let script = Bundle.main.url(forResource: "managed", withExtension: "py", subdirectory: folder)
            ?? binary.appendingPathComponent("Resources/\(folder)/managed.py")
        let resources = script.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let python = WorkerRuntime.python(for: resources.appendingPathComponent("Kristal/session_readings.py"))
        guard FileManager.default.isReadableFile(atPath: script.path),
              FileManager.default.isExecutableFile(atPath: python.path) else {
            throw LocalFailure("找不到会话整理组件，请检查安装。")
        }
        let input = Pipe(), output = Pipe()
        job.executableURL = python
        job.arguments = ["-IB", script.path]
        job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        if request.action == "codex_probe" || request.provider == "codex" {
            guard let home = codexHome() else {
                throw LocalFailure("当前资料库无法使用本机 ChatGPT 中的 Codex。")
            }
            job.environment?["PERSONOS_CODEX_HOME"] = home
            if Library.separateInstall {
                job.environment?["PERSONOS_CODEX_LIBRARY_BUNDLE"] = Bundle.main.bundleIdentifier
            }
        }
        job.currentDirectoryURL = script.deletingLastPathComponent()
        job.qualityOfService = .utility
        job.standardInput = input
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        var line = try JSONEncoder().encode(request)
        line.append(10)
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        try job.run()
        let writer = input.fileHandleForWriting
        defer {
            try? writer.close()
            if job.isRunning { job.terminate() }
        }
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try writer.write(contentsOf: line)
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        job.waitUntilExit()
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        guard let last = data.split(separator: 10).last,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(last)),
              job.terminationStatus == 0 || reply.issue != nil else {
            throw LocalFailure("整理任务意外退出，已保留上次进度。")
        }
        return reply
    }
}
