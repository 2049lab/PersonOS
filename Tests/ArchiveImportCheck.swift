import Foundation

// Use the real archive and import services. No desktop, photo processing or session discovery.
actor LocalStore {
    private var local: Archive?
    func archive() throws -> Archive {
        if let local { try local.refresh(); return local }
        let fresh = try Archive()
        local = fresh
        return fresh
    }

    func scanPhoto(_ id: String) async throws -> Bool { fatalError("Unexpected photo scan") }
    func sourcePermissions() throws -> [String: Bool] { fatalError("Unexpected folder connection") }
    func enable(_ key: String, _ enabled: Bool) throws { try archive().setEnabled(key, enabled) }
    func hasOriginal(_ id: String) throws -> Bool { try archive().get(id) != nil }
    func syncAllowed() throws -> Bool { try archive().allowed(LocalAgent.codex.key) }
}

struct Event {
    let session: LocalSession
    var id: String { session.key }
    var stamp: Date? { session.started }
    init(_ session: LocalSession) { fatalError("Unexpected session discovery") }
    static func newest(_ a: Event, _ b: Event) -> Bool { fatalError("Unexpected session discovery") }
}

@main enum ArchiveImportCheck {
    static let codex = ImportChoice.log(.codex)
    static let session = """
        {"type":"session_meta","timestamp":"2026-01-02T12:00:00Z","payload":{"id":"sample","thread_source":"user","source":"vscode"}}
        {"type":"response_item","timestamp":"2026-01-02T12:00:01Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"question"}]}}
        {"type":"response_item","payload":{"type":"function_call_output","output":"private"}}
        {"type":"response_item","timestamp":"2026-01-02T12:00:02Z","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"answer"}]}}
        """ + "\n"

    static func check(_ ok: Bool, _ detail: String) throws {
        if !ok { throw LocalFailure("Archive import regression: \(detail)") }
    }

    static func rejected(_ detail: String, _ action: () async throws -> Void) async throws {
        do { try await action() } catch is LocalFailure { return }
        throw LocalFailure("Expected rejection: \(detail)")
    }

    static func compress(_ input: URL, to file: URL) throws {
        let fm = FileManager.default
        guard let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: fm.isExecutableFile(atPath:))
        else { throw LocalFailure("The archive import fixtures require zstd") }
        let encoder = Process()
        encoder.executableURL = URL(fileURLWithPath: zstd)
        encoder.arguments = ["-q", input.path, "-o", file.path]
        try encoder.run()
        encoder.waitUntilExit()
        try check(encoder.terminationStatus == 0, "fixture compression")
    }

    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data("Archive import check failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let home = root.appendingPathComponent("home")
        guard Library.support.path == root.appendingPathComponent("library").path,
              Library.media.path == root.appendingPathComponent("media").path,
              fm.homeDirectoryForCurrentUser.path == home.path,
              !fm.fileExists(atPath: Library.database.path)
        else { throw LocalFailure("Run Tests/archive-import.sh with a fresh, isolated home") }
        let store = LocalStore()
        try await store.enable(LocalAgent.codex.key, false)
        let folder = home.appendingPathComponent("selected")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = folder.appendingPathComponent("rollout-one.jsonl")
        let compressed = plain.appendingPathExtension("zst")
        try Data(session.utf8).write(to: plain)
        try compress(plain, to: compressed)
        let decoded = try SessionText.readLog(compressed, from: .codex)
        try check(decoded?.turns?.map(\.text) == ["question", "answer"], "reader must filter tool output")
        let plan = try await ImportPlan.prepare(codex, [compressed], store: store)
        try check(plan.newCount == 1 && plan.rows.first?.capture.id == decoded?.id, "single archive preview")
        let id = plan.rows[0].capture.id
        try check(try await !store.hasOriginal(id), "preview persisted a session")
        try check(try await store.importHistory().isEmpty, "preview created a receipt")
        let both = try await ImportPlan.prepare(codex, [folder], store: store)
        try check(both.newCount == 1 && both.duplicates == 1, "folder deduplication")
        print("PASS  compressed and plain Codex sessions share one identity and preview is read-only")

        for name in ["other.zst", "other.json.zst", "other.jsonl.zstd", "other.jsonl.zst.zst",
                     "history.jsonl.zst", "SESSION_INDEX.jsonl.zst", "auth.jsonl.zst", "history.jsonl"] {
            try check(!codex.acceptsLogFile(home.appendingPathComponent(name)), name)
        }
        for agent in LocalAgent.allCases where agent != .codex {
            try check(!ImportChoice.log(agent).acceptsLogFile(compressed), agent.name)
        }
        let alias = home.appendingPathComponent("alias.jsonl.zst")
        try fm.createSymbolicLink(at: alias, withDestinationURL: compressed)
        let workers = home.appendingPathComponent("subagents")
        try fm.createDirectory(at: workers, withIntermediateDirectories: true)
        let nested = workers.appendingPathComponent("nested.jsonl.zst")
        try fm.copyItem(at: compressed, to: nested)
        let dbFolder = Library.agentHome.appendingPathComponent(".codex")
        try fm.createDirectory(at: dbFolder, withIntermediateDirectories: true)
        let indexed = home.appendingPathComponent("indexed.jsonl.zst")
        try fm.copyItem(at: compressed, to: indexed)
        let db = try SQL(dbFolder.appendingPathComponent("state_5.sqlite"))
        try db.run("CREATE TABLE threads(id,rollout_path,created_at,title,thread_source)")
        try db.run("INSERT INTO threads VALUES('worker',?,1700000000,'','guardian_review')",
                   [indexed.deletingPathExtension().path])
        for file in [alias, nested, indexed] {
            try await rejected(file.lastPathComponent) { _ = try await ImportPlan.prepare(codex, [file], store: store) }
        }
        let invalid = home.appendingPathComponent("invalid.jsonl.zst")
        try Data("not a compressed log".utf8).write(to: invalid)
        try await rejected("broken frame") { _ = try await ImportPlan.prepare(codex, [invalid], store: store) }
        for (name, content) in [
            ("child", session.replacingOccurrences(of: "thread_source\":\"user", with: "thread_source\":\"subagent")),
            ("unfinished", session + "{"),
            ("mixed", session + session.replacingOccurrences(of: "sample", with: "second")),
        ] {
            let file = home.appendingPathComponent(name + ".jsonl.zst")
            let input = home.appendingPathComponent("input")
            try Data(content.utf8).write(to: input)
            try compress(input, to: file)
            try await rejected(name) { _ = try await ImportPlan.prepare(codex, [file], store: store) }
        }
        let large = home.appendingPathComponent("large.jsonl.zst")
        try fm.copyItem(at: compressed, to: large)
        let oversized = try FileHandle(forWritingTo: large)
        try oversized.truncate(atOffset: UInt64(ImportFile.maximum) + 1)
        try oversized.close()
        let partial = try await ImportPlan.prepare(codex, [compressed, large], store: store)
        try check(partial.newCount == 1 && partial.skipped == 1 && partial.issue.contains("200 MiB"),
                  "oversized input must be skipped before decoding")
        print("PASS  wrong types, protected paths, child sessions, malformed and oversized archives rejected")

        try await store.enable("agents", false)
        try await rejected("paused preview") { _ = try await ImportPlan.prepare(codex, [compressed], store: store) }
        try await rejected("paused commit") { _ = try await plan.commit(store: store) }
        try check(try await !store.hasOriginal(id), "paused import wrote a session")
        try await store.enable("agents", true)
        try fm.removeItem(at: compressed)
        let receipt = try await plan.commit(store: store)
        try check(receipt.added == 1 && receipt.failed == 0, "commit must use reviewed turns")
        let again = try await ImportPlan.prepare(codex, [plain], store: store)
        try check(again.total == 0 && again.duplicates == 1, "plain replay after compressed commit")
        try check(try await !store.syncAllowed(), "manual import enabled sync")
        print("PASS  permission rechecked, reviewed turns saved once and sync remains off")
    }
}
