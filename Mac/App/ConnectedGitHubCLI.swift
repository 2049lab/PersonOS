import Darwin
import Foundation
import LocalAuthentication
import Security

/// gh owns its login. Do not run a shell, read credentials, inherit token
/// overrides, or pass selected repositories on the command line.
enum ConnectedGitHubCLI {
    /// Query only the existence of gh's standard or refreshable github.com login.
    /// No result keys, no credential or account metadata, and no authentication UI.
    static func loginStored(lookup: ([String: Any]) -> OSStatus = { SecItemCopyMatching($0 as CFDictionary, nil) }) -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        return ["gh:github.com", "gh:_refreshable:github.com"].contains { service in
            lookup([kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecUseAuthenticationContext as String: context]) == errSecSuccess
        }
    }

    static var executable: URL? {
        for prefix in ["/opt/homebrew", "/usr/local", "/opt/local", "/usr"] {
            if let url = trusted(prefix: prefix) { return url }
        }
        return nil
    }

    static func trusted(prefix: String) -> URL? {
        let path = prefix + "/bin/gh"
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let cellar = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard url.path == path || (cellar.path == prefix + "/Cellar/gh" && url.path.hasSuffix("/bin/gh")),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        var current = url
        while current.path != "/" {
            var info = stat()
            guard lstat(current.path, &info) == 0, info.st_uid == 0 || info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == (current == url ? S_IFREG : S_IFDIR),
                  info.st_mode & S_IWOTH == 0 else { return nil }
            current.deleteLastPathComponent()
        }
        return url
    }

    static func request(_ body: Data) async throws -> Data {
        guard let executable else {
            throw ConnectedFailure(String(localized: "此 Mac 上的 GitHub 连接已不可用。"))
        }
        return try await execute(executable, body: body)
    }

    static func execute(_ executable: URL, body: Data) async throws -> Data {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.arguments = ["api", "graphql", "--hostname", "github.com", "--method", "POST",
                             "--header", "Content-Type: application/json", "--input", "-"]
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "LANG": "en_US.UTF-8",
            "PATH": "/usr/bin:/bin", "GH_HOST": "github.com", "GH_PROMPT_DISABLED": "1",
            "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_TELEMETRY": "disabled"
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let reader = output.fileHandleForReading.fileDescriptor
        let writer = input.fileHandleForWriting
        let failure = ConnectedGitHub.unavailable
        guard body.count <= 8192, fcntl(reader, F_SETFL, O_NONBLOCK) == 0,
              fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw failure }
        try Task.checkCancellation()
        defer { if process.isRunning { process.terminate() } }
        do {
            try process.run()
            try writer.write(contentsOf: body)
            try writer.close()
        } catch { throw failure }

        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                throw ConnectedFailure(String(localized: "读取 GitHub 超时，请稍后重试。"))
            }
            let count = Darwin.read(reader, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 2_097_152 else { throw failure }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 && !process.isRunning {
                if process.terminationStatus == 4 {
                    throw ConnectedFailure(String(localized: "此 Mac 尚未登录 GitHub，暂时无法连接。"))
                }
                // gh exits nonzero on GraphQL errors. Never accept partial data.
                if process.terminationStatus != 0 {
                    let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    guard let errors = reply?["errors"] as? [Any], !errors.isEmpty else { throw failure }
                }
                return data
            } else if count == 0 || errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(40))
            } else { throw failure }
        }
    }
}
