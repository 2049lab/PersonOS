import SwiftUI

/// The quick panel owns its search state. Closing or locking discards the query and results.
struct QuickSurface: View {
    @ObservedObject var m: PersonModel
    let availableHeight: CGFloat
    let resize: (CGFloat) -> Void
    private var recording: Bool { m.actionPanel == .record }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                tab("记录", selected: recording) { m.actionPanel = .record }
                tab("搜索", selected: !recording) { m.openSearch() }
                Spacer()
                if !recording {
                    Label("本机原件", systemImage: "internaldrive")
                        .font(.posMeta).foregroundStyle(Color.muted).padding(.trailing, 18)
                }
            }
            .padding(.leading, 10).padding(.top, 10)
            if recording {
                Composer(m: m, quick: true) { m.actionPanel = .closed }
            } else if m.actionPanel == .search {
                QuickSearch(m: m, availableHeight: availableHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.line, lineWidth: 0.6))
        .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .preferredColorScheme(.light)
    }

    private func tab(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.ink : Color.muted)
                .padding(.horizontal, 10).frame(height: 26)
                .background(selected ? Color.soft : Color.clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct QuickSearch: View {
    @ObservedObject var m: PersonModel
    let availableHeight: CGFloat
    @State private var query = ""
    @State private var category = Category.all
    @State private var selected = 0
    @State private var results = [Event]()
    @State private var completed: Request?
    @State private var failure = false
    @State private var retry = 0
    private let rowHeight: CGFloat = 59

    private struct Request: Equatable {
        let term: String
        let category: Category
        let revision: Int
        let previewRevision: Int
        let retry: Int
    }
    private var request: Request {
        Request(term: query.trimmingCharacters(in: .whitespacesAndNewlines), category: category,
                revision: m.revision, previewRevision: category == .all || category == .session ? m.previewRevision : 0, retry: retry)
    }
    private var ready: Bool { completed == request }
    private var count: Int { results.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(Color.muted)
                QuickField(text: query, placeholder: "搜索标题、正文、来源或 #标签", canSubmit: ready && count > 0,
                           focus: m.searchFocus, navigate: move, change: { query = $0 }, submit: { open(selected) },
                           leave: { m.actionPanel = .closed }, switchMode: { m.actionPanel = .record })
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: "清除搜索") { query = "" }
                }
            }.padding(.horizontal, 19).padding(.vertical, 10)
            HStack(spacing: 2) {
                ForEach(Category.allCases) { scope in
                    let active = scope == category
                    Button { category = scope } label: {
                        Text(scope.rawValue).font(.system(size: 12, weight: active ? .semibold : .regular))
                            .padding(.horizontal, 10).frame(height: 25)
                            .foregroundStyle(active ? Color.ink : Color.muted)
                            .background(active ? Color.soft : Color.clear, in: Capsule())
                            .contentShape(Rectangle())
                    }.accessibilityAddTraits(active ? [.isSelected] : [])
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).padding(.bottom, 10)
            Rule()
            if ready && count > 0 {
                resultList
            } else {
                HStack {
                    if !ready { ProgressView().controlSize(.small) }
                    else if failure {
                        Text("暂时无法读取本机原件")
                        Button("重试") { retry += 1 }.foregroundStyle(Color.iris)
                    } else if request.term.isEmpty {
                        Text(category == .all ? "保存第一条记录后，就能在这里找到它。" : "还没有\(category.rawValue)，试试其他类型。")
                    } else {
                        Text("没有匹配的原件，试试更短的关键词或其他类型。")
                    }
                }.frame(height: 84).font(.posControl).foregroundStyle(Color.muted)
            }
            Rule()
            HStack(spacing: 12) {
                Text(request.term.isEmpty ? "最近记录" : "搜索结果")
                Spacer()
                if ready && count > 0 {
                    Text("↑ ↓  选择     ↩  打开")
                    Button("查看全部") { m.revealSearch(request.term, category: category) }
                        .foregroundStyle(Color.iris)
                }
            }.font(.posMeta).foregroundStyle(Color.muted).padding(.horizontal, 20).frame(height: 36)
        }
        .task(id: request) { [request] in await search(request) }
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { i in
                        let item = results[i]
                        Button { open(i) } label: {
                            result(item, active: selected == i)
                        }.id(i).accessibilityAddTraits(selected == i ? [.isSelected] : [])
                    }
                }
            }
            .frame(height: min(CGFloat(min(5, count)) * rowHeight, max(rowHeight, availableHeight - 285)))
            .padding(7)
            .onChange(of: selected) { _, index in scroll.scrollTo(index) }
            .onChange(of: completed) { _, _ in scroll.scrollTo(0, anchor: .top) }
        }
    }

    private func result(_ item: Event, active: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind.icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(item.kind.marker).frame(width: 34, height: 34)
                .background(item.kind.fill, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                marked(item.title.isEmpty ? item.kind.rawValue : item.title).font(.system(size: 14, weight: .medium))
                HStack(spacing: 6) {
                    marked(item.source.isEmpty ? item.kind.rawValue : item.source).layoutPriority(1)
                    let excerpt = excerpt(for: item)
                    if !excerpt.isEmpty && excerpt != item.title {
                        Text("·")
                        marked(excerpt)
                    }
                }.font(.posMeta).foregroundStyle(Color.muted)
            }.lineLimit(1)
            Spacer(minLength: 0)
            Text(item.day == Dates.day(Date()) ? item.clock : item.day)
                .font(.posMeta).monospacedDigit().foregroundStyle(Color.muted).fixedSize()
        }
        .padding(.horizontal, 13).frame(height: rowHeight)
        .background(active ? Color.lavender : Color.clear, in: RoundedRectangle(cornerRadius: 11))
        .contentShape(Rectangle())
    }

    private func excerpt(for item: Event) -> String {
        guard let hit = item.searchExcerpt else { return item.subtitle }
        if hit.hasPrefix(item.title + "\n") {
            return String(hit.dropFirst(item.title.count + 1))
        }
        return hit
    }

    private func marked(_ text: String) -> Text {
        var line = AttributedString(text.split(whereSeparator: \.isNewline).joined(separator: " "))
        if !request.term.isEmpty, let range = line.range(of: request.term, options: .caseInsensitive) {
            line[range].foregroundColor = Color.iris
            line[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(line)
    }

    private func search(_ key: Request) async {
        completed = nil
        selected = 0
        failure = false
        do {
            if !key.term.isEmpty { try await Task.sleep(for: .milliseconds(140)) }
            let rows = try await m.local.timelineSearch(key.term, filter: TimelineFilter(category: key.category),
                                                        limit: 12, sessions: m.sessionPreviews)
            try Task.checkCancellation()
            results = rows
        } catch {
            guard !Task.isCancelled else { return }
            results = []
            failure = true
        }
        completed = key
    }

    private func move(_ delta: Int) {
        guard ready && count > 0 else { return }
        selected = min(max(0, selected + delta), count - 1)
    }

    private func open(_ index: Int) {
        guard ready, results.indices.contains(index) else { return }
        m.revealSearch(request.term, category: category, original: results[index].id)
    }
}
