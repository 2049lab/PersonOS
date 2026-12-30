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
                POSIconButton(symbol: "arrow.clockwise", label: String(localized: "重新读取知识卡片")) {
                    Task { await shelf.loadCards() }
                }
            }
            POSIconButton(symbol: "square.and.arrow.down", label: String(localized: "导入知识卡片")) {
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
        panel.message = String(localized: "选择知识卡片 JSONL 文件。导入前会校验卡片和来源。")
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
            Text(empty ? String(localized: "卡片已是最新") : String(localized: "导入知识卡片")).font(.posSection)
            Text(verbatim: input.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                .help(input.url.lastPathComponent).foregroundStyle(POS.posTextMuted)
            Text(String(localized: "新增 \(input.plan.added.formatted()) 张，更新 \(changes.count.formatted()) 张。其他卡片保留。"))
            if !changes.isEmpty {
                Text(String(localized: "以下卡片的正文和原件会更新，引用它们的知识库将显示新版。")).foregroundStyle(.secondary)
                List(changes.indices, id: \.self) { Text(verbatim: changes[$0]) }.frame(height: 165)
            }
            HStack {
                Spacer()
                Button(empty ? String(localized: "完成") : String(localized: "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                if !empty {
                    Button(String(localized: "确认导入")) {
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
    let methods: ResearchMethods?
    @Binding var showingMethods: Bool
    let openReference: (SessionReadings.Reference) -> Void
    @State private var pending: KnowledgeImport?
    @State private var browsing = false
    @State private var readerFindFocus = 0

    var body: some View {
        let window = lens.collectionInterval.map { KnowledgeCardWindow($0, catalog: shelf.catalog, library: shelf.library) }
        VStack(spacing: POS.posSpace8) {
            if let outline = shelf.outline {
                if window != nil {
                    Text(String(localized: "编辑完整知识库，包含所选时间以外的卡片。")).font(.posMeta).foregroundStyle(POS.posTextMuted)
                }
                KnowledgeLibraryEditor(shelf: shelf, original: outline.original, draft: outline)
                    .id(outline.id).posCanvas()
            } else {
                if methods != nil || !shelf.catalog.isEmpty || !shelf.libraries.isEmpty {
                    KnowledgeLibraryBar(shelf: shelf, window: window,
                                        methodCount: methods?.series.count, showingMethods: $showingMethods) { browsing = $0 }
                    if !showingMethods, let window, window.visible > 0 {
                        Text(window.undated == 0 ? String(localized: "截至所选日期已收录 · 正文为当前版本") :
                             String(localized: "截至所选日期已收录 · 正文为当前版本，另有 \(window.undated.formatted()) 张收录时间未知，可在「全部」中查看。"))
                            .font(.posMeta).foregroundStyle(POS.posTextMuted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, POS.posSpace8)
                    }
                }
                if !showingMethods, let error = shelf.cardsError, shelf.cardsJSON != nil {
                    HStack(spacing: POS.posSpace12) {
                        Text(error).foregroundStyle(POS.posTextDanger).textSelection(.enabled)
                        Spacer()
                        reload
                    }.font(.posControl).padding(.horizontal, POS.posSpace8)
                }
                if showingMethods, let methods {
                    ResearchMethodReader(methods: methods, findFocus: shelf.findFocus, open: openReference)
                } else {
                    reader(window).frame(maxWidth: .infinity, maxHeight: .infinity).posCanvas()
                }
            }
        }
        .sheet(item: $pending) { KnowledgeImportConfirmation(shelf: shelf, input: $0) }
        .task { if shelf.cardsJSON == nil && shelf.outline == nil { await shelf.loadCards() } }
        .onChange(of: shelf.findFocus) {
            if shelf.outline == nil && !browsing && !showingMethods { readerFindFocus += 1 }
        }
        .onDisappear { shelf.targetCard = nil }
    }

    private var reload: some View {
        Button(String(localized: "重新读取")) { Task { await shelf.loadCards() } }.buttonStyle(POSChoice()).disabled(shelf.cardsLoading)
    }

    @ViewBuilder private func reader(_ window: KnowledgeCardWindow?) -> some View {
        if let data = shelf.cardsJSON {
            if let window, window.visible == 0 {
                ContentUnavailableView {
                    Label(String(localized: "这段时间没有收录的卡片"), systemImage: "calendar")
                } description: {
                    Text(window.undated > 0 ? String(localized: "\(window.undated.formatted()) 张卡片缺少收录时间，请切换到「全部」查看。") :
                        String(localized: "请选择其他日期或切换到「全部」。"))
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
            ProgressView(String(localized: "正在读取知识卡片")).controlSize(.small)
        } else if let error = shelf.cardsError {
            ContentUnavailableView {
                Label(String(localized: "暂时无法读取知识卡片"), systemImage: "exclamationmark.circle")
            } description: {
                Text(error).textSelection(.enabled)
            } actions: { reload }
        } else if let book = shelf.library {
            ContentUnavailableView {
                Label(String(localized: "当前知识库暂无可读卡片"), systemImage: "books.vertical")
            } description: {
                Text(String(localized: "已保留原有引用。可以浏览其他卡片，或为这个知识库添加卡片。"))
            } actions: {
                Button(String(localized: "查看全部卡片")) { Task { await shelf.select(nil) } }.buttonStyle(POSChoice())
                if !shelf.catalog.isEmpty {
                    Button(String(localized: "编辑知识库")) { shelf.outline = KnowledgeOutline(shelf: shelf, original: book) }
                        .buttonStyle(POSChoice(primary: true))
                }
            }
        } else {
            VStack(spacing: POS.posSpace12) {
                POInsightSymbol(icon: "rectangle.stack", fill: POS.posEventNote, side: 48)
                Text(String(localized: "还没有知识卡片")).font(.posSection)
                Text(String(localized: "导入 JSONL 文件后，可以按主题阅读卡片，或将卡片整理成知识库。"))
                    .font(.posBody).foregroundStyle(POS.posTextMuted)
                    .multilineTextAlignment(.center).frame(maxWidth: 310)
                Button(String(localized: "导入知识卡片")) { KnowledgeImport.choose(shelf) { pending = $0 } }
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
            ContentUnavailableView(String(localized: "卡片筛选失败，请重新读取"), systemImage: "exclamationmark.triangle")
        } else {
            ProgressView(String(localized: "正在筛选知识卡片")).controlSize(.small).task {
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
            view.loadHTMLString(String(localized: "缺少卡片阅读组件，请重新安装应用。"), baseURL: nil)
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

    // Only app controls cross this boundary. Card content and identifiers stay verbatim.
    private static let interface: [String: String] = [
        "title": String(localized: "知识"),
        "canvas": String(localized: "三维知识星云。全景拖动旋转，近景拖动平移，滚轮缩放。按住 Option 拖动可旋转，按住 Shift 拖动可平移。点击主题靠近，点击星点阅读，也可以搜索卡片。"),
        "overview": String(localized: "返回星云全景"),
        "overviewHint": String(localized: "回到全景 · 按住 ⌥ 拖动旋转，按住 Shift 拖动平移"),
        "search": String(localized: "搜索知识"),
        "appearance": String(localized: "星云外观"),
        "system": String(localized: "跟随系统"),
        "light": String(localized: "浅色"),
        "dark": String(localized: "深色"),
        "pause": String(localized: "暂停旋转"),
        "spin": String(localized: "开始旋转"),
        "zoomOut": String(localized: "缩小"),
        "zoomIn": String(localized: "放大"),
        "fit": String(localized: "回到全景"),
        "cards": String(localized: "知识卡片"),
        "jump": String(localized: "跳转到卡片章节"),
        "expand": String(localized: "展开阅读"),
        "collapse": String(localized: "收起阅读"),
        "close": String(localized: "关闭 · Esc"),
        "closeCard": String(localized: "关闭卡片"),
        "other": String(localized: "其他"),
        "pan": String(localized: "平移"),
        "rotate": String(localized: "旋转"),
        "noMatch": String(localized: "没有匹配的知识"),
        "galaxy": String(localized: "知识星云"),
        "compare": String(localized: "对照"),
        "sources": String(localized: "参考资料"),
        "related": String(localized: "对照阅读"),
        "original": String(localized: "原文"),
        "requiresData": String(localized: "含数据要求"),
        "start": String(localized: "从头阅读"),
        "formula": String(localized: "计算公式"),
        "chart": String(localized: "图表"),
        "missing": String(localized: "这张卡片已不在当前集合中"),
        "example": String(localized: "合成示例"),
        "teaching": String(localized: "教学示例"),
        "daily": String(localized: "合成日线"),
        "day": String(localized: "日序"),
        "yuan": String(localized: "元"),
        "lotsAD": String(localized: "A–D · 手数"),
        "lotsEH": String(localized: "E–H · 手数"),
        "period": String(localized: "时段 · 每格 30 分钟"),
        "volume": String(localized: "成交量 · 手"),
        "topics": String(localized: "主题数"),
        "items": String(localized: "卡片数"),
        "links": String(localized: "关联数"),
    ]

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
            let language = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
            webView.callAsyncJavaScript("window.showKnowledge(json, target, labels, language)",
                arguments: ["json": data, "target": initialID, "labels": CardWebReader.interface,
                            "language": language], in: nil, in: .page) { result in
                switch result {
                case .success:
                    self.ready = true
                    if self.pendingFind { self.find(in: webView) }
                    else if self.target != initialID { self.open(self.target, in: webView) }
                case .failure:
                    webView.loadHTMLString(String(localized: "卡片未能显示，请重新读取或检查卡片格式。"), baseURL: nil)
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
                panel.message = String(localized: "请选择包含以下相对路径的文件夹。仅在访达中显示该文件。\n\(source.path)")
                panel.prompt = String(localized: "在访达中显示")
                panel.beginSheetModal(for: window) { response in
                    guard response == .OK, let root = panel.url else { return }
                    guard let file = source.resolve(in: root) else {
                        let alert = NSAlert()
                        alert.messageText = String(localized: "所选文件夹中找不到可显示的文件")
                        alert.informativeText = String(localized: "请核对相对路径。文件和沿途目录都不能是符号链接。")
                        alert.beginSheetModal(for: window)
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
        }
    }
}
