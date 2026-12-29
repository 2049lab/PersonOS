import Combine
import CryptoKit
import Foundation

struct HubSource: Codable, Hashable, Sendable, Identifiable {
    let id, name, address: String
    let isDefault: Bool
    let issue: String
}

struct HubRuntime: Codable, Hashable, Sendable {
    let type: String
    let extensions: [String]?
    let files: [String: String]?
}

struct HubPackage: Codable, Hashable, Sendable, Identifiable {
    let id, name, version: String
    let platforms, permissions, sources, collection, capabilities: [String]
    let runtime: HubRuntime?
}

struct HubEntry: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let package: HubPackage
    let source: HubSource
    let installed, bundled, canInstall, updateAvailable: Bool
    let reason, digest: String
    let isLocal: Bool
    let installedDigest, installedVersion: String?
    let installedExtensions: [String]?
    var active: Bool
    var folder: String?
    var status: String
}

private struct HubReceipt: Decodable {
    let digest: String
    let package: HubPackage
}

private struct HubReply: Decodable, Sendable {
    let sources: [HubSource]?
    let entries: [HubEntry]?
    let issue: String
    let preview: HubEntry?
}

@MainActor final class HubStore: ObservableObject {
    static let shared = HubStore()
    nonisolated static let willChange = Notification.Name("com.personos.hub.willChange")
    nonisolated static let didChange = Notification.Name("com.personos.hub.didChange")
    nonisolated static let root = Library.support.appendingPathComponent("Hub")
    @Published private(set) var sources: [HubSource] = []
    @Published private(set) var entries: [HubEntry] = []
    @Published private(set) var busy = false
    @Published private(set) var issue = ""
    private var selected: (digest: String, url: URL)?
    private var profiles = [String: Task<Void, Never>]()
    private var onImported: (() -> Void)?

    private nonisolated static var script: URL {
        let base = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        return Bundle.main.url(forResource: "hub", withExtension: "py", subdirectory: "Kristal")
            ?? base.appendingPathComponent("Resources/Kristal/hub.py")
    }

    private nonisolated static func call(_ request: [String: String]) throws -> HubReply {
        let worker = Process(), input = Pipe(), output = Pipe()
        worker.executableURL = WorkerRuntime.python(for: script)
        worker.arguments = ["-IB", script.path, root.path]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        worker.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                              "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let requestData = try JSONEncoder().encode(request)
        try worker.run()
        try input.fileHandleForWriting.write(contentsOf: requestData)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        worker.waitUntilExit()
        guard worker.terminationStatus == 0 else { throw LocalFailure("无法运行插件管理组件。") }
        return try JSONDecoder().decode(HubReply.self, from: data)
    }

    private func load(_ reply: HubReply) {
        issue = reply.issue
        if let next = reply.sources { sources = next }
        if let next = reply.entries {
            let previous = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.status) })
            entries = next.map { item in
                var item = item
                if let grant = HubFolder.grant(item) {
                    item.folder = grant.path
                    item.active = true
                    item.status = previous[item.id] ?? ""
                }
                return item
            }
        }
    }

    func start() {
        guard sources.isEmpty, !busy else { return }
        do { load(try Self.call(["op": "list"])) }
        catch { issue = "无法打开本机插件目录，请检查 PersonOS 安装。" }
    }

    func clearIssue() { issue = "" }
    func refresh() async { _ = await perform(["op": "refresh"]) }
    func addSource(_ address: String) async { _ = await perform(["op": "add", "address": address]) }

    func removeSource(_ source: HubSource) async {
        _ = await perform(["op": "forget", "source": source.id])
    }

    func local(_ url: URL) async -> HubEntry? {
        guard url.isFileURL else { issue = "请选择本机文件。"; return nil }
        let preview = await perform(["op": "preview", "path": url.path])
        selected = preview.map { ($0.digest, url) }
        return preview
    }

    func install(_ entry: HubEntry) async {
        var request = ["op": "install", "id": entry.id, "digest": entry.digest]
        if entry.isLocal {
            guard let selected, selected.digest == entry.digest else {
                issue = "请重新选择插件文件。"
                return
            }
            request["path"] = selected.url.path
        }
        _ = await perform(request, changing: entry)
    }

    func remove(_ entry: HubEntry) async {
        _ = await perform(["op": "remove", "id": entry.id, "digest": entry.digest], changing: entry)
    }

    private func perform(_ request: [String: String], changing item: HubEntry? = nil) async -> HubEntry? {
        guard !busy else { return nil }
        busy = true
        issue = ""
        let action = request["op"] ?? ""
        if let item {
            NotificationCenter.default.post(name: Self.willChange, object: item.package.id, userInfo: ["action": action])
            await stop(item.id)
        }
        defer {
            busy = false
            if let item {
                NotificationCenter.default.post(name: Self.didChange, object: item.package.id,
                                                userInfo: ["action": issue.isEmpty ? action : "failed"])
                resumeProfiles()
            }
        }
        do {
            let reply = try await Task.detached { try Self.call(request) }.value
            if item != nil, reply.issue.isEmpty { selected = nil }
            load(reply)
            return reply.preview
        } catch {
            issue = "插件操作未完成，请检查本机组件和文件权限。"
            return nil
        }
    }

    private nonisolated static func receiptURL(_ id: String) -> URL {
        root.appendingPathComponent("installed/\(id).json")
    }

    nonisolated static func hasWorker(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: receiptURL(id).path)
    }

    /// Only launch known protocol entry points. Recheck every sibling before Python can import it.
    nonisolated static func worker(_ id: String) -> URL? {
        let main: String
        let names: Set<String>
        switch id {
        case "hi", "redoc":
            main = id + "_sync.py"
            names = [main, "sync_catalog.py", "sync_defaults.json"]
        case "weflow":
            main = "wechat_sync.py"
            names = [main, "wechat_reader.py"]
        default: return nil
        }
        guard let data = try? Data(contentsOf: receiptURL(id)),
              let receipt = try? JSONDecoder().decode(HubReceipt.self, from: data),
              receipt.package.id == id, receipt.package.runtime?.type == "python-worker-v1",
              let files = receipt.package.runtime?.files, files.count == 2,
              receipt.digest.count == 64, receipt.digest.allSatisfy(\.isHexDigit) else { return nil }
        let folder = root.appendingPathComponent("packages/\(id)/\(receipt.digest)")
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              Set(contents) == names else { return nil }
        for name in names {
            let path = folder.appendingPathComponent(name)
            guard let info = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 1_048_576,
                  let bytes = try? Data(contentsOf: path) else { return nil }
            if name == "sync_defaults.json" {
                guard bytes == (try? Data(contentsOf: script.deletingLastPathComponent().appendingPathComponent(name))) else {
                    return nil
                }
            } else {
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                guard files.contains(where: { $0.key.hasSuffix("/" + name) && $0.value == digest }) else { return nil }
            }
        }
        return folder.appendingPathComponent(main)
    }

    func startProfiles(_ model: PersonModel) {
        onImported = { [weak model] in model?.reload() }
        resumeProfiles()
    }

    func connect(_ item: HubEntry, folder: URL) async {
        guard !busy, let current = entries.first(where: { $0.id == item.id && $0.digest == item.digest }),
              current.installed, current.folderProfile, let digest = current.installedDigest else {
            issue = "请先安装当前版本。"
            return
        }
        busy = true
        defer { busy = false }
        issue = ""
        do {
            let permission = try HubFolder(folder: folder, digest: digest)
            await stop(item.id)
            try permission.save(item)
            update(item.id, folder: permission.path, status: "正在检查文件夹…")
        } catch {
            issue = "请选择可读取的本机普通文件夹，避开链接、软件包和受保护目录。"
        }
        resumeProfiles()
    }

    func disconnect(_ item: HubEntry) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await stop(item.id)
        do {
            try HubFolder.revoke(item)
            issue = ""
            update(item.id, folder: nil, status: "")
        } catch {
            issue = "已暂停本次同步，但无法清除文件夹授权。请检查资料库权限并重试。"
        }
    }

    private func update(_ id: String, folder: String?, status: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].folder = folder
        entries[index].active = folder != nil
        entries[index].status = status
    }

    private func stop(_ id: String) async {
        guard let task = profiles.removeValue(forKey: id) else { return }
        task.cancel()
        await task.value
    }

    private func resumeProfiles() {
        for item in entries where item.active && profiles[item.id] == nil {
            guard let grant = HubFolder.grant(item) else { continue }
            profiles[item.id] = Task { [weak self] in
                var checkpoint = [String: String]()
                while !Task.isCancelled {
                    do {
                        let result = try await grant.scan(item, previous: checkpoint)
                        try Task.checkCancellation()
                        checkpoint = result.checkpoint
                        self?.update(item.id, folder: grant.path, status: result.summary)
                        if result.writes > 0 { self?.onImported?() }
                    } catch is CancellationError { return }
                    catch {
                        self?.update(item.id, folder: grant.path,
                                     status: (error as? LocalFailure)?.message ?? "同步失败，请检查原目录与访问权限。")
                    }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
        }
    }
}
