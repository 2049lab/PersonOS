import SwiftUI

struct MemoryZoomBar: View {
    @Binding var lens: MemoryLens
    let focus: DateInterval?
    let window: DateInterval
    let domain: DateInterval
    let shift: (Int) -> Void
    let frame: (DateInterval) -> Void
    @Binding var collapsed: Bool
    var canCollapse = true

    var body: some View {
        HStack(spacing: 6) {
            POSIconButton(symbol: "chevron.left", label: "上一段") { shift(-1) }
            MemoryDateButton(lens: $lens, focus: focus, window: window)
            POSIconButton(symbol: "chevron.right", label: "下一段") { shift(1) }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach([7,28,90,365,0], id: \.self) { days in
                    let chosen = days == 0 ? window == domain :
                        abs(window.duration / 86400 - Double(days)) < 0.01
                    Button {
                        guard days > 0 else { frame(domain); return }
                        let end = min(domain.end, focus?.end ?? window.end)
                        frame(DateInterval(start: Dates.shift(end, -days), end: end))
                    } label: {
                        Text(days == 0 ? "全部" : days == 365 ? "1 年" : "\(days) 天")
                            .font(.posControl.weight(chosen ? .semibold : .regular))
                            .foregroundStyle(chosen ? TimelinePlot.ink : POS.posTextSecond)
                            .frame(width: 49, height: 25)
                            .background(chosen ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }.padding(3).background(Color(po: 0xEFF4F1), in: RoundedRectangle(cornerRadius: 8))
            Button("最新") { lens = MemoryLens() }.buttonStyle(.plain)
                .font(.posControl.weight(.medium)).foregroundStyle(TimelinePlot.ink)
                .padding(.horizontal, 8).help("清除日期选择，回到最近")
            if canCollapse {
                POSIconButton(symbol: collapsed ? "chevron.down" : "chevron.up",
                              label: collapsed ? "展开时间分布" : "收起时间分布") { collapsed.toggle() }
            }
        }.frame(height: 32)
    }
}
