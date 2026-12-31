import Foundation

/// A grant pins the GitHub account and repository node IDs. Resolve names again
/// before each search so renames work and a replacement repository cannot inherit it.
struct ConnectedGitHub: ConnectedReader {
    typealias Run = @Sendable (Data) async throws -> Data
    private let run: Run

    init(run: @escaping Run = { try await ConnectedGitHubCLI.request($0) }) { self.run = run }
    static var isAvailable: Bool { ConnectedGitHubCLI.executable != nil }

    /// This is a local availability hint. Only an explicit connection can verify
    /// the active user, network access, and a still-valid GitHub session.
    @concurrent static func hasLogin() async -> Bool {
        guard !Task.isCancelled, isAvailable else { return false }
        return ConnectedGitHubCLI.loginStored()
    }

    static let unavailable = ConnectedFailure(String(localized: "暂时无法读取 GitHub，请检查网络和本机 GitHub 登录状态。"))
    static let denied = ConnectedFailure(String(localized: "无法访问所选 GitHub 仓库，请检查访问权限或重新选择仓库。"))
    static let changed = ConnectedFailure(String(localized: "本机 GitHub 账号已切换，请切回原账号或重新连接。"))

    private struct Request: Encodable {
        let query: String
        var variables: Variables
    }
    private struct Variables: Encodable {
        var after: String?
        var ids: [String]?
        var limit: Int?
        var issues, involved, reviewed, requested: String?
    }
    private struct Response: Decodable {
        let data: Payload?
        let errors: [Problem]?
        struct Problem: Decodable { let type: String? }
    }
    private struct Payload: Decodable {
        let viewer: Viewer
        let nodes: [Repository?]?
        let issues, involved, reviewed, requested: Hits?
    }
    private struct Viewer: Decodable {
        let id: String
        let login: String?
        let repositories: Page?
    }
    private struct Page: Decodable {
        let nodes: [Repository]
        let pageInfo: Info
        struct Info: Decodable { let hasNextPage: Bool; let endCursor: String? }
    }
    private struct Repository: Decodable {
        let id, nameWithOwner: String
        var valid: Bool {
            // GitHub's search string is itself a query language. No operators in names.
            validID(id) && nameWithOwner.wholeMatch(of: #/[a-zA-Z0-9_-]{1,100}\/[a-zA-Z0-9._-]{1,100}/#) != nil
                && !nameWithOwner.hasSuffix("/.") && !nameWithOwner.hasSuffix("/..")
        }
    }
    private struct Hits: Decodable { let nodes: [Item] }
    private struct Item: Decodable {
        struct Parent: Decodable { let id: String }
        let id, title, updatedAt: String
        let number: Int
        let state, prState: String?
        let repository: Parent
    }

    private static func validID(_ value: String) -> Bool {
        value.wholeMatch(of: #/[A-Za-z0-9_+\/=-]{1,160}/#) != nil
    }

    private func query(_ text: String, _ variables: Variables, account: String?) async throws -> Payload {
        try Task.checkCancellation()
        let bytes = try await run(JSONEncoder().encode(Request(query: text, variables: variables)))
        try Task.checkCancellation()
        guard let reply = try? JSONDecoder().decode(Response.self, from: bytes) else { throw Self.unavailable }
        if let account, let viewer = reply.data?.viewer.id, viewer != account { throw Self.changed }
        if let errors = reply.errors, !errors.isEmpty {
            if errors.contains(where: { $0.type == "FORBIDDEN" || $0.type == "NOT_FOUND" }) { throw Self.denied }
            throw Self.unavailable
        }
        guard let payload = reply.data, Self.validID(payload.viewer.id) else { throw Self.unavailable }
        return payload
    }

    func choices() async throws -> [ConnectedChoice] {
        let listing = """
            query Repositories($after: String) {
              viewer { id login
                repositories(first: 100, after: $after, orderBy: {field: PUSHED_AT, direction: DESC}) {
                  nodes { id nameWithOwner }
                  pageInfo { hasNextPage endCursor }
                }
              }
            }
            """
        var after: String?, account: String?, group = ""
        var seen = Set<String>(), choices = [Repository]()
        for _ in 0..<10 {
            let viewer = try await query(listing, Variables(after: after), account: account).viewer
            guard let page = viewer.repositories, page.nodes.count <= 100, let login = viewer.login,
                  login.wholeMatch(of: #/[A-Za-z0-9_-]{1,100}/#) != nil else { throw Self.unavailable }
            account = viewer.id
            group = "@\(login)"
            for repo in page.nodes {
                guard repo.valid else { throw Self.unavailable }
                if seen.insert(repo.id).inserted { choices.append(repo) }
            }
            if !page.pageInfo.hasNextPage { break }
            guard let next = page.pageInfo.endCursor, !next.isEmpty, next.utf8.count <= 1024, next != after
            else { throw Self.unavailable }
            after = next
            group += String(localized: " · 仅显示最近有推送的 1,000 个仓库")
        }
        guard let account, !choices.isEmpty else {
            throw ConnectedFailure(String(localized: "当前 GitHub 账号没有可选仓库，请检查仓库访问权限。"))
        }
        return choices.map { ConnectedChoice(id: "\(account):\($0.id)", name: $0.nameWithOwner, group: group) }
    }

    private static let resolve = """
        query Selected($ids: [ID!]!) {
          viewer { id }
          nodes(ids: $ids) { ... on Repository { id nameWithOwner } }
        }
        """
    private static let activity = """
        query Activity($limit: Int!, $issues: String!, $involved: String!, $reviewed: String!, $requested: String!) {
          viewer { id }
          issues: search(type: ISSUE_ADVANCED, query: $issues, first: $limit) { nodes { ...Entry } }
          involved: search(type: ISSUE_ADVANCED, query: $involved, first: $limit) { nodes { ...Entry } }
          reviewed: search(type: ISSUE_ADVANCED, query: $reviewed, first: $limit) { nodes { ...Entry } }
          requested: search(type: ISSUE_ADVANCED, query: $requested, first: $limit) { nodes { ...Entry } }
        }
        fragment Entry on SearchResultItem {
          ... on Issue { id number title state updatedAt repository { id } }
          ... on PullRequest { id number title prState: state updatedAt repository { id } }
        }
        """

    func read(_ selection: ConnectedSelection, mode: ConnectedMode, cursor: String?) async throws -> ConnectedBatch {
        guard selection.options.isEmpty, (1...8).contains(selection.ids.count) else { throw Self.denied }
        let grants = selection.ids.sorted().map { $0.components(separatedBy: ":") }
        guard let account = grants.first?.first, Self.validID(account),
              grants.allSatisfy({ $0.count == 2 && $0[0] == account && Self.validID($0[1]) }) else { throw Self.denied }
        let ids = grants.map { $0[1] }
        let result = try await query(Self.resolve, Variables(ids: ids), account: account)
        guard let nodes = result.nodes, nodes.count == ids.count else { throw Self.denied }
        var repos = [Repository]()
        for (id, repo) in zip(ids, nodes) {
            guard let repo, repo.valid, repo.id == id else { throw Self.denied }
            repos.append(repo)
        }
        // The host upserts by ID. Re-read the latest window to pick up status changes
        // and delayed indexing instead of treating updatedAt as a lossless cursor.
        let limit = mode == .preview ? 3 : 100
        var records = [ConnectedRecord]()
        while !repos.isEmpty {
            // Bound both Boolean operators and the length of each GitHub search.
            var group = [repos.removeFirst()]
            while let next = repos.first, group.count < 6,
                  group.reduce(0, { $0 + $1.nameWithOwner.utf8.count + 9 }) + next.nameWithOwner.utf8.count < 190 {
                group.append(repos.removeFirst())
            }
            records += try await search(group, account: account, limit: limit)
        }
        records.sort {
            let lhs = $0.date ?? .distantPast, rhs = $1.date ?? .distantPast
            return lhs == rhs ? $0.id > $1.id : lhs > rhs
        }
        return ConnectedBatch(records: Array(records.prefix(limit)))
    }

    private func search(_ repos: [Repository], account: String, limit: Int) async throws -> [ConnectedRecord] {
        let scope = "(" + repos.map { "repo:" + $0.nameWithOwner }.joined(separator: " OR ") + ")"
        // GitHub App user tokens require separate searches for issues and PRs.
        let filters = Variables(limit: limit, issues: "\(scope) is:issue involves:@me sort:updated-desc",
                                involved: "\(scope) is:pr involves:@me sort:updated-desc",
                                reviewed: "\(scope) is:pr reviewed-by:@me sort:updated-desc",
                                requested: "\(scope) is:pr is:open user-review-requested:@me sort:updated-desc")
        let data = try await query(Self.activity, filters, account: account)
        guard let issues = data.issues, let involved = data.involved, let reviewed = data.reviewed, let requested = data.requested,
              [issues, involved, reviewed, requested].allSatisfy({ $0.nodes.count <= limit }) else { throw Self.unavailable }
        var found = [String: ConnectedRecord]()
        for (hits, isPR, role) in [(issues, false, ""), (involved, true, ""), (reviewed, true, String(localized: "我已评审")),
                                   (requested, true, String(localized: "待我评审"))] {
            for item in hits.nodes {
                guard let repo = repos.first(where: { $0.id == item.repository.id }) else { throw Self.denied }
                let title = item.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard Self.validID(item.id), item.number > 0, !title.isEmpty,
                      let date = try? Date(item.updatedAt, strategy: .iso8601) else { throw Self.unavailable }
                let pr = item.prState != nil
                let status: String
                switch (item.state, item.prState) {
                case ("OPEN", nil), (nil, "OPEN"): status = String(localized: "进行中")
                case ("CLOSED", nil), (nil, "CLOSED"): status = String(localized: "已关闭")
                case (nil, "MERGED"): status = String(localized: "已合并")
                default: throw Self.unavailable
                }
                guard isPR == pr else { throw Self.unavailable }
                let key = "\(account):\(item.id)"
                let info = ["\(repo.nameWithOwner)#\(item.number)", pr ? "PR" : "Issue", status, role]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                let url = "https://github.com/\(repo.nameWithOwner)/\(pr ? "pull" : "issues")/\(item.number)"
                found[key] = ConnectedRecord(id: key, title: title, text: "\(title)\n\(info)", date: date, url: url)
            }
        }
        return Array(found.values)
    }
}
