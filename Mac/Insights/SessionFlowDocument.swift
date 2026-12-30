import SwiftUI

/// Every stage exposes its own evidence and state. A missing project does
/// not hide a change, a method or the underlying conversation.
@MainActor struct SessionFlowDocument: View {
    @ObservedObject var owner: PersonModel
    let source: SessionFlowSources.Row
    let summary: SessionReadings.Session?
    let evidence: SessionFlowEvidence?
    let authorized, clues, paused: Bool
    @State private var turns: [SessionTurn]?
    @State private var failed = false
    @State private var expanded = Set<String>()
    @State private var evidenceID: String?
    @State private var reload = 0

    typealias Stage = SessionFlowSources.Stage
    typealias Entry = SessionFlowEvidence.Row

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(summary?.title ?? source.title).font(.system(size: 21, weight: .semibold))
                    .lineLimit(3).textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(source.agent)
                    if let date = source.date { Text(date, format: .dateTime.year().month().day().hour().minute()) }
                    Spacer()
                    Button("查看原件") { owner.open(source.id) }.foregroundStyle(Color.iris)
                }.font(.posControl).foregroundStyle(Color.hint).padding(.top, 7).padding(.bottom, 24)

                step("本机整理", state: source.l1, last: false) { original }
                step("会话摘要", state: source.l2, last: false) {
                    if let summary {
                        prose(summary.summary)
                        cites("summary", refs: summary.refs)
                    } else {
                        message(authorized ? waiting(source.l2, empty: "没有可供整理的发言。") : "尚未开启摘要。原话保存在本机。")
                    }
                }
                step("变化与决定", state: source.changes, last: false) {
                    list([.change, .profile], status: source.changes, empty: "没有发现可核实的变化。")
                }
                step("项目与目标", state: source.paths, last: false) {
                    list([.project, .goal], status: source.paths, empty: "本次没有提取出项目阶段。")
                }
                step("关系与研究方法", state: source.structure, last: true) {
                    list([.relation, .method], status: source.structure, empty: "没有可核实的关系或研究方法。")
                    if clues && source.assignments != .empty {
                        message("项目归属核对 · " + source.assignments.title)
                    }
                }
            }.frame(maxWidth: POS.posSizeColumn, alignment: .leading)
                .padding(.trailing, 10).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: reload) {
            failed = false
            do {
                let value = try await SessionFlowSources.dialogue(source) {
                    owner.canPresent && owner.page == .memory && owner.memoryTab == .flow
                }
                guard !Task.isCancelled && owner.canPresent else { return }
                turns = value
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onDisappear { turns = nil; evidenceID = nil; expanded.removeAll() }
    }

    @ViewBuilder private var original: some View {
        if failed {
            Button("无法读取原话，重新核对") { reload += 1 }.foregroundStyle(Color.iris)
        } else if let turns {
            let own = turns.filter { $0.role == "user" }
            HStack {
                Text("本人发言 \(own.count) 条   ·   助手回复 \(turns.filter { $0.role == "assistant" }.count) 条")
                    .foregroundStyle(Color.hint)
                Spacer()
                if !own.isEmpty {
                    Button(expanded.contains("original") ? "收起" : "展开原话") { toggle("original") }
                        .foregroundStyle(Color.iris)
                }
            }.font(.posControl)
            if expanded.contains("original") {
                ForEach(Array(own.prefix(8).enumerated()), id: \.offset) { pair in
                    prose(String(pair.element.text.prefix(500)))
                }
                if own.count > 8 { Button("在原件中查看全部") { owner.open(source.id) }.foregroundStyle(Color.iris) }
            } else if let first = own.first {
                Text(first.text).lineLimit(2).font(.posReading).lineSpacing(3).foregroundStyle(Color.ink.opacity(0.86))
            }
        } else { ProgressView().controlSize(.small) }
    }

    private func toggle(_ id: String) {
        if !expanded.insert(id).inserted { expanded.remove(id) }
    }

    private func step<Content: View>(_ label: String, state: Stage, last: Bool,
                                     @ViewBuilder contents: () -> Content) -> some View {
        let done = state == .completed
        let issue = state == .blocked || state == .retry || state == .stale
        return HStack(alignment: .top, spacing: 13) {
            ZStack {
                Circle().strokeBorder(done ? Color.iris : Color.line, lineWidth: 1.2)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.iris)
                } else if state == .empty {
                    Rectangle().fill(Color.muted).frame(width: 6, height: 1)
                } else if issue {
                    Image(systemName: "exclamationmark").font(.system(size: 10, weight: .bold)).foregroundStyle(POS.posTextWarning)
                }
            }.frame(width: 17, height: 17).padding(.top, 2)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(label).font(.posTitle.weight(.semibold))
                    Spacer()
                    Text(state.title).font(.posMeta).foregroundStyle(issue ? POS.posTextWarning : Color.hint)
                }
                contents()
            }.padding(.bottom, last ? 0 : 26)
        }.background(alignment: .leading) {
            if !last { Color.line.frame(width: 1).padding(.leading, 8).padding(.top, 24).padding(.bottom, 3) }
        }
    }

    @ViewBuilder private func list(_ layers: [SessionFlowEvidence.Layer], status: Stage, empty: String) -> some View {
        let items = (evidence?.groups(for: source.id) ?? []).filter { layers.contains($0.layer) }.flatMap(\.rows)
        if items.isEmpty {
            message(clues ? waiting(status, empty: empty) : "尚未开启线索整理。")
        } else {
            ForEach(items) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title).font(.posReading.weight(.medium)).textSelection(.enabled)
                    if !entry.detail.isEmpty && entry.title != entry.detail { prose(entry.detail) }
                    if !entry.background.isEmpty { prose("背景 · " + entry.background) }
                    if !entry.next.isEmpty { prose("当时的安排 · " + entry.next) }
                    ForEach(Array(entry.steps.enumerated()), id: \.offset) { pair in
                        prose("\(pair.offset + 1). " + pair.element)
                    }
                    if !entry.checks.isEmpty { prose("检查 · " + entry.checks.joined(separator: "，")) }
                    cites(entry.id, refs: entry.refs)
                }.padding(.bottom, 3)
            }
        }
    }

    private func cites(_ id: String, refs: [SessionReadings.Reference]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) { evidenceID = evidenceID == id ? nil : id }
            } label: {
                HStack(spacing: 5) {
                    Text(evidenceID == id ? "收起依据" : "查看 \(refs.count) 条依据")
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                        .rotationEffect(.degrees(evidenceID == id ? 90 : 0))
                }
            }.buttonStyle(.plain).font(.posMeta).foregroundStyle(Color.iris)
            if evidenceID == id {
                ForEach(refs) { ref in
                    let related = evidence?.related(to: ref).filter { $0.id != id } ?? []
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            guard owner.canPresent, owner.memoryTab == .flow, ref.originalID == source.id,
                                  ref.item == source.item, ref.version == source.version else { return }
                            owner.open(ref.originalID, attachment: false, citation: ref)
                        } label: {
                            Text(ref.quote).multilineTextAlignment(.leading).font(.posBody).lineSpacing(3)
                        }.buttonStyle(.plain).help("定位到原话")
                        HStack {
                            Text(ref.role == "user" ? "我" : "助手")
                            Text(ref.date, format: .dateTime.month().day().hour().minute())
                            if !related.isEmpty {
                                Text("也用于" + Array(Set(related.map { $0.layer.title })).sorted().joined(separator: "、"))
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right").accessibilityHidden(true)
                        }.font(.posMeta).foregroundStyle(Color.hint)
                    }.padding(.leading, 12).overlay(alignment: .leading) { Color.iris.opacity(0.25).frame(width: 2) }
                }
            }
        }
    }

    private func waiting(_ stage: Stage, empty: String) -> String {
        switch stage {
        case .completed: "结果已生成，正在核对可查看的引用。"
        case .empty: empty
        case .retry: "暂时未完成，将从上次保存处重试。"
        case .blocked: "结果未通过校验，已停止自动重试。"
        case .stale: "原件有更新，旧结果已隐藏。"
        case .unavailable: "暂时无法核对这一步的状态。"
        case .pending, .processing: paused ? "已暂停，继续后再处理。" : "等待整理完成。"
        }
    }

    private func prose(_ value: String) -> some View {
        Text(value).font(.posReading).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    private func message(_ value: String) -> some View {
        Text(value).font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }
}
