import Foundation

/// Only an authenticated status reply can supply these flags. Do not persist
/// a peer, its address, or any arbitrary reply text in a Node report.
struct SyncHostPermissions: Codable, Sendable {
    let acceptsSessions, allowsBrowsing, readsLibrary, acceptsFiles, acceptsConnections: Bool?

    init(_ status: PersonalHostReply) {
        acceptsSessions = status.acceptsSessions
        allowsBrowsing = status.allowsBrowsing
        readsLibrary = status.readsLibrary
        acceptsFiles = status.acceptsFiles
        acceptsConnections = status.acceptsConnections
    }

    var legacy: Bool { acceptsSessions == nil && allowsBrowsing == nil && readsLibrary == nil }

    /// A read grant alone cannot attest to visibility of a paused channel.
    func sessionReading(desktop: Bool) -> Bool? {
        let grant = desktop ? allowsBrowsing : readsLibrary
        if grant == false { return false }
        return acceptsSessions == true ? grant : nil
    }
}

struct SyncTransfer: Codable, Sendable {
    var sent = 0
    var pending: Int?
    var confirmed: Int?
}

/// Counts in the open local library, never file counts or copies staged in
/// an encrypted queue. A session received from two peers counts once locally.
struct SyncInventory: Sendable {
    var stored = [LocalAgent: Int]()
    var received = [UUID: [LocalAgent: Int]]()

    init(_ db: SQL) throws {
        let agents = Dictionary(uniqueKeysWithValues: LocalAgent.allCases.map { ($0.name, $0) })
        let visible = """
            originals.channel='agents' AND originals.kind='conversation'
            AND NOT EXISTS (SELECT 1 FROM policy WHERE key='restore:'||originals.id AND value='off')
            """
        for row in try db.run("SELECT source, count(*) AS n FROM originals WHERE \(visible) GROUP BY source") {
            if let agent = agents[row["source"]] { stored[agent] = Int(row["n"]) }
        }
        guard try !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='studio_origins'").isEmpty else { return }
        for row in try db.run("""
            SELECT device, originals.source AS agent, count(DISTINCT item) AS n
            FROM studio_origins JOIN originals ON originals.id=item
            WHERE \(visible) GROUP BY device, originals.source
            """) {
            guard let id = UUID(uuidString: row["device"]), let agent = agents[row["agent"]] else { continue }
            received[id, default: [:]][agent] = Int(row["n"])
        }
    }
}

/// IDs are stable across desktop and Node (e.g. "codex", "clips"). Unknown
/// evidence stays nil. Never put a path, record, or raw peer error in a row.
struct SyncStatusSource: Identifiable {
    let id: String
    let title: String
    var stored: Int?
    var pending: Int?
    var delivered: Int?
    var readable: Bool?
    var failure: String?
    var enabled = true
    var retry: (@MainActor () -> Void)?
    var detail: String?

    static func duplicates(in rows: [Self]) -> [String] {
        var seen = Set<String>(), duplicate = Set<String>()
        for row in rows where row.enabled && !seen.insert(row.id).inserted { duplicate.insert(row.title) }
        return duplicate.sorted()
    }

    @MainActor func retryIfEnabled() {
        if enabled { retry?() }
    }
}

extension PersonalHostGateway {
    /// Integration point for additional, independently authorized queues.
    /// Supply only this pairing's rows. Retrying must recheck the current grant.
    func additionalSyncSources(for peer: PersonalHostPeer) -> [SyncStatusSource] {
        guard current, config.upstream?.id == peer.id else { return [] }
        let id = peer.id
        let retry: @MainActor () -> Void = { [weak self] in
            guard let self, self.current, self.config.upstream?.id == id else { return }
            self.client.flush()
        }
        var rows = PersonalHostSource.allCases.compactMap { source -> SyncStatusSource? in
            guard let selection = peer.sourceSelections?[source], selection.scope != .off else { return nil }
            let status = client.sourceStatus[source]
            let value = status?.scope == selection.scope ? status : nil
            let issue = value?.issue ?? ""
            return SyncStatusSource(id: "desktop." + source.rawValue, title: source.title, stored: value?.local,
                                    pending: value?.pending, delivered: value?.confirmed,
                                    failure: issue.isEmpty ? nil : issue, retry: retry)
        }
        if peer.clipScope != nil {
            let clips = clipStatus[id]
            rows.append(SyncStatusSource(id: "clips", title: String(localized: "浏览器手动剪藏"),
                                         stored: clips?.confirmed == nil ? nil : clips?.eligible,
                                         pending: clips?.pending, delivered: clips?.confirmed,
                                         failure: clips?.issue?.message, retry: retry))
        }
        return rows
    }
}

struct DesktopSyncSnapshot {
    let boxID: ObjectIdentifier?
    let totals: PersonalHostOutbox.Totals?
    let inventory: SyncInventory?
    let node: SyncNodeSnapshot?
    let date: Date

    @MainActor static func load(_ host: PersonalHostGateway) async -> Self {
        let box = host.client.box
        async let queue = try? box?.totals()
        async let inventory = try? host.local.syncInventory()
        async let node = SyncNodeSnapshot.current()
        return await Self(boxID: box.map(ObjectIdentifier.init), totals: queue, inventory: inventory, node: node, date: Date())
    }

    @MainActor func rows(host: PersonalHostGateway, sync: AgentSync, sending: Bool) -> [SyncStatusSource] {
        let client = host.client
        let peer = host.config.upstream
        let selected = peer?.sources ?? []
        let counts = boxID == client.box.map(ObjectIdentifier.init) ? totals : nil
        let permissions = client.recentPermissions(at: date)
        return LocalAgent.allCases.compactMap { agent in
            let active = sync.connected.contains(agent)
            let routed = selected.contains(agent)
            let pausedQueue = !routed && (counts?.pending[agent] ?? 0) > 0
            let stored = inventory?.stored[agent, default: 0]
            if sending {
                guard routed || pausedQueue || counts?.delivered[agent] != nil else { return nil }
            } else {
                guard !routed, active || (stored ?? 0) > 0 else { return nil }
            }
            let enabled = active && !sync.paused && (!sending || routed)
            let progress = sync.progress[agent]
            var row = SyncStatusSource(id: agent.id, title: agent.name, stored: stored, enabled: enabled)
            if sending {
                row.pending = counts?.pending[agent, default: 0]
                row.delivered = counts?.receipts(for: agent)
                row.readable = permissions?.sessionReading(desktop: true)
                if row.delivered == nil, let known = counts?.delivered[agent] {
                    row.detail = String(localized: "可归属的回执至少 \(known.formatted()) 份")
                }
            }
            if !enabled {
                row.detail = sending && !routed ? String(localized: "已停止发送，原队列保留") : String(localized: "已暂停")
            } else if sending && (peer?.rights.contains(.collect) != true || permissions?.acceptsSessions == false) {
                row.failure = String(localized: "主机未开放会话同步，请检查授权。")
            } else if (progress == nil && sync.discoveries[agent]?.unreadable == true) || progress?.issue == "请检查来源目录与读取权限" {
                row.failure = String(localized: "无法读取来源，请检查目录和文件访问权限。")
            } else if let progress, !progress.issue.isEmpty || progress.failed > 0 {
                row.failure = progress.failed > 0 ? String(localized: "\(progress.failed.formatted()) 份处理失败，请检查原件与权限。") : String(localized: "未完成同步，请检查来源后重试。")
            } else if sending && client.failedSources.contains(agent) {
                row.failure = String(localized: "主机未确认接收，原件仍在队列中。")
            } else if sync.again.contains(agent) || progress?.scanning == true {
                row.detail = String(localized: "等待检查")
            } else if let remaining = progress?.pending, remaining > 0 {
                row.detail = String(localized: "待处理 \(remaining.formatted()) 份")
            }
            if enabled, row.failure != nil, !sync.again.contains(agent), !client.syncing || !sending {
                let id = peer?.id
                row.retry = { [weak host, weak sync] in
                    guard let host, host.current, host.config.upstream?.id == id,
                          (host.config.upstream?.sources.contains(agent) == true) == sending,
                          let sync, sync.connected.contains(agent), !sync.paused else { return }
                    sync.enqueue(agent)
                    if sending { host.client.flush() }
                }
            }
            return row
        }
    }
}

extension PersonalHostClient {
    /// A new heartbeat normally arrives every 45 seconds. A stalled upload or
    /// a clock change must not leave a stale grant looking current.
    func recentPermissions(at now: Date) -> SyncHostPermissions? {
        guard connected, let lastContact, (-1...100).contains(now.timeIntervalSince(lastContact)) else { return nil }
        return permissions
    }
}
