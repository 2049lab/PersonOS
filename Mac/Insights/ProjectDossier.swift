import Foundation
import SwiftUI

/// A read-only summary of one authorized lane. No title matching, extra retrieval
/// or generated interpretation is needed to open it.
struct ProjectBrief {
    struct Field: Identifiable {
        let title, text: String
        let stepID: String?
        let date: Date?
        var id: String { title + "/" + (stepID ?? "") }
    }

    let fields: [Field]
    let plansToCheck: [Field]
    let reviewNote: String?
    let related: [PersonalContext.Neighbor]
    let question: String
    let cutoff: String?
    let sourceCount: Int

    init(lane: ProjectTimeline.Lane, timeline: ProjectTimeline) {
        var fields = [Field]()
        var shown = [String: Set<String>]()
        var plans = [Field]()
        var note: String?
        func add(_ label: String, _ value: String?, from step: ProjectTimeline.Step? = nil) {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text != lane.title,
                  shown[step?.id ?? "", default: []].insert(text).inserted else { return }
            fields.append(Field(title: label, text: text, stepID: step?.id, date: step?.date))
        }
        // A shared subject is a navigation aid. A goal cannot supersede project progress.
        let shared = lane.isTopic && lane.hasPath
        let history = lane.steps.filter { !$0.isLink && (!shared || $0.change?.kind == "project") }
        let first = history.first
        let last = history.last
        if let entry = lane.entry {
            let fact = entry.latest
            // The meaning of context and focus depends on the original editor.
            if entry.category == .goal {
                add("想做到什么", fact.focus)
                add("已有行动", fact.context)
            } else {
                add("决策背景", fact.context)
                add(timeline.cutoff == nil ? "当前进展" : "阶段进展", fact.focus)
            }
            if fact.context.isEmpty && first?.id != last?.id { add("最早记录", first?.fact?.summary) }
            if fact.focus.isEmpty || fields.isEmpty { add("最近记录", fact.summary) }
            add("已完成的行动", fact.completedStep)
            add(entry.category.pending, fact.pending)
            let graph = PersonalContext(timeline.lanes.values.compactMap(\.entry))
            related = graph.neighbors(of: entry.id).filter {
                $0.entry.id != entry.id && ($0.incoming ?
                    PersonalContext.accepts($0.kind, from: $0.entry.category, to: entry.category) :
                    PersonalContext.accepts($0.kind, from: entry.category, to: $0.entry.category))
            }.sorted { ($0.incoming ? 1 : 0, $0.entry.latest.name) < ($1.incoming ? 1 : 0, $1.entry.latest.name) }
        } else if lane.hasPath, let last {
            // Use only the already truncated history. Each claim has one source step.
            if let origin = history.first(where: { $0.change?.path?.background.isEmpty == false }) {
                add(shared ? "项目背景" : "背景", origin.change?.path?.background, from: origin)
            } else if let cause = history.first(where: { $0.change?.path?.stage == "起因" }) {
                add("起因", cause.detail, from: cause)
            }
            if shared, let goal = lane.steps.last(where: { $0.change?.kind == "goal" }) {
                add("同主题目标", goal.change?.title, from: goal)
            } else if let goal = history.first(where: { $0.change?.path?.stage == "目标" }) {
                add("最初目标", goal.change?.title, from: goal)
            }
            let calendar = MemoryLens.calendar
            let records = history.reversed().compactMap { step -> (step: ProjectTimeline.Step, day: Date)? in
                guard let date = step.date, step.change?.path != nil else { return nil }
                return (step, calendar.startOfDay(for: date))
            }
            let reviewDay = Self.reviewDay(records)
            if let reviewDay {
                note = Dates.day(reviewDay) + " 有多条不同记录，请核对各自涉及的事项。"
            } else if records.contains(where: { ["暂停", "完成"].contains($0.step.label) }) {
                note = "暂停或完成仅指记录中提到的事项。"
            }
            // Equal timestamps come from one or more passages. The ID tie-breaker
            // used for navigation cannot tell us which statement superseded another.
            var latestByStage = [String: Date]()
            for (step, day) in records {
                guard let path = step.change?.path else { continue }
                let stage = path.stage
                let latest = step.date == last.date
                if latestByStage[stage] == nil { latestByStage[stage] = step.date }
                let milestone = ["决定", "调整", "进展", "暂停", "完成", "约束"].contains(stage)
                let hasDetail = stage != "待办" || !path.next.isEmpty
                if (latest && hasDetail) || (milestone && (day == reviewDay || latestByStage[stage] == step.date)) {
                    add(stage + "记录", step.detail, from: step)
                }
                let plan = path.next.isEmpty && stage == "待办" ? step.detail : path.next
                guard !plan.isEmpty else { continue }
                if latest && day != reviewDay && stage != "暂停" && stage != "完成" {
                    add("当时待办", plan, from: step)
                } else {
                    plans.append(Field(title: stage, text: plan, stepID: step.id, date: step.date))
                }
            }
            if last.change?.path == nil { add("最近记录", last.detail, from: last) }
            related = []
        } else {
            if first?.id != last?.id { add("最早线索", first?.change?.title, from: first) }
            add("最近线索", last?.change?.title, from: last)
            add("相关背景", last?.change?.summary, from: last)
            if last == nil, let relation = lane.steps.last(where: { $0.isLink }) {
                add("关系依据", relation.detail, from: relation)
            }
            related = []
        }
        self.fields = fields
        plansToCheck = plans
        reviewNote = note
        let ids = lane.steps.flatMap { step in
            step.fact?.links.map(\.id) ?? step.change?.refs.map(\.originalID) ?? []
        }
        sourceCount = Set(ids).count
        cutoff = timeline.cutoff.map { Dates.day($0.addingTimeInterval(-0.001)) }
        let limit = cutoff.map { "只使用截至 \($0) 当天的材料。" } ?? ""
        let subject = lane.entry == nil ? "线索" : (lane.kind?.name ?? "事项")
        question = """
        请检索我已授权的 PersonOS 原件，梳理\(subject)「\(lane.title)」的来龙去脉。\(limit)
        先说明起因和目标，按时间梳理重要决定、理由和变化，最后列出进展、未决问题和下一步。
        每项判断请注明日期和出处，区分我的原话、他人建议和推测。同名事项要分开，证据不足或相互矛盾时请标明。
        """
    }

    /// Incompatible stages can describe different tasks. Show the evidence
    /// together without deciding whether the project itself changed state.
    private static func reviewDay(_ records: [(ProjectTimeline.Step, Date)]) -> Date? {
        var stages = Set<String>()
        var current: Date?
        for (step, day) in records {
            if current != day { current = day; stages.removeAll(keepingCapacity: true) }
            let stage = step.label
            if !stages.insert(stage).inserted && (stage == "决定" || stage == "调整") { return day }
            if stages.contains("决定") && stages.contains("调整") { return day }
            if stages.contains("暂停") && stages.contains("完成") { return day }
            if !stages.isDisjoint(with: ["暂停", "完成"]) &&
                !stages.isDisjoint(with: ["决定", "调整", "进展", "待办"]) { return day }
        }
        return nil
    }
}

/// A separate reading surface keeps the scroll position and time selection
/// of the chart intact. Only an explicit button can open a source or copy text.
struct ProjectDossier: View {
    let board: ProjectBoard
    let lane: ProjectTimeline.Lane
    let highlight: String?
    let close: () -> Void
    @State private var path = [String]()

    var body: some View {
        let current = path.last.flatMap { board.timeline.lanes[$0] } ?? lane
        ProjectPage(board: board, lane: current, highlight: path.isEmpty ? highlight : nil,
                    close: close, hasParent: !path.isEmpty, back: { _ = path.popLast() }) { id in
            if id == lane.id {
                path.removeAll()
            } else if let index = path.firstIndex(of: id) {
                path.removeSubrange((index + 1)...)
            } else {
                path.append(id)
            }
        }.id(current.id)
    }
}

private struct ProjectPage: View {
    let board: ProjectBoard
    let lane: ProjectTimeline.Lane
    let highlight: String?
    let close: () -> Void
    let hasParent: Bool
    let back: () -> Void
    let follow: (String) -> Void
    @State private var preview = false
    @State private var copied = false
    @State private var focusedStep: String?
    @State private var comparing = false

    var body: some View {
        let brief = ProjectBrief(lane: lane, timeline: board.timeline)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if hasParent {
                    POSIconButton(symbol: "chevron.left", label: "返回上一条记录", run: back)
                }
                Image(systemName: lane.icon).font(.posPage).foregroundStyle(lane.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: lane.title).font(.posPage).lineLimit(2).textSelection(.enabled)
                    HStack(spacing: 9) {
                        Text(lane.entry == nil ? (lane.isTopic ? "同主题线索" : (lane.kind?.name ?? "") + "线索") :
                                lane.kind?.name ?? "").foregroundStyle(lane.tint)
                        if !lane.hasPath && lane.steps.contains(where: { $0.change?.id.hasPrefix("ai-") == true }) {
                            Text("相关决定 · 待核对")
                        } else if lane.hasPath || !lane.links.isEmpty { Text("自动整理 · 待核对") }
                        if let fact = lane.entry?.latest {
                            Text(verbatim: fact.state)
                            if let horizon = fact.horizon { Text(verbatim: horizon.title) }
                        }
                        if let cutoff = brief.cutoff { Text("截至 \(cutoff)") }
                    }.font(.posControl).foregroundStyle(POS.posTextSecond)
                }
                Spacer()
                if board.timeline.reviews[lane.id]?.isEmpty == false {
                    Button("核对项目") { comparing = true }
                        .buttonStyle(.plain).foregroundStyle(lane.tint)
                        .popover(isPresented: $comparing, arrowEdge: .bottom) {
                            ProjectComparison(board: board, lane: lane.id, store: board.owner.sessionReadingStore) {
                                comparing = false
                                close()
                            }
                        }
                }
                if let entry = lane.entry {
                    Button("完整记录") { close(); board.select(entry) }
                        .buttonStyle(.plain).foregroundStyle(lane.tint)
                }
                POSIconButton(symbol: "xmark", label: "关闭来龙去脉", run: close)
            }.padding(.horizontal, 24).padding(.vertical, 18)
            Rule()
            ScrollViewReader { proxy in
                HStack(spacing: 0) {
                    ScrollView {
                        overview(brief) { id in
                            focusedStep = id
                            proxy.scrollTo(id, anchor: .center)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(23)
                    }.frame(width: 296).background(lane.tint.opacity(0.043))
                    Divider()
                    history(brief)
                }.onAppear {
                    if let highlight { proxy.scrollTo(highlight, anchor: .center) }
                }
            }
            Rule()
            HStack(spacing: 18) {
                Button {
                    close()
                    board.owner.revealSearch(lane.title, category: .all)
                } label: {
                    Label("搜索本机原件", systemImage: "magnifyingglass")
                }.help("用当前名称搜索全部时间的原件")
                if brief.cutoff != nil {
                    Text("全部时间").font(.posMeta).foregroundStyle(Color.muted)
                }
                Spacer()
                Button {
                    copied = false
                    preview = true
                } label: {
                    Label(copied ? "已复制查证问题" : "复制查证问题…", systemImage: copied ? "checkmark" : "doc.on.doc")
                }.popover(isPresented: $preview, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("交给 Agent 继续查证").font(.posTitle)
                        Text(verbatim: brief.question).font(.posBody).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        HStack {
                            Text("只复制以上文字，不发送原件。").font(.posMeta).foregroundStyle(Color.muted)
                            Spacer()
                            Button("复制") {
                                let pasteboard = NSPasteboard.general
                                pasteboard.clearContents()
                                copied = pasteboard.setString(brief.question, forType: .string)
                                preview = false
                            }.buttonStyle(POSChoice(primary: true))
                        }
                    }.padding(18).frame(width: 410)
                }
            }.buttonStyle(.plain).foregroundStyle(lane.tint).font(.posControl)
                .padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(minWidth: 760, idealWidth: 872, maxWidth: 1120, minHeight: 410, idealHeight: 570, maxHeight: 860)
        .background(Color.white).foregroundStyle(POS.posTextMain)
        .onExitCommand { close() }
    }

    private func overview(_ brief: ProjectBrief, reveal: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 19) {
            Text(lane.entry == nil ? "线索概览" : (lane.kind?.name ?? "") + "概览").font(.posSection)
            if let note = brief.reviewNote {
                Text(verbatim: note).font(.posControl).foregroundStyle(POS.posTextSecond)
            }
            ForEach(brief.fields) { field($0, reveal: reveal) }
            if !brief.plansToCheck.isEmpty {
                Rule()
                VStack(alignment: .leading, spacing: 5) {
                    Text("当时的安排").font(.posTitle)
                    Text("是否执行或变更，仍需核对。").font(.posControl).foregroundStyle(POS.posTextSecond)
                }
                ForEach(brief.plansToCheck.prefix(2)) { field($0, reveal: reveal) }
                if brief.plansToCheck.count > 2 {
                    DisclosureGroup("其余 \(brief.plansToCheck.count - 2) 条安排") {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(brief.plansToCheck.dropFirst(2)) { field($0, reveal: reveal) }
                        }.padding(.top, 10)
                    }.font(.posControl)
                }
            }
            if brief.fields.isEmpty && brief.plansToCheck.isEmpty && lane.links.isEmpty {
                Text("还没有背景说明").font(.posBody).foregroundStyle(POS.posTextSecond)
            }
            if !lane.links.isEmpty {
                if !brief.fields.isEmpty || !brief.plansToCheck.isEmpty { Rule() }
                ForEach(lane.links) { link in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(link.label).font(.posControl.weight(.medium))
                            Spacer()
                            Button { reveal(link.stepID) } label: {
                                HStack(spacing: 4) {
                                    Text(verbatim: Dates.day(link.date)).font(.posTime)
                                    Image(systemName: "arrow.right").font(.caption)
                                }
                            }.buttonStyle(.plain).help("查看关系依据")
                                .accessibilityLabel("查看" + link.title + "的关系依据")
                        }.foregroundStyle(lane.tint)
                        if let target = link.destination, let record = board.timeline.lanes[target] {
                            Button { follow(target) } label: {
                                Label {
                                    Text(verbatim: record.goalTitle ?? record.title).multilineTextAlignment(.leading)
                                } icon: {
                                    Image(systemName: record.icon).foregroundStyle(record.tint)
                                }
                            }.buttonStyle(.plain).font(.posReading).help("打开" + record.title)
                        } else {
                            Text(verbatim: link.title).font(.posReading).textSelection(.enabled)
                        }
                    }
                }
            }
            if !brief.related.isEmpty {
                Rule()
                ForEach(brief.related) { link in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(link.label).font(.posControl).foregroundStyle(POS.posTextSecond)
                        Button { follow(link.entry.id.uuidString) } label: {
                            Label(link.entry.latest.name, systemImage: link.entry.category == .goal ? "scope" : "folder")
                                .font(.posTitle).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).foregroundStyle(lane.tint)
                    }
                }
            }
        }
    }

    private func field(_ item: ProjectBrief.Field, reveal: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(verbatim: item.title).font(.posControl.weight(.medium))
                if let id = item.stepID, let date = item.date {
                    Spacer(minLength: 0)
                    Button { reveal(id) } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: Dates.day(date)).font(.posTime)
                            Image(systemName: "arrow.right").font(.caption)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("定位到对应记录与依据")
                        .accessibilityLabel("查看" + item.title + "的依据，" + Dates.day(date))
                }
            }.foregroundStyle(lane.tint)
            Text(verbatim: item.text).font(.posReading).lineSpacing(4).textSelection(.enabled)
        }
    }

    private func history(_ brief: ProjectBrief) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("来龙去脉").font(.posSection).foregroundStyle(POS.posTextMain)
                Spacer()
                Text("\(lane.steps.count) 条记录").monospacedDigit()
                if brief.sourceCount > 0 { Text("·  \(brief.sourceCount) 份原件") }
            }.font(.posControl).foregroundStyle(POS.posTextSecond)
                .padding(.horizontal, 24).padding(.top, 23).padding(.bottom, 14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lane.steps) { step in
                        record(step).id(step.id)
                    }
                }.padding(.horizontal, 15).padding(.bottom, 16)
            }
        }
    }

    private func record(_ step: ProjectTimeline.Step) -> some View {
        let selected = step.id == (focusedStep ?? highlight)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(step.date.map(Dates.day) ?? "保存日期未知")
                    .font(.posTime).foregroundStyle(POS.posTextSecond)
                if let date = step.date, step.change?.path != nil {
                    Text(date, format: .dateTime.hour().minute().second()).font(.posTime)
                        .monospacedDigit().foregroundStyle(POS.posTextSecond)
                }
                if let fact = step.fact {
                    Text(verbatim: fact.state).foregroundStyle(lane.tint)
                } else if let change = step.change {
                    if lane.isTopic && change.path != nil {
                        Text(change.kind == "goal" ? "目标线索" : "项目线索").foregroundStyle(POS.posTextSecond)
                    }
                    Text(step.isLink ? "关系依据" : change.path?.stage ?? (change.reviewed ? change.kind : "待核对"))
                        .foregroundStyle(lane.tint)
                }
            }.font(.posControl.weight(.medium))
            if let fact = step.fact {
                saved(fact)
            } else if let change = step.change {
                Text(verbatim: change.title).font(.posReading.weight(.medium))
                if !change.summary.isEmpty && change.summary != change.title {
                    Text(verbatim: change.summary).foregroundStyle(POS.posTextSecond)
                }
                if let path = change.path {
                    if !path.background.isEmpty && path.background != change.summary && path.background != change.title {
                        Text(verbatim: "背景  " + path.background).foregroundStyle(POS.posTextSecond)
                    }
                    if !path.next.isEmpty && path.next != change.summary && path.next != change.title {
                        Text(verbatim: "当时的下一步  " + path.next).foregroundStyle(POS.posTextSecond)
                    }
                }
                ForEach(change.refs) { ref in
                    Button {
                        close()
                        board.owner.open(ref.originalID, attachment: false, citation: ref)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text(verbatim: "“" + ref.quote + "”").multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Text(verbatim: ref.agent).font(.posMeta).fixedSize()
                            Image(systemName: "arrow.up.right").font(.posMeta)
                        }
                    }.buttonStyle(.plain).foregroundStyle(lane.tint)
                        .help("查看 " + Dates.day(ref.date) + " 的原件")
                }
            }
        }
        .font(.posControl).lineSpacing(3).textSelection(.enabled)
        .padding(.vertical, 11).padding(.leading, 30).padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .top) {
                Rectangle().fill(lane.tint.opacity(0.2)).frame(width: 1)
                    .padding(.top, step.id == lane.steps.first?.id ? 19 : 0)
                    .frame(height: step.id == lane.steps.last?.id ? 19 : nil)
                Circle().fill(lane.tint).frame(width: 8, height: 8)
                    .overlay { Circle().stroke(.white, lineWidth: 1.5) }.offset(y: 15)
            }.padding(.leading, 10)
        }
        .background(selected ? lane.tint.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private func saved(_ fact: InsightFact) -> some View {
        if fact.name != lane.title { Text(verbatim: fact.name).font(.posTitle) }
        if !fact.summary.isEmpty { Text(verbatim: fact.summary).font(.posReading) }
        // The current background and next action already appear in the overview.
        if fact.id != lane.entry?.latest.id {
            if !fact.focus.isEmpty && fact.focus != fact.summary { Text(verbatim: fact.focus) }
            if !fact.context.isEmpty && fact.context != fact.summary && fact.context != fact.focus {
                Text(verbatim: fact.context)
            }
            if !fact.pending.isEmpty {
                Text(verbatim: (lane.kind?.pending ?? "下一步") + "  " + fact.pending).foregroundStyle(POS.posTextSecond)
            }
        }
        ForEach(fact.links) { link in
            Button { close(); board.owner.open(link.id) } label: {
                Label(link.title, systemImage: "doc.text").multilineTextAlignment(.leading)
            }.buttonStyle(.plain).foregroundStyle(lane.tint).help("打开当前原件")
        }
    }
}

/// Keep the comparison bound to the same unlocked read as its containing page.
private struct ProjectComparison: View {
    let board: ProjectBoard
    let lane: String
    @ObservedObject var store: TimelineReadingStore
    let close: () -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("核对项目").font(.posSection)
            if board.current, let reviews = board.timeline.reviews[lane] {
                Text(board.timeline.cutoff == nil ? "核对只影响这台 Mac 上的项目线索。" : "历史视图只读，回到最新记录后可修改。")
                    .font(.posControl).foregroundStyle(POS.posTextSecond)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(reviews) { review in
                            Rule()
                            Text(verbatim: review.object.map { "两段原话都提到「" + $0 + "」" } ?? "名称相同，可能是不同项目")
                                .font(.posTitle)
                            evidence(review.left, review.first)
                            evidence(review.right, review.second)
                            if !review.history.isEmpty {
                                DisclosureGroup(review.active?.action.title ?? "核对历史") {
                                    ForEach(review.history.reversed()) { record in
                                        HStack {
                                            Text(record.action.title)
                                            Spacer()
                                            Text(record.savedAt, format: .dateTime.year().month().day().hour().minute())
                                        }.font(.posMeta).foregroundStyle(POS.posTextSecond)
                                    }
                                }
                            }
                            if board.timeline.cutoff == nil && board.focus.decisions != nil {
                                HStack(spacing: 8) {
                                    ForEach(review.actions, id: \.rawValue) { action in
                                        Button(action.title) {
                                            do {
                                                try board.save(action, review: review, in: lane)
                                                close()
                                            } catch { self.error = error.localizedDescription }
                                        }.buttonStyle(POSChoice())
                                    }
                                }
                            }
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize)
                if let error { Text(error).font(.posControl).foregroundStyle(POS.posTextDanger) }
            } else {
                Text("依据已变化，请重新打开项目。")
            }
        }.padding(18).frame(width: 418, height: 410)
    }

    private func evidence(_ side: ProjectResolution.Side, _ ref: SessionReadings.Reference) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: side.title).font(.posControl.weight(.medium))
                Spacer()
                Button {
                    guard board.current else { return }
                    close()
                    board.owner.open(ref.originalID, attachment: false, citation: ref)
                } label: {
                    Label(Dates.day(ref.date), systemImage: "arrow.up.right").font(.posTime)
                }.buttonStyle(.plain).help("查看这段原话")
            }
            Text(verbatim: ref.quote).font(.posReading).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
