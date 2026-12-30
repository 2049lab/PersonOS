import Foundation

// Raw values are also stored in preferences and used as identifiers.
// Translate only the labels passed to views, menus and accessibility.
extension SectionID {
    var title: String {
        switch self {
        case .timeline: String(localized: "时间线")
        case .memory: String(localized: "记忆")
        case .sources: String(localized: "连接器")
        case .access: String(localized: "授权")
        case .audit: String(localized: "审计")
        case .settings: String(localized: "设置")
        }
    }
}

extension Category {
    var title: String {
        switch self {
        case .all: String(localized: "全部")
        case .journal: String(localized: "手记")
        case .web: String(localized: "剪藏")
        case .session: String(localized: "AI 会话")
        case .photo: String(localized: "图片")
        case .video: String(localized: "视频")
        case .file: String(localized: "文件")
        case .audio: String(localized: "录音")
        }
    }
}
