import SwiftUI

enum SourcePreference: String, CaseIterable, Sendable {
    case focus, normal, excluded
    var label: String {
        switch self {
        case .normal: String(localized: "默认")
        case .focus: String(localized: "星标")
        case .excluded: String(localized: "排除")
        }
    }
}

enum ChatScope: String, CaseIterable, Sendable {
    case direct = "1", groups = "2", service

    var label: String {
        switch self {
        case .direct: String(localized: "个人私聊")
        case .groups: String(localized: "群聊")
        case .service: String(localized: "应用与客服号")
        }
    }

    var icon: String {
        switch self {
        case .direct: "person"
        case .groups: "person.2"
        case .service: "app.badge"
        }
    }
}

/// Only discovery metadata crosses into this list. Preference changes share a transaction
/// boundary with the reader's final check before writing a local original.
struct SourceDirectory: Sendable {
    struct Entry: Identifiable, Sendable {
        let id: String
        let title: String
        let kind: String
        let subtitle: String
        let listed: Bool
        let mode: SourcePreference
        let account: String
        var spoken: Double = 0

        var priority: Int {
            switch mode {
            case .focus: 0
            case .normal: 1
            case .excluded: 2
            }
        }

        static func groupOrder(_ a: Entry, _ b: Entry) -> Bool {
            if a.priority != b.priority { return a.priority < b.priority }
            return a.spoken > b.spoken
        }

        var symbol: String {
            ChatScope(rawValue: kind)?.icon ?? "books.vertical"
        }
    }

    enum Filter: String {
        case all = "全部", direct = "私聊", groups = "群聊", service = "应用与客服", focus = "星标", excluded = "已排除"

        var label: String {
            switch self {
            case .all: String(localized: "全部")
            case .direct: String(localized: "私聊")
            case .groups: String(localized: "群聊")
            case .service: String(localized: "应用与客服")
            case .focus: String(localized: "星标")
            case .excluded: String(localized: "已排除")
            }
        }

        func includes(_ entry: Entry, query: String) -> Bool {
            let matches = switch self {
            case .all: entry.listed
            case .direct: entry.listed && entry.kind == "1"
            case .groups: entry.listed && entry.kind == "2"
            case .service: entry.listed && entry.kind == "service"
            case .focus: entry.mode == .focus
            case .excluded: entry.mode == .excluded
            }
            let label = entry.title + " " + entry.subtitle
            return matches && query.split(whereSeparator: \.isWhitespace).allSatisfy {
                label.localizedCaseInsensitiveContains(String($0))
            }
        }
    }

    let source: WorkerSource

    func account() throws -> String {
        let pin = try String(contentsOf: source.folder.appendingPathComponent("connected"), encoding: .utf8)
        guard pin.count == 64, pin.allSatisfy(\.isHexDigit) else { throw LocalFailure(String(localized: "请重新连接账号。")) }
        return pin
    }

    func database(_ pin: String) -> URL {
        source.folder.appendingPathComponent(pin).appendingPathComponent("progress.sqlite3")
    }

    struct ScopeSettings: Sendable {
        let pin: String
        var enabled: Set<ChatScope>
    }

    func scopes() throws -> ScopeSettings? {
        guard source.isChat else { return nil }
        let pin = try account()
        let file = database(pin)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let db = try SQL(file, readOnly: true)
        guard try !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='hi_scope'").isEmpty else {
            return nil
        }
        let rows = try db.run("SELECT kind FROM hi_scope WHERE enabled=1")
        guard try account() == pin else { throw LocalFailure(String(localized: "已切换账号，请重新打开。")) }
        return ScopeSettings(pin: pin, enabled: Set(rows.compactMap { ChatScope(rawValue: $0["kind"]) }))
    }

    func setScope(_ scope: ChatScope, enabled: Bool, settings: ScopeSettings) throws {
        guard source.isChat, try account() == settings.pin else { throw LocalFailure(String(localized: "已切换账号，请重新打开。")) }
        let db = try SQL(database(settings.pin))
        try db.write {
            guard try account() == settings.pin else { throw LocalFailure(String(localized: "已切换账号，请重新打开。")) }
            try db.run("UPDATE hi_scope SET enabled=? WHERE kind=?", [enabled ? "1" : "0", scope.rawValue])
        }
    }

    private func subtitle(_ value: String) -> String {
        guard source == .wechat else { return value }
        switch value {
        case "等待重试": return String(localized: "等待重试")
        case "私聊": return String(localized: "私聊")
        case "群聊": return String(localized: "群聊")
        case "公众号": return String(localized: "公众号")
        case "系统": return String(localized: "系统")
        case "其他": return String(localized: "其他")
        default: return value
        }
    }

    func load() throws -> [Entry] {
        let pin = try account()
        let file = database(pin)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let db = try SQL(file, readOnly: true)
        guard try !db.run("SELECT 1 FROM sqlite_master WHERE type='view' AND name='directory'").isEmpty else { return [] }
        let extra = source.isChat ? ",d.spoken" : ""
        let rows = try db.run("""
            SELECT d.id,d.title,d.kind,d.subtitle,p.listed,p.mode\(extra) FROM directory d
            JOIN preferences p ON d.id=p.id WHERE p.listed=1 OR p.mode!='normal'
            ORDER BY length(d.sortkey) DESC,d.sortkey DESC,d.id
            """)
        guard try account() == pin else { throw LocalFailure(String(localized: "已切换账号，请重新打开。")) }
        func group(_ kind: String, _ name: String) -> String { source.isChat ? kind + "/" + name : name }
        let grouped = Dictionary(grouping: rows, by: { group($0["kind"], $0["title"]) })
        return rows.map { row in
            let kind = row["kind"], title = row["title"], id = row["id"]
            let label = title.isEmpty ? (source == .redoc ? String(localized: "未命名空间") : String(localized: "未命名会话")) : title
            let duplicate = (grouped[group(kind, title)]?.count ?? 1) > 1
            let listed = row["listed"] == "1"
            var hints = [String]()
            if !listed { hints.append(String(localized: "最近未列出")) }
            if !row["subtitle"].isEmpty { hints.append(subtitle(row["subtitle"])) }
            if duplicate {
                let suffix = Library.hash(id).prefix(5).uppercased()
                hints.append(String(localized: "同名 · \(suffix)"))
            }
            let spoken = (Double(row["spoken"]) ?? 0) / 1000
            if kind == "2" && listed && spoken > 0 {
                let date = Date(timeIntervalSince1970: spoken)
                let time = date.formatted(date: .abbreviated, time: .shortened)
                hints.append(String(localized: "我上次发言 \(time)"))
            }
            let mode = SourcePreference(rawValue: row["mode"]) ?? .normal
            return Entry(id: id, title: label, kind: kind, subtitle: hints.joined(separator: " · "),
                         listed: listed, mode: mode,
                         account: pin, spoken: spoken)
        }
    }

    func addSpace(_ entry: Entry) throws {
        let pin = try account()
        guard source == .redoc, entry.account == pin else { throw LocalFailure(String(localized: "已切换账号，请重新添加。")) }
        let db = try SQL(database(pin))
        try db.write {
            guard try account() == pin else { throw LocalFailure(String(localized: "已切换账号，请重新添加。")) }
            try db.run("""
                INSERT INTO spaces(id,title,kind) VALUES(?,?,'team')
                ON CONFLICT(id) DO UPDATE SET title=excluded.title,
                    kind=CASE WHEN kind='personal' THEN 'personal' ELSE 'team' END
                """, [entry.id, entry.title])
            try db.run("""
                INSERT INTO preferences(id) VALUES(?)
                ON CONFLICT(id) DO UPDATE SET mode='normal',listed=1
                """, [entry.id])
        }
    }

    func set(_ mode: SourcePreference, for entry: Entry) throws {
        let pin = try account()
        guard pin == entry.account else { throw LocalFailure(String(localized: "已切换账号，请重新打开。")) }
        let db = try SQL(database(pin))
        try db.write {
            guard try account() == pin, let row = try db.run("SELECT mode FROM preferences WHERE id=?", [entry.id]).first,
                  row["mode"] == entry.mode.rawValue else {
                throw LocalFailure(String(localized: "设置已更改，请刷新后重试。"))
            }
            if source == .redoc && mode == .normal {
                try db.run("UPDATE spaces SET kind='team' WHERE id=? AND kind='candidate'", [entry.id])
            }
            try db.run("UPDATE preferences SET mode=? WHERE id=?", [mode.rawValue, entry.id])
        }
    }
}

struct SourceDirectoryView: View {
    @ObservedObject var connector: LibraryConnector
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SourceDirectory.Entry] = []
    @State private var reading: SourceDirectory.Entry?
    @State private var filter: SourceDirectory.Filter = .all
    @State private var enabled: Set<ChatScope> = [.direct, .groups]
    @State private var groupFilter = 0
    @State private var query = ""
    @State private var loading = true
    @State private var adding = false
    @State private var saving = false
    @State private var issue = ""
    @FocusState private var focused: Bool

    private var source: WorkerSource { connector.source }
    private var filters: [SourceDirectory.Filter] {
        var items: [SourceDirectory.Filter] = [.all]
        if enabled.contains(.direct) { items.append(.direct) }
        if enabled.contains(.groups) { items.append(.groups) }
        if enabled.contains(.service) { items.append(.service) }
        return items + [.focus, .excluded]
    }

    private var visible: [SourceDirectory.Entry] {
        let matches = entries.filter { filter.includes($0, query: query) }
        if source == .redoc { return matches }
        guard filter == .groups else { return matches.sorted { $0.priority < $1.priority } }
        return matches.filter { entry in
            switch groupFilter {
            case 1: entry.spoken > 0
            case 2: entry.spoken == 0
            case 3: entry.mode != .normal
            default: true
            }
        }.sorted(by: SourceDirectory.Entry.groupOrder)
    }

    var body: some View {
        let visible = self.visible
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack(spacing: POS.posSpace12) {
                Text(source.manager).font(.posPage)
                Spacer()
                if source == .redoc {
                    Button(String(localized: "添加空间")) { adding = true }.buttonStyle(POSChoice()).disabled(saving || loading)
                }
                POSIconButton(symbol: "arrow.clockwise", label: String(localized: "刷新目录")) {
                    if !connector.running { connector.refreshDirectory() }
                    Task { await reload() }
                }.disabled(saving || connector.running)
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            if source.isChat {
                HStack(spacing: POS.posSpace8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
                    TextField(String(localized: "搜索联系人或群聊"), text: $query)
                        .textFieldStyle(.plain).focused($focused)
                    if !query.isEmpty {
                        POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清空搜索")) { query = ""; focused = true }
                    }
                }
                .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeButton)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
                POSSegments(labels: filters.map { source == .wechat && $0 == .service ? String(localized: "公众号等") : $0.label }, selected: filters.firstIndex(of: filter) ?? 0, width: 81) {
                    filter = filters[$0]
                    groupFilter = 0
                }
                if filter == .groups {
                    HStack {
                        Text(String(localized: "星标靠前，其余按我最近的发言排序")).font(.posMeta).foregroundStyle(Color.hint)
                        Spacer()
                        let options = [String(localized: "全部群聊"), String(localized: "我发过言"), String(localized: "我没发过言"), String(localized: "单独设置")]
                        POSValueMenu(label: String(localized: "筛选群聊"), choices: options, current: options[groupFilter]) {
                            groupFilter = $0
                        }
                    }
                }
            }
            if visible.isEmpty {
                VStack(spacing: POS.posSpace8) {
                    if loading || (entries.isEmpty && connector.running) { ProgressView().controlSize(.small) }
                    Text(emptyLabel).font(.posControl).foregroundStyle(Color.hint)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { entry in
                            row(entry)
                            Rule()
                        }
                    }
                }
                .id("\(filter)/\(query)/\(groupFilter)")
                .scrollBounceBehavior(.basedOnSize)
            }
            Text(issue.isEmpty ? hint : issue)
                .font(.posMeta).foregroundStyle(issue.isEmpty ? Color.hint : POS.posTextWarning)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.posControl).padding(POS.posSpace24).frame(width: 552, height: source.isChat ? 540 : min(520, 144 + CGFloat(max(2, visible.count)) * 49))
        .background(Color.white).foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .task(id: connector.report.updated) { if !saving { await reload() } }
        .sheet(item: $reading) { entry in
            WeChatMessages(link: connector, chat: entry).preferredColorScheme(.light)
        }
        .sheet(isPresented: $adding) {
            AddSpaceView(connector: connector, entries: entries) {
                Task { await reload() }
            }.preferredColorScheme(.light)
        }
    }

    private var hint: String {
        return source.isChat ? String(localized: "星标会话优先同步。排除后停止同步，保留本机记录。") :
            String(localized: "与关注的人独立生效。关闭空间后仍会同步关注人拥有的文档。")
    }

    private var emptyLabel: String {
        if loading || (entries.isEmpty && connector.running) { return String(localized: "正在读取目录") }
        if source == .redoc {
            return connector.issue.isEmpty ? String(localized: "暂无空间，可通过空间链接添加") : connector.issue
        }
        if enabled.isEmpty { return String(localized: "请先开启同步范围") }
        if !query.isEmpty { return String(localized: "没有匹配结果") }
        if filter == .focus { return String(localized: "暂无星标") }
        if filter == .excluded { return String(localized: "暂无排除项") }
        return entries.isEmpty ? (connector.issue.isEmpty ? String(localized: "等待同步目录") : connector.issue) : String(localized: "此分类暂无内容")
    }

    private func row(_ entry: SourceDirectory.Entry) -> some View {
        HStack(spacing: POS.posSpace12) {
            Image(systemName: entry.symbol).foregroundStyle(Color.hint).frame(width: POS.posSpace20)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).lineLimit(1).truncationMode(.middle).help(entry.title)
                if !entry.subtitle.isEmpty {
                    Text(entry.subtitle).lineLimit(1).font(.posMeta).foregroundStyle(Color.hint)
                }
            }
            Spacer(minLength: POS.posSpace4)
            if source == .wechat, entry.mode != .excluded, entry.listed,
               let scope = ChatScope(rawValue: entry.kind), enabled.contains(scope) {
                Button(String(localized: "查看")) { reading = entry }.buttonStyle(POSChoice())
            }
            if source == .redoc {
                Toggle(String(localized: "跟踪\(entry.title)"), isOn: Binding(
                    get: { entry.mode != .excluded },
                    set: { change(entry, $0 ? .normal : .excluded) }
                )).toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(saving)
            } else {
                Menu {
                    ForEach(SourcePreference.allCases, id: \.rawValue) { mode in
                        Button { change(entry, mode) } label: {
                            if entry.mode == mode { Label(mode.label, systemImage: "checkmark") }
                            else { Text(mode.label) }
                        }
                    }
                } label: {
                    HStack(spacing: POS.posSpace8) {
                        if entry.mode == .focus { Image(systemName: "star.fill").font(.posMeta) }
                        Text(entry.mode.label)
                        Image(systemName: "chevron.up.chevron.down").font(.posMeta)
                    }.foregroundStyle(entry.mode == .focus ? Color.iris : Color.muted)
                        .padding(.vertical, POS.posSpace8).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(saving)
                .accessibilityLabel(String(localized: "\(entry.title)的同步偏好")).accessibilityValue(entry.mode.label)
            }
        }.frame(minHeight: 48).padding(.horizontal, POS.posSpace4)
    }

    @MainActor private func reload() async {
        let directory = SourceDirectory(source: source)
        do {
            let (rows, settings) = try await Task.detached { (try directory.load(), try directory.scopes()) }.value
            guard !Task.isCancelled else { return }
            if let settings { enabled = settings.enabled }
            if !filters.contains(filter) { filter = .all }
            entries = rows
            issue = ""
        } catch {
            issue = String(localized: "读取目录失败，请刷新后重试。")
        }
        loading = false
    }

    private func change(_ entry: SourceDirectory.Entry, _ mode: SourcePreference) {
        guard mode != entry.mode, !saving else { return }
        let directory = SourceDirectory(source: source)
        saving = true
        Task {
            defer { saving = false }
            do {
                try await Task.detached { try directory.set(mode, for: entry) }.value
                await reload()
                if mode != .excluded { connector.schedule(refresh: true) }
            } catch {
                issue = (error as? LocalFailure)?.message ?? String(localized: "未能保存设置，请重试。")
            }
        }
    }
}

private struct AddSpaceView: View {
    @ObservedObject var connector: LibraryConnector
    let entries: [SourceDirectory.Entry]
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var candidate: SourceDirectory.Entry?
    @State private var issue = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            Text(String(localized: "添加空间")).font(.posPage)
            TextField(String(localized: "粘贴空间链接"), text: $link)
                .textFieldStyle(.roundedBorder).disabled(busy)
                .onChange(of: link) { _, _ in candidate = nil; issue = "" }
            if let space = candidate {
                Label(space.title, systemImage: "books.vertical").font(.posTitle)
                Text(String(localized: "开启后，同步这个空间里你能读取的所有普通文档，包括他人写的文档。"))
                    .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
            HStack(spacing: POS.posSpace8) {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(candidate == nil ? String(localized: "检查链接") : String(localized: "确认跟踪")) { submit() }
                    .buttonStyle(POSChoice(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(busy || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .font(.posControl).padding(POS.posSpace24).frame(width: 440)
        .background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
    }

    private func submit() {
        guard !busy else { return }
        busy = true
        issue = ""
        Task {
            defer { busy = false }
            do {
                if let candidate {
                    let directory = SourceDirectory(source: .redoc)
                    try await Task.detached { try directory.addSpace(candidate) }.value
                    connector.schedule(refresh: true)
                    saved()
                    dismiss()
                } else {
                    let space = try await connector.lookupSpace(link.trimmingCharacters(in: .whitespacesAndNewlines))
                    if entries.contains(where: { $0.id == space.id && $0.mode != .excluded }) {
                        issue = String(localized: "已在跟踪「\(space.title)」。")
                    } else { candidate = space }
                }
            } catch {
                issue = (error as? LocalFailure)?.message ?? String(localized: "未能添加空间，请重试。")
            }
        }
    }
}
