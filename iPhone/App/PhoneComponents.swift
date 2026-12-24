import SwiftUI

extension Color {
    static let phoneCanvas = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.065 : 0.973, alpha: 1)
    })
}

struct PhonePaper: View {
    var body: some View { Color.phoneCanvas.ignoresSafeArea() }
}

extension View {
    func phonePage(_ title: String) -> some View {
        background(PhonePaper())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    func phonePrimaryAction() -> some View {
        buttonStyle(PhonePrimaryStyle())
    }
}

private struct PhonePrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .padding(.horizontal, size == .large ? 22 : 14)
            .frame(minHeight: size == .large ? 50 : 44)
            .foregroundStyle(enabled ? Color(uiColor: .systemBackground) : Color.primary.opacity(0.6))
            .background(Color.primary.opacity(enabled ? 1 : 0.09), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

/// One layout for both disconnected tabs, independent of list insets and row content.
struct PhoneEmptyState: View {
    let title: String
    var pair: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: title).font(.body).foregroundStyle(.secondary)
            if let pair {
                Button(action: pair) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.title2.weight(.medium))
                        .frame(width: 50, height: 50)
                        .background(Color.primary.opacity(0.065), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("连接 Mac")
                .accessibilityHint("扫描电脑上的配对二维码")
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum PhoneDay {
    static func title(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "昨天" }
        var format = Date.FormatStyle.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN"))
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { format = format.year() }
        return date.formatted(format)
    }
}

struct PhoneSectionTitle: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.subheadline.weight(.semibold))
            .textCase(nil).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PhoneDayHeader: View {
    let day: Date
    var body: some View {
        PhoneSectionTitle(text: PhoneDay.title(day))
    }
}

struct EntryGlass: ViewModifier {
    var radius: CGFloat = 30

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            content.glassEffect(.regular.tint(Color.phoneCanvas.opacity(0.32)), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.09)))
        }
    }
}
