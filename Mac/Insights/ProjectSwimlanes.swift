import SwiftUI

struct ProjectFocus {
    var lane: String?
    var step: String?
    var collapsed: Set<String> = []
    var expanded: Set<String> = []
    var showMore = false
    var showIsolated = false
    var decisions: [ProjectResolution.Decision]?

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
    private let snapshotID: UUID
    private let ownerRevision: Int

    init(owner: PersonModel, snapshot: SessionReadings.Snapshot, entries: [MemoryEntry],
         preview: DateInterval?, query: Binding<String>, focus: Binding<ProjectFocus>,
         select: @escaping (MemoryEntry) -> Void, discover: @escaping () -> Void) {
        self.owner = owner
        snapshotID = snapshot.id
        ownerRevision = owner.revision
        self.select = select
        self.discover = discover
        _query = query
        _focus = focus
        let span = preview ?? owner.readingLens.interval
        timeline = ProjectTimeline(entries: entries, snapshot: snapshot, interval: span,
                                   decisions: focus.wrappedValue.decisions ?? [])
        // Keep the ruler's extent stable when the cursor crosses an observation.
        let saved = entries.filter { $0.category == .goal || $0.category == .project }
            .flatMap { [$0.latest] + $0.prior }.compactMap(\.savedAt)
        let links = snapshot.relations.map { $0.date.timeIntervalSince1970 }
        series = [snapshot.directory.activity, TimelineSeries(kind: .activity, times: saved.map(\.timeIntervalSince1970) + links)]
    }

    func choose(_ lane: ProjectTimeline.Lane, _ step: ProjectTimeline.Step? = nil) {
        focus.lane = lane.id
        focus.step = step?.id
    }

    var current: Bool {
        owner.canPresent && owner.revision == ownerRevision && owner.sessionReadingStore.snapshot.id == snapshotID
    }

    func save(_ action: ProjectResolution.Action, review: ProjectResolution.Review, in lane: String) throws {
        guard current, timeline.cutoff == nil, owner.readingLens.interval == nil,
              let journal = focus.decisions, journal.filter({ $0.pair == review.id }) == review.history,
              let live = timeline.reviews[lane]?.first(where: { $0.id == review.id && $0.history == review.history })
        else { throw LocalFailure("依据已变化，请回到最新记录重新核对。") }
        let updated = try ProjectResolution.journal(appending: live.decision(action), expected: journal)
        focus.decisions = updated
        focus.close()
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
    @State private var journalError: String?

    private var model: ProjectTimeline { board.timeline }
    private var searching: Bool { !board.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var collapsed: Set<String> {
        searching ? [] : model.automaticGroups.subtracting(board.focus.expanded).union(board.focus.collapsed)
    }

    var body: some View {
        let folded = collapsed
        let primary = model.rows(collapsed: folded, query: board.query, roots: searching ? nil : model.featured)
        let more = board.focus.showMore && !searching ? model.rows(collapsed: folded, query: "", roots: model.more) : []
        let isolated = board.focus.showIsolated && !searching ? model.rows(collapsed: folded, query: "", roots: model.isolated) : []
        let selected = (primary + more + isolated).first { $0.id == board.focus.lane }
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
                if primary.isEmpty {
                    empty
                } else {
                    lanes(primary, more: more, isolated: isolated, folded: folded, column: column)
                        .overlay(alignment: .leading) {
                            if let x = crosshair ?? plot.hover?.x, x >= 0 && x < plot.span {
                                Rectangle().fill(POS.posTextSecond.opacity(0.44))
                                    .frame(width: 1).offset(x: column + x).allowsHitTesting(false)
                            }
                        }
                }
                if let selected {
                    Rule()
                    ProjectInspector(board: board, lane: selected.lane, origins: selected.origins) {
                        let step = board.selected(in: selected.lane)?.id
                        let target = step.flatMap { selected.origins[$0] } ?? selected.id
                        visit = Visit(id: target, step: step)
                    }
                        .id(selected.id).frame(height: min(150, max(110, space.size.height * 0.29)))
                }
            }
        }
        .sheet(item: $visit) { route in
            if board.current, let lane = model.lanes[route.id] {
                ProjectDossier(board: board, lane: lane, highlight: route.step) { visit = nil }
            } else {
                VStack(spacing: 16) {
                    Text("当前没有可查看的记录")
                    Button("关闭") { visit = nil }
                }.padding(32)
            }
        }
        .onAppear {
            guard board.owner.canPresent else { return }
            do { board.focus.decisions = try ProjectResolution.journal() }
            catch {
                board.focus.decisions = nil
                journalError = error.localizedDescription
            }
        }
        .alert("无法读取项目核对记录", isPresented: Binding(get: { journalError != nil },
            set: { if !$0 { journalError = nil } })) {
            Button("好") { journalError = nil }
        } message: { Text(journalError ?? "") }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            MemorySearchField(title: "查找项目或目标", query: board.$query, findFocus: board.owner.memoryFindFocus)
            HStack(spacing: 12) {
                Label("目标", systemImage: "scope").foregroundStyle(Color(po: 0x705EA7))
                Label("项目", systemImage: "folder").foregroundStyle(TimelinePlot.ink)
                Spacer(minLength: 0)
                let groups = Set(model.lanes.values.filter { !$0.children.isEmpty }.map(\.id))
                if (!groups.isEmpty || !model.more.isEmpty || !model.isolated.isEmpty) && !searching {
                    let overview = !board.focus.showMore && !board.focus.showIsolated && groups.isSubset(of: collapsed)
                    Button(overview ? "全部展开" : "全部折叠") {
                        board.focus.collapsed = overview ? [] : groups
                        board.focus.expanded = overview ? groups : []
                        board.focus.showMore = overview
                        board.focus.showIsolated = overview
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
                Text("没有匹配的项目或目标")
                Button("清除搜索") { board.query = "" }
            } else if board.owner.readingLens.interval != nil {
                Text("截至这一天还没有记录")
                Button("回到最新", action: board.owner.showCurrentMemory)
            } else {
                Text("还没有项目或目标").font(.posTitle)
                Button("从原件发现目标", action: board.discover)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lanes(_ primary: [ProjectTimeline.Row], more: [ProjectTimeline.Row],
                       isolated: [ProjectTimeline.Row], folded: Set<String>, column: CGFloat) -> some View {
        let grid = plot.ticks().map { CGFloat(plot.x($0.0)) }
        let rows = primary + more + isolated
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(primary) { row in
                        lane(row, column: column, grid: grid, folded: folded.contains(row.id)).id(row.id)
                    }
                    if !searching && !model.more.isEmpty {
                        disclosure("更多主线", count: model.more.count, open: board.$focus.showMore)
                        ForEach(more) { row in
                            lane(row, column: column, grid: grid, folded: folded.contains(row.id)).id(row.id)
                        }
                    }
                    if !searching && !model.isolated.isEmpty {
                        disclosure("单日线索", count: model.isolated.count, open: board.$focus.showIsolated)
                        ForEach(isolated) { row in
                            lane(row, column: column, grid: grid, folded: folded.contains(row.id)).id(row.id)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: board.focus.lane, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .onChange(of: board.query) { _, _ in
                if let first = primary.first { proxy.scrollTo(first.id, anchor: .top) }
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

    private func disclosure(_ title: String, count: Int, open: Binding<Bool>) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold)).frame(width: 18)
                Text(title).font(.posControl.weight(.medium))
                Text("\(count)").font(.posMeta).monospacedDigit()
                Spacer()
            }.frame(height: 39).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(POS.posTextSecond)
            .overlay(alignment: .bottom) { Rule() }
    }

    private func subtitle(_ lane: ProjectTimeline.Lane) -> String? {
        if searching, let name = lane.aliases.first(where: { $0.localizedStandardContains(board.query) }) {
            return "别名  " + name
        }
        if let goal = lane.goalTitle, !lane.links.isEmpty { return goal }
        if lane.kind == .project {
            if let review = model.reviews[lane.id]?.first {
                if review.active?.action == .confirm { return "已确认同一项目" }
                if review.active == nil { return review.object == nil ? "同名记录" : "可核对项目" }
            }
            let goals = lane.parents.compactMap { model.lanes[$0] }.filter { $0.kind == .goal }
            if let target = goals.first, !lane.supports || goals.count > 1 {
                return "支持  " + target.title + (goals.count > 1 ? " 等 \(goals.count) 个目标" : "")
            }
        }
        return nil
    }

    private func lane(_ row: ProjectTimeline.Row, column: CGFloat, grid: [CGFloat], folded: Bool) -> some View {
        let lane = row.lane
        let active = lane.id == board.focus.lane
        let level = min(4, row.depth)
        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                if row.expandable && !searching {
                    Button {
                        if folded {
                            board.focus.collapsed.remove(lane.id)
                            board.focus.expanded.insert(lane.id)
                        } else {
                            board.focus.expanded.remove(lane.id)
                            board.focus.collapsed.insert(lane.id)
                        }
                    } label: {
                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.muted)
                            .frame(width: 18, height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(folded ? "展开" + lane.title : "折叠" + lane.title)
                } else if level > 0 {
                    Image(systemName: lane.supports ? "arrow.turn.up.left" : "arrow.turn.down.right")
                        .font(.system(size: 10)).foregroundStyle(Color.muted)
                        .frame(width: 18)
                        .help(lane.supports ? "服务于上方目标" : "下一级")
                } else { Color.clear.frame(width: 18) }
                Button {
                    visit = Visit(id: lane.id, step: lane.matchingStep(board.query)?.id)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: lane.icon).foregroundStyle(lane.tint).frame(width: 16)
                        let grouped = lane.parents.first.flatMap { model.lanes[$0] }?.isTopic == true
                        let label = grouped ? (lane.kind == .goal ? "目标线索" : "项目线索") : lane.title
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: label).font(.system(size: 13.5, weight: row.expandable ? .semibold : .medium))
                                .lineLimit(1).foregroundStyle(active ? lane.tint : POS.posTextMain)
                            if let caption = subtitle(lane) {
                                Text(verbatim: caption).font(.posMeta).foregroundStyle(POS.posTextSecond).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if folded && !lane.isTopic {
                            ViewThatFits(in: .horizontal) {
                                Text("\(lane.descendants + 1) 项 · \(lane.levels) 层").fixedSize()
                                Text("\(lane.levels) 层").fixedSize()
                            }.font(.posMeta).foregroundStyle(Color.muted)
                        } else if lane.supports && lane.parents.count == 1 {
                            Text("支持").font(.posMeta).foregroundStyle(Color.muted)
                        } else if lane.isTopic {
                            Text("同主题").font(.posMeta).foregroundStyle(Color.muted)
                        }
                    }.frame(maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).help((["查看来龙去脉", lane.title] + lane.relations.prefix(3)).joined(separator: " · "))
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
