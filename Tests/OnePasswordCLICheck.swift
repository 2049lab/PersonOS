import Foundation
import Security

/// The only process these tests launch is another copy of this fixture.
@main enum OnePasswordCLICheck {
    typealias CLI = OnePasswordCLI
    static let account = String(repeating: "A", count: 26)
    static let vault = String(repeating: "b", count: 26)
    static let item = String(repeating: "c", count: 26)
    static let large = String(repeating: "L", count: 26)
    static let sleepy = String(repeating: "S", count: 26)
    static let denied = String(repeating: "D", count: 26)
    static let home = URL(fileURLWithPath: "/private/tmp/unused-op-fixture-home")
    static let accounts = #"[{"account_uuid":"\#(account)","url":"https://example.1password.com","user_uuid":"\#(item)","email":"ignored@example.invalid"}]"#
    static let vaults = #"[{"id":"\#(vault)","name":"Personal","ignored":{"a":1}}]"#
    static let items = #"[{"id":"\#(item)","title":"Example","vault":{"id":"\#(vault)"},"category":"LOGIN","fields":[{"value":"unused"}],"urls":[{"href":"https://example.invalid"}]}]"#

    private static func child(_ arguments: [String]) throws {
        let env = ProcessInfo.processInfo.environment
        guard env["HOME"] == home.path, env["OP_BIOMETRIC_UNLOCK_ENABLED"] == "true",
              env.keys.filter({ $0.hasPrefix("OP_") }) == ["OP_BIOMETRIC_UNLOCK_ENABLED"],
              FileHandle.standardInput.readDataToEndOfFile().isEmpty else { exit(20) }
        let options = ["--format=json", "--cache=false"]
        let output: String
        switch arguments {
        case ["account", "list"] + options: output = accounts
        case ["vault", "list", "--account", account] + options: output = vaults
        case ["item", "list", "--categories", "Login", "--account", account, "--vault", vault] + options:
            output = items
        case ["vault", "list", "--account", large] + options:
            output = String(repeating: "x", count: 3 * 1024 * 1024)
        case ["vault", "list", "--account", sleepy] + options:
            Thread.sleep(forTimeInterval: 30)
            exit(21)
        case ["vault", "list", "--account", denied] + options:
            try FileHandle.standardError.write(contentsOf: Data("ignored diagnostics".utf8))
            exit(1)
        default: exit(22)
        }
        try FileHandle.standardOutput.write(contentsOf: Data(output.utf8))
    }

    private static func fixture(_ command: CLI.Command) throws -> CLI.Invocation {
        let task = try CLI.Invocation(command, home: home)
        precondition(task.process.standardError as? FileHandle === FileHandle.nullDevice)
        precondition(task.process.standardInput as? FileHandle === FileHandle.nullDevice)
        task.process.executableURL = Bundle.main.executableURL!
        try task.process.run()
        return task
    }

    private static func expect(_ failure: CLI.Failure = .invalid, line: UInt = #line,
                               _ operation: () throws -> Void) throws {
        do {
            try operation()
            preconditionFailure("Unexpected success", line: line)
        } catch let found as CLI.Failure {
            precondition(failure == found, "Unexpected failure", line: line)
        }
    }

    private static func parserChecks() throws {
        let none = try CLI.decodeAccounts(Data("[]".utf8))
        precondition(none.isEmpty)
        let absent = try CLI.decodeAccounts(Data("null".utf8))
        precondition(absent.isEmpty)
        let obscured = try CLI.decodeAccounts(Data(#"[{"account_uuid":"\#(account)","url":"https://someone@example.1password.com"},{"account_uuid":"\#(item)","url":"https://1password.com.invalid/path"}]"#.utf8))
        precondition(obscured.count == 2 && obscured.allSatisfy {
            !$0.name.contains("@") && !$0.name.contains(".invalid") && !$0.name.contains($0.id)
        })
        let repeated = try CLI.decodeAccounts(Data(#"[{"account_uuid":"\#(account)","url":"my.1password.eu"},{"account_uuid":"\#(item)","url":"my.1password.eu"}]"#.utf8))
        precondition(Set(repeated.map(\.name)).count == 2)
        for input in ["", "broken", "{}", #"[{"user_uuid":"\#(account)"}]"#,
                      #"[{"account_uuid":"\#(account)"},{"account_uuid":"\#(account)"}]"#] {
            try expect { _ = try CLI.decodeAccounts(Data(input.utf8)) }
        }
        for invalid in ["", "short", String(repeating: "z", count: 27), "-offset",
                        String(repeating: "z", count: 25) + "\n", "--format=json", "x/x", "a b"] {
            try expect { _ = try CLI.Invocation(.vaults(account: invalid), home: home) }
            try expect { _ = try CLI.Invocation(.logins(account: account, vault: invalid), home: home) }
            try expect { _ = try CLI.Invocation(.logins(account: invalid, vault: vault), home: home) }
        }
        for bad in [vaults.replacingOccurrences(of: vault, with: "bad"),
                    #"[{"id":"\#(vault)","name":"Other","account_uuid":"\#(item)"}]"#,
                    vaults.replacingOccurrences(of: "Personal", with: "  ")] {
            try expect { _ = try CLI.decodeVaults(Data(bad.utf8), account: account) }
        }
        let boundary = String(repeating: "z", count: 4_096)
        let longest = items.replacingOccurrences(of: "Example", with: boundary)
        let accepted = try CLI.decodeItems(Data(longest.utf8), vault: vault)
        precondition(accepted.first?.title == boundary)
        for bad in [items.replacingOccurrences(of: item, with: "bad"),
                    items.replacingOccurrences(of: vault, with: account),
                    items.replacingOccurrences(of: "LOGIN", with: "PASSWORD"),
                    items.replacingOccurrences(of: "Example", with: "x\\ntext"),
                    items.replacingOccurrences(of: "Example", with: boundary + "z"),
                    items.replacingOccurrences(of: "Example", with: "x\\u202Etext"),
                    #"[{"id":"\#(item)","title":"Example","category":"LOGIN"}]"#] {
            try expect { _ = try CLI.decodeItems(Data(bad.utf8), vault: vault) }
        }
    }

    static func main() async throws {
        if CommandLine.arguments.count > 1 {
            try child(Array(CommandLine.arguments.dropFirst()))
            return
        }
        var requirement: SecRequirement?
        precondition(SecRequirementCreateWithString(CLI.policy as CFString, [], &requirement) == errSecSuccess)
        try expect(.missing) { _ = try CLI.executable([home.appendingPathComponent("missing")]) }
        try expect(.untrusted) { _ = try CLI.executable([URL(fileURLWithPath: "/usr/bin/true")]) }
        try parserChecks()
        let accountRows = try CLI.decodeAccounts(await fixture(.accounts).receive())
        precondition(accountRows == [CLI.Account(id: account, name: "example.1password.com")])
        let vaultRows = try CLI.decodeVaults(await fixture(.vaults(account: account)).receive(), account: account)
        precondition(vaultRows == [CLI.Vault(id: vault, name: "Personal")])
        let itemRows = try CLI.decodeItems(await fixture(.logins(account: account, vault: vault)).receive(), vault: vault)
        precondition(itemRows == [CLI.Item(id: item, title: "Example")])
        precondition(!String(reflecting: accountRows).contains("example.1password.com"))
        precondition(!String(reflecting: vaultRows).contains("Personal"))
        precondition(!String(reflecting: itemRows).contains("Example"))
        for (id, expected) in [(denied, CLI.Failure.unavailable), (large, .invalid), (sleepy, .timeout)] {
            let job = try fixture(.vaults(account: id))
            do {
                _ = try await job.receive(timeout: id == sleepy ? .milliseconds(50) : .seconds(5))
                preconditionFailure("Failed operation returned data")
            } catch let actual as CLI.Failure { precondition(actual == expected, "Expected \(expected), got \(actual)") }
            job.process.waitUntilExit()
        }
        let job = try fixture(.vaults(account: sleepy))
        let task = Task { try await job.receive() }
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("Cancelled command returned data")
        } catch is CancellationError {}
        job.process.waitUntilExit()
        print("PASS  1Password CLI signature, fixed arguments, isolated transport, cancellation and metadata validation")
    }
}
