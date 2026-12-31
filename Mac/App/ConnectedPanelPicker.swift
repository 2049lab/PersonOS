import SwiftUI

/// Keep the reader's ordering. Searching display labels never changes the grant.
struct ConnectedChoiceGroup: Identifiable {
    let id: String
    var rows: [ConnectedChoice]

    static func groups(_ choices: [ConnectedChoice], matching query: String = "", selected: Set<String>? = nil) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var groups = [Self](), positions = [String: Int]()
        for row in choices {
            if let selected, !selected.contains(row.id) { continue }
            guard terms.allSatisfy({ term in
                row.name.localizedStandardContains(term)
                    || row.group.localizedStandardContains(term)
                    || row.detail.localizedStandardContains(term)
            }) else { continue }
            if let index = positions[row.group] {
                groups[index].rows.append(row)
            } else {
                positions[row.group] = groups.count
                groups.append(Self(id: row.group, rows: [row]))
            }
        }
        return groups
    }
}

struct ConnectedPanelPicker: View {
    let choices: [ConnectedChoice]
    let source: ConnectedSource
    @Binding var selection: Set<String>
    @State private var query = ""
    @State private var selectedOnly = false
    @FocusState private var searching: Bool

    private var limit: Int { source.limit }
    private var listHeight: CGFloat {
        let groups = Set(choices.map(\.group)).subtracting([""]).count
        let height = groups * 32 + choices.reduce(0) { $0 + ($1.detail.isEmpty ? 34 : 55) }
        return CGFloat(min(220, max(54, height)))
    }

    var body: some View {
        let groups = ConnectedChoiceGroup.groups(choices, matching: query, selected: selectedOnly ? selection : nil)
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            // Refresh can leave a single nonmatching row. Keep filters reachable.
            if choices.count > 1 || !query.isEmpty || selectedOnly {
                HStack(spacing: POS.posSpace12) {
                    search
                    let count = selection.count.formatted() + " / " + min(limit, choices.count).formatted()
                    Button {
                        selectedOnly.toggle()
                        query = ""
                    } label: {
                        Label(String(localized: "已选 \(count)"), systemImage: selectedOnly
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .monospacedDigit().foregroundStyle(selectedOnly ? Color.iris : Color.hint)
                    }
                    .buttonStyle(.plain).font(.posControl).fixedSize()
                    .help(selectedOnly ? String(localized: "全部") : String(localized: "仅显示已选项"))
                    .accessibilityAddTraits(selectedOnly ? .isSelected : [])
                    .disabled(selection.isEmpty)
                    if !selectedOnly && query.isEmpty && source != .contacts && choices.count <= limit {
                        let all = selection.count == choices.count
                        Button(all ? String(localized: "取消全选") : String(localized: "全选")) {
                            selection = all ? [] : Set(choices.map(\.id))
                        }.buttonStyle(.plain).font(.posControl).foregroundStyle(Color.iris)
                    }
                }
            }
            if groups.isEmpty {
                Text(String(localized: "没有匹配结果")).foregroundStyle(Color.hint)
                    .frame(maxWidth: .infinity).frame(height: listHeight)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            if !group.id.isEmpty {
                                Text(verbatim: group.id).font(.posControl.weight(.medium))
                                    .foregroundStyle(Color.hint).lineLimit(1).truncationMode(.middle)
                                    .help(group.id).accessibilityAddTraits(.isHeader)
                                    .padding(.top, POS.posSpace12).padding(.bottom, POS.posSpace4)
                            }
                            ForEach(group.rows) { row in
                                choice(row)
                            }
                        }
                    }.padding(.trailing, POS.posSpace12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id((selectedOnly ? "selected:" : "all:") + query)
                .frame(height: listHeight)
            }
        }
        .onChange(of: selection.isEmpty) { _, empty in
            if empty { selectedOnly = false }
        }
    }

    @ViewBuilder private func choice(_ row: ConnectedChoice) -> some View {
        let label = VStack(alignment: .leading, spacing: POS.posSpace4) {
            Text(verbatim: row.name).lineLimit(1).truncationMode(.middle).help(row.name)
            if !row.detail.isEmpty {
                Text(verbatim: row.detail).font(.posMeta).foregroundStyle(Color.hint)
                    .lineLimit(2).help(row.detail)
            }
        }
        .padding(.vertical, POS.posSpace8).frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        let selected = selection.contains(row.id)
        Toggle(isOn: binding(row.id)) { label }.toggleStyle(.checkbox)
            .disabled(selection.count >= limit && !selected)
    }

    private var search: some View {
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
        return HStack(spacing: POS.posSpace8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.hint).accessibilityHidden(true)
            TextField(String(localized: "按名称搜索"), text: $query)
                .textFieldStyle(.plain).focused($searching)
            if !query.isEmpty {
                POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清空搜索")) {
                    query = ""
                    searching = true
                }
            }
        }
        .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeButton)
        .background(Color.soft, in: shape)
        .overlay(shape.strokeBorder(searching ? POS.posLineFocus.opacity(POS.posOpacityFocus) : .clear)
            .allowsHitTesting(false))
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { selection.contains(id) }, set: { enabled in
            if enabled {
                if selection.count < limit { selection.insert(id) }
            } else {
                selection.remove(id)
            }
        })
    }
}
