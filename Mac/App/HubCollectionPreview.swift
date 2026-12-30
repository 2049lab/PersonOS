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
        if folderProfile { return "每分钟检查文件夹" }
        if snapshotProfile {
            if supportsAgentHook { return "对话结束后写入，每分钟同步" }
            if snapshotUsesFile { return "每分钟检查，文件更新时导入" }
            if checkInterval == 86400 { return "每天一次" }
            return checkInterval == 60 ? "每分钟一次" : "每 15 分钟一次"
        }
        if let source = optionalSource, package.runtime?.type == "python-worker-v1" {
            return SyncCadence.standard.label(source)
        }
        switch package.id {
        case "agent-sessions": return "默认每 5 分钟，支持对话结束时同步"
        case "browser": return "手动剪藏，可另行开启对话和新书签自动保存"
        case "file-import": return "选择文件时导入"
        case "app-activity": return "使用应用时持续统计"
        case "apple-health": return "由 iPhone 在健康数据变化时同步"
        case "local-folder": return "文件发生变化时同步"
        default: return HubLabels.text(package.collection, HubLabels.collection)
        }
    }

    /// The two suites let people choose individual feeds. Only describe the ones selected.
    func selectedDisclosure(_ feeds: Set<String>?, includeSender: Bool = true) -> HubDisclosure? {
        guard let feeds, !feeds.isEmpty, !hasRecordPolicy else { return disclosure }
        let sender = includeSender || !offersMailFields
        let saved = sender ? "邮件主题、发件人和收件时间" : "邮件主题和收件时间"
        let example = sender ? "周五评审改到下午 · 林晓 · 09:42" : "周五评审改到下午 · 09:42"
        if package.id == "gmail", let disclosure, offersMailFields {
            return HubDisclosure(reads: disclosure.reads, saves: saved, example: example)
        }
        guard package.id == "zoho-office" || snapshotUsesGraph else { return disclosure }
        let zoho = package.id == "zoho-office"
        let incremental = HubMailProgress.supported(package.id, files: package.runtime?.files ?? [:])
        let details: [(String, String, String, String)] = [
            ("mail", incremental ? "收件箱近 7 天的邮件和后续新邮件" : "收件箱最近的邮件",
             saved, example),
            ("calendar", zoho ? "默认日历过去 7 天到未来 14 天的日程" : "未来 14 天的日程",
             "日程标题和起止时间", "周四 10:00 至 10:30 · 新功能体验会"),
            ("contacts", "通讯录", "联系人姓名和更新时间", "林晓 · 周三更新"),
            ("drive", "OneDrive 根目录", "文件名和修改时间", "春季路线图.pdf · 周五更新"),
            ("notes", zoho ? "个人笔记" : "OneNote 页面", zoho ? "笔记标题、正文和时间" : "页面标题和修改时间",
             zoho ? "春游 · 周日上午在公园集合" : "春游计划 · 昨天更新"),
            ("tasks", "个人任务", "任务标题、说明、状态和截止日期", "准备初稿 · 进行中 · 周四截止"),
            ("todo", "To Do 默认列表", "任务标题、状态和修改时间", "准备初稿 · 进行中"),
            ("planner", "分配给我的 Planner 任务", "任务标题、进度和创建时间", "预约场地 · 进度 50%"),
            ("teams", "指定 Teams 会话", "发件人、消息正文和时间", "林晓 · 09:42 · 评审改到下午")
        ]
        let chosen = details.filter { feeds.contains($0.0) }
        guard let first = chosen.first else { return disclosure }
        return HubDisclosure(reads: chosen.map { $0.1 }.joined(separator: "、"),
                             saves: chosen.map { $0.2 }.joined(separator: "，"), example: first.3)
    }
}

struct HubCollectionPreview: View {
    let item: HubEntry
    var feeds: Set<String>? = nil
    var includeSender = true

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let scope = item.selectedDisclosure(feeds, includeSender: includeSender) {
                field("读取", scope.reads)
                field("保存", scope.saves)
                field("同步", item.collectionCadence)
                field("示例", scope.example)
                    .padding(.vertical, 11).padding(.horizontal, 12)
                    .background(Color.soft, in: RoundedRectangle(cornerRadius: 10))
            } else {
                field("读取", item.summary)
                if item.hasRecordPolicy {
                    field("保存", "由这个安装包的自定义规则筛选和整理")
                } else {
                    field("来源", item.dataSources)
                }
                field("同步", item.collectionCadence)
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
