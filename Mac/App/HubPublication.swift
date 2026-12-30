import SwiftUI

/// The default market may distribute a release maintained in an independent repository.
struct HubPublication: Decodable, Hashable, Sendable {
    let publisher, repository, directory, revision, version, digest: String
}

struct HubPublisherLinks {
    let code, history, feedback: URL

    static func official(_ id: String) -> Self {
        let hub = URL(string: "https://github.com/2049lab/personos-hub")!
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
    /// Source identity comes from the host. A local copy cannot claim an upstream publisher.
    func publisher(useInstalled: Bool = false) -> (label: String, links: HubPublisherLinks?) {
        if isLocal { return (String(localized: "本地安装"), nil) }
        guard source.isDefault else { return (String(localized: "外部市场 · \(source.marketTitle)"), nil) }
        guard publisherUnknown != true else { return (String(localized: "来源待确认"), nil) }
        if let release = useInstalled ? installedListing ?? listing : listing {
            return (String(localized: "社区 · @\(release.publisher)"), .community(release))
        }
        return (String(localized: "PersonOS 官方维护"), .official(package.id))
    }

    var addedPermissions: [String] {
        guard isUpdate, let installedPermissions else { return [] }
        return package.permissions.filter { !installedPermissions.contains($0) }
    }

    var collectionScopeChanged: Bool {
        guard isUpdate, let installedDisclosure, let disclosure else { return false }
        return installedDisclosure.reads != disclosure.reads || installedDisclosure.saves != disclosure.saves
    }
}

/// Keep the publisher and upstream links in the detail and confirmation views, off the list rows.
struct HubPublisherView: View {
    let item: HubEntry
    var useInstalled = false

    var body: some View {
        let publisher = item.publisher(useInstalled: useInstalled)
        let byline = Text(verbatim: publisher.label).foregroundStyle(Color.hint).textSelection(.enabled)
        Group {
            if let links = publisher.links {
                let actions = HStack(spacing: 14) {
                    Link(String(localized: "源码"), destination: links.code).help(links.code.absoluteString)
                    Link(String(localized: "版本历史"), destination: links.history).help(links.history.absoluteString)
                    Link(String(localized: "反馈"), destination: links.feedback).help(links.feedback.absoluteString)
                }.foregroundStyle(Color.iris).fixedSize()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { byline.fixedSize(); actions }
                    VStack(alignment: .leading, spacing: 6) { byline; actions }
                }
            } else {
                byline.lineLimit(2).truncationMode(.middle)
            }
        }
        .font(.system(size: 15))
    }
}
