import SwiftUI

/// One primary use per application, independent of its transport or authorization state.
enum AppCategory: String, CaseIterable {
    case communication, documents, lifestyle

    var title: String {
        switch self {
        case .communication: String(localized: "沟通")
        case .documents: String(localized: "文档与知识")
        case .lifestyle: String(localized: "生活服务")
        }
    }

    var keywords: String {
        switch self {
        case .communication: "沟通 通讯 communication messages"
        case .documents: "文档与知识 办公效率 documents knowledge productivity"
        case .lifestyle: "生活服务 lifestyle"
        }
    }
}

enum Connector: Hashable, Identifiable {
    case agent(LocalAgent), hi, wechat, redoc, browser, folder, health, appActivity, applePlanner

    enum Filter: String, CaseIterable {
        case all = "全部", agents = "Agent", apps = "应用"
        static let width: CGFloat = 80
        static let choices = allCases
        var title: String {
            switch self {
            case .all: String(localized: "全部")
            case .agents: rawValue
            case .apps: String(localized: "应用")
            }
        }

        func items(matching query: String, category: AppCategory? = nil) -> [Connector] {
            return Connector.all.filter { item in
                if self == .agents && item.category != nil { return false }
                if self == .apps && item.category == nil { return false }
                if let category, item.category != category { return false }
                return item.matches(query)
            }
        }
    }

    static var all: [Connector] {
        var local = LocalAgent.allCases.map(Connector.agent)
        if WorkerSource.hi.canManage { local.append(.hi) }
        local.append(.wechat)
        if WorkerSource.redoc.canManage { local.append(.redoc) }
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
        case .hi: WorkerSource.hi.rawValue
        case .redoc: WorkerSource.redoc.rawValue
        case .browser: String(localized: "浏览器剪藏")
        case .folder: String(localized: "本地文件夹")
        case .health: String(localized: "Apple 健康")
        case .appActivity: String(localized: "Mac 应用使用时长")
        case .applePlanner: String(localized: "日历与提醒事项")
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
        case .agent(let agent):
            if agent.id == "gemini" || agent.id == "kimi" {
                let gemini = agent.id == "gemini"
                return NSImage(systemSymbolName: gemini ? "sparkle" : "k.square.fill", accessibilityDescription: agent.name)?
                    .withSymbolConfiguration(.init(paletteColors: [gemini ? .systemBlue : .black]))
            }
            path = "AgentIcons/\(agent.id)." + (agent == .claude ? "svg" : "png")
        case .hi, .wechat, .redoc, .browser, .folder, .health, .appActivity, .applePlanner: return nil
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
        let applications: [String] = switch self {
        case .applePlanner: ["com.apple.iCal", "com.apple.reminders"]
        case .browser: ["com.google.Chrome", "company.thebrowser.dia"]
        case .wechat: ["com.weflow.lite"]
        case .folder: ["com.apple.finder"]
        case .appActivity: ["com.apple.ActivityMonitor"]
        default: []
        }
        return AppIcon(logo: logo, symbol: symbol, tint: tint, size: size, scale: scale, applications: applications)
    }

    // Search aliases are independent of the interface language.
    private var keywords: String {
        switch self {
        case .agent(let agent): agent.id + " AI 对话 会话 同步 chat sessions sync"
        case .wechat: "WeChat 微信 WeFlow 本机 私聊 群聊 公众号 聊天 消息 会话 自动同步 local chat messages groups sync"
        case .hi: "本机 聊天 消息 单聊 群聊 通知 IM 会话 自动同步 local chat messages groups notifications sync"
        case .redoc: "本机 文档 笔记 空间 同步 local documents notes spaces sync"
        case .health: "HealthKit Apple Health 健康 睡眠 心率 活动 步数 运动 手机 自动同步 sleep heart rate activity steps workouts sync"
        case .applePlanner: "Apple 日历与提醒事项 Apple Calendar and Reminders Calendar & Reminders iCloud macOS 本机 日历 提醒事项 日程 任务 待办 清单 同步 events tasks lists sync"
        case .appActivity: "macOS App Activity Screen Time 屏幕使用时间 前台应用 应用使用时长 活跃时长 本机 local"
        case .folder: "本机 目录 本地文件夹 资料 自动同步 监控 folder local sync monitor"
        case .browser: "本机 Dia Chrome 浏览器剪藏 网页 选区 截图 书签 插件 ChatGPT Claude Gemini browser clipper bookmarks extension screenshots"
        }
    }

    func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        let domain = category.map { $0.title + " " + $0.keywords } ?? "本机 Agent AI 助手 local assistant"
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
    var applications: [String] = []

    private static let logos = NSCache<NSString, NSImage>()

    // Cache misses too, so a missing app doesn't trigger a Launch Services lookup on every redraw.
    private final class Lookup {
        let image: NSImage?
        let expires = ContinuousClock.now.advanced(by: .seconds(60))

        init(_ identifier: String) {
            let workspace = NSWorkspace.shared
            image = workspace.urlForApplication(withBundleIdentifier: identifier).flatMap { url in
                guard let icon = workspace.icon(forFile: url.path).copy() as? NSImage, icon.isValid else { return nil }
                // Use a larger representation than the default 32 pt Finder preview on Retina displays.
                icon.size = NSSize(width: 128, height: 128)
                return icon
            }
        }
    }
    private static let installed = NSCache<NSString, Lookup>()

    private static func nativeIcon(_ identifier: String) -> NSImage? {
        let key = identifier as NSString
        if let cached = installed.object(forKey: key), cached.expires > .now { return cached.image }
        let lookup = Lookup(identifier)
        installed.setObject(lookup, forKey: key)
        return lookup.image
    }

    static func image(at path: String) -> NSImage? {
        if let cached = logos.object(forKey: path as NSString) { return cached }
        guard let url = Bundle.main.url(forResource: path, withExtension: nil),
              let image = NSImage(contentsOf: url) else { return nil }
        logos.setObject(image, forKey: path as NSString)
        return image
    }

    var body: some View {
        let icons = applications.compactMap(Self.nativeIcon)
        if let first = icons.first {
            // macOS artwork includes its own mask, transparent insets and shadow.
            ZStack {
                if icons.count == 2 {
                    artwork(first, side: size * 0.73).offset(x: -size * 0.135, y: -size * 0.135)
                    artwork(icons[1], side: size * 0.73).offset(x: size * 0.135, y: size * 0.135)
                } else {
                    artwork(first, side: size)
                }
            }.frame(width: size, height: size).accessibilityHidden(true)
        } else {
            fallback
        }
    }

    private func artwork(_ image: NSImage, side: CGFloat) -> some View {
        Image(nsImage: image).renderingMode(.original).resizable().scaledToFit().frame(width: side, height: side)
    }

    private var fallback: some View {
        let tile = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
        return Group {
            if let logo {
                artwork(logo, side: size * scale)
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
