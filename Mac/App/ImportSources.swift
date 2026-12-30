import Foundation

extension LocalStore {
    func checkImport(_ channel: String) throws {
        guard try archive().allowed(channel) else {
            let name = channel == "agents" ? String(localized: "本地 AI 会话") : String(localized: "文件与录音")
            throw LocalFailure(String(localized: "「\(name)」已暂停，可在「设置 → 访问权限」中开启。"))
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
        // Newer log layouts have no fallback. Only the negotiated legacy providers can parse envelopes.
        guard source != .gemini && source != .kimi else { throw LocalFailure("会话格式无法识别") }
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
