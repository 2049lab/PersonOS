import Foundation
import Darwin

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
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python")
    }
}

struct IndexRevisionChanged: LocalizedError {
    var errorDescription: String? { "原件正在更新，请稍后刷新。" }
}

final class KristalArchive {
    /// Inspect errors and decode the potentially large page in one JSON pass.
    private enum Response: Decodable {
        case success(ArchiveReply)
        case failure(String, revisionChanged: Bool)

        private enum CodingKeys: String, CodingKey { case error, revisionChanged }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if let message = try fields.decodeIfPresent(String.self, forKey: .error) {
                self = .failure(message, revisionChanged: try fields.decodeIfPresent(Bool.self, forKey: .revisionChanged) == true)
            } else {
                self = .success(try ArchiveReply(from: decoder))
            }
        }
    }
    private let root = Library.kristal
    private var worker: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    deinit { disconnect() }

    func currentRevision() throws -> String {
        let location = root.appendingPathComponent(".personos/revision")
        do { return try String(contentsOf: location, encoding: .utf8) }
        catch CocoaError.fileReadNoSuchFile { return "" }
    }

    private func connect() throws -> Process {
        if let worker, worker.isRunning { return worker }
        disconnect()
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let resources = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Kristal")
        let bundled = executable.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/archive.py")
        let script = Bundle.main.url(forResource: "archive", withExtension: "py", subdirectory: "Kristal")
            ?? (FileManager.default.fileExists(atPath: bundled.path) ? bundled : resources.appendingPathComponent("archive.py"))
        let runtime = WorkerRuntime.python(for: script)
        guard FileManager.default.isExecutableFile(atPath: runtime.path),
              FileManager.default.isReadableFile(atPath: script.path) else {
            throw LocalFailure("找不到 Kristal 本机原件组件，请重新安装 PersonOS。")
        }
        let p = Process(), request = Pipe(), reply = Pipe()
        p.executableURL = runtime
        p.arguments = ["-IB", script.path, root.path]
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

    private func disconnect() {
        try? input?.close()
        try? output?.close()
        if let worker, worker.isRunning { worker.terminate() }
        input = nil
        output = nil
        worker = nil
    }

    func call(_ request: ArchiveRequest) throws -> ArchiveReply {
        let p = try connect()
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer { timeout.cancel() }
        var reply = Data()
        do {
            guard let input, let output else { throw LocalFailure("原件库未就绪") }
            var body = try JSONEncoder().encode(request)
            body.append(10)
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
        } catch {
            disconnect()
            throw error
        }
        switch try JSONDecoder().decode(Response.self, from: reply) {
        case .success(let result): return result
        case .failure(let message, let changed):
            if request.op == "page", changed { throw IndexRevisionChanged() }
            throw LocalFailure(message)
        }
    }
}
