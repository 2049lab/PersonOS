import AppKit
import WebKit

/// Only this bundle's welcome document can talk to the installation. The four
/// introductory chapters are available before creating a private workspace.
@MainActor final class AgentSetup: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    typealias Payload = [String: Any]
    static let document = Bundle.main.resourceURL!.appendingPathComponent("Welcome/index.html")
    private weak var model: PersonModel?
    private var handlers = [Int: (Payload) async throws -> Payload]()
    private var stopDiscovery: (() -> Void)?
    private var tasks = [UUID: Task<Void, Never>]()
    private var active = true
    private(set) var page = 0
    let preferredShortcut = UserDefaults.standard.integer(forKey: "poShortcut")
    var shortcutForPage: (() -> Int)?
    weak var lock: AppLock?
    var requestUnlock: ((AppLock.Method) async throws -> Void)?
    private var vaultPassed = false
    private var verification: UUID?
    private(set) var continueConnections = false
    private(set) var continueCalendar = false
    var close: (() -> Void)?
    var english: Bool {
        UserDefaults.standard.object(forKey: "personos.welcome.en") as? Bool
            ?? !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
    }

    func connect(_ model: PersonModel) {
        guard active, self.model == nil, let lock, model.appLock === lock,
              lock.unlocked, model.setupStage == .welcome else { return }
        self.model = model
        let ai = WelcomeAI(model: model)
        let agents = WelcomeAgents(model: model)
        handlers = [5: WelcomeDevices(model: model).handle, 6: ai.handle,
                    7: WelcomeBrowser().handle, 8: agents.handle,
                    9: WelcomeApps(model: model).handle]
        stopDiscovery = {
            ai.stop()
            agents.stop()
        }
        // didUnlock can connect the workspace before the verification reply.
        // Discovery belongs to this window. Only page requests return data to JS.
        guard (try? Library.requireWelcomeLibrary()) != nil else { return }
        ai.prewarm()
        agents.prewarm()
    }

    // Invalidate the outstanding system prompt before leaving this page.
    @discardableResult func cancelVerification() -> Bool {
        guard let id = verification else { return false }
        verification = nil
        tasks[id]?.cancel()
        if let lock, lock.busy { lock.lock() }
        return true
    }

    func stop() {
        active = false
        cancelVerification()
        tasks.values.forEach { $0.cancel() }
        stopDiscovery?()
        stopDiscovery = nil
        handlers.removeAll()
        close = nil
        shortcutForPage = nil
        requestUnlock = nil
        model = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let local = action.request.url?.standardizedFileURL == Self.document.standardizedFileURL
        decisionHandler(active && local && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard active else { return }
        cancelVerification()
        tasks.values.forEach { $0.cancel() }
        webView.reload()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard active, message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.standardizedFileURL == Self.document.standardizedFileURL,
              let data = message.body as? Payload, let act = data["act"] as? String else {
            replyHandler(nil, "Unavailable")
            return
        }
        let id = UUID()
        tasks[id] = Task { @MainActor in
            defer { tasks[id] = nil }
            do {
                try Task.checkCancellation()
                let result = try await dispatch(act, data, id)
                try Task.checkCancellation()
                guard active else { throw CancellationError() }
                replyHandler(result, nil)
            } catch is CancellationError {
                replyHandler(nil, "Cancelled")
            } catch {
                // Never return arbitrary network errors or field contents to the web view.
                let fallback = english ? "That action didn't finish. Please try again." : "操作未完成，请重试。"
                let reason = (error as? LocalFailure)?.message ?? (error as? BrowserExtension.Failure)?.errorDescription ?? fallback
                replyHandler(nil, english && reason.contains(where: { $0.unicodeScalars.contains(where: { $0.properties.isIdeographic }) }) ? fallback : reason)
            }
        }
    }

    private func dispatch(_ act: String, _ data: Payload, _ id: UUID) async throws -> Payload {
        if act == "start" {
            let shortcut = shortcutForPage?() ?? preferredShortcut
            return ["en": english, "isolated": Library.separateInstall,
                    "shortcut": shortcut, "step": page]
        }
        if act == "language", let en = data["en"] as? Bool {
            cancelVerification()
            UserDefaults.standard.set(en, forKey: "personos.welcome.en")
            return [:]
        }
        if act == "close" || (act == "finish" && page == 9 && canConfigure) {
            continueConnections = act == "finish" && !((model?.cloud.queued ?? []).isEmpty)
            Task { @MainActor [weak self] in self?.close?() }
            return [:]
        }
        if act == "page", let requested = data["step"] as? Int, (0...9).contains(requested) {
            cancelVerification()
            let next = requested > 4 && !canConfigure ? 4 : requested
            for (key, task) in tasks where key != id { task.cancel() }
            page = next
            return ["step": next, "shortcut": shortcutForPage?() ?? preferredShortcut]
        }
        // Other setup steps may only follow an installation already started on the model page.
        let following = page >= 5 && act == "semantic" && data["op"] as? String == "status"
        guard data["step"] as? Int == page, following || Self.actions[page]?.contains(act) == true else {
            throw CancellationError()
        }
        if page == 4 { return try await vault(act, data, id) }
        guard canConfigure, let model, let handler = handlers[following ? 6 : page] else {
            throw CancellationError()
        }
        try Library.requireWelcomeLibrary()
        let result = try await handler(data)
        try Task.checkCancellation()
        guard model.canPresent, model.setupStage == .welcome else { throw CancellationError() }
        if page == 9, act == "save", (data["ids"] as? [String])?.contains("calendar") == true {
            continueCalendar = (result["connected"] as? [String])?.contains("calendar") == true
        }
        return result
    }

    private static let actions: [Int: Set<String>] = [
        4: ["status","verify","cancelVerification"], 5: ["status","save"], 6: ["status","save","semantic"],
        7: ["status","prepare","reveal","open","copyBrowserURL"], 8: ["status","save"], 9: ["status","save"]
    ]

    private var canConfigure: Bool {
        vaultPassed && lock?.unlocked == true && model?.canPresent == true && model?.setupStage == .welcome
    }

    private func vault(_ act: String, _ data: Payload, _ id: UUID) async throws -> Payload {
        if act == "cancelVerification" {
            cancelVerification()
            return [:]
        }
        guard let lock, verification == nil else { throw CancellationError() }
        if act == "verify" { verification = id }
        defer { if verification == id { verification = nil } }
        let (method, available) = await lock.setupAuthentication()
        try Task.checkCancellation()
        guard active, page == 4 else { throw CancellationError() }
        if act == "status" {
            return ["verified": lock.unlocked, "requiresSetup": lock.requiresSetup,
                    "method": method.rawValue, "available": available]
        }
        guard act == "verify", verification == id, method.rawValue == data["method"] as? String else {
            throw CancellationError()
        }
        if !lock.unlocked {
            guard available, lock.canReveal() else { throw CancellationError() }
            try await requestUnlock?(method)
        }
        try Task.checkCancellation()
        guard active, page == 4, lock.unlocked, model?.canPresent == true, model?.setupStage == .welcome else {
            throw LocalFailure(english ? "Your library is still locked." : "资料库仍处于锁定状态。")
        }
        vaultPassed = true
        return ["verified": true]
    }
}
