import Darwin
import Foundation
import Security

/// Optional arguments: codex|claude and the PID of its running plugin helper.
@main enum VerifiedPluginCheck {
    static func main() throws {
        let path = "/private/tmp/personos-\(UUID().uuidString).sock"
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        precondition(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let size = socklen_t(MemoryLayout.size(ofValue: address))
        let mask = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, size) }
        }
        umask(mask)
        precondition(bound == 0)
        defer { unlink(path) }
        precondition(listen(listener, 1) == 0)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-IB", "-c", """
            import socket, sys
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
                conn.settimeout(10)
                conn.connect(sys.argv[1])
                conn.recv(1)
            """, path]
        try child.run()
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        precondition(poll(&ready, 1, 8_000) > 0)
        let stream = accept(listener, nil, nil)
        precondition(stream >= 0)
        defer { close(stream) }
        let pid = child.processIdentifier
        // A real Apple Python connection is insufficient without its signed launcher.
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout.size(ofValue: token))
        precondition(getsockopt(stream, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0)
        precondition(length == MemoryLayout.size(ofValue: token))
        let attributes: [String: Any] = [kSecGuestAttributePid as String: pid,
                                         kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }]
        var code: SecCode?
        precondition(SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess)
        var python: SecRequirement?
        let expression = #"anchor apple and identifier "com.apple.python3""#
        precondition(SecRequirementCreateWithString(expression as CFString, [], &python) == errSecSuccess)
        precondition(SecCodeCheckValidity(code!, [], python!) == errSecSuccess)
        for plugin in LocalAgent.allCases {
            precondition(!VerifiedPlugin.matches(plugin, pid: pid, socket: stream))
            precondition(!VerifiedPlugin.matches(plugin, pid: pid))
            precondition(!VerifiedPlugin.matches(plugin, pid: -1))
        }
        if CommandLine.arguments.count > 1 {
            let args = CommandLine.arguments
            guard args.count == 3, let plugin = LocalAgent(rawValue: args[1]), plugin.hasPlugin,
                  let live = Int32(args[2]) else { fatalError("Expected codex|claude and a plugin PID") }
            for candidate in LocalAgent.allCases {
                precondition(VerifiedPlugin.matches(candidate, pid: live) == (candidate == plugin))
            }
            precondition(!VerifiedPlugin.matches(plugin, pid: live, socket: stream))
            precondition(!VerifiedPlugin.matches(plugin, pid: live, socket: -1))
            print("PASS · trusted launcher, wrong plugin and swapped socket")
        }
        shutdown(stream, SHUT_RDWR)
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        precondition(!VerifiedPlugin.matches(.codex, pid: pid, socket: stream))
        print("PASS · socket audit token and rejection of unrelated Apple Python")
    }
}
