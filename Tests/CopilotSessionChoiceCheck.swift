import Foundation

enum CopilotSessionChoiceCheck {
    static func run() throws {
        let files = FileManager.default
        let temporary = files.temporaryDirectory.path
        let rootPath = temporary.hasPrefix("/var/") || temporary.hasPrefix("/tmp/") ? "/private" + temporary : temporary
        let home = URL(fileURLWithPath: rootPath).appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Library/Application Support/Code/User/workspaceStorage")
        func workspace(_ contents: String?, under parent: URL? = nil) throws -> URL {
            let folder = (parent ?? root).appendingPathComponent(UUID().uuidString)
            let chats = folder.appendingPathComponent("chatSessions")
            try files.createDirectory(at: chats, withIntermediateDirectories: true)
            if let contents { try Data(contents.utf8).write(to: folder.appendingPathComponent("workspace.json")) }
            return chats
        }
        let cli = home.appendingPathComponent(".copilot/session-state")
        let json = #"{"folder":"file:///example/My%20Project"}"#
        let project = try workspace(json)
        let saved = try workspace(#"{"workspace":"file:///example/Blog.code-workspace"}"#)
        let choices = CopilotSessionChoice.choices([cli, project, saved], home: home)
        precondition(choices.map(\.folder) == [cli, project, saved])
        precondition(choices.map(\.name) == ["Copilot CLI", "VS Code · My Project", "VS Code · Blog"])

        let linked = try workspace(nil)
        try files.createSymbolicLink(at: linked.deletingLastPathComponent().appendingPathComponent("workspace.json"),
                                     withDestinationURL: project.deletingLastPathComponent().appendingPathComponent("workspace.json"))
        let unknown = try [linked, workspace(nil), workspace(json, under: home), workspace("{"),
                           workspace(json + String(repeating: " ", count: 65_536)),
                           workspace(#"{"folder":"https://example.invalid/private"}"#)]
        let fallback = CopilotSessionChoice.choices(unknown, home: home).map(\.name)
        precondition(Set(fallback).count == unknown.count && fallback.allSatisfy { $0.hasPrefix("VS Code") && $0.count < 16 })
        let similar = CopilotSessionChoice.choices([project, try workspace(json)], home: home)
        precondition(similar[0].name != similar[1].name && similar.allSatisfy { $0.name.contains("My Project") })
        print("PASS  Copilot workspace names, ambiguous folders and isolated metadata")
    }
}
