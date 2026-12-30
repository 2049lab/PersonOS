import Foundation
import Darwin
#if PERSONOS_NODE
import Security
#endif

/// A request is complete only after Kristal has read back the saved Item.
/// The browser host and the app run the same adapter with their own private pipes.
struct StoredOriginal: Decodable {
    let capture: Capture
    let channel, itemID, subtype: String
    let version: Int
    let blobID, blobPath: String?
}

struct ArchiveRequest: Encodable {
    let op: String
    var revision: String?
    var page: Int?
    var id: String?
    var channel: String?
    var capture: Capture?
    var path: String?
    var image: Data?
    var annotation: Bool?
}

struct ArchiveReply: Decodable {
    let rows: [StoredOriginal]
    let turns: [SessionTurn]?
    let revision: String
    let more: Bool?
    let nextPage: Int?
    let total: Int?
}

/// Resolve beside the trusted worker so the app and the browser helper can both be relocated.
enum WorkerRuntime {
    static func python(for script: URL) -> URL {
        let resources = script.deletingLastPathComponent().deletingLastPathComponent()
        let runtimes = resources.appendingPathComponent("Runtime")
        if FileManager.default.fileExists(atPath: runtimes.path) {
            return runtimes.appendingPathComponent("Archive/bin/python3.11")
        }
        let developer = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python")
        #if PERSONOS_NODE
        // The lightweight collector ships the worker script without CPython.
        // Release desktops keep their interpreter inside the signed application.
        let fm = FileManager.default
        if script.lastPathComponent == "archive.py", !fm.isExecutableFile(atPath: developer.path),
           ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
            for root in [fm.homeDirectoryForCurrentUser, URL(fileURLWithPath: "/")] {
                let url = root.appendingPathComponent("Applications/PersonOS.app")
                if let runtime = installedArchive(at: url) { return runtime }
            }
        }
        #endif
        return developer
    }

    #if PERSONOS_NODE
    static func installedArchive(at url: URL) -> URL? {
        var code: SecStaticCode?
        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == "com.personos.local",
              let runtime = bundle.resourceURL?.appendingPathComponent("Runtime/Archive/bin/python3.11"),
              runtime.resolvingSymlinksInPath().path == runtime.standardizedFileURL.path,
              FileManager.default.isExecutableFile(atPath: runtime.path),
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        return runtime
    }
    #endif
}

struct IndexRevisionChanged: LocalizedError {
    var errorDescription: String? { "原件正在更新，请稍后刷新。" }
}

final class KristalArchive {
    private let pipe = KristalJSONPipe(script: "archive", arguments: [Library.kristal.path], timeout: 90)

    func currentRevision() throws -> String {
        let location = Library.kristal.appendingPathComponent(".personos/revision")
        do { return try String(contentsOf: location, encoding: .utf8) }
        catch CocoaError.fileReadNoSuchFile { return "" }
    }

    func call(_ request: ArchiveRequest) throws -> ArchiveReply {
        switch try pipe.send(request, as: ArchiveReply.self) {
        case .success(let result): return result
        case .failure(let message, let changed):
            if request.op == "page", changed { throw IndexRevisionChanged() }
            throw LocalFailure(message)
        }
    }
}

/// One private JSONL worker per owner. The caller serializes all access to its pipe.
final class KristalJSONPipe {
    /// Inspect errors and decode the potentially large page in one JSON pass.
    enum Response<Reply: Decodable>: Decodable {
        case success(Reply)
        case failure(String, revisionChanged: Bool)

        private enum CodingKeys: String, CodingKey { case error, revisionChanged }

        init(from decoder: Decoder) throws {
            if let fields = try? decoder.container(keyedBy: CodingKeys.self),
               let message = try fields.decodeIfPresent(String.self, forKey: .error) {
                self = .failure(message, revisionChanged: try fields.decodeIfPresent(Bool.self, forKey: .revisionChanged) == true)
            } else {
                self = .success(try Reply(from: decoder))
            }
        }
    }

    private let name: String
    private let arguments: [String]
    private let timeout: TimeInterval
    private var worker: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    init(script: String, arguments: [String] = [], timeout: TimeInterval) {
        self.name = script
        self.arguments = arguments
        self.timeout = timeout
    }

    deinit { disconnect() }

    private func workerScript() throws -> URL {
        #if PERSONOS_NODE
        if name == "archive" {
            // A terminal can launch through PATH or a symlink. Select only
            // the regular file shipped next to this executable.
            guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
                throw LocalFailure("Cannot locate the PersonOS Node installation.")
            }
            let url = executable.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/archive.py")
            var info = stat()
            guard url.resolvingSymlinksInPath().path == url.path, lstat(url.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG else {
                throw LocalFailure("Reinstall PersonOS Node with its archive worker.")
            }
            return url
        }
        #endif
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let resources = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Kristal")
        let bundled = executable.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/\(name).py")
        return Bundle.main.url(forResource: name, withExtension: "py", subdirectory: "Kristal")
            ?? (FileManager.default.fileExists(atPath: bundled.path) ? bundled : resources.appendingPathComponent("\(name).py"))
    }

    private func connect() throws -> Process {
        if let worker, worker.isRunning { return worker }
        disconnect()
        let script = try workerScript()
        let runtime = WorkerRuntime.python(for: script)
        guard FileManager.default.isExecutableFile(atPath: runtime.path),
              FileManager.default.isReadableFile(atPath: script.path) else {
            #if PERSONOS_NODE
            if name == "archive" { throw LocalFailure("Install the PersonOS desktop archive runtime on this Mac.") }
            #endif
            throw LocalFailure("找不到 Kristal 本机原件组件，请重新安装 PersonOS。")
        }
        let p = Process(), request = Pipe(), reply = Pipe()
        p.executableURL = runtime
        p.arguments = ["-IB", script.path] + arguments
        p.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        p.currentDirectoryURL = script.deletingLastPathComponent()
        p.standardInput = request
        p.standardOutput = reply
        p.standardError = FileHandle.nullDevice
        try p.run()
        worker = p
        input = request.fileHandleForWriting
        _ = fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output = reply.fileHandleForReading
        return p
    }

    func disconnect(alreadySignalled: Process? = nil) {
        try? input?.close()
        try? output?.close()
        if let worker, worker !== alreadySignalled, worker.isRunning { worker.terminate() }
        input = nil
        output = nil
        worker = nil
    }

    func send<Request: Encodable, Reply: Decodable>(
        _ request: Request, as: Reply.Type, connected: (Process) -> Void = { _ in },
        shouldSend: () -> Bool = { true }
    ) throws -> Response<Reply> {
        guard shouldSend() else { throw CancellationError() }
        var body = try JSONEncoder().encode(request)
        body.append(10)
        let p = try connect()
        connected(p)
        guard shouldSend() else { throw CancellationError() }
        let deadline = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        var reply = Data()
        do {
            guard let input, let output else { throw LocalFailure("原件库未就绪") }
            try input.write(contentsOf: body)
            // FileHandle.read(upToCount:) can wait for a full buffer on Darwin pipes.
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            while reply.last != 10 {
                let count = bytes.withUnsafeMutableBytes { Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    throw LocalFailure("原件库进程中断，请重新载入。")
                }
                reply.append(contentsOf: bytes.prefix(count))
            }
            return try JSONDecoder().decode(Response<Reply>.self, from: reply)
        } catch {
            disconnect()
            throw error
        }
    }
}
