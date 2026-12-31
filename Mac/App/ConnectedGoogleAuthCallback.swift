import Foundation
import Network

/// One short-lived loopback listener per consent. Ignore unrelated requests (including favicons)
/// so another tab cannot dismiss a pending Google sign-in.
@MainActor final class ConnectedGoogleAuthCallback {
    struct Ticket: Sendable {
        let code: String
        let redirect: String
        let pickedFileIDs: [String]
    }

    private let listener: NWListener
    private let state: String
    private let picker: Bool
    private var waiting: CheckedContinuation<Ticket, Error>?
    private var clients: [UUID: NWConnection] = [:]

    init(state: String, picker: Bool) throws {
        self.state = state
        self.picker = picker
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func cancel() {
        listener.cancel()
        finish(.failure(CancellationError()))
    }

    func wait(timeout: Duration, clear: @MainActor () -> Void, start: @escaping @MainActor (String) throws -> Void) async throws -> Ticket {
        try Task.checkCancellation()
        let deadline = Task {
            try await Task.sleep(for: timeout)
            self.finish(.failure(URLError(.timedOut)))
        }
        defer {
            clear()
            deadline.cancel()
            listener.cancel()
            for client in clients.values { client.cancel() }
            clients.removeAll()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                listener.newConnectionHandler = { [weak self] client in
                    Task { @MainActor in
                        guard let self, self.waiting != nil, self.clients.count < 8 else { client.cancel(); return }
                        let id = UUID()
                        self.clients[id] = client
                        client.start(queue: .main)
                        self.receive(id, bytes: Data())
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                            self?.clients.removeValue(forKey: id)?.cancel()
                        }
                    }
                }
                listener.stateUpdateHandler = { [weak self] status in
                    Task { @MainActor in
                        guard let self, self.waiting != nil else { return }
                        switch status {
                        case .ready:
                            guard let port = self.listener.port else { self.finish(.failure(URLError(.cannotConnectToHost))); return }
                            do { try start("http://127.0.0.1:\(port.rawValue)") }
                            catch { self.finish(.failure(error)) }
                        case .failed, .cancelled: self.finish(.failure(URLError(.cannotConnectToHost)))
                        default: break
                        }
                    }
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<Ticket, Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }

    private func receive(_ id: UUID, bytes: Data) {
        let limit = 16384
        clients[id]?.receive(minimumIncompleteLength: 1, maximumLength: limit - bytes.count) { [weak self] part, _, done, error in
            Task { @MainActor in
                guard let self, let client = self.clients[id], let port = self.listener.port else { return }
                let request = bytes + (part ?? Data())
                let end = request.range(of: Data("\r\n\r\n".utf8))
                if end == nil, request.count < limit, !done, error == nil {
                    self.receive(id, bytes: request)
                    return
                }
                self.clients[id] = nil
                let result = end.flatMap {
                    self.parse(String(decoding: request[..<$0.lowerBound], as: UTF8.self), host: "127.0.0.1:\(port.rawValue)")
                }
                let status = result == nil ? "400 Bad Request" : "200 OK"
                let nonce = UUID().uuidString
                let body = result == nil ? "" : Self.returnPage(nonce: nonce)
                let response = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Content-Security-Policy: default-src 'none'; style-src 'nonce-\(nonce)'; script-src 'nonce-\(nonce)'; base-uri 'none'; frame-ancestors 'none'\r\n"
                    + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
                    + "Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
                client.send(content: Data(response.utf8), completion: .contentProcessed { _ in client.cancel() })
                if let result { self.finish(result) }
            }
        }
    }

    // The code exchange can still fail. Show a neutral return page and remove
    // the one-time authorization parameters from the current history entry.
    private static func returnPage(nonce: String) -> String {
        let title = String(localized: "请返回 PersonOS 查看连接结果。")
        let detail = String(localized: "可以关闭此标签页。")
        return """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>PersonOS</title><script nonce="\(nonce)">history.replaceState(null, "", "/")</script>
        <style nonce="\(nonce)">
          :root{color-scheme:light dark;font:16px system-ui,sans-serif}
          body{margin:0;min-height:100vh;display:grid;place-items:center;text-align:center}
          main{padding:32px}h1{font-size:1.35rem;font-weight:600;margin:0 0 10px}
          p{font-size:.95rem;opacity:.66;margin:0}
        </style>
        <main><h1>\(title)</h1><p>\(detail)</p></main>
        """
    }

    private func parse(_ head: String, host: String) -> Result<Ticket, Error>? {
        let lines = head.components(separatedBy: "\r\n")
        let fields = lines[0].components(separatedBy: " ")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard fields.count == 3, fields[0] == "GET", fields[1].hasPrefix("/?"), fields[2] == "HTTP/1.1",
              hosts.count == 1, hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == host,
              let url = URLComponents(string: fields[1]), url.fragment == nil,
              let items = url.queryItems, Set(items.map(\.name)).count == items.count else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state, (value("iss") ?? "https://accounts.google.com") == "https://accounts.google.com"
        else { return nil }
        if let error = value("error") {
            guard value("code") == nil else { return nil }
            return .failure(URLError(error == "access_denied" ? .userCancelledAuthentication : .userAuthenticationRequired))
        }
        guard let code = value("code"), !code.isEmpty, code.utf8.count <= 4096,
              code.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        var ids = [String]()
        if picker {
            guard let picked = value("picked_file_ids"), !picked.isEmpty else {
                return .failure(URLError(.userCancelledAuthentication))
            }
            ids = picked.components(separatedBy: ",")
            guard ids.count <= 10 else {
                return .failure(ConnectedFailure(String(localized: "每次最多选择 10 个文件，请重新选择。")))
            }
            guard Set(ids).count == ids.count, ids.allSatisfy({ $0.wholeMatch(of: #/[a-zA-Z0-9_-]{1,256}/#) != nil })
            else { return .failure(URLError(.badServerResponse)) }
        } else if value("picked_file_ids") != nil { return nil }
        return .success(Ticket(code: code, redirect: "http://" + host, pickedFileIDs: ids))
    }
}
