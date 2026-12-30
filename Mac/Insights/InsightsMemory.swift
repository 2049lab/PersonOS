import SwiftUI
import UniformTypeIdentifiers

private typealias Palette = POInsightPalette

enum Perspective: String, Codable, CaseIterable {
    case project, goal, person, cognition, profile, idea, change
    // Preserve historical wire values and the meaning of their original form fields.
    static let visible: [Self] = [.project, .goal, .person, .cognition, .profile]
    var tab: Self { self == .idea || self == .change ? .cognition : self }
    // The companion protocol includes these original field labels in signed content.
    var storageName: String {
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
    var storageFocus: String {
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
    var storageContext: String {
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
    var storagePending: String {
        switch self {
        case .project, .idea: return "仍待确定"
        case .goal: return "下一步"
        case .person: return "下次交流"
        case .cognition: return "什么会改变判断"
        case .profile: return "例外"
        case .change: return "改变的原因"
        }
    }

    var name: String {
        switch self {
        case .project: return String(localized: "项目")
        case .goal: return String(localized: "目标")
        case .person: return String(localized: "人物")
        case .cognition: return String(localized: "认知")
        case .profile: return String(localized: "画像")
        case .idea: return String(localized: "想法")
        case .change: return String(localized: "我的变化")
        }
    }
    var noun: String { self == .change ? String(localized: "变化") : name }

    var addTitle: String {
        switch self {
        case .project: String(localized: "添加项目")
        case .goal: String(localized: "添加目标")
        case .person: String(localized: "添加人物")
        case .cognition: String(localized: "添加认知")
        case .profile: String(localized: "添加画像")
        case .idea: String(localized: "添加想法")
        case .change: String(localized: "添加变化")
        }
    }

    var editTitle: String {
        switch self {
        case .project: String(localized: "编辑项目")
        case .goal: String(localized: "编辑目标")
        case .person: String(localized: "编辑人物")
        case .cognition: String(localized: "编辑认知")
        case .profile: String(localized: "编辑画像")
        case .idea: String(localized: "编辑想法")
        case .change: String(localized: "编辑变化")
        }
    }

    var newTitle: String {
        switch self {
        case .project: String(localized: "新建项目")
        case .goal: String(localized: "新建目标")
        case .person: String(localized: "新建人物")
        case .cognition: String(localized: "新建认知")
        case .profile: String(localized: "新建画像")
        case .idea: String(localized: "新建想法")
        case .change: String(localized: "新建变化")
        }
    }

    var searchTitle: String {
        switch self {
        case .project: String(localized: "查找项目")
        case .goal: String(localized: "查找目标")
        case .person: String(localized: "查找人物")
        case .cognition: String(localized: "查找认知")
        case .profile: String(localized: "查找画像")
        case .idea: String(localized: "查找想法")
        case .change: String(localized: "查找变化")
        }
    }

    var emptyTitle: String {
        switch self {
        case .project: String(localized: "还没有项目")
        case .goal: String(localized: "还没有目标")
        case .person: String(localized: "还没有人物")
        case .cognition: String(localized: "还没有认知")
        case .profile: String(localized: "还没有画像")
        case .idea: String(localized: "还没有想法")
        case .change: String(localized: "还没有变化")
        }
    }

    var noMatchesTitle: String {
        switch self {
        case .project: String(localized: "没有匹配的项目")
        case .goal: String(localized: "没有匹配的目标")
        case .person: String(localized: "没有匹配的人物")
        case .cognition: String(localized: "没有匹配的认知")
        case .profile: String(localized: "没有匹配的画像")
        case .idea: String(localized: "没有匹配的想法")
        case .change: String(localized: "没有匹配的变化")
        }
    }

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
    // The original states are also stored in archives and used as picker tags.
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
        case .project: return String(localized: "当前决定或进展")
        case .goal: return String(localized: "想做到什么")
        case .person: return String(localized: "共同经历")
        case .cognition: return String(localized: "当前判断与适用条件")
        case .profile: return String(localized: "当前角色或偏好")
        case .idea: return String(localized: "观点或想法")
        case .change: return String(localized: "现在的看法")
        }
    }
    var context: String {
        switch self {
        case .project: return String(localized: "当时为什么这样定")
        case .goal: return String(localized: "已有的行动")
        case .person: return String(localized: "如何认识的")
        case .cognition: return String(localized: "依据和反例")
        case .profile: return String(localized: "适用范围与时间")
        case .idea: return String(localized: "判断依据")
        case .change: return String(localized: "之前的看法")
        }
    }
    var pending: String {
        switch self {
        case .project, .idea: return String(localized: "仍待确定")
        case .goal: return String(localized: "下一步")
        case .person: return String(localized: "下次交流")
        case .cognition: return String(localized: "什么会改变判断")
        case .profile: return String(localized: "例外")
        case .change: return String(localized: "改变的原因")
        }
    }
    var prompt: String {
        switch self {
        case .project: return String(localized: "上一次做了什么决定？当时是怎么想的？")
        case .goal: return String(localized: "想做到什么？下一步打算从哪里开始？")
        case .person: return String(localized: "记下你们怎么认识的，还有下次想聊的事。")
        case .cognition: return String(localized: "最近有什么事，让你改变了看法？")
        case .profile: return String(localized: "哪些习惯和偏好，最能描述现在的你？")
        case .idea: return String(localized: "区分看到的观点和自己的判断。")
        case .change: return String(localized: "对照之前和现在的想法。")
        }
    }
    var titleLabel: String {
        switch self {
        case .project: return String(localized: "项目名称")
        case .goal: return String(localized: "目标名称")
        case .person: return String(localized: "姓名")
        case .profile: return String(localized: "画像主题")
        case .cognition, .idea, .change: return String(localized: "主题")
        }
    }
    var titleExample: String {
        switch self {
        case .project: return String(localized: "例如，家庭相册")
        case .goal: return String(localized: "例如，跑完第一次半马")
        case .person: return String(localized: "姓名或昵称")
        case .profile: return String(localized: "例如，我习惯的工作节奏")
        case .cognition, .idea, .change: return String(localized: "例如，怎样才算休息好")
        }
    }
}

struct InsightFact: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    var name = ""
    var summary = ""
    var state: String
    var displayState: String { Self.displayState(state) }

    // Translate only published picker values. Keep imported or custom states intact.
    static func displayState(_ value: String) -> String {
        switch value {
        case "仍在讨论": String(localized: "仍在讨论")
        case "已经定下": String(localized: "已经定下")
        case "正在进行": String(localized: "正在进行")
        case "已搁置": String(localized: "已搁置")
        case "已完成": String(localized: "已完成")
        case "想尝试": String(localized: "想尝试")
        case "计划中": String(localized: "计划中")
        case "已开始": String(localized: "已开始")
        case "已暂停": String(localized: "已暂停")
        case "已达成": String(localized: "已达成")
        case "有过交流": String(localized: "有过交流")
        case "合作中": String(localized: "合作中")
        case "保持联系": String(localized: "保持联系")
        case "待确认": String(localized: "待确认")
        case "我的想法": String(localized: "我的想法")
        case "仍在推敲": String(localized: "仍在推敲")
        case "目前认同": String(localized: "目前认同")
        case "不再认同": String(localized: "不再认同")
        case "本人自述": String(localized: "本人自述")
        case "阶段偏好": String(localized: "阶段偏好")
        case "已修正": String(localized: "已修正")
        case "看到的观点": String(localized: "看到的观点")
        case "仍在考虑": String(localized: "仍在考虑")
        case "我认同": String(localized: "我认同")
        case "我不认同": String(localized: "我不认同")
        case "观察中": String(localized: "观察中")
        case "已确认": String(localized: "已确认")
        case "待核对": String(localized: "待核对")
        default: value
        }
    }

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

enum MemoryTab: Hashable {
    case stories, insights, manual(Perspective), knowledge, summaries, changes

    // Keep deep links to the individual views independent of their place in the header.
    static let sections: [(title: String, tabs: [Self])] = [
        (String(localized: "项目与目标"), [.manual(.project), .manual(.goal)]),
        (String(localized: "画像"), [.manual(.profile), .manual(.person)]),
        (String(localized: "知识"), [.knowledge, .manual(.cognition)])
    ]
    static let tools: [Self] = [.summaries, .changes, .stories, .insights]
    var section: Int? {
        Self.sections.firstIndex { $0.tabs.contains(self) }
    }
    var title: String {
        switch self {
        case .summaries: String(localized: "会话摘要")
        case .changes: String(localized: "变化记录")
        case .stories: String(localized: "跨来源主线")
        case .insights: String(localized: "主题洞察")
        case .manual(.profile): String(localized: "本人")
        case .manual(.person): String(localized: "其他人")
        case .manual(.cognition): String(localized: "想法与变化")
        case .manual(let category): category.name
        case .knowledge: String(localized: "知识库")
        }
    }
}

extension PersonModel {
    var memoryAsOf: Date? {
        get { readingLens.interval?.end.addingTimeInterval(-0.001) }
        set {
            if let date = newValue { readingLens.selectDay(date) }
            else { showCurrentMemory() }
        }
    }

    func showCurrentMemory() { readingLens = MemoryLens() }

    func openMemoryInsights() {
        memoryTab = .insights
        route(.memory)
    }

    func findInMemory() {
        switch memoryTab {
        case .stories: timeStories.findFocus += 1
        case .insights: timeStories.reviewFindFocus += 1
        case .knowledge: knowledge.findFocus += 1
        case .manual, .changes, .summaries: memoryFindFocus += 1
        }
    }
}

@MainActor
struct InsightsMemoryView: View {
    static let tabs = MemoryTab.sections.map { $0.title }
    private static let labelWidth = tabs.map { title in
        ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: POS.posFontControl)]).width)
    }.max() ?? 0
    static func tabWidth(compact: Bool) -> CGFloat {
        max(compact ? 78 : 84, labelWidth + (compact ? 12 : 18))
    }
    @ObservedObject private var owner: PersonModel
    private var manualSearchFocus: Int { owner.memoryFindFocus }
    @ObservedObject private var timeStories: TimeStories
    @ObservedObject private var readings: TimelineReadingStore
    @State private var useLibrary = Set<Perspective>()
    @State private var brushing: DateInterval?
    private var tab: MemoryTab {
        if case .manual(let kind) = owner.memoryTab { return .manual(kind.tab) }
        return owner.memoryTab
    }
    @ObservedObject private var knowledge: KnowledgeShelf
    @State private var methodPreference: Bool?
    private var hasMethods: Bool { owner.canPresent && !readings.snapshot.methods.isEmpty }
    private var showsMethods: Bool {
        hasMethods && knowledge.outline == nil && knowledge.targetCard == nil &&
            (methodPreference ?? (knowledge.catalog.isEmpty && knowledge.libraries.isEmpty))
    }
    private let search: POInsightSearch
    private let open: (String) -> Void
    @ObservedObject private var file: POInsightFile<[MemoryEntry]>
    private var category: Perspective {
        if case .manual(let value) = tab { return value }
        return .project
    }
    @State private var selections = [Perspective: UUID]()
    @State private var topicIDs = [Perspective: String]()
    @State private var projectFocus = ProjectFocus()
    @State private var returnTab = MemoryTab.manual(.project)
    @State private var linkedRecord: UUID?
    private var planning: Bool { tab == .manual(.goal) || tab == .manual(.project) }
    private var overview: Bool { planning && !useLibrary.contains(category) }

    private func backToOverview(_ kind: Perspective) {
        if kind == .project || kind == .goal {
            useLibrary.subtract([.project, .goal])
        } else {
            useLibrary.remove(kind)
        }
        query = ""
    }

    private func discoverGoals() {
        scopes[.goal] = .discovered
        useLibrary.insert(.goal)
        owner.memoryTab = .manual(.goal)
    }
    @State private var editing: MemoryEntry?
    @State private var preview: MemorySnapshot?
    @State private var previewError: String?
    @State private var reviewingFolder = false
    @State private var reviewingAttribution = false
    @State private var compactActions = false
    @State private var insightReload = 0
    @State private var removing: MemoryEntry?
    @State private var scopes = [Perspective: MemoryScope]()
    @State private var importing = false
    @State private var query = ""

    init(m: PersonModel, file: POInsightFile<[MemoryEntry]>, search: @escaping POInsightSearch, open: @escaping (String) -> Void) {
        owner = m
        timeStories = m.timeStories
        readings = m.sessionReadingStore
        knowledge = m.knowledge
        self.file = file
        self.search = search
        self.open = open
    }

    private var past: Bool {
        if case .manual = tab { return owner.memoryAsOf != nil }
        return false
    }

    private var context: PersonalContext {
        PersonalContext(file.value, knownAt: (brushing ?? owner.readingLens.interval)?.end)
    }

    private func matching(_ context: PersonalContext) -> [MemoryEntry] {
        guard case .manual(let category) = tab else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var lens = owner.readingLens
        if let brushing { lens.selectRange(from: brushing.start, through: brushing.end.addingTimeInterval(-0.001)) }
        let interval = comparison
        return context.entries.filter {
            $0.category.tab == category && (lens.matches($0) || $0.id == linkedRecord) &&
                $0.matchesText(term, during: interval)
        }
    }

    private var comparison: DateInterval? {
        brushing ?? owner.readingLens.interval
    }

    /// Suggested material is a separate reading of current originals. Saving it always takes an explicit edit.
    private var facet: MemoryFacet? {
        guard case .manual(let category) = tab,
              let facet = MemoryFacet(category, stats: timeStories.stats, localPeople: owner.canPresent && !owner.localAccess.personalHost.remoteView) else { return nil }
        return facet
    }

    private var scope: MemoryScope {
        guard let facet else { return .saved }
        if let chosen = scopes[category], chosen != .history || facet.hasHistory { return chosen }
        if owner.readingLens.interval != nil && context.entries.contains(where: { $0.category.tab == category && owner.readingLens.matches($0) }) { return .saved }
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
        let lens = owner.readingLens
        if lens.interval != nil && kind != .goal { value.latest.date = lens.anchor }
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
        if entry.category == .project || entry.category == .goal {
            projectFocus.lane = entry.id.uuidString
            projectFocus.step = nil
        }
        useLibrary.insert(entry.category.tab)
        scopes[entry.category.tab] = .saved
        selections[entry.category.tab] = entry.id
        owner.memoryTab = .manual(entry.category.tab)
        // A related goal can have a different horizon. Opening it must never advance the cutoff.
        linkedRecord = owner.readingLens.matches(entry) ? nil : entry.id
    }

    private func prepare(_ value: MemoryEntry) {
        importing = true
        editing = value
    }

    var body: some View {
        ZStack {
            if file.loaded { workspace }
            else { ProgressView(String(localized: "正在读取记忆")).controlSize(.small) }
        }
        .onAppear { timeStories.opened(owner) }
        .task { await file.loadIfNeeded() }
    }

    private var workspace: some View {
        return VStack(spacing: POS.posSpace12) {
            header()
                .onGeometryChange(for: Bool.self) { $0.size.width < 940 } action: { compactActions = $0 }
            if tab.section == nil {
                MemoryTimeBand(owner: owner, brushing: $brushing)
            } else if !overview, let interval = owner.readingLens.interval {
                HStack(spacing: 14) {
                    MemoryDateButton(lens: $owner.readingLens, focus: interval, window: TimelineViewport.initial(owner.readingLens))
                    Button(String(localized: "全部时间"), action: showLatest).buttonStyle(.plain)
                        .font(.posControl).foregroundStyle(POS.posTextSecond)
                    Spacer()
                }.padding(.leading, POS.posSpace8)
            }
            switch tab {
            case .summaries, .changes:
                TimelineReadings(owner: owner, store: readings, layer: tab == .summaries ? .summaries : .changes)
                    .id(tab)
            case .knowledge:
                KnowledgeCardCollection(shelf: knowledge, lens: owner.readingLens,
                    methods: hasMethods ? ResearchMethods(readings.snapshot.methods, before: owner.readingLens.interval?.end) : nil,
                    showingMethods: Binding(get: { showsMethods }, set: { show in
                        if show { knowledge.targetCard = nil }
                        methodPreference = show
                    })) { reference in
                        guard owner.canPresent, readings.snapshot.methods.contains(where: {
                            $0.refs.contains(reference) && $0.date < (owner.readingLens.interval?.end ?? .distantFuture)
                        }) else { return }
                        owner.open(reference.originalID, attachment: false, citation: reference)
                    }
                    .onChange(of: knowledge.targetCard) {
                        if knowledge.targetCard != nil { methodPreference = false }
                    }
            case .stories:
                TimeStoriesView(model: timeStories, open: open, compose: { owner.compose() },
                                connect: { owner.route(.sources) }, prepare: prepare, lens: owner.readingLens)
            case .insights:
                ContextInsightsView(owner: owner, model: timeStories, reload: insightReload, open: open, prepare: prepare)
            case .manual(let kind):
                if overview {
                    let board = ProjectBoard(owner: owner, snapshot: readings.snapshot, entries: file.value,
                                             preview: brushing, query: $query, focus: $projectFocus,
                                             select: select, discover: discoverGoals)
                    MemoryAxis(lens: $owner.readingLens, series: board.series, preview: $brushing, board: board)
                } else if !useLibrary.contains(kind) {
                    let matches = matching(context)
                    PerspectiveReader(owner: owner, snapshot: readings.snapshot, category: kind,
                                      preview: brushing, entries: matches, selection: $topicIDs[kind], query: $query, select: select,
                                      explore: facet == nil ? nil : {
                                          scopes[kind] = .discovered
                                          useLibrary.insert(kind)
                                      }).id(kind)
                } else if let facet, discovering {
                    TimeStoriesView(model: timeStories, open: open, compose: { owner.compose() },
                                    connect: { owner.route(.sources) }, prepare: prepare,
                                    facet: facet, scopeSelection: scopeSelection, findFocus: manualSearchFocus, lens: owner.readingLens)
                        .id(kind.rawValue + "/" + scope.rawValue)
                } else {
                    let context = context
                    let matches = matching(context)
                    let active = matches.first { $0.id == selections[category] } ?? matches.first
                    let showsDirectory = active != nil || !query.isEmpty || facet != nil || past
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
        .frame(maxWidth: TimelineFeed.maximumWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: owner.readingLens.key) { _, _ in linkedRecord = nil }
        .onChange(of: tab) { old, new in
            if old.section != nil && new.section == nil { returnTab = old }
            query = ""
        }
        .onExitCommand {
            if !query.isEmpty { query = "" }
            else if tab.section == nil { owner.memoryTab = returnTab }
            else if overview && projectFocus.lane != nil { projectFocus.close() }
            else if case .manual(let kind) = tab { backToOverview(kind) }
        }
        .foregroundStyle(Palette.ink).tint(Palette.violet)
        .sheet(item: $preview) { data in
            MemorySnapshotView(snapshot: data, close: { preview = nil }, displayChannel: DesktopLabels.source) { card in
                preview = nil
                owner.open("knowledge:" + card)
            }
            .frame(minWidth: 790, idealWidth: 950, minHeight: 520, idealHeight: 680)
        }
        .alert(String(localized: "无法打开记忆预览"), isPresented: Binding(get: { previewError != nil },
            set: { if !$0 { previewError = nil } })) {
            Button(String(localized: "好")) { previewError = nil }
        } message: { Text(previewError ?? "") }
        .sheet(isPresented: $reviewingAttribution) {
            AttributionSheet(owner: owner, model: timeStories, open: open, showOwner: tab == .manual(.profile))
        }
        .sheet(isPresented: $reviewingFolder) { FolderReview() }
        .sheet(item: $editing, onDismiss: { importing = false }) { draft in
            MemoryEditor(original: draft, importing: importing, records: file.value, search: search) { revised in
                if let issue = PersonalContext(file.value).validate(revised) { return issue }
                guard file.save([revised] + file.value.filter { $0.id != revised.id }) else { return file.issue }
                if owner.readingLens.interval != nil { showLatest() }
                select(revised)
                return nil
            }
        }
        .alert(String(localized: "删除这条记忆？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "删除"), role: .destructive) {
                file.save(PersonalContext(file.value).removing(item.id))
            }
        } message: { _ in Text(String(localized: "这条记忆及其修订记录会从本机移除。已关联的原件会保留。")) }
    }

    @ViewBuilder private func header() -> some View {
        POSPageHeader(tab.section == nil ? tab.title : SectionID.memory.title) {
            if let section = tab.section {
                POSSegments(labels: Self.tabs, selected: section,
                            width: Self.tabWidth(compact: compactActions)) { index in
                    if let first = MemoryTab.sections[index].tabs.first {
                        if case .manual(let kind) = first { backToOverview(kind) }
                        owner.memoryTab = first
                    }
                }
            }
        } actions: {
            HStack(spacing: POS.posSpace8) {
                if tab.section == nil {
                    Button { owner.memoryTab = returnTab } label: {
                        Label(String(localized: "返回记忆"), systemImage: "chevron.left")
                    }.buttonStyle(.plain).font(.posControl)
                } else if !overview && owner.readingLens.interval == nil {
                    MemoryDateButton(lens: $owner.readingLens, focus: nil,
                                     window: TimelineViewport.initial(owner.readingLens), iconOnly: true)
                }
                switch tab {
                case .changes, .summaries:
                    EmptyView()
                case .stories:
                    POSIconButton(symbol: "arrow.clockwise", label: String(localized: "核对主线来源")) { timeStories.refresh() }
                case .insights:
                    POSIconButton(symbol: "arrow.clockwise", label: String(localized: "重新核对原件")) {
                        timeStories.refresh()
                        insightReload += 1
                    }
                case .knowledge:
                    if !showsMethods { KnowledgeCardActions(shelf: knowledge).disabled(knowledge.outline != nil) }
                case .manual(let kind):
                    if (kind == .person || kind == .profile) && !owner.localAccess.personalHost.remoteView {
                        Button(AttributionText.value("跨平台画像"), systemImage: "person.2") {
                            reviewingAttribution = true
                        }
                    }
                    if overview && !past {
                        Menu {
                            Button(String(localized: "添加项目"), systemImage: "folder") { add(.project) }
                            Button(String(localized: "添加目标"), systemImage: "scope") { add(.goal) }
                        } label: {
                            Image(systemName: "plus").font(.posTitle)
                                .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                            .accessibilityLabel(String(localized: "添加项目或目标"))
                    } else if !past {
                        POSIconButton(symbol: "plus", label: kind.addTitle) { add(kind) }
                    }
                }
                Menu {
                    Section(String(localized: "回看资料")) {
                        ForEach(MemoryTab.tools, id: \.self) { tool in
                            Button(tool.title) { owner.memoryTab = tool }.disabled(tab == tool)
                        }
                        Button(MemoryTab.manual(.cognition).title) {
                            backToOverview(.cognition)
                            owner.memoryTab = .manual(.cognition)
                        }
                    }
                    Divider()
                    if overview { Button(String(localized: "从原件发现目标"), systemImage: "scope", action: discoverGoals) }
                    if !owner.localAccess.personalHost.remoteView {
                        Button(AttributionText.value("核对人物与项目"), systemImage: "person.2") {
                            reviewingAttribution = true
                        }
                    }
                    Button(String(localized: "整理文件夹"), systemImage: "folder.badge.plus") { reviewingFolder = true }
                    Button(String(localized: "打开记忆预览…"), systemImage: "doc.text.magnifyingglass", action: openPreview)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.posTitle)
                        .frame(width: POS.posSizeBadge, height: POS.posSizeBadge).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(String(localized: "更多记忆操作"))
            }
        }
        if case .manual(let kind) = tab, let section = tab.section, useLibrary.contains(kind) {
            HStack {
                Button { backToOverview(kind) } label: {
                    Label(String(localized: "返回\(Self.tabs[section])"), systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(Color.iris)
                Spacer()
            }.font(.posControl).padding(.leading, POS.posSpace8)
        }
    }

    private func openPreview() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "只读查看记忆快照。不会写入本机记忆。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { preview = try MemorySnapshot.read(url) }
        catch { previewError = String(localized: "请选择包含实体、陈述与来源的有效快照。") }
    }

    private func directory(entries: [MemoryEntry], active: MemoryEntry?) -> some View {
        VStack(spacing: POS.posSpace12) {
            if let facet { MemoryScopePicker(facet: facet, selection: scopeSelection) }
            if past {
                HStack {
                    Text(String(localized: "已保存")).foregroundStyle(Palette.muted)
                    Spacer()
                    Button(String(localized: "回到当前"), action: showLatest).buttonStyle(.plain).foregroundStyle(Palette.violet)
                        .help(String(localized: "返回全部时间，查看或编辑最新版本"))
                }.font(.posControl).padding(.horizontal, POS.posSpace8)
            }
            MemorySearchField(title: category.searchTitle, query: $query, findFocus: manualSearchFocus)
            ScrollViewReader { proxy in
                POSDirectoryRows {
                    if category == .goal {
                        let groups = Dictionary(grouping: entries) { $0.latest.horizon?.scale }
                        ForEach(MemoryScale.allCases.map(Optional.some) + [nil], id: \.self) { scale in
                            if let group = groups[scale] {
                                Text(scale?.goalLabel ?? String(localized: "未定周期")).font(.posMeta).foregroundStyle(Color.muted)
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
        let matched = past ? (fact.savedAt ?? fact.date) :
            (dates.filter(owner.readingLens.includes).max() ?? fact.horizon?.anchor ?? fact.date)
        return Button {
            selections[category] = item.id
            if linkedRecord != item.id { linkedRecord = nil }
        } label: {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                HStack(spacing: POS.posSpace8) {
                    Text(verbatim: fact.name).font(.posControl.weight(.medium))
                    Spacer(minLength: 0)
                    if linkedRecord == item.id {
                        Text(String(localized: "关联项")).font(.posMeta).foregroundStyle(Palette.muted)
                    }
                    Text(matched, format: .dateTime.year(.twoDigits).month().day())
                        .font(.posTime).foregroundStyle(Palette.muted).fixedSize()
                }
                HStack(spacing: POS.posSpace8) {
                    Text(verbatim: fact.displayState)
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
                Button(String(localized: "编辑")) { editing = item }
                Button(String(localized: "删除"), role: .destructive) { removing = item }
            }
        }
    }

    private func showLatest() {
        owner.showCurrentMemory()
    }

    private var emptyState: some View {
        VStack(spacing: POS.posSpace16) {
            if past && query.isEmpty {
                Text(String(localized: "截至所选日期还没有可核对的版本")).font(.posSection)
                Text(String(localized: "旧记录缺少保存时间时，仅能在最新状态中查看。")).font(.posBody).foregroundStyle(Palette.muted)
            } else if query.isEmpty {
                POInsightSymbol(icon: category.icon, fill: category.color, side: POS.posSpace48)
                    .accessibilityHidden(true)
                VStack(spacing: POS.posSpace8) {
                    Text(category.emptyTitle).font(.posSection)
                    Text(category.prompt).font(.posBody).foregroundStyle(Palette.muted)
                }
                Button(category.addTitle) { add(category) }
                    .buttonStyle(POSChoice(primary: true))
            } else {
                Image(systemName: "magnifyingglass").font(.posPage).foregroundStyle(Palette.muted)
                    .accessibilityHidden(true)
                Text(category.noMatchesTitle).font(.posSection)
                Button(String(localized: "清除搜索")) { query = "" }.buttonStyle(POSChoice())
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
                            Label(fact.displayState, systemImage: entry.category.icon).foregroundStyle(Palette.violet)
                            if past, let saved = fact.savedAt {
                                let timestamp = saved.formatted(.dateTime.year().month().day().hour().minute())
                                Text(String(localized: "保存于 \(timestamp)"))
                                    .foregroundStyle(Palette.muted)
                            } else {
                                Text(fact.date, format: .dateTime.year().month().day()).foregroundStyle(Palette.muted)
                            }
                        }.font(.posMeta)
                    }
                    Spacer(minLength: 0)
                    if !past {
                        Button { editing = entry } label: { Label(String(localized: "编辑"), systemImage: "square.and.pencil") }
                            .buttonStyle(POSChoice()).fixedSize()
                        Menu {
                            Button(String(localized: "删除记忆"), role: .destructive) { removing = entry }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: POS.posSizeBadge, height: POS.posSizeButton)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(String(localized: "更多操作")).help(String(localized: "更多操作"))
                    }
                }
                if let comparison, MemoryPeriod(entry, during: comparison).revisionCount > 0 {
                    MemoryPeriodSummary(entry: entry, interval: comparison)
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
                MemoryChronology(entry: entry, open: open, historical: past, interval: comparison)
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
                Text(original.latest.isValid && !importing ? category.editTitle : category.addTitle).font(.posSection)
                Spacer()
                if extending == nil {
                    DatePicker(String(localized: "记录日期"), selection: $draft.date, displayedComponents: .date)
                        .font(.posControl)
                }
            }
            if importing && !original.latest.links.isEmpty {
                let targets = records.filter { $0.category.tab == category }
                if !targets.isEmpty {
                    Picker(String(localized: "保存到"), selection: $extending) {
                        Text(category.newTitle).tag(nil as UUID?)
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
                                    Text(String(localized: "必填")).font(.posMeta).foregroundStyle(Palette.muted)
                                }
                                TextField(category.titleExample, text: $draft.name)
                                    .accessibilityLabel(String(localized: "\(category.titleLabel)，必填"))
                                    .focused($editingName)
                            }
                            VStack(alignment: .leading, spacing: POS.posSpace8) {
                                Text(String(localized: "状态"))
                                Picker(String(localized: "状态"), selection: $draft.state) {
                                    if !category.states.contains(original.latest.state) {
                                        Text(original.latest.displayState).tag(original.latest.state)
                                    }
                                    ForEach(category.states, id: \.self) { state in
                                        Text(InsightFact.displayState(state)).tag(state)
                                    }
                                }.labelsHidden().fixedSize()
                            }
                        }
                        if importing {
                            VStack(alignment: .leading, spacing: POS.posSpace4) {
                                if let interpretation = original.latest.interpretation {
                                    Text(verbatim: interpretation).foregroundStyle(Palette.violet)
                                }
                                if let total = original.latest.citationCount {
                                    Text(String(localized: "共 \(total.formatted()) 条依据，可保留 \(original.latest.links.count.formatted()) 个原件链接。"))
                                }
                                Text(String(localized: "请核对内容。保存后，这条记忆会独立保留，原件变化不会自动改写它。"))
                            }.font(.posMeta).foregroundStyle(Palette.muted)
                        }
                        if category == .goal {
                            GoalPeriodEditor(horizon: $draft.horizon, anchor: draft.date)
                        }
                        if category == .goal || category == .project {
                            ContextLinkEditor(entry: original, records: records, links: $draft.relations)
                        }
                        field(String(localized: "简述"), $draft.summary)
                        field(category.focus, $draft.focus)
                        field(category.context, $draft.context)
                        field(category.pending, $draft.pending)
                    } else {
                        Text(String(localized: "只将下方原件关联到这条记忆。保留原有判断、目标状态和上级关系。"))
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
                Button(String(localized: "取消")) {
                    if hasChanges { confirmingDiscard = true }
                    else { dismiss() }
                }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
                Button(String(localized: "保存")) {
                    if let id = extending {
                        guard let existing = records.first(where: { $0.id == id }) else {
                            issue = String(localized: "这条记忆已变化，请重新选择。")
                            return
                        }
                        let revised = PersonalContext.appending(draft.links, to: existing, at: Date())
                        guard revised.latest.id != existing.latest.id else { issue = String(localized: "没有新增的原件。"); return }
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
        .alert(String(localized: "放弃未保存的更改？"), isPresented: $confirmingDiscard) {
            Button(String(localized: "继续编辑"), role: .cancel) {}
            Button(String(localized: "放弃更改"), role: .destructive) { dismiss() }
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
            TextField(String(localized: "可选"), text: text, axis: .vertical)
                .lineLimit(1...6).accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private var references: some View {
        HStack {
            Text(String(localized: "关联原件"))
            Spacer()
            Button { showPicker = true } label: {
                Label(String(localized: "选择原件"), systemImage: "plus")
            }.buttonStyle(POSChoice())
        }
        ForEach(draft.links) { ref in
            HStack {
                POReferenceLabel(reference: ref)
                POSIconButton(symbol: "xmark.circle", label: String(localized: "移除关联 · \(ref.displayTitle)")) {
                    draft.links.removeAll { $0.id == ref.id }
                }
            }
        }
    }
}
