import Foundation
import Security

/// Local helper protocol. Registration is not a network health check. No pairing data in status.
struct BundledNodeStatus: Codable, Sendable {
    struct Sync: Codable, Sendable {
        let pending, delivered, failures: Int
        let lastPass: Date?
        let connected: Bool?
    }
    let mode: String
    let enabled, loaded: Bool
    let ownership: String
    let revision: String
    let intervalMinutes: Int?
    let sources: [String]
    let canPair, needsRestart: Bool
    let sync: Sync?
}

struct BundledNodePair: Codable, Sendable {
    let host: String
    let sources: [String]
}

struct BundledInboxRequest: Codable, Sendable {
    let address: String
    let code: String?
}

enum BundledNode {
    enum Action: String, Identifiable {
        case start, adopt, stop
        var id: String { rawValue }
    }

    /// Always resolve inside this copy. Never use PATH, a saved executable path or a previous installer.
    static func helper() throws -> URL {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let worker = app.appendingPathComponent("Contents/Helpers/personos-node")
        let missing = LinkFailure(String(localized: "无法验证内置同步组件，请重新安装 PersonOS。"))
        var host: SecCode?, installed: SecStaticCode?, code: SecStaticCode?, info: CFDictionary?, requirement: SecRequirement?
        guard Bundle.main.bundleIdentifier == "com.personos.local", app.pathExtension == "app",
              worker.resolvingSymlinksInPath().path == worker.path,
              SecCodeCopySelf([], &host) == errSecSuccess, let host,
              SecCodeCopyStaticCode(host, [], &installed) == errSecSuccess, let installed,
              SecCodeCopySigningInformation(installed, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let metadata = info as? [String: Any],
              SecStaticCodeCreateWithPath(worker as CFURL, [], &code) == errSecSuccess, let code else { throw missing }
        var policy = "identifier \"com.personos.node\""
        if let team = metadata[kSecCodeInfoTeamIdentifier as String] as? String {
            policy += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        } else {
            // The development build can explicitly use an ad-hoc signature.
            guard let flags = metadata[kSecCodeInfoFlags as String] as? UInt32,
                  flags & SecCodeSignatureFlags.adhoc.rawValue != 0 else { throw missing }
        }
        guard SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { throw missing }
        return worker
    }

    static func status() async throws -> BundledNodeStatus {
        let data = try await invoke(["status"])
        return try JSONDecoder().decode(BundledNodeStatus.self, from: data)
    }

    static func perform(_ action: Action, confirmed: BundledNodeStatus) async throws {
        _ = try await invoke([action.rawValue, confirmed.revision])
    }

    static func pair(_ selection: BundledNodePair, request: @escaping @MainActor @Sendable (String) -> Void) async throws {
        _ = try await invoke(["pair"], input: JSONEncoder().encode(selection), request: request)
    }

    static func configureInbox(_ request: BundledInboxRequest, confirmed: BundledNodeStatus) async throws {
        _ = try await invoke(["inbox", confirmed.revision], input: JSONEncoder().encode(request))
    }

    /// Only an already running, explicitly app-managed inbox needs a version handoff.
    /// Scheduled senders pick up the new image on the next launch without another scan.
    static func refreshInboxAfterUpgrade() async {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.personos.node.plist")
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil,
              FileManager.default.fileExists(atPath: file.path),
              let state = try? await status(), state.needsRestart else { return }
        try? await perform(.start, confirmed: state)
    }

    private static func invoke(_ args: [String], input: Data? = nil,
                               request: (@MainActor @Sendable (String) -> Void)? = nil) async throws -> Data {
        let child = Process()
        let task = Task.detached(priority: .userInitiated) { () throws -> Data in
            let worker = try helper()
            let pairing = request != nil
            if args != ["status"] {
                let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
                let locations = [URL(fileURLWithPath: "/Applications"),
                                 FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
                guard locations.contains(where: { app.deletingLastPathComponent().path == $0.resolvingSymlinksInPath().path })
                else { throw LinkFailure(String(localized: "请先将 PersonOS 移入「应用程序」文件夹再管理后台同步。")) }
            }
            let output = Pipe(), pipe = Pipe()
            child.executableURL = worker
            child.arguments = ["manage"] + args
            var env = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
                       "HOME": FileManager.default.homeDirectoryForCurrentUser.path]
            if let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"] { env["PERSONOS_HOME"] = home }
            child.environment = env
            child.standardInput = pipe
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            try child.run()
            let timeout = DispatchWorkItem { if child.isRunning { child.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + (pairing || args.first == "inbox" ? 160 : 90), execute: timeout)
            defer {
                timeout.cancel()
                if child.isRunning { child.terminate() }
            }
            if let input {
                _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                try pipe.fileHandleForWriting.write(contentsOf: input)
            }
            try pipe.fileHandleForWriting.close()
            var data = Data()
            var announced = false
            while let chunk = try output.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
                guard data.count + chunk.count <= 65536 else { throw LinkFailure(String(localized: "同步组件响应异常。")) }
                data.append(chunk)
                if let request, !announced, let newline = data.firstIndex(of: 10) {
                    let code = String(decoding: data[..<newline], as: UTF8.self)
                    if (try? ComputerRequest.parse(code)) != nil {
                        announced = true
                        data.removeSubrange(...newline)
                        try Task.checkCancellation()
                        await request(code)
                    }
                }
            }
            child.waitUntilExit()
            guard child.terminationStatus == 0 else {
                let issue = try? JSONDecoder().decode([String: String].self, from: data)
                if let message = issue?["error"] {
                    throw LinkFailure(DesktopLabels.nodeError(message))
                }
                throw LinkFailure(String(localized: "未能完成后台同步设置，请刷新后重试。"))
            }
            return data
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            // Never interrupt a login item transaction when a settings view disappears.
            if request != nil {
                task.cancel()
                if child.isRunning { child.terminate() }
            }
        }
    }
}
