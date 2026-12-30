import Foundation

/// A bounded, aggregate-only activity trail for users who open the TUI after a job.
enum NodeActivity {
    private static let file = NodeMain.root.appendingPathComponent("activity.json")

    static func record(_ report: NodeReport) {
        guard let date = report.lastPass else { return }
        let staged = report.sources.values.reduce(0) { $0 + $1.staged }
            + (report.folders ?? [:]).values.reduce(0) { $0 + $1.staged }
        let row = NodeScanRecord(date: date, delivered: report.delivered, pending: report.pending,
                                 failures: report.failures, staged: staged, connected: report.connected)
        var history = [NodeScanRecord]()
        if let bytes = try? Data(contentsOf: file), bytes.count <= NodeSettings.maxBytes,
           let old = try? JSONDecoder().decode([NodeScanRecord].self, from: bytes) {
            history = Array(old.prefix(NodeScanRecord.limit - 1))
        }
        history.insert(row, at: 0)
        do { try JSONEncoder().encode(history).write(to: file, options: .atomic) }
        catch { FileHandle.standardError.write(Data("Cannot update local activity history.\n".utf8)) }
    }

    static func devices(_ peers: [PersonalHostPeer]) throws {
        let rows = peers.map {
            NodePeerInfo(id: $0.id.uuidString,
                         name: NodeSettings.printable($0.name, limit: 256) ? $0.name : "Mac",
                         allowFiles: $0.acceptsFiles == true, allowConnections: $0.acceptsConnections == true,
                         readsLibrary: $0.readsLibrary == true, allowClips: $0.acceptsClips == true)
        }
        let file = NodeMain.root.appendingPathComponent("devices.json")
        try JSONEncoder().encode(rows).write(to: file, options: .atomic)
    }

    static func clear() throws {
        for name in ["status.json", "activity.json", "devices.json", "approvals.json"] {
            let url = NodeMain.root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }
}
