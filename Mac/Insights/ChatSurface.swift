import SwiftUI
import WebKit

/// The renderer has no network, files outside its resource folder, or credentials.
/// Only native state can select a route, resolve references or approve a stored proposal.
struct ChatSurface: NSViewRepresentable {
  let historyKey: String
  let history: () -> [[String: Any]]
  let state: [String: Any]
  let receive: (String, String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(context.coordinator, name: "pico")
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
    var surface: ChatSurface
    var ready = false
    private var historyKey: String?
    private var lastState: NSDictionary?
    private var sending = false
    private var dirty = false
    private let index = Bundle.main.url(
      forResource: "index", withExtension: "html", subdirectory: "Chat")

    init(_ surface: ChatSurface) { self.surface = surface }

    func load(_ view: WKWebView) {
      ready = false
      historyKey = nil
      guard let index else {
        surface.receive("failed", "")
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
        historyKey = nil
        refresh(view)
      } else if ready {
        surface.receive(type, body["value"] ?? "")
      }
    }

    // Coalesce bursts of tokens. History only crosses the bridge when its revision changes.
    func refresh(_ view: WKWebView) {
      guard ready else { return }
      if sending {
        dirty = true
        return
      }
      // A content-height notification resizes the window, but has no new text for WebKit.
      let state = surface.state as NSDictionary
      guard historyKey != surface.historyKey || lastState != state else { return }
      lastState = state
      var payload = surface.state
      if historyKey != surface.historyKey {
        payload["history"] = surface.history()
        historyKey = surface.historyKey
      }
      sending = true
      dirty = false
      view.callAsyncJavaScript(
        "window.updatePico(payload)", arguments: ["payload": payload],
        in: nil, in: .page
      ) { [weak self, weak view] result in
        guard let self, let view else { return }
        self.sending = false
        if case .failure = result, self.ready {
          self.historyKey = nil
          self.ready = false
          self.surface.receive("failed", "")
          return
        }
        if self.dirty { self.refresh(view) }
      }
    }
  }
}
