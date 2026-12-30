import Combine
import Foundation

/// One bounded writer per destination. A new file commit only wakes this loop,
/// never starts another upload of the same item.
@MainActor final class PersonalHostClient: ObservableObject {
    weak var gateway: PersonalHostGateway?
    @Published private(set) var connected = false
    @Published private(set) var issue = ""
    @Published private(set) var pending = 0
    @Published private(set) var lastContact: Date?
    @Published private(set) var permissions: SyncHostPermissions?
    @Published private(set) var syncing = false
    @Published private(set) var failedSources = Set<LocalAgent>()
    private(set) var box: PersonalHostOutbox?
    private var refresh: Task<Void, Never>?
    private var upload: Task<Void, Never>?
    private var epoch = UUID()
    private var dirty = false
    private var peer: PersonalHostPeer?
    private static let outboxIssue = "待同步队列无法打开，将自动重试。"
    var queueUnavailable: Bool { issue == Self.outboxIssue }

    private nonisolated static func openOutbox(_ peer: PersonalHostPeer) throws -> PersonalHostOutbox {
        try PersonalHostOutbox(folder: Library.support.appendingPathComponent("Studio"), peer: peer)
    }

    func start(_ destination: PersonalHostPeer?) {
        guard let destination, peer == nil else { return }
        peer = destination
        // Keep the route in effect immediately. Collection waits for flush() to
        // open the queue off the main actor, including on the first unlock.
        flush()
        refresh = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.flush()
            }
        }
    }

    func stop() {
        epoch = UUID()
        refresh?.cancel()
        refresh = nil
        upload?.cancel()
        peer = nil
        box = nil
        upload = nil
        dirty = false
        lastContact = nil
        permissions = nil
        syncing = false
        failedSources = []
        issue = ""
        pending = 0
        connected = false
    }

    func flush() {
        guard let peer, let gateway, gateway.current else { return }
        guard upload == nil else { dirty = true; return }
        dirty = false
        let token = epoch
        syncing = true
        upload = Task { [weak self] in
            guard let self, token == self.epoch, !Task.isCancelled else { return }
            defer {
                if token == epoch {
                    upload = nil
                    syncing = false
                    if dirty && connected { flush() }
                }
            }
            if peer.rights.contains(.collect), box == nil {
                // An open can outlive a lock or a change of pairing. Only the
                // current session may publish the queue and wake its sources.
                do {
                    let opened = try await Task.detached(priority: .utility) { try Self.openOutbox(peer) }.value
                    guard token == epoch, !Task.isCancelled, gateway.current else { return }
                    box = opened
                    gateway.refreshSources()
                } catch {
                    guard token == epoch, !Task.isCancelled else { return }
                    connected = false
                    issue = Self.outboxIssue
                    return
                }
            }
            do {
                let count = try await box?.count() ?? 0
                guard epoch == token else { return }
                pending = count
                let status = try await peer.call(.status)
                guard token == epoch else { return }
                connected = true
                lastContact = Date()
                permissions = SyncHostPermissions(status)
                failedSources = []
                issue = ""
                guard let box, count > 0 else { return }
                guard status.acceptsSessions != false else {
                    issue = "主机未开放会话同步，请检查设备授权和会话权限。"
                    return
                }
                var after = 0
                for index in 0..<32 {
                    guard try await gateway.local.agentsAllowed() else { issue = "已暂停同步"; return }
                    let enabled = try await gateway.local.activeAgents().intersection(peer.sources)
                    guard let item = try await box.next(sources: enabled, after: after) else { break }
                    guard token == epoch, gateway.current else { return }
                    after = Int(item.seq) ?? 0
                    do {
                        guard let receipt = try await peer.call(.upload(item.packet)).receipt else { throw LinkFailure() }
                        try await box.confirm(item, receipt: receipt)
                    } catch let error as LinkFailure {
                        guard token == epoch else { return }
                        failedSources.insert(item.packet.agent)
                        issue = error.reason
                        let updated = try await peer.call(.status)
                        guard token == epoch else { return }
                        permissions = SyncHostPermissions(updated)
                        lastContact = Date()
                        if updated.acceptsSessions == false { break }
                    }
                    if index == 31 && issue.isEmpty { dirty = true }
                }
                let left = try await box.count()
                guard token == epoch else { return }
                pending = left
            } catch {
                guard token == epoch else { return }
                connected = false
                permissions = nil
                if let failure = error as? LinkFailure {
                    issue = failure.reason == PersonalHostWire.incompatible
                        ? PersonalHostWire.incompatible : "主机暂不可用，待同步内容保留在本机。"
                } else { issue = Self.outboxIssue }
            }
        }
    }
}
