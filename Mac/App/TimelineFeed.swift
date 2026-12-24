import SwiftUI

/// A single flat collection lets LazyVStack skip all offscreen days and their children.
struct FeedItem: Identifiable, Equatable {
    enum ID: Hashable {
        case day(String)
        case record(String)
    }
    let id: ID
    let day: String
    var monthBoundary = false
    var row: Int?
}

/// A date is a destination in one reverse-chronological feed, not a separate reading mode.
struct TimelineFeed: View {
    @ObservedObject var m: PersonModel
    let records: TimelineRecords
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var scrolling = false
    @State private var visible: FeedItem.ID?
    @State private var pendingJump = false
    @State private var highlighted: String?
    @State private var clearHighlight: Task<Void, Never>?

    static let maximumWidth = POS.posSizeColumn + POS.posSpace20 + POS.posSizeDirectory
    private var focus: String { Dates.day(m.selected) }
    private var animation: Animation? { reduce ? nil : .smooth(duration: POS.posDurationChange) }

    var body: some View {
        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: POS.posSpace20) {
                VStack(spacing: 0) {
                    Composer(m: m, quick: false) { m.editor = nil }
                        .onChange(of: m.composeFocus, initial: true) { _, request in
                            if request > 0 { m.composeFocus = 0 }
                        }
                    list(proxy)
                }.frame(maxWidth: .infinity)
                VStack(spacing: POS.posSpace12) {
                    MonthCalendar(m: m, records: records)
                    DayHistogram(date: m.selected, events: records.byDay[focus] ?? [],
                                 data: records.activity[focus] ?? DayActivity([])) { hour in
                        m.choose(m.selected, hour: hour)
                    } open: { m.open($0) }
                }
                .frame(width: POS.posSizeDirectory)
            }
        }
        .onDisappear {
            clearHighlight?.cancel()
            m.stopFollowing()
        }
    }

    private func list(_ proxy: ScrollViewProxy) -> some View {
        let selected = focus
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(m.feedItems) { item in
                    FeedCell(m: m, item: item, page: m.timeline.page(for: item.day),
                             selected: selected == item.day, expanded: m.expandedDay == item.day,
                             highlighted: highlighted.map(FeedItem.ID.record) == item.id) { date in
                        scrolling = false
                        withAnimation(animation) { m.toggleDay(date) }
                    }
                    .equatable()
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, POS.posSpace4)
            .padding(.bottom, POS.posSpace12)
        }
        .overlay(alignment: .top) {
            if m.fetching && m.timeline.keys.isEmpty {
                ProgressView().controlSize(.small).padding(.top, POS.posSpace24)
                    .accessibilityLabel("正在读取时间线").allowsHitTesting(false)
            }
        }
        .padding(.top, POS.posSpace12)
        .padding(.horizontal, -POS.posSpace4)
        .scrollIndicators(.never)
        .scrollPosition(id: $visible, anchor: .top)
        .onChange(of: visible) { _, key in
            if scrolling { follow(key) }
        }
        .onScrollPhaseChange { _, phase, context in
            // After scrollTo the bound target can still be nil when the next wheel
            // movement reaches the top in a single event. Resolve that edge from
            // the actual viewport, including any inset or elastic overscroll.
            let geometry = context.geometry
            let top = geometry.contentOffset.y + geometry.contentInsets.top <= 1
            if scrolling && phase == .idle {
                follow(top ? m.feedItems.first?.id : visible)
            }
            scrolling = phase == .interacting || phase == .decelerating
            if scrolling {
                pendingJump = false
                if top { follow(m.feedItems.first?.id) }
            }
        }
        .onChange(of: m.dateJump, initial: true) { old, new in
            scrolling = false
            pendingJump = m.fetching
            guard !pendingJump else { return }
            locate(proxy, animated: old != new)
        }
        .onChange(of: m.fetching) { _, fetching in
            guard !fetching, pendingJump else { return }
            pendingJump = false
            locate(proxy, animated: false)
        }
    }

    private func locate(_ proxy: ScrollViewProxy, animated: Bool) {
        let target = m.jumpHour.flatMap { hour in
            m.expandedRows.first { DayActivity.period(of: $0.first) == hour }
        }
        let id = target.map { FeedItem.ID.record($0.id) } ?? .day(focus)
        // scrollTo moves the viewport without updating the bound ID. Otherwise a refresh
        // can restore the last day reached by hand, even years away from this target.
        visible = nil
        withAnimation(animated ? animation : nil) { proxy.scrollTo(id, anchor: .top) }
        if let target { flash(target.id) }
    }

    /// Following user scroll must not dispatch another programmatic jump.
    private func follow(_ id: FeedItem.ID?) {
        switch id {
        case .day(let day): m.track(day)
        case .record: if let day = m.expandedDay { m.track(day) }
        case nil: break
        }
    }

    private func flash(_ id: String) {
        clearHighlight?.cancel()
        highlighted = id
        clearHighlight = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { withAnimation(animation) { highlighted = nil } }
        }
    }

}

private struct FeedCell: View, Equatable {
    let m: PersonModel
    let item: FeedItem
    let page: TimelineRecords?
    let selected: Bool
    let expanded: Bool
    let highlighted: Bool
    let toggle: (Date) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.m === rhs.m && lhs.page === rhs.page && lhs.item == rhs.item &&
            lhs.selected == rhs.selected && lhs.expanded == rhs.expanded && lhs.highlighted == rhs.highlighted
    }

    var body: some View {
        VStack(spacing: 0) {
            if let i = item.row {
                if m.expandedRows.indices.contains(i) {
                    record(m.expandedRows[i], first: i == 0, last: i == m.expandedRows.count - 1)
                }
            } else {
                let card = page?.cards[item.day] ?? .empty
                let date = card.items.first?.date ?? Dates.sql.date(from: item.day + "T12:00:00") ?? m.selected
                DaySummary(date: date, card: card, selected: selected,
                           expanded: expanded, monthBoundary: item.monthBoundary,
                           emptyLabel: page == nil ? "" : (m.category == .all ? "暂无记录" : "没有匹配的记录")) {
                    toggle(date)
                }
                .padding(.bottom, POS.posSpace12)
            }
        }
    }

    private func record(_ row: TimelineRow, first: Bool, last: Bool) -> some View {
        HStack(alignment: .top, spacing: POS.posSpace12) {
            TimelineMarker(row: row, first: first, last: last)
            RecordCard(m: m, row: row)
                .overlay {
                    RoundedRectangle(cornerRadius: POS.posRadiusPanel)
                        .strokeBorder(Color.iris.opacity(highlighted ? 0.42 : 0))
                        .allowsHitTesting(false)
                }
                .padding(.bottom, POS.posSpace12)
        }
        .transition(.opacity.combined(with: .offset(y: -4)))
    }
}

/// The rail connects events within one day. Segment lengths follow card height, not elapsed time.
private struct TimelineMarker: View {
    let row: TimelineRow
    let first: Bool
    let last: Bool

    var body: some View {
        HStack(alignment: .top, spacing: POS.posSpace12) {
            Text(row.showsClock ? row.first.clock : "")
                .font(.posTime).foregroundStyle(Color.hint)
                .frame(width: POS.posSpace40, height: POS.posSizeBadge, alignment: .trailing)
                .padding(.top, POS.posSpace12)
            VStack(spacing: 0) {
                segment(row.spansAbove, hidden: first).frame(height: POS.posSpace12)
                Image(systemName: row.first.kind.icon)
                    .font(.system(size: POS.posSizeIcon))
                    .foregroundStyle(row.first.kind.marker)
                    .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                    .background(row.first.kind.marker.opacity(0.10), in: Circle())
                segment(row.spansBelow, hidden: last)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.first.clock + " " + row.first.kind.rawValue)
        .help(([row.first.clock, row.first.kind.rawValue] +
            row.spansBelow.map { "同期" + $0.rawValue }).joined(separator: " · "))
    }

    private func segment(_ spans: [Category], hidden: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<max(1, spans.count), id: \.self) { i in
                Rectangle()
                    .fill(spans.isEmpty ? POS.posLineStrong : spans[i].marker.opacity(0.64))
                    .frame(width: spans.isEmpty ? 1 : 1.5)
            }
        }
        .opacity(hidden ? 0 : 1)
    }
}

private struct RecordCard: View {
    @ObservedObject var m: PersonModel
    let row: TimelineRow
    @State private var hover = false
    private var e: Event { row.first }

    private var label: String {
        let kind = e.kind.rawValue
        if e.kind == .audio { return "录音" }
        if e.session != nil || e.timeSource == "继续会话" { return e.source + " · " + e.timeSource }
        let source = e.source + (e.timeSource.hasPrefix("文件") ? " · " + e.timeSource : "")
        if row.items.count > 1 { return "\(row.items.count) 张图片 · " + source }
        if e.inGallery { return kind + " · " + source }
        if e.kind == .journal || e.source == kind { return e.source }
        return e.source.isEmpty ? kind : kind + " · " + e.source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack(spacing: POS.posSpace8) {
                Text(label).lineLimit(1)
                if e.kind == .audio, let url = e.url { AudioTrace(file: url, mime: e.capture?.mimeType) }
                Spacer(minLength: 0)
                if row.items.count == 1 && e.session == nil {
                    RecordActions(m: m, event: e).padding(.trailing, -POS.posSpace8)
                }
            }
            .font(.posMeta).foregroundStyle(Color.muted).frame(height: POS.posSpace20)
            if row.items.count > 1 {
                HStack(spacing: POS.posSpace8) {
                    ForEach(row.items) { item in
                        MediaTile(event: item, edge: POS.posRadiusSmall, m: m)
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 112, maxHeight: 112)
                    }
                    Spacer(minLength: 0)
                }
            } else if e.inGallery {
                HStack(spacing: POS.posSpace16) {
                    MediaTile(event: e, edge: POS.posRadiusSmall, m: m, showsActions: false)
                        .frame(width: 96, height: 80)
                    article
                }
            } else {
                article
                if e.isImage { RecordImage(m: m, event: e) }
            }
        }
        .padding(.vertical, POS.posSpace16).padding(.horizontal, POS.posSpace20)
        .posPaper()
    }

    private var article: some View {
        let snippet = Self.excerpt(e)
        return Button { m.open(e.id) } label: {
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                Text(e.title).font(.posTitle).lineLimit(2)
                    .foregroundStyle(hover ? Color.iris : Color.ink)
                if !snippet.isEmpty && snippet != e.title {
                    Text(snippet).font(.posReading).lineSpacing(5).lineLimit(3)
                        .foregroundStyle(Color.hint)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(POSNavigationButton())
        .onHover { hover = $0 }
    }

    static func excerpt(_ e: Event) -> String {
        guard let c = e.capture else { return e.subtitle }
        if !c.note.isEmpty { return String(c.note.prefix(280)) }
        if e.kind == .journal { return e.subtitle }
        let lines = c.text.split(whereSeparator: \.isNewline).map(String.init)
        let rest = lines.filter { $0 != e.title && $0 != "我" && $0 != e.source }
        return String(rest.joined(separator: " ").prefix(320))
    }
}
