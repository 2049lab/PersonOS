import Foundation

@main struct UpdateSignalCheck {
    @MainActor static func main() async {
        do { try await runChecks() }
        catch { failCheck("Unexpected error (\(type(of: error)))") }
    }

    @MainActor private static func runChecks() async throws {
        var attempts = 0
        try await ReleaseSignal.checkWhenReady(retryDelay: .milliseconds(1)) {
            attempts += 1
            return attempts > 2
        }
        guard attempts == 3 else {
            throw NSError(domain: "A version was consumed before Sparkle could begin a check", code: attempts)
        }
        let pending = Task { @MainActor in
            try await ReleaseSignal.checkWhenReady {
                attempts += 1
                return false
            }
        }
        while attempts == 3 { await Task.yield() }
        pending.cancel()
        do {
            try await pending.value
            failCheck("A cancelled notice should not start another check")
        } catch is CancellationError {}
        requireCheck(attempts == 4)

        let host = "https://updates.example.org"
        requireCheck(ReleaseSignal.endpoint(host, channel: "preview")?.absoluteString == host + "/v1/releases/preview")
        for invalid in ["http://updates.example.org", "https://name@updates.example.org",
                        host + "?token=foo", host + "/x", host + "#x", host + "/../stable"] {
            requireCheck(ReleaseSignal.endpoint(invalid, channel: "stable") == nil)
        }
        requireCheck(ReleaseSignal.endpoint(host, channel: "other") == nil)
        for line in ["", ": heartbeat", "data: 001", "data: 24", "data: 22", "data: 999999999999999999999",
                     "data: -25", "data: https://example.org/install", "data: 25;run", "data: 25\n"] {
            requireCheck(ReleaseSignal.build(line, installed: 24) == nil)
        }
        requireCheck(ReleaseSignal.build("data: 25", installed: 24) == 25)
        requireCheck(ReleaseSignal.accepts(URL(string: "personos://check-for-updates")!))
        for value in ["personos://check-for-updates?url=https://example.org", "personos://check-for-updates/",
                      "personos://a@check-for-updates", "personos://check-for-updates#fragment", "personos://item"] {
            requireCheck(!ReleaseSignal.accepts(URL(string: value)!))
        }
        if let port = CommandLine.arguments.dropFirst().first {
            let url = URL(string: "http://127.0.0.1:\(port)/v1/releases/preview")!
            let build = try await ReleaseSignal.listen(url, installed: 24)
            requireCheck(build == 26)
        }
        print("PASS update signals, channels, exact deep link, untrusted input and version ordering")
    }
}
