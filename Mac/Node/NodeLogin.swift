import Foundation
import Security

/// Let launchd schedule short-lived scans. The receiver alone needs a resident process.
enum NodeLogin {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    static let file = folder.appendingPathComponent(NodeMain.label + ".plist")
    static var enabled: Bool { !isolated && FileManager.default.fileExists(atPath: file.path) }
    static var isolated: Bool { ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil }

    private static func run(_ arguments: [String]) throws -> NodeLoginJob.Result {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
        defer { timeout.cancel() }
        let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return .init(code: process.terminationStatus, output: String(decoding: bytes, as: UTF8.self))
    }

    private static func idle() throws -> Bool {
        let lock = NodeMain.root.appendingPathComponent("service.lock")
        let fd = open(lock.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 { return errno == ENOENT }
        defer { close(fd) }
        for _ in 0..<30 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
            guard errno == EWOULDBLOCK else { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    /// Only a recognized signed Node can be restored after an unsuccessful handoff.
    private static func trusted(_ path: String) -> Bool {
        var code: SecStaticCode?, requirement: SecRequirement?
        let url = URL(fileURLWithPath: path)
        guard url.resolvingSymlinksInPath().path == path, FileManager.default.isExecutableFile(atPath: path),
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("identifier \"com.personos.node\"" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func job(intervalChange: Bool = false) throws -> NodeLoginJob {
        guard !isolated else { throw LinkFailure("Login items are unavailable in an isolated library.") }
        // 'every' already owns service.lock. launchd will run the next scan on the new interval.
        return NodeLoginJob(file: file, binary: NodeInstallation.executable.path, build: NodeInstallation.build,
                            run: run, wait: Thread.sleep(forTimeInterval:), idle: intervalChange ? { true } : idle,
                            trusted: trusted)
    }

    /// Serialize a whole login-item transaction separately from the data-plane lock held by serve.
    static func lock() throws -> FileHandle {
        let fd = open(NodeMain.root.appendingPathComponent("login.lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw LinkFailure("Cannot open the login item lock.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw LinkFailure("登录项正在更改，请稍后重试。") }
        return handle
    }

    static func update(_ value: String) throws {
        let lock = try lock()
        defer { try? lock.close() }
        let original = try NodeSettings.read()
        var next = original
        next.interval = value
        try next.save()
        if enabled {
            do { try job(intervalChange: true).start(host: false, minutes: next.minutes) }
            catch {
                try original.save()
                throw error
            }
        }
        print("  PersonOS   /   Every \(next.minutes) minutes")
    }

    static func start(host: Bool) throws {
        let lock = try lock()
        defer { try? lock.close() }
        let item = try job()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let minutes = host ? 0 : try NodeSettings.read().minutes
        try item.start(host: host, minutes: minutes)
        print("  PersonOS   /   " + (host ? "Inbox enabled · Tailscale only" : "Capture enabled · every \(minutes) min"))
    }

    static func stop() throws {
        guard !isolated else { return }
        let lock = try lock()
        defer { try? lock.close() }
        try job().stop()
        print("  PersonOS   /   Stopped")
    }
}
