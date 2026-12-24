import AppKit
import SwiftUI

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
                    Button("稍后处理") { [weak self] in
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
        panel.title = "PersonOS · 读取申请"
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
            .environment(\.locale, Locale(identifier: "zh_CN")))
        panel.center()
        window = panel
        panel.makeKeyAndOrderFront(nil)
    }
}

struct AgentApprovalView: View {
    @ObservedObject var access: LocalAccess
    let ticket: LinkedRequest
    let pid: Int32
    @State private var allowed = Set<String>()
    @State private var expanded = Set<String>()
    @State private var checking = false
    @State private var duration = 0
    private var canRepeat: Bool {
        guard ticket.identity != nil, let limit = ticket.limit, !ticket.items.isEmpty else { return false }
        return AgentQuery(client: ticket.client, purpose: ticket.purpose, query: ticket.query,
                          scope: ticket.scope, limit: limit).eligibleForGrant
    }
    @State private var issue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Mark(size: 23)
                Text("读取本机资料").font(.posSection)
                if access.waitingCount > 1 {
                    Text("另有 \(access.waitingCount - 1) 个申请").font(.posMeta).foregroundStyle(Color.hint)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    let seconds = max(0, Int(ceil(ticket.expires - clock.date.timeIntervalSince1970)))
                    Label("\(seconds) 秒", systemImage: "clock").font(.posControl.monospacedDigit())
                        .foregroundStyle(seconds <= 10 ? POS.posTextWarning : Color.muted)
                }
            }
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        if let identity = ticket.identity {
                            Label(identity, systemImage: "checkmark.shield").font(.title3.weight(.semibold))
                            Text(verbatim: "凭据已验证 · 自报名称 " + ticket.client + " · 进程 \(pid)")
                                .font(.posMeta).foregroundStyle(Color.muted)
                        } else {
                            Text(verbatim: ticket.client).font(.title2.weight(.semibold))
                            Text("未经验证的自报名称 · 本机进程 \(String(pid))").font(.posMeta).foregroundStyle(Color.muted)
                        }
                    }
                    Text(verbatim: ticket.purpose).font(.posReading).lineSpacing(3)
                    let scope = ContextScope(rawValue: ticket.scope)?.title ?? ""
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "magnifyingglass")
                        Text(verbatim: scope + "  ·  " + (ticket.query.isEmpty ? "最近记录" : ticket.query))
                    }.font(.posControl).foregroundStyle(Color.hint)
                    Rule()
                    if ticket.items.isEmpty {
                        Text("没有匹配的资料。拒绝不会透露搜索结果。")
                            .foregroundStyle(Color.hint).padding(.vertical, 20)
                    }
                    ForEach(ticket.items) { item in
                        choice(item)
                        Rule()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !issue.isEmpty { Text(issue).font(.posMeta).foregroundStyle(POS.posTextWarning) }
            if !ticket.items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: canRepeat && allowed.isEmpty
                         ? "共 \(ticket.items.count) 条，勾选后可设置授权时长"
                         : ticket.selectionSummary(allowed)).font(.posControl)
                    Text("包含标题、正文、来源、时间、类型和标识。")
                        .font(.posMeta).foregroundStyle(Color.hint)
                }
            }
            if canRepeat {
                Picker("授权时长", selection: $duration) {
                    Text("仅这次").tag(0)
                    Text("5 分钟").tag(5)
                    Text("15 分钟").tag(15)
                }.pickerStyle(.segmented).disabled(allowed.isEmpty)
                if duration > 0 {
                    let tag = ContextTags.filter(ticket.query) == nil ? "" : "含子标签。"
                    Text(verbatim: "\(tag)同一凭据按相同用途、范围、查询和上限（\(ticket.limit ?? 0) 条）可重复读取本次勾选的摘录，无需再确认。新增或变化的摘录不放行，锁定后失效。")
                        .font(.posMeta).fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.hint)
                }
            }
            HStack {
                Button("拒绝") { decide([]) }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button {
                    decide(allowed, reportEmpty: ticket.items.isEmpty)
                } label: {
                    Label(ticket.items.isEmpty ? "告知无结果" : duration == 0 ? "允许一次" : "允许 \(duration) 分钟", systemImage: "touchid")
                }.buttonStyle(POSChoice(primary: true)).disabled(allowed.isEmpty && !ticket.items.isEmpty)
            }
        }.onChange(of: allowed) { _, ids in
            if ids.isEmpty { duration = 0 }
        }.padding(24).disabled(checking).foregroundStyle(Color.ink)
    }

    private func choice(_ item: LinkedItem) -> some View {
        let open = expanded.contains(item.id)
        let picked = allowed.contains(item.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if !allowed.insert(item.id).inserted { allowed.remove(item.id) }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18)).frame(width: 18).foregroundStyle(picked ? Color.iris : Color.muted)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: item.displayTitle).font(.headline)
                        Text(verbatim: item.source + " · " + Date(timeIntervalSince1970: item.created)
                            .formatted(date: .abbreviated, time: .shortened) + " · \(item.text.count) 字")
                            .foregroundStyle(Color.muted).font(.posMeta)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(picked ? "已勾选" : "未勾选")
            VStack(alignment: .leading, spacing: 6) {
                if open {
                    ExcerptText(item: item).font(.posBody)
                } else if !item.preview.isEmpty {
                    Text(verbatim: item.preview).lineSpacing(3).lineLimit(2).font(.posBody)
                }
                Button {
                    if open { expanded.remove(item.id) } else { expanded.insert(item.id) }
                } label: {
                    HStack(spacing: 4) {
                        Text(open ? "收起" : "查看发送内容")
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.iris).font(.posMeta)
            }.padding(.leading, 28)
        }
    }

    private func decide(_ selection: Set<String>, reportEmpty: Bool = false) {
        checking = true
        Task {
            defer { checking = false }
            do {
                try await access.respond(id: ticket.id, allowed: selection, reportEmpty: reportEmpty,
                                         duration: selection.isEmpty ? 0 : duration)
            }
            catch { issue = "未完成授权。请重试或拒绝。" }
        }
    }
}
