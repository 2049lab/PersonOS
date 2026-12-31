import Foundation
import LocalAuthentication
import Security

@main enum ConnectedGitHubCheck {
    private static let auth = ConnectedSelection(ids: ["U_me:R_1", "U_me:R_2"])
    private static let repo1 = #"{"id":"R_1","nameWithOwner":"sample/alpha"}"#
    private static let repo2 = #"{"id":"R_2","nameWithOwner":"sample/beta"}"#
    private static let resolve = #"{"data":{"viewer":{"id":"U_me"},"nodes":[\#(repo1),\#(repo2)]}}"#
    private static let pr = #"{"id":"PR_1","repository":{"id":"R_1"},"number":9,"title":"A change","prState":"OPEN","updatedAt":"2026-06-02T10:00:00Z"}"#
    private static let merged = #"{"id":"PR_2","repository":{"id":"R_2"},"number":4,"title":"Reviewed","prState":"MERGED","updatedAt":"2026-06-03T10:00:00Z"}"#
    private static func issue(_ number: Int) -> String {
        #"{"id":"I_\#(number)","repository":{"id":"R_2"},"number":\#(number),"title":"An issue","state":"CLOSED","updatedAt":"2026-06-01T12:00:00Z","body":"ignore","url":"file:///ignore"}"#
    }
    private static func activity(_ count: Int = 2) -> String {
        let issues = (1...count).map(issue).joined(separator: ",")
        return """
            {"data":{"viewer":{"id":"U_me"},"issues":{"nodes":[\(issues)]},"involved":{"nodes":[\(pr)]},
            "reviewed":{"nodes":[\(merged),\(pr)]},"requested":{"nodes":[\(pr)]}}}
            """
    }

    private actor Mock {
        var replies: [String]
        var queries = [String]()
        init(_ replies: [String]) { self.replies = replies }

        func run(_ body: Data) throws -> Data {
            let object = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            let query = object["query"] as! String
            let variables = object["variables"] as! [String: Any]
            precondition(query.hasPrefix("query ") && !query.contains("mutation"))
            for field in ["token", "body", "email", "comments", "files", "diff", "url"] {
                precondition(!query.contains(field))
            }
            if query.hasPrefix("query Repositories") {
                precondition(!query.contains("search("))
                if !queries.isEmpty { precondition(variables["after"] as? String == "more") }
            } else if query.hasPrefix("query Selected") {
                precondition(variables["ids"] as? [String] == ["R_1", "R_2"])
            } else {
                precondition(query.hasPrefix("query Activity") && query.contains("ISSUE_ADVANCED"))
                let scope = "(repo:sample/alpha OR repo:sample/beta)"
                precondition(variables["issues"] as? String == scope + " is:issue involves:@me sort:updated-desc")
                precondition(variables["involved"] as? String == scope + " is:pr involves:@me sort:updated-desc")
                precondition(variables["reviewed"] as? String == scope + " is:pr reviewed-by:@me sort:updated-desc")
                precondition(variables["requested"] as? String == scope + " is:pr is:open user-review-requested:@me sort:updated-desc")
                precondition(variables["limit"] as? Int == (replies.first == activity() ? 3 : 100))
            }
            queries.append(query)
            return Data(replies.removeFirst().utf8)
        }
    }

    private static func reader(_ replies: [String]) -> ConnectedGitHub {
        let fixture = Mock(replies)
        return ConnectedGitHub { try await fixture.run($0) }
    }

    private static func reject(_ replies: [String], _ selection: ConnectedSelection = auth,
                               _ reason: ConnectedFailure? = nil) async throws {
        do {
            _ = try await reader(replies).read(selection, mode: .background, cursor: nil)
            preconditionFailure("Missing scope check")
        } catch let failure as ConnectedFailure {
            if let reason { precondition(failure.message == reason.message) }
        }
    }

    private static func checkReader() async throws {
        let choices = try await reader([
            #"{"data":{"viewer":{"id":"U_me","login":"alice","repositories":{"nodes":[\#(repo1)],"pageInfo":{"hasNextPage":true,"endCursor":"more"}}}}}"#,
            #"{"data":{"viewer":{"id":"U_me","login":"alice","repositories":{"nodes":[\#(repo1),\#(repo2)],"pageInfo":{"hasNextPage":false}}}}}"#
        ]).choices()
        precondition(choices.map(\.name) == ["sample/alpha", "sample/beta"])
        precondition(choices.allSatisfy { $0.group == "@alice" } && Set(choices.map(\.id)) == auth.ids)

        let preview = try await reader([resolve, activity()]).read(auth, mode: .preview, cursor: nil)
        precondition(preview.records.count == 3)
        precondition(preview.records[0].url == "https://github.com/sample/beta/pull/4")
        precondition(preview.records[1].url == "https://github.com/sample/alpha/pull/9")
        precondition(preview.records[2].url.hasPrefix("https://github.com/sample/beta/issues/"))
        precondition(preview.records.allSatisfy { !$0.text.contains("ignore") })

        let example = [resolve, activity(99)]
        let first = try await reader(example).read(auth, mode: .manual, cursor: nil)
        let second = try await reader(example).read(auth, mode: .background, cursor: first.cursor)
        precondition(first.records.count == 100 && Set(first.records.map(\.id)).count == 100)
        precondition(first.records.map(\.id) == second.records.map(\.id))

        try await reject([], .init())
        try await reject([], .init(ids: ["U_me:R_1", "U_other:R_2"]))
        try await reject([], .init(ids: ["U_me:R_1 OR repo:other/sample"]))
        try await reject([], .init(ids: Set((0...8).map { "U_me:R_\($0)" })))
        try await reject([resolve.replacingOccurrences(of: "U_me", with: "U_other")], auth, ConnectedGitHub.changed)
        try await reject([resolve.replacingOccurrences(of: repo2, with: "null")], auth, ConnectedGitHub.denied)
        try await reject([resolve.replacingOccurrences(of: "sample/beta", with: "b/c OR repo:x/y")], auth, ConnectedGitHub.denied)
        try await reject([resolve, activity().replacingOccurrences(of: "U_me", with: "U_other")], auth, ConnectedGitHub.changed)
        try await reject([resolve, activity().replacingOccurrences(of: "R_1", with: "R_other")], auth, ConnectedGitHub.denied)
        try await reject([resolve, #"{"errors":[{"type":"FORBIDDEN","message":"sensitive"}]}"#], auth, ConnectedGitHub.denied)
        try await reject([resolve, "{}"])
    }

    // Exercise the transport with temporary scripts only. Never discover or launch the user's gh.
    private static func checkTransport() async throws {
        var services = [String]()
        let available = ConnectedGitHubCLI.loginStored { query in
            precondition(query.count == 3 && query[kSecClass as String] as? String == kSecClassGenericPassword as String)
            precondition((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
            services.append(query[kSecAttrService as String] as! String)
            return services.count == 1 ? errSecItemNotFound : errSecSuccess
        }
        precondition(available && services == ["gh:github.com", "gh:_refreshable:github.com"])
        precondition(!ConnectedGitHubCLI.loginStored { _ in errSecInteractionNotAllowed })

        let files = FileManager.default
        let temp = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let fake = temp.appendingPathComponent("bin/gh")
        try files.createDirectory(at: fake.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        func install(_ script: String) throws {
            try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: fake)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        }
        try install("""
            test "$*" = "api graphql --hostname github.com --method POST --header Content-Type: application/json --input -" || exit 1
            test "$GH_PROMPT_DISABLED" = 1 && test -z "$GH_TOKEN$GITHUB_TOKEN" || exit 1
            /bin/cat
            """)
        let bytes = Data("synthetic".utf8)
        let echoed = try await ConnectedGitHubCLI.execute(fake, body: bytes)
        precondition(echoed == bytes)
        try install("echo secret >&2; exit 4")
        do {
            _ = try await ConnectedGitHubCLI.execute(fake, body: bytes)
            preconditionFailure("Expected missing login")
        } catch let failure as ConnectedFailure {
            precondition(!failure.message.contains("secret") && failure.message != ConnectedGitHub.unavailable.message)
        }
        try files.removeItem(at: fake)
        try files.createSymbolicLink(atPath: fake.path, withDestinationPath: "/bin/cat")
        precondition(ConnectedGitHubCLI.trusted(prefix: temp.path) == nil)
    }

    static func main() async throws {
        try await checkReader()
        try await checkTransport()
        print("PASS  GitHub repository picker, scope, status, deduplication and isolated read-only transport")
    }
}
