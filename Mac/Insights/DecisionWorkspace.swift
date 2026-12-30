import SwiftUI

struct DecisionTopic: Decodable, Identifiable, Sendable {
    struct Event: Decodable, Sendable {
        let source, name, title, quote, label, heading, detail, actor: String
        let offset: Int
        let at: Double
        let original: String?
        var date: Date { Date(timeIntervalSince1970: at) }
        var day: String { String(Dates.day(date).suffix(5)).replacingOccurrences(of: "-", with: "/") }
        var displayActor: String { ReviewUtterance.displayName(actor) }
        var citation: DecisionCitation {
            DecisionCitation(id: source, title: title, source: name, at: at, offset: offset, original: original, anchor: quote)
        }
    }
    struct Goal: Decodable, Sendable {
        let test, result: String
        let event: Int
        let state: State
        enum State: String, Decodable, Sendable {
            case known, partial, missing
            var title: String {
                switch self {
                case .known: return String(localized: "已有证据")
                case .partial: return String(localized: "部分支持")
                case .missing: return String(localized: "待验证")
                }
            }
            var symbol: String {
                switch self {
                case .known: return "checkmark.circle.fill"
                case .partial: return "circle.lefthalf.filled"
                case .missing: return "circle.dashed"
                }
            }
            var color: Color {
                switch self {
                case .known: return POS.posTextSuccess
                case .partial: return POS.posTextWarning
                case .missing: return .muted
                }
            }
        }
    }
    struct Shift: Decodable, Sendable {
        let before, after, reason, boundary: String
        let focus: Int?
    }
    struct Fork: Decodable, Sendable {
        let prompt, first, second, actual, alternative, test: String
    }
    struct Score: Decodable, Sendable {
        let name: String
        let direct, reviewed, count: Int
    }
    let id, project, name, title, summary, aim, next: String
    let terms: [String]
    let pivot: Int
    let events: [Event]
    let goals: [Goal]
    let shift: Shift
    let fork: Fork
    let scores: [Score]?
    let scoreEvent: Int?

    var valid: Bool {
        events.count >= 2 && events.count <= 6 && pivot >= 0 && pivot + 1 < events.count &&
        events.indices.contains(scoreEvent ?? 0) && events.indices.contains(shift.focus ?? events.count - 1) && !goals.isEmpty && goals.allSatisfy { events.indices.contains($0.event) }
    }
}

struct DecisionCitation: Identifiable {
    let id, title, source: String
    let at: Double
    let offset: Int
    let original: String?
    let anchor: String
    var excerpt: String {
        guard WorkerSource(rawValue: source)?.isChat == false else { return anchor }
        return anchor.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum DecisionLens: String, CaseIterable {
    case path = "项目演进", change = "认知变化", goals = "目标与结果", replay = "反事实复盘"

    var title: String {
        switch self {
        case .path: String(localized: "项目演进")
        case .change: String(localized: "认知变化")
        case .goals: String(localized: "目标与结果")
        case .replay: String(localized: "反事实复盘")
        }
    }
}

struct DecisionWorkspace: View {
    @ObservedObject var model: TimeStories
    let open: (String) -> Void
    private var selectedLens: Int { model.reviewLens }
    private var selection: String { model.reviewSelection }
    @State private var query = ""
    @State private var topics = [DecisionTopic]()
    @State private var loadedStamp: String?
    @State private var retry = 0
    @State private var failed = false
    @State private var loading = true
    @State private var related: DecisionTopic?
    @State private var citation: DecisionCitation?
    @FocusState private var finding: Bool

    private var lens: DecisionLens {
        DecisionLens.allCases.indices.contains(selectedLens) ? DecisionLens.allCases[selectedLens] : .path
    }
    private var filtered: [DecisionTopic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return topics }
        return topics.filter { t in
            ([t.name, t.project, t.title, t.summary, t.aim] + t.terms + t.events.map(\.heading))
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
    var body: some View {
        VStack(spacing: 12) {
            POSPageHeader(String(localized: "洞察")) {
                POSSegments(labels: DecisionLens.allCases.map(\.title), selected: selectedLens, width: 102) {
                    model.reviewLens = $0
                }
            } actions: {
                POSIconButton(symbol: "arrow.clockwise", label: String(localized: "重新核对出处")) {
                    model.refresh()
                    retry += 1
                }
            }
            if let stamp = model.stamp, stamp == loadedStamp, !topics.isEmpty {
                POSSplitView {
                    directory
                } detail: {
                    if let topic = filtered.first(where: { $0.id == selection }) ?? filtered.first {
                        DecisionReading(topic: topic, lens: lens, cite: { citation = $0 }, more: { related = topic })
                            .id(topic.id + lens.rawValue)
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .sheet(item: $citation) { item in
                    DecisionOriginal(citation: item, stamp: stamp) { id in citation = nil; open(id) }
                }
                .sheet(item: $related) { topic in
                    DecisionMatches(topic: topic, stamp: stamp) { id in related = nil; open(id) }
                }
            } else {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity).posCanvas()
            }
        }
        .onChange(of: model.reviewFindFocus) { _, _ in finding = true }
        .task(id: "\(model.stamp ?? "")/\(retry)") { await load() }
    }

    @ViewBuilder private var empty: some View {
        if failed || model.failed {
            ContentUnavailableView {
                Label(String(localized: "暂时无法核对资料"), systemImage: "arrow.clockwise")
            } actions: { Button(String(localized: "重新检查")) { model.refresh(); retry += 1 }.buttonStyle(POSChoice()) }
        } else if loading || model.stamp == nil {
            ProgressView(String(localized: "正在核对本机资料")).controlSize(.small)
        } else {
            ContentUnavailableView(String(localized: "暂无可回顾的议题"), systemImage: "rectangle.stack",
                                   description: Text(String(localized: "本机还没有整理好的洞察，或相关原件已更改。")))
        }
    }

    private func load() async {
        citation = nil
        related = nil
        failed = false
        loading = true
        topics = []
        loadedStamp = nil
        guard let stamp = model.stamp else { return }
        do {
            let reply = try await StoryWorker.call("reviews")
            guard !Task.isCancelled, stamp == model.stamp else { return }
            loading = false
            if reply.status == "unavailable" { return }
            guard reply.status == "ready", stamp == reply.stamp else {
                failed = true
                model.refresh()
                return
            }
            topics = (reply.reviews ?? []).filter(\.valid)
            loadedStamp = stamp
        } catch { if !Task.isCancelled { failed = true; loading = false } }
    }

    private var directory: some View {
        VStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
                TextField(String(localized: "搜索项目或议题"), text: $query).textFieldStyle(.plain).focused($finding)
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清空搜索")) { query = "" }
                }
            }.font(.posControl).padding(.horizontal, 10).frame(height: 32)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: 9))
            ScrollView {
                let groups = filtered.reduce(into: [String]()) { if !$0.contains($1.project) { $0.append($1.project) } }
                let active = filtered.first(where: { $0.id == selection })?.id ?? filtered.first?.id
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.self) { group in
                        Text(group).font(.posMeta.weight(.medium)).foregroundStyle(Color.muted)
                            .padding(.leading, 12).padding(.top, 9).padding(.bottom, 3)
                        ForEach(filtered.filter { $0.project == group }) { t in
                            Button {
                                model.reviewSelection = t.id
                                finding = false
                            } label: {
                                HStack {
                                    Text(t.name).font(.posReading).lineLimit(1)
                                    Spacer(minLength: 5)
                                    Text(t.events.last?.day ?? "").font(.posTime)
                                        .foregroundStyle(t.id == active ? Color.iris : .muted)
                                }.padding(.horizontal, 12).frame(height: 36)
                                    .contentShape(Rectangle()).posSelection(t.id == active)
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(t.id == active ? .isSelected : [])
                        }
                    }
                }
            }
            Rule()
            HStack {
                Text(String(localized: "\(filtered.count.formatted()) 个议题"))
                Spacer()
                Text(String(localized: "本机整理"))
            }.font(.posMeta).foregroundStyle(Color.muted).padding(.horizontal, 10)
        }
    }
}

struct DecisionReading: View {
    let topic: DecisionTopic
    let lens: DecisionLens
    let cite: (DecisionCitation) -> Void
    let more: () -> Void
    @State private var selected: Int?
    @State private var choice: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var index: Int { selected ?? topic.events.count - 1 }
    private var blind: Bool { lens == .replay && choice == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 7) {
                    Text(topic.project).foregroundStyle(Color.iris)
                    Text("·")
                    Text(blind ? String(localized: "回到 \(Dates.day(topic.events[topic.pivot].date))") :
                            "\(Dates.day(topic.events[0].date))  –  \(Dates.day(topic.events.last!.date))")
                    Spacer()
                    if !blind {
                        Button(action: more) {
                            HStack(spacing: 4) {
                                Text(String(localized: "相关原件"))
                                Image(systemName: "arrow.up.right")
                            }.foregroundStyle(Color.iris)
                        }.buttonStyle(.plain).help(String(localized: "按议题关键词查找更多本机原件"))
                    }
                }.font(.posMeta).foregroundStyle(Color.muted)
                VStack(alignment: .leading, spacing: 9) {
                    Text(lens == .replay ? topic.fork.prompt : topic.title)
                        .font(.system(size: 23, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    if lens != .replay {
                        Text(lens == .goals ? topic.aim : topic.summary)
                            .font(.posReading).foregroundStyle(Color.hint).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                switch lens {
                case .path:
                    DecisionPath(topic: topic, selected: index) { i in
                        withAnimation(reduce ? nil : .easeInOut(duration: 0.18)) { selected = i }
                    }
                    event(index)
                    conclusion(String(localized: "接下来核对"), topic.next)
                case .change:
                    DecisionShift(topic: topic, cite: cite)
                    conclusion(String(localized: "变化的线索"), topic.shift.reason)
                    conclusion(String(localized: "仍需区分"), topic.shift.boundary)
                    evidence
                case .goals:
                    DecisionGoals(topic: topic, cite: cite)
                    conclusion(String(localized: "下一步"), topic.next)
                case .replay:
                    DecisionReplay(topic: topic, choice: $choice, cite: cite)
                    if choice != nil {
                        evidence
                    }
                }
            }.frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
                .padding(.bottom, 12)
        }
    }

    private func conclusion(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.posMeta.weight(.medium)).foregroundStyle(Color.iris)
            Text(text).font(.posReading).lineSpacing(4).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var evidence: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rule()
            Text(String(localized: "核对出处")).font(.posMeta).foregroundStyle(Color.muted)
            ForEach(topic.events.indices, id: \.self) { i in
                DecisionLink(event: topic.events[i], cite: cite)
            }
        }
    }
    private func event(_ i: Int) -> some View {
        let e = topic.events[i]
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(e.heading).font(.posSection)
                Spacer()
                Text("\(i + 1) / \(topic.events.count)").font(.posTime).foregroundStyle(Color.muted)
            }
            Text(e.detail).font(.posReading).lineSpacing(4).textSelection(.enabled)
            DecisionQuote(event: e, cite: cite)
        }
    }
}
