import Foundation

/// Revisit the source at each scan. Only opaque cursors, item hashes and
/// acknowledgements persist here. Removing access prevents queued reads.
extension NodeReport {
    mutating func mirror(_ source: String, peer: PersonalHostPeer) async throws {
        var totals = Source()
        var transfer = SyncTransfer()
        defer {
            sources[source] = totals
            failures += totals.rejected
            transfer.sent = totals.staged
            transfers?[source] = transfer
        }
        guard let grant = peer.connectionApprovals?[source], peer.rights == [.collect] else {
            totals.rejected = 1
            return
        }
        do {
            try NodeConnections.check(source, fingerprint: grant)
            let db = try SQL(NodeMain.root.appendingPathComponent(peer.id.uuidString + ".connections.sqlite3"))
            try db.run("CREATE TABLE IF NOT EXISTS confirms(source TEXT, item TEXT, digest TEXT, PRIMARY KEY(source,item))")
            try db.run("CREATE TABLE IF NOT EXISTS cursors(scope TEXT PRIMARY KEY, token TEXT)")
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
                    let packet = PersonalHostConnectionPacket(source: source, id: Library.hash(doc.id),
                                                        title: doc.title, text: doc.text, modified: doc.modified)
                    try packet.validate()
                    let digest = packet.digest
                    let old = try db.run("SELECT digest FROM confirms WHERE source=? AND item=?", [source, packet.id])
                    if old.first?["digest"] == digest { totals.skipped += 1; continue }
                    let request = PersonalHostCall.connection(packet)
                    let bytes = try JSONEncoder().encode(request).count
                    guard bytes <= remaining else { pending += 1; return }
                    remaining -= bytes
                    if !ready {
                        let status = try await peer.call(.status)
                        permissions = SyncHostPermissions(status)
                        guard status.acceptsConnections == true else {
                            totals.rejected += 1
                            return
                        }
                        ready = true
                    }
                    try Task.checkCancellation()
                    try NodeConnections.check(source, fingerprint: grant, revision: page.revision)
                    guard let receipt = try await peer.call(request).fileReceipt,
                          receipt.committed, receipt.id == packet.id, receipt.digest == digest else {
                        totals.rejected += 1
                        return
                    }
                    try db.run("INSERT OR REPLACE INTO confirms VALUES(?,?,?)", [source, packet.id, digest])
                    totals.staged += 1
                    if connected == nil { connected = true }
                }
                guard let next = page.next else {
                    try db.run("DELETE FROM cursors WHERE scope=?", [scope])
                    break
                }
                guard next != after, next.utf8.count <= 256 else { throw LinkFailure("Invalid continuation.") }
                try db.run("INSERT OR REPLACE INTO cursors VALUES(?,?)", [scope, next])
                after = next
            }
            transfer.confirmed = Int(try db.run("SELECT COUNT(*) AS n FROM confirms WHERE source=?", [source]).first?["n"] ?? "")
            delivered += transfer.confirmed ?? 0
        } catch is CancellationError { throw CancellationError() }
        catch {
            if (error as? LinkFailure)?.reason == PersonalHostWire.incompatible { incompatible = true }
            totals.rejected += 1
        }
    }
}
