import SwiftUI

/// A fictional example and the fields of a single catalog version.
struct HubDisclosure: Decodable, Hashable, Sendable {
    let reads, saves, example: String
}

extension HubEntry {
    var hasRecordPolicy: Bool {
        package.runtime?.files?["connectors/" + package.id + "/record_policy.py"] != nil
    }

    var offersMailFields: Bool {
        (source.isDefault || (isLocal && disclosure != nil)) && !hasRecordPolicy
            && HubMailProgress.supported(package.id, files: package.runtime?.files ?? [:])
    }

    func mailOptions(selected: Bool, includeSender: Bool) -> [String: String] {
        offersMailFields && selected && !includeSender ? ["mailFields": "subject"] : [:]
    }

    var collectionCadence: String {
        if folderProfile { return String(localized: "每分钟检查文件夹") }
        if snapshotProfile {
            if supportsAgentHook { return String(localized: "对话结束后写入，每分钟同步") }
            if snapshotUsesFile { return String(localized: "每分钟检查，文件更新时导入") }
            if checkInterval == 86400 { return String(localized: "每天一次") }
            return checkInterval == 60 ? String(localized: "每分钟一次") : String(localized: "每 15 分钟一次")
        }
        if let source = optionalSource, package.runtime?.type == "python-worker-v1" {
            return SyncCadence.standard.label(source)
        }
        switch package.id {
        case "agent-sessions": return String(localized: "默认每 5 分钟，支持对话结束时同步")
        case "browser": return String(localized: "手动剪藏，可另行开启对话和新书签自动保存")
        case "file-import": return String(localized: "选择文件时导入")
        case "app-activity": return String(localized: "使用应用时持续统计")
        case "apple-health": return String(localized: "由 iPhone 在健康数据变化时同步")
        case "local-folder": return String(localized: "文件发生变化时同步")
        default: return HubLabels.text(package.collection, HubLabels.collection)
        }
    }

    // MCP searches only workspaces approved in the browser. Manual setup uses the package's REST disclosure.
    var connectionDisclosure: HubDisclosure? {
        guard browserLogin == .trello, let scope = displayDisclosure else { return displayDisclosure }
        return HubDisclosure(reads: String(localized: "授权范围内我参与的未归档卡片，最多 100 张"),
                             saves: scope.saves, example: scope.example)
    }

    /// The two suites let people choose individual feeds. Only describe the ones selected.
    func selectedDisclosure(_ feeds: Set<String>?, includeSender: Bool = true) -> HubDisclosure? {
        guard let feeds, !feeds.isEmpty, !hasRecordPolicy else { return displayDisclosure }
        let sender = includeSender || !offersMailFields
        let saved = sender ? String(localized: "邮件主题、发件人和收件时间") : String(localized: "邮件主题和收件时间")
        let example = sender ? "周五评审改到下午 · 林晓 · 09:42" : "周五评审改到下午 · 09:42"
        if package.id == "gmail", let disclosure = displayDisclosure, offersMailFields {
            if isOfficial || managementOnly, (installedVersion ?? package.version).compare("0.3.0", options: .numeric) != .orderedAscending {
                let fields = sender ? String(localized: "邮件主题、发件人、收件时间和原邮件链接") : String(localized: "邮件主题、收件时间和原邮件链接")
                return HubDisclosure(reads: disclosure.reads, saves: fields, example: example + " · " + String(localized: "打开原邮件"))
            }
            return HubDisclosure(reads: disclosure.reads, saves: saved, example: example)
        }
        guard package.id == "zoho-office" || snapshotUsesGraph else { return displayDisclosure }
        let zoho = package.id == "zoho-office"
        let incremental = HubMailProgress.supported(package.id, files: package.runtime?.files ?? [:])
        let details: [(String, String, String, String)] = [
            ("mail", incremental ? String(localized: "收件箱近 7 天的邮件和后续新邮件") : String(localized: "收件箱最近的邮件"),
             saved, example),
            ("calendar", zoho ? String(localized: "默认日历过去 7 天到未来 14 天的日程") : String(localized: "未来 14 天的日程"),
             String(localized: "日程标题和起止时间"), "周四 10:00 至 10:30 · 新功能体验会"),
            ("contacts", String(localized: "通讯录"), String(localized: "联系人姓名和更新时间"), "林晓 · 周三更新"),
            ("drive", String(localized: "OneDrive 根目录"), String(localized: "文件名和修改时间"), "春季路线图.pdf · 周五更新"),
            ("notes", zoho ? String(localized: "个人笔记") : String(localized: "OneNote 页面"), zoho ? String(localized: "笔记标题、正文和时间") : String(localized: "页面标题和修改时间"),
             zoho ? "春游 · 周日上午在公园集合" : "春游计划 · 昨天更新"),
            ("tasks", String(localized: "个人任务"), String(localized: "任务标题、说明、状态和截止日期"), "准备初稿 · 进行中 · 周四截止"),
            ("todo", String(localized: "To Do 默认列表"), String(localized: "任务标题、状态和修改时间"), "准备初稿 · 进行中"),
            ("planner", String(localized: "分配给我的 Planner 任务"), String(localized: "任务标题、进度和创建时间"), "预约场地 · 进度 50%"),
            ("teams", String(localized: "指定 Teams 会话"), String(localized: "发件人、消息正文和时间"), "林晓 · 09:42 · 评审改到下午")
        ]
        let chosen = details.filter { feeds.contains($0.0) }
        guard let first = chosen.first else { return displayDisclosure }
        return HubDisclosure(reads: chosen.map { $0.1 }.joined(separator: HubLabels.separator),
                             saves: chosen.map { $0.2 }.joined(separator: String(localized: "，")), example: first.3)
    }
}

struct HubCollectionPreview: View {
    let item: HubEntry
    var feeds: Set<String>? = nil
    var includeSender = true
    var showsExample = true
    var browserGrant = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let scope = browserGrant ? item.connectionDisclosure : item.selectedDisclosure(feeds, includeSender: includeSender) {
                field(String(localized: "读取"), scope.reads)
                field(String(localized: "保存"), scope.saves)
                field(String(localized: "同步"), item.collectionCadence)
                if showsExample {
                    field(String(localized: "示例"), scope.example)
                        .padding(.vertical, 11).padding(.horizontal, 12)
                        .background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
                }
            } else {
                field(String(localized: "读取"), item.summary)
                if item.hasRecordPolicy {
                    field(String(localized: "保存"), String(localized: "由这个安装包的自定义规则筛选和整理"))
                } else {
                    field(String(localized: "来源"), item.dataSources)
                }
                field(String(localized: "同步"), item.collectionCadence)
            }
        }
        .font(.system(size: 15))
    }

    private func field(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title).foregroundStyle(Color.hint).fixedSize()
            Text(verbatim: value).foregroundStyle(Color.ink).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
