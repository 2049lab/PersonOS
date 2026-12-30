// Tests/run.sh --pico starts the synthetic loopback provider in Tests/HarnessModels.mjs.
import Foundation

@main
@MainActor
enum PicoProviderCheck {
    private static func check(_ passed: Bool, _ message: String) throws {
        if !passed { throw LocalFailure(message) }
    }

    static func main() async {
        do {
            let root = Bundle.main.executableURL!.deletingLastPathComponent()
            guard root.lastPathComponent.hasPrefix("smoke."),
                  root.deletingLastPathComponent().lastPathComponent == ".build",
                  Library.support.path == root.appendingPathComponent("library").path,
                  Library.media.path == root.appendingPathComponent("media").path,
                  let value = ProcessInfo.processInfo.environment["PICO_TEST_PORT"],
                  let port = UInt16(value), port > 1023 else {
                throw LocalFailure("Run the provider check in an isolated library with a test gateway")
            }
            let store = LocalStore()
            _ = try await store.save("DEMO-NEVER-SHARE", file: nil, syncJournal: false)
            try await providers(store, port: port)
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func providers(_ store: LocalStore, port: UInt16) async throws {
        let excerpts = [
            ("眼镜", "INSIGHT-FIXTURE 海边的蓝调时刻"),
            ("聊天", "LOCAL-INSIGHT-ONLY 未勾选的私人约定"),
            ("手记", "下次日落后多留十分钟拍海面")
        ].enumerated().map { index, item in
            InsightTopic.Sample(id: "LOCAL-INSIGHT-ID-\(index)", source: item.0,
                title: "LOCAL-INSIGHT-TITLE", quote: item.1, original: "LOCAL-INSIGHT-ORIGINAL-\(index)",
                date: Dates.shift(Date(timeIntervalSince1970: 1_700_000_000), index))
        }
        let selected = excerpts.filter { $0.id != excerpts[1].id }
        for format in ["openai-completions", "openai-responses", "anthropic-messages", "google-generative-ai"] {
            let catalog = """
            {"providers":{"demo":{"api":"\(format)","baseUrl":"http://127.0.0.1:\(port)",
              "apiKey":"fictional","headers":{"x-probe":"ok"},
              "models":[{"id":"pico-test","compat":{"maxTokensField":"max_completion_tokens"}}]}}}
            """
            let model = try PAModel.catalog(Data(catalog.utf8))[0]
            let isFirst = format == "openai-completions"
            let route = PicoRoute.provider(model)
            if isFirst {
                try await store.access("chat", enable: false)
                let denied = (try? await store.authorizeInsight(route, samples: selected)) == nil
                try await store.access("chat", enable: true)
                try check(denied, "Paused analysis accepted an insight request")
            }
            try await store.authorizeInsight(route, samples: selected)
            let reading = try await InsightReading.generate(selected, via: route)
            try check(reading.references.map(\.id) == [excerpts[0].id, excerpts[2].id] &&
                      reading.observation == "两条记录都与海边的暮色有关。" && reading.model == route.name,
                      "Insight evidence did not map back to the two selected originals")
            let receipt = try await store.accessLog().first
            try check(receipt?["channel"] == "chat" && receipt?["action"] == "生成洞察 · \(route.name) · 2 条摘录" &&
                      receipt?["item"] == "", "Insight audit must record the selected count without content")
            print("PASS  \(format) insight generation, two selected excerpts, one withheld and verified citations")
            if isFirst { try await folderReview(model) }
        }
    }

    private static func folderReview(_ model: PAModel) async throws {
        let dir = Library.support.appendingPathComponent("fixture-course-912")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("# 课程说明".utf8).write(to: dir.appendingPathComponent("README.md"))
        try Data("# 分工\n先明确交付范围，再选人。".utf8).write(to: dir.appendingPathComponent("demo.md"))
        let snapshot = try FolderSnapshot.scan(dir)
        let job = FolderWork(name: dir.lastPathComponent, files: snapshot.files, previous: nil)
        let result = try await PicoHarness.folderAnalysis(job, model: model) { _, _ in }
        try check(result.evidence == [1,2] && result.groups.first?.items.count == 2 &&
                  result.findings.first?.quote == "先明确交付范围" && result.findings.first?.offset == 5,
                  "Folder interpretation did not preserve exact excerpts")
        try check(result.findings.first?.views == ["knowledge"], "Missing folder evidence")
        let available = Set(result.triage.map { $0.key })
        try check(Perspective.allCases.allSatisfy { available.contains($0.rawValue) } &&
                  result.triage.filter { $0.state != "unknown" }.map { $0.key } == ["knowledge"], "Missing perspective")
        let saved = result.plan(for: snapshot.files)
        let replay = FolderWork(name: job.name, files: snapshot.files, previous: saved)
        let cached = try await PicoHarness.folderAnalysis(replay, model: model) { _, _ in }
        try check(cached.status == "reused" && cached.requests == 0 && cached.findings.isEmpty, "Local replay")
        print("PASS  Swift folder snapshot, OpenCode tools, evidence, facets and local replay")
    }
}
