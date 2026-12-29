import Charts
import HealthKit
import SwiftUI

struct HealthSettings: View {
    @Environment(PhoneSession.self) private var session
    let connection: HealthConnection

    var body: some View {
        List {
            if HKHealthStore.isHealthDataAvailable() {
                if !connection.configured {
                    Section {
                        Button {
                            Task { await connection.authorize() }
                        } label: {
                            HStack {
                                Label("连接 Apple 健康", systemImage: "heart")
                                Spacer()
                                if connection.busy { ProgressView() }
                            }
                        }.disabled(connection.busy)
                    } footer: {
                        Text("在系统授权页选择允许 PersonOS 读取的健康与运动数据。")
                    }
                }
                if !connection.progress.enabled.isEmpty { sync }
                if let message = connection.failure { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if !connection.progress.enabled.isEmpty {
                    if !connection.problems.isEmpty {
                        Section("暂未完成") {
                            Text(connection.problems.joined(separator: "、")).foregroundStyle(.secondary)
                            Button("重试") { connection.restart() }.disabled(connection.running || connection.busy)
                        }
                    }
                    Section("健康记录") {
                        ForEach(groups, id: \.self) { group in
                            let types = connection.connected.filter { $0.group == group }
                            NavigationLink {
                                List(types) { type in
                                    NavigationLink(type.title) { PhoneHealthHistory(connection: connection, type: type) }
                                }.navigationTitle(group)
                            } label: {
                                Text(group)
                            }
                        }
                    }
                    Section {
                        if connection.progress.connects(session.journalPeer) {
                            Button("重新读取历史") { connection.reloadHistory() }.disabled(connection.busy || connection.running)
                        }
                        Button("断开 Apple 健康", role: .destructive) { connection.pause(disconnect: true) }.disabled(connection.busy)
                    } footer: {
                        Text("在「健康 → 头像 → App → PersonOS」中更改系统权限。断开后，Mac 上的记录需单独清除。")
                    }
                }
            } else {
                ContentUnavailableView("此设备不支持 Apple 健康", systemImage: "heart.slash")
            }
        }
        .navigationTitle("Apple 健康")
    }

    private var groups: [String] {
        connection.connected.reduce(into: []) { if !$0.contains($1.group) { $0.append($1.group) } }
    }

    @ViewBuilder private var sync: some View {
        if let mac = session.mac {
            let enabled = connection.progress.connects(mac.journalPeer)
            Section {
                Toggle("同步到 Mac", isOn: Binding(get: { enabled }, set: { on in
                    if on { connection.enableSync(peer: mac.journalPeer) }
                    else { connection.pause() }
                })).disabled(connection.busy)
                if enabled {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(mac.name).lineLimit(1)
                            Spacer()
                            if !connection.running {
                                Button("立即同步") { connection.restart() }
                                    .buttonStyle(.borderless).disabled(connection.busy)
                            }
                        }
                        if connection.running || connection.waiting || connection.progress.batch.completed > 0 {
                            let batch = connection.progress.batch
                            ProgressView(value: Double(batch.completed), total: Double(batch.total))
                                .progressViewStyle(.linear)
                                .accessibilityLabel("健康同步进度")
                                .accessibilityValue("已完成 \(batch.completed) 项，共 \(batch.total) 项")
                            HStack {
                                Text(connection.waiting ? "等待直连，恢复后自动同步" : connection.status).lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(batch.completed)/\(batch.total) 项 · \(batch.changes.formatted()) 条")
                                    .monospacedDigit()
                            }.font(.caption).foregroundStyle(.secondary)
                        } else if let date = connection.progress.lastSync {
                            Text("上次完成 \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                } else {
                    LabeledContent("配对设备", value: mac.name)
                }
            } footer: {
                Text(enabled ? "手机在前台时自动增量同步，断线后从上次进度继续。" : "将允许读取的记录（含运动路线）加密直传到这台 Mac，不提供给 AI 或云空间。")
            }
        } else {
            Section {
                LabeledContent("同步到 Mac", value: "未配对")
            } footer: { Text("可在「设备与设置」中配对 Mac。") }
        }
    }
}

private struct PhoneHealthHistory: View {
    let connection: HealthConnection
    let type: PhoneHealthType
    @State private var rows: [HealthReading]?
    @State private var message: String?
    @State private var loading = false

    var body: some View {
        List {
            if loading { ProgressView() }
            if let message { Text(message).foregroundStyle(.secondary) }
            if let rows {
                if rows.isEmpty {
                    ContentUnavailableView("暂无可读取的记录", systemImage: "heart",
                                           description: Text("请在 Apple 健康中检查记录和读取权限。"))
                } else {
                    if rows.count > 1, let unit = rows.first?.unit, rows.first?.number != nil {
                        Section("最近读数 · \(unit)") {
                            Chart(rows.reversed()) { row in
                                if let n = row.number {
                                    PointMark(x: .value("时间", row.date), y: .value("读数", unit == "%" ? n * 100 : n))
                                }
                            }.frame(height: 160).padding(.vertical, 8)
                        }
                    }
                    ForEach(rows) { row in
                        NavigationLink {
                            List {
                                HealthRowDetails(row: row)
                            }.navigationTitle(type.title)
                        } label: { HealthRowLabel(row: row) }
                    }
                }
            }
        }
        .navigationTitle(type.title)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        message = nil
        do {
            let values = try await type.recent(connection.store)
            if !Task.isCancelled { rows = values }
        } catch { message = "暂时无法读取此项目。" }
    }
}
