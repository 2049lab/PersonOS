import Foundation

@main enum HubRatingsChecks {
    static let hub = "https://github.com/2049lab/personos-hub"
    static let gmail = HubRatingChannel(slug: "gmail", repository: hub, directory: "connectors/gmail")!
    static let community = HubRatingChannel(slug: "gmail", repository: "https://github.com/sample/inbox", directory: "")!

    static func fields(_ url: URL) -> [String: String] {
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        return Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value!) })
    }

    static func checkDraft() {
        let text = "同步 + % & #?\n" + String(repeating: "好", count: 488)
        let draft = gmail.draft(stars: 4, comment: text)!
        let query = fields(draft)
        precondition(draft.absoluteString.hasPrefix(hub + "/issues/new?") && !draft.absoluteString.contains("+"))
        precondition(query == ["title": "[PersonOS Review] gmail · 4/5",
                               "body": "Source: PersonOS\n\n" + text])
        precondition(fields(community.draft(stars: 5, comment: "")!)["body"] == "Source: sample/inbox")
        let search = fields(gmail.allURL)["q"]!
        precondition(gmail.allURL.absoluteString.hasPrefix(hub + "/issues?") &&
                     search.contains("gmail") && search.contains("Source: PersonOS") && !search.contains("2049lab"))
        precondition(gmail.draft(stars: 1, comment: String(repeating: "好", count: 500)) != nil)
        precondition(gmail.draft(stars: 1, comment: String(repeating: "好", count: 501)) == nil)
        precondition(gmail.draft(stars: 1, comment: String(repeating: "👨‍👩‍👧‍👦", count: 500)) == nil)
        precondition(gmail.draft(stars: 0, comment: "") == nil && gmail.draft(stars: 6, comment: "") == nil)
        for value in ["", "a--b", "abc/def", "hi\n", String(repeating: "a", count: 81)] {
            precondition(HubRatingChannel(slug: value, repository: hub, directory: "") == nil)
        }
        for value in [hub + ".git", hub + "?secret", "https://github.com@sample.org/me/repo", hub + "/tree/main"] {
            precondition(HubRatingChannel(slug: "ok", repository: value, directory: "") == nil)
        }
        for value in ["../a", "/path", ".git", "a//b", "a\n"] {
            precondition(HubRatingChannel(slug: "ok", repository: hub, directory: value) == nil)
        }
    }

    typealias Row = [String: Any]

    static func issue(_ n: Int, _ overrides: Row = [:]) -> Row {
        let draft = fields(gmail.draft(stars: 4, comment: "Useful")!)
        let base: Row = [
            "number": n, "html_url": "\(hub)/issues/\(n)", "title": draft["title"]!, "state": "open",
            "body": draft["body"]!, "created_at": "2026-02-14T12:00:00Z", "reactions": ["+1": 0],
            "user": ["type": "User", "id": n, "login": "reviewer-\(n)"] as Row
        ]
        return base.merging(overrides) { _, value in value }
    }

    static func page(_ items: [Row], total: Int? = nil, incomplete: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["items": items, "total_count": total ?? items.count,
                                                   "incomplete_results": incomplete])
    }

    actor Server {
        let replies: [Data]
        let status: Int
        var calls = 0
        init(_ replies: [Data], status: Int = 200) { self.replies = replies; self.status = status }

        func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url!
            let query = fields(url)
            precondition(url.absoluteString.hasPrefix("https://api.github.com/search/issues?"))
            precondition(query["q"]!.contains("repo:2049lab/personos-hub") && !url.absoluteString.contains("gmail"))
            precondition(request.httpMethod == "GET" && request.httpBody == nil && !request.httpShouldHandleCookies)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil && request.timeoutInterval <= 15)
            precondition(query["per_page"] == "100" && query["page"] == String(calls % replies.count + 1))
            let data = replies[calls % replies.count]
            calls += 1
            try await Task.sleep(for: .milliseconds(5))
            return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    static func checkFeed() async throws {
        let rows = [
            issue(1, ["reactions": ["+1": 77], "created_at": "2026-02-12T00:00:00Z"]),
            issue(2, ["reactions": ["+1": 1, "url": "\(hub)/issues/2/reactions"] as Row]),
            issue(3, ["user": ["type": "User", "id": 1, "login": "renamed"] as Row,
                      "body": "Source: PersonOS\r\n\r\nNew"]),
            issue(4, ["state": "closed"]), issue(5, ["pull_request": Row()]),
            issue(6, ["user": ["type": "Bot", "id": 5, "login": "reviewbot"] as Row]),
            issue(7, ["title": "[PersonOS Review] gmail · 6/5"]), issue(8, ["body": "Source: sample/inbox\r\n"]),
            issue(9, ["html_url": "https://example.com/other/issues/9"]), issue(10, ["body": NSNull()]),
            issue(11, ["title": "[PersonOS Review] gmail-followup · 1/5"]),
            issue(12, ["body": "Source: PersonOS\n\n" + String(repeating: "x", count: 501)]),
            issue(13, ["user": NSNull()]), issue(14, ["created_at": "2026-02-15T00:00:00Z"])
        ]
        let server = Server([try page(rows)])
        let feed = HubRatingFeed { try await server.send($0) }
        async let first = feed.ratings(for: gmail, refresh: false)
        async let second = feed.ratings(for: community, refresh: false)
        let (official, others) = try await (first, second)
        precondition(official.map(\.id) == [2, 14, 3] && others.map(\.id) == [8])
        precondition(official[2].author == "renamed" && official[2].comment == "New" && official[0].likes == 1)
        precondition(official[0].stars == 4 && others[0].comment.isEmpty)
        _ = try await feed.ratings(for: gmail, refresh: false)
        let before = await server.calls
        _ = try await feed.ratings(for: gmail, refresh: true)
        let after = await server.calls
        precondition(before == 1 && after == 2)
    }

    static func checkPages() async throws {
        let hundred = (1...100).map { issue($0) }
        for count in [0, 100, 1000] {
            var replies: [Data] = []
            for offset in stride(from: 0, to: max(count, 1), by: 100) {
                let rows = (offset..<(min(count, offset + 100))).map { issue($0 + 1) }
                replies.append(try page(rows, total: count))
            }
            let server = Server(replies)
            let feed = HubRatingFeed { try await server.send($0) }
            let ratings = try await feed.ratings(for: gmail, refresh: false)
            let calls = await server.calls
            precondition(ratings.count == count && calls == replies.count)
        }
        let first = try page(hundred, total: 101)
        let server = Server([first, try page([issue(101)], total: 101)])
        let feed = HubRatingFeed { try await server.send($0) }
        let ratings = try await feed.ratings(for: gmail, refresh: false)
        precondition(ratings.count == 101)
        for broken in try [Server([page([], incomplete: true)]), Server([page([])], status: 403),
                           Server([page([])], status: 429), Server([page([issue(1)], total: 2)]),
                           Server([page(hundred, total: 1001)]), Server([first, page([issue(1)], total: 101)]),
                           Server([first, page([issue(101)], total: 102)]), Server([Data()])] {
            let feed = HubRatingFeed { try await broken.send($0) }
            do {
                _ = try await feed.ratings(for: gmail, refresh: false)
                preconditionFailure("An incomplete or failed response must not become a score")
            } catch {}
        }
    }

    static func main() async throws {
        checkDraft()
        try await checkFeed()
        try await checkPages()
        print("PASS Hub review drafts, identity, ranking, anonymous shared reads and pagination")
    }
}
