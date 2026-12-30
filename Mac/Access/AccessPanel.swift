import AppKit
import SwiftUI

/// Visible over the current workspace. Only an explicit click opens PersonOS for review.
@MainActor final class AccessReminder {
    private(set) var window: NSPanel?
    private var deadline: Date?

    func dismiss() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        deadline = nil
    }

    func show(until expires: Date, review: @escaping () -> Void) {
        guard expires > Date() else { dismiss(); return }
        if deadline == expires, window?.isVisible == true { return }
        dismiss()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        let size = NSSize(width: 334, height: 80)
        let frame = NSRect(x: bounds.maxX - size.width, y: bounds.maxY - size.height,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.title = String(localized: "PersonOS · 待审批")
        panel.level = .floating
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.canHide = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.system(size: 23, weight: .medium)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                Text(String(localized: "PersonOS · 读取申请")).font(.system(size: 14, weight: .semibold))
                Text(String(localized: "查看并选择要发送的资料")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(String(localized: "查看申请"), action: review).buttonStyle(.borderedProminent)
        }.padding(.horizontal, 18).frame(width: size.width, height: size.height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous)))
        deadline = expires
        window = panel
        panel.orderFrontRegardless()
    }
}

/// A single non-restorable panel stays independent of any open original or settings sheet.
@MainActor final class AccessPanel {
    private var window: NSPanel?
    private var current: String?
    private var later: String?

    func conceal() { window?.orderOut(nil) }

    func reset() {
        conceal()
        window?.contentView = nil
        window = nil
        current = nil
        later = nil
    }

    func show(_ access: LocalAccess, _ cloud: PersonCloud) {
        let id: String
        let view: AnyView
        if let ticket = access.first {
            id = ticket.id
            view = AnyView(AgentApprovalView(access: access, ticket: ticket, pid: access.process ?? 0))
        } else if let request = cloud.pending, later != request.id {
            id = "cloud-" + request.id
            view = AnyView(VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button(String(localized: "稍后处理")) { [weak self] in
                        guard !cloud.busy else { return }
                        self?.reset()
                        self?.later = request.id
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }.padding(.horizontal, 22).padding(.top, 16)
                CloudApprovalView(cloud: cloud, request: request)
            })
        } else {
            if window != nil { reset() }
            if cloud.pending == nil { later = nil }
            return
        }
        if let window, current == id {
            if !window.isVisible { window.makeKeyAndOrderFront(nil) }
            return
        }
        reset()
        current = id
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 504, height: 548),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = String(localized: "PersonOS · 读取申请")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: view.frame(width: 504, height: 548)
            .background(.white).preferredColorScheme(.light).tint(.iris)
            .environment(\.locale, .autoupdatingCurrent))
        panel.center()
        window = panel
        panel.makeKeyAndOrderFront(nil)
    }
}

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
    var island = false
    var collapse: () -> Void = {}
    var interacted: () -> Void = {}
    var measured: (CGFloat) -> Void = { _ in }
    @State private var selection = ApprovalSelection()
    @State private var openBatches = Set<ApprovalBatch.Key>()
    @State private var expanded = Set<String>()
    @State private var details = false
    @State private var checking = false
    @State private var issue = ""
    @State private var head: CGFloat = 0
    @State private var middle: CGFloat = 0
    @State private var foot: CGFloat = 0

    private var secondaryInk: Color { island ? .white.opacity(0.66) : .hint }
    private var accentInk: Color { island ? Color(po: 0x9DCBFF) : .iris }
    private var separator: some View { (island ? Color.white.opacity(0.16) : Color.line).frame(height: 1) }
    private var single: Bool { ticket.preselectedSingle }
    private var sending: [LinkedItem] { selection.contents(for: ticket) }
    private var canRepeat: Bool { ticket.mayRepeat && access.canRepeat(ticket.id, selected: Set(sending.map(\.id))) }
    private var period: RepeatDuration? { canRepeat ? selection.period : nil }
    private var totalHeight: CGFloat { head + middle + foot }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { head = $0 }
            ScrollView {
                review.frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { middle = $0 }
            }.scrollBounceBehavior(.basedOnSize)
            footer.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { foot = $0 }
        }
        .onChange(of: totalHeight) { _, height in
            if island, head > 0, middle > 0, foot > 0 { measured(height + 1) }
        }
        .padding(.horizontal, 22).disabled(checking).foregroundStyle(island ? Color.white : Color.ink)
    }

    private var header: some View {
        HStack(spacing: 8) {
            let verified = ticket.identity != nil || ticket.signedApplication != nil
            Image(systemName: verified ? "checkmark.shield.fill" : "person.crop.circle.badge.questionmark")
                .font(.system(size: 16)).foregroundStyle(verified ? accentInk : secondaryInk)
            Text(verbatim: ticket.identity ?? ticket.client).font(.system(size: 15, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(ticket.identity != nil ? String(localized: "凭据已验证") : verified ? String(localized: "应用签名已验证") : String(localized: "身份未验证"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(verified ? accentInk : island ? Color(po: 0xEFC48C) : POS.posTextWarning)
                .fixedSize()
            Button {
                interacted()
                details.toggle()
            } label: {
                Image(systemName: details ? "info.circle.fill" : "info.circle").font(.system(size: 14))
                    .frame(width: 20, height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(secondaryInk).help(String(localized: "申请详情")).accessibilityLabel(String(localized: "申请详情"))
            Spacer(minLength: 0)
            if access.waitingCount > 1 {
                let additional = access.waitingCount - 1
                Text(String(localized: "另有 \(additional.formatted()) 个")).font(.posMeta).foregroundStyle(secondaryInk)
            }
            if checking {
                Text(String(localized: "正在核对")).font(.system(size: 12)).foregroundStyle(secondaryInk)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    let seconds = max(0, Int(ceil(ticket.expires - clock.date.timeIntervalSince1970)))
                    HStack(spacing: 5) {
                        ZStack {
                            Circle().stroke(secondaryInk.opacity(0.32), lineWidth: 2)
                            Circle().trim(from: 0, to: min(1, CGFloat(seconds) / 60))
                                .stroke(style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                        }.frame(width: 12, height: 12).accessibilityHidden(true)
                        Text(String(localized: "\(seconds.formatted()) 秒")).font(.system(size: 12, weight: .medium).monospacedDigit())
                    }.foregroundStyle(seconds <= 10 ? (island ? Color.orange : POS.posTextWarning) : secondaryInk)
                }.fixedSize()
            }
            if island {
                Button(action: collapse) {
                    Image(systemName: "chevron.up").font(.system(size: 13, weight: .medium))
                        .frame(width: 22, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(secondaryInk).accessibilityLabel(String(localized: "收起"))
            }
        }.padding(.top, island ? 10 : 20).padding(.bottom, 10)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: ticket.purpose).font(.system(size: 19, weight: .semibold))
                .lineSpacing(3).lineLimit(details ? nil : 3)
                .accessibilityLabel(String(localized: "申请用途，\(ticket.purpose)"))
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12))
                Text(verbatim: ticket.reviewSearch).lineLimit(details ? nil : 1)
            }.font(.system(size: 13)).foregroundStyle(secondaryInk).padding(.top, 7)
            if details {
                VStack(alignment: .leading, spacing: 5) {
                    let processID = String(pid)
                    let limit = ticket.limit ?? ticket.items.count
                    if let app = ticket.signedApplication {
                        Text(verbatim: String(localized: "启动应用 \(app) · 本机进程 \(processID)"))
                    } else {
                        Text(verbatim: String(localized: "自报名称 \(ticket.client) · 本机进程 \(processID)"))
                    }
                    Text(verbatim: String(localized: "搜索范围 \(ticket.requestedScope) · 最多 \(limit.formatted()) 条"))
                    if ticket.signedApplication != nil {
                        Text(String(localized: "已核对启动应用的签名。用途由申请方填写。"))
                    } else {
                        Text(ticket.identity == nil ? String(localized: "名称和用途由申请方填写。请核对刚刚发起的操作。") : String(localized: "凭据已核对。名称和用途由申请方填写。"))
                    }
                    if !ticket.items.isEmpty { Text(String(localized: "每条摘录包含正文、标题、来源、时间、类型和标识。")) }
                }.font(.posControl).foregroundStyle(secondaryInk).padding(.top, 10)
            }
            separator.padding(.top, 15)
            if ticket.items.isEmpty {
                Text(String(localized: "没有匹配的资料")).font(.headline).padding(.top, 16)
                Text(String(localized: "可以告知对方没有结果。选择拒绝，对方就不知道是否查到资料。"))
                    .font(.posControl).foregroundStyle(secondaryInk).padding(.top, 6).padding(.bottom, 16)
            } else {
                let groups = ApprovalBatch.group(ticket.items)
                ForEach(groups) { group in
                    if group.id != groups.first?.id { separator }
                    if group.items.first?.localSourceTitle != nil {
                        ForEach(group.items) { item in itemRow(item, source: item.approvalSource) }
                    } else if group.items.count == 1, let item = group.items.first {
                        itemRow(item, source: group.title)
                    } else {
                        batchRow(group)
                    }
                }
            }
        }
    }

    private func check(_ ids: Set<String>, label: String) -> some View {
        let all = ids.isSubset(of: selection.ids)
        let partial = !ids.isDisjoint(with: selection.ids)
        return Button {
            interacted()
            selection.toggle(ids)
        } label: {
            Image(systemName: all ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
                .font(.system(size: 19)).foregroundStyle(partial ? accentInk : secondaryInk)
                .frame(width: 24, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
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
                    interacted()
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
                    interacted()
                    if open { openBatches.remove(batch.id) } else { openBatches.insert(batch.id) }
                } label: {
                    HStack(spacing: 4) {
                        Text(open ? String(localized: "收起") : String(localized: "逐条选"))
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                    }.padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain).fixedSize().foregroundStyle(accentInk).font(.posControl)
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
                        interacted()
                        if open { expanded.remove(item.id) } else { expanded.insert(item.id) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(open ? String(localized: "收起") : String(localized: "发送预览"))
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                        }.frame(minHeight: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize().foregroundStyle(accentInk)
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
        VStack(alignment: .leading, spacing: 0) {
            separator
            if !issue.isEmpty { Text(issue).font(.posMeta).foregroundStyle(.orange).padding(.top, 8) }
            if !ticket.items.isEmpty {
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
                            Button(String(localized: "仅这一次")) { interacted(); selection.period = nil }
                            ForEach(RepeatDuration.allCases, id: \.self) { choice in
                                Button(String(localized: "\(choice.title) 内可重读")) { interacted(); selection.period = choice }
                            }
                        } label: {
                            Text(period?.title ?? String(localized: "仅这一次"))
                        }.fixedSize().accessibilityLabel(String(localized: "授权时长")).onHover { if $0 { interacted() } }
                    } else {
                        Text(String(localized: "仅这一次")).foregroundStyle(secondaryInk)
                    }
                }.font(.system(size: 13, weight: .medium)).padding(.top, 12)
                if !sending.isEmpty {
                    Text(period == nil ? String(localized: "同时发送标题、来源、时间、类型和标识。") :
                         String(localized: "含标题、来源、时间、类型和标识。同一凭据按相同条件可重读这些摘录，新增或变化的内容除外。锁定即失效。"))
                        .font(.system(size: 12)).foregroundStyle(secondaryInk)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                } else if canRepeat {
                    Text(String(localized: "勾选后可设置重读时长。")).font(.system(size: 12)).foregroundStyle(secondaryInk).padding(.top, 5)
                }
            }
            HStack(spacing: 10) {
                Button(String(localized: "拒绝")) { decide([]) }.buttonStyle(ApprovalButton(island: island, primary: false))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button {
                    decide(Set(sending.map(\.id)), reportEmpty: ticket.items.isEmpty)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "touchid").symbolRenderingMode(.monochrome).font(.system(size: 15))
                            .foregroundStyle(island ? Color.black : Color.white)
                        Text(approveTitle)
                    }
                }.buttonStyle(ApprovalButton(island: island, primary: true))
                    .disabled(sending.isEmpty && !ticket.items.isEmpty)
            }.padding(.top, 14).padding(.bottom, 18)
        }
    }

    private var approveTitle: String {
        if ticket.items.isEmpty { return String(localized: "告知无结果") }
        if let period { return String(localized: "允许重读 \(period.title)") }
        if single { return String(localized: "允许这 1 条") }
        return sending.isEmpty ? String(localized: "允许所选") : String(localized: "允许 \(sending.count.formatted()) 条")
    }

    private func decide(_ ids: Set<String>, reportEmpty: Bool = false) {
        interacted()
        checking = true
        let minutes = ids.isEmpty ? 0 : period?.rawValue ?? 0
        Task {
            defer { checking = false }
            do {
                try await access.respond(id: ticket.id, allowed: ids, reportEmpty: reportEmpty, duration: minutes)
            } catch { issue = String(localized: "未完成授权。请重试或拒绝。") }
        }
    }
}

struct ApprovalButton: ButtonStyle {
    let island: Bool
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if island {
            configuration.label.font(.posControl.weight(.semibold))
                .foregroundStyle(primary ? Color.black : .white)
                .padding(.horizontal, 18).frame(minHeight: 34)
                .background(primary ? Color.white : Color.white.opacity(0.16), in: Capsule())
                .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
        } else {
            POSChoice(primary: primary).makeBody(configuration: configuration)
        }
    }
}
