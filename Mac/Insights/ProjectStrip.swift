import SwiftUI

/// Hit testing and drawing share the exact same clusters. All observations
/// remain addressable in the inspector, even at a multi-year scale.
struct ProjectMark {
    let x: Double
    var steps: [ProjectTimeline.Step]
    var caption = ""
    var left = 0.0
    var width = 0.0
    var radius = 4.6
    var step: ProjectTimeline.Step?
    var latest: ProjectTimeline.Step { steps[steps.count - 1] }

    static func positions(_ steps: [ProjectTimeline.Step], in plot: TimelinePlot, selected: String? = nil) -> [Self] {
        var result = [Self]()
        for step in steps {
            guard let date = step.date, date >= plot.window.start, date < plot.window.end else { continue }
            let x = min(plot.span - 10, max(10, plot.x(date)))
            if let last = result.last, x - last.x < 21 {
                result[result.count - 1].steps.append(step)
            } else {
                result.append(Self(x: x, steps: [step]))
            }
        }
        var reserved = 3.0
        for i in result.indices {
            var mark = result[i]
            let chosen = mark.steps.first { $0.id == selected }
            let step = chosen ?? mark.latest
            mark.step = step
            mark.radius = mark.steps.count > 1 ? 9 : chosen == nil ? 4.6 : 6
            let next = i + 1 < result.count ? result[i+1].x - 12 : plot.span - 4
            let start = mark.x + mark.radius + 6
            let after = next - start
            let before = mark.x - mark.radius - 6 - reserved
            let reverse = before > after && (after < 92 || i == result.count - 1)
            let room = reverse ? before : after
            if room >= 32 {
                let label = step.change.map { room < 94 && $0.reviewed ? $0.kind : $0.title } ?? step.label
                let total = min(24, max(2, Int((room - 8) / 12.5)))
                var text = String(label.prefix(total + 1)).replacingOccurrences(of: "\n", with: " ")
                if text.count > total { text = String(text.prefix(total - 1)) + "…" }
                let width = Double((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium)]).width) + 7
                if width <= room {
                    mark.caption = text
                    mark.width = width
                    mark.left = reverse ? mark.x - mark.radius - 6 - width : start
                }
            }
            reserved = max(start + 2, mark.left + mark.width + 5)
            result[i] = mark
        }
        return result
    }

    func contains(_ value: CGFloat) -> Bool {
        abs(value - x) <= 10 || (width > 0 && value >= left && value <= left + width)
    }
}

struct ProjectStrip: View {
    let lane: ProjectTimeline.Lane
    let plot: TimelinePlot
    let grid: [CGFloat]
    let selected: String?
    let choose: (ProjectTimeline.Step?) -> Void
    let moveCursor: (Date) -> Void

    var body: some View {
        let points = ProjectMark.positions(lane.steps, in: plot, selected: selected)
        let prior = lane.steps.last { ($0.date ?? .distantFuture) < plot.window.start }
        return Canvas { context, size in
            let y = size.height * 0.5
            let tint = lane.tint
            func rect(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, color: Color) {
                guard width > 0 else { return }
                context.fill(Path(CGRect(x: x, y: top, width: width, height: height)), with: .color(color))
            }
            rect(0, 0, 1, size.height, color: POS.posLineStrong)
            for x in grid { rect(x, 0, 0.8, size.height, color: POS.posLineLight) }
            if let span = plot.range {
                let left = max(0,plot.x(span.start)), right = min(size.width,plot.x(span.end))
                rect(left, 0, right - left, size.height, color: TimelinePlot.ink.opacity(0.07))
                let axis = min(size.width-1, plot.center(span.end.addingTimeInterval(-0.001)))
                if right > left { rect(axis, 0, 1.5, size.height, color: TimelinePlot.ink.opacity(0.55)) }
            }
            if points.isEmpty {
                if let prior, let day = prior.date {
                    let text = "←  " + Dates.day(day) + "   " + (prior.change?.title ?? prior.label)
                    drawText(text, x: 12, y: y, available: size.width - 26, in: &context, color: POS.posTextSecond)
                } else if let step = lane.steps.last, step.date == nil {
                    drawText(step.label + " · 未记录保存时间", x: 12, y: y, available: size.width - 26,
                             in: &context, color: POS.posTextSecond)
                }
                return
            }
            if let first = points.first, let last = points.last, first.x != last.x {
                rect(first.x, y-1.5, last.x-first.x, 3, color: tint.opacity(0.22))
            }
            for point in points {
                let chosen = point.step?.id == selected
                let radius = point.radius
                let multi = point.steps.count > 1
                let frame = CGRect(x: point.x-radius, y: y-radius, width: 2*radius, height: 2*radius)
                let marker = Path(ellipseIn: frame)
                if chosen {
                    context.fill(Path(ellipseIn: frame.insetBy(dx: -4, dy: -4)), with: .color(tint.opacity(0.20)))
                }
                context.fill(marker, with: .color(.white))
                context.stroke(marker, with: .color(.white), lineWidth: 3)
                if multi || chosen || !lane.isClue {
                    context.fill(marker, with: .color(tint))
                } else {
                    context.stroke(marker, with: .color(tint), lineWidth: 2)
                }
                if multi {
                    let count = point.steps.count > 99 ? "…" : String(point.steps.count)
                    context.draw(Text(count).font(.system(size: 10, weight: .bold)).foregroundColor(.white),
                                 at: CGPoint(x: point.x, y: y))
                }
                if !point.caption.isEmpty {
                    let box = CGRect(x: point.left, y: y - 10, width: point.width, height: 20)
                    context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(.white.opacity(0.95)))
                    let label = Text(verbatim: point.caption).font(.system(size: 12.5, weight: .medium)).foregroundColor(tint)
                    context.draw(label, at: CGPoint(x: box.midX, y: y))
                }
            }
        }
        .contentShape(Rectangle())
        .allowsWindowActivationEvents(true)
        .gesture(SpatialTapGesture().onEnded { value in
            let x = value.location.x
            if let mark = points.first(where: { $0.contains(x) }) {
                choose(mark.step)
            } else if points.isEmpty, let prior {
                choose(prior)
            } else {
                moveCursor(plot.viewport.date(plot.fraction(x)))
            }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lane.title)
        .accessibilityValue("\(lane.steps.count) 条记录")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { choose(lane.steps.last) }
    }

    @discardableResult
    private func drawText(_ value: String, x: Double, y: Double, available: Double,
                          in context: inout GraphicsContext, color: Color, right: Bool = false) -> Double {
        guard available >= 30, !value.isEmpty else { return 0 }
        let cap = max(2, min(24, Int((available-7)/12.5)))
        let text = String(value.prefix(cap)).replacingOccurrences(of: "\n", with: " ") + (value.count > cap ? "…" : "")
        let resolved = context.resolve(Text(verbatim: text).font(.system(size: 12.5, weight: .medium)).foregroundColor(color))
        let w = resolved.measure(in: CGSize(width: 600, height: 22)).width + 7
        guard w <= available else { return 0 }
        let left = right ? x - w : x
        let frame = CGRect(x: left, y: y - 10, width: w, height: 20)
        context.fill(Path(roundedRect: frame, cornerRadius: 4), with: .color(.white.opacity(0.95)))
        context.draw(resolved, at: CGPoint(x: left + w / 2, y: y))
        return w
    }
}
