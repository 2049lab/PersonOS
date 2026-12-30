import Foundation
import SwiftUI

/// A read-only summary of one authorized lane. No title matching, extra retrieval
/// or generated interpretation is needed to open it.
struct ProjectBrief {
    struct Field: Identifiable {
        let title, text: String
        let stepID: String?
        let date: Date?
        var id: String { title }
    }

    let fields: [Field]
    let related: [PersonalContext.Neighbor]
    let question: String
    let cutoff: String?
    let sourceCount: Int

    init(lane: ProjectTimeline.Lane, timeline: ProjectTimeline) {
        var fields = [Field]()
        func add(_ label: String, _ value: String?, from step: ProjectTimeline.Step? = nil) {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text != lane.title, !fields.contains(where: { $0.text == text }) else { return }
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
                add(String(localized: "想做到什么"), fact.focus)
                add(String(localized: "已有行动"), fact.context)
            } else {
                add(String(localized: "决策背景"), fact.context)
                add(timeline.cutoff == nil ? String(localized: "当前进展") : String(localized: "阶段进展"), fact.focus)
            }
            if fact.context.isEmpty && first?.id != last?.id { add(String(localized: "最早记录"), first?.fact?.summary) }
            if fact.focus.isEmpty || fields.isEmpty { add(String(localized: "最近记录"), fact.summary) }
            add(String(localized: "已完成的行动"), fact.completedStep)
            add(entry.category.pending, fact.pending)
            let graph = PersonalContext(timeline.lanes.values.compactMap(\.entry))
            related = graph.neighbors(of: entry.id).filter {
                $0.entry.id != entry.id && ($0.incoming ?
                    PersonalContext.accepts($0.kind, from: $0.entry.category, to: entry.category) :
                    PersonalContext.accepts($0.kind, from: entry.category, to: $0.entry.category))
            }.sorted { ($0.incoming ? 1 : 0, $0.entry.latest.name) < ($1.incoming ? 1 : 0, $1.entry.latest.name) }
        } else if lane.hasPath, let last, let latest = last.change {
            // Use only the already truncated history. Each claim has one source step.
            if let origin = history.first(where: { $0.change?.path?.background.isEmpty == false }) {
                add(shared ? String(localized: "项目背景") : String(localized: "背景"), origin.change?.path?.background, from: origin)
            } else if let cause = history.first(where: { $0.change?.path?.stage == "起因" }) {
                add(String(localized: "起因"), cause.detail, from: cause)
            }
            if shared, let goal = lane.steps.last(where: { $0.change?.kind == "goal" }) {
                add(String(localized: "同主题目标"), goal.change?.title, from: goal)
            } else if let goal = history.first(where: { $0.change?.path?.stage == "目标" }) {
                add(String(localized: "最初目标"), goal.change?.title, from: goal)
            }
            if let decision = history.last(where: { $0.change?.path?.stage == "决定" }) {
                add(String(localized: "最近决定"), decision.change?.title, from: decision)
            }
            if let adjustment = history.last(where: { $0.change?.path?.stage == "调整" }) {
                add(String(localized: "最近调整"), adjustment.change?.title, from: adjustment)
            }
            let stage = latest.path?.stage
            if stage == "待办" || stage == "约束",
               let progress = history.last(where: { $0.change?.path?.stage == "进展" }) {
                add(String(localized: "进展记录"), progress.change?.title, from: progress)
            }
            let taskOnly = stage == "待办" && latest.path?.next.isEmpty == true
            let recent = taskOnly ? String(localized: "当时待办") : stage == "进展" ? String(localized: "最近进展") : String(localized: "最近记录")
            add(recent, last.detail, from: last)
            // A former task belongs to its historical record, not the latest state.
            if let path = latest.path, !taskOnly && path.stage != "完成" && path.stage != "暂停" {
                add(String(localized: "当时待办"), path.next, from: last)
            }
            related = []
        } else {
            if first?.id != last?.id { add(String(localized: "最早线索"), first?.change?.title, from: first) }
            add(String(localized: "最近线索"), last?.change?.title, from: last)
            add(String(localized: "相关背景"), last?.change?.summary, from: last)
            related = []
        }
        self.fields = fields
        let ids = lane.steps.flatMap { step in
            step.fact?.links.map(\.id) ?? step.change?.refs.map(\.originalID) ?? []
        }
        sourceCount = Set(ids).count
        cutoff = timeline.cutoff.map { Dates.day($0.addingTimeInterval(-0.001)) }
        let limit = cutoff.map { String(localized: "只使用截至 \($0) 当天的材料。") } ?? ""
        let subject = lane.entry == nil ? String(localized: "线索") : (lane.kind?.name ?? String(localized: "事项"))
        question = [
            String(localized: "请检索我已授权的 PersonOS 原件，梳理\(subject)「\(lane.title)」的来龙去脉。\(limit)"),
            String(localized: "先说明起因和目标，按时间梳理重要决定、理由和变化，最后列出进展、未决问题和下一步。"),
            String(localized: "每项判断请注明日期和出处，区分我的原话、他人建议和推测。同名事项要分开，证据不足或相互矛盾时请标明。")
        ].joined(separator: "\n")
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

    var body: some View {
        let brief = ProjectBrief(lane: lane, timeline: board.timeline)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if hasParent {
                    POSIconButton(symbol: "chevron.left", label: String(localized: "返回上一条记录"), run: back)
                }
                Image(systemName: lane.icon).font(.posPage).foregroundStyle(lane.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: lane.title).font(.posPage).lineLimit(2).textSelection(.enabled)
                    HStack(spacing: 9) {
                        let clues = lane.kind == .goal ? String(localized: "目标线索") : String(localized: "项目线索")
                        Text(lane.entry == nil ? (lane.isTopic ? String(localized: "同主题线索") : clues) :
                                lane.kind?.name ?? "").foregroundStyle(lane.tint)
                        if lane.hasPath || !lane.links.isEmpty { Text(String(localized: "自动整理 · 待核对")) }
                        if let fact = lane.entry?.latest {
                            Text(verbatim: fact.displayState)
                            if let horizon = fact.horizon { Text(verbatim: horizon.title) }
                        }
                        if let cutoff = brief.cutoff { Text(String(localized: "截至 \(cutoff)")) }
                    }.font(.posControl).foregroundStyle(POS.posTextSecond)
                }
                Spacer()
                if let entry = lane.entry {
                    Button(String(localized: "完整记录")) { close(); board.select(entry) }
                        .buttonStyle(.plain).foregroundStyle(lane.tint)
                }
                POSIconButton(symbol: "xmark", label: String(localized: "关闭来龙去脉"), run: close)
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
                    Label(String(localized: "搜索本机原件"), systemImage: "magnifyingglass")
                }.help(String(localized: "用当前名称搜索全部时间的原件"))
                if brief.cutoff != nil {
                    Text(String(localized: "全部时间")).font(.posMeta).foregroundStyle(Color.muted)
                }
                Spacer()
                Button {
                    copied = false
                    preview = true
                } label: {
                    Label(copied ? String(localized: "已复制查证问题") : String(localized: "复制查证问题…"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }.popover(isPresented: $preview, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(String(localized: "交给 Agent 继续查证")).font(.posTitle)
                        Text(verbatim: brief.question).font(.posBody).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        HStack {
                            Text(String(localized: "只复制以上文字，不发送原件。")).font(.posMeta).foregroundStyle(Color.muted)
                            Spacer()
                            Button(String(localized: "复制")) {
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
            Text(lane.entry == nil ? String(localized: "线索概览") : (lane.kind == .goal ? String(localized: "目标概览") : String(localized: "项目概览"))).font(.posSection)
            ForEach(brief.fields) { field in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(verbatim: field.title).font(.posControl.weight(.medium))
                        if let id = field.stepID, let date = field.date {
                            Spacer(minLength: 0)
                            Button { reveal(id) } label: {
                                HStack(spacing: 4) {
                                    Text(verbatim: Dates.day(date)).font(.posTime)
                                    Image(systemName: "arrow.right").font(.caption)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help(String(localized: "定位到对应记录与依据"))
                                .accessibilityLabel(String(localized: "查看\(field.title)的依据，\(Dates.day(date))"))
                        }
                    }.foregroundStyle(lane.tint)
                    Text(verbatim: field.text).font(.posReading).lineSpacing(4).textSelection(.enabled)
                }
            }
            if brief.fields.isEmpty && lane.links.isEmpty {
                Text(String(localized: "还没有背景说明")).font(.posBody).foregroundStyle(POS.posTextSecond)
            }
            if !lane.links.isEmpty {
                if !brief.fields.isEmpty { Rule() }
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
                            }.buttonStyle(.plain).help(String(localized: "查看关系依据"))
                                .accessibilityLabel(String(localized: "查看\(link.title)的关系依据"))
                        }.foregroundStyle(lane.tint)
                        if let target = link.destination, let record = board.timeline.lanes[target] {
                            Button { follow(target) } label: {
                                Label {
                                    Text(verbatim: record.goalTitle ?? record.title).multilineTextAlignment(.leading)
                                } icon: {
                                    Image(systemName: record.icon).foregroundStyle(record.tint)
                                }
                            }.buttonStyle(.plain).font(.posReading).help(String(localized: "打开\(record.title)"))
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

    private func history(_ brief: ProjectBrief) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "来龙去脉")).font(.posSection).foregroundStyle(POS.posTextMain)
                Spacer()
                Text(String(localized: "\(lane.steps.count.formatted()) 条记录")).monospacedDigit()
                if brief.sourceCount > 0 { Text(String(localized: "·  \(brief.sourceCount.formatted()) 份原件")) }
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
                Text(step.date.map(Dates.day) ?? String(localized: "保存日期未知"))
                    .font(.posTime).foregroundStyle(POS.posTextSecond)
                if let fact = step.fact {
                    Text(verbatim: fact.displayState).foregroundStyle(lane.tint)
                } else if let change = step.change {
                    if lane.isTopic && change.path != nil {
                        Text(change.kind == "goal" ? String(localized: "目标线索") : String(localized: "项目线索")).foregroundStyle(POS.posTextSecond)
                    }
                    Text(step.isLink ? String(localized: "关系依据") :
                         change.path?.displayStage ?? (change.reviewed ? change.displayKind : String(localized: "待核对"))).foregroundStyle(lane.tint)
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
                        Text(verbatim: String(localized: "背景  \(path.background)")).foregroundStyle(POS.posTextSecond)
                    }
                    if !path.next.isEmpty && path.next != change.summary && path.next != change.title {
                        Text(verbatim: String(localized: "当时的下一步  \(path.next)")).foregroundStyle(POS.posTextSecond)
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
                        .help(String(localized: "查看 \(Dates.day(ref.date)) 的原件"))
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
                Text(verbatim: (lane.kind?.pending ?? String(localized: "下一步")) + "  " + fact.pending).foregroundStyle(POS.posTextSecond)
            }
        }
        ForEach(fact.links) { link in
            Button { close(); board.owner.open(link.id) } label: {
                Label(link.displayTitle, systemImage: "doc.text").multilineTextAlignment(.leading)
            }.buttonStyle(.plain).foregroundStyle(lane.tint).help(String(localized: "打开当前原件"))
        }
    }
}
