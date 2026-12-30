import Foundation

/// The same private binding governs one-time approval, the persistent listener and all peers.
/// Only the explicitly requested bind operation may move a paired inbox to a different address.
extension NodeMain {
    enum InboxChange {
        case accept(String, String?)
        case bind(String)
        case devices([String])
    }

    static func inboxBinding(_ state: PersonalHostConfiguration) throws -> String {
        guard state.hosting, state.upstream == nil, !state.phoneAdmin,
              state.peers.allSatisfy({ $0.rights == [.collect] }),
              let address = state.bindAddress, LinkedMac.acceptsPrivateHost(address)
        else { throw LinkFailure("Invalid receiver configuration. A private IPv4 address is required.") }
        return address
    }

    static func interfaces() {
        let rows = PersonalHostNetwork.localAddresses()
        if rows.isEmpty { print("  No active LAN, ZeroTier or Tailscale private IPv4 address.") }
        for row in rows { print("  " + row.title) }
    }

    @MainActor static func inboxCommand(_ args: [String]) async throws {
        let operation: InboxChange
        if args == ["bind"] {
            let address = try inboxBinding(paired())
            let online = (try? PersonalHostNetwork.requireLocal(address)) != nil
            print("  Inbox   /   " + address + (online ? " · available" : " · offline, no fallback"))
            return
        } else if args.first == "bind", args.count == 2 {
            operation = .bind(try PersonalHostNetwork.requireLocal(args[1]))
        } else if args == ["accept"] || (args.count == 3 && args[0] == "accept" && args[1] == "--bind") {
            let requested = args.count == 3 ? try PersonalHostNetwork.requireLocal(args[2]) : nil
            operation = .accept(try readRequest(), requested)
        } else if args.first == "devices" {
            operation = .devices(args)
        } else { throw LinkFailure("Use interfaces, accept [--bind <private-ip>] or bind [<private-ip>].") }
        let lock = try NodeLogin.lock()
        defer { try? lock.close() }
        try await maintainInbox(operation)
    }

    /// Caller holds login.lock. Check access and resolve the address before interrupting a live job.
    @MainActor static func maintainInbox(_ operation: InboxChange) async throws {
        let existing = try vault.read().map { try JSONDecoder().decode(PersonalHostConfiguration.self, from: $0) }
        let saved = try existing.map(inboxBinding)
        let address: String?
        switch operation {
        case let .accept(code, requested):
            _ = try ComputerRequest.parse(code)
            address = try await PersonalHostNetwork.inboxAddress(saved: saved, requested: requested) {
                try await PersonalHostNetwork.discover().address
            }
        case let .bind(requested):
            guard saved != nil else { throw LinkFailure("Pair an inbox first.") }
            address = try PersonalHostNetwork.requireLocal(requested)
            if address == saved { return }
        case .devices: address = nil
        }
        let job = NodeLogin.isolated ? nil : try NodeLogin.job()
        let paused = try job?.pauseInbox()
        var before: Data?
        do {
            if paused != nil, try job?.idle() != true { throw LinkFailure("接收端正在退出，请稍后重试。") }
            try await withServiceLock {
                switch operation {
                case let .devices(args): try devices(args)
                case let .accept(code, _):
                    guard let address else { throw LinkFailure(PersonalHostNetwork.offline) }
                    try await approveInbox(code, address: address, fresh: existing == nil)
                case .bind:
                    guard let original = try vault.read(), let address else { throw LinkFailure("Pair an inbox first.") }
                    var state = try JSONDecoder().decode(PersonalHostConfiguration.self, from: original)
                    guard try inboxBinding(state) == saved else { throw LinkFailure("Inbox changed. Check the address again.") }
                    state.bindAddress = try PersonalHostNetwork.requireLocal(address)
                    try vault.replace(JSONEncoder().encode(state))
                    before = original
                }
            }
            if let paused { try job?.resumeInbox(paused) }
        } catch {
            // Restore the old binding even if the reconfigured login item failed to load.
            if let before { try vault.replace(before) }
            if let paused { try job?.resumeInbox(paused) }
            throw error
        }
    }

    /// An expired first request must not leave a half-configured service in the Keychain.
    private final class PendingInbox: PAConfigurationStore {
        private var data: Data?
        func read() throws -> Data? { data }
        func replace(_ data: Data) throws { self.data = data }
        func remove() throws { data = nil }
    }

    @MainActor private static func approveInbox(_ code: String, address: String, fresh: Bool) async throws {
        let request = try ComputerRequest.parse(code)
        let store: any PAConfigurationStore = fresh ? PendingInbox() : try vault
        let gateway = PersonalHostGateway(vault: store)
        gateway.resume()
        defer { gateway.lock(stopping: true) }
        guard gateway.issue.isEmpty, fresh || gateway.config.bindAddress == address else {
            throw LinkFailure("Check the saved inbox configuration.")
        }
        try gateway.host(enabled: true, background: false, phone: false, bindAddress: address)
        try await gateway.approve(code: code, rights: [.collect])
        while request.expires > Date() {
            if gateway.seen[request.id] != nil {
                if fresh {
                    guard try vault.read() == nil, let data = try store.read() else { throw LinkFailure("Inbox changed.") }
                    try vault.replace(data)
                }
                try NodeActivity.devices(gateway.config.peers)
                try NodeReport.Role(mode: "inbox", devices: gateway.config.peers.count).save()
                try await Task.sleep(for: .milliseconds(500))
                return
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw LinkFailure("No confirmation from node.")
    }
}
