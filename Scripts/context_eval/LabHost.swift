@main
enum LabHost {
    @MainActor static func main() async throws {
        let defaults = UserDefaults(suiteName: "lab-" + UUID().uuidString)!
        let options = RetrievalOptions(mode: .text, revision: .auto, topK: 1)
        for path in CommandLine.arguments.dropFirst() {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            precondition(RetrievalOptions.imported(data) != nil)
        }
        let encoded = try JSONEncoder().encode(options)
        precondition(RetrievalOptions.imported(encoded) == options)
        var unknown = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        for key in ["contextType", "intent", "maxChars", "ranking"] { unknown.removeValue(forKey: key) }
        let legacy = try JSONSerialization.data(withJSONObject: unknown)
        precondition(RetrievalOptions.imported(legacy) == options)
        precondition(options.effectiveLimit(16_000) == 16_000)
        var custom = options
        custom.contextType = .decision
        custom.intent = .verify
        custom.maxChars = 600
        custom.ranking = .fusion
        custom.save(to: defaults)
        precondition(RetrievalOptions.load(from: defaults) == custom)
        precondition(custom.effectiveLimit(4000) == 600 && custom.effectiveLimit(256) == 256)
        let badValues: [(String, Any)] = [("maxChars", 255), ("maxChars", 16_001), ("maxChars", NSNull()),
                                         ("contextType", "other"), ("intent", "other"), ("ranking", "other")]
        for (key, value) in badValues {
            var bad = unknown
            bad[key] = value
            let data = try JSONSerialization.data(withJSONObject: bad)
            precondition(RetrievalOptions.imported(data) == nil)
        }
        unknown["allowed"] = ["all"]
        let invalid = try JSONSerialization.data(withJSONObject: unknown)
        precondition(RetrievalOptions.imported(invalid) == nil)
        options.save(to: defaults)
        precondition(RetrievalOptions.load(from: defaults) == options)
        RetrievalOptions().save(to: defaults)
        precondition(RetrievalOptions.load(from: defaults) == RetrievalOptions())
        let status = try await RetrievalLab.run(.init(action: "capabilities"))
        precondition(status.capabilities?.installed == false)
        let catalog = try await RetrievalLab.run(.init(action: "catalog"))
        precondition(catalog.cases?.count == 58)
        let question = catalog.cases![12].question
        let trace = try await RetrievalLab.run(.init(action: "trace", suite: "baseline",
                                                     options: options, question: question))
        precondition(trace.trace?.limit == 1 && trace.defaultTrace?.limit == 5)
        do {
            _ = try await RetrievalLab.generate(trace, send: { _ in fatalError("sent debug input") }, progress: { _ in })
            fatalError("accepted a trace")
        } catch is LocalFailure {}
        var request = RetrievalLab.Request(action: "evaluate")
        let report = try await RetrievalLab.run(request)
        let bounded = try await RetrievalLab.run(.init(action: "evaluate", options: options, budget: 1, compact: true))
        precondition(bounded.delivered?.hit == 0 && bounded.summary?.multi_complete == 0)
        precondition(bounded.rows?.first?.needsReview == true)
        precondition(report.summary?.questions == 58 && report.facts == nil)
        // Transport and scoring control only. These replies are never product metrics.
        request.replay = try await RetrievalLab.generate(report, send: { job in
            let input = try JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as! [String: Any]
            precondition(Set(input.keys) == ["question", "items"])
            return #"{"status":"insufficient","claims":[]}"#
        }, progress: { _ in })
        let scored = try await RetrievalLab.run(request)
        precondition(scored.facts?.evaluated == 58 && scored.strict?.negative_abstained == 8)
        precondition(scored.facts?.end_to_end == 8)
        let exported = try JSONEncoder().encode(scored)
        precondition(!exported.isEmpty)
        if let path = ProcessInfo.processInfo.environment["LAB_PREVIEW"] {
            _ = NSApplication.shared
            let model = PASettings(defaults: defaults, availableAgents: [])
            func render<V: View>(_ view: V, _ name: String) throws {
                let host = NSHostingView(rootView: view.frame(width: 530, alignment: .leading)
                    .padding(24).background(Color.white).environmentObject(model))
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw LocalFailure("Bitmap unavailable")
                }
                host.cacheDisplay(in: host.bounds, to: image)
                guard let png = image.representation(using: .png, properties: [:]) else {
                    throw LocalFailure("Image rendering unavailable")
                }
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
            try render(AdvancedRetrievalSettings(canSend: { false }), "settings")
            try render(RetrievalMetrics(report: report, summary: report.summary!), "metrics")
            try render(RetrievalTraceView(trace: trace.trace!, baseline: trace.defaultTrace), "trace")
        }
        print("PASS · bundled fixtures / Swift settings / trace / 58 prompts / offline scoring")
    }
}
