import Foundation
import Darwin

/// Diagnostic events are constructed from a fixed vocabulary. Never persist worker output,
/// request values, paths, exception messages, document IDs, credentials or stack traces.
enum ArchiveHealth {
    enum Operation: String, Codable {
        case page, dialogue, save, remove, startup, other

        init(_ op: String) {
            switch op {
            case "page": self = .page
            case "dialogue": self = .dialogue
            case "remove": self = .remove
            case "put", "migrate": self = .save
            default: self = .other
            }
        }
        var readOnly: Bool { self == .page || self == .dialogue }
    }
    enum Fault: String, Codable, Error {
        case timeout, closed, writePipe, invalidReply, launch, unexpectedQuit
    }
    enum Result: String, Codable { case retrying, recovered, failed, unconfirmed, reopened }
    struct Event: Codable {
        let minute: Int
        let operation: Operation
        let fault: Fault
        let result: Result
    }

    private static let lock = NSLock()
    private static let limit = 20
    private static var url: URL { Library.support.appendingPathComponent("ArchiveHealth.json") }
    private static var minute: Int { Int(Date().timeIntervalSince1970 / 60) }

    private static func recent() -> [Event] {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size < 16_384,
              let data = try? Data(contentsOf: url),
              let logs = try? JSONDecoder().decode([Event].self, from: data) else { return [] }
        let now = minute
        return logs.suffix(limit).filter { $0.minute <= now && now - 7 * 24 * 60 < $0.minute }
    }

    static func record(_ operation: Operation, _ fault: Fault, _ result: Result) {
        // The browser and Node must not race the desktop's diagnostics or create logs of their own.
        guard Bundle.main.bundleIdentifier == "com.personos.local" ||
                ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { return }
        lock.lock()
        defer { lock.unlock() }
        let event = Event(minute: minute, operation: operation, fault: fault, result: result)
        let rows = (recent() + [event]).suffix(limit)
        guard let data = try? JSONEncoder().encode(Array(rows)) else { return }
        // Recording a failure must not fail another request. Atomic replacement never follows a file link.
        let temporary = Library.support.appendingPathComponent(".diagnostic-" + UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlink(temporary.path) }
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            _ = rename(temporary.path, url.path)
        } catch { return }
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        _ = unlink(url.path)
    }

    static func report() -> String {
        lock.lock()
        defer { lock.unlock() }
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap(UInt.init)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let header = "PersonOS build \(build.map(String.init) ?? "local") / macOS \(version.majorVersion).\(version.minorVersion)"
        let lines = recent().map { event in
            let time = Date(timeIntervalSince1970: Double(event.minute) * 60).ISO8601Format()
            return "\(time)  \(event.operation.rawValue)  \(event.fault.rawValue)  \(event.result.rawValue)"
        }
        return ([header] + lines).joined(separator: "\n")
    }
}

struct ArchiveUnavailable: LocalizedError {
    let fault: ArchiveHealth.Fault
    let readOnly: Bool
    var errorDescription: String? {
        if !readOnly { return String(localized: "未收到原件库的确认。请刷新并核对结果，再决定是否重试。") }
        switch fault {
        case .timeout: return String(localized: "原件库响应超时。请稍后重新载入。")
        case .invalidReply: return String(localized: "原件库返回的数据不完整。请重新载入。")
        case .launch: return String(localized: "无法启动原件库。请检查应用是否完整。")
        default: return String(localized: "暂时无法连接原件库。请重新载入。")
        }
    }
}

/// The call and the timeout share one completion gate. A late timer from a
/// completed request must never terminate a worker already serving its next request.
final class WorkerDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var expired = false
    private var timer: DispatchWorkItem?

    init(process: Process, seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !self.finished, process.isRunning else { return }
            self.expired = true
            process.terminate()
        }
        timer = item
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
    }

    @discardableResult func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        timer?.cancel()
        timer = nil
        return expired
    }
}

/// An unclean shutdown may also be a force quit or loss of power. No crash is inferred.
enum WorkspaceRun {
    private static let key = "PersonOSWorkspaceRunning"
    static func begin(_ defaults: UserDefaults = .standard) -> Bool {
        let previous = defaults.bool(forKey: key)
        defaults.set(true, forKey: key)
        return previous
    }
    static func end(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
