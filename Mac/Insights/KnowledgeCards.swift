import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct KnowledgeCardActions: View {
    @ObservedObject var shelf: KnowledgeShelf
    @State private var pending: KnowledgeImport?

    var body: some View {
        HStack(spacing: POS.posSpace8) {
            if shelf.cardsLoading {
                ProgressView().controlSize(.small).frame(width: POS.posSizeBadge)
            } else {
                POSIconButton(symbol: "arrow.clockwise", label: "重新读取知识卡片") {
                    Task { await shelf.loadCards() }
                }
            }
            POSIconButton(symbol: "square.and.arrow.down", label: "导入知识卡片") {
                KnowledgeImport.choose(shelf) { pending = $0 }
            }.disabled(shelf.cardsLoading)
        }
        .sheet(item: $pending) { KnowledgeImportConfirmation(shelf: shelf, input: $0) }
    }
}

private struct KnowledgeImport: Identifiable {
    let id = UUID()
    let url: URL
    let plan: KristalLibrary.ImportPlan

    @MainActor static func choose(_ shelf: KnowledgeShelf, present: @escaping (KnowledgeImport) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
        panel.message = "选择知识卡片 JSONL 文件。导入前会校验卡片和来源。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if let plan = await shelf.preview(url) { present(KnowledgeImport(url: url, plan: plan)) }
        }
    }
}

private struct KnowledgeImportConfirmation: View {
    let shelf: KnowledgeShelf
    let input: KnowledgeImport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let changes = input.plan.updates
        let empty = changes.isEmpty && input.plan.added == 0
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            Text(empty ? "卡片已是最新" : "导入知识卡片").font(.posSection)
            Text(verbatim: input.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                .help(input.url.lastPathComponent).foregroundStyle(POS.posTextMuted)
            Text("新增 \(input.plan.added) 张，更新 \(changes.count) 张。其他卡片保留。")
            if !changes.isEmpty {
                Text("以下卡片的正文和原件会更新，引用它们的知识库将显示新版。").foregroundStyle(.secondary)
                List(changes.indices, id: \.self) { Text(verbatim: changes[$0]) }.frame(height: 165)
            }
            HStack {
                Spacer()
                Button(empty ? "完成" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if !empty {
                    Button("确认导入") {
                        dismiss()
                        Task { await shelf.add(input.url, plan: input.plan) }
                    }.buttonStyle(POSChoice(primary: true))
                }
            }
        }.padding(POS.posSpace24).frame(width: 460)
    }
}

struct KnowledgeCardCollection: View {
    @ObservedObject var shelf: KnowledgeShelf
    var lens = MemoryLens()
    @State private var pending: KnowledgeImport?
    @State private var browsing = false
    @State private var readerFindFocus = 0

    var body: some View {
        let window = lens.collectionInterval.map { KnowledgeCardWindow($0, catalog: shelf.catalog, library: shelf.library) }
        VStack(spacing: POS.posSpace8) {
            if let outline = shelf.outline {
                if window != nil {
                    Text("编辑完整知识库，包含所选时间以外的卡片。").font(.posMeta).foregroundStyle(POS.posTextMuted)
                }
                KnowledgeLibraryEditor(shelf: shelf, original: outline.original, draft: outline)
                    .id(outline.id).posCanvas()
            } else {
                if !shelf.catalog.isEmpty || !shelf.libraries.isEmpty {
                    KnowledgeLibraryBar(shelf: shelf, window: window) { browsing = $0 }
                    if let window, window.visible > 0 {
                        Text("截至所选日期已收录 · 正文为当前版本" +
                             (window.undated == 0 ? "" : "，另有 \(window.undated) 张收录时间未知，可在「全部」中查看。"))
                            .font(.posMeta).foregroundStyle(POS.posTextMuted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, POS.posSpace8)
                    }
                }
                if let error = shelf.cardsError, shelf.cardsJSON != nil {
                    HStack(spacing: POS.posSpace12) {
                        Text(error).foregroundStyle(POS.posTextDanger).textSelection(.enabled)
                        Spacer()
                        reload
                    }.font(.posControl).padding(.horizontal, POS.posSpace8)
                }
                reader(window).frame(maxWidth: .infinity, maxHeight: .infinity).posCanvas()
            }
        }
        .sheet(item: $pending) { KnowledgeImportConfirmation(shelf: shelf, input: $0) }
        .task { if shelf.cardsJSON == nil && shelf.outline == nil { await shelf.loadCards() } }
        .onChange(of: shelf.findFocus) {
            if shelf.outline == nil && !browsing { readerFindFocus += 1 }
        }
        .onDisappear { shelf.targetCard = nil }
    }

    private var reload: some View {
        Button("重新读取") { Task { await shelf.loadCards() } }.buttonStyle(POSChoice()).disabled(shelf.cardsLoading)
    }

    @ViewBuilder private func reader(_ window: KnowledgeCardWindow?) -> some View {
        if let data = shelf.cardsJSON {
            if let window, window.visible == 0 {
                ContentUnavailableView {
                    Label("这段时间没有收录的卡片", systemImage: "calendar")
                } description: {
                    Text(window.undated > 0 ? "\(window.undated) 张卡片缺少收录时间，请切换到「全部」查看。" :
                        "请选择其他日期或切换到「全部」。")
                }
            } else if let window, window.visible < (shelf.library?.cardIDs.count ?? shelf.catalog.count) {
                FilteredCardReader(json: data, window: window, initialID: shelf.targetCard ?? "",
                                   cardRequest: shelf.cardRequest, findFocus: readerFindFocus)
                    .id(shelf.cardsRevision).id(lens.key)
            } else {
                CardWebReader(json: data, initialID: shelf.targetCard ?? "",
                              cardRequest: shelf.cardRequest, findFocus: readerFindFocus)
                    .id(shelf.cardsRevision)
            }
        } else if shelf.cardsLoading {
            ProgressView("正在读取知识卡片").controlSize(.small)
        } else if let error = shelf.cardsError {
            ContentUnavailableView {
                Label("暂时无法读取知识卡片", systemImage: "exclamationmark.circle")
            } description: {
                Text(error).textSelection(.enabled)
            } actions: { reload }
        } else if let book = shelf.library {
            ContentUnavailableView {
                Label("当前知识库暂无可读卡片", systemImage: "books.vertical")
            } description: {
                Text("已保留原有引用。可以浏览其他卡片，或为这个知识库添加卡片。")
            } actions: {
                Button("查看全部卡片") { Task { await shelf.select(nil) } }.buttonStyle(POSChoice())
                if !shelf.catalog.isEmpty {
                    Button("编辑知识库") { shelf.outline = KnowledgeOutline(shelf: shelf, original: book) }
                        .buttonStyle(POSChoice(primary: true))
                }
            }
        } else {
            VStack(spacing: POS.posSpace12) {
                POInsightSymbol(icon: "rectangle.stack", fill: POS.posEventNote, side: 48)
                Text("还没有知识卡片").font(.posSection)
                Text("导入 JSONL 文件后，可以按主题阅读卡片，或将卡片整理成知识库。")
                    .font(.posBody).foregroundStyle(POS.posTextMuted)
                    .multilineTextAlignment(.center).frame(maxWidth: 310)
                Button("导入知识卡片") { KnowledgeImport.choose(shelf) { pending = $0 } }
                    .buttonStyle(POSChoice(primary: true)).padding(.top, POS.posSpace4)
            }.padding(POS.posSpace24)
        }
    }
}

private struct FilteredCardReader: View {
    let json: String
    let window: KnowledgeCardWindow
    let initialID: String
    let cardRequest: Int
    let findFocus: Int
    @State private var filtered: String?
    @State private var failed = false

    var body: some View {
        if let filtered {
            CardWebReader(json: filtered, initialID: window.ids.contains(initialID) ? initialID : "",
                          cardRequest: cardRequest, findFocus: findFocus)
        } else if failed {
            ContentUnavailableView("卡片筛选失败，请重新读取", systemImage: "exclamationmark.triangle")
        } else {
            ProgressView("正在筛选知识卡片").controlSize(.small).task {
                do {
                    let filter = Task.detached(priority: .userInitiated) { [window, json] in
                        try window.filter(json)
                    }
                    let result = try await withTaskCancellationHandler(operation: { try await filter.value },
                                                                       onCancel: { filter.cancel() })
                    if !Task.isCancelled { filtered = result }
                } catch { if !Task.isCancelled { failed = true } }
            }
        }
    }
}

struct CardWebReader: NSViewRepresentable {
    let json: String
    let initialID: String
    let cardRequest: Int
    let findFocus: Int

    func makeCoordinator() -> Coordinator { Coordinator(json, initialID, cardRequest, findFocus) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        // The workspace window forces Aqua. Let only this reader follow the system.
        context.coordinator.appearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) {
            [weak view] app, _ in
            MainActor.assumeIsolated { view?.appearance = app.effectiveAppearance }
        }
        guard let file = Bundle.main.url(forResource: "cards", withExtension: "html", subdirectory: "Kristal")
        else {
            view.loadHTMLString("缺少卡片阅读组件，请重新安装应用。", baseURL: nil)
            return view
        }
        view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.cardRequest != cardRequest {
            context.coordinator.cardRequest = cardRequest
            context.coordinator.open(initialID, in: view)
        }
        guard context.coordinator.findFocus != findFocus else { return }
        context.coordinator.findFocus = findFocus
        context.coordinator.find(in: view)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let data: String
        private var target: String
        var cardRequest: Int

        var appearance: NSKeyValueObservation?
        var findFocus: Int
        private var ready = false
        private var pendingFind = false

        @MainActor func find(in view: WKWebView) {
            guard ready else { pendingFind = true; return }
            pendingFind = false
            view.window?.makeFirstResponder(view)
            view.evaluateJavaScript("window.findKnowledge?.()")
        }

        @MainActor func open(_ id: String, in view: WKWebView) {
            guard !id.isEmpty else { return }
            target = id
            pendingFind = false
            guard ready else { return }
            // Data remains scoped to this edition and date range. Only the opaque ID crosses again.
            view.callAsyncJavaScript("window.openKnowledge(target)", arguments: ["target": id],
                                     in: nil, in: .page) { [weak view] result in
                if case .failure = result, self.target == id { view?.reload() }
            }
        }

        init(_ data: String, _ target: String, _ cardRequest: Int, _ findFocus: Int) {
            self.findFocus = findFocus
            self.data = data
            self.target = target
            self.cardRequest = cardRequest
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView.url?.lastPathComponent == "cards.html" else { return }
            ready = false
            let initialID = target
            webView.callAsyncJavaScript("window.showKnowledge(json, target)",
                arguments: ["json": data, "target": initialID], in: nil, in: .page) { result in
                switch result {
                case .success:
                    self.ready = true
                    if self.pendingFind { self.find(in: webView) }
                    else if self.target != initialID { self.open(self.target, in: webView) }
                case .failure:
                    webView.loadHTMLString("卡片未能显示，请重新读取或检查卡片格式。", baseURL: nil)
                }
            }
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            let page = Bundle.main.url(forResource: "cards", withExtension: "html", subdirectory: "Kristal")
            if url.scheme == "about" || (url.isFileURL && url.path == page?.path) {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            guard action.navigationType == .linkActivated else { return }
            if url.scheme == "https" || url.scheme == "http" {
                NSWorkspace.shared.open(url)
            } else if let source = KnowledgeSource(url), let window = view.window {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.resolvesAliases = false
                panel.message = "请选择包含以下相对路径的文件夹。仅在访达中显示该文件。\n\(source.path)"
                panel.prompt = "在访达中显示"
                panel.beginSheetModal(for: window) { response in
                    guard response == .OK, let root = panel.url else { return }
                    guard let file = source.resolve(in: root) else {
                        let alert = NSAlert()
                        alert.messageText = "所选文件夹中找不到可显示的文件"
                        alert.informativeText = "请核对相对路径。文件和沿途目录都不能是符号链接。"
                        alert.beginSheetModal(for: window)
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
        }
    }
}
