import Foundation

/// A stand-in for the OAuth module. Deliberately link this check without Keychain or browser code.
actor ConnectedGoogleAuth {
    static let shared = ConnectedGoogleAuth()
    struct Grant: Sendable {
        let accountID, email, accessToken: String
        let pickedFileIDs: [String]
    }
    private var grant = Grant(accountID: "A", email: "account@example.invalid", accessToken: "test", pickedFileIDs: [])
    func configure(_ account: String = "A", files: [String] = []) {
        grant = Grant(accountID: account, email: "account@example.invalid", accessToken: "test", pickedFileIDs: files)
    }
    func authorize(_ source: ConnectedSource) async throws -> Grant { grant }
    func access(_ source: ConnectedSource, forceRefresh: Bool = false) async throws -> Grant { grant }
    func disconnect(_ source: ConnectedSource) async throws {}
}

private final class Fixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var queue = [String]()
    nonisolated(unsafe) private static var urls = [URL]()

    static func install(_ bodies: String...) {
        lock.withLock {
            precondition(queue.isEmpty)
            queue = bodies
            urls.removeAll()
        }
    }

    static var requests: [URL] { lock.withLock { urls } }

    static func reader(_ source: ConnectedSource) -> ConnectedGoogleAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        return ConnectedGoogleAPI(source: source, configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.scheme == "https" && url.host!.hasSuffix(".googleapis.com"))
        precondition(request.httpMethod == "GET" && request.httpBody == nil)
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        let body = Self.lock.withLock {
            Self.urls.append(url)
            precondition(!Self.queue.isEmpty, "Unexpected request \(url.path)")
            return Self.queue.removeFirst()
        }
        let response = HTTPURLResponse(url: url, statusCode: Int(body) ?? 200, httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(body.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

private extension URL {
    func values(_ key: String) -> [String] {
        URLComponents(url: self, resolvingAgainstBaseURL: false)!.queryItems!.filter { $0.name == key }.compactMap(\.value)
    }
}

@main enum ConnectedGoogleAPICheck {
    static func main() async throws {
        try await calendar()
        try await contacts()
        try await tasks()
        try await mail()
        try await drive()
        Fixture.install()
        print("PASS  Google name selection, scope isolation, pagination, incremental checkpoints and bounded exports")
    }

    static func reject(_ work: () async throws -> Void) async throws {
        do {
            try await work()
            fatalError("Unexpected success")
        } catch let error as ConnectedFailure {
            precondition(!error.message.contains("example.invalid") && !error.message.contains("Bearer"))
        }
    }

    static func calendar() async throws {
        let api = Fixture.reader(.calendar)
        Fixture.install(#"{"items":[{"id":"a+b@example.invalid","summaryOverride":"Team","primary":true}],"nextPageToken":"ab+c"}"#,
                        #"{"items":[{"id":"c","summary":"Personal"}]}"#)
        let rows = try await api.choices()
        precondition(rows.map(\.name) == ["Team", "Personal"] && Fixture.requests[1].values("pageToken") == ["ab+c"])
        precondition(Fixture.requests[1].absoluteString.contains("ab%2Bc"))
        let grant = ConnectedSelection(ids: [rows[0].id])
        let day = #"{"items":[{"id":"day","summary":"All day","start":{"date":"2026-01-01"},"end":{"date":"2026-01-02"}}],"nextPageToken":"page"}"#
        let event = #"{"items":[{"id":"event","summary":"Meeting","start":{"dateTime":"2026-01-01T00:10:00+08:00"},"end":{"dateTime":"2026-01-01T00:30:00+08:00"}},{"id":"gone","status":"cancelled"}]}"#
        Fixture.install(day, event)
        let first = try await api.read(grant, mode: .manual, cursor: nil)
        precondition(first.records.count == 2 && !first.records[0].text.contains("2026-01-02"))
        precondition(!first.cursor!.contains("Meeting") && !first.cursor!.contains("@"))
        precondition(Fixture.requests.allSatisfy { $0.path.hasSuffix("/a+b@example.invalid/events")
            && !$0.values("timeMin").isEmpty && !$0.values("timeMax").isEmpty })
        Fixture.install(day, event.replacingOccurrences(of: "Meeting", with: "Changed"))
        let next = try await api.read(grant, mode: .background, cursor: first.cursor)
        precondition(next.records.count == 1 && next.records[0].id == first.records[1].id)
        await ConnectedGoogleAuth.shared.configure("B")
        Fixture.install()
        try await reject { _ = try await api.read(grant, mode: .background, cursor: next.cursor) }
        await ConnectedGoogleAuth.shared.configure()
        Fixture.install(day, day)
        try await reject { _ = try await api.read(grant, mode: .manual, cursor: nil) }
        Fixture.install("403")
        try await reject { _ = try await api.choices() }
        Fixture.install("401", event)
        let retried = try await api.read(grant, mode: .manual, cursor: nil)
        precondition(retried.records.count == 1 && Fixture.requests.count == 2)
        Fixture.install()
        try await reject { _ = try await api.read(grant, mode: .background, cursor: "partial") }
    }

    static func contacts() async throws {
        let api = Fixture.reader(.people)
        Fixture.install(#"{"connections":[{"resourceName":"people/1","names":[{"displayName":"Ada"}]},{"resourceName":"people/hiddenID","names":[{"displayName":"Ada"}]}]}"#)
        let rows = try await api.choices()
        precondition(Fixture.requests[0].values("personFields") == ["names,organizations"])
        precondition(rows[0].detail != rows[1].detail && !rows[1].detail.contains("hiddenID"))
        let info = #"{"responses":[{"requestedResourceName":"people/1","person":{"resourceName":"people/1","names":[{"displayName":"Ada"}],"organizations":[{"name":"Team"}],"emailAddresses":[{"value":"other"},{"value":"main","metadata":{"primary":true}}],"phoneNumbers":[{"value":"123"}]}}]}"#
        Fixture.install(info)
        var selection = ConnectedSelection(ids: [rows[0].id])
        let sample = try await api.read(selection, mode: .preview, cursor: nil)
        precondition(sample.cursor == nil && sample.records[0].text == "Team")
        precondition(Fixture.requests[0].values("resourceNames") == ["people/1"])
        precondition(Fixture.requests[0].values("personFields") == ["names,organizations"])
        selection.options = ["email", "phone"]
        Fixture.install(info, info)
        let first = try await api.read(selection, mode: .manual, cursor: nil)
        let next = try await api.read(selection, mode: .background, cursor: first.cursor)
        precondition(first.records[0].text == "Team\nmain\n123" && next.records.isEmpty)
        Fixture.install(info.replacingOccurrences(of: "people/1", with: "people/2"))
        try await reject { _ = try await api.read(selection, mode: .background, cursor: nil) }
    }

    static func tasks() async throws {
        let api = Fixture.reader(.tasks)
        Fixture.install(#"{"items":[{"id":"list","title":"Work"}]}"#)
        let rows = try await api.choices()
        let grant = ConnectedSelection(ids: [rows[0].id])
        let item = #"{"items":[{"id":"t","title":"Review","notes":"Draft","status":"needsAction","updated":"2026-01-02T00:00:00.123Z","due":"2026-01-31T00:00:00Z"}]}"#
        Fixture.install(item, item)
        let first = try await api.read(grant, mode: .manual, cursor: nil)
        precondition(first.records.count == 1 && first.records[0].text.contains("2026-01-31"))
        precondition(Fixture.requests[0].values("showCompleted") == ["false"])
        precondition(!Fixture.requests[1].values("completedMin").isEmpty)
        Fixture.install(item)
        let next = try await api.read(grant, mode: .background, cursor: first.cursor)
        precondition(next.records.isEmpty && Fixture.requests[0].values("updatedMin") == ["2026-01-01T23:59:59Z"])
    }

    static func mail() async throws {
        let api = Fixture.reader(.gmail)
        let choices = try await api.choices()
        let selection = ConnectedSelection(ids: [choices[0].id])
        let list = #"{"messages":[{"id":"m"},{"id":"m"}]}"#
        let header = #"{"id":"m","internalDate":"1700000000000","labelIds":["INBOX"],"payload":{"headers":[{"name":"Subject","value":"Review"},{"name":"From","value":"fixture"}]}}"#
        Fixture.install(#"{"historyId":"10"}"#, list, header)
        let first = try await api.read(selection, mode: .manual, cursor: nil)
        precondition(first.records.count == 1 && first.records[0].text == "Review" && first.records[0].url.contains("mail.google.com"))
        precondition(Fixture.requests[1].values("q").isEmpty && Fixture.requests[1].values("labelIds") == ["INBOX"])
        precondition(Fixture.requests[2].values("format") == ["metadata"] && Fixture.requests[2].values("metadataHeaders") == ["Subject"])
        Fixture.install(#"{"historyId":"14","history":[{"id":"11","messagesAdded":[{"message":{"id":"m"}}]}],"nextPageToken":"p"}"#,
                        #"{"historyId":"14","history":[{"id":"14","labelsAdded":[{"message":{"id":"m"},"labelIds":["INBOX"]}]}]}"#, header)
        let next = try await api.read(selection, mode: .background, cursor: first.cursor)
        precondition(next.records.isEmpty && Fixture.requests[0].values("startHistoryId") == ["10"])
        Fixture.install("404", #"{"historyId":"20"}"#, #"{"messages":[]}"#)
        let expired = try await api.read(selection, mode: .background, cursor: next.cursor)
        precondition(expired.notice != nil && Fixture.requests[0].values("startHistoryId") == ["14"])
        Fixture.install(list, header)
        let from = ConnectedSelection(ids: selection.ids, options: ["sender"])
        let preview = try await api.read(from, mode: .preview, cursor: nil)
        precondition(preview.records[0].text == "fixture" && preview.cursor == nil)
        precondition(Fixture.requests[1].values("metadataHeaders") == ["Subject", "From"])
        Fixture.install(#"{"historyId":"21","history":[{"id":"21","messagesAdded":[{"message":{"id":"m"}}]}]}"#, "503")
        try await reject { _ = try await api.read(selection, mode: .background, cursor: expired.cursor) }
    }

    static func drive() async throws {
        let api = Fixture.reader(.drive)
        await ConnectedGoogleAuth.shared.configure(files: ["a", "b", "c"])
        func info(_ id: String, _ kind: String) -> String {
            #"{"id":"\#(id)","name":"File","version":"1","modifiedTime":"2026-02-01T00:00:00Z","mimeType":"application/vnd.google-apps.\#(kind)"}"#
        }
        let doc = info("a", "document"), slides = info("b", "presentation"), sheet = info("c", "spreadsheet")
        Fixture.install(doc, slides, sheet)
        let choices = try await api.choices()
        let grant = ConnectedSelection(ids: Set(choices.map(\.id)))
        let tabs = #"{"spreadsheetId":"c","sheets":[{"properties":{"title":"One"}},{"properties":{"hidden":true,"title":"Hidden"}},{"properties":{"title":"Two"}}]}"#
        let values = #"{"spreadsheetId":"c","valueRanges":[{"range":"One!A1","values":[["A"]]},{"range":"Two!A1","values":[["B","C"]]}]}"#
        Fixture.install(doc, "Doc text", doc, slides, "Slide text", slides, sheet, tabs, values, sheet)
        let first = try await api.read(grant, mode: .manual, cursor: nil)
        precondition(first.records.map(\.text) == ["Doc text", "Slide text", "[One]\nA\n[Two]\nB\tC\n"])
        precondition(Fixture.requests[8].values("ranges") == ["'One'", "'Two'"])
        precondition(!Fixture.requests.contains(where: { $0.path.hasSuffix("/files") }))
        Fixture.install(doc, slides, sheet)
        let next = try await api.read(grant, mode: .background, cursor: first.cursor)
        precondition(next.records.isEmpty && Fixture.requests.count == 3)
        Fixture.install(doc, "changed", doc.replacingOccurrences(of: "File", with: "Updated"))
        try await reject { _ = try await api.read(grant, mode: .manual, cursor: nil) }
        Fixture.install(doc, String(repeating: "x", count: 131_073), doc)
        try await reject { _ = try await api.read(grant, mode: .manual, cursor: nil) }
        let onlySheet = ConnectedSelection(ids: [choices[2].id])
        Fixture.install(sheet, tabs, values.replacingOccurrences(of: "Two!", with: "Hidden!"))
        try await reject { _ = try await api.read(onlySheet, mode: .preview, cursor: nil) }
        Fixture.install(info("a", "folder"))
        try await reject { _ = try await api.choices() }
    }
}
