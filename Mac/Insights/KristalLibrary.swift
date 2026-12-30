import Foundation
import SwiftUI

/// The SDK owns its SQLite files. Never open them directly or inherit provider credentials.
enum KristalLibrary {
    struct Input: Encodable, Sendable {
        let action: String
        var path: String?
        var query: String?
        var limit: Int?
        var offset: Int?
        var libraryID: String?
        var revision: String?
        var name: String?
        var cardIDs: [String]?
        var token: String?
    }

    struct CardSummary: Decodable, Sendable, Identifiable {
        let id, title, topic: String
        let aliases: [String]
        var collectedAt: Double? = nil
    }

    struct Book: Decodable, Sendable, Identifiable {
        let id, name: String
        let cardIDs: [String]
        let missing: Int
    }

    struct ImportPlan: Decodable, Sendable {
        let token: String
        let added: Int
        let updates: [String]
    }

    struct PhoneCard: Decodable, Sendable {
        let id, title, content: String
        let created: Double
    }

    struct Hit: Decodable, Sendable {
        let id, title, text, memoryID: String
    }

    struct Choice: Decodable, Identifiable, Equatable, Sendable {
        let id, name: String
    }

    struct Output: Decodable, Sendable {
        let error: String?
        let cardJSON: String?
        let count: Int?
        let hits: [Hit]?
        let choices: [Choice]?
        let phoneCards: [PhoneCard]?
        let plan: ImportPlan?
        let libraryID, revision, exportJSONL: String?
        let libraries: [Book]?
        let catalog: [CardSummary]?
    }

    private static let worker = DispatchQueue(label: "com.personos.local.kristal", qos: .userInitiated)

    static func read(_ input: Input) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            worker.async {
                continuation.resume(with: Result { try run(input) })
            }
        }
    }

    private static func run(_ input: Input) throws -> Output {
        #if PERSONOS_NODE
        let script: URL? = NodeInstallation.root.appendingPathComponent("Resources/Kristal/bridge.py")
        #else
        let script = Bundle.main.url(forResource: "bridge", withExtension: "py", subdirectory: "Kristal")
            ?? Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
                .appendingPathComponent("Resources/Kristal/bridge.py")
        #endif
        guard let script, FileManager.default.isReadableFile(atPath: script.path) else {
            throw LocalFailure(String(localized: "缺少本机知识卡片组件，请重新安装 PersonOS。"))
        }
        let python = WorkerRuntime.python(for: script)
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            throw LocalFailure(String(localized: "知识卡片运行环境不完整，请重新安装 PersonOS。"))
        }
        let process = Process(), request = Pipe(), response = Pipe()
        process.executableURL = python
        process.arguments = ["-IB", script.path, Library.support.appendingPathComponent("Kristal").path]
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "HOME": Library.support.path]
        process.currentDirectoryURL = script.deletingLastPathComponent()
        process.standardInput = request
        process.standardOutput = response
        process.standardError = FileHandle.nullDevice
        let body = try JSONEncoder().encode(input)
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + (input.action == "import_cards" ? 240 : 90), execute: timeout)
        defer {
            timeout.cancel()
            try? request.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        try request.fileHandleForWriting.write(contentsOf: body)
        try request.fileHandleForWriting.close()
        let data = try response.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let result = try? JSONDecoder().decode(Output.self, from: data)
        else { throw LocalFailure(String(localized: "本机知识卡片未能完成读取，请重新载入。")) }
        if let message = result.error { throw LocalFailure(displayError(message)) }
        return result
    }

    // Match only errors emitted by the bundled library worker. Its wire format and
    // diagnostic identifiers are shared with other readers and must stay intact.
    private static func displayError(_ message: String) -> String {
        switch message {
        case "请重新构建 PersonOS 的本地知识库环境。": return String(localized: "请重新构建 PersonOS 的本地知识库环境。")
        case "无法识别知识库目录，未覆盖原文件。": return String(localized: "无法识别知识库目录，未覆盖原文件。")
        case "知识库目录损坏，未覆盖原文件。": return String(localized: "知识库目录损坏，未覆盖原文件。")
        case "所选知识库已更名或不存在，请重新选择知识库。": return String(localized: "所选知识库已更名或不存在，请重新选择知识库。")
        case "主题目录与卡片不一致。": return String(localized: "主题目录与卡片不一致。")
        case "卡片主题或关联不完整。": return String(localized: "卡片主题或关联不完整。")
        case "请输入不超过 80 个字的知识库名称。": return String(localized: "请输入不超过 80 个字的知识库名称。")
        case "这个知识库名称已使用。": return String(localized: "这个知识库名称已使用。")
        case "请从当前可见卡片中选择，不能重复添加。": return String(localized: "请从当前可见卡片中选择，不能重复添加。")
        case "未找到该知识库，请重新读取。": return String(localized: "未找到该知识库，请重新读取。")
        case "卡片或知识库已更新，请重新读取后再试。": return String(localized: "卡片或知识库已更新，请重新读取后再试。")
        case "部分卡片暂不可读，未导出。": return String(localized: "部分卡片暂不可读，未导出。")
        case "请选择知识库。": return String(localized: "请选择知识库。")
        case "知识来源不完整。": return String(localized: "知识来源不完整。")
        case "卡片和原件不匹配。": return String(localized: "卡片和原件不匹配。")
        case "知识原件与卡片不一致，请先核对来源。": return String(localized: "知识原件与卡片不一致，请先核对来源。")
        case "原件写入不完整。": return String(localized: "原件写入不完整。")
        case "知识建模超时。": return String(localized: "知识建模超时。")
        case "本机知识目录无效。": return String(localized: "本机知识目录无效。")
        case "请选择知识卡片 JSONL 文件。": return String(localized: "请选择知识卡片 JSONL 文件。")
        case "当前有原件不可读，已停止导入，原有卡片未变。": return String(localized: "当前有原件不可读，已停止导入，原有卡片未变。")
        case "卡片与已有标题重合。请为修订指定原 ID，为新卡指定独立 ID。": return String(localized: "卡片与已有标题重合。请为修订指定原 ID，为新卡指定独立 ID。")
        case "文件或卡片已有变化，请重新确认导入。": return String(localized: "文件或卡片已有变化，请重新确认导入。")
        case "没有可导入的知识卡片。": return String(localized: "没有可导入的知识卡片。")
        default: break
        }
        func field(_ prefix: String, _ suffix: String) -> String? {
            guard message.hasPrefix(prefix), message.hasSuffix(suffix),
                  message.count > prefix.count + suffix.count else { return nil }
            return String(message.dropFirst(prefix.count).dropLast(suffix.count))
        }
        if let line = field("第 ", " 行卡片格式错误，请检查标题、正文和旧版字段。"), line.allSatisfy(\.isNumber) {
            return String(localized: "第 \(line) 行卡片格式错误，请检查标题、正文和旧版字段。")
        }
        if let line = field("第 ", " 行的卡片 ID 重复。"), line.allSatisfy(\.isNumber) {
            return String(localized: "第 \(line) 行的卡片 ID 重复。")
        }
        if let id = field("知识原件或正文校验失败。", "") {
            return String(localized: "知识原件或正文校验失败。\(id)")
        }
        if let progress = field("知识及来源校验失败，读取到 ", " 条。") {
            let counts = progress.components(separatedBy: " / ")
            if counts.count == 2, counts.allSatisfy({ Int($0) != nil }) {
                return String(localized: "知识及来源校验失败，读取到 \(counts[0]) / \(counts[1]) 条。")
            }
        }
        if let code = field("本机知识库操作未完成（", "）。") {
            return String(localized: "本机知识库操作未完成（\(code)）。")
        }
        if let code = field("无法读取资料，请检查目录、文件格式和权限（", "）。") {
            return String(localized: "无法读取资料，请检查目录、文件格式和权限（\(code)）。")
        }
        return message
    }
}

/// Reading a time slice never changes the library membership used by editing and export.
struct KnowledgeCardWindow: Sendable {
    var ids = Set<String>()
    var visible = 0
    var undated = 0

    init(_ interval: DateInterval, catalog: [KristalLibrary.CardSummary], library: KristalLibrary.Book?) {
        let members = library.map { Set($0.cardIDs) }
        let start = interval.start.timeIntervalSince1970
        let end = interval.end.timeIntervalSince1970
        for card in catalog {
            let selected = members?.contains(card.id) ?? true
            guard let date = card.collectedAt, date.isFinite else {
                if selected { undated += 1 }
                continue
            }
            if start <= date && date < end {
                ids.insert(card.id)
                if selected { visible += 1 }
            }
        }
    }

    func filter(_ json: String) throws -> String {
        try Task.checkCancellation()
        guard let cards = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            throw LocalFailure(String(localized: "无法读取卡片内容。"))
        }
        try Task.checkCancellation()
        let selected = cards.filter { card in
            guard let id = card["id"] as? String else { return false }
            return ids.contains(id)
        }
        try Task.checkCancellation()
        guard selected.count == visible else { throw LocalFailure(String(localized: "卡片目录有变化，请重新读取。")) }
        return String(decoding: try JSONSerialization.data(withJSONObject: selected), as: UTF8.self)
    }
}

@MainActor
final class KnowledgeShelf: ObservableObject {
    @Published var findFocus = 0
    @Published var targetCard: String?
    private(set) var cardRequest = 0
    @Published var outline: KnowledgeOutline?
    @Published private(set) var cardsJSON: String?
    @Published private(set) var cardsError: String?
    @Published private(set) var cardsLoading = false
    @Published private(set) var cardsRevision = UUID()

    @Published private(set) var libraryID: String?
    @Published private(set) var libraries: [KristalLibrary.Book] = []
    @Published private(set) var catalog: [KristalLibrary.CardSummary] = []
    private var revision: String?
    var library: KristalLibrary.Book? { libraries.first { $0.id == libraryID } }

    func showCard(_ id: String) {
        if let library, !library.cardIDs.contains(id) {
            targetCard = id
            Task { await select(nil) }
        } else {
            // Even a second click on the same card must reopen it after a dismissal.
            cardRequest += 1
            targetCard = id
        }
    }

    func loadCards() async { await select(libraryID) }

    func select(_ id: String?) async {
        await perform {
            try await refresh(.init(action: "library_view", libraryID: id))
        }
    }

    func save(_ book: KristalLibrary.Book?, name: String, ids: [String]) async -> Bool {
        await perform {
            try await refresh(.init(action: "save_library", libraryID: book?.id, revision: revision,
                                    name: name, cardIDs: ids))
        }
    }

    func remove(_ book: KristalLibrary.Book) async {
        await perform {
            try await refresh(.init(action: "delete_library", libraryID: book.id, revision: revision))
        }
    }

    func export(_ book: KristalLibrary.Book, to url: URL) async {
        await perform {
            let value = try await KristalLibrary.read(.init(action: "export_library", libraryID: book.id, revision: revision))
            guard let text = value.exportJSONL else { throw LocalFailure(String(localized: "未能导出卡片。")) }
            try Data(text.utf8).write(to: url, options: .atomic)
        }
    }

    func preview(_ url: URL) async -> KristalLibrary.ImportPlan? {
        var plan: KristalLibrary.ImportPlan?
        await perform {
            plan = try await KristalLibrary.read(.init(action: "plan_import", path: url.path)).plan
            if plan == nil { throw LocalFailure(String(localized: "无法检查导入文件。")) }
        }
        return plan
    }

    func add(_ url: URL, plan: KristalLibrary.ImportPlan) async {
        await perform {
            _ = try await KristalLibrary.read(.init(action: "import_cards", path: url.path, token: plan.token))
            try await refresh(.init(action: "library_view"))
        }
    }

    @discardableResult
    private func perform(_ change: () async throws -> Void) async -> Bool {
        guard !cardsLoading else { return false }
        cardsLoading = true
        cardsError = nil
        defer { cardsLoading = false }
        do {
            try await change()
            return true
        } catch {
            cardsError = error.localizedDescription
            return false
        }
    }

    private func refresh(_ input: KristalLibrary.Input) async throws {
        let result = try await KristalLibrary.read(input)
        guard let count = result.count, let data = result.cardJSON, let books = result.libraries,
              let summaries = result.catalog, let token = result.revision
        else { throw LocalFailure(String(localized: "知识卡片读取不完整。")) }
        revision = token
        libraries = books
        catalog = summaries
        libraryID = result.libraryID
        if let targetCard, let library, !library.cardIDs.contains(targetCard) { self.targetCard = nil }
        cardsJSON = count > 0 ? data : nil
        cardsRevision = UUID()
    }
}

extension KristalLibrary {
    static func evidence(_ query: String, in library: Choice?) async throws -> [POEvidence] {
        let input = Input(action: "knowledge_context", query: String(query.prefix(1024)),
                          libraryID: library?.id, name: library?.name)
        let hits = try await read(input).hits ?? []
        return hits.prefix(2).map {
            POEvidence(id: "knowledge:" + $0.id, title: $0.title, text: $0.text,
                       source: library?.name ?? "知识卡片", date: Date())
        }
    }
}
