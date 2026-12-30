import SwiftUI

struct TimelineTypePicker: View {
    @ObservedObject var m: PersonModel
    let changed: () -> Void
    @State private var picking = false
    @State private var hover = false

    private var label: String {
        if m.liveOnly { return String(localized: "实况照片") }
        return m.category == .all ? String(localized: "全部类型") : m.category.title
    }

    var body: some View {
        Button { picking = true } label: {
            HStack(spacing: POS.posSpace8) {
                Image(systemName: m.liveOnly ? "livephoto" : m.category == .all ? "line.3.horizontal.decrease" : m.category.icon)
                Text(label)
                Image(systemName: "chevron.down").font(.posMeta)
            }
            .font(.posControl)
            .foregroundStyle(m.category == .all ? POS.posTextSecond : POS.posTextAccent)
            .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeButton)
            .background(m.category == .all ? POS.posTextMain.opacity(hover ? 0.055 : 0) : POS.posSurfaceWash,
                        in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
            .contentShape(Rectangle())
        }
        .onHover { hover = $0 }
        .buttonStyle(POSNavigationButton()).accessibilityLabel(String(localized: "筛选类型")).accessibilityValue(label)
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            TimelineTypePanel(category: m.category, liveOnly: m.liveOnly) { category, live in
                picking = false
                m.category = category
                m.liveOnly = live
                changed()
            }
        }
    }
}

struct TimelineTypePanel: View {
    let category: Category
    let liveOnly: Bool
    let choose: (Category, Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Category.allCases) { kind in
                row(kind)
                if kind == .photo { row(kind, live: true) }
            }
        }.padding(POS.posSpace8).frame(width: 192)
    }

    private func row(_ kind: Category, live: Bool = false) -> some View {
        let selected = kind == category && liveOnly == live
        return Button { choose(kind, live) } label: {
            HStack(spacing: POS.posSpace8) {
                Image(systemName: live ? "livephoto" : kind.icon)
                    .frame(width: POS.posSpace20)
                    .foregroundStyle(kind.marker)
                Text(live ? String(localized: "实况照片") : kind == .all ? String(localized: "全部类型") : kind.title)
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(POS.posTextAccent).accessibilityHidden(true)
                }
            }.font(.posControl).foregroundStyle(POS.posTextMain)
                .padding(.horizontal, POS.posSpace12).frame(height: POS.posSpace36)
                .posSelection(selected)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The month is committed only after a selection, never while browsing years.
struct MonthPicker: View {
    @State private var year: Date
    let selected: Date
    let choose: (Date) -> Void

    init(selected: Date, choose: @escaping (Date) -> Void) {
        self.selected = selected
        self.choose = choose
        _year = State(initialValue: Dates.cal.date(from: Dates.cal.dateComponents([.year], from: selected))!)
    }

    var body: some View {
        VStack(spacing: POS.posSpace12) {
            HStack(spacing: POS.posSpace4) {
                Text(year.formatted(.dateTime.year())).font(.posTitle)
                Spacer()
                POSIconButton(symbol: "chevron.left", label: String(localized: "上一年")) { year = Dates.shift(year, -1, .year) }
                POSIconButton(symbol: "chevron.right", label: String(localized: "下一年")) { year = Dates.shift(year, 1, .year) }
            }.padding(.leading, POS.posSpace8)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                ForEach(0..<12, id: \.self) { index in
                    let date = Dates.shift(year, index, .month)
                    let active = Dates.month(selected) == date
                    Button { choose(date) } label: {
                        Text(date.formatted(.dateTime.month(.abbreviated))).font(.posBody.monospacedDigit())
                            .foregroundStyle(active ? Color.iris : Color.ink)
                            .frame(maxWidth: .infinity).frame(height: POS.posSpace36)
                            .posSelection(active)
                    }.buttonStyle(POSNavigationButton()).accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }.padding(POS.posSpace16).frame(width: POS.posSizeDirectory)
    }
}
