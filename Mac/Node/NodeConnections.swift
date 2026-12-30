import Darwin
import Foundation
import Security

/// Opt-in mirrors of existing local subscriptions only. Account pinning refers
/// to the desktop's connected account. Never contact a provider or read a token.
enum NodeConnections {
    struct Preview: Sendable {
        let count: Int
        let fingerprint: String
    }
    struct Document: Decodable, Sendable {
        let id, title, text: String
        let modified: Double
    }
    struct Page: Sendable {
        let documents: [Document]
        let next: String?
        let revision: String
    }
    private struct Rows: Decodable {
        var documents: [Document]
        var next: String?
    }
    private struct Scope {
        let source: WorkerSource
        let pin: String
        let preview: Preview
        let revision: String
        let chats: Set<String>
    }
    private static var denied: LinkFailure { LinkFailure("Connection paused or changed. Review access on this Mac.") }

    static func preview(_ source: String) throws -> Preview {
        try scope(source).preview
    }

    static func check(_ source: String, fingerprint: String, revision: String? = nil) throws {
        let current = try scope(source)
        guard current.preview.fingerprint == fingerprint, current.preview.count > 0,
              revision == nil || current.revision == revision else { throw denied }
    }

    static func page(_ source: String, fingerprint: String, after: String? = nil) throws -> Page {
        let current = try scope(source)
        guard current.preview.fingerprint == fingerprint, current.preview.count > 0,
              after == nil || after?.wholeMatch(of: #/[0-9a-f]{64}/#) != nil else { throw denied }
        let rows = current.source == .wechat
            ? try wechat(current, after: after) : try archive(current, after: after)
        try check(source, fingerprint: fingerprint, revision: current.revision)
        guard rows.documents.count <= 51, rows.next == nil || rows.next?.wholeMatch(of: #/[0-9a-f]{64}/#) != nil
        else { throw denied }
        let documents = rows.documents.compactMap { row -> Document? in
            guard row.id.wholeMatch(of: #/[0-9a-f]{64}/#) != nil, (0...253402300799).contains(row.modified),
                  row.text.utf8.count <= 524288, let body = clean(row.text) else { return nil }
            let title = clean(row.title).map { String($0.prefix(160)) } ?? current.source.rawValue
            return Document(id: row.id, title: title, text: body, modified: row.modified)
        }
        return Page(documents: documents, next: rows.next, revision: current.revision)
    }

    private static func clean(_ text: String) -> String? {
        guard let safe = AgentsView.filtered(text) else { return nil }
        let stripped = safe.replacingOccurrences(
            of: #"(?i)(?:\b(?:https?|file)://|(?:~|/Users|/Volumes|/private|/home|/var|/tmp)/)[^\s]*"#,
            with: "[link]", options: .regularExpression)
        guard !stripped.unicodeScalars.contains(where: {
            ($0.value < 32 && $0 != "\n" && $0 != "\r" && $0 != "\t") || $0.properties.isBidiControl
        }) else { return nil }
        return stripped
    }

    /// Refuse symlinked account roots and databases, including SQLite sidecars.
    /// Include both SQLite generations in the short-lived page revision. This
    /// blocks delivery of an in-flight page after a withdrawal or a sync update.
    @discardableResult private static func regular(_ file: URL, directory: Bool = false,
                                                   optional: Bool = false) throws -> String {
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            if optional && errno == ENOENT { return "" }
            throw denied
        }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { throw denied }
        return "\(info.st_ino)/\(info.st_size)/\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    private static func generation(_ file: URL) throws -> String {
        let main = try regular(file)
        let wal = try regular(URL(fileURLWithPath: file.path + "-wal"), optional: true)
        try regular(URL(fileURLWithPath: file.path + "-shm"), optional: true)
        try regular(URL(fileURLWithPath: file.path + "-journal"), optional: true)
        return main + ":" + wal
    }

    private static func scope(_ id: String) throws -> Scope {
        guard let name = PersonalHostConnectionPacket.labels[id], let source = WorkerSource(rawValue: name) else { throw denied }
        let directory = SourceDirectory(source: source)
        try regular(source.folder, directory: true)
        let marker = source.folder.appendingPathComponent("connected")
        try regular(marker)
        let pin = try directory.account()
        guard pin.wholeMatch(of: #/[0-9a-f]{64}/#) != nil else { throw denied }
        if source.requiresInstallation {
            try regular(source.grant)
            guard let script = source.worker, source.authorized(script, pin: pin) else { throw denied }
        }
        let file = directory.database(pin)
        let account = file.deletingLastPathComponent()
        try regular(account, directory: true)
        var revision = try generation(file)
        if source == .wechat {
            let active = source.folder.appendingPathComponent("enabled")
            try regular(active)
            guard try String(contentsOf: active, encoding: .utf8) == pin else { throw denied }
        } else {
            _ = try runtime()
            let folder = account.appendingPathComponent("Kristal")
            try regular(folder, directory: true)
            revision += try generation(folder.appendingPathComponent("kristal.db"))
        }
        let summary = source.folder.appendingPathComponent("summary.json")
        if try !regular(summary, optional: true).isEmpty {
            let state = try JSONDecoder().decode(LibraryConnector.Report.self, from: Data(contentsOf: summary))
            guard state.pin == nil || state.pin == pin, state.issue?.isEmpty != false else { throw denied }
        }

        var grants = [String](), chats = Set<String>()
        let entries = try directory.load().filter { $0.account == pin && $0.listed && $0.mode != .excluded }
        if source.isChat {
            guard let scopes = try directory.scopes(), scopes.pin == pin else { throw denied }
            for entry in entries {
                guard let kind = ChatScope(rawValue: entry.kind), scopes.enabled.contains(kind) else { continue }
                grants.append(kind.rawValue + "/" + Library.hash(entry.id))
                chats.insert(entry.id)
            }
        } else {
            grants = entries.filter { ["personal", "team"].contains($0.kind) }.map { "space/" + Library.hash($0.id) }
            grants += try directory.followedPeople().map { "owner/" + Library.hash($0.id) }
            // A temporary network grace period can expire without touching the database file.
            let db = try SQL(file, readOnly: true)
            let count = try db.run("SELECT count(*) AS n FROM eligible").first?["n"] ?? ""
            revision += "/" + count
        }
        guard try directory.account() == pin else { throw denied }
        let fingerprint = Library.hash(([id, pin] + grants.sorted()).joined(separator: "\n"))
        return Scope(source: source, pin: pin, preview: Preview(count: grants.count, fingerprint: fingerprint),
                     revision: Library.hash(revision), chats: chats)
    }

    private static func wechat(_ scope: Scope, after: String?) throws -> Rows {
        var result = Rows(documents: [])
        var cursor: WeChatMessage?, waiting = after, used = 0
        while true {
            try Task.checkCancellation()
            let rows = try WeChatMessage.page("", chat: nil, before: cursor, imported: false)
            for row in rows where scope.chats.contains(row.chat) {
                let id = Library.hash("WeChat/" + scope.pin + "/" + row.id)
                if waiting != nil {
                    if waiting == id { waiting = nil }
                    continue
                }
                guard row.body.utf8.count <= 524288 else { continue }
                if result.documents.count >= 51 || used + row.body.utf8.count > 4 * 1024 * 1024 {
                    result.next = result.documents.last?.id
                    return result
                }
                used += row.body.utf8.count
                result.documents.append(Document(id: id, title: row.title, text: row.body,
                                                 modified: Double(row.sent) / 1000))
            }
            guard rows.count == 51 else { return result }
            cursor = rows.last
        }
    }

    private static func runtime() throws -> (URL, URL) {
        let fm = FileManager.default
        let directory = Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent()
        let resources = directory.appendingPathComponent("Resources")
        let script = resources.appendingPathComponent("Kristal/node_connections.py")
        let missing = LinkFailure("This local connector needs the PersonOS desktop archive runtime.")
        guard fm.isReadableFile(atPath: script.path),
              fm.isReadableFile(atPath: resources.appendingPathComponent("Kristal/story_sources.py").path)
        else { throw missing }
        let relative = "Runtime/Archive/bin/python3.11"
        let packaged = resources.appendingPathComponent(relative)
        if fm.isExecutableFile(atPath: packaged.path) { return (packaged, script) }
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil else { throw missing }
        let developer = WorkerRuntime.python(for: script)
        if fm.isExecutableFile(atPath: developer.path) { return (developer, script) }
        for root in [fm.homeDirectoryForCurrentUser, URL(fileURLWithPath: "/")] {
            let url = root.appendingPathComponent("Applications/PersonOS.app")
            var code: SecStaticCode?
            guard let app = Bundle(url: url), app.bundleIdentifier == "com.personos.local",
                  let binary = app.resourceURL?.appendingPathComponent(relative), fm.isExecutableFile(atPath: binary.path),
                  SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { continue }
            return (binary, script)
        }
        throw missing
    }

    private static func archive(_ scope: Scope, after: String?) throws -> Rows {
        let (python, script) = try runtime()
        let worker = Process(), input = Pipe(), output = Pipe()
        worker.executableURL = python
        worker.arguments = ["-IB", script.path]
        worker.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "HOME": Library.support.path]
        worker.currentDirectoryURL = script.deletingLastPathComponent()
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        let timeout = DispatchWorkItem { if worker.isRunning { worker.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            if worker.isRunning { worker.terminate() }
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        var request = ["source": scope.source.rawValue, "pin": scope.pin, "support": Library.support.path]
        request["after"] = after
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try input.fileHandleForWriting.close()
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            guard data.count <= 5 * 1024 * 1024 else { throw denied }
        }
        worker.waitUntilExit()
        guard worker.terminationStatus == 0, let rows = try? JSONDecoder().decode(Rows.self, from: data)
        else { throw denied }
        return rows
    }
}
