import Foundation

extension DesktopLabels {
    // The link protocol and receipt digests carry the original source strings.
    // Match complete labels, including the combinations emitted by the host.
    private static let accessNames: [String: String] = {
        var names = ["知识卡片": String(localized: "知识卡片"), "iPhone": "iPhone"]
        for category in Perspective.allCases { names[category.storageName] = category.name }
        for agent in LocalAgent.allCases { names[agent.name] = agent.name }

        var organized = [
            "主线": String(localized: "主线"),
            "跨来源主线": String(localized: "跨来源主线"),
            "视频": String(localized: "视频")
        ]
        for scope in [ContextScope.matter, .goal, .person, .day, .session] {
            organized[scope.title] = scope.settingsTitle
        }
        for (key, label) in organized {
            names[key + " · 自动整理"] = String(localized: "\(label) · 自动整理")
        }
        let upstream = sourceNames.merging(names) { original, _ in original }
        for (key, label) in upstream {
            names["个人主机 · " + key] = String(localized: "个人主机 · \(label)")
        }
        return names
    }()

    static func accessSource(_ value: String) -> String { accessNames[value] ?? value }
}
