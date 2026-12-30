import AppKit
import Foundation

/// Run only against a fresh synthetic home. The real plugin registry is never available here.
@main @MainActor enum WelcomeAgentsCheck {
    final class Unlock: DeviceSecurity {
        func inspect() async -> FingerprintState { .ready }
        func verify(in window: NSWindow?) async throws -> Bool { true }
        func cancel() {}
    }

    static func main() async {
        do {
            try await check()
            print("PASS  Welcome agent discovery, explicit opt-in, synchronization, deduplication and lock")
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func wait(_ reason: String, until done: () -> Bool) async throws {
        for _ in 0..<600 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw LocalFailure(reason)
    }

    private static func check() async throws {
        let files = FileManager.default
        let folder = Library.support.appendingPathComponent("fixture")
        guard !Library.separateInstall, ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil,
              !files.fileExists(atPath: folder.path), !files.fileExists(atPath: Library.database.path)
        else { throw LocalFailure("A fresh test library is required") }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = Library.agentHome
        guard root.path == folder.resolvingSymlinksInPath().path else { throw LocalFailure("Wrong test home") }
        func fixture(_ path: String, _ contents: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
            return url
        }
        let history = """
            {"type":"session_meta","payload":{"id":"welcome-only"}}
            {"type":"event_msg","payload":{"type":"user_message","message":"welcomefir"}}
            """
        let log = try fixture(".codex/sessions/rollout-welcome.jsonl", history)
        let settings = try fixture(".codex/config.toml", "untouched")
        try files.createSymbolicLink(at: log.deletingLastPathComponent().appendingPathComponent("rollout-link.jsonl"),
                                     withDestinationURL: log)
        _ = try fixture(".claude/projects/alpha/conversation.jsonl", "private-material")
        _ = try fixture(".claude/projects/alpha/subagents/agent-ignore.jsonl", "private-material")
        _ = try fixture(".hermes/state.db", "not-an-openable-db")
        _ = try fixture(".openclaw/agents/personal/sessions/log.jsonl", "private-material")
        _ = try fixture(".dsh/sessions/entry.jsonl", "private-material")
        let model = PersonModel()
        let lock = AppLock(device: Unlock(), timeout: AutoLock(idleTime: { 0 }), consoleUnlocked: { true })
        model.appLock = lock
        lock.canReveal = { true }
        lock.unlock()
        try await wait("Test unlock failed") { model.canPresent }
        defer { lock.lock() }
        model.setupStage = .welcome
        let sync = model.agents
        let bridge = WelcomeAgents(model: model)
        func rejected(_ request: [String: Any]) async throws {
            do { _ = try await bridge.handle(request) }
            catch { return }
            throw LocalFailure("Unsafe or malformed request was accepted")
        }
        let status = try await bridge.handle(["act": "status", "ids": ["codex"]])
        let encoded = try JSONSerialization.data(withJSONObject: status)
        let text = String(decoding: encoded, as: UTF8.self)
        guard let rows = status["agents"] as? [[String: Any]],
              rows.compactMap({ $0["id"] as? String }) == ["codex", "claude", "dsh", "hermes", "openclaw"],
              rows.allSatisfy({ $0["files"] as? Int == 1 && $0["selectable"] as? Bool == true &&
                  $0["plugin"] as? Bool == false }),
              status["separate"] as? Bool == true, sync.paused, sync.connected.isEmpty, sync.progress.isEmpty,
              !text.contains("private-material"), !text.contains("welcomefir"), !text.contains(root.path)
        else { throw LocalFailure("Discovery included content, paths, duplicate logs or false plugin support") }
        try await rejected(["act": "save", "ids": ["codex", "unknown"]])
        try await rejected(["act": "save", "ids": ["codex", "codex"]])
        try await rejected(["act": "save", "ids": "codex"])
        try await rejected(["act": "save"])
        try await rejected(["act": "install", "ids": ["codex"]])
        _ = try await bridge.handle(["act": "save", "ids": [String]()])
        try files.removeItem(at: root.appendingPathComponent(".dsh"))
        let missing = try await bridge.handle(["act": "save", "ids": ["dsh"]])
        guard !files.fileExists(atPath: Library.database.path), sync.paused,
              missing["failed"] as? [String] == ["dsh"], missing["saved"] as? [String] == [],
              missing["pluginFailed"] as? [String] == [], missing["pluginPending"] as? [String] == []
        else { throw LocalFailure("Discovery or an unavailable selection started a write") }
        guard try await model.local.activeAgents().isEmpty else { throw LocalFailure("Unexpected opt-in") }
        try await model.local.access("agents", enable: false)
        let paused = try await bridge.handle(["act": "status"])
        guard paused["paused"] as? Bool == true else { throw LocalFailure("Paused permission ignored") }
        try await rejected(["act": "save", "ids": ["codex"]])
        guard try await model.local.activeAgents().isEmpty else { throw LocalFailure("Paused source was enabled") }
        try await model.local.access("agents", enable: true)
        let saved = try await bridge.handle(["act": "save", "ids": ["codex", "dsh"]])
        guard saved["saved"] as? [String] == ["codex"], saved["failed"] as? [String] == ["dsh"],
              try await model.local.activeAgents() == [.codex], sync.plugins.isEmpty,
              try String(contentsOf: settings, encoding: .utf8) == "untouched"
        else { throw LocalFailure("New or unavailable sources were incorrectly connected or a plugin was installed") }
        func imported() -> Bool {
            guard let progress = sync.progress[.codex] else { return false }
            return !progress.scanning && progress.pending == 0
        }
        try await wait("Historical import did not finish", until: imported)
        guard sync.progress[.codex]?.saved == 1, try await model.local.search("welcomefir").count == 1 else {
            throw LocalFailure("Selected history missing from the test library")
        }
        let repeatSave = try await bridge.handle(["act": "save", "ids": ["codex"]])
        _ = try await bridge.handle(["act": "save", "ids": [String]()])
        let receipts = try SQL(Library.database, readOnly: true).run("SELECT channel FROM audit WHERE channel='sync:codex'")
        guard repeatSave["saved"] as? [String] == [], repeatSave["failed"] as? [String] == [],
              receipts.count == 1, sync.connected == [.codex], sync.progress[.codex]?.scanning == false,
              sync.plugins.isEmpty else { throw LocalFailure("Resubmission reconnected or reimported an existing source") }
        let more = history + "\n" + #"{"type":"event_msg","payload":{"type":"agent_message","message":"welcomeoak"}}"#
        try Data(more.utf8).write(to: log)
        sync.refresh()
        try await wait("New log append did not finish", until: imported)
        guard try await model.local.search("welcomeoak").count == 1,
              try await model.local.search("welcomefir").count == 1 else {
            throw LocalFailure("Incremental import lost a turn or created a duplicate")
        }
        // A connected source may still fail to import its history. The bridge
        // must report the failure without forwarding raw errors or file names.
        _ = try await bridge.handle(["act": "save", "ids": ["hermes"]])
        try await wait("Malformed history was not reported") { sync.progress[.hermes]?.failed == 1 }
        let partial = try await bridge.handle(["act": "status"])
        let partialText = String(decoding: try JSONSerialization.data(withJSONObject: partial), as: UTF8.self)
        guard let items = partial["agents"] as? [[String: Any]],
              let hermes = items.first(where: { $0["id"] as? String == "hermes" }),
              hermes["connected"] as? Bool == true, hermes["selectable"] as? Bool == false,
              (hermes["detail"] as? String)?.contains("未导入") == true,
              !partialText.contains("state.db"), !partialText.contains("not-an-openable-db"),
              !partialText.contains(root.path) else { throw LocalFailure("Incorrect import failure state") }
        model.setupStage = nil
        try await rejected(["act": "save", "ids": ["claude"]])
        model.setupStage = .welcome
        lock.lock()
        try await rejected(["act": "status"])
        try await rejected(["act": "save", "ids": ["claude"]])
    }
}
