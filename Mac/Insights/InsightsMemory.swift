import SwiftUI
import UniformTypeIdentifiers

private typealias Palette = POInsightPalette

enum Perspective: String, Codable, CaseIterable {
    case project, goal, person, cognition, profile, idea, change
    // Preserve historical wire values and the meaning of their original form fields.
    static let visible: [Self] = [.project, .goal, .person, .cognition, .profile]
    var tab: Self { self == .idea || self == .change ? .cognition : self }
    var name: String {
        switch self {
        case .project: return "项目"
        case .goal: return "目标"
        case .person: return "人物"
        case .cognition: return "认知"
        case .profile: return "画像"
        case .idea: return "想法"
        case .change: return "我的变化"
        }
    }
    var noun: String { self == .change ? "变化" : name }
    var icon: String {
        switch self {
        case .project: return "square.2.layers.3d"
        case .goal: return "scope"
        case .person: return "person"
        case .cognition: return "lightbulb"
        case .profile: return "person.crop.circle"
        case .idea: return "lightbulb"
        case .change: return "arrow.triangle.branch"
        }
    }
    var color: Color {
        switch self {
        case .project: return Palette.lilac
        case .goal: return Palette.mint
        case .person: return Palette.sky
        case .cognition: return Palette.honey
        case .profile: return Palette.peach
        case .idea: return Palette.honey
        case .change: return Palette.peach
        }
    }
    var states: [String] {
        switch self {
        case .project: return ["仍在讨论","已经定下","正在进行","已搁置","已完成"]
        case .goal: return ["想尝试","计划中","已开始","已暂停","已达成"]
        case .person: return ["有过交流","合作中","保持联系","待确认"]
        case .cognition: return ["我的想法","仍在推敲","目前认同","不再认同"]
        case .profile: return ["本人自述","阶段偏好","已修正"]
        case .idea: return ["看到的观点","我的想法","仍在考虑","我认同","我不认同"]
        case .change: return ["观察中","已确认","已修正"]
        }
    }
    var focus: String {
        switch self {
        case .project: return "当前决定或进展"
        case .goal: return "想做到什么"
        case .person: return "共同经历"
        case .cognition: return "当前判断与适用条件"
        case .profile: return "当前角色或偏好"
        case .idea: return "观点或想法"
        case .change: return "现在的看法"
        }
    }
    var context: String {
        switch self {
        case .project: return "当时为什么这样定"
        case .goal: return "已有的行动"
        case .person: return "如何认识的"
        case .cognition: return "依据和反例"
        case .profile: return "适用范围与时间"
        case .idea: return "判断依据"
        case .change: return "之前的看法"
        }
    }
    var pending: String {
        switch self {
        case .project, .idea: return "仍待确定"
        case .goal: return "下一步"
        case .person: return "下次交流"
        case .cognition: return "什么会改变判断"
        case .profile: return "例外"
        case .change: return "改变的原因"
        }
    }
    var prompt: String {
        switch self {
        case .project: return "上一次做了什么决定？当时是怎么想的？"
        case .goal: return "想做到什么？下一步打算从哪里开始？"
        case .person: return "记下你们怎么认识的，还有下次想聊的事。"
        case .cognition: return "最近有什么事，让你改变了看法？"
        case .profile: return "哪些习惯和偏好，最能描述现在的你？"
        case .idea: return "区分看到的观点和自己的判断。"
        case .change: return "对照之前和现在的想法。"
        }
    }
    var titleLabel: String {
        switch self {
        case .project: return "项目名称"
        case .goal: return "目标名称"
        case .person: return "姓名"
        case .profile: return "画像主题"
        case .cognition, .idea, .change: return "主题"
        }
    }
    var titleExample: String {
        switch self {
        case .project: return "例如，家庭相册"
        case .goal: return "例如，跑完第一次半马"
        case .person: return "姓名或昵称"
        case .profile: return "例如，我习惯的工作节奏"
        case .cognition, .idea, .change: return "例如，怎样才算休息好"
        }
    }
}

struct InsightFact: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    var name = ""
    var summary = ""
    var state: String
    var focus = ""
    var context = ""
    var pending = ""
    var links: [POReference] = []
    var horizon: GoalHorizon?
    var relations: [ContextRelation]?
    var savedAt: Date?
    var completedStep: String?
    var trail: MemoryTrail?
    var interpretation: String?
    var citationCount: Int?
    var isValid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct MemoryEntry: Identifiable, Codable {
    let id: UUID
    let category: Perspective
    var latest: InsightFact
    var prior: [InsightFact] = []

    init(_ category: Perspective) {
        id = UUID()
        self.category = category
        latest = InsightFact(state: category.states[0])
    }
    func corrected(_ fact: InsightFact, savedAt: Date = Date()) -> Self {
        if latest == fact { return self }
        var copy = self
        if latest.isValid { copy.prior.insert(latest, at: 0) }
        copy.latest = fact
        copy.latest.id = UUID()
        copy.latest.savedAt = savedAt
        if !fact.pending.isEmpty { copy.latest.completedStep = nil }
        copy.latest.name = fact.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }
}

enum MemoryTab: Equatable {
    case stories, insights, manual(Perspective), knowledge

    static let all: [Self] = [.stories, .insights] + Perspective.visible.map(Self.manual) + [.knowledge]
    var title: String {
        switch self {
        case .stories: "主线"
        case .insights: "洞察"
        case .manual(let category): category.name
        case .knowledge: "知识"
        }
    }
}

extension PersonModel {
    func openMemoryInsights() {
        memoryTab = .insights
        route(.memory)
    }

    func findInMemory() {
        switch memoryTab {
        case .stories: timeStories.findFocus += 1
        case .insights: timeStories.reviewFindFocus += 1
        case .knowledge: knowledge.findFocus += 1
        case .manual: memoryFindFocus += 1
        }
    }
}

@MainActor
struct InsightsMemoryView: View {
    static let tabs = MemoryTab.all.map(\.title)
    static func tabWidth(compact: Bool) -> CGFloat { compact ? 54 : 68 }
    @ObservedObject private var owner: PersonModel
    private var manualSearchFocus: Int { owner.memoryFindFocus }
    @ObservedObject private var timeStories: TimeStories
    private var tab: MemoryTab { owner.memoryTab }
    @ObservedObject private var knowledge: KnowledgeShelf
    private let search: POInsightSearch
    private let open: (String) -> Void
    @ObservedObject private var file: POInsightFile<[MemoryEntry]>
    private var category: Perspective {
        if case .manual(let value) = tab { return value }
        return .project
    }
    @State private var selections = [Perspective: UUID]()
    @State private var editing: MemoryEntry?
    @State private var preview: MemorySnapshot?
    @State private var previewError: String?
    @State private var reviewingFolder = false
    @State private var compactActions = false
    @State private var insightReload = 0
    @State private var removing: MemoryEntry?
    @State private var scopes = [Perspective: MemoryScope]()
    @State private var importing = false
    @State private var query = ""

    init(m: PersonModel, file: POInsightFile<[MemoryEntry]>, search: @escaping POInsightSearch, open: @escaping (String) -> Void) {
        owner = m
        timeStories = m.timeStories
        knowledge = m.knowledge
        self.file = file
        self.search = search
        self.open = open
    }

    @State private var pastOnly = false

    private var past: Bool {
        if case .manual = tab { return pastOnly && !discovering && owner.memoryLens.interval != nil }
        return false
    }

    private var context: PersonalContext {
        PersonalContext(file.value, knownAt: past ? owner.memoryLens.interval?.end : nil)
    }

    private func matching(_ context: PersonalContext) -> [MemoryEntry] {
        guard case .manual(let category) = tab else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let inScope = owner.memoryLens.matcher()
        return context.entries.filter {
            let f = $0.latest
            return $0.category.tab == category && inScope($0) && (term.isEmpty ||
                [f.name, f.summary, f.state, f.focus, f.context, f.pending].contains { $0.localizedStandardContains(term) }
                || f.links.contains { $0.title.localizedStandardContains(term) })
        }
    }

    /// Suggested material is a separate reading of current originals. Saving it always takes an explicit edit.
    private var facet: MemoryFacet? {
        guard case .manual(let category) = tab,
              let facet = MemoryFacet(category, stats: timeStories.stats) else { return nil }
        return facet
    }

    private var scope: MemoryScope {
        guard let facet else { return .saved }
        if let chosen = scopes[category], chosen != .history || facet.hasHistory { return chosen }
        if category == .goal { return .discovered }
        return file.value.contains { $0.category.tab == category } ? .saved : .discovered
    }

    private var discovering: Bool { scope != .saved }
    private var scopeSelection: Binding<MemoryScope> {
        Binding(get: { scope }, set: { value in
            query = ""
            scopes[category] = value
        })
    }

    private func add(_ kind: Perspective, parent: MemoryEntry? = nil, scale: MemoryScale? = nil) {
        var value = MemoryEntry(kind)
        let lens = owner.memoryLens
        if lens.scale != .all && kind != .goal { value.latest.date = lens.anchor }
        if kind == .goal, let scale = scale ?? (lens.scale == .all ? nil : lens.scale) {
            var anchor = lens.anchor
            if let parentPeriod = parent?.latest.horizon, !parentPeriod.lens.includes(anchor) { anchor = parentPeriod.anchor }
            value.latest.horizon = GoalHorizon(scale: scale, anchor: anchor)
        }
        if let parent { value.latest.relations = [ContextRelation(kind: .partOf, target: parent.id)] }
        editing = value
    }

    private func select(_ entry: MemoryEntry) {
        query = ""
        scopes[entry.category.tab] = .saved
        selections[entry.category.tab] = entry.id
        owner.memoryTab = .manual(entry.category.tab)
        if !owner.memoryLens.matches(entry) {
            owner.memoryLens = entry.latest.horizon?.lens ?? MemoryLens(anchor: entry.latest.date)
        }
    }

    private func prepare(_ value: MemoryEntry) {
        importing = true
        editing = value
    }

    var body: some View {
        ZStack {
            if file.loaded { workspace }
            else { ProgressView("正在读取记忆").controlSize(.small) }
        }
        .onAppear { timeStories.opened(owner) }
        .task { await file.loadIfNeeded() }
    }

    private var workspace: some View {
        let context = context
        let matches = matching(context)
        let active = matches.first { $0.id == selections[category] } ?? matches.first
        let showsDirectory = active != nil || !query.isEmpty || facet != nil || owner.memoryLens.scale != .all
        return VStack(spacing: POS.posSpace12) {
            header(showsDirectory: showsDirectory)
                .onGeometryChange(for: Bool.self) { $0.size.width < 940 } action: { compactActions = $0 }
            MemoryAxis(lens: $owner.memoryLens, model: timeStories, entries: context.entries, historical: past,
                       selected: active?.id, select: select, open: open)
            switch tab {
            case .knowledge:
                KnowledgeCardCollection(shelf: knowledge, lens: owner.memoryLens)
            case .stories:
                TimeStoriesView(model: timeStories, open: open, compose: { owner.compose() },
                                connect: { owner.route(.sources) }, prepare: prepare, lens: owner.memoryLens)
            case .insights:
                ContextInsightsView(owner: owner, model: timeStories, reload: insightReload, open: open, prepare: prepare)
            case .manual(let kind):
                if let facet, discovering {
                    TimeStoriesView(model: timeStories, open: open, compose: { owner.compose() },
                                    connect: { owner.route(.sources) }, prepare: prepare,
                                    facet: facet, scopeSelection: scopeSelection, findFocus: manualSearchFocus, lens: owner.memoryLens)
                        .id(kind.rawValue + "/" + scope.rawValue)
                } else {
                    POSSplitView(showsDirectory: showsDirectory) {
                        directory(entries: matches, active: active)
                    } detail: {
                        if let active {
                            detail(active, context: context).id(active.latest.id)
                        } else {
                            emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }.id(kind)
                }
                if let issue = file.issue { Text(issue).foregroundStyle(POS.posTextDanger).padding(.bottom, 16) }
            }
        }
        .onChange(of: owner.memoryLens.scale) { _, next in if next == .all { pastOnly = false } }
        .onChange(of: tab) { _, _ in
            query = ""
        }
        .foregroundStyle(Palette.ink).tint(Palette.violet)
        .sheet(item: $preview) { data in
            MemorySnapshotView(snapshot: data, close: { preview = nil }) { card in
                preview = nil
                owner.open("knowledge:" + card)
            }
            .frame(minWidth: 790, idealWidth: 950, minHeight: 520, idealHeight: 680)
        }
        .alert("无法打开记忆预览", isPresented: Binding(get: { previewError != nil },
            set: { if !$0 { previewError = nil } })) {
            Button("好") { previewError = nil }
        } message: { Text(previewError ?? "") }
        .sheet(isPresented: $reviewingFolder) { FolderReview() }
        .sheet(item: $editing, onDismiss: { importing = false }) { draft in
            MemoryEditor(original: draft, importing: importing, records: file.value, search: search) { revised in
                if let issue = PersonalContext(file.value).validate(revised) { return issue }
                guard file.save([revised] + file.value.filter { $0.id != revised.id }) else { return file.issue }
                select(revised)
                return nil
            }
        }
        .alert("删除这条记忆？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                file.save(PersonalContext(file.value).removing(item.id))
            }
        } message: { _ in Text("这条记忆及其修订记录会从本机移除。已关联的原件会保留。") }
    }

    private func header(showsDirectory: Bool) -> some View {
        POSPageHeader(SectionID.memory.rawValue) {
            POSSegments(labels: Self.tabs, selected: MemoryTab.all.firstIndex(of: tab) ?? 0,
                        width: Self.tabWidth(compact: compactActions)) { index in
                owner.memoryTab = MemoryTab.all[index]
            }
        } actions: {
            HStack(spacing: POS.posSpace8) {
                switch tab {
                case .stories:
                    POSIconButton(symbol: "arrow.clockwise", label: "核对主线来源") { timeStories.refresh() }
                case .insights:
                    POSIconButton(symbol: "arrow.clockwise", label: "重新核对原件") {
                        timeStories.refresh()
                        insightReload += 1
                    }
                case .knowledge:
                    KnowledgeCardActions(shelf: knowledge).disabled(knowledge.outline != nil)
                case .manual(let category):
                    if showsDirectory && !past {
                        Button { add(category) } label: {
                            Label("添加" + category.noun, systemImage: "plus")
                        }.buttonStyle(POSChoice())
                    }
                }
                Menu {
                    Button("整理文件夹", systemImage: "folder.badge.plus") { reviewingFolder = true }
                    Button("打开记忆预览…", systemImage: "doc.text.magnifyingglass", action: openPreview)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.posTitle)
                        .frame(width: POS.posSizeBadge, height: POS.posSizeBadge).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("更多记忆操作").help("整理文件夹或打开记忆预览")
            }
        }
    }

    private func openPreview() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "只读查看记忆快照。不会写入本机记忆。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { preview = try MemorySnapshot.read(url) }
        catch { previewError = "请选择包含实体、陈述与来源的有效快照。" }
    }

    private func directory(entries: [MemoryEntry], active: MemoryEntry?) -> some View {
        VStack(spacing: POS.posSpace12) {
            if let facet { MemoryScopePicker(facet: facet, selection: scopeSelection) }
            if owner.memoryLens.scale != .all {
                Picker("显示版本", selection: $pastOnly) {
                    Text("最新状态").tag(false)
                    Text("截至当时").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                    .help("截至当时只显示这段时间结束前已保存的版本。缺少保存时间的旧版不参与回看。")
            }
            MemorySearchField(title: "查找" + category.noun, query: $query, findFocus: manualSearchFocus)
            ScrollViewReader { proxy in
                POSDirectoryRows {
                    if category == .goal {
                        let groups = Dictionary(grouping: entries) { $0.latest.horizon?.scale }
                        ForEach(MemoryScale.allCases.map(Optional.some) + [nil], id: \.self) { scale in
                            if let group = groups[scale] {
                                Text(scale?.goalLabel ?? "未定周期").font(.posMeta).foregroundStyle(Color.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, POS.posSpace12)
                                    .padding(.top, POS.posSpace8)
                                ForEach(group) { item in directoryRow(item, selected: item.id == active?.id) }
                            }
                        }
                    } else {
                        ForEach(entries) { item in directoryRow(item, selected: item.id == active?.id) }
                    }
                }
                .onChange(of: active?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func directoryRow(_ item: MemoryEntry, selected: Bool) -> some View {
        let fact = item.latest
        let excerpt = fact.horizon?.lens.title ?? (fact.summary.isEmpty ? fact.focus : fact.summary)
        let dates = [fact.date] + fact.links.map(\.date) + item.prior.map(\.date)
        let matched = dates.filter(owner.memoryLens.includes).max() ?? fact.horizon?.anchor ?? fact.date
        return Button {
            selections[category] = item.id
        } label: {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                HStack(spacing: POS.posSpace8) {
                    Text(verbatim: fact.name).font(.posControl.weight(.medium))
                    Spacer(minLength: 0)
                    Text(matched, format: .dateTime.month().day())
                        .font(.posTime).foregroundStyle(Palette.muted).fixedSize()
                }
                HStack(spacing: POS.posSpace8) {
                    Text(verbatim: fact.state)
                        .foregroundStyle(selected ? Palette.violet : POS.posTextSecond)
                        .layoutPriority(1)
                    if !excerpt.isEmpty {
                        Text(verbatim: excerpt).foregroundStyle(Palette.muted)
                    }
                }.font(.posMeta)
            }
            .lineLimit(1)
            .padding(.horizontal, POS.posSpace12)
            .frame(height: POS.posSizeEntry)
            .posSelection(selected, sliding: true)
        }
        .buttonStyle(POSNavigationButton())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if !past {
                Button("编辑") { editing = item }
                Button("删除", role: .destructive) { removing = item }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: POS.posSpace16) {
            if past && query.isEmpty {
                Text("这段时间没有可核对的版本").font(.posSection)
                Text("旧记录缺少保存时间时，仅能在最新状态中查看。").font(.posBody).foregroundStyle(Palette.muted)
                Button("查看最新状态") { pastOnly = false }.buttonStyle(POSChoice())
            } else if query.isEmpty {
                POInsightSymbol(icon: category.icon, fill: category.color, side: POS.posSpace48)
                    .accessibilityHidden(true)
                VStack(spacing: POS.posSpace8) {
                    Text("还没有" + category.noun).font(.posSection)
                    Text(category.prompt).font(.posBody).foregroundStyle(Palette.muted)
                }
                Button("添加" + category.noun) { add(category) }
                    .buttonStyle(POSChoice(primary: true))
            } else {
                Image(systemName: "magnifyingglass").font(.posPage).foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
                Text("没有匹配的" + category.noun).font(.posSection)
                Button("清除搜索") { query = "" }.buttonStyle(POSChoice())
            }
        }.multilineTextAlignment(.center)
    }
    private func detail(_ entry: MemoryEntry, context: PersonalContext) -> some View {
        let fact = entry.latest
        return ScrollView {
            VStack(alignment: .leading, spacing: POS.posSpace24) {
                HStack(alignment: .top, spacing: POS.posSpace12) {
                    VStack(alignment: .leading, spacing: POS.posSpace8) {
                        Text(verbatim: fact.name).font(.posPage).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: POS.posSpace12) {
                            Label(fact.state, systemImage: entry.category.icon).foregroundStyle(Palette.violet)
                            Text(fact.date, format: .dateTime.year().month().day()).foregroundStyle(Palette.muted)
                        }.font(.posMeta)
                    }
                    Spacer(minLength: 0)
                    if !past {
                        Button { editing = entry } label: { Label("编辑", systemImage: "square.and.pencil") }
                            .buttonStyle(POSChoice()).fixedSize()
                        Menu {
                            Button("删除记忆", role: .destructive) { removing = entry }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: POS.posSizeBadge, height: POS.posSizeButton)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("更多操作").help("更多操作")
                    }
                }
                ContextRelationsView(entry: entry, context: context, readOnly: past, select: select) { scale in
                    add(entry.category, parent: entry, scale: scale)
                }
                if let trail = fact.trail, !past {
                    MemoryTrailButton(trail: trail, model: timeStories, open: open)
                }
                if !fact.summary.isEmpty {
                    Text(verbatim: fact.summary).font(.posReading).foregroundStyle(POS.posTextSecond)
                        .lineSpacing(POS.posSpace4).textSelection(.enabled)
                }
                if !fact.focus.isEmpty || !fact.context.isEmpty || !fact.pending.isEmpty {
                    Rule()
                    memoryFields(fact, in: entry.category)
                }
                MemoryChronology(entry: entry, open: open, historical: past)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, POS.posSpace48)
        }.scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private func memoryFields(_ fact: InsightFact, in kind: Perspective) -> some View {
        section(kind.focus, text: fact.focus, primary: true)
        section(kind.context, text: fact.context)
        section(kind.pending, text: fact.pending)
    }

    @ViewBuilder
    private func section(_ title: String, text: String, primary: Bool = false) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                Text(title).font(.posMeta).foregroundStyle(Palette.muted)
                Text(verbatim: text).font(primary ? .posTitle : .posReading)
                    .lineSpacing(POS.posSpace4).textSelection(.enabled)
            }
        }
    }

}

@MainActor
struct MemoryEditor: View {
    let original: MemoryEntry
    let importing: Bool
    let records: [MemoryEntry]
    let search: POInsightSearch
    var save: (MemoryEntry) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: InsightFact
    @State private var extending: UUID?
    @State private var showPicker = false
    @State private var confirmingDiscard = false
    @State private var issue: String?
    @FocusState private var editingName: Bool
    private var category: Perspective { original.category }
    private var hasChanges: Bool { draft != original.latest }

    init(original: MemoryEntry, importing: Bool = false, records: [MemoryEntry] = [], search: @escaping POInsightSearch, save: @escaping (MemoryEntry) -> String?) {
        self.original = original
        self.importing = importing
        self.records = records
        self.search = search
        self.save = save
        _draft = State(initialValue: original.latest)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack(spacing: POS.posSpace12) {
                POInsightSymbol(icon: category.icon, fill: category.color, side: POS.posSizeButton)
                    .accessibilityHidden(true)
                Text((original.latest.isValid && !importing ? "编辑" : "添加") + category.noun).font(.posSection)
                Spacer()
                if extending == nil {
                    DatePicker("记录日期", selection: $draft.date, displayedComponents: .date)
                        .font(.posControl)
                }
            }
            if importing && !original.latest.links.isEmpty {
                let targets = records.filter { $0.category.tab == category }
                if !targets.isEmpty {
                    Picker("保存到", selection: $extending) {
                        Text("新建" + category.noun).tag(nil as UUID?)
                        ForEach(targets) { Text($0.latest.name).tag(Optional($0.id)) }
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: POS.posSpace16) {
                    if extending == nil {
                        HStack(alignment: .top, spacing: POS.posSpace16) {
                            VStack(alignment: .leading, spacing: POS.posSpace8) {
                                HStack(spacing: POS.posSpace8) {
                                    Text(category.titleLabel)
                                    Text("必填").font(.posMeta).foregroundStyle(Palette.muted)
                                }
                                TextField(category.titleExample, text: $draft.name)
                                    .accessibilityLabel(category.titleLabel + "，必填")
                                    .focused($editingName)
                            }
                            VStack(alignment: .leading, spacing: POS.posSpace8) {
                                Text("状态")
                                Picker("状态", selection: $draft.state) {
                                    if !category.states.contains(original.latest.state) {
                                        Text(original.latest.state).tag(original.latest.state)
                                    }
                                    ForEach(category.states, id: \.self) { Text($0).tag($0) }
                                }.labelsHidden().fixedSize()
                            }
                        }
                        if importing {
                            VStack(alignment: .leading, spacing: POS.posSpace4) {
                                if let interpretation = original.latest.interpretation {
                                    Text(verbatim: interpretation).foregroundStyle(Palette.violet)
                                }
                                if let total = original.latest.citationCount {
                                    Text("共 \(total) 条依据，可保留 \(original.latest.links.count) 个原件链接。")
                                }
                                Text("请核对内容。保存后，这条记忆会独立保留，原件变化不会自动改写它。")
                            }.font(.posMeta).foregroundStyle(Palette.muted)
                        }
                        if category == .goal {
                            GoalPeriodEditor(horizon: $draft.horizon, anchor: draft.date)
                        }
                        if category == .goal || category == .project {
                            ContextLinkEditor(entry: original, records: records, links: $draft.relations)
                        }
                        field("简述", $draft.summary)
                        field(category.focus, $draft.focus)
                        field(category.context, $draft.context)
                        field(category.pending, $draft.pending)
                    } else {
                        Text("只将下方原件关联到这条记忆。保留原有判断、目标状态和上级关系。")
                            .font(.posBody).foregroundStyle(Color.hint)
                    }
                    references
                }
                .padding(POS.posSpace4)
                .font(.posControl).textFieldStyle(.roundedBorder).controlSize(.regular)
            }
            .scrollBounceBehavior(.basedOnSize)
            if let issue { Text(issue).font(.posBody).foregroundStyle(POS.posTextDanger) }
            HStack(spacing: POS.posSpace8) {
                Spacer()
                Button("取消") {
                    if hasChanges { confirmingDiscard = true }
                    else { dismiss() }
                }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
                Button("保存") {
                    if let id = extending {
                        guard let existing = records.first(where: { $0.id == id }) else {
                            issue = "这条记忆已变化，请重新选择。"
                            return
                        }
                        let revised = PersonalContext.appending(draft.links, to: existing, at: Date())
                        guard revised.latest.id != existing.latest.id else { issue = "没有新增的原件。"; return }
                        if let failure = save(revised) { issue = failure }
                        else { dismiss() }
                        return
                    }
                    let base = importing ? MemoryEntry(category) : original
                    if let failure = save(base.corrected(draft)) { issue = failure }
                    else { dismiss() }
                }.disabled(extending == nil ? !draft.isValid : draft.links.isEmpty).keyboardShortcut(.defaultAction).buttonStyle(POSChoice(primary: true))
            }
        }
        .padding(POS.posSpace24).frame(width: 570, height: 604).tint(Palette.violet)
        .onAppear { editingName = true }
        .interactiveDismissDisabled(hasChanges)
        .alert("放弃未保存的更改？", isPresented: $confirmingDiscard) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃更改", role: .destructive) { dismiss() }
        }
        .sheet(isPresented: $showPicker) {
            POReferencePicker(search: search, alreadySelected: Set(draft.links.map(\.id))) {
                draft.links.append(POReference($0))
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            Text(title)
            TextField("可选", text: text, axis: .vertical)
                .lineLimit(1...6).accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private var references: some View {
        HStack {
            Text("关联原件")
            Spacer()
            Button { showPicker = true } label: {
                Label("选择原件", systemImage: "plus")
            }.buttonStyle(POSChoice())
        }
        ForEach(draft.links) { ref in
            HStack {
                POReferenceLabel(reference: ref)
                POSIconButton(symbol: "xmark.circle", label: "移除关联 · " + ref.title) {
                    draft.links.removeAll { $0.id == ref.id }
                }
            }
        }
    }
}
