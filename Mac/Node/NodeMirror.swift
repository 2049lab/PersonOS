import Foundation

/// Revisit the source at each scan. Only opaque cursors, item hashes and
/// acknowledgements persist here. Removing access prevents queued reads.
extension NodeReport {
    mutating func mirror(_ source: String, peer: StudioPeer) async throws {
        var totals = Source()
        var progress = Transfer()
        defer {
            sources[source] = totals
            failures += totals.rejected
            progress.sent = totals.staged
            pending += progress.pending ?? 0
            transfers?[source] = progress
        }
        guard let grant = peer.connectionApprovals?[source], peer.rights == [.collect] else {
            totals.rejected = 1
            return
        }
        do {
            let db = try SQL(NodeMain.root.appendingPathComponent(peer.id.uuidString + ".connections.sqlite3"))
            try db.run("CREATE TABLE IF NOT EXISTS confirms(source TEXT, item TEXT, digest TEXT, PRIMARY KEY(source,item))")
            try db.run("CREATE TABLE IF NOT EXISTS cursors(scope TEXT PRIMARY KEY, token TEXT)")
            // Retain confirmed totals even when a later page fails or exceeds the byte budget.
            delivered += Int(try db.run("SELECT COUNT(*) AS n FROM confirms WHERE source=?", [source]).first?["n"] ?? "") ?? 0
            try NodeConnections.check(source, fingerprint: grant)
            let scope = Library.hash(source + "/" + grant)
            var after = try db.run("SELECT token FROM cursors WHERE scope=?", [scope]).first?["token"]
            var remaining = 8 * 1024 * 1024
            var ready = false
            // Cap CPU and memory even if a large local history is unchanged.
            for _ in 0..<4 {
                try Task.checkCancellation()
                let page = try NodeConnections.page(source, fingerprint: grant, after: after)
                totals.eligible += page.documents.count
                for doc in page.documents {
                    let packet = StudioConnectionPacket(source: source, id: Library.hash(doc.id),
                                                        title: doc.title, text: doc.text, modified: doc.modified)
                    try packet.validate()
                    let digest = packet.digest
                    let old = try db.run("SELECT digest FROM confirms WHERE source=? AND item=?", [source, packet.id])
                    if old.first?["digest"] == digest { totals.skipped += 1; continue }
                    let request = StudioCall.connection(packet)
                    let bytes = try JSONEncoder().encode(request).count
                    // Only this changed version is known to be waiting. The rest
                    // of the page may already have been acknowledged.
                    progress.pending = 1
                    guard bytes <= remaining else { progress.more = true; return }
                    remaining -= bytes
                    if !ready {
                        guard try await peer.call(.status).acceptsConnections == true else {
                            totals.rejected += 1
                            return
                        }
                        ready = true
                    }
                    try Task.checkCancellation()
                    try NodeConnections.check(source, fingerprint: grant, revision: page.revision)
                    let reply = try await peer.call(request)
                    if reply.removed == true {
                        // Explicit deletion is final for this version. Checkpoint the
                        // source cursor immediately so repeats cannot consume every pass.
                        try db.run("INSERT OR REPLACE INTO cursors VALUES(?,?)", [scope, doc.id])
                        totals.skipped += 1
                        progress.pending = 0
                        continue
                    }
                    guard let receipt = reply.fileReceipt,
                          receipt.committed, receipt.id == packet.id, receipt.digest == digest else {
                        totals.rejected += 1
                        return
                    }
                    try db.run("INSERT OR REPLACE INTO confirms VALUES(?,?,?)", [source, packet.id, digest])
                    if old.isEmpty { delivered += 1 }
                    progress.pending = 0
                    totals.staged += 1
                    if connected == nil { connected = true }
                }
                guard let next = page.next else {
                    try db.run("DELETE FROM cursors WHERE scope=?", [scope])
                    progress.pending = 0
                    return
                }
                guard next != after, next.utf8.count <= 256 else { throw LinkFailure("Invalid continuation.") }
                try db.run("INSERT OR REPLACE INTO cursors VALUES(?,?)", [scope, next])
                after = next
            }
            progress.more = true
        } catch is CancellationError { throw CancellationError() }
        catch { totals.rejected += 1 }
    }
}
