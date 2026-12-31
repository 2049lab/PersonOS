import SwiftUI

/// The gallery shows the available and installed releases. Only the confirmation sheet
/// can start an installation. A version history link never installs an older package.
struct HubPluginPanel<Actions: View>: View {
    let item: HubEntry
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: POS.posSpace20) {
                header
                if let channel = item.ratingChannel {
                    HubCommunitySection(channel: channel) { information }.id(channel)
                } else {
                    information
                }
            }
            .padding(.horizontal, 22).padding(.vertical, POS.posSpace24)
            .frame(maxWidth: POS.posSizeColumn, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            .buttonStyle(.plain).font(.posReading).foregroundStyle(Color.ink).tint(Color.iris)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            Text(verbatim: item.summary).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            if let issue = item.displayPublicationIssue {
                Text(issue).foregroundStyle(POS.posTextWarning)
            } else if !item.reason.isEmpty && !item.installed && !item.bundled {
                Text(item.displayReason).foregroundStyle(POS.posTextWarning)
            }
            if !item.source.issue.isEmpty { Text(item.source.displayIssue).foregroundStyle(POS.posTextWarning) }
            HubAccessSummary(item: item)
            HubFact(String(localized: "版本"), item.marketVersion)
            if !item.isOfficial { HubSourceFacts(item: item) }
            if let links = item.publisher().links { HubPluginLinks(links: links) }
        }
    }

    private var header: some View {
        let identity = HStack(spacing: POS.posSpace12) {
            HubBadge(item: item, size: 48)
            Text(verbatim: item.displayName).font(.posPage).accessibilityAddTraits(.isHeader)
            if item.isOfficial { HubOfficialTag() }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: POS.posSpace16) { identity.fixedSize(); Spacer(minLength: 0); actions().fixedSize() }
            VStack(alignment: .leading, spacing: POS.posSpace12) { identity; actions() }
        }
    }
}

struct HubPluginLinks: View {
    let links: HubPublisherLinks

    var body: some View {
        HStack(spacing: POS.posSpace16) {
            HubCodeLink(url: links.code)
            Link(String(localized: "版本历史"), destination: links.history)
            Link(String(localized: "反馈"), destination: links.feedback)
        }.font(.posControl).foregroundStyle(Color.iris)
    }
}

/// Resolve the scope from the same catalog revision as the version being confirmed.
struct HubAccessSummary: View {
    let item: HubEntry
    var reviewing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if reviewing && !item.addedPermissions.isEmpty {
                HubFact(String(localized: "新增权限"), HubLabels.text(item.addedPermissions, HubLabels.permissions))
                    .foregroundStyle(POS.posTextWarning)
            }
            if reviewing && item.collectionScopeChanged, let previous = item.displayInstalledDisclosure {
                HubFact(String(localized: "原先读取"), previous.reads)
                HubFact(String(localized: "原先保存"), previous.saves)
            }
            if let scope = item.displayDisclosure {
                HubFact(String(localized: "读取范围"), scope.reads)
                HubFact(String(localized: "保存内容"), scope.saves)
            } else {
                if reviewing { HubFact(String(localized: "读取范围"), item.summary) }
                if item.hasRecordPolicy {
                    HubFact(String(localized: "保存内容"), String(localized: "由这个安装包的自定义规则筛选和整理"))
                } else {
                    HubFact(String(localized: "数据来源"), item.dataSources)
                }
            }
            HubFact(String(localized: "同步频率"), item.collectionCadence)
            if !item.package.permissions.isEmpty {
                HubFact(String(localized: "权限"), item.permissionSummary)
            }
            if let formats = item.package.runtime?.extensions, !formats.isEmpty {
                HubFact(String(localized: "文件格式"), formats.map { $0.uppercased() }.joined(separator: HubLabels.separator))
            }
            if !reviewing {
                if let example = item.displayDisclosure?.example {
                    HubFact(String(localized: "记录示例"), example)
                }
                if let folder = item.folder { HubFact(String(localized: "同步目录"), folder) }
                if !item.status.isEmpty { HubFact(String(localized: "最近同步"), item.status) }
            }
        }
    }
}
