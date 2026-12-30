import SwiftUI
import WebKit

/// The renderer has no network, files outside its resource folder, or credentials.
struct TranscriptSurface: NSViewRepresentable {
  let source: String
  let query: String
  let history: () -> [[String: Any]]
  let failed: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(context.coordinator, name: "pico")
    let language = Bundle.main.preferredLocalizations.first == "en" ? "en" : "zh-Hans"
    config.userContentController.addUserScript(WKUserScript(
      source: "window.personOSLanguage = '\(language)'", injectionTime: .atDocumentStart, forMainFrameOnly: true
    ))
    let view = WKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = context.coordinator
    context.coordinator.load(view)
    return view
  }

  func updateNSView(_ view: WKWebView, context: Context) {
    context.coordinator.surface = self
    context.coordinator.refresh(view)
  }

  static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
    view.configuration.userContentController.removeScriptMessageHandler(forName: "pico")
    view.navigationDelegate = nil
    coordinator.ready = false
  }

  @MainActor
  final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var surface: TranscriptSurface
    var ready = false
    private var displayedQuery: String?
    private let index = Bundle.main.url(
      forResource: "index", withExtension: "html", subdirectory: "Chat")

    init(_ surface: TranscriptSurface) { self.surface = surface }

    func load(_ view: WKWebView) {
      ready = false
      displayedQuery = nil
      guard let index else {
        surface.failed()
        return
      }
      view.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load(webView) }

    func webView(
      _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      let local = action.targetFrame?.isMainFrame == true && action.request.url == index
      decisionHandler(local ? .allow : .cancel)
    }

    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard let view = message.webView, message.frameInfo.isMainFrame, view.url == index,
        let body = message.body as? [String: String], let type = body["type"]
      else { return }
      if type == "ready" {
        ready = true
        displayedQuery = nil
        refresh(view)
      } else if ready, type == "failed" {
        surface.failed()
      }
    }

    func refresh(_ view: WKWebView) {
      guard ready, displayedQuery != surface.query else { return }
      displayedQuery = surface.query
      let payload: [String: Any] = [
        "source": surface.source, "query": surface.query, "history": surface.history()
      ]
      view.callAsyncJavaScript(
        "window.updatePico(payload)", arguments: ["payload": payload], in: nil, in: .page
      ) { [weak self] result in
        guard let self, self.ready, case .failure = result else { return }
        self.ready = false
        self.surface.failed()
      }
    }
  }
}
