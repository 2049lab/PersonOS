import SwiftUI

/// Keep the same point in time as the user moves between broader and finer views.
struct MemoryZoomBar: View {
    @Binding var lens: MemoryLens
    @State private var picking = false
    @State private var draft = Date()
    var body: some View {
        HStack(spacing: POS.posSpace16) {
            HStack(spacing: POS.posSpace4) {
                if lens.scale != .all {
                    POSIconButton(symbol: "chevron.left", label: "上一" + lens.scale.title) { lens.move(-1) }
                }
                dateButton
                if lens.scale != .all {
                    POSIconButton(symbol: "chevron.right", label: "下一" + lens.scale.title) { lens.move(1) }
                }
                Button("今天") { go(to: Date()) }
                    .buttonStyle(.bordered).controlSize(.small).help("回到今天")
            }.fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: POS.posSpace16) {
                    key("主线", color: .iris)
                    key("事项", color: .teal)
                    key("目标", color: .orange)
                }.fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }.frame(maxWidth: .infinity)
            Picker("时间范围", selection: $lens.scale) {
                ForEach(MemoryScale.allCases, id: \.self) { scale in
                    Text(scale.title).tag(scale)
                }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.small)
            .frame(width: 210)
        }
        .frame(height: 30)
    }

    private func key(_ title: String, color: Color) -> some View {
        HStack(spacing: POS.posSpace4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: title).font(.posMeta).foregroundStyle(POS.posTextMuted)
        }
    }

    private var dateButton: some View {
        Button {
            draft = lens.anchor
            picking = true
        } label: {
            HStack(spacing: POS.posSpace8) {
                Image(systemName: "calendar")
                Text(verbatim: lens.scale == .all ? "跳到日期" : lens.title)
                    .font(.posControl.weight(.medium)).monospacedDigit().lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(POS.posTextSecond)
            .padding(.horizontal, POS.posSpace4)
            .frame(minWidth: lens.scale == .week ? 222 : nil, minHeight: POS.posSizeBadge)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("选择日期")
        .popover(isPresented: $picking) {
            VStack(spacing: POS.posSpace12) {
                DatePicker("选择日期", selection: $draft, displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.graphical)
                HStack {
                    Button("取消") { picking = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("前往") { go(to: draft) }.keyboardShortcut(.defaultAction)
                }.buttonStyle(.bordered)
            }.padding(POS.posSpace16).fixedSize()
        }
    }

    private func go(to date: Date) {
        var target = lens
        target.anchor = date
        if target.scale == .all { target.scale = .day }
        lens = target
        picking = false
    }
}
