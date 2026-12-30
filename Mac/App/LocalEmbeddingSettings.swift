import AppKit
import SwiftUI
import os

/// Status reads only artifact metadata and aggregate indexing progress.
/// A separate, explicit action is required before launching or downloading a model.
struct LocalEmbeddingSettings: View {
    @State private var info: EmbeddingJob.Reply?
    @State private var issue: String?
    @State private var progress: String?
    @State private var operation: Task<Void, Never>?
    @State private var confirmDownload = false

    private var present: Bool { info?.state == "installed" || info?.state == "ready" }

    private var label: String {
        if issue != nil && present { return "未能确认模型可用，仍可按文字搜索" }
        return switch info?.state {
        case "unsupported": "仅支持 Apple 芯片，仍可按文字搜索"
        case "incomplete": "文件不完整，仍可按文字搜索"
        case "installed": info?.legacy == true ? "已安装旧版组件，可离线更新" : "已安装，尚未检测"
        case "ready": "最近检测可用"
        case "missing": "未安装，仍可按文字搜索"
        default: "尚未检测"
        }
    }

    private var indexLabel: String {
        if let done = info?.done, let total = info?.total {
            return total == 0 ? "暂无可索引内容" : "上次进度 \(done) / \(total)"
        }
        return info?.index == "existing" ? "已有本机索引，暂无进度记录" : "尚无进度记录"
    }

    var body: some View {
        POSFormGroup {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("本机语义搜索").font(.body.weight(.medium))
                    Spacer(minLength: 8)
                    if progress != nil { ProgressView().controlSize(.small) }
                }
                Text(progress ?? label).font(.callout).foregroundStyle(.secondary)
                Text("Qwen3 Embedding 0.6B 在这台 Mac 上处理文字。安装后首次搜索时，开始为获准的内容建立索引。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let issue { Text(issue).font(.callout).foregroundStyle(.secondary) }
                if info?.state != "unsupported" {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { actions }
                        VStack(alignment: .leading, spacing: 6) { actions }
                    }
                    .controlSize(.small)
                }
            }.padding(.vertical, 12)
            HStack {
                Text("向量索引")
                Spacer(minLength: 6)
                Text(indexLabel).font(.callout).foregroundStyle(.secondary)
                Button("刷新") { start("status") }.controlSize(.small).disabled(operation != nil)
            }.padding(.vertical, 10)
        }
        .onAppear { if info == nil { start("status") } }
        .onDisappear {
            operation?.cancel()
            operation = nil
            progress = nil
        }
        .confirmationDialog("下载本机语义搜索组件？", isPresented: $confirmDownload) {
            Button("下载并安装") { start("download") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从 Hugging Face 下载 Qwen3 模型，从 GitHub 下载 llama.cpp。安装前会核验两个文件。也可选择已下载的文件夹离线导入。")
        }
    }

    @ViewBuilder private var actions: some View {
        if operation != nil {
            Button("取消") {
                operation?.cancel()
                operation = nil
                progress = nil
            }
        } else {
            if present { Button("检测可用性") { start("check") } }
            if info?.repair == true && (issue != nil || !present) {
                Button("离线修复") { start("repair") }
            }
            if !present || issue != nil {
                Button("下载组件…") { confirmDownload = true }
            }
            if !present || issue != nil || info?.legacy == true {
                Button("离线导入…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.message = "选择包含 model.gguf 和 llama.tar.gz 的文件夹。离线导入不会联网。"
                    if panel.runModal() == .OK, let folder = panel.url {
                        start("import", folder: folder)
                    }
                }
            }
        }
    }

    private func start(_ action: String, folder: URL? = nil) {
        guard operation == nil else { return }
        issue = nil
        switch action {
        case "status": progress = "正在读取状态"
        case "download": progress = "正在下载组件"
        case "import": progress = "正在导入本机文件"
        default: progress = "正在校验组件"
        }
        operation = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    progress = nil
                    operation = nil
                }
            }
            do {
                for try await event in EmbeddingJob.run(action, folder: folder) {
                    guard !Task.isCancelled else { return }
                    switch event.state {
                    case "transfer":
                        let name = event.artifact == "model.gguf" ? "模型" : "运行组件"
                        let size = ByteCountFormatter.string(fromByteCount: event.size ?? 0, countStyle: .file)
                        progress = "\(name) · 已接收 \(size)"
                    case "checking":
                        progress = "正在校验文件并检测本机服务"
                    case "failed":
                        issue = event.explanation
                    default:
                        info = event
                    }
                }
            } catch {
                if !Task.isCancelled { issue = "未能读取组件状态，请检查 PersonOS 安装。" }
            }
        }
    }
}

enum EmbeddingJob {
    struct Reply: Decodable, Sendable {
        let state: String
        let issue, artifact, index: String?
        let size: Int64?
        let done, total: Int?
        let repair, legacy: Bool?

        var explanation: String {
            switch issue {
            case "network": "下载未完成，请检查网络或改用离线导入。"
            case "busy": "另一个安装任务正在运行，请稍后刷新。"
            case "invalid": "文件未通过校验，请重新获取原始文件。"
            case "unavailable": "本机服务未通过检测，仍可按文字搜索。"
            default: "请检查文件是否完整、访问权限和剩余磁盘空间。"
            }
        }
    }

    static func run(_ action: String, folder: URL?) -> AsyncThrowingStream<Reply, Error> {
        AsyncThrowingStream { stream in
            let job = Process()
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            stream.onTermination = { _ in
                cancelled.withLock { $0 = true }
                if job.isRunning { job.terminate() }
            }
            DispatchQueue.global(qos: .utility).async {
                do {
                    guard let script = Bundle.main.url(forResource: "embedding_install",
                                                       withExtension: "py", subdirectory: "Kristal")
                    else { throw CocoaError(.fileNoSuchFile) }
                    let output = Pipe()
                    job.executableURL = WorkerRuntime.python(for: script)
                    job.arguments = ["-ISB", script.path, action, Library.support.path] +
                        (folder.map { [$0.path] } ?? [])
                    job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
                    job.standardInput = FileHandle.nullDevice
                    job.standardOutput = output
                    job.standardError = FileHandle.nullDevice
                    job.currentDirectoryURL = script.deletingLastPathComponent()
                    guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                    try job.run()
                    defer { if job.isRunning { job.terminate() } }
                    guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                    var pending = Data()
                    var finished = false
                    while true {
                        let bytes = output.fileHandleForReading.availableData
                        if bytes.isEmpty { break }
                        pending.append(bytes)
                        while let end = pending.firstIndex(of: 10) {
                            let reply = try JSONDecoder().decode(Reply.self, from: pending[..<end])
                            stream.yield(reply)
                            finished = !["transfer", "checking"].contains(reply.state)
                            pending.removeSubrange(...end)
                        }
                        guard pending.count <= 4096 else { throw CocoaError(.fileReadCorruptFile) }
                    }
                    job.waitUntilExit()
                    guard finished else { throw CocoaError(.fileReadCorruptFile) }
                    stream.finish()
                } catch {
                    stream.finish(throwing: error)
                }
            }
        }
    }
}
