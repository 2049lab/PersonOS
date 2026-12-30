import SwiftUI
import WebKit

/// Load only bundled code. The Markdown is a function argument, never a web page or a script.
struct ArticleReader: NSViewRepresentable {
    let text: String
    let query: String

    func makeCoordinator() -> Coordinator { Coordinator(text: text, query: query) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        context.coordinator.load(view)
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        private let text, query: String
        private let reader: URL? = {
            #if PERSONOS_NODE
            // Never resolve a CLI reader relative to its caller's working directory.
            guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
            let file = executable.deletingLastPathComponent().appendingPathComponent("Resources/Browser/reader.html")
            return FileManager.default.isReadableFile(atPath: file.path) ? file : nil
            #else
            return Bundle.main.url(forResource: "reader", withExtension: "html", subdirectory: "Browser")
            #endif
        }()

        init(text: String, query: String) { self.text = text; self.query = query }

        func load(_ view: WKWebView) {
            guard let reader else { fallback(view); return }
            view.loadFileURL(reader, allowingReadAccessTo: reader.deletingLastPathComponent())
        }

        private func fallback(_ view: WKWebView) {
            view.load(Data(text.utf8), mimeType: "text/plain", characterEncodingName: "utf-8",
                      baseURL: URL(string: "about:blank")!)
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            guard view.url?.path == reader?.path, reader != nil else { return }
            view.callAsyncJavaScript("clipReader.render(document.querySelector('article'), body)",
                                    arguments: ["body": text], in: nil, in: .page) { [weak self, weak view] result in
                guard let self, let view else { return }
                if case .failure = result { self.fallback(view); return }
                if !self.query.isEmpty { view.find(self.query, configuration: WKFindConfiguration()) { _ in } }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load(webView) }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if url.absoluteString == "about:blank" || (url.isFileURL && url.path == reader?.path) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated, ["http","https"].contains(url.scheme),
                   url.host != nil, url.user == nil, url.password == nil { NSWorkspace.shared.open(url) }
            }
        }
    }
}

struct ArticleContent: View {
    let capture: Capture
    let info: WebArticle
    let file: URL?
    let query: String
    @State private var markdown: String?
    @State private var failed = false

    var body: some View {
        HStack(spacing: 10) {
            if !info.author.isEmpty { Text(info.author).lineLimit(1) }
            if !info.published.isEmpty { Text(String(info.published.prefix(10)) + " 发布") }
            Spacer()
            if failed { Text("附件不可用，已显示保存的正文") }
            else if info.count > 0 {
                Text(info.offline == info.count ? "\(info.count) 张图片 · 已离线保存"
                     : "\(info.offline) / \(info.count) 张已离线保存")
            }
        }.font(.posMeta).foregroundStyle(Color.muted).padding(.top, 12)
        Group {
            if let markdown {
                ArticleReader(text: markdown, query: query)
            } else { ProgressView().controlSize(.small) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            let value = await Task.detached(priority: .userInitiated) { [file] () -> String? in
                guard let file, let content = try? String(contentsOf: file, encoding: .utf8) else { return nil }
                return WebArticle.body(content)
            }.value
            if Task.isCancelled { return }
            failed = value == nil
            markdown = value ?? capture.text
        }
    }
}
