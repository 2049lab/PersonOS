import Darwin
import Foundation

/// Desktop builds do not link the Node executable. Decode only its public
/// bookkeeping. In particular, never inspect an approval, vault or folder path.
struct SyncNodeSnapshot: Sendable {
    private struct Role: Decodable { let mode: String; let devices: Int }

    struct Settings: Decodable, Sendable {
        struct Folder: Decodable, Sendable { let id: UUID; let enabled: Bool }
        let host, interval: String
        let sources: [String]
        let connections: [String]?
        let folders: [Folder]?
        let clips: String?

        var minutes: Int? {
            guard let unit = interval.last, unit == "m" || unit == "h",
                  let n = Int(interval.dropLast()), (1...1440).contains(n) else { return nil }
            let value = n * (unit == "m" ? 1 : 60)
            return (5...1440).contains(value) ? value : nil
        }

        var selected: [String] {
            sources + (connections ?? []) + (folders ?? []).filter(\.enabled).map { $0.id.uuidString }
                + (clips == nil ? [] : ["clips"])
        }

        var valid: Bool {
            PersonalHostWire.accepts(host) && (folders ?? []).count <= 32
                && Set(selected).count == selected.count
                && sources.allSatisfy { LocalAgent(rawValue: $0) != nil }
                && (connections ?? []).allSatisfy { WorkerSource.labels[$0] != nil }
                && (clips == nil || clips == "new" || clips == "all")
        }
    }

    struct Report: Decodable, Sendable {
        struct Counts: Decodable, Sendable {
            let rejected: Int
            let staged, eligible, skipped, pending, delivered: Int?
        }
        struct Clips: Decodable, Sendable {
            let scope: String?
            let eligible, confirmed, pending, sent, errors: Int?
        }
        let hostHash: String?
        let lastPass: Date
        let connected, sessionQueueUnavailable, incompatible: Bool?
        let delivered, pending, failures: Int
        let permissions: SyncHostPermissions?
        let sources: [String: Counts]
        let folders: [String: Counts]?
        let clips: Clips?
        let transfers: [String: SyncTransfer]?

        var valid: Bool {
            func validCounts(_ numbers: Int?...) -> Bool {
                numbers.allSatisfy { $0.map { (0...Int(Int32.max)).contains($0) } ?? true }
            }
            return (0...253402300799).contains(lastPass.timeIntervalSince1970)
                && validCounts(delivered, pending, failures, clips?.eligible, clips?.confirmed,
                               clips?.pending, clips?.sent, clips?.errors)
                && (Array(sources.values) + Array((folders ?? [:]).values)).allSatisfy {
                    validCounts($0.rejected, $0.staged, $0.eligible, $0.skipped, $0.pending, $0.delivered)
                }
                && (transfers ?? [:]).values.allSatisfy { validCounts($0.pending, $0.sent, $0.confirmed) }
        }
    }

    var settings: Settings?
    var report: Report?
    var inboxDevices: Int?
    var issue: String?
    private var configurationID: String?

    static func current() async -> Self? {
        let folder = Library.support.appendingPathComponent("Node")
        let config = ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/personos/node.json")
            : folder.appendingPathComponent("node.json")
        return load(folder: folder, config: config)
    }

    static func load(folder: URL, config: URL, now: Date = Date()) -> Self? {
        let decoder = JSONDecoder()
        var snapshot = Self()
        do {
            guard let bytes = try read(folder.appendingPathComponent("role.json")) else { return nil }
            let role = try decoder.decode(Role.self, from: bytes)
            guard (0...12).contains(role.devices) else { throw Failure.invalid }
            if role.mode == "unpaired" { return nil }
            if role.mode == "inbox" { return Self(inboxDevices: role.devices) }
            guard role.mode == "node", let raw = try read(config) else { throw Failure.invalid }
            let settings = try decoder.decode(Settings.self, from: raw)
            guard settings.valid, let minutes = settings.minutes else {
                return Self(issue: String(localized: "请检查后台主机地址、同步间隔和来源是否重复。"))
            }
            snapshot.settings = settings
            snapshot.configurationID = Library.hash(raw.base64EncodedString())
            guard let bytes = try read(folder.appendingPathComponent("status.json")) else { return snapshot }
            let report = try decoder.decode(Report.self, from: bytes)
            guard report.valid else { throw Failure.invalid }
            if let hash = report.hostHash, hash != Library.hash(settings.host) {
                snapshot.issue = String(localized: "主机已更改。等待新主机的首次报告。")
                return snapshot
            }
            snapshot.report = report
            let age = now.timeIntervalSince(report.lastPass)
            if report.hostHash == nil {
                snapshot.issue = String(localized: "旧版报告未标明主机。更新后台采集工具并重新同步后才能核对目标。")
            } else if age < -60 || age > Double(minutes * 120 + 60) {
                snapshot.issue = String(localized: "报告已过期。请检查同步间隔、后台服务和系统时间。")
            }
            return snapshot
        } catch {
            snapshot.issue = snapshot.settings == nil ? String(localized: "无法读取后台配置，请检查文件和访问权限。") : String(localized: "无法读取上次同步报告，请重试。")
            return snapshot
        }
    }

    private enum Failure: Error { case invalid }

    private static func read(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.invalid
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let limit = 65_536
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let bytes = try file.read(upToCount: limit + 1), bytes.count <= limit else { throw Failure.invalid }
        return bytes
    }

    // The last scan's connection flag is historical. Even a fresh grant does
    // not say whether any particular item was indexed, retained or shared.
    var permissions: SyncHostPermissions? {
        guard issue == nil, report?.connected != false, report?.incompatible != true else { return nil }
        return report?.permissions
    }

    func sources(inventory: SyncInventory?) -> [SyncStatusSource] {
        guard let settings else { return [] }
        let current = report?.hostHash == nil ? nil : report
        return settings.selected.compactMap { id in
            let agent = LocalAgent(rawValue: id)
            let folder = UUID(uuidString: id) != nil
            let shortID = String(id.prefix(6))
            let label = agent?.name ?? WorkerSource.labels[id] ??
                (folder ? String(localized: "文件夹 · \(shortID)") : String(localized: "浏览器剪藏"))
            let counts = folder ? current?.folders?[id] : current?.sources[id]
            let transfer = current?.transfers?[id]
            var row = SyncStatusSource(id: id, title: label, pending: transfer?.pending,
                                       delivered: transfer?.confirmed, readable: permissions?.readsLibrary)
            var rejected = counts?.rejected
            if let agent {
                row.stored = inventory?.stored[agent, default: 0]
                row.readable = permissions?.sessionReading(desktop: false)
                if current?.sessionQueueUnavailable == true {
                    row.failure = String(localized: "无法读取会话队列，请检查本机存储和权限。")
                } else if permissions?.acceptsSessions == false { row.failure = String(localized: "主机未开放会话同步。") }
            } else if folder {
                if rejected == 0 {
                    row.pending = counts?.pending
                    row.delivered = counts?.delivered
                }
                if current?.permissions?.acceptsFiles == false && issue == nil { row.failure = String(localized: "主机未开放文件上传。") }
            } else if id == "clips" {
                guard let clips = current?.clips, clips.scope == settings.clips else {
                    return SyncStatusSource(id: id, title: label)
                }
                row.stored = clips.confirmed == nil ? nil : clips.eligible
                row.pending = clips.pending
                row.delivered = clips.confirmed
                rejected = clips.errors
            } else if permissions?.acceptsConnections == false {
                row.failure = String(localized: "主机未开放连接器同步。")
            }
            if let rejected, rejected > 0, row.failure == nil {
                row.failure = String(localized: "\(rejected.formatted()) 项失败，请检查来源和授权。")
            }
            if row.delivered == nil, let sent = transfer?.sent, sent > 0 {
                row.detail = String(localized: "本轮收到 \(sent.formatted()) 份回执")
            }
            return row
        }
    }

    /// A single explicit scan uses the bundled worker and its existing service
    /// lock and grant checks. Never resolve a command via PATH or change a job.
    static var helper: URL? {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil,
              Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/personos-node")
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.isExecutable == true else { return nil }
        return url
    }

    func retry() async -> Bool {
        guard let helper = Self.helper, let configurationID,
              await Self.current()?.configurationID == configurationID, !Task.isCancelled else { return false }
        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = helper
            process.arguments = ["sync"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }.value
    }
}
