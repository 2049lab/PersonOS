import SwiftUI

/// One primary use per application, independent of its transport or authorization state.
enum AppCategory: String, CaseIterable {
    case communication, documents, lifestyle

    var title: String {
        switch self {
        case .communication: "沟通"
        case .documents: "文档与知识"
        case .lifestyle: "生活服务"
        }
    }

    var keywords: String {
        switch self {
        case .communication: "通讯 communication"
        case .documents: "办公效率 productivity"
        case .lifestyle: "lifestyle"
        }
    }
}

/// Only active integrations can open a detail sheet. Upcoming devices are display-only.
enum Connector: Hashable, Identifiable {
    case agent(LocalAgent), hi, wechat, redoc, browser, folder, health, appActivity, applePlanner

    enum Filter: String, CaseIterable {
        case all = "全部", agents = "Agent", apps = "应用", hardware = "智能硬件"
        static let width: CGFloat = 80
        static let choices = allCases
        var title: String { rawValue }

        func items(matching query: String, category: AppCategory? = nil) -> [Connector] {
            guard self != .hardware else { return [] }
            return Connector.all.filter { item in
                if self == .agents && item.category != nil { return false }
                if self == .apps && item.category == nil { return false }
                if let category, item.category != category { return false }
                return item.matches(query)
            }
        }

        func devices(matching query: String) -> [SmartHardware] {
            guard self == .all || self == .hardware else { return [] }
            return SmartHardware.allCases.filter { $0.matches(query) }
        }
    }

    static var all: [Connector] {
        var local = LocalAgent.allCases.map(Connector.agent)
        if HiSource.hi.canManage { local.append(.hi) }
        local.append(.wechat)
        if HiSource.redoc.canManage { local.append(.redoc) }
        local += [.browser, .folder, .health, .appActivity, .applePlanner]
        return local
    }

    var id: Self { self }
    var category: AppCategory? {
        switch self {
        case .agent: nil
        case .health, .appActivity, .applePlanner: .lifestyle
        case .hi, .wechat: .communication
        case .redoc, .browser, .folder: .documents
        }
    }

    var name: String {
        switch self {
        case .agent(let agent): agent.name
        case .wechat: "WeFlow"
        case .hi: "Hi"
        case .redoc: "REDoc"
        case .browser: "浏览器剪藏"
        case .folder: "本地文件夹"
        case .health: "Apple 健康"
        case .appActivity: "Mac 应用使用时长"
        case .applePlanner: "Apple 日历与提醒事项"
        }
    }

    var channel: String? {
        switch self {
        case .agent: "agents"
        case .browser: "browser"
        case .folder, .appActivity, .applePlanner: "files"
        case .hi, .wechat, .redoc, .health: nil
        }
    }

    var symbol: String {
        switch self {
        case .agent, .hi, .wechat: "bubble.left.and.bubble.right"
        case .redoc: "doc.richtext"
        case .browser: "globe"
        case .folder: "folder"
        case .health: "heart.fill"
        case .appActivity: "chart.bar.fill"
        case .applePlanner: "calendar"
        }
    }

    var logo: NSImage? {
        let path: String
        switch self {
        case .hi, .wechat:
            let bundle = self == .wechat ? "com.weflow.lite" : "com.electron.redcity"
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
            return NSWorkspace.shared.icon(forFile: url.path)
        case .agent(let agent):
            if agent.id == "gemini" || agent.id == "kimi" {
                let gemini = agent.id == "gemini"
                return NSImage(systemSymbolName: gemini ? "sparkle" : "k.square.fill", accessibilityDescription: agent.name)?
                    .withSymbolConfiguration(.init(paletteColors: [gemini ? .systemBlue : .black]))
            }
            path = "AgentIcons/\(agent.id)." + (agent == .claude ? "svg" : "png")
        case .redoc, .browser, .folder, .health, .appActivity, .applePlanner: return nil
        }
        return AppIcon.image(at: path)
    }

    private var tint: Color {
        switch self {
        case .wechat: .green
        case .health: .pink
        case .appActivity: .orange
        case .applePlanner: .red
        case .redoc, .folder: .indigo
        case .hi, .browser: .teal
        case .agent: .ink
        }
    }

    func icon(size: CGFloat) -> some View {
        let scale: CGFloat = switch self {
        case .agent(.codex): 0.94
        default: 0.64
        }
        return AppIcon(logo: logo, symbol: symbol, tint: tint, size: size, scale: scale)
    }

    private var keywords: String {
        switch self {
        case .agent(let agent): agent.id + " AI 对话 会话 同步"
        case .wechat: "WeChat 微信 WeFlow 本机 私聊 群聊 公众号 聊天 消息 会话 自动同步"
        case .hi: "本机 聊天 消息 单聊 群聊 通知 IM 会话 自动同步"
        case .redoc: "本机 Hi 文档 笔记 空间 同步 REDoc"
        case .health: "HealthKit Apple Health 睡眠 心率 活动 步数 运动 手机 自动同步"
        case .applePlanner: "Apple Calendar Reminders iCloud macOS 本机 日程 任务 待办 清单 同步"
        case .appActivity: "macOS App Activity Screen Time 屏幕使用时间 前台应用 活跃时长 本机"
        case .folder: "本机 目录 文件夹 资料 自动同步 监控 folder local"
        case .browser: "本机 Dia Chrome 网页 选区 截图 书签 插件 ChatGPT Claude Gemini 浏览器历史 访问记录 微信读书网页版 WeRead"
        }
    }

    func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        let domain = category.map { $0.title + " " + $0.keywords } ?? "本机 Agent AI 助手"
        let index = [name, keywords, domain].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }

    func enabled(_ permissions: [String: Bool]) -> Bool {
        guard let channel else { return true }
        return permissions[channel] == true
    }
}

/// The same mark identifies a conversation whether it came from an import or a connected app.
struct AppIcon: View {
    let logo: NSImage?
    let symbol: String
    var tint: Color = .ink
    let size: CGFloat
    var scale: CGFloat = 0.64

    private static let logos = NSCache<NSString, NSImage>()

    static func image(at path: String) -> NSImage? {
        if let cached = logos.object(forKey: path as NSString) { return cached }
        guard let url = Bundle.main.url(forResource: path, withExtension: nil),
              let image = NSImage(contentsOf: url) else { return nil }
        logos.setObject(image, forKey: path as NSString)
        return image
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
        Group {
            if let logo {
                Image(nsImage: logo).renderingMode(.original).resizable().scaledToFit()
                    .frame(width: size * scale, height: size * scale)
            } else {
                Image(systemName: symbol).symbolVariant(.fill)
                    .font(.system(size: size * 0.49, weight: .medium))
                    .foregroundStyle(tint.gradient)
            }
        }
        .frame(width: size, height: size)
        .background(.white, in: tile)
        .clipShape(tile)
        .overlay(tile.strokeBorder(POS.posLineLight, lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
