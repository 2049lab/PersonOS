import AppKit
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
                tab(String(localized: "记录"), selected: recording) { m.actionPanel = .record }
                tab(String(localized: "搜索"), selected: !recording) { m.openSearch() }
                Spacer()
                if !recording {
                    Label(String(localized: "本机原件"), systemImage: "internaldrive")
                        .font(.posMeta).foregroundStyle(Color.muted).padding(.trailing, 18)
                }
            }
            .padding(.leading, 10).padding(.top, 10)
            if recording {
                Composer(m: m, quick: true) { m.actionPanel = .closed }
            } else if m.actionPanel == .search {
                QuickSearch(m: m, placement: .panel(availableHeight))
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

/// Each surface owns its preview. Only opening a hit or choosing all results changes the page.
struct QuickSearch: View {
    enum Placement {
        case panel(CGFloat)
        case titlebar(editingResults: Bool)
    }

    @ObservedObject var m: PersonModel
    let placement: Placement
    @ObservedObject private var wechat: LibraryConnector

    init(m: PersonModel, placement: Placement) {
        self.m = m
        self.placement = placement
        self.wechat = m.wechat
    }

    private enum Preview: Identifiable {
        case original(Event)
        case message(WeChatSearch.Hit)

        var id: String {
            switch self {
            case .original(let event): "original:" + event.id
            case .message(let hit): "message:" + hit.id
            }
        }
    }

    @State private var messages = [WeChatSearch.Hit]()
    @State private var messagesFor: Request?
    @State private var messagesOnly = false
    @State private var query = ""
    @State private var category = Category.all
    @State private var selected = 0
    @State private var results = [Event]()
    @State private var completed: Request?
    @State private var failure = false
    @State private var refining = false
    @State private var generation = 0
    private let rowHeight: CGFloat = 59

    private struct Request: Equatable {
        let term: String
        let category: Category
        let revision: Int
        let previewRevision: Int
        let generation: Int
        let chatRevision: TimeInterval?
        let chatEnabled: Bool
    }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: Request {
        Request(term: term, category: category, revision: m.revision,
                previewRevision: category == .all || category == .session ? m.previewRevision : 0,
                generation: generation, chatRevision: category == .all ? wechat.report.updated : nil,
                chatEnabled: category == .all && wechat.connected && !wechat.paused)
    }
    private var ready: Bool { !term.isEmpty && (completed == request || hasMessages) }
    private var hasMessages: Bool { messagesFor == request && !messages.isEmpty }
    private var previews: [Preview] {
        let events = completed == request ? results.map(Preview.original) : []
        guard hasMessages else { return events }
        let chats = messages.map(Preview.message)
        if messagesOnly || events.isEmpty { return chats }
        return Array(events.prefix(2)) + chats.prefix(2) + events.dropFirst(2) + chats.dropFirst(2)
    }
    private var count: Int { previews.count }

    var body: some View {
        switch placement {
        case .panel:
            panel
        case .titlebar(let editingResults):
            titlebar(editingResults: editingResults)
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(Color.muted)
                QuickField(text: query, placeholder: String(localized: "搜索标题、正文、来源或 #标签"), canSubmit: ready && count > 0,
                           focus: m.searchFocus, navigate: move, change: updateQuery, submit: { open(selected) },
                           leave: { m.actionPanel = .closed }, switchMode: { m.actionPanel = .record })
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清除搜索")) { updateQuery("") }
                }
            }.padding(.horizontal, 19).padding(.vertical, 10)
            if !term.isEmpty { matches }
        }
    }

    private func titlebar(editingResults: Bool) -> some View {
        let showingPreview = !editingResults && !term.isEmpty
        return ZStack(alignment: .top) {
            if showingPreview {
                Color.clear.contentShape(Rectangle()).onTapGesture {
                    dismissPreview()
                    m.mainWindow?.makeFirstResponder(nil)
                }
            }
            VStack(spacing: POS.posSpace4) {
                TitlebarField(
                    text: editingResults ? m.query : query, focus: m.findFocus,
                    beginEditing: { m.prepareSearch(onFocus: true) },
                    change: { value in
                        if editingResults { m.query = value } else { updateQuery(value) }
                    },
                    navigate: move,
                    submit: {
                        if !editingResults { open(selected) }
                        else if let first = m.found.first { m.open(first.id) }
                    },
                    cancel: {
                        if editingResults { m.endSearch() }
                        dismissPreview()
                    },
                    endEditing: dismissPreview
                )
                .frame(width: 360, height: POS.posSizeTitlebar)
                if showingPreview {
                    let shape = RoundedRectangle(cornerRadius: POS.posRadiusPanel, style: .continuous)
                    matches.padding(.top, 10)
                        .frame(width: 568)
                        .background { shape.fill(.white).posFloating() }
                        .overlay(shape.strokeBorder(Color.line).allowsHitTesting(false))
                }
            }
        }
        .onChange(of: m.page) { dismissPreview() }
        .onChange(of: m.actionPanel) { dismissPreview() }
        .onChange(of: m.setupStage != nil) { dismissPreview() }
        .onDisappear { dismissPreview() }
    }

    private func dismissPreview() {
        if !query.isEmpty { updateQuery("") }
        category = .all
    }

    private var matches: some View {
        searchResults
            .task(id: request) { [request] in await search(request) }
            .task(id: request) { [request] in
                guard request.category == .all, !request.term.isEmpty else { return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                let hits = await WeChatSearch.search(request.term, limit: 12)
                guard !Task.isCancelled, self.request == request else { return }
                keepSelection {
                    messages = hits
                    messagesFor = request
                }
            }
    }

    private var searchResults: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Category.allCases) { scope in
                    let active = scope == category
                    Button { category = scope } label: {
                        Text(scope.title).font(.system(size: 12, weight: active ? .semibold : .regular))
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
                        Text(String(localized: "暂时无法读取本机原件"))
                        Button(String(localized: "重试")) { generation += 1 }.foregroundStyle(Color.iris)
                    } else {
                        Text(String(localized: "没有匹配的原件，试试更短的关键词或其他类型。"))
                    }
                }.frame(height: 84).font(.posControl).foregroundStyle(Color.muted)
            }
            Rule()
            HStack(spacing: 12) {
                Text(ready && refining ? String(localized: "正在查找相关原件…") : String(localized: "搜索结果"))
                Spacer()
                if ready && count > 0 {
                    Text(String(localized: "↑ ↓  选择     ↩  打开"))
                    if hasMessages && !results.isEmpty {
                        Button(messagesOnly ? String(localized: "全部来源") : String(localized: "只看微信")) {
                            messagesOnly.toggle()
                            selected = 0
                        }.foregroundStyle(Color.iris)
                    }
                    if !messagesOnly && !results.isEmpty {
                        Button(hasMessages ? String(localized: "查看原件") : String(localized: "查看全部")) {
                            if ready { reveal() }
                        }.foregroundStyle(Color.iris)
                    }
                }
            }.font(.posMeta).foregroundStyle(Color.muted).padding(.horizontal, 20).frame(height: 36)
        }
    }

    private var listHeight: CGFloat {
        let height = CGFloat(min(5, count)) * rowHeight
        if case let .panel(availableHeight) = placement {
            return min(height, max(rowHeight, availableHeight - 285))
        }
        return height
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(previews.enumerated()), id: \.element.id) { index, row in
                        Button { open(row) } label: {
                            switch row {
                            case .original(let event): result(event, active: selected == index)
                            case .message(let hit): message(hit, active: selected == index)
                            }
                        }.id(index).accessibilityAddTraits(selected == index ? [.isSelected] : [])
                    }
                }
            }
            .frame(height: listHeight)
            .padding(7)
            .onChange(of: selected) { _, index in scroll.scrollTo(index) }
            .onChange(of: completed) { _, _ in scroll.scrollTo(0, anchor: .top) }
        }
    }

    private func message(_ hit: WeChatSearch.Hit, active: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.muted)
                .frame(width: 34, height: 34).background(Color.soft, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                marked(hit.title).font(.system(size: 14, weight: .medium))
                HStack(spacing: 6) {
                    Text(String(localized: "微信")).fixedSize()
                    if !hit.sender.isEmpty { marked(hit.sender).frame(maxWidth: 90, alignment: .leading) }
                    marked(hit.excerpt).layoutPriority(1)
                }.font(.posMeta).foregroundStyle(Color.muted)
            }.lineLimit(1)
            Spacer(minLength: 0)
            Text(hit.date, format: .dateTime.month().day().hour().minute())
                .font(.posMeta).monospacedDigit().foregroundStyle(Color.muted).fixedSize()
        }
        .padding(.horizontal, 13).frame(height: rowHeight)
        .background(active ? Color.lavender : Color.clear, in: RoundedRectangle(cornerRadius: 11))
        .contentShape(Rectangle())
    }

    private func result(_ item: Event, active: Bool) -> some View {
        HStack(spacing: 12) {
            if item.inGallery || item.isImage || item.isMovie {
                PreviewImage(event: item, size: 96).frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            } else {
                Image(systemName: item.kind.icon).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(item.kind.marker).frame(width: 34, height: 34)
                    .background(item.kind.fill, in: RoundedRectangle(cornerRadius: 9))
            }
            VStack(alignment: .leading, spacing: 4) {
                marked(item.displayTitle).font(.system(size: 14, weight: .medium))
                HStack(spacing: 6) {
                    if let hit = item.searchMatch { Text(hit.label).fixedSize() }
                    marked(item.source.isEmpty ? item.kind.title : item.displaySource).layoutPriority(1)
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
        let parts = line.range(of: term, options: .caseInsensitive) == nil ? OriginalText.components(term) : [term]
        for part in parts where !part.isEmpty {
            guard let range = line.range(of: part, options: .caseInsensitive) else { continue }
            line[range].foregroundColor = Color.iris
            line[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(line)
    }

    private func updateQuery(_ value: String) {
        query = value
        guard term.isEmpty else { return }
        // Invalidate even a same-term retype before SwiftUI cancels the old task.
        generation += 1
        resetResults()
    }

    private func resetResults() {
        completed = nil
        results = []
        messages = []
        messagesFor = nil
        messagesOnly = false
        selected = 0
        failure = false
        refining = false
    }

    private func search(_ key: Request) async {
        guard !key.term.isEmpty, !Task.isCancelled, key == request else { return }
        resetResults()
        do {
            try await Task.sleep(for: .milliseconds(90))
            guard key == request else { return }
            let limit = 12
            let rows = try await m.local.timelineSearch(key.term, filter: TimelineFilter(category: key.category),
                                                        limit: limit, sessions: m.sessionPreviews) { hits in
                guard !Task.isCancelled, key == request else { return }
                // Leave room for the leading context rows so a selected preview
                // cannot fall off the end when the full page arrives.
                keepSelection {
                    results = Array(hits.prefix(limit - OriginalResults.highlights))
                    refining = true
                    completed = key
                }
            }
            guard !Task.isCancelled, key == request else { return }
            keepSelection {
                results = rows
                completed = key
            }
        } catch {
            guard !Task.isCancelled, key == request else { return }
            failure = true
        }
        refining = false
        completed = key
    }

    private func keepSelection(_ update: () -> Void) {
        let current = previews
        let id = current.indices.contains(selected) ? current[selected].id : nil
        update()
        if let id { selected = previews.firstIndex { $0.id == id } ?? -1 }
    }

    private func move(_ delta: Int) {
        guard ready && count > 0 else { return }
        selected = min(max(0, selected + delta), count - 1)
    }

    private func open(_ index: Int) {
        let rows = previews
        guard ready, rows.indices.contains(index) else { return }
        open(rows[index])
    }

    private func open(_ row: Preview) {
        guard ready, let current = previews.first(where: { $0.id == row.id }) else { return }
        switch current {
        case .original(let event): reveal(original: event)
        case .message(let hit):
            dismissPreview()
            m.revealWeChat(hit)
        }
    }

    private func reveal(original: Event? = nil) {
        m.revealSearch(term, category: category, original: original)
        dismissPreview()
    }
}

/// Keep the field in the workspace so it leaves the window with the rest of the unlocked UI.
private struct TitlebarField: NSViewRepresentable {
    let text: String
    let focus: Int
    let beginEditing: () -> Void
    let change: (String) -> Void
    let navigate: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void
    let endEditing: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private final class Field: NSSearchField {
        var focused: (() -> Void)?
        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            focused?()
            return true
        }
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.focused = { [weak coordinator = context.coordinator] in coordinator?.owner.beginEditing() }
        field.placeholderString = String(localized: "搜索本机原件")
        field.setAccessibilityLabel(String(localized: "搜索本机原件"))
        field.controlSize = .large
        field.font = .systemFont(ofSize: POS.posFontControl)
        field.maximumRecents = 0
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if field.stringValue != text { field.stringValue = text }
        if coordinator.focus != focus {
            coordinator.focus = focus
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window, window.attachedSheet == nil else { return }
                window.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: TitlebarField
        var focus = 0
        init(_ owner: TitlebarField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            owner.change(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            owner.endEditing()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): owner.navigate(-1)
            case #selector(NSResponder.moveDown(_:)): owner.navigate(1)
            case #selector(NSResponder.insertNewline(_:)): owner.submit()
            case #selector(NSResponder.cancelOperation(_:)):
                owner.cancel()
                control.window?.makeFirstResponder(nil)
            default: return false
            }
            return true
        }
    }
}
