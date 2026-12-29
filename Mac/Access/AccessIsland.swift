import AppKit
import SwiftUI

/// The Context Island presentation, backed by the same local request and selection as the window.
@MainActor final class AccessIsland: ObservableObject {
    enum Stage { case compact, peek, expanded, receipt }
    struct Geometry {
        let screen: CGRect
        let notch: CGSize

        init(screen: CGRect, notch: CGSize) {
            self.screen = screen
            self.notch = notch
        }

        init(_ display: NSScreen) {
            screen = display.frame
            if let left = display.auxiliaryTopLeftArea, let right = display.auxiliaryTopRightArea,
               right.minX > left.maxX {
                notch = CGSize(width: ceil(right.minX - left.maxX), height: max(32, display.safeAreaInsets.top))
            } else { notch = .zero }
        }

        var attached: Bool { notch.height > 0 }
        func frame(_ mode: Stage, reviewing: Bool, contentHeight: CGFloat = 356) -> CGRect {
            let size: CGSize
            switch mode {
            case .compact:
                // Keep a small visible chin below the hardware until the owner responds.
                size = attached ? CGSize(width: notch.width + 24, height: notch.height + 9) : CGSize(width: 132, height: 34)
            case .peek:
                size = CGSize(width: max(316, notch.width + 36), height: notch.height + 68)
            case .expanded:
                let height = reviewing ? min(contentHeight, 580, screen.height - notch.height - 50) : 122
                size = CGSize(width: min((reviewing ? 470 : 338) + (attached ? 36 : 0), screen.width - 16),
                              height: notch.height + height)
            case .receipt:
                size = CGSize(width: max(notch.width + 36, 236), height: notch.height + 80)
            }
            return CGRect(x: round(screen.midX - size.width / 2),
                          y: screen.maxY - (attached ? 0 : 8) - size.height,
                          width: size.width, height: size.height)
        }
    }

    @Published private(set) var stage = Stage.compact
    @Published private(set) var ticket: LinkedRequest?
    @Published private(set) var decision: IslandDecision?
    private var afterReceipt: (() -> Void)?
    private(set) var window: NSPanel?
    private var id: String?
    private var timer: Task<Void, Never>?
    private var trim: Task<Void, Never>?
    private var pinned = false
    private var hovering = false
    private var geometry = Geometry(screen: .zero, notch: .zero)
    @Published private(set) var contentHeight: CGFloat = 356
    private var area: CGRect { geometry.frame(stage, reviewing: ticket != nil, contentHeight: contentHeight) }

    func dismiss() {
        timer?.cancel()
        trim?.cancel()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        id = nil
        decision = nil
        afterReceipt = nil
        ticket = nil
        pinned = false
        stage = .compact
        contentHeight = 356
    }

    func present(_ access: LocalAccess, unlock: @escaping () -> Void) {
        guard let key = access.attention, key.expires > Date(),
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
        else { dismiss(); return }
        let preview = access.sessionActive() ? access.first : nil
        let target = Geometry(screen)
        if key.id == id, target.screen == geometry.screen, target.notch == geometry.notch, window != nil {
            if preview?.id != ticket?.id { resize(stage, preview: preview) }
            return
        }
        dismiss()
        id = key.id
        geometry = target
        ticket = preview
        let panel = NSPanel(contentRect: area, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.title = "PersonOS · 上下文审批"
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.canHide = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        let host = NSHostingView(rootView: AccessIslandView(island: self, access: access, geometry: target,
                                                          expires: key.expires, requestID: key.id, unlock: unlock))
        host.sizingOptions = []
        panel.contentView = host
        window = panel
        panel.orderFrontRegardless()
        // A banner landing under a stationary cursor must not expose an excerpt.
        hovering = geometry.frame(.peek, reviewing: false).contains(NSEvent.mouseLocation)
        timer = Task { [weak self, weak access] in
            await Task.yield()
            guard !Task.isCancelled, self?.id == key.id else { return }
            self?.resize(.peek, preview: self?.ticket)
            let start = ContinuousClock.now
            var entered: ContinuousClock.Instant?
            while !Task.isCancelled, let self, let access, self.id == key.id {
                guard key.expires > Date(), access.attention?.id == key.id else { self.dismiss(); break }
                let inside = self.area.contains(NSEvent.mouseLocation)
                if inside != self.hovering {
                    self.hovering = inside
                    entered = ContinuousClock.now
                }
                if let since = entered, !self.pinned {
                    let elapsed = since.duration(to: .now)
                    if inside && elapsed >= .milliseconds(300) && self.stage != .expanded {
                        self.resize(.expanded, preview: self.ticket)
                        entered = nil
                    } else if !inside && elapsed >= .milliseconds(100) && self.stage == .expanded {
                        self.resize(.compact, preview: self.ticket)
                        entered = nil
                    }
                }
                if self.stage == .peek && start.duration(to: .now) >= .seconds(3) {
                    self.resize(.compact, preview: self.ticket)
                }
                try? await Task.sleep(for: .milliseconds(55))
            }
        }
    }

    func toggle() {
        guard decision == nil else { return }
        pinned = stage != .expanded
        resize(pinned ? .expanded : .compact, preview: ticket)
    }

    func pin() { pinned = true }

    func fit(_ height: CGFloat, for id: String) {
        guard stage == .expanded, ticket?.id == id, height.isFinite, height > 120,
              abs(height - contentHeight) > 1 else { return }
        contentHeight = height
        resize(.expanded, preview: ticket)
    }

    func showDecision(id: String, allowed: Bool, completion: @escaping () -> Void) {
        guard id == self.id, let window else { return }
        timer?.cancel()
        window.ignoresMouseEvents = true
        decision = allowed ? .allowed : .denied
        afterReceipt = completion
        resize(.receipt, preview: nil)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.endReceipt(id: id) }
        }
    }

    func endReceipt(id: String) {
        guard self.id == id, stage == .receipt else { return }
        timer?.cancel()
        resize(.compact, preview: nil)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self, self.id == id else { return }
            let done = afterReceipt
            dismiss()
            done?()
        }
    }

    private func resize(_ mode: Stage, preview: LinkedRequest?) {
        guard let panel = window else { return }
        trim?.cancel()
        let destination = geometry.frame(mode, reviewing: preview != nil, contentHeight: contentHeight)
        let growing = destination.height > panel.frame.height || destination.width > panel.frame.width
        if growing { panel.setFrame(destination, display: false) }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let spring = Animation.spring(response: growing ? 0.42 : 0.45, dampingFraction: growing ? 0.8 : 1)
        withAnimation(reduce ? nil : spring) {
            ticket = preview
            stage = mode
        }
        guard !growing else { return }
        trim = Task { [weak panel] in
            if !reduce { try? await Task.sleep(for: .milliseconds(440)) }
            guard !Task.isCancelled else { return }
            panel?.setFrame(destination, display: false)
        }
    }
}

/// Curved shoulders meet the menu bar. The hardware cutout stays entirely above the review.
struct IslandSilhouette: Shape {
    let attached: Bool
    let compact: Bool

    func path(in rect: CGRect) -> Path {
        if !attached {
            return Path(roundedRect: rect, cornerRadius: min(22, rect.height / 2), style: .continuous)
        }
        let shoulder: CGFloat = compact ? 8 : 18
        let corner: CGFloat = compact ? 13 : 24
        let body = rect.insetBy(dx: shoulder, dy: 0)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addCurve(to: CGPoint(x: body.minX, y: rect.minY + shoulder),
                   control1: CGPoint(x: rect.minX + shoulder * 0.68, y: rect.minY),
                   control2: CGPoint(x: body.minX, y: rect.minY + shoulder * 0.32))
        p.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY),
                 tangent2End: CGPoint(x: body.midX, y: body.maxY), radius: corner)
        p.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY),
                 tangent2End: CGPoint(x: body.maxX, y: body.minY), radius: corner)
        p.addLine(to: CGPoint(x: body.maxX, y: rect.minY + shoulder))
        p.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                   control1: CGPoint(x: body.maxX, y: rect.minY + shoulder * 0.32),
                   control2: CGPoint(x: rect.maxX - shoulder * 0.68, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Before an intentional hover, do not expose a title, search term, purpose or excerpt.
struct IslandPeek: View {
    let request: LinkedRequest?
    let waiting: Int
    let locked: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: locked ? "lock.fill" : "arrow.up.doc")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color(po: 0xA4CFFF))
            VStack(alignment: .leading, spacing: 4) {
                if let request, !locked {
                    HStack(spacing: 6) {
                        Text(verbatim: request.identity ?? request.client).lineLimit(1).truncationMode(.middle)
                        if request.signedApplication != nil {
                            Image(systemName: "checkmark.shield.fill").accessibilityLabel("应用签名已验证")
                        } else if request.identity == nil {
                            Text("未验证").font(.system(size: 11)).foregroundStyle(Color(po: 0xEFC48C)).fixedSize()
                        }
                    }
                    Text(verbatim: request.readSummary)
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.73))
                } else {
                    Text("有 \(waiting) 个本机读取申请")
                    Text(locked ? "解锁 PersonOS 后查看" : "正在查找匹配的资料…")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.73))
                }
            }.font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
        }.foregroundStyle(.white).padding(.horizontal, 22).lineLimit(1)
    }
}

struct AccessIslandView: View {
    @ObservedObject var island: AccessIsland
    @ObservedObject var access: LocalAccess
    let geometry: AccessIsland.Geometry
    let expires: Date
    let requestID: String
    let unlock: () -> Void

    var body: some View {
        let frame = geometry.frame(island.stage, reviewing: island.ticket != nil, contentHeight: island.contentHeight)
        let compact = island.stage == .compact
        let shape = IslandSilhouette(attached: geometry.attached, compact: compact)
        ZStack(alignment: .top) {
            Button(action: island.toggle) {
                Color.black.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("PersonOS 读取申请")
            VStack(spacing: 0) {
                Color.clear.frame(height: geometry.notch.height).allowsHitTesting(false)
                switch island.stage {
                case .compact:
                    Group {
                        if geometry.attached {
                            Capsule().fill(Color(po: 0xAFD5FF)).frame(width: 32, height: 3)
                        } else {
                            Label("等你确认", systemImage: "lock.shield").font(.system(size: 13, weight: .medium))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                case .peek:
                    IslandPeek(request: island.ticket, waiting: access.waitingCount, locked: !access.sessionActive())
                        .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                case .receipt:
                    if let decision = island.decision {
                        IslandDecisionStamp(decision: decision, onFinished: { island.endReceipt(id: requestID) })
                    }
                case .expanded:
                    if let request = island.ticket, access.sessionActive() {
                        AgentApprovalView(access: access, ticket: request, pid: access.process ?? 0,
                                          island: true, collapse: island.toggle, interacted: island.pin,
                                          measured: { island.fit($0, for: request.id) })
                            .id(request.id)
                    } else {
                        lockedReview
                    }
                }
            }.padding(.horizontal, geometry.attached && !compact ? 18 : 0)
        }
        .foregroundStyle(.white)
        .colorScheme(.dark)
        .frame(width: frame.width, height: frame.height)
        .background(Color.black).clipShape(shape)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var lockedReview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("本机读取申请", systemImage: "lock.fill").font(.system(size: 15, weight: .semibold))
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    Text("还剩 \(max(0, Int(ceil(expires.timeIntervalSince(clock.date))))) 秒")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if access.sessionActive() {
                Text("正在查找匹配的资料…").foregroundStyle(.secondary)
            } else {
                Text("解锁后查看申请方和内容。仍需你确认才会发送。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                HStack {
                    Button("拒绝") { access.declineLockedRequest(id: requestID) }
                        .buttonStyle(ApprovalButton(island: true, primary: false))
                    Spacer()
                    Button(action: unlock) {
                        HStack(spacing: 6) {
                            Image(systemName: "touchid").symbolRenderingMode(.monochrome).foregroundStyle(.black)
                            Text("解锁查看")
                        }
                    }
                        .buttonStyle(ApprovalButton(island: true, primary: true))
                }
            }
        }.padding(.horizontal, 22).frame(maxHeight: .infinity)
    }
}
