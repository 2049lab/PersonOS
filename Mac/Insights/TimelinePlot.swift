import SwiftUI

/// The material chart uses one logarithmic height for a bucket. The colored
/// portions preserve relative counts. Interpretations never inflate that count.
struct TimelinePlot {
    let series: [TimelineSeries]
    let viewport: TimelineViewport
    let width: CGFloat
    let range: DateInterval?
    let hover: CGPoint?

    static let ink = Color(po: 0x176A59)
    static let tint = Color(po: 0xE6F3EF)
    var window: DateInterval { viewport.window }
    var span: CGFloat { max(1, width) }
    var compact = false
    var bottom: CGFloat { compact ? 61 : 91 }
    var height: CGFloat { bottom + 17 }
    var close: Bool { window.duration <= 86400 * 2 }
    func fraction(_ x: CGFloat) -> Double { min(1, max(0, x / span)) }
    func x(_ date: Date) -> Double { viewport.position(date) * span }
    func center(_ day: Date) -> Double {
        guard let slot = MemoryLens.calendar.dateInterval(of: .day, for: day) else { return x(day) }
        return x(slot.start.addingTimeInterval(slot.duration / 2))
    }

    var columns: Int {
        let days = window.duration / 86400
        let unit = days > 4 ? 86400.0 : days >= 0.5 ? 3600 : 60
        return max(1, min(Int(span / 5), Int(ceil(window.duration / unit))))
    }

    func interval(at point: CGPoint) -> DateInterval {
        let n = Double(columns)
        let i = min(n - 1, floor(fraction(point.x) * n))
        let start = window.start.addingTimeInterval(i * window.duration / n)
        return DateInterval(start: start, end: window.start.addingTimeInterval((i + 1) * window.duration / n))
    }

    var hovered: DateInterval? {
        guard let hover, hover.y < bottom else { return nil }
        return interval(at: hover)
    }

    var legendPeriod: DateInterval { hovered ?? range ?? window }
    var legendLabel: String {
        let period = legendPeriod
        let cal = MemoryLens.calendar
        let date = cal.dateComponents([.month, .day, .hour, .minute], from: period.start)
        let day = "\(date.month!)/\(date.day!)"
        if period.duration < 86400, hovered != nil || (range == nil && close) {
            let end = cal.dateComponents([.hour, .minute], from: period.end)
            func clock(_ c: DateComponents) -> String { String(format: "%02d:%02d", c.hour!, c.minute!) }
            return day + " " + clock(date) + " – " + clock(end)
        }
        if period.isSingleCalendarDay { return day }
        let last = cal.dateComponents([.month, .day], from: period.end.addingTimeInterval(-0.001))
        return day + " – \(last.month!)/\(last.day!)"
    }

    private func drawSeries(_ context: inout GraphicsContext, floor: Double) {
        let n = columns
        let step = span / Double(n)
        let rows = series.filter { $0.kind != .change }
        let bins = rows.map { $0.bins(in: window, columns: n) }
        let totals = (0..<n).map { i in bins.reduce(0) { $0 + $1[i] } }
        let peak = max(1, log1p(Double(totals.max() ?? 0)))
        let changes = series.first { $0.kind == .change }?.bins(in: window, columns: n)
        let bar = min(65, step - min(5, max(1, step * 0.17)))
        var paths = Array(repeating: Path(), count: rows.count)
        var dots = Path()
        for i in 0..<n {
            let sum = totals[i]
            let mid = (Double(i) + 0.5) * step
            var y = floor
            if sum > 0 {
                let h = (floor - 13) * log1p(Double(sum)) / peak
                for k in rows.indices where bins[k][i] > 0 {
                    let part = h * Double(bins[k][i]) / Double(sum)
                    y -= part
                    paths[k].addRect(CGRect(x: mid - bar / 2, y: y, width: bar, height: part))
                }
            }
            if let changes, changes[i] > 0 {
                dots.addEllipse(in: CGRect(x: mid - 2.6, y: y - 8, width: 5.2, height: 5.2))
            }
        }
        for k in rows.indices { context.fill(paths[k], with: .color(rows[k].kind.color.opacity(0.91))) }
        context.fill(dots, with: .color(TimelineSeries.Kind.change.color))
    }

    func renderBase(_ context: inout GraphicsContext) {
        let floor = bottom - 23
        let muted = Color(po: 0x63756F)
        func box(_ a: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color) {
            if w > 0 { context.fill(Path(CGRect(x: a,y: y,width: w,height: h)), with: .color(color)) }
        }
        box(0, floor, span, 1, POS.posLineLight)
        for (date, label) in ticks() {
            let xx = x(date)
            box(xx, 4, 0.7, floor - 4, POS.posLineLight)
            context.draw(Text(label).font(.system(size: 11.5)).foregroundColor(muted),
                         at: CGPoint(x: min(span - 21, max(20, xx)), y: floor + 13), anchor: .center)
        }
        drawSeries(&context, floor: floor)
        let domain = viewport.domain
        let cal = MemoryLens.calendar
        let lastDay = domain.end.addingTimeInterval(-0.001)
        let start = cal.component(.year, from: domain.start)
        let end = cal.component(.year, from: lastDay)
        let y = bottom + 8
        let left = start == end ? "\(cal.component(.month, from: domain.start))月" : String(start)
        let right = start == end ? "\(cal.component(.month, from: lastDay))月" : String(end)
        for (value, xx) in [(left, 15.0), (right, span - 15)] {
            context.draw(Text(value).font(.system(size: 10.5)).foregroundColor(muted),
                         at: CGPoint(x: xx, y: y), anchor: .center)
        }
        let scale = TimelineViewport(window: domain, domain: domain)
        let track = max(1, span - 80)
        box(40, y - 1.5, track, 3, Color(po: 0xDFEBE6))
        let size = min(track, max(9, window.duration / domain.duration * track))
        let begin = min(track - size, max(0, scale.position(window.start) * track))
        let thumb = CGRect(x: 40 + begin, y: y - 3.5, width: size, height: 7)
        context.fill(Path(roundedRect: thumb, cornerRadius: 3.5), with: .color(Self.ink.opacity(0.8)))
    }
    func renderSelection(_ context: inout GraphicsContext) {
        let floor = bottom - 23
        if let range, !close {
            let a = max(0, x(range.start)), b = min(span, x(range.end))
            if b > a {
                context.fill(Path(CGRect(x: a, y: 3, width: b - a, height: floor - 3)), with: .color(Self.ink.opacity(0.11)))
            }
            let left = center(range.start), right = center(range.end.addingTimeInterval(-0.001))
            for xx in (left == right ? [left] : [left, right]) where (0...span).contains(xx) {
                context.fill(Path(CGRect(x: xx - 1, y: 4, width: 2, height: floor - 3)), with: .color(Self.ink))
                let grip = Path(ellipseIn: CGRect(x: xx-4.5,y: 0,width: 9,height: 9))
                context.fill(grip, with: .color(Self.ink))
                context.stroke(grip, with: .color(.white), lineWidth: 1)
            }
        }
        if let hovered {
            let xx = x(hovered.start), width = x(hovered.end) - xx
            context.fill(Path(CGRect(x: xx, y: 2, width: width, height: floor - 2)), with: .color(Self.ink.opacity(0.08)))
            context.fill(Path(CGRect(x: xx + width / 2, y: 2, width: 1, height: floor - 2)), with: .color(Self.ink))
        }
    }

    func ticks() -> [(Date, String)] {
        let cal = MemoryLens.calendar
        let minimum = window.duration / max(2, span / 62)
        let days = minimum / 86400
        let candidates = [1,2,5,10,15,30,60,120,180,240,360,480,720,1440,2880,4320,7200,10080,20160]
        let unit: Calendar.Component
        let stride: Int
        var date: Date
        if days > 14 {
            unit = .month
            stride = [1,2,3,6,12,24,36,60,120].first { Double($0) * 30 >= days } ?? 240
            date = cal.dateInterval(of: .year, for: window.start)?.start ?? window.start
        } else {
            let minutes = candidates.first { Double($0 * 60) >= minimum } ?? 20160
            unit = minutes >= 1440 ? .day : .minute
            stride = unit == .day ? minutes / 1440 : minutes
            date = cal.startOfDay(for: window.start)
            if unit == .minute {
                date = date.addingTimeInterval(floor(window.start.timeIntervalSince(date) / Double(60 * stride)) * Double(60 * stride))
            }
        }
        var result = [(Date, String)](), previous = -Double.infinity
        while date < window.end && result.count < 100 {
            let point = x(date)
            if date >= window.start && point - previous >= 45 {
                let c = cal.dateComponents([.year,.month,.day,.hour,.minute], from: date)
                let label: String
                if unit == .month {
                    label = c.month == 1 || stride >= 12 ? "\(c.year!)年" : "\(c.month!)月"
                } else if unit == .day || (window.duration > 86400 && c.hour == 0 && c.minute == 0) {
                    label = "\(c.month!)/\(c.day!)"
                } else {
                    label = String(format: "%02d:%02d", c.hour!, c.minute!)
                }
                result.append((date, label))
                previous = point
            }
            guard let next = cal.date(byAdding: unit, value: stride, to: date), next > date else { break }
            date = next
        }
        return result
    }
}

/// Pointer movements redraw only the cursor and range, not the series or calendar.
struct TimelineChartBase: View, Equatable {
    let plot: TimelinePlot

    static func == (lhs: Self, rhs: Self) -> Bool {
        let a = lhs.plot, b = rhs.plot
        return a.compact == b.compact && a.width == b.width && a.window == b.window && a.viewport.domain == b.viewport.domain &&
            a.series.elementsEqual(b.series) { $0.id == $1.id }
    }

    var body: some View {
        Canvas { context, _ in plot.renderBase(&context) }
    }
}
