import AppKit
import Foundation

extension PAKeychain: ConnectedGoogleCredentialStore {}

/// The URL lives only as long as the original local listener. Reopening never starts a new flow.
@MainActor final class GoogleBrowserPrompt {
    static let shared = GoogleBrowserPrompt()
    var onChanged: (() -> Void)?
    fileprivate(set) var pending: [ConnectedSource: URL] = [:] {
        didSet { onChanged?() }
    }

    func reopen(_ source: ConnectedSource) -> Bool {
        guard let url = pending[source] else { return false }
        return NSWorkspace.shared.open(url)
    }
}

extension ConnectedGoogleAuth {
    static let shared = ConnectedGoogleAuth(configuration: configuration, vault: { source in
        PAKeychain(account: Library.hash(Library.support.path + "/" + source.rawValue),
                   service: "com.personos.local.google", label: "PersonOS · Google")
    }, exchange: { try await GoogleAuthTransport.send($0) }, notice: { source, url in
        GoogleBrowserPrompt.shared.pending[source] = url
    }, activate: { NSApp.activate() }, open: { NSWorkspace.shared.open($0) })
}

private final class GoogleAuthTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: GoogleAuthTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw URLError(.badServerResponse) }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 65536 else { throw URLError(.dataLengthExceedsMaximum) }
            body.append(byte)
        }
        return (body, http.statusCode)
    }
}
