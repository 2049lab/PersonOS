import Foundation

/// A version hint may only wake up the signed updater. Never accept a feed URL or
/// executable from a link, peer, or notification. Teams can omit this service entirely.
enum ReleaseSignal {
    static func accepts(_ url: URL) -> Bool {
        url.absoluteString == "personos://check-for-updates"
    }

    static func endpoint(_ origin: String, channel: String) -> URL? {
        guard ["stable", "preview"].contains(channel),
              let components = URLComponents(string: origin), components.scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let url = components.url else { return nil }
        return url.appendingPathComponent("v1/releases/\(channel)")
    }

    static func build(_ line: String, installed: UInt64) -> UInt64? {
        guard line.hasPrefix("data: "), let value = UInt64(line.dropFirst(6)),
              line == "data: \(value)", value > installed else { return nil }
        return value
    }

    /// A busy updater or a recent pre-publication check cannot consume the new build.
    /// Only the local eligibility gate is polled. Turning automatic updates off cancels the wait.
    @MainActor static func checkWhenReady(retryDelay: Duration = .seconds(30),
                                          check: () -> Bool) async throws {
        while true {
            try Task.checkCancellation()
            if check() { return }
            try await Task.sleep(for: retryDelay)
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func listen(_ url: URL, installed: UInt64) async throws -> UInt64 {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "text/event-stream" else { throw URLError(.badServerResponse) }
        var line = [UInt8]()
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 10 {
                if line.last == 13 { line.removeLast() }
                if let value = build(String(decoding: line, as: UTF8.self), installed: installed) { return value }
                line.removeAll(keepingCapacity: true)
            } else {
                guard line.count < 64 else { throw URLError(.dataLengthExceedsMaximum) }
                line.append(byte)
            }
        }
        throw URLError(.networkConnectionLost)
    }
}
