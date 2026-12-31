import Foundation

/// These sources use the Hub's own installation and grant flow. Discovery never
/// installs a hook, selects a folder or opens a conversation.
enum AgentSessionPackage: String, CaseIterable, Identifiable {
  case cursor, trae, copilot

  var id: String { rawValue }

  static func accepts(_ item: HubEntry) -> Bool {
    Self(rawValue: item.package.id) != nil && item.isOfficial && item.snapshotUsesDirectory
  }

  static func detected(home: URL) -> Set<String> {
    let root = home.resolvingSymlinksInPath()
    var found = Set<String>()
    // Match the user-level configuration roots in agenthooks/receive.py.
    // There is no history to discover for either of these event-based sources.
    if hookDirectory(root.appendingPathComponent(".cursor")) { found.insert(cursor.rawValue) }
    if hookDirectory(root.appendingPathComponent(".trae-cn")) { found.insert(trae.rawValue) }
    if !copilotFolders(home: root, firstOnly: true).isEmpty { found.insert(copilot.rawValue) }
    return found
  }

  private static func directory(_ url: URL) -> Bool {
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: url.path),
          attrs[.type] as? FileAttributeType == .typeDirectory else { return false }
    return url.resolvingSymlinksInPath().path == url.path && fm.isReadableFile(atPath: url.path)
  }

  private static func hookDirectory(_ url: URL) -> Bool {
    // The managed receiver refuses configuration owned by other users or
    // writable by a group. Don't suggest such a folder as ready for setup.
    let fm = FileManager.default
    guard directory(url), fm.isWritableFile(atPath: url.path),
          let attrs = try? fm.attributesOfItem(atPath: url.path),
          (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
          let mode = attrs[.posixPermissions] as? NSNumber else { return false }
    return mode.intValue & 0o022 == 0
  }

  private static func children(_ url: URL) -> [URL] {
    guard directory(url), !Task.isCancelled else { return [] }
    return (try? FileManager.default.contentsOfDirectory(
      at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
  }

  // Match copilot_reader.py's candidates. Only the reader running after a
  // folder grant can attribute individual VS Code requests to the extension.
  private static func sessionFile(_ url: URL) -> Bool {
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: url.path),
          attrs[.type] as? FileAttributeType == .typeRegular,
          (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
          let size = attrs[.size] as? NSNumber, (1...33_554_432).contains(size.intValue)
    else { return false }
    return fm.isReadableFile(atPath: url.path)
  }

  static func copilotFolders(home: URL, firstOnly: Bool = false) -> [URL] {
    let home = home.resolvingSymlinksInPath()
    let cli = home.appendingPathComponent(".copilot/session-state")
    var folders = [URL]()
    for session in children(cli) {
      if UUID(uuidString: session.lastPathComponent) != nil, directory(session),
         sessionFile(session.appendingPathComponent("events.jsonl")) {
        folders.append(cli)
        if firstOnly { return folders }
        break
      }
    }
    let user = home.appendingPathComponent("Library/Application Support/Code/User")
    let extensions = home.appendingPathComponent(".vscode/extensions")
    let installed = children(extensions).contains { url in
      let name = url.lastPathComponent.lowercased()
      let copilot = ["github.copilot", "github.copilot-chat"].contains { id in
        name == id || (name.hasPrefix(id + "-") && name.dropFirst(id.count + 1).first?.isNumber == true)
      }
      return copilot && directory(url)
    }
    guard installed || directory(user.appendingPathComponent("globalStorage/github.copilot-chat"))
      || directory(user.appendingPathComponent("globalStorage/github.copilot")) else { return folders }
    for workspace in children(user.appendingPathComponent("workspaceStorage")) {
      if Task.isCancelled { break }
      let chats = workspace.appendingPathComponent("chatSessions")
      for file in children(chats) {
        if ["json", "jsonl"].contains(file.pathExtension),
           UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
           sessionFile(file) {
          folders.append(chats)
          if firstOnly { return folders }
          break
        }
      }
    }
    return folders.sorted { $0.path < $1.path }
  }
}
