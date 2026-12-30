import SwiftUI

/// Share the original feed's grouping and order. A photo burst occupies one
/// row but each photo still contributes to the hour and day totals.
struct IntradayHour: Identifiable {
    let id: Int
    let rows: [TimelineRow]
    var count: Int { rows.reduce(0) { $0 + $1.items.count } }
    var label: String { id < 0 ? String(localized: "时刻待定") : String(format: "%02d:00", id) }

    static func grouped(_ rows: [TimelineRow]) -> [Self] {
        Dictionary(grouping: rows) { DayActivity.period(of: $0.first) ?? -1 }
            .map { Self(id: $0.key, rows: $0.value) }
            .sorted { $0.id > $1.id }
    }

    /// TimelineRecords preserves Event.newest order within one civil day.
    /// Locate the first row of an hour without copying every row into buckets.
    static func firstRow(at hour: Int, in rows: [TimelineRow]) -> TimelineRow? {
        guard (0..<24).contains(hour) else { return nil }
        var low = rows.startIndex, high = rows.endIndex
        while low < high {
            let middle = low + (high - low) / 2
            if (DayActivity.period(of: rows[middle].first) ?? -1) > hour {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low < rows.endIndex, DayActivity.period(of: rows[low].first) == hour else { return nil }
        return rows[low]
    }
}

/// Keep the calendar and time index in one place while switching original sources.
struct TimelineDirectory: View, Equatable {
    let m: PersonModel
    let date: Date
    let records: TimelineRecords
    let counts: [String: Int]
    let source: TimelineSeries?
    let revision: String
    let loading: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.m === rhs.m && lhs.date == rhs.date && lhs.records === rhs.records &&
        lhs.loading == rhs.loading && lhs.revision == rhs.revision && lhs.source?.kind == rhs.source?.kind && lhs.counts == rhs.counts
    }

    var body: some View {
        let day = Dates.day(date)
        ScrollView {
            VStack(spacing: POS.posSpace12) {
                MonthCalendar(m: m, records: records, selected: date, activity: counts, source: source, loading: loading)
                if let source {
                    ConnectorHistogram(date: date, source: source) { m.choose(date, hour: $0) }
                } else if !loading {
                    DayHistogram(date: date, card: records.cards[day] ?? .empty,
                                 data: records.activity[day] ?? .empty) { hour in
                        m.choose(date, hour: hour)
                    } open: { m.open($0) }
                }
                Button {
                    m.memoryAsOf = date
                    m.route(.memory)
                } label: {
                    HStack(spacing: POS.posSpace4) {
                        Text(String(localized: "当天的记忆"))
                        Image(systemName: "chevron.right").font(.caption2)
                    }.font(.posControl).foregroundStyle(Color.iris)
                        .frame(maxWidth: .infinity, minHeight: POS.posSizeButton).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.scrollBounceBehavior(.basedOnSize)
            .frame(width: POS.posSizeDirectory)
    }
}

/// A source's checked timestamps drive this index, without loading message bodies.
private struct ConnectorHistogram: View {
    let date: Date
    let source: TimelineSeries
    let jump: (Int) -> Void
    @State private var hovered: Int?

    private var counts: [Int] {
        let cal = Dates.cal
        var result = [Int](repeating: 0, count: 24)
        guard let day = cal.dateInterval(of: .day, for: date) else { return result }
        var cursor = day.start
        // Repeated local hours share a label and a destination in the message list.
        while cursor < day.end {
            let end = min(day.end, cursor.addingTimeInterval(3600))
            result[cal.component(.hour, from: cursor)] += source.count(in: DateInterval(start: cursor, end: end))
            cursor = end
        }
        return result
    }

    var body: some View {
        let hours = counts
        let peak = max(1, hours.max() ?? 0)
        VStack(spacing: POS.posSpace8) {
            HStack {
                Text(date, format: .dateTime.month().day()).font(.posTitle)
                Spacer()
                if let hovered { Text(String(format: "%02d:00", hovered)) }
                let total = hovered.map { hours[$0] } ?? hours.reduce(0, +)
                Text(String(localized: "\(total.formatted()) 条"))
            }.font(.posTime).foregroundStyle(Color.muted)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    Button { if hours[hour] > 0 { jump(hour) } } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(source.kind.color)
                            .frame(height: POS.posSpace64 * CGFloat(hours[hour]) / CGFloat(peak))
                            .padding(.horizontal, 1)
                            .frame(maxWidth: .infinity, minHeight: POS.posSpace64, alignment: .bottom)
                            .background(hovered == hour ? POS.posSurfaceWash : Color.clear)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .focusable(hours[hour] > 0)
                        .accessibilityLabel(String(localized: "\(String(hour)) 时，\(hours[hour].formatted()) 条"))
                        .onHover { active in hovered = active ? hour : nil }
                }
            }.overlay(alignment: .bottom) { POS.posLineStrong.frame(height: 1) }
            HStack(spacing: 0) {
                ForEach(0...4, id: \.self) { tick in
                    if tick > 0 { Spacer() }
                    Text(String(format: "%02d", tick * 6))
                }
            }.font(.posTime).foregroundStyle(Color.muted)
        }.padding(POS.posSpace16).posPaper()
    }
}
