import SwiftUI

enum TimelineLayer: Int, CaseIterable, Sendable {
    case summaries, changes
    var title: String {
        switch self {
        case .summaries: String(localized: "摘要")
        case .changes: String(localized: "变化")
        }
    }
}

/// Keep only identifiers across tab changes. Searches and source text stay in the reader.
fileprivate struct ReadingBookmark: Equatable {
    var candidates = false
    var selected: String?
    var pending: String?

    var selection: String? {
        get { candidates ? pending : selected }
        set {
            if candidates { pending = newValue }
            else { selected = newValue }
        }
    }
}

/// One scoped projection per unlocked workspace. Scrubbing and switching tabs
/// only slice the result; neither starts another analysis or writes a memory.
@MainActor final class TimelineReadingStore: ObservableObject {
    @Published private(set) var snapshot = SessionReadings.Snapshot.empty
    @Published private(set) var loading = false
    private(set) var sessions = [String: SessionReadings.Session]()
    fileprivate var bookmarks = [TimelineLayer: ReadingBookmark]()
    private var generation = 0

    func clear() {
        generation += 1
        bookmarks.removeAll()
        sessions = [:]
        snapshot = .empty
        loading = false
    }

    private nonisolated static func stamps() -> [Date?] {
        let root = Library.support.appendingPathComponent("TiMem/sessions")
        return ["timeline.enabled", "l3.enabled", "timeline.js", "changes.js", "l3-history.json"].map {
            try? root.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
    }

    func observe(_ owner: PersonModel) async {
        guard !Task.isCancelled else { return }
        clear()
        let token = generation, revision = owner.revision
        func allowed() -> Bool {
            generation == token && owner.canPresent && owner.revision == revision &&
                (owner.page == .timeline || owner.page == .memory)
        }
        var last = [Date?]()
        var retryEmpty = true
        while !Task.isCancelled && allowed() {
            let files = await Task.detached(priority: .utility) { Self.stamps() }.value
            guard !Task.isCancelled, allowed() else { return }
            if files != last {
                loading = true
                let result = await SessionReadings.load(canPresent: allowed)
                guard !Task.isCancelled, allowed() else { return }
                sessions = Dictionary(uniqueKeysWithValues: result.sessions.map { ($0.id, $0) })
                snapshot = result
                loading = false
                if !result.sessions.isEmpty || files[0] == nil {
                    last = files
                    retryEmpty = true
                } else if retryEmpty {
                    // A concurrent import can invalidate a projection during its final check.
                    // Retry once with fresh permissions and no cached rows.
                    retryEmpty = false
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    continue
                }
            }
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
        }
    }
}

/// Search returns positions in one authorized snapshot. Never cache another copy of its text.
struct ReadingIndex: Sendable {
    struct Request: Equatable, Sendable {
        let revision: UUID
        let layer: TimelineLayer
        let interval: DateInterval?
        let term: String

        func matches(_ title: String, _ summary: String, _ source: String, _ kind: String = "") -> Bool {
            term.isEmpty || title.localizedStandardContains(term) || source.localizedStandardContains(term)
                || kind.localizedStandardContains(term) || summary.localizedStandardContains(term)
        }
    }

    struct Entry: Identifiable, Sendable {
        let id: String
        let date: Date
        let offset: Int
    }

    let request: Request
    private(set) var rows = [Entry]()
    private(set) var pending = [Entry]()

    init(_ request: Request, snapshot: SessionReadings.Snapshot) throws {
        self.request = request
        switch request.layer {
        case .summaries:
            for (offset, session) in snapshot.sessions.enumerated() {
                try Task.checkCancellation()
                guard let date = session.readingDate(in: request.interval),
                      request.matches(session.title, session.summary, session.agent) else { continue }
                rows.append(Entry(id: session.id, date: date, offset: offset))
            }
            rows.sort { ($0.date, $0.id) > ($1.date, $1.id) }
        case .changes:
            // The snapshot already orders changes by the last cited turn.
            for (offset, change) in snapshot.changes.enumerated() {
                try Task.checkCancellation()
                if let span = request.interval, change.date < span.start || change.date >= span.end { continue }
                guard request.matches(change.title, change.summary, change.topic, change.kind) else { continue }
                let entry = Entry(id: change.id, date: change.date, offset: offset)
                if change.reviewed { rows.append(entry) } else { pending.append(entry) }
            }
        }
    }
}

struct TimelineReadings: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var store: TimelineReadingStore
    let layer: TimelineLayer

    var body: some View {
        ReadingList(owner: owner, store: store, layer: layer, lens: owner.readingLens,
                    bookmark: store.bookmarks[layer] ?? ReadingBookmark())
            .id(layer)
    }
}

private struct ReadingList: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var store: TimelineReadingStore
    let layer: TimelineLayer
    let lens: MemoryLens
    @State var bookmark: ReadingBookmark
    @State private var query = ""
    @State private var index: ReadingIndex?

    private let accent = Color(po: 0x176A59)

    private struct Row: Identifiable {
        let id, title, summary, source: String
        let date: Date
        let refs: [SessionReadings.Reference]
        var kind = ""

        var subtitle: String {
            if kind.isEmpty { return source }
            let label = SessionReadings.displayKind(kind)
            return kind == source ? label : source + " · " + label
        }
    }

    private func row(_ entry: ReadingIndex.Entry, in snapshot: SessionReadings.Snapshot) -> Row {
        switch layer {
        case .summaries:
            let item = snapshot.sessions[entry.offset]
            return Row(id: item.id, title: item.title, summary: item.summary,
                       source: item.agent, date: entry.date, refs: item.refs)
        case .changes:
            let item = snapshot.changes[entry.offset]
            return Row(id: item.id, title: item.title, summary: item.summary, source: item.topic,
                       date: entry.date, refs: item.refs, kind: item.kind)
        }
    }

    private func refresh(_ request: ReadingIndex.Request) async {
        guard index?.request != request else { return }
        if !request.term.isEmpty {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
        guard !Task.isCancelled, request.revision == store.snapshot.id else { return }
        let snapshot = store.snapshot
        let work = Task.detached(priority: .userInitiated) {
            try ReadingIndex(request, snapshot: snapshot)
        }
        let result = await withTaskCancellationHandler {
            try? await work.value
        } onCancel: { work.cancel() }
        guard !Task.isCancelled, request.revision == store.snapshot.id else { return }
        index = result
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ReadingIndex.Request(revision: store.snapshot.id, layer: layer,
                                           interval: lens.interval, term: term)
        // Keep the existing page during typing, but never after a date or access change.
        let current = index.flatMap { result -> ReadingIndex? in
            let prior = result.request
            return prior.revision == request.revision && prior.layer == layer &&
                prior.interval == request.interval ? result : nil
        }
        let snapshot = store.snapshot
        let visible = (bookmark.candidates ? current?.pending : current?.rows) ?? []
        // A narrower range can temporarily hide the selected row. Keep its ID for the return trip.
        let active = bookmark.selection.flatMap { id in visible.first { $0.id == id } } ?? visible.first
        GeometryReader { area in
            HStack(alignment: .top, spacing: POS.posSpace12) {
                VStack(spacing: 0) {
                    filters(current, count: visible.count, busy: current?.request != request)
                    Rule()
                    directory(visible, in: snapshot, selected: active?.id)
                }
                .frame(width: max(0, area.size.width - POS.posSpace12) * 0.4)
                .frame(maxHeight: .infinity, alignment: .top)
                .posCanvas()

                Group {
                    if let active {
                        reader(row(active, in: snapshot)).id(active.id)
                    } else if current?.request != request {
                        ProgressView().controlSize(.small)
                    } else {
                        empty(searching: !term.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .posCanvas()
            }
        }
        .task(id: request) { await refresh(request) }
        .onChange(of: bookmark) { store.bookmarks[layer] = bookmark }
    }

    private func filters(_ current: ReadingIndex?, count: Int, busy: Bool) -> some View {
        VStack(spacing: POS.posSpace8) {
            HStack(spacing: POS.posSpace8) {
                MemorySearchField(title: layer == .summaries ? String(localized: "搜索摘要或来源") : String(localized: "搜索变化或主题"),
                                  query: $query, findFocus: owner.memoryFindFocus)
                if busy { ProgressView().controlSize(.small) }
                else { Text(String(localized: "\(count.formatted()) 条")).font(.posTime).foregroundStyle(Color.muted).fixedSize() }
            }
            if layer == .changes {
                Picker(String(localized: "复核状态"), selection: $bookmark.candidates) {
                    let reviewed = (current?.rows.count ?? 0).formatted()
                    let pending = (current?.pending.count ?? 0).formatted()
                    Text(String(localized: "已复核 \(reviewed)")).tag(false)
                    Text(String(localized: "待复核 \(pending)")).tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
        }.padding(POS.posSpace12)
    }

    private func directory(_ rows: [ReadingIndex.Entry], in snapshot: SessionReadings.Snapshot,
                           selected: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { entry in
                        directoryRow(row(entry, in: snapshot), selected: entry.id == selected)
                            .id(entry.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: [lens.key, index?.request.term ?? "", String(bookmark.candidates), rows.first?.id ?? ""], initial: true) {
                guard let selected else { return }
                proxy.scrollTo(selected, anchor: selected == rows.first?.id ? .top : .center)
            }
            .onMoveCommand { direction in
                guard direction == .up || direction == .down,
                      let index = rows.firstIndex(where: { $0.id == selected }) else { return }
                let next = index + (direction == .up ? -1 : 1)
                guard rows.indices.contains(next) else { return }
                bookmark.selection = rows[next].id
                proxy.scrollTo(rows[next].id)
            }
        }
    }

    private func directoryRow(_ row: Row, selected: Bool) -> some View {
        Button {
            bookmark.selection = row.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: row.title).font(.posReading.weight(.medium))
                    .lineLimit(2).lineSpacing(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(selected ? accent : POS.posTextMain)
                HStack(spacing: POS.posSpace8) {
                    Text(verbatim: row.subtitle).font(.posMeta).lineLimit(1)
                    Spacer(minLength: 0)
                    stamp(row.date).font(.posTime).fixedSize()
                }.foregroundStyle(POS.posTextSecond)
            }
            .padding(.horizontal, POS.posSpace16).padding(.vertical, POS.posSpace12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color(po: 0xE6F3EF) : Color.clear)
            .overlay(alignment: .leading) { if selected { accent.frame(width: 3) } }
            .overlay(alignment: .bottom) { Rule().padding(.horizontal, POS.posSpace16) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func stamp(_ date: Date) -> Text {
        // Older imports sometimes only specify a day. Never imply a precise midnight input.
        if lens.isPoint && date != Dates.cal.startOfDay(for: date) {
            return Text(date, format: .dateTime.hour().minute())
        }
        return Text(date, format: .dateTime.year().month().day())
    }

    private func empty(searching: Bool) -> some View {
        VStack(spacing: POS.posSpace12) {
            if store.loading {
                ProgressView().controlSize(.small)
            } else if searching {
                Text(layer == .summaries ? String(localized: "没有匹配的摘要") : String(localized: "没有匹配的变化")).font(.posSection)
                Button(String(localized: "清除搜索")) { query = "" }.foregroundStyle(accent)
            } else {
                Text(layer == .summaries ? String(localized: "暂无会话摘要") :
                     bookmark.candidates ? String(localized: "暂无待复核的变化") : String(localized: "暂无已复核的变化")).font(.posSection)
                if lens.interval != nil {
                    Button(String(localized: "查看全部时间")) { owner.readingLens = MemoryLens() }.foregroundStyle(accent)
                }
            }
        }.buttonStyle(.plain).foregroundStyle(Color.muted)
    }

    private func span(_ first: Date, _ last: Date) -> String {
        MemoryLens.dateRange(from: first, through: last)
    }

    private func context(_ row: Row) -> String {
        if layer == .summaries, let session = store.sessions[row.id] {
            var details = [span(session.first, session.end), String(localized: "\(session.count.formatted()) 条输入")]
            if row.date > session.first { details.append(String(localized: "跨日续聊")) }
            return details.joined(separator: " · ")
        }
        let first = row.refs.first?.date ?? row.date
        return span(first, row.date) + " · " + (bookmark.candidates ? String(localized: "待复核") : String(localized: "已复核"))
    }

    private func reader(_ row: Row) -> some View {
        var seen = Set<String>()
        let introductions = layer == .changes
            ? Set(row.refs.indices.filter { seen.insert(row.refs[$0].sessionID).inserted })
            : Set<Int>()
        return ScrollView {
            VStack(alignment: .leading, spacing: POS.posSpace12) {
                HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                    Text(verbatim: row.subtitle).font(.posControl.weight(.medium)).foregroundStyle(accent)
                    Spacer(minLength: 0)
                    Text(verbatim: context(row)).font(.posTime).foregroundStyle(Color.muted)
                        .multilineTextAlignment(.trailing)
                }
                Text(verbatim: row.title).font(.system(size: 20, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(verbatim: row.summary).font(.posReading).lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Rule().padding(.vertical, POS.posSpace4)
                HStack {
                    Text(String(localized: "依据")).font(.posTitle)
                    Text(row.refs.count == 1 ? String(localized: "1 处") : String(localized: "\(row.refs.count.formatted()) 处")).font(.posMeta).foregroundStyle(Color.muted)
                }
                LazyVStack(alignment: .leading, spacing: POS.posSpace12) {
                    ForEach(row.refs.indices, id: \.self) { index in
                        evidence(row.refs[index], showSession: layer == .changes && introductions.contains(index))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(POS.posSpace24)
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func showSummary(_ ref: SessionReadings.Reference) {
        if layer == .changes {
            store.bookmarks[.summaries] = ReadingBookmark(selected: ref.sessionID)
        } else {
            bookmark.selection = ref.sessionID
        }
        owner.memoryTab = .summaries
        owner.readingLens.selectDay(ref.date)
    }

    private func evidence(_ ref: SessionReadings.Reference, showSession: Bool) -> some View {
        let source = HStack(spacing: POS.posSpace8) {
            Text(verbatim: ref.role == "user" ? String(localized: "\(ref.agent) · 我") : String(localized: "\(ref.agent) · 助手"))
            Text(ref.date, format: .dateTime.year().month().day().hour().minute()).monospacedDigit()
        }
        let links = HStack(spacing: POS.posSpace12) {
            if layer == .changes || !lens.isPoint || !lens.includes(ref.date) {
                Button(String(localized: "看当天摘要")) { showSummary(ref) }
            }
            Button(String(localized: "查看原件")) {
                owner.open(ref.originalID, attachment: false, citation: ref)
            }
        }.foregroundStyle(accent).fixedSize()
        return VStack(alignment: .leading, spacing: POS.posSpace8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: POS.posSpace8) { source.fixedSize(); Spacer(minLength: 0); links }
                VStack(alignment: .leading, spacing: POS.posSpace4) { source; links }
            }.font(.posMeta).foregroundStyle(Color.muted).buttonStyle(.plain)
            Text(verbatim: ref.quote).font(.posReading).lineSpacing(5)
                .foregroundStyle(POS.posTextSecond).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, POS.posSpace12)
                .overlay(alignment: .leading) { accent.opacity(0.25).frame(width: 2) }
            if showSession, let session = store.sessions[ref.sessionID] {
                DisclosureGroup {
                    Text(verbatim: session.summary).font(.posReading).lineSpacing(5)
                        .textSelection(.enabled).foregroundStyle(POS.posTextSecond)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, POS.posSpace8)
                } label: {
                    Text(verbatim: String(localized: "会话摘要 · \(session.title)")).lineLimit(2)
                }.font(.posControl).foregroundStyle(accent)
            }
        }.padding(.bottom, POS.posSpace12)
    }
}
