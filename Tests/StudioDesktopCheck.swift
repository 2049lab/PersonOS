import Foundation

/// Exercise desktop commands against a paired, offline Mac. Never start a listener or read a real vault.
@MainActor @main enum StudioDesktopCheck {
    private final class Vault: PAConfigurationStore {
        var data: Data?
        func read() -> Data? { data }
        func replace(_ data: Data) { self.data = data }
        func remove() { data = nil }
    }

    static func main() throws {
        let root = Bundle.main.executableURL!.deletingLastPathComponent()
        precondition(Library.support.path == root.appendingPathComponent("library").path)
        let model = PersonModel()
        let vault = Vault()
        let peer = StudioPeer(id: UUID(), name: "Sample Host", port: 1, key: Data(repeating: 0, count: 32),
                              rights: [.browse, .collect], sources: [.codex])
        vault.data = try JSONEncoder().encode(StudioConfiguration(upstream: peer))
        let gateway = StudioGateway(vault: vault, name: "Sample Client")
        gateway.available = { false }
        model.localAccess.studio = gateway
        gateway.resume()
        precondition(gateway.remoteView && gateway.browsing && !gateway.current)

        model.route(.memory)
        model.compose()
        precondition(!gateway.remoteView && model.page == .timeline && !model.showingSearch && model.composeFocus > 0)
        gateway.remoteView = true
        model.quickFind()
        precondition(!gateway.remoteView && model.page == .timeline && model.findFocus > 0)
        precondition(gateway.config.upstream?.sources == [.codex])

        let sync = AgentSync(readSettings: { ([], false) })
        sync.start(model)
        sync.connected = [.codex, .opencode]
        sync.paused = false
        sync.progress = [.codex: AgentProgress(saved: 1), .opencode: AgentProgress(saved: 1)]
        let queued = sync.detail(.codex)
        precondition(queued.contains(peer.name) && queued.contains("队列") && !queued.contains("完成"))
        precondition(sync.detail(.opencode).contains("同步完成"))
        sync.paused = true
        precondition(sync.detail(.codex).contains("暂停"))
        print("PASS  Desktop local writing, local find, host queue and local agent status")
    }
}
