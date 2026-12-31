import SwiftUI

/// Keep the reader's ordering. Searching display labels never changes the grant.
struct ConnectedChoiceGroup: Identifiable {
    let id: String
    var rows: [ConnectedChoice]

    static func groups(_ choices: [ConnectedChoice], matching query: String = "") -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups = [Self](), positions = [String: Int]()
        for row in choices {
            guard term.isEmpty || row.name.localizedStandardContains(term)
                    || row.group.localizedStandardContains(term)
                    || row.detail.localizedStandardContains(term) else { continue }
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
    @FocusState private var searching: Bool

    private var limit: Int { source.limit }
    private var listHeight: CGFloat {
        let groups = Set(choices.map(\.group)).subtracting([""]).count
        let height = groups * 32 + choices.reduce(0) { $0 + ($1.detail.isEmpty ? 34 : 55) }
        return CGFloat(min(220, max(54, height)))
    }

    var body: some View {
        let groups = ConnectedChoiceGroup.groups(choices, matching: query)
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if choices.count > 1 {
                HStack(spacing: POS.posSpace12) {
                    search
                    let count = selection.count.formatted() + " / " + min(limit, choices.count).formatted()
                    Text(String(localized: "已选 \(count)")).monospacedDigit()
                        .font(.posControl).foregroundStyle(Color.hint)
                    if query.isEmpty && source != .contacts && source != .people && choices.count <= limit && !source.singleChoice {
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
                .id(query)
                .frame(height: listHeight)
            }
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
        if source.singleChoice {
            Button { selection = [row.id] } label: {
                HStack(spacing: POS.posSpace8) {
                    Image(systemName: selected ? "circle.inset.filled" : "circle")
                        .foregroundStyle(selected ? Color.iris : Color.hint).accessibilityHidden(true)
                    label
                }
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            Toggle(isOn: binding(row.id)) { label }.toggleStyle(.checkbox)
                .disabled(selection.count >= limit && !selected)
        }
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
