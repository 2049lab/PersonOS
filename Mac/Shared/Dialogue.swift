import Foundation

/// Run the pinned providers in a short-lived process. Never give the reader an
/// account, an API token, a home to scan or a directory for its own database.
enum AgentsView {
    typealias Message = SessionTurn
    struct Conversation: Decodable, Sendable {
        let id, title: String
        let started: Double?
        let turns: [Message]
    }
    struct Request: Encodable {
        let agent: String
        var path: String?
        var pico: String?
        var files: [String]?
        var selection: String?
        var preview: Bool?
        var turns: [SessionTurn]?
    }
    struct Response: Decodable {
        let state: String
        let sessions: [Conversation]?
    }

    static func run<T: Decodable>(_ request: Request, as type: T.Type) throws -> T {
        try Task.checkCancellation()
        let directory = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let contents = ["MacOS", "Helpers"].contains(directory.lastPathComponent) ? directory.deletingLastPathComponent() : directory
        let binary = contents.appendingPathComponent("Helpers/agentsview-reader")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw LocalFailure(String(localized: "应用缺少 AgentsView 解析组件，请重新安装。"))
        }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = binary
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = contents
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let data = try JSONEncoder().encode(request)
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        let reply = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0, let value = try? JSONDecoder().decode(type, from: reply)
        else { throw LocalFailure(String(localized: "AgentsView 未能完成读取，保留上一次结果。")) }
        return value
    }

    static func browser(_ input: [SessionTurn]) throws -> [SessionTurn] {
        let turns = try run(Request(agent: "browser", turns: input), as: [SessionTurn].self)
        guard !turns.isEmpty, turns.count == input.count, turns.allSatisfy({ filtered($0.text) == $0.text }) else {
            throw LocalFailure(String(localized: "对话含系统包装、疑似凭据或空消息，未保存。可以改用选区保存需要的内容。"))
        }
        return turns
    }

    static func transcript(_ turns: [SessionTurn], speaker: String) -> String {
        turns.map { ($0.role == "user" ? "我" : speaker) + "\n" + $0.text }.joined(separator: "\n\n")
    }

    static func filtered(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\0") else { return nil }
        let wrappers = ["# AGENTS.md instructions", "<environment_context>", "<permissions instructions>",
                        "<system-reminder>", "<local-command", "<command-", "<external_codex_apps_",
                        "<user_instructions>", "<skills_instructions>", "<turn_aborted>", "<INSTRUCTIONS>",
                        "<subagent_notification>", "<collaboration_mode>", "<agent_message>"]
        guard !wrappers.contains(where: { text.hasPrefix($0) }) else { return nil }
        // Skip a whole block on a probable pasted secret, including multiline private keys.
        let pattern = #"(?i)-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)[\w-]{8,}|\bbearer\s+\S+|(?:password|passwd|token|api[_-]?key|secret|authorization|密码|密钥)["']?\s*[:=]\s*\S+"#
        guard text.range(of: pattern, options: .regularExpression) == nil else { return nil }
        return text
    }
}
