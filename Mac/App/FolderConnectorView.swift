import SwiftUI

extension FolderConnector {
    convenience init() {
        self.init(directory: Library.support.appendingPathComponent("FolderConnections"),
                  scope: FolderFiles(home: FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath(),
                                     stores: [Library.support, Library.media, Library.kristal]),
                  allowed: { try await SQL.retryRead { try await LocalStore.shared.folderImportAllowed() } },
                  save: { try await LocalStore.shared.importFolderFile($0, id: $1, title: $2, digest: $3) })
    }
}

struct FolderConnectorView: View {
    @ObservedObject var connector: FolderConnector
    var initialFolder: URL? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var opened = false
    @State private var removal: FolderConnector.Entry?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "folder").font(.title2)
                Text("本地文件夹").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("连接后会保存目录及子目录中的文档、图片和常用代码文件。内容变化后自动更新，每 5 分钟核对一次。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("添加文件夹…", systemImage: "plus", action: choose)
                    .buttonStyle(.borderedProminent).disabled(connector.paused)
                Spacer()
                if !connector.folders.isEmpty {
                    Button("全部核对") { connector.refresh() }.disabled(connector.paused)
                }
            }
            if connector.paused && connector.issue.isEmpty {
                Text("文件访问已暂停，可在「授权 → 访问权限」中开启。").foregroundStyle(.secondary)
            }
            if !connector.issue.isEmpty {
                Text(connector.issue).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if connector.folders.isEmpty {
                Divider()
                Text("尚未连接文件夹").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(connector.folders) { entry in
                            Divider()
                            connection(entry)
                        }
                    }
                }
                .frame(height: min(340, CGFloat(connector.folders.count) * 152))
            }
            Text("每个目录最多 10,000 个候选文件，每个文件不超过 64 MiB。跳过隐藏项、链接、应用包、构建产物和常见凭证文件。删除源文件或断开连接后，已保存的副本仍保留。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24).frame(width: 540, alignment: .leading)
        .onAppear {
            guard !opened else { return }
            opened = true
            connector.start()
            if let initialFolder { connector.addFolder(initialFolder) }
        }
        .onDisappear { connector.dismissSelection() }
        .alert("持续同步这个文件夹？", isPresented: Binding(
            get: { connector.pending != nil },
            set: { if !$0 { connector.dismissSelection() } }
        ), presenting: connector.pending) { url in
            Button("取消", role: .cancel) {}
            Button("连接并同步") { connector.connect(url) }
        } message: { url in
            Text("\(url.path)\n\n会读取符合条件的已有文件和后续变更。无法识别所有私密内容，请确认目录范围。")
        }
        .alert("断开文件夹？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { entry in
            Button("取消", role: .cancel) {}
            Button("断开", role: .destructive) { connector.disconnect(entry.id) }
        } message: { entry in
            Text("停止读取“\(entry.name)”并移除目录授权，已保存的副本仍保留。")
        }
    }

    private func connection(_ entry: FolderConnector.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer()
                Toggle("自动同步", isOn: Binding(get: { entry.enabled },
                    set: { connector.setEnabled(entry.id, $0) }))
                    .toggleStyle(.switch).controlSize(.small).disabled(connector.paused)
            }
            if let progress = connector.progress[entry.id] {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress).monospacedDigit()
                }
            } else {
                Text("已核对 \(entry.total) 个文件 · 跳过 \(entry.skipped) 项").monospacedDigit()
                if let problem = connector.problems[entry.id] { Text(problem) }
            }
            if entry.missing > 0 {
                Text("\(entry.missing) 项已移出同步范围，本机副本保留。").foregroundStyle(.secondary)
            }
            HStack {
                Text(entry.lastSuccess.map { "上次完成 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "尚未完成核对")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("立即同步") { connector.enqueue(entry.id) }
                    .disabled(!entry.enabled || connector.paused || connector.progress[entry.id] != nil)
                Button("断开") { removal = entry }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url { connector.addFolder(url) }
    }
}
