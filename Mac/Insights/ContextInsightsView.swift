import SwiftUI

/// Findings live only as long as the current, visible source revision.
@MainActor
struct ContextInsightsView: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var model: TimeStories
    let reload: Int
    let open: (String) -> Void
    let prepare: (MemoryEntry) -> Void
    @State private var topics: [InsightTopic] = []
    @State private var query = ""
    @State private var selection: String?
    @State private var history = false
    @State private var hasHistory = false
    @State private var loaded = ""
    @State private var failed = false
    @State private var retry = 0
    @State private var count = 0

    private var request: String { "\(model.stamp ?? "")/\(owner.revision)/\(reload)/\(retry)/\(owner.readingLens.key)" }
    private var filtered: [InsightTopic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return topics }
        return topics.filter { topic in
            topic.title.localizedStandardContains(term) || topic.samples.contains {
                [$0.source, $0.title, $0.quote].contains { $0.localizedStandardContains(term) }
            }
        }
    }

    var body: some View {
        let matches = filtered
        let active = matches.first { $0.id == selection } ?? matches.first
        Group {
            if model.failed || failed {
                ContentUnavailableView {
                    Label(String(localized: "暂时无法核对原件"), systemImage: "arrow.clockwise")
                } actions: {
                    Button(String(localized: "重新检查")) { retry += 1; model.refresh() }.buttonStyle(POSChoice())
                }.posCanvas()
            } else if let stamp = model.stamp, loaded == request {
                POSSplitView(showsDirectory: !topics.isEmpty || hasHistory) {
                    directory(matches, active: active?.id)
                } detail: {
                    if let active {
                        InsightDetail(owner: owner, topic: active, stamp: stamp, open: open, prepare: prepare)
                            .id(active.id + request)
                    } else if !query.isEmpty {
                        ContentUnavailableView {
                            Label(String(localized: "没有匹配的线索"), systemImage: "magnifyingglass")
                        } actions: { Button(String(localized: "清除搜索")) { query = "" }.buttonStyle(POSChoice()) }
                    } else {
                        ContentUnavailableView {
                            Label(String(localized: "还没有重复出现的主题"), systemImage: "point.3.connected.trianglepath.dotted")
                        } description: {
                            Text(count < 2 ? String(localized: "写下两次关于同一件事的记录，或接入其他来源。") :
                                String(localized: "最近的 \(count.formatted()) 份原件里，暂时没有找到可以相互印证的片段。"))
                        } actions: {
                            Button(String(localized: "写手记")) { owner.compose() }.buttonStyle(POSChoice(primary: true))
                            Button(String(localized: "连接来源")) { owner.route(.sources) }.buttonStyle(POSChoice())
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .sheet(isPresented: $history) {
                    VStack(spacing: POS.posSpace12) {
                        HStack {
                            Text(String(localized: "历史复盘")).font(.posSection)
                            Spacer()
                            Button(String(localized: "完成")) { history = false }.keyboardShortcut(.cancelAction)
                        }
                        DecisionWorkspace(model: model, open: { id in history = false; open(id) })
                    }.padding(POS.posSpace20).frame(minWidth: 900, idealWidth: 1000, minHeight: 580)
                }
            } else {
                ProgressView(String(localized: "正在查找有关联的原件")).controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).posCanvas()
            }
        }
        .task(id: request) { await load() }
    }

    private func directory(_ matches: [InsightTopic], active: String?) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            MemorySearchField(title: String(localized: "查找主题或原文"), query: $query, findFocus: model.reviewFindFocus)
            POSDirectoryRows {
                ForEach(matches) { topic in
                    Button { selection = topic.id } label: {
                        VStack(alignment: .leading, spacing: POS.posSpace4) {
                            HStack {
                                Text(verbatim: topic.title).font(.posControl.weight(.medium)).lineLimit(1)
                                Spacer(minLength: POS.posSpace4)
                                Text(topic.last, format: .dateTime.month().day()).font(.posTime)
                                    .foregroundStyle(Color.muted).fixedSize()
                            }
                            let sources = topic.sources.map(DesktopLabels.source).formatted(.list(type: .and, width: .short))
                            Text(String(localized: "\(topic.count.formatted()) 份原件  ·  \(sources)"))
                                .font(.posMeta).lineLimit(1).foregroundStyle(Color.hint)
                        }
                        .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeEntry)
                        .posSelection(topic.id == active, sliding: true)
                    }.buttonStyle(POSNavigationButton()).accessibilityAddTraits(topic.id == active ? .isSelected : [])
                }
            }
            if hasHistory {
                Button(String(localized: "历史复盘"), systemImage: "clock.arrow.circlepath") { history = true }.buttonStyle(POSChoice())
            }
            Text(String(localized: "从最近 \(count.formatted()) 份原件中提取")).font(.posMeta).foregroundStyle(Color.muted)
                .padding(.horizontal, POS.posSpace12)
                .help(String(localized: "在本机比较标题和正文开头，最多查看最近 400 份有文字的原件。"))
        }
    }

    private func load() async {
        let token = request
        loaded = ""
        failed = false
        history = false
        topics = []
        guard let stamp = model.stamp else { return }
        do {
            let result = try await owner.local.insightSources(in: owner.readingLens.interval)
            guard !Task.isCancelled, request == token else { return }
            guard result.status == "ready", result.stamp == stamp else {
                failed = true
                if result.status == "changed" || result.status == "waiting" { model.refresh() }
                return
            }
            let rows = result.steps ?? []
            let found = await Task.detached(priority: .userInitiated) { InsightTopic.discover(rows) }.value
            guard !Task.isCancelled, request == token else { return }
            topics = found
            count = rows.count
            hasHistory = owner.readingLens.interval == nil && result.stats?["hasSavedReviews"] == 1
            loaded = token
        } catch { if !Task.isCancelled { failed = true } }
    }
}

@MainActor
struct InsightDetail: View {
    let owner: PersonModel
    let topic: InsightTopic
    let stamp: String
    let open: (String) -> Void
    let prepare: (MemoryEntry) -> Void
    @EnvironmentObject private var pa: PASettings
    @State private var citation: DecisionCitation?
    @State private var reviewing = false
    @State private var reading: InsightReading?
    @State private var issue: String?
    @State private var generation: Task<Void, Never>?

    private var route: PicoRoute? {
        if let model = pa.active { return .provider(model) }
        if let agent = pa.agent, agent.kind == .codex { return .agent(agent) }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: POS.posSpace20) {
                VStack(alignment: .leading, spacing: POS.posSpace8) {
                    Text(topic.sources.count > 1 ? String(localized: "跨来源线索") : String(localized: "反复出现的线索"))
                        .font(.posMeta.weight(.medium)).foregroundStyle(Color.iris)
                    Text(verbatim: topic.title).font(.posPage).textSelection(.enabled)
                    Text(String(localized: "\(topic.days.formatted()) 天有记录  ·  \(topic.count.formatted()) 份原件  ·  \(topic.sources.count.formatted()) 个来源"))
                        .font(.posBody).foregroundStyle(Color.hint)
                }
                if let reading {
                    VStack(alignment: .leading, spacing: POS.posSpace12) {
                        Text(verbatim: reading.observation).font(.posReading).lineSpacing(4).textSelection(.enabled)
                        if !reading.question.isEmpty {
                            Text(verbatim: reading.question).font(.posBody).foregroundStyle(Color.hint)
                        }
                        HStack {
                            Text(String(localized: "\(reading.displayModel) 生成 · 依据")).font(.posMeta).foregroundStyle(Color.muted)
                            ForEach(reading.references) { item in
                                if let index = topic.samples.firstIndex(where: { $0.id == item.id }) {
                                    Button("[\(index + 1)]") { citation = item.citation }.foregroundStyle(Color.iris)
                                }
                            }
                        }
                    }
                }
                if let issue { Text(issue).font(.posControl).foregroundStyle(POS.posTextWarning) }
                actions
                Rule()
                HStack {
                    Text(String(localized: "原件摘录")).font(.posSection)
                    Spacer()
                    Text(topic.count == topic.samples.count ? String(localized: "按时间排列") : String(localized: "选取 \(topic.samples.count.formatted()) 份 · 按时间排列"))
                        .font(.posMeta).foregroundStyle(Color.muted)
                }
                ForEach(Array(topic.samples.enumerated()), id: \.element.id) { index, item in
                    Button { citation = item.citation } label: {
                        VStack(alignment: .leading, spacing: POS.posSpace8) {
                            HStack {
                                Text("[\(index + 1)]  " + DesktopLabels.source(item.source)).foregroundStyle(Color.iris)
                                Text(item.date, format: .dateTime.year().month().day().hour().minute())
                                Spacer()
                                Image(systemName: "arrow.up.right")
                            }.font(.posMeta).foregroundStyle(Color.muted)
                            if !item.title.isEmpty && !item.quote.hasPrefix(item.title) {
                                Text(verbatim: item.title).font(.posTitle).lineLimit(2)
                            }
                            Text(verbatim: item.quote).lineSpacing(3).font(.posBody)
                                .foregroundStyle(Color.hint).lineLimit(4)
                        }.multilineTextAlignment(.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(String(localized: "查看原文"))
                }
            }.frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                .padding(.bottom, POS.posSpace48)
        }
        .sheet(item: $citation) { item in
            DecisionOriginal(citation: item, stamp: stamp) { id in citation = nil; open(id) }
        }
        .sheet(isPresented: $reviewing) {
            if let route {
                InsightSelection(samples: topic.samples, route: route) { selected in
                    reviewing = false
                    generate(selected, via: route)
                }
            }
        }
        .task { await pa.loadIfNeeded() }
        .onAppear {
            if InsightReading.onDeviceAvailable && reading == nil { generate(topic.samples, via: nil) }
        }
        .onChange(of: pa.revision) { stop(); reviewing = false; reading = nil }
        .onDisappear { stop() }
    }

    private var actions: some View {
        HStack(spacing: POS.posSpace12) {
            if generation != nil {
                ProgressView().controlSize(.small)
                Text(String(localized: "正在对照摘录")).font(.posControl)
                Button(String(localized: "取消")) { stop() }.buttonStyle(POSChoice())
            } else {
                if let route {
                    Button { reviewing = true } label: {
                        Label(reading == nil ? String(localized: "选择摘录生成洞察") : String(localized: "重新选择摘录"), systemImage: "text.quote")
                    }.buttonStyle(POSChoice()).help(String(localized: "先预览，再决定是否发给 \(route.name)"))
                } else if pa.loaded && !InsightReading.onDeviceAvailable {
                    Button(String(localized: "选择生成模型")) {
                        owner.settingsKey = ControlCenterView.assistantIndex
                        owner.route(.settings)
                    }.buttonStyle(POSChoice())
                }
                if InsightReading.onDeviceAvailable && reading == nil {
                    Button(String(localized: "在本机生成")) { generate(topic.samples, via: nil) }.buttonStyle(POSChoice())
                }
                Menu(String(localized: "整理为记忆")) {
                    ForEach(Perspective.visible, id: \.self) { category in
                        Button(category.name, systemImage: category.icon) {
                            prepare(topic.draft(category, reading: reading))
                        }
                    }
                }.fixedSize().help(String(localized: "选择分类，核对内容后再保存"))
            }
        }
    }

    private func stop() {
        generation?.cancel()
        generation = nil
    }

    private func verify(_ revision: UUID, samples: [InsightTopic.Sample]) async throws {
        try Task.checkCancellation()
        let current = try await owner.local.insightSources(in: owner.readingLens.interval)
        let live = Set((current.steps ?? []).map(\.source))
        try Task.checkCancellation()
        guard owner.canPresent, pa.revision == revision, current.status == "ready", current.stamp == stamp,
              samples.allSatisfy({ live.contains($0.id) }) else {
            owner.timeStories.refresh()
            throw LocalFailure(String(localized: "原件或授权已变化，请重新核对。"))
        }
    }

    private func generate(_ selected: [InsightTopic.Sample], via route: PicoRoute?) {
        stop()
        issue = nil
        let revision = pa.revision
        generation = Task {
            defer { if !Task.isCancelled { generation = nil } }
            do {
                try await verify(revision, samples: selected)
                let result: InsightReading
                if let route {
                    try await owner.local.authorizeInsight(route, samples: selected)
                    try Task.checkCancellation()
                    guard owner.canPresent, pa.revision == revision else { return }
                    result = try await InsightReading.generate(selected, via: route)
                    guard await owner.local.allowsExternalAnalysis() else { return }
                } else {
                    result = try await InsightReading.local(selected)
                }
                try await verify(revision, samples: selected)
                reading = result
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? LocalFailure)?.message ?? String(localized: "本次没有生成解读，仍可核对下方原件。")
            }
        }
    }
}

private struct InsightSelection: View {
    let samples: [InsightTopic.Sample]
    let route: PicoRoute
    let send: ([InsightTopic.Sample]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs = Set<String>()

    var body: some View {
        let selected = samples.filter { selectedIDs.contains($0.id) }
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            Text(String(localized: "选择用于解读的摘录")).font(.posSection)
            Text(String(localized: "将把勾选的日期、来源和摘录发送给 \(route.name)，可能由云端处理。至少选择两条。"))
                .font(.posBody).foregroundStyle(Color.hint)
            ScrollView {
                VStack(alignment: .leading, spacing: POS.posSpace16) {
                    ForEach(samples) { item in
                        Toggle(isOn: Binding(get: { selectedIDs.contains(item.id) }, set: { enabled in
                            if enabled { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
                        })) {
                            VStack(alignment: .leading, spacing: POS.posSpace4) {
                                Text(item.date.formatted(.dateTime.year().month().day()) + " · " + DesktopLabels.source(item.source)).font(.posMeta).foregroundStyle(Color.hint)
                                Text(verbatim: item.quote).font(.posBody).fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.toggleStyle(.checkbox)
                    }
                }
            }
            HStack {
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "发送 \(selected.count.formatted()) 条并生成")) { send(selected) }.buttonStyle(POSChoice(primary: true))
                    .disabled(selected.count < 2)
            }
        }.padding(POS.posSpace24).frame(width: 560, height: 490)
    }
}
