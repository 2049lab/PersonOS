import Darwin
import Foundation

/// gws owns the OAuth session. Verify the active identity using the same API as each collector.
struct HubGoogleLogin {
    typealias Present = @MainActor @Sendable (URL) -> Void

    private static let scopes = [
        "gmail": ["gmail.metadata"],
        "googlecalendar": ["calendar.calendarlist.readonly", "calendar.events.readonly"],
        "googledrive": ["drive.metadata.readonly"],
        "googlecontacts": ["contacts.readonly", "userinfo.email"],
        "googletasks": ["tasks.readonly", "userinfo.email"],
        "googlechat": ["chat.messages.readonly", "drive.metadata.readonly"],
        "googleclassroom": ["classroom.coursework.me.readonly", "drive.metadata.readonly"],
        "googledocs": ["documents.readonly", "drive.metadata.readonly"],
        "googlemeet": ["meetings.space.readonly", "drive.metadata.readonly"],
        "googlesheets": ["spreadsheets.readonly", "drive.metadata.readonly"],
        "googleslides": ["presentations.readonly", "drive.metadata.readonly"]
    ]
    private static let prefix = "https://www.googleapis.com/auth/"
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    private static let bins = ["/usr/bin", "/bin", "/opt/homebrew/bin", "/usr/local/bin",
                               home + "/.local/bin", home + "/.npm-global/bin", home + "/.volta/bin", home + "/Library/pnpm"]

    static func supports(_ slug: String) -> Bool { scopes[slug] != nil }

    static func account(_ slug: String, signIn: Bool, present: Present? = nil) async throws -> String {
        guard let path = bins.map({ $0 + "/gws" }).first(where: FileManager.default.isExecutableFile(atPath:))
        else { throw URLError(.fileDoesNotExist) }
        return try await HubGoogleLogin(executable: URL(fileURLWithPath: path))
            .verify(slug, signIn: signIn, present: present)
    }

    let executable: URL

    func verify(_ slug: String, signIn: Bool, present: Present?) async throws -> String {
        guard let requested = Self.scopes[slug] else { throw URLError(.unsupportedURL) }
        let failure = URLError(.userAuthenticationRequired)
        var signedIn: String?
        if signIn {
            guard let present else { throw failure }
            let values = requested.map { Self.prefix + $0 }
            let login = try await run(["auth", "login", "--scopes", values.joined(separator: ",")],
                                      scopes: Set(values), present: present)
            guard login["status"] as? String == "success", let account = login["account"] as? String else { throw failure }
            signedIn = account.lowercased()
        }

        let address: String?
        switch slug {
        case "gmail":
            let row = try await query(["gmail", "users", "getProfile"], #"{"userId":"me","fields":"emailAddress"}"#)
            address = row["emailAddress"] as? String
        case "googlecalendar":
            let row = try await query(["calendar", "calendarList", "get"], #"{"calendarId":"primary","fields":"id,primary"}"#)
            guard row["primary"] as? Bool == true else { throw failure }
            address = row["id"] as? String
        case "googlecontacts", "googletasks":
            let row = try await query(["people", "people", "get"],
                #"{"resourceName":"people/me","personFields":"emailAddresses","sources":["READ_SOURCE_TYPE_PROFILE"],"fields":"emailAddresses(value,metadata(primary,verified))"}"#)
            let emails = row["emailAddresses"] as? [[String: Any]] ?? []
            let primary = emails.filter { ($0["metadata"] as? [String: Any])?["primary"] as? Bool == true }
            guard primary.count == 1, (primary[0]["metadata"] as? [String: Any])?["verified"] as? Bool == true else { throw failure }
            address = primary[0]["value"] as? String
        default:
            let row = try await query(["drive", "about", "get"], #"{"fields":"user(emailAddress)"}"#)
            address = (row["user"] as? [String: Any])?["emailAddress"] as? String
        }
        guard let email = address?.lowercased(), email.utf8.count <= 320,
              email.wholeMatch(of: #/[^\s/@]+@[^\s/@]+/#) != nil, signedIn == nil || signedIn == email
        else { throw failure }
        return email
    }

    private func query(_ command: [String], _ params: String) async throws -> [String: Any] {
        try await run(command + ["--format", "json", "--params", params])
    }

    // gws prints a consent URL to stderr and listens on a random localhost port.
    private func authorizationURL(_ line: String, scopes: Set<String>) -> URL? {
        guard line.hasPrefix("https://accounts.google.com/o/oauth2/auth?") ||
                line.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"),
              let components = URLComponents(string: line), components.fragment == nil,
              let items = components.queryItems, Set(items.map(\.name)).count == items.count else { return nil }
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard fields["response_type"] == "code", fields["client_id"]?.hasSuffix(".apps.googleusercontent.com") == true,
              let callback = fields["redirect_uri"], let port = URLComponents(string: callback)?.port,
              (1...65535).contains(port), callback == "http://localhost:\(port)" || callback == "http://127.0.0.1:\(port)",
              let scope = fields["scope"] else { return nil }
        let requested = Set(scope.split(whereSeparator: { $0 == " " || $0 == "+" }).map(String.init))
        let allowed = scopes.union(["openid", Self.prefix + "userinfo.email", Self.prefix + "userinfo.profile"])
        guard scopes.isSubset(of: requested), requested.isSubset(of: allowed) else { return nil }
        return components.url
    }

    private func run(_ arguments: [String], scopes: Set<String> = [], present: Present? = nil) async throws -> [String: Any] {
        let process = Process(), output = Pipe(), prompt = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ["HOME": Self.home, "PATH": Self.bins.joined(separator: ":"), "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = present == nil ? FileHandle.nullDevice : prompt.fileHandleForWriting
        for pipe in [output, prompt] {
            guard fcntl(pipe.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw URLError(.cannotOpenFile) }
        }
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(present == nil ? 30 : 240))
        var result = Data(), messages = Data(), opened = false
        repeat {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            let finished = !process.isRunning
            try drain(output, into: &result)
            if let present {
                try drain(prompt, into: &messages)
                if !opened, let end = messages.lastIndex(of: 10) {
                    for value in String(decoding: messages[..<end], as: UTF8.self).split(separator: "\n") {
                        let line = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("https://") else { continue }
                        guard !finished, let url = authorizationURL(line, scopes: scopes) else { throw URLError(.badURL) }
                        try Task.checkCancellation()
                        await present(url)
                        opened = true
                        break
                    }
                }
            }
            if finished { break }
            try await Task.sleep(for: .milliseconds(80))
        } while true
        guard process.terminationStatus == 0, present == nil || opened,
              let response = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
              response["error"] == nil else { throw URLError(.userAuthenticationRequired) }
        return response
    }

    private func drain(_ pipe: Pipe, into data: inout Data) throws {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count == 0 || (count < 0 && errno == EAGAIN) { return }
            guard count > 0, data.count + count <= 65536 else { throw URLError(.badServerResponse) }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
