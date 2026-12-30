import SwiftUI

struct ProjectFocus {
    var lane: String?
    var step: String?
    var collapsed: Set<String> = []

    mutating func close() { lane = nil; step = nil }
}

@MainActor struct ProjectBoard {
    let owner: PersonModel
    let timeline: ProjectTimeline
    let series: [TimelineSeries]
    @Binding var query: String
    @Binding var focus: ProjectFocus
    let select: (MemoryEntry) -> Void
    let discover: () -> Void

    init(owner: PersonModel, snapshot: SessionReadings.Snapshot, entries: [MemoryEntry],
         preview: DateInterval?, query: Binding<String>, focus: Binding<ProjectFocus>,
         select: @escaping (MemoryEntry) -> Void, discover: @escaping () -> Void) {
        self.owner = owner
        self.select = select
        self.discover = discover
        _query = query
        _focus = focus
        let span = preview ?? owner.readingLens.interval
        timeline = ProjectTimeline(entries: entries, snapshot: snapshot, interval: span)
        // Keep the ruler's extent stable when the cursor crosses an observation.
        let saved = entries.filter { $0.category == .goal || $0.category == .project }
            .flatMap { [$0.latest] + $0.prior }.compactMap(\.savedAt)
        series = [snapshot.directory.activity, TimelineSeries(kind: .activity, times: saved.map(\.timeIntervalSince1970))]
    }

    func choose(_ lane: ProjectTimeline.Lane, _ step: ProjectTimeline.Step? = nil) {
        focus.lane = lane.id
        focus.step = step?.id
    }
}

extension ProjectTimeline.Lane {
    var tint: Color {
        switch kind {
        case .goal: Color(po: 0x705EA7)
        case .project: TimelinePlot.ink
        default: Color(po: 0x516873)
        }
    }
    var icon: String {
        switch kind {
        case .goal: "scope"
        case .project: "folder"
        default: "square.stack"
        }
    }
}

struct ProjectSwimlanes<Ruler: View>: View {
    private struct Visit: Identifiable {
        let id: String
        let step: String?
    }

    let board: ProjectBoard
    let plot: TimelinePlot
    @ViewBuilder let ruler: () -> Ruler
    @State private var hovered: String?
    @State private var crosshair: CGFloat?
    @State private var visit: Visit?

    private var model: ProjectTimeline { board.timeline }
    private var collapsed: Set<String> { board.query.isEmpty ? board.focus.collapsed : [] }

    var body: some View {
        let rows = model.rows(collapsed: collapsed, query: board.query)
        let selected = rows.first { $0.id == board.focus.lane }?.lane
        GeometryReader { space in
            let column = min(305, max(222, floor(space.size.width * 0.275)))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    tools.frame(width: column)
                    ruler().overlay(alignment: .topLeading) {
                        if let x = crosshair ?? plot.hover?.x, x >= 0, x <= plot.span {
                            let date = plot.viewport.date(plot.fraction(x))
                            let stamp = Dates.sql.string(from: date)
                            let label = plot.window.duration < 86400 * 4 ?
                                String(stamp.prefix(16)).replacingOccurrences(of: "T", with: " ") : String(stamp.prefix(10))
                            Text(verbatim: label).font(.posTime).foregroundStyle(Color.white)
                                .padding(.vertical, 4).padding(.horizontal, 8)
                                .background(TimelinePlot.ink, in: RoundedRectangle(cornerRadius: 6))
                                .fixedSize().position(x: min(plot.span - 70, max(70, x)), y: 15)
                                .allowsHitTesting(false)
                        }
                    }
                }.padding(.bottom, 6)
                Rule()
                if rows.isEmpty {
                    empty
                } else {
                    lanes(rows, column: column)
                        .overlay(alignment: .leading) {
                            if let x = crosshair ?? plot.hover?.x, x >= 0 && x < plot.span {
                                Rectangle().fill(POS.posTextSecond.opacity(0.44))
                                    .frame(width: 1).offset(x: column + x).allowsHitTesting(false)
                            }
                        }
                }
                if let selected {
                    Rule()
                    ProjectInspector(board: board, lane: selected) {
                        visit = Visit(id: selected.id, step: board.selected(in: selected)?.id)
                    }
                        .id(selected.id).frame(height: min(150, max(110, space.size.height * 0.29)))
                }
            }
        }
        .sheet(item: $visit) { route in
            if let lane = model.lanes[route.id] {
                ProjectDossier(board: board, lane: lane, highlight: route.step) { visit = nil }
            } else {
                VStack(spacing: 16) {
                    Text(String(localized: "当前没有可查看的记录"))
                    Button(String(localized: "关闭")) { visit = nil }
                }.padding(32)
            }
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            MemorySearchField(title: String(localized: "查找项目或目标"), query: board.$query, findFocus: board.owner.memoryFindFocus)
            HStack(spacing: 12) {
                Label(String(localized: "目标"), systemImage: "scope").foregroundStyle(Color(po: 0x705EA7))
                Label(String(localized: "项目"), systemImage: "folder").foregroundStyle(TimelinePlot.ink)
                Spacer(minLength: 0)
                let groups = Set(model.lanes.values.filter { !$0.children.isEmpty }.map(\.id))
                if !groups.isEmpty && board.query.isEmpty {
                    let folded = groups.isSubset(of: collapsed)
                    Button(folded ? String(localized: "全部展开") : String(localized: "全部折叠")) {
                        board.focus.collapsed = folded ? [] : groups
                    }.buttonStyle(.plain).foregroundStyle(POS.posTextSecond)
                }
            }.font(.posMeta)
        }.padding(.trailing, 16)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            if board.owner.sessionReadingStore.loading {
                ProgressView().controlSize(.small)
            } else if !board.query.isEmpty {
                Text(String(localized: "没有匹配的项目或目标"))
                Button(String(localized: "清除搜索")) { board.query = "" }
            } else if board.owner.readingLens.interval != nil {
                Text(String(localized: "截至这一天还没有记录"))
                Button(String(localized: "回到最新"), action: board.owner.showCurrentMemory)
            } else {
                Text(String(localized: "还没有项目或目标")).font(.posTitle)
                Button(String(localized: "从原件发现目标"), action: board.discover)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lanes(_ rows: [ProjectTimeline.Row], column: CGFloat) -> some View {
        let grid = plot.ticks().map { CGFloat(plot.x($0.0)) }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        lane(row, column: column, grid: grid).id(row.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: board.focus.lane, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .onMoveCommand { key in
                guard let i = rows.firstIndex(where: { $0.id == board.focus.lane }) else { return }
                if key == .down || key == .up {
                    let next = i + (key == .down ? 1 : -1)
                    if rows.indices.contains(next) { board.choose(rows[next].lane) }
                } else if key == .left || key == .right {
                    board.step(in: rows[i].lane, by: key == .left ? -1 : 1)
                }
            }
        }
    }

    private func lane(_ row: ProjectTimeline.Row, column: CGFloat, grid: [CGFloat]) -> some View {
        let lane = row.lane
        let active = lane.id == board.focus.lane
        let folded = collapsed.contains(lane.id)
        let level = min(4, row.depth)
        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                if row.expandable && board.query.isEmpty {
                    Button {
                        if folded { board.focus.collapsed.remove(lane.id) }
                        else { board.focus.collapsed.insert(lane.id) }
                    } label: {
                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.muted)
                            .frame(width: 18, height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(folded ? String(localized: "展开\(lane.title)") : String(localized: "折叠\(lane.title)"))
                } else if level > 0 {
                    Image(systemName: lane.supports ? "arrow.turn.up.left" : "arrow.turn.down.right")
                        .font(.system(size: 10)).foregroundStyle(Color.muted)
                        .frame(width: 18)
                        .help(lane.supports ? String(localized: "服务于上方目标") : String(localized: "下一级"))
                } else { Color.clear.frame(width: 18) }
                Button {
                    visit = Visit(id: lane.id, step: lane.matchingStep(board.query)?.id)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: lane.icon).foregroundStyle(lane.tint).frame(width: 16)
                        let grouped = lane.parents.first.flatMap { model.lanes[$0] }?.isTopic == true
                        let label = grouped ? (lane.kind == .goal ? String(localized: "目标线索") : String(localized: "项目线索")) : lane.title
                        Text(verbatim: label).font(.system(size: 13.5, weight: row.expandable ? .semibold : .medium))
                            .lineLimit(1).foregroundStyle(active ? lane.tint : POS.posTextMain)
                        Spacer(minLength: 0)
                        if lane.supports { Text(String(localized: "支持")).font(.posMeta).foregroundStyle(Color.muted) }
                        else if lane.isClue && !grouped { Text(String(localized: "线索")).font(.posMeta).foregroundStyle(Color.muted) }
                        else if lane.isTopic { Text(String(localized: "同主题")).font(.posMeta).foregroundStyle(Color.muted) }
                    }.frame(maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).help(([String(localized: "查看来龙去脉"), lane.title] + lane.relations).joined(separator: " · "))
            }
            .padding(.leading, CGFloat(level) * 17)
            .padding(.trailing, 13).frame(width: column)
            .overlay(alignment: .leading) {
                if level > 0 {
                    Rectangle().fill(POS.posLineStrong).frame(width: 1).padding(.leading, CGFloat(level - 1) * 17 + 9)
                }
            }
            ProjectStrip(lane: lane, plot: plot, grid: grid, selected: active ? board.selected(in: lane)?.id : nil,
                         choose: { board.choose(lane, $0) },
                         moveCursor: { date in
                             var lens = board.owner.readingLens
                             lens.frame(plot.window, focus: date)
                             lens.selectDay(date)
                             board.owner.readingLens = lens
                         })
        }
        .frame(height: lane.isTopic && !folded ? 37 : 46)
        .background(active ? lane.tint.opacity(0.083) : hovered == lane.id ? Color.black.opacity(0.027) :
                        row.expandable ? lane.tint.opacity(0.032) : Color.clear)
        .overlay(alignment: .bottom) { Rule().opacity(0.65) }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                if hovered != lane.id { hovered = lane.id }
                let x = point.x - column
                let pixel = x >= 0 ? (x / 3).rounded() * 3 : nil
                if pixel != crosshair { crosshair = pixel }
            case .ended:
                if hovered == lane.id { hovered = nil; crosshair = nil }
            }
        }
    }
}
