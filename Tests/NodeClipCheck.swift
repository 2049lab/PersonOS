import Foundation

/// Run with Tests/node-clips.sh. The only network surface is a synthetic
/// responder. The report integration check uses a deliberately invalid address.
@main enum NodeClipCheck {
    private static func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw LocalFailure("Clip check failed: " + label) }
    }

    private static func clip(_ id: String) -> Capture {
        Capture(id: id, kind: "bookmark", url: "https://example.org/" + id,
                title: "Fixture", text: "private-fixture-content", source: "Dia")
    }

    private final class Inbox {
        enum Mode { case denied, offline, wrongDigest, uncommitted, approved }
        var mode = Mode.approved
        var probes = 0
        var uploads = [String]()

        func call(_ request: PersonalHostCall) async throws -> PersonalHostReply {
            switch request {
            case .status:
                probes += 1
                if mode == .offline { throw LinkFailure() }
                return PersonalHostReply(acceptsClips: mode == .denied ? nil : true)
            case .clip(let packet):
                try packet.validate()
                uploads.append(packet.id)
                let digest = mode == .wrongDigest ? "wrong" : packet.digest
                return PersonalHostReply(clipReceipt: .init(id: packet.id, digest: digest,
                                                      committed: mode != .uncommitted, changed: false))
            default: throw LocalFailure("Unexpected RPC")
            }
        }
    }

    static func main() async throws {
        guard let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"], !home.isEmpty else {
            throw LocalFailure("Isolate the test.")
        }
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--clip-inbox"] { try await ClipTransportCheck.inbox(); return }
        if args == ["--clip-transport"] { try await ClipTransportCheck.run(); return }
        if !args.isEmpty {
            guard args == ["status", "--json"] || args == ["clips", "status", "--json"] else {
                throw LocalFailure("Only isolated status checks are supported.")
            }
            await NodeMain.main()
            return
        }
        guard !FileManager.default.fileExists(atPath: Library.support.path) else {
            throw LocalFailure("Start with an empty test home.")
        }
        try FileManager.default.createDirectory(at: NodeMain.root, withIntermediateDirectories: true)
        try NodeReport.Role(mode: "node", devices: 0).save()
        let original = NodeSettings(host: "collector.example.ts.net", sources: ["codex"], interval: "30m",
                                    history: ["codex": .new], folders: [], displayName: "Example", connections: ["wechat"])
        var settings = original
        let inbox = Inbox()
        var peer = PersonalHostPeer(id: UUID(), name: "Example", port: 4040, key: PersonalHostWire.secret(), rights: [.collect])
        let store = try Archive(browserOnly: true)
        try check(try store.allowed("browser"), "browser ping")
        try NodeClips.configure(.new, settings: &settings, peer: &peer)
        try check(peer.clipApproval != nil, "can enable before first clip")
        try NodeClips.configure(nil, settings: &settings, peer: &peer)
        try store.save(clip("old"), channel: "browser")
        try check(settings.clips == nil && peer.clipApproval == nil, "default off")
        try check((try? NodeClips.scope(["clips", "enable", "all"])) == nil, "reject unknown scope")
        try NodeClips.configure(NodeClips.scope(["clips", "enable"]), settings: &settings, peer: &peer)
        try settings.save()
        var roundTrip = try NodeSettings.read()
        try check(roundTrip.clips == .new, "new by default")
        roundTrip.clips = nil
        try check(roundTrip == original, "preserve settings")
        let widened = try await NodeClips.sync(.all, peer: peer, call: inbox.call)
        try check(widened.issue == .approval && inbox.probes == 0, "node.json cannot grant history")
        var old = clip("old")
        old.title = "Edited"
        try store.save(old, channel: "browser")
        for id in ["visit-example", "bookmark-example", "thread-example", "weread-example",
                   "clip-studio-example", "video-clip-studio-example"] {
            try store.save(clip(id), channel: "browser")
        }
        let empty = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        try check(empty.eligible == 0 && empty.pending == 0 && inbox.probes == 0, "exclude prior IDs, visits and relays")
        print("PASS · scoped approval, settings and baseline")

        try store.save(clip("fresh"), channel: "browser")
        let grant = peer.clipApproval
        try NodeClips.configure(.new, settings: &settings, peer: &peer)
        try check(grant == peer.clipApproval, "idempotent enable")
        for mode in [Inbox.Mode.offline, .denied, .wrongDigest, .uncommitted] {
            inbox.mode = mode
            let pass = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
            try check(pass.pending == 1 && pass.confirmed == 0 && pass.errors == 1, "preserve unconfirmed work")
            if mode == .denied { try check(inbox.uploads.isEmpty && pass.issue == .permission, "deny before upload") }
        }
        inbox.mode = .approved
        let retry = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        try check(retry.sent == 1 && retry.pending == 0 && retry.confirmed == 1 && retry.errors == 0, "committed receipt")
        let count = inbox.probes
        let unchanged = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        try check(unchanged.pending == 0 && inbox.probes == count, "no idle network")
        var edited = clip("fresh")
        edited.note = "Second version"
        try store.save(edited, channel: "browser")
        let update = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        try check(update.sent == 1 && update.confirmed == 1 && Set(inbox.uploads) == [Library.hash("fresh")],
                  "confirmed revisions deduplicate by ID")
        try store.setEnabled("browser", false)
        let paused = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        try check(paused.issue == .archive, "paused browser overrides cached revision")
        try store.setEnabled("browser", true)
        print("PASS · offline, denied, uncommitted, retry, update and idle checks")

        try NodeClips.configure(NodeClips.scope(["clips", "enable", "--include-history"]), settings: &settings, peer: &peer)
        let history = try await NodeClips.sync(.all, peer: peer, call: inbox.call)
        try check(history.sent == 1 && history.confirmed == 2 && inbox.uploads.last == Library.hash("old"),
                  "history is explicit")
        try NodeClips.configure(NodeClips.scope(["clips", "disable"]), settings: &settings, peer: &peer)
        try check(peer.clipApproval == nil && settings == original, "disable revokes and preserves other sources")
        try store.save(clip("disabled"), channel: "browser")
        try NodeClips.configure(.new, settings: &settings, peer: &peer)
        var invalid = clip("invalid")
        invalid.kind = "screenshot" // Missing image bytes.
        try store.save(invalid, channel: "browser")
        var oversized = clip("oversized")
        oversized.kind = "screenshot"
        oversized.attachment = "large.png"
        let large = Data(repeating: 0, count: PersonalHostClipPacket.byteLimit + 1)
        try store.save(oversized, channel: "browser", image: large)
        for i in 0..<34 { try store.save(clip("batch-\(i)"), channel: "browser") }
        let first = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        let next = try await NodeClips.sync(.new, peer: peer, call: inbox.call)
        try check(first.eligible == 36 && first.sent <= 32 && first.sent + next.sent == 34, "bounded cursor")
        try check(next.pending == 2 && next.errors == 2 && next.issue == .invalid && next.confirmed == 34,
                  "invalid and oversized clips do not block others")
        let bytes = try Data(contentsOf: NodeMain.root.appendingPathComponent(peer.id.uuidString + ".clips.sqlite3"))
        try check(bytes.range(of: Data("private-fixture-content".utf8)) == nil, "no clip text in receipt store")
        print("PASS · explicit history, disable, bounded continuation and invalid/oversized clip isolation")

        // An empty address fails PersonalHostWire validation locally, before opening a socket.
        var status = NodeSettings(host: "collector.example.ts.net", sources: [])
        var other = PersonalHostPeer(id: UUID(), name: "Example", port: 4040, key: PersonalHostWire.secret(), rights: [.collect])
        try NodeClips.configure(.new, settings: &status, peer: &other)
        try status.save()
        try store.save(clip("pending"), channel: "browser")
        var broken = other
        broken.sources = [.codex]
        var mixed = status
        mixed.sources = ["codex"]
        let blocked = NodeMain.root.appendingPathComponent(other.id.uuidString + ".sqlite3")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        do {
            try await NodeReport.sync(broken, settings: mixed)
            throw LocalFailure("A broken session outbox must fail the scan.")
        } catch is LinkFailure {}
        let partial = NodeReport.read()
        try check(partial.failures == 2 && partial.clips?.pending == 1 && partial.clips?.issue == .offline,
                  "session failure does not mask pending clips")
        try FileManager.default.removeItem(at: blocked)
        do {
            try await NodeReport.sync(other, settings: status)
            throw LocalFailure("Offline sync must report failure.")
        } catch is LinkFailure {}
        let report = NodeReport.read()
        try check(report.clips?.issue == .offline && report.pending == 1 && report.failures == 1, "offline status")
        // A second native host can save while the sender is still waiting on
        // the inbox. Reopen the archive just as another browser request would.
        let later = clip("saved-while-offline")
        let offline = try await NodeClips.sync(.new, peer: other) { request in
            guard case .status = request else { throw LocalFailure("Upload before probe") }
            try Archive(browserOnly: true).save(later, channel: "browser")
            throw LinkFailure()
        }
        try check(offline.issue == .offline && offline.confirmed == 0, "inbox unavailable")
        let local = try Archive(browserOnly: true)
        for id in ["pending", later.id] {
            let copy = try local.get(id, browserOnly: true)
            try check(copy?.text == later.text, "local read independent of inbox receipt")
        }
        let recovered = Inbox()
        let back = try await NodeClips.sync(.new, peer: other, call: recovered.call)
        let idle = try await NodeClips.sync(.new, peer: other, call: recovered.call)
        try check(back.sent == 2 && back.pending == 0 && idle.sent == 0 && idle.confirmed == 2 &&
                  recovered.uploads.sorted() == ["pending", later.id].map { Library.hash($0) }.sorted(),
                  "both offline clips delivered once after recovery")
        print("PASS · local save and read during inbox outage, recovery without duplicate delivery")
        let db = try SQL(NodeMain.root.appendingPathComponent(other.id.uuidString + ".clips.sqlite3"))
        try db.run("UPDATE scopes SET excluded=''")
        let corrupt = try await NodeClips.sync(.new, peer: other, call: inbox.call)
        try check(corrupt.issue == .approval && corrupt.sent == 0, "tampered baseline cannot broaden scope")
    }
}
