import Foundation

extension HubEntry {
    // Retired receipts can keep using an existing grant, never request another.
    var canSyncTrello: Bool {
        package.id == "trello" && managementOnly && installed && installedDigest == digest &&
            source.isDefault && source.address == HubPublisherLinks.hub.absoluteString &&
            !isLocal && publisherUnknown == false && listing == nil && installedListing == nil &&
            snapshotProfile && !hasRecordPolicy && Set(package.permissions) == ["network", "local-client"]
    }
}

/// Only previously authorized Trello sessions can renew. There is no interactive sign-in.
enum HubBrowserLogin {
    typealias Grant = [String: String]

    private static var failure: LocalFailure {
        LocalFailure(String(localized: "未能验证授权，请检查网络后重试。"))
    }

    private static func decode(_ object: [String: Any]) throws -> Grant {
        guard object["origin"] as? String == "https://mcp.trello.com",
              let tokens = object["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty else { throw failure }
        return ["trelloSession": String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)]
    }

    // These credentials are scoped to Trello MCP. Never forward them to the REST worker.
    static func syncTrello(_ session: String, output: URL, save: (Grant) throws -> Void) async throws {
        let stored = try JSONSerialization.jsonObject(with: Data(session.utf8))
        let request: [String: Any] = ["action": "sync", "credentials": stored, "output": output.path]
        guard let resources = Bundle.main.resourceURL,
              let url = Bundle.main.url(forResource: "trello", withExtension: "mjs", subdirectory: "Pico")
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
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard line.utf8.count <= 131072,
                      let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      row.count == 1 else { throw failure }
                if let credentials = row["credentials"] as? [String: Any] {
                    try save(decode(credentials))
                } else if row["connected"] as? Bool == true {
                    return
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
