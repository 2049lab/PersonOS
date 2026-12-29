import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension HubEntry {
    private static let descriptions = [
        "raindrop": "最近 50 条个人收藏与笔记", "githubnotifications": "我参与的通知线程",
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
        Self.descriptions[package.id] ?? (snapshotUsesFile ? "同步所选导出文件" : "定时同步已授权的账号")
    }

    var snapshotMethod: String {
        if snapshotUsesFile { return "每分钟检查一次所选文件，内容变动后导入。需要先从原应用导出记录。" }
        if snapshotUsesGoogle { return "每 15 分钟通过本机 Google Workspace CLI 同步。连接时校验登录账号。" }
        return "每 15 分钟读取一次最近的记录。仅使用你为这个插件提供的访问凭证。"
    }

    func snapshotIcon(size: CGFloat) -> some View {
        let symbols = ["raindrop": "drop.fill", "clockify": "clock", "toggl": "stopwatch",
                       "harvest": "timer", "telegram": "paperplane.fill", "spotify": "waveform.circle.fill", "chrome": "bookmark",
                       "safari": "safari.fill", "strava": "figure.run", "googlecontacts": "person.crop.circle.fill"]
        let colors: [String: Color] = ["telegram": .blue, "spotify": .green, "safari": .blue, "strava": .orange]
        let slug = package.id == "githubnotifications" ? "github" : package.id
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
            SnapshotSetup(item: item, hub: hub).preferredColorScheme(.light)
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
    @State private var account = ""
    @State private var channel = ""
    @State private var order = "dmy"
    @State private var token = ""
    @State private var key = ""
    @State private var issue = ""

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
        panel.allowedContentTypes = [inputType]
        panel.resolvesAliases = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ImportChoice.files.allowsSelection(url) else { issue = "请选择普通文件，避开链接和受保护的目录。"; return }
        input = url
        issue = ""
    }

    private var ready: Bool {
        if item.snapshotUsesFile { return input != nil && (!needsChat || !clean(channel).isEmpty) }
        if item.snapshotUsesGoogle { return clean(account).contains("@") }
        return !clean(token).isEmpty && (slug != "trello" || !clean(key).isEmpty)
    }

    private func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func connect() {
        var options = [String: String](), credentials = [String: String]()
        if item.snapshotUsesFile, let input {
            options = ["input": input.path, "account": Library.hash(clean(account).isEmpty ? "default" : clean(account))]
            if needsChat { options["chat"] = clean(channel) }
            if slug == "whatsapp" {
                options["timezone"] = TimeZone.current.identifier
                options["date_order"] = order
            }
        } else if item.snapshotUsesGoogle {
            credentials["account"] = clean(account)
        } else {
            credentials["token"] = clean(token)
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
            if item.snapshotUsesFile {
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
            } else if item.snapshotUsesGoogle {
                TextField("已登录 gws 的 Google 主邮箱", text: $account)
                Link("Google Workspace CLI 安装与登录指南", destination: URL(string: "https://github.com/googleworkspace/cli")!)
            } else {
                if slug == "trello" { SecureField("Trello API Key", text: $key) }
                SecureField("访问令牌（Token）", text: $token)
                Text("请使用权限最小的令牌。凭证保存在本机钥匙串，同步时交给已安装的插件。")
                    .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            }
            if item.source.isDefault {
                Link("查看配置指南", destination: URL(string: "https://github.com/2049lab/personos-hub/tree/main/connectors/" + slug)!)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextDanger) }
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button("允许采集", action: connect).buttonStyle(POSChoice(primary: true)).disabled(!ready || hub.busy)
            }
        }.padding(24).frame(width: 480).font(.system(size: 15)).foregroundStyle(Color.ink)
            .textFieldStyle(.roundedBorder).controlSize(.large).background(Color.white)
    }
}
