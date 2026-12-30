import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// PhotosPicker grants access to the selected items only. Keep the temporary
/// transfer alive through review and release it on completion or cancellation.
private final class PickedOriginal: Transferable, Sendable {
    let file: URL
    private let directory: URL

    init(_ source: URL) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        file = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        do { _ = try ImportFile.digest(source, copyingTo: file) } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try PickedOriginal($0.file) }
        FileRepresentation(importedContentType: .movie) { try PickedOriginal($0.file) }
    }
}

@MainActor
private final class ImportFlow: NSObject, ObservableObject, NSOpenSavePanelDelegate {
    enum Page { case directory, guide, preparing, preview, saving, history, receipt }
    @Published var page: Page = .directory
    @Published var choice: ImportChoice = .files
    @Published var options = ImportOptions()
    @Published var plan: ImportPlan?
    @Published var receipt: ImportReceipt?
    @Published var history: [ImportReceipt] = []
    @Published var titles: [DBRow] = []
    @Published var error = ""
    @Published var status = ""
    @Published var origin: URL?
    private var photos = [PickedOriginal]()
    private var work: Task<Void, Never>?
    private var generation = 0

    var busy: Bool { page == .preparing || page == .saving }
    var atRoot: Bool { page == .directory }
    func clear() {
        generation += 1
        work?.cancel()
        work = nil
        plan = nil
        receipt = nil
        titles = []
        origin = nil
        photos = []
        error = ""
        page = .directory
    }
    func back() {
        if page == .receipt {
            showHistory()
            return
        }
        if page == .preview && choice != .files && choice != .folder {
            let selected = choice
            clear()
            select(selected)
        } else {
            clear()
        }
    }
    func select(_ selection: ImportChoice) {
        error = ""
        choice = selection
        if selection == .files || selection == .folder { pickFiles() } else { page = .guide }
    }

    // AppKit filters by the final extension only. Keep unrelated Zstandard files disabled.
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || choice.acceptsLogFile(url)
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "导入\(choice.displayName)")
        panel.prompt = String(localized: "预览")
        panel.message = choice.policy
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = true
        switch choice {
        case .wechat, .chatgpt, .folder:
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
        case .log(let agent):
            panel.showsHiddenFiles = true
            panel.canChooseDirectories = true
            let extensions = agent == .codex ? ["jsonl", "zst"] : ["jsonl"]
            panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
            panel.delegate = self
        case .format(let f):
            panel.canChooseDirectories = f == .notes || f == .mail || f == .transcript
            panel.allowsMultipleSelection = f != .health
            panel.allowedContentTypes = f.extensions.compactMap { UTType(filenameExtension: $0) }
        case .photos:
            panel.canChooseDirectories = true
            panel.allowedContentTypes = [.image, .movie]
        case .audio: panel.allowedContentTypes = [.audio]
        case .files: panel.canChooseDirectories = true
        }
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        if choice == .files && urls.count == 1 && urls.first?.hasDirectoryPath == true { choice = .folder }
        prepare(urls)
    }

    func drop(_ urls: [URL]) -> Bool {
        guard atRoot, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        choice = urls.count == 1 && urls[0].hasDirectoryPath ? .folder : .files
        prepare(urls)
        return true
    }

    func prepare(_ urls: [URL], picked: [PhotosPickerItem] = []) {
        let choice = choice
        let options = options
        page = .preparing
        status = String(localized: "正在核对资料…")
        error = ""
        generation += 1
        let current = generation
        work = Task {
            do {
                if let channel = choice.channel { try await LocalStore.shared.checkImport(channel) }
                var inputs = urls
                var kept = [PickedOriginal]()
                for (i, item) in picked.enumerated() {
                    try Task.checkCancellation()
                    let currentItem = (i + 1).formatted()
                    status = String(localized: "正在读取照片与视频 \(currentItem) / \(picked.count.formatted())")
                    guard let original = try await item.loadTransferable(type: PickedOriginal.self) else {
                        throw LocalFailure(String(localized: "无法读取所选项目，可从「照片」导出原片后选择文件。"))
                    }
                    kept.append(original)
                    inputs.append(original.file)
                }
                try Task.checkCancellation()
                let batch = try await ImportPlan.prepare(choice, inputs, store: .shared, options: options) {
                    [weak self] n, all in
                    await self?.advance(current, n, all)
                }
                guard current == generation else { return }
                photos = kept
                plan = batch
                if choice == .folder { origin = inputs.first }
                page = .preview
            } catch {
                guard current == generation else { return }
                page = choice == .files || choice == .folder ? .directory : .guide
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }
    private func advance(_ current: Int, _ n: Int, _ all: Int) {
        if generation == current { status = "\(n.formatted()) / \(all.formatted())" }
    }
    func save(_ model: PersonModel) {
        guard let batch = plan, page == .preview else { return }
        status = String(localized: "正在保存到本机…")
        error = ""
        page = .saving
        generation += 1
        let current = generation
        let retained = photos
        work = Task {
            defer {
                withExtendedLifetime(retained) {}
                if model.canPresent { model.reload() }
            }
            do {
                let result = try await batch.commit(store: model.local) { [weak self] n, all in
                    await self?.advance(current, n, all)
                }
                guard generation == current else { return }
                show(result)
            } catch {
                guard generation == current else { return }
                showHistory()
                self.error = error is CancellationError ? String(localized: "已停止。成功导入的资料已保留。") : error.localizedDescription
            }
        }
    }
    func stop() {
        if page == .saving {
            status = String(localized: "正在停止…")
            work?.cancel()
        } else {
            clear()
        }
    }
    func showHistory() {
        clear()
        page = .history
        work = Task {
            do {
                let rows = try await LocalStore.shared.importHistory()
                if !Task.isCancelled { history = rows }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func show(_ row: ImportReceipt) {
        clear()
        page = .receipt
        receipt = row
        work = Task {
            do {
                let results = try await LocalStore.shared.importedTitles(row.id)
                if !Task.isCancelled { titles = results }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private extension ImportReceipt {
    var displaySource: String {
        let choices = ImportChoice.general + ImportChoice.conversations + ImportChoice.documents + [.format(.taskFeed)]
        return choices.first { $0.name == source }?.displayName ?? source
    }

    var displayState: String {
        switch state {
        case "未完成": return String(localized: "未完成")
        case "有失败": return String(localized: "有失败")
        case "有跳过": return String(localized: "有跳过")
        case "已完成": return String(localized: "已完成")
        case "已停止": return String(localized: "已停止")
        default: return state
        }
    }
}

struct ImportCenter: View {
    let m: PersonModel
    var initial: ImportChoice? = nil
    @StateObject private var flow = ImportFlow()
    @Environment(\.dismiss) private var dismiss
    @State private var photos: [PhotosPickerItem] = []
    @State private var connect = false
    @State private var readChat = false
    @State private var started = false
    @State private var targeted = false

    private var heading: String {
        switch flow.page {
        case .directory: String(localized: "导入资料")
        case .guide: String(localized: "导入\(flow.choice.displayName)")
        case .preparing: String(localized: "检查资料")
        case .preview: String(localized: "确认导入")
        case .saving: String(localized: "正在导入")
        case .history: String(localized: "导入记录")
        case .receipt: flow.receipt?.displayState ?? String(localized: "导入详情")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                if !flow.atRoot && !flow.busy {
                    POSIconButton(symbol: "chevron.left", label: String(localized: "上一步")) { flow.back() }
                }
                Text(heading).font(.system(size: 22, weight: .semibold))
                Spacer()
                if !flow.busy {
                    POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            if !flow.error.isEmpty {
                Text(ImportMessages.display(flow.error)).foregroundStyle(POS.posTextDanger).textSelection(.enabled).lineLimit(3)
            }
            switch flow.page {
            case .directory: directory
            case .guide: guide
            case .preparing, .saving:
                VStack(spacing: 16) {
                    ProgressView()
                    Text(flow.status).monospacedDigit().foregroundStyle(Color.hint)
                    Button(String(localized: "停止")) { flow.stop() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                }.frame(maxWidth: .infinity, minHeight: 210)
            case .preview: if let plan = flow.plan { preview(plan) }
            case .history: history
            case .receipt: if let r = flow.receipt { receipt(r) }
            }
        }
        .font(.posBody).foregroundStyle(Color.ink)
        .padding(26).frame(width: 706, alignment: .leading)
        .background(Color.white)
        .interactiveDismissDisabled(flow.busy)
        .onAppear {
            if !started {
                started = true
                if let initial { flow.select(initial) }
            }
        }
        .onDisappear { flow.clear() }
        .sheet(isPresented: $connect) { FolderConnectorView(connector: m.folders, initialFolder: flow.origin) }
        .sheet(isPresented: $readChat) { WeChatMessages(link: m.wechat, imported: true) }
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                ForEach(ImportChoice.general) { item in
                    Button {
                        flow.select(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Image(systemName: item.symbol).font(.system(size: 23)).frame(height: 28).padding(.bottom, 6)
                            Text(item.displayName).font(.system(size: 15, weight: .medium))
                            Text(item.hint).font(.posControl).foregroundStyle(Color.hint).lineLimit(1)
                        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.soft, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(ImportButton())
                }
            }
            HStack(alignment: .top, spacing: 21) {
                group(String(localized: "聊天与通信"), ImportChoice.conversations)
                Divider().frame(height: 187)
                group(String(localized: "资料与记录"), ImportChoice.documents)
            }
            HStack {
                Text(targeted ? String(localized: "松开以预览") : String(localized: "可将文件或文件夹拖到这里，仅导入一次"))
                    .font(.posControl).foregroundStyle(Color.hint)
                Spacer()
                Button(String(localized: "导入记录")) { flow.showHistory() }.buttonStyle(.plain).fontWeight(.medium)
            }
        }.contentShape(Rectangle())
            .overlay(
                RoundedRectangle(cornerRadius: 14).strokeBorder(targeted ? Color.iris : .clear, lineWidth: 2)
                    .allowsHitTesting(false)
            )
            .dropDestination(for: URL.self) { urls, _ in
                flow.drop(urls)
            } isTargeted: {
                targeted = $0
            }
    }

    private func group(_ name: String, _ choices: [ImportChoice]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).foregroundStyle(Color.hint).font(.posControl)
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], alignment: .leading, spacing: 2) {
                ForEach(choices) { c in
                    Button {
                        flow.select(c)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: c.symbol).font(.system(size: 16)).frame(width: 21)
                            Text(c.displayName).lineLimit(1).minimumScaleFactor(0.82)
                        }.frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
                            .padding(.horizontal, 5).contentShape(Rectangle())
                    }.buttonStyle(ImportButton())
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var guide: some View {
        Text(flow.choice.policy).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        if flow.choice == .format(.health) {
            health
        }
        HStack {
            if flow.choice == .photos {
                PhotosPicker(
                    selection: $photos, maxSelectionCount: 200, matching: .any(of: [.images, .videos]),
                    preferredItemEncoding: .current
                ) {
                    Label(String(localized: "从照片图库选取"), systemImage: "photo.on.rectangle")
                }.buttonStyle(POSChoice(primary: true))
                    .onChange(of: photos) { _, items in
                        if !items.isEmpty {
                            photos = []
                            flow.prepare([], picked: items)
                        }
                    }
            }
            Spacer()
            Button(flow.choice == .photos ? String(localized: "从 Finder 选择…") : flow.choice == .audio ? String(localized: "选择录音…") : String(localized: "选择导出资料…")) {
                flow.pickFiles()
            }
            .disabled(flow.choice == .format(.health) && flow.options.metrics.isEmpty)
            .buttonStyle(POSChoice(primary: flow.choice != .photos))
        }
    }

    private var health: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Stepper(String(localized: "最近 \(flow.options.healthDays.formatted()) 天"), value: $flow.options.healthDays, in: 1...31)
                Spacer()
                Toggle(
                    String(localized: "指定截止日"),
                    isOn: Binding(get: { flow.options.through != nil }, set: { flow.options.through = $0 ? Date() : nil }))
                if flow.options.through != nil {
                    DatePicker(
                        "", selection: Binding(get: { flow.options.through ?? Date() }, set: { flow.options.through = $0 }),
                        displayedComponents: .date
                    ).labelsHidden()
                }
            }
            LazyVGrid(
                columns: [.init(.flexible(), alignment: .leading), .init(.flexible(), alignment: .leading)], spacing: 9
            ) {
                ForEach(ImportFormat.HealthMetric.allCases, id: \.self) { metric in
                    Toggle(
                        metric.displayTitle,
                        isOn: Binding(
                            get: { flow.options.metrics.contains(metric) },
                            set: { on in
                                if on { flow.options.metrics.insert(metric) } else { flow.options.metrics.remove(metric) }
                            }))
                }
            }
            Text(String(localized: "默认以所选指标的最新记录日结束。仅勾选的汇总会进入可搜索的资料库。")).font(.posControl).foregroundStyle(Color.hint)
        }
    }

    private func counts(_ added: Int, _ changed: Int, _ duplicates: Int, _ skipped: Int) -> some View {
        HStack(spacing: 20) {
            Text(String(localized: "新增 \(added.formatted())"))
            Text(String(localized: "更新 \(changed.formatted())"))
            Text(String(localized: "已存在 \(duplicates.formatted())"))
            Text(String(localized: "跳过 \(skipped.formatted())"))
            Spacer(minLength: 0)
        }.monospacedDigit().padding(14).background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func preview(_ plan: ImportPlan) -> some View {
        Text(plan.choice.policy).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        if let (_, info) = plan.wechat { Text(String(localized: "微信 · \(info.chats.formatted()) 个会话，按消息统计，聊天名称或类型变更另计 1 项。")) }
        counts(plan.newCount, plan.changed, plan.duplicates, plan.skipped)
        if !plan.issue.isEmpty { Text(ImportMessages.display(plan.issue)).font(.posControl).foregroundStyle(Color.hint).lineLimit(2) }
        if !plan.rows.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(plan.rows.prefix(100), id: \.capture.id) { entry in
                        HStack {
                            Text(entry.updating ? String(localized: "更新") : String(localized: "新增")).foregroundStyle(Color.hint).font(.posControl)
                            Text(entry.capture.title).lineLimit(1).truncationMode(.middle)
                            Spacer()
                        }
                    }
                    if plan.total > 100 {
                        let remaining = (plan.total - 100).formatted()
                        Text(String(localized: "另有 \(remaining) 条")).foregroundStyle(Color.hint)
                    }
                }
            }.frame(height: min(172, CGFloat(plan.rows.count) * 29))
        } else if plan.total == 0 {
            Text(String(localized: "全部内容已存在，无需重复导入。"))
        }
        HStack {
            if flow.origin != nil {
                Button(String(localized: "持续同步这个文件夹…")) { connect = true }.buttonStyle(POSChoice())
            }
            Spacer()
            if plan.total > 0 {
                Button(String(localized: "导入 \(plan.total.formatted()) 项")) { flow.save(m) }.buttonStyle(POSChoice(primary: true))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(String(localized: "完成")) { dismiss() }.buttonStyle(POSChoice(primary: true))
            }
        }
    }

    private var history: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if flow.history.isEmpty { Text(String(localized: "还没有导入记录")).foregroundStyle(Color.hint).padding(32) }
                ForEach(flow.history) { r in
                    Button {
                        flow.show(r)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(r.displaySource + " · " + r.displayState).fontWeight(.medium)
                                Text(r.started.formatted(date: .numeric, time: .shortened)).font(.posMeta).foregroundStyle(
                                    Color.hint)
                            }
                            Spacer()
                            Text(String(localized: "新增 \(r.added.formatted()) · 更新 \(r.updated.formatted())")).font(.posControl)
                            Image(systemName: "chevron.right").foregroundStyle(Color.hint)
                        }.contentShape(Rectangle()).padding(10)
                    }.buttonStyle(ImportButton())
                    Rule()
                }
            }
        }.frame(height: 310)
    }

    @ViewBuilder private func receipt(_ r: ImportReceipt) -> some View {
        Text(r.displaySource + " · " + r.started.formatted(date: .numeric, time: .shortened)).foregroundStyle(Color.hint)
        counts(r.added, r.updated, r.duplicates, r.skipped)
        if r.failed > 0 { Text(String(localized: "未能保存 \(r.failed.formatted()) 项")).foregroundStyle(POS.posTextDanger) }
        if !r.issue.isEmpty { Text(ImportMessages.display(r.issue)).font(.posControl).foregroundStyle(Color.hint).lineLimit(3) }
        if !flow.titles.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(flow.titles, id: \.values) { row in
                        Button(row["title"]) {
                            dismiss()
                            Task { @MainActor in
                                await Task.yield()
                                if m.canPresent { m.open(row["id"]) }
                            }
                        }.buttonStyle(.plain).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(height: min(176, CGFloat(flow.titles.count) * 25))
            if r.added + r.updated > 100 { Text(String(localized: "仅显示前 100 条可用原件")).font(.posMeta).foregroundStyle(Color.hint) }
        }
        HStack {
            if r.source == ImportChoice.wechat.name && WeChatImport.available {
                Button(String(localized: "查看本机导入的微信消息")) { readChat = true }.buttonStyle(POSChoice())
            }
            Button(String(localized: "导入记录")) { flow.showHistory() }.buttonStyle(POSChoice())
            Spacer()
            Button(String(localized: "完成")) { dismiss() }.buttonStyle(POSChoice(primary: true))
        }
    }
}

private struct ImportButton: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.soft.opacity(hovered ? 0.78 : 0), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 9).fill(
                    Color.ink.opacity(configuration.isPressed ? 0.07 : hovered ? 0.035 : 0)
                ).allowsHitTesting(false)
            )
            .onHover { hovered = $0 }
    }
}
