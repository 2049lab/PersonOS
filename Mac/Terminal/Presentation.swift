import Darwin
import Foundation

/// Build one bounded frame. Each style is applied after clipping, so neither a
/// long local path nor a terminal resize can cut an ANSI sequence in half.
struct Presentation {
    enum Ink: String {
        case text = "", title = "1", faint = "2", accent = "1;36", tint = "36", ok = "32", warning = "33"
        case orange = "1;38;2;255;106;72", apricot = "1;38;5;209"
    }

    let ui: Dashboard
    var state: DashboardSnapshot { ui.snapshot }
    var width: Int
    var caption = ""
    var badge = ""
    let height: Int
    private let margin: String
    private let color: Bool
    let animating: Bool
    let indicator: String
    var short: Bool { height < 21 }
    var narrow: Bool { width < 56 }
    var body = [String]()
    var limit = 0
    var room: Int { max(0, limit - body.count) }

    static func fits(_ size: (columns: Int, rows: Int)) -> Bool {
        size.columns >= 41 && size.rows >= 12
    }

    init(_ ui: Dashboard, size: (columns: Int, rows: Int), elapsed: TimeInterval? = nil) {
        self.ui = ui
        let padding = size.columns < 60 ? 1 : 3
        width = max(1, min(104, size.columns - 2 * padding))
        height = max(0, min(30, size.rows))
        margin = String(repeating: " ", count: max(0, (size.columns - width) / 2))
        color = ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        animating = color && ui.animated
        let tick = Int((elapsed ?? ProcessInfo.processInfo.systemUptime) * 5)
        indicator = animating ? ["◐", "◓", "◑", "◒"][tick % 4] : "●"
    }

    func ink(_ value: String, _ style: Ink) -> String {
        guard color, style != .text, !value.isEmpty else { return value }
        return "\u{1b}[\(style.rawValue)m\(value)\u{1b}[0m"
    }

    func repeatText(_ unit: String, _ count: Int) -> String { String(repeating: unit, count: max(0, count)) }

    func fit(_ text: String, _ limit: Int, tail: Bool = false) -> String {
        guard limit > 0 else { return "" }
        let clean = String(text.filter(\.safeForTerminal))
        guard clean.cells > limit else { return clean }
        var left = limit - 1
        var part = ""
        for char in tail ? Array(clean.reversed()) : Array(clean) {
            left -= char.cells
            if left < 0 { break }
            part.append(char)
        }
        return tail ? "…" + String(part.reversed()) : part + "…"
    }

    func cell(_ text: String, _ size: Int, _ style: Ink = .text, right: Bool = false) -> String {
        let value = fit(text, size)
        let space = repeatText(" ", size - value.cells)
        return right ? space + ink(value, style) : ink(value, style) + space
    }

    func pair(_ left: String, _ right: String, _ a: Ink = .text, _ b: Ink = .faint) -> String {
        let suffix = fit(right, max(0, width - min(left.cells, width / 2) - 1))
        return cell(left, width - suffix.cells - 1, a) + " " + ink(suffix, b)
    }

    mutating func line(_ text: String = "", _ style: Ink = .text) {
        body.append(ink(fit(text, width), style))
    }

    mutating func paragraph(_ text: String, _ style: Ink = .faint) {
        var buffer = ""
        for word in text.split(separator: " ") {
            if !buffer.isEmpty && buffer.cells + String(word).cells + 1 > width {
                line(buffer, style)
                buffer = ""
            }
            buffer += (buffer.isEmpty ? "" : " ") + word
        }
        if !buffer.isEmpty { line(buffer, style) }
    }

    mutating func field(_ name: String, _ value: String, _ style: Ink = .text) {
        body.append(pair(name, value, .faint, style))
    }

    func window(_ count: Int, _ rows: Int, _ index: Int) -> Range<Int> {
        let visible = min(count, max(1, rows))
        let first = max(0, min(index - visible / 2, count - visible))
        return first..<(first + visible)
    }

    func duration(_ minutes: Int) -> String {
        if minutes == 0 { return "—" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes) min"
    }

    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm:ss"
        return format
    }()

    private static let day: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "MMM dd"
        return format
    }()

    func stamp(_ date: Date?) -> String {
        guard let date else { return "Not yet" }
        let clock = Self.clock.string(from: date)
        if Calendar.current.isDateInToday(date) { return clock }
        return Self.day.string(from: date) + "  " + clock
    }

    var service: String { state.loaded ? "Pause service" : "Start service" }
    var sourceName: String { state.displayName.isEmpty ? "This Mac" : state.displayName }
    var transfer: String {
        if state.failures > 0 { return "Needs attention" }
        if state.pending > 0 { return "Delivery pending" }
        if state.more { return "Scan continues" }
        if let sent = state.connected { return sent ? "Reached host" : "Interrupted" }
        return state.lastPass == nil ? "No transfer yet" : "Nothing queued"
    }

    private var status: (String, Ink) {
        if !state.issue.isEmpty { return ("Check setup", .warning) }
        if !ui.paired { return ("Unpaired", .faint) }
        if state.running { return (ui.node ? "Scanning" : "Running", .ok) }
        if !state.loaded { return state.enabled ? ("Not loaded", .warning) : ("Paused", .faint) }
        if ui.inbox { return ("Restarting", .warning) }
        if state.connected == false { return ("Retry pending", .warning) }
        if state.failures > 0 || (state.lastExit ?? 0) != 0 { return ("Check scan", .warning) }
        return ("Scheduled", .ok)
    }

    // Keep the name readable in plain text and terminals with a limited palette.
    private static let suffixInk: Ink = {
        let env = ProcessInfo.processInfo.environment
        if ["truecolor", "24bit"].contains(env["COLORTERM"]) { return .orange }
        return env["TERM"]?.contains("256color") == true ? .apricot : .title
    }()

    private var header: [String] {
        let role = ui.node ? "Node" : ui.inbox ? "Inbox" : "Setup"
        let (label, style) = status
        let home = ui.page == .overview && ui.sheet == nil && ui.paired && state.issue.isEmpty
        let title = "PersonOS  /  " + role
        let statusText = indicator + " " + (ui.busy ? "Working" : label)
        let flag = fit(home ? (ui.node ? sourceName : "") : statusText, width - title.cells - 2)
        let wordmark = ink("Person", .title) + ink("OS", Self.suffixInk) + ink("  /  " + role, .faint)
        let heading = wordmark + repeatText(" ", width - title.cells - flag.cells)
                    + ink(flag, home ? .faint : ui.busy ? .accent : style)
        var rows = short ? [heading] : ["", heading, ""]

        if ui.sheet != nil && ui.sheet != .search {
            return rows
        }
        let names = ui.pages.map(\.rawValue)
        let length = names.reduce(0) { $0 + $1.cells }
        let space = (width - length) / max(1, names.count - 1)
        if space < 2 || (short && !color) {
            rows.append(pair(ui.page.rawValue, "\(ui.tab + 1) / \(names.count)", .title))
            return rows
        }
        let gap = min(5, space)
        var tabs = "", rail = ""
        for (i, name) in names.enumerated() {
            let active = ui.tab == i
            if i > 0 {
                tabs += repeatText(" ", gap)
                rail += repeatText(" ", gap)
            }
            tabs += ink(name, active ? .title : .faint)
            rail += repeatText(active ? "━" : " ", name.cells)
        }
        rows.append(tabs)
        if !short { rows.append(rail) }
        return rows
    }

    // Show the action available here. Mnemonics and alternatives live in ?.
    private var hints: [(String, String)] {
        switch ui.sheet {
        case .help: return [("↑↓", "Scroll"), ("Esc", "Back")]
        case .actions: return [("↑↓", "Move"), ("Enter", "Open"), ("Esc", "Back")]
        case .interval: return [("↑↓", "Select"), ("Enter", ui.paired ? "Save" : "Review"), ("Esc", "Back")]
        case .confirm: return [("Enter", "Confirm"), ("Esc", "Cancel")]
        case .search: return [("Enter", "Apply"), ("Esc", "Clear")]
        case .edit: return [("Enter", "Continue"), ("Esc", "Cancel")]
        case .agents: return [("Space", "Pick"), ("t", narrow ? "Scope" : "History"), ("Enter", "Next"), ("Esc", "Back")]
        case nil: break
        }
        var keys = [("←→", "Views")]
        switch ui.page {
        case .sources, .devices: keys.append(("Enter", "Actions"))
        case .activity: keys.append(("↑↓", "Scroll"))
        case .sync, .settings: keys.append(("Enter", "Open"))
        case .overview:
            if ui.node { keys.append(("Enter", "Sources")) }
            else if ui.inbox { keys.append(("Enter", "Devices")) }
            else { keys = [("Enter", "Pair"), ("a", "Receive")] }
            if ui.paired { keys.append(("o", "Library")) }
        }
        return keys + [("?", "Help"), ("q", "Quit")]
    }

    private var footer: String {
        var keys = hints
        func length() -> Int { keys.reduce(0) { $0 + $1.0.cells + 1 + $1.1.cells } }
        if length() + (keys.count - 1) * 2 > width, keys.first?.0 == "←→" { keys.removeFirst() }
        let gap = min(4, max(1, (width - length()) / max(1, keys.count - 1)))
        let split = ui.sheet == nil ? keys.count - 2 : keys.count - 1
        let extra = max(0, width - length() - gap * (keys.count - 1))
        return keys.enumerated().map { index, item in
            let padding = index == 0 ? 0 : gap + (index == split ? extra : 0)
            return repeatText(" ", padding) + ink(item.0, .title) + " " + ink(item.1, .faint)
        }.joined()
    }

    // The default C locale does not report widths for CJK paths. Use Darwin's
    // UTF-8 tables only on this rendering thread, preserving the process locale.
    private static let utf8 = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil)

    mutating func render() -> [String] {
        let old = uselocale(Self.utf8)
        defer { uselocale(old) }
        body.removeAll(keepingCapacity: true)
        guard width >= 39, height >= 12 else {
            return ["PersonOS", "Resize to 41 × 12", "q  Quit"].prefix(height).map { fit($0, width) }
        }
        var lines = header
        let note = !ui.message.isEmpty ? ui.message : state.issue
        limit = height - lines.count - (short && note.isEmpty ? 1 : 2)
        if !short { line() }
        switch ui.sheet {
        case .help: dialog { $0.shortcuts() }
        case .actions: dialog { $0.actions() }
        case .interval(let index): dialog { $0.picker(index) }
        case .confirm(let action): dialog { $0.confirm(action) }
        case .edit(let field): dialog { $0.editor(field) }
        case .agents: dialog { $0.agents() }
        case .search, nil:
            switch ui.page {
            case .activity: activity()
            case .sources: sources()
            case .devices: devices()
            case .sync, .settings: controls()
            case .overview:
                if !state.issue.isEmpty {
                    dialog {
                        $0.caption = "Status unavailable"
                        $0.paragraph("Verify the local files, then press r to refresh.")
                    }
                } else if ui.node { overview() }
                else if ui.inbox { inbox() }
                else { setup() }
            }
        }
        lines += body.prefix(limit)
        lines += Array(repeating: "", count: room)
        if !note.isEmpty { lines.append(ink(fit(note, width), ui.failed || ui.message.isEmpty ? .warning : .accent)) }
        if !short && note.isEmpty { lines.append("") }
        lines.append(footer)
        return lines.map { $0.isEmpty ? "" : margin + $0 }
    }
}

extension Character {
    var cells: Int {
        if isASCII { return 1 }
        return unicodeScalars.reduce(0) { max($0, Int(wcwidth(Int32($1.value)))) }
    }
}

extension String {
    var cells: Int { reduce(0) { $0 + $1.cells } }
}
