import Foundation

extension HubEntry {
    /// A matching slug in a local package or another market cannot launch an authorization.
    var browserLogin: HubBrowserLogin? {
        guard isOfficial, package.id != "trello", snapshotProfile, !hasRecordPolicy,
              Set(package.permissions) == ["network", "local-client"] else { return nil }
        return HubBrowserLogin(rawValue: package.id)
    }

    // Retired receipts can keep using an existing grant, never request another.
    var canSyncTrello: Bool {
        package.id == "trello" && managementOnly && installed && installedDigest == digest &&
            source.isDefault && source.address == HubPublisherLinks.hub.absoluteString &&
            !isLocal && publisherUnknown == false && listing == nil && installedListing == nil &&
            snapshotProfile && !hasRecordPolicy && Set(package.permissions) == ["network", "local-client"]
    }
}

enum HubBrowserLogin: String, Sendable {
    case trello, lichess, mastodon
    typealias Grant = [String: String]
    typealias Present = @MainActor @Sendable (URL) -> Void

    private var endpoint: String {
        switch self {
        case .trello: "https://auth.atlassian.com/authorize"
        case .lichess: "https://lichess.org/oauth"
        case .mastodon: "https://mastodon.social/oauth/authorize"
        }
    }

    func authorizationURL(_ address: String) -> URL? {
        guard let components = URLComponents(string: address),
              address.hasPrefix(endpoint + "?"), components.fragment == nil,
              let query = components.queryItems else { return nil }
        func value(_ name: String) -> String? {
            let matches = query.filter { $0.name == name }
            return matches.count == 1 ? matches.first?.value : nil
        }
        guard value("response_type") == "code", value("code_challenge_method") == "S256",
              value("state")?.isEmpty == false, value("code_challenge")?.isEmpty == false,
              let callback = value("redirect_uri"), let url = URLComponents(string: callback),
              let port = url.port, (1...65535).contains(port),
              callback == "http://127.0.0.1:\(port)/callback" else { return nil }
        return components.url
    }

    private var failure: LocalFailure {
        LocalFailure(String(localized: "未能验证授权，请检查网络后重试。"))
    }

    func authorize(present: @escaping Present) async throws -> Grant {
        var grant: Grant?
        try await run(request: ["action": "connect", "slug": rawValue], present: present) { grant = $0 }
        guard let grant else { throw failure }
        return grant
    }

    // A browser session is scoped to the Trello MCP resource. Never forward it to the REST worker.
    static func syncTrello(_ session: String, output: URL, save: (Grant) throws -> Void) async throws {
        let stored = try JSONSerialization.jsonObject(with: Data(session.utf8))
        try await Self.trello.run(request: ["action": "sync", "credentials": stored, "output": output.path],
                                  present: nil, save: save)
    }

    private func decode(_ object: [String: Any]) throws -> Grant {
        if self == .trello {
            guard object["origin"] as? String == "https://mcp.trello.com",
                  let tokens = object["tokens"] as? [String: Any],
                  let access = tokens["access_token"] as? String, !access.isEmpty else { throw failure }
            return ["trelloSession": String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)]
        }
        guard let token = object["token"] as? String, !token.isEmpty, token.utf8.count <= 4096 else { throw failure }
        return ["token": token]
    }

    private func run(request: [String: Any], present: Present?, save: (Grant) throws -> Void) async throws {
        let script = self == .trello ? "trello" : "browser-login"
        guard let resources = Bundle.main.resourceURL,
              let url = Bundle.main.url(forResource: script, withExtension: "mjs", subdirectory: "Pico")
        else { throw LocalFailure(String(localized: "未安装云端组件。")) }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = resources.deletingLastPathComponent().appendingPathComponent("Helpers/pico-node")
        process.arguments = ["--use-system-ca", url.path]
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let data = try JSONSerialization.data(withJSONObject: request)
        try Task.checkCancellation()
        try process.run()
        try await withTaskCancellationHandler {
            defer {
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
            }
            try Task.checkCancellation()
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            var opened = false
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard line.utf8.count <= 131072,
                      let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      row.count == 1 else { throw failure }
                if let address = row["browser"] as? String {
                    guard let present, !opened, let target = authorizationURL(address) else { throw failure }
                    opened = true
                    await present(target)
                } else if let credentials = row["credentials"] as? [String: Any] {
                    guard present == nil || opened else { throw failure }
                    try save(decode(credentials))
                } else if row["connected"] as? Bool == true {
                    return
                } else if row["failure"] as? String == "DECLINED" {
                    throw LocalFailure(String(localized: "你已取消授权。"))
                } else if ["tool", "request"].contains(row["failure"] as? String ?? "") {
                    throw LocalFailure(String(localized: "无法读取所需内容，请检查账号和授权范围。"))
                } else {
                    throw failure
                }
            }
            try Task.checkCancellation()
            throw failure
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
