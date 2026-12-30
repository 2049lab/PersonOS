import Foundation

/// Keyboard navigation and drafts live on the UI thread. A sheet never mutates
/// the worker's configuration until its last, explicit confirmation.
struct Dashboard {
    enum Action: Equatable {
        case refresh, sync, interval(Int), service(Bool), diagnostics, library, quit
        case source(String, Bool), history(String, Bool)
        case connection(String, Bool), grantConnections(String, Bool), grantReads(String, Bool)
        case addFolder(String, [String]), folder(String, Bool), removeFolder(String)
        case pair(String, [String], Int, Set<String>), accept, files(String, Bool), host(String), rename(String)
    }

    enum Field { case path, exclusions, address, host, name }
    enum Sheet: Equatable {
        case help, actions, search, edit(Field), agents, interval(Int), confirm(Action)
    }

    enum Page: String {
        case overview = "Overview", sources = "Sources", sync = "Sync", activity = "Activity"
        case settings = "Settings", devices = "Devices"
    }

    enum Control: String {
        case sync = "Sync now", service = "Login service", interval = "Scan interval", diagnostics = "Diagnostics"
        case host = "Destination", rename = "Node name"
    }

    struct Event {
        let when: Date
        let label: String
    }

    private(set) var snapshot: DashboardSnapshot
    private(set) var tab = 0
    private(set) var sheet: Sheet?
    private(set) var focus = 0
    private(set) var query = ""
    private(set) var events = [Event]()
    private(set) var message = ""
    private(set) var busy = false
    private(set) var failed = false
    private(set) var draft = ""
    private(set) var path = ""
    private(set) var chosen = Set<String>()
    private(set) var newOnly = Set<String>()
    private(set) var cursor = 0

    init(_ value: DashboardSnapshot) {
        snapshot = value
        record("Dashboard opened")
    }

    var node: Bool { snapshot.mode == "node" }
    var inbox: Bool { snapshot.mode == "inbox" }
    var paired: Bool { node || inbox }
    var animated: Bool { busy || (node && snapshot.running) }
    var pages: [Page] {
        if node { return [.overview, .sources, .sync, .activity, .settings] }
        if inbox { return [.overview, .devices, .activity] }
        return [.overview, .activity]
    }
    var page: Page { pages[tab] }
    var controls: [Control] {
        page == .settings ? [.rename, .host] :
            [.sync, .interval, .service, .diagnostics]
    }
    // The menu and the single-key path both enter the same review sheet.
    struct Choice {
        let key: Character
        let title: String
        var hint: String { key == " " ? "Space" : String(key) }
        init(_ key: Character, _ title: String) { self.key = key; self.title = title }
    }

    var choices: [Choice] {
        var options: [Choice] = []
        if page == .sources {
            if let source = selected, !source.isClips {
                let verb = source.isFolder ? (source.enabled ? "Pause" : "Resume") : (source.enabled ? "Disable" : "Enable")
                options.append(Choice(" ", verb + (source.isFolder ? " folder" : " source")))
                if source.isAgent { options.append(Choice("t", "Change history")) }
                if source.isFolder { options.append(Choice("x", "Remove folder")) }
            }
            options += [Choice("a", "Add folder"), Choice("/", "Filter sources")]
        } else if page == .devices {
            if let peer {
                options.append(Choice("f", peer.allowFiles ? "Revoke file uploads" : "Allow file uploads"))
                options.append(Choice("c", peer.allowConnections ? "Revoke connections" : "Allow connections"))
                options.append(Choice("v", peer.readsLibrary == true ? "Revoke library reads" : "Allow library reads"))
            }
            options.append(Choice("a", "Accept a device"))
        }
        return options
    }

    var shortcuts: [(String, String)] {
        var keys: [(String, String)] = []
        if page == .sources || page == .devices {
            keys.append(("Enter", "Open actions"))
            keys += choices.map { ($0.hint, $0.title) }
        } else if page == .overview {
            keys.append(("Enter", node ? "Manage sources" : inbox ? "Paired devices" : "Pair this Mac"))
        } else if page == .sync || page == .settings { keys.append(("Enter", "Open selection")) }
        if node {
            if page != .sources { keys += [("/", "Filter sources"), ("a", "Add folder")] }
            keys += [("s", "Sync now"), ("i", "Scan interval")]
        } else if page != .devices { keys.append(("a", "Accept a device")) }
        if paired {
            keys.append(("o", "Open library"))
            keys.append(("p", snapshot.loaded ? "Pause service" : "Start service"))
        }
        keys += [("r", "Refresh status"), ("d", "Diagnostics"),
                 ("← →   Tab   h l", "Switch views"), ("↑ ↓   j k", "Move in a list"),
                 ("1–\(pages.count)", "Jump to view"), ("Esc", "Back or cancel"), ("q", "Quit")]
        return keys
    }

    var intervals: [Int] {
        var values = [5, 15, 30, 60, 120, 360, 720, 1440]
        let n = snapshot.interval
        if (5...1440).contains(n), !values.contains(n) { values.append(n) }
        return values.sorted()
    }
    var sources: [DashboardSnapshot.Source] {
        snapshot.sources.filter {
            if !paired && !$0.isAgent { return false }
            if page == .overview && node { return $0.enabled }
            return query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) ||
                ($0.isFolder && $0.path.localizedCaseInsensitiveContains(query))
        }
    }
    var selected: DashboardSnapshot.Source? {
        let list = sources
        return list.indices.contains(focus) ? list[focus] : nil
    }
    var peer: DashboardSnapshot.Peer? {
        snapshot.peers.indices.contains(focus) ? snapshot.peers[focus] : nil
    }
    private var rowCount: Int {
        switch page {
        case .devices: snapshot.peers.count
        case .activity: events.count + (node ? snapshot.records.count : 0)
        case .sync, .settings: controls.count
        case .overview: 0
        case .sources: sources.count
        }
    }

    static func name(_ id: String) -> String {
        switch id {
        case "codex": "Codex"
        case "claude": "Claude Code"
        case "dsh": "DeepSeek Harness"
        case "hermes": "Hermes"
        case "openclaw": "OpenClaw"
        case "opencode": "OpenCode"
        case "gemini": "Gemini CLI"
        case "kimi": "Kimi CLI"
        case "hi": "Hi"
        case "redoc": "REDoc"
        case "wechat": "WeChat"
        case "clips": "Browser clips"
        default: "Unknown"
        }
    }

    private mutating func record(_ label: String) {
        events.insert(Event(when: Date(), label: label), at: 0)
        if events.count > 32 { events.removeLast() }
    }

    mutating func update(_ next: DashboardSnapshot) {
        let previous = snapshot
        snapshot = next
        if previous.mode != next.mode {
            select(0)
            events.removeAll()
            record("Pairing changed")
        }
        if node && previous.lastPass != next.lastPass, next.lastPass != nil {
            record("Scan complete · \(next.pending) pending · \(next.failures) errors")
        }
        if inbox && (previous.accepted != next.accepted || previous.lastReceipt != next.lastReceipt) {
            record("Inbox updated · \(next.accepted) accepted")
        }
        if previous.interval != next.interval && node { record("Interval changed to \(next.interval) min") }
        if previous.loaded != next.loaded { record(next.loaded ? "Service registered" : "Service unloaded") }
        if !next.issue.isEmpty && next.issue != previous.issue { record("Health check needs attention") }
        focus = min(focus, max(0, rowCount - 1))
        if sheet != nil && (previous.host != next.host || previous.interval != next.interval ||
                            previous.displayName != next.displayName || previous.peers != next.peers ||
                            previous.loaded != next.loaded ||
                            previous.sources.map(\.preferences) != next.sources.map(\.preferences)) {
            dismiss()
            warn("Settings changed. Review your choices again.")
        }
    }

    mutating func complete(_ text: String, error: Bool) {
        busy = false
        failed = error
        message = text
        record(text)
    }

    private mutating func warn(_ text: String) {
        message = text
        failed = true
    }

    private mutating func dismiss() {
        sheet = nil
        draft = ""
        path = ""
        chosen.removeAll()
        newOnly.removeAll()
        cursor = 0
    }

    private mutating func select(_ index: Int) {
        tab = (index + pages.count) % pages.count
        query = ""
        focus = 0
        dismiss()
    }

    private mutating func request(_ action: Action) -> Action? {
        guard !busy else { return nil }
        if action != .refresh && action != .diagnostics {
            if !snapshot.issue.isEmpty { warn("Resolve the configuration issue first."); return nil }
            if node && snapshot.running && action != .library { warn("A scan is in progress."); return nil }
        }
        busy = true
        switch action {
        case .sync: message = "Starting scan…"
        case .refresh: message = "Refreshing…"
        case .diagnostics: message = "Checking this Mac…"
        case .library: message = "Opening library…"
        case .pair, .accept: message = "Opening pairing…"
        default: message = "Saving settings…"
        }
        return action
    }

    mutating func handle(_ key: TerminalKey) -> Action? {
        if key == .quit || key == .interrupted { return .quit }
        if key == .tick || key == .resize { return nil }
        if !busy { message = ""; failed = false }
        if key == .escape {
            if sheet == .search || sheet == nil { query = ""; focus = 0 }
            dismiss()
            return nil
        }
        if case .edit(let field) = sheet { edit(field, key); return nil }
        if sheet == .search {
            if key == .enter { sheet = nil }
            else { Self.type(key, into: &query, limit: 64) }
            focus = 0
            return nil
        }
        if key == .character("q") { return .quit }
        switch sheet {
        case .help, .actions:
            let menu = sheet == .actions
            let count = menu ? choices.count : shortcuts.count
            switch key {
            case .up, .backtab, .character("k"): cursor = max(0, cursor - 1)
            case .down, .tab, .character("j"): cursor = max(0, min(count - 1, cursor + 1))
            case .enter where menu && choices.indices.contains(cursor):
                let choice = choices[cursor]
                dismiss()
                return navigate(.character(choice.key))
            case .character(let c) where menu && choices.contains(where: { $0.key == c }):
                dismiss()
                return navigate(key)
            case .character("?"), .enter: dismiss()
            default: break
            }
        case .confirm(let action):
            if key == .down || key == .character("j") { cursor += 1 }
            if key == .up || key == .character("k") { cursor -= 1 }
            if key == .enter || key == .character("y") {
                dismiss()
                return request(action)
            }
            if key == .character("n") { dismiss() }
        case .interval(let index):
            let values = intervals
            switch key {
            case .up, .left, .backtab, .character("k"): sheet = .interval(max(0, index - 1))
            case .down, .right, .tab, .character("j"): sheet = .interval(min(index + 1, values.count - 1))
            case .enter:
                let minutes = values[index]
                if !paired {
                    cursor = 0
                    sheet = .confirm(.pair(draft, sources.map(\.id).filter(chosen.contains), minutes, newOnly.intersection(chosen)))
                } else {
                    dismiss()
                    if minutes != snapshot.interval { return request(.interval(minutes)) }
                }
            default: break
            }
        case .agents:
            switch key {
            case .up, .backtab, .character("k"): cursor = max(0, cursor - 1)
            case .down, .tab, .character("j"): cursor = max(0, min(cursor + 1, sources.count - 1))
            case .character("t") where sources.indices.contains(cursor):
                let id = sources[cursor].id
                if !newOnly.insert(id).inserted { newOnly.remove(id) }
            case .character(" ") where sources.indices.contains(cursor):
                let id = sources[cursor].id
                if !chosen.insert(id).inserted { chosen.remove(id) }
            case .enter:
                sheet = .interval(0)
            default: break
            }
        case .search, .edit: break
        case nil: return navigate(key)
        }
        return nil
    }

    private mutating func navigate(_ key: TerminalKey) -> Action? {
        switch key {
        case .tab, .right, .character("l"): select(tab + 1)
        case .backtab, .left, .character("h"): select(tab - 1)
        case .character(let c) where c.isASCII && c.isNumber:
            if let n = c.wholeNumberValue, (1...pages.count).contains(n) { select(n - 1) }
        case .up, .character("k"): focus = max(0, focus - 1)
        case .down, .character("j"): focus = min(focus + 1, max(0, rowCount - 1))
        case .character("?"): sheet = .help
        case .character("/") where node: select(1); sheet = .search
        case .character("r"): return request(.refresh)
        case .enter where page == .overview:
            if node {
                let id = selected?.id
                select(1)
                focus = sources.firstIndex(where: { $0.id == id }) ?? 0
            } else if inbox { select(1) }
            else if !busy { sheet = .edit(.address) }
        default:
            guard !busy else { return nil }
            switch key {
            case .enter where page == .sources || page == .devices:
                cursor = 0
                sheet = .actions
            case .enter, .character(" "):
                if page == .sync || page == .settings { return activate(controls[focus]) }
                if page == .sources, let source = selected {
                    if source.isClips { warn("Use personos clips enable or disable in the terminal.") }
                    else if source.isFolder { sheet = .confirm(.folder(source.id, !source.enabled)) }
                    else if source.isConnection { sheet = .confirm(.connection(source.id, !source.enabled)) }
                    else { sheet = .confirm(.source(source.id, !source.enabled)) }
                }
                if page == .devices, let peer { sheet = .confirm(.files(peer.id, !peer.allowFiles)) }
            case .character("f") where page == .devices:
                if let peer { sheet = .confirm(.files(peer.id, !peer.allowFiles)) }
            case .character("c") where page == .devices:
                if let peer { sheet = .confirm(.grantConnections(peer.id, !peer.allowConnections)) }
            case .character("v") where page == .devices:
                if let peer { sheet = .confirm(.grantReads(peer.id, peer.readsLibrary != true)) }
            case .character("t") where page == .sources:
                if let source = selected, source.isAgent { sheet = .confirm(.history(source.id, !source.history)) }
            case .character("x") where page == .sources:
                if let source = selected, source.isFolder { sheet = .confirm(.removeFolder(source.id)) }
            case .character("a"): sheet = node ? .edit(.path) : .confirm(.accept)
            case .character("s") where node: return activate(.sync)
            case .character("i") where node: return activate(.interval)
            case .character("p") where paired: return activate(.service)
            case .character("o") where paired: return request(.library)
            case .character("d"): return activate(.diagnostics)
            default: break
            }
        }
        return nil
    }

    private mutating func activate(_ control: Control) -> Action? {
        switch control {
        case .sync: sheet = .confirm(.sync)
        case .interval: sheet = .interval(intervals.firstIndex(of: snapshot.interval) ?? 0)
        case .service: sheet = .confirm(.service(!snapshot.loaded))
        case .diagnostics: return request(.diagnostics)
        case .host: sheet = .edit(.host)
        case .rename: sheet = .edit(.name)
        }
        return nil
    }

    private static func type(_ key: TerminalKey, into text: inout String, limit: Int) {
        switch key {
        case .paste(let value) where text.utf8.count + value.utf8.count <= limit &&
            value.allSatisfy(\.safeForTerminal) && NodeSettings.printable(value, limit: limit):
            text.append(contentsOf: value)
        case .backspace: if !text.isEmpty { text.removeLast() }
        case .character(let c) where text.utf8.count + c.utf8.count <= limit && c.safeForTerminal:
            text.append(c)
        default: break
        }
    }

    private mutating func edit(_ field: Field, _ key: TerminalKey) {
        guard key == .enter else { Self.type(key, into: &draft, limit: 1024); return }
        let value = draft.trimmingCharacters(in: .whitespaces)
        if value.isEmpty && field != .exclusions { warn("Enter a value to continue."); return }
        switch field {
        case .address: draft = value; sheet = .agents
        case .host: sheet = .confirm(.host(value))
        case .name:
            guard NodeSettings.printable(value, limit: 64) else { warn("Use a name of up to 64 bytes."); return }
            sheet = .confirm(.rename(value))
        case .path:
            guard (value.hasPrefix("~/") || value.hasPrefix("/")), value != "~/", value != "/" else {
                warn("Use a subfolder like ~/Documents/Notes.")
                return
            }
            path = value
            draft = ""
            sheet = .edit(.exclusions)
        case .exclusions:
            let patterns = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            sheet = .confirm(.addFolder(path, patterns.filter { !$0.isEmpty }))
        }
    }
}

extension DashboardSnapshot.Source {
    var isClips: Bool { id == "clips" }
    var isAgent: Bool { !isFolder && !isConnection && !isClips }

    var label: String {
        isFolder ? (path as NSString).lastPathComponent + "/" : Dashboard.name(id)
    }

    /// A background refresh may update counters without invalidating a review.
    var preferences: Self {
        var copy = self
        copy.eligible = 0
        copy.staged = 0
        copy.rejected = 0
        copy.skipped = 0
        copy.transfer = nil
        return copy
    }
}

extension Character {
    var safeForTerminal: Bool {
        unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) && !$0.properties.isBidiControl
        }
    }
}
