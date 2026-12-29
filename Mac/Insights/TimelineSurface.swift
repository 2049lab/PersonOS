import SwiftUI

/// Confine wheel handling to the plot. Scroll views elsewhere retain native
/// momentum and a swipe crossing the boundary keeps its original recipient.
struct TimelineSurface: NSViewRepresentable {
    enum Event {
        case hover(CGPoint?), down(CGPoint, Int), drag(CGPoint), up(CGPoint)
        case transform(CGPoint, scale: Double, shift: Double)
    }

    let handle: (Event) -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.handle = handle }

    final class Surface: NSView {
        var handle: ((Event) -> Void)?
        private var tracking: NSTrackingArea?
        private var horizontal: Bool?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let next = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                .mouseMoved, .mouseEnteredAndExited], owner: self)
            addTrackingArea(next)
            tracking = next
        }
        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        override func mouseEntered(with event: NSEvent) { handle?(.hover(point(event))) }
        override func mouseMoved(with event: NSEvent) { handle?(.hover(point(event))) }
        override func mouseExited(with event: NSEvent) { handle?(.hover(nil)) }
        override func mouseDown(with event: NSEvent) { handle?(.down(point(event), event.clickCount)) }
        override func mouseDragged(with event: NSEvent) { handle?(.drag(point(event))) }
        override func mouseUp(with event: NSEvent) { handle?(.up(point(event))) }
        override func magnify(with event: NSEvent) {
            handle?(.transform(point(event), scale: exp(-event.magnification * 1.8), shift: 0))
        }
        override func scrollWheel(with event: NSEvent) {
            let pixels: Double = event.hasPreciseScrollingDeltas ? 1 : 18
            let dx = event.scrollingDeltaX * pixels, dy = event.scrollingDeltaY * pixels
            if event.phase.contains(.began) || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
                horizontal = nil
            }
            if dx == 0 && dy == 0 { return }
            if horizontal == nil { horizontal = abs(dx) > abs(dy) }
            if horizontal == true {
                handle?(.transform(point(event), scale: 1, shift: -dx))
            } else if event.momentumPhase.isEmpty {
                // Residual vertical momentum would travel several more octaves.
                handle?(.transform(point(event), scale: exp(-min(100,max(-100,dy)) * 0.006), shift: 0))
            }
        }
    }
}
