import Foundation

struct HubRating: Identifiable, Sendable {
    let id: Int
    let author: String
    let stars: Int
    let comment: String
    let date: Date
    let likes: Int
    let url: URL
}

/// Reviews follow the publisher's repository and directory across releases. The host
/// only creates a channel for a known publisher in the default market.
struct HubRatingChannel: Hashable, Sendable {
    fileprivate static let hub = "2049lab/personos-hub"
    fileprivate static let issues = URL(string: "https://github.com/\(hub)/issues")!
    private let slug: String
    private let source: String

    init?(slug: String, repository: String, directory: String) {
        // Keep the origin grammar in sync with validate_origin in Hub/scripts/catalog.py.
        let parts = repository.split(separator: "/")
        guard slug.utf8.count <= 80, slug.range(of: #"\A[a-z][a-z0-9]*(-[a-z0-9]+)*\z"#, options: .regularExpression) != nil,
              repository.utf8.count <= 160, parts.count == 4, parts[2].count <= 39,
              repository.range(of: #"\Ahttps://github[.]com/[a-zA-Z0-9]+(-[a-zA-Z0-9]+)*/[a-zA-Z0-9._-]{1,100}\z"#,
                               options: .regularExpression) != nil,
              parts[3] != ".", parts[3] != "..", !parts[3].lowercased().hasSuffix(".git"),
              directory.utf8.count <= 255,
              directory.isEmpty || directory.components(separatedBy: "/").allSatisfy({
                  $0.range(of: #"\A[A-Za-z0-9._-]+\z"#, options: .regularExpression) != nil &&
                  ![".", "..", ".git"].contains($0.lowercased())
              }) else { return nil }
        self.slug = slug
        source = parts.suffix(2).joined(separator: "/").lowercased() + (directory.isEmpty ? "" : "/" + directory)
    }

    var bookmarkKey: String { slug + ":" + source }

    fileprivate func title(_ stars: Int) -> String { "[PersonOS Review] \(slug) · \(stars)/5" }
    fileprivate var sourceLine: String {
        source == "\(Self.hub)/connectors/\(slug)" ? "Source: PersonOS" : "Source: " + source
    }

    /// Opening this URL only pre-fills the GitHub form. The person publishes in the browser.
    func draft(stars: Int, comment: String) -> URL? {
        // Keep the complete, percent-encoded URL below 8 KiB, including multiscalar emoji.
        let byteLimit = 7900
        guard (1...5).contains(stars), comment.utf8.count <= byteLimit, comment.count <= 500 else { return nil }
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = URLComponents(url: Self.issues.appending(path: "new"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "title", value: title(stars)),
            URLQueryItem(name: "body", value: sourceLine + (text.isEmpty ? "" : "\n\n" + text))
        ]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url, url.absoluteString.utf8.count <= byteLimit else { return nil }
        return url
    }

    var allURL: URL {
        let query = #"is:issue is:open "PersonOS Review" "\#(slug)""#
        let scoped = query + #" "\#(sourceLine)" in:title,body"#
        return Self.issues.appending(queryItems: [
            URLQueryItem(name: "q", value: scoped.count <= 256 ? scoped : query + " in:title")
        ])
    }
}

/// One anonymous query for the whole Hub. Switching plugins neither exposes the
/// selection to GitHub nor multiplies requests against the shared search limit.
actor HubRatingFeed {
    static let shared = HubRatingFeed()
    typealias Exchange = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let send: Exchange
    private var cached: (until: ContinuousClock.Instant, issues: [Issue])?
    private var pending: Task<[Issue], Error>?

    init(send: @escaping Exchange = { try await HubRatingFeed.exchange($0) }) { self.send = send }

    func ratings(for channel: HubRatingChannel, refresh: Bool) async throws -> [HubRating] {
        let issues = try await snapshot(refresh: refresh)
        try Task.checkCancellation()
        var latest: [Int: HubRating] = [:]
        for issue in issues {
            guard let user = issue.user, let rating = issue.rating(for: channel) else { continue }
            if let prior = latest[user.id], (prior.date, prior.id) > (rating.date, rating.id) { continue }
            latest[user.id] = rating
        }
        return latest.values.sorted { ($0.likes, $0.date, $0.id) > ($1.likes, $1.date, $1.id) }
    }

    private func snapshot(refresh: Bool) async throws -> [Issue] {
        if let pending { return try await pending.value }
        if !refresh, let cached, cached.until > .now { return cached.issues }
        cached = nil
        let task = Task { [send] in try await Self.read(send) }
        pending = task
        defer { pending = nil }
        let issues = try await task.value
        cached = (.now + .seconds(120), issues)
        return issues
    }

    private struct Page: Decodable {
        let total_count: Int
        let incomplete_results: Bool
        let items: [Issue]
    }

    private struct Issue: Decodable, Sendable {
        struct User: Decodable, Sendable {
            let id: Int
            let login, type: String
        }
        struct Reactions: Decodable, Sendable {
            let likes: Int
            enum CodingKeys: String, CodingKey { case likes = "+1" }
        }
        struct PullRequest: Decodable, Sendable {}

        let number: Int
        let title, state, html_url: String
        let created_at: Date
        let body: String?
        let user: User?
        let reactions: Reactions?
        let pull_request: PullRequest?

        func rating(for channel: HubRatingChannel) -> HubRating? {
            guard number > 0, state == "open", pull_request == nil,
                  let user, user.type == "User", user.id > 0, !user.login.isEmpty, !user.login.hasSuffix("[bot]"),
                  let stars = (1...5).first(where: { title == channel.title($0) }),
                  let body, body.utf8.count <= 8192 else { return nil }
            let url = HubRatingChannel.issues.appending(path: String(number))
            let text = body.replacingOccurrences(of: "\r\n", with: "\n")
            let header = channel.sourceLine
            guard html_url == url.absoluteString,
                  text == header || text == header + "\n" || text.hasPrefix(header + "\n\n") else { return nil }
            let comment = text.dropFirst(header.count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard comment.count <= 500 else { return nil }
            return HubRating(id: number, author: user.login, stars: stars, comment: comment,
                             date: created_at, likes: max(0, reactions?.likes ?? 0), url: url)
        }
    }

    /// An incomplete page, changing result count, or a repeated issue across pages
    /// would bias the average. GitHub Search exposes at most 1,000 results.
    private static func read(_ send: Exchange) async throws -> [Issue] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var issues: [Issue] = []
        var expected: Int?
        let deadline = Date().addingTimeInterval(12)
        let query = #"repo:\#(HubRatingChannel.hub) is:issue is:open in:title "PersonOS Review""#
        for page in 1...10 {
            let url = URL(string: "https://api.github.com/search/issues")!.appending(queryItems: [
                URLQueryItem(name: "q", value: query), URLQueryItem(name: "sort", value: "created"),
                URLQueryItem(name: "order", value: "asc"), URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: String(page))
            ])
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw URLError(.timedOut) }
            var request = URLRequest(url: url, timeoutInterval: min(remaining, 8))
            request.httpShouldHandleCookies = false
            request.setValue("PersonOS", forHTTPHeaderField: "User-Agent")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
            let (data, reply) = try await send(request)
            guard let http = reply as? HTTPURLResponse, http.statusCode == 200, http.url == url,
                  data.count <= 2 * 1024 * 1024 else { throw URLError(.badServerResponse) }
            let result = try decoder.decode(Page.self, from: data)
            guard !result.incomplete_results, (0...1000).contains(result.total_count),
                  expected == nil || expected == result.total_count,
                  result.items.count == min(100, result.total_count - issues.count) else {
                throw URLError(.cannotParseResponse)
            }
            expected = result.total_count
            issues += result.items
            if issues.count == result.total_count {
                guard Set(issues.map(\.number)).count == issues.count else { throw URLError(.cannotParseResponse) }
                return issues
            }
        }
        throw URLError(.cannotParseResponse)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func exchange(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = request.timeoutInterval
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }
}
