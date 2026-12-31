import Foundation

/// Match the installed collector's fixed Web Clipper port. Pairing is initiated only by the user.
enum HubJoplinLogin {
    private final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func authorize() async throws -> String {
        try await authorize(configuration: .ephemeral)
    }

    static func authorize(configuration: URLSessionConfiguration, timeout: Duration = .seconds(120),
                          pollInterval: Duration = .seconds(1)) async throws -> String {
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [
            "HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false,
            "ProxyAutoConfigEnable": false, "ProxyAutoDiscoveryEnable": false, "ExceptionsList": ["127.0.0.1"]
        ]
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                defer { group.cancelAll() }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw URLError(.timedOut)
                }
                group.addTask { try await pair(session, pollInterval: pollInterval) }
                guard let token = try await group.next() else { throw CancellationError() }
                try Task.checkCancellation()
                return token
            }
        } catch {
            try Task.checkCancellation()
            // URLSession errors can carry the polling URL and its temporary challenge.
            throw URLError((error as? URLError)?.code ?? .badServerResponse)
        }
    }

    private static func pair(_ session: URLSession, pollInterval: Duration) async throws -> String {
        let invalid = URLError(.badServerResponse)
        guard try await request(session, path: "ping") == Data("JoplinClipperServer".utf8) else { throw invalid }
        let start = try await request(session, path: "auth", method: "POST")
        guard let challenge = try JSONDecoder().decode([String: String].self, from: start)["auth_token"],
              valid(challenge) else { throw invalid }
        while true {
            let body = try await request(session, path: "auth/check?auth_token=" + challenge)
            let answer = try JSONDecoder().decode([String: String].self, from: body)
            switch answer["status"] {
            case "waiting": try await Task.sleep(for: pollInterval)
            case "rejected": throw URLError(.userCancelledAuthentication)
            case "accepted":
                guard let token = answer["token"], token != challenge, valid(token) else { throw invalid }
                return token
            default: throw invalid
            }
        }
    }

    private static func valid(_ token: String) -> Bool {
        (1...512).contains(token.utf8.count) && token.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }

    private static func request(_ session: URLSession, path: String, method: String = "GET") async throws -> Data {
        try Task.checkCancellation()
        let url = URL(string: "http://127.0.0.1:41184/" + path)!
        var request = URLRequest(url: url)
        request.httpMethod = method
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 8192
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.badServerResponse) }
            data.append(byte)
        }
        return data
    }
}
