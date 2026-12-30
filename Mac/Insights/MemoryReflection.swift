import SwiftUI

/// Interpretations are bound to the entire input window used to generate them.
/// A quote inside a narrower window cannot carry the interpretation across it.
struct MemoryReflection: Decodable, Identifiable, Sendable {
    let id, title, what, why, change, uncertainty: String
    let start, end, basisStart, basisEnd: Double
    let events: [EvolutionGroup.Event]
    var track, question, relation, predecessor: String?

    func belongs(to interval: DateInterval?) -> Bool {
        guard !id.isEmpty, !title.isEmpty, !what.isEmpty, !events.isEmpty,
              basisStart <= start, start <= end, end <= basisEnd else { return false }
        func includes(_ time: Double) -> Bool {
            guard time.isFinite else { return false }
            guard let interval else { return true }
            return interval.start.timeIntervalSince1970 <= time && time < interval.end.timeIntervalSince1970
        }
        return includes(basisStart) && includes(basisEnd) && events.allSatisfy {
            !$0.id.isEmpty && !$0.source.isEmpty && !$0.quote.isEmpty && $0.offset >= 0 &&
                start <= $0.at && $0.at <= end
        }
    }

    var period: String { Self.period(start, end) }

    static func period(_ start: Double, _ end: Double) -> String {
        MemoryLens.dateRange(from: Date(timeIntervalSince1970: start), through: Date(timeIntervalSince1970: end))
    }
}

/// Link only records in the current result. A shared title is never an identity,
/// and a filtered predecessor cannot be recovered from a wider time window.
struct ReflectionTrack: Identifiable {
    let id: String
    let question: String?
    let start, end: Double
    let stages: [MemoryReflection]
    var ongoing: Bool { stages.count > 1 }

    static func grouped(_ visible: [MemoryReflection], newest: Bool) -> [ReflectionTrack] {
        let groups = Dictionary(grouping: visible) { stage in
            if let track = stage.track?.trimmingCharacters(in: .whitespacesAndNewlines), !track.isEmpty {
                return "track/" + track
            }
            return "entry/" + stage.id
        }
        return groups.compactMap { id, records -> ReflectionTrack? in
            guard let start = records.map(\.start).min(), let end = records.map(\.end).max() else { return nil }
            let history = records.sorted { $0.end < $1.end }
            let question = history.last { !($0.question ?? "").isEmpty }?.question
            return ReflectionTrack(id: id, question: question, start: start, end: end,
                                   stages: newest ? history.reversed() : history)
        }.sorted {
            if $0.ongoing != $1.ongoing { return $0.ongoing }
            if newest && $0.end != $1.end { return $0.end > $1.end }
            if !newest && $0.start != $1.start { return $0.start < $1.start }
            return $0.id < $1.id
        }
    }

    func previous(for stage: MemoryReflection) -> MemoryReflection? {
        guard let parent = stage.predecessor, !parent.isEmpty, parent != stage.id else { return nil }
        return stages.first { $0.id == parent && $0.track == stage.track && $0.end <= stage.end }
    }
}

struct ReflectionRow: View {
    let count: Int
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: POS.posSpace8) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(POS.posTextAccent)
                Text(String(localized: "阶段推演")).font(.posControl.weight(.medium))
                Spacer()
                Text(String(localized: "\(count.formatted()) 条")).font(.posMeta).foregroundStyle(POS.posTextMuted)
            }
            .padding(POS.posSpace12).posSelection(selected, sliding: true)
        }.buttonStyle(POSNavigationButton()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ReflectionDetail: View {
    let stages: [MemoryReflection]
    let stamp: String
    let lens: MemoryLens
    let open: (String) -> Void
    let refresh: () -> Void
    @State private var selected: EvolutionGroup.Event?
    @State private var newest = true
    @State private var expanded = Set<String>()
    @State private var focused: [String: String] = [:]
    @State private var showSingles = false

    var body: some View {
        let tracks = ReflectionTrack.grouped(stages, newest: newest)
        let ongoing = tracks.prefix(while: \.ongoing)
        let singles = tracks.dropFirst(ongoing.count).compactMap { $0.stages.first }
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: POS.posSpace20) {
                    heading
                    ForEach(ongoing) { track in
                        history(track, reader: reader)
                    }
                    if !ongoing.isEmpty && !singles.isEmpty {
                        Button { showSingles.toggle() } label: {
                            Label(String(localized: "仅有一次记录 · \(singles.count.formatted()) 条"), systemImage: showSingles ? "chevron.down" : "chevron.right")
                                .font(.posControl).foregroundStyle(POS.posTextAccent)
                        }.buttonStyle(.plain).accessibilityValue(showSingles ? String(localized: "已展开") : String(localized: "已收起"))
                    }
                    if ongoing.isEmpty || showSingles {
                        ForEach(singles) { stage in
                            standalone(stage)
                        }
                    }
                }
                .frame(maxWidth: 740, alignment: .leading).frame(maxWidth: .infinity)
                .padding(.bottom, POS.posSpace20)
            }
        }
        .onChange(of: newest) { focused.removeAll() }
        .sheet(item: $selected, onDismiss: refresh) { event in
            DecisionOriginal(citation: event.citation, stamp: stamp, period: lens.interval == nil ? nil : lens.title) {
                selected = nil
                open($0)
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack {
                Text(String(localized: "阶段推演")).font(.posSection)
                Spacer()
                if stages.count > 1 {
                    Picker(String(localized: "阅读顺序"), selection: $newest) {
                        Text(String(localized: "从头看")).tag(false)
                        Text(String(localized: "看最近")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                }
            }
            Text(String(localized: "由本机模型根据可用片段推测。请结合原文判断动机和关联。"))
                .font(.posMeta).foregroundStyle(POS.posTextMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func history(_ track: ReflectionTrack, reader: ScrollViewProxy) -> some View {
        let active = focused[track.id] ?? track.stages.first?.id
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            Rule()
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                let period = MemoryReflection.period(track.start, track.end)
                Text(String(localized: "持续问题  ·  \(period)  ·  \(track.stages.count.formatted()) 次记录"))
                    .font(.posTime).foregroundStyle(POS.posTextAccent)
                if let question = track.question {
                    Text(verbatim: question).font(.posSection).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(track.stages) { stage in
                    let current = active == stage.id
                    HStack(alignment: .top, spacing: POS.posSpace12) {
                        marker(current, first: stage.id == track.stages.first?.id, last: stage.id == track.stages.last?.id)
                        VStack(alignment: .leading, spacing: POS.posSpace12) {
                            Button {
                                focused[track.id] = current ? "" : stage.id
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                                    relation(stage)
                                    Text(verbatim: stage.title).font(.posTitle)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    Text(Date(timeIntervalSince1970: stage.end), format: .dateTime.year().month().day())
                                        .font(.posTime).foregroundStyle(POS.posTextMuted).fixedSize()
                                    Image(systemName: current ? "chevron.down" : "chevron.right")
                                        .font(.posMeta).foregroundStyle(POS.posTextMuted)
                                }.multilineTextAlignment(.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityValue(current ? String(localized: "已展开") : String(localized: "已收起"))
                            if current {
                                if let previous = track.previous(for: stage) {
                                    Button {
                                        focused[track.id] = previous.id
                                        reader.scrollTo(previous.id, anchor: .top)
                                    } label: {
                                        Label(String(localized: "回看此前判断 · \(previous.title)"), systemImage: "arrow.turn.up.left")
                                            .font(.posMeta).foregroundStyle(POS.posTextAccent)
                                            .multilineTextAlignment(.leading)
                                    }.buttonStyle(.plain)
                                }
                                details(stage)
                            }
                        }
                        .padding(.vertical, POS.posSpace8)
                    }
                    .id(stage.id)
                }
            }
        }
    }

    private func marker(_ active: Bool, first: Bool, last: Bool) -> some View {
        VStack(spacing: 0) {
            (first ? Color.clear : POS.posLineStrong).frame(width: 1, height: POS.posSpace12)
            Circle().fill(active ? POS.posTextAccent : POS.posLineStrong).frame(width: 8, height: 8)
            (last ? Color.clear : POS.posLineStrong).frame(width: 1)
        }.accessibilityHidden(true)
    }

    @ViewBuilder
    private func relation(_ stage: MemoryReflection) -> some View {
        if let label = stage.relation, !label.isEmpty {
            Text(verbatim: SessionReadings.displayKind(label)).font(.posControl.weight(.medium)).fixedSize()
                .foregroundStyle(label == "反证" || label == "约束" ? POS.posTextWarning : POS.posTextAccent)
        }
    }

    private func standalone(_ stage: MemoryReflection) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Rule()
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                HStack(spacing: POS.posSpace8) {
                    relation(stage)
                    Text(verbatim: stage.period).font(.posTime).foregroundStyle(POS.posTextAccent)
                }
                if let question = stage.question, !question.isEmpty, question != stage.title {
                    Text(verbatim: question).font(.posControl).foregroundStyle(POS.posTextSecond)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: stage.title).font(.posSection).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            details(stage)
        }
    }

    private func details(_ stage: MemoryReflection) -> some View {
        let showing = expanded.contains(stage.id)
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(verbatim: stage.what).font(.posBody).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            observation(String(localized: "可能的动机"), stage.why)
            observation(String(localized: "前后变化"), stage.change)
            observation(String(localized: "仍待核实"), stage.uncertainty)
            Button {
                if !expanded.insert(stage.id).inserted { expanded.remove(stage.id) }
            } label: {
                HStack(spacing: POS.posSpace4) {
                    Image(systemName: showing ? "chevron.down" : "chevron.right")
                    Text(String(localized: "查看 \(stage.events.count.formatted()) 段原文"))
                }.font(.posControl).foregroundStyle(POS.posTextAccent).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(showing ? String(localized: "已展开") : String(localized: "已收起"))
            if showing {
                ForEach(stage.events) { event in
                    Button { selected = event } label: {
                        VStack(alignment: .leading, spacing: POS.posSpace4) {
                            HStack(spacing: POS.posSpace8) {
                                Text(verbatim: event.displayKind).fontWeight(.medium)
                                Text(verbatim: event.displaySource).lineLimit(1)
                                Text(Date(timeIntervalSince1970: event.at), format: .dateTime.year().month().day())
                                Spacer()
                                Image(systemName: "arrow.up.right")
                            }.font(.posMeta).foregroundStyle(POS.posTextAccent)
                            Text(verbatim: event.citation.excerpt).font(.posBody).foregroundStyle(POS.posTextSecond)
                                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.leading, POS.posSpace16).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(String(localized: "查看原文和上下文"))
                }
            }
        }
    }

    @ViewBuilder
    private func observation(_ label: String, _ text: String) -> some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
                Text(verbatim: label).font(.posControl).foregroundStyle(POS.posTextMuted)
                    .frame(width: 98, alignment: .leading)
                Text(verbatim: text).font(.posBody).lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
