import SwiftUI

struct AccessInbox: View {
    @Environment(PhoneSession.self) private var session
    @EnvironmentObject private var cloud: PersonCloud
    @EnvironmentObject private var push: ApprovalPush
    @State private var pairing = false
    @State private var macRequest: LinkedRequest?
    @State private var cloudRequest: CloudReadRequest?
    @State private var checkedNotice: String?

    var body: some View {
        NavigationStack {
            Group {
                if session.mac == nil && !cloud.signedIn && !hasPending && !hasNotice && cloud.deliveries.isEmpty {
                    PhoneEmptyState(title: "暂无授权申请", pair: { pairing = true })
                } else {
                    AccessFeed(hasPending: hasPending, hasNotice: hasNotice) {
                        notices
                        if hasPending { pending }
                    }
                }
            }
            .phonePage("审计与授权")
            .safeAreaInset(edge: .bottom, spacing: 0) { PhoneRail() }
            .toolbar {
                if cloud.signedIn {
                    ToolbarItem(placement: .topBarLeading) {
                        NavigationLink {
                            CloudAccessView(cloud: cloud)
                                .navigationTitle("云端授权")
                        } label: {
                            Label("云端授权", systemImage: "icloud")
                        }.tint(.primary)
                    }
                }
                if let mac = session.mac {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            PhoneGrantList(mac: mac).id(session.device)
                        } label: {
                            Label("Mac 限时授权", systemImage: "clock.badge.checkmark")
                        }.tint(.primary)
                    }
                }
            }
            .sheet(isPresented: $pairing) { PairingSheet() }
            .task(id: push.review) {
                guard push.review != nil else { return }
                await session.refresh()
            }
            .task(id: push.cloudReview) {
                checkedNotice = nil
                guard let notice = push.cloudReview else { return }
                guard cloud.signedIn, push.matchesCloud(notice, account: cloud) else {
                    push.cloudReview = nil
                    push.responseMessage = "请核对当前登录的云账号和通知设置。"
                    return
                }
                await cloud.refresh()
                guard !Task.isCancelled, !session.closed, push.cloudReview == notice else { return }
                checkedNotice = notice.requestID
                resolveCloudNotice()
            }
            .onChange(of: cloud.lastSync) { _, _ in resolveCloudNotice() }
            .onChange(of: cloud.connectionIssue) { _, _ in resolveCloudNotice() }
            .onChange(of: session.lastContact) { _, _ in resolveNotice() }
            .onChange(of: macRequest?.id) { _, next in if next == nil { resolveNotice(); resolveCloudNotice() } }
            .onChange(of: cloudRequest?.id) { _, next in if next == nil { resolveNotice(); resolveCloudNotice() } }
            .sheet(item: $macRequest) { MacConsent(request: $0).id($0.id) }
            .sheet(item: $cloudRequest) { CloudApprovalView(cloud: cloud, request: $0).id($0.id) }
        }
    }

    private func resolveCloudNotice() {
        guard let notice = push.cloudReview, checkedNotice == notice.requestID, !session.closed,
              cloud.loaded, cloud.connectionIssue == nil, macRequest == nil, cloudRequest == nil else { return }
        let target = CloudNoticeTarget.find(id: notice.requestID, authorized: push.matchesCloud(notice, account: cloud),
                                            requests: cloud.requests)
        push.cloudReview = nil
        if let target {
            cloudRequest = target
        } else {
            push.responseMessage = "此账号下没有对应的待处理申请，可能已过期或已处理。"
        }
    }

    private func resolveNotice() {
        guard let notice = push.review, session.connectionError == nil, session.lastContact != nil,
              macRequest == nil, cloudRequest == nil, !session.closed else { return }
        push.review = nil
        if let row = notice.target(in: session.requests, channel: session.mac?.relay?.channel) {
            macRequest = row
        } else {
            push.responseMessage = "这次申请已过期或已在其他设备处理。"
        }
    }

    private var hasPending: Bool { !session.requests.isEmpty || !cloud.requests.isEmpty }
    private var hasNotice: Bool {
        push.review != nil || push.cloudReview != nil || push.responseMessage != nil ||
            session.connectionError != nil || cloud.connectionIssue != nil
    }

    @ViewBuilder private var notices: some View {
        if let message = push.responseMessage {
            HStack {
                Text(message).font(.callout)
                Spacer()
                Button { push.responseMessage = nil } label: {
                    Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                }.accessibilityLabel("关闭提示")
            }
        }
        if push.review != nil || push.cloudReview != nil {
            Label("正在核对通知中的申请", systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        if let failure = session.connectionError {
            Label("Mac · " + failure, systemImage: "wifi.slash").font(.callout).foregroundStyle(.secondary)
            Button("重试连接", systemImage: "arrow.clockwise") { Task { await session.refresh() } }.labelStyle(.iconOnly)
        }
        if let failure = cloud.connectionIssue {
            Label("PersonOS 云 · " + failure, systemImage: "icloud.slash")
                .font(.callout).foregroundStyle(.secondary)
            Button("重试云连接", systemImage: "arrow.clockwise") { Task { await cloud.refresh() } }.labelStyle(.iconOnly)
        }
    }

    private var pending: some View {
        Section {
            ForEach(session.requests) { request in
                Button { macRequest = request } label: {
                    AccessRow(purpose: request.purpose, caller: request.client + "（自报）",
                              origin: session.mac?.name ?? "Mac", identity: request.identity,
                              state: .pending(request.items.count))
                }.buttonStyle(.plain).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
            }
            ForEach(cloud.requests) { request in
                Button { cloudRequest = request } label: {
                    AccessRow(purpose: request.purpose, caller: request.caller, origin: "PersonOS 云",
                              state: .pending(request.recordIds.count, cloud: true))
                }.buttonStyle(.plain).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
            }
        } header: {
            PhoneSectionTitle(text: "待处理")
        }
    }
}

struct MacConsent: View {
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let request: LinkedRequest
    @State private var selected: Set<String> = []
    @State private var busy = false
    @State private var error: String?
    @State private var now = Date()

    private var remaining: Int { max(0, Int(ceil(request.expires - now.timeIntervalSince1970))) }
    private var current: Bool {
        (try? ApprovalChoice(request, selected: selected).isCurrent(in: session.requests, now: now)) == true
    }

    var body: some View {
        ConsentSheet(
            origin: "Mac 读取申请", symbol: "laptopcomputer", caller: request.client,
            scope: request.scope == "all" ? "资料" : ItemScope(rawValue: request.scope)?.name ?? request.scope,
            purpose: request.purpose, remaining: remaining, current: current, busy: busy, error: error,
            summary: request.items.isEmpty ? "" : request.selectionSummary(selected),
            allowLabel: request.items.isEmpty ? "告知无结果" : "允许一次",
            canAllow: !selected.isEmpty || request.items.isEmpty,
            decline: { submit([]) },
            allow: { submit(selected, reportEmpty: request.items.isEmpty) }
        ) {
            if let identity = request.identity, !identity.isEmpty {
                Text(verbatim: "已验证凭据 · " + identity)
            }
            Text(verbatim: [
                "名称由请求方填写",
                request.scope == "all" ? "全部范围" : nil,
                request.query.isEmpty ? nil : "关键词「" + request.query + "」",
                request.limit.map { "最多 \($0) 条" }
            ].compactMap { $0 }.joined(separator: " · "))
        } items: {
            if request.items.isEmpty {
                Text("没有匹配的资料。拒绝不会透露搜索结果。").foregroundStyle(.secondary)
            } else {
                ConsentList(disclosure: "仅分享所选资料的标题、正文、来源、时间、类型和标识。") {
                    ForEach(request.items) { item in
                        Divider()
                        ConsentItem(
                            id: item.id, title: item.displayTitle,
                            detail: item.source + " · " + Date(timeIntervalSince1970: item.created)
                                .formatted(date: .abbreviated, time: .shortened) + " · \(item.text.count) 字",
                            preview: item.preview, busy: busy, selected: $selected
                        ) { ExcerptText(item: item) }
                    }
                }
            }
        }
        .task {
            while now.timeIntervalSince1970 < request.expires {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                now = Date()
            }
        }
    }

    private func submit(_ allowed: Set<String>, reportEmpty: Bool = false) {
        guard !busy, current else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await session.respond(request, selected: allowed, reportEmpty: reportEmpty)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                await session.refresh()
            }
        }
    }
}

/// A notification can only open one current read request from the unlocked account.
enum CloudNoticeTarget {
    static func find(id: String, authorized: Bool, requests: [CloudReadRequest]) -> CloudReadRequest? {
        guard authorized, !id.isEmpty else { return nil }
        let matches = requests.filter { $0.id == id }
        guard matches.count == 1, let item = matches.first, item.status == "pending", item.operation == "read" else {
            return nil
        }
        return item
    }
}

/// The status glyph never grants access. The whole row opens a separate review.
struct AccessRow: View {
    enum State {
        case pending(Int, cloud: Bool = false)
        case receipt(outcome: String, label: String, date: Date?)

        var symbol: String {
            switch self {
            case .pending(_, let cloud): cloud ? "icloud" : "laptopcomputer"
            case .receipt("已拒绝", _, _): "xmark.circle"
            case .receipt("已撤销", _, _): "minus.circle"
            case .receipt("已允许", _, _), .receipt("自动允许", _, _), .receipt("已领取", _, _): "checkmark.circle"
            case .receipt: "clock"
            }
        }
        var waiting: Bool { if case .pending = self { true } else { false } }
    }

    let purpose: String
    let caller: String
    let origin: String
    var identity: String?
    let state: State
    @Environment(\.dynamicTypeSize) private var size

    @Environment(\.colorScheme) private var scheme

    private var subtitle: String {
        let result: String
        switch state {
        case .pending(let count, _): result = "\(count) 条资料"
        case .receipt(_, let value, _): result = value
        }
        return [caller, result].joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: state.symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(state.waiting ? Color.personAccent : .secondary)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: purpose.isEmpty ? "读取资料" : purpose)
                    .font(.body.weight(state.waiting ? .semibold : .regular)).lineLimit(2).lineSpacing(3)
                Text(verbatim: subtitle).font(.callout).foregroundStyle(.primary.opacity(0.7)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if state.waiting && !size.isAccessibilitySize {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, state.waiting ? 17 : 10)
        .padding(.horizontal, state.waiting ? 15 : 0)
        .background {
            if state.waiting {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(scheme == .dark ? Color(white: 0.125) : .white)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint([origin, identity, receiptTime].compactMap { $0 }.joined(separator: "，"))
    }
    private var receiptTime: String? {
        if case .receipt(_, _, let date) = state { return date?.formatted(date: .omitted, time: .shortened) }
        return nil
    }
}
