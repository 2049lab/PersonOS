import SwiftUI
import WidgetKit

/// The extension has no Keychain or App Group access. No approvals or text in saved snapshots.
private struct Day: TimelineEntry {
    let date: Date
}

private struct CalendarProvider: TimelineProvider {
    func placeholder(in context: Context) -> Day { Day(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Day) -> Void) { completion(placeholder(in: context)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Day>) -> Void) {
        let today = Calendar.current.startOfDay(for: .now)
        let days = (0..<8).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }
        completion(Timeline(entries: days.map(Day.init), policy: .atEnd))
    }
}

@main
struct PersonOSWidgets: WidgetBundle {
    var body: some Widget {
        Journal()
        RecordShortcut()
    }
}

struct Journal: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.personos.ios.journal", provider: CalendarProvider()) { day in
            JournalLinks(date: day.date)
        }
        .configurationDisplayName("PersonOS")
        .description("在主屏幕快速记录，在锁屏上打开授权。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

/// Keep the existing lock-screen approval widget and let the user add a separate writing shortcut.
private struct RecordShortcut: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.personos.ios.record", provider: CalendarProvider()) { _ in
            LockScreenRecord()
                .widgetURL(Shortcut.record.url)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("快速记录")
        .description("打开空白手记，保存时验证身份。")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct LockScreenRecord: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .accessoryCircular {
            Image(systemName: "square.and.pencil").font(.title2)
                .accessibilityLabel("快速记录")
        } else {
            Label("记一条", systemImage: "square.and.pencil")
        }
    }
}

private struct JournalLinks: View {
    let date: Date
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                Image(systemName: "checkmark.shield").font(.title).widgetURL(Shortcut.approvals.url)
                    .accessibilityLabel("处理授权")
            case .accessoryRectangular:
                Label("处理授权", systemImage: "checkmark.shield")
                    .font(.headline).widgetURL(Shortcut.approvals.url)
            default:
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(date, format: .dateTime.month().day().locale(Locale(identifier: "zh_CN")))
                                .font(.subheadline.weight(.medium)).lineLimit(1)
                            Spacer(minLength: 3)
                            PersonMark(monochrome: mode != .fullColor).frame(width: 24, height: 24)
                        }
                        Text(date, format: .dateTime.weekday(.wide).locale(Locale(identifier: "zh_CN")))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Label("记一条", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .foregroundStyle(mode == .fullColor ? Color.white : .primary)
                            .background(mode == .fullColor ? Color.personAccent : .primary.opacity(0.13), in: Capsule())
                            .widgetAccentable()
                    }
                    .frame(maxWidth: .infinity)
                    if family == .systemMedium {
                        Divider()
                        VStack(alignment: .leading, spacing: 0) {
                            link("时间线", "calendar", .timeline)
                            Divider()
                            link("授权", "checkmark.shield", .approvals)
                        }
                    }
                }
                .widgetURL(Shortcut.record.url)
            }
        }
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    private func link(_ title: String, _ symbol: String, _ shortcut: Shortcut) -> some View {
        Link(destination: shortcut.url) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
