import SwiftUI

/// The date picker only moves the memory cursor. Originals have their own calendar.
struct MemoryDateButton: View {
    @Binding var lens: MemoryLens
    let focus: DateInterval?
    let window: DateInterval
    var iconOnly = false
    @State private var showing = false
    @State private var draft = Date()

    static func label(_ span: DateInterval) -> String {
        let cal = MemoryLens.calendar
        let a = span.start, b = span.end.addingTimeInterval(-0.001)
        func date(_ value: Date, year: Bool) -> String {
            (year ? "\(cal.component(.year, from: value))年" : "") +
                "\(cal.component(.month, from: value))月\(cal.component(.day, from: value))日"
        }
        if cal.isDate(a, inSameDayAs: b) { return "截至 " + date(b, year: true) }
        return date(a, year: true) + " – " + date(b, year: !cal.isDate(a, equalTo: b, toGranularity: .year))
    }

    var body: some View {
        Button {
            draft = min(Date(), focus?.end.addingTimeInterval(-0.001) ?? window.end.addingTimeInterval(-0.001))
            showing = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(iconOnly ? .posTitle : .posControl)
                if !iconOnly {
                    Text(Self.label(focus ?? window)).font(.posTitle).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }.foregroundStyle(focus == nil ? POS.posTextMain : TimelinePlot.ink)
                .frame(height: POS.posSizeButton).contentShape(Rectangle())
        }.buttonStyle(.plain).help("定位到某一天")
            .accessibilityLabel(iconOnly ? "按日期回看" : Self.label(focus ?? window))
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                VStack(spacing: 12) {
                    DatePicker("截至日期", selection: $draft, in: ...Date(), displayedComponents: .date)
                        .datePickerStyle(.graphical).labelsHidden()
                    HStack {
                        Button("最新") { lens = MemoryLens(); showing = false }.foregroundStyle(TimelinePlot.ink)
                        Spacer()
                        Button("查看这天") {
                            var value = lens
                            value.frame(window, focus: draft)
                            value.selectDay(draft)
                            lens = value
                            showing = false
                        }.buttonStyle(POSChoice(primary: true)).keyboardShortcut(.defaultAction)
                    }
                }.padding(16).frame(minWidth: 270)
            }
    }
}
