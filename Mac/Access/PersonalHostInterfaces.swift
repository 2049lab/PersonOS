import Darwin
import Foundation

extension PersonalHostNetwork {
    /// Use the address assigned by macOS. A virtual interface name is not proof of a VPN provider.
    struct LocalAddress: Identifiable, Hashable, Sendable {
        let address: String
        let interface: String
        var id: String { interface + "/" + address }
        var title: String { address + " · " + interface }

        init?(address: String, interface: String, flags: UInt32) {
            let up = UInt32(IFF_UP | IFF_RUNNING)
            guard flags & up == up, flags & UInt32(IFF_LOOPBACK) == 0,
                  LinkedMac.acceptsPrivateHost(address), !interface.isEmpty else { return nil }
            self.address = address
            self.interface = interface
        }
    }

    static func localAddresses() -> [LocalAddress] {
        let environment = ProcessInfo.processInfo.environment
        if environment["PERSONOS_HOME"] != nil && environment["PERSONOS_TEST_TAILNET"] != "1" { return [] }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var rows = Set<LocalAddress>()
        var next: UnsafeMutablePointer<ifaddrs>? = head
        while let cursor = next {
            let value = cursor.pointee
            next = value.ifa_next
            guard let raw = value.ifa_addr, raw.pointee.sa_family == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard getnameinfo(raw, socklen_t(raw.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0,
                  let row = LocalAddress(address: String(cString: host), interface: String(cString: value.ifa_name),
                                         flags: value.ifa_flags) else { continue }
            rows.insert(row)
        }
        return rows.sorted { $0.id < $1.id }
    }

    static let offline = String(localized: "所选私网地址当前不可用，请连接原网络或重新选择本机地址。不会改用其他接口。")

    /// Persist just the IP, not the ephemeral utun number. An ambiguous address is never selected.
    @discardableResult static func requireLocal(_ address: String, on interfaces: [LocalAddress]? = nil) throws -> String {
        guard LinkedMac.acceptsPrivateHost(address),
              (interfaces ?? localAddresses()).filter({ $0.address == address }).count == 1
        else { throw LinkFailure(offline) }
        return address
    }

    /// Only a desktop host can explicitly choose all interfaces. Check again on listener creation.
    static func listenerAddress(_ address: String?) throws -> String? {
        guard let address else { return nil }
        if address == "127.0.0.1", ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil { return address }
        return try requireLocal(address)
    }

    /// Re-approval cannot silently move existing peers to another network. Only an explicit
    /// bind operation can change the saved address. Tailscale discovery is for first use only.
    static func inboxAddress(saved: String?, requested: String?, available: [LocalAddress]? = nil,
                             discoverTail: () async throws -> String) async throws -> String {
        if let saved, let requested, requested != saved {
            throw LinkFailure(String(localized: "接收地址与原配置不同，请先明确更改接收地址。"))
        }
        let selected: String
        if let address = saved ?? requested { selected = address }
        else {
            let discovered = try await discoverTail()
            guard isTailIP(discovered) else { throw LinkFailure(offline) }
            selected = discovered
        }
        return try requireLocal(selected, on: available)
    }
}
