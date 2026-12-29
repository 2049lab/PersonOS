import Combine
import Foundation

/// One bounded writer per destination. A new file commit only wakes this loop,
/// never starts another upload of the same item.
@MainActor final class StudioClient: ObservableObject {
    weak var gateway: StudioGateway?
    @Published private(set) var connected = false
    @Published private(set) var issue = ""
    @Published private(set) var pending = 0
    @Published private(set) var lastContact: Date?
    private(set) var box: StudioOutbox?
    private var refresh: Task<Void, Never>?
    private var upload: Task<Void, Never>?
    private var epoch = UUID()
    private var dirty = false
    private var peer: StudioPeer?
    private static let outboxIssue = "待同步队列无法打开，将自动重试。"

    private nonisolated static func openOutbox(_ peer: StudioPeer) throws -> StudioOutbox {
        try StudioOutbox(folder: Library.support.appendingPathComponent("Studio"), peer: peer)
    }

    func start(_ destination: StudioPeer?) {
        guard let destination, peer == nil else { return }
        peer = destination
        // Source routing reads the outbox synchronously when a pairing starts.
        if destination.rights.contains(.collect) {
            do { box = try Self.openOutbox(destination) }
            catch { issue = Self.outboxIssue }
        }
        let ready = !destination.rights.contains(.collect) || box != nil
        refresh = Task { [weak self] in
            if ready && !Task.isCancelled { self?.flush() }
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
        upload?.cancel()
        peer = nil
        box = nil
        upload = nil
        lastContact = nil
        issue = ""
        pending = 0
        connected = false
    }

    func flush() {
        guard let peer, let gateway, gateway.current else { return }
        guard upload == nil else { dirty = true; return }
        dirty = false
        let token = epoch
        upload = Task { [weak self] in
            guard let self, token == self.epoch, !Task.isCancelled else { return }
            defer {
                if token == epoch {
                    upload = nil
                    if dirty && connected { flush() }
                }
            }
            if peer.rights.contains(.collect), box == nil {
                // A busy SQLite file can take seconds to open. Only the current pairing
                // may publish the recovered queue and wake sources that skipped it.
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
                _ = try await peer.call(.status)
                guard token == epoch else { return }
                connected = true
                lastContact = Date()
                issue = ""
                guard let box, count > 0 else { return }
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
                        issue = error.reason
                        if case .none = try? await peer.call(.status) { throw error }
                    }
                    if index == 31 && issue.isEmpty { dirty = true }
                }
                let left = try await box.count()
                guard token == epoch else { return }
                pending = left
            } catch {
                guard token == epoch else { return }
                connected = false
                issue = "主机暂不可用，待同步内容保留在本机。"
            }
        }
    }
}
