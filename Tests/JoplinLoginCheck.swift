import Foundation

// Intercept every request, including unexpected ones. No running Joplin or user account is needed.
private final class Clipper: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [(Int, String)] = []
    nonisolated(unsafe) private static var paths = [String]()

    static func install(_ script: [(Int, String)]) -> URLSessionConfiguration {
        lock.withLock {
            replies = script
            paths.removeAll()
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Clipper.self]
        return config
    }

    static var requests: [String] { lock.withLock { paths } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.scheme == "http" && url.host == "127.0.0.1" && url.port == 41184)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        let (status, body) = Self.lock.withLock {
            Self.paths.append(request.httpMethod! + " " + url.path + (url.query.map { "?" + $0 } ?? ""))
            return Self.replies.isEmpty ? (500, "") : Self.replies.removeFirst()
        }
        let headers = status == 302 ? ["Location": "https://example.invalid/redirect"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        if status == 302 {
            let redirect = URLRequest(url: URL(string: "https://example.invalid/redirect")!)
            client!.urlProtocol(self, wasRedirectedTo: redirect, redirectResponse: response)
        }
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(body.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

@main
enum JoplinLoginCheck {
    static func main() async throws {
        let start = [(200, "JoplinClipperServer"), (200, #"{"auth_token":"pendingChallenge"}"#)]
        let pending = (200, #"{"status":"waiting"}"#)
        let approved = (200, #"{"status":"accepted","token":"fixture_access_token"}"#)
        let config = Clipper.install(start + [pending, approved])
        let result = try await HubJoplinLogin.authorize(configuration: config, pollInterval: .milliseconds(1))
        let poll = "GET /auth/check?auth_token=pendingChallenge"
        precondition(result == "fixture_access_token" && Clipper.requests == ["GET /ping", "POST /auth", poll, poll])

        func reject(_ script: [(Int, String)], _ code: URLError.Code = .badServerResponse) async throws {
            do {
                _ = try await HubJoplinLogin.authorize(configuration: Clipper.install(script),
                                                      timeout: .milliseconds(150), pollInterval: .seconds(1))
                fatalError("Accepted invalid Clipper response")
            } catch let error as URLError {
                precondition(error.code == code && error.failingURL == nil)
            }
        }

        try await reject([(200, "Unrelated server")])
        try await reject([(302, "")])
        precondition(Clipper.requests == ["GET /ping"])
        try await reject([(200, "JoplinClipperServer"), (200, #"{"auth_token":"x&token=other"}"#)])
        try await reject(start + [(200, #"{"status":"rejected"}"#)], .userCancelledAuthentication)
        try await reject(start + [(200, #"{"status":"accepted"}"#)])
        try await reject(start + [(200, #"{"status":"accepted","token":"pendingChallenge"}"#)])
        try await reject(start + [(200, #"{"status":"accepted","token":"a\nb"}"#)])
        try await reject(start + [(200, #"{"status":"ok","token":"fixture"}"#)])
        try await reject(start + [(200, String(repeating: " ", count: 16384) + approved.1)])
        try await reject(start + [pending], .timedOut)
        let wait = Clipper.install(start + [pending])
        let task = Task { try await HubJoplinLogin.authorize(configuration: wait) }
        let deadline = ContinuousClock.now + .seconds(2)
        while Clipper.requests.count < 3 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        do {
            _ = try await task.value
            fatalError("Cancelled request returned a token")
        } catch is CancellationError {}
        precondition(Clipper.requests == ["GET /ping", "POST /auth", poll])
        print("PASS  Joplin local approval, denial, response limits, timeout and cancellation")
    }
}
