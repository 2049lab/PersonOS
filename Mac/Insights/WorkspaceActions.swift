import AppKit
import SwiftUI

/// The quick panel owns its search state. Closing or locking discards the query and results.
struct QuickSurface: View {
    @ObservedObject var m: PersonModel
    let availableHeight: CGFloat
    let resize: (CGFloat) -> Void
    static let compactHeight: CGFloat = 56
    @AppStorage("personos.search.showQuickNote") private var showQuickNote = false
    private var recording: Bool { showQuickNote && m.actionPanel == .record }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showQuickNote {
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
            }
            if recording {
                Composer(m: m, quick: true) { m.actionPanel = .closed }
            } else if m.actionPanel != .closed {
                QuickSearch(m: m, placement: .panel(availableHeight, allowsNote: showQuickNote))
            }
        }
        .onChange(of: showQuickNote, initial: true) { _, enabled in
            if !enabled && m.actionPanel == .record { m.openSearch() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(Color.line, lineWidth: 0.6).allowsHitTesting(false))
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

/// A toolbar can reserve the workspace search field without clipping its results.
private struct WorkspaceSearchAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct WorkspaceSearchSlot: View {
    var body: some View {
        Color.clear
            .frame(minWidth: POS.posSizeDirectory, maxWidth: POS.posSizeSearch)
            .frame(height: POS.posSizeInput)
            .anchorPreference(key: WorkspaceSearchAnchor.self, value: .bounds) { $0 }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    /// Keep one editor across page changes. Pages with a centered switcher use the window's top row.
    func workspaceSearch<Indicator: View>(_ m: PersonModel, localTimeline: Bool,
                                         @ViewBuilder activity: () -> Indicator) -> some View {
        overlay(alignment: .topTrailing) {
            activity()
                .padding(.top, localTimeline ? 0 : POS.posSpace12)
                .padding(.trailing, localTimeline ? POS.posSpace12 : POS.posSpace20 + POS.posSizeSearch + POS.posSpace12)
        }
        .overlayPreferenceValue(WorkspaceSearchAnchor.self) { anchor in
            GeometryReader { proxy in
                let rect = anchor.map { proxy[$0] } ?? CGRect(
                    x: proxy.size.width - POS.posSpace20 - POS.posSizeSearch, y: POS.posSpace12,
                    width: POS.posSizeSearch, height: POS.posSizeInput)
                QuickSearch(m: m, placement: .titlebar(localTimeline: localTimeline, field: rect))
            }
        }
    }
}

/// Each surface owns its preview. Only opening a hit or choosing all results changes the page.
struct QuickSearch: View {
    enum Placement {
        case panel(CGFloat, allowsNote: Bool)
        case titlebar(localTimeline: Bool, field: CGRect)
    }

    @ObservedObject var m: PersonModel
    let placement: Placement
    @ObservedObject private var wechat: HiConnector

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

    @State private var fieldHeight = QuickSurface.compactHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var titlebarFocused = false
    @State private var messagesOnly = false
    @State private var query = ""
    @State private var category = Category.all
    @State private var selected = 0
    @State private var results = [Event]()
    @State private var completed: Request?
    @State private var failure = false
    @State private var refining = false
    @State private var generation = 0
    private let rowHeight = POS.posSizeEntry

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
    private var ready: Bool { !term.isEmpty && completed == request }
    private var hasMessages: Bool { results.contains { $0.message != nil } }
    private var previews: [Preview] {
        guard ready else { return [] }
        return results.compactMap { event in
            if let hit = event.message { return .message(hit) }
            return messagesOnly ? nil : .original(event)
        }
    }
    private var count: Int { previews.count }

    var body: some View {
        switch placement {
        case .panel(_, let allowsNote):
            panel(allowsNote: allowsNote)
        case .titlebar(let localTimeline, let field):
            titlebar(localTimeline: localTimeline, field: field)
        }
    }

    private func panel(allowsNote: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(Color.muted)
                    .accessibilityHidden(true)
                QuickField(text: query, placeholder: "搜索标题、正文、来源或 #标签", canSubmit: ready && count > 0,
                           focus: m.searchFocus, navigate: move, change: updateQuery, submit: { open(selected) },
                           leave: { m.actionPanel = .closed }, switchMode: allowsNote ? { m.actionPanel = .record } : nil)
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: "清除搜索") { updateQuery("") }
                }
            }
            .padding(.horizontal, 19).padding(.vertical, 10)
            .frame(minHeight: QuickSurface.compactHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
            if !term.isEmpty { matches }
        }
    }

    private func titlebar(localTimeline: Bool, field: CGRect) -> some View {
        let editingResults = localTimeline && m.showingSearch
        let text = editingResults ? m.query : query
        let showingPreview = !editingResults && !term.isEmpty
        return ZStack(alignment: .topLeading) {
            if showingPreview {
                Color.clear.contentShape(Rectangle()).onTapGesture {
                    dismissPreview()
                    m.mainWindow?.makeFirstResponder(nil)
                }
            }
            VStack(alignment: .trailing, spacing: POS.posSpace12) {
                TitlebarField(
                    text: text, focus: m.findFocus,
                    beginEditing: {
                        titlebarFocused = true
                        m.prepareSearch(onFocus: true)
                    },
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
                    endEditing: {
                        titlebarFocused = false
                        dismissPreview()
                    }
                )
                .frame(width: field.width, height: POS.posSizeInput)
                .modifier(TitlebarSearchStyle(focused: titlebarFocused, showShortcut: localTimeline && text.isEmpty))
                if showingPreview {
                    matches.padding(.top, POS.posSpace12)
                        .frame(width: POS.posSizeSearchPreview)
                        .background { SearchPreviewSurface() }
                        .transition(.opacity)
                }
            }
            .frame(width: field.maxX, alignment: .trailing)
            .padding(.top, field.minY)
            .animation(reduceMotion ? nil : .easeOut(duration: POS.posDurationPress), value: showingPreview)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
    }

    private var searchResults: some View {
        VStack(spacing: 0) {
            HStack(spacing: POS.posSpace4) {
                ForEach(Category.allCases) { scope in
                    let active = scope == category
                    Button { category = scope } label: {
                        Text(scope.rawValue).font(.posControl).fontWeight(active ? .medium : .regular)
                            .lineLimit(1).frame(maxWidth: .infinity).frame(height: POS.posSizeBadge)
                            .foregroundStyle(active ? Color.iris : Color.muted)
                            .posSelection(active)
                    }.accessibilityAddTraits(active ? [.isSelected] : [])
                }
            }.padding(.horizontal, POS.posSpace12).padding(.bottom, POS.posSpace12)
            Rule()
            if ready && count > 0 {
                resultList
            } else {
                HStack {
                    if !ready { ProgressView().controlSize(.small) }
                    else if failure {
                        Text("暂时无法读取本机原件")
                        Button("重试") { generation += 1 }.foregroundStyle(Color.iris)
                    } else {
                        Text("没有匹配的原件，试试更短的关键词或其他类型。")
                    }
                }.frame(height: POS.posSizeDaySummary).font(.posControl).foregroundStyle(Color.muted)
            }
            Rule()
            HStack(spacing: POS.posSpace12) {
                Text(ready && refining ? "正在查找相关原件…" : "搜索结果")
                Spacer()
                if ready && count > 0 {
                    Text("↑ ↓  选择     ↩  打开")
                    if hasMessages && results.contains(where: { $0.message == nil }) {
                        Button(messagesOnly ? "全部来源" : "只看微信") {
                            messagesOnly.toggle()
                            selected = 0
                        }.foregroundStyle(Color.iris)
                    }
                    if !messagesOnly && !results.isEmpty {
                        Button("查看全部") {
                            if ready { reveal() }
                        }.foregroundStyle(Color.iris)
                    }
                }
            }.font(.posMeta).foregroundStyle(Color.muted).padding(.horizontal, POS.posSpace20).frame(height: POS.posSpace40)
        }
    }

    private var listHeight: CGFloat {
        let height = CGFloat(min(5, count)) * rowHeight
        if case let .panel(availableHeight, allowsNote) = placement {
            // Reserve the input, category row, list padding, separators and footer.
            let chrome = fieldHeight + POS.posSizeBadge + POS.posSpace12 + 2 * POS.posSpace8
                + 2 + POS.posSpace40 + (allowsNote ? POS.posSpace36 : 0)
            return min(height, max(rowHeight, availableHeight - chrome))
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
                            case .original(let event): result(event)
                            case .message(let hit): message(hit)
                            }
                        }
                        .posSelection(selected == index, sliding: true)
                        .id(index).accessibilityAddTraits(selected == index ? [.isSelected] : [])
                    }
                }
                .posSelectionTrack()
            }
            .frame(height: listHeight)
            .padding(POS.posSpace8)
            .onChange(of: selected) { _, index in scroll.scrollTo(index) }
            .onChange(of: completed) { _, _ in scroll.scrollTo(0, anchor: .top) }
        }
    }

    private func message(_ hit: WeChatSearch.Hit) -> some View {
        HStack(spacing: POS.posSpace12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.posTitle).foregroundStyle(Color.muted)
                .frame(width: POS.posSizeButton, height: POS.posSizeButton)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous))
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                marked(hit.title).font(.posReading).fontWeight(.medium)
                HStack(spacing: POS.posSpace8) {
                    Text("微信").fixedSize()
                    if !hit.sender.isEmpty { marked(hit.sender).frame(maxWidth: 90, alignment: .leading) }
                    marked(hit.excerpt).layoutPriority(1)
                }.font(.posMeta).foregroundStyle(Color.muted)
            }.lineLimit(1)
            Spacer(minLength: 0)
            Text(hit.date, format: .dateTime.month().day().hour().minute())
                .font(.posMeta).monospacedDigit().foregroundStyle(Color.muted).fixedSize()
        }
        .padding(.horizontal, POS.posSpace12).frame(height: rowHeight)
        .contentShape(Rectangle())
    }

    private func result(_ item: Event) -> some View {
        HStack(spacing: POS.posSpace12) {
            if item.inGallery || item.isImage || item.isMovie {
                PreviewImage(event: item, size: 96).frame(width: POS.posSizeButton, height: POS.posSizeButton)
                    .clipShape(RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous))
            } else {
                Image(systemName: item.kind.icon).font(.posTitle)
                    .foregroundStyle(item.kind.marker).frame(width: POS.posSizeButton, height: POS.posSizeButton)
                    .background(item.kind.fill, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous))
            }
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                marked(item.title.isEmpty ? item.kind.rawValue : item.title).font(.posReading).fontWeight(.medium)
                HStack(spacing: POS.posSpace8) {
                    if let hit = item.searchMatch { Text(hit.label).fixedSize() }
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
        .padding(.horizontal, POS.posSpace12).frame(height: rowHeight)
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

private struct SearchPreviewSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusPanel, style: .continuous)
        shape.fill(.regularMaterial)
            .overlay(shape.fill(POS.posSurfacePaper.opacity(opaque ? 1 : POS.posOpacityFrost)))
            .overlay(shape.strokeBorder(POS.posLineLight))
            .posFloating()
            .allowsHitTesting(false)
    }
}

private struct TitlebarSearchStyle: ViewModifier {
    let focused: Bool
    let showShortcut: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var hovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
        let focusLine = POS.posLineFocus.opacity(contrast == .increased ? 1 : POS.posOpacityFocus)
        let paper = POS.posSurfacePaper.opacity(focused || hovered || opaque ? 1 : POS.posOpacityPaper)
        content
            .background {
                ZStack {
                    shape.fill(paper).posRaised()
                    shape.fill(paper).posFloating().opacity(focused ? 1 : 0)
                    shape.strokeBorder(focused ? focusLine : hovered ? POS.posLineStrong : .clear)
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .trailing) {
                if showShortcut && !focused {
                    Text("⌘F").font(.posMeta).foregroundStyle(Color.muted)
                        .frame(width: POS.posSpace32, height: POS.posSpace20)
                        .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
                        .padding(.trailing, POS.posSpace8).accessibilityHidden(true).allowsHitTesting(false)
                }
            }
            .animation(reduce ? nil : .easeOut(duration: POS.posDurationPress), value: hovered)
            .animation(reduce ? nil : .smooth(duration: POS.posDurationSlide), value: focused)
            .onHover { hovered = $0 }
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

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: POS.posSizeInput)
        }

        override var searchButtonBounds: NSRect { super.searchButtonBounds.offsetBy(dx: POS.posSpace4, dy: 0) }
        override var cancelButtonBounds: NSRect { super.cancelButtonBounds.offsetBy(dx: -POS.posSpace4, dy: 0) }

        override var searchTextBounds: NSRect {
            let rect = super.searchTextBounds.insetBy(dx: POS.posSpace4, dy: 0)
            guard let font else { return rect }
            let height = ceil(font.ascender - font.descender)
            return rect.insetBy(dx: 0, dy: max(0, (rect.height - height) / 2))
        }

        // The bordered cell keeps the editor between the two icons. SwiftUI draws the surface.
        override func draw(_ dirtyRect: NSRect) {
            cell?.drawInterior(withFrame: bounds, in: self)
        }

        func styleIcon(active: Bool) {
            let color = NSColor(active ? POS.posTextAccent : POS.posTextMuted)
            let style = NSImage.SymbolConfiguration(pointSize: POS.posSizeIcon, weight: .regular)
                .applying(.init(paletteColors: [color]))
            let icon = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            (cell as? NSSearchFieldCell)?.searchButtonCell?.image = icon?.withSymbolConfiguration(style)
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            styleIcon(active: true)
            focused?()
            return true
        }
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.focused = { [weak coordinator = context.coordinator] in coordinator?.owner.beginEditing() }
        let label = "搜索本机原件"
        field.setAccessibilityLabel(label)
        field.isBordered = true
        field.drawsBackground = false
        field.focusRingType = .none
        let font = NSFont.systemFont(ofSize: POS.posFontControl)
        field.font = font
        field.textColor = NSColor(Color.ink)
        field.placeholderAttributedString = NSAttributedString(string: label, attributes: [
            .font: font, .foregroundColor: NSColor(Color.muted)
        ])
        field.styleIcon(active: false)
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
                // Reuse an active editor so another ⌘F doesn't end the search and discard its preview.
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
                field.currentEditor()?.selectAll(nil)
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
            (notification.object as? Field)?.styleIcon(active: false)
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
