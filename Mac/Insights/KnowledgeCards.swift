import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct KnowledgeCardActions: View {
    @ObservedObject var shelf: KnowledgeShelf
    @State private var pending: Pending?
    struct Pending: Identifiable {
        let id = UUID()
        let url: URL
        let plan: KristalLibrary.ImportPlan
    }

    var body: some View {
        HStack(spacing: 8) {
            if shelf.cardsLoading {
                ProgressView().controlSize(.small)
            } else {
                POSIconButton(symbol: "arrow.clockwise", label: "重新读取知识卡片") {
                    Task { await shelf.loadCards() }
                }
                POSIconButton(symbol: "square.and.arrow.down", label: "导入知识卡片") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
                    panel.message = "选择知识卡片 JSONL 文件。导入前会校验卡片和来源。"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    Task {
                        if let plan = await shelf.preview(url) { pending = Pending(url: url, plan: plan) }
                    }
                }
            }
        }
        .sheet(item: $pending) { input in
            let changes = input.plan.updates
            let empty = changes.isEmpty && input.plan.added == 0
            VStack(alignment: .leading, spacing: 14) {
                Text(empty ? "卡片已是最新" : "导入知识卡片").font(.posSection)
                Text(input.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text("新增 \(input.plan.added) 张，更新 \(changes.count) 张。其他卡片保留。")
                if !changes.isEmpty {
                    Text("以下卡片的正文和原件会更新，引用它们的知识库将显示新版。").foregroundStyle(.secondary)
                    List(changes.indices, id: \.self) { Text(changes[$0]) }.frame(height: 165)
                }
                HStack {
                    Spacer()
                    Button(empty ? "完成" : "取消") { pending = nil }.keyboardShortcut(.cancelAction)
                    if !empty {
                        Button("确认导入") {
                            pending = nil
                            Task { await shelf.add(input.url, plan: input.plan) }
                        }.buttonStyle(POSChoice(primary: true))
                    }
                }
            }.padding(22).frame(width: 460)
        }
    }
}

struct KnowledgeCardCollection: View {
    @ObservedObject var shelf: KnowledgeShelf

    var body: some View {
        VStack(spacing: 8) {
            if let outline = shelf.outline {
                KnowledgeLibraryEditor(shelf: shelf, original: outline.original, draft: outline)
                    .id(outline.id).posCanvas()
            } else {
              if !shelf.catalog.isEmpty || !shelf.libraries.isEmpty {
                  KnowledgeLibraryBar(shelf: shelf)
              }
              if let error = shelf.cardsError {
                  Text(error).font(.posControl).foregroundStyle(POS.posTextDanger)
              }
              Group {
                if let data = shelf.cardsJSON {
                    CardWebReader(json: data, initialID: shelf.targetCard ?? "", findFocus: shelf.findFocus)
                        .id(shelf.cardsRevision)
                } else if shelf.cardsLoading {
                    ProgressView("正在读取知识卡片")
                } else if shelf.library != nil {
                    ContentUnavailableView("当前知识库暂无可读卡片", systemImage: "books.vertical",
                        description: Text("可切换到全部卡片，或编辑知识库。"))
                } else {
                    ContentUnavailableView("还没有知识卡片", systemImage: "rectangle.stack",
                        description: Text("从右上角导入知识卡片 JSONL 文件。"))
                }
              }.frame(maxWidth: .infinity, maxHeight: .infinity).posCanvas()
            }
        }
        .task { if shelf.cardsJSON == nil { await shelf.loadCards() } }
        .onDisappear { shelf.targetCard = nil }
    }
}

struct CardWebReader: NSViewRepresentable {
    let json: String
    let initialID: String
    let findFocus: Int

    func makeCoordinator() -> Coordinator { Coordinator(json, initialID, findFocus) }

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
        guard context.coordinator.findFocus != findFocus else { return }
        context.coordinator.findFocus = findFocus
        view.window?.makeFirstResponder(view)
        view.evaluateJavaScript("window.findKnowledge?.()")
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let data, initialID: String

        var appearance: NSKeyValueObservation?
        var findFocus: Int

        init(_ data: String, _ target: String, _ findFocus: Int) {
            self.findFocus = findFocus
            self.data = data
            initialID = target
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView.url?.lastPathComponent == "cards.html" else { return }
            webView.callAsyncJavaScript("window.showKnowledge(json, target)",
                arguments: ["json": data, "target": initialID], in: nil, in: .page) { result in
                if case .failure(let error) = result {
                    NSLog("Knowledge reader failed: %@", error.localizedDescription)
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
            } else if url.scheme == "personos-source", url.host == "qpp" {
                let root = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("project/quant/quant-platform-pro").resolvingSymlinksInPath()
                let file = root.appendingPathComponent(url.path).resolvingSymlinksInPath().standardizedFileURL
                guard file.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: file.path) else {
                    NSSound.beep()
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }
}
