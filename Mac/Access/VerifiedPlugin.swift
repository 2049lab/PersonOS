import Darwin
import Foundation
import Security

/// Check the running interpreter and its immediate launcher. This establishes
/// process provenance only. The Python script itself is outside the signature.
enum VerifiedPlugin {
    private static let python = requirement(#"anchor apple and identifier "com.apple.python3""#)
    private static let codex = developerID("codex", team: "2DC432GLL2")
    private static let claude = developerID("com.anthropic.claude-code", team: "Q6L2SF6YDW")

    /// The session worker launches the bundled binary, never a PATH lookup.
    static func signedCodex(at binary: URL) -> Bool {
        var code: SecStaticCode?
        guard let codex, binary.resolvingSymlinksInPath().path == binary.path,
              SecStaticCodeCreateWithPath(binary as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, [], codex) == errSecSuccess
    }

    /// For inspecting a live process. Socket authorization must also bind its audit token.
    static func matches(_ plugin: LocalAgent, pid: Int32) -> Bool {
        matches(plugin, pid: pid, token: nil)
    }

    static func matches(_ plugin: LocalAgent, pid: Int32, socket: Int32) -> Bool {
        var token = audit_token_t()
        let length = socklen_t(MemoryLayout.size(ofValue: token))
        var size = length
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0, size == length else { return false }
        return matches(plugin, pid: pid, token: withUnsafeBytes(of: token) { Data($0) })
    }

    private static func matches(_ plugin: LocalAgent, pid: Int32, token: Data?) -> Bool {
        let launcher: SecRequirement?
        switch plugin {
        case .codex: launcher = codex
        case .claude: launcher = claude
        default: return false
        }
        guard let python, let launcher, let child = ProcessStamp(pid),
              let parent = ProcessStamp(child.parent),
              valid(pid: pid, token: token, requirement: python),
              valid(pid: child.parent, token: nil, requirement: launcher) else { return false }
        // Reject termination, PID reuse or reparenting during either signature check.
        return ProcessStamp(child.parent) == parent && ProcessStamp(pid) == child
    }

    private static func valid(pid: Int32, token: Data?, requirement: SecRequirement) -> Bool {
        var attributes: [String: Any] = [kSecGuestAttributePid as String: pid]
        if let token { attributes[kSecGuestAttributeAudit as String] = token }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func developerID(_ identifier: String, team: String) -> SecRequirement? {
        requirement("""
            anchor apple generic and identifier "\(identifier)"
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
            and certificate leaf[subject.OU] = "\(team)"
            """)
    }

    private static func requirement(_ expression: String) -> SecRequirement? {
        var result: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &result) == errSecSuccess else { return nil }
        return result
    }

    private struct ProcessStamp: Equatable {
        let parent: Int32
        let seconds, microseconds: UInt64

        init?(_ pid: Int32) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_pid == pid, info.pbi_status != SZOMB, info.pbi_uid == getuid(),
                  let ppid = Int32(exactly: info.pbi_ppid) else { return nil }
            parent = ppid
            seconds = info.pbi_start_tvsec
            microseconds = info.pbi_start_tvusec
        }
    }
}
