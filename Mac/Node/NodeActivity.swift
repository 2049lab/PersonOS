import Foundation

/// A bounded, aggregate-only activity trail for users who open the TUI after a job.
enum NodeActivity {
    private static let file = NodeMain.root.appendingPathComponent("activity.json")

    // Keep the flat NodeScanRecord shape used by already-installed terminals.
    // Decode the optional fields too so a subsequent scan retains prior timings.
    private struct Entry: Codable {
        struct Details: Codable {
            let elapsedMs: Int?
            let sessionDelivery: NodeReport.SessionDelivery?
        }
        let row: NodeScanRecord
        let details: Details

        init(_ row: NodeScanRecord, report: NodeReport) {
            self.row = row
            details = Details(elapsedMs: report.elapsedMs, sessionDelivery: report.sessionDelivery)
        }

        init(from decoder: Decoder) throws {
            row = try NodeScanRecord(from: decoder)
            details = try Details(from: decoder)
        }

        func encode(to encoder: Encoder) throws {
            try row.encode(to: encoder)
            try details.encode(to: encoder)
        }
    }

    static func record(_ report: NodeReport) {
        guard let date = report.lastPass else { return }
        let staged = report.sources.values.reduce(0) { $0 + $1.staged }
            + (report.folders ?? [:]).values.reduce(0) { $0 + $1.staged }
        let row = NodeScanRecord(date: date, delivered: report.delivered, pending: report.pending,
                                 failures: report.failures, staged: staged, connected: report.connected)
        var history = [Entry]()
        if let bytes = try? Data(contentsOf: file), bytes.count <= NodeSettings.maxBytes,
           let old = try? JSONDecoder().decode([Entry].self, from: bytes) {
            history = Array(old.prefix(NodeScanRecord.limit - 1))
        }
        history.insert(Entry(row, report: report), at: 0)
        do { try JSONEncoder().encode(history).write(to: file, options: .atomic) }
        catch { FileHandle.standardError.write(Data("Cannot update local activity history.\n".utf8)) }
    }

    static func devices(_ peers: [StudioPeer]) throws {
        let rows = peers.map {
            NodePeerInfo(id: $0.id.uuidString,
                         name: NodeSettings.printable($0.name, limit: 256) ? $0.name : "Mac",
                         allowFiles: $0.acceptsFiles == true, allowConnections: $0.acceptsConnections == true,
                         readsLibrary: $0.readsLibrary == true)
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
