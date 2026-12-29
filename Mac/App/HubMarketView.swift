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
        configuration.label.font(.system(size: 15, weight: .semibold))
            .foregroundStyle(primary ? Color.white : Color.ink)
            .padding(.horizontal, 24).frame(height: 34)
            .background(primary ? Color.ink : Color.soft, in: Capsule())
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct HubBrowser {
    var visible = false
    var installedOnly = false
    var sourceID: String?
    var selectedID: String?
    var managing = false
    var review: HubReview?
    var hovered: String?
    var position = ScrollPosition(edge: .top)
}

/// The market uses the gallery's search, navigation, columns and native settings.
extension ConnectorGallery {
    var marketSources: [HubSource] {
        var list = hub.sources
        var seen = Set(list.map(\.id))
        for entry in hub.entries where seen.insert(entry.source.id).inserted { list.append(entry.source) }
        return list
    }

    private var marketEntries: [HubEntry] {
        let installed = Set(hub.entries.filter(\.installed).map { $0.package.id })
        return hub.entries.filter { entry in
            if !entry.installed && installed.contains(entry.package.id)
                && (market.sourceID == nil || market.installedOnly) { return false }
            return (!market.installedOnly || entry.bundled || entry.installed) &&
                (market.sourceID == nil || market.sourceID == entry.source.id) && entry.matchesMarket(query)
        }
    }

    @ViewBuilder var marketFilters: some View {
        if market.selectedID != nil {
            Button { market.selectedID = nil } label: {
                Label("返回市场", systemImage: "chevron.left").font(.posTitle)
            }.buttonStyle(.plain)
        } else {
            Menu {
                Picker("插件源", selection: $market.sourceID) {
                    Text("全部来源").tag(nil as String?)
                    ForEach(marketSources) { source in Text(source.name).tag(Optional(source.id)) }
                }.labelsHidden().pickerStyle(.inline)
                Divider()
                Button("管理插件源…") { market.managing = true }
            } label: {
                HStack(spacing: 5) {
                    Text(marketSources.first { $0.id == market.sourceID }?.name ?? "全部来源")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 150, alignment: .trailing)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).font(.posControl)
                .foregroundStyle(Color.hint).accessibilityLabel("筛选插件源")
            Button { hub.clearIssue(); market.managing = true } label: {
                HStack(spacing: 4) {
                    Text("管理源")
                    Image(systemName: hub.sources.contains { !$0.issue.isEmpty } ? "exclamationmark.triangle" : "arrow.up.right")
                        .imageScale(.small)
                }.font(.posControl).foregroundStyle(Color.hint)
            }.buttonStyle(.plain).fixedSize().disabled(hub.busy)
            Divider().frame(height: POS.posSpace16)
            Menu {
                Picker("安装状态", selection: $market.installedOnly) {
                    Text("全部插件").tag(false)
                    Text("已安装").tag(true)
                }.labelsHidden().pickerStyle(.inline)
            } label: {
                Image(systemName: market.installedOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    .font(.posSection).foregroundStyle(market.installedOnly ? Color.iris : Color.hint)
                    .frame(width: POS.posSizeBadge, height: POS.posSizeBadge).contentShape(Rectangle())
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().accessibilityLabel("筛选安装状态")
        }
    }

    var marketContent: some View {
        let items = marketEntries
        let current = hub.entries.first { $0.id == market.selectedID }
        return VStack(spacing: 0) {
            if !hub.issue.isEmpty {
                HStack {
                    Text(hub.issue).foregroundStyle(POS.posTextWarning).font(.system(size: 14))
                    Spacer()
                    POSIconButton(symbol: "xmark", label: "清除提示") { hub.clearIssue() }
                }.padding(.horizontal, 32).padding(.top, 8)
            }
            if let current {
                detail(current).id(current.id).padding(.horizontal, 10)
            } else if items.isEmpty {
                VStack(spacing: 12) {
                    Text("没有匹配的插件").font(.posSection)
                    Button("查看全部") { showMarket() }.buttonStyle(POSChoice())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        marketGroup("可更新", items.filter(\.isUpdate))
                        marketGroup("可安装", items.filter { !$0.isUpdate && !$0.installed && !$0.bundled && $0.canInstall })
                        marketGroup("已安装", items.filter { !$0.isUpdate && $0.installed })
                        marketGroup("内置", items.filter { !$0.isUpdate && !$0.installed && $0.bundled })
                        marketGroup("暂不可用", items.filter { !$0.installed && !$0.bundled && !$0.canInstall })
                    }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 32)
                }
                .scrollPosition($market.position)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: query) { _, _ in market.position.scrollTo(edge: .top) }
                .onChange(of: market.sourceID) { _, _ in market.position.scrollTo(edge: .top) }
                .onChange(of: market.installedOnly) { _, _ in market.position.scrollTo(edge: .top) }
            }
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func marketGroup(_ title: String, _ entries: [HubEntry]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.system(size: 16, weight: .semibold)).padding(.leading, 8)
                    .frame(height: 24).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(entries) { entry in marketTile(entry) }
                }
            }
        }
    }

    private func marketTile(_ item: HubEntry) -> some View {
        let target = HubDestination(packageID: item.package.id)
        let canOpen = (item.bundled || item.installed) && !item.folderProfile &&
            !hub.entries.contains { $0.installed && $0.id != item.id && $0.package.id == item.package.id }
        return HStack(spacing: 12) {
            Button {
                if canOpen, let target { open(target) } else { market.selectedID = item.id }
            } label: {
                HStack(spacing: 12) {
                    HubBadge(item: item, size: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayName).font(.system(size: 15, weight: .medium))
                        Text(item.summary).font(.system(size: 14)).foregroundStyle(Color.muted)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 58).contentShape(Rectangle())
            }.help(item.summary)
            if item.canInstall {
                Button { market.review = .install(item) } label: {
                    Image(systemName: item.isUpdate ? "arrow.down.circle" : "plus")
                        .font(.system(size: 16)).frame(width: 28, height: 32).contentShape(Rectangle())
                }.accessibilityLabel(item.quickAction + item.displayName).help(item.quickAction).disabled(hub.busy)
            } else {
                Menu {
                    if canOpen, let target { Button(target.action) { open(target) } }
                    if item.installed && item.folderProfile {
                        Button(item.active ? "更换文件夹…" : "选择文件夹…") {
                            if let url = HubPicker.choose(.folder) { market.review = .connect(item, url) }
                        }
                        if item.active { Button("停止采集") { market.review = .disconnect(item) } }
                    }
                    Button("插件详情") { market.selectedID = item.id }
                    if item.installed {
                        Divider()
                        Button("卸载…", role: .destructive) { market.review = .remove(item) }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 32).contentShape(Rectangle())
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                    .accessibilityLabel(item.displayName + "选项").disabled(hub.busy)
            }
        }.padding(.horizontal, 8)
            .background(market.hovered == item.id ? Color.soft : .clear, in: RoundedRectangle(cornerRadius: 11))
            .onHover { inside in
                if inside { market.hovered = item.id } else if market.hovered == item.id { market.hovered = nil }
            }
    }

    private func detail(_ item: HubEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        HubBadge(item: item, size: 46)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.displayName).font(.system(size: 20, weight: .semibold))
                            Text(item.summary).font(.system(size: 15)).foregroundStyle(Color.hint)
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
                }.padding(.top, 20).padding(.bottom, 10).padding(.horizontal, 22)
            }.scrollBounceBehavior(.basedOnSize)
            Rule()
            actions(item).disabled(hub.busy).padding(.horizontal, 22).padding(.bottom, 15)
        }.font(.system(size: 15))
    }

    private func fact(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).foregroundStyle(Color.hint).frame(width: 68, alignment: .leading)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(_ item: HubEntry) -> some View {
        HStack(spacing: POS.posSpace8) {
            if item.installed {
                Button("卸载") { market.review = .remove(item) }.foregroundStyle(POS.posTextDanger).font(.system(size: 15))
            }
            Spacer()
            if item.installed && item.folderProfile {
                if item.active {
                    Button("停止采集") { market.review = .disconnect(item) }.buttonStyle(HubActionStyle(primary: false))
                }
                Button(item.active ? "更换文件夹" : "选择文件夹") {
                    if let folder = HubPicker.choose(.folder) { market.review = .connect(item, folder) }
                }.buttonStyle(HubActionStyle(primary: !item.isUpdate))
            } else if item.installed || (item.bundled && !hub.entries.contains { $0.installed && $0.package.id == item.package.id }),
                      let target = HubDestination(packageID: item.package.id) {
                Button(target.action) { open(target) }.buttonStyle(HubActionStyle(primary: !item.isUpdate))
            }
            if item.canInstall {
                Button(item.isUpdate ? "更新" : "安装") { market.review = .install(item) }
                    .buttonStyle(HubActionStyle(primary: true))
            }
        }
    }

    func inspect(_ url: URL) {
        Task {
            if let item = await hub.local(url) { market.review = .install(item, localURL: url) }
            else if !hub.issue.isEmpty { showMarket() }
        }
    }

    func apply(_ change: HubReview) {
        Task {
            switch change {
            case .install(let entry, _):
                await hub.install(entry)
                if hub.issue.isEmpty { showMarket(selection: entry.id) }
                else if !market.visible { showMarket() }
            case .remove(let entry):
                await hub.remove(entry)
                if hub.issue.isEmpty { market.selectedID = nil }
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
        case "mail-exports": return "从 EML 和 MBOX 读取邮件正文"
        case "note-exports": return "同步 Markdown 和印象笔记"
        case "calendar-exports": return "从 ICS 文件同步日程"
        case "contact-exports": return "从 vCard 文件导入联系人"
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

    private var mark: (String, Int) {
        switch item.package.id {
        case "agent-sessions": ("terminal", 0x40445A)
        case "task-feed": ("clock.arrow.circlepath", 0x7255BE)
        case "browser": ("safari", 0x3976C2)
        case "calendar-exports": ("calendar", 0xC25349)
        case "contact-exports": ("person.crop.rectangle", 0x7758A4)
        case "table-exports": ("tablecells", 0x29896D)
        case "mail-exports": ("envelope", 0x416CBD)
        case "note-exports": ("note.text", 0xA87425)
        case "transcript-exports": ("waveform", 0x218492)
        case "local-folder": ("folder", 0x3581A8)
        case "apple-health": ("heart", 0xC65170)
        case "file-import": ("square.and.arrow.down", 0x556783)
        case "weflow": ("bubble.left.and.bubble.right", 0x27845E)
        default: ("puzzlepiece.extension", 0x586286)
        }
    }

    // Use only local system artwork. A repository cannot supply an icon path or a URL.
    private static let artwork: [String: NSImage] = {
        let apps = ["mail-exports": "Mail", "note-exports": "Notes", "contact-exports": "Contacts",
                    "calendar-exports": "Calendar", "agent-sessions": "Utilities/Terminal",
                    "file-import": "Preview", "task-feed": "Shortcuts"]
        return apps.compactMapValues { name in
            let path = "/System/Applications/" + name + ".app"
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return NSWorkspace.shared.icon(forFile: path)
        }
    }()

    var body: some View {
        let style = mark
        let tint = Color(po: style.1)
        if item.source.isDefault, let icon = Self.artwork[item.package.id] {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if ["hi", "redoc"].contains(item.package.id) {
            item.marketIcon(size: size)
        } else {
            Image(systemName: style.0).font(.system(size: size * 0.54, weight: .medium)).foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}
