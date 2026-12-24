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
        case .project: return "留下决定、理由和待确认的问题。"
        case .goal: return "分别记录计划和已经采取的行动。"
        case .person: return "从一次真实的交流开始。"
        case .cognition: return "留下判断和不适用的例子。"
        case .profile: return "说明这条偏好在什么条件下成立。"
        case .idea: return "区分看到的观点和自己的判断。"
        case .change: return "对照之前和现在的想法。"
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
    func corrected(_ fact: InsightFact) -> Self {
        if latest == fact { return self }
        var copy = self
        if latest.isValid { copy.prior.insert(latest, at: 0) }
        copy.latest = fact
        copy.latest.id = UUID()
        copy.latest.name = fact.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }
}

@MainActor
struct InsightsMemoryView: View {
    static let tabs = Perspective.visible.map(\.name) + ["主线", "知识"]
    static func tabWidth(compact: Bool) -> CGFloat { compact ? 60 : 72 }
    private let timeStories: TimeStories
    @State private var showsStories = false
    @ObservedObject private var knowledge: KnowledgeShelf
    private let search: POInsightSearch
    private let open: (String) -> Void
    @ObservedObject private var file: POInsightFile<[MemoryEntry]>
    @State private var category: Perspective = .project
    @State private var selections = [Perspective: UUID]()
    @State private var editing: MemoryEntry?
    @State private var preview: MemorySnapshot?
    @State private var previewError: String?
    @State private var reviewingFolder = false
    @State private var compactActions = false
    @State private var removing: MemoryEntry?
    @State private var historyVisible = false
    @State private var query = ""

    init(m: PersonModel, file: POInsightFile<[MemoryEntry]>, search: @escaping POInsightSearch, open: @escaping (String) -> Void) {
        knowledge = m.knowledge
        timeStories = m.timeStories
        _showsStories = State(initialValue: file.value.isEmpty)
        self.file = file
        self.search = search
        self.open = open
        _category = State(initialValue: file.value.first?.category.tab ?? .project)
    }

    private var entries: [MemoryEntry] {
        file.value.filter {
            let f = $0.latest
            return $0.category.tab == category && (query.isEmpty ||
              [f.name, f.summary, f.state, f.focus, f.context, f.pending].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }
    private var active: MemoryEntry? {
        let list = entries
        return list.first { $0.id == selections[category] } ?? list.first
    }

    var body: some View {
        VStack(spacing: POS.posSpace12) {
            let showsDirectory = !knowledge.isSelected && !showsStories && (active != nil || !query.isEmpty)
            header(showsDirectory: showsDirectory)
                .onGeometryChange(for: Bool.self) { $0.size.width < 980 } action: { compactActions = $0 }
            if knowledge.isSelected {
                KnowledgeCardCollection(shelf: knowledge)
            } else if showsStories {
                TimeStoriesView(model: timeStories, open: open)
            } else {
                POSSplitView(showsDirectory: showsDirectory) {
                    directory
                } detail: {
                    if let active {
                        detail(active).id(active.id)
                    } else {
                        emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if let issue = file.issue { Text(issue).foregroundStyle(.red).padding(.bottom, 16) }
            }
        }

        .foregroundStyle(Palette.ink).tint(Palette.violet)
        .sheet(item: $preview) { data in
            MemorySnapshotView(snapshot: data, close: { preview = nil }) { card in
                preview = nil
                knowledge.showCard(card)
            }
            .frame(minWidth: 790, idealWidth: 950, minHeight: 520, idealHeight: 680)
        }
        .alert("无法打开记忆预览", isPresented: Binding(get: { previewError != nil },
            set: { if !$0 { previewError = nil } })) {
            Button("好") { previewError = nil }
        } message: { Text(previewError ?? "") }
        .sheet(isPresented: $reviewingFolder) { FolderReview() }
        .sheet(item: $editing) { draft in
            MemoryEditor(original: draft, search: search) { revised in
                guard file.save([revised] + file.value.filter { $0.id != revised.id }) else { return file.issue }
                query = ""; selections[category] = revised.id
                return nil
            }
        }
        .alert("删除这条记忆？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                file.save(file.value.filter { $0.id != item.id })
            }
        } message: { _ in Text("这条记忆及其修订记录会从本机移除。已关联的原件会保留。") }
    }

    private func header(showsDirectory: Bool) -> some View {
        POSPageHeader(SectionID.memory.rawValue) {
            let index = knowledge.isSelected ? Self.tabs.count - 1 : (showsStories ? Self.tabs.count - 2 : Perspective.visible.firstIndex(of: category) ?? 0)
            POSSegments(labels: Self.tabs, selected: index, width: Self.tabWidth(compact: compactActions)) { i in
                knowledge.isSelected = i == Self.tabs.count - 1
                showsStories = i == Self.tabs.count - 2
                if i < Perspective.visible.count { category = Perspective.visible[i] }
                historyVisible = false
                query = ""
            }
        } actions: {
            if showsStories && !knowledge.isSelected {
                POSIconButton(symbol: "arrow.clockwise", label: "更新主线") { timeStories.refresh() }
            } else {
                POSIconButton(symbol: "doc.text.magnifyingglass", label: "打开记忆预览") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    panel.message = "只读查看记忆快照。不会写入本机记忆或发送给聊天。"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { preview = try MemorySnapshot.read(url) }
                    catch { previewError = "请选择包含实体、陈述与来源的有效快照。" }
                }
                if compactActions {
                    POSIconButton(symbol: "folder.badge.plus", label: "整理文件夹") { reviewingFolder = true }
                } else {
                    Button { reviewingFolder = true } label: {
                        Label("整理文件夹", systemImage: "folder.badge.plus")
                    }.buttonStyle(POSChoice())
                }
                if knowledge.isSelected {
                    KnowledgeCardActions(shelf: knowledge).disabled(knowledge.outline != nil)
                } else if showsDirectory {
                    Button { editing = MemoryEntry(category) } label: {
                        Label("添加" + category.noun, systemImage: "plus")
                    }.buttonStyle(POSChoice())
                }
            }
        }
    }
    private var directory: some View {
        VStack(spacing: POS.posSpace8) {
            if !query.isEmpty || file.value.lazy.filter({ $0.category.tab == category }).prefix(6).count > 5 {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("查找" + category.noun, text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                    }
                }.foregroundStyle(Palette.muted).padding(10).background(Palette.cloud, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
            }
            let chosen = active?.id
            POSDirectoryRows {
                ForEach(entries) { item in
                    Button {
                        selections[category] = item.id; historyVisible = false
                    } label: {
                        HStack(spacing: POS.posSpace12) {
                            POInsightSymbol(icon: item.category.icon, fill: category.color, side: POS.posSizeButton)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.latest.name).font(.posControl)
                                Text(item.latest.summary.isEmpty ? item.latest.state : item.latest.summary)
                                    .font(.posMeta).foregroundStyle(Palette.muted)
                            }.lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeEntry)
                        .posSelection(chosen == item.id, sliding: true)
                    }
                    .buttonStyle(POSNavigationButton())
                    .accessibilityAddTraits(chosen == item.id ? .isSelected : [])
                    .contextMenu {
                        Button("编辑") { editing = item }
                        Button("删除", role: .destructive) { removing = item }
                    }
                }
            }
        }
    }
    private var emptyState: some View {
        VStack(spacing: 15) {
            POInsightSymbol(icon: category.icon, fill: category.color, side: 54)
            Text(query.isEmpty ? "还没有" + category.noun : "没有匹配的" + category.noun).font(.posSection)
            if query.isEmpty {
                Button("添加" + category.noun) { editing = MemoryEntry(category) }.buttonStyle(POSChoice(primary: true))
            } else {
                Button("清除搜索") { query = "" }
            }
        }
    }
    private func detail(_ entry: MemoryEntry) -> some View {
        let fact = entry.latest
        return ScrollView {
            VStack(alignment: .leading, spacing: POS.posSpace20) {
                HStack(spacing: 14) {
                    Text(fact.name).font(.posSection).textSelection(.enabled)
                    Spacer()
                    Button { editing = entry } label: { Label("编辑", systemImage: "square.and.pencil") }
                        .buttonStyle(POSChoice())
                    Menu {
                        Button("删除记忆", role: .destructive) { removing = entry }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton)
                        .menuIndicator(.hidden).fixedSize().help("更多操作")
                }.frame(minHeight: POS.posSizeHeader)
                VStack(alignment: .leading, spacing: POS.posSpace12) {
                    HStack {
                        Label(fact.state, systemImage: fact.state == "已经定下" ? "checkmark.circle" : category.icon)
                            .foregroundStyle(Palette.violet)
                        Spacer()
                        Text(fact.date.formatted(.dateTime.year().month().day())).font(.posMeta)
                            .foregroundStyle(Palette.muted)
                    }
                    if !fact.focus.isEmpty {
                        Text(fact.focus).font(.posTitle).lineSpacing(5).textSelection(.enabled)
                    }
                    if !fact.summary.isEmpty {
                        Text(fact.summary).font(.posBody).foregroundStyle(Palette.muted).lineSpacing(5).textSelection(.enabled)
                    }
                }.padding(POS.posSpace16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusCard))
                if !fact.context.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(entry.category.context).font(.posControl)
                        Text(fact.context).foregroundStyle(Palette.muted).font(.posBody).lineSpacing(6).textSelection(.enabled)
                    }
                }
                if !fact.links.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("关联原件").font(.posControl)
                        POReferenceCards(sources: fact.links, open: open)
                    }
                }
                if !entry.prior.isEmpty {
                    Button {
                        historyVisible.toggle()
                    } label: {
                        Label(historyVisible ? "收起修订记录" : "查看修订记录（\(entry.prior.count)）",
                              systemImage: "clock.arrow.circlepath")
                    }.buttonStyle(.plain).foregroundStyle(Palette.violet)
                    if historyVisible {
                        ForEach(entry.prior) { previous in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(previous.date.formatted(date: .abbreviated, time: .shortened) + "   ·   " + previous.state)
                                    .foregroundStyle(Palette.muted).font(.callout)
                                Text(previous.name).font(.posControl)
                                Text([previous.focus,previous.summary,previous.context,previous.pending].filter { !$0.isEmpty }.joined(separator:"\n"))
                                    .lineSpacing(5).textSelection(.enabled)
                                if !previous.links.isEmpty { POReferenceCards(sources: previous.links, open: open) }
                            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.cloud, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
                if !fact.pending.isEmpty {
                    Divider()
                    HStack(alignment: .top, spacing: 16) {
                        POInsightSymbol(icon: "questionmark.circle", fill: Palette.honey)
                        VStack(alignment: .leading, spacing: 9) {
                            Text(entry.category.pending).foregroundStyle(POS.posTextWarning)
                            Text(fact.pending).font(.posControl).lineSpacing(5).textSelection(.enabled)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
struct MemoryEditor: View {
    let original: MemoryEntry
    let search: POInsightSearch
    var save: (MemoryEntry) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: InsightFact
    @State private var showPicker = false
    @State private var issue: String?
    @FocusState private var editingName: Bool
    private var category: Perspective { original.category }

    init(original: MemoryEntry, search: @escaping POInsightSearch, save: @escaping (MemoryEntry) -> String?) {
        self.original = original
        self.search = search
        self.save = save
        _draft = State(initialValue: original.latest)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text((original.latest.isValid ? "编辑" : "添加") + category.noun).font(.posSection)
                Spacer()
                DatePicker("日期", selection: $draft.date, displayedComponents: .date)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    field(category == .person ? "姓名" : "名称", $draft.name, single: true)
                        .focused($editingName)
                    HStack {
                        Text("状态").font(.posControl)
                        Picker("状态", selection: $draft.state) {
                            ForEach(category.states, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    field(category.focus, $draft.focus)
                    field("简述", $draft.summary)
                    field(category.context, $draft.context)
                    field(category.pending, $draft.pending)
                    HStack {
                        Text("关联原件").font(.posControl)
                        Spacer()
                        Button { showPicker = true } label: { Label("选择原件", systemImage: "plus") }.buttonStyle(POSChoice())
                    }
                    ForEach(draft.links) { ref in
                        HStack {
                            POReferenceLabel(reference: ref)
                            Button { draft.links.removeAll { $0.id == ref.id } } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.plain).help("移除关联")
                        }
                    }
                }.padding(.horizontal, 3).padding(.bottom, 5)
            }
            if let issue { Text(issue).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
                Button("保存") {
                    if let failure = save(original.corrected(draft)) { issue = failure }
                    else { dismiss() }
                }.disabled(!draft.isValid).keyboardShortcut(.defaultAction).buttonStyle(POSChoice(primary: true))
            }
        }.padding(24).frame(width: 570, height: 632).tint(Palette.violet)
            .onAppear { editingName = true }
            .sheet(isPresented: $showPicker) {
                POReferencePicker(search: search, alreadySelected: Set(draft.links.map(\.id))) {
                    draft.links.append(POReference($0))
                }
            }
    }
    private func field(_ title: String, _ text: Binding<String>, single: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.posControl)
            TextField(single ? "必填" : "可选", text: text, axis: single ? .horizontal : .vertical)
                .lineLimit(1...6).textFieldStyle(.roundedBorder).controlSize(.regular)
        }
    }
}
