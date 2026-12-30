import SwiftUI

struct ReviewInboxRow: View {
    let client: String
    let purpose: String
    let expires: Date
    let preview: LinkedRequest?
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let deadline = ReviewInboxQuery.deadline(expires, preview: preview)
        let verified = preview?.identity ?? preview?.signedApplication
        let accent = scheme == .dark ? Color.accentColor : Color.iris
        let secondary = scheme == .dark ? Color.secondary : Color.hint
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let seconds = ReviewInboxQuery.seconds(until: deadline, at: clock.date)
            Button(action: open) {
                HStack(spacing: POS.posSpace12) {
                    Group {
                        if preview == nil {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: verified == nil ? "person.crop.circle.badge.questionmark" : "checkmark.shield")
                                .font(.system(size: POS.posSizeSymbol))
                                .accessibilityLabel(verified ?? String(localized: "未验证"))
                        }
                    }.frame(width: POS.posSizeBadge).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: POS.posSpace4) {
                        Text(verbatim: verified ?? client).font(.posTitle).truncationMode(.middle)
                        Text(verbatim: purpose).font(.posControl).foregroundStyle(secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(localized: "\(seconds.formatted()) 秒")).font(.posTime).fixedSize()
                        .foregroundStyle(seconds <= 10 ? (scheme == .dark ? Color.orange : POS.posTextWarning) : secondary)
                    Image(systemName: "chevron.right").font(.posMeta).foregroundStyle(secondary).accessibilityHidden(true)
                }
                .padding(.horizontal, POS.posSpace12).frame(minHeight: POS.posSizeEntry)
                .background(accent.opacity(hovered ? 0.09 : 0), in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
                .contentShape(Rectangle())
            }
            .buttonStyle(POSNavigationButton()).onHover { hovered = $0 }
            .disabled(seconds == 0)
            .help(preview == nil ? String(localized: "正在查找匹配的资料…") : String(localized: "查看申请"))
        }
    }
}

/// Retain only the user-chosen ID. A dismissal, queue reorder or new first
/// request must never transfer a selection or initiate a decision.
struct ReviewRequestSheet: View {
    struct Target: Identifiable { let id: String }
    @ObservedObject var access: LocalAccess
    let target: Target
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let current = access.pendingReviews.first { $0.id == target.id }
        let isFirst = access.attention?.id == target.id
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "待审批")).font(.posSection)
                if current != nil && !isFirst {
                    Text(String(localized: "前面的申请处理后可审批")).font(.posMeta).foregroundStyle(.secondary)
                }
                Spacer()
                Button(String(localized: "稍后处理")) { dismiss() }
                    .keyboardShortcut(.cancelAction).buttonStyle(.plain)
                    .foregroundStyle(scheme == .dark ? Color.secondary : Color.hint)
            }
            .padding(.horizontal, POS.posSpace20).frame(height: POS.posSizeHeader)
            Divider()
            if let current {
                let deadline = ReviewInboxQuery.deadline(current.expires, preview: current.preview)
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    if let ticket = current.preview, ticket.id == target.id {
                        // LocalAccess.respond and the existing popup accept only the first ticket.
                        AgentApprovalView(access: access, ticket: ticket, pid: isFirst ? access.process ?? 0 : 0,
                                          island: scheme == .dark, collapse: { dismiss() })
                            .id(ticket.id)
                            .disabled(!isFirst || clock.date >= deadline)
                    } else if current.preview == nil {
                        preparing(client: current.client, purpose: current.purpose,
                                  seconds: ReviewInboxQuery.seconds(until: deadline, at: clock.date))
                    } else {
                        Text(String(localized: "申请已结束。"))
                    }
                }
            } else {
                Text(String(localized: "申请已结束。")).onAppear { dismiss() }
            }
        }
        .frame(width: 504, height: 548, alignment: .top)
        .background(scheme == .dark ? POS.posSurfaceSelected : POS.posSurfacePaper)
        .foregroundStyle(scheme == .dark ? Color.primary : Color.ink)
        .scrollIndicators(.never)
    }

    private func preparing(client: String, purpose: String, seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack {
                Text(verbatim: client).font(.posTitle).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(String(localized: "\(seconds.formatted()) 秒")).font(.posTime).fixedSize()
            }
            Text(verbatim: purpose).font(.posReading).lineLimit(3)
            Spacer()
            ProgressView(String(localized: "正在查找匹配的资料…")).frame(maxWidth: .infinity)
            Spacer()
            if access.preparingClient(target.id) != nil {
                Button(String(localized: "拒绝")) { access.declineLockedRequest(id: target.id) }
                    .buttonStyle(POSChoice()).disabled(seconds == 0)
            }
        }.padding(POS.posSpace20)
    }
}
