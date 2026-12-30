import SwiftUI

/// Count originals in local clock hours before grouping adjacent media.
struct DayActivity {
    struct Period {
        var counts: [Category: Int] = [:]
        var total = 0
    }

    static let empty = DayActivity([])
    static let hours = 1
    static let slots = 24 / hours
    let periods: [Period]
    let peak: Int
    let kinds: [Category]

    init(_ events: [Event]) {
        var bins = Array(repeating: Period(), count: Self.slots)
        for item in events {
            guard let index = Self.period(of: item) else { continue }
            bins[index].counts[item.kind, default: 0] += 1
            bins[index].total += 1
        }
        periods = bins
        peak = bins.map(\.total).max() ?? 0
        kinds = Category.allCases.filter { kind in bins.contains { $0.counts[kind] != nil } }
    }

    // Fixed buckets keep the same tint for a given count in every month and filter.
    static func level(_ count: Int) -> Int {
        switch count {
        case ...0: return 0
        case 1: return 1
        case 2...4: return 2
        case 5...9: return 3
        default: return 4
        }
    }

    static func period(of item: Event) -> Int? {
        guard let hour = Int(item.clock.prefix(2)), (0..<24).contains(hour) else { return nil }
        return hour / hours
    }

    static func period(at fraction: CGFloat) -> Int {
        min(slots - 1, max(0, Int(fraction * CGFloat(slots))))
    }

    func label(_ index: Int) -> String {
        let first = index * Self.hours
        let time = String(format: "%02d:00–%02d:00", first, first + Self.hours)
        let detail = kinds.compactMap { kind in
            periods[index].counts[kind].map { "\(kind.title) \($0)" }
        }
        return time + "   " + (detail.isEmpty ? String(localized: "0 条") : detail.joined(separator: " · "))
    }
}

/// One bar per hour. Its full column is the target even for a single short segment.
struct DayHistogram: View {
    let date: Date
    let card: DayCardData
    let data: DayActivity
    let locate: (Int) -> Void
    let open: (String) -> Void
    @State private var hovered: Int?
    @State private var review = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var title: String {
        date.formatted(.dateTime.month(.wide).day().weekday(.abbreviated))
    }

    var body: some View {
        VStack(spacing: POS.posSpace12) {
            HStack(spacing: POS.posSpace8) {
                Text(title).font(.posTitle)
                Spacer(minLength: 0)
                if let hovered {
                    Text(String(format: "%02d–%02d", hovered, hovered + 1)).font(.posTime).foregroundStyle(Color.hint)
                }
                let total = hovered.map { data.periods[$0].total } ?? card.items.count
                Text(String(localized: "\(total.formatted()) 条"))
                    .font(.posTime).foregroundStyle(Color.hint)
            }
            VStack(spacing: POS.posSpace4) {
                GeometryReader { geo in
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(data.periods.indices, id: \.self) { index in
                            bar(index)
                        }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            let slot = DayActivity.period(at: point.x / max(1, geo.size.width))
                            if hovered != slot { hovered = slot }
                        case .ended:
                            hovered = nil
                        }
                    }
                }
                .frame(height: POS.posSpace64)
                .animation(reduce ? nil : .smooth(duration: POS.posDurationChange), value: data.periods.map(\.total))
                GeometryReader { geo in
                    ForEach(0...4, id: \.self) { tick in
                        Text(String(format: "%02d", tick * 6)).font(.posTime)
                            .foregroundStyle(Color.muted)
                            .position(x: min(geo.size.width - 8, max(8, geo.size.width * CGFloat(tick) / 4)), y: 10)
                    }
                }.frame(height: POS.posSpace20)
            }
            if !data.kinds.isEmpty {
                HStack(spacing: POS.posSpace8) {
                    ForEach(data.kinds) { kind in
                        HStack(spacing: POS.posSpace4) {
                            Image(systemName: kind.icon).foregroundStyle(kind.marker)
                            if data.kinds.count <= 3 { Text(kind.title).lineLimit(1) }
                        }.help(kind.title)
                    }
                    Spacer(minLength: 0)
                    Button { review = true } label: {
                        Image(systemName: "book").frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(POSNavigationButton()).help(String(localized: "当天回顾")).accessibilityLabel(String(localized: "当天回顾"))
                    .popover(isPresented: $review) { recap }
                }.font(.posMeta).foregroundStyle(Color.hint)
            }
        }
        .padding(POS.posSpace16).posPaper()
        .onChange(of: date) { _, _ in hovered = nil; review = false }
    }

    private func bar(_ index: Int) -> some View {
        let period = data.periods[index]
        let total = period.total
        let label = data.label(index)
        return Button { if total > 0 { locate(index) } } label: {
            VStack(spacing: 0) {
                ForEach(data.kinds, id: \.self) { kind in
                    let count = period.counts[kind, default: 0]
                    if count > 0 {
                        kind.marker.frame(height: POS.posSpace64 * CGFloat(count) / CGFloat(max(3, data.peak)))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .padding(.horizontal, 1.25)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(alignment: .bottom) {
                Rectangle().fill(POS.posLineStrong).frame(height: 1).padding(.horizontal, 1)
            }
            .background(hovered == index ? POS.posSurfaceWash : Color.clear, in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(POSNavigationButton())
        .accessibilityLabel(label)
        .accessibilityHidden(total == 0)
        .focusable(total > 0)
        .help(label)
    }

    private var recap: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(String(localized: "当天回顾")).font(.posTitle)
            ForEach(data.kinds) { kind in
                HStack {
                    Label(kind.title, systemImage: kind.icon).foregroundStyle(kind.marker)
                    Spacer()
                    Text(String(localized: "\(card.counts[kind, default: 0].formatted()) 条")).monospacedDigit()
                }
            }
            ForEach(Array(card.items.lazy.filter { !$0.media }.prefix(3))) { item in
                Button {
                    review = false
                    open(item.id)
                } label: {
                    Text(item.clock + "   " + item.displayTitle).lineLimit(1).foregroundStyle(Color.iris)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(POS.posSpace16).font(.posBody).frame(width: POS.posSizeDirectory)
    }
}
