import AppKit
import SwiftUI

private extension LinkedItem {
    // Localize only the fixed source metadata. The sender and quote are user content.
    var approvalSource: String {
        guard localSourceTitle != nil else { return DesktopLabels.source(source) }
        if kind == "wechat" {
            let label = source.hasPrefix("微信导入") ? String(localized: "微信导入") : String(localized: "微信同步")
            return label + source.dropFirst(4)
        }
        var fields = source.components(separatedBy: " · ")
        guard fields.count >= 3, let key = SourceEvidence.labels.first(where: { $0.value == fields[2] })?.key,
              let label = MediaMatch.displayLabel(key) else { return source }
        fields[1] = DesktopLabels.source(fields[1])
        fields[2] = label
        return fields.joined(separator: " · ")
    }

    var approvalTitle: String {
        title.isEmpty && !source.isEmpty ? approvalSource : displayTitle
    }
}

/// A batch is a convenience for selecting *current* results. Its key never becomes a grant.
struct ApprovalBatch: Identifiable {
    struct Key: Hashable { let kind, source: String }
    let id: Key
    var items: [LinkedItem]
    var ids: Set<String> { Set(items.map(\.id)) }
    var characters: Int { items.reduce(0) { $0 + $1.text.count } }
    var title: String {
        let kind = ContextScope(rawValue: id.kind)?.settingsTitle ?? String(localized: "摘录")
        let source = DesktopLabels.source(id.source)
        if source.isEmpty || source.contains(kind) { return source.isEmpty ? kind : source }
        return "\(source) · \(kind)"
    }
    var dates: String {
        let dates = items.map { Date(timeIntervalSince1970: $0.created) }
        guard let first = dates.min(), let last = dates.max() else { return "" }
        let year = Calendar.current.component(.year, from: Date())
        func day(_ date: Date) -> String {
            let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
            let prefix = components.year == year ? "" : "\(components.year ?? 0)/"
            return prefix + "\(components.month ?? 0)/\(components.day ?? 0)"
        }
        return day(first) == day(last) ? day(first) : "\(day(first)) – \(day(last))"
    }

    static func group(_ items: [LinkedItem]) -> [Self] {
        var groups = [Self]()
        for item in items {
            let key = Key(kind: item.kind, source: item.source)
            if let index = groups.firstIndex(where: { $0.id == key }) { groups[index].items.append(item) }
            else { groups.append(Self(id: key, items: [item])) }
        }
        return groups
    }
}

/// A repeat choice applies only to the selection the owner reviewed.
struct ApprovalSelection {
    private(set) var ids = Set<String>()
    var period: RepeatDuration?

    mutating func toggle(_ batch: Set<String>) {
        if batch.isSubset(of: ids) { ids.subtract(batch) } else { ids.formUnion(batch) }
        period = nil
    }

    func contents(for request: LinkedRequest) -> [LinkedItem] {
        request.preselectedSingle ? request.items : request.items.filter { ids.contains($0.id) }
    }
}

extension LinkedRequest {
    var preselectedSingle: Bool { items.count == 1 && items[0].localSourceTitle == nil }

    var mayRepeat: Bool {
        guard identity != nil, let limit, !items.isEmpty else { return false }
        return AgentQuery(client: client, purpose: purpose, query: query, scope: scope, limit: limit).eligibleForGrant
    }

    func permitsRepeat(_ selected: Set<String>, oneTimeIDs: Set<String>) -> Bool {
        guard mayRepeat else { return false }
        let eligible = Set(items.map(\.id)).subtracting(oneTimeIDs)
        return selected.isEmpty ? !eligible.isEmpty : selected.isSubset(of: eligible)
    }

    var requestedScope: String { ContextScope(rawValue: scope)?.settingsTitle ?? String(localized: "本机资料") }
    /// Report the actual matches, not the potentially much broader search scope.
    var readSummary: String {
        guard !items.isEmpty else { return String(localized: "\(requestedScope) · 无匹配") }
        let kinds = Set(items.map(\.kind))
        let kind = kinds.count == 1 ? kinds.first.flatMap(ContextScope.init(rawValue:)) : nil
        let label: String
        switch kind {
        case .session: label = String(localized: " AI 会话摘录")
        case .all, nil: label = String(localized: "摘录")
        case let .some(scope): label = scope.settingsTitle
        }
        return String(localized: "申请读取 \(items.count.formatted()) 条\(label)")
    }
    var reviewSearch: String {
        let search = query.isEmpty ? String(localized: "最近记录") : String(localized: "「\(query)」")
        let prefix = items.isEmpty ? String(localized: "查找\(requestedScope)") : readSummary
        return "\(prefix)  ·  \(search)"
    }
}

struct AgentApprovalView: View {
    @ObservedObject var access: LocalAccess
    let ticket: LinkedRequest
    let pid: Int32
    var maximumHeight: CGFloat = 600
    var interactive = false
    @State private var selection = ApprovalSelection()
    @State private var openBatches = Set<ApprovalBatch.Key>()
    @State private var expanded = Set<String>()
    @State private var disclosureOpen: Bool?
    private var details: Bool { disclosureOpen ?? (interactive && !single && !ticket.items.isEmpty) }
    @State private var checking = false
    @State private var delivering = false
    @State private var issue = ""
    private var secondaryInk: Color { .secondary }
    private var accentInk: Color { .accentColor }
    private var separator: some View { Divider() }
    private var single: Bool { ticket.preselectedSingle }
    private var sending: [LinkedItem] { selection.contents(for: ticket) }
    private var canRepeat: Bool { ticket.mayRepeat && access.canRepeat(ticket.id, selected: Set(sending.map(\.id))) }
    private var period: RepeatDuration? { canRepeat ? selection.period : nil }
    private var recipient: String { ticket.identity ?? ticket.signedApplication ?? ticket.client }
    private var launcherIcon: NSImage? {
        guard let agent = LocalAgent.allCases.first(where: { $0.hasPlugin && $0.name == ticket.signedApplication }) else {
            return nil
        }
        return Connector.agent(agent).logo
    }
    private var verification: String {
        if ticket.identity != nil { return String(localized: "凭据已验证") }
        if ticket.signedApplication != nil { return String(localized: "应用签名已验证") }
        return String(localized: "身份未验证")
    }

    var body: some View {
        ApprovalLayout(maximumHeight: maximumHeight) {
            ApprovalHeading(signedApplication: ticket.signedApplication, launcherIcon: launcherIcon,
                            credential: ticket.identity != nil,
                            caption: ticket.readSummary, name: recipient, identityLabel: verification)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                disclosure
                if details { review }
            }.padding(.horizontal, 16)
        } footer: {
            footer
        }.disabled(checking || delivering)
    }

    private var disclosure: some View {
        Button { disclosureOpen = !details } label: {
            HStack(spacing: 10) {
                Image(systemName: details ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .bold)).frame(width: 12).foregroundStyle(.secondary)
                Image(systemName: "doc.text").font(.system(size: 16)).foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "授权详情")).font(.system(size: 14, weight: .semibold))
                    if access.waitingCount > 1 {
                        let additional = access.waitingCount - 1
                        Text(String(localized: "另有 \(additional.formatted()) 个")).font(.posMeta).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 2)
                if checking || delivering {
                    Text(String(localized: "正在核对")).font(.posControl).foregroundStyle(.secondary)
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        let seconds = max(0, Int(ceil(ticket.expires - clock.date.timeIntervalSince1970)))
                        Text(String(localized: "\(seconds.formatted()) 秒"))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(seconds <= 10 ? Color.orange : Color.secondary)
                    }.fixedSize()
                }
            }.frame(minHeight: 62).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("approval-details")
        .accessibilityValue(details ? String(localized: "已展开") : String(localized: "已收起"))
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            Text(verbatim: recipient).font(.system(size: 14, weight: .semibold)).padding(.top, 12)
            Text(verbatim: ticket.purpose).font(.system(size: 14)).lineSpacing(2)
                .padding(.top, 5).accessibilityLabel(String(localized: "申请用途，\(ticket.purpose)"))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12))
                Text(verbatim: ticket.reviewSearch)
            }.font(.system(size: 13)).foregroundStyle(secondaryInk).padding(.top, 7)
            if ticket.items.isEmpty {
                Text(String(localized: "没有匹配的资料")).font(.headline).padding(.top, 16)
                Text(String(localized: "可以告知对方没有结果。选择拒绝，对方就不知道是否查到资料。"))
                    .font(.posControl).foregroundStyle(secondaryInk).padding(.top, 6)
            } else {
                let groups = ApprovalBatch.group(ticket.items)
                ForEach(groups) { group in
                    separator.padding(.top, group.id == groups.first?.id ? 12 : 0)
                    if group.items.first?.localSourceTitle != nil {
                        ForEach(group.items) { item in itemRow(item, source: item.approvalSource) }
                    } else if group.items.count == 1, let item = group.items.first {
                        itemRow(item, source: group.title)
                    } else {
                        batchRow(group)
                    }
                }
            }
            sourceDetails
        }.padding(.bottom, 14)
    }

    private var sourceDetails: some View {
        VStack(alignment: .leading, spacing: 5) {
            let processID = String(pid)
            let limit = ticket.limit ?? ticket.items.count
            if let app = ticket.signedApplication {
                Text(verbatim: String(localized: "启动应用 \(app) · 本机进程 \(processID)"))
                Text(String(localized: "已核对启动应用的签名。用途由申请方填写。"))
            } else {
                if pid > 0 {
                    Text(verbatim: String(localized: "自报名称 \(ticket.client) · 本机进程 \(processID)"))
                }
                Text(ticket.identity == nil ? String(localized: "名称和用途由申请方填写。请核对刚刚发起的操作。") : String(localized: "凭据已核对。名称和用途由申请方填写。"))
            }
            Text(verbatim: String(localized: "搜索范围 \(ticket.requestedScope) · 最多 \(limit.formatted()) 条"))
        }.font(.system(size: 12)).foregroundStyle(secondaryInk).padding(.top, ticket.items.isEmpty ? 12 : 0)
    }

    private func check(_ ids: Set<String>, label: String) -> some View {
        let all = ids.isSubset(of: selection.ids)
        let partial = !ids.isDisjoint(with: selection.ids)
        return Button {
            selection.toggle(ids)
        } label: {
            Image(systemName: all ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
                .font(.system(size: 19)).foregroundStyle(partial ? accentInk : secondaryInk)
                .frame(width: 24, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
            .accessibilityIdentifier(ids.count > 1 ? "approval-batch" : "approval-item")
            .accessibilityValue(all ? String(localized: "全选") : partial ? String(localized: "部分选中") : String(localized: "未选"))
    }

    private func batchRow(_ batch: ApprovalBatch) -> some View {
        let open = openBatches.contains(batch.id)
        let count = selection.ids.intersection(batch.ids).count
        let size = batch.items.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                check(batch.ids, label: String(localized: "选择整组 \(batch.title) \(size.formatted()) 条"))
                Button {
                    selection.toggle(batch.ids)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(verbatim: batch.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(String(localized: "\(size.formatted()) 条")).fixedSize().font(.system(size: 14, weight: .semibold))
                        }
                        let summary = String(localized: "\(batch.dates)  ·  正文 \(batch.characters.formatted()) 字")
                        Text(verbatim: count > 0 ? String(localized: "\(summary)  ·  已选 \(count.formatted()) 条") : summary)
                            .font(.system(size: 12)).foregroundStyle(secondaryInk)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(String(localized: "切换整组选择"))
                Spacer(minLength: 0)
                Button {
                    if open { openBatches.remove(batch.id) } else { openBatches.insert(batch.id) }
                } label: {
                    HStack(spacing: 4) {
                        Text(open ? String(localized: "收起") : String(localized: "逐条选"))
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                    }.padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain).fixedSize().accessibilityIdentifier("approval-expand").foregroundStyle(accentInk).font(.posControl)
            }.padding(.vertical, 13)
            if open {
                ForEach(batch.items) { item in
                    separator
                    itemRow(item, source: DesktopLabels.source(item.source))
                }.padding(.leading, 20)
            } else {
                let sample = batch.items.prefix(2).map { String($0.approvalTitle.prefix(36)) }.joined(separator: String(localized: "、"))
                Text(verbatim: size > 2 ? String(localized: "\(sample)等") : sample).lineLimit(2).lineSpacing(2)
                    .font(.system(size: 13)).foregroundStyle(secondaryInk).padding(.leading, 34).padding(.bottom, 14)
            }
        }
    }

    private func itemRow(_ item: LinkedItem, source: String) -> some View {
        let open = expanded.contains(item.id)
        return HStack(alignment: .top, spacing: 10) {
            if !single { check([item.id], label: String(localized: "选择 \(item.approvalTitle)")) }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(verbatim: source).lineLimit(open ? nil : 1)
                    Text("·")
                    Text(Date(timeIntervalSince1970: item.created), format: .dateTime.year().month().day()).fixedSize()
                    Spacer(minLength: 0)
                    Button {
                        if open { expanded.remove(item.id) } else { expanded.insert(item.id) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(open ? String(localized: "收起") : String(localized: "发送预览"))
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                        }.frame(minHeight: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize().foregroundStyle(accentInk)
                        .accessibilityIdentifier("approval-preview")
                }.font(.system(size: 12)).foregroundStyle(secondaryInk)
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: item.approvalTitle).font(.system(size: 15, weight: .medium)).lineLimit(open ? nil : 2)
                    if open {
                        let stamp = Date(timeIntervalSince1970: item.created).formatted(date: .abbreviated, time: .standard)
                        Text(verbatim: String(localized: "\(item.source) · \(stamp) · 正文 \(item.text.count.formatted()) 字"))
                            .font(.posMeta).foregroundStyle(secondaryInk)
                        ExcerptText(item: item).font(.posBody)
                    } else if !item.preview.isEmpty {
                        Text(verbatim: item.preview(matching: ticket.query)).lineSpacing(3)
                            .lineLimit(single ? 3 : 2).font(.system(size: 14)).foregroundStyle(secondaryInk)
                    }
                }.padding(.leading, single ? 13 : 0)
                    .overlay(alignment: .leading) {
                        if single { Capsule().fill(accentInk.opacity(0.8)).frame(width: 3) }
                    }
            }
        }.padding(.vertical, 12)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !issue.isEmpty { Text(issue).font(.posControl).foregroundStyle(.orange) }
            if details && !ticket.items.isEmpty {
                HStack(spacing: 6) {
                    if sending.isEmpty {
                        Text(String(localized: "共 \(ticket.items.count.formatted()) 条，选择要发送的摘录"))
                    } else {
                        let count = sending.reduce(0) { $0 + $1.text.count }
                        Text(String(localized: "将发送 \(sending.count.formatted()) 条 · 正文 \(count.formatted()) 字")).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    if canRepeat && !sending.isEmpty {
                        Menu {
                            Button(String(localized: "仅这一次")) { selection.period = nil }
                            ForEach(RepeatDuration.allCases, id: \.self) { choice in
                                Button(String(localized: "\(choice.title) 内可重读")) { selection.period = choice }
                            }
                        } label: {
                            Text(period?.title ?? String(localized: "仅这一次"))
                        }.fixedSize().accessibilityLabel(String(localized: "授权时长"))
                    } else {
                        Text(String(localized: "仅这一次")).foregroundStyle(secondaryInk)
                    }
                }.font(.system(size: 13, weight: .medium))
                if !sending.isEmpty {
                    Text(period == nil ? String(localized: "同时发送标题、来源、时间、类型和标识。") :
                         String(localized: "含标题、来源、时间、类型和标识。同一凭据按相同条件可重读这些摘录，新增或变化的内容除外。锁定即失效。"))
                        .font(.system(size: 12)).foregroundStyle(secondaryInk)
                }
            }
            HStack(spacing: 10) {
                if interactive {
                    Button(String(localized: "拒绝")) { deny() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("approval-deny")
                }
                Spacer(minLength: 4)
                if checking {
                    ProgressView().controlSize(.small)
                } else if !interactive {
                    Text(String(localized: "等待审批")).foregroundStyle(.secondary)
                } else if !sending.isEmpty || ticket.items.isEmpty {
                    let scope = authorization
                    ApprovalTouchID(title: approveTitle) { fingerprint in
                        guard scope == authorization else { throw CancellationError() }
                        defer { delivering = false }
                        try await access.respond(id: ticket.id, allowed: scope.ids, reportEmpty: ticket.items.isEmpty,
                                                 duration: scope.minutes, fingerprint: fingerprint) {
                            guard scope == authorization, !checking else { return false }
                            delivering = true
                            return true
                        }
                    }
                    .id(scope)
                } else {
                    Text(String(localized: "勾选后使用触控 ID")).foregroundStyle(.secondary)
                }
            }.controlSize(.large)
        }
    }

    private struct Authorization: Hashable {
        let id: String
        let ids: Set<String>
        let minutes: Int
    }

    private var authorization: Authorization {
        Authorization(id: ticket.id, ids: Set(sending.map(\.id)), minutes: period?.rawValue ?? 0)
    }

    private var approveTitle: String {
        if ticket.items.isEmpty { return String(localized: "告知无结果") }
        if let period { return String(localized: "允许重读 \(period.title)") }
        if single { return String(localized: "授权方式") }
        return String(localized: "允许 \(sending.count.formatted()) 条")
    }

    private func deny() {
        guard interactive, !checking, !delivering else { return }
        checking = true
        Task {
            defer { checking = false }
            do {
                try await access.respond(id: ticket.id, allowed: [])
            } catch { issue = String(localized: "未完成授权。请重试或拒绝。") }
        }
    }
}
