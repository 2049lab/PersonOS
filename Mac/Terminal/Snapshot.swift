import CryptoKit
import Darwin
import Foundation
import SQLite3

/// The terminal only needs the node's public bookkeeping. Opening the vault,
/// inspecting the outbox or connecting to a peer is never part of a refresh.
struct DashboardSnapshot: Equatable {
    var mode = "unpaired"
    var enabled = false
    var loaded = false
    var running = false
    var lastExit: Int?
    var host = ""
    var interval = 0
    var devices = 0
    var accepted = 0
    var originals = 0
    var lastReceipt: Date?
    var hourly: [Int] = []
    var delivered = 0
    var pending = 0
    var sentBytes: Int?
    var failures = 0
    var lastPass: Date?
    var connected: Bool?
    var more = false
    var sources: [Source] = []
    typealias Peer = NodePeerInfo
    typealias Record = NodeScanRecord
    var peers: [Peer] = []
    var records: [Record] = []
    var displayName = ""
    var connections: [String] = []
    var issue = ""

    struct Source: Equatable {
        var id: String
        var eligible = 0
        var staged = 0
        var skipped = 0
        var rejected = 0
        var transfer: Transfer?
        var enabled = true
        var discovered = true
        var history = true
        var isFolder = false
        var isConnection = false
        var path = ""
        var exclusions: [String] = []
    }

    private struct Role: Decodable {
        var mode: String
        var devices: Int
    }

    struct Transfer: Decodable, Equatable {
        var sent: Int
        var pending: Int?
        var more: Bool
    }

    private struct Report: Decodable {
        struct Counts: Decodable {
            var eligible, staged, skipped, rejected: Int
        }
        var lastPass: Date?
        var connected: Bool?
        var delivered, pending, failures: Int
        var sentBytes: Int?
        var sources: [String: Counts]
        var folders: [String: Counts]?
        var transfers: [String: Transfer]?
        var hostHash: String?
    }

    static func load(refreshJob: Bool = false) -> Self {
        let override = ProcessInfo.processInfo.environment["PERSONOS_HOME"]
        let home = override.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        let support = override == nil ? home.appendingPathComponent("Library/Application Support/PersonOS") : home
        let folder = support.appendingPathComponent("Node")
        let roleFile = folder.appendingPathComponent("role.json")
        var result = Self()
        let agentHome = override == nil ? home : home.appendingPathComponent("fixture")
        let fm = FileManager.default
        let paths = ["codex": [".codex/sessions", ".codex/archived_sessions"], "claude": [".claude/projects"],
                     "dsh": [".dsh/sessions"], "hermes": [".hermes/state.db"], "openclaw": [".openclaw/agents"],
                     "opencode": [".local/share/opencode/opencode.db"], "gemini": [".gemini/tmp"],
                     "kimi": [".kimi/sessions", ".kimi-code/sessions"]]
        result.sources = NodeSettings.agentsInOrder.map { id in
            let found = (paths[id] ?? []).contains { fm.fileExists(atPath: agentHome.appendingPathComponent($0).path) }
            return Source(id: id, enabled: false, discovered: found)
        }
        result.connections = ["Hi", "REDoc", "WeChat"].filter { name in
            fm.fileExists(atPath: support.appendingPathComponent(name + "/connected").path)
        }
        guard !isSymlink(folder) else {
            result.issue = "Cannot read pairing status."
            return result
        }
        guard FileManager.default.fileExists(atPath: roleFile.path) else { return result }
        guard let data = read(roleFile),
              let role = try? JSONDecoder().decode(Role.self, from: data),
              ["node", "inbox", "unpaired"].contains(role.mode), valid(role.devices) else {
            result.issue = "Cannot read pairing status."
            return result
        }
        guard role.mode != "unpaired" else { return result }
        result.mode = role.mode
        result.devices = role.devices
        if override == nil {
            let plist = home.appendingPathComponent("Library/LaunchAgents/com.personos.node.plist")
            result.enabled = FileManager.default.fileExists(atPath: plist.path)
            let job = Job.current(enabled: result.enabled, force: refreshJob)
            result.loaded = job.loaded
            result.running = job.running
            result.lastExit = job.lastExit
        }
        if role.mode == "node" {
            let settings = override == nil ? home.appendingPathComponent(".config/personos/node.json")
                                           : folder.appendingPathComponent("node.json")
            result.readNode(settings: settings, status: folder.appendingPathComponent("status.json"))
            if let data = read(folder.appendingPathComponent("activity.json")),
               let records = try? JSONDecoder().decode([Record].self, from: data),
               records.count <= Record.limit, records.allSatisfy({ record in
                   (0...253402300799).contains(record.date.timeIntervalSince1970)
                   && [record.delivered, record.pending, record.failures, record.staged].allSatisfy(Self.valid)
               }) { result.records = records }
        } else {
            result.sources = []
            if let data = read(folder.appendingPathComponent("devices.json")),
               let peers = try? JSONDecoder().decode([Peer].self, from: data), peers.count == role.devices,
               peers.count <= 12, peers.allSatisfy({ UUID(uuidString: $0.id) != nil && NodeSettings.printable($0.name, limit: 256) }) {
                result.peers = peers
            }
            // /var is itself a symlink on macOS. Resolve the chosen home only,
            // leaving the SQLite file and its sidecars subject to NOFOLLOW.
            guard let path = realpath(support.path, nil) else {
                result.issue = "Inbox statistics unavailable."
                return result
            }
            defer { free(path) }
            let folder = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            result.readInbox(folder.appendingPathComponent("PersonOS.sqlite3"))
        }
        return result
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private static func read(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= NodeSettings.maxBytes,
              let bytes = try? file.read(upToCount: NodeSettings.maxBytes + 1), bytes.count <= NodeSettings.maxBytes else { return nil }
        return bytes
    }

    private static func valid(_ count: Int) -> Bool { (0...Int(Int32.max)).contains(count) }

    /// Only display the host forms accepted by StudioWire. Never echo malformed
    /// settings or source names into the terminal.
    private static func validHost(_ host: String) -> Bool {
        guard host.utf8.count <= 253 else { return false }
        if host == "127.0.0.1" || host.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9-]{0,62}\.local/#) != nil { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if host.lowercased().hasSuffix(".ts.net") {
            return labels.count >= 4 && labels.allSatisfy {
                $0.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9-]{0,62}/#) != nil && !$0.hasSuffix("-")
            }
        }
        let octets = labels.compactMap { UInt8($0) }
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168) || (octets[0] == 100 && (64...127).contains(octets[1]))
    }

    private mutating func readNode(settings: URL, status: URL) {
        guard let data = Self.read(settings), let config = NodeSettings.decode(data), Self.validHost(config.host) else {
            issue = "Check host, sources and interval in node.json."
            return
        }
        host = config.host
        interval = config.minutes
        displayName = config.displayName ?? ""
        for i in sources.indices {
            let id = sources[i].id
            sources[i].enabled = config.sources.contains(id)
            sources[i].history = config.history?[id] != .new
        }
        for name in ["Hi", "REDoc", "WeChat"] {
            let id = name.lowercased()
            let enabled = config.connections?.contains(id) == true
            if enabled || connections.contains(name) {
                sources.append(Source(id: id, enabled: enabled, discovered: connections.contains(name), isConnection: true))
            }
        }
        for folder in config.folders ?? [] {
            sources.append(Source(id: folder.id.uuidString, enabled: folder.enabled,
                                  discovered: FileManager.default.fileExists(atPath: folder.path),
                                  isFolder: true, path: folder.path, exclusions: folder.exclude))
        }
        if let scope = config.clips {
            sources.append(Source(id: "clips", history: scope == .all))
        }
        guard FileManager.default.fileExists(atPath: status.path) else { return }
        guard let bytes = Self.read(status), let report = try? JSONDecoder().decode(Report.self, from: bytes),
              [report.delivered, report.pending, report.failures].allSatisfy(Self.valid),
              (report.transfers ?? [:]).values.allSatisfy({ Self.valid($0.sent) && Self.valid($0.pending ?? 0) }),
              (Array(report.sources.values) + Array((report.folders ?? [:]).values)).allSatisfy({ [$0.eligible, $0.staged, $0.skipped, $0.rejected].allSatisfy(Self.valid) }),
              (0...253402300799).contains(report.lastPass?.timeIntervalSince1970 ?? 0) else {
            issue = "Cannot read the last capture report."
            return
        }
        if let expected = report.hostHash {
            let hash = SHA256.hash(data: Data(config.host.utf8)).map { String(format: "%02x", $0) }.joined()
            guard expected == hash else { return }
        }
        more = report.transfers?.values.contains(where: \.more) == true
        delivered = report.delivered
        sentBytes = report.sentBytes.flatMap { Self.valid($0) ? $0 : nil }
        pending = report.pending
        failures = report.failures
        lastPass = report.lastPass
        connected = report.connected
        for index in sources.indices {
            let id = sources[index].id
            guard let c = sources[index].isFolder ? report.folders?[id] : report.sources[id] else { continue }
            sources[index].eligible = c.eligible
            sources[index].staged = c.staged
            sources[index].skipped = c.skipped
            sources[index].rejected = c.rejected
            sources[index].transfer = report.transfers?[id]
        }
    }
}

private extension DashboardSnapshot {
    struct Job {
        var loaded = false
        var running = false
        var lastExit: Int?

        private static let lock = NSLock()
        private static var recent: (enabled: Bool, time: TimeInterval, job: Job)?

        static func current(enabled: Bool, force: Bool) -> Self {
            lock.lock()
            defer { lock.unlock() }
            let now = ProcessInfo.processInfo.systemUptime
            if !force, let recent, recent.enabled == enabled, now - recent.time < 3 { return recent.job }
            let job = inspect()
            recent = (enabled, now, job)
            return job
        }

        private static func inspect() -> Self {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["print", "gui/\(getuid())/com.personos.node"]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            do {
                try process.run()
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: timeout)
                defer { timeout.cancel() }
                let bytes = try pipe.fileHandleForReading.readToEnd() ?? Data()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return Job() }
                return parse(bytes)
            } catch { return Job() }
        }

        static func parse(_ bytes: Data) -> Self {
            var job = Job(loaded: true)
            let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n")
            // The main state precedes any nested resources in launchctl print.
            let fields = lines.lazy.map { $0.drop(while: { $0.isWhitespace }) }
            job.running = fields.first { $0.hasPrefix("state = ") } == "state = running"
            let prefix = "last exit code = "
            if let exit = fields.first(where: { $0.hasPrefix(prefix) }) {
                job.lastExit = Int(exit.dropFirst(prefix.count))
            }
            return job
        }
    }
}

private extension DashboardSnapshot {
    mutating func readInbox(_ file: URL) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let totals = try Inbox.current(file)
            accepted = totals.accepted
            originals = totals.originals
            hourly = totals.hourly
            lastReceipt = totals.lastReceipt
        } catch { issue = "Inbox statistics unavailable." }
    }

    struct Inbox {
        var accepted = 0
        var originals = 0
        var hourly: [Int] = []
        var lastReceipt: Date?

        private enum Failure: Error { case unavailable }

        /// SQLite can append to or reuse the WAL without touching the main file.
        private struct Stamp: Equatable {
            let inode: ino_t
            let size: off_t
            let seconds, nanos: Int

            init?(_ path: String) throws {
                var info = stat()
                guard lstat(path, &info) == 0 else {
                    if errno == ENOENT { return nil }
                    throw Failure.unavailable
                }
                guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.unavailable }
                inode = info.st_ino
                size = info.st_size
                seconds = info.st_mtimespec.tv_sec
                nanos = info.st_mtimespec.tv_nsec
            }
        }

        private static let lock = NSLock()
        private static var recent: (file: URL, db: Stamp, wal: Stamp?, hour: Date, totals: Inbox)?

        static func current(_ file: URL) throws -> Self {
            lock.lock()
            defer { lock.unlock() }
            let now = Date()
            guard let hour = Calendar.current.dateInterval(of: .hour, for: now)?.start,
                  let main = try Stamp(file.path) else { throw Failure.unavailable }
            let wal = try Stamp(file.path + "-wal")
            if let recent, recent.file == file, recent.db == main, recent.wal == wal, recent.hour == hour {
                return recent.totals
            }

            // A read-only SQLite connection may still create -wal or -shm.
            // Only join an existing, live WAL when it contains updates.
            let live = (wal?.size ?? 0) > 0
            if live, try Stamp(file.path + "-shm") == nil { throw Failure.unavailable }
            var db: OpaquePointer?
            let path = live ? file.path : file.absoluteString + "?immutable=1"
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                  let db else { throw Failure.unavailable }
            sqlite3_busy_timeout(db, 50)

            func query(_ sql: String, _ row: (OpaquePointer) -> Void) throws {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Failure.unavailable }
                defer { sqlite3_finalize(stmt) }
                while true {
                    switch sqlite3_step(stmt) {
                    case SQLITE_ROW: row(stmt)
                    case SQLITE_DONE: return
                    default: throw Failure.unavailable
                    }
                }
            }

            var totals = Inbox()
            var origins = false, audit = false
            try query("BEGIN") { _ in }
            try query("""
                SELECT name='studio_origins', name='audit' FROM sqlite_master
                WHERE type='table' AND name IN ('studio_origins','audit')
                """) { row in
                if sqlite3_column_int(row, 0) != 0 { origins = true }
                if sqlite3_column_int(row, 1) != 0 { audit = true }
            }
            if origins {
                // A source hash identifies a conversation across devices. A fork
                // creates another item for the same source. Neither ID leaves SQL.
                try query("SELECT COUNT(DISTINCT item), COUNT(DISTINCT source) FROM studio_origins") { row in
                    totals.accepted = Int(sqlite3_column_int64(row, 0))
                    totals.originals = Int(sqlite3_column_int64(row, 1))
                }
            }
            if audit {
                let received = "channel='access' AND action LIKE 'Mac 同步 · %' AND stamp <= \(now.timeIntervalSince1970)"
                let start = Int(hour.timeIntervalSince1970) - 23 * 3600
                totals.hourly = Array(repeating: 0, count: 24)
                try query("""
                    SELECT CAST((stamp - \(start)) / 3600 AS INTEGER), COUNT(*)
                    FROM audit WHERE stamp >= \(start) AND \(received)
                    GROUP BY 1
                    """) { row in
                    let bucket = Int(sqlite3_column_int(row, 0))
                    if totals.hourly.indices.contains(bucket) {
                        totals.hourly[bucket] = Int(sqlite3_column_int64(row, 1))
                    }
                }
                try query("SELECT MAX(stamp) FROM audit WHERE \(received)") { row in
                    let stamp = sqlite3_column_double(row, 0)
                    if (1...253402300799).contains(stamp) { totals.lastReceipt = Date(timeIntervalSince1970: stamp) }
                }
            }
            recent = (file, main, wal, hour, totals)
            return totals
        }
    }
}
