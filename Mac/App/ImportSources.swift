import AppKit
import UniformTypeIdentifiers

@MainActor
func chooseLocalSource(_ source: LocalImportSource, model: PersonModel) {
    Task {
        do {
            try await model.local.checkImport(source.channel)
            guard model.canPresent else { return }
            presentImportPanel(source, model: model)
        } catch {
            model.error = error.localizedDescription
        }
    }
}

@MainActor
private func presentImportPanel(_ source: LocalImportSource, model: PersonModel) {
    let picker = NSOpenPanel()
    picker.title = "导入" + source.name
    picker.prompt = "导入"
    picker.allowsMultipleSelection = source != .chatgpt
    picker.canChooseDirectories = source.isAgent
    picker.canChooseFiles = source != .chatgpt
    picker.resolvesAliases = false
    if source == .chatgpt {
        picker.message = "选择解压后含 conversations.json 或编号分片的文件夹。仅导入个人对话当前分支的正文和语音转写，不含附件。重复导入更新同一会话。"
    } else if source.isAgent {
        picker.showsHiddenFiles = true
        picker.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
        picker.message = "选取 JSONL 会话或文件夹。只导入用户和助手的文字，再次导入会更新同一会话。"
    } else {
        if source == .audio { picker.allowedContentTypes = [.audio] }
        picker.message = "由本机 Kristal 保管所选文件，原位置的文件保持不变。"
    }
    guard picker.runModal() == .OK else { return }
    let selection = picker.urls
    let store = model.local
    model.notify("正在导入" + source.name)
    Task {
        defer { model.reload() }
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try await source.load(selection, into: store)
            }.value
            model.notify("已导入或更新 \(result.saved) 份" + source.name)
            if result.skipped > 0 {
                model.error = "已导入 \(result.saved) 份，另有 \(result.skipped) 份未导入。\(result.issue)"
            }
        } catch {
            model.error = error.localizedDescription
        }
    }
}

enum LocalImportSource: String, CaseIterable, Sendable {
    case files, audio, chatgpt, codex, claude

    var name: String {
        switch self {
        case .chatgpt: return "ChatGPT 会话"
        case .codex: return "Codex 会话"
        case .claude: return "Claude Code 会话"
        case .files: return "文件"
        case .audio: return "录音"
        }
    }

    var isAgent: Bool { self == .codex || self == .claude || self == .chatgpt }
    var channel: String { isAgent ? "agents" : "files" }

    struct Result: Sendable {
        var saved = 0
        var skipped = 0
        var issue = ""
        mutating func skip(_ message: String) {
            skipped += 1
            if issue.isEmpty { issue = message }
        }
    }

    /// No default roots. Directory recursion is restricted to explicitly selected session folders.
    func load(_ selection: [URL], into store: LocalStore) async throws -> Result {
        try await store.checkImport(channel)
        var result = Result()
        if self == .chatgpt {
            guard selection.count == 1, let folder = selection.first else { throw LocalFailure("请选择一个导出文件夹。") }
            for row in try AgentsView.chatGPT(folder) {
                try Task.checkCancellation()
                try await store.checkImport(channel)
                guard let capture = SessionText.chatGPT(row) else {
                    result.skip("部分对话没有可保存的文字。")
                    continue
                }
                do {
                    try await store.saveSession(capture)
                    result.saved += 1
                } catch let failure as LocalFailure {
                    result.skip(failure.message)
                }
            }
            guard result.saved > 0 else { throw LocalFailure(result.issue) }
            return result
        }
        var paths = Set<URL>()
        for root in selection {
            guard root.isFileURL else { throw LocalFailure("请选择本机文件") }
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { result.skip("不读取符号链接。"); continue }
            if values.isDirectory == true {
                guard isAgent else { throw LocalFailure("请选择文件") }
                var unreadable = false
                guard let files = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, _ in unreadable = true; return true }
                ) else { throw LocalFailure("无法读取所选文件夹") }
                while let file = files.nextObject() as? URL {
                    if ["node_modules", "tool-results", "subagents"].contains(file.lastPathComponent) {
                        files.skipDescendants()
                    } else if file.pathExtension.lowercased() == "jsonl" {
                        paths.insert(file.standardizedFileURL)
                    }
                }
                if unreadable { result.skip("部分文件夹不可读。") }
            } else {
                paths.insert(root.standardizedFileURL)
            }
        }
        guard !paths.isEmpty else { throw LocalFailure("所选位置没有可读的 JSONL 会话") }
        let threads = self == .codex ? SessionIndex.codexThreads(home: Library.agentHome) : [:]
        for file in paths.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            do {
                try await store.checkImport(channel)
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else {
                    throw LocalFailure("请选择普通文件。")
                }
                if isAgent {
                    guard threads[file.path]?.isInternal != true else { result.skip("已跳过内部任务。"); continue }
                    let capture = try await SessionText.read(file, from: self)
                    try await store.saveSession(capture)
                } else {
                    if self == .audio, UTType(filenameExtension: file.pathExtension)?.conforms(to: .audio) != true {
                        throw LocalFailure("请选择可识别的音频文件。")
                    }
                    let time = await OriginalTime.read(file)
                    try await store.checkImport(channel)
                    _ = try await store.save("", file: file, source: name, channel: channel, originalTime: time)
                }
                result.saved += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.skip((error as? LocalFailure)?.message ?? "无法读取或保存所选文件，请检查权限和文件格式。")
            }
        }
        guard result.saved > 0 else { throw LocalFailure(result.issue) }
        return result
    }
}

extension LocalStore {
    func checkImport(_ channel: String) throws {
        guard try archive().allowed(channel) else {
            let name = channel == "agents" ? "本地 AI 会话" : "文件与录音"
            throw LocalFailure("「\(name)」已暂停，可在「设置 → 使用与授权」中开启。")
        }
    }

    func saveSession(_ capture: Capture) throws {
        let library = try archive()
        var update = capture
        if let prior = try library.get(capture.id) {
            if try !library.allowed("custom-title:" + capture.id) { update.title = prior.title }
            update.note = prior.note
            update.tags = prior.tags
        }
        try library.save(update, channel: "agents")
    }
}

/// Keep the text of user and assistant messages. Never persist JSON envelopes,
/// tool inputs or results, base64 images, reasoning, or environment metadata.
struct SessionText {
    typealias Object = [String: Any]
    private let source: LocalAgent
    private let preview: Bool
    init(source: LocalAgent, preview: Bool = false) {
        self.source = source
        self.preview = preview
    }
    private var sessionID: String?
    private var picoSession = false
    private var started: Date?
    private var firstEvent: Date?
    private var turns: [SessionTurn] = []
    private var currentTime: Date?
    private struct InternalSession: Error {}
    private var lastRepresentation = ""
    private var previewBytes = 0

    static func read(_ url: URL, from source: LocalImportSource) async throws -> Capture {
        guard url.pathExtension.lowercased() == "jsonl",
              !["auth", "credentials", "history", "session_index", "settings"].contains(url.deletingPathExtension().lastPathComponent.lowercased())
        else { throw LocalFailure("请选择会话日志文件。") }
        guard source == .codex || source == .claude,
              let capture = try readLog(url, from: source == .codex ? .codex : .claude)
        else { throw LocalFailure("未找到可导入的 \(source.name)正文。") }
        return capture
    }

    static func normalized(_ value: AgentsView.Conversation, from source: LocalAgent) -> Capture? {
        normalized(value, key: source.rawValue, speaker: source.name, url: "")
    }

    static func chatGPT(_ value: AgentsView.Conversation) -> Capture? {
        let url = UUID(uuidString: value.id) == nil ? "" : "https://chatgpt.com/c/" + value.id
        return normalized(value, key: "chatgpt", speaker: "ChatGPT", url: url)
    }

    private static func normalized(_ value: AgentsView.Conversation, key: String, speaker: String, url: String) -> Capture? {
        let turns = value.turns.compactMap { turn -> SessionTurn? in
            let message = key == "codex" ? CodexPrompt.clean(turn) : turn
            guard let text = AgentsView.filtered(message.text) else { return nil }
            return SessionTurn(role: message.role, text: text, at: message.at,
                               imageCount: message.imageCount, images: message.images)
        }
        let name = key == "codex" ? CodexPrompt.title(value.title) : value.title
        let title = AgentsView.filtered(name).map { String($0.prefix(120)) } ?? ""
        return capture(turns, key: key, identity: value.id, speaker: speaker, title: title,
                       start: value.started, first: value.turns.compactMap(\.at).first, url: url)
    }

    static func readLog(_ url: URL, from source: LocalAgent, preview: Bool = false) throws -> Capture? {
        if let rows = try AgentsView.read(url, from: source, preview: preview) {
            guard rows.count <= 1 else { throw LocalFailure("单个日志混有不同会话，已跳过。") }
            return rows.first.flatMap { normalized($0, from: source) }
        }
        // Event-only Codex logs and early DeepSeek Harness files predate the native providers.
        var session = SessionText(source: source, preview: preview)
        do {
            try AgentLog.read(url) { line in
                guard let record = try JSONSerialization.jsonObject(with: line) as? Object else {
                    throw LocalFailure("日志尚未写完。")
                }
                try session.append(record)
            }
        } catch is InternalSession { return nil }
        return session.capture(identity: url.standardizedFileURL.path, date: nil)
    }

    static func hermes(_ rows: [DBRow], id: String, date: Date?) -> Capture? {
        var session = SessionText(source: .hermes)
        for row in rows {
            session.currentTime = SourceTime.parse(row["timestamp"])
            let content = row["content"]
            let blocks = content.hasPrefix("[") ? (try? JSONSerialization.jsonObject(with: Data(content.utf8))) as? [Object] : nil
            if let blocks { session.add(row["role"], blocks, "hermes") }
            else { session.add(row["role"], content, "hermes") }
        }
        return session.capture(identity: id, date: date)
    }

    private func capture(identity: String, date: Date?) -> Capture? {
        guard !picoSession else { return nil }
        return Self.capture(turns, key: source.rawValue, identity: sessionID ?? identity, speaker: source.name,
                            title: "", start: (started ?? date)?.timeIntervalSince1970, first: firstEvent?.timeIntervalSince1970, url: "")
    }

    private static func capture(_ turns: [SessionTurn], key: String, identity: String, speaker: String,
                                title: String, start: Double?, first: Double?, url: String) -> Capture? {
        guard !turns.isEmpty else { return nil }
        let derived = title.isEmpty ? turns.lazy.filter { $0.role == "user" }
            .map { titleForRequest($0.caption) }.first { !$0.isEmpty } ?? "" : title
        return Capture(id: "session-" + Library.hash(key + ":" + identity), kind: "conversation", url: url,
                       title: derived.isEmpty ? speaker : derived, text: AgentsView.transcript(turns, speaker: speaker),
                       source: speaker, occurred: start ?? first,
                       timeSource: start != nil ? "会话创建" : (first == nil ? nil : "首条事件"), turns: turns)
    }

    private mutating func append(_ record: Object) throws {
        // Pico already owns this conversation. Do not feed it back as an external source.
        let cwd = record["cwd"] as? String ?? (record["payload"] as? Object)?["cwd"] as? String
        if let cwd, cwd.hasPrefix(Library.support.appendingPathComponent("Pico").path + "/") {
            picoSession = true
        }
        guard !picoSession, let type = record["type"] as? String else { return }
        func timestamp(_ value: Any?) -> Date? {
            if let text = value as? String { return SourceTime.parse(text) }
            if let number = value as? NSNumber { return SourceTime.parse(number.stringValue) }
            return nil
        }
        currentTime = timestamp(record["timestamp"])
        if firstEvent == nil { firstEvent = currentTime }
        if type == "session_meta" || type == "session" {
            let payload = record["payload"] as? Object
            if source == .codex, CodexOrigin.isInternal(payload?["thread_source"] as? String, payload?["source"]) {
                throw InternalSession()
            }
            started = timestamp(payload?["timestamp"]) ?? timestamp(record["createdAt"]) ?? timestamp(record["timestamp"])
        }
        if source == .openclaw {
            if type == "session" { try identify(record["id"]) }
            if type == "message", let message = record["message"] as? Object, let role = message["role"] as? String {
                add(role, message["content"], type)
            }
            return
        }
        if source == .dsh {
            if type == "session" {
                try identify(record["id"])
            }
            guard let data = record["data"] as? Object, (data["delegationDepth"] as? Int ?? 0) == 0 else { return }
            if type == "user/message" { add("user", data["content"], type) }
            if type == "assistant/message", let message = data["message"] as? Object {
                add("assistant", message["content"], type)
            }
            return
        }
        if source == .claude {
            guard ["user", "assistant"].contains(type),
                  record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
                  record["isCompactSummary"] as? Bool != true,
                  let message = record["message"] as? Object,
                  message["role"] as? String == type else { return }
            try identify(record["sessionId"])
            add(type, message["content"], "claude")
            return
        }
        guard let payload = record["payload"] as? Object else { return }
        if type == "session_meta" { try identify(payload["id"]); return }
        guard let kind = payload["type"] as? String else { return }
        if type == "response_item", kind == "message", let role = payload["role"] as? String {
            add(role, payload["content"], type)
        } else if type == "event_msg" {
            if kind == "user_message" || kind == "agent_message" {
                add(kind == "user_message" ? "user" : "assistant", payload["message"] ?? payload["text"], kind)
            } else if kind == "item_completed", let item = payload["item"] as? Object,
                      let role = item["type"] as? String, ["UserMessage", "AgentMessage"].contains(role) {
                add(role == "UserMessage" ? "user" : "assistant", item["content"] ?? item["text"], kind)
            }
        }
    }

    private mutating func identify(_ value: Any?) throws {
        guard let id = value as? String, !id.isEmpty else { return }
        if let sessionID, sessionID != id { throw LocalFailure("单个日志混有不同会话，已跳过。") }
        sessionID = id
    }

    private mutating func add(_ role: String, _ content: Any?, _ representation: String) {
        guard role == "user" || role == "assistant" else { return }
        let texts = (content as? [Object])?.compactMap { block -> String? in
            guard let type = block["type"] as? String, ["text", "input_text", "output_text", "Text"].contains(type)
            else { return nil }
            return block["text"] as? String
        } ?? [content as? String ?? ""]
        var turn = SessionTurn(role: role, text: texts.compactMap(AgentsView.filtered).joined(separator: "\n"),
                               at: currentTime?.timeIntervalSince1970)
        if source == .codex && role == "user" {
            let images = (content as? [Object] ?? []).filter { $0["type"] as? String == "input_image" }
            if !images.isEmpty {
                turn.images = images.map { block in
                    guard preview, let url = block["image_url"] as? String, url.hasPrefix("data:image/"),
                          url.utf8.count <= 12 << 20, previewBytes + url.utf8.count <= 24 << 20 else { return "" }
                    previewBytes += url.utf8.count
                    return url
                }
            }
            turn = CodexPrompt.clean(turn)
        }
        guard AgentsView.filtered(turn.text) != nil else { return }
        // The event stream can mirror the same prompt without its embedded image.
        if source == .codex, let last = turns.last, last.role == role, last.caption == turn.caption,
           lastRepresentation != representation {
            if (last.imageCount ?? 0) < (turn.imageCount ?? 0) || (last.images == nil && turn.images != nil) {
                turns[turns.count - 1] = turn
            }
            return
        }
        lastRepresentation = representation
        turns.append(turn)
    }

    private static func titleForRequest(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let line=trimmed.split(whereSeparator:\.isNewline).first,
            !["```","/","~/","<","# AGENTS.md"].contains(where:{line.hasPrefix($0)}) else {return ""}
        return String(line.prefix(75))
    }
}
