import SwiftUI

struct DecisionLink: View {
    let event: DecisionTopic.Event
    let cite: (DecisionCitation) -> Void
    var body: some View {
        Button { cite(event.citation) } label: {
            HStack(spacing: 10) {
                Text(event.day).font(.posTime).foregroundStyle(Color.muted)
                Text(event.heading).font(.posControl).lineLimit(2)
                Spacer(minLength: 5)
                Text(DesktopLabels.source(event.name)).font(.posMeta).foregroundStyle(Color.muted)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Color.muted)
            }.frame(minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct DecisionQuote: View {
    let event: DecisionTopic.Event
    let cite: (DecisionCitation) -> Void

    var body: some View {
        Button { cite(event.citation) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: event.citation.excerpt).font(.posBody).lineSpacing(3).lineLimit(3)
                    .foregroundStyle(Color.hint).multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Text("\(DesktopLabels.source(event.name))  ·  \(event.displayActor)")
                    Text(event.date, format: .dateTime.hour().minute())
                    Spacer()
                    Text(String(localized: "看原文")).foregroundStyle(Color.iris)
                    Image(systemName: "arrow.up.right").foregroundStyle(Color.iris)
                }.font(.posMeta).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color.soft, in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).help(String(localized: "查看引文及其上下文"))
    }
}

struct DecisionPath: View {
    let topic: DecisionTopic
    let selected: Int
    let pick: (Int) -> Void
    @State private var hovering: Int?

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(String(localized: "关键节点")).font(.posMeta.weight(.medium))
                Spacer()
                let sources = Set(topic.events.map(\.name))
                Text(String(localized: "\(topic.events.count.formatted()) 条证据  ·  \(sources.count.formatted()) 种来源")).font(.posMeta)
            }.foregroundStyle(Color.hint)
            HStack(alignment: .top, spacing: 0) {
                ForEach(topic.events.indices, id: \.self) { i in
                    let current = selected == i
                    let e = topic.events[i]
                    Button { pick(i) } label: {
                        VStack(spacing: 0) {
                            VStack(spacing: 3) {
                                Text(e.day)
                                if Set(topic.events.map(\.day)).count < topic.events.count {
                                    Text(e.date, format: .dateTime.hour().minute().second())
                                        .font(.system(size: 11).monospacedDigit())
                                }
                            }.font(.posTime).foregroundStyle(current ? Color.iris : .muted)
                                .frame(minHeight: 20)
                            HStack(spacing: 0) {
                                Rectangle().fill(i == 0 ? .clear : i <= selected ? POS.posScaleHigh : POS.posLineStrong)
                                Rectangle().fill(i == topic.events.count-1 ? .clear : i < selected ? POS.posScaleHigh : POS.posLineStrong)
                            }.frame(height: 2).overlay {
                                ZStack {
                                    Circle().fill(POS.posScaleMid.opacity(current ? 0.38 : 0)).frame(width: 36, height: 36)
                                    Circle().fill(current ? POS.posScalePeak : Color.white)
                                        .overlay(Circle().stroke(i <= selected ? POS.posScalePeak : POS.posScaleMid, lineWidth: 2))
                                        .frame(width: current ? 22 : 13, height: current ? 22 : 13)
                                    if current { Circle().fill(Color.white).frame(width: 7, height: 7) }
                                }
                            }.frame(height: 46)
                            Text(e.label).font(.posBody.weight(current ? .medium : .regular))
                                .foregroundStyle(current ? Color.iris : .ink).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, minHeight: 92, alignment: .top)
                            .background(hovering == i ? Color.white.opacity(0.7) : .clear, in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).onHover { hovering = $0 ? i : nil }
                        .help(e.heading).accessibilityAddTraits(current ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 15)
        .background(LinearGradient(colors: [POS.posEventNote.opacity(0.9),POS.posSurfaceSky.opacity(0.48)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 15))
    }
}

struct DecisionShift: View {
    let topic: DecisionTopic
    let cite: (DecisionCitation) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            half(0, topic.shift.before, false)
            Image(systemName: "arrow.right").font(.system(size: 18, weight: .light))
                .foregroundStyle(Color.muted).frame(width: 26).frame(maxHeight: .infinity)
            half(topic.shift.focus ?? topic.events.count - 1, topic.shift.after, true)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func half(_ i: Int, _ claim: String, _ later: Bool) -> some View {
        let e = topic.events[i]
        let color = later ? Color.iris : Color.hint
        return Button { cite(e.citation) } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(later ? (e.actor == "其他参与者" ? String(localized: "讨论中的另一种看法") : String(localized: "后来的关注点")) : String(localized: "最初的关注点")).font(.posMeta.weight(.medium))
                    Spacer()
                    Text(e.day).font(.posTime)
                }.foregroundStyle(color)
                Text(claim).font(.posSection).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Text(DesktopLabels.source(e.name))
                    Text("·")
                    Text(e.displayActor)
                    Spacer(minLength: 1)
                    Image(systemName: "arrow.up.right")
                }.font(.posMeta).foregroundStyle(color)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(16).background(later ? Color.lavender : .soft, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).multilineTextAlignment(.leading).help(String(localized: "查看依据"))
    }
}

struct DecisionGoals: View {
    let topic: DecisionTopic
    let cite: (DecisionCitation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let scores = topic.scores, let i = topic.scoreEvent {
                Button { cite(topic.events[i].citation) } label: { scoreChart(scores) }
                    .buttonStyle(.plain).padding(.bottom, 16).help(String(localized: "核对原始评测表"))
            }
            HStack {
                Text(String(localized: "验收条件"))
                Spacer()
                Text(String(localized: "证据状态"))
            }.font(.posMeta).foregroundStyle(Color.muted).padding(.bottom, 10)
            ForEach(topic.goals.indices, id: \.self) { i in
                let g = topic.goals[i]
                let e = topic.events[g.event]
                Rule()
                Button { cite(e.citation) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: g.state.symbol).foregroundStyle(g.state.color)
                            .font(.system(size: 16)).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(g.test).font(.posTitle)
                            Text(g.result).font(.posBody).lineSpacing(3).foregroundStyle(Color.hint)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .trailing, spacing: 7) {
                            Text(g.state.title).font(.posMeta.weight(.medium)).foregroundStyle(g.state.color)
                            HStack(spacing: 4) {
                                Text(e.day)
                                Image(systemName: "arrow.up.right")
                            }.font(.posTime).foregroundStyle(Color.muted)
                        }
                    }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 16).contentShape(Rectangle())
                }.buttonStyle(.plain).help(String(localized: "查看依据"))
            }
            Rule()
        }
    }

    private func scoreChart(_ scores: [DecisionTopic.Score]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Text(String(localized: "答对比例")).font(.posControl.weight(.medium))
                Spacer()
                Circle().fill(POS.posScaleMid).frame(width: 9, height: 9)
                Text(String(localized: "单次直出"))
                Circle().fill(POS.posScalePeak).frame(width: 9, height: 9)
                Text(String(localized: "错题复核"))
                Image(systemName: "arrow.up.right").foregroundStyle(Color.iris)
            }.font(.posMeta).foregroundStyle(Color.hint)
            ForEach(scores, id: \.name) { s in
                HStack(spacing: 10) {
                    Text(s.name).font(.posMeta).frame(width: 110, alignment: .leading)
                    VStack(spacing: 4) {
                        metric(s.direct, s.count, POS.posScaleMid)
                        metric(s.reviewed, s.count, POS.posScalePeak)
                    }
                    let gain = (s.reviewed - s.direct).formatted()
                    Text(String(localized: "+\(gain) 题")).font(.posTime).foregroundStyle(Color.iris)
                        .frame(width: 55, alignment: .trailing)
                }.help(String(localized: "共 \(s.count.formatted()) 题，单次答对 \(s.direct.formatted()) 题，复核后 \(s.reviewed.formatted()) 题"))
            }
        }.padding(16).background(Color.soft, in: RoundedRectangle(cornerRadius: 14))
    }

    private func metric(_ value: Int, _ total: Int, _ color: Color) -> some View {
        let portion = Double(value) / Double(max(1, total))
        return HStack(spacing: 6) {
            GeometryReader { g in
                Capsule().fill(Color.line)
                Capsule().fill(color).frame(width: g.size.width * min(1, max(0, portion)))
            }.frame(height: 6)
            Text(portion.formatted(.percent.precision(.fractionLength(2)))).font(.posTime)
                .frame(width: 56, alignment: .trailing)
        }
    }
}

struct DecisionReplay: View {
    let topic: DecisionTopic
    @Binding var choice: Int?
    let cite: (DecisionCitation) -> Void

    @State private var flipped = Bool.random()
    var body: some View {
        let event = topic.events[topic.pivot]
        VStack(spacing: 0) {
            Text(event.detail).font(.posReading).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text(String(localized: "当时的原话")).font(.posMeta).foregroundStyle(Color.muted)
                Spacer()
                if choice != nil {
                    Button(String(localized: "重新选择")) { choice = nil }.font(.posControl).foregroundStyle(Color.iris)
                }
            }.padding(.top, 14).padding(.bottom, 8)
            Text(verbatim: event.citation.excerpt).font(.posBody).lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: 11))
            Canvas { ctx, size in
                for i in 0...1 {
                    let mid = size.width / 2
                    let x = mid * ((i == 0) != flipped ? 0.5 : 1.5)
                    var path = Path()
                    path.move(to: CGPoint(x: mid, y: 0))
                    path.addCurve(to: CGPoint(x: x, y: size.height), control1: CGPoint(x: mid, y: 26),
                                  control2: CGPoint(x: x, y: 8))
                    ctx.stroke(path, with: .color(choice == i ? POS.posScalePeak : POS.posScaleMid),
                               style: StrokeStyle(lineWidth: choice == i ? 2.5 : 1.5, dash: choice != nil && i == 1 ? [5,4] : []))
                }
            }.frame(height: 36)
            HStack(alignment: .top, spacing: 12) {
                ForEach(flipped ? [1, 0] : [0, 1], id: \.self) { i in
                    route(i, i == 0 ? topic.fork.first : topic.fork.second)
                }
            }
            if choice == nil {
                Button(String(localized: "直接看后来发生的事")) { choice = -1 }
                    .foregroundStyle(Color.iris).font(.posControl).padding(.top, 18)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(localized: "下次可以先试")).font(.posMeta.weight(.medium)).foregroundStyle(Color.iris)
                    Text(topic.fork.test).font(.posReading).lineSpacing(4)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 20)
            }
        }
    }
    private func route(_ i: Int, _ text: String) -> some View {
        let selected = choice == i
        return Button { choice = i } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(choice == nil ? ((i == 0) != flipped ? String(localized: "路径 A") : String(localized: "路径 B")) : (i == 0 ? String(localized: "后来有记录") : String(localized: "另一种推演")))
                    Spacer()
                    if selected { Label(String(localized: "你的选择"), systemImage: "checkmark") }
                }.font(.posMeta).foregroundStyle(Color.iris)
                Text(text).font(.posTitle).lineSpacing(3)
                if choice != nil {
                    Text(i == 0 ? topic.fork.actual : topic.fork.alternative)
                        .font(.posBody).foregroundStyle(Color.hint).lineSpacing(4)
                }
            }.frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true).padding(15)
                .background(selected ? Color.lavender : .soft, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).multilineTextAlignment(.leading)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
