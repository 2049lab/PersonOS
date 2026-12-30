import SwiftUI

/// Both the chart and the reader consume already authorized, local data.
struct MemoryTimeBand: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject private var store: TimelineReadingStore
    @ObservedObject private var context: TimelineContextStore
    @Binding var brushing: DateInterval?

    init(owner: PersonModel, brushing: Binding<DateInterval?>) {
        self.owner = owner
        store = owner.sessionReadingStore
        context = owner.timelineContext
        _brushing = brushing
    }

    private struct Scope: Equatable {
        let revision, previews: Int
        let visible: Bool
    }

    @State private var loaded: Scope?
    @State private var originals: [TimelineSeries] = []
    @State private var unavailable = false

    private var scope: Scope {
        Scope(revision: owner.revision, previews: owner.previewRevision,
              visible: owner.canPresent && owner.page == .memory)
    }

    var body: some View {
        let key = scope
        let lines = [store.snapshot.changeSeries].compactMap { $0 } +
            (key == loaded ? originals : []) + context.series
        MemoryAxis(lens: $owner.readingLens, series: key.visible ? lines : [],
                   preview: $brushing, showDay: owner.showOriginals, showConnector: openConnector,
                   unavailable: loaded == key && unavailable)
            .task(id: key) {
                originals = []
                loaded = nil
                guard key.visible else { return }
                do {
                    let rows = try await owner.memoryDistribution()
                    guard !Task.isCancelled, scope == key else { return }
                    originals = rows
                    unavailable = false
                } catch {
                    guard !Task.isCancelled, scope == key else { return }
                    unavailable = true
                }
                loaded = key
            }
    }

    private func openConnector(_ source: String, in period: DateInterval) {
        // A range can end on a quiet day. Open its newest matching record's day.
        guard owner.canPresent, owner.page == .memory, !context.revision.isEmpty,
              let line = context.series.first(where: { $0.kind == .connector(source) }),
              let last = line.times.last(where: { $0 < period.end.timeIntervalSince1970 }),
              last >= period.start.timeIntervalSince1970 else { return }
        owner.showOriginals(on: Date(timeIntervalSince1970: last))
        owner.timelineSource = source
    }
}

/// The chart can redraw at trackpad speed. Readers only fetch after settling.
struct MemoryAxis: View {
    @Binding var lens: MemoryLens
    let series: [TimelineSeries]
    var preview: Binding<DateInterval?>? = nil
    var showDay: ((Date) -> Void)? = nil
    var showConnector: ((String, DateInterval) -> Void)? = nil
    var unavailable = false
    var board: ProjectBoard? = nil

    @State private var hover: CGPoint?
    @State private var brush: DateInterval?
    @State private var origin: CGPoint?
    @State private var live: DateInterval?
    @State private var pending: Task<Void, Never>?
    @State private var collapsed = false
    @State private var width = 760.0

    var body: some View {
        let lines = series
        let initial = TimelineViewport.initial(lens)
        let extent = TimelineViewport.extent(lines, including: initial)
        let recorded = lines.compactMap { $0.times.last }.max().map(Date.init(timeIntervalSince1970:))
        let latest = Dates.shift(Dates.cal.startOfDay(for: max(Date(), recorded ?? .distantPast)), 1)
        let domain = DateInterval(start: extent.start, end: max(initial.end, latest))
        let window = live ?? initial
        let focus = brush ?? lens.selection
        let map = TimelineViewport(window: window, domain: domain)
        let plot = TimelinePlot(series: lines, viewport: map, width: width, range: focus, hover: origin == nil && live == nil ? hover : nil, compact: board != nil)
        VStack(spacing: 5) {
            MemoryZoomBar(lens: $lens, focus: focus, window: window, domain: domain, shift: { amount in
                if let range = lens.selection {
                    var next = lens
                    let first = Dates.shift(range.start, amount)
                    let last = Dates.shift(range.end.addingTimeInterval(-0.001), amount)
                    if last < domain.end { next.selectRange(from: first, through: last); lens = next }
                } else {
                    commit(map.transform(scale: 1, at: 0.5, pan: 0.5 * Double(amount)), at: 0.5)
                }
            }, frame: { span in
                var next = MemoryLens()
                next.frame(span, focus: span.end.addingTimeInterval(-0.001))
                lens = next
            }, collapsed: $collapsed, canCollapse: board == nil)
            if let board {
                ProjectSwimlanes(board: board, plot: plot) { ruler(plot) }
            } else if !collapsed {
                ruler(plot)
                legend(lines, plot)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .posPaper()
        .onDisappear { cancel() }
    }

    private func ruler(_ plot: TimelinePlot) -> some View {
        TimelineChartBase(plot: plot).equatable()
            .overlay { Canvas { context, _ in plot.renderSelection(&context) } }
            .frame(maxWidth: .infinity).frame(height: plot.height)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .overlay { TimelineSurface { input($0, plot) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "记忆时间分布"))
            .accessibilityValue(lens.title)
            .accessibilityHint(String(localized: "点选一天，拖选多天。双指上下滑动缩放，左右滑动平移。"))
            .accessibilityAdjustableAction { direction in
                lens.selectDay(Dates.shift(lens.anchor, direction == .increment ? 1 : -1))
            }
    }

    private func legend(_ lines: [TimelineSeries], _ plot: TimelinePlot) -> some View {
        let period = plot.legendPeriod
        let date = (brush ?? lens.interval ?? plot.window).end.addingTimeInterval(-0.001)
        let counts = lines.compactMap { line -> (TimelineSeries, Int)? in
            let count = line.count(in: period)
            return count > 0 ? (line, count) : nil
        }
        let labels = HStack(spacing: 13) {
            if plot.hovered != nil || plot.range != nil || plot.close {
                Text(verbatim: plot.legendLabel).font(.posTime).foregroundStyle(TimelinePlot.ink)
            }
            ForEach(counts, id: \.0.id) { item in
                let label = HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: item.0.kind == .change ? 4 : 2)
                        .fill(item.0.kind.color).frame(width: 8, height: 8)
                    Text(verbatim: item.0.kind.displayTitle + " " + item.1.formatted()).monospacedDigit()
                }
                if case .connector(let source) = item.0.kind, let showConnector {
                    Button { showConnector(source, period) } label: {
                        label.frame(minHeight: 18).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .help(String(localized: "查看这段时间内最近有记录的一天 · \(item.0.kind.displayTitle)"))
                } else {
                    label
                }
            }
            if unavailable { Text(String(localized: "本机原件暂时无法读取")) }
            else if counts.isEmpty && !lines.isEmpty { Text(String(localized: "此时段暂无记录")) }
        }.font(.posMeta).foregroundStyle(POS.posTextSecond).lineLimit(1).fixedSize()
        return HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                labels
                ScrollView(.horizontal) { labels }.scrollIndicators(.never)
            }
            Spacer(minLength: 0)
            if let showDay {
                let fullDate = date.formatted(.dateTime.year().month().day())
                Button {
                    showDay(date)
                } label: {
                    HStack(spacing: 3) {
                        let day = date.formatted(.dateTime.month(.abbreviated).day())
                        Text(String(localized: "查看 \(day) 原件")).font(.posControl)
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                }.buttonStyle(.plain).foregroundStyle(TimelinePlot.ink).fixedSize()
                    .help(String(localized: "打开 \(fullDate) 的原件"))
            }
        }.frame(height: 18)
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        live = nil
        origin = nil
        brush = nil
        preview?.wrappedValue = nil
    }
    private func transform(_ plot: TimelinePlot, scale: Double, at p: Double, pan: Double = 0) {
        // Each event may arrive before SwiftUI has rendered the preceding one.
        let map = TimelineViewport(window: live ?? plot.window, domain: plot.viewport.domain)
        let next = map.transform(scale: scale, at: p, pan: pan)
        let basis = lens
        live = next
        pending?.cancel()
        pending = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(145)) } catch { return }
            guard basis == lens else { cancel(); return }
            commit(next, at: p)
        }
    }
    private func commit(_ window: DateInterval, at fraction: Double) {
        cancel()
        let date = TimelineViewport(window: window, domain: window).date(fraction)
        var next = lens
        next.frame(window, focus: date)
        lens = next
    }
    private func input(_ event: TimelineSurface.Event, _ plot: TimelinePlot) {
        switch event {
        case .hover(let pt):
            if let pt, pt.y < plot.bottom {
                if plot.hovered != plot.interval(at: pt) { hover = pt }
            } else if hover != nil { hover = nil }
        case .transform(let pt, let factor, let dx):
            guard origin == nil else { return }
            hover = nil
            transform(plot, scale: factor, at: plot.fraction(pt.x), pan: dx / plot.span)
        case .down(let pt, let count):
            hover = nil
            pending?.cancel()
            if count == 2 && pt.y < plot.bottom {
                transform(plot, scale: 0.33, at: plot.fraction(pt.x))
            } else {
                origin = pt
                if pt.y >= plot.bottom { navigate(pt, plot) }
            }
        case .drag(let pt):
            guard let start = origin else { return }
            if start.y >= plot.bottom { navigate(pt, plot); return }
            let span = drag(from: start, to: pt, plot)
            if span != brush {
                brush = span
                preview?.wrappedValue = span
            }
        case .up(let pt):
            guard let start = origin else { return }
            origin = nil
            if start.y >= plot.bottom {
                if let live { commit(live, at: 0.5) }
                return
            }
            let interval = drag(from: start, to: pt, plot)
            let click = abs(pt.x - start.x) < 3
            let at = plot.viewport.date(plot.fraction(pt.x))
            var next = lens
            if live != nil || lens.scale == .all { next.frame(plot.window, focus: at) }
            cancel()
            if click {
                next.selectDay(at)
                lens = next
            } else {
                next.selectRange(from: interval.start, through: interval.end.addingTimeInterval(-0.001))
                lens = next
            }
        }
    }
    private func navigate(_ point: CGPoint, _ plot: TimelinePlot) {
        let map = plot.viewport
        let date = map.domain.start.addingTimeInterval(max(0, min(1, (point.x - 40) / max(1, plot.span - 80))) * map.domain.duration)
        let offset = map.position(date) - 0.5
        live = map.transform(scale: 1, at: 0.5, pan: offset)
    }
    private func drag(from start: CGPoint, to point: CGPoint, _ plot: TimelinePlot) -> DateInterval {
        let cal = MemoryLens.calendar
        let map = plot.viewport
        var first = map.date(plot.fraction(start.x))
        var end = map.date(plot.fraction(point.x))
        if !plot.close, let prior = lens.selection {
            let last = prior.end.addingTimeInterval(-0.001)
            let a = plot.center(prior.start), b = plot.center(last)
            if min(abs(a-start.x), abs(b-start.x)) <= 6 && (!plot.compact || start.y < 11) {
                first = a == b ? end : (abs(a-start.x) < abs(b-start.x) ? last : prior.start)
            }
        }
        if abs(point.x - start.x) < 3 { end = first }
        return DateInterval(start: cal.startOfDay(for: min(first, end)),
                            end: cal.dateInterval(of: .day, for: max(first,end))?.end ?? map.window.end)
    }
}
