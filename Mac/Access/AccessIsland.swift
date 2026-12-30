import AppKit
import SwiftUI

/// The Context Island presentation, backed by the same local request and selection as the window.
@MainActor final class AccessIsland: NSObject, ObservableObject {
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
    @Published private(set) var awaitingUnlock = true
    @Published private(set) var ticket: LinkedRequest?
    @Published private(set) var decision: IslandDecision?
    private var afterReceipt: (() -> Void)?
    private(set) var window: NSPanel?
    private var id: String?
    private var timer: Task<Void, Never>?
    private var trim: Task<Void, Never>?
    private var hoverDelay: Task<Void, Never>?
    private weak var access: LocalAccess?
    private let pointer: () -> CGPoint
    private var pinned = false
    private var hovering = false
    private var geometry = Geometry(screen: .zero, notch: .zero)
    @Published private(set) var contentHeight: CGFloat = 356
    private var area: CGRect { geometry.frame(stage, reviewing: ticket != nil, contentHeight: contentHeight) }

    init(pointer: @escaping () -> CGPoint = { NSEvent.mouseLocation }) {
        self.pointer = pointer
    }

    func dismiss() {
        hoverDelay?.cancel()
        access = nil
        timer?.cancel()
        trim?.cancel()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        id = nil
        decision = nil
        afterReceipt = nil
        ticket = nil
        awaitingUnlock = true
        pinned = false
        stage = .compact
        contentHeight = 356
    }

    func present(_ access: LocalAccess, unlock: @escaping () -> Void) {
        guard let key = access.attention, key.expires > Date(),
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
        else { dismiss(); return }
        let locked = !access.sessionActive()
        let preview = locked ? nil : access.first
        let target = Geometry(screen)
        if key.id == id, target.screen == geometry.screen, target.notch == geometry.notch, window != nil {
            // A locked request and an unlocked lookup in progress both have
            // no preview. The sessionActive closure isn't observed by SwiftUI.
            if awaitingUnlock != locked { awaitingUnlock = locked }
            if preview?.id != ticket?.id { resize(stage, preview: preview) }
            return
        }
        dismiss()
        id = key.id
        self.access = access
        geometry = target
        awaitingUnlock = locked
        ticket = preview
        let panel = NSPanel(contentRect: area, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.title = String(localized: "PersonOS · 上下文审批")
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
                                                          requestID: key.id, unlock: unlock))
        host.sizingOptions = []
        panel.contentView = host
        window = panel
        panel.orderFrontRegardless()
        timer = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled, self?.id == key.id else { return }
            if self?.stage == .compact { self?.resize(.peek, preview: self?.ticket) }
            // Establish a baseline before arming the area. Landing under a stationary
            // pointer must never count as an intentional hover, even in an inactive app.
            self?.trackPointer()
            do {
                try await Task.sleep(for: .seconds(min(3, max(0, key.expires.timeIntervalSinceNow))))
                guard !Task.isCancelled, self?.id == key.id else { return }
                if self?.stage == .peek { self?.resize(.compact, preview: self?.ticket) }
                try await Task.sleep(for: .seconds(max(0, key.expires.timeIntervalSinceNow)))
            } catch { return }
            if !Task.isCancelled, self?.id == key.id { self?.dismiss() }
        }
    }

    private func trackPointer() {
        guard let host = window?.contentView else { return }
        hovering = area.contains(pointer())
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag]
        if hovering { options.insert(.assumeInside) }
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) {
        if event.window === window { updateHover() }
    }

    @objc(mouseExited:) func mouseExited(with event: NSEvent) {
        if event.window === window { updateHover() }
    }

    private func updateHover() {
        guard decision == nil, window != nil else { return }
        let inside = area.contains(pointer())
        guard inside != hovering else { return }
        hovering = inside
        hoverDelay?.cancel()
        guard !pinned, inside ? stage != .expanded : stage == .expanded else { return }
        hoverDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(inside ? 300 : 100)) } catch { return }
            guard !Task.isCancelled, let self, !pinned, decision == nil else { return }
            guard let key = access?.attention, key.id == id, key.expires > Date() else { dismiss(); return }
            guard area.contains(pointer()) == inside else { updateHover(); return }
            resize(inside ? .expanded : .compact, preview: ticket)
        }
    }

    func toggle() {
        guard decision == nil else { return }
        hoverDelay?.cancel()
        pinned = stage != .expanded
        resize(pinned ? .expanded : .compact, preview: ticket)
    }

    func pin() {
        hoverDelay?.cancel()
        pinned = true
    }

    func fit(_ height: CGFloat, for id: String) {
        guard stage == .expanded, ticket?.id == id, height.isFinite, height > 120,
              abs(height - contentHeight) > 1 else { return }
        contentHeight = height
        resize(.expanded, preview: ticket)
    }

    func showDecision(id: String, allowed: Bool, completion: @escaping () -> Void) {
        guard id == self.id, let window else { return }
        timer?.cancel()
        hoverDelay?.cancel()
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
        trim = Task { [weak self, weak panel] in
            if !reduce { try? await Task.sleep(for: .milliseconds(440)) }
            guard !Task.isCancelled else { return }
            panel?.setFrame(destination, display: false)
            self?.updateHover()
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
                            Image(systemName: "checkmark.shield.fill").accessibilityLabel(String(localized: "应用签名已验证"))
                        } else if request.identity == nil {
                            Text(String(localized: "未验证")).font(.system(size: 11)).foregroundStyle(Color(po: 0xEFC48C)).fixedSize()
                        }
                    }
                    Text(verbatim: request.readSummary)
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.73))
                } else {
                    Text(String(localized: "有 \(waiting.formatted()) 个本机读取申请"))
                    Text(locked ? String(localized: "解锁 PersonOS 后查看") : String(localized: "正在查找匹配的资料…"))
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
    let requestID: String
    let unlock: () -> Void

    private var locked: Bool { island.awaitingUnlock || !access.sessionActive() }

    var body: some View {
        let frame = geometry.frame(island.stage, reviewing: island.ticket != nil, contentHeight: island.contentHeight)
        let compact = island.stage == .compact
        let shape = IslandSilhouette(attached: geometry.attached, compact: compact)
        ZStack(alignment: .top) {
            Button(action: island.toggle) {
                Color.black.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(String(localized: "PersonOS 读取申请"))
            VStack(spacing: 0) {
                Color.clear.frame(height: geometry.notch.height).allowsHitTesting(false)
                switch island.stage {
                case .compact:
                    Group {
                        if geometry.attached {
                            Capsule().fill(Color(po: 0xAFD5FF)).frame(width: 32, height: 3)
                        } else {
                            Label(String(localized: "等你确认"), systemImage: "lock.shield").font(.system(size: 13, weight: .medium))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                case .peek:
                    IslandPeek(request: island.ticket, waiting: access.waitingCount, locked: locked)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                case .receipt:
                    if let decision = island.decision {
                        IslandDecisionStamp(decision: decision, onFinished: { island.endReceipt(id: requestID) })
                    }
                case .expanded:
                    if let request = island.ticket, !locked {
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
                Label(String(localized: "本机读取申请"), systemImage: locked ? "lock.fill" : "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if !locked, let client = access.preparingClient(requestID) {
                    Text(verbatim: client).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
            }
            if !locked {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "正在查找匹配的资料…"))
                        Text(String(localized: "只供你预览，尚未发送")).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(String(localized: "拒绝")) { access.declineLockedRequest(id: requestID) }
                        .buttonStyle(ApprovalButton(island: true, primary: false))
                }
            } else {
                Text(String(localized: "解锁后查看申请方和内容。仍需你确认才会发送。"))
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                HStack {
                    Button(String(localized: "拒绝")) { access.declineLockedRequest(id: requestID) }
                        .buttonStyle(ApprovalButton(island: true, primary: false))
                    Spacer()
                    Button(action: unlock) {
                        HStack(spacing: 6) {
                            Image(systemName: "touchid").symbolRenderingMode(.monochrome).foregroundStyle(.black)
                            Text(String(localized: "解锁查看"))
                        }
                    }
                        .buttonStyle(ApprovalButton(island: true, primary: true))
                }
            }
        }.padding(.horizontal, 22).frame(maxHeight: .infinity)
    }
}
