import SwiftUI
import WebKit

/// The library exists only for the lifetime of the unlocked, paired view.
struct PhoneKnowledgeReader: UIViewControllerRepresentable {
    let json: String
    var onReady: () -> Void
    var onFailure: () -> Void

    func makeUIViewController(context: Context) -> KnowledgeShelfController {
        KnowledgeShelfController(json: json, onReady: onReady, onFailure: onFailure)
    }
    func updateUIViewController(_ controller: KnowledgeShelfController, context: Context) {}
    static func dismantleUIViewController(_ controller: KnowledgeShelfController, coordinator: ()) {
        controller.closeReader()
    }
}

@MainActor
private final class KnowledgeBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var owner: KnowledgeShelfController?
    private let page = Bundle.main.url(
        forResource: "reader", withExtension: "html", subdirectory: "Knowledge")
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        owner?.populate(webView)
    }
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        owner?.onFailure()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        owner?.onFailure()
    }
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any] else { return }
        owner?.receive(data, from: message.webView)
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.isFileURL && url.standardizedFileURL.path == page?.standardizedFileURL.path {
            decisionHandler(.allow)
            return
        }
        if action.navigationType == .linkActivated && ["https", "http"].contains(url.scheme),
            url.host?.isEmpty == false, url.user == nil, url.password == nil
        {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        owner?.reload(webView)
    }
    func makePane() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let scripts = config.userContentController
        scripts.add(self, name: "reader")
        let pane = WKWebView(frame: .zero, configuration: config)
        pane.isOpaque = false
        pane.navigationDelegate = self
        pane.scrollView.contentInsetAdjustmentBehavior = .never
        pane.scrollView.keyboardDismissMode = .onDrag
        pane.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pane.underPageBackgroundColor = .systemGroupedBackground
        if let page {
            pane.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            owner?.onFailure()
        }
        return pane
    }
}

@MainActor
final class KnowledgeShelfController: UIViewController {
    private let json: String
    private let onReady: () -> Void
    let onFailure: () -> Void
    init(json: String, onReady: @escaping () -> Void = {}, onFailure: @escaping () -> Void) {
        self.onReady = onReady
        self.json = json
        self.onFailure = onFailure
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    func populate(_ pane: WKWebView) {
        let role = pane === gallery ? "shelf" : "detail"
        pane.callAsyncJavaScript(
            "window.openKnowledge(json, pane)", arguments: ["json": json, "pane": role], in: nil,
            in: .page
        ) { [weak self] result in
            if case .failure = result { self?.onFailure() }
        }
    }
    private let bridge = KnowledgeBridge()
    private lazy var gallery = bridge.makePane()
    private lazy var detail = bridge.makePane()
    private var zoom: KnowledgeZoom?
    private var ready = false
    private var pending: [String: Any]?
    private var activeTicket: Int?
    private var preparedTicket: Int?
    private var readingTicket: Int?
    private var anchorVersion = 0
    private var target: (id: String, walk: Bool)?
    private var previousSize = CGSize.zero

    override func viewDidLoad() {
        super.viewDidLoad()
        bridge.owner = self
        view.clipsToBounds = true
        view.backgroundColor = .systemGroupedBackground
        gallery.frame = view.bounds
        gallery.accessibilityIdentifier = "knowledge.grid"
        detail.accessibilityIdentifier = "knowledge.detail"
        view.addSubview(gallery)
        let contact = KnowledgeGridContact()
        contact.onContact = { [weak self] in
            if self?.zoom?.isClosing == true { self?.zoom?.finish() }
        }
        gallery.addGestureRecognizer(contact)
        parkDetail()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard previousSize != view.bounds.size else { return }
        previousSize = view.bounds.size
        if detail.superview === view { detail.frame = view.window?.bounds ?? view.bounds }
        if zoom != nil { locate(reveal: false) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        zoom?.finish()
    }

    // Keep the detail pane warm at its full reading size, outside the scroll hierarchy.
    private func parkDetail() {
        detail.frame = view.window?.bounds ?? view.bounds
        detail.autoresizingMask = []
        detail.accessibilityElementsHidden = true
        detail.isUserInteractionEnabled = false
        view.insertSubview(detail, belowSubview: gallery)
    }

    func closeReader() {
        bridge.owner = nil
        zoom?.finish()
        pending = nil
        activeTicket = nil
        for pane in [gallery, detail] {
            pane.navigationDelegate = nil
            pane.stopLoading()
            pane.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
            pane.removeFromSuperview()
        }
    }

    func reload(_ pane: WKWebView) {
        zoom?.finish()
        pending = nil
        activeTicket = nil
        preparedTicket = nil
        if pane === detail { ready = false }
        pane.reload()
    }

    func receive(_ data: [String: Any], from pane: WKWebView?) {
        guard let action = data["action"] as? String else { return }
        switch action {
        case "ready" where pane === gallery:
            onReady()
        case "ready" where pane === detail:
            ready = true
            tryOpening()
        case "warm" where pane === gallery:
            if zoom == nil && ready { prepare(data) }
        case "open" where pane === gallery:
            if zoom?.isClosing == true { zoom?.finish() }
            guard zoom == nil, let window = view.window, let tile = rect(data),
                let id = data["id"] as? String, let ticket = data["ticket"] as? Int
            else { return }
            target = (id, data["walk"] as? Bool ?? false)
            readingTicket = ticket
            pending = data
            zoom = KnowledgeZoom(window: window, grid: gallery, tile: tile) { [weak self] in self?.didClose() }
            tryOpening()
        case "close" where pane === detail:
            guard let ticket = readingTicket, ticket == data["ticket"] as? Int else { return }
            zoom?.close()
        case "position" where pane === detail:
            guard let ticket = readingTicket, ticket == data["ticket"] as? Int, pending == nil,
                zoom?.isClosing == false,
                let id = data["id"] as? String, let walk = data["walk"] as? Bool,
                target?.id != id || target?.walk != walk
            else { return }
            target = (id, walk)
            locate(reveal: true)
        default: break
        }
    }

    private func rect(_ data: [String: Any]) -> CGRect? {
        guard let x = data["x"] as? CGFloat, let y = data["y"] as? CGFloat,
            let width = data["width"] as? CGFloat, let height = data["height"] as? CGFloat,
            width > 0, height > 0
        else { return nil }
        let viewport = data["viewport"] as? CGFloat ?? gallery.bounds.width
        guard viewport > 0 else { return nil }
        let scale = gallery.bounds.width / viewport
        let hidden = data["occluded"] as? CGFloat ?? 0
        let visible = CGRect(
            x: x * scale, y: (y + hidden) * scale, width: width * scale,
            height: (height - hidden) * scale
        ).intersection(gallery.bounds)
        return hidden < height && !visible.isEmpty ? visible : nil
    }

    /// Re-read geometry after pre-rendering. A resize can never scroll the shelf.
    private func locate(reveal: Bool) {
        guard let target, let zoom, !zoom.isClosing else { return }
        anchorVersion += 1
        let version = anchorVersion
        gallery.callAsyncJavaScript(
            "return window.shelfPosition(id,walk,reveal)",
            arguments: ["id": target.id, "walk": target.walk, "reveal": reveal], in: nil, in: .page
        ) { [weak self, weak zoom] result in
            guard let self, let zoom, self.zoom === zoom, self.anchorVersion == version else { return }
            if case .success(let value) = result, let data = value as? [String: Any],
                let rect = self.rect(data)
            {
                zoom.retarget(rect)
            }
            if zoom.waiting && self.pending == nil { zoom.open(self.detail) }
        }
    }

    private func tryOpening() {
        guard ready, let payload = pending, let ticket = readingTicket, zoom?.waiting == true else { return }
        if preparedTicket == ticket {
            pending = nil
            preparedTicket = nil
            locate(reveal: false)
        } else if activeTicket != ticket {
            prepare(payload)
        }
    }

    private func prepare(_ payload: [String: Any]) {
        guard let ticket = payload["ticket"] as? Int else { return }
        activeTicket = ticket
        preparedTicket = nil
        detail.callAsyncJavaScript(
            "return window.prepareReading(payload)",
            arguments: ["payload": payload], in: nil, in: .page
        ) { [weak self] result in
            guard let self, self.activeTicket == ticket else { return }
            self.activeTicket = nil
            guard case .success(let value) = result, let id = value as? String, id == payload["id"] as? String
            else {
                self.reload(self.detail)
                return
            }
            self.preparedTicket = ticket
            self.tryOpening()
        }
    }

    private func didClose() {
        anchorVersion += 1
        zoom = nil
        target = nil
        readingTicket = nil
        pending = nil
        activeTicket = nil
        preparedTicket = nil
        parkDetail()
        gallery.evaluateJavaScript("window.closedReading()")
    }
}
