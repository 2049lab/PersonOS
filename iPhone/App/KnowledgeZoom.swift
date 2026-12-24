import UIKit

/// Keep edge gestures on the stationary viewport. Only the live reader moves.
/// The underlying grid owns its own cells throughout, including during dismissal.
@MainActor
final class KnowledgeZoom: UIView, UIGestureRecognizerDelegate {
    private enum Phase { case waiting, expanding, reading, dragging, closing, finished }
    private var phase: Phase = .waiting
    private let shade = UIView()
    private let surface = UIView()
    private weak var cover: UIView?
    private var motion: UIViewPropertyAnimator?
    private var dragCenter = CGPoint.zero
    private var dragScale: CGFloat = 1
    private var dragRadius: CGFloat = 0
    private var direction: CGFloat = 1
    private var dragShade: CGFloat = 0
    private var lastPan: (distance: CGFloat, time: CFTimeInterval)?
    private var lastSize = CGSize.zero
    private weak var grid: UIView?
    private var tile: CGRect
    private let onFinish: () -> Void

    var isClosing: Bool { phase == .closing }
    var waiting: Bool { phase == .waiting }

    init(window: UIWindow, grid: UIView, tile: CGRect, onFinish: @escaping () -> Void) {
        self.grid = grid
        self.tile = tile
        self.onFinish = onFinish
        super.init(frame: window.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityViewIsModal = true
        shade.backgroundColor = .black
        shade.alpha = 0
        shade.frame = bounds
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(shade)
        surface.clipsToBounds = true
        surface.layer.cornerCurve = .continuous
        surface.backgroundColor = .systemGroupedBackground
        surface.isHidden = true
        addSubview(surface)
        lastSize = bounds.size
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        window.addSubview(self)
    }

    required init?(coder: NSCoder) { nil }

    func retarget(_ rect: CGRect) {
        guard phase != .finished, !isClosing else { return }
        tile = rect
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard lastSize != bounds.size else { return }
        lastSize = bounds.size
        guard phase != .waiting && phase != .finished else { return }
        if isClosing {
            finish()
            return
        }
        stop()
        surface.subviews.first?.frame = bounds
        expandFully()
        phase = .reading
    }

    func open(_ reader: UIView) {
        guard waiting else { return }
        reader.frame = bounds
        reader.autoresizingMask = []
        reader.isUserInteractionEnabled = true
        reader.accessibilityElementsHidden = false
        surface.addSubview(reader)
        surface.isHidden = false
        UIView.performWithoutAnimation {
            expandFully()
            collapse()
        }
        if !UIAccessibility.isReduceMotionEnabled {
            // The crop travels with the reader. Nothing is placed over the scrolling grid.
            let face = tileFace()
            UIView.animate(withDuration: 0.08, delay: 0.018, options: [.allowUserInteraction, .curveEaseInOut]) {
                face?.alpha = 0
            } completion: { _ in
                face?.removeFromSuperview()
            }
        }
        expand()
    }

    private func tileFace() -> UIView? {
        cover?.removeFromSuperview()
        guard let grid,
            let face = grid.resizableSnapshotView(
                from: tile, afterScreenUpdates: false,
                withCapInsets: .zero)
        else { return nil }
        let scale = max(tile.width / bounds.width, tile.height / bounds.height)
        face.center = CGPoint(x: bounds.midX, y: bounds.midY)
        face.transform = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
        face.isUserInteractionEnabled = false
        face.accessibilityElementsHidden = true
        surface.addSubview(face)
        cover = face
        return face
    }

    // Crop a uniformly scaled view instead of changing the web layout on every frame.
    private func collapse() {
        shade.alpha = 0
        guard !UIAccessibility.isReduceMotionEnabled, let grid else {
            surface.alpha = 0
            return
        }
        let target = grid.convert(tile, to: self)
        let scale = max(target.width / bounds.width, target.height / bounds.height)
        guard scale.isFinite && scale > 0 else { return }
        let size = CGSize(width: target.width / scale, height: target.height / scale)
        surface.bounds = CGRect(
            x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
            width: size.width, height: size.height)
        surface.center = CGPoint(x: target.midX, y: target.midY)
        surface.transform = CGAffineTransform(scaleX: scale, y: scale)
        surface.layer.cornerRadius = min(16, target.height / 2) / scale
    }

    private func expandFully() {
        surface.transform = .identity
        surface.bounds = bounds
        surface.center = CGPoint(x: bounds.midX, y: bounds.midY)
        surface.layer.cornerRadius = 0
        surface.alpha = 1
        shade.alpha = 0.16
    }

    private func expand() {
        phase = .expanding
        animate(opening: true)
    }

    func close() {
        guard phase != .finished, !isClosing else { return }
        if waiting {
            finish()
            return
        }
        freeze()
        phase = .closing
        // The very next finger can scroll the live grid, even before the spring settles.
        isUserInteractionEnabled = false
        accessibilityViewIsModal = false
        if !UIAccessibility.isReduceMotionEnabled, let face = tileFace() {
            face.alpha = 0
            UIView.animate(withDuration: 0.085, delay: 0.06, options: [.allowUserInteraction, .curveEaseInOut]) {
                face.alpha = 1
            }
        }
        animate(opening: false)
    }

    private func animate(opening: Bool) {
        let duration: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0.12 : (opening ? 0.43 : 0.35)
        let next = UIViewPropertyAnimator(duration: duration, dampingRatio: 0.89)
        next.isUserInteractionEnabled = true
        next.addAnimations { [weak self] in
            if opening { self?.expandFully() } else { self?.collapse() }
        }
        next.addCompletion { [weak self, weak next] _ in
            guard let self, let next, self.motion === next else { return }
            self.motion = nil
            if opening { self.phase = .reading } else { self.finish() }
        }
        motion = next
        next.startAnimation()
    }

    private func stop() {
        let running = motion
        motion = nil
        running?.stopAnimation(true)
    }

    /// Starting a drag midway through a spring must use what is on screen right now.
    private func freeze() {
        guard motion != nil, let visible = surface.layer.presentation() else {
            stop()
            return
        }
        let center = visible.position
        let crop = visible.bounds
        let scale = visible.affineTransform()
        let alpha = CGFloat(visible.opacity)
        let radius = visible.cornerRadius
        let dim = CGFloat(shade.layer.presentation()?.opacity ?? 0)
        stop()
        UIView.performWithoutAnimation {
            surface.center = center
            surface.bounds = crop
            surface.transform = scale
            surface.layer.cornerRadius = radius
            surface.alpha = alpha
            shade.alpha = dim
        }
    }

    func finish() {
        guard phase != .finished else { return }
        phase = .finished
        stop()
        cover?.removeFromSuperview()
        removeFromSuperview()
        onFinish()
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let x = touch.location(in: self).x
        guard x < 26 || x > bounds.width - 26 else { return false }
        direction = x < bounds.midX ? 1 : -1
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, !isClosing else { return false }
        let velocity = pan.velocity(in: self)
        return velocity.x * direction > abs(velocity.y)
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        handleEdge(pan.state, movement: pan.translation(in: self), speed: pan.velocity(in: self).x)
    }

    func handleEdge(_ state: UIGestureRecognizer.State, movement: CGPoint, speed: CGFloat,
                    time: CFTimeInterval = CACurrentMediaTime()) {
        let distance = max(0, movement.x * direction)
        let fraction = min(1, distance / max(1, bounds.width))
        switch state {
        case .began:
            if waiting {
                finish()
                return
            }
            freeze()
            phase = .dragging
            lastPan = nil
            dragCenter = surface.center
            dragScale = surface.transform.a
            dragRadius = surface.layer.cornerRadius
            dragShade = shade.alpha
            fallthrough
        case .changed:
            guard phase == .dragging else { return }
            if lastPan == nil || abs((lastPan?.distance ?? 0) - distance) >= 2 { lastPan = (distance, time) }
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            // As the surface shrinks around its center, its near edge still tracks the finger.
            let scale = dragScale * (1 - 0.60 * min(fraction, 0.74))
            let inset = surface.bounds.width * (dragScale - scale) / 2
            surface.center = CGPoint(
                x: dragCenter.x + direction * (distance - inset), y: dragCenter.y + movement.y * 0.64)
            surface.transform = CGAffineTransform(scaleX: scale, y: scale)
            surface.layer.cornerRadius = dragRadius + (54 - dragRadius) * min(1, distance / 54)
            shade.alpha = dragShade * (1 - fraction)
        case .ended, .failed, .cancelled:
            guard phase == .dragging else { return }
            // UIKit may report the velocity from before a stationary hold on finger-up.
            let paused = lastPan.map { time - $0.time > 0.10 && abs(distance - $0.distance) < 3 } ?? false
            let projected = distance + (paused ? 0 : speed * direction * 0.15)
            if state == .ended, distance > 14, projected > bounds.width * 0.31 { close() } else { expand() }
        default: break
        }
    }
}

/// Observe the first contact without competing with scrolling or delaying delivery to WebKit.
final class KnowledgeGridContact: UIGestureRecognizer {
    var onContact: (() -> Void)?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
        onContact?()
    }
}
