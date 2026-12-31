import Foundation

/// Only use a synthetic executable. No Google login, installed gws or browser is needed.
@main @MainActor enum GoogleLoginCheck {
    static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("gws-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let released = root.appendingPathComponent("allow")
        let executable = root.appendingPathComponent("fixture")
        try Data(script.utf8).write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        func client(_ name: String) throws -> HubGoogleLogin {
            let target = root.appendingPathComponent(name)
            try files.linkItem(at: executable, to: target)
            return HubGoogleLogin(executable: target)
        }
        var opens = 0
        let present: HubGoogleLogin.Present = { url in
            precondition(url.host == "accounts.google.com")
            opens += 1
            precondition(files.createFile(atPath: released.path, contents: Data()))
        }
        let scopes = [
            "gmail": "gmail.metadata", "googlecalendar": "calendar.calendarlist.readonly,calendar.events.readonly",
            "googlecontacts": "contacts.readonly,userinfo.email", "googletasks": "tasks.readonly,userinfo.email",
            "googledrive": "drive.metadata.readonly", "googlechat": "chat.messages.readonly,drive.metadata.readonly",
            "googlemeet": "meetings.space.readonly,drive.metadata.readonly",
            "googleclassroom": "classroom.coursework.me.readonly,drive.metadata.readonly",
            "googledocs": "documents.readonly,drive.metadata.readonly",
            "googlesheets": "spreadsheets.readonly,drive.metadata.readonly",
            "googleslides": "presentations.readonly,drive.metadata.readonly"
        ]
        for (slug, suffixes) in scopes {
            let login = try client(slug)
            let reused = try await login.verify(slug, signIn: false, present: nil)
            precondition(HubGoogleLogin.supports(slug) && reused == "test@example.invalid")
            let expected = suffixes.split(separator: ",").map { "https://www.googleapis.com/auth/" + $0 }.joined(separator: " ")
            let email = try await login.verify(slug, signIn: true) { url in
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                precondition(items?.first(where: { $0.name == "scope" })?.value == expected + " openid")
                present(url)
            }
            precondition(email == reused)
            try files.removeItem(at: released)
        }
        precondition(opens == scopes.count && !HubGoogleLogin.supports("unknown"))
        for (name, slug, signIn) in [
            ("unknown", "unknown", true), ("unverified", "googlecontacts", false), ("bademail", "gmail", false),
            ("badhost", "gmail", true), ("badscope", "gmail", true), ("badcallback", "gmail", true),
            ("oversize", "gmail", true), ("mismatch", "gmail", true)
        ] {
            let login = try client(name)
            do {
                _ = try await login.verify(slug, signIn: signIn, present: present)
                preconditionFailure("Unexpected success for " + name)
            } catch is URLError {}
        }
        precondition(opens == scopes.count + 1) // Only the account mismatch should reach consent.
        let slow = try client("slow")
        let task = Task { try await slow.verify("gmail", signIn: false, present: nil) }
        try await Task.sleep(for: .milliseconds(125))
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("Cancelled account check completed")
        } catch is CancellationError {}
        print("PASS  Google CLI scopes, verified accounts, browser handoff, failure and cancellation")
    }

    private static let script = #"""
    #!/bin/sh
    set -eu
    if [ "$1" = auth ]; then
        test "$2" = login && test "$3" = --scopes || exit 1
        scopes=$(printf "%s" "$4" | /usr/bin/sed 's/,/%20/g')
        host=accounts.google.com
        callback=localhost
        case "$0" in
            */badhost) host=accounts.google.com.example.invalid ;;
            */badscope) scopes="$scopes%20https://www.googleapis.com/auth/drive" ;;
            */badcallback) callback=example.invalid ;;
            */oversize) /usr/bin/yes 1234567890123456789 | /usr/bin/head -6000 >&2; exit 1 ;;
        esac
        url="https://$host/o/oauth2/auth?scope=$scopes%20openid&access_type=offline&redirect_uri=http://$callback:41711&response_type=code&client_id=fixture.apps.googleusercontent.com&prompt=select_account+consent"
        printf 'Open this URL in your browser to authenticate:\n\n  %s\n' "$url" >&2
        count=0
        dir=$(/usr/bin/dirname "$0")
        while [ ! -f "$dir/allow" ]; do
            count=$((count + 1))
            test "$count" -lt 100 || exit 1
            /bin/sleep 0.05
        done
        printf '{"status":"success","account":"test@example.invalid"}\n'
        exit 0
    fi
    test "$4" = --format && test "$5" = json && test "$6" = --params || exit 1
    case "$0" in
        */mismatch) echo '{"emailAddress":"other@example.invalid"}'; exit 0 ;;
        */bademail) echo '{"emailAddress":"bad email@example.invalid"}'; exit 0 ;;
        */unverified) echo '{"emailAddresses":[{"value":"test@example.invalid","metadata":{"primary":true,"verified":false}}]}'; exit 0 ;;
        */slow) exec /bin/sleep 15 ;;
    esac
    case "$1 $2 $3" in
        'gmail users getProfile') echo '{"emailAddress":"test@example.invalid"}' ;;
        'calendar calendarList get') echo '{"primary":true,"id":"Test@Example.invalid"}' ;;
        'drive about get') echo '{"user":{"emailAddress":"test@example.invalid"}}' ;;
        'people people get') echo '{"emailAddresses":[{"value":"test@example.invalid","metadata":{"primary":true,"verified":true}}]}' ;;
        *) exit 1 ;;
    esac
    """#
}
