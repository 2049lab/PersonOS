import CryptoKit
import Foundation
import Darwin

extension HubEntry {
    var snapshotProfile: Bool {
        package.runtime?.type == "python-worker-v1"
            && package.runtime?.files?.keys.contains(where: { $0.hasSuffix("/collect.py") }) == true
    }
    var snapshotUsesRepositories: Bool {
        guard snapshotProfile, Set(package.permissions) == ["local-client", "selected-files"],
              let paths = package.runtime?.files?.keys else { return false }
        let prefix = "connectors/" + package.id + "/"
        return paths.contains(prefix + "collect.py") && paths.contains(prefix + "repository_scope.py")
    }
    var snapshotUsesFile: Bool { package.permissions.contains("selected-files") && !snapshotUsesRepositories && !snapshotUsesDirectory }
    // The package digest pins both the reader and its account verification helper.
    var snapshotUsesCLIAccount: Bool {
        guard snapshotProfile, Set(package.permissions) == ["local-client", "network"],
              let paths = package.runtime?.files?.keys else { return false }
        let prefix = "connectors/" + package.id + "/"
        return paths.contains(prefix + "collect.py") && paths.contains(prefix + "cli_account.py")
    }
    var snapshotUsesGoogle: Bool {
        ["gmail", "googlecalendar", "googledrive", "googletasks", "googlecontacts", "googleclassroom",
         "googlemeet", "googlechat", "googledocs", "googlesheets", "googleslides"].contains(package.id)
    }
    var snapshotRotates: Bool { ["dropbox-live", "box-live", "zoom", "webex"].contains(package.id) }
    var snapshotUsesGraph: Bool { package.id == "microsoft-365" }
    var needsExport: Bool {
        package.id == "file-import" || (folderProfile && package.id != "task-feed") ||
            (snapshotProfile && snapshotUsesFile)
    }
}

/// A renewable credential may be replaced even if a subsequent service request fails.
/// The private pipe accepts a single bounded update. Nothing here is a log or an import.
struct HubRotation {
    private var buffer = Data()
    private var consumed = false

    mutating func consume(_ bytes: Data, atEnd: Bool = false) throws -> String? {
        let invalid = LocalFailure(String(localized: "续期结果无效，请重新连接。"))
        guard bytes.count + buffer.count <= 8192, !consumed || bytes.isEmpty else { throw invalid }
        buffer.append(bytes)
        guard buffer.contains(10) else {
            if atEnd && !buffer.isEmpty { throw invalid }
            return nil
        }
        guard buffer.firstIndex(of: 10) == buffer.count - 1,
              let fields = try? JSONDecoder().decode([String: String].self, from: buffer),
              fields.count == 1, let token = fields["refreshToken"], !token.isEmpty,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw invalid }
        consumed = true
        buffer = Data()
        return token
    }

    mutating func drain(_ pipe: Pipe, atEnd: Bool = false, save: (String) throws -> Void) throws {
        var bytes = [UInt8](repeating: 0, count: 8193)
        while true {
            let count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno != EAGAIN { throw LocalFailure(String(localized: "无法读取续期结果。")) }
            if count <= 0 {
                _ = try consume(Data(), atEnd: atEnd)
                return
            }
            if let token = try consume(Data(bytes.prefix(count))) { try save(token) }
        }
    }
}

/// This marker contains no credentials. Grants expire when either the source or package bytes change.
struct HubSnapshot: Codable, Sendable {
    let digest: String
    let files: [String: String]
    let options: [String: String]
    let secret: Bool
    // Optional so pre-cursor installations can still open their existing grants.
    let grantID: UUID?
    var mailProgress: Data?

    private static let grantLock = NSLock()

    var inputStamp: String? {
        guard let path = options["input"],
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return "\(modified.timeIntervalSince1970)/\(size)/\(inode)"
    }

    private static func marker(_ item: HubEntry) -> URL {
        HubStore.root.appendingPathComponent("grants/\(Library.hash(item.id)).json")
    }

    private static func vault(_ item: HubEntry) -> PAKeychain {
        PAKeychain(account: Library.hash(HubStore.root.path + "/" + item.id),
                   service: "com.personos.local.hub", label: "PersonOS · " + item.package.name)
    }

    static func grant(_ item: HubEntry) -> Self? {
        guard item.installed, item.snapshotProfile,
              let data = try? Data(contentsOf: marker(item)),
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.digest == item.installedDigest else { return nil }
        return saved
    }

    static func allow(_ item: HubEntry, options: [String: String], credentials: [String: String]) throws {
        guard item.installed, item.snapshotProfile, item.installedDigest == item.digest,
              let files = item.package.runtime?.files else { throw LocalFailure(String(localized: "请先更新插件。")) }
        let grant = Self(digest: item.digest, files: files, options: options, secret: !credentials.isEmpty, grantID: UUID())
        grantLock.lock()
        defer { grantLock.unlock() }
        let url = marker(item)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if grant.secret {
            try vault(item).replace(JSONEncoder().encode(credentials))
        }
        do {
            try JSONEncoder().encode(grant).write(to: url, options: .atomic)
        } catch {
            if grant.secret { try vault(item).remove() }
            throw error
        }
    }

    static func revoke(_ item: HubEntry, hadSecret: Bool) throws {
        grantLock.lock()
        defer { grantLock.unlock() }
        do { try FileManager.default.removeItem(at: marker(item)) }
        catch CocoaError.fileNoSuchFile { }
        if hadSecret { try vault(item).remove() }
    }

    private func current(_ item: HubEntry) throws -> Self {
        guard let saved = Self.grant(item), saved.digest == digest, saved.grantID == grantID else {
            throw CancellationError()
        }
        return saved
    }

    private func commit(_ progress: HubMailProgress, for item: HubEntry) throws {
        // hub.py also holds this lock when it removes a grant on uninstall or upgrade.
        let fd = open(HubStore.root.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw LocalFailure(String(localized: "邮件同步进度未保存，请检查文件权限。")) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw LocalFailure(String(localized: "插件正在更新，稍后重试邮件同步。")) }
        try Self.grantLock.withLock {
            try Task.checkCancellation()
            var saved = try current(item)
            guard saved.mailProgress == mailProgress else {
                throw LocalFailure(String(localized: "邮件同步进度已更新，稍后继续。"))
            }
            saved.mailProgress = progress.data
            do { try JSONEncoder().encode(saved).write(to: Self.marker(item), options: .atomic) }
            catch { throw LocalFailure(String(localized: "邮件同步进度未保存，稍后重试。")) }
        }
    }

    /// Execute only an immutable copy of the files just verified against the reviewed grant.
    func stage(_ item: HubEntry, in directory: URL) throws -> URL {
        let root = HubStore.root.appendingPathComponent("packages/\(item.package.id)/\(digest)")
        let fm = FileManager.default
        let invalid = LocalFailure(String(localized: "插件内容已变化，请重新安装。"))
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit), !files.isEmpty, files.count <= 12,
              let found = try? fm.contentsOfDirectory(atPath: root.path), found.count == files.count,
              Set(found) == Set(files.keys.map { ($0 as NSString).lastPathComponent }),
              found.contains("collect.py") else { throw invalid }
        for (relative, hash) in files {
            let name = (relative as NSString).lastPathComponent
            let url = root.appendingPathComponent(name)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber, size.intValue <= 1_048_576,
                  let data = try? Data(contentsOf: url),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash
            else { throw invalid }
            try data.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
        }
        return directory.appendingPathComponent("collect.py")
    }

    private func run(_ item: HubEntry, script: URL, output: URL) async throws -> HubMailProgress? {
        var payload = options
        let subjectOnly = payload.removeValue(forKey: "mailFields") == "subject"
        let vault = Self.vault(item)
        var credentials = [String: String]()
        func replace(_ next: [String: String]) throws {
            Self.grantLock.lock()
            defer { Self.grantLock.unlock() }
            _ = try current(item)
            guard secret, let saved = try vault.read(),
                  try JSONDecoder().decode([String: String].self, from: saved) == credentials else {
                throw CancellationError()
            }
            try vault.replace(JSONEncoder().encode(next))
        }
        if secret {
            let data = try Self.grantLock.withLock {
                _ = try current(item)
                guard let data = try vault.read() else { throw LocalFailure(String(localized: "请重新连接并填写凭证。")) }
                return data
            }
            credentials = try JSONDecoder().decode([String: String].self, from: data)
            if let session = credentials["trelloSession"] {
                guard item.canSyncTrello else { throw LocalFailure(String(localized: "请先更新插件。")) }
                try await HubBrowserLogin.syncTrello(session, output: output) { renewed in
                    try replace(renewed)
                    credentials = renewed
                }
                return nil
            }
            if item.snapshotUsesGraph {
                let renewed = try await GraphLogin().renew(credentials)
                if let next = renewed.replacement { try replace(next) }
                payload = renewed.payload
            } else {
                payload.merge(credentials) { _, new in new }
            }
        }
        // Use the installed grant when an updated catalog is already available.
        let scope = SnapshotScope(files)
        if files.keys.contains(where: { $0.hasSuffix("/repository_scope.py") }) {
            try HubRepositories.verify(&payload)
        }
        if scope == .directory {
            try HubDirectory.verify(&payload)
            payload.removeValue(forKey: "managedHook")
        }
        if let instance = payload["instance"] {
            guard item.package.id == "gitlab", files["connectors/gitlab/gitlab_instance.py"] != nil,
                  try GitLabServer.normalized(instance) == instance else {
                throw LocalFailure(String(localized: "请更新 GitLab 并重新连接实例。"))
            }
        }
        payload["id"] = item.package.id
        payload["output"] = output.path
        let request = try JSONEncoder().encode(payload)
        guard request.count <= 12_288 else { throw LocalFailure(String(localized: "请检查配置长度。")) }
        let process = Process(), pipe = Pipe()
        process.executableURL = WorkerRuntime.python(for: HubStore.script)
        process.arguments = ["-IB", script.path]
        process.standardInput = pipe
        let reply = item.snapshotRotates ? Pipe() : nil
        var rotation = HubRotation()
        if let reply {
            let fd = reply.fileHandleForReading.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw LocalFailure(String(localized: "无法创建凭证续期通道。")) }
            process.standardOutput = reply
        } else { process.standardOutput = FileHandle.nullDevice }
        func save(_ token: String) throws {
            var next = credentials
            next["refreshToken"] = token
            try replace(next)
        }
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = output
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cli = item.snapshotUsesGoogle || item.snapshotUsesCLIAccount || scope == .session
        let bins = ["/usr/bin", "/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin",
                    home + "/.npm-global/bin", home + "/.volta/bin", home + "/Library/pnpm"]
        let path = cli ? bins.joined(separator: ":") : "/usr/bin:/bin"
        process.environment = ["HOME": home, "PATH": path, "LANG": "en_US.UTF-8"]
        let cursor = HubMailProgress.supported(item.package.id, files: files)
        let mail = item.package.id == "gmail" || payload["feeds"]?.split(separator: ",").contains("mail") == true
        let previous = cursor && mail ? try mailProgress.map(HubMailProgress.init) : nil
        if cursor { process.environment?["PERSONOS_MAIL_CURSOR"] = "1" }
        if cursor && mail && subjectOnly { process.environment?["PERSONOS_MAIL_SUBJECT_ONLY"] = "1" }
        try previous?.restore(in: output)
        try Task.checkCancellation()
        _ = try current(item)
        try process.run()
        defer {
            try? pipe.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        try pipe.fileHandleForWriting.write(contentsOf: request)
        try pipe.fileHandleForWriting.close()
        let deadline = ContinuousClock.now.advanced(by: .seconds(180))
        while process.isRunning {
            if let reply { try rotation.drain(reply, save: save) }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch {
                if let reply { try rotation.drain(reply, save: save) }
                throw error
            }
            guard ContinuousClock.now < deadline else { throw LocalFailure(String(localized: "同步超时，稍后自动重试。")) }
        }
        if let reply { try rotation.drain(reply, atEnd: true, save: save) }
        guard process.terminationStatus == 0 else {
            if scope == .local && item.package.id == "bear" {
                throw LocalFailure(String(localized: "请检查 Bear 是否可用，以及所选标签是否存在。"))
            }
            if scope == .local { throw LocalFailure(String(localized: "请检查应用是否可用、所选范围和系统自动化权限。")) }
            if scope == .session { throw LocalFailure(String(localized: "请检查命令行工具、当前登录账号与读取权限。")) }
            if scope == .directory {
                if item.isOfficial, ["obsidian", "logseq", "calibre", "zotero-local"].contains(item.package.id) {
                    throw LocalFailure(String(localized: "无法读取资料库。请检查目录位置、文件格式和读取权限。"))
                }
                throw LocalFailure(String(localized: "请检查资料目录和应用的会话记录设置。"))
            }
            if item.snapshotUsesRepositories { throw LocalFailure(String(localized: "无法读取本地提交，请检查所选仓库和提交邮箱。")) }
            if item.snapshotUsesFile { throw LocalFailure(String(localized: "无法读取导出，请检查文件格式和账号设置。")) }
            if item.snapshotUsesCLIAccount { throw LocalFailure(String(localized: "请检查本机命令行工具、登录邮箱和读取权限。")) }
            if item.snapshotUsesGoogle { throw LocalFailure(String(localized: "请检查 gws 安装、登录账号和读取权限。")) }
            throw LocalFailure(String(localized: "请检查凭证、读取权限和网络连接。"))
        }
        return cursor && mail ? try HubMailProgress.proposed(in: output, previous: previous) : nil
    }

    struct Report: Sendable {
        var checked = 0
        var writes = 0
        var moreMail = false

        var summary: String {
            if moreMail { return String(localized: "正在同步邮件 · 本批检查 \(checked.formatted()) 条") }
            if checked == 0 { return String(localized: "已检查 · 本次没有符合条件的记录") }
            if writes == 0 { return String(localized: "已检查 \(checked.formatted()) 条 · 已是最新") }
            return String(localized: "已检查 \(checked.formatted()) 条 · 新增或更新 \(writes.formatted()) 条")
        }
    }

    func scan(_ item: HubEntry, store: LocalStore = .shared) async throws -> Report {
        let fm = FileManager.default
        let grant = try current(item)
        try await store.checkImport("files")
        if item.snapshotUsesFile {
            guard let file = options["input"], ImportChoice.files.allowsSelection(URL(fileURLWithPath: file)),
                  fm.isReadableFile(atPath: file) else { throw LocalFailure(String(localized: "找不到原文件，请检查导出位置。")) }
        }
        let work = fm.temporaryDirectory.appendingPathComponent("PersonOS-\(UUID().uuidString)")
        let output = work.appendingPathComponent("output")
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let script = try stage(item, in: work)
        let proposal = try await grant.run(item, script: script, output: output)
        try Task.checkCancellation()
        let parts = try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "posfeed" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard parts.count <= 256 else { throw LocalFailure(String(localized: "导出过大，请分批采集。")) }
        var report = Report()
        for file in parts {
            try Task.checkCancellation()
            _ = try current(item)
            let info = try fm.attributesOfItem(atPath: file.path)
            guard ImportChoice.files.allowsSelection(file), info[.type] as? FileAttributeType == .typeRegular,
                  (info[.referenceCount] as? NSNumber)?.intValue == 1 else { throw LocalFailure(String(localized: "插件输出无效。")) }
            let plan = try await ImportPlan.prepare(.format(.taskFeed), [file], store: store, singleFile: true)
            guard plan.skipped == 0 else { throw LocalFailure(String(localized: "部分记录无法读取，请检查来源。")) }
            report.checked += plan.total + plan.duplicates
            if plan.total > 0 {
                try Task.checkCancellation()
                _ = try current(item)
                let receipt = try await plan.commit(store: store)
                report.writes += receipt.added + receipt.updated
                if receipt.failed > 0 || receipt.skipped > 0 { throw LocalFailure(String(localized: "部分记录未保存，稍后重试。")) }
            }
        }
        if let proposal {
            try grant.commit(proposal, for: item)
            report.moreMail = proposal.more
        }
        return report
    }
}
