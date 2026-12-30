import AppKit
import QuartzCore

/// Child layers move with the upright bitmap, including when it is panned outside the viewport.
@MainActor
final class PhotoHighlights {
    private var marks: [(CGRect, CALayer)] = []

    func show(_ boxes: [CGRect], on image: CALayer) {
        for (_, mark) in marks { mark.removeFromSuperlayer() }
        marks.removeAll()
        for rect in boxes {
            let mark = CALayer()
            mark.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.24).cgColor
            mark.borderColor = NSColor.systemOrange.withAlphaComponent(0.9).cgColor
            mark.borderWidth = 1.5
            mark.cornerRadius = 3
            image.addSublayer(mark)
            marks.append((rect, mark))
        }
        layout(on: image)
    }

    func layout(on image: CALayer) {
        let w = image.bounds.width, h = image.bounds.height
        for (box, mark) in marks {
            let y = image.isGeometryFlipped ? 1 - box.maxY : box.minY
            mark.frame = CGRect(x: box.minX * w, y: y * h, width: box.width * w, height: box.height * h)
                .insetBy(dx: -3, dy: -2)
        }
    }
}
