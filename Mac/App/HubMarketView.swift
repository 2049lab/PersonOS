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
        case "app-activity": self = .settings(.appActivity)
        case "apple-planner": self = .settings(.applePlanner)
        case "weflow": self = .settings(.wechat)
        default: return nil
        }
    }

    var action: String {
        switch self {
        case .agents: String(localized: "选择 Agent")
        case .fileImport: String(localized: "打开导入")
        case .settings: String(localized: "连接设置")
        }
    }

    var name: String {
        switch self {
        case .agents: String(localized: "Agent 会话")
        case .fileImport: String(localized: "文件导入")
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
    static let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? true
    static let separator = String(localized: "、")
    static let profiles: [String: String] = [
        "calendar-exports": String(localized: "日历导出文件"), "contact-exports": String(localized: "通讯录导出文件"), "mail-exports": String(localized: "邮件导出文件"),
        "note-exports": String(localized: "笔记导出文件"), "table-exports": String(localized: "表格导出文件"), "transcript-exports": String(localized: "字幕与逐字稿"),
        "task-feed": String(localized: "定时任务")
    ]
    static let icons = [
        "calendar-exports": "calendar", "contact-exports": "person.crop.square", "mail-exports": "envelope",
        "note-exports": "note.text", "table-exports": "tablecells", "transcript-exports": "captions.bubble",
        "task-feed": "clock.arrow.circlepath"
    ]
    static let sources: [String: String] = [
        "scheduled_tasks": String(localized: "Agent 或脚本的任务结果"), "app-activity": String(localized: "本机前台应用"),
        "apple-planner": String(localized: "Apple 日历与提醒事项"), "reminders": String(localized: "提醒事项"),
        "codex": "Codex", "claude": "Claude Code", "dsh": "DeepSeek Harness", "hermes": "Hermes",
        "gemini": "Gemini CLI", "kimi": "Kimi CLI",
        "openclaw": "OpenClaw", "chatgpt": "ChatGPT", "chrome": "Chrome", "dia": "Dia",
        "mail": String(localized: "邮件"), "sms": String(localized: "短信"), "notes": String(localized: "备忘录"), "bookmarks": String(localized: "书签"), "calendar": String(localized: "日历"),
        "contacts": String(localized: "通讯录"), "transcript": String(localized: "逐字稿"), "health": String(localized: "健康记录"), "table": String(localized: "表格"),
        "folder": String(localized: "本地文件夹"), "wechat": String(localized: "微信"), "apple-health": String(localized: "Apple 健康"),
        "opencode": "OpenCode", "googlecalendar": String(localized: "Google 日历"), "outlook": "Outlook", "zoho_calendar": String(localized: "Zoho 日历"),
        "google-contacts": String(localized: "Google 通讯录"), "zoho_mail": "Zoho Mail", "gmail": "Gmail", "notion": "Notion",
        "googledocs": String(localized: "Google 文档"), "evernote": "Evernote", "googlesheets": String(localized: "Google 表格"), "excel": "Excel",
        "airtable": "Airtable", "todoist": "Todoist", "linear": "Linear", "trello": "Trello", "jira": "Jira",
        "harvest": "Harvest", "ynab": "YNAB", "zoom": "Zoom", "microsoft_teams": "Microsoft Teams", "webex": "Webex",
        "google-calendar": String(localized: "Google 日历"),
        "hugging_face": "Hugging Face", "huggingface": "Hugging Face",
        "microsoft_365": "Microsoft 365", "microsoft-365": "Microsoft 365", "one_drive": "OneDrive",
        "onenote": "OneNote", "microsoft_todo": "Microsoft To Do", "microsoft_planner": "Microsoft Planner",
        "zoho_tasks": "Zoho Tasks", "zoho_notes": "Zoho Notes", "zohomail": "Zoho Mail",
        "zohocalendar": String(localized: "Zoho 日历"), "zohotasks": "Zoho Tasks", "zohonotes": "Zoho Notes"
    ]
    static let collection: [String: String] = ["triggered": String(localized: "事件触发"), "scheduled": String(localized: "定时同步"), "continuous": String(localized: "持续采集")]
    static let permissions: [String: String] = [
        "selected-files": String(localized: "选中的文件或文件夹"), "session-files": String(localized: "本机 Agent 会话文件"),
        "local-client": String(localized: "本机客户端"), "local-bridge": String(localized: "本机通信服务"), "network": String(localized: "网络"),
        "healthkit": String(localized: "已授权的健康数据"), "browser-page": String(localized: "浏览器页面"), "approved-excerpts": String(localized: "已批准的摘录")
    ]

    static func text(_ ids: [String], _ names: [String: String]) -> String {
        ids.map { names[$0] ?? $0 }.joined(separator: HubLabels.separator)
    }
}

extension HubEntry {
    /// These feeds describe a file or a meeting space, without its contents or evidence of attendance.
    var limitedMetadata: Bool {
        source.isDefault && listing == nil && ["googlemeet", "box-live", "dropbox-live"].contains(package.id)
    }

    var folderProfile: Bool { package.runtime?.type == "file-profile-v1" }

    var optionalSource: WorkerSource? {
        guard let source = WorkerSource(packageID: package.id), source.requiresInstallation else { return nil }
        return source
    }

    // An old default catalog may still contain optional workers. Only a chosen market
    // may advertise them. Existing installations stay visible for removal or repair.
    var listed: Bool { installed || !source.isDefault || optionalSource == nil }

    var destination: HubDestination? {
        guard !folderProfile && !snapshotProfile else { return nil }
        if let source = optionalSource {
            guard installed, package.runtime?.type == "python-worker-v1",
                  let script = HubStore.worker(source.packageID),
                  script.deletingLastPathComponent().lastPathComponent == installedDigest else { return nil }
            return .settings(source.isChat ? .hi : .redoc)
        }
        return HubDestination(packageID: package.id)
    }

    var native: Connector? {
        guard case .settings(let item) = destination else { return nil }
        return item
    }

    var marketName: String {
        if folderProfile && (source.isDefault || isLocal) { return HubLabels.profiles[package.id] ?? package.name }
        if let destination { return destination.name }
        if source.isDefault, listing == nil, publisherUnknown != true, let title = Self.titles[package.id] { return title }
        return package.name
    }
    var marketVersion: String {
        if isUpdate, let installedVersion { return installedVersion + " → " + package.version }
        return package.version
    }

    var dataSources: String {
        if snapshotProfile && package.sources == [package.id] { return displayName }
        // A package may publish both the current and legacy IDs of the same service.
        var names = Set<String>()
        return package.sources.map { HubLabels.sources[$0] ?? $0 }
            .filter { names.insert($0).inserted }
            .joined(separator: HubLabels.separator)
    }
    var isUpdate: Bool { updateAvailable || (canInstall && (installed || bundled)) }

    func matchesMarket(_ query: String) -> Bool {
        guard listed else { return false }
        if query.isEmpty { return true }
        if let native, native.matches(query) { return true }
        let mode: String
        // Index aliases in both languages, including when the UI is switched.
        if snapshotUsesRepositories { mode = "本地仓库 Git 提交 自动同步 local repositories repos commits auto sync" }
        else if needsExport { mode = "文件导入 手动导出 import file manual export" }
        else if scope == .local || scope == .directory { mode = "本地直连 自动同步 local direct auto sync" }
        else { mode = snapshotProfile ? "账号直连 自动同步 account direct auto sync" : "" }
        let alias = source.isDefault && listing == nil ? Self.searchNames[package.id] ?? "" : ""
        let labels = [mode, alias, publisher().label, marketName, cardName, codeCollector?.section ?? "",
                      displayName, package.name, package.id, source.name, source.displayName, dataSources, summary]
        let index = (labels + package.sources + (package.runtime?.extensions ?? [])).joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }

    @ViewBuilder func marketIcon(size: CGFloat) -> some View {
        if snapshotProfile { snapshotIcon(size: size) }
        else if let destination { destination.icon(size: size) }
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

extension HubSource {
    var displayName: String {
        id == "local" && address.isEmpty ? String(localized: "本地安装") : name
    }

    var marketTitle: String {
        guard !isDefault, let url = URL(string: address), url.scheme == "https" else { return displayName }
        return url.path.split(separator: "/").suffix(2).joined(separator: "/")
    }
}

enum HubOrder: String, CaseIterable {
    case featured = "默认排序", name = "按名称排序"

    var title: String {
        self == .featured ? String(localized: "默认排序") : String(localized: "按名称排序")
    }
}

/// Group by the content being collected. An export, account and native integration
/// for the same kind of content should be discoverable together.
enum HubCategory: String, CaseIterable {
    case messages = "聊天与邮件"
    case organize = "日程与任务"
    case reading = "文档与阅读"
    case assistant = "AI 对话"
    case work = "开发与协作"
    case life = "生活与健康"
    case devices = "智能硬件"
    case automation = "本地与自动化"
    case imports = "文件导入"
    case other = "更多采集器"

    var title: String {
        switch self {
        case .messages: String(localized: "聊天与邮件")
        case .organize: String(localized: "日程与任务")
        case .reading: String(localized: "文档与阅读")
        case .assistant: String(localized: "AI 对话")
        case .work: String(localized: "开发与协作")
        case .life: String(localized: "生活与健康")
        case .devices: String(localized: "智能硬件")
        case .automation: String(localized: "本地与自动化")
        case .imports: String(localized: "文件导入")
        case .other: String(localized: "更多采集器")
        }
    }

    private static let sources: [String: Self] = {
        let groups: [Self: [String]] = [
            .messages: ["v2ex", "mastodon", "slack-live", "discord-live", "googlechat", "pushbullet", "wechat", "gmail", "mail", "sms", "telegram", "whatsapp", "slack", "discord",
                        "googlecontacts", "contacts", "google-contacts", "outlook", "zoho_mail"],
            .organize: ["apple-planner", "vnote", "dida", "ticktick", "things", "habitica", "habitify", "amazingmarvin", "beeminder", "calcom", "calendly", "googleclassroom", "wrike", "monday", "calendar", "googlecalendar", "googletasks", "todoist", "trello", "asana", "clickup", "zoho_calendar"],
            .reading: ["audiobookshelf", "wanikani", "koreader", "zotero-local", "calibre", "logseq", "memos", "linkding", "simpread", "apple-notes", "obsidian", "joplin", "yuque", "siyuan", "bear", "anki", "zhihu", "flomo", "instapaper", "karakeep", "miniflux", "zotero", "wordpress", "devto", "readwise", "readwisereader", "pinboard", "linkhut", "dropbox-live", "box-live", "googleslides",
                       "googlesheets", "microsoft-365", "zoho-office", "confluence", "browser", "chrome", "safari", "dia", "notion", "raindrop", "googledrive",
                       "notes", "bookmarks", "googledocs", "evernote", "transcript", "table"],
            .assistant: ["cursor", "trae", "copilot", "chatgpt", "claude", "codex", "opencode", "hermes", "openclaw", "dsh", "gemini", "kimi"],
            .work: ["tencent-meeting", "feishu", "dingtalk", "wecom", "rescuetime", "zoom", "webex", "bitbucket", "capsulecrm", "dart", "googlemeet", "wakatime", "huggingface", "fathom", "pagerduty", "sentry", "attio", "pipedrive",
                    "airtable", "figma", "git-activity", "github", "githubnotifications", "gitlab", "linear", "toggl", "clockify", "harvest", "jira"],
            .life: ["gadgetbridge", "home-assistant", "listenbrainz", "bangumi", "lichess", "hevy", "eventbrite", "splitwise", "exist", "apple-health", "health", "strava", "spotify", "youtube"],
            .automation: ["file-import", "folder", "scheduled_tasks", "app-activity"]
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { group, ids in ids.map { ($0, group) } })
    }()

    static func category(for item: HubEntry) -> Self {
        if item.needsExport { return .imports }
        if let source = item.optionalSource { return source.isChat ? .messages : .reading }
        if let known = sources[item.package.id] { return known }
        if let first = item.package.sources.compactMap({ sources[$0] }).first { return first }
        return item.folderProfile ? .automation : .other
    }

    static func category(for connector: Connector) -> Self {
        switch connector {
        case .agent: .assistant
        case .hi, .wechat: .messages
        case .redoc, .browser: .reading
        case .health: .life
        case .folder, .appActivity: .automation
        case .applePlanner: .organize
        }
    }

    /// Put recognizable services first in the two-row preview, then show every remaining entry.
    var preview: [String] {
        switch self {
        case .messages: ["weflow", "gmail", "slack-live", "discord-live"]
        case .organize: ["apple-planner", "googlecalendar", "todoist", "trello"]
        case .reading: ["notion", "microsoft-365", "browser", "readwise"]
        case .work: ["github", "gitlab", "linear", "toggl"]
        default: []
        }
    }
}

struct HubBrowser {
    var category: HubCategory?
    var order: HubOrder = .featured
    var installedOnly = false
    var sourceID: String?
    var selectedID: String?
    var managing = false
    var review: HubReview?
    var hovered: String?
    var position = ScrollPosition(edge: .top)

    func selection(in entries: [HubEntry]) -> HubEntry? {
        guard let selectedID else { return nil }
        return entries.first { $0.id == selectedID }
    }

    func listing(_ entries: [HubEntry], query: String, forCategoryMenu: Bool = false) -> HubListing {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeHost = sourceID == nil || installedOnly
        let discovery = !forCategoryMenu && !installedOnly && sourceID == nil && category == nil && search.isEmpty
        func includes(_ group: HubCategory) -> Bool { category == nil || category == group }
        func matchesTitle(_ group: HubCategory) -> Bool {
            !search.isEmpty && (group.title.localizedCaseInsensitiveContains(search) ||
                group.rawValue.localizedCaseInsensitiveContains(search))
        }
        var list = HubListing()
        if includeHost {
            if includes(.assistant) {
                list.agents = Connector.Filter.agents.items(matching: matchesTitle(.assistant) ? "" : search)
            }
            if !installedOnly && includes(.devices) {
                list.devices = Connector.Filter.hardware.devices(matching: search)
            }
            // A native connection remains manageable after its marketplace is removed.
            let represented = Set(entries.filter { $0.bundled || $0.installed }.compactMap(\.native))
            list.standalone = Connector.Filter.apps.items(matching: "").filter { item in
                let group = HubCategory.category(for: item)
                return includes(group) && !represented.contains(item) && (matchesTitle(group) || item.matches(search))
            }
        }

        let installed = Set(entries.filter(\.installed).map { $0.package.id })
        for item in entries where item.listed {
            if item.source.isDefault && item.package.id == "agent-sessions" { continue }
            if installedOnly {
                guard item.installed || (item.bundled && !installed.contains(item.package.id)) else { continue }
            } else if let sourceID {
                guard item.source.id == sourceID else { continue }
            } else if !item.source.isDefault { continue }
            // Keep updates reachable even when the package is no longer a featured source.
            if discovery && item.source.isDefault && !item.isUpdate && (item.needsExport || item.limitedMetadata) {
                continue
            }
            let group = HubCategory.category(for: item)
            guard includes(group), matchesTitle(group) || item.matchesMarket(search) else { continue }
            if item.isUpdate { list.updates.append(item) }
            else if !item.installed && !item.bundled && !item.canInstall { list.unavailable.append(item) }
            else { list.groups[group, default: []].append(item) }
        }
        if order == .name {
            list.updates.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            list.unavailable.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
        list.groupCodeCollectors(installedOnly: installedOnly, query: search)
        return list
    }
}

enum HubCard: Identifiable {
    case package(HubEntry), connector(Connector), device(SmartHardware)

    var id: String {
        switch self {
        case .package(let item): "package:" + item.id
        case .connector(let item): "connector:" + item.name
        case .device(let item): "device:" + item.rawValue
        }
    }

    var name: String {
        switch self {
        case .package(let item): item.cardName
        case .connector(let item): item.name
        case .device(let item): item.name
        }
    }
}

struct HubListing {
    var folded = Set<String>()

    func visible(_ items: [HubEntry]) -> [HubEntry] {
        items.filter { !folded.contains($0.id) }
    }

    var groups = [HubCategory: [HubEntry]]()
    var updates = [HubEntry]()
    var unavailable = [HubEntry]()
    var standalone = [Connector]()
    var agents = [Connector]()
    var devices = [SmartHardware]()

    var categories: [HubCategory] {
        var present = Set(groups.keys)
        if !devices.isEmpty { present.insert(.devices) }
        if !agents.isEmpty { present.insert(.assistant) }
        present.formUnion(standalone.map { HubCategory.category(for: $0) })
        present.formUnion((updates + unavailable).map { HubCategory.category(for: $0) })
        return HubCategory.allCases.filter { present.contains($0) }
    }

    func cards(in group: HubCategory, order: HubOrder) -> [HubCard] {
        var cards = standalone.filter { HubCategory.category(for: $0) == group }.map(HubCard.connector)
        if group == .assistant { cards += agents.map(HubCard.connector) }
        if group == .devices { cards += devices.map(HubCard.device) }
        let priority = group.preview
        let packages = visible(groups[group] ?? []).sorted { lhs, rhs in
            (priority.firstIndex(of: lhs.package.id) ?? priority.count) <
                (priority.firstIndex(of: rhs.package.id) ?? priority.count)
        }
        cards += packages.map(HubCard.package)
        if order == .name { cards.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        return cards
    }

    var isEmpty: Bool {
        groups.isEmpty && updates.isEmpty && unavailable.isEmpty && standalone.isEmpty && agents.isEmpty && devices.isEmpty
    }
}

extension ConnectorGallery {
    private func rowCaption(_ item: HubEntry, canOpen: Bool) -> String {
        if let group = item.codeCollector, !item.isUpdate { return group.caption }
        if item.isUpdate { return String(localized: "可更新至 \(item.package.version)") }
        if item.installed && item.folderProfile {
            return item.active ? (item.status.isEmpty ? String(localized: "正在采集") : item.status) : String(localized: "选择文件夹")
        }
        if canOpen, let native = item.native {
            let state = summary(native, active: native.enabled(permissions))
            if state.dot != nil || native == .folder || native == .health { return state.caption }
        }
        if item.installed && item.snapshotProfile && !item.status.isEmpty { return item.status }
        return item.summary
    }

    func marketTile(_ item: HubEntry) -> some View {
        let target = item.destination
        let canOpen = (item.bundled || item.installed) && target != nil &&
            !hub.entries.contains { $0.installed && $0.id != item.id && $0.package.id == item.package.id }
        let caption = rowCaption(item, canOpen: canOpen)
        return HStack(spacing: 12) {
            Button {
                market.selectedID = item.id
            } label: {
                HStack(spacing: 12) {
                    HubBadge(item: item, size: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.cardName).font(.system(size: 15, weight: .medium))
                        Text(caption).font(.system(size: 14)).foregroundStyle(Color.muted)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: POS.posSizeEntry).contentShape(Rectangle())
            }.help(caption)
            if item.codeCollector != nil {
                Button { market.selectedID = item.id } label: {
                    Image(systemName: "chevron.right").foregroundStyle(Color.hint)
                        .frame(width: 28, height: 32).contentShape(Rectangle())
                }.accessibilityLabel(String(localized: "配置\(item.cardName)"))
            } else if item.canInstall {
                Button { market.review = .install(item) } label: {
                    Image(systemName: item.isUpdate ? "arrow.down.circle" : "plus")
                        .font(.system(size: 16)).frame(width: 28, height: 32).contentShape(Rectangle())
                }.accessibilityLabel(item.installLabel).help(item.quickAction).disabled(hub.busy)
            } else {
                Menu {
                    if canOpen, let target { Button(target.action) { open(target) } }
                    if item.installed && item.folderProfile {
                        Button(item.active ? String(localized: "更换文件夹…") : String(localized: "选择文件夹…")) {
                            if let url = HubPicker.choose(.folder) { market.review = .connect(item, url) }
                        }
                        if item.active { Button(String(localized: "停止采集")) { market.review = .disconnect(item) } }
                    }
                    Button(item.installed && item.snapshotProfile ? String(localized: "连接设置") : String(localized: "插件详情")) { market.selectedID = item.id }
                    if item.installed {
                        Divider()
                        Button(String(localized: "卸载…"), role: .destructive) { market.review = .remove(item) }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 32).contentShape(Rectangle())
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                    .accessibilityLabel(String(localized: "\(item.displayName)选项")).disabled(hub.busy)
            }
        }.buttonStyle(.plain).padding(.horizontal, 8)
            .task(id: item.id) {
                guard canOpen, item.native == .health else { return }
                while !Task.isCancelled {
                    if let snapshot = try? await MacHealthStore.shared.summary() { health = snapshot }
                    do { try await Task.sleep(for: .seconds(3)) } catch { break }
                }
            }
            .background(market.hovered == item.id ? Color.soft : .clear, in: RoundedRectangle(cornerRadius: 11))
            .onHover { inside in
                if inside { market.hovered = item.id } else if market.hovered == item.id { market.hovered = nil }
            }
    }

    func detail(_ item: HubEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        HubBadge(item: item, size: 46)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.displayName).font(.system(size: 20, weight: .semibold))
                            HubPublisherView(item: item)
                            if item.disclosure == nil { Text(item.summary).font(.system(size: 15)).foregroundStyle(Color.hint) }
                        }
                    }
                    Rule()
                    HubCollectionPreview(item: item)
                    if let formats = item.installedExtensions ?? item.package.runtime?.extensions {
                        fact(String(localized: "文件格式"), formats.map { $0.uppercased() }.joined(separator: HubLabels.separator))
                    }
                    if let folder = item.folder { fact(String(localized: "同步目录"), folder) }
                    if !item.status.isEmpty { fact(String(localized: "最近同步"), item.status) }
                    if let issue = item.displayPublicationIssue {
                        Text(issue).foregroundStyle(POS.posTextWarning)
                    } else if !item.reason.isEmpty && !item.installed && !item.bundled {
                        Text(item.displayReason).foregroundStyle(POS.posTextWarning)
                    }
                    if !item.source.issue.isEmpty { Text(item.source.displayIssue).foregroundStyle(POS.posTextWarning) }
                    DisclosureGroup(String(localized: "版本与来源")) {
                        VStack(alignment: .leading, spacing: 14) {
                            fact(String(localized: "声明权限"), HubLabels.text(item.package.permissions, HubLabels.permissions))
                            packageFacts(item)
                        }.padding(.top, 10)
                    }.font(.system(size: 16, weight: .medium))
                }.padding(.top, 20).padding(.bottom, 10).padding(.horizontal, 22)
            }.scrollBounceBehavior(.basedOnSize)
            Rule()
            actions(item).disabled(hub.busy).padding(.horizontal, 22).padding(.bottom, 15)
        }.buttonStyle(.plain).font(.system(size: 15))
    }

    @ViewBuilder func packageFacts(_ item: HubEntry) -> some View {
        if item.codeCollector != nil { HubPublisherView(item: item) }
        fact(String(localized: "版本"), item.marketVersion)
        fact(String(localized: "插件源"), item.source.address.isEmpty ? item.source.displayName : item.source.address)
        fact(String(localized: "插件标识"), item.package.id)
        fact(String(localized: "校验值"), item.digest)
    }

    func fact(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).foregroundStyle(Color.hint).frame(width: HubLabels.chinese ? 68 : 116, alignment: .leading)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
    }

    func actions(_ item: HubEntry) -> some View {
        HStack(spacing: POS.posSpace8) {
            if item.installed {
                Button(String(localized: "卸载")) { market.review = .remove(item) }.foregroundStyle(POS.posTextDanger).font(.system(size: 15))
            }
            Spacer()
            if item.installed && item.snapshotProfile {
                HubSnapshotActions(item: item, hub: hub)
            } else if item.installed && item.folderProfile {
                if item.active {
                    Button(String(localized: "停止采集")) { market.review = .disconnect(item) }.buttonStyle(HubActionStyle(primary: false))
                }
                Button(item.active ? String(localized: "更换文件夹") : String(localized: "选择文件夹")) {
                    if let folder = HubPicker.choose(.folder) { market.review = .connect(item, folder) }
                }.buttonStyle(HubActionStyle(primary: !item.isUpdate))
            } else if item.installed || (item.bundled && !hub.entries.contains { $0.installed && $0.package.id == item.package.id }),
                      let target = item.destination {
                Button(target.action) { open(target) }.buttonStyle(HubActionStyle(primary: !item.isUpdate))
            }
            if item.canInstall {
                Button(item.isUpdate ? String(localized: "更新") : String(localized: "安装")) { market.review = .install(item) }
                    .buttonStyle(HubActionStyle(primary: true))
            }
        }
    }

    func inspect(_ url: URL) {
        Task {
            if let item = await hub.local(url) { market.review = .install(item, localURL: url) }
        }
    }

    func apply(_ change: HubReview) {
        Task {
            switch change {
            case .install(let entry, _):
                await hub.install(entry)
                if hub.issue.isEmpty {
                    if entry.isLocal {
                        market.installedOnly = true
                        market.category = nil
                        query = ""
                    }
                    if !market.isShowing(entry, in: hub.entries) { market.selectedID = entry.id }
                }
            case .remove(let entry):
                await hub.remove(entry)
                if hub.issue.isEmpty && !market.isShowing(entry, in: hub.entries) { market.selectedID = nil }
            case .connect(let entry, let folder): await hub.connect(entry, folder: folder)
            case .disconnect(let entry): await hub.disconnect(entry)
            }
        }
    }
}

extension HubEntry {
    // Keep names searchable after language changes. Package names already index the English brands.
    private static let searchNames = [
        "feishu": "飞书", "tencent-meeting": "腾讯会议", "apple-notes": "Apple 备忘录", "siyuan": "思源笔记",
        "dingtalk": "钉钉", "wecom": "企业微信", "git-activity": "Git 本地提交", "githubnotifications": "GitHub 通知",
        "googleclassroom": "Google 课堂", "googledocs": "Google 文档", "googlesheets": "Google 表格",
        "googleslides": "Google 幻灯片", "googlecalendar": "Google 日历", "googlecontacts": "Google 通讯录",
        "googledrive": "Google 云端硬盘", "note-exports": "笔记", "table-exports": "表格", "mail-exports": "邮件",
        "contact-exports": "通讯录", "calendar-exports": "日历", "transcript-exports": "会议转写",
        "dida": "Dida", "yuque": "Yuque", "zhihu": "Zhihu"
    ]

    private static let titles: [String: String] = [
        "dida": String(localized: "滴答清单"), "yuque": String(localized: "语雀"), "zhihu": String(localized: "知乎"),
        "feishu": String(localized: "飞书"), "tencent-meeting": String(localized: "腾讯会议"),
        "apple-notes": String(localized: "Apple 备忘录"), "siyuan": String(localized: "思源笔记"),
        "dingtalk": String(localized: "钉钉"), "wecom": String(localized: "企业微信"),
        "git-activity": String(localized: "Git 本地提交"), "githubnotifications": String(localized: "GitHub 通知"),
        "slack-live": "Slack", "discord-live": "Discord", "dropbox-live": "Dropbox", "box-live": "Box",
        "googleclassroom": String(localized: "Google 课堂"), "googledocs": String(localized: "Google 文档"),
        "googlesheets": String(localized: "Google 表格"),
        "googleslides": String(localized: "Google 幻灯片"),
        "note-exports": String(localized: "笔记"), "table-exports": String(localized: "表格"), "mail-exports": String(localized: "邮件"),
        "contact-exports": String(localized: "通讯录"), "calendar-exports": String(localized: "日历"),
        "transcript-exports": String(localized: "会议转写"),
        "googlecalendar": String(localized: "Google 日历"), "googlecontacts": String(localized: "Google 通讯录"),
        "googledrive": String(localized: "Google 云端硬盘"),
        "googletasks": "Google Tasks"
    ]

    var displayName: String {
        if needsExport && snapshotProfile { return String(localized: "\(marketName) 导入") }
        guard source.isDefault, listing == nil, publisherUnknown != true else { return marketName }
        return folderProfile ? Self.titles[package.id] ?? marketName : marketName
    }

    var summary: String {
        if snapshotProfile { return snapshotSummary }
        if active { return String(localized: "正在同步所选文件夹") }
        switch package.id {
        case "agent-sessions": return String(localized: "保存本机编程助手的对话")
        case "task-feed": return String(localized: "接收脚本和应用的定时导出")
        case "mail-exports": return String(localized: "从 EML 和 MBOX 读取邮件正文")
        case "note-exports": return String(localized: "同步 Markdown 和印象笔记")
        case "calendar-exports": return String(localized: "从 ICS 文件同步日程")
        case "contact-exports": return String(localized: "从 vCard 文件导入联系人")
        case "table-exports": return String(localized: "按行保存 CSV 和 TSV 表格")
        case "transcript-exports": return String(localized: "导入带时间的字幕和逐字稿")
        case "local-folder": return String(localized: "跟踪文件夹中的变动")
        case "apple-health": return String(localized: "同步 iPhone 健康记录")
        case "app-activity": return String(localized: "按天统计前台应用时长")
        case "apple-planner": return String(localized: "同步选定的日历和清单")
        case "browser": return String(localized: "剪藏网页和对话，按需保存新增书签")
        case "weflow": return String(localized: "同步选定的微信对话")
        case "file-import": return String(localized: "一次导入文件、照片和录音")
        default: return displayDisclosure?.saves ?? source.displayName
        }
    }

    var method: String {
        if snapshotProfile { return snapshotMethod }
        switch package.id {
        case "task-feed": return String(localized: "每分钟检查所选文件夹。任何程序都能写入 .posfeed 文件，无需 Agent 或 SDK。")
        case "agent-sessions": return String(localized: "默认每 5 分钟同步一次。Codex 和 Claude Code 也能在每轮对话结束时通知 PersonOS。")
        case "apple-planner": return String(localized: "分别授权并选择日历或清单。仅保存过去 7 天至未来 14 天的标题和时间。")
        case "app-activity": return String(localized: "手动开启后，在 PersonOS 运行且已解锁时统计，跳过锁屏、睡眠和空闲时间。")
        default:
            if folderProfile { return String(localized: "每分钟读取所选文件夹中的导出文件，跳过子目录和隐藏文件。") }
            return HubLabels.text(package.collection, HubLabels.collection)
        }
    }

    var installLabel: String {
        isUpdate ? String(localized: "更新\(displayName)") : String(localized: "安装\(displayName)")
    }

    var quickAction: String {
        if canInstall { return isUpdate ? String(localized: "更新") : String(localized: "安装") }
        if installed { return String(localized: "管理") }
        return bundled ? String(localized: "打开") : String(localized: "查看")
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
        case "app-activity": ("chart.bar.fill", 0xBE641E)
        case "apple-planner": ("calendar", 0xC25349)
        case "file-import": ("square.and.arrow.down", 0x556783)
        case "weflow": ("bubble.left.and.bubble.right", 0x27845E)
        default: ("puzzlepiece.extension", 0x586286)
        }
    }

    // Use only local system artwork. A repository cannot supply an icon path or a URL.
    private static let artwork: [String: NSImage] = {
        let apps = ["apple-planner": "Calendar", "mail-exports": "Mail", "note-exports": "Notes", "contact-exports": "Contacts",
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
        } else if item.snapshotProfile || item.optionalSource != nil {
            item.marketIcon(size: size)
        } else {
            Image(systemName: style.0).font(.system(size: size * 0.54, weight: .medium)).foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}
