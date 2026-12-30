import SwiftUI

/// A generation belongs to an unlocked, local workspace. The chart retains only
/// timestamps. Reading a day requires a fresh check of the source account.
@MainActor final class TimelineContextStore: ObservableObject {
    @Published private(set) var series = [TimelineSeries]()
    @Published private(set) var revision = ""
    private var generation = 0

    func clear() {
        generation += 1
        revision = ""
        series = []
    }

    private func invalidate() {
        // Keep the plot height stable during a sync, but withdraw every count and detail.
        if !revision.isEmpty {
            revision = ""
            series = series.map { TimelineSeries(kind: $0.kind, times: []) }
        }
    }

    private nonisolated static func stamp() async -> String {
        await Task.detached(priority: .utility) { TimelineConnectors.revision() }.value
    }

    func observe(_ owner: PersonModel) async {
        clear()
        let token = generation, initial = owner.revision
        func allowed() -> Bool {
            !Task.isCancelled && token == generation && initial == owner.revision && owner.canPresent &&
                (owner.page == .timeline || owner.page == .memory) &&
                !(owner.localAccess.personalHost.remoteView && owner.localAccess.personalHost.browsing)
        }
        var expiration = Date.distantPast
        while allowed() {
            let before = await Self.stamp()
            guard allowed() else { return }
            if before != revision || Date() >= expiration {
                if before != revision { invalidate() }
                do {
                    let points = try await TimelineConnectors.points()
                    let result = await Task.detached(priority: .utility) {
                        let bySource = Dictionary(grouping: points, by: \.source)
                        return TimelineConnectors.labels.compactMap { source -> TimelineSeries? in
                            guard let data = bySource[source], !data.isEmpty else { return nil }
                            return TimelineSeries(kind: .connector(source), samples: data.map { ($0.at, $0.count) })
                        }
                    }.value
                    let after = await Self.stamp()
                    guard allowed() else { return }
                    if before == after {
                        series = result
                        revision = after
                        expiration = Date().addingTimeInterval(60)
                    } else { invalidate() }
                } catch {
                    guard allowed() else { return }
                    invalidate()
                }
            }
            do { try await Task.sleep(for: .seconds(revision.isEmpty ? 2 : 10)) } catch { return }
        }
    }
}

struct TimelineContextFeed: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var context: TimelineContextStore

    var body: some View {
        let date = owner.selected
        let span = Dates.cal.dateInterval(of: .day, for: date)
        let sources = owner.category == .all && !owner.liveOnly ? context.series : []
        let active = sources.first { $0.kind == .connector(owner.timelineSource ?? "") }
        HStack(alignment: .top, spacing: POS.posSpace20) {
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                if !sources.isEmpty, let span {
                    HStack(spacing: POS.posSpace4) {
                        Text(date, format: .dateTime.month().day())
                            .font(.posTime).foregroundStyle(Color.muted)
                        choice(nil, title: String(localized: "本机"), count: owner.timeline.index.dayCounts[Dates.day(date), default: 0],
                               selected: active == nil)
                        ForEach(sources.indices, id: \.self) { i in
                            let row = sources[i]
                            choice(row.kind.title, title: row.kind.displayTitle, count: row.count(in: span),
                                   selected: active?.kind == row.kind)
                        }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, POS.posSpace4)
                }
                if owner.timelineSource != nil && context.revision.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let active {
                    ConnectorDay(owner: owner, source: active.kind.title, date: date, revision: context.revision)
                        .id(active.kind.title + Dates.day(date) + context.revision)
                } else {
                    TimelineFeed(m: owner)
                }
            }.frame(maxWidth: .infinity)
            TimelineDirectory(m: owner, date: date, records: owner.timelineRecords,
                              counts: owner.timeline.index.dayCounts, source: active, revision: context.revision)
                .equatable()
        }
        .onChange(of: context.revision) {
            if !context.revision.isEmpty && owner.timelineSource != nil && active == nil {
                owner.timelineSource = nil
            }
        }
    }

    private func choice(_ source: String?, title: String, count: Int, selected: Bool) -> some View {
        Button {
            guard !selected else { return }
            owner.stopFollowing()
            owner.timelineSource = source
            if source == nil { owner.choose(owner.selected, expand: owner.expandedDay == Dates.day(owner.selected)) }
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.posControl.weight(selected ? .semibold : .regular))
                Text(count.formatted()).font(.posTime).foregroundStyle(selected ? Color.iris : Color.muted)
            }.padding(.horizontal, 10).frame(height: 26)
                .foregroundStyle(selected ? Color.iris : POS.posTextSecond)
                .background(selected ? POS.posSurfacePaper : .clear, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

/// A single lazy scroll target per header or entry avoids building a whole busy hour at once.
private struct ConnectorRows: Sendable {
    struct Row: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let hour: Int
            var entry: String?
        }
        let id: ID
        let entry: TimelineConnectors.Entry?
    }

    var rows = [Row]()
    var counts = [Int: Int]()

    static func read(on date: Date, source: String) async throws -> (Self, String) {
        let entries = try await TimelineConnectors.entries(on: date, source: source)
        let cal = MemoryLens.calendar
        var result = Self()
        result.rows.reserveCapacity(entries.count + 24)
        // The checked projection already orders entries newest first.
        for entry in entries {
            try Task.checkCancellation()
            let hour = cal.component(.hour, from: entry.date)
            if result.counts[hour] == nil {
                result.rows.append(Row(id: .init(hour: hour), entry: nil))
            }
            result.counts[hour, default: 0] += 1
            result.rows.append(Row(id: .init(hour: hour, entry: entry.id), entry: entry))
        }
        try Task.checkCancellation()
        return (result, TimelineConnectors.revision())
    }
}

/// Retrieve just the selected source and civil day. Never fall back to the HTML snapshot.
private struct ConnectorDay: View {
    @ObservedObject var owner: PersonModel
    let source: String
    let date: Date
    let revision: String
    @State private var content = ConnectorRows()
    @State private var visible: ConnectorRows.Row.ID?
    @State private var loading = true
    @State private var failed = false
    @State private var expanded = Set<String>()
    @State private var retry = 0

    var body: some View {
        Group {
            if loading { ProgressView().controlSize(.small) }
            else if failed {
                VStack {
                    Text(String(localized: "资料已更新或连接已变化"))
                    Button(String(localized: "重新读取")) { retry += 1 }
                }
            } else if content.rows.isEmpty {
                Text(String(localized: "当天没有可查看的\(DesktopLabels.source(source))资料")).foregroundStyle(Color.muted)
            } else {
                ScrollViewReader { reader in
                    reading.onChange(of: owner.dateJump, initial: true) {
                        let target = owner.jumpHour.flatMap { content.counts[$0] == nil ? nil : $0 }
                        if let hour = target ?? content.rows.first?.id.hour { jump(hour, in: reader) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: retry) {
            loading = true
            content = ConnectorRows()
            expanded.removeAll()
            guard owner.canPresent, !revision.isEmpty, owner.timelineContext.revision == revision else { return }
            failed = false
            defer { loading = false }
            do {
                let (result, stamp) = try await ConnectorRows.read(on: date, source: source)
                guard !Task.isCancelled, owner.canPresent, owner.timelineContext.revision == revision else { return }
                guard stamp == revision else { failed = true; return }
                content = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func jump(_ hour: Int, in reader: ScrollViewProxy) {
        visible = nil
        reader.scrollTo(ConnectorRows.Row.ID(hour: hour), anchor: .top)
    }

    private var reading: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(content.rows) { row in
                    VStack(spacing: 0) {
                        if let entry = row.entry { message(entry) }
                        else { header(row.id.hour) }
                    }
                }
            }.scrollTargetLayout().padding(.bottom, POS.posSpace8)
        }
        .scrollIndicators(.never)
        .scrollPosition(id: $visible, anchor: .top)
        .posCanvas()
    }

    private func header(_ hour: Int) -> some View {
        HStack {
            Text(String(format: "%02d:00", hour)).font(.posReading.monospacedDigit().weight(.medium))
            Spacer()
            Text(String(localized: "\(content.counts[hour, default: 0].formatted()) 条")).font(.posTime).foregroundStyle(Color.muted)
        }
        .padding(.horizontal, POS.posSpace16).frame(height: POS.posSpace40)
        .background(POS.posSurfaceSubtle).accessibilityAddTraits(.isHeader)
    }

    private func message(_ entry: TimelineConnectors.Entry) -> some View {
        let open = expanded.contains(entry.id)
        let preview = entry.body.prefix(180)
        let truncated = preview.endIndex != entry.body.endIndex
        let long = truncated || preview.filter { $0 == "\n" }.count >= 6
        return VStack(alignment: .leading, spacing: POS.posSpace4) {
            HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
                Text(verbatim: entry.title).font(.posControl.weight(.medium))
                    .lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 0)
                Text(entry.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                    .font(.posTime).fixedSize()
            }.foregroundStyle(Color.muted)
            Text(verbatim: truncated && !open ? String(preview) + "…" : entry.body)
                .font(.posReading).lineSpacing(4).foregroundStyle(Color.ink).textSelection(.enabled)
                .lineLimit(long && !open ? 6 : nil).fixedSize(horizontal: false, vertical: true)
            if long {
                Button(open ? String(localized: "收起") : String(localized: "展开全文")) {
                    if open { expanded.remove(entry.id) } else { expanded.insert(entry.id) }
                }.buttonStyle(.plain).foregroundStyle(Color.iris).font(.posControl)
            }
        }.padding(.vertical, POS.posSpace12).overlay(alignment: .bottom) { Rule() }
            .padding(.horizontal, POS.posSpace16)
    }
}
