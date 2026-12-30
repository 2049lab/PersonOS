import SwiftUI

struct SyncStatusRow: View {
    @ObservedObject var host: PersonalHostGateway
    let sync: AgentSync
    @State private var showing = false
    @State private var settings = false

    var body: some View {
        POSFormGroup {
            POSNavigationRow(title: "同步状态", icon: "arrow.triangle.2.circlepath", value: "按主机与来源查看") {
                showing = true
            }
        }
        .onChange(of: host.unlocked) { _, unlocked in if !unlocked { showing = false } }
        .sheet(isPresented: $showing, onDismiss: {
            if settings && host.current { host.presenting = true }
            settings = false
        }) {
            SyncStatusView(host: host, client: host.client, sync: sync) {
                settings = true
                showing = false
            }
        }
    }
}

private struct SyncStatusView: View {
    @ObservedObject var host: PersonalHostGateway
    @ObservedObject var client: PersonalHostClient
    @ObservedObject var sync: AgentSync
    let settings: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: DesktopSyncSnapshot?
    @State private var revision = 0
    @State private var retrying = false
    @State private var retryFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack(spacing: POS.posSpace12) {
                Text("同步状态").font(.posPage)
                Spacer()
                if let date = snapshot?.date {
                    Text("本机刷新于 " + date.formatted(date: .omitted, time: .standard))
                        .monospacedDigit().font(.posMeta).foregroundStyle(Color.hint)
                }
                POSIconButton(symbol: "arrow.clockwise", label: "刷新本机状态") { revision += 1 }
                Button("完成") { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                if host.current, let snapshot {
                    content(snapshot)
                } else { ProgressView().controlSize(.small).padding() }
            }.scrollBounceBehavior(.basedOnSize)
            HStack(spacing: POS.posSpace16) {
                Text("已送达按主机回执统计。异机读取仅表示此配对的读取权限，单条资料仍受共享范围限制。")
                    .font(.posMeta).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("个人主机设置", action: settings).buttonStyle(POSChoice())
            }
        }
        .padding(POS.posSpace24).frame(width: 704, height: 576)
        .background(POS.posSurfacePaper).foregroundStyle(Color.ink).tint(Color.iris)
        .onChange(of: client.syncing) { _, busy in if !busy { revision += 1 } }
        .onChange(of: host.config.upstream?.id) { _, _ in snapshot = nil; revision += 1 }
        .task(id: revision) {
            while host.current && !Task.isCancelled {
                let latest = await DesktopSyncSnapshot.load(host)
                guard host.current, !Task.isCancelled else { return }
                snapshot = latest
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
    }

    private func content(_ state: DesktopSyncSnapshot) -> some View {
        let local = state.rows(host: host, sync: sync, sending: false)
        let desktop = state.rows(host: host, sync: sync, sending: true)
            + (host.config.upstream.map(host.additionalSyncSources) ?? [])
        let nodeRows = state.node?.sources(inventory: state.inventory) ?? []
        let duplicate = SyncStatusSource.duplicates(in: local + desktop + nodeRows)
        return VStack(alignment: .leading, spacing: POS.posSpace20) {
            if !duplicate.isEmpty {
                warning("重复来源 · " + duplicate.joined(separator: "、") + "。请核对桌面与后台的同步目标，只保留需要的来源。")
            }
            if let peer = host.config.upstream {
                desktopSection(peer, state, desktop)
            }
            if let node = state.node { nodeSection(node, nodeRows) }
            if !host.config.peers.isEmpty { receiving(state.inventory) }
            if !local.isEmpty || host.config.upstream == nil && state.node == nil && host.config.peers.isEmpty {
                VStack(alignment: .leading, spacing: POS.posSpace8) {
                    Text("这台 Mac").font(.posSection)
                    if !local.isEmpty {
                        SyncSourceTable(rows: local, localOnly: true)
                    } else {
                        note("暂无同步来源。可在「连接器」选择本机会话，或在「个人主机设置」连接主机。")
                    }
                }
            }
            if !sync.issue.isEmpty && sync.paused {
                HStack {
                    warning("无法读取本机会话设置，请检查资料库后重试。")
                    Button("重试") { sync.refresh() }.buttonStyle(POSChoice())
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, POS.posSpace4)
    }

    private func desktopSection(_ peer: PersonalHostPeer, _ state: DesktopSyncSnapshot,
                                _ rows: [SyncStatusSource]) -> some View {
        let permissions = client.recentPermissions(at: state.date)
        let totals = client.box.map(ObjectIdentifier.init) == state.boxID ? state.totals : nil
        return VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack {
                Text(peer.name).lineLimit(1).font(.posSection)
                note("桌面同步")
                Spacer()
                if let last = client.lastContact { note("上次连接 " + stamp(last)) }
                Button(client.syncing ? "同步中" : client.issue.isEmpty ? "立即同步" : "重试同步") {
                    client.flush()
                }.buttonStyle(POSChoice()).disabled(client.syncing || !host.current)
            }
            if client.issue == PersonalHostWire.incompatible {
                warning("主机版本不兼容，请更新两端的 PersonOS 后重试。")
            } else if client.queueUnavailable || (peer.rights.contains(.collect) && totals == nil && !client.syncing) {
                warning("无法读取本机队列，请检查存储空间和文件权限后重试。")
            } else if !client.connected && !client.issue.isEmpty {
                warning("连接中断，待送内容保留在本机。请检查网络、主机地址和解锁状态。")
            } else if permissions?.legacy == true {
                warning("主机未报告完整权限。请更新主机版本后重新检查。")
            } else if !client.issue.isEmpty && client.failedSources.isEmpty {
                warning("本轮同步未完成，请检查已选来源和主机授权。")
            } else if permissions == nil {
                note("等待主机确认权限")
            } else {
                note("上次连接成功 · 浏览与搜索 " + SyncSourceTable.grant(permissions?.allowsBrowsing))
            }
            if let totals, totals.unattributed > 0 {
                note("会话共 \(totals.confirmed) 份回执，含 \(totals.unattributed) 份没有来源标记的旧回执。")
            }
            if !rows.isEmpty { SyncSourceTable(rows: rows) }
            else { note("此连接尚未选择发送来源。") }
        }
    }

    private func nodeSection(_ node: SyncNodeSnapshot, _ rows: [SyncStatusSource]) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack {
                Text(node.settings?.host ?? "这台 Mac").font(.posSection).lineLimit(1).truncationMode(.middle)
                note(node.inboxDevices == nil ? "后台采集" : "后台接收")
                Spacer()
                if let settings = node.settings, !settings.selected.isEmpty, SyncNodeSnapshot.helper != nil {
                    Button(retrying ? "同步中" : "重试后台同步") {
                        retrying = true
                        retryFailed = false
                        Task {
                            retryFailed = !(await node.retry())
                            retrying = false
                            revision += 1
                        }
                    }.buttonStyle(POSChoice()).disabled(retrying || !host.current)
                }
            }
            if let devices = node.inboxDevices {
                note("已配对 \(devices) 台设备。发送队列和传输结果请在采集端查看。")
            }
            if let issue = node.issue { warning(issue) }
            if let report = node.report {
                let date = stamp(report.lastPass)
                let target = report.hostHash == nil ? " · 目标未知" : ""
                let counts = report.sessionQueueUnavailable == true ? "队列总数未知"
                    : "排队 \(report.pending) · 已送达 \(report.delivered)"
                note("上次报告 \(date)\(target) · \(counts) · 失败 \(report.failures)")
                if report.incompatible == true { warning("版本不兼容，请更新采集端和主机。") }
                else if report.connected == false { warning("上次传输中断，请检查网络、主机状态和上传授权。") }
                else if node.permissions?.legacy == true { warning("主机未报告完整权限，请检查主机版本。") }
                else if report.connected == nil { note("上次扫描未确认连接状态。") }
            } else if node.issue == nil && node.settings != nil { note("等待首次同步报告") }
            if retryFailed { warning("后台同步未完成。若已有任务运行，请稍后刷新再重试。") }
            if !rows.isEmpty {
                SyncSourceTable(rows: rows)
                note(SyncNodeSnapshot.helper == nil ? "如需重试，请在终端运行 personos sync。"
                    : "后台重试会按现有授权检查全部已选来源一次。")
            }
        }
    }

    private func receiving(_ inventory: SyncInventory?) -> some View {
        ForEach(host.config.peers) { peer in
            let active = host.active.contains(peer.id)
            let received = inventory?.received[peer.id] ?? [:]
            let rows = LocalAgent.allCases.compactMap { agent -> SyncStatusSource? in
                guard let count = received[agent] else { return nil }
                return SyncStatusSource(id: agent.id, title: agent.name, stored: count, delivered: count,
                                        readable: active && !sync.paused ? peer.rights.contains(.browse) || peer.readsLibrary == true : nil)
            }
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                HStack {
                    Text(peer.name).font(.posSection).lineLimit(1)
                    note("发送到这台 Mac")
                    Spacer()
                    if !active { note("接收已暂停") }
                    else if let date = host.seen[peer.id] { note("上次访问 " + stamp(date)) }
                    else { note("等待连接") }
                }
                if !rows.isEmpty { SyncSourceTable(rows: rows) }
                else { note("本机暂无可核对的会话接收记录。") }
            }
        }
    }

    private func stamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    private func note(_ text: String) -> some View {
        Text(text).font(.posMeta).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.posControl).foregroundStyle(POS.posTextWarning).fixedSize(horizontal: false, vertical: true)
    }
}

struct SyncSourceTable: View {
    let rows: [SyncStatusSource]
    var localOnly = false

    static func grant(_ value: Bool?) -> String {
        value.map { $0 ? "已授权" : "未授权" } ?? "未知"
    }

    private func count(_ value: Int?) -> String { value?.formatted() ?? "未知" }

    var body: some View {
        POSFormGroup {
            columns("来源", "本机已存", "排队", "已送达", "异机读取")
                .font(.posMeta).foregroundStyle(Color.hint).padding(.vertical, POS.posSpace8)
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    columns(row.title, count(row.stored), count(row.pending), count(row.delivered), Self.grant(row.readable))
                        .font(.posControl).monospacedDigit()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.title + "，本机已存 " + count(row.stored) + (localOnly ? "" :
                            "，排队 " + count(row.pending) + "，已送达 " + count(row.delivered) + "，异机读取 " + Self.grant(row.readable)))
                    if let failure = row.failure {
                        HStack {
                            Text(failure).font(.posMeta).foregroundStyle(POS.posTextWarning)
                            Spacer()
                            if row.enabled && row.retry != nil {
                                Button("重试") { row.retryIfEnabled() }.buttonStyle(POSChoice())
                                    .accessibilityLabel("重试" + row.title)
                            }
                        }
                    } else if let detail = row.detail {
                        Text(detail).font(.posMeta).foregroundStyle(Color.hint)
                    }
                }.padding(.vertical, POS.posSpace12)
            }
        }
    }

    private func columns(_ title: String, _ stored: String, _ pending: String, _ delivered: String, _ read: String) -> some View {
        HStack(spacing: POS.posSpace12) {
            Text(title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Text(stored).frame(width: 94, alignment: .trailing)
            if !localOnly {
                Text(pending).frame(width: 94, alignment: .trailing)
                Text(delivered).frame(width: 94, alignment: .trailing)
                Text(read).frame(width: 76, alignment: .trailing)
            }
        }
    }
}
