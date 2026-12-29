import SwiftUI

/// Monday is column zero regardless of the system locale.
struct MonthGrid {
    static let weekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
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
        case .photo: return "\(count) 张"
        case .video: return "\(count) 段"
        case .session: return first.source
        default: return first.title.isEmpty ? first.kind.rawValue : first.title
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

/// A permanent date index for the list. Only the selected date can introduce an empty row.
struct MonthCalendar: View {
    let m: PersonModel
    let records: TimelineRecords
    let selected: Date
    @State private var picking = false
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var month: Date { Dates.month(selected) }
    private var title: String {
        month.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month(.wide))
    }

    private func browse(_ date: Date) {
        let now = Date()
        m.choose(Dates.month(date) == Dates.month(now) ? now : Dates.at(date, day: 31), expand: false)
    }

    var body: some View {
        let grid = MonthGrid(month)
        let activeDay = Dates.day(selected)
        VStack(spacing: POS.posSpace8) {
            HStack(spacing: POS.posSpace4) {
                Button { picking = true } label: {
                    HStack(spacing: POS.posSpace4) {
                        Text(title).font(.posTitle).monospacedDigit()
                        Image(systemName: "chevron.down").font(.posMeta).foregroundStyle(Color.muted)
                    }.frame(height: POS.posSizeButton).contentShape(Rectangle())
                }
                .buttonStyle(POSNavigationButton()).help("选择月份")
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    MonthPicker(selected: selected) { date in
                        picking = false
                        browse(date)
                    }
                }
                Spacer(minLength: 0)
                POSIconButton(symbol: "chevron.left", label: "上个月") { browse(Dates.shift(month, -1, .month)) }
                Button("今天") { m.choose(Date()) }.font(.posControl).foregroundStyle(Color.iris)
                    .frame(height: POS.posSizeButton).buttonStyle(.plain)
                POSIconButton(symbol: "chevron.right", label: "下个月") { browse(Dates.shift(month, 1, .month)) }
            }
            HStack(spacing: 0) {
                ForEach(MonthGrid.weekdays, id: \.self) { day in
                    Text(String(day.suffix(1))).frame(maxWidth: .infinity)
                }
            }.font(.posMeta).foregroundStyle(Color.muted).frame(height: POS.posSpace20)
            VStack(spacing: POS.posSpace4) {
                ForEach(0..<grid.weeks, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            if let date = grid.slots[week * 7 + column] {
                                dateTile(date, activeDay: activeDay)
                            } else {
                                Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                            }
                        }
                    }.frame(height: POS.posSizeButton)
                }
            }
            .animation(reduce ? nil : .smooth(duration: POS.posDurationSlide), value: activeDay)
            Rule().padding(.top, POS.posSpace4)
            HStack(spacing: POS.posSpace4) {
                TimelineTypePicker(m: m) { m.choose(m.selected, expand: m.expandedDay != nil) }
                    .padding(.leading, -POS.posSpace8)
                Spacer(minLength: 0)
                Text("\(records.events.count) 条 · \(records.byDay.count) 天")
                    .font(.posTime).foregroundStyle(Color.hint).lineLimit(1)
                    .help("\(records.sources) 个来源")
                    .accessibilityValue("\(records.sources) 个来源")
            }
        }
        .padding(POS.posSpace16).padding(.bottom, -POS.posSpace4)
        .posPaper()
    }

    private func dateTile(_ date: Date, activeDay: String) -> some View {
        let key = Dates.day(date)
        let count = records.byDay[key]?.count ?? 0
        let level = DayActivity.level(count)
        let colors: [Color] = [.clear, POS.posScaleLow, POS.posScaleMid.opacity(0.70), POS.posScaleHigh.opacity(0.76), POS.posScalePeak]
        let today = Dates.cal.isDateInToday(date)
        let active = key == activeDay
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous)
        let caption = "\(key)，\(count) 条记录"
        return Button { m.choose(date) } label: {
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
            ForEach(records.cards[key]?.moments ?? []) { moment in
                Button {
                    if moment.count == 1 { m.open(moment.first.id) } else { m.choose(date) }
                } label: {
                    Label(moment.first.clock + "   " + String(moment.title.prefix(32)), systemImage: moment.first.kind.icon)
                }
            }
        }
        .accessibilityLabel((today ? "今天，" : "") + caption)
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
