import Foundation
import os

/// Run with Tests/compile-app.py and a fresh PERSONOS_HOME. No real provider,
/// account, model Keychain or CLI is used.
@main enum WelcomeModelCheck {
    private final class Vault: PAConfigurationStore, Sendable {
        let snapshot = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let broken = OSAllocatedUnfairLock(initialState: false)
        func read() throws -> Data? { snapshot.withLock { $0 } }
        func replace(_ data: Data) throws {
            if broken.withLock({ $0 }) { throw LocalFailure("sensitive-provider-error") }
            snapshot.withLock { $0 = data }
        }
        func remove() throws { throw LocalFailure("Unexpected remove") }
    }

    @MainActor private final class Embeddings {
        var operations = [String]()
        var local = "missing"
        var sender: AsyncThrowingStream<EmbeddingJob.Reply, Error>.Continuation?
        let cancellations = OSAllocatedUnfairLock(initialState: 0)

        func run(_ action: String) -> AsyncThrowingStream<EmbeddingJob.Reply, Error> {
            operations.append(action)
            let (stream, pipe) = AsyncThrowingStream<EmbeddingJob.Reply, Error>.makeStream()
            if action == "status" {
                pipe.yield(event(local))
                pipe.finish()
            } else {
                precondition(action == "download")
                pipe.onTermination = { [cancellations] reason in
                    if case .cancelled = reason { cancellations.withLock { $0 += 1 } }
                }
                sender = pipe
            }
            return stream
        }

        func event(_ state: String, artifact: String? = nil, issue: String? = nil) -> EmbeddingJob.Reply {
            .init(state: state, issue: issue, artifact: artifact, index: nil, size: 4096,
                  done: nil, total: nil, repair: nil, legacy: nil)
        }
    }

    @MainActor private static func semanticChecks(_ settings: PASettings) async throws {
        let fixture = Embeddings()
        var access = true
        var bridge: WelcomeAI? = WelcomeAI(settings: settings, allowed: { access },
            codexInstalled: { fatalError("No subscription checks for local search") },
            codexProbe: { fatalError() }, send: { _ in fatalError() }, embeddings: fixture.run)
        func request(_ op: String) async throws -> [String: Any] {
            try await bridge!.handle(["act": "semantic", "op": op])
        }
        func until(_ condition: () async throws -> Bool) async throws {
            for _ in 0..<200 {
                if try await condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw LocalFailure("Semantic state did not settle")
        }
        func begin() async throws {
            fixture.sender = nil
            let result = try await request("download")
            precondition(result["state"] as? String == "downloading")
            try await until { fixture.sender != nil }
        }
        for state in ["unsupported", "installed", "incomplete", "missing"] {
            fixture.local = state
            let result = try await request("status")
            precondition(result["state"] as? String == state && result.count == 1)
        }
        do {
            _ = try await request("check")
            preconditionFailure("Model launch accepted through status bridge")
        } catch is LocalFailure { }
        precondition(fixture.operations == Array(repeating: "status", count: 4))
        try await begin()
        _ = try await request("download")
        fixture.sender!.yield(fixture.event("transfer", artifact: "model.gguf"))
        try await until {
            let result = try await request("status")
            return result["artifact"] as? String == "model.gguf" && result["bytes"] as? Int == 4096
        }
        fixture.sender!.yield(fixture.event("checking"))
        try await until { try await request("status")["state"] as? String == "checking" }
        precondition(fixture.operations.filter { $0 == "download" }.count == 1)
        let cancelled = try await request("cancel")
        precondition(cancelled["state"] as? String == "missing")
        try await until { fixture.cancellations.withLock { $0 == 1 } }
        // No further requests are needed to terminate a stalled download on lock.
        try await begin()
        access = false
        try await until { fixture.cancellations.withLock { $0 == 2 } }
        access = true
        try await begin()
        fixture.sender!.yield(fixture.event("failed", artifact: "/sensitive", issue: "network"))
        fixture.sender!.finish()
        try await until {
            let result = try await request("status")
            return result["state"] as? String == "failed" && result["reason"] as? String == "network"
                && result["artifact"] == nil
        }
        try await begin()
        fixture.sender!.yield(fixture.event("ready"))
        fixture.sender!.finish()
        try await until { try await request("status")["state"] as? String == "ready" }
        _ = try await request("cancel")
        try await begin()
        let released = { [weak bridge] in bridge == nil }
        bridge = nil
        try await until { released() && fixture.cancellations.withLock { $0 == 3 } }
        precondition(!settings.loaded && settings.sessionPreferredID.isEmpty)
        print("PASS  Metadata-only semantic status, progress, deduplication and cancellation on lock or dismissal")
    }

    @MainActor static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        precondition(environment["PERSONOS_HOME"] != nil && environment["CFFIXED_USER_HOME"] != nil)
        precondition(SessionWorker.codexHome() == nil)
        let suite = "WelcomeModelCheck-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = Vault()
        let settings = PASettings(defaults: defaults, vault: vault, availableAgents: [])
        try await semanticChecks(settings)
        let secret = "fixture-private-token"
        var allowed = true
        var calls = 0
        var status = 200
        var returnedModel = "fixture"
        var answer = #"{"ok":true}"#
        var codex = "fixture-codex"
        var installed = true
        var lockDuringProbe = false
        let bridge = WelcomeAI(settings: settings, allowed: { allowed }, codexInstalled: { installed },
            codexProbe: {
                if lockDuringProbe { allowed = false }
                return codex
            }, send: { request in
                calls += 1
                if lockDuringProbe { allowed = false }
                precondition(request.url?.absoluteString == "https://api.example.invalid/v1/chat/completions")
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret)
                precondition(request.httpMethod == "POST")
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                precondition(body["model"] as? String == "fixture")
                precondition(!String(describing: body).contains(secret))
                let choices: [[String: Any]] = [["finish_reason": "stop", "message": ["content": answer]]]
                let data = try JSONSerialization.data(withJSONObject: ["model": returnedModel, "choices": choices])
                return (status, data)
            })
        let api = ["act": "save", "mode": "api", "name": "Example", "base": "https://api.example.invalid/v1",
                   "model": "fixture", "apiKey": secret]
        let subscription = ["act": "save", "mode": "subscription", "service": "codex"]
        let later = ["act": "save", "mode": "later"]
        func reject(_ payload: [String: String]) async {
            do {
                _ = try await bridge.handle(payload)
                preconditionFailure("Invalid configuration accepted")
            } catch {
                precondition(!error.localizedDescription.contains(secret))
                precondition(!error.localizedDescription.contains("sensitive-provider-error"))
            }
        }
        let first = try await bridge.handle(["act": "status"])
        precondition(first["configured"] as? Bool == false)
        precondition(first["services"] as? [String: Bool] == ["codex": true, "github": false, "hermes": false])
        installed = false
        await reject(subscription)
        installed = true
        _ = try await bridge.handle(later)
        precondition(!settings.loaded && calls == 0)
        for (key, value) in [("base", "http://api.example.invalid"), ("base", "https://user@api.example.invalid"),
                             ("base", "https://api.example.invalid?x"), ("base", "https://api.example.invalid:0"),
                             ("base", "https://api.example.invalid/" + secret), ("model", secret), ("model", "bad/id"),
                             ("apiKey", "$ENV"), ("apiKey", "a\nb"), ("apiKey", ""), ("name", secret)] {
            await reject(api.merging([key: value]) { _, value in value })
        }
        for service in ["github", "hermes", "claude"] {
            await reject(["act": "save", "mode": "subscription", "service": service])
        }
        precondition(calls == 0)
        for code in [302, 401, 429, 500] { status = code; await reject(api) }
        status = 200
        returnedModel = "another"
        await reject(api)
        returnedModel = "fixture"
        answer = "malformed"
        await reject(api)
        answer = #"{"ok":true}"#
        lockDuringProbe = true
        await reject(api)
        allowed = true
        await reject(subscription)
        allowed = true
        lockDuringProbe = false
        precondition(settings.sessionPreferredID.isEmpty)
        vault.broken.withLock { $0 = true }
        await reject(api)
        precondition(settings.models.isEmpty && vault.snapshot.withLock { $0 == nil })
        vault.broken.withLock { $0 = false }
        let saved = try await bridge.handle(api)
        precondition(saved["saved"] as? Bool == true && saved["mode"] as? String == "api")
        precondition(!String(describing: saved).contains(secret))
        precondition(!String(describing: defaults.persistentDomain(forName: suite)).contains(secret))
        let preferred = settings.sessionPreferredID
        let model = await settings.sessionModel(id: preferred)
        precondition(model?.sessionKey == secret && model?.sessionCompatible == true && !settings.shareExcerpts)
        let before = try await LocalStore.shared.sessionPolicy()
        precondition(!before.l2 && !before.l3 && !before.history)
        _ = try await bridge.handle(api)
        precondition(settings.models.count == 1 && settings.sessionPreferredID == preferred)
        codex = "illegal/model"
        await reject(subscription)
        codex = "fixture-codex"
        let chat = try await bridge.handle(subscription)
        precondition(chat["service"] as? String == "codex" && chat["configured"] as? Bool == true)
        precondition(settings.active?.id == preferred)
        let probe = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SessionWorker.Request())) as! [String: Any]
        precondition(Set(probe.keys) == Set(["action", "support", "archive"]))
        precondition(probe["action"] as? String == "codex_probe")
        let reloaded = PASettings(defaults: defaults, vault: vault, availableAgents: [])
        guard let cli = await reloaded.sessionModel(id: settings.sessionPreferredID) else {
            throw LocalFailure("Missing subscription model")
        }
        precondition(cli.sessionKey == nil && cli.sessionCompatible && (try? cli.openCodeModel()) == nil)
        precondition(cli.sessionEndpoint?.absoluteString == "codex://chatgpt")
        _ = try await bridge.handle(later)
        precondition(settings.sessionPreferredID == cli.id && settings.sessionModels.count == 2)
        let untouched = try await LocalStore.shared.sessionPolicy()
        precondition(!untouched.l2 && !untouched.history && untouched.generation == before.generation)
        allowed = false
        await reject(api)
        let policy = try await LocalStore.shared.saveSessionPolicy(for: cli, history: false, l3: false)
        let request = try SessionWorker.Request(policy: policy, selected: cli)
        let bytes = try JSONEncoder().encode(request)
        precondition(request.action == "run" && request.provider == "codex" && request.apiKey == nil)
        precondition(!String(decoding: bytes, as: UTF8.self).contains("apiKey"))
        let wrong = try SessionWorker.Request(policy: policy, selected: model)
        precondition(wrong.action == "index" && wrong.provider == nil && wrong.apiKey == nil)
        allowed = true
        let updated = api.merging(["name": "Alternate"]) { _, value in value }
        _ = try await bridge.handle(updated)
        let stillBound = try await LocalStore.shared.sessionPolicy()
        precondition(stillBound.modelID == cli.id && stillBound.generation == policy.generation)
        precondition(settings.models.count == 2 && settings.active?.id == preferred)
        precondition(settings.sessionPreferredID != preferred && !settings.shareExcerpts)
        let oldCLI = await reloaded.sessionModel(id: cli.id)
        precondition(oldCLI?.sessionRoute == cli.sessionRoute)
        print("PASS  Welcome model probes, no implicit grants, preserved catalog and keyless Codex routing")
    }
}
