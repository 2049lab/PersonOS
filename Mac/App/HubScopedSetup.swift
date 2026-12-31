import SwiftUI

extension HubEntry {
    var localPickerSource: LocalPickerSource? {
        guard isOfficial, scope == .local, package.permissions == ["local-client"],
              let files = package.runtime?.files, files["shared/macnotes/collect.py"] != nil,
              files["connectors/\(package.id)/local_scope.py"] != nil else { return nil }
        return LocalPickerSource(rawValue: package.id)
    }

    var scopedHint: String? {
        switch package.id {
        case "memos", "audiobookshelf": nil
        case "linkding": String(localized: "固定账号代号，换账号时请更换代号")
        case "home-assistant": String(localized: "实体 ID，用英文逗号分隔（最多 8 个）")
        case "bear": String(localized: "标签，如 #读书")
        case "feishu": String(localized: "当前飞书账号的 open_id")
        case "tencent-meeting": String(localized: "当前腾讯会议账号的 OpenId")
        case "dingtalk": String(localized: "当前钉钉账号的 corpId:userId")
        case "wecom": String(localized: "企业微信授权人的 userid（wo 开头）")
        case "siyuan", "joplin": String(localized: "笔记本名称或 ID")
        case "anki": String(localized: "完整牌组名，可包含 ::")
        case "yuque": String(localized: "知识库数字 ID")
        default: scope == .account ? String(localized: "固定账号代号，用于区分账号") : nil
        }
    }

    var scopedMethod: String {
        switch package.id {
        case "audiobookshelf": return String(localized: "填写可信服务器的 HTTPS 根地址和绑定本人账号的 API 密钥。读取近 30 天的收听记录。")
        case "gadgetbridge": return String(localized: "支持小米手环 1–6 标准版。请将 Gadgetbridge.db 自动同步到以 Gadgetbridge- 和 12 位设备地址命名的目录，再选中它。")
        case "vnote": return String(localized: "选择直接包含 .todo 文件的目录。同步未完成任务和近 30 天完成的任务，跳过备注和子步骤。")
        case "koreader": return String(localized: "选择含 statistics.sqlite3 的 KOReader 设置目录或已自动同步的副本。统计按书和日期汇总。")
        case "calibre": return String(localized: "选择包含 metadata.db 的书库根目录。只读书目和阅读进度，不复制电子书。")
        case "zotero-local": return String(localized: "选择包含 zotero.sqlite 的数据目录。只读个人书目和批注统计，不读取附件正文。")
        case "logseq": return String(localized: "选择含 logseq 子目录的文件图谱。读取近期日记和页面，包括未标为私密的笔记。")
        case "simpread": return String(localized: "需简悦高级账户。在同步助手 1.5.4 或新版中开启稍后读外部访问，填写固定账号代号和令牌。")
        case "memos": return String(localized: "填写实例地址和个人访问令牌。只同步当前用户创建的笔记。")
        case "linkding": return String(localized: "填写实例地址、固定账号代号和 API 令牌。换账号时请更换代号。")
        case "home-assistant": return String(localized: "只填写要同步的灯、风扇或环境传感器。请使用低权限账号的长期令牌。")
        case "cursor", "trae":
            return String(localized: "允许后将合并配置到当前用户的 hooks.json，记录所有项目的新对话。关闭 PersonOS 后仍会暂存，停止采集会移除钩子。")
        case "copilot": return String(localized: "选择 ~/.copilot/session-state 或某个 VS Code 工作区的 chatSessions 目录。每分钟检查一次。")
        case "obsidian": return String(localized: "请选择包含 .obsidian 的库根目录，每分钟检查变化。")
        case "apple-notes": return String(localized: "选择一个私人文件夹，每 15 分钟同步一次。")
        case "things": return String(localized: "从这台 Mac 的 Things 中选择一个项目，每 15 分钟同步一次。")
        case "bear": return String(localized: "使用 Bear 2.8 或更新版本。每 15 分钟检查一次，标签不能有空格。")
        case "tencent-meeting": return String(localized: "先用 tmeet auth login 登录，再从 tmeet auth status 获取 OpenId。每 15 分钟同步。")
        case "feishu": return String(localized: "先用 lark-cli 授权本人的日历和任务。每 15 分钟核对身份并同步。")
        case "dingtalk": return String(localized: "先登录钉钉 dws 工具并授权读取日历和待办。每 15 分钟同步。")
        case "wecom": return String(localized: "登录 wecom-cli 后，用 wecom-cli identity whoami 查看身份。每 15 分钟同步。")
        case "siyuan": return String(localized: "打开思源，在设置中的「鉴权」查找 API token。每 15 分钟连接本机 6806 端口。")
        case "joplin": return String(localized: "请在 Joplin 桌面版开启 Web Clipper 并复制令牌。每 15 分钟连接本机 41184 端口。")
        case "anki": return String(localized: "需安装 AnkiConnect（2055492159）。每 15 分钟通过本机 8765 端口读取指定牌组。")
        case "zhihu": return String(localized: "每天最多请求一次。帐号超出免费额度可能产生费用，请先确认知乎开放平台的计费设置。")
        case "flomo": return String(localized: "使用 flomo 的 MCP Token。需有相应会员权限，每 15 分钟检查一次。")
        case "yuque": return String(localized: "使用有该知识库读取权限的个人令牌，每 15 分钟检查一次。")
        case "dida", "ticktick": return String(localized: "使用对应地区的只读令牌。每 15 分钟同步，包括共享清单中可以确认属于你的任务。")
        default: return snapshotUsesDirectory ? String(localized: "每分钟检查所选目录。") : String(localized: "每 15 分钟检查已授权的范围。")
        }
    }

    var scopedBadge: (String, Color)? {
        switch package.id {
        case "apple-notes": ("note.text", .orange)
        case "things": ("checkmark.square.fill", .blue)
        case "dida", "ticktick": ("checkmark.circle.fill", .blue)
        case "obsidian": ("diamond.fill", .purple)
        case "bear": ("pawprint.fill", .red)
        case "siyuan": ("books.vertical.fill", .red)
        case "joplin": ("book.closed.fill", .blue)
        case "anki": ("rectangle.stack.fill", .cyan)
        case "yuque": ("leaf.fill", .green)
        case "flomo": ("quote.bubble.fill", .green)
        case "zhihu": ("questionmark.bubble.fill", .blue)
        case "cursor": ("cube.fill", .primary)
        case "trae": ("terminal.fill", .green)
        case "copilot": ("chevron.left.forwardslash.chevron.right", .primary)
        case "dingtalk": ("bolt.fill", .blue)
        case "wecom": ("bubble.left.and.bubble.right.fill", .blue)
        case "feishu": ("paperplane.fill", .cyan)
        case "tencent-meeting": ("video.fill", .blue)
        default: nil
        }
    }
}
