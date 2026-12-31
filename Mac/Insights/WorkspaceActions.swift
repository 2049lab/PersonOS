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
            if recording {
                HStack(spacing: 2) {
                    tab(String(localized: "记录"), selected: true) { m.actionPanel = .record }
                    tab(String(localized: "搜索"), selected: false) { m.openSearch() }
                }
                .padding(.leading, 10).padding(.top, 10)
                Composer(m: m, quick: true) { m.actionPanel = .closed }
            } else if m.actionPanel == .search {
                QuickSearch(m: m, availableHeight: availableHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            if recording { Color.white } else { SearchPreviewSurface() }
        }
        .clipShape(RoundedRectangle(cornerRadius: POS.posRadiusPanel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: POS.posRadiusPanel, style: .continuous).strokeBorder(Color.line, lineWidth: 0.6))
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

/// Launch the same search from the toolbar and the keyboard. The full results
/// page keeps its live editor so editing a query never opens a second search.
struct WorkspaceSearch: View {
    @ObservedObject var m: PersonModel
    let localTimeline: Bool
    @State private var focused = false

    var body: some View {
        let editing = localTimeline && m.showingSearch
        Group {
            if editing {
                TitlebarField(
                    text: m.query, focus: m.findFocus,
                    beginEditing: { focused = true; m.prepareSearch(onFocus: true) },
                    change: { m.query = $0 },
                    submit: { if let first = m.found.first { m.open(first.id) } },
                    cancel: { m.endSearch() },
                    endEditing: { focused = false }
                )
                .onDisappear { focused = false }
            } else {
                Button(action: m.openSearch) {
                    HStack(spacing: POS.posSpace8) {
                        Image(systemName: "magnifyingglass").font(.system(size: POS.posSizeIcon))
                        Text(String(localized: "搜索本机原件")).font(.posControl)
                        Spacer(minLength: POS.posSpace32)
                    }
                    .foregroundStyle(Color.muted).padding(.horizontal, POS.posSpace12)
                    .frame(height: POS.posSizeInput).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .frame(minWidth: POS.posSizeDirectory, maxWidth: POS.posSizeSearch)
        .frame(height: POS.posSizeInput)
        .modifier(TitlebarSearchStyle(focused: focused || m.actionPanel == .search,
                                     showShortcut: localTimeline && !editing))
    }
}

/// Group by the first matching item of each kind, keeping the highest-ranked
/// hit first. Keyboard navigation and rendering consume the same ordering.
enum SearchSection: Hashable {
    case originals(Category)
    case messages

    init(_ event: Event) {
        self = event.message == nil ? .originals(event.kind) : .messages
    }
    var title: String {
        switch self {
        case .originals(let category): category.title
        case .messages: String(localized: "微信")
        }
    }
    static func grouped(_ hits: [Event]) -> [Event] {
        let groups = Dictionary(grouping: hits, by: SearchSection.init)
        var seen = Set<SearchSection>()
        return hits.map(SearchSection.init).filter { seen.insert($0).inserted }.flatMap { groups[$0] ?? [] }
    }
}

struct QuickSearch: View {
    @ObservedObject var m: PersonModel
    let availableHeight: CGFloat
    @ObservedObject private var wechat: LibraryConnector

    init(m: PersonModel, availableHeight: CGFloat) {
        self.m = m
        self.availableHeight = availableHeight
        self.wechat = m.wechat
    }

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
    private var previews: [Event] {
        guard ready else { return [] }
        if messagesOnly { return results.filter { $0.message != nil } }
        return category == .all ? SearchSection.grouped(results) : results
    }

    var body: some View {
        let rows = previews
        VStack(spacing: 0) {
            HStack(spacing: POS.posSpace12) {
                Image(systemName: "magnifyingglass").font(.posSection).foregroundStyle(Color.muted)
                    .accessibilityLabel(String(localized: "本机原件"))
                QuickField(text: query, placeholder: String(localized: "搜索标题、正文、来源或 #标签"),
                           canSubmit: rows.indices.contains(selected), focus: m.searchFocus,
                           navigate: move, change: updateQuery, submit: { open(selected) },
                           leave: { m.actionPanel = .closed })
                if !term.isEmpty && (!ready || refining) {
                    ProgressView().controlSize(.small).accessibilityLabel(String(localized: "正在查找相关原件…"))
                }
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清除搜索")) { updateQuery("") }
                }
                if m.quickRecordingEnabled {
                    POSIconButton(symbol: "square.and.pencil", label: String(localized: "记录")) { m.actionPanel = .record }
                }
            }
            .padding(.leading, POS.posSpace20).padding(.trailing, POS.posSpace12)
            .padding(.vertical, POS.posSpace8).frame(minHeight: POS.posSizeRow)
            Rule()
            HStack(spacing: POS.posSpace8) {
                ScrollView(.horizontal) {
                    HStack(spacing: POS.posSpace4) {
                        ForEach(Category.allCases) { scope in
                            filter(scope.title, active: scope == category && !messagesOnly) {
                                messagesOnly = false
                                category = scope
                                selected = 0
                            }
                        }
                        if ready && hasMessages {
                            filter(String(localized: "微信"), active: messagesOnly) {
                                messagesOnly = true
                                selected = 0
                            }.help(String(localized: "只看微信"))
                        }
                    }
                }.scrollIndicators(.hidden).frame(height: POS.posSizeBadge)
                if !rows.isEmpty && !messagesOnly {
                    Button(String(localized: "查看全部")) { if ready { reveal() } }
                        .font(.posControl).foregroundStyle(Color.iris).fixedSize().padding(.trailing, POS.posSpace8)
                }
            }.padding(.horizontal, POS.posSpace8).frame(height: POS.posSizeHeader)
            if !term.isEmpty {
                Rule()
                matches(rows).task(id: request) { [request] in await search(request) }
            }
        }
    }

    private func filter(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.posControl).fontWeight(active ? .medium : .regular)
                .foregroundStyle(active ? Color.ink : Color.muted)
                .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeBadge)
                .posSelection(active)
        }.accessibilityAddTraits(active ? [.isSelected] : [])
    }

    @ViewBuilder private func matches(_ rows: [Event]) -> some View {
        if rows.isEmpty {
            HStack {
                if ready && failure {
                    Text(String(localized: "暂时无法读取本机原件"))
                    Button(String(localized: "重试")) { generation += 1 }.foregroundStyle(Color.iris)
                } else if ready {
                    Text(String(localized: "没有匹配的原件，试试更短的关键词或其他类型。"))
                } else {
                    Text(String(localized: "正在查找相关原件…"))
                }
            }.frame(height: POS.posSizeDaySummary).font(.posControl).foregroundStyle(Color.muted)
        } else {
            resultList(rows)
        }
    }

    private func resultList(_ rows: [Event]) -> some View {
        let grouped = category == .all && !messagesOnly
        let groups = grouped ? Set(rows.map(SearchSection.init)).count : 0
        let content = CGFloat(rows.count) * rowHeight + CGFloat(groups) * POS.posSizeBadge
        let limit = min(6 * rowHeight + 3 * POS.posSizeBadge, max(rowHeight, availableHeight * 0.75 - 140))
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if grouped && (index == 0 || SearchSection(row) != SearchSection(rows[index - 1])) {
                            Text(SearchSection(row).title).font(.posMeta).foregroundStyle(Color.muted)
                                .padding(.horizontal, POS.posSpace12)
                                .frame(maxWidth: .infinity, minHeight: POS.posSizeBadge, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                        }
                        Button { open(row) } label: {
                            if let hit = row.message { message(hit) } else { result(row) }
                        }
                        .posSelection(selected == index, sliding: true)
                        .id(index).accessibilityAddTraits(selected == index ? [.isSelected] : [])
                    }
                }.posSelectionTrack()
            }
            .help(String(localized: "↑ ↓  选择     ↩  打开"))
            .frame(height: min(content, limit))
            .padding(POS.posSpace8)
            .onChange(of: selected) { _, index in scroll.scrollTo(index) }
        }
    }

    private func message(_ hit: WeChatSearch.Hit) -> some View {
        HStack(spacing: POS.posSpace12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.posTitle).foregroundStyle(Color.muted).frame(width: POS.posSpace20)
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                marked(hit.title).font(.posReading).fontWeight(.medium)
                HStack(spacing: POS.posSpace8) {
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
                    .foregroundStyle(Color.muted).frame(width: POS.posSpace20)
            }
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                marked(item.displayTitle).font(.posReading).fontWeight(.medium)
                HStack(spacing: POS.posSpace8) {
                    let excerpt = excerpt(for: item)
                    let source = item.displaySource
                    let showSource = !source.isEmpty && source != item.kind.title && source != excerpt
                    if let hit = item.searchMatch, hit.kind != "原文" { Text(hit.label).fixedSize() }
                    if showSource { marked(source) }
                    if !excerpt.isEmpty && excerpt != item.title {
                        if showSource { Text("·") }
                        marked(excerpt).layoutPriority(1)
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
        guard let hit = item.searchExcerpt, !hit.isEmpty, hit != item.title else { return item.displaySubtitle }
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
        let count = previews.count
        guard count > 0 else { return }
        selected = min(max(0, selected + delta), count - 1)
    }

    private func open(_ index: Int) {
        let rows = previews
        guard ready, rows.indices.contains(index) else { return }
        open(rows[index])
    }

    private func open(_ row: Event) {
        guard let current = previews.first(where: { $0.id == row.id }) else { return }
        if let hit = current.message { m.revealWeChat(hit) }
        else { reveal(original: current) }
    }

    private func reveal(original: Event? = nil) {
        m.revealSearch(term, category: category, original: original)
    }
}

private struct SearchPreviewSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        Rectangle().fill(.regularMaterial)
            .overlay(POS.posSurfacePaper.opacity(opaque ? 1 : POS.posOpacityFrost))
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
        let label = String(localized: "搜索本机原件")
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
                // Reuse an active editor on repeated ⌘F.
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
