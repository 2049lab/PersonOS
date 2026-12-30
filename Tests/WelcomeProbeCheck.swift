import AppKit
import Foundation

/// Run with Tests/compile-app.py in an empty fixture home. No real app,
/// credential store, model, agent installer or session importer is needed.
@main @MainActor enum WelcomeProbeCheck {
    private final class Vault: PAConfigurationStore, Sendable {
        func read() throws -> Data? { fatalError("Discovery accessed Keychain") }
        func replace(_ data: Data) throws { fatalError("Discovery replaced a provider") }
        func remove() throws { fatalError("Discovery removed a provider") }
    }

    private final class Unlock: DeviceSecurity {
        func inspect() async -> FingerprintState { .ready }
        func verify(in window: NSWindow?) async throws -> Bool { true }
        func cancel() {}
    }

    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PERSONOS_HOME"] != nil, env["CFFIXED_USER_HOME"] != nil,
              !Library.separateInstall, !FileManager.default.fileExists(atPath: Library.database.path),
              Library.agentHome.path == Library.support.resolvingSymlinksInPath().appendingPathComponent("fixture").path,
              !FileManager.default.fileExists(atPath: Library.agentHome.path)
        else { throw LocalFailure("Fresh test home required") }
        try await coalescing()
        try await modelMetadata()
        try await agentMetadata()
        print("PASS  Welcome metadata discovery, coalescing, consent, invalidation and teardown")
    }

    static func coalescing() async throws {
        let probe = WelcomeProbe<Int>()
        var reads = 0
        let read: WelcomeProbe<Int>.Read = {
            reads += 1
            try await Task.sleep(for: .milliseconds(25))
            return reads
        }
        probe.start(read)
        probe.start(read)
        let first = Task { try await probe.value(read) }
        let second = try await probe.value(read)
        let result = try await first.value
        precondition(result == 1 && second == 1 && reads == 1)
        let stale = Task {
            try await probe.value {
                reads += 1
                try? await Task.sleep(for: .seconds(1))
                return 0
            }
        }
        while reads == 1 { await Task.yield() }
        probe.invalidate()
        let current = try await probe.value { 3 }
        precondition(current == 3)
        do { _ = try await stale.value; preconditionFailure("Stale read survived invalidation") }
        catch is CancellationError {}
    }

    static func modelMetadata() async throws {
        let suite = "WelcomeProbeCheck-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PASettings(defaults: defaults, vault: Vault(), availableAgents: [])
        var allowed = false, installed = true
        var signatures = 0, metadata = 0
        let ai = WelcomeAI(settings: settings, allowed: { allowed }, codexInstalled: {
            signatures += 1
            return installed
        }, codexProbe: { fatalError("Unexpected login") }, send: { _ in fatalError("Unexpected request") },
        embeddings: { op in
            precondition(op == "status")
            metadata += 1
            return AsyncThrowingStream { stream in
                stream.yield(.init(state: "missing", issue: nil, artifact: nil, index: nil, size: nil,
                                   done: nil, total: nil, repair: nil, legacy: nil))
                stream.finish()
            }
        })
        ai.prewarm()
        await Task.yield()
        precondition(signatures == 0 && metadata == 0)
        allowed = true
        ai.prewarm()
        ai.prewarm()
        let status = try await ai.handle(["act": "status"])
        let semantic = try await ai.handle(["act": "semantic", "op": "status"])
        precondition(signatures == 1 && metadata == 1 && !settings.loaded)
        precondition(status["mode"] as? String == "later" && semantic["state"] as? String == "missing")
        ai.prewarm()
        installed = false
        let fresh = try await ai.handle(["act": "save", "mode": "later"])
        precondition((fresh["services"] as? [String: Bool])?["codex"] == false)
        ai.stop()
        do { _ = try await ai.handle(["act": "status"]); preconditionFailure("Closed model bridge replied") }
        catch is CancellationError {}
    }

    static func agentMetadata() async throws {
        let fm = FileManager.default
        let folder = Library.agentHome.appendingPathComponent(".codex")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let model = PersonModel()
        let lock = AppLock(device: Unlock(), timeout: AutoLock(idleTime: { 0 }), consoleUnlocked: { true })
        model.appLock = lock
        lock.canReveal = { true }
        lock.unlock()
        defer { lock.lock() }
        for _ in 0..<200 where !model.canPresent { try await Task.sleep(for: .milliseconds(10)) }
        model.setupStage = .welcome
        let bridge = WelcomeAgents(model: model)
        bridge.prewarm()
        let status = try await bridge.handle(["act": "status"])
        let codex = (status["agents"] as? [[String: Any]])?.first
        precondition(codex?["present"] as? Bool == true && codex?["connected"] as? Bool == false)
        precondition(!fm.fileExists(atPath: Library.database.path))
        try fm.removeItem(at: folder)
        let result = try await bridge.handle(["act": "save", "ids": ["codex"]])
        precondition(result["failed"] as? [String] == ["codex"] && model.agents.connected.isEmpty)
        precondition(!fm.fileExists(atPath: Library.database.path))
        bridge.stop()
        do { _ = try await bridge.handle(["act": "status"]); preconditionFailure("Closed agent bridge replied") }
        catch is CancellationError {}
    }
}
