import SwiftUI

/// Only host-owned views can ask the user to enable collection.
enum HubDestination {
    case agents, fileImport, settings(Connector)

    init?(packageID: String) {
        switch packageID {
        case "agent-sessions": self = .agents
        case "file-import": self = .fileImport
        case "browser": self = .settings(.browser)
        case "local-folder": self = .settings(.folder)
        case "apple-health": self = .settings(.health)
        case "weflow": self = .settings(.wechat)
        case "hi": self = .settings(.hi)
        case "redoc": self = .settings(.redoc)
        default: return nil
        }
    }

    var action: String {
        switch self {
        case .agents: "选择 Agent"
        case .fileImport: "打开导入"
        case .settings: "连接设置"
        }
    }

    var name: String {
        switch self {
        case .agents: "Agent 会话"
        case .fileImport: "文件导入"
        case .settings(let item): item.name
        }
    }

    @ViewBuilder func icon(size: CGFloat) -> some View {
        switch self {
        case .agents: AppIcon(logo: nil, symbol: "terminal", size: size)
        case .fileImport: AppIcon(logo: nil, symbol: "square.and.arrow.down", tint: .indigo, size: size)
        case .settings(let item): item.icon(size: size)
        }
    }
}

enum HubLabels {
    static let profiles = [
        "calendar-exports": "日历导出文件", "contact-exports": "通讯录导出文件", "mail-exports": "邮件导出文件",
        "note-exports": "笔记导出文件", "table-exports": "表格导出文件", "transcript-exports": "字幕与逐字稿",
        "task-feed": "定时任务"
    ]
    static let icons = [
        "calendar-exports": "calendar", "contact-exports": "person.crop.square", "mail-exports": "envelope",
        "note-exports": "note.text", "table-exports": "tablecells", "transcript-exports": "captions.bubble",
        "task-feed": "clock.arrow.circlepath"
    ]
    static let sources = [
        "scheduled_tasks": "Agent 或脚本的任务结果",
        "codex": "Codex", "claude": "Claude Code", "dsh": "DeepSeek Harness", "hermes": "Hermes",
        "openclaw": "OpenClaw", "chatgpt": "ChatGPT", "chrome": "Chrome", "dia": "Dia",
        "mail": "邮件", "sms": "短信", "notes": "备忘录", "bookmarks": "书签", "calendar": "日历",
        "contacts": "通讯录", "transcript": "逐字稿", "health": "健康记录", "table": "表格",
        "folder": "本地文件夹", "wechat": "微信", "apple-health": "Apple 健康", "hi": "Hi", "redoc": "REDoc",
        "opencode": "OpenCode", "googlecalendar": "Google 日历", "outlook": "Outlook", "zoho_calendar": "Zoho 日历",
        "google-contacts": "Google 通讯录", "zoho_mail": "Zoho Mail", "gmail": "Gmail", "notion": "Notion",
        "googledocs": "Google 文档", "evernote": "Evernote", "googlesheets": "Google 表格", "excel": "Excel",
        "airtable": "Airtable", "todoist": "Todoist", "linear": "Linear", "trello": "Trello", "jira": "Jira",
        "harvest": "Harvest", "ynab": "YNAB", "zoom": "Zoom", "microsoft_teams": "Microsoft Teams", "webex": "Webex"
    ]
    static let collection = ["triggered": "事件触发", "scheduled": "定时同步", "continuous": "持续采集"]
    static let permissions = [
        "selected-files": "选中的文件或文件夹", "session-files": "本机 Agent 会话文件",
        "local-client": "本机客户端", "local-bridge": "本机通信服务", "network": "网络",
        "healthkit": "已授权的健康数据", "browser-page": "浏览器页面", "approved-excerpts": "已批准的摘录"
    ]

    static func text(_ ids: [String], _ names: [String: String]) -> String {
        ids.map { names[$0] ?? $0 }.joined(separator: "、")
    }
}

extension HubEntry {
    var folderProfile: Bool { package.runtime?.type == "file-profile-v1" }

    private var destination: HubDestination? {
        guard !folderProfile else { return nil }
        return HubDestination(packageID: package.id)
    }

    var marketName: String {
        if folderProfile && (source.isDefault || isLocal) { return HubLabels.profiles[package.id] ?? package.name }
        return destination?.name ?? package.name
    }
    var marketVersion: String {
        if isUpdate, let installedVersion { return installedVersion + " → " + package.version }
        return package.version
    }

    var dataSources: String { HubLabels.text(package.sources, HubLabels.sources) }
    var isUpdate: Bool { updateAvailable || (canInstall && (installed || bundled)) }

    func matchesMarket(_ query: String) -> Bool {
        if query.isEmpty { return true }
        let labels = [marketName, package.name, package.id, source.name, dataSources]
        let index = (labels + package.sources + (package.runtime?.extensions ?? [])).joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }

    @ViewBuilder func marketIcon(size: CGFloat) -> some View {
        if let destination { destination.icon(size: size) }
        else if folderProfile {
            AppIcon(logo: nil, symbol: HubLabels.icons[package.id] ?? "folder.badge.gearshape", tint: .iris, size: size)
        } else { AppIcon(logo: nil, symbol: "puzzlepiece.extension", size: size) }
    }

}

private struct HubActionStyle: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 16, weight: .semibold))
            .foregroundStyle(primary ? Color.white : Color.ink)
            .padding(.horizontal, 24).frame(height: 40)
            .background(primary ? Color.ink : Color.soft, in: Capsule())
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct HubMarketView: View {
    @ObservedObject var hub: HubStore
    var initialSelection: String? = nil
    var initialPackage: URL? = nil
    @Binding var findRequest: Int
    let open: (HubDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var installedOnly = false
    @State private var sourceID: String?
    @State private var selectedID: String?
    @State private var managing = false
    @State private var review: HubReview?
    @State private var targeted = false
    @State private var dropIssue = ""
    @FocusState private var searching: Bool

    private var sources: [HubSource] {
        // A removed source can still own installed packages. Keep it selectable.
        var list = hub.sources
        var seen = Set(list.map(\.id))
        for entry in hub.entries where seen.insert(entry.source.id).inserted { list.append(entry.source) }
        return list
    }

    private var visible: [HubEntry] {
        let installed = Set(hub.entries.filter(\.installed).map { $0.package.id })
        return hub.entries.filter { entry in
            // A local replacement owns the settings until it is uninstalled.
            if !entry.installed && installed.contains(entry.package.id) && (sourceID == nil || installedOnly) {
                return false
            }
            return (!installedOnly || entry.bundled || entry.installed) &&
                (sourceID == nil || sourceID == entry.source.id) && entry.matchesMarket(query)
        }
    }

    private var featured: HubEntry? {
        guard !installedOnly, sourceID == nil, query.isEmpty else { return nil }
        return visible.first { $0.source.isDefault && $0.package.id == "agent-sessions" && $0.bundled }
    }

    private var results: [HubEntry] {
        let omit = featured?.id
        let order = ["task-feed", "browser", "note-exports", "calendar-exports", "mail-exports", "local-folder",
                     "weflow", "contact-exports", "table-exports", "transcript-exports", "apple-health", "file-import"]
        return visible.filter { $0.id != omit }.sorted {
            let left = order.firstIndex(of: $0.package.id) ?? -1
            let right = order.firstIndex(of: $1.package.id) ?? -1
            return left < right
        }
    }

    var body: some View {
        let current = hub.entries.first { $0.id == selectedID }
        VStack(spacing: 0) {
            header(current)
            if let current {
                detail(current).id(current.id)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let featured { spotlight(featured).padding(.bottom, 18) }
                        filters
                        if results.isEmpty { empty.frame(minHeight: 160) }
                        else {
                            LazyVGrid(columns: [.init(.flexible(), spacing: 32), .init(.flexible())], spacing: 0) {
                                ForEach(results) { item in tile(item) }
                            }
                        }
                    }.padding(.horizontal, 28).padding(.bottom, 22)
                }.scrollBounceBehavior(.basedOnSize)
            }
            if !dropIssue.isEmpty || !hub.issue.isEmpty { warning }
        }
        .frame(width: 844, height: 598)
        .background(Color.white).foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .onAppear {
            hub.start()
            selectedID = initialSelection
            if let initialPackage { inspect(initialPackage) }
        }
        .onChange(of: findRequest) { _, _ in selectedID = nil; searching = true }
        .onChange(of: query) { _, _ in selectedID = nil }
        .overlay {
            if targeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 20).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 20).strokeBorder(Color.iris, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    Label("松开以查看插件", systemImage: "square.and.arrow.down")
                        .font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.iris)
                }.padding(12).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !hub.busy, !managing, review == nil else { return false }
            guard urls.count == 1, let url = urls.first, url.isFileURL else {
                dropIssue = "请一次拖入一个本地插件。"
                return false
            }
            inspect(url)
            return true
        } isTargeted: { targeted = $0 }
        .sheet(isPresented: $managing) {
            HubSourceManager(hub: hub) { id in
                sourceID = id
                resetFilter()
            }
        }
        .sheet(item: $review) { change in
            HubReviewView(change: change) {
                review = nil
                apply(change)
            }
        }
        .onChange(of: sources.map(\.id)) { _, ids in
            if let sourceID, !ids.contains(sourceID) { self.sourceID = nil }
        }
    }

    private func header(_ current: HubEntry?) -> some View {
        HStack(spacing: 16) {
            if current != nil {
                Button { selectedID = nil } label: {
                    Label("插件市场", systemImage: "chevron.left").font(.system(size: 18, weight: .semibold))
                }
            } else {
                Text("插件市场").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
            }
            Spacer()
            search.frame(width: 236)
            Button { dropIssue = ""; hub.clearIssue(); managing = true } label: {
                Label("管理源", systemImage: hub.sources.contains { !$0.issue.isEmpty }
                      ? "exclamationmark.triangle.fill" : "externaldrive")
                    .foregroundStyle(hub.sources.contains { !$0.issue.isEmpty } ? POS.posTextWarning : Color.ink)
            }.disabled(hub.busy)
            Button {
                if let url = HubPicker.choose(.package) { inspect(url) }
            } label: {
                Label("本地安装", systemImage: "plus")
                    .padding(.horizontal, 14).frame(height: 36)
                    .background(Color.soft, in: Capsule())
            }.disabled(hub.busy).help("选择或直接拖入 ZIP、插件文件夹或 connector.json")
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32).background(Color.soft, in: Circle())
            }.accessibilityLabel("关闭插件市场").keyboardShortcut(.cancelAction)
        }
        .font(.system(size: 15, weight: .medium)).padding(.horizontal, 28).frame(height: 78)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
            TextField("搜索插件", text: $query).textFieldStyle(.plain).focused($searching)
            if !query.isEmpty {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
                }.accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 13).font(.system(size: 16)).frame(height: 36)
        .background(Color.soft, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(searching ? Color.iris.opacity(0.65) : .clear))
    }

    private var filters: some View {
        HStack(spacing: 22) {
            ForEach([false, true], id: \.self) { installed in
                Button { installedOnly = installed } label: {
                    Text(installed ? "已安装" : "全部插件")
                        .font(.system(size: 18, weight: installedOnly == installed ? .bold : .medium))
                        .foregroundStyle(installedOnly == installed ? Color.ink : Color.hint)
                        .frame(height: 46)
                        .overlay(alignment: .bottom) {
                            if installedOnly == installed { Capsule().fill(Color.ink).frame(height: 3) }
                        }
                }.accessibilityAddTraits(installedOnly == installed ? .isSelected : [])
            }
            Spacer()
            Menu {
                Picker("筛选插件源", selection: $sourceID) {
                    Text("全部来源").tag(nil as String?)
                    ForEach(sources) { source in Text(source.name).tag(Optional(source.id)) }
                }.labelsHidden().pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Text(sources.first { $0.id == sourceID }?.name ?? "全部来源")
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("筛选插件源")
            if hub.busy { ProgressView().controlSize(.small) }
            else {
                Button { dropIssue = ""; Task { await hub.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 34)
                }.accessibilityLabel("刷新插件源").help("刷新插件源")
            }
        }.font(.system(size: 15, weight: .medium)).foregroundStyle(Color.hint)
            .overlay(alignment: .bottom) { Rule() }
    }

    private func spotlight(_ item: HubEntry) -> some View {
        ZStack(alignment: .leading) {
            HubCover()
            VStack(alignment: .leading, spacing: 8) {
                Text("Agent 会话").font(.system(size: 28, weight: .bold))
                Text("同步 Codex、Claude Code 等工具的本机对话")
                    .font(.system(size: 16)).foregroundStyle(.white.opacity(0.90))
                Button { open(.agents) } label: {
                    Text("选择 Agent").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(po: 0x26274F)).padding(.horizontal, 20)
                        .frame(height: 35).background(.white, in: Capsule())
                }.padding(.top, 9)
            }.foregroundStyle(.white).padding(.leading, 28)
        }
        .frame(height: 166).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle()).onTapGesture { selectedID = item.id }
        .accessibilityElement(children: .contain)
    }

    private func tile(_ item: HubEntry) -> some View {
        HStack(spacing: 14) {
            Button { selectedID = item.id } label: {
                HStack(spacing: 14) {
                    HubBadge(item: item, size: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.displayName).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Text(item.summary).font(.system(size: 15)).foregroundStyle(Color.hint).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.help(item.summary)
            Button {
                if item.canInstall { review = .install(item) }
                else if item.bundled && !item.installed,
                        let target = HubDestination(packageID: item.package.id) { open(target) }
                else { selectedID = item.id }
            } label: {
                Text(item.quickAction).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(item.canInstall ? Color.iris : Color.ink)
                    .frame(width: 68, height: 34)
                    .background(item.canInstall ? Color.iris.opacity(0.09) : Color.soft, in: Capsule())
            }.disabled(hub.busy).accessibilityLabel(item.quickAction + item.displayName)
        }.frame(height: 96)
            .overlay(alignment: .bottom) { Rule().padding(.leading, 66) }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            if hub.busy { ProgressView().controlSize(.small) }
            else {
                Text("没有匹配的插件").font(.system(size: 18, weight: .semibold))
                Button("查看全部") { sourceID = nil; resetFilter() }.foregroundStyle(Color.iris)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var warning: some View {
        HStack(spacing: 12) {
            Text(dropIssue.isEmpty ? hub.issue : dropIssue).foregroundStyle(POS.posTextWarning)
            Spacer()
            Button { dropIssue = ""; hub.clearIssue() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("清除提示")
        }.font(.system(size: 15)).padding(.horizontal, 28).padding(.vertical, 12)
    }

    private func detail(_ item: HubEntry) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    HStack(spacing: 20) {
                        HubBadge(item: item, size: 80)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.displayName).font(.system(size: 26, weight: .bold))
                            Text(item.summary).font(.system(size: 17)).foregroundStyle(Color.hint)
                        }
                    }
                    Rule()
                    fact("采集方式", item.method)
                    fact("可读取", HubLabels.text(item.package.permissions, HubLabels.permissions))
                    if !item.folderProfile || item.package.id != "task-feed" { fact("支持来源", item.dataSources) }
                    if let formats = item.installedExtensions ?? item.package.runtime?.extensions {
                        fact("文件格式", formats.map { $0.uppercased() }.joined(separator: "、"))
                    }
                    if let folder = item.folder { fact("同步目录", folder) }
                    if !item.status.isEmpty { fact("最近同步", item.status) }
                    if !item.reason.isEmpty && !item.installed && !item.bundled {
                        Text(item.reason).foregroundStyle(POS.posTextWarning)
                    }
                    if !item.source.issue.isEmpty { Text(item.source.issue).foregroundStyle(POS.posTextWarning) }
                    DisclosureGroup("版本与来源") {
                        VStack(alignment: .leading, spacing: 14) {
                            fact("版本", item.marketVersion)
                            fact("插件源", item.source.address.isEmpty ? item.source.name : item.source.address)
                            fact("插件标识", item.package.id)
                            fact("校验值", item.digest)
                        }.padding(.top, 10)
                    }.font(.system(size: 16, weight: .medium))
                }.padding(.top, 20).padding(.bottom, 10).padding(.horizontal, 34)
            }.scrollBounceBehavior(.basedOnSize)
            Rule()
            actions(item).disabled(hub.busy).padding(.horizontal, 34).padding(.bottom, 24)
        }.font(.system(size: 16))
    }

    private func fact(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).foregroundStyle(Color.hint).frame(width: 84, alignment: .leading)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 16)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(_ item: HubEntry) -> some View {
        HStack(spacing: POS.posSpace8) {
            if item.installed {
                Button("卸载") { review = .remove(item) }.foregroundStyle(POS.posTextDanger).font(.system(size: 16))
            }
            Spacer()
            if item.installed && item.folderProfile {
                if item.active {
                    Button("停止采集") { review = .disconnect(item) }.buttonStyle(HubActionStyle(primary: false))
                }
                Button(item.active ? "更换文件夹" : "选择文件夹") {
                    if let folder = HubPicker.choose(.folder) { review = .connect(item, folder) }
                }.buttonStyle(HubActionStyle(primary: !item.isUpdate))
            } else if item.installed || (item.bundled && !hub.entries.contains { $0.installed && $0.package.id == item.package.id }),
                      let target = HubDestination(packageID: item.package.id) {
                Button(target.action) { open(target) }.buttonStyle(HubActionStyle(primary: !item.isUpdate))
            }
            if item.canInstall {
                Button(item.isUpdate ? "更新" : "安装") { review = .install(item) }
                    .buttonStyle(HubActionStyle(primary: true))
            }
        }
    }

    private func resetFilter() {
        query = ""
        installedOnly = false
        selectedID = nil
    }

    private func inspect(_ url: URL) {
        dropIssue = ""
        Task {
            if let item = await hub.local(url) { review = .install(item, localURL: url) }
        }
    }

    private func apply(_ change: HubReview) {
        dropIssue = ""
        Task {
            switch change {
            case .install(let entry, _):
                await hub.install(entry)
                if hub.issue.isEmpty {
                    sourceID = nil
                    resetFilter()
                    selectedID = entry.id
                }
            case .remove(let entry): await hub.remove(entry)
            case .connect(let entry, let folder): await hub.connect(entry, folder: folder)
            case .disconnect(let entry): await hub.disconnect(entry)
            }
        }
    }
}

extension HubEntry {
    var displayName: String {
        let titles = ["note-exports": "笔记", "table-exports": "表格", "mail-exports": "邮件",
                      "contact-exports": "通讯录", "calendar-exports": "日历", "transcript-exports": "会议转写"]
        return source.isDefault ? titles[package.id] ?? marketName : marketName
    }

    var summary: String {
        if active { return "正在同步所选文件夹" }
        switch package.id {
        case "agent-sessions": return "保存本机编程助手的对话"
        case "task-feed": return "接收脚本和应用的定时导出"
        case "mail-exports": return "从邮件文件提取正文"
        case "note-exports": return "同步 Markdown 和印象笔记"
        case "calendar-exports": return "从日历文件同步日程"
        case "contact-exports": return "同步 vCard 名片"
        case "table-exports": return "按行保存 CSV 和 TSV 表格"
        case "transcript-exports": return "导入带时间的字幕和逐字稿"
        case "local-folder": return "跟踪文件夹中的变动"
        case "apple-health": return "同步 iPhone 健康记录"
        case "browser": return "保存网页、选区和书签"
        case "weflow": return "同步选定的微信对话"
        case "file-import": return "一次导入文件、照片和录音"
        case "hi": return "同步选定的聊天记录"
        case "redoc": return "同步所选空间中的文档"
        default: return source.name
        }
    }

    var method: String {
        switch package.id {
        case "task-feed": return "每分钟检查所选文件夹。任何程序都能写入 .posfeed 文件，无需 Agent 或 SDK。"
        case "agent-sessions": return "默认每 5 分钟同步一次。Codex 和 Claude Code 也能在每轮对话结束时通知 PersonOS。"
        default:
            if folderProfile { return "每分钟读取所选文件夹中的导出文件，跳过子目录和隐藏文件。" }
            return HubLabels.text(package.collection, HubLabels.collection)
        }
    }

    var quickAction: String {
        if canInstall { return isUpdate ? "更新" : "安装" }
        if installed { return "管理" }
        return bundled ? "打开" : "查看"
    }
}

struct HubBadge: View {
    let item: HubEntry
    let size: CGFloat

    private var look: (String, Int, Int) {
        switch item.package.id {
        case "agent-sessions": ("terminal.fill", 0x505267, 0x181928)
        case "task-feed": ("clock.arrow.circlepath", 0xA68BFD, 0x6943D4)
        case "browser": ("safari.fill", 0x4AC7FC, 0x2072DC)
        case "calendar-exports": ("calendar", 0xFF9377, 0xED464E)
        case "contact-exports": ("person.crop.rectangle", 0xAB96DB, 0x725DA4)
        case "table-exports": ("tablecells", 0x71D4AC, 0x159970)
        case "mail-exports": ("envelope.fill", 0x73ADF9, 0x3268D8)
        case "note-exports": ("note.text", 0xFFC85C, 0xEB902A)
        case "transcript-exports": ("waveform", 0x4DCEE0, 0x1491B5)
        case "local-folder": ("folder.fill", 0x65CFEA, 0x328CC7)
        case "apple-health": ("heart.fill", 0xFF849D, 0xDE315E)
        case "file-import": ("square.and.arrow.down.fill", 0x8797AD, 0x51637F)
        case "weflow": ("bubble.left.and.bubble.right.fill", 0x55D28D, 0x139E5B)
        default: ("puzzlepiece.extension.fill", 0x8797AD, 0x51637F)
        }
    }

    var body: some View {
        let style = look
        let shape = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
        if ["hi", "redoc"].contains(item.package.id) {
            item.marketIcon(size: size)
        } else {
            Image(systemName: style.0)
                .font(.system(size: size * 0.50, weight: .medium)).foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(LinearGradient(colors: [Color(po: style.1), Color(po: style.2)],
                                           startPoint: .top, endPoint: .bottom), in: shape)
                .overlay(shape.strokeBorder(.black.opacity(0.04)))
                .accessibilityHidden(true)
        }
    }
}

/// Resource-only artwork. Catalog text and remote URLs cannot inject images into the market.
private struct HubCover: View {
    var body: some View {
        ZStack(alignment: .trailing) {
            LinearGradient(colors: [Color(po: 0x1F2246), Color(po: 0x3D4080), Color(po: 0x8788D7)],
                           startPoint: .leading, endPoint: .trailing)
            RadialGradient(colors: [Color(po: 0xC1D5FF).opacity(0.7), .clear],
                           center: UnitPoint(x: 0.8, y: 1.5), startRadius: 0, endRadius: 300)
            Canvas { context, size in
                for step in 0..<36 {
                    let d = CGFloat(step)
                    var path = Path()
                    path.move(to: CGPoint(x: 240, y: size.height + 18 + d * 3))
                    path.addCurve(to: CGPoint(x: size.width + 10, y: -30 + d * 5.5),
                                  control1: CGPoint(x: 440, y: size.height + 30 - d * 6),
                                  control2: CGPoint(x: 540 + d * 4, y: -120 + d * 12))
                    context.stroke(path, with: .color(.white.opacity(0.17)), lineWidth: 0.65)
                }
            }
            ZStack {
                icon("opencode.png", fallback: "chevron.left.forwardslash.chevron.right", size: 54)
                    .rotationEffect(.degrees(-12)).offset(x: -120, y: 25)
                icon("claude.svg", fallback: "asterisk", size: 70)
                    .rotationEffect(.degrees(-8)).offset(x: -55, y: -28)
                icon("codex.png", fallback: "terminal", size: 83)
                    .rotationEffect(.degrees(9)).offset(x: 28, y: 17)
                icon("hermes.png", fallback: "paperplane.fill", size: 58)
                    .rotationEffect(.degrees(11)).offset(x: 112, y: -26)
            }
            .frame(width: 368)
        }.accessibilityHidden(true)
    }

    private func icon(_ asset: String, fallback: String, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        return Group {
            if let image = AppIcon.image(at: "AgentIcons/" + asset) {
                Image(nsImage: image).resizable().scaledToFit().padding(size * 0.15)
            } else {
                Image(systemName: fallback).font(.system(size: size * 0.48)).foregroundStyle(Color.ink)
            }
        }.frame(width: size, height: size)
            .background(LinearGradient(colors: [.white, Color(po: 0xF5F5FF)], startPoint: .top, endPoint: .bottom),
                        in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.9), lineWidth: 1.2))
            .shadow(color: Color(po: 0x131341).opacity(0.24), radius: 10, y: 8)
    }
}
