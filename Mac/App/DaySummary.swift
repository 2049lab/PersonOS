import SwiftUI

/// Prepare the fold once per page, not on each change of selection and hover.
struct DayCardData {
    let items: [Event]
    let photos: [Event]
    let title: String
    let counts: [Category: Int]
    let moments: [MonthMoment]
    static let empty = DayCardData([])

    init(_ items: [Event]) {
        self.items = items
        photos = Array(items.lazy.filter { $0.inGallery }.prefix(2))
        title = Self.headline(items)
        moments = MonthMoment.sample(items, capacity: 6)
        counts = items.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    }

    private static func headline(_ items: [Event]) -> String {
        if items.isEmpty { return "" }
        if let item = items.first(where: { $0.kind == .journal && !$0.title.isEmpty })
            ?? items.first(where: { !$0.inGallery && !$0.title.isEmpty }) {
            return item.displayTitle
        }
        if items.count == 1 { return items[0].displayTitle }
        let photos = items.lazy.filter { $0.kind == .photo || ($0.kind == .file && !$0.isMovie) }.count
        return [photos > 0 ? String(localized: "\(photos.formatted()) 张图片") : nil, items.count > photos ? String(localized: "\((items.count - photos).formatted()) 段视频") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// A day in the folded list. Titles and counts come from originals, without a generated summary.
struct DaySummary: View {
    let date: Date
    let card: DayCardData
    private var items: [Event] { card.items }
    let selected: Bool
    let expanded: Bool
    let monthBoundary: Bool
    var partial = false
    let emptyLabel: String
    let toggle: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var today: Bool { Dates.cal.isDateInToday(date) }
    private var label: String {
        date.formatted(.dateTime.month(.wide).day())
    }
    private var weekday: String {
        date.formatted(.dateTime.weekday(.abbreviated))
    }
    private var headline: String { items.isEmpty ? emptyLabel : card.title }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: POS.posSpace16) {
                VStack(spacing: POS.posSpace4) {
                    Text(today ? String(localized: "今天") : "\(Dates.cal.component(.day, from: date))")
                        .font(today ? .posSection : .posFigure).monospacedDigit()
                        .foregroundStyle(selected ? Color.iris : Color.ink)
                    Text(monthBoundary ? date.formatted(.dateTime.month(.abbreviated)) : weekday)
                        .font(.posMeta).foregroundStyle(monthBoundary ? Color.iris : Color.muted)
                }.frame(width: POS.posSpace40)
                VStack(alignment: .leading, spacing: POS.posSpace8) {
                    Text(expanded && !items.isEmpty ? (partial ? label : String(localized: "\(label)  ·  \(items.count.formatted()) 条")) : headline)
                        .font(.posTitle).foregroundStyle(items.isEmpty ? Color.muted : Color.ink)
                        .lineLimit(1).truncationMode(.tail)
                    if !partial && !items.isEmpty { breakdown }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !expanded {
                    let photos = card.photos
                    if !photos.isEmpty {
                        HStack(spacing: POS.posSpace4) {
                            ForEach(photos) { item in
                                PreviewImage(event: item, size: 128)
                                    .frame(width: POS.posSpace40, height: POS.posSpace40)
                                    .clipShape(RoundedRectangle(cornerRadius: POS.posRadiusSmall))
                            }
                        }
                    }
                }
                if !items.isEmpty {
                    Image(systemName: "chevron.right").font(.posMeta)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(hovering ? Color.iris : Color.muted)
                }
            }
            .padding(.horizontal, POS.posSpace16)
            .frame(height: items.isEmpty && !emptyLabel.isEmpty ? POS.posSpace64 : POS.posSizeDaySummary)
            .posPaper()
            .overlay {
                RoundedRectangle(cornerRadius: POS.posRadiusPanel)
                    .fill(Color.iris.opacity(hovering ? 0.035 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(POSNavigationButton())
        .onHover { hovering = $0 }
        .animation(reduce ? nil : .smooth(duration: POS.posDurationPress), value: hovering)
        .accessibilityLabel(partial ? "\(label) \(weekday) \(headline)" : String(localized: "\(label) \(weekday) \(headline)，共\(items.count.formatted())条"))
        .accessibilityValue(expanded ? String(localized: "已展开") : String(localized: "已收起"))
        .disabled(items.isEmpty)
    }

    private var breakdown: some View {
        let counts = card.counts
        let kinds = Category.allCases.filter { counts[$0] != nil }
        return HStack(spacing: POS.posSpace12) {
            if let last = items.last, let first = items.first {
                Text(first.clock == last.clock ? first.clock : last.clock + "–" + first.clock)
                    .font(.posTime).fixedSize()
            }
            ViewThatFits(in: .horizontal) {
                badges(kinds, counts, limit: 4)
                badges(kinds, counts, limit: 3)
                badges(kinds, counts, limit: 2)
                Text(String(localized: "\(items.count.formatted()) 条")).monospacedDigit()
            }
            .help(kinds.map { "\($0.title) \(counts[$0, default: 0])" }.joined(separator: " · "))
        }.font(.posMeta).foregroundStyle(Color.muted).lineLimit(1)
    }

    private func badges(_ kinds: [Category], _ counts: [Category: Int], limit: Int) -> some View {
        HStack(spacing: POS.posSpace12) {
            ForEach(kinds.prefix(limit)) { kind in
                HStack(spacing: POS.posSpace4) {
                    Image(systemName: kind.icon).foregroundStyle(kind.marker)
                    Text("\(counts[kind, default: 0])").monospacedDigit()
                }
            }
            if kinds.count > limit { Text("+\(kinds.count - limit)") }
        }.fixedSize()
    }
}
