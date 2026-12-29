import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension HubEntry {
    private static let descriptions = [
        "wanikani": "日语复习和易错词", "vnote": "待办、截止日期和完成记录",
        "audiobookshelf": "有声书和播客的收听时长", "gadgetbridge": "小米手环的每日步数",
        "zotero-local": "本机个人文库的书目、作者和批注统计",
        "koreader": "每天每本书的阅读时长和页数", "logseq": "文件图谱中的日记、页面和任务状态",
        "calibre": "本地电子书、阅读位置和批注统计",
        "linkding": "个人收藏、待读与归档状态", "memos": "自己写下的随手记",
        "home-assistant": "选定设备的状态变化和环境记录",
        "simpread": "简悦最近七天的稍后读与标签", "v2ex": "收到的回复和提及",
        "apple-notes": "指定文件夹内的个人备忘录，跳过锁定和共享内容",
        "things": "指定项目里的任务和完成状态", "bear": "指定标签下的未锁定笔记",
        "obsidian": "本地库近期笔记、任务、属性与双链", "anki": "指定牌组近七天的复习和评分",
        "siyuan": "打开的笔记本中近期修改的文档", "joplin": "个人笔记本里近期修改的笔记",
        "dida": "我的待办和近七天完成的任务", "ticktick": "我的待办和近七天完成的任务",
        "tencent-meeting": "近期会议和录制中指派给我的待办", "feishu": "主日历日程和我负责的任务",
        "dingtalk": "主日历和我负责的待办", "wecom": "我参与的日程和待办",
        "yuque": "指定知识库中我最近编辑的已发布文档",
        "zhihu": "本人发布的公开创作", "flomo": "近期个人笔记（实验性）",
        "cursor": "新回合的提问与可见回复", "trae": "中国版 IDE 的新会话回合",
        "copilot": "Copilot CLI 或 VS Code 的本地会话",
        "instapaper": "稍后读文章和阅读进度", "zotero": "个人文献、作者、摘要和标签",
        "miniflux": "星标文章和订阅来源", "karakeep": "未归档的链接收藏与手动标签",
        "devto": "我发布的技术文章和标签", "mastodon": "在 mastodon.social 公开发布的原创帖",
        "wordpress": "我在授权站点发布的文章与摘要，包括受限站点",
        "listenbrainz": "最近收听的歌曲和音乐人", "bangumi": "番剧收藏、评分和进度",
        "lichess": "国际象棋战术训练记录", "hevy": "力量训练时长、动作数和组数",
        "rescuetime": "过去两周的每日时长和专注情况（不含今天）", "habitica": "最近完成的个人待办及完成时间（最多 30 条）",
        "amazingmarvin": "今天安排的任务和项目", "habitify": "今天的习惯及完成状态",
        "beeminder": "近七天新增或更新的目标测量记录",
        "dart": "本人负责的任务", "capsulecrm": "我的待办事项", "zoom": "本人近七天的会议日程", "webex": "我主持的近期会议",
        "bitbucket": "指定仓库中我发起的拉取请求",
        "slack-live": "自动同步指定 Slack 频道消息", "discord-live": "通过机器人同步指定频道",
        "dropbox-live": "根目录下的文件及修改时间", "box-live": "最近的个人文件活动",
        "microsoft-365": "Outlook 邮件、日历、待办与文档", "zoho-office": "邮件、日程、个人任务与笔记",
        "googledocs": "指定文档首页签的段落", "googlesheets": "指定范围的单元格显示值",
        "googleslides": "指定演示文稿的幻灯片文字", "googlechat": "指定空间的最近消息",
        "googlemeet": "可见会议的开始和结束时间", "googleclassroom": "指定课程已发布的作业",
        "calcom": "我主持的近期预约", "calendly": "近期日程与取消状态",
        "fathom": "由我录制的近期会议摘要", "pagerduty": "分配给我的未解决事件",
        "sentry": "指定组织中分配给我的问题", "monday": "指定看板中分配给我的条目",
        "attio": "分配给我的任务", "wrike": "我负责的近期任务", "pipedrive": "我负责的近期活动",
        "pushbullet": "发给自己的文字和链接", "splitwise": "本人参与的分账与份额",
        "readwise": "个人划线和批注", "readwisereader": "稍后读文章和笔记",
        "linkhut": "近期书签、标签和备注", "pinboard": "近期书签、标签和备注",
        "wakatime": "近七天编程时长与语言分布", "exist": "近七天的个人活动指标",
        "eventbrite": "我的活动订单与时间", "huggingface": "本人创建的收藏集",
        "jira": "分配给我的工作项", "confluence": "我创建的页面", "figma": "指定文件的评论",
        "airtable": "指定数据表的记录",
        "raindrop": "最近 50 条个人收藏与笔记", "githubnotifications": "我参与或被提及的最近 50 条通知，不更改已读状态",
        "clockify": "近七天已完成的个人工时", "toggl": "最近七天的工时记录", "harvest": "最近七天的个人工时",
        "github": "分配给我的 Issue 和 PR", "gitlab": "分配给我的 Issue",
        "linear": "分配给我的工单", "notion": "共享给集成的页面摘要",
        "todoist": "跟进个人待办", "trello": "我参与的卡片",
        "asana": "分配给我的未完成任务", "clickup": "我的未完成任务",
        "gmail": "收件箱主题、发件人和时间", "googlecalendar": "未来两周的主日历日程",
        "googledrive": "最近修改的文件名称和链接", "googletasks": "尚未完成的任务",
        "googlecontacts": "同步个人通讯录", "telegram": "导入桌面端导出的 JSON 对话",
        "discord": "读取 DiscordChatExporter 的聊天记录", "slack": "读取频道导出的每日 JSON",
        "whatsapp": "读取 TXT 聊天记录", "chatgpt": "读取导出对话的当前分支",
        "claude": "读取 Claude 网页版对话导出", "spotify": "导入扩展播放历史",
        "youtube": "导入 Takeout 观看历史", "safari": "读取导出的阅读列表",
        "chrome": "导入书签管理器导出的 HTML", "strava": "导入活动记录和运动指标"
    ]

    var snapshotSummary: String {
        if snapshotUsesRepositories { return "按作者邮箱同步所选仓库的提交摘要，包括未推送的提交" }
        if supportsGitLabInstance { return "GitLab.com 或自建实例里我负责的 Issue、发起或评审的合并请求" }
        if source.isDefault && package.version.compare("0.2.0", options: .numeric) != .orderedAscending {
            if package.id == "github" { return "我创建或被指派的最近 100 条记录，含标题、状态和描述" }
            if package.id == "gitlab" { return "GitLab.com 上我负责的 Issue、我发起或被指定评审的合并请求" }
        }
        if snapshotUsesCLIAccount {
            if package.sources.contains("calendar") { return "通过本机登录账号同步个人日程" }
            if package.sources.contains("gitlab") { return "同步我发起、负责或需要评审的合并请求" }
            return "通过本机登录账号定时同步"
        }
        return Self.descriptions[package.id] ?? (snapshotUsesFile ? "同步所选导出文件" : "定时同步已授权的账号")
    }

    var snapshotMethod: String {
        if scope != .standard { return scopedMethod }
        if supportsGitLabInstance { return "每 15 分钟读取一次。请使用该实例的 read_api 令牌。" }
        if snapshotUsesRepositories { return "每 15 分钟检查所选仓库的本地分支和 HEAD。每次从每个仓库读取近 30 天最多 100 条本人提交摘要，不保存代码或差异。" }
        if snapshotUsesFile { return "每分钟检查一次所选文件，内容变动后导入。需要先从原应用导出记录。" }
        if snapshotUsesGraph { return "使用 Microsoft 登录，勾选同步范围。每 15 分钟检查一次，仅保存所选摘要。" }
        if snapshotUsesCLIAccount { return "每 15 分钟使用本机命令行工具读取一次。插件将获得你填写的邮箱，用来核对当前登录账号。" }
        if snapshotUsesGoogle { return "每 15 分钟通过本机 Google Workspace CLI 同步。连接时校验登录账号。" }
        return "每 15 分钟读取一次最近的记录。仅使用你为这个插件提供的访问凭证。"
    }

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
        Button(item.active ? "停止采集" : "连接…") {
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
        .alert("停止采集“\(item.displayName)”？", isPresented: $stopping) {
            Button("取消", role: .cancel) {}
            Button("停止采集", role: .destructive) { Task { await hub.disconnect(item) } }
        } message: {
            Text("清除这个插件的本机授权，保留已保存的记录。服务端授权需在原应用撤销。")
        }
    }
}

private struct SnapshotSetup: View {
    let item: HubEntry
    @ObservedObject var hub: HubStore
    @Environment(\.dismiss) private var dismiss
    @State private var input: URL?
    @State private var repositories = [URL]()
    @State private var account = ""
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
    @State private var zohoUser = ""
    @State private var zohoFeeds: Set<String> = []
    private let zohoChoices = [("mail", "邮件"), ("calendar", "日程"), ("tasks", "任务"), ("notes", "笔记")]

    // Keep credential destinations independent of catalog-provided metadata.
    private static let grantHelp: [String: (title: String, address: String, hint: String)] = [
        "wanikani": ("创建 WaniKani 令牌", "https://www.wanikani.com/settings/personal_access_tokens",
                      "使用只读个人令牌。同步近七天更新的复习统计，最多保存 100 项。"),
        "github": ("创建 GitHub 令牌", "https://github.com/settings/personal-access-tokens/new",
                   "选择需要同步的仓库，使用细粒度令牌，无需授予写入权限。"),
        "githubnotifications": ("创建通知令牌", "https://github.com/settings/tokens/new",
                                "通知接口需要经典令牌的 notifications 权限，包含通知写权限。采集器只读取，不会标为已读。"),
        "gitlab": ("创建 GitLab 令牌", "https://gitlab.com/-/user_settings/personal_access_tokens",
                   "仅支持 GitLab.com。请使用 read_api 权限，不需要写入或读取仓库源码的专用权限。"),
        "instapaper": ("注册 Instapaper 应用", "https://www.instapaper.com/developers/applications/create",
                       "用本人账号注册应用，再打开应用选择 Generate access token。"),
        "zotero": ("创建 Zotero 私钥", "https://www.zotero.org/settings/keys/new",
                   "只勾选个人文库读取权限，无需笔记、文件、群组或写入权限。"),
        "karakeep": ("创建 Karakeep 密钥", "https://cloud.karakeep.com/settings/api-keys",
                     "仅支持 Karakeep Cloud。密钥需允许读取本人账号和收藏。"),
        "miniflux": ("创建 Miniflux 密钥", "https://reader.miniflux.app/keys/create",
                     "仅支持官方托管版。密钥创建后只显示一次，请及时复制。"),
        "devto": ("打开 DEV 扩展设置", "https://dev.to/settings/extensions",
                  "在 API Keys 下创建个人密钥。只采集本人已发布的文章。"),
        "wordpress": ("注册 WordPress.com 应用", "https://developer.wordpress.com/apps/new/",
                      "需先在 WordPress.com 完成 OAuth 授权，申请 users 和 posts 权限。请粘贴 access_token，勿填应用密码。"),
        "mastodon": ("打开 Mastodon 开发设置", "https://mastodon.social/settings/applications",
                     "仅支持 mastodon.social。令牌只用于核验身份，选择 profile 或 read:accounts 即可。"),
        "listenbrainz": ("获取 ListenBrainz 令牌", "https://listenbrainz.org/settings/",
                         "播放器需已向 ListenBrainz 提交收听记录。请复制本人账号的 User Token。"),
        "bangumi": ("生成 Bangumi 令牌", "https://next.bgm.tv/demo/access-token",
                    "请使用本人账号的访问令牌。私密收藏会跳过，进度变化可能未反映在更新时间中。"),
        "lichess": ("创建 Lichess 令牌", "https://lichess.org/account/oauth/token",
                    "选择 puzzle:read 即可。只采集本人的战术题练习记录。"),
        "amazingmarvin": ("打开 Marvin API 设置", "https://app.amazingmarvin.com/pre?api",
                          "需开启云同步。只复制普通 API Token，无需完整访问令牌或数据库密码。"),
        "beeminder": ("打开 Beeminder 授权设置", "https://www.beeminder.com/settings/account#account-permissions",
                      "在 Apps & API 中复制个人 Auth Token。自动记录的测量值也可能包含在内。"),
        "habitify": ("打开 Habitify 网页版", "https://app.habitify.me/",
                     "需付费方案。在「设置 → API」生成密钥。不同账号请用不同代号，换密钥时保留原代号。"),
        "hevy": ("获取 Hevy 密钥", "https://developers.hevy.com/api-key",
                 "需 Hevy Pro。请使用本人账号的个人密钥，仅在自己的 Mac 上使用。"),
        "habitica": ("打开 Habitica API 设置", "https://habitica.com/user/settings/api",
                     "从同一账号复制 User ID 和 API Token。跳过小组和挑战任务。"),
        "rescuetime": ("管理 RescueTime 密钥", "https://www.rescuetime.com/rtx/settings/api/key_management",
                       "请为本机单独生成密钥。不同账号请用不同代号，换密钥时保留原代号。")
    ]

    private var accountHint: String? {
        if item.scope == .account { return item.scopedHint }
        return switch slug {
        case "readwise", "readwisereader", "linkhut", "wakatime", "habitify", "rescuetime": "固定账号代号（用于区分账号）"
        case "habitica": "用户 ID（User ID）"
        case "fathom": "本人录制会议的邮箱"
        case "sentry": "组织标识（slug）"
        case "monday": "看板 ID"
        case "attio": "本人的 Workspace Member ID"
        case "jira", "confluence": "Atlassian 账号邮箱"
        default: nil
        }
    }

    private var resourceHint: String? {
        switch slug {
        case "googledocs", "googlesheets", "googleslides": "文件 ID（链接中 /d/ 后的一段）"
        case "googlechat": "空间 ID（省略 spaces/）"
        case "googleclassroom": "课程 ID"
        case "jira", "confluence": "Cloud ID"
        case "bitbucket": "工作区/仓库（workspace/repo-slug）"
        case "figma": "文件 Key"
        case "airtable": "Base ID（app…）"
        default: nil
        }
    }

    private var channelAPI: Bool { ["slack-live", "discord-live"].contains(slug) }
    private var appKeys: Bool { item.snapshotRotates || slug == "zoho-office" }
    private var rangeHint: String? {
        if slug == "googlesheets" { return "单元格范围（如 Sheet1!A1:F30）" }
        if slug == "airtable" { return "Table ID（tbl…）" }
        return nil
    }

    private var tokenHint: String {
        switch slug {
        case "anki": "AnkiConnect API Key（如未设置可留空）"
        case "zhihu": "Access Secret"
        case "flomo": "MCP Token"
        case "discord-live": "Discord Bot Token（仅限机器人）"
        case "slack-live": "已获频道授权的 Slack Token"
        case "wakatime", "wordpress": "OAuth 访问令牌"
        case "habitica", "amazingmarvin": "API Token"
        case "zotero", "hevy", "rescuetime", "devto", "habitify", "miniflux", "karakeep": "API Key"
        case "listenbrainz": "User Token"
        case "mastodon": "mastodon.social 访问令牌"
        case "beeminder": "个人授权令牌（auth_token）"
        case "pinboard": "用户名:API 令牌"
        default: "访问令牌（Token）"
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
        if item.snapshotUsesDirectory {
            do { _ = try HubDirectory.fingerprint(url.path) }
            catch { issue = "请选择具体资料目录，避开链接和受保护的位置。"; return }
            input = url
            issue = ""
            return
        }
        guard ImportChoice.files.allowsSelection(url) else { issue = "请选择普通文件，避开链接和受保护的目录。"; return }
        input = url
        issue = ""
    }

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
        if item.snapshotUsesGoogle { return clean(account).contains("@") }
        if slug == "anki" && item.scope == .account { return true }
        return !clean(token).isEmpty && (slug != "trello" || !clean(key).isEmpty)
    }

    private func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func connect() {
        var options = [String: String](), credentials = [String: String]()
        if item.snapshotUsesDirectory {
            do {
                let root: URL
                if item.supportsAgentHook {
                    root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                        "Library/Application Support/PersonOS Agent Events/" + slug)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    options["managedHook"] = "yes"
                } else if let input { root = input } else { return }
                options["input"] = root.path
                options["directoryGrant"] = try HubDirectory.fingerprint(root.path)
                options["account"] = "local"
                if item.supportsAgentHook {
                    Task {
                        await hub.connectHook(item, options: options)
                        if hub.issue.isEmpty { dismiss() } else { issue = hub.issue }
                    }
                    return
                }
            } catch {
                issue = (error as? LocalFailure)?.message ?? "无法打开目录。"
                return
            }
        } else if item.snapshotUsesRepositories {
            do {
                let paths = repositories.map(\.path)
                credentials["repositoryGrant"] = try HubRepositories.fingerprint(paths)
                credentials["repositories"] = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
                credentials["account"] = clean(account)
            } catch {
                issue = (error as? LocalFailure)?.message ?? "无法读取仓库。"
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
                catch { issue = "请检查 GitLab 实例地址。"; return }
            }
            if !item.snapshotUsesGoogle { credentials["token"] = clean(token) }
            if item.snapshotUsesGoogle || accountHint != nil { credentials["account"] = clean(account) }
            if resourceHint != nil { credentials["resource"] = clean(resource) }
            if rangeHint != nil { credentials["range"] = clean(range) }
            if channelAPI { credentials["channel"] = clean(channel) }
            if slug == "trello" { credentials["key"] = clean(key) }
        }
        hub.connectSnapshot(item, options: options, credentials: credentials)
        if hub.issue.isEmpty { dismiss() } else { issue = hub.issue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                item.snapshotIcon(size: 38)
                Text("连接 " + item.displayName).font(.system(size: 21, weight: .semibold))
            }
            Text(item.snapshotSummary + "。" + item.snapshotMethod)
                .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            if item.snapshotUsesDirectory {
                if item.supportsAgentHook {
                    Label("仅保存新提问和可见回复，不保存工具调用。", systemImage: "lock")
                        .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack {
                        Button("选择目录…", action: chooseFile).buttonStyle(POSChoice())
                        if let input { Text(input.path).lineLimit(1).truncationMode(.middle).help(input.path) }
                    }
                }
            } else if item.scope == .local || item.scope == .session {
                TextField(item.scopedHint ?? "已授权范围", text: $account)
            } else if item.snapshotUsesRepositories {
                RepositoryPicker(folders: $repositories, issue: $issue, email: $account, multiple: multipleAuthors)
            } else if item.snapshotUsesCLIAccount {
                TextField("本机命令行工具已登录的主邮箱", text: $account)
                Text("邮箱保存在本机钥匙串。无需填写密码或访问令牌。")
                    .foregroundStyle(Color.hint)
            } else if item.snapshotUsesFile {
                HStack {
                    Button("选择导出文件…", action: chooseFile).buttonStyle(POSChoice())
                    if let input { Text(input.lastPathComponent).lineLimit(1).truncationMode(.middle).help(input.path) }
                }
                TextField("账号代号（区分多个账号，可选）", text: $account)
                if needsChat { TextField(slug == "slack" ? "频道名称" : "会话名称", text: $channel) }
                if slug == "whatsapp" {
                    Picker("日期顺序", selection: $order) {
                        Text("日 / 月 / 年").tag("dmy")
                        Text("月 / 日 / 年").tag("mdy")
                        Text("年 / 月 / 日").tag("ymd")
                    }
                    Text("采用本机时区 " + TimeZone.current.identifier).foregroundStyle(Color.hint)
                }
            } else {
                if item.supportsGitLabInstance {
                    Picker("服务器", selection: $selfManaged) {
                        Text("GitLab.com").tag(false)
                        Text("自建 GitLab").tag(true)
                    }.pickerStyle(.segmented)
                        .onChange(of: selfManaged) { _, custom in
                            instance = custom ? "" : "https://gitlab.com"
                            token = ""
                        }
                    if selfManaged {
                        TextField("实例根地址，例如 https://git.example.org", text: $instance)
                            .onChange(of: instance) { _, _ in token = "" }
                        if !clean(instance).isEmpty, (try? GitLabServer.normalized(clean(instance))) == nil {
                            Text("填写 HTTPS 根地址，可含端口和子路径。").foregroundStyle(POS.posTextDanger)
                        }
                    }
                }
                if slug == "zhihu" {
                    Toggle("已了解超额计费，允许每天请求一次", isOn: $permitBilling).toggleStyle(.checkbox)
                }
                if appKeys {
                    if slug == "zoho-office" {
                        TextField("美国数据中心 · 固定账号代号", text: $zohoUser)
                        HStack(spacing: 14) {
                            ForEach(zohoChoices, id: \.0) { value, title in
                                Toggle(title, isOn: Binding(get: { zohoFeeds.contains(value) }, set: { enabled in
                                    if enabled { zohoFeeds.insert(value) } else { zohoFeeds.remove(value) }
                                })).toggleStyle(.checkbox)
                            }
                        }
                    }
                    TextField("应用 ID（Client ID）", text: $account)
                    SecureField("应用密钥（Client Secret）", text: $key)
                    SecureField("可续期令牌（Refresh Token）", text: $token)
                } else {
                    if usesServer {
                        TextField("HTTPS 实例根地址，可含端口和子路径", text: $server)
                            .onChange(of: server) { _, _ in token = "" }
                        if !clean(server).isEmpty, (try? GitLabServer.normalized(clean(server))) == nil {
                            Text("请核对 HTTPS 地址，不要填写账号或查询参数。").foregroundStyle(POS.posTextDanger)
                        }
                    }
                    if let accountHint { TextField(accountHint, text: $account) }
                    if let resourceHint { TextField(resourceHint, text: $resource) }
                    if let rangeHint { TextField(rangeHint, text: $range) }
                    if channelAPI { TextField("已获授权的频道 ID", text: $channel) }
                    if item.snapshotUsesGoogle {
                        TextField("已登录 gws 的 Google 主邮箱", text: $account)
                        Link("Google Workspace CLI 安装与登录指南", destination: URL(string: "https://github.com/googleworkspace/cli")!)
                    } else {
                        if slug == "trello" { SecureField("Trello API Key", text: $key) }
                        SecureField(tokenHint, text: $token)
                    }
                }
                if !item.snapshotUsesGoogle {
                    Text("凭证保存在本机钥匙串，运行时交给插件。请核对授权范围，只提供必要的权限。")
                        .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                }
            }
            if item.source.isDefault {
                VStack(alignment: .leading, spacing: 8) {
                    if let help = Self.grantHelp[slug], !item.supportsGitLabInstance {
                        Text(help.hint).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 18) {
                        if let help = Self.grantHelp[slug], !selfManaged, let destination = URL(string: help.address) {
                            Link(help.title, destination: destination)
                        }
                        Link("查看配置指南", destination: URL(string: "https://github.com/2049lab/personos-hub/tree/main/connectors/" + slug)!)
                    }
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextDanger) }
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(item.supportsAgentHook ? "安装会话钩子并采集" : "允许采集", action: connect).buttonStyle(POSChoice(primary: true)).disabled(!ready || hub.busy)
            }
        }.interactiveDismissDisabled(hub.busy).padding(24).frame(width: 480).font(.system(size: 15)).foregroundStyle(Color.ink)
            .textFieldStyle(.roundedBorder).controlSize(.large).background(Color.white)
    }
}
