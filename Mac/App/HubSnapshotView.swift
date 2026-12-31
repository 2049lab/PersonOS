import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension HubEntry {
    private static let descriptions: [String: String] = [
        "wanikani": String(localized: "日语复习和易错词"), "vnote": String(localized: "待办、截止日期和完成记录"),
        "audiobookshelf": String(localized: "有声书和播客的收听时长"), "gadgetbridge": String(localized: "小米手环的每日步数"),
        "zotero-local": String(localized: "本机个人文库的书目、作者和批注统计"),
        "koreader": String(localized: "每天每本书的阅读时长和页数"), "logseq": String(localized: "文件图谱中的日记、页面和任务状态"),
        "calibre": String(localized: "本地电子书、阅读位置和批注统计"),
        "linkding": String(localized: "个人收藏、待读与归档状态"), "memos": String(localized: "自己写下的随手记"),
        "home-assistant": String(localized: "选定设备的状态变化和环境记录"),
        "simpread": String(localized: "简悦最近七天的稍后读与标签"), "v2ex": String(localized: "回复与提及提醒的标题和链接"),
        "apple-notes": String(localized: "指定文件夹中的个人备忘录"),
        "things": String(localized: "指定项目里的任务和完成状态"), "bear": String(localized: "指定标签下的未锁定笔记"),
        "obsidian": String(localized: "本地库近期笔记、任务、属性与双链"), "anki": String(localized: "指定牌组近七天的复习和评分"),
        "siyuan": String(localized: "打开的笔记本中近期修改的文档"), "joplin": String(localized: "个人笔记本里近期修改的笔记"),
        "dida": String(localized: "我的待办和近七天完成的任务"), "ticktick": String(localized: "我的待办和近七天完成的任务"),
        "tencent-meeting": String(localized: "近期会议和录制中指派给我的待办"), "feishu": String(localized: "主日历日程和我负责的任务"),
        "dingtalk": String(localized: "主日历和我负责的待办"), "wecom": String(localized: "我参与的日程和待办"),
        "yuque": String(localized: "我最后编辑的已发布文档标题和更新时间"),
        "zhihu": String(localized: "本人发布的公开创作"), "flomo": String(localized: "近期个人笔记"),
        "cursor": String(localized: "新回合的提问与可见回复"), "trae": String(localized: "中国版 IDE 的新会话回合"),
        "copilot": String(localized: "Copilot CLI 或 VS Code 的本地会话"),
        "instapaper": String(localized: "稍后读文章和阅读进度"), "zotero": String(localized: "个人文献、作者、摘要和标签"),
        "miniflux": String(localized: "星标文章和订阅来源"), "karakeep": String(localized: "未归档的链接收藏与手动标签"),
        "devto": String(localized: "已发文章的标题、简介和标签"), "mastodon": String(localized: "在 mastodon.social 公开发布的原创帖"),
        "wordpress": String(localized: "我在授权站点发布的文章与摘要，包括受限站点"),
        "listenbrainz": String(localized: "最近收听的歌曲和音乐人"), "bangumi": String(localized: "番剧收藏、评分和进度"),
        "lichess": String(localized: "国际象棋战术训练记录"), "hevy": String(localized: "力量训练时长、动作数和组数"),
        "rescuetime": String(localized: "过去两周的每日时长和专注情况（不含今天）"), "habitica": String(localized: "最近完成的个人待办及完成时间（最多 30 条）"),
        "amazingmarvin": String(localized: "今天安排的任务和项目"), "habitify": String(localized: "今天的习惯及完成状态"),
        "beeminder": String(localized: "近七天新增或更新的目标测量记录"),
        "dart": String(localized: "本人负责的任务"), "capsulecrm": String(localized: "我的待办事项"), "zoom": String(localized: "近七天我主持会议的预定时间"), "webex": String(localized: "我主持的近期会议"),
        "bitbucket": String(localized: "指定仓库中我发起的拉取请求"),
        "slack-live": String(localized: "自动同步指定 Slack 频道消息"), "discord-live": String(localized: "通过机器人同步指定频道"),
        "dropbox-live": String(localized: "根目录文件名和服务器修改时间"), "box-live": String(localized: "每个文件最近一次操作的类型和时间"),
        "microsoft-365": String(localized: "Outlook 邮件、日历、待办与文档"), "zoho-office": String(localized: "邮件、日程、个人任务与笔记"),
        "googledocs": String(localized: "指定文档首页签的段落"), "googlesheets": String(localized: "指定范围的单元格显示值"),
        "googleslides": String(localized: "指定演示文稿的幻灯片文字"), "googlechat": String(localized: "指定空间的最近消息"),
        "googlemeet": String(localized: "可见会议的空间标识和起止时间"), "googleclassroom": String(localized: "指定课程已发布的作业"),
        "calcom": String(localized: "我主持的近期预约"), "calendly": String(localized: "近期日程与取消状态"),
        "fathom": String(localized: "指定录制者的会议和可用摘要"), "pagerduty": String(localized: "分配给我的未解决事件"),
        "sentry": String(localized: "指定组织中分配给我的问题"), "monday": String(localized: "指定看板中分配给我的条目"),
        "attio": String(localized: "分配给指定成员的任务"), "wrike": String(localized: "我负责的近期任务"), "pipedrive": String(localized: "我负责的近期活动"),
        "pushbullet": String(localized: "发给自己的文字和链接"), "splitwise": String(localized: "本人参与的分账与份额"),
        "readwise": String(localized: "个人划线和批注"), "readwisereader": String(localized: "稍后读文章和笔记"),
        "linkhut": String(localized: "近期书签、标签和备注"), "pinboard": String(localized: "近期书签、标签和备注"),
        "wakatime": String(localized: "近七天编程时长与语言分布"), "exist": String(localized: "近七天的个人活动指标"),
        "eventbrite": String(localized: "我的活动订单与时间"), "huggingface": String(localized: "本人创建的收藏集"),
        "jira": String(localized: "分配给我的工作项"), "confluence": String(localized: "我创建的页面标题和可用搜索摘要"), "figma": String(localized: "指定文件的评论"),
        "airtable": String(localized: "指定数据表的记录"),
        "raindrop": String(localized: "最近 50 条个人收藏与笔记"), "githubnotifications": String(localized: "我参与或被提及的最近 50 条通知"),
        "clockify": String(localized: "近七天已完成的个人工时"), "toggl": String(localized: "最近七天的工时记录"), "harvest": String(localized: "最近七天的个人工时"),
        "github": String(localized: "分配给我的 Issue 和 PR"), "gitlab": String(localized: "分配给我的 Issue"),
        "linear": String(localized: "分配给我的工单"), "notion": String(localized: "共享给集成的页面摘要"),
        "todoist": String(localized: "跟进个人待办"), "trello": String(localized: "我参与的卡片"),
        "asana": String(localized: "分配给我的未完成任务"), "clickup": String(localized: "我的未完成任务"),
        "gmail": String(localized: "同步邮件主题、收件时间和原邮件链接"), "googlecalendar": String(localized: "未来两周的主日历日程"),
        "googledrive": String(localized: "账号可见文件的名称、链接和修改时间"), "googletasks": String(localized: "尚未完成的任务"),
        "googlecontacts": String(localized: "同步个人通讯录"), "telegram": String(localized: "导入桌面端导出的 JSON 对话"),
        "discord": String(localized: "读取 DiscordChatExporter 的聊天记录"), "slack": String(localized: "读取频道导出的每日 JSON"),
        "whatsapp": String(localized: "读取 TXT 聊天记录"), "chatgpt": String(localized: "读取导出对话的当前分支"),
        "claude": String(localized: "读取 Claude 网页版对话导出"), "spotify": String(localized: "导入扩展播放历史"),
        "youtube": String(localized: "导入 Takeout 观看历史"), "safari": String(localized: "读取导出的阅读列表"),
        "chrome": String(localized: "导入书签管理器导出的 HTML"), "strava": String(localized: "导入活动记录和运动指标")
    ]

    var snapshotSummary: String {
        if snapshotUsesRepositories { return String(localized: "按作者邮箱同步所选仓库的提交摘要，包括未推送的提交") }
        if supportsGitLabInstance { return String(localized: "GitLab.com 或自建实例里我负责的 Issue、发起或评审的合并请求") }
        if source.isDefault && package.version.compare("0.2.0", options: .numeric) != .orderedAscending {
            if package.id == "github" { return String(localized: "我创建或被指派的最近 100 条记录，含标题、状态和描述") }
            if package.id == "gitlab" { return String(localized: "GitLab.com 上我负责的 Issue、我发起或被指定评审的合并请求") }
        }
        if snapshotUsesCLIAccount {
            if package.sources.contains("calendar") { return String(localized: "通过本机登录账号同步个人日程") }
            if package.sources.contains("gitlab") { return String(localized: "同步我发起、负责或需要评审的合并请求") }
            return String(localized: "通过本机登录账号定时同步")
        }
        return Self.descriptions[package.id] ?? (snapshotUsesFile ? String(localized: "同步所选导出文件") : String(localized: "定时同步已授权的账号"))
    }

    var snapshotMethod: String {
        if scope != .standard { return scopedMethod }
        if supportsGitLabInstance { return String(localized: "每 15 分钟读取一次。请使用该实例的 read_api 令牌。") }
        if snapshotUsesRepositories { return String(localized: "每 15 分钟检查所选仓库的本地分支和 HEAD。每次从每个仓库读取近 30 天最多 100 条本人提交摘要，不保存代码或差异。") }
        if snapshotUsesFile { return String(localized: "每分钟检查一次所选文件，内容变动后导入。需要先从原应用导出记录。") }
        if snapshotUsesGraph { return String(localized: "使用 Microsoft 登录，勾选同步范围。每 15 分钟检查一次，仅保存所选摘要。") }
        if snapshotUsesCLIAccount { return String(localized: "每 15 分钟使用本机命令行工具读取一次。插件将获得你填写的邮箱，用来核对当前登录账号。") }
        if snapshotUsesGoogle { return String(localized: "每 15 分钟通过本机 Google Workspace CLI 同步。连接时校验登录账号。") }
        return String(localized: "每 15 分钟读取一次最近的记录。仅使用你为这个插件提供的访问凭证。")
    }

    func validatedInput(_ url: URL) -> (input: URL?, issue: String) {
        if snapshotUsesDirectory {
            do { _ = try HubDirectory.fingerprint(url.path) }
            catch { return (nil, String(localized: "请选择具体资料目录，避开链接和受保护的位置。")) }
            guard !isOfficial || HubDirectory.recognizes(url, as: package.id) else {
                return (nil, String(localized: "这个文件夹与所需的资料库不符，请重新选择。"))
            }
        } else if !ImportChoice.files.allowsSelection(url) {
            return (nil, String(localized: "请选择普通文件，避开链接和受保护的目录。"))
        }
        return (url, "")
    }

    // Only host-selected bundle identifiers may be resolved by Launch Services.
    private static let snapshotApplications = [
        "apple-notes": "com.apple.Notes", "things": "com.culturedcode.ThingsMac",
        "obsidian": "md.obsidian", "logseq": "com.logseq.logseq",
        "calibre": "net.kovidgoyal.calibre", "zotero-local": "org.zotero.zotero",
        "cursor": "com.todesktop.230313mzl4w4u92", "trae": "cn.trae.app"
    ]

    func snapshotIcon(size: CGFloat) -> some View {
        if snapshotUsesRepositories {
            return AppIcon(logo: nil, symbol: "point.3.connected.trianglepath.dotted", tint: .orange, size: size, scale: 0.74)
        }
        if snapshotUsesCLIAccount && package.sources.contains("calendar") {
            return AppIcon(logo: nil, symbol: "calendar", tint: .orange, size: size, scale: 0.74)
        }
        let symbols = ["vnote": "checklist", "wanikani": "character.book.closed",
                       "audiobookshelf": "headphones", "gadgetbridge": "figure.walk",
                       "zotero-local": "books.vertical", "calibre": "book", "koreader": "clock", "logseq": "list.bullet.indent",
                       "linkding": "bookmark", "home-assistant": "house", "memos": "note.text",
                       "simpread": "book.pages", "v2ex": "bubble.left", "instapaper": "text.book.closed", "zotero": "books.vertical", "miniflux": "newspaper",
                       "karakeep": "bookmark", "devto": "chevron.left.forwardslash.chevron.right", "mastodon": "bubble.left",
                       "wordpress": "square.and.pencil", "listenbrainz": "headphones", "bangumi": "tv",
                       "lichess": "checkerboard.rectangle", "hevy": "dumbbell", "rescuetime": "timer",
                       "habitica": "checklist", "amazingmarvin": "calendar", "habitify": "repeat", "beeminder": "target",
                       "googlechat": "message.fill", "readwise": "highlighter", "readwisereader": "book.fill",
                       "pinboard": "pin.fill", "linkhut": "bookmark.fill", "raindrop": "drop.fill", "clockify": "clock", "toggl": "stopwatch",
                       "harvest": "timer", "telegram": "paperplane.fill", "spotify": "waveform.circle.fill", "chrome": "bookmark",
                       "safari": "safari.fill", "strava": "figure.run", "googlecontacts": "person.crop.circle.fill"]
        if isOfficial, let app = Self.snapshotApplications[package.id] {
            let badge = scopedBadge ?? (symbols[package.id] ?? "puzzlepiece.extension", Color.iris)
            return AppIcon(logo: AppIcon.image(at: "CloudApps/Icons/\(package.id).png"),
                           symbol: badge.0, tint: badge.1, size: size, scale: 0.74, applications: [app])
        }
        if let badge = scopedBadge {
            return AppIcon(logo: AppIcon.image(at: "CloudApps/Icons/\(package.id).png"),
                           symbol: badge.0, tint: badge.1, size: size, scale: 0.74)
        }
        let colors: [String: Color] = ["telegram": .blue, "spotify": .green, "safari": .blue, "strava": .orange]
        let aliases = ["githubnotifications": "github", "slack-live": "slack", "discord-live": "discord",
                       "dropbox-live": "dropbox", "box-live": "box", "huggingface": "hugging_face",
                       "microsoft-365": "microsoft_365", "calcom": "cal", "capsulecrm": "capsule_crm", "zoho-office": "zoho"]
        let slug = aliases[package.id] ?? package.id
        let path = package.id == "chatgpt" ? "AgentIcons/chatgpt.png"
            : package.id == "claude" ? "AgentIcons/claude.svg" : "CloudApps/Icons/\(slug).png"
        return AppIcon(logo: AppIcon.image(at: path), symbol: symbols[package.id] ?? "puzzlepiece.extension",
                       tint: colors[package.id] ?? .iris, size: size, scale: 0.74)
    }
}

struct HubSnapshotActions: View {
    let item: HubEntry
    @ObservedObject var hub: HubStore
    @State private var editing = false
    @State private var stopping = false

    var body: some View {
        let connect = item.localPickerSource?.title ?? String(localized: "连接…")
        Button(item.active ? String(localized: "停止采集") : connect) {
            if item.active { stopping = true } else { editing = true }
        }.buttonStyle(POSChoice(primary: !item.active && !item.isUpdate))
        .disabled(item.isUpdate && !item.active)
        .sheet(isPresented: $editing) {
            if item.snapshotUsesGraph {
                MicrosoftSetup(item: item, hub: hub).preferredColorScheme(.light)
            } else {
                SnapshotSetup(item: item, hub: hub).preferredColorScheme(.light)
            }
        }
        .alert(String(localized: "停止采集“\(item.displayName)”？"), isPresented: $stopping) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "停止采集"), role: .destructive) { Task { await hub.disconnect(item) } }
        } message: {
            Text(String(localized: "清除这个插件的本机授权，保留已保存的记录。服务端授权需在原应用撤销。"))
        }
    }
}

struct SnapshotSetup: View {
    let item: HubEntry
    @ObservedObject var hub: HubStore
    @Environment(\.dismiss) private var dismiss
    @State private var input: URL?
    @State private var submitting = false
    @State private var sessionFolders = [CopilotSessionChoice]()
    @State private var repositories = [URL]()
    @State private var account = ""
    @Environment(\.openURL) private var openURL
    @State private var googleBusy = false
    @State private var googlePrompt = false
    @State private var googleAttempt = 0
    @State private var googleURL: URL?
    @State private var googleProblem = ""
    @State private var joplinLogin: Task<Void, Never>?
    @State private var joplinManual = false
    @State private var channel = ""
    @State private var order = "dmy"
    @State private var token = ""
    @State private var instance = "https://gitlab.com"
    @State private var selfManaged = false
    @State private var server = ""
    private var usesServer: Bool {
        item.scope == .account && InstanceGrant.supported.contains(slug)
    }
    private var multipleAuthors: Bool {
        slug == "git-activity" && (item.installedVersion ?? "0").compare("0.2.0", options: .numeric) != .orderedAscending
    }
    @State private var permitBilling = false
    @State private var key = ""
    @State private var issue = ""
    @State private var resource = ""
    @State private var range = ""
    @State private var includeSender = false
    @State private var zohoUser = ""
    @State private var zohoFeeds: Set<String> = []
    @FocusState private var headingFocused: Bool
    private let zohoChoices = [("mail", String(localized: "邮件")), ("calendar", String(localized: "日程")), ("tasks", String(localized: "任务")), ("notes", String(localized: "笔记"))]

    private var accountHint: String? {
        if item.scope == .account { return item.scopedHint }
        return switch slug {
        case "readwise", "readwisereader", "linkhut", "wakatime", "habitify", "rescuetime": String(localized: "固定账号代号（用于区分账号）")
        case "habitica": String(localized: "用户 ID（User ID）")
        case "fathom": String(localized: "录制者邮箱")
        case "sentry": String(localized: "组织标识（slug）")
        case "monday": String(localized: "看板 ID")
        case "attio": String(localized: "指定成员的 Workspace Member ID")
        case "jira", "confluence": String(localized: "Atlassian 账号邮箱")
        default: nil
        }
    }

    private var resourceHint: String? {
        switch slug {
        case "googledocs", "googlesheets", "googleslides": String(localized: "文件 ID（链接中 /d/ 后的一段）")
        case "googlechat": String(localized: "空间 ID（省略 spaces/）")
        case "googleclassroom": String(localized: "课程 ID")
        case "jira", "confluence": "Cloud ID"
        case "bitbucket": String(localized: "工作区/仓库（workspace/repo-slug）")
        case "figma": String(localized: "文件 Key")
        case "airtable": String(localized: "Base ID（app…）")
        default: nil
        }
    }

    private var channelAPI: Bool { ["slack-live", "discord-live"].contains(slug) }
    private var appKeys: Bool { item.snapshotRotates || slug == "zoho-office" }
    private var rangeHint: String? {
        if slug == "googlesheets" { return String(localized: "单元格范围（如 Sheet1!A1:F30）") }
        if slug == "airtable" { return String(localized: "Table ID（tbl…）") }
        return nil
    }

    private var tokenHint: String {
        switch slug {
        case "anki": String(localized: "AnkiConnect API Key（如未设置可留空）")
        case "zhihu": "Access Secret"
        case "flomo": "MCP Token"
        case "discord-live": String(localized: "Discord Bot Token（仅限机器人）")
        case "slack-live": String(localized: "已获频道授权的 Slack Token")
        case "wakatime", "wordpress": String(localized: "OAuth 访问令牌")
        case "habitica", "amazingmarvin": "API Token"
        case "zotero", "hevy", "rescuetime", "devto", "habitify", "miniflux", "karakeep", "audiobookshelf",
             "calcom", "clockify", "fathom", "splitwise", "linear", "attio": "API Key"
        case "githubnotifications": String(localized: "经典令牌（仅选 notifications）")
        case "github": String(localized: "细粒度个人访问令牌")
        case "linkhut": String(localized: "OAuth 访问令牌（posts:read）")
        case "notion": String(localized: "内部连接密钥")
        case "home-assistant": String(localized: "长期访问令牌")
        case "pagerduty": "User Token REST API Key"
        case "raindrop": "Test token"
        case "siyuan": String(localized: "思源 API Token")
        case "simpread": String(localized: "同步助手 → 服务 → API → Token")
        case "ticktick": String(localized: "网页版设置 → 账户 → API Token")
        case "dida": String(localized: "网页版设置 → 账户与安全 → API 口令")
        case "listenbrainz": "User Token"
        case "beeminder": String(localized: "个人授权令牌（auth_token）")
        case "pinboard": String(localized: "用户名:API 令牌")
        default: String(localized: "访问令牌（Token）")
        }
    }

    private var slug: String { item.package.id }
    private var needsChat: Bool { slug == "slack" || slug == "whatsapp" }
    private var inputType: UTType {
        switch slug {
        case "chrome": .html
        case "strava": .commaSeparatedText
        case "whatsapp": .plainText
        case "safari": .propertyList
        case "chatgpt", "claude", "slack", "telegram", "discord", "spotify", "youtube": .json
        default: .data
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        if !item.snapshotUsesDirectory { panel.allowedContentTypes = [inputType] }
        panel.resolvesAliases = false
        panel.canChooseFiles = !item.snapshotUsesDirectory
        panel.canChooseDirectories = item.snapshotUsesDirectory
        if item.snapshotUsesDirectory { panel.showsHiddenFiles = true }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        (input, issue) = item.validatedInput(url)
    }

    var localPicker: LocalPickerSource? { item.localPickerSource }

    private var ready: Bool {
        if item.scope == .session || item.scope == .local { return !clean(account).isEmpty }
        if item.snapshotUsesDirectory { return input != nil || item.supportsAgentHook }
        if selfManaged && (clean(instance).isEmpty || (try? GitLabServer.normalized(clean(instance))) == nil) { return false }
        if slug == "zhihu" && !permitBilling { return false }
        if item.snapshotUsesRepositories {
            return !repositories.isEmpty && HubRepositories.validAuthors(clean(account), multiple: multipleAuthors)
        }
        if usesServer {
            return !clean(token).isEmpty && InstanceGrant.account(slug, base: clean(server), scope: clean(account)) != nil
        }
        if item.snapshotUsesCLIAccount {
            let parts = clean(account).split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
        }
        if item.snapshotUsesFile { return input != nil && (!needsChat || !clean(channel).isEmpty) }
        if resourceHint != nil && clean(resource).isEmpty { return false }
        if rangeHint != nil && clean(range).isEmpty { return false }
        if channelAPI && clean(channel).isEmpty { return false }
        if accountHint != nil && clean(account).isEmpty { return false }
        if slug == "zoho-office" && (zohoFeeds.isEmpty || clean(zohoUser).isEmpty) { return false }
        if appKeys { return !clean(account).isEmpty && !clean(key).isEmpty && !clean(token).isEmpty }
        if item.snapshotUsesGoogle { return !googleBusy && clean(account).contains("@") }
        if slug == "anki" && item.scope == .account { return true }
        return !clean(token).isEmpty && (slug != "trello" || !clean(key).isEmpty)
    }

    private func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit(_ operation: @escaping @MainActor () async -> Void) {
        submitting = true
        issue = ""
        Task {
            defer { submitting = false }
            await operation()
            if hub.issue.isEmpty { dismiss() } else { issue = hub.issue }
        }
    }

    private func connect() {
        guard ready, !hub.busy, !submitting else { return }
        if item.supportsAgentHook {
            submit { await hub.connectHook(item) }
            return
        }
        var options = [String: String](), credentials = [String: String]()
        if item.snapshotUsesDirectory {
            guard let input else { return }
            do {
                options["input"] = input.path
                options["directoryGrant"] = try HubDirectory.fingerprint(input.path)
                options["account"] = "local"
            } catch {
                issue = (error as? LocalFailure)?.message ?? String(localized: "无法打开目录。")
                return
            }
        } else if item.snapshotUsesRepositories {
            do {
                let paths = repositories.map(\.path)
                credentials["repositoryGrant"] = try HubRepositories.fingerprint(paths)
                credentials["repositories"] = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
                credentials["account"] = clean(account)
            } catch {
                issue = (error as? LocalFailure)?.message ?? String(localized: "无法读取仓库。")
                return
            }
        } else if usesServer {
            guard let configured = InstanceGrant.account(slug, base: clean(server), scope: clean(account)) else { return }
            credentials = ["account": configured, "token": clean(token)]
        } else if item.snapshotUsesCLIAccount || item.scope == .local || item.scope == .session {
            credentials["account"] = clean(account)
        } else if item.snapshotUsesFile, let input {
            options = ["input": input.path, "account": Library.hash(clean(account).isEmpty ? "default" : clean(account))]
            if needsChat { options["chat"] = clean(channel) }
            if slug == "whatsapp" {
                options["timezone"] = TimeZone.current.identifier
                options["date_order"] = order
            }
        } else if appKeys {
            credentials = ["clientID": clean(account), "clientSecret": clean(key), "refreshToken": clean(token)]
            if slug == "zoho-office" {
                credentials["account"] = clean(zohoUser)
                credentials["feeds"] = zohoFeeds.sorted().joined(separator: ",")
            }
        } else {
            if item.supportsGitLabInstance {
                do { credentials["instance"] = try GitLabServer.normalized(selfManaged ? clean(instance) : "") }
                catch { issue = String(localized: "请检查 GitLab 实例地址。"); return }
            }
            if !item.snapshotUsesGoogle { credentials["token"] = clean(token) }
            if item.snapshotUsesGoogle || accountHint != nil { credentials["account"] = clean(account) }
            if resourceHint != nil { credentials["resource"] = clean(resource) }
            if rangeHint != nil { credentials["range"] = clean(range) }
            if channelAPI { credentials["channel"] = clean(channel) }
            if slug == "trello" { credentials["key"] = clean(key) }
        }
        options.merge(item.mailOptions(selected: slug == "gmail" || zohoFeeds.contains("mail"),
                                       includeSender: includeSender)) { _, value in value }
        submit { [options, credentials] in
            await hub.connectSnapshot(item, options: options, credentials: credentials)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                item.snapshotIcon(size: 38)
                Text(String(localized: "连接 \(item.displayName)")).font(.system(size: 21, weight: .semibold))
            }
            .focusable().focusEffectDisabled().focused($headingFocused)
            .onTapGesture { headingFocused = true }
            HubSheetContent(limit: localPicker == nil ? 432 : 190) {
                VStack(alignment: .leading, spacing: 16) {
                    if slug != "zoho-office" || !zohoFeeds.isEmpty {
                        HubCollectionPreview(item: item, feeds: slug == "zoho-office" ? zohoFeeds : ["mail"],
                                             includeSender: includeSender, showsExample: false)
                            .onTapGesture { headingFocused = true }
                        if item.snapshotUsesDirectory {
                            Text(item.snapshotMethod)
                                .font(.posControl).foregroundStyle(Color.hint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if item.offersMailFields && (slug == "gmail" || zohoFeeds.contains("mail")) {
                            Toggle(String(localized: "同时保存发件人"), isOn: $includeSender).toggleStyle(.checkbox)
                        }
                        Rule()
                    }
                    if localPicker == nil, !item.snapshotUsesGoogle, let links = item.publisher().links {
                        HStack(spacing: POS.posSpace16) {
                            if item.isOfficial, !selfManaged, let help = Self.grantHelp[slug],
                               let destination = URL(string: help.address) {
                                Link(destination: destination) {
                                    Label(help.title, systemImage: "arrow.up.right.square")
                                }
                            }
                            Link(String(localized: "查看配置指南"), destination: links.code)
                        }.font(.posControl).foregroundStyle(Color.iris)
                    }
                    if localPicker == nil { form }
                }
            }
            if let localPicker, item.installed {
                HubLocalPicker(source: localPicker, selection: $account)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextDanger) }
            HStack(spacing: 10) {
                if submitting { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "取消")) {
                    guard !submitting else { return }
                    joplinLogin?.cancel()
                    dismiss()
                }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(item.supportsAgentHook ? String(localized: "安装会话钩子并采集") : String(localized: "允许采集"), action: connect).buttonStyle(POSChoice(primary: true)).disabled(!ready || hub.busy)
            }
        }.disabled(submitting).interactiveDismissDisabled(hub.busy || submitting)
            .padding(24).frame(width: 480).font(.system(size: 15)).foregroundStyle(Color.ink)
            .defaultFocus($headingFocused, true).controlSize(.large)
            .background(Color.white.onTapGesture { headingFocused = true })
            .onDisappear { joplinLogin?.cancel() }
            .task(id: item.id) {
                guard item.installed, AgentSessionPackage.accepts(item), slug == "copilot",
                      !Library.separateInstall else { return }
                let choices = await Task.detached(priority: .userInitiated) {
                    let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
                    return CopilotSessionChoice.choices(AgentSessionPackage.copilotFolders(home: home), home: home)
                }.value
                guard !Task.isCancelled else { return }
                sessionFolders = choices
                if choices.count == 1, input == nil, issue.isEmpty, let folder = choices.first?.folder {
                    (input, issue) = item.validatedInput(folder)
                }
            }
            .task(id: googleAttempt) {
                guard usesGoogleLogin, item.installed else { return }
                await verifyGoogle(signIn: googleAttempt > 0)
            }
            .alert(String(localized: "登录 Google？"), isPresented: $googlePrompt) {
                Button(String(localized: "取消"), role: .cancel) {}
                Button(String(localized: "登录 Google")) { googleAttempt += 1 }
            } message: {
                Text(String(localized: "登录会更新这台 Mac 上 Google Workspace CLI 的账号和权限，其他 Google 连接可能需要重新授权。"))
            }
    }

    private var usesJoplinLogin: Bool {
        item.isOfficial && slug == "joplin" && item.scope == .account
    }

    @ViewBuilder private var joplinAccount: some View {
        if joplinManual {
            SnapshotField(label: "Web Clipper Token", text: $token, secure: true)
        } else if !token.isEmpty {
            Label(String(localized: "已授权"), systemImage: "checkmark.circle").foregroundStyle(POS.posTextSuccess)
        } else if joplinLogin != nil {
            HStack(spacing: POS.posSpace12) {
                ProgressView().controlSize(.small)
                Text(String(localized: "请在 Joplin 中确认授权。"))
            }
        } else {
            HStack(spacing: POS.posSpace16) {
                Button(String(localized: "在 Joplin 中授权")) {
                    guard joplinLogin == nil else { return }
                    issue = ""
                    joplinLogin = Task {
                        defer { joplinLogin = nil }
                        do {
                            let result = try await HubJoplinLogin.authorize()
                            try Task.checkCancellation()
                            token = result
                        } catch {
                            if !Task.isCancelled {
                                issue = (error as? URLError)?.code == .userCancelledAuthentication
                                    ? String(localized: "你已取消授权。")
                                    : String(localized: "请打开 Joplin，在设置中启用 Web Clipper 并确认端口为 41184。")
                            }
                        }
                    }
                }.buttonStyle(POSChoice())
                Button(String(localized: "手动连接")) { joplinManual = true; issue = "" }
                    .buttonStyle(.plain).foregroundStyle(Color.iris)
            }
        }
    }

    private var usesGoogleLogin: Bool {
        item.isOfficial && item.snapshotUsesGoogle && HubGoogleLogin.supports(slug)
    }

    private func verifyGoogle(signIn: Bool) async {
        googleBusy = true
        googleProblem = ""
        account = ""
        defer { googleBusy = false; googleURL = nil }
        do {
            let verified = try await HubGoogleLogin.account(slug, signIn: signIn) { url in
                guard !Task.isCancelled else { return }
                googleURL = url
                openURL(url)
            }
            try Task.checkCancellation()
            account = verified
            if signIn { NSApp.activate() }
        } catch {
            guard !Task.isCancelled else { return }
            googleProblem = (error as? URLError)?.code == .fileDoesNotExist
                ? String(localized: "请先安装并配置 Google Workspace CLI。")
                : String(localized: "没有检测到可用账号。请检查 Google Workspace CLI 设置，或重新登录。")
        }
    }

    @ViewBuilder private var googleAccount: some View {
        if usesGoogleLogin {
            HStack(spacing: POS.posSpace12) {
                if googleBusy {
                    ProgressView().controlSize(.small)
                    if let googleURL {
                        Button(String(localized: "打开浏览器")) { openURL(googleURL) }
                            .buttonStyle(.plain).foregroundStyle(Color.iris)
                    } else {
                        Text(String(localized: "正在核对 Google 账号…")).foregroundStyle(Color.hint)
                    }
                } else {
                    if !account.isEmpty {
                        Text(verbatim: account).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    Button(account.isEmpty ? String(localized: "登录 Google") : String(localized: "切换 Google 账号")) {
                        googlePrompt = true
                    }.buttonStyle(POSChoice())
                }
            }
            if !googleProblem.isEmpty {
                Text(googleProblem).font(.posControl).foregroundStyle(Color.hint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            SnapshotField(label: String(localized: "Google 账号主邮箱"), text: $account)
        }
        Link(String(localized: "Google Workspace CLI 登录指南 ↗"), destination: URL(string: "https://github.com/googleworkspace/cli")!)
            .font(.posControl).foregroundStyle(Color.iris)
    }

    private func copilotLabel(_ folder: URL) -> String {
        if let choice = sessionFolders.first(where: { $0.folder == folder }) { return choice.name }
        return switch folder.lastPathComponent {
        case "session-state": "Copilot CLI"
        case "chatSessions": "VS Code"
        default: folder.lastPathComponent
        }
    }

    @ViewBuilder private var form: some View {
        if item.snapshotUsesDirectory {
            if !item.supportsAgentHook {
                if slug == "copilot" && !sessionFolders.isEmpty {
                    Menu {
                        ForEach(sessionFolders, id: \.folder) { choice in
                            Button(choice.name) { (input, issue) = item.validatedInput(choice.folder) }
                        }
                        Divider()
                        Button(String(localized: "选择目录…"), action: chooseFile)
                    } label: {
                        Text(input.map(copilotLabel) ?? String(localized: "选择会话目录"))
                    }
                    if let input {
                        Button(String(localized: "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([input]) }
                            .font(.posControl).foregroundStyle(Color.iris)
                    }
                } else {
                    HStack {
                        Button(String(localized: "选择目录…"), action: chooseFile).buttonStyle(POSChoice())
                        if let input, slug == "copilot" {
                            Text(verbatim: copilotLabel(input)).lineLimit(1).truncationMode(.middle)
                            Button(String(localized: "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([input]) }
                                .font(.posControl).foregroundStyle(Color.iris)
                        } else if let input {
                            Text(input.path).lineLimit(1).truncationMode(.middle).help(input.path)
                        }
                    }
                }
            }
        } else if item.scope == .local || item.scope == .session {
            SnapshotField(label: item.scopedHint ?? String(localized: "已授权范围"), text: $account)
        } else if item.snapshotUsesRepositories {
            RepositoryPicker(folders: $repositories, issue: $issue, email: $account, multiple: multipleAuthors,
                             suggestAuthors: item.isOfficial && slug == "git-activity")
        } else if item.snapshotUsesCLIAccount {
            SnapshotField(label: String(localized: "本机命令行工具已登录的主邮箱"), text: $account)
        } else if item.snapshotUsesFile {
            HStack {
                Button(String(localized: "选择导出文件…"), action: chooseFile).buttonStyle(POSChoice())
                if let input { Text(input.lastPathComponent).lineLimit(1).truncationMode(.middle).help(input.path) }
            }
            SnapshotField(label: String(localized: "账号代号（区分多个账号，可选）"), text: $account)
            if needsChat { SnapshotField(label: slug == "slack" ? String(localized: "频道名称") : String(localized: "会话名称"), text: $channel) }
            if slug == "whatsapp" {
                Picker(String(localized: "日期顺序"), selection: $order) {
                    Text(String(localized: "日 / 月 / 年")).tag("dmy")
                    Text(String(localized: "月 / 日 / 年")).tag("mdy")
                    Text(String(localized: "年 / 月 / 日")).tag("ymd")
                }
                Text(String(localized: "采用本机时区 \(TimeZone.current.identifier)")).foregroundStyle(Color.hint)
            }
        } else {
            if item.supportsGitLabInstance {
                Picker(String(localized: "服务器"), selection: $selfManaged) {
                    Text("GitLab.com").tag(false)
                    Text(String(localized: "自建 GitLab")).tag(true)
                }.pickerStyle(.segmented)
                    .onChange(of: selfManaged) { _, custom in
                        instance = custom ? "" : "https://gitlab.com"
                        token = ""
                    }
                if selfManaged {
                    SnapshotField(label: String(localized: "实例根地址，例如 https://git.example.org"), text: $instance)
                        .onChange(of: instance) { _, _ in token = "" }
                    if !clean(instance).isEmpty, (try? GitLabServer.normalized(clean(instance))) == nil {
                        Text(String(localized: "填写 HTTPS 根地址，可含端口和子路径。")).foregroundStyle(POS.posTextDanger)
                    }
                }
            }
            if slug == "zhihu" {
                Toggle(String(localized: "已了解超额计费，允许每天请求一次"), isOn: $permitBilling).toggleStyle(.checkbox)
            }
            if appKeys {
                if slug == "zoho-office" {
                    SnapshotField(label: String(localized: "美国数据中心 · 固定账号代号"), text: $zohoUser)
                    HStack(spacing: 14) {
                        ForEach(zohoChoices, id: \.0) { value, title in
                            Toggle(title, isOn: Binding(get: { zohoFeeds.contains(value) }, set: { enabled in
                                if enabled { zohoFeeds.insert(value) } else { zohoFeeds.remove(value) }
                            })).toggleStyle(.checkbox)
                        }
                    }
                }
                SnapshotField(label: String(localized: "应用 ID（Client ID）"), text: $account)
                SnapshotField(label: String(localized: "应用密钥（Client Secret）"), text: $key, secure: true)
                SnapshotField(label: String(localized: "可续期令牌（Refresh Token）"), text: $token, secure: true)
            } else {
                if usesServer {
                    SnapshotField(label: String(localized: "HTTPS 实例根地址，可含端口和子路径"), text: $server)
                        .onChange(of: server) { _, _ in token = "" }
                    if !clean(server).isEmpty, (try? GitLabServer.normalized(clean(server))) == nil {
                        Text(String(localized: "填写 HTTPS 实例根地址。")).foregroundStyle(POS.posTextDanger)
                    }
                }
                if let accountHint { SnapshotField(label: accountHint, text: $account) }
                if let resourceHint { SnapshotField(label: resourceHint, text: $resource) }
                if let rangeHint { SnapshotField(label: rangeHint, text: $range) }
                if channelAPI { SnapshotField(label: String(localized: "已获授权的频道 ID"), text: $channel) }
                if item.snapshotUsesGoogle {
                    googleAccount
                } else if usesJoplinLogin {
                    joplinAccount
                } else {
                    if slug == "trello" { SnapshotField(label: String(localized: "Trello API 密钥"), text: $key, secure: true) }
                    SnapshotField(label: tokenHint, text: $token, secure: true)
                }
            }
        }
    }
}
