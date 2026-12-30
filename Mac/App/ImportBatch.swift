import Foundation
import UniformTypeIdentifiers

// Hub titles are stable source names in saved originals and import receipts.
// Localize only the labels shown by the Mac app.
extension ImportFormat {
    var displayTitle: String {
        switch self {
        case .taskFeed: String(localized: "定时任务")
        case .mail: String(localized: "邮件")
        case .sms: String(localized: "短信")
        case .notes: String(localized: "笔记")
        case .bookmarks: String(localized: "浏览器书签")
        case .calendar: String(localized: "日历")
        case .contacts: String(localized: "通讯录")
        case .transcript: String(localized: "会议转写")
        case .health: String(localized: "健康记录")
        case .table: String(localized: "表格")
        }
    }

    fileprivate var displayInstructions: String {
        switch self {
        case .taskFeed: String(localized: "读取已授权任务导出的结构化记录。")
        case .mail: String(localized: "选择 EML 或 MBOX。保留主题、发件人、收件人和正文，跳过附件。")
        case .sms: String(localized: "选择 UTF-8 CSV，首行需有号码、时间和正文。仅导入文字。")
        case .notes: String(localized: "选择 Markdown 或印象笔记 ENEX。仅保留文字，不导入附件。")
        case .bookmarks: String(localized: "选择浏览器导出的书签 HTML。保留网页标题和网址，不访问网页。")
        case .calendar: String(localized: "选择日历导出的 ICS。按日程保存，重复规则不展开。")
        case .contacts: String(localized: "选择 vCard 文件。保留姓名、机构、电话、邮箱和地址，不导入照片与备注。")
        case .transcript: String(localized: "选择 SRT 或 WebVTT 字幕文件。每个文件保留一份带时间的文字。")
        case .health: String(localized: "选择解压后的 Apple 健康 export.xml。按日汇总所选指标，不保存设备和个人资料。多设备记录可能重复。")
        case .table: String(localized: "选择含列名的 UTF-8 CSV 或 TSV，每行保存为一条文字记录。")
        }
    }
}

extension ImportFormat.HealthMetric {
    var displayTitle: String {
        switch self {
        case .steps: String(localized: "步数")
        case .distance: String(localized: "步行和跑步距离")
        case .activeEnergy: String(localized: "活动能量")
        case .exerciseMinutes: String(localized: "锻炼时间")
        case .flights: String(localized: "已爬楼层")
        }
    }
}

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

    var displayName: String {
        switch self {
        case .files: String(localized: "文件")
        case .folder: String(localized: "文件夹")
        case .photos: String(localized: "相册")
        case .audio: String(localized: "录音")
        case .wechat: String(localized: "微信")
        case .format(let format): format.displayTitle
        case .chatgpt, .log: name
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
        case .files: String(localized: "文档、图片、音频与视频")
        case .folder: String(localized: "包含子文件夹，仅本次")
        case .photos: String(localized: "照片与视频")
        case .audio: String(localized: "选择录音文件。保留原音频、可读取的时长和时间，按内容判重。不会自动发起转写。")
        case .wechat: String(localized: "在 WeFlow 导出私聊和群聊的 JSON 数据，然后选整个导出文件夹。仅保存到本机微信导入库，不读取附件，不开启同步。")
        case .chatgpt: String(localized: "选择解压后含 conversations.json 或编号分片的文件夹。仅导入个人对话当前分支文字和语音转写，跳过附件。")
        case .log(.codex): String(localized: "选择 Codex 的 .jsonl 或 .jsonl.zst 会话文件或目录。读取压缩文件需要 zstd。只保留用户与助手对话，不安装插件，不开启同步。")
        case .log: String(localized: "选择 \(displayName) 的 JSONL 会话或目录。只保留用户与助手对话，不安装插件，不开启同步。")
        case .format(let f): f.displayInstructions
        }
    }
    var policy: String {
        switch self {
        case .files: String(localized: "保留原文件，按内容跳过重复项。文本及 PDF 尽量提取开头供搜索。单个文件上限 200 MiB。")
        case .folder: String(localized: "仅导入本次选中的目录。排除隐藏项、符号链接、软件包和常见密钥、依赖及构建目录。单个文件上限 200 MiB。")
        case .photos: String(localized: "仅导入选中的照片或视频，按文件内容判重。保留可读取的拍摄时间，不持续访问照片图库。")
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
            throw LocalFailure(String(localized: "请选择具体的本机资料，避开链接、替身和受保护目录。"))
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
            let internalLogs = choice == .log(.codex)
                ? SessionIndex.internalCodexPaths(home: Library.agentHome, matching: Set(files.map(\.path))) : []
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
                        guard !internalLogs.contains(file.path),
                            let capture = try Self.readLog(file, from: agent)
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
                    throw LocalFailure(String(localized: "这批内容太多，请分批导入。"))
                } catch {
                    plan.skip((error as? ImportFormatError)?.message ?? (error as? LocalFailure)?.message ?? "部分文件无法读取。")
                }
            }
        }
        guard plan.total + plan.duplicates > 0 else {
            throw LocalFailure(plan.issue.isEmpty ? String(localized: "没有可导入的记录，请检查来源与文件格式。") : plan.issue)
        }
        return plan
    }

    private static func readLog(_ file: URL, from agent: LocalAgent) throws -> Capture? {
        if agent == .codex && file.pathExtension == "zst" {
            try validateCodexArchive(file)
        }
        return try SessionText.readLog(file, from: agent)
    }

    // A live rollout reader can tolerate an unfinished tail or merge a second header.
    // For a selected archive, check the complete stream before previewing any turns.
    private static func validateCodexArchive(_ file: URL) throws {
        var info = stat()
        guard file.resolvingSymlinksInPath().path == file.path,
            lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
            info.st_size > 0, info.st_size <= ImportFile.maximum
        else { throw LocalFailure(String(localized: "只接受非空普通文件，单个文件不超过 200 MiB。")) }
        var expanded = 0
        var sessionID: String?
        try AgentLog.read(file) { line in
            expanded += line.count + 1
            guard expanded <= ImportFile.maximum else { throw LocalFailure(String(localized: "文件过大。")) }
            guard let record = try? JSONSerialization.jsonObject(with: line) as? SessionText.Object,
                let type = record["type"] as? String
            else { throw LocalFailure(String(localized: "日志尚未写完。")) }
            guard type == "session_meta" else { return }
            guard let payload = record["payload"] as? SessionText.Object,
                let id = payload["id"] as? String, !id.isEmpty
            else { throw LocalFailure(String(localized: "会话格式无法识别")) }
            guard !CodexOrigin.isInternal(payload["thread_source"] as? String, payload["source"]) else {
                throw LocalFailure(String(localized: "已跳过内部任务或无可读对话的日志。"))
            }
            if let sessionID, sessionID != id { throw LocalFailure(String(localized: "单个日志混有不同会话，已跳过。")) }
            sessionID = id
        }
    }

    private struct CapacityError: LocalizedError {
        var errorDescription: String? { String(localized: "这批内容太多，请分批导入。") }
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
            case .log: return selected.acceptsLogFile(file)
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
                throw LocalFailure(String(localized: "请选择具体的资料子文件夹。"))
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
            else { throw LocalFailure(String(localized: "无法读取文件夹。")) }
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
        guard total > 0 else { throw LocalFailure(String(localized: "没有新增或变更的资料。")) }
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
    func acceptsLogFile(_ file: URL) -> Bool {
        guard case .log(let agent) = self else { return false }
        // The reader recognizes a lowercase .zst suffix. Apply the same exclusions
        // to the underlying JSONL name so compression cannot hide an index or credential.
        let log = agent == .codex && file.pathExtension == "zst" ? file.deletingPathExtension() : file
        return log.pathExtension.lowercased() == "jsonl" && !excludes(log)
            && !["history", "session_index"].contains(log.deletingPathExtension().lastPathComponent.lowercased())
    }

    fileprivate static let stores = [Library.support, Library.media, Library.kristal].map {
        FolderFiles.diskURL($0.standardizedFileURL).path.lowercased()
    }

    static func isPrivateStore(_ file: URL) -> Bool {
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

/// Only compare connector diagnostics and saved import issues. Unknown messages,
/// system errors, user text, and imported content pass through unchanged.
enum ImportMessages {
    static func display(_ message: String) -> String {
        guard !message.isEmpty else { return message }
        switch message {
        case "文件格式不匹配或内容不完整，请使用原始导出文件。": return String(localized: "文件格式不匹配或内容不完整，请使用原始导出文件。")
        case "文件扩展名与所选类型不符。": return String(localized: "文件扩展名与所选类型不符。")
        case "定时任务文件格式有误或记录过多。": return String(localized: "定时任务文件格式有误或记录过多。")
        case "任务记录缺少来源、账号、标识或有效时间。": return String(localized: "任务记录缺少来源、账号、标识或有效时间。")
        case "同一批任务记录包含重复标识。": return String(localized: "同一批任务记录包含重复标识。")
        case "请选择本机普通文件。": return String(localized: "请选择本机普通文件。")
        case "无法打开文件，请检查读取权限或符号链接。": return String(localized: "无法打开文件，请检查读取权限或符号链接。")
        case "请选择非空普通文件，不支持链接。": return String(localized: "请选择非空普通文件，不支持链接。")
        case "文件在读取时发生变化，请稍后重新导入。": return String(localized: "文件在读取时发生变化，请稍后重新导入。")
        case "请使用 UTF-8 编码的文字文件。": return String(localized: "请使用 UTF-8 编码的文字文件。")
        case "文件内容过多，请拆分后导入。": return String(localized: "文件内容过多，请拆分后导入。")
        case "邮件缺少可读取的文字正文，或仅包含附件。": return String(localized: "邮件缺少可读取的文字正文，或仅包含附件。")
        case "无法识别邮件头或邮件正文。": return String(localized: "无法识别邮件头或邮件正文。")
        case "邮件的多段正文不完整。": return String(localized: "邮件的多段正文不完整。")
        case "请将原始邮件转为 UTF-8 后导入。": return String(localized: "请将原始邮件转为 UTF-8 后导入。")
        case "不支持这封邮件的传输编码。": return String(localized: "不支持这封邮件的传输编码。")
        case "无法解码邮件，请重新导出为 UTF-8。": return String(localized: "无法解码邮件，请重新导出为 UTF-8。")
        case "请提供至少两列不重复的列名。": return String(localized: "请提供至少两列不重复的列名。")
        case "表格列数不一致，请检查引号和分隔符。": return String(localized: "表格列数不一致，请检查引号和分隔符。")
        case "短信 CSV 每行需有号码、可识别的时间和正文。": return String(localized: "短信 CSV 每行需有号码、可识别的时间和正文。")
        case "表格中的引号尚未闭合。": return String(localized: "表格中的引号尚未闭合。")
        case "字幕时间轴格式不完整。": return String(localized: "字幕时间轴格式不完整。")
        case "请重新导出为 UTF-8 文字格式。": return String(localized: "请重新导出为 UTF-8 文字格式。")
        case "无法识别日程时区。": return String(localized: "无法识别日程时区。")
        case "无法识别日程日期。": return String(localized: "无法识别日程日期。")
        case "请选择至少一项指标和 1 至 31 天的范围。": return String(localized: "请选择至少一项指标和 1 至 31 天的范围。")
        case "XML 结构不完整或与所选的导出类型不符。": return String(localized: "XML 结构不完整或与所选的导出类型不符。")
        case "仅支持 UTF-8 原始导出，不允许自定义 XML 实体或外部引用。": return String(localized: "仅支持 UTF-8 原始导出，不允许自定义 XML 实体或外部引用。")
        case "来源路径已变更": return String(localized: "来源路径已变更")
        case "会话数据库路径已变更": return String(localized: "会话数据库路径已变更")
        case "读取压缩记录需要 zstd": return String(localized: "读取压缩记录需要 zstd")
        case "单条日志过大，请检查原件": return String(localized: "单条日志过大，请检查原件")
        case "压缩记录暂时无法读取": return String(localized: "压缩记录暂时无法读取")
        case "请选择本机导出文件夹，不读取符号链接。": return String(localized: "请选择本机导出文件夹，不读取符号链接。")
        case "未找到可读的 ChatGPT 对话，请选择含 conversations.json 或编号分片的完整导出文件夹。": return String(localized: "未找到可读的 ChatGPT 对话，请选择含 conversations.json 或编号分片的完整导出文件夹。")
        case "会话路径已变更": return String(localized: "会话路径已变更")
        case "会话尚未写完或格式无法识别，请稍后重试。": return String(localized: "会话尚未写完或格式无法识别，请稍后重试。")
        case "暂不支持此 OpenCode 会话格式。": return String(localized: "暂不支持此 OpenCode 会话格式。")
        case "无法读取本机导入记录。": return String(localized: "无法读取本机导入记录。")
        case "请选择一次 WeFlow「JSON 数据」导出的文件夹。": return String(localized: "请选择一次 WeFlow「JSON 数据」导出的文件夹。")
        case "导出文件或本机消息已变化，请重新预览。": return String(localized: "导出文件或本机消息已变化，请重新预览。")
        case "本机微信导入库不完整，已停止合并。": return String(localized: "本机微信导入库不完整，已停止合并。")
        case "微信账号不同，无法合并。": return String(localized: "微信账号不同，无法合并。")
        case "无法核对本机微信记录。": return String(localized: "无法核对本机微信记录。")
        case "本机微信记录不完整。": return String(localized: "本机微信记录不完整。")
        case "文件格式不匹配。请选择 WeFlow「JSON 数据」导出的文件夹。": return String(localized: "文件格式不匹配。请选择 WeFlow「JSON 数据」导出的文件夹。")
        case "微信账号不同，已取消本次导入。": return String(localized: "微信账号不同，已取消本次导入。")
        case "仅支持私聊和群聊。请在 WeFlow 排除公众号后重新导出。": return String(localized: "仅支持私聊和群聊。请在 WeFlow 排除公众号后重新导出。")
        case "消息编号、时间或所属会话异常，已取消本次导入。": return String(localized: "消息编号、时间或所属会话异常，已取消本次导入。")
        case "文件已移动或无法读取。": return String(localized: "文件已移动或无法读取。")
        case "只接受非空普通文件，单个文件不超过 200 MiB。": return String(localized: "只接受非空普通文件，单个文件不超过 200 MiB。")
        case "无法创建临时副本。": return String(localized: "无法创建临时副本。")
        case "文件过大。": return String(localized: "文件过大。")
        case "读取时文件有改动，请重新选择。": return String(localized: "读取时文件有改动，请重新选择。")
        case "文件已变化，请重新预览。": return String(localized: "文件已变化，请重新预览。")
        case "无法核对原件版本，请重新预览。": return String(localized: "无法核对原件版本，请重新预览。")
        case "预览后资料有变化，请重新预览。": return String(localized: "预览后资料有变化，请重新预览。")
        case "单个日志混有不同会话，已跳过。": return String(localized: "单个日志混有不同会话，已跳过。")
        case "会话格式无法识别": return String(localized: "会话格式无法识别")
        case "日志尚未写完。": return String(localized: "日志尚未写完。")
        case "部分会话没有可读文字。": return String(localized: "部分会话没有可读文字。")
        case "没有符合所选范围的记录。": return String(localized: "没有符合所选范围的记录。")
        case "已跳过内部任务或无可读对话的日志。": return String(localized: "已跳过内部任务或无可读对话的日志。")
        case "部分文件无法读取。": return String(localized: "部分文件无法读取。")
        case "这批资料里同一条记录有多个版本，仅保留先读到的版本。": return String(localized: "这批资料里同一条记录有多个版本，仅保留先读到的版本。")
        case "已排除不可用或不支持的文件。": return String(localized: "已排除不可用或不支持的文件。")
        case "已排除受保护、未下载或不可读的项目。": return String(localized: "已排除受保护、未下载或不可读的项目。")
        case "部分子文件夹不可读。": return String(localized: "部分子文件夹不可读。")
        case "保存失败，请核对文件与访问权限。": return String(localized: "保存失败，请核对文件与访问权限。")
        case "已保留成功导入的记录。": return String(localized: "已保留成功导入的记录。")
        case "未完成导入，请核对来源与权限。": return String(localized: "未完成导入，请核对来源与权限。")
        // Diagnostics saved with a receipt by older Mac builds.
        case "请检查来源目录与读取权限": return String(localized: "请检查来源目录与读取权限")
        case "无法打开本地资料，请检查文件权限": return String(localized: "无法打开本地资料，请检查文件权限")
        case "无法检查资料库写入版本。": return String(localized: "无法检查资料库写入版本。")
        case "磁盘空间不足，请释放空间后重试。": return String(localized: "磁盘空间不足，请释放空间后重试。")
        case "本机资料库正忙，请稍后重试。": return String(localized: "本机资料库正忙，请稍后重试。")
        case "附件位置异常": return String(localized: "附件位置异常")
        case "标识无效": return String(localized: "标识无效")
        case "该来源已暂停": return String(localized: "该来源已暂停")
        case "该原件已移除。": return String(localized: "该原件已移除。")
        case "记录标识冲突": return String(localized: "记录标识冲突")
        case "当前原件不可用。": return String(localized: "当前原件不可用。")
        case "原件保存校验失败": return String(localized: "原件保存校验失败")
        case "无法读回新原件。": return String(localized: "无法读回新原件。")
        default:
            // The pinned Hub parser emits only these bounds and known source titles.
            for limit in [8, 20, 128] where message == "单个文件不能超过 \(limit) MiB。请先分批导出。" {
                return String(localized: "单个文件不能超过 \(limit.formatted()) MiB。请先分批导出。")
            }
            for format in ImportFormat.allCases where message == "未找到符合条件的\(format.title)，请检查导出文件和选择范围。" {
                return String(localized: "未找到符合条件的\(format.displayTitle)，请检查导出文件和选择范围。")
            }
            return message
        }
    }
}
