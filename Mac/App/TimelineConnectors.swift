import Darwin
import Foundation
import os

/// A time index for active, account-bound libraries. No private text is cached here.
/// The owner discards displayed results when locked, disconnected or refreshed.
enum TimelineConnectors {
    // Historical libraries keep their directory names. Display only sources with authorized rows.
    static let labels = WorkerSource.allCases.filter(\.isChat).map(\.timelineLabel)
        + ["Sayver"] + WorkerSource.allCases.filter { !$0.isChat }.map(\.timelineLabel)

    struct Point: Decodable, Sendable {
        let source: String
        let at: Double
        var count: Int = 1
    }

    struct Entry: Identifiable, Decodable, Sendable {
        let id: String
        let source: String
        let date: Date
        let title: String
        let body: String
    }

    static func points() async throws -> [Point] {
        try await read([])
    }

    static func entries(on day: Date, source: String) async throws -> [Entry] {
        guard let range = MemoryLens.calendar.dateInterval(of: .day, for: day),
              labels.contains(source) else { return [] }
        return try await read([source, String(range.start.timeIntervalSince1970), String(range.end.timeIntervalSince1970)])
    }

    /// Cheap invalidation signal only. The worker verifies the account and grants
    /// on every read, even when the database was replaced within the same second.
    static func revision() -> String {
        var stamps = [String]()
        func note(_ path: String) {
            var info = stat()
            if lstat(path, &info) == 0 {
                let time = info.st_mtimespec
                stamps.append("\(info.st_ino)/\(info.st_size)/\(time.tv_sec)/\(time.tv_nsec)")
            } else { stamps.append("-") }
        }
        func database(_ path: String) {
            note(path)
            note(path + "-wal")
            note(path + "-journal")
        }
        let support = Library.support.resolvingSymlinksInPath()
        for source in WorkerSource.allCases.map(\.rawValue) + ["Sayver"] {
            let root = support.appendingPathComponent(source)
            for name in ["connected", "enabled", "summary.json"] { note(root.appendingPathComponent(name).path) }
            guard root.resolvingSymlinksInPath().path == root.path,
                  let folders = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { continue }
            for name in folders.sorted() where name.wholeMatch(of: #/[0-9a-f]{64}/#) != nil {
                let path = root.appendingPathComponent(name)
                guard path.resolvingSymlinksInPath().path == path.path else { continue }
                database(path.path + "/progress.sqlite3")
                database(path.path + "/Kristal/kristal.db")
            }
        }
        let sync = support.appendingPathComponent("SayverSync").path
        database(sync + "/progress.sqlite3")
        note(sync + "/status.json")
        return Library.hash(stamps.joined(separator: "|"))
    }

    private static let queue = DispatchQueue(label: "com.personos.local.timeline-connectors", qos: .userInitiated)

    private static func read<T: Decodable & Sendable>(_ arguments: [String]) async throws -> T {
        try Task.checkCancellation()
        let job = Process()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result: T = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result { try run(job, cancelled: cancelled, arguments: arguments) })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if job.isRunning { job.terminate() }
        }
        try Task.checkCancellation()
        return result
    }

    private static func run<T: Decodable>(_ job: Process, cancelled: OSAllocatedUnfairLock<Bool>,
                                          arguments: [String]) throws -> T {
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let fixture = binary.appendingPathComponent("Resources/Kristal/timeline_connectors.py")
        let script = Bundle.main.url(forResource: "timeline_connectors", withExtension: "py", subdirectory: "Kristal")
            ?? (FileManager.default.isReadableFile(atPath: fixture.path) ? fixture :
                binary.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/timeline_connectors.py"))
        let output = Pipe()
        job.executableURL = WorkerRuntime.python(for: script)
        job.arguments = ["-IB", script.path, Library.support.path] + arguments
        job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        job.currentDirectoryURL = script.deletingLastPathComponent()
        job.standardInput = FileHandle.nullDevice
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        try job.run()
        let timeout = DispatchWorkItem { if job.isRunning { job.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer {
            timeout.cancel()
            try? output.fileHandleForReading.close()
            if job.isRunning { job.terminate() }
        }
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard data.count + chunk.count <= 64 * 1024 * 1024 else { throw LocalFailure(String(localized: "当日连接器资料过多。")) }
            data.append(chunk)
        }
        job.waitUntilExit()
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        guard job.terminationStatus == 0 else { throw LocalFailure(String(localized: "连接器资料发生变化，请重新读取。")) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(T.self, from: data)
    }
}
