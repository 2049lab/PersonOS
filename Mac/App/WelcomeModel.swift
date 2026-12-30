import Foundation

/// Model setup changes the choices offered by the existing consent screen.
/// It never changes source permissions, a running worker's route or its scope.
@MainActor final class WelcomeAI {
    private let settings: PASettings
    private let allowed: () -> Bool
    private let codexInstalled: () async -> Bool
    private let codexProbe: () async throws -> String
    private let send: (URLRequest) async throws -> (Int, Data)
    private let semantic: WelcomeSemantic
    private let availability = WelcomeProbe<Bool>()
    private var saving = false
    private var stopped = false

    convenience init(model: PersonModel) {
        self.init(settings: model.analysisSettings, allowed: { [weak model] in
            model?.canPresent == true && model?.setupStage == .welcome
        }, codexInstalled: {
            await Task.detached(priority: .utility) { SessionWorker.codexHome() != nil }.value
        }, codexProbe: Self.checkSubscription, send: WelcomeModelAPI.send)
    }

    init(settings: PASettings, allowed: @escaping () -> Bool, codexInstalled: @escaping () async -> Bool,
         codexProbe: @escaping () async throws -> String,
         send: @escaping (URLRequest) async throws -> (Int, Data),
         embeddings: @escaping (String) -> AsyncThrowingStream<EmbeddingJob.Reply, Error> = {
             EmbeddingJob.run($0, folder: nil)
         }) {
        self.settings = settings
        self.allowed = allowed
        self.codexInstalled = codexInstalled
        self.codexProbe = codexProbe
        self.send = send
        self.semantic = WelcomeSemantic(allowed: allowed, run: embeddings)
    }

    private func checkAccess() throws {
        guard !stopped, !Task.isCancelled, allowed() else { throw CancellationError() }
    }

    // The signed executable and local installation metadata are independent.
    // Neither probe needs the provider catalog, Keychain or a model process.
    func prewarm() {
        guard !saving, (try? checkAccess()) != nil else { return }
        availability.start(installationProbe)
        semantic.prewarm()
    }

    private var installationProbe: WelcomeProbe<Bool>.Read {
        { [allowed, codexInstalled] in
            guard allowed() else { throw CancellationError() }
            return await codexInstalled()
        }
    }

    func stop() {
        stopped = true
        availability.invalidate()
        semantic.stop()
    }

    func handle(_ payload: [String: Any]) async throws -> [String: Any] {
        try checkAccess()
        if payload["act"] as? String == "semantic" {
            return try await semantic.handle(payload["op"] as? String)
        }
        if payload["act"] as? String == "status" {
            guard !saving else { throw CancellationError() }
            return try await status()
        }
        guard payload["act"] as? String == "save", let mode = payload["mode"] as? String else {
            throw welcomeFailure("请选择模型接入方式。", "Choose how to connect a model.")
        }
        guard !saving else { throw welcomeFailure("正在验证，请稍候。", "Verification is in progress.") }
        saving = true
        availability.invalidate()
        defer { saving = false; availability.invalidate() }
        switch mode {
        case "later":
            return try await status(saved: false)
        case "api":
            let provider = try WelcomeModelAPI(payload)
            let reply: (Int, Data)
            do { reply = try await send(provider.request()) }
            catch {
                try checkAccess()
                throw welcomeFailure("未能连接模型服务，请检查 HTTPS 地址和网络。", "Check the HTTPS address and connection.")
            }
            try checkAccess()
            try provider.verify(reply)
            await settings.loadIfNeeded()
            try checkAccess()
            do {
                try settings.addProvider(name: provider.name, base: provider.base, api: PAModel.API.chat.rawValue,
                                         key: provider.key, model: provider.model, forSessions: true)
            } catch {
                throw welcomeFailure("验证成功，但无法保存。请检查本机钥匙串。", "Verified, but could not save. Check Keychain access.")
            }
        case "subscription":
            guard payload["service"] as? String == "codex", await codexInstalled() else {
                throw welcomeFailure("这台 Mac 上暂时无法使用该服务。", "This service is unavailable on this Mac.")
            }
            try checkAccess()
            let name: String
            do { name = try await codexProbe() }
            catch {
                try checkAccess()
                throw welcomeFailure("无法验证 Codex。请检查本机 ChatGPT 版本和 Codex 的 ChatGPT 登录状态。",
                                     "Check the installed ChatGPT version and sign in to Codex with ChatGPT.")
            }
            try checkAccess()
            guard let model = PAModel.sessionCodex(name) else {
                throw welcomeFailure("未找到可用的 Codex 模型。", "No compatible Codex model was found.")
            }
            settings.preferSessionCodex(model)
        default:
            throw welcomeFailure("请选择可用的接入方式。", "Choose an available option.")
        }
        return try await status(saved: true)
    }

    private func status(saved: Bool? = nil) async throws -> [String: Any] {
        let revision = availability.revision
        let installed = try await availability.value(installationProbe)
        try checkAccess()
        let id = settings.sessionPreferredID
        // A first visit or a skip must not prompt for access to a model vault.
        if !id.isEmpty && !id.hasPrefix("personos-codex/") { await settings.loadIfNeeded() }
        try checkAccess()
        guard revision == availability.revision else { throw CancellationError() }
        let current = settings.sessionModels.first {
            $0.id == settings.sessionPreferredID && $0.sessionCompatible && ($0.api != .codex || installed)
        }
        let codex = current?.api == .codex
        var result: [String: Any] = [
            "configured": current != nil, "mode": current == nil ? "later" : (codex ? "subscription" : "api"),
            "service": codex ? "codex" : "", "model": current?.model ?? "",
            "services": ["codex": installed, "github": false, "hermes": false]
        ]
        result["saved"] = saved
        return result
    }

    private static func checkSubscription() async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                let reply = try await SessionWorker.run(.init())
                guard reply.state == "ready", reply.issue == nil, let model = reply.model else {
                    throw LocalFailure("Codex unavailable")
                }
                return model
            }
            group.addTask {
                try await Task.sleep(for: .seconds(25))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let name = try await group.next() else { throw CancellationError() }
            return name
        }
    }
}

/// One optional transfer per welcome window. Page changes cancel the bridge
/// request, while closing the window releases the owner and cancels the stream.
@MainActor private final class WelcomeSemantic {
    private let allowed: () -> Bool
    private let run: (String) -> AsyncThrowingStream<EmbeddingJob.Reply, Error>
    private var operation: Task<Void, Never>?
    private var progress: [String: Any]?
    private let installation = WelcomeProbe<EmbeddingJob.Reply?>()

    init(allowed: @escaping () -> Bool, run: @escaping (String) -> AsyncThrowingStream<EmbeddingJob.Reply, Error>) {
        self.allowed = allowed
        self.run = run
    }

    deinit { operation?.cancel() }

    func prewarm() {
        if progress == nil { installation.start(metadata) }
    }

    func stop() { cancel() }

    private var metadata: WelcomeProbe<EmbeddingJob.Reply?>.Read {
        { [allowed, run] in
            guard allowed() else { throw CancellationError() }
            var latest: EmbeddingJob.Reply?
            do {
                for try await reply in run("status") { latest = reply }
            } catch { return nil }
            return latest
        }
    }

    func handle(_ op: String?) async throws -> [String: Any] {
        switch op {
        case "download":
            if operation == nil && progress?["state"] as? String != "ready" { start() }
        case "cancel":
            cancel()
        case "status":
            break
        default:
            throw welcomeFailure("不支持这项语义搜索操作。", "Unsupported semantic search operation.")
        }
        if let progress { return progress }
        // The installer's status path reads only metadata. Never issue check,
        // import or repair commands through a page-supplied operation.
        let reply = try await installation.value(metadata)
        guard !Task.isCancelled, allowed() else { throw CancellationError() }
        guard let reply, ["missing", "unsupported", "installed", "incomplete"].contains(reply.state) else {
            return Self.failure(reply?.issue)
        }
        return ["state": reply.state]
    }

    private func cancel() {
        installation.invalidate()
        operation?.cancel()
        operation = nil
        progress = nil
    }

    private func start() {
        installation.invalidate()
        progress = ["state": "downloading"]
        operation = Task { [weak self, run, allowed] in
            defer {
                if !Task.isCancelled && !allowed() { self?.cancel() }
            }
            guard !Task.isCancelled, allowed() else { return }
            // A stalled connection may not yield bytes while the Mac locks.
            let monitor = Task { [weak self] in
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(250))
                    if !allowed() { self?.cancel(); return }
                }
            }
            defer { monitor.cancel() }
            var final = Self.failure(nil)
            do {
                for try await reply in run("download") {
                    guard !Task.isCancelled, allowed() else { return }
                    switch reply.state {
                    case "transfer":
                        var value: [String: Any] = ["state": "downloading"]
                        if let artifact = reply.artifact, ["model.gguf", "llama.tar.gz"].contains(artifact) {
                            value["artifact"] = artifact
                            if let size = reply.size, (0...1_073_741_824).contains(size) { value["bytes"] = Int(size) }
                        }
                        self?.progress = value
                    case "checking": self?.progress = ["state": "checking"]
                    case "ready": final = ["state": "ready"]
                    default: final = Self.failure(reply.issue)
                    }
                }
            } catch { final = Self.failure(nil) }
            guard !Task.isCancelled, allowed() else { return }
            self?.progress = final
            self?.operation = nil
        }
    }

    private static func failure(_ issue: String?) -> [String: Any] {
        let known = ["network", "busy", "invalid", "unavailable"]
        return ["state": "failed", "reason": issue.flatMap { known.contains($0) ? $0 : nil } ?? "files"]
    }
}

private func welcomeFailure(_ zh: String, _ en: String) -> LocalFailure {
    let english = UserDefaults.standard.object(forKey: "personos.welcome.en") as? Bool
        ?? !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
    return LocalFailure(english ? en : zh)
}

/// Match the worker's HTTPS Chat Completions envelope and exact model check.
/// The only prompt is a fixed JSON echo. Never include library data in a probe.
private struct WelcomeModelAPI {
    let name, base, model, key: String
    private let endpoint: URL

    init(_ fields: [String: Any]) throws {
        let trim = CharacterSet.whitespaces
        guard let key = fields["apiKey"] as? String, !key.hasPrefix("$"),
              (1...4096).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw welcomeFailure("请填写有效的 API Key。", "Enter a valid API key.")
        }
        guard let model = (fields["model"] as? String)?.trimmingCharacters(in: trim),
              PAModel.validSessionName(model), !model.contains(key) else {
            throw welcomeFailure("请填写有效的模型 ID。", "Enter a valid model ID.")
        }
        guard var base = (fields["base"] as? String)?.trimmingCharacters(in: trim),
              base.utf8.count <= 2048, !base.contains("\\"),
              base.utf8.allSatisfy({ (33...126).contains($0) }),
              let url = URL(string: base, encodingInvalidCharacters: false), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.query == nil, (1...65535).contains(url.port ?? 443),
              let decoded = base.removingPercentEncoding, !decoded.contains(key), !base.contains(key) else {
            throw welcomeFailure("请填写不含账号、查询参数和密钥的 HTTPS 服务地址。",
                                 "Enter an HTTPS base URL without credentials or query parameters.")
        }
        while base.hasSuffix("/") { base.removeLast() }
        let name = (fields["name"] as? String)?.trimmingCharacters(in: trim) ?? host
        guard (1...80).contains(name.count), !name.contains(key),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw welcomeFailure("请填写服务商名称。", "Enter a provider name.")
        }
        self.name = name
        self.base = base
        self.key = key
        self.model = model
        guard let root = URL(string: base) else { throw welcomeFailure("服务地址无效。", "Invalid base URL.") }
        self.endpoint = root.path.hasSuffix("/chat/completions") ? root : root.appendingPathComponent("chat/completions")
    }

    func request() throws -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "stream": false, "temperature": 0.1, "max_tokens": 64,
            "response_format": ["type": "json_object"],
            "messages": [["role": "user", "content": #"Reply with the JSON object {"ok":true} only."#]]
        ])
        return request
    }

    func verify(_ reply: (Int, Data)) throws {
        guard reply.0 == 200 else {
            throw welcomeFailure("验证失败，请检查密钥、模型权限和可用额度。", "Check the API key, model access and available credit.")
        }
        struct Reply: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let finish_reason: String
                let message: Message
            }
            let model: String
            let choices: [Choice]
        }
        struct Echo: Decodable { let ok: Bool }
        let decoder = JSONDecoder()
        guard let result = try? decoder.decode(Reply.self, from: reply.1), result.model == model else {
            throw welcomeFailure("服务返回的模型 ID 不一致，请填写完整版本号并使用 Chat Completions 接口。",
                                 "Use Chat Completions and the exact model version returned by the provider.")
        }
        guard let first = result.choices.first, first.finish_reason == "stop",
              (try? decoder.decode(Echo.self, from: Data(first.message.content.utf8)))?.ok == true else {
            throw welcomeFailure("模型没有返回预期的 JSON，请检查接口兼容性。", "The model didn't return the expected JSON.")
        }
    }

    private final class DirectOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func send(_ request: URLRequest) async throws -> (Int, Data) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 22
        let session = URLSession(configuration: config, delegate: DirectOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw URLError(.badServerResponse)
        }
        guard http.statusCode == 200 else { return (http.statusCode, Data()) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65_536 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (http.statusCode, data)
    }
}
