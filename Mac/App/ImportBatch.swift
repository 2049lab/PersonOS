import Foundation
import UniformTypeIdentifiers

enum ImportChoice: Hashable, Sendable, Identifiable {
    case files, folder, photos, audio, wechat, chatgpt
    case log(LocalAgent)
    case format(ImportFormat)
    var id: Self { self }
    static let general: [Self] = [.files, .folder, .photos]
    static let conversations: [Self] = [
        .wechat, .format(.mail), .chatgpt, .format(.sms), .log(.codex), .log(.claude), .log(.dsh), .log(.openclaw),
    ]
    static let documents: [Self] = [
        .format(.notes), .format(.bookmarks), .format(.calendar), .format(.contacts), .audio, .format(.transcript),
        .format(.health), .format(.table),
    ]
    var name: String {
        switch self {
        case .files: "文件"
        case .folder: "文件夹"
        case .photos: "相册"
        case .audio: "录音"
        case .wechat: "微信"
        case .chatgpt: "ChatGPT"
        case .log(let agent): agent.name
        case .format(let format): format.title
        }
    }
    var channel: String? {
        switch self {
        case .wechat: nil
        case .chatgpt, .log: "agents"
        default: "files"
        }
    }
    var symbol: String {
        switch self {
        case .files: "doc.on.doc"
        case .folder: "folder"
        case .photos: "photo.on.rectangle.angled"
        case .audio: "waveform"
        case .wechat: "bubble.left.and.bubble.right"
        case .chatgpt: "bubble.left"
        case .log(.claude): "asterisk"
        case .log(.openclaw): "command"
        case .log(.dsh): "chevron.left.forwardslash.chevron.right"
        case .log: "terminal"
        case .format(let f): f.symbol
        }
    }
    var hint: String {
        switch self {
        case .files: "文档、图片、音频与视频"
        case .folder: "包含子文件夹，仅本次"
        case .photos: "照片与视频"
        case .audio: "选择录音文件。保留原音频、可读取的时长和时间，按内容判重。不会自动发起转写。"
        case .wechat: "在 WeFlow 导出私聊和群聊的 JSON 数据，然后选整个导出文件夹。仅保存到本机微信导入库，不读取附件，不开启同步。"
        case .chatgpt: "选择解压后含 conversations.json 或编号分片的文件夹。仅导入个人对话当前分支文字和语音转写，跳过附件。"
        case .log: "选择 \(name) 的 JSONL 会话或目录。只保留用户与助手对话，不安装插件，不开启同步。"
        case .format(let f): f.instructions
        }
    }
    var policy: String {
        switch self {
        case .files: "保留原文件，按内容跳过重复项。文本及 PDF 尽量提取开头供搜索。单个文件上限 200 MiB。"
        case .folder: "仅导入本次选中的目录。排除隐藏项、符号链接、软件包和常见密钥、依赖及构建目录。单个文件上限 200 MiB。"
        case .photos: "仅导入选中的照片或视频，按文件内容判重。保留可读取的拍摄时间，不持续访问照片图库。"
        default: hint
        }
    }
}

enum ImportDisposition: Equatable {
    case add
    case update(Int)
    case duplicate
}
struct ImportOptions: Sendable {
    var healthDays = 7
    var metrics: Set<ImportFormat.HealthMetric> = [.steps]
    var through: Date?
}

struct ImportPlan: Sendable {
    typealias Progress = @Sendable (Int, Int) async -> Void
    struct Entry: Sendable {
        let capture: Capture
        let file: URL?
        let digest: String
        var updating: Bool { capture.itemVersion != nil }
    }
    let choice: ImportChoice
    var rows = [Entry]()
    var wechat: (URL, WeChatImport.Preview)?
    var duplicates = 0, skipped = 0, newCount = 0, changed = 0
    var issue = ""
    var total: Int { newCount + changed }
    private var keys = [String: String]()
    private var memory = 0

    private mutating func skip(_ message: String) {
        skipped += 1
        if issue.isEmpty { issue = message }
    }

    static func prepare(
        _ choice: ImportChoice, _ selection: [URL], store: LocalStore, options: ImportOptions = .init(),
        singleFile: Bool = false, progress: Progress = { _, _ in }
    ) async throws -> Self {
        if let channel = choice.channel { try await store.checkImport(channel) }
        guard let first = selection.first, selection.allSatisfy({ choice.allowsSelection($0) }) else {
            throw LocalFailure("请选择具体的本机资料，避开链接、替身和受保护目录。")
        }
        var plan = Self(choice: choice)
        switch choice {
        case .wechat:
            let stats = try WeChatImport.preview(first)
            plan.wechat = (first, stats)
            plan.newCount = stats.added
            plan.changed = stats.changed
            plan.duplicates = stats.duplicates
        case .chatgpt:
            let sessions = try AgentsView.chatGPT(first)
            for (index, session) in sessions.enumerated() {
                guard let capture = SessionText.chatGPT(session) else {
                    plan.skip("部分会话没有可读文字。")
                    continue
                }
                try await plan.include(capture, store: store)
                if index.isMultiple(of: 25) { await progress(index + 1, sessions.count) }
            }
        default:
            let files = try plan.gather(selection, singleFile: singleFile)
            let threads = choice == .log(.codex) ? SessionIndex.codexThreads(home: Library.agentHome) : [:]
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                if let channel = choice.channel { try await store.checkImport(channel) }
                if index.isMultiple(of: 10) { await progress(index + 1, files.count) }
                do {
                    switch choice {
                    case .format(let format):
                        let records = try format.parse(
                            file, healthDays: options.healthDays, healthMetrics: options.metrics,
                            healthThrough: options.through)
                        if records.isEmpty && format == .taskFeed && singleFile { return plan }
                        if records.isEmpty { plan.skip("没有符合所选范围的记录。") }
                        for record in records {
                            let id = "record-" + Library.hash(format.rawValue + "/" + record.identifier)
                            let row = Capture(
                                id: id, kind: "file", url: "", title: record.title, text: record.text, source: choice.name,
                                occurred: record.date?.timeIntervalSince1970,
                                timeSource: record.date == nil ? "时间待定" : "来源时间")
                            try await plan.include(row, store: store)
                        }
                    case .log(let agent):
                        guard threads[file.path]?.isInternal != true,
                            let capture = try SessionText.readLog(file, from: agent)
                        else {
                            plan.skip("已跳过内部任务或无可读对话的日志。")
                            continue
                        }
                        try await plan.include(capture, store: store)
                    default:
                        let fingerprint = try ImportFile.digest(file)
                        let row = Capture(
                            id: "file-" + fingerprint, kind: "file", url: "", title: file.lastPathComponent,
                            text: "", source: choice.name)
                        try await plan.include(row, file: file, digest: fingerprint, store: store)
                    }
                } catch is CancellationError { throw CancellationError() } catch is CapacityError {
                    throw LocalFailure("这批内容太多，请分批导入。")
                } catch {
                    plan.skip((error as? ImportFormatError)?.message ?? (error as? LocalFailure)?.message ?? "部分文件无法读取。")
                }
            }
        }
        guard plan.total + plan.duplicates > 0 else {
            throw LocalFailure(plan.issue.isEmpty ? "没有可导入的记录，请检查来源与文件格式。" : plan.issue)
        }
        return plan
    }

    private struct CapacityError: LocalizedError {
        var errorDescription: String? { "这批内容太多，请分批导入。" }
    }

    private mutating func include(_ row: Capture, file: URL? = nil, digest: String? = nil, store: LocalStore) async throws {
        try Task.checkCancellation()
        let fingerprint = try digest ?? Self.fingerprint(row)
        if let previous = keys[row.id] {
            if previous == fingerprint { duplicates += 1 } else { skip("这批资料里同一条记录有多个版本，仅保留先读到的版本。") }
            return
        }
        keys[row.id] = fingerprint
        memory += row.text.utf8.count + row.title.utf8.count
        guard keys.count <= 20_000, memory <= 128 * 1024 * 1024 else { throw CapacityError() }
        var row = row
        let disposition = try await store.importStatus(row, digest: fingerprint)
        switch disposition {
        case .duplicate:
            duplicates += 1
            return
        case .update(let version):
            row.itemVersion = version
            changed += 1
        case .add:
            row.itemVersion = nil
            newCount += 1
        }
        rows.append(Entry(capture: row, file: file, digest: fingerprint))
    }

    private static func fingerprint(_ row: Capture) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var value = row
        value.created = 0
        value.updated = 0
        return Library.hash(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private mutating func gather(_ roots: [URL], singleFile: Bool) throws -> [URL] {
        let attrs: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey,
            .isPackageKey, .ubiquitousItemDownloadingStatusKey,
        ]
        var paths = Set<URL>()
        let selected = choice
        func accepted(_ file: URL) -> Bool {
            let ext = file.pathExtension.lowercased()
            switch selected {
            case .audio: return UTType(filenameExtension: ext)?.conforms(to: .audio) == true
            case .photos:
                let type = UTType(filenameExtension: ext)
                return type?.conforms(to: .image) == true || type?.conforms(to: .movie) == true
            case .log:
                return ext == "jsonl"
                    && !["history", "session_index"].contains(file.deletingPathExtension().lastPathComponent.lowercased())
            case .format(let f): return f.extensions.contains(ext)
            default: return true
            }
        }
        var visited = 0
        for url in roots {
            let root = url.standardizedFileURL
            let info = try root.resourceValues(forKeys: attrs)
            if info.isDirectory != true {
                guard info.isRegularFile == true, accepted(root), !selected.excludes(root),
                    info.ubiquitousItemDownloadingStatus != .notDownloaded
                else {
                    skip("已排除不可用或不支持的文件。")
                    continue
                }
                paths.insert(root)
                continue
            }
            guard !singleFile, root.path != "/", root != FileManager.default.homeDirectoryForCurrentUser, info.isPackage != true else {
                throw LocalFailure("请选择具体的资料子文件夹。")
            }
            var unreadable = false
            guard
                let it = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: Array(attrs),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, _ in
                        unreadable = true
                        return true
                    })
            else { throw LocalFailure("无法读取文件夹。") }
            while let file = it.nextObject() as? URL {
                try Task.checkCancellation()
                visited += 1
                guard visited <= 120_000 && paths.count < 20_000 else { throw CapacityError() }
                let key = file.lastPathComponent.lowercased()
                guard let v = try? file.resourceValues(forKeys: attrs),
                    v.isSymbolicLink != true, v.isAliasFile != true, v.isPackage != true,
                    v.ubiquitousItemDownloadingStatus != .notDownloaded, !selected.excludes(file),
                    !["subagents", "tool-results"].contains(key),
                    !ImportChoice.isPrivateStore(file)
                else {
                    it.skipDescendants()
                    skip("已排除受保护、未下载或不可读的项目。")
                    continue
                }
                if v.isRegularFile == true && accepted(file) { paths.insert(file.standardizedFileURL) }
            }
            if unreadable { skip("部分子文件夹不可读。") }
        }
        return paths.sorted { $0.path < $1.path }
    }

    func commit(store: LocalStore, progress: Progress = { _, _ in }) async throws -> ImportReceipt {
        guard total > 0 else { throw LocalFailure("没有新增或变更的资料。") }
        var r = ImportReceipt(source: choice.name)
        r.duplicates = duplicates
        r.skipped = skipped
        r.issue = issue
        try await store.beginImport(r)
        do {
            if let (folder, preview) = wechat {
                _ = try WeChatImport.load(folder, expected: preview)
                r.added = newCount
                r.updated = changed
            } else {
                for (index, entry) in rows.enumerated() {
                    try Task.checkCancellation()
                    if let channel = choice.channel { try await store.checkImport(channel) }
                    do {
                        let didWrite: Bool
                        if let file = entry.file {
                            didWrite = try await ImportFile.commit(
                                file, id: entry.capture.id, source: choice.name,
                                digest: entry.digest, batch: r.id, store: store)
                        } else {
                            didWrite = try await store.storeImported(
                                entry.capture, file: nil, digest: entry.digest, batch: r.id)
                        }
                        if !didWrite { r.duplicates += 1 } else if entry.updating { r.updated += 1 } else { r.added += 1 }
                    } catch is CancellationError { throw CancellationError() } catch {
                        r.failed += 1
                        r.issue = (error as? LocalFailure)?.message ?? "保存失败，请核对文件与访问权限。"
                    }
                    if index.isMultiple(of: 5) { await progress(index + 1, rows.count) }
                }
            }
            r.state = r.failed > 0 ? "有失败" : r.skipped > 0 ? "有跳过" : "已完成"
        } catch {
            r.state = "已停止"
            r.issue = error is CancellationError ? "已保留成功导入的记录。" : "未完成导入，请核对来源与权限。"
            try await store.finishImport(r)
            throw error
        }
        try await store.finishImport(r)
        return r
    }
}

extension ImportChoice {
    fileprivate static let stores = [Library.support, Library.media, Library.kristal].map {
        FolderFiles.diskURL($0.standardizedFileURL).path.lowercased()
    }

    fileprivate static func isPrivateStore(_ file: URL) -> Bool {
        let path = FolderFiles.diskURL(file).path.lowercased()
        return stores.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    fileprivate func excludes(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        if case .log = self, ["session.jsonl", ".codex", ".claude", ".openclaw", ".dsh", "logs"].contains(name) {
            return false
        }
        return ["subagents", "tool-results"].contains(name) || FolderConnector.excludes(file)
    }

    func allowsSelection(_ file: URL) -> Bool {
        guard file.isFileURL, [nil, "", "localhost"].contains(file.host),
            !file.path.utf8.contains(0), !Self.isPrivateStore(file),
            !file.pathComponents.contains(".."),
            FolderFiles.diskURL(file).path == FolderFiles.diskURL(file.resolvingSymlinksInPath()).path
        else { return false }
        let fm = FileManager.default
        let root = FolderFiles.diskURL(file)
        let boundaries = [fm.temporaryDirectory, fm.homeDirectoryForCurrentUser].map {
            FolderFiles.diskURL($0.resolvingSymlinksInPath()).path
        }
        let boundary = boundaries.first { root.path.hasPrefix($0 + "/") }
        var current = root
        while current.path != boundary, current.pathComponents.count > 1 {
            if boundary == nil, current.pathComponents.count == 2, ["Users", "Volumes"].contains(current.lastPathComponent) {
                return current != root
            }
            guard !excludes(current),
                let values = try? current.resourceValues(forKeys: [.isPackageKey, .isAliasFileKey, .isSymbolicLinkKey]),
                values.isPackage != true, values.isAliasFile != true, values.isSymbolicLink != true
            else { return false }
            current.deleteLastPathComponent()
        }
        return boundary != nil
    }
}
