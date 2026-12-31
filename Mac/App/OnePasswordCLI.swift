import Foundation
import Security

/// Only list metadata. No session variables, typed secrets or command diagnostics
/// cross the boundary between this reader and 1Password's desktop integration.
enum OnePasswordCLI {
    struct Account: Identifiable, Sendable, Hashable, CustomStringConvertible {
        let id, name: String
        var description: String { "<private account>" }
    }

    struct Vault: Identifiable, Sendable, Hashable, CustomStringConvertible {
        let id, name: String
        var description: String { "<private vault>" }
    }

    struct Item: Identifiable, Sendable, Hashable, CustomStringConvertible {
        let id, title: String
        var description: String { "<private item>" }
    }

    enum Failure: Error { case missing, untrusted, unavailable, timeout, invalid }

    static func accounts() async throws -> [Account] {
        try decodeAccounts(await execute(.accounts))
    }

    static func vaults(account: String) async throws -> [Vault] {
        try decodeVaults(await execute(.vaults(account: account)), account: account)
    }

    static func logins(account: String, vault: String) async throws -> [Item] {
        try decodeItems(await execute(.logins(account: account, vault: vault)), vault: vault)
    }

    static let policy = #"anchor apple generic and identifier "com.1password.op" and certificate leaf[subject.OU] = "2BUA8C4S2C" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#

    static func executable(_ candidates: [URL]) throws -> URL {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess,
              let requirement else { throw Failure.untrusted }
        var found = false
        for candidate in candidates where candidate.isFileURL {
            let url = candidate.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            found = true
            var code: SecStaticCode?
            guard FileManager.default.isExecutableFile(atPath: url.path),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate),
                                             requirement) == errSecSuccess else { continue }
            return url
        }
        throw found ? Failure.untrusted : Failure.missing
    }

    private static func execute(_ command: Command) async throws -> Data {
        try Task.checkCancellation()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let job = try Invocation(command, home: home)
        job.process.executableURL = try executable([
            home.appendingPathComponent(".local/bin/op"),
            URL(fileURLWithPath: "/opt/homebrew/bin/op"),
            URL(fileURLWithPath: "/usr/local/bin/op"),
            URL(fileURLWithPath: "/opt/homebrew/opt/1password-cli/bin/op"),
            URL(fileURLWithPath: "/usr/local/opt/1password-cli/bin/op")
        ])
        try Task.checkCancellation()
        do { try job.process.run() }
        catch { throw Failure.unavailable }
        return try await job.receive()
    }

    enum Command {
        case accounts
        case vaults(account: String)
        case logins(account: String, vault: String)
    }

    struct Invocation {
        let process = Process()
        private let pipe = Pipe()
        private let limit: Int

        init(_ command: Command, home: URL) throws {
            let arguments: [String]
            switch command {
            case .accounts:
                arguments = ["account", "list"]
                limit = 256 * 1024
            case .vaults(let account):
                guard validID(account) else { throw Failure.invalid }
                arguments = ["vault", "list", "--account", account]
                limit = 2 * 1024 * 1024
            case .logins(let account, let vault):
                guard validID(account), validID(vault) else { throw Failure.invalid }
                arguments = ["item", "list", "--categories", "Login", "--account", account, "--vault", vault]
                limit = 16 * 1024 * 1024
            }
            process.arguments = arguments + ["--format=json", "--cache=false"]
            process.environment = ["HOME": home.path, "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin",
                                   "OP_BIOMETRIC_UNLOCK_ENABLED": "true"]
            process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
        }

        func receive(timeout: Duration = .seconds(90)) async throws -> Data {
            defer {
                if process.isRunning { process.terminate() }
                try? pipe.fileHandleForReading.close()
            }
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: timeout)
            let fd = pipe.fileHandleForReading.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 32768)
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw Failure.timeout }
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 {
                    guard data.count + n <= limit else { throw Failure.invalid }
                    data.append(buffer, count: n)
                } else if n == 0 {
                    if process.isRunning {
                        try await Task.sleep(for: .milliseconds(10))
                        continue
                    }
                    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                        throw Failure.unavailable
                    }
                    return data
                } else if errno == EAGAIN || errno == EINTR {
                    // Pause off the cooperative pool and wake as soon as the pipe
                    // becomes readable, even for a response larger than the pipe.
                    await withCheckedContinuation { resume in
                        DispatchQueue.global(qos: .userInitiated).async {
                            var input = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                            _ = Darwin.poll(&input, 1, 50)
                            resume.resume()
                        }
                    }
                } else {
                    throw Failure.unavailable
                }
            }
        }
    }

    private struct AccountInfo: Decodable {
        let account_uuid: String
        let url: String?
    }

    private struct VaultInfo: Decodable {
        let id, name: String
        let account_uuid: String?
    }

    private struct LoginInfo: Decodable {
        struct Parent: Decodable { let id: String }
        let id, title, category: String
        let vault: Parent
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 26 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    private static func label(_ value: String) throws -> String {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.utf8.count <= 4_096 else { throw Failure.invalid }
        var visible = false
        for scalar in text.unicodeScalars {
            let properties = scalar.properties
            if properties.isBidiControl { throw Failure.invalid }
            switch properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: throw Failure.invalid
            case .format where scalar.value != 0x200C && scalar.value != 0x200D: throw Failure.invalid
            default: break
            }
            if !properties.isWhitespace && !properties.isDefaultIgnorableCodePoint { visible = true }
        }
        guard visible else { throw Failure.invalid }
        return text
    }

    private static func domain(_ raw: String?) -> String? {
        guard var host = raw?.lowercased(), host.utf8.count <= 255 else { return nil }
        if host.hasPrefix("https://") { host.removeFirst(8) }
        if host.hasSuffix("/") { host.removeLast() }
        guard host.wholeMatch(of: #/(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)?1password\.(?:com|ca|eu)/#) != nil
        else { return nil }
        return host
    }

    // Map every decoder error to a fixed failure, including malformed extra fields.
    private static func rows<Row: Decodable>(_ type: Row.Type, from data: Data,
                                             id: KeyPath<Row, String>) throws -> [Row] {
        let result: [Row]
        do { result = try JSONDecoder().decode([Row]?.self, from: data) ?? [] }
        catch { throw Failure.invalid }
        var seen = Set<String>()
        for row in result {
            let key = row[keyPath: id]
            guard validID(key), seen.insert(key).inserted else { throw Failure.invalid }
        }
        return result
    }

    static func decodeAccounts(_ data: Data) throws -> [Account] {
        let accounts = try rows(AccountInfo.self, from: data, id: \.account_uuid)
        let names = accounts.map { domain($0.url) }
        let groups = Dictionary(grouping: names.compactMap { $0 }, by: { $0 })
        return zip(accounts, names).map { row, domain in
            let masked = "•••• " + row.account_uuid.suffix(6)
            let label = domain.map { groups[$0]?.count == 1 ? $0 : $0 + " · " + masked } ?? masked
            return Account(id: row.account_uuid, name: label)
        }
    }

    static func decodeVaults(_ data: Data, account: String) throws -> [Vault] {
        guard validID(account) else { throw Failure.invalid }
        return try rows(VaultInfo.self, from: data, id: \.id).map { row in
            guard row.account_uuid == nil || row.account_uuid == account else { throw Failure.invalid }
            return Vault(id: row.id, name: try label(row.name))
        }
    }

    static func decodeItems(_ data: Data, vault: String) throws -> [Item] {
        guard validID(vault) else { throw Failure.invalid }
        return try rows(LoginInfo.self, from: data, id: \.id).map { row in
            guard row.vault.id == vault, row.category == "LOGIN" else { throw Failure.invalid }
            return Item(id: row.id, title: try label(row.title))
        }
    }
}
