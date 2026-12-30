import SwiftUI

func cloudTime(_ stamp: String) -> String {
    let date = (try? Date(stamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
        ?? (try? Date(stamp, strategy: .iso8601))
    return date?.formatted(date: .abbreviated, time: .shortened) ?? stamp
}

func cloudLevel(_ level: Int) -> String {
    switch level {
    case 0: String(localized: "L0 日常")
    case 1: String(localized: "L1 个人")
    case 2: String(localized: "L2 敏感")
    case 3: String(localized: "L3 私密")
    default: String(localized: "未识别")
    }
}

struct CloudRecordBody: View {
    let row: CloudRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: row.title).font(.headline)
            Text("\(row.source) · \(cloudTime(row.createdAt)) · \(cloudLevel(row.level))")
                .font(.caption).foregroundStyle(.secondary)
            if !row.body.isEmpty { Text(verbatim: row.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true) }
            ForEach(row.fields.indices, id: \.self) { index in
                let field = row.fields[index]
                Text(verbatim: field.label + "  " + field.value)
            }
            if let owner = row.subject?.name { Text(String(localized: "相关人  \(owner)")) }
            if let capture = row.capture {
                VStack(alignment: .leading, spacing: 4) {
                    if let url = capture.canonicalURL { Text(verbatim: url) }
                    if let date = capture.capturedAt { Text(cloudTime(date)) }
                    if let key = capture.sessionKey { Text(verbatim: key) }
                    if let ids = capture.messageIds, !ids.isEmpty { Text(verbatim: ids.joined(separator: " · ")) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            if let origin = row.origin { Text(verbatim: origin.display).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

/// Shared between the foreground inbox and the Mac's incoming request panel.
struct CloudApprovalView: View {
    @ObservedObject var cloud: PersonCloud
    let request: CloudReadRequest
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []

    var body: some View {
        review
            .onChange(of: request) { _, _ in selected = [] }
            .onChange(of: request.recordIds.compactMap(cloud.record)) { _, _ in selected = [] }
            .interactiveDismissDisabled(cloud.busy)
    }

    #if os(iOS)
    private var review: some View {
        ConsentSheet(
            origin: "云端读取申请", symbol: "icloud", caller: request.caller, scope: "云端资料",
            purpose: request.purpose, current: cloud.requests.contains(request),
            busy: cloud.busy, error: cloud.errorMessage,
            summary: selected.isEmpty ? "仅允许读取你勾选的内容" : "已选 \(selected.count)/\(request.recordIds.count) 条",
            canAllow: !selected.isEmpty, decline: { decide([]) }, allow: { decide(selected) }
        ) {
            Text(verbatim: [cloud.username, cloudTime(request.createdAt)].filter { !$0.isEmpty }.joined(separator: " · "))
            if let principal = request.principalId {
                Text(verbatim: "连接标识 · " + principal.suffix(8))
            }
            if let query = request.query, !query.isEmpty { Text(verbatim: "关键词「" + query + "」") }
            if let label = request.sessionId { Text(verbatim: "会话 · " + label) }
            if let label = request.hostSessionId { Text(verbatim: "对方提供的会话名 · " + label) }
        } items: {
            ConsentList(disclosure: "包含正文、字段和来源信息。对方可在 5 分钟内领取一次。") {
                ForEach(request.recordIds, id: \.self) { id in
                    Divider()
                    if let row = cloud.record(id) {
                        ConsentItem(
                            id: id, title: row.title, detail: cloudLevel(row.level) + " · " + row.source,
                            locked: row.level >= 2 && !cloud.enrolled,
                            busy: cloud.busy, selected: $selected
                        ) { CloudRecordBody(row: row) }
                    } else {
                        Label("资料已不可用", systemImage: "doc.badge.ellipsis")
                            .foregroundStyle(.secondary).padding(.vertical, 14)
                    }
                }
            }
        }
    }
    #else
    @State private var expanded: Set<String> = []

    private var review: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(String(localized: "云端读取申请"), systemImage: "checkmark.icloud")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(verbatim: request.caller).font(.title2.weight(.semibold))
                    if let principal = request.principalId {
                        let shortID = String(principal.suffix(8))
                        Text(String(localized: "连接标识  \(shortID)")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim: request.purpose).lineSpacing(3)
                    if let query = request.query { Text(String(localized: "关键词  \(query)")) }
                    Text("\(cloud.username) · \(cloudTime(request.createdAt))")
                        .font(.caption).foregroundStyle(.secondary)
                    if let label = request.sessionId {
                        Text(String(localized: "会话  \(label)")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let label = request.hostSessionId {
                        Text(String(localized: "对方提供的会话名  \(label)")).font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    if cloud.requests.contains(request) {
                        ForEach(request.recordIds, id: \.self) { id in
                            if let row = cloud.record(id) { choice(row) }
                            else { Label(String(localized: "资料已不可用"), systemImage: "doc.badge.ellipsis").foregroundStyle(.secondary) }
                        }
                        Text(String(localized: "获准的资料含正文、字段和来源信息，对方可在 5 分钟内领取一次。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "这条申请已失效或已处理。")).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
            if let message = cloud.errorMessage {
                Text(verbatim: message).font(.footnote).foregroundStyle(.secondary).padding(12)
            }
            Divider()
            HStack {
                if cloud.requests.contains(request) {
                    Button(String(localized: "拒绝"), role: .destructive) { decide([]) }
                    Spacer()
                    if cloud.busy { ProgressView().controlSize(.small) }
                    Button(selected.isEmpty ? String(localized: "允许一次") : String(localized: "允许一次（\(selected.count.formatted())）")) { decide(selected) }
                        .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                } else {
                    Spacer()
                    Button(String(localized: "完成")) { dismiss() }
                }
            }.padding(18).disabled(cloud.busy)
        }
        .onChange(of: request) { _, _ in expanded = [] }
    }

    private func choice(_ row: CloudRecord) -> some View {
        let locked = row.level >= 2 && !cloud.enrolled
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if !selected.insert(row.id).inserted { selected.remove(row.id) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: locked ? "lock" : selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected.contains(row.id) ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: row.title).fontWeight(.medium).multilineTextAlignment(.leading)
                        Text("\(cloudLevel(row.level)) · \(row.source)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(cloud.busy || locked)
            .accessibilityValue(selected.contains(row.id) ? String(localized: "已选择") : String(localized: "未选择"))
            if locked { Text(String(localized: "请先在云端访问管理中登记此设备。")).font(.footnote).foregroundStyle(.secondary) }
            DisclosureGroup(String(localized: "查看内容"), isExpanded: Binding(
                get: { expanded.contains(row.id) },
                set: { if $0 { expanded.insert(row.id) } else { expanded.remove(row.id) } }
            )) { CloudRecordBody(row: row).padding(.vertical, 10) }
            .font(.subheadline)
            Divider()
        }
    }

    #endif

    private func decide(_ ids: Set<String>) {
        Task { if await cloud.decide(request, selected: ids) { dismiss() } }
    }
}
