import Foundation

/// The original library owns visibility and dialogue. A queue entry can
/// explain progress, but can never add an original to this list.
enum SessionFlowSources {
    enum Stage: String, Decodable, Hashable, Sendable {
        case pending, processing, completed, empty, retry, blocked, stale, unavailable

        var title: String {
            switch self {
            case .pending: "未开始"
            case .processing: "部分完成"
            case .completed: "已完成"
            case .empty: "已完成，无结果"
            case .retry: "等待重试"
            case .blocked: "未通过校验"
            case .stale: "已过期"
            case .unavailable: "暂不可用"
            }
        }
    }

    struct Row: Identifiable, Hashable, Sendable {
        let id, item: String
        let version: Int
        let title, agent: String
        let date: Date?
        let l1, l2, changes, paths, structure, assignments: Stage
        var originalID: String { id }
        var l3: Stage {
            let stages = [changes, paths, structure, assignments]
            for stage in [Stage.stale, .blocked, .retry, .unavailable] where stages.contains(stage) {
                return stage
            }
            if stages.allSatisfy({ $0 == .pending }) { return .pending }
            if stages.contains(.pending) || stages.contains(.processing) { return .processing }
            return stages.contains(.completed) ? .completed : .empty
        }
    }

    fileprivate struct Status: Decodable, Sendable {
        let item: String
        let version: Int
        let l1, l2, changes, paths, structure, assignments: Stage
    }

    @MainActor static func load(canPresent: @MainActor () -> Bool) async throws -> [Row] {
        guard canPresent(), !Task.isCancelled else { return [] }
        let store = LocalStore.shared
        guard try await store.flowAllowed(), canPresent(), !Task.isCancelled else { return [] }
        let states = await statuses()
        guard canPresent(), !Task.isCancelled else { return [] }
        let rows = try await store.flowRows(states)
        guard canPresent(), !Task.isCancelled else { return [] }
        return rows
    }

    @MainActor static func dialogue(_ row: Row, canPresent: @MainActor () -> Bool) async throws -> [SessionTurn] {
        guard canPresent(), !Task.isCancelled else { return [] }
        let turns = try await LocalStore.shared.flowDialogue(row)
        guard canPresent(), !Task.isCancelled else { return [] }
        return turns
    }

    /// Use the same packaged grant, recipe and device checks as SessionReadings.
    /// A missing queue is normal before the first local pass. An unreadable
    /// queue is unknown, and must not be presented as a fresh empty queue.
    @concurrent private static func statuses() async -> [String: Status]? {
        let database = Library.support.appendingPathComponent("TiMem/sessions/reading.sqlite3")
        guard FileManager.default.fileExists(atPath: database.path) else { return [:] }
        let job = Process()
        return await withTaskCancellationHandler {
            let executable = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            let script = Bundle.main.url(forResource: "session_readings", withExtension: "py", subdirectory: "Kristal")
                ?? executable.appendingPathComponent("Resources/Kristal/session_readings.py")
            let folder = script.deletingLastPathComponent()
            guard FileManager.default.isReadableFile(atPath: folder.appendingPathComponent("session_recipe.json").path)
            else { return nil }
            let pipe = Pipe()
            job.executableURL = WorkerRuntime.python(for: script)
            job.arguments = ["-ISB", "-c", projection, folder.path, Library.support.path, Library.kristal.path]
            job.currentDirectoryURL = folder
            job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
            job.standardInput = FileHandle.nullDevice
            job.standardError = FileHandle.nullDevice
            job.standardOutput = pipe
            guard !Task.isCancelled, (try? job.run()) != nil else { return nil }
            let timeout = DispatchWorkItem { if job.isRunning { job.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer {
                timeout.cancel()
                if job.isRunning { job.terminate() }
            }
            guard !Task.isCancelled, let data = try? pipe.fileHandleForReading.readToEnd() else { return nil }
            job.waitUntilExit()
            guard job.terminationStatus == 0, !Task.isCancelled else { return nil }
            return try? JSONDecoder().decode([String: Status].self, from: data)
        } onCancel: {
            if job.isRunning { job.terminate() }
        }
    }

    // All joins are by queue key. Return only the item's version and a fixed
    // vocabulary of states. No readings, citations or event bodies cross the pipe.
    private static let projection = #"""
    import json, os, stat, sys
    from contextlib import closing
    from pathlib import Path
    sys.path.insert(0, sys.argv[1])
    import session_readings as scope
    support, archive = map(Path, sys.argv[2:])
    folder = support / "TiMem/sessions"
    path = folder / "reading.sqlite3"

    def private(file):
        try:
            info = file.lstat()
            return (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                    and info.st_nlink == 1 and not info.st_mode & 0o077)
        except FileNotFoundError:
            return False

    def settings():
        with closing(scope.story_sources.readonly(support / "PersonOS.sqlite3")) as db:
            policy = dict(db.execute("""select key,value from policy where key in
                ('session_memory_generation','session_memory_l2','session_memory_l3')"""))
        l3 = (private(folder / "timeline.enabled") and private(folder / "l3.enabled")
              and ("session_memory_generation" not in policy or
                   (policy.get("session_memory_l2") == "on" and policy.get("session_memory_l3") == "on")))
        try:
            model = scope._model(support)
        except FileNotFoundError:
            model = None
        return model, l3, policy

    def l2_state(row):
        if not row:
            return "empty"
        n, ready, failed, retry, final = row
        if failed:
            return "blocked"
        if retry:
            return "retry"
        if ready == n:
            return "completed" if final else "unavailable"
        return "processing" if ready else "pending"

    def stage(state, retry, empty):
        if state == "pending":
            return "retry" if retry else "pending"
        if state == "invalid":
            return "blocked"
        if state in ("screened", "history"):
            return "empty"
        if state == "done":
            return "empty" if empty else "completed"
        return "unavailable"

    def inspect(db, inventory, model, l3):
        db.execute("begin")
        current = scope.read_scope(db, inventory, model)
        expected = scope.digest([scope.RECIPE, model]) if model else ""
        stages = ("changes", "paths", "structure", "assignments")
        # SQLite's octet_length(column) uses the record header. The producer
        # encodes a terminal event list as compact JSON, so [] is two bytes.
        counts = {key:rest for key,*rest in db.execute("""
            select id,count(*),count(case when octet_length(answer)>0 then 1 end),
                   max(answer is null and retry is null),max(answer is null and retry>0),
                   case when count(*)=1 then max(position=0) else max(position=-1) end
              from parts group by id""")}
        contributions = {key for key, in db.execute("select distinct id from contributions")}
        results = {}
        for key,item,version,recipe,devices in db.execute("select id,item,version,recipe,devices from sessions"):
            valid = current is not None and scope._eligible(
                inventory, current, expected if recipe else "", key, item, version, recipe, devices)
            first = ("completed" if key in contributions else "empty") if valid else "stale"
            second = "stale" if not valid else "pending" if not recipe else l2_state(counts.get(key))
            initial = "stale" if second == "stale" else "pending"
            results[key] = dict(item=item, version=version, l1=first, l2=second,
                                **dict.fromkeys(stages, initial))
        if l3:
            tables = {key for key, in db.execute("select name from sqlite_master where type='table'")}
            for name in stages:
                table = "session_" + name
                if table not in tables:
                    continue
                for key, version, state, retry, empty in db.execute(
                        f"select id,version,state,retry,octet_length(events)=2 from {table}"):
                    row = results.get(key)
                    if row and row["l2"] == "completed":
                        row[name] = stage(state, retry, empty) if version == row["version"] else "stale"
        return results

    if (support.is_symlink() or folder.parent.is_symlink() or folder.is_symlink()
            or folder.stat().st_mode & 0o077 or not private(path)):
        raise PermissionError()
    scope._files(path)
    inventory = scope.state(support, archive)
    if inventory.access == "paused":
        raise PermissionError()
    config = settings()
    with closing(scope.story_sources.readonly(path)) as db:
        rows = inspect(db, inventory, *config[:2])
    if inventory != scope.state(support, archive) or config != settings():
        raise PermissionError()
    print(json.dumps(rows, separators=(",",":")))
    """#
}

extension LocalStore {
    private static let flowScope = """
        channel='agents' AND kind='conversation' AND \(visibleSource) AND \(sharedOriginal)
        AND NOT EXISTS(SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')
        """

    fileprivate func flowAllowed() throws -> Bool {
        try policyDB().run("SELECT 1 FROM policy WHERE key='agents' AND value='off'").isEmpty
    }

    fileprivate func flowRows(_ states: [String: SessionFlowSources.Status]?) throws -> [SessionFlowSources.Row] {
        guard try flowAllowed() else { return [] }
        let db = try archive().db
        let source = try db.run("""
            SELECT id,item_id,version,title,source,occurred FROM originals
            WHERE \(Self.flowScope) ORDER BY occurred DESC,id DESC
            """)
        return try source.compactMap { record in
            try Task.checkCancellation()
            let id = record["id"], item = record["item_id"]
            guard !id.isEmpty, !item.isEmpty, let version = Int(record["version"]) else { return nil }
            let candidate = states?[id]
            let status = candidate.flatMap { $0.item == item && $0.version == version ? $0 : nil }
            let fallback: SessionFlowSources.Stage = states == nil ? .unavailable : candidate == nil ? .pending : .stale
            let date = Double(record["occurred"]).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
            return SessionFlowSources.Row(id: id, item: item, version: version, title: record["title"],
                agent: record["source"], date: date, l1: status?.l1 ?? fallback, l2: status?.l2 ?? fallback,
                changes: status?.changes ?? fallback, paths: status?.paths ?? fallback,
                structure: status?.structure ?? fallback, assignments: status?.assignments ?? fallback)
        }
    }

    fileprivate func flowDialogue(_ row: SessionFlowSources.Row) throws -> [SessionTurn] {
        func verify() throws {
            try Task.checkCancellation()
            guard try flowAllowed(), try archive().db.run("""
                SELECT 1 FROM originals WHERE id=? AND item_id=? AND version=? AND \(Self.flowScope)
                """, [row.id, row.item, String(row.version)]).first != nil else {
                throw LocalFailure("原件已更新或不可用，请刷新会话列表。")
            }
        }
        try verify()
        let turns = try dialogue(row.id)
        try verify()
        return turns
    }
}
