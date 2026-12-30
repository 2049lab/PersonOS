import Foundation
import Darwin

/// A request is complete only after Kristal has read back the saved Item.
/// The browser host and the app run the same adapter with their own private pipes.
struct StoredOriginal: Decodable {
    let capture: Capture
    let channel, itemID, subtype: String
    let version: Int
    let blobID, blobPath: String?
    let mediaPassages: String?
}

struct MediaEdit: Encodable, Sendable {
    struct Segment: Encodable, Sendable {
        let text: String
        let time_ms: [Int]?
    }
    let kind: String
    var text: String?
    var segments: [Segment]?
    var clear = false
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
    var mediaEdit: MediaEdit?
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
    var errorDescription: String? { String(localized: "原件正在更新，请稍后刷新。") }
}

final class KristalArchive {
    private let pipe: KristalJSONPipe

    init(timeout: TimeInterval = 90) {
        pipe = KristalJSONPipe(script: "archive", arguments: [Library.kristal.path], timeout: timeout)
    }

    func currentRevision() throws -> String {
        let location = Library.kristal.appendingPathComponent(".personos/revision")
        do { return try String(contentsOf: location, encoding: .utf8) }
        catch CocoaError.fileReadNoSuchFile { return "" }
    }

    func call(_ request: ArchiveRequest) throws -> ArchiveReply {
        let operation = ArchiveHealth.Operation(request.op)
        var retry: ArchiveHealth.Fault?
        while true {
            if operation.readOnly { try Task.checkCancellation() }
            do {
                let reply = try pipe.send(request, as: ArchiveReply.self)
                if let retry { ArchiveHealth.record(operation, retry, .recovered) }
                switch reply {
                case .success(let result): return result
                case .failure(let message, let changed):
                    if request.op == "page", changed { throw IndexRevisionChanged() }
                    throw LocalFailure(message)
                }
            } catch let fault as ArchiveHealth.Fault {
                // A write may have committed before its acknowledgement vanished.
                // Repeat only an identical read, including revision and page.
                if operation.readOnly, retry == nil, fault != .launch {
                    try Task.checkCancellation()
                    retry = fault
                    ArchiveHealth.record(operation, fault, .retrying)
                    continue
                }
                ArchiveHealth.record(operation, fault, operation.readOnly || fault == .launch ? .failed : .unconfirmed)
                throw ArchiveUnavailable(fault: fault, readOnly: operation.readOnly || fault == .launch)
            }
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

    /// App shutdown can race the queue abandoning a search. Send SIGTERM once
    /// per process so a second signal cannot interrupt Python's encoder cleanup.
    final class Worker: @unchecked Sendable {
        fileprivate let process: Process
        private let lock = NSLock()
        private var signalled = false

        fileprivate init(_ process: Process) { self.process = process }
        var isRunning: Bool { lock.withLock { !signalled && process.isRunning } }

        func terminate() {
            lock.withLock {
                guard !signalled, process.isRunning else { return }
                signalled = true
                process.terminate()
            }
        }
    }

    private let name: String
    private let arguments: [String]
    private let timeout: TimeInterval
    private var worker: Worker?
    private var input: FileHandle?
    private var output: FileHandle?

    init(script: String, arguments: [String] = [], timeout: TimeInterval) {
        self.name = script
        self.arguments = arguments
        self.timeout = timeout
    }

    deinit { disconnect() }

    private func connect() throws -> Worker {
        if let worker, worker.isRunning { return worker }
        disconnect()
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let resources = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Kristal")
        let bundled = executable.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/\(name).py")
        let script = Bundle.main.url(forResource: name, withExtension: "py", subdirectory: "Kristal")
            ?? (FileManager.default.fileExists(atPath: bundled.path) ? bundled : resources.appendingPathComponent("\(name).py"))
        let runtime = WorkerRuntime.python(for: script)
        guard FileManager.default.isExecutableFile(atPath: runtime.path),
              FileManager.default.isReadableFile(atPath: script.path) else {
            throw LocalFailure(String(localized: "找不到 Kristal 本机原件组件，请重新安装 PersonOS。"))
        }
        let p = Process(), request = Pipe(), reply = Pipe()
        p.executableURL = runtime
        p.arguments = ["-IB", script.path] + arguments
        p.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        if name == "original_search" { p.environment?["PERSONOS_MEDIA"] = Library.media.path }
        p.currentDirectoryURL = script.deletingLastPathComponent()
        p.standardInput = request
        p.standardOutput = reply
        p.standardError = FileHandle.nullDevice
        try p.run()
        let connection = Worker(p)
        worker = connection
        input = request.fileHandleForWriting
        _ = fcntl(request.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output = reply.fileHandleForReading
        return connection
    }

    func disconnect() {
        try? input?.close()
        try? output?.close()
        worker?.terminate()
        input = nil
        output = nil
        worker = nil
    }

    /// Only interactive reads opt into interruptible I/O. The same queue owns
    /// the descriptors from write through disconnect, even during cancellation.
    private struct InterruptibleIO {
        let deadline: ContinuousClock.Instant
        let checkCancellation: () throws -> Void

        func wait(_ fd: Int32, for event: Int32) throws {
            var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
            while true {
                try checkCancellation()
                guard ContinuousClock.now < deadline else { throw ArchiveHealth.Fault.timeout }
                let result = poll(&descriptor, 1, 100)
                if result > 0 {
                    guard ContinuousClock.now < deadline else { throw ArchiveHealth.Fault.timeout }
                    return // Let read/write report EOF or a broken pipe.
                }
                if result < 0 && errno != EINTR { throw ArchiveHealth.Fault.closed }
            }
        }

        // A large allowed-ID list can fill the pipe before Python starts reading.
        func write(_ body: Data, to fd: Int32) throws {
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw ArchiveHealth.Fault.writePipe
            }
            defer { _ = fcntl(fd, F_SETFL, flags) }
            try body.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count {
                    try wait(fd, for: POLLOUT)
                    let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                    if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    guard count > 0 else { throw ArchiveHealth.Fault.writePipe }
                    offset += count
                }
            }
        }
    }

    func send<Request: Encodable, Reply: Decodable>(
        _ request: Request, as: Reply.Type, connected: (Worker) -> Void = { _ in },
        checkCancellation: (() throws -> Void)? = nil, shouldSend: () -> Bool = { true }
    ) throws -> Response<Reply> {
        guard shouldSend() else { throw CancellationError() }
        var body = try JSONEncoder().encode(request)
        body.append(10)
        let connection: Worker
        do { connection = try connect() }
        catch { throw ArchiveHealth.Fault.launch }
        connected(connection)
        guard shouldSend() else { throw CancellationError() }
        let io = checkCancellation.map {
            InterruptibleIO(deadline: .now + .seconds(timeout), checkCancellation: $0)
        }
        let deadline = io == nil ? WorkerDeadline(process: connection.process, seconds: timeout) : nil
        defer { deadline?.finish() }
        var reply = Data()
        do {
            guard let input, let output else { throw LocalFailure(String(localized: "原件库未就绪")) }
            if let io {
                try io.write(body, to: input.fileDescriptor)
            } else {
                do { try input.write(contentsOf: body) }
                catch { throw ArchiveHealth.Fault.writePipe }
            }
            // FileHandle.read(upToCount:) can wait for a full buffer on Darwin pipes.
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            while reply.last != 10 {
                try io?.wait(output.fileDescriptor, for: POLLIN)
                let count = bytes.withUnsafeMutableBytes { Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    throw ArchiveHealth.Fault.closed
                }
                reply.append(contentsOf: bytes.prefix(count))
            }
            deadline?.finish()
            do { return try JSONDecoder().decode(Response<Reply>.self, from: reply) }
            catch { throw ArchiveHealth.Fault.invalidReply }
        } catch {
            let timedOut = deadline?.finish() == true
            disconnect()
            if timedOut { throw ArchiveHealth.Fault.timeout }
            throw error
        }
    }
}
