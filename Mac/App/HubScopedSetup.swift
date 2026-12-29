import SwiftUI

extension HubEntry {
    var scopedHint: String? {
        switch package.id {
        case "apple-notes": "唯一的文件夹名称或文件夹 ID"
        case "things": "Things 项目链接或项目 ID"
        case "bear": "标签，如 #读书"
        case "feishu": "当前飞书账号的 open_id"
        case "tencent-meeting": "当前腾讯会议账号的 OpenId"
        case "dingtalk": "当前钉钉账号的 corpId:userId"
        case "wecom": "企业微信授权人的 userid（wo 开头）"
        case "siyuan", "joplin": "笔记本名称或 ID"
        case "anki": "完整牌组名，可包含 ::"
        case "yuque": "知识库数字 ID"
        default: scope == .account ? "固定账号代号，用于区分账号" : nil
        }
    }

    var scopedMethod: String {
        switch package.id {
        case "cursor", "trae":
            return "允许后将合并配置到当前用户的 hooks.json，记录所有项目的新对话。关闭 PersonOS 后仍会暂存，停止采集会移除钩子。"
        case "copilot": return "选择 ~/.copilot/session-state 或某个 VS Code 工作区的 chatSessions 目录。每分钟检查一次。"
        case "obsidian": return "请选择包含 .obsidian 的库根目录，每分钟检查变化。"
        case "apple-notes": return "每 15 分钟通过系统自动化读取。使用文件夹 ID 可在更名后继续跟踪。"
        case "things": return "从 Things 复制项目链接。每 15 分钟通过系统自动化读取。"
        case "bear": return "使用 Bear 2.8 或更新版本。每 15 分钟检查一次，标签不能有空格。"
        case "tencent-meeting": return "先用 tmeet auth login 登录，再从 tmeet auth status 获取 OpenId。每 15 分钟同步。"
        case "feishu": return "先用 lark-cli 授权本人的日历和任务。每 15 分钟核对身份并同步。"
        case "dingtalk": return "先登录钉钉 dws 工具并授权读取日历和待办。每 15 分钟同步。"
        case "wecom": return "登录 wecom-cli 后，用 wecom-cli identity whoami 查看身份。每 15 分钟同步。"
        case "siyuan": return "打开思源，在设置中的「鉴权」查找 API token。每 15 分钟连接本机 6806 端口。"
        case "joplin": return "请在 Joplin 桌面版开启 Web Clipper 并复制令牌。每 15 分钟连接本机 41184 端口。"
        case "anki": return "需安装 AnkiConnect（2055492159）。每 15 分钟通过本机 8765 端口读取指定牌组。"
        case "zhihu": return "每天最多请求一次。帐号超出免费额度可能产生费用，请先确认知乎开放平台的计费设置。"
        case "flomo": return "使用 flomo 的 MCP Token。需有相应会员权限，每 15 分钟检查一次。"
        case "yuque": return "使用有该知识库读取权限的个人令牌，每 15 分钟检查一次。"
        case "dida", "ticktick": return "使用对应地区的只读令牌。每 15 分钟同步，包括共享清单中可以确认属于你的任务。"
        default: return snapshotUsesDirectory ? "每分钟检查所选目录。" : "每 15 分钟检查已授权的范围。"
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
