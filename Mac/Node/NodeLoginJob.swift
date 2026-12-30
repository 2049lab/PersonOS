import CryptoKit
import Foundation

/// The on-disk plist and launchd's in-memory job must agree before either can be replaced.
/// Never infer ownership from the label alone, or run a command taken from an old plist.
struct NodeLoginJob {
    struct Result {
        let code: Int32
        var output = ""
    }

    struct Snapshot: Equatable {
        var data: Data?
        var binary: String?
        var command: String?
        var interval: Int?
        var build: String?
        var loaded = false
        var running = false

        // Confirmation applies only to the job that was shown to the user.
        func revision(mode: String) -> String {
            var input = Data("\(mode)/\(loaded)/".utf8)
            input.append(data ?? Data())
            return Data(SHA256.hash(data: input)).base64EncodedString()
        }
    }

    let file: URL
    let binary: String
    let build: String?
    let run: ([String]) throws -> Result
    let wait: (TimeInterval) -> Void
    let idle: () throws -> Bool
    let trusted: (String) -> Bool

    private var domain: String { "gui/\(getuid())" }
    private var service: String { domain + "/" + NodeMain.label }
    private var changed: LinkFailure { LinkFailure("登录项已变化或属于其他安装。请刷新后确认，未覆盖其他安装。") }

    private func read() throws -> Data? {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o022 == 0, (1...65536).contains(info.st_size),
              let data = try handle.read(upToCount: 65537), data.count == info.st_size else { throw changed }
        return data
    }

    private func registered() throws -> String? {
        let result = try run(["print", service])
        // ESRCH from a missing service is reported as launchd's "service not found" (113).
        if result.code == 113 { return nil }
        guard result.code == 0 else { throw LinkFailure("无法确认登录项状态，请在登录这台 Mac 后重试。") }
        return result.output
    }

    func snapshot() throws -> Snapshot {
        let registration = try registered()
        guard let data = try read() else {
            guard registration == nil else { throw changed }
            return Snapshot()
        }
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String], args.count == 2, args[0].hasPrefix("/"),
              URL(fileURLWithPath: args[0]).lastPathComponent == "personos-node",
              ["sync", "serve"].contains(args[1]) else { throw changed }
        let interval = plist["StartInterval"] as? Int
        let version = (plist["EnvironmentVariables"] as? [String: String])?["PERSONOS_NODE_BUILD"]
        let host = args[1] == "serve"
        guard host || (300...86400).contains(interval ?? 0) && (interval ?? 0) % 60 == 0 else { throw changed }
        var expected = definition(args[0], host: host, interval: interval ?? 0, version: version)
        // Standalone inboxes originally requested background I/O for all interactive reads.
        if host, plist["ProcessType"] as? String == "Background" { expected["ProcessType"] = "Background" }
        guard (plist as NSDictionary).isEqual(to: expected) else { throw changed }
        var state = Snapshot(data: data, binary: args[0], command: args[1], interval: interval, build: version)
        if let registration {
            let lines = registration.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            guard lines.first(where: { $0.hasPrefix("path = ") }) == "path = " + file.path,
                  lines.first(where: { $0.hasPrefix("program = ") }) == "program = " + args[0],
                  let index = lines.firstIndex(of: "arguments = {"),
                  lines.dropFirst(index + 1).prefix(3).elementsEqual(args + ["}"]) else { throw changed }
            state.loaded = true
            state.running = lines.first(where: { $0.hasPrefix("state = ") }) == "state = running"
        }
        return state
    }

    private func definition(_ path: String, host: Bool, interval: Int, version: String?) -> [String: Any] {
        var plist: [String: Any] = [
            "Label": NodeMain.label, "ProgramArguments": [path, host ? "serve" : "sync"],
            "RunAtLoad": true, "ThrottleInterval": 30,
        ]
        if host { plist["KeepAlive"] = true }
        else {
            plist["ProcessType"] = "Background"
            plist["StartInterval"] = interval
        }
        if let version { plist["EnvironmentVariables"] = ["PERSONOS_NODE_BUILD": version] }
        return plist
    }

    private func unload(_ previous: Snapshot) throws {
        guard previous.loaded else { return }
        guard try run(["bootout", service]).code == 0 else { throw LinkFailure("无法暂停原登录项，已保留原设置。") }
    }

    private func bootstrap() throws {
        // A successful print just after bootout may still refer to the departing job.
        for delay in [0.0, 0.1, 0.2, 0.4, 0.8, 1.2] {
            if delay > 0 { wait(delay) }
            let result = try run(["bootstrap", domain, file.path])
            if result.code == 0 { return }
            if result.code != EIO { break }
        }
        throw LinkFailure("无法启动，请在系统设置中允许 PersonOS 在后台运行。")
    }

    /// Require a separate explicit adoption for a recognized standalone worker or relocated app.
    /// Preflight credentials before stopping the previous worker. Keep its exact schedule on adoption.
    func start(host: Bool, minutes: Int, adopting: Bool = false, expected: Snapshot? = nil,
               preflight: () throws -> Void = {}) throws {
        let old = try snapshot()
        let foreign = old.binary != nil && old.binary != binary
        guard expected == nil || expected == old, adopting == foreign,
              !adopting || (expected != nil && build != nil && trusted(old.binary!)),
              old.command == nil || old.command == (host ? "serve" : "sync"),
              host || (5...1440).contains(minutes) else { throw changed }
        let interval = adopting ? old.interval ?? 0 : minutes * 60
        let data = try PropertyListSerialization.data(fromPropertyList: definition(binary, host: host,
            interval: interval, version: build), format: .xml, options: 0)
        try preflight()
        guard try snapshot() == old else { throw changed }
        if old.data == data && old.loaded { return }
        if old.running && !host { throw LinkFailure("正在发送，请在本轮同步完成后重试。") }
        try unload(old)
        var wrote = false
        do {
            // An unscheduled manual pass can still hold the same queue lock.
            guard try idle() else { throw LinkFailure("后台任务仍在运行，请稍后重试。") }
            guard try read() == old.data else { throw changed }
            if old.data != data {
                try data.write(to: file, options: old.data == nil ? .withoutOverwriting : .atomic)
                wrote = true
            }
            try bootstrap()
        } catch {
            do {
                guard try read() == (wrote ? data : old.data) else { throw changed }
                if wrote {
                    if let original = old.data { try original.write(to: file, options: .atomic) }
                    else { try FileManager.default.removeItem(at: file) }
                }
                if old.loaded { try bootstrap() }
            } catch {
                throw LinkFailure("无法自动恢复原登录项。请检查系统后台权限并刷新后重试，配对和队列仍保留。")
            }
            throw error
        }
    }

    func stop(expected: Snapshot? = nil) throws {
        let old = try snapshot()
        guard expected == nil || old == expected else { throw changed }
        guard old.data != nil else { return }
        guard old.binary == binary else { throw changed }
        try unload(old)
        guard try read() == old.data else { throw changed }
        do { try FileManager.default.removeItem(at: file) }
        catch {
            if old.loaded { try bootstrap() }
            throw error
        }
    }

    func pauseInbox() throws -> Snapshot? {
        let old = try snapshot()
        guard old.data != nil else { return nil }
        guard old.binary == binary, old.command == "serve" else { throw changed }
        try unload(old)
        return old.loaded ? old : nil
    }

    func resumeInbox(_ old: Snapshot) throws {
        guard old.loaded, old.binary == binary, old.command == "serve", try read() == old.data else { throw changed }
        try bootstrap()
    }
}
