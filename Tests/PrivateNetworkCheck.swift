import Darwin
import Foundation

/// Only synthetic interface records and local JSON, no listener, CLI, VPN, account or credentials.
@main enum PrivateNetworkCheck {
    static func reject(_ operation: () async throws -> Void) async {
        do { try await operation(); preconditionFailure("Unexpected route") } catch {}
    }

    static func main() async throws {
        typealias Network = PersonalHostNetwork
        typealias Local = Network.LocalAddress
        let flags = UInt32(IFF_UP | IFF_RUNNING)
        let lan = Local(address: "192.168.8.21", interface: "en0", flags: flags)!
        let virtual = Local(address: "10.80.4.5", interface: "zt1", flags: flags)!
        let tail = Local(address: "100.80.1.2", interface: "utun5", flags: flags)!
        let interfaces = [lan, virtual, tail]
        let discovery = try Network(status: Data("""
            {"BackendState":"Running","Self":{"TailscaleIPs":["100.80.1.2"]}}
            """.utf8))
        precondition(discovery.address == tail.address)
        for address in ["127.0.0.1", "0.0.0.0", "169.254.1.2", "192.168.01.2", "172.32.2.2",
                        "100.128.0.1", "1.2.3.4", "inbox.local", "::1", "10.80.4.5:443"] {
            precondition(Local(address: address, interface: "en0", flags: flags) == nil)
            await reject { _ = try Network.requireLocal(address, on: interfaces) }
        }
        for invalid in [UInt32(IFF_UP), UInt32(IFF_RUNNING), flags | UInt32(IFF_LOOPBACK)] {
            precondition(Local(address: "172.16.0.5", interface: "en0", flags: invalid) == nil)
        }
        for row in interfaces {
            let fresh = try await Network.inboxAddress(saved: nil, requested: row.address, available: interfaces) {
                fatalError("Explicit IP must not trigger discovery")
            }
            let saved = try await Network.inboxAddress(saved: row.address, requested: nil, available: interfaces) {
                fatalError("Must use saved IP")
            }
            precondition(fresh == row.address && saved == row.address)
            await reject {
                _ = try await Network.inboxAddress(saved: row.address, requested: nil, available: []) {
                    fatalError("Offline must not rediscover")
                }
            }
        }
        let first = try await Network.inboxAddress(saved: nil, requested: nil, available: interfaces) { tail.address }
        precondition(first == tail.address)
        await reject {
            _ = try await Network.inboxAddress(saved: tail.address, requested: lan.address, available: interfaces) {
                fatalError("No silent rebind")
            }
        }
        await reject {
            _ = try Network.requireLocal(lan.address, on: interfaces + [
                Local(address: lan.address, interface: "en9", flags: flags)!])
        }
        await reject { _ = try Network.requireLocal("10.3.4.5", on: interfaces) }
        await reject { _ = try Network.listenerAddress(tail.address) }
        let all = try Network.listenerAddress(nil)
        precondition(all == nil)
        #if PERSONOS_NODE
        try await routes(interfaces)
        #endif
        print("PASS · LAN, virtual and Tailscale IPv4 selection, saved pin, offline and ambiguous route refusal")
    }
}

#if PERSONOS_NODE
private final class FixtureVault: PAConfigurationStore {
    var bytes: Data
    init(_ state: PersonalHostConfiguration) throws { bytes = try JSONEncoder().encode(state) }
    func read() -> Data? { bytes }
    func replace(_ data: Data) { preconditionFailure("An unavailable binding cannot change the stored configuration") }
    func remove() { preconditionFailure("Unexpected removal") }
}

extension PrivateNetworkCheck {
    @MainActor static func routes(_ rows: [PersonalHostNetwork.LocalAddress]) async throws {
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil)
        precondition(PersonalHostNetwork.localAddresses().isEmpty)
        let peer = PersonalHostPeer(id: UUID(), name: "Sender", port: 55001,
                                    key: Data(repeating: 1, count: 32), rights: [.collect])
        for row in rows {
            let state = PersonalHostConfiguration(hosting: true, bindAddress: row.address, peers: [peer])
            let binding = try NodeMain.inboxBinding(state)
            precondition(binding == row.address && PersonalHostWire.accepts(row.address))
            let fixture = try FixtureVault(state)
            let gateway = PersonalHostGateway(vault: fixture, name: "Receiver")
            gateway.resume()
            defer { gateway.lock(stopping: true) }
            for _ in 0..<20 where gateway.issue.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            precondition(gateway.issue == PersonalHostNetwork.offline && gateway.active.isEmpty)
            let setup = ComputerRequest(id: UUID(), name: "New Mac", expires: Date().addingTimeInterval(60),
                                        secret: Data(repeating: 2, count: 32), port: 55002)
            do {
                try await gateway.approve(code: setup.code, rights: [.collect])
                preconditionFailure("Pairing opened an unbound listener")
            } catch let failure as LinkFailure { precondition(failure.reason == PersonalHostNetwork.offline) }
            do {
                try gateway.host(enabled: true, background: false, phone: false, bindAddress: row.address)
                preconditionFailure("An unavailable address was accepted")
            } catch let failure as LinkFailure { precondition(failure.reason == PersonalHostNetwork.offline) }
            precondition(gateway.config.bindAddress == row.address && gateway.config.peers.first?.id == peer.id)
        }
        for address: String? in [nil, "127.0.0.1", "0.0.0.0", "1.2.3.4", "inbox.local"] {
            let state = PersonalHostConfiguration(hosting: true, bindAddress: address, peers: [peer])
            precondition((try? NodeMain.inboxBinding(state)) == nil)
        }
        let elevated = PersonalHostConfiguration(hosting: true, bindAddress: rows[0].address, phoneAdmin: true, peers: [peer])
        precondition((try? NodeMain.inboxBinding(elevated)) == nil)
        print("PASS · real gateway restoration, approval and Node role checks with an offline fixture vault")
    }
}
#endif
