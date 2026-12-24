import Foundation

extension AgentsView {
    static func chatGPT(_ folder: URL) throws -> [Conversation] {
        guard folder.isFileURL, folder.resolvingSymlinksInPath().path == folder.path else {
            throw LocalFailure("请选择本机导出文件夹，不读取符号链接。")
        }
        let result = try run(Request(agent: "chatgpt", path: folder.path), as: Response.self)
        guard result.state == "ok", let sessions = result.sessions, !sessions.isEmpty else {
            throw LocalFailure("未找到可读的 ChatGPT 对话，请选择含 conversations.json 或编号分片的完整导出文件夹。")
        }
        return sessions
    }

    // nil is reserved for older wire formats. A skipped worker must never fall through.
    static func read(_ url: URL, from agent: LocalAgent, selecting sessionID: String? = nil, preview: Bool = false) throws -> [Conversation]? {
        guard url.resolvingSymlinksInPath().path == url.path else { throw LocalFailure("会话路径已变更") }
        let source = agent == .dsh ? "deepseek-harness" : agent.rawValue
        let result = try run(Request(agent: source, path: url.path, pico: Library.support.appendingPathComponent("Pico").path,
                                     selection: sessionID, preview: preview),
                             as: Response.self)
        switch result.state {
        case "skip": return []
        case "legacy": return nil
        case "ok": return result.sessions ?? []
        default: throw LocalFailure("会话尚未写完或格式无法识别，请稍后重试。")
        }
    }

    static func titles(_ folder: URL) -> [String: String] {
        let path = folder.appendingPathComponent("session_index.jsonl")
        guard path.resolvingSymlinksInPath().path == path.path, FileManager.default.isReadableFile(atPath: path.path)
        else { return [:] }
        return (try? run(Request(agent: "titles", path: path.path), as: [String: String].self)) ?? [:]
    }

    static func activity(_ paths: [String]) throws -> [String: [Double]] {
        try run(Request(agent: "activity", files: paths), as: [String: [Double]].self)
    }
}
