import SwiftUI

/// Receipts can have matching IDs on the two services. Keep the exact origin for navigation.
enum AuditEvent: Identifiable {
    case mac(LinkedAudit)
    case cloud(CloudDelivery)

    var id: String {
        switch self {
        case .mac(let item): "mac:" + item.id
        case .cloud(let item): "cloud:" + item.id
        }
    }

    var date: Date? {
        switch self {
        case .mac(let item): Date(timeIntervalSince1970: item.created)
        case .cloud(let item):
            CloudTimestamp.parse(item.createdAt)
        }
    }

    struct Day: Identifiable {
        let id: Date?
        let rows: [AuditEvent]
    }

    static func grouped(mac: [LinkedAudit], cloud: [CloudDelivery], grant: String? = nil,
                        calendar: Calendar = .current) -> [Day] {
        let events = mac.filter { grant == nil || $0.grantID == grant }.map(Self.mac)
            + (grant == nil ? cloud.map(Self.cloud) : [])
        let dated = events.map { (event: $0, date: $0.date) }.sorted {
            if $0.date == $1.date { return $0.event.id < $1.event.id }
            return ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
        let days = Dictionary(grouping: dated) { $0.date.map(calendar.startOfDay(for:)) }
        return days.keys.sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) }.map {
            Day(id: $0, rows: days[$0, default: []].map(\.event))
        }
    }
}

/// The phone keeps returned titles and requester details only in the unlocked session.
struct AccessFeed<Queue: View>: View {
    let hasPending: Bool
    let hasNotice: Bool
    @ViewBuilder let queue: () -> Queue

    private struct Source: Equatable {
        let device: UUID
        let reachable: Bool
        let requests: [String]
    }

    @Environment(PhoneSession.self) private var session
    @EnvironmentObject private var cloud: PersonCloud
    @State private var entries: [LinkedAudit] = []
    @State private var grant: String?
    @State private var error: String?
    @State private var pending = true
    @State private var requestID = UUID()

    var body: some View {
        let groups = AuditEvent.grouped(mac: entries, cloud: cloud.deliveries, grant: grant)
        let source = Source(device: session.device, reachable: session.connectionError == nil,
                            requests: session.requests.map(\.id))
        List {
            queue()
            if let error { Label(error, systemImage: "wifi.slash").foregroundStyle(.secondary).font(.callout) }
            if grant != nil {
                Button("仅看这次授权", systemImage: "xmark.circle.fill") { grant = nil }
                    .accessibilityLabel("显示全部审计记录")
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.rows) { event in receipt(event).listRowBackground(Color.clear) }
                } header: {
                    if let day = group.id { PhoneDayHeader(day: day) } else { Text("日期未知") }
                }
            }
            if pending && groups.isEmpty && !hasPending { ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .overlay {
            if !hasPending && !hasNotice && groups.isEmpty && !pending && error == nil && grant == nil {
                PhoneEmptyState(title: "暂无授权申请").allowsHitTesting(false)
            }
        }
        .onChange(of: session.device) { _, _ in entries = []; grant = nil }
        .task(id: source) { await load() }
        .refreshable {
            await session.refresh()
            if cloud.signedIn { await cloud.refresh() }
            await load()
        }
    }

    @ViewBuilder private func receipt(_ event: AuditEvent) -> some View {
        switch event {
        case .mac(let item):
            NavigationLink {
                AuditDetail(entry: item, related: entries, reload: { await load() }) { grant = $0 }
            } label: {
                AccessRow(purpose: item.purpose, caller: item.client + "（自报）", origin: session.mac?.name ?? "Mac",
                          identity: item.identity,
                          state: .receipt(outcome: item.outcome, label: item.resultLabel, date: event.date))
            }
        case .cloud(let item):
            NavigationLink {
                List {
                    LabeledContent("领取方") { Text(verbatim: item.caller) }
                    LabeledContent("领取时间", value: cloudTime(item.createdAt))
                    if let id = item.sessionId { LabeledContent("会话") { Text(verbatim: id) } }
                    Text(verbatim: item.detail)
                    Section("领取的资料") {
                        ForEach(item.recordIds, id: \.self) { id in
                            Text(verbatim: cloud.record(id)?.title ?? "已删除 · " + String(id.suffix(8)))
                        }
                    }
                }.navigationTitle("云端领取").navigationBarTitleDisplayMode(.inline)
            } label: {
                AccessRow(purpose: item.detail, caller: item.caller, origin: "PersonOS 云",
                          state: .receipt(outcome: "已领取", label: "已领取 \(item.recordIds.count) 条", date: event.date))
            }
        }
    }

    private func load() async {
        let device = session.device, fetch = UUID()
        requestID = fetch
        pending = false
        error = nil
        guard let mac = session.mac, session.connectionError == nil else { entries = []; return }
        pending = true
        defer { if requestID == fetch { pending = false } }
        do {
            let requested = try await mac.history()
            guard !Task.isCancelled, session.device == device, requestID == fetch else { return }
            entries = requested.sorted { $0.created > $1.created }
        } catch {
            guard !Task.isCancelled, session.device == device, requestID == fetch else { return }
            entries = []
            self.error = error.localizedDescription
        }
    }
}

extension LinkedAudit {
    var time: String {
        Date(timeIntervalSince1970: created).formatted(date: .abbreviated, time: .standard)
    }
}

private struct AuditDetail: View {
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let entry: LinkedAudit
    let related: [LinkedAudit]
    let reload: () async -> Void
    let filter: (String) -> Void
    @State private var reviewing: Int?
    @State private var active: Bool?
    @State private var checking = false
    @State private var issue: String?
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                LabeledContent("请求方（自报）") { Text(verbatim: entry.client) }
                if let identity = entry.identity, !identity.isEmpty {
                    LabeledContent("已验证凭据") { Text(verbatim: identity) }
                }
                LabeledContent("处理结果", value: entry.resultLabel)
                LabeledContent("处理设备", value: entry.device)
                LabeledContent("时间", value: entry.time)
            }
            if let grantID = entry.grantID {
                Section("限时授权") {
                    if entry.outcome == "自动允许" {
                        Label("命中既有授权", systemImage: "clock.badge.checkmark")
                    }
                    if let expires = entry.expires {
                        LabeledContent("设定的到期时间") {
                            Text(Date(timeIntervalSince1970: expires), format: .dateTime.year().month().day().hour().minute().second())
                        }
                    }
                    LabeledContent("授权标识") { Text(verbatim: grantID).font(.caption.monospaced()).textSelection(.enabled) }
                    let count = related.filter { $0.grantID == grantID && $0.outcome == "自动允许" }.count
                    Button("查看同一授权 · 近期自动允许 \(count) 次") {
                        filter(grantID)
                        dismiss()
                    }
                    if let issue {
                        Text(verbatim: issue).foregroundStyle(.secondary)
                        Button("重新检查") { Task { await checkGrant(grantID) } }
                    } else if checking {
                        ProgressView()
                    } else if let active {
                        if active {
                            Button("结束授权", role: .destructive) { confirm = true }
                        } else { Text("授权已结束").foregroundStyle(.secondary) }
                    }
                }
            }
            Section("申请") {
                Text(verbatim: entry.purpose)
                LabeledContent("范围", value: ItemScope(rawValue: entry.scope)?.name ?? entry.scope)
                if !entry.query.isEmpty { LabeledContent("关键词") { Text(verbatim: entry.query) } }
            }
            if !entry.titles.isEmpty {
                Section {
                    ForEach(entry.titles.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: entry.titles[index].isEmpty ? "无标题" : entry.titles[index])
                            if entry.canReview == true, let mac = session.mac, session.connectionError == nil {
                                Button(reviewing == index ? "收起" : "核对摘录") {
                                    reviewing = reviewing == index ? nil : index
                                }.buttonStyle(.borderless).font(.subheadline)
                                if reviewing == index {
                                    VerifiedExcerpt { try await mac.review(receipt: entry.id, position: index) }
                                        .font(.subheadline)
                                }
                            }
                        }.padding(.vertical, 4)
                    }
                } header: {
                    if let count = entry.characters {
                        Text("获准资料 · 正文 \(count) 字")
                    } else { Text("获准资料") }
                } footer: {
                    Text("允许表示已授权，无法确认申请方是否收到。")
                }
            }
        }
        .task(id: entry.grantID) {
            guard let id = entry.grantID else { return }
            await checkGrant(id)
            while active == true && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                await checkGrant(id)
            }
        }
        .confirmationDialog("结束限时授权？", isPresented: $confirm, titleVisibility: .visible) {
            Button("结束授权", role: .destructive) {
                if let id = entry.grantID { Task { await checkGrant(id, revoke: true) } }
            }
        } message: { Text("后续读取需要重新申请。已发出的副本无法收回。") }
        .navigationTitle("审计详情").navigationBarTitleDisplayMode(.inline)
        .onChange(of: session.connectionError) { _, error in if error != nil { dismiss() } }
        .onChange(of: session.device) { _, _ in dismiss() }
    }

    private func checkGrant(_ id: String, revoke: Bool = false) async {
        guard !checking, let mac = session.mac else { return }
        checking = true
        defer { checking = false }
        issue = nil
        do {
            if revoke {
                try await mac.revokeGrant(id: id)
                active = false
                await reload()
            } else {
                let grants = try await mac.grants()
                guard session.mac?.key == mac.key, !Task.isCancelled else { return }
                active = grants.contains { $0.id == id && $0.expires > Date().timeIntervalSince1970 }
            }
        } catch {
            active = nil
            issue = revoke ? "无法确认撤销结果，请刷新后核对。" : "暂时无法确认授权状态。"
        }
    }
}
