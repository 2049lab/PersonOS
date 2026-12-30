import Foundation
import SwiftUI

@main enum SyncStatusCheck {
    @MainActor static func main() async throws {
        precondition(ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil)
        precondition(SyncNodeSnapshot.helper == nil)
        try FileManager.default.createDirectory(at: NodeMain.root, withIntermediateDirectories: true)
        let inventory = try localInventory()
        try await desktop(inventory)
        try await queue()
        try await reports(inventory)
        try rows()
        print("PASS · isolated sync status")
    }

    private final class MockVault: PAConfigurationStore {
        func read() -> Data? { nil }
        func replace(_ data: Data) { preconditionFailure("Changed a setting") }
        func remove() { preconditionFailure("Removed a setting") }
    }

    @MainActor private static func desktop(_ inventory: SyncInventory) async throws {
        let local = LocalStore()
        let missing = try? await local.sessionPolicyForStatus()
        precondition(missing == nil && !FileManager.default.fileExists(atPath: Library.database.path))
        let db = try SQL(Library.database)
        try db.run("CREATE TABLE policy(key TEXT, value TEXT)")
        try db.run("INSERT INTO policy VALUES ('agents','off')")
        let disabled = try await local.sessionPolicyForStatus()
        precondition(!disabled)
        try db.run("UPDATE policy SET value='on'")
        let enabled = try await local.sessionPolicyForStatus()
        precondition(enabled)
        let host = PersonalHostGateway(vault: MockVault(), local: local, name: "Sample")
        let sync = AgentSync(readSettings: { ([.codex], true) })
        sync.connected = [.codex]
        sync.paused = false
        sync.progress[.codex] = AgentProgress(pending: 7, failed: 1, saved: 4, issue: "Sample")
        let snapshot = DesktopSyncSnapshot(boxID: nil, totals: nil, inventory: inventory, node: nil, date: Date())
        let rows = snapshot.rows(host: host, sync: sync, sending: false)
        precondition(rows.count == 1 && rows[0].stored == 1 && rows[0].pending == nil && rows[0].delivered == nil)
        precondition(rows[0].failure != nil && rows[0].retry != nil && rows[0].failure?.contains("Sample") == false)
        precondition(snapshot.rows(host: host, sync: sync, sending: true).isEmpty)
        sync.paused = true
        precondition(snapshot.rows(host: host, sync: sync, sending: false).first?.retry == nil)
        let access = SyncHostPermissions(PersonalHostReply(acceptsSessions: true, allowsBrowsing: true, readsLibrary: false))
        precondition(access.sessionReading(desktop: true) == true && access.sessionReading(desktop: false) == false)
        let unknown = SyncHostPermissions(PersonalHostReply(acceptsSessions: true))
        precondition(unknown.sessionReading(desktop: true) == nil)
        print("PASS · desktop policy, per-pass progress, retry gating and independent read grants")
    }

    private static func localInventory() throws -> SyncInventory {
        let db = try SQL(Library.database, inMemory: true)
        try db.run("CREATE TABLE originals(id TEXT, source TEXT, channel TEXT, kind TEXT)")
        try db.run("CREATE TABLE policy(key TEXT,value TEXT)")
        try db.run("INSERT INTO originals VALUES ('a','Codex','agents','conversation'),('b','Codex','agents','conversation')")
        try db.run("INSERT INTO originals VALUES ('c','Codex','files','conversation'),('d','Codex','agents','file')")
        try db.run("INSERT INTO policy VALUES ('restore:b','off')")
        let before = try SyncInventory(db)
        precondition(before.stored == [.codex: 1] && before.received.isEmpty)
        let first = UUID(), second = UUID()
        try db.run("CREATE TABLE studio_origins(device TEXT, source TEXT, item TEXT)")
        try db.run("INSERT INTO studio_origins VALUES (?,'same','a'),(?,'same','a'),(?,'same','b')",
                   [first.uuidString, second.uuidString, first.uuidString])
        let after = try SyncInventory(db)
        precondition(after.stored == [.codex: 1] && after.received == [first: [.codex: 1], second: [.codex: 1]])
        print("PASS · local library and distinct incoming devices")
        return after
    }

    private static func queue() async throws {
        let peer = PersonalHostPeer(id: UUID(), name: "Inbox", port: 0, key: Data(repeating: 1, count: 32), rights: [.collect])
        let folder = Library.support.appendingPathComponent("test-queue")
        let box = try PersonalHostOutbox(folder: folder, peer: peer)
        let file = folder.appendingPathComponent("sample.jsonl")
        try Data("sample".utf8).write(to: file)
        let entry = Capture(id: "session-" + Library.hash("session"), kind: "conversation", url: "",
                            title: "Sample", text: "", source: "Codex",
                            turns: [SessionTurn(role: "user", text: "Sample", at: 1770000000)])
        try await box.stage([entry], file: AgentFile(file)!, agent: .codex)
        let waiting = try await box.totals()
        precondition(waiting.pending == [.codex: 1] && waiting.confirmed == 0)
        func report() -> NodeReport {
            NodeReport(transfers: ["codex": SyncTransfer()], sources: ["codex": .init(eligible: 1, staged: 1)])
        }
        var denied = report()
        try await denied.send(box, sources: [.codex]) { request in
            guard case .status = request else { preconditionFailure("Sent after denial") }
            return PersonalHostReply(acceptsSessions: false, readsLibrary: true)
        }
        precondition(denied.connected == true && denied.permissions?.readsLibrary == true)
        precondition(denied.pending == 1 && denied.delivered == 0 && denied.failures == 1)
        var offline = report()
        try await offline.send(box, sources: [.codex]) { _ in throw LinkFailure() }
        precondition(offline.connected == false && offline.pending == 1 && offline.transfers?["codex"]?.sent == 0)
        var incompatible = report()
        try await incompatible.send(box, sources: [.codex]) { _ in throw LinkFailure(PersonalHostWire.incompatible) }
        precondition(incompatible.incompatible == true && incompatible.delivered == 0)
        var paused = report()
        try await paused.send(box, sources: [.claude]) { _ in preconditionFailure("Sent a paused source") }
        precondition(paused.pending == 0 && paused.connected == nil)

        let receipt = PersonalHostReceipt(id: "sample", changed: true)
        let delivery = try await box.next(sources: [.codex])!
        var revision = entry
        revision.turns?.append(SessionTurn(role: "assistant", text: "Another", at: 1770000001))
        try await box.stage([revision], file: AgentFile(file)!, agent: .codex)
        try await box.confirm(delivery, receipt: receipt)
        let changed = try await box.totals()
        precondition(changed.receipts(for: .codex) == 1 && changed.pending == [.codex: 1])
        var retried = report()
        try await retried.send(box, sources: [.codex]) { request in
            if case .status = request { return PersonalHostReply() }
            guard case .upload(let packet) = request, packet.turns.count == 2 else { throw LinkFailure() }
            return PersonalHostReply(receipt: receipt)
        }
        precondition(retried.permissions?.legacy == true && retried.permissions?.readsLibrary == nil)
        precondition(retried.delivered == 1 && retried.pending == 0 && retried.transfers?["codex"]?.sent == 1)
        let old = PersonalHostPeer(id: UUID(), name: "Legacy", port: 0, key: peer.key, rights: [.collect])
        do {
            let db = try SQL(folder.appendingPathComponent(old.id.uuidString + ".sqlite3"))
            try db.run("CREATE TABLE receipts(id TEXT PRIMARY KEY, object TEXT, turns INTEGER, digest TEXT)")
            try db.run("INSERT INTO receipts VALUES ('historical','sample',0,'')")
        }
        let legacy = try await PersonalHostOutbox(folder: folder, peer: old).totals()
        precondition(legacy.unattributed == 1 && legacy.confirmed == 1)
        precondition(legacy.receipts(for: .claude) == nil && legacy.receipts(for: .codex) == nil)
        let other = PersonalHostPeer(id: UUID(), name: "Other", port: 0, key: peer.key, rights: [.collect])
        let separate = try await PersonalHostOutbox(folder: folder, peer: other).totals()
        precondition(separate.confirmed == 0 && separate.pending.isEmpty)
        print("PASS · pending revisions, denial, outage, incompatible host, retry, legacy receipts and host isolation")
    }

    private static func reports(_ inventory: SyncInventory) async throws {
        let root = NodeMain.root
        let file = root.appendingPathComponent("status.json")
        let now = Date()
        func load() -> SyncNodeSnapshot? {
            SyncNodeSnapshot.load(folder: root, config: NodeSettings.file, now: now)
        }
        precondition(load() == nil)
        try NodeReport.Role(mode: "inbox", devices: 2).save()
        precondition(load()?.inboxDevices == 2 && load()?.settings == nil)
        try NodeReport.Role(mode: "node", devices: 0).save()
        let id = UUID()
        let settings = NodeSettings(host: "inbox.local", sources: ["codex", "claude"],
                                    folders: [.init(id: id, path: "/example", enabled: true, exclude: [])],
                                    connections: ["wechat"])
        try settings.save()
        precondition(load()?.settings?.selected.count == 4 && load()?.report == nil)
        var report = NodeReport(hostHash: Library.hash(settings.host),
            permissions: SyncHostPermissions(PersonalHostReply(acceptsSessions: true, readsLibrary: false, acceptsFiles: true)),
            transfers: ["codex": SyncTransfer(sent: 1, pending: 2, confirmed: 5), "wechat": SyncTransfer(sent: 1)],
            folders: [id.uuidString: .init(eligible: 13, staged: 2, pending: 3, delivered: 10)],
            lastPass: now, sources: ["codex": .init(eligible: 45, staged: 3), "claude": .init(rejected: 1)],
            delivered: 15, pending: 5, connected: true, failures: 1)
        func save() throws { try JSONEncoder().encode(report).write(to: file, options: .atomic) }
        try save()
        let snapshot = load()!
        let rows = snapshot.sources(inventory: inventory)
        precondition(rows[0].stored == 1 && rows[0].delivered == 5 && rows[0].pending == 2 && rows[0].readable == false)
        precondition(rows[1].failure != nil && rows[1].pending == nil && rows[1].delivered == nil)
        precondition(rows[2].stored == nil && rows[2].detail != nil && rows[2].delivered == nil)
        precondition(rows[3].stored == nil && rows[3].delivered == 10 && rows[3].pending == 3)
        let ran = await snapshot.retry()
        precondition(!ran)
        report.connected = false
        try save()
        precondition(load()?.permissions == nil && load()?.sources(inventory: nil).first?.readable == nil)
        report.connected = true
        report.lastPass = now.addingTimeInterval(-3600)
        try save()
        precondition(load()?.issue != nil && load()?.permissions == nil)
        report.lastPass = now
        report.hostHash = Library.hash("other.local")
        try save()
        precondition(load()?.report == nil && load()?.issue != nil && NodeReport.read().lastPass == nil)
        report.hostHash = nil
        try save()
        precondition(load()?.report?.pending == 5 && load()?.sources(inventory: nil).first?.pending == nil)
        report.pending = -1
        try save()
        precondition(load()?.report == nil && load()?.issue != nil)
        try Data(repeating: 32, count: 65_537).write(to: file)
        precondition(load()?.report == nil && load()?.issue != nil)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: NodeSettings.file)
        precondition(load()?.report == nil && load()?.issue != nil)
        try Data(#"{"host":"inbox.local","interval":"5m","sources":["codex","codex"]}"#.utf8).write(to: NodeSettings.file)
        precondition(load()?.settings == nil && load()?.issue != nil)
        try Data(#"{"host":"inbox.local","interval":"5m","sources":[],"clips":"new"}"#.utf8).write(to: NodeSettings.file)
        try FileManager.default.removeItem(at: file)
        let clips = """
            {"lastPass":\(now.timeIntervalSinceReferenceDate),"hostHash":"\(Library.hash("inbox.local"))",
             "delivered":1,"pending":2,"failures":0,"sources":{},
             "clips":{"scope":"new","eligible":3,"pending":2,"confirmed":1,"sent":1,"errors":0}}
            """
        try Data(clips.utf8).write(to: file)
        let clip = load()?.sources(inventory: nil).first
        precondition(clip?.id == "clips" && clip?.stored == 3 && clip?.delivered == 1 && clip?.readable == nil)
        print("PASS · Node role, reports, source counters, stale or changed hosts, invalid settings, links and oversized input")
    }

    @MainActor private static func rows() throws {
        var attempts = 0
        var item = SyncStatusSource(id: "clips", title: "剪藏", failure: "待重试", retry: { attempts += 1 })
        item.retryIfEnabled()
        let active = item
        item.enabled = false
        item.retryIfEnabled()
        precondition(attempts == 1)
        precondition(SyncStatusSource.duplicates(in: [active, active]) == ["剪藏"])
        precondition(SyncStatusSource.duplicates(in: [active, item]).isEmpty)
        precondition(SyncSourceTable.grant(nil) == "未知" && SyncSourceTable.grant(false) == "未授权")
        let old = try JSONDecoder().decode(PersonalHostReply.self, from: Data(#"{"wire":1,"name":"Inbox"}"#.utf8))
        precondition(SyncHostPermissions(old).legacy && old.allowsBrowsing == nil)
        if ProcessInfo.processInfo.environment["PERSONOS_STATUS_SNAPSHOT"] == "1" {
            let rows = [SyncStatusSource(id: "codex", title: "Codex", stored: 124, pending: 7, delivered: 98, readable: true),
                        SyncStatusSource(id: "claude", title: "Claude Code", stored: 12, pending: 0, delivered: 12, readable: false),
                        active]
            let renderer = ImageRenderer(content: SyncSourceTable(rows: rows).frame(width: 656)
                .padding(24).background(POS.posSurfacePaper).foregroundStyle(Color.ink))
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw LinkFailure("Missing offscreen render") }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try data?.write(to: URL(fileURLWithPath: ".build/sync-status.png"))
        }
        print("PASS · additional source retry, paused source, duplicates and unknown read grants")
    }
}
