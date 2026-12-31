import SwiftUI

/// The market can group related packages. Each keeps its own installation, access and schedule.
enum CodeCollector: String, CaseIterable {
    case github, notices = "githubnotifications", gitlab, bitbucket, local = "git-activity"

    var title: String {
        switch self {
        case .github, .notices: "GitHub"
        case .gitlab: "GitLab"
        case .bitbucket: "Bitbucket"
        case .local: "Git"
        }
    }

    var section: String {
        switch self {
        case .github: String(localized: "Issue 和 PR")
        case .notices: String(localized: "参与或被提及的通知")
        case .gitlab: String(localized: "Issue 和合并请求")
        case .bitbucket: "Pull Request"
        case .local: String(localized: "本地提交")
        }
    }

    var sections: [Self] {
        switch self {
        case .github, .notices: [.github, .notices, .local]
        case .gitlab, .bitbucket: [self, .local]
        case .local: [.local]
        }
    }

    var caption: String {
        switch self {
        case .github, .notices: String(localized: "Issue、PR、通知和本地提交")
        case .gitlab: String(localized: "Issue、合并请求和本地提交")
        case .bitbucket: String(localized: "拉取请求和本地提交")
        case .local: String(localized: "同步本地提交，无需托管账号")
        }
    }
}

extension HubEntry {
    var codeCollector: CodeCollector? {
        guard source.isDefault, !isLocal, snapshotProfile, !needsExport,
              let module = CodeCollector(rawValue: package.id),
              (module == .local) == snapshotUsesRepositories else { return nil }
        return module
    }

    func codeSections(in entries: [HubEntry]) -> [HubEntry] {
        guard let family = codeCollector else { return [] }
        return family.sections.compactMap { channel in
            entries.first { $0.source.id == source.id && $0.codeCollector == channel }
        }
    }

    var cardName: String { codeCollector?.title ?? displayName }
}

extension HubBrowser {
    func isShowing(_ entry: HubEntry, in entries: [HubEntry]) -> Bool {
        guard let selected = selection(in: entries) else { return false }
        return selected.codeSections(in: entries).contains { $0.id == entry.id }
    }
}

extension HubListing {
    /// Fold after filtering, so a notifications-only install and a single search hit stay reachable.
    mutating func groupCodeCollectors(installedOnly: Bool, query: String) {
        let candidates = updates + (groups[.work] ?? []) + unavailable
        let code = candidates.filter { $0.codeCollector != nil }
        let wholeCategory = query.isEmpty || query == HubCategory.work.rawValue ||
            query.localizedCaseInsensitiveCompare(HubCategory.work.title) == .orderedSame
        for entries in Dictionary(grouping: code, by: { $0.source.id }).values {
            if let first = entries.first(where: { $0.codeCollector == .github }),
               let second = entries.first(where: { $0.codeCollector == .notices }) {
                let preferNotices = !first.isUpdate && (second.isUpdate ||
                    (!first.canInstall && !first.installed && (second.canInstall || second.installed)))
                folded.insert(preferNotices ? first.id : second.id)
            }
            if !installedOnly, let local = entries.first(where: { $0.codeCollector == .local }),
               !local.isUpdate, entries.contains(where: {
                   $0.codeCollector != .local && !folded.contains($0.id) && ($0.canInstall || $0.installed)
               }), wholeCategory {
                folded.insert(local.id)
            }
        }
    }
}

extension ConnectorGallery {
    func codeDetail(_ item: HubEntry, family: CodeCollector) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    HubBadge(item: item, size: 42)
                    Text(family.title).font(.system(size: 20, weight: .semibold))
                }
                if !item.source.issue.isEmpty { Text(item.source.displayIssue).foregroundStyle(POS.posTextWarning) }
                ForEach(item.codeSections(in: hub.entries)) { entry in
                    Rule()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Text(entry.codeCollector?.section ?? entry.displayName)
                                .font(.system(size: 16, weight: .medium)).fixedSize()
                            if entry.isOfficial { HubOfficialTag() }
                            actions(entry).disabled(hub.busy)
                        }
                        HubCollectionPreview(item: entry)
                        if entry.snapshotUsesRepositories && family != .local {
                            Text(String(localized: "各平台共用本机选择的仓库。"))
                                .foregroundStyle(Color.hint)
                        }
                        if !entry.status.isEmpty { Text(entry.status).foregroundStyle(Color.hint) }
                        if let issue = entry.displayPublicationIssue {
                            Text(issue).foregroundStyle(POS.posTextWarning)
                        } else if !entry.installed && !entry.canInstall && !entry.reason.isEmpty {
                            Text(entry.displayReason).foregroundStyle(POS.posTextWarning)
                        }
                        DisclosureGroup(String(localized: "权限与来源")) {
                            VStack(alignment: .leading, spacing: 10) {
                                HubFact(String(localized: "版本"), entry.marketVersion)
                                HubFact(String(localized: "权限"), HubLabels.text(entry.package.permissions, HubLabels.permissions))
                                if !entry.isOfficial { HubSourceFacts(item: entry) }
                                if let links = entry.publisher().links { HubPluginLinks(links: links) }
                            }.padding(.top, 10)
                        }
                        if let channel = entry.ratingChannel {
                            DisclosureGroup(String(localized: "社区评价")) {
                                HubCommunitySection(channel: channel) { EmptyView() }.id(channel).padding(.top, POS.posSpace12)
                            }
                        }
                    }
                }
            }.padding(.horizontal, 22).padding(.vertical, 20)
        }.scrollBounceBehavior(.basedOnSize).buttonStyle(.plain).font(.system(size: 15))
    }
}
