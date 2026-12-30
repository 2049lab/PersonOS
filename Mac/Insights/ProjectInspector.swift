import SwiftUI

extension ProjectBoard {
    func selected(in lane: ProjectTimeline.Lane) -> ProjectTimeline.Step? {
        lane.steps.first { $0.id == focus.step } ?? lane.steps.last
    }

    func step(in lane: ProjectTimeline.Lane, by offset: Int) {
        guard let active = selected(in: lane),
              let i = lane.steps.firstIndex(where: { $0.id == active.id }),
              lane.steps.indices.contains(i + offset) else { return }
        choose(lane, lane.steps[i + offset])
    }
}

struct ProjectInspector: View {
    let board: ProjectBoard
    let lane: ProjectTimeline.Lane
    let origins: [String: String]
    let showHistory: () -> Void

    var body: some View {
        if let step = board.selected(in: lane),
           let index = lane.steps.firstIndex(where: { $0.id == step.id }) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: lane.icon).foregroundStyle(lane.tint)
                    let origin = origins[step.id].flatMap { board.timeline.lanes[$0] }
                    Text(verbatim: step.fact?.name ?? origin?.title ?? lane.title).font(.posTitle).lineLimit(1)
                    if origin != nil {
                        Text(verbatim: String(localized: "来自 \(lane.title)")).font(.posMeta).foregroundStyle(Color.muted).lineLimit(1)
                    }
                    if let date = step.date {
                        Button {
                            board.owner.readingLens.selectDay(date)
                        } label: {
                            Label(Dates.day(date), systemImage: "calendar").font(.posControl)
                        }.buttonStyle(.plain).foregroundStyle(lane.tint).help(String(localized: "将时间线定位到这一天"))
                    }
                    Spacer(minLength: 6)
                    POSIconButton(symbol: "chevron.left", label: String(localized: "上一条变化")) { board.step(in: lane, by: -1) }
                        .disabled(index == 0)
                    Text("\(index + 1) / \(lane.steps.count)").monospacedDigit().foregroundStyle(Color.muted)
                    POSIconButton(symbol: "chevron.right", label: String(localized: "下一条变化")) { board.step(in: lane, by: 1) }
                        .disabled(index == lane.steps.count - 1)
                    Button(String(localized: "来龙去脉"), action: showHistory).buttonStyle(.plain).foregroundStyle(lane.tint)
                    POSIconButton(symbol: "xmark", label: String(localized: "关闭详情")) { board.focus.close() }
                }.font(.posControl)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let fact = step.fact {
                            let summary = [fact.displayState, fact.horizon?.title ?? "", step.detail].filter { !$0.isEmpty }
                            Text(verbatim: summary.joined(separator: "  ·  ")).font(.posReading)
                            if index > 0, let previous = lane.steps[index-1].fact, previous.state != fact.state {
                                Text(verbatim: previous.displayState + " → " + fact.displayState).foregroundStyle(lane.tint)
                            }
                            if !fact.pending.isEmpty { Text(verbatim: String(localized: "下一步  \(fact.pending)")) }
                            if index == lane.steps.count - 1 && !lane.relations.isEmpty {
                                Text(verbatim: lane.relations.joined(separator: "   ·   ")).foregroundStyle(POS.posTextSecond)
                            }
                            ForEach(fact.links) { link in
                                Button(link.displayTitle) { board.owner.open(link.id) }.buttonStyle(.plain).foregroundStyle(lane.tint)
                            }
                        }
                        if let change = step.change {
                            Text(verbatim: change.title).font(.posReading.weight(.medium))
                            if !change.summary.isEmpty && change.summary != change.title {
                                Text(verbatim: change.summary).foregroundStyle(POS.posTextSecond)
                            }
                            ForEach(change.refs) { ref in
                                HStack(alignment: .top) {
                                    Text(verbatim: ref.agent + "   “" + ref.quote + "”").foregroundStyle(POS.posTextSecond)
                                    Spacer()
                                    Button(String(localized: "查看原件")) {
                                        board.owner.open(ref.originalID, attachment: false, citation: ref)
                                    }.buttonStyle(.plain).foregroundStyle(lane.tint).fixedSize()
                                }
                            }
                        }
                    }.font(.posControl).lineSpacing(4).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 5)
                }.id(step.id)
            }.padding(.top, 5)
        }
    }
}
