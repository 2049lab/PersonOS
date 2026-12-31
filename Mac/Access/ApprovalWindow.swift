import AppKit
import SwiftUI

/// A request belongs to the current workspace. Never activate the main app just
/// to ask a question, and never reuse a previous request's selection or preview.
@MainActor final class AccessPanel {
    private enum Stage: Equatable {
        case locked(String), preparing(String), review(String), cloud(CloudReadRequest)
    }
    private(set) var window: NSPanel?
    private var current: Stage?
    private var deferredCloudID: String?
    private static let width: CGFloat = 420

    func conceal() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        current = nil
    }

    func reset() {
        conceal()
        deferredCloudID = nil
    }

    func show(_ access: LocalAccess, _ cloud: PersonCloud?, unlocked: Bool, unlock: @escaping () -> Void) {
        if cloud?.pending?.id != deferredCloudID { deferredCloudID = nil }
        if let attention = access.attention, attention.expires > Date() {
            if unlocked, let ticket = access.first, ticket.id == attention.id {
                present(.review(ticket.id)) { maximum in
                    AgentApprovalView(access: access, ticket: ticket, pid: access.process ?? 0,
                                      maximumHeight: maximum, interactive: true)
                }
            } else {
                let locked = !unlocked || !access.sessionActive()
                present(locked ? .locked(attention.id) : .preparing(attention.id)) { _ in
                    WaitingApprovalView(locked: locked, unlock: unlock) {
                        access.declineLockedRequest(id: attention.id)
                    }
                }
            }
        } else if unlocked, let cloud, let request = cloud.pending, deferredCloudID != request.id {
            present(.cloud(request)) { [weak self] maximum in
                CloudApprovalView(cloud: cloud, request: request, postpone: {
                    guard !cloud.busy, self?.current == .cloud(request) else { return }
                    self?.deferredCloudID = request.id
                    self?.conceal()
                }, maximumHeight: maximum)
            }
        } else {
            conceal()
        }
    }

    private func present<Content: View>(_ stage: Stage, @ViewBuilder content: (CGFloat) -> Content) {
        if let window, current == stage {
            if !window.isVisible { window.orderFrontRegardless() }
            return
        }
        conceal()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let maximum = min(600, bounds.height)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 340),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = String(localized: "PersonOS 请求授权")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.isMovableByWindowBackground = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.backgroundColor = .windowBackgroundColor
        current = stage
        window = panel

        let view = content(maximum)
            .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
            .environment(\.locale, .autoupdatingCurrent)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { [weak self, weak panel] height in
                guard let panel, panel === self?.window, height > 0 else { return }
                let area = panel.screen?.visibleFrame.insetBy(dx: 12, dy: 12) ?? bounds
                Self.place(panel, height: min(height, maximum), in: area, center: panel.frame.centerPoint)
            }
            .ignoresSafeArea()
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        Self.place(panel, height: min(host.fittingSize.height, maximum), in: bounds, center: bounds.centerPoint)
        panel.orderFrontRegardless()
    }

    private static func place(_ panel: NSPanel, height: CGFloat, in area: NSRect, center: NSPoint) {
        let h = min(area.height, max(180, ceil(height)))
        let x = max(area.minX, min(center.x - width / 2, area.maxX - width))
        let y = max(area.minY, min(center.y - h / 2, area.maxY - h))
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: h)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

private extension NSRect {
    var centerPoint: NSPoint { NSPoint(x: midX, y: midY) }
}

struct WaitingApprovalView: View {
    let locked: Bool
    let unlock: () -> Void
    let deny: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ApprovalHeading(symbol: "lock.fill", caption: String(localized: "本机读取申请"))
            HStack(spacing: 10) {
                if !locked { ProgressView().controlSize(.small) }
                Text(locked ? String(localized: "解锁后查看申请方和内容。仍需你确认才会发送。")
                            : String(localized: "正在查找匹配的资料…"))
                    .font(.posControl).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity).padding(16)
            .background(.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Button(String(localized: "拒绝"), action: deny).keyboardShortcut(.cancelAction)
                Spacer()
                if locked {
                    Button(action: unlock) { Label(String(localized: "解锁查看"), systemImage: "touchid") }
                }
            }.controlSize(.large)
        }.padding(24).background(ApprovalSurface())
    }
}
