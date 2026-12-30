import AppKit
import WebKit

@main @MainActor enum WelcomeCheck {
    static func main() async throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        guard root.lastPathComponent.hasPrefix("smoke."), !Library.separateInstall,
              Library.support.path == root.appendingPathComponent("library").path,
              Library.agentHome.path.hasPrefix(Library.support.path + "/") else { throw LocalFailure("Fixture required") }
        NSApplication.shared.setActivationPolicy(.prohibited)
        UserDefaults.standard.set(false, forKey: "personos.welcome.en")
        let bounds = NSRect(x: -1260, y: 100, width: 1220, height: 570)
        let fit = SetupPanel.fitted(in: bounds, centered: false, current: .init(x: 100, y: -1000, width: 944, height: 644))
        precondition(bounds.contains(fit))
        let window = SetupPanel(parentFrame: bounds)
        // WKWebView.takeSnapshot works without ordering the panel onto the desktop.
        // Moving it offscreen first would let fitScreen() recenter it.
        defer { window.dismiss() }
        guard let view = window.web else { throw LocalFailure("Missing view") }
        precondition(!SetupPanel.draggable(x: 0.78, y: 0.08))
        let suite = "WelcomeCheck." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let device = WelcomeTestDevice()
        let lock = AppLock(device: device, firstUse: true, defaults: defaults)
        window.bridge.lock = lock
        lock.canReveal = { true }
        var model: PersonModel?
        var requests = [AppLock.Method]()
        window.bridge.requestUnlock = { method in
            requests.append(method)
            lock.unlock(using: method, english: window.bridge.english)
            while lock.busy { try await Task.sleep(for: .milliseconds(25)) }
            guard lock.unlocked else { throw LocalFailure("Unlock failed") }
            let m = PersonModel()
            m.appLock = lock
            m.localAccess = LocalAccess()
            m.setupStage = .welcome
            model = m
            window.bridge.connect(m)
        }
        func js(_ source: String) async throws -> String {
            try await view.evaluateJavaScript("String(" + source + ")") as? String ?? ""
        }
        func wait(_ test: String, seconds: Int = 10, line: Int = #line) async throws {
            for _ in 0..<(seconds * 20) {
                if (try? await js(test)) == "true" { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            let state = try? await js("[document.title,document.querySelector('.art')?.dataset.phase,document.querySelector('.try-res')?.textContent,document.querySelector('.notice')?.textContent,document.querySelector('.words')?.textContent,typeof render]")
            throw LocalFailure("Welcome stalled at \(line), \(state ?? "missing")")
        }
        func shot(_ name: String) async throws {
            guard let path = ProcessInfo.processInfo.environment["PERSONOS_QA_SHOTS"] else { return }
            // An occluded WKWebView suspends its compositing clock.
            _ = try await js("(()=>{for(let a of document.getAnimations()){if(isFinite(a.effect.getTiming().iterations)){a.finish()}else{a.pause();a.currentTime=750}};return true})()")
            try await Task.sleep(for: .milliseconds(200))
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 416
            let image = try await view.takeSnapshot(configuration: config)
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path).appendingPathComponent(name+".png"))
        }
        func click(_ query: String) async throws {
            _ = try await js("document.querySelector('\(query)').click()")
            try await wait("!document.querySelector('.win').hasAttribute('aria-busy') && !document.querySelector('.page-query')")
        }
        func verifyOnce(_ count: Int) async throws {
            // Do not wait for the web action to complete while the fake device is holding the prompt.
            _ = try await js("""
                (() => {
                    const button = () => document.querySelector('button[data-act=unlock]');
                    button().click();
                    button()?.click();
                    return true;
                })()
                """)
            try await wait("document.querySelector('.art').dataset.vault==='verifying'")
            for _ in 0..<100 where device.attempts.count < count {
                try await Task.sleep(for: .milliseconds(20))
            }
            let expected = Array(repeating: AppLock.Method.system, count: count)
            guard device.attempts == expected, requests == expected, model == nil, lock.busy else {
                throw LocalFailure("Expected one system prompt per explicit action")
            }
        }
        try await wait("!!document.querySelector('.next')")
        precondition(!window.isVisible && window.parent == nil && window.level == .normal)
        try await wait("document.querySelector('[data-act=lang]').textContent==='English' && document.querySelector('[data-act=skip]').textContent==='跳过介绍'")
        for action in ["skip", "jump9"] {
            try await click("[data-act=\(action)]")
            try await wait("state.step===4 && !document.querySelector('[data-act=skip]')")
            precondition(model == nil && !lock.unlocked)
            try await click("[data-act=jump0]")
        }
        for page in 0...9 {
            if page == 8 {
                let folder = Library.agentHome.appendingPathComponent(".codex/sessions")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: folder.appendingPathComponent("rollout-onboarding.jsonl"))
            }
            if page > 0 { try await click(".next") }
            try await wait("document.querySelector('.win').dataset.step == '\(page)'")
            if page <= 4 { precondition(model == nil && !lock.unlocked) }
            try await wait("Array.from(document.images).every(im=>im.complete && im.naturalWidth>0)")
            if page == 2 { try await wait("document.querySelector('.words h2').textContent.includes('Personal Agent')") }
            if page == 6 {
                try await wait("!!document.querySelector('[data-act=downloadSemantic]') && document.querySelector('.semantic').textContent.includes('657 MB')")
                try await wait("document.querySelectorAll('[name=model]').length===3 && document.querySelector('.option').textContent.includes('ChatGPT 订阅')")
            }
            if page == 8 {
                try await wait("document.querySelectorAll('.option').length===1 && !!document.querySelector('[value=codex]') && !document.querySelector('.option small, [data-act=refresh]')")
            }
            if page == 9 {
                try await wait("document.querySelectorAll('.option').length===10 && document.querySelectorAll('.option')[0].offsetLeft!==document.querySelectorAll('.option')[1].offsetLeft")
            }
            // Both buttons share one anchor across information, lock and configuration pages.
            try await wait("""
                (() => {
                    const r=document.querySelector('.next').getBoundingClientRect();
                    const x=(innerWidth-r.right)/innerWidth, y=(r.y+r.height/2)/innerHeight;
                    return Math.abs(x-.047)<.003 && Math.abs(y-.883)<.003;
                })()
                """)
            try await shot("page-\(page)")
            if page == 3 {
                let phase = "document.querySelector('.art').dataset.phase"
                let keys = "Array.from(document.querySelectorAll('.keycap .key-face'), key => key.querySelector('strong')?.textContent || key.textContent).join('')"
                try await wait("state.shortcut===0 && \(keys)==='⌥空格'")
                _ = try await js("(()=>{window.welcomeShortcutChanged(1);return true})()")
                try await wait("state.shortcut===1 && \(phase)==='keys' && document.querySelectorAll('.keycap').length===3 && \(keys)==='⌃⌥空格'")
                _ = try await js("document.body.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,code:'Space',altKey:true}))")
                try await Task.sleep(for: .milliseconds(250))
                try await wait("\(phase)==='keys' && state.shortcut===1")
                _ = try await js("(()=>{window.welcomeShortcutChanged(0);return true})()")
                try await wait("state.shortcut===0 && document.querySelectorAll('.keycap').length===2 && \(keys)==='⌥空格'")
                _ = try await js("document.body.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,code:'Space'}))")
                try await Task.sleep(for: .milliseconds(650))
                try await wait("\(phase)==='keys' && document.querySelectorAll('.keycap').length===2 && !document.querySelector('input,textarea,[contenteditable],.try-res')")
                _ = try await js("document.body.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,code:'Space',altKey:true}))")
                try await wait("\(phase)==='preview' && document.querySelectorAll('.filepiece').length===7 && document.querySelector('.filepiece.photo')?.offsetHeight>0 && document.querySelector('.typewriter').textContent==='输入想查找的关键词或问题'")
                try await shot("search-preview")
                try await wait("\(phase)==='settled' && !document.querySelector('input,textarea,[contenteditable]')")
                try await shot("search-settled")
                try await click(".keycap")
                try await wait("['opening','typing','preview'].includes(\(phase))")
                _ = try await js("document.body.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,key:'Escape'}))")
                try await wait("\(phase)==='settled'")
                precondition(model == nil && !lock.unlocked)
            }
            if page == 4 {
                _ = try await js("(()=>{window.welcomeShortcutChanged(1);return true})()")
                try await wait("state.step===4 && state.shortcut===0 && !searchScene && !document.querySelector('.keycap,.art[data-phase]')")
                let phase = "document.querySelector('.art')?.dataset.vault"
                let visibleAction = """
                    (() => {
                        const b = document.querySelector('button[data-act=unlock]');
                        if (!b || b.disabled || !/\\p{Letter}/u.test(b.innerText)) return false;
                        const box = b.getBoundingClientRect();
                        return box.width>0 && box.height>0 && b.contains(
                            document.elementFromPoint(box.x + box.width/2, box.y + box.height/2));
                    })()
                    """
                try await wait("!document.querySelector('.vault-modes, [name=unlock-method]')")
                try await Task.sleep(for: .milliseconds(1100))
                guard requests.isEmpty, device.attempts.isEmpty, !lock.busy, model == nil else {
                    throw LocalFailure("Verification started before the user pressed the app lock button")
                }
                try await wait("\(phase)==='waiting' && \(visibleAction)")
                _ = try await js("document.querySelector('.next')?.click()")
                try await Task.sleep(for: .milliseconds(250))
                try await wait("state.step===4 && \(phase)==='waiting' && \(visibleAction)")
                precondition(window.bridge.page == 4 && requests.isEmpty && device.attempts.isEmpty)
                try await verifyOnce(1)
                try await shot("verifying")
                _ = try await js("document.body.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,key:'Escape'}))")
                try await wait("\(phase)==='retry' && \(visibleAction)")
                try await Task.sleep(for: .milliseconds(1050))
                precondition(device.attempts == [.system] && requests == [.system] && device.cancellations == 1)
                precondition(lock.requiresSetup && !lock.busy && !lock.unlocked && model == nil)
                try await shot("retry")
                try await click("[data-act=lang]")
                try await wait("document.documentElement.lang==='en' && \(visibleAction)")
                try await shot("en-4")
                try await click("[data-act=lang]")
                try await wait("document.documentElement.lang==='zh-Hans' && \(visibleAction)")
                precondition(requests == [.system] && device.attempts == [.system])
                // Reduced motion can make 'open' shorter than the polling interval.
                _ = try await js("""
                    (() => {
                        window.sawVaultOpen = false;
                        new MutationObserver((_, observer) => {
                            if (document.querySelector('.art[data-vault=open]')) {
                                window.sawVaultOpen = true;
                                observer.disconnect();
                            }
                        }).observe(document.querySelector('.scene'), {subtree:true, childList:true,
                            attributes:true, attributeFilter:['data-vault']});
                        return true;
                    })()
                    """)
                try await verifyOnce(2)
                device.hold = false
                try await wait("window.sawVaultOpen && state.step===5 && !busy")
                precondition(lock.unlocked && !lock.requiresSetup && lock.method == .system && model != nil)
                try await click(".prev")
                try await wait("\(phase)==='open' && !!document.querySelector('.vault-art img.vault-open') && Array.from(document.querySelectorAll('.vault-art img')).every(im=>im.complete && im.naturalWidth>0)")
                try await shot("open")
                try await Task.sleep(for: .milliseconds(900))
                precondition(window.bridge.page == 4 && requests == [.system,.system] && device.attempts == requests)
                print("PASS  explicit system prompt, cancellation, user retry and unlocked return (Touch ID: \(device.hasTouchID))")
                continue
            }
            if page == 6 {
                _ = try await js("(()=>{details.services={codex:true};render();return true})()")
                try await click("[name=model][value=\"0\"]")
                try await shot("subscription")
                try await click("[name=model][value=\"1\"]")
                try await wait("!!document.querySelector('#secret')")
                try await shot("api")
                try await click("[name=model][value=\"2\"]")
            }
            if page == 7 {
                // Replace the native endpoint before simulating any external action.
                let controller = view.configuration.userContentController
                let browser = WelcomeTestBrowser()
                controller.removeScriptMessageHandler(forName: "welcome", contentWorld: .page)
                controller.addScriptMessageHandler(browser, contentWorld: .page, name: "welcome")
                defer {
                    controller.removeScriptMessageHandler(forName: "welcome", contentWorld: .page)
                    controller.addScriptMessageHandler(window.bridge, contentWorld: .page, name: "welcome")
                }
                let hit = """
                    (button, selector) => {
                        const node = button?.querySelector(selector);
                        if (!node || button.disabled || !node.checkVisibility({checkOpacity:true,checkVisibilityCSS:true})) return null;
                        if (selector==='.b-label' && !node.textContent.trim()) return null;
                        const image = node.matches('img') ? node : node.querySelector('img');
                        if (image && (!image.complete || !image.naturalWidth)) return null;
                        const box = node.getBoundingClientRect();
                        if (!box.width || !box.height) return null;
                        const target = document.elementFromPoint(box.x + box.width/2, box.y + box.height/2);
                        return target?.closest('button')===button ? target : null;
                    }
                    """
                let bothVisible = """
                    (() => {
                        const hit = \(hit);
                        // This offscreen view may suspend the panel entrance at zero opacity.
                        for (const animation of document.querySelector('.install').getAnimations({subtree:true})) {
                            if (Number.isFinite(animation.effect.getTiming().iterations)) animation.finish();
                        }
                        const buttons = ['open','reveal'].map(act => document.querySelector('button[data-act='+act+']'));
                        if (document.querySelector('.b-actions summary,.b-actions [role=menu],[name=part]') ||
                            !buttons.every(b => hit(b,'.b-object') && hit(b,'.b-label'))) return false;
                        const [a,b] = buttons.map(el => el.getBoundingClientRect());
                        return (a.right<=b.left || b.right<=a.left) && a.top<b.bottom && b.top<a.bottom;
                    })()
                    """
                func press(_ action: String, _ part: String) async throws {
                    try await wait(bothVisible)
                    _ = try await js("""
                        (() => {
                            const target = (\(hit))(document.querySelector('button[data-act=\(action)]'), '.b-\(part)');
                            target.dispatchEvent(new MouseEvent('click', {bubbles:true, cancelable:true}));
                            return true;
                        })()
                        """)
                    try await wait("!busy && !document.querySelector('.page-query')")
                }
                _ = try await js("(()=>{clearTimeout(timer);state.browser=0;details={chrome:{installed:true},dia:{installed:true}};render();return true})()")
                try await wait("!!document.querySelector('.b-demo[data-part=\"0\"]') && document.querySelector('.b-tabs input:checked').value==='0'")
                try await wait(bothVisible)
                try await shot("browser-start")
                try await click(".b-tabs label:last-child input")
                try await wait("state.browser===1 && document.querySelector('.b-tabs input:checked').value==='1'")
                precondition(browser.actions.isEmpty)
                try await press("open", "object")
                precondition(browser.actions == ["prepare:dia","open:dia"])
                try await wait("!!document.querySelector('.b-fallback [data-act=copyBrowserURL]')")
                try await shot("browser-fallback")
                try await click(".b-fallback [data-act=copyBrowserURL]")
                precondition(browser.actions.last == "copyBrowserURL:dia")
                try await wait("document.querySelector('.b-demo').dataset.part==='1'")
                try await press("reveal", "label")
                precondition(browser.actions.suffix(2) == ["copyBrowserURL:dia","reveal:dia"])
                try await click(".b-tabs label:first-child input")
                try await wait("state.browser===0 && document.querySelector('.b-demo').dataset.part==='0'")
                try await press("open", "label")
                try await wait("document.querySelector('.b-demo').dataset.part==='1'")
                precondition(browser.actions.suffix(2) == ["prepare:chrome","open:chrome"])
                try await shot("browser-folder")
                try await press("reveal", "object")
                precondition(browser.actions.suffix(2) == ["open:chrome","reveal:chrome"])
                // The offscreen fixture is occluded, simulate the user returning to the panel.
                _ = try await js("Object.defineProperty(document,'hidden',{configurable:true,value:false})")
                browser.connected = true
                try await wait("document.querySelector('.b-demo').dataset.part==='2' && document.querySelector('.install').classList.contains('verified')")
                try await shot("browser-connected")
                let statusCount = try await js("document.body.innerText.split('本机已连接').length - 1")
                guard statusCount == "1" else { throw LocalFailure("The connection state should appear once") }
                _ = try await js("(()=>{clearTimeout(timer);delete document.hidden;state.part=0;details.chrome={installed:true};render();return true})()")
                print("PASS  explicit browser destinations, fallback address, no real launches and automatic connection")
            }
            if page == 8 {
                try await click("[value=codex]")
                try await wait("selectedHere().length===1 && !!document.querySelector('.agent-preview')")
                try await click("[value=codex]")
                _ = try await js("window.savedAgents=details.agents")
                for count in [5,12] {
                    _ = try await js("""
                        (()=>{details.agents=Array.from({length:\(count)},(_,i)=>{
                        const id=['codex','claude','dsh','hermes','openclaw'][i] || 'agent-'+i;
                        return {id,name:['Codex','Claude Code','DeepSeek','Hermes','OpenClaw'][i] || 'Long agent name for overflow testing '+i,present:true,selectable:true,plugin:true}});
                        state.selected=details.agents.map(a=>a.id);render();return true})()
                        """)
                    try await wait("document.querySelector('.agent-more').textContent==='+\(count-3)' && document.querySelector('.agent-list').getBoundingClientRect().bottom < document.querySelector('.next').getBoundingClientRect().top")
                    if count == 12 { try await wait("document.querySelector('.agent-list').scrollHeight > document.querySelector('.agent-list').clientHeight") }
                    try await shot("agents-\(count)")
                }
                _ = try await js("(()=>{details.agents=window.savedAgents;state.selected=[];render();return true})()")
            }
            try await click("[data-act=lang]")
            try await wait("document.documentElement.lang==='en'")
            if page == 3 {
                window.shortcut("find")
                try await wait("document.querySelector('.art').dataset.phase==='preview' && document.querySelector('.typewriter').textContent==='Enter a keyword or question' && !document.querySelector('input')")
                precondition(model == nil && !lock.unlocked)
            }
            try await shot("en-\(page)")
            try await click("[data-act=lang]")
            print("PASS  welcome page \(page+1)")
        }
        precondition(model?.agents.connected.isEmpty == true && model?.cloud.connected.isEmpty == true)
        try FileManager.default.removeItem(at: Library.agentHome.appendingPathComponent(".codex"))
        try await click(".prev")
        try await wait("document.querySelector('.win').dataset.step==='7'")
        try await click(".next")
        try await wait("document.querySelector('.win').dataset.step==='9' && !document.querySelector('[data-act=jump8]')")
        var done = false
        window.bridge.close = { done = true }
        try await click("[value=notion]")
        try await click("[value=github]")
        try await click("[data-act=lang]")
        try await wait("selectedHere().length===2 && document.querySelectorAll('.app-list input:checked').length===2")
        try await shot("apps-selected")
        try await click(".next")
        try await Task.sleep(for: .milliseconds(120))
        precondition(done && window.bridge.continueConnections)
        precondition(Set(model?.cloud.queued ?? []) == ["notion", "github"] && model?.cloud.connected.isEmpty == true)
        lock.lock()
        print("PASS  standalone window, read-only search, deferred sign-in without permissions")
    }
}

@MainActor private final class WelcomeTestDevice: DeviceSecurity {
    let hasTouchID = ProcessInfo.processInfo.environment["PO_WELCOME_NO_SENSOR"] == nil
    var attempts = [AppLock.Method]()
    var cancellations = 0
    var hold = true
    func inspect() async -> FingerprintState { hasTouchID ? .ready : .unavailable }
    func verify(in window: NSWindow?) async throws -> Bool { false }
    func verify(using method: AppLock.Method, in window: NSWindow?, prompt: LockPrompt) async throws -> Bool {
        precondition(prompt.settingUp)
        attempts.append(method)
        while hold { try await Task.sleep(for: .milliseconds(30)) }
        return true
    }
    func systemAvailable() async -> Bool { true }
    func cancel() { cancellations += 1 }
}

@MainActor private final class WelcomeTestBrowser: NSObject, WKScriptMessageHandlerWithReply {
    var actions = [String]()
    private var prepared = Set<String>()
    var connected = false

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let data = message.body as? [String: Any], let action = data["act"] as? String else {
            replyHandler(nil, "Missing action")
            return
        }
        if let id = data["id"] as? String {
            actions.append(action + ":" + id)
            if action == "prepare" { prepared.insert(id) }
        }
        var result: [String: Any] = ["fallback": action == "open" && data["id"] as? String == "dia"]
        for id in ["chrome", "dia"] {
            result[id] = ["installed": true, "prepared": prepared.contains(id),
                          "connected": id == "chrome" && connected]
        }
        replyHandler(result, nil)
    }
}
