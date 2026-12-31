import SwiftUI

/// The default market may distribute a release maintained in an independent repository.
struct HubPublication: Decodable, Hashable, Sendable {
    let publisher, repository, directory, revision, version, digest: String
}

struct HubPublisherLinks {
    let code, history, feedback: URL

    static let hub = URL(string: "https://github.com/2049lab/personos-hub")!

    static func official(_ id: String) -> Self {
        return Self(code: hub.appending(path: "tree/main/connectors/\(id)"),
                    history: hub.appending(path: "commits/main/connectors/\(id)"),
                    feedback: hub.appending(path: "issues/new").appending(queryItems: [
                        URLQueryItem(name: "template", value: "problem.yml")
                    ]))
    }

    static func community(_ release: HubPublication) -> Self? {
        // Keep links on GitHub even if an old cached entry predates origin checks.
        guard let repo = URL(string: release.repository), repo.scheme == "https", repo.host == "github.com",
              repo.user == nil, repo.password == nil, repo.port == nil, repo.query == nil, repo.fragment == nil,
              repo.pathComponents.count == 3, repo.pathComponents[1] == release.publisher else { return nil }
        var code = repo.appending(path: "tree/\(release.revision)")
        if !release.directory.isEmpty { code.append(path: release.directory) }
        return Self(code: code,
                    history: repo.appending(path: "releases"), feedback: repo.appending(path: "issues"))
    }
}

extension HubEntry {
    /// The default market also indexes community releases. Neither the package
    /// name nor a publisher-supplied identifier can grant this badge.
    private var isHubRelease: Bool {
        source.isDefault && source.address == HubPublisherLinks.hub.absoluteString && !isLocal &&
            !managementOnly && publisherUnknown == false && publicationIssue == nil &&
            listing == nil && installedListing == nil
    }

    // WeFlow predates author metadata. Older copies should never inherit the team badge.
    var isPersonalContribution: Bool {
        isHubRelease && (contributor != nil || package.id == "weflow")
    }

    var isOfficial: Bool { isHubRelease && !isPersonalContribution }

    /// Source identity comes from the host. A local copy cannot claim an upstream publisher.
    func publisher(useInstalled: Bool = false) -> (label: String, links: HubPublisherLinks?) {
        if isLocal { return (String(localized: "本地安装"), nil) }
        guard source.isDefault else { return (String(localized: "外部市场 · \(source.marketTitle)"), nil) }
        if isPersonalContribution {
            return (contributor.map { "@" + $0 } ?? String(localized: "个人贡献"), .official(package.id))
        }
        if isOfficial { return (String(localized: "官方"), .official(package.id)) }
        guard source.address == HubPublisherLinks.hub.absoluteString, publisherUnknown == false,
              let release = useInstalled ? installedListing ?? listing : listing,
              let links = HubPublisherLinks.community(release) else {
            return (String(localized: "来源待确认"), nil)
        }
        return ("@" + release.publisher, links)
    }

    var addedPermissions: [String] {
        guard isUpdate, let installedPermissions else { return [] }
        return package.permissions.filter { !installedPermissions.contains($0) }
    }

    var collectionScopeChanged: Bool {
        guard isUpdate, let installedDisclosure, let disclosure else { return false }
        return installedDisclosure.reads != disclosure.reads || installedDisclosure.saves != disclosure.saves
    }

    /// Bookmarks follow one publisher's package across releases. A local copy or a
    /// different upstream must never inherit the saved state of a matching ID.
    var bookmarkKey: String? {
        guard source.isDefault, !isLocal, !managementOnly, publicationIssue == nil, publisher().links != nil else { return nil }
        let repository = listing?.repository ?? HubPublisherLinks.hub.absoluteString
        let ownerAndRepo = repository.split(separator: "/").suffix(2).joined(separator: "/").lowercased()
        let directory = listing?.directory ?? "connectors/\(package.id)"
        return "\(package.id):\(ownerAndRepo)" + (directory.isEmpty ? "" : "/" + directory)
    }
}

struct HubBookmarkButton: View {
    let key: String
    @ObservedObject private var hub = HubStore.shared

    var body: some View {
        let saved = hub.isBookmarked(key)
        POSIconButton(symbol: saved ? "bookmark.fill" : "bookmark",
                      label: saved ? String(localized: "取消收藏") : String(localized: "收藏到这台 Mac")) {
            hub.toggleBookmark(key)
        }
    }
}

struct HubOfficialTag: View {
    var body: some View {
        let byline = String(localized: "由 PersonOS 团队发布")
        Text(String(localized: "官方")).font(.posMeta.weight(.medium))
            .foregroundStyle(POS.posTextAccent)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(POS.posSurfaceWash, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize().help(byline).accessibilityLabel(byline)
    }
}

struct HubContributorTag: View {
    var body: some View {
        Text(String(localized: "个人贡献")).font(.posMeta.weight(.medium))
            .foregroundStyle(Color.hint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.soft, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize().help(String(localized: "由个人维护，PersonOS Hub 收录"))
    }
}

struct HubCodeLink: View {
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 4) {
                Text(String(localized: "查看源码"))
                Image(systemName: "arrow.up.right").font(.caption).accessibilityHidden(true)
            }
        }.font(.posControl).foregroundStyle(Color.iris).fixedSize()
    }
}

/// Official plugins show their badge by the name. Keep third-party authors
/// and local install paths visible before a user decides to install.
struct HubSourceFacts: View {
    let item: HubEntry
    var localURL: URL?
    var installed = false

    var body: some View {
        let publisher = item.publisher(useInstalled: installed)
        VStack(alignment: .leading, spacing: 10) {
            if installed {
                HubFact(String(localized: "版本"), item.installedVersion ?? item.package.version)
            }
            if publisher.links != nil {
                if !item.isOfficial {
                    HubFact(item.isPersonalContribution ? String(localized: "贡献者") : String(localized: "发布者"),
                            publisher.label)
                }
                if installed, let links = publisher.links {
                    HStack(spacing: POS.posSpace12) {
                        if item.isOfficial { HubOfficialTag() }
                        else if item.isPersonalContribution { HubContributorTag() }
                        HubCodeLink(url: links.code)
                    }
                }
            } else {
                HubFact(String(localized: "来源"), publisher.label)
                let origin = localURL?.path ?? item.source.address
                if !origin.isEmpty && !item.source.isDefault { HubFact(String(localized: "安装来源"), origin) }
            }
            if installed, let permissions = item.installedPermissions ?? (item.updateAvailable ? nil : item.package.permissions) {
                HubFact(String(localized: "权限"), HubLabels.text(permissions, HubLabels.permissions))
            }
        }
    }
}

struct HubFact<Value: View>: View {
    let title: String
    let value: Value

    init(_ title: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
    }

    init(_ title: String, _ text: String) where Value == Text {
        self.init(title) { Text(verbatim: text) }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
            Text(title).foregroundStyle(Color.hint).fixedSize()
                .frame(width: HubLabels.chinese ? 60 : 119, alignment: .leading)
            value.lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
