import AppKit
import SwiftUI

/// Monday is column zero regardless of the system locale.
struct MonthGrid {
    static let weekdays = [String(localized: "周一"), String(localized: "周二"), String(localized: "周三"), String(localized: "周四"), String(localized: "周五"), String(localized: "周六"), String(localized: "周日")]
    let slots: [Date?]
    var weeks: Int { slots.count / 7 }

    static func weekday(_ date: Date) -> Int {
        (Dates.cal.component(.weekday, from: date) + 5) % 7
    }

    init(_ date: Date) {
        let first = Dates.month(date)
        let offset = Self.weekday(first)
        let count = Dates.cal.range(of: .day, in: .month, for: first)!.count
        let capacity = (offset + count + 6) / 7 * 7
        slots = (0..<capacity).map { i in
            (0..<count).contains(i - offset) ? Dates.shift(first, i - offset) : nil
        }
    }
}

/// A short, chronological preview for the context menu on a calendar date.
struct MonthMoment: Identifiable {
    let first: Event
    var count = 1
    var id: String { first.id }
    var title: String {
        switch first.kind {
        case .photo: return String(localized: "\(count.formatted()) 张")
        case .video: return String(localized: "\(count.formatted()) 段")
        case .session: return first.displaySource
        default: return first.displayTitle
        }
    }

    static func sample(_ newestFirst: [Event], capacity: Int) -> [MonthMoment] {
        guard capacity > 0 else { return [] }
        // Track only group boundaries. Copy full events for the few menu entries
        // that survive sampling, and parse clocks only for adjacent media.
        var starts = [Int]()
        func minute(_ index: Int) -> Int {
            let time = newestFirst[index].clock
            return (Int(time.prefix(2)) ?? 0) * 60 + (Int(time.suffix(2)) ?? 0)
        }
        var startMinute: Int?
        for i in newestFirst.indices.reversed() {
            if let last = starts.last, newestFirst[i].media, newestFirst[last].kind == newestFirst[i].kind {
                let first = startMinute ?? minute(last)
                startMinute = first
                if minute(i) - first < 10 { continue }
            }
            starts.append(i)
            startMinute = nil
        }
        func moment(_ i: Int) -> MonthMoment {
            let next = i + 1 < starts.count ? starts[i + 1] : -1
            return MonthMoment(first: newestFirst[starts[i]], count: starts[i] - next)
        }
        guard starts.count > capacity else { return starts.indices.map(moment) }
        // Cover different kinds first, then fill gaps with the most distant time slots.
        var kinds = Set<Category>()
        var indices = [Int]()
        for i in starts.indices where kinds.insert(newestFirst[starts[i]].kind).inserted {
            indices.append(i)
            if indices.count == capacity { break }
        }
        while indices.count < capacity {
            let sorted = indices.sorted()
            guard let last = sorted.last else { break }
            var next = starts.count - 1
            var distance = next - last
            for (a, b) in zip(sorted, sorted.dropFirst()) where (b - a) / 2 > distance {
                distance = (b - a) / 2
                next = a + distance
            }
            indices.append(next)
        }
        return indices.sorted().map(moment)
    }
}

/// Browsing months stays local until a day is picked. The selection follows the originals feed.
struct MonthCalendar: View {
    let m: PersonModel
    let records: TimelineRecords
    let selected: Date
    let activity: [String: Int]
    var source: TimelineSeries? = nil
    var loading = false
    @State private var browsedMonth: Date?
    @State private var picking = false
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var month: Date { browsedMonth ?? Dates.month(selected) }
    private var title: String {
        month.formatted(.dateTime.year().month(.wide))
    }

    private func browse(_ date: Date) {
        browsedMonth = Dates.month(date)
    }

    private struct Day {
        let date: Date
        let key: String
        let count: Int
    }

    /// The heatmap, context menu and month total share the same date keys and counts.
    private func slots(in grid: MonthGrid) -> [Day?] {
        let calendar = Dates.cal
        return grid.slots.map { date in
            guard let date else { return nil }
            let key = Dates.day(date)
            let count: Int
            if let source {
                count = calendar.dateInterval(of: .day, for: date).map { source.count(in: $0) } ?? 0
            } else {
                count = activity[key, default: 0]
            }
            return Day(date: date, key: key, count: count)
        }
    }

    private func choose(_ date: Date) {
        browsedMonth = nil
        m.choose(date)
    }

    var body: some View {
        if picking {
            MonthPicker(selected: month) { date in
                picking = false
                browse(date)
            }
        } else {
            days
        }
    }

    private var days: some View {
        let grid = MonthGrid(month)
        let tiles = slots(in: grid)
        let activeDay = Dates.day(selected)
        return VStack(spacing: POS.posSpace4) {
            HStack(spacing: POS.posSpace4) {
                Button { picking = true } label: {
                    HStack(spacing: POS.posSpace4) {
                        Text(title).font(.posTitle).monospacedDigit()
                        Image(systemName: "chevron.down").font(.posMeta).foregroundStyle(Color.muted)
                    }.frame(height: POS.posSizeButton).contentShape(Rectangle())
                }
                .buttonStyle(POSNavigationButton()).help(String(localized: "选择月份"))
                Spacer(minLength: 0)
                POSIconButton(symbol: "chevron.left", label: String(localized: "上个月")) { browse(Dates.shift(month, -1, .month)) }
                Button(String(localized: "今天")) { choose(Date()) }.font(.posControl).foregroundStyle(Color.iris)
                    .frame(height: POS.posSizeButton).buttonStyle(.plain)
                POSIconButton(symbol: "chevron.right", label: String(localized: "下个月")) { browse(Dates.shift(month, 1, .month)) }
            }
            HStack(spacing: 0) {
                ForEach(MonthGrid.weekdays, id: \.self) { day in
                    Text(String(day.suffix(1))).frame(maxWidth: .infinity)
                }
            }.font(.posMeta).foregroundStyle(Color.muted).frame(height: POS.posSpace20)
            VStack(spacing: 1) {
                ForEach(0..<grid.weeks, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            if let day = tiles[week * 7 + column] {
                                dateTile(day, activeDay: activeDay)
                            } else {
                                Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                            }
                        }
                    }.frame(height: POS.posSizeBadge)
                }
            }
            .animation(reduce ? nil : .smooth(duration: POS.posDurationSlide), value: activeDay)
            Rule().padding(.top, POS.posSpace4)
            HStack(spacing: POS.posSpace4) {
                if let source {
                    Text(source.kind.title).font(.posControl).foregroundStyle(source.kind.color)
                } else {
                    TimelineTypePicker(m: m) {
                        m.choose(m.selected, expand: m.expandedDay == Dates.day(m.selected))
                    }.fixedSize().padding(.horizontal, -POS.posSpace8)
                }
                Spacer(minLength: 0)
                let total = tiles.reduce(0) { $0 + ($1?.count ?? 0) }
                Text(loading ? String(localized: "正在读取…") : String(localized: "全月 \(total.formatted()) 条")).font(.posTime).foregroundStyle(Color.hint).lineLimit(1)
                    .minimumScaleFactor(0.85)
            }.frame(height: POS.posSizeButton)
        }
        .padding(.horizontal, POS.posSpace16).padding(.vertical, POS.posSpace8)
        .padding(.bottom, -POS.posSpace4)
        .onChange(of: activeDay) { browsedMonth = nil }
        .posPaper()
    }

    private func dateTile(_ day: Day, activeDay: String) -> some View {
        let date = day.date, key = day.key, count = day.count
        let level = DayActivity.level(count)
        let colors: [Color] = [.clear, POS.posScaleLow, POS.posScaleMid.opacity(0.70), POS.posScaleHigh.opacity(0.76), POS.posScalePeak]
        let today = Dates.cal.isDateInToday(date)
        let active = key == activeDay
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous)
        let caption = loading ? key : String(localized: "\(key)，\(count.formatted()) 条记录")
        return Button { choose(date) } label: {
            Text(String(Dates.cal.component(.day, from: date)))
                .font(.posBody.monospacedDigit())
                .foregroundStyle(level == 4 ? Color.white : level == 0 && !active ? Color.muted : Color.ink)
                .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                .background(colors[level], in: shape)
                .overlay(alignment: .bottom) {
                    if today {
                        Capsule().fill(level == 4 ? Color.white : Color.ink).frame(width: 10, height: 2)
                            .padding(.bottom, 2)
                    }
                }
                .overlay {
                    if active {
                        shape.strokeBorder(Color.ink, lineWidth: 1.5).padding(-2)
                            .matchedGeometryEffect(id: "selection", in: selection)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(POSNavigationButton()).help(caption)
        .modifier(DateHover())
        .contextMenu {
            if source == nil {
                ForEach(records.cards[key]?.moments ?? []) { moment in
                    Button {
                        if moment.count == 1 { m.open(moment.first.id) } else { m.choose(date) }
                    } label: {
                        Label(moment.first.clock + "   " + String(moment.title.prefix(32)), systemImage: moment.first.kind.icon)
                    }
                }
            }
        }
        .accessibilityLabel(today ? String(localized: "今天，\(caption)") : caption)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct DateHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if hovering {
                    RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous)
                        .fill(Color.ink.opacity(0.06))
                        .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovering = $0 }
    }
}
