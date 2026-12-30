import SwiftUI

/// Sorted seconds and cumulative weights let a frame sample only visible pixels.
/// No titles, messages or other user content pass through the drawing code.
struct TimelineSeries: Sendable {
    enum Kind: Equatable, Sendable {
        case change, summary, original(Category), connector(String), activity
        var symbol: String {
            switch self {
            case .change: "point.3.connected.trianglepath.dotted"
            case .summary: "text.alignleft"
            case .original(.session): "terminal"
            case .connector("微信"): "bubble.left.and.bubble.right"
            case .connector(let label) where WorkerSource(rawValue: label)?.isChat == true: "message"
            case .connector("Sayver"), .original(.audio): "waveform"
            case .original(.photo): "photo"
            case .connector: "doc.text"
            case .original(.file): "folder"
            case .original(let kind): kind.icon
            default: "tray"
            }
        }
        // Connector lookups still use the original name, even in a localized interface.
        var title: String {
            if case .connector(let name) = self { return name }
            return displayTitle
        }
        var displayTitle: String {
            switch self {
            case .change: String(localized: "变化")
            case .summary: String(localized: "会话摘要")
            case .connector(let name): DesktopLabels.source(name)
            case .original(.session): String(localized: "AI 输入")
            case .original(.photo): String(localized: "影像")
            case .original(.file): String(localized: "资料")
            case .original(let kind): kind.title
            case .activity: String(localized: "原件")
            }
        }
        var color: Color {
            switch self {
            case .change: Color(po: 0xAF612F)
            case .summary: Color(po: 0x7874B7)
            case .original(.session): Color(po: 0x337F75)
            case .original(.journal): Color(po: 0x8474BC)
            case .original(.web): Color(po: 0xB77165)
            case .connector("微信"): Color(po: 0x75B895)
            case .connector(let label) where WorkerSource(rawValue: label)?.isChat == true: Color(po: 0x668EBC)
            case .connector("Sayver"), .original(.audio): Color(po: 0xBA7842)
            case .original(.photo): Color(po: 0xCC9370)
            case .connector: Color(po: 0x9976B5)
            default: Color(po: 0x7D949F)
            }
        }
    }
    let id = UUID()
    let kind: Kind
    let times: [Double]
    private let weights: [Int]?
    init(kind: Kind, times: [Double]) {
        self.kind = kind
        self.times = times.filter(\.isFinite).sorted()
        weights = nil
    }
    init(kind: Kind, samples: [(Double, Int)]) {
        self.kind = kind
        let sorted = samples.filter { $0.0.isFinite && $0.1 > 0 }.sorted { $0.0 < $1.0 }
        times = sorted.map(\.0)
        var sums = [0]
        for row in sorted { sums.append(sums[sums.count - 1] + row.1) }
        weights = sums
    }
    private func index(_ value: Double) -> Int {
        var low = 0, high = times.count
        while low < high {
            let mid = low + (high - low) / 2
            if times[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }
    private func cumulative(_ boundary: Double) -> Int {
        let i = index(boundary)
        return weights?[i] ?? i
    }
    func count(in window: DateInterval) -> Int {
        cumulative(window.end.timeIntervalSince1970) - cumulative(window.start.timeIntervalSince1970)
    }
    func bins(in window: DateInterval, columns: Int) -> [Int] {
        guard columns > 0 else { return [] }
        let start = window.start.timeIntervalSince1970
        var previous = cumulative(start)
        return (1...columns).map { column in
            let t = column == columns ? window.end.timeIntervalSince1970 :
                start + window.duration * Double(column) / Double(columns)
            let next = cumulative(t)
            defer { previous = next }
            return next - previous
        }
    }
}

/// Continuous time for gesture tracking; calendar conversion happens only at selection boundaries.
struct TimelineViewport {
    let window: DateInterval
    let domain: DateInterval
    func date(_ fraction: Double) -> Date {
        window.start.addingTimeInterval(min(window.duration - 0.001, max(0, fraction * window.duration)))
    }
    func position(_ date: Date) -> Double {
        date.timeIntervalSince(window.start) / window.duration
    }
    func transform(scale: Double, at fraction: Double, pan: Double = 0) -> DateInterval {
        let duration = min(domain.duration, max(900, window.duration * scale))
        let next = window.start.addingTimeInterval((window.duration - duration) * fraction + pan * window.duration)
        let start = max(domain.start, min(next, domain.end.addingTimeInterval(-duration)))
        return DateInterval(start: start, duration: duration)
    }

    static func initial(_ lens: MemoryLens) -> DateInterval {
        if let custom = lens.chartWindow { return custom }
        if let span = lens.viewport { return span }
        let cal = MemoryLens.calendar
        if let span = lens.selection, span.duration > 90 * 86_400 { return span }
        let end = Dates.shift(cal.startOfDay(for: lens.anchor), 1)
        return DateInterval(start: Dates.shift(end, -90), end: end)
    }
    static func extent(_ series: [TimelineSeries], including initial: DateInterval) -> DateInterval {
        let beginning = series.compactMap { $0.times.first }.min().map(Date.init(timeIntervalSince1970:)) ?? initial.start
        let latest = series.compactMap { $0.times.last }.max().map(Date.init(timeIntervalSince1970:)) ?? initial.end
        let cal = MemoryLens.calendar
        let first = min(initial.start, beginning)
        let last = max(initial.end.addingTimeInterval(-0.001), latest, Date())
        return DateInterval(start: cal.dateInterval(of: .year, for: first)?.start ?? first,
                            end: cal.dateInterval(of: .year, for: last)?.end ?? initial.end)
    }
}
