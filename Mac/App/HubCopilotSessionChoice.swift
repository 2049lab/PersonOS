import Darwin
import Foundation

/// Label the discovered session directories without opening chats or following project URLs.
struct CopilotSessionChoice: Sendable {
    let folder: URL
    let name: String

    static func choices(_ folders: [URL], home: URL) -> [Self] {
        let storage = home.appendingPathComponent("Library/Application Support/Code/User/workspaceStorage")
        var names = [String]()
        for folder in folders {
            if Task.isCancelled { return [] }
            if folder.lastPathComponent == "session-state" {
                names.append("Copilot CLI")
            } else if names.count < 256, let project = projectName(folder, storage: storage) {
                names.append("VS Code · " + project)
            } else {
                names.append("VS Code")
            }
        }
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        var index = [String: Int]()
        return zip(folders, names).map { folder, name in
            index[name, default: 0] += 1
            let label = counts[name] == 1 ? name : "\(name) (\(index[name, default: 0]))"
            return Self(folder: folder, name: label)
        }
    }

    private static func projectName(_ chats: URL, storage: URL) -> String? {
        let parent = chats.deletingLastPathComponent()
        guard chats.lastPathComponent == "chatSessions", parent.deletingLastPathComponent().path == storage.path,
              ![".", ".."].contains(parent.lastPathComponent) else { return nil }
        let fd = open(parent.appendingPathComponent("workspace.json").path,
                      O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        struct Workspace: Decodable { let folder, workspace: String? }
        var info = stat()
        let limit = 16 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), (1...limit).contains(Int(info.st_size)),
              let data = try? file.read(upToCount: limit + 1), data.count == info.st_size,
              let metadata = try? JSONDecoder().decode(Workspace.self, from: data),
              let raw = metadata.folder ?? metadata.workspace, let url = URL(string: raw), url.isFileURL,
              [nil, "", "localhost"].contains(url.host), url.path.hasPrefix("/") else { return nil }
        let name = (url.pathExtension == "code-workspace" ? url.deletingPathExtension() : url).lastPathComponent
        guard !["", ".", "..", "/", parent.lastPathComponent].contains(name), name.count <= 128,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }
}
