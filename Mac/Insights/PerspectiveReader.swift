import SwiftUI

/// Compare the latest state of every topic before opening evidence. Only entries
/// explicitly saved by the owner have an editable state or a declared goal period.
struct PerspectiveReader: View {
    @ObservedObject var owner: PersonModel
    let snapshot: SessionReadings.Snapshot
    let category: Perspective
    let preview: DateInterval?
    let entries: [MemoryEntry]
    @Binding var selection: String?
    @Binding var query: String
    let select: (MemoryEntry) -> Void
    var explore: (() -> Void)?
    @State private var onlyActive = false
    @State private var fullHistory: String?

    typealias Track = PerspectiveIndex.Track

    private var profile: Bool { category == .profile || category == .person }
    private var status: String {
        switch category {
        case .profile: String(localized: "推测")
        case .goal: String(localized: "待确认")
        default: String(localized: "项目线索")
        }
    }

    private var readingRange: DateInterval? { preview ?? owner.readingLens.interval }

    /// Keep the full directory when moving the cursor, including a topic
    /// whose evidence is earlier than the current period.
    private struct Topic: Identifiable {
        let id, label, text, state: String
        let date: Date
        let track: Track?
        let saved: MemoryEntry?

        init(_ track: Track, state: String, prefix: String) {
            let last = track.steps.first!
            id = prefix + track.id
            label = track.label
            text = last.title == label ? last.summary : last.title
            self.state = state
            date = last.date
            self.track = track
            saved = nil
        }

        init(_ entry: MemoryEntry) {
            let fact = entry.latest
            id = entry.id.uuidString
            label = fact.name
            text = fact.summary.isEmpty ? fact.focus : fact.summary
            state = fact.displayState
            date = fact.savedAt ?? fact.date
            track = nil
            saved = entry
        }

        var occurrences: Int { track?.steps.count ?? (1 + (saved?.prior.count ?? 0)) }

        func pulse(in window: DateInterval) -> [Int] {
            var bars = Array(repeating: 0, count: 32)
            func add(_ date: Date) {
                guard date >= window.start, date < window.end else { return }
                let index = Int(date.timeIntervalSince(window.start) * Double(bars.count) / window.duration)
                bars[min(index, bars.count - 1)] += 1
            }
            if let track {
                for step in track.visible(in: window) {
                    if step.date < window.start { break }
                    add(step.date)
                }
            } else {
                add(date)
                for fact in saved?.prior ?? [] { if let date = fact.savedAt { add(date) } }
            }
            return bars
        }
    }

    private var topics: [Topic] {
        let span = readingRange
        let inferred = snapshot.directory.tracks(for: category.rawValue, reviewedOnly: false, in: span, query: query)
        let related = snapshot.directory.tracks(for: category.rawValue, reviewedOnly: true, in: span, query: query)
        let result = entries.map(Topic.init)
            + inferred.map { Topic($0, state: status, prefix: "view/") }
            + related.map { Topic($0, state: $0.steps.first!.displayKind, prefix: "change/") }
        guard onlyActive, let span else { return result }
        return result.filter { $0.date >= span.start }
    }

    var body: some View {
        let items = topics
        let current = items.first { $0.id == selection } ?? items.first
        let window = TimelineViewport.initial(owner.readingLens)
        GeometryReader { geometry in
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    tools(count: items.count)
                    Rule()
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(items) { item in
                                    row(item, selected: item.id == current?.id, in: window)
                                        .id(item.id)
                                }
                            }
                        }.onChange(of: current?.id, initial: true) { _, id in
                            if let id { reader.scrollTo(id) }
                        }
                        .onMoveCommand { direction in
                            guard direction == .up || direction == .down,
                                  let i = items.firstIndex(where: { $0.id == current?.id }) else { return }
                            let next = i + (direction == .up ? -1 : 1)
                            if items.indices.contains(next) { selection = items[next].id }
                        }
                    }
                }.frame(width: (geometry.size.width - 12) * 0.40).posCanvas()
                Group {
                    if let current {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 15) {
                                if let track = current.track {
                                    dossier(current, track)
                                } else if let entry = current.saved {
                                    saved(entry)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 25).padding(.vertical, 22)
                        }.id(current.id + "/" + owner.readingLens.key)
                    } else {
                        empty
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).posCanvas()
            }
        }.tint(TimelinePlot.ink)
    }

    private func tools(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if profile {
                    POSSegments(labels: [String(localized: "本人"), String(localized: "其他人")], selected: category == .profile ? 0 : 1,
                                width: 61, onPaper: true) { index in
                        owner.memoryTab = .manual(index == 0 ? .profile : .person)
                    }
                } else if category == .cognition {
                    Button(String(localized: "知识库")) { owner.memoryTab = .knowledge }
                    Text(MemoryTab.manual(.cognition).title).font(.posControl.weight(.semibold))
                } else {
                    Text(category == .project ? String(localized: "项目与线索") : String(localized: "目标与意向"))
                        .font(.posTitle)
                }
                Text("\(count)").font(.posControl.monospacedDigit()).foregroundStyle(Color.muted)
                Spacer(minLength: 0)
                if let explore {
                    Button(String(localized: "从原件发现"), action: explore).buttonStyle(.plain)
                        .font(.posControl).foregroundStyle(TimelinePlot.ink)
                }
            }.frame(height: 28)
            HStack(spacing: 10) {
                MemorySearchField(title: category.searchTitle, query: $query, findFocus: owner.memoryFindFocus)
                if readingRange != nil {
                    Menu {
                        Button(String(localized: "全部主题")) { onlyActive = false }
                        Button(String(localized: "仅看本期有变化的主题")) { onlyActive = true }
                    } label: {
                        HStack(spacing: 4) {
                            Text(onlyActive ? String(localized: "本期") : String(localized: "全部")).font(.posControl)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func row(_ item: Topic, selected: Bool, in window: DateInterval) -> some View {
        Button { selection = item.id } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    Text(verbatim: item.label).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? TimelinePlot.ink : POS.posTextMain).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(item.date, format: .dateTime.year().month().day()).font(.posTime).foregroundStyle(Color.muted)
                }
                if !item.text.isEmpty {
                    Text(verbatim: item.text).font(.posControl).lineLimit(2).lineSpacing(3)
                        .multilineTextAlignment(.leading).foregroundStyle(POS.posTextSecond)
                }
                HStack(spacing: 8) {
                    Text(item.saved != nil ? String(localized: "已保存") : item.state)
                        .font(.posMeta).foregroundStyle(TimelinePlot.ink)
                    Spacer()
                    if item.occurrences > 1 {
                        let bars = item.pulse(in: window)
                        if bars.contains(where: { $0 > 0 }) {
                            MemoryPulse(bars: bars).frame(width: 86, height: 14)
                        }
                        Text(String(localized: "\(item.occurrences.formatted()) 条")).font(.posMeta).foregroundStyle(Color.muted)
                    } else if let source = item.track?.steps.first?.refs.first?.agent {
                        Text(verbatim: source).font(.posMeta).foregroundStyle(Color.muted)
                    }
                }
            }
            .padding(.vertical, 13).padding(.horizontal, 18)
            .background(selected ? TimelinePlot.tint : Color.clear)
            .overlay(alignment: .leading) { if selected { TimelinePlot.ink.frame(width: 3) } }
            .overlay(alignment: .bottom) { Rule() }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func label(_ name: String, _ state: String, _ date: Date) -> some View {
        HStack(spacing: 9) {
            Text(verbatim: name).font(.posControl.weight(.semibold)).foregroundStyle(TimelinePlot.ink)
            Text(state).font(.posMeta).foregroundStyle(POS.posTextSecond)
            Spacer()
            Text(date, format: .dateTime.year().month().day()).font(.posTime).foregroundStyle(Color.muted).fixedSize()
        }
    }

    @ViewBuilder private func dossier(_ item: Topic, _ track: Track) -> some View {
        let last = track.steps.first!
        let span = readingRange
        let ranged = span?.isSingleCalendarDay == false
        let historyID = item.id + "/" + owner.readingLens.key
        let path = track.path(in: fullHistory == historyID ? nil : span)
        label(item.label, item.state, last.date)
        Text(verbatim: last.title).font(.system(size: 22, weight: .semibold))
            .lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if !last.summary.isEmpty && last.summary != last.title {
            Text(verbatim: last.summary).font(.posReading).lineSpacing(6).foregroundStyle(POS.posTextSecond)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let span, last.date < span.start {
            Text(ranged ? String(localized: "这段时间没有新的记录，沿用此前的判断。") : String(localized: "当天没有新记录，沿用此前的判断。"))
                .font(.posControl).foregroundStyle(Color.muted)
        }
        if !last.refs.isEmpty {
            MemoryEvidence(owner: owner, step: last, stage: "", current: true)
        }
        if track.steps.count > 1 {
            Rule()
            HStack {
                Text(ranged && fullHistory != historyID ? String(localized: "这段时间的变化") : String(localized: "此前的记录")).font(.posTitle)
                Spacer()
                if path.count < track.steps.count || fullHistory == historyID {
                    Button(fullHistory == historyID ? String(localized: "只看所选时段") : String(localized: "查看全部经过")) {
                        fullHistory = fullHistory == historyID ? nil : historyID
                    }.buttonStyle(.plain).font(.posControl).foregroundStyle(TimelinePlot.ink)
                }
            }
            ForEach(path.dropFirst()) { step in
                let baseline = ranged && fullHistory != historyID && step.date < (span?.start ?? .distantPast)
                MemoryEvidence(owner: owner, step: step, stage: baseline ? String(localized: "期初") : "", current: false)
            }
        }
    }

    @ViewBuilder private func saved(_ entry: MemoryEntry) -> some View {
        let fact = entry.latest
        label(String(localized: "已保存"), fact.displayState, fact.savedAt ?? fact.date)
        Text(verbatim: fact.name).font(.system(size: 22, weight: .semibold)).textSelection(.enabled)
        if !fact.summary.isEmpty { Text(verbatim: fact.summary).font(.posReading).lineSpacing(5).textSelection(.enabled) }
        if let period = fact.horizon { Text(period.title).font(.posControl).foregroundStyle(TimelinePlot.ink) }
        ForEach([entry.category.focus, entry.category.context, entry.category.pending].indices, id: \.self) { i in
            let value = [fact.focus, fact.context, fact.pending][i]
            if !value.isEmpty {
                Text([entry.category.focus, entry.category.context, entry.category.pending][i])
                    .font(.posControl).foregroundStyle(Color.muted)
                Text(verbatim: value).font(.posReading).lineSpacing(5).textSelection(.enabled)
            }
        }
        if let span = readingRange, MemoryPeriod(entry, during: span).revisionCount > 0 {
            MemoryPeriodSummary(entry: entry, interval: span)
        }
        Button(owner.memoryAsOf == nil ? String(localized: "完整记录与编辑") : String(localized: "查看历史记录")) { select(entry) }
            .buttonStyle(POSChoice())
    }

    private var empty: some View {
        VStack(spacing: 14) {
            if owner.sessionReadingStore.loading { ProgressView().controlSize(.small) }
            else if !query.isEmpty {
                Text(String(localized: "没有匹配的记录"))
                Button(String(localized: "清除搜索")) { query = "" }
            } else if onlyActive && readingRange != nil {
                Text(String(localized: "这一段没有新记录"))
                Button(String(localized: "查看全部主题")) { onlyActive = false }
            } else if readingRange != nil {
                Text(String(localized: "截至这一天，没有可核对的记录"))
                Button(String(localized: "回到最新"), action: owner.showCurrentMemory)
            } else {
                Text(category.emptyTitle).font(.posSection)
                Text(category.prompt).foregroundStyle(Color.muted)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MemoryPulse: View {
    let bars: [Int]
    var body: some View {
        Canvas { context, size in
            let high = Double(max(1, bars.max() ?? 0))
            let pitch = size.width / 32
            for (i, value) in bars.enumerated() {
                let h = value > 0 ? 5 + Double(value) / high * (size.height - 5) : 2
                let rect = CGRect(x: Double(i) * pitch, y: size.height - h, width: pitch - 1, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(value == 0 ? POS.posLineStrong : TimelinePlot.ink.opacity(0.8)))
            }
        }.accessibilityHidden(true)
    }
}

private struct MemoryEvidence: View {
    let owner: PersonModel
    let step: SessionReadings.Change
    let stage: String
    let current: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !current {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 9) {
                        Circle().fill(Color(po: 0x9AB7AB)).frame(width: 7, height: 7)
                        Text(step.date, format: .dateTime.year().month().day()).font(.posTime).foregroundStyle(Color.muted)
                        if !stage.isEmpty { Text(stage).font(.posMeta).foregroundStyle(TimelinePlot.ink) }
                        Spacer()
                        Text(expanded ? String(localized: "收起") : String(localized: "看原话")).font(.posControl).foregroundStyle(TimelinePlot.ink)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Text(verbatim: step.title).font(.posReading.weight(.medium)).lineSpacing(4)
                    .textSelection(.enabled)
                if expanded && !step.summary.isEmpty && step.summary != step.title {
                    Text(verbatim: step.summary).font(.posReading).foregroundStyle(POS.posTextSecond).lineSpacing(5)
                }
            }
            if current || expanded {
                ForEach(expanded ? step.refs[...] : step.refs.suffix(1)) { ref in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            Text(verbatim: String(localized: "\(ref.agent) · 我的原话")).foregroundStyle(Color.muted)
                            Text(ref.date, format: .dateTime.month().day().hour().minute())
                                .font(.posTime).foregroundStyle(Color.muted)
                            Spacer()
                            Button(String(localized: "查看原件")) { owner.open(ref.originalID, attachment: false, citation: ref) }
                                .buttonStyle(.plain).foregroundStyle(TimelinePlot.ink)
                        }.font(.posControl)
                        Text(verbatim: ref.quote).font(.posReading).lineSpacing(5)
                            .lineLimit(expanded || ref.quote.count <= 105 ? nil : 3).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(14).background(Color(po: 0xF2F7F5), in: RoundedRectangle(cornerRadius: 9))
                }
            }
            if current && (step.refs.count > 1 || (step.refs.last?.quote.count ?? 0) > 105) {
                Button(expanded ? String(localized: "收起原话") : step.refs.count > 1 ? String(localized: "展开全部 \(step.refs.count.formatted()) 条原话") : String(localized: "展开原话")) {
                    expanded.toggle()
                }.buttonStyle(.plain).foregroundStyle(TimelinePlot.ink).font(.posControl)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
