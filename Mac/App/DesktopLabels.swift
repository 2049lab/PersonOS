import Foundation

/// Only known, app-defined metadata has a display label. Never pass a note,
/// title, excerpt or search query through these tables.
enum DesktopLabels {
    static let sourceNames: [String: String] = {
        var names = [
            "Mac 应用使用时长": String(localized: "Mac 应用使用时长"),
            "Mac 文件夹": String(localized: "Mac 文件夹"),
            "来源时间": String(localized: "来源时间"),
            "日程开始时间": String(localized: "日程开始时间"),
            "提醒事项时间": String(localized: "提醒事项时间"),
            "文件夹": String(localized: "文件夹"),
            "微信": String(localized: "微信"),
            "个人手记": String(localized: "个人手记"),
            "知识卡": String(localized: "知识卡"),
            "课程": String(localized: "课程"),
            "记录": String(localized: "记录"),
            "照片": String(localized: "照片"),
            "视频": String(localized: "视频"),
            "飞书": String(localized: "飞书"),
            "手记": String(localized: "手记"),
            "AI 会话": String(localized: "AI 会话"),
            "网页剪藏": String(localized: "网页剪藏"),
            "直接对话": String(localized: "直接对话"),
            "剪藏": String(localized: "剪藏"),
            "文件": String(localized: "文件"),
            "图片": String(localized: "图片"),
            "录音": String(localized: "录音"),
            "浏览器": String(localized: "浏览器"),
            "浏览器访问": String(localized: "浏览器访问"),
            "浏览器书签": String(localized: "浏览器书签"),
            "相册": String(localized: "相册"),
            "本地文件夹": String(localized: "本地文件夹"),
            "本地日期": String(localized: "本地日期"),
            "时间待定": String(localized: "时间待定"),
            "会话创建": String(localized: "会话创建"),
            "首条事件": String(localized: "首条事件"),
            "继续会话": String(localized: "继续会话"),
            "文件创建": String(localized: "文件创建"),
            "文件修改": String(localized: "文件修改"),
            "视频创建": String(localized: "视频创建"),
            "媒体创建": String(localized: "媒体创建"),
            "原件时间": String(localized: "原件时间"),
            "拍摄时间": String(localized: "拍摄时间"),
            "导入时间": String(localized: "导入时间"),
            "剪藏时间": String(localized: "剪藏时间"),
            "本机模型": String(localized: "本机模型"),
            "实况照片": String(localized: "实况照片"),
            "原文": String(localized: "原文"),
            "语义相近": String(localized: "语义相近"),
        ]
        for format in ImportFormat.allCases { names[format.title] = format.displayTitle }
        for kind in PersonalHostSource.allCases {
            names[kind.storageTitle] = kind.title
            names["Mac · " + kind.storageTitle] = "Mac · " + kind.title
        }
        return names
    }()

    static func source(_ value: String) -> String { sourceNames[value] ?? accessSource(value) }

    /// A separately launched helper can return its original error even when the
    /// parent app is in English. Leave unknown responses untouched.
    static func nodeError(_ value: String) -> String {
        switch value {
        case "接收端正在退出，请稍后重试。": String(localized: "接收端正在退出，请稍后重试。")
        case "请先检查此 Mac 的资料库配对。": String(localized: "请先检查此 Mac 的资料库配对。")
        case "登录项正在更改，请稍后重试。": String(localized: "登录项正在更改，请稍后重试。")
        case "登录项已变化或属于其他安装。请刷新后确认，未覆盖其他安装。": String(localized: "登录项已变化或属于其他安装。请刷新后确认，未覆盖其他安装。")
        case "无法确认登录项状态，请在登录这台 Mac 后重试。": String(localized: "无法确认登录项状态，请在登录这台 Mac 后重试。")
        case "无法暂停原登录项，已保留原设置。": String(localized: "无法暂停原登录项，已保留原设置。")
        case "无法启动，请在系统设置中允许 PersonOS 在后台运行。": String(localized: "无法启动，请在系统设置中允许 PersonOS 在后台运行。")
        case "正在发送，请在本轮同步完成后重试。": String(localized: "正在发送，请在本轮同步完成后重试。")
        case "后台任务仍在运行，请稍后重试。": String(localized: "后台任务仍在运行，请稍后重试。")
        case "无法自动恢复原登录项。请检查系统后台权限并刷新后重试，配对和队列仍保留。": String(localized: "无法自动恢复原登录项。请检查系统后台权限并刷新后重试，配对和队列仍保留。")
        case "同步组件无法读取本机配置，请检查权限。": String(localized: "同步组件无法读取本机配置，请检查权限。")
        case "请使用内置同步组件。": String(localized: "请使用内置同步组件。")
        case "测试资料库不能管理登录项。": String(localized: "测试资料库不能管理登录项。")
        case "已存在配置或配对，请先刷新检查。": String(localized: "已存在配置或配对，请先刷新检查。")
        case "配对未完成。请刷新状态，确认接收端只勾选「同步 AI 会话」。": String(localized: "配对未完成。请刷新状态，确认接收端只勾选「同步 AI 会话」。")
        case "无效操作。": String(localized: "无效操作。")
        case "登录项或配置已更改，请刷新后重新确认。": String(localized: "登录项或配置已更改，请刷新后重新确认。")
        case "请先检查接收端和原登录项。": String(localized: "请先检查接收端和原登录项。")
        case "检测到原配对，请先检查原安装。": String(localized: "检测到原配对，请先检查原安装。")
        case "请先配对接收端。": String(localized: "请先配对接收端。")
        case "只能暂停当前应用管理的登录项。": String(localized: "只能暂停当前应用管理的登录项。")
        case "请检查原有配对和登录项。": String(localized: "请检查原有配对和登录项。")
        case "无法读取原配对或验证授权，请检查钥匙串和配置。未停止原服务。": String(localized: "无法读取原配对或验证授权，请检查钥匙串和配置。未停止原服务。")
        case "配对或设置已变更，请刷新后重新确认。": String(localized: "配对或设置已变更，请刷新后重新确认。")
        case "所选私网地址当前不可用，请连接原网络或重新选择本机地址。不会改用其他接口。": PersonalHostNetwork.offline
        default: value
        }
    }
}

extension Event {
    // The import format prefixes each record with its feed name. Keep the original
    // source and payload intact for replay, access checks and existing receipts.
    private static let feedNames = [
        "[things]": "Things", "[apple-notes]": String(localized: "备忘录"),
        "[cursor]": "Cursor", "[trae]": "TRAE IDE", "[copilot]": "GitHub Copilot",
        "[obsidian]": "Obsidian", "[logseq]": "Logseq", "[calibre]": "calibre",
        "[zotero-local]": "Zotero", "[git-activity]": String(localized: "Git 本地提交")
    ]

    var displaySource: String {
        if kind == .file, source == ImportFormat.taskFeed.title, id.hasPrefix("record-"),
           let text = capture?.text, let newline = text.prefix(65).firstIndex(of: "\n"),
           let name = Self.feedNames[String(text[..<newline])] { return name }
        return DesktopLabels.source(source)
    }
    var displayTimeSource: String { DesktopLabels.source(timeSource) }

    var displaySubtitle: String {
        guard media, mediaNote.isEmpty, let separator = subtitle.range(of: "  ·  ") else { return subtitle }
        return DesktopLabels.source(String(subtitle[..<separator.lowerBound])) + subtitle[separator.lowerBound...]
    }

    var displayTitle: String {
        if id.hasPrefix("app-activity-"), source == "Mac 应用使用时长" {
            let day = String(id.dropFirst("app-activity-".count))
            if title == source + " · " + day { return displaySource + " · " + day }
        }
        if id.hasPrefix("iphone-photo-"), source == "iPhone", title == "iPhone 照片" {
            return String(localized: "iPhone 照片")
        }
        if let session, session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "未命名会话")
        }
        return title.isEmpty ? kind.title : title
    }
}
