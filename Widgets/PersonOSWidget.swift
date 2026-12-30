import SwiftUI
import WidgetKit

struct JournalEntry: TimelineEntry {
    let date: Date
    let day: WidgetDay?
}

private struct JournalProvider: TimelineProvider {
    func placeholder(in context: Context) -> JournalEntry {
        let date = Date()
        return JournalEntry(date: date, day: WidgetDay(date: date))
    }

    func getSnapshot(in context: Context, completion: @escaping (JournalEntry) -> Void) {
        let now = Date()
        // Never include note text in the widget gallery.
        completion(JournalEntry(date: now, day: context.isPreview ? WidgetDay(date: now) : WidgetBridge.read(at: now)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<JournalEntry>) -> Void) {
        let now = Date()
        let day = WidgetBridge.read(at: now)
        let entry = JournalEntry(date: now, day: day)
        // Schedule an explicit rollover so the previous day's counts disappear even
        // when the app is closed and the next WidgetKit refresh is delayed.
        let midnight = Calendar.current.dateInterval(of: .day, for: now)!.end
        let next = JournalEntry(date: midnight, day: day == nil ? nil : WidgetDay(date: midnight))
        completion(Timeline(entries: [entry, next], policy: .atEnd))
    }
}

private enum JournalLink {
    static let record = URL(string: "personos://record")!
    static let timeline = URL(string: "personos://timeline")!
    static let search = URL(string: "personos://search")!
}

struct JournalWidgetView: View {
    let entry: JournalEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode

    private var ink: Color {
        if mode != .fullColor { return .primary }
        return scheme == .dark ? Color(red: 0.78, green: 0.75, blue: 0.97) :
            Color(red: 0.34, green: 0.27, blue: 0.62)
    }

    var body: some View {
        HStack(spacing: 16) {
            overview
                .frame(maxWidth: family == .systemMedium ? 108 : .infinity, maxHeight: .infinity)
            if family == .systemMedium {
                Divider()
                review.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .buttonStyle(.plain)
        .widgetURL(JournalLink.record)
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: scheme == .dark ?
                    [Color(white: 0.14), Color(red: 0.16, green: 0.15, blue: 0.20)] :
                    [Color.white, Color(red: 0.96, green: 0.95, blue: 1)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            Link(destination: JournalLink.timeline) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(String(localized: "今日手记")).font(.system(size: 14, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Image("PersonMark").renderingMode(mode == .fullColor ? .original : .template)
                            .resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                    }
                    Spacer(minLength: 1)
                    if let day = entry.day {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(day.count)")
                                .font(.system(size: 38, weight: .semibold, design: .rounded))
                                .foregroundStyle(ink).widgetAccentable()
                            Text(String(localized: "条")).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.6).privacySensitive()
                    } else {
                        Text(String(localized: "回看时间线"))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(ink)
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            HStack(spacing: 6) {
                Link(destination: JournalLink.record) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 13, weight: .bold))
                        Text(String(localized: "记一笔")).font(.system(size: 13, weight: .semibold))
                    }
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(ink).widgetAccentable()
                    .frame(maxWidth: .infinity, minHeight: 31)
                    .background(ink.opacity(0.13), in: Capsule())
                    .contentShape(Capsule())
                }
                Link(destination: JournalLink.search) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 31, height: 31)
                        .background(.primary.opacity(0.065), in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel(String(localized: "搜索本机原件"))
            }
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 0) {
            Link(destination: JournalLink.timeline) {
                HStack {
                    Text(entry.date, format: .dateTime.month(.defaultDigits).day().weekday(.abbreviated))
                    Spacer(minLength: 4)
                    Text(String(localized: "回顾")).foregroundStyle(ink)
                }
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            Spacer(minLength: 4)
            if let day = entry.day, day.count > 0 {
                Link(destination: JournalLink.timeline) {
                    hourlyChart(day).privacySensitive()
                }
                .accessibilityLabel(String(localized: "查看今天的记录时段"))
            } else {
                Link(destination: JournalLink.record) {
                    VStack(alignment: .leading, spacing: 9) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 20, weight: .medium)).foregroundStyle(ink).widgetAccentable()
                        Text(entry.day == nil ? String(localized: "随手记下一个想法") : String(localized: "写下今天的第一条手记"))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                Spacer(minLength: 3)
            }
        }
    }

    private func hourlyChart(_ day: WidgetDay) -> some View {
        let peak = CGFloat(day.hourly.max() ?? 1)
        return VStack(spacing: 7) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<24, id: \.self) { hour in
                    let count = day.hourly[hour]
                    Capsule()
                        .fill(count > 0 ? ink : Color.primary.opacity(0.16))
                        .frame(maxWidth: .infinity)
                        .frame(height: count > 0 ? 8 + 42 * CGFloat(count) / peak : 4)
                }
            }
            .widgetAccentable()
            HStack {
                Text("0")
                Spacer()
                Text("6")
                Spacer()
                Text("12")
                Spacer()
                Text("18")
                Spacer()
                Text("24")
            }
            .font(.system(size: 10, design: .rounded).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

@main
struct PersonOSWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetBridge.kind, provider: JournalProvider()) { entry in
            JournalWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(String(localized: "今日手记")))
        .description(Text(String(localized: "记一笔，回顾今天的记录，或搜索本机原件。")))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
