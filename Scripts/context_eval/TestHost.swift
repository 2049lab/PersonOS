import FoundationModels

// Owner choices for a disposable archive only. No AppKit, biometric UI, grants,
// persistent services or installed clients. The wire path uses the product socket.
@main struct TestHost {
    // Generation is optional and runs in a different process without the archive.
    struct Prompt: Decodable { let instructions, prompt: String }

    static func generate() async throws {
        let model = SystemLanguageModel.default
        guard model.isAvailable, model.supportsLocale(Locale(identifier: "zh-Hans")) else {
            try FileHandle.standardOutput.write(contentsOf: Data("{\"unavailable\":true}\n".utf8))
            return
        }
        try FileHandle.standardOutput.write(contentsOf: Data("{\"ready\":true}\n".utf8))
        while let line = readLine() {
            let input = try JSONDecoder().decode(Prompt.self, from: Data(line.utf8))
            let session = LanguageModelSession(model: model, instructions: input.instructions)
            let output: [String: String]
            do {
                let result = try await session.respond(to: input.prompt,
                    options: GenerationOptions(temperature: 0, maximumResponseTokens: 800))
                output = ["text": result.content]
            } catch {
                output = ["error": String(describing: type(of: error))]
            }
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(output) + Data([10]))
        }
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--generate" {
            try await generate()
            return
        }
        let home = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let expected = home.appendingPathComponent("support")
        guard home.lastPathComponent.hasPrefix("context-eval-"),
              ProcessInfo.processInfo.environment["PERSONOS_HOME"] == expected.path,
              expected.resolvingSymlinksInPath().path == expected.path,
              !FileManager.default.fileExists(atPath: expected.path) else { throw LinkFailure() }
        // Volatile process domain only. Never persist a setting or inherit a
        // developer's app preferences when measuring the real Swift reader.
        guard let json = ProcessInfo.processInfo.environment["PERSONOS_EVAL_OPTIONS"],
              let options = RetrievalOptions.imported(Data(json.utf8)) else { throw LinkFailure() }
        UserDefaults.standard.setVolatileDomain(["PersonOS.Retrieval.v1": Data(json.utf8)],
                                                forName: UserDefaults.argumentDomain)
        guard RetrievalOptions.load() == options else { throw LinkFailure("Settings mismatch") }
        _ = try Archive.openRegistry()
        let socket = AgentSocket()
        let store = LocalStore()
        socket.received = { id, query, _, _ in
            Task { @MainActor in
                do {
                    guard query.client == "ContextEval", query.scope == "all", query.limit == 5,
                          query.plugin == nil, query.authentication == nil,
                          ["eval-all", "eval-first", "eval-deny"].contains(query.purpose),
                          let topic = AgentQuery.hybridTopic(query.query, in: .all) else { throw LinkFailure() }
                    let context = query.context ?? AgentContext()
                    func page() async throws -> AgentCandidates {
                        try await store.hybridCandidates(scope: .all, topic: topic, limit: query.limit, context: context)
                            .bounded(to: context.maxChars, topic: topic)
                    }
                    let preview = try await page()
                    if query.purpose == "eval-deny" {
                        socket.answer(id, AgentAnswer(status: .denied))
                        return
                    }
                    let items = Array(preview.items.prefix(query.purpose == "eval-first" ? 1 : query.limit))
                    let current = try await page()
                    guard current.items == preview.items, current.references == preview.references else {
                        throw LinkFailure("Unstable fixture")
                    }
                    let event = LinkedAudit(id: id, client: query.client, purpose: query.purpose,
                        query: topic, scope: query.scope, device: "Mac", outcome: "已允许",
                        created: Date().timeIntervalSince1970, titles: items.map(\.displayTitle),
                        candidates: preview.items.count, canReview: !items.isEmpty)
                    try AccessHistory.record(event, items: items, references: preview.references,
                                             excerptLimits: preview.excerptLimits)
                    for (position, item) in items.enumerated() {
                        guard try await store.reviewExcerpt(receipt: id, position: position) == item else {
                            throw LinkFailure("Receipt did not reproduce the excerpt")
                        }
                    }
                    socket.answer(id, AgentAnswer(status: .approved, items: items))
                } catch {
                    FileHandle.standardError.write(Data("context-eval: \(error)\n".utf8))
                    socket.answer(id, AgentAnswer(status: .unavailable))
                }
            }
        }
        try socket.start(directory: Library.support)
        defer { socket.stop() }
        let model = SystemLanguageModel.default
        let state = ["model": String(describing: model.availability),
                     "zh": String(model.supportsLocale(Locale(identifier: "zh-Hans")))]
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(state) + Data([10]))
        _ = await Task.detached { readLine() }.value
    }
}
