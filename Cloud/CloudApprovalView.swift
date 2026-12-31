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
    #if os(iOS)
    @State private var selected: Set<String> = []

    var body: some View {
        review
            .onChange(of: request) { _, _ in selected = [] }
            .onChange(of: request.recordIds.compactMap(cloud.record)) { _, _ in selected = [] }
            .interactiveDismissDisabled(cloud.busy)
    }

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
    var postpone: (() -> Void)? = nil
    var maximumHeight: CGFloat = 500
    @State private var owner = UUID()
    @State private var details = false
    @State private var expanded: Set<String> = []
    @State private var attempted = false
    private var current: Bool { cloud.requests.contains(request) }
    private var canReview: Bool { cloud.approvalPanel == nil || cloud.approvalPanel == owner }
    private var selection: PersonCloud.ApprovalSelection? {
        guard let selection = cloud.selection, selection.owner == owner,
              selection.request == request else { return nil }
        return selection
    }

    var body: some View {
        ApprovalLayout(maximumHeight: maximumHeight) {
            ApprovalHeading(symbol: "icloud", caption: String(localized: "云端读取申请"),
                            name: current && canReview ? request.caller : nil)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                if !current {
                    Text(String(localized: "这条申请已失效或已处理。"))
                        .foregroundStyle(.secondary).frame(minHeight: 62)
                } else if !canReview {
                    Text(String(localized: "请在悬浮窗中处理云端读取申请。"))
                        .foregroundStyle(.secondary).frame(minHeight: 62)
                } else {
                    disclosure
                    if details { requestDetails }
                    ForEach(request.recordIds, id: \.self) { id in
                        Divider()
                        if let row = cloud.record(id) { choice(row) }
                        else {
                            Label(String(localized: "资料已不可用"), systemImage: "doc.badge.ellipsis")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.bottom, 14)
        } footer: {
            actions
        }
        .disabled(cloud.busy)
        .interactiveDismissDisabled(cloud.busy)
        .onAppear {
            if postpone != nil { cloud.presentApprovalPanel(owner) }
        }
        .onDisappear { cloud.leaveApproval(owner) }
        .onChange(of: request) { _, _ in resetReview() }
        .onChange(of: current) { _, _ in resetReview() }
        .onChange(of: cloud.enrolled) { _, _ in resetReview() }
        .onChange(of: request.recordIds.compactMap(cloud.record)) { _, _ in expanded = [] }
    }

    private func resetReview() {
        cloud.clearSelection(owner)
        expanded = []
        details = false
        attempted = false
    }

    private var disclosure: some View {
        Button { details.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: details ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .bold)).frame(width: 12).foregroundStyle(.secondary)
                Image(systemName: "doc.text").font(.system(size: 16)).foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                Text(String(localized: "授权详情")).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 2)
                Text(String(localized: "\(request.recordIds.count.formatted()) 条"))
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }.frame(minHeight: 62).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("approval-details")
        .accessibilityValue(details ? String(localized: "已展开") : String(localized: "已收起"))
    }

    private var requestDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: request.purpose).font(.system(size: 14)).lineSpacing(2)
                if let query = request.query, !query.isEmpty {
                    Text(String(localized: "关键词  \(query)"))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: [cloud.username, cloudTime(request.createdAt)].filter { !$0.isEmpty }.joined(separator: " · "))
                if let principal = request.principalId {
                    let shortID = String(principal.suffix(8))
                    Text(String(localized: "连接标识  \(shortID)"))
                }
                if let label = request.sessionId { Text(String(localized: "会话  \(label)")) }
                if let label = request.hostSessionId { Text(String(localized: "对方提供的会话名  \(label)")) }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if current && canReview {
                Text(String(localized: "获准的资料含正文、字段和来源信息，对方可在 5 分钟内领取一次。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if current, canReview, details || attempted || selection != nil, let message = cloud.errorMessage {
                Text(verbatim: message).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if current && canReview {
                    Button(String(localized: "拒绝"), role: .destructive) {
                        attempted = true
                        cloud.clearSelection(owner)
                        decide([])
                    }
                    if let postpone {
                        Button(String(localized: "稍后处理")) {
                            cloud.clearSelection(owner)
                            postpone()
                        }
                            .keyboardShortcut(.cancelAction).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let selection {
                        let title = String(localized: "允许一次（\(selection.selected.count.formatted())）")
                        ApprovalTouchID(title: title) { fingerprint in
                            try await cloud.approve(selection, context: fingerprint.context) {
                                fingerprint.isVisible
                            }
                            if postpone == nil { dismiss() }
                        }.id(selection)
                    } else if cloud.busy {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    Spacer()
                    Button(String(localized: "完成")) { dismiss() }
                }
            }.controlSize(.large)
        }
    }

    private func choice(_ row: CloudRecord) -> some View {
        let locked = row.level >= 2 && !cloud.enrolled
        let selected = selection?.selected.contains(row.id) == true
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                cloud.toggle(row, for: request, owner: owner)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: locked ? "lock" : selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: row.title).fontWeight(.medium).multilineTextAlignment(.leading)
                        Text("\(cloudLevel(row.level)) · \(row.source)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(cloud.busy || locked)
            .accessibilityValue(selected ? String(localized: "已选择") : String(localized: "未选择"))
            if locked { Text(String(localized: "请先在云端访问管理中登记此设备。")).font(.footnote).foregroundStyle(.secondary) }
            DisclosureGroup(String(localized: "查看内容"), isExpanded: Binding(
                get: { expanded.contains(row.id) },
                set: { if $0 { expanded.insert(row.id) } else { expanded.remove(row.id) } }
            )) { CloudRecordBody(row: row).padding(.vertical, 10) }
            .font(.subheadline)
        }
    }

    #endif

    private func decide(_ ids: Set<String>) {
        Task { if await cloud.decide(request, selected: ids) { dismiss() } }
    }
}
