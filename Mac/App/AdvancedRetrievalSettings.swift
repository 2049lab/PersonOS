import SwiftUI
import UniformTypeIdentifiers

private extension AgentContext.Kind {
    var retrievalTitle: String {
        switch self {
        case .auto: String(localized: "根据问题判断")
        case .session: String(localized: "会话")
        case .project: String(localized: "项目")
        case .decision: String(localized: "决策")
        case .person: String(localized: "人物")
        case .event: String(localized: "事件")
        case .knowledge: String(localized: "知识")
        case .preference: String(localized: "偏好")
        case .original: String(localized: "原件")
        }
    }
}

private extension AgentContext.Intent {
    var retrievalTitle: String {
        switch self {
        case .auto: String(localized: "根据问题判断")
        case .continue: String(localized: "继续工作")
        case .review: String(localized: "回顾")
        case .research: String(localized: "研究")
        case .verify: String(localized: "核实")
        }
    }
}

private extension RetrievalOptions.Ranking {
    var title: String {
        switch self {
        case .default: String(localized: "TiMem 默认")
        case .fusion: String(localized: "融合顺序（RRF）")
        case .recent: String(localized: "最近相关")
        }
    }
}

private extension RetrievalLab.Profile {
    var trialTitle: String {
        switch id {
        case "resume-session": String(localized: "继续上次会话")
        case "verify-original": String(localized: "核实原件")
        case "review-recent": String(localized: "回顾近期内容")
        default: id
        }
    }
}

struct AdvancedRetrievalSettings: View {
    let canSend: () async throws -> Bool
    @EnvironmentObject private var pa: PASettings
    @State private var saved = RetrievalOptions.load()
    @State private var draft = RetrievalOptions.load()
    @State private var page = 0
    @State private var capabilities: RetrievalLab.Capabilities?
    @State private var examples: [RetrievalLab.Example] = []
    @State private var profiles: [RetrievalLab.Profile] = []
    @State private var profileID = ""
    @State private var pendingCopy: RetrievalLab.Profile?
    @State private var previousDraft: RetrievalOptions?
    @State private var question = ""
    @State private var suite = "baseline"
    @State private var source = "all"
    @State private var compare = true
    @State private var budget = 0
    @State private var compact = false
    @State private var trace: RetrievalLab.Report?
    @State private var result: RetrievalLab.Report?
    @State private var onlyIssues = false
    @State private var failure: String?
    @State private var task: Task<Void, Never>?
    @State private var pending: PAModel?
    @State private var replies: [String: String] = [:]
    @State private var route = ""
    @State private var generating = false

    private var evaluation: RetrievalLab.Request {
        .init(action: "evaluate", options: draft, source: source, compare: compare, budget: budget, compact: compact)
    }

    private var selectedProfile: RetrievalLab.Profile? {
        profiles.first { $0.id == profileID }
    }

    // Include the draft even when comparison is off, and the selected identity
    // even when a profile happens to have the same options as the draft.
    private struct Trial: Equatable {
        let request: RetrievalLab.Request
        let profileID, question: String
        let draft: RetrievalOptions
    }

    private var inspection: Trial {
        let profile = selectedProfile
        let request = RetrievalLab.Request(action: "trace", suite: suite, options: profile?.options ?? draft,
                                           source: source, compare: compare,
                                           question: question.trimmingCharacters(in: .whitespacesAndNewlines),
                                           comparison: compare && profile != nil ? draft : nil)
        return Trial(request: request, profileID: profileID, question: question, draft: draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                POSSegments(labels: [String(localized: "检索配置"), String(localized: "调试"), String(localized: "评测")],
                            selected: page, width: 92) { page = $0; failure = nil }
                    .disabled(task != nil || !draft.valid)
                Spacer()
                if draft != saved {
                    Text(page == 1 && selectedProfile != nil ? String(localized: "草稿未应用") : String(localized: "未应用"))
                        .font(.posMeta).foregroundStyle(Color.hint)
                }
            }
            if page == 1 { profilePicker.disabled(task != nil) }
            processingPath
            if let task {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(generating ? String(localized: "已收到 \(String(replies.count)) 份回答") : String(localized: "正在运行…"))
                    Spacer()
                    Button(String(localized: "停止")) { task.cancel() }.buttonStyle(POSChoice())
                }.font(.posControl)
            }
            if let failure { Text(failure).font(.posControl).foregroundStyle(POS.posTextDanger).textSelection(.enabled) }
            Group {
                if page == 0 { configuration }
                else {
                    sandbox
                    if page == 1 { debugger } else { evaluationView }
                }
            }.disabled(task != nil)
        }
        .onChange(of: evaluation) { _, _ in
            result = nil
            replies.removeAll()
            route = ""
            failure = nil
        }
        .onChange(of: inspection) { _, _ in
            trace = nil
            if page == 1 { failure = nil }
        }
        .task(id: page) {
            if page == 0 {
                capabilities = try? await RetrievalLab.run(.init(action: "capabilities")).capabilities
                return
            }
            guard page == 1, examples.isEmpty else { return }
            do {
                let catalog = try await RetrievalLab.run(.init(action: "catalog"))
                examples = (catalog.cases ?? []) + (catalog.trials ?? [])
                profiles = catalog.profiles ?? []
                if question.isEmpty {
                    if draft == saved, let example = catalog.trials?.first {
                        select(example)
                        profileID = profiles.first(where: { $0.id == example.profile })?.id ?? ""
                    } else if let example = examples.dropFirst(12).first ?? examples.first {
                        select(example)
                    }
                }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .onDisappear { task?.cancel() }
        .alert(String(localized: "使用分析模型评测？"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { model in
            Button(String(localized: "开始评测")) { generate(model) }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { model in
            let count = String((result?.jobs?.count ?? 0) - (route == model.historyID && replies.count != result?.jobs?.count ? replies.count : 0))
            Text(String(localized: "将向 \(model.id) 发送 \(count) 次请求，可能产生费用。仅发送内置合成问题和检索摘录，不发送调试输入、评分标注或个人资料。"))
        }
    }

    private var processingPath: some View {
        let sandboxed = page != 0
        let options = page == 1 ? inspection.request.options : draft
        let content = options.readings && !sandboxed ? String(localized: "原件与摘要") : String(localized: "原件")
        let mode = options.mode == .text || sandboxed ? String(localized: "仅文本") : String(localized: "自动混合")
        var stages = [String(localized: "授权范围"), content, mode]
        if options.revision == .current { stages.append(String(localized: "优先现行版本")) }
        if options.revision == .history { stages.append(String(localized: "追溯历史")) }
        if options.rerank { stages.append(String(localized: "多证据重排")) }
        stages.append(options.ranking.title)
        if options.deduplicate { stages.append(String(localized: "合并重复原件")) }
        if options.topK > 0 { stages.append("Top \(options.topK)") }
        stages.append(String(localized: "原件核验"))
        return VStack(alignment: .leading, spacing: POS.posSpace4) {
            Text(stages.joined(separator: " → ")).font(.posControl).fixedSize(horizontal: false, vertical: true)
            if sandboxed {
                let budget = options.maxChars == 0 ? String(localized: "跟随请求") : String(options.maxChars)
                let type = options.contextType == .auto ? String(localized: "自动") : options.contextType.retrievalTitle
                let intent = options.intent == .auto ? String(localized: "自动") : options.intent.retrievalTitle
                note([String(localized: "上下文类型") + " " + type, String(localized: "使用意图") + " " + intent,
                      String(localized: "正文上限") + " " + budget].joined(separator: " · "))
            }
        }
    }

    private var contextSettings: some View {
        POSFormGroup {
            POSFormRow(title: String(localized: "上下文类型"), icon: "square.stack") {
                Picker(String(localized: "上下文类型"), selection: $draft.contextType) {
                    ForEach(AgentContext.Kind.allCases, id: \.self) { Text($0.retrievalTitle).tag($0) }
                }.labelsHidden().fixedSize()
            }
            POSFormRow(title: String(localized: "使用意图"), icon: "scope") {
                Picker(String(localized: "使用意图"), selection: $draft.intent) {
                    ForEach(AgentContext.Intent.allCases, id: \.self) { Text($0.retrievalTitle).tag($0) }
                }.labelsHidden().fixedSize()
            }
            POSFormRow(title: String(localized: "正文上限"), icon: "text.alignleft") {
                if draft.maxChars != 0 {
                    TextField(String(localized: "正文上限"), value: $draft.maxChars, format: .number.grouping(.never))
                        .frame(width: POS.posSpace64).multilineTextAlignment(.trailing).monospacedDigit()
                        .textFieldStyle(.roundedBorder)
                }
                Toggle(String(localized: "跟随请求"), isOn: Binding(
                    get: { draft.maxChars == 0 },
                    set: { draft.maxChars = $0 ? 0 : AgentContext().maxChars }
                )).toggleStyle(.checkbox)
            }
        }
    }

    private func modelState(_ capabilities: RetrievalLab.Capabilities) -> String {
        if capabilities.configurationError == true { return String(localized: "向量模型配置无效，使用文本检索") }
        if !capabilities.hybrid || capabilities.model == "disabled" { return String(localized: "当前运行时仅支持文本") }
        return capabilities.installed ? String(localized: "已找到向量模型文件") : String(localized: "未安装向量模型，使用文本检索")
    }

    private var modelSettings: some View {
        HStack(spacing: POS.posSpace12) {
            if let capabilities {
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Label(modelState(capabilities), systemImage: "cpu").foregroundStyle(Color.hint)
                    if capabilities.hybrid && capabilities.model != "disabled" {
                        let provider = capabilities.provider.map { $0 + " · " } ?? ""
                        Text(verbatim: provider + capabilities.model + " · " + String(capabilities.dimension) + "D")
                            .lineLimit(1).truncationMode(.middle).help(capabilities.model).textSelection(.enabled)
                    }
                }
            }
            Spacer()
            Menu(String(localized: "向量模型")) {
                Button(String(localized: "打开配置目录")) { revealModelSettings() }
                if let template = Bundle.main.url(forResource: "embeddings.example", withExtension: "json", subdirectory: "Kristal") {
                    Button(String(localized: "查看配置模板")) { NSWorkspace.shared.activateFileViewerSelecting([template]) }
                }
                Button(String(localized: "刷新")) {
                    start { capabilities = try await RetrievalLab.run(.init(action: "capabilities")).capabilities }
                }
            }.fixedSize()
        }.font(.posControl)
    }

    private func revealModelSettings() {
        let directory = Library.support.appendingPathComponent("Runtime", isDirectory: true)
        let config = directory.appendingPathComponent("embeddings.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: config.path) {
                NSWorkspace.shared.activateFileViewerSelecting([config])
            } else {
                NSWorkspace.shared.open(directory)
            }
        } catch { failure = error.localizedDescription }
    }

    private var configuration: some View {
        Group {
            contextSettings
            if !draft.valid {
                Text(String(localized: "请输入 256 到 16000 之间的整数。")).font(.posControl).foregroundStyle(POS.posTextDanger)
            }
            note(String(localized: "默认 4000，最多 16000 个字符。指定上限后仅收窄请求，类型与意图以显式请求为先。"))
            POSFormGroup {
                POSFormRow(title: String(localized: "检索方式"), icon: "magnifyingglass") {
                    Picker(String(localized: "检索方式"), selection: $draft.mode) {
                        Text(String(localized: "自动混合")).tag(RetrievalOptions.Mode.auto)
                        Text(String(localized: "仅文本")).tag(RetrievalOptions.Mode.text)
                    }.labelsHidden().fixedSize()
                }
                POSFormRow(title: String(localized: "候选上限"), icon: "number") {
                    Text(draft.topK == 0 ? String(localized: "跟随请求") : "Top \(draft.topK)").monospacedDigit()
                    Stepper(String(localized: "候选上限"), value: $draft.topK, in: 0...20).labelsHidden()
                }
                POSFormRow(title: String(localized: "版本偏好"), icon: "clock.arrow.circlepath") {
                    Picker(String(localized: "版本偏好"), selection: $draft.revision) {
                        Text(String(localized: "根据问题判断")).tag(RetrievalOptions.Revision.auto)
                        Text(String(localized: "优先现行版本")).tag(RetrievalOptions.Revision.current)
                        Text(String(localized: "追溯历史")).tag(RetrievalOptions.Revision.history)
                    }.labelsHidden().fixedSize()
                }
                POSFormRow(title: String(localized: "排序方式"), icon: "list.number") {
                    Picker(String(localized: "排序方式"), selection: $draft.ranking) {
                        ForEach(RetrievalOptions.Ranking.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                toggle(String(localized: "多证据重排"), "arrow.up.arrow.down", $draft.rerank)
                toggle(String(localized: "合并重复原件"), "doc.on.doc", $draft.deduplicate)
                toggle(String(localized: "允许会话摘要参与检索"), "text.bubble", $draft.readings)
            }
            modelSettings
            note(String(localized: "将配置模板补全后存为 Runtime/embeddings.json，重新启动后生效。"))
            note(String(localized: "自动混合在本机向量可用时结合文本检索。候选上限只收窄上下文结果，不改变直接搜索、授权范围和原件版本校验。"))
            HStack {
                Menu(String(localized: "管理配置")) {
                    Button(String(localized: "导入配置草稿")) { loadOptions() }
                    Button(String(localized: "导出配置草稿")) { save(draft, "retrieval-v1") }.disabled(!draft.valid)
                    Divider()
                    Button(String(localized: "恢复默认值")) { draft = RetrievalOptions() }
                        .disabled(draft == RetrievalOptions())
                }.fixedSize()
                Spacer()
                Button(previousDraft == nil ? String(localized: "撤销更改") : String(localized: "恢复复制前的草稿")) {
                    draft = previousDraft ?? saved
                    previousDraft = nil
                }.buttonStyle(POSChoice()).disabled(previousDraft == nil && draft == saved)
                Button(String(localized: "应用配置")) { draft.save(); saved = draft; previousDraft = nil }
                    .buttonStyle(POSChoice(primary: true)).disabled(draft == saved || !draft.valid)
            }
            note(String(localized: "可以先调试和评测草稿。应用后，桌面搜索和已授权的 Agent 从下一次检索开始使用。"))
        }
    }

    private func toggle(_ title: String, _ icon: String, _ value: Binding<Bool>) -> some View {
        POSFormRow(title: title, icon: icon) {
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    private var sandbox: some View {
        Group {
            note(String(localized: "临时合成库只使用文本原件，不读取个人资料、向量或会话摘要。未设置上限时取前五条。"))
            HStack {
                Picker(String(localized: "来源"), selection: $source) {
                    Text(String(localized: "全部来源")).tag("all")
                    Text(String(localized: "聊天")).tag("chat")
                    Text(String(localized: "文件")).tag("file")
                    Text(String(localized: "照片转写")).tag("photo")
                    Text(String(localized: "会议")).tag("meeting")
                }.fixedSize()
                Spacer()
                let comparingDraft = page == 1 && selectedProfile != nil
                Toggle(comparingDraft ? String(localized: "与当前草稿对比") : String(localized: "与默认配置对比"), isOn: $compare)
            }.font(.posControl)
        }
    }

    private func select(_ example: RetrievalLab.Example) {
        question = example.question
        suite = example.suite
    }

    private var profilePicker: some View {
        HStack {
            Picker(String(localized: "试用方案"), selection: $profileID) {
                Text(String(localized: "当前草稿")).tag("")
                ForEach(profiles) { profile in
                    Text(profile.trialTitle).tag(profile.id)
                }
            }.fixedSize()
            Spacer()
            if let profile = selectedProfile {
                Button(String(localized: "复制为草稿")) {
                    if draft == saved { copyToDraft(profile) }
                    else { pendingCopy = profile }
                }.buttonStyle(POSChoice()).disabled(draft == profile.options)
            }
        }.font(.posControl)
        .alert(String(localized: "替换未应用的草稿？"), isPresented: Binding(
            get: { pendingCopy != nil }, set: { if !$0 { pendingCopy = nil } }
        ), presenting: pendingCopy) { profile in
            Button(String(localized: "替换")) { copyToDraft(profile) }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { profile in
            Text(String(localized: "将「\(profile.trialTitle)」复制为草稿。应用前可以恢复原草稿，现有设置保持不变。"))
        }
    }

    private func copyToDraft(_ profile: RetrievalLab.Profile) {
        pendingCopy = nil
        previousDraft = draft
        draft = profile.options
        profileID = ""
        page = 0
    }

    private func inspect() {
        let trial = inspection
        trace = nil
        start {
            let report = try await RetrievalLab.run(trial.request)
            guard trial == inspection else { return }
            trace = report
        }
    }

    private var debugger: some View {
        Group {
            HStack {
                Picker(String(localized: "合成资料"), selection: $suite) {
                    Text(String(localized: "多轮讨论")).tag("discussions")
                    Text(String(localized: "基础集")).tag("baseline")
                    Text(String(localized: "留出集")).tag("blind")
                }.fixedSize().onChange(of: suite) { _, value in
                    if let first = examples.first(where: { $0.suite == value }),
                       examples.contains(where: { $0.suite != value && $0.question == question }) {
                        select(first)
                    }
                }
                Spacer()
                Menu(String(localized: "选择示例")) {
                    ForEach(examples.filter { $0.suite == suite }) { example in
                        Button(example.id + "  " + example.question) { select(example) }
                    }
                }.fixedSize().disabled(examples.isEmpty)
            }.font(.posControl)
            HStack {
                TextField(String(localized: "输入检索问题"), text: $question, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button(String(localized: "跟踪检索"), action: inspect)
                    .buttonStyle(POSChoice(primary: true)).disabled(!validQuestion)
            }
            if !validQuestion && !question.isEmpty {
                note(String(localized: "请输入 1 到 256 个字符，不能使用标签查询。"))
            }
            if let trace, let current = trace.trace {
                let title = selectedProfile?.trialTitle ?? String(localized: "当前草稿")
                let baselineTitle = selectedProfile == nil ? String(localized: "默认配置") : String(localized: "当前草稿")
                RetrievalComparisonView(trace: current, baseline: trace.defaultTrace, title: title, baselineTitle: baselineTitle)
                traceDetails(current, title: title)
                if let baseline = trace.defaultTrace { traceDetails(baseline, title: baselineTitle) }
                Button(String(localized: "导出跟踪记录")) { save(trace, "trace") }.buttonStyle(POSChoice())
            }
        }
    }

    private func traceDetails(_ trace: RetrievalLab.Trace, title: String) -> some View {
        DisclosureGroup(String(localized: "检索细节 · \(title)")) {
            RetrievalTraceView(trace: trace, baseline: nil)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, POS.posSpace8)
        }.font(.posControl)
    }

    private var validQuestion: Bool {
        guard let term = inspection.request.question, (1...256).contains(term.unicodeScalars.count) else { return false }
        return !term.hasPrefix("#") && !term.hasPrefix("\u{ff03}")
    }

    private var evaluationView: some View {
        Group {
            HStack {
                Picker(String(localized: "摘录总字数"), selection: $budget) {
                    Text(String(localized: "全部摘录")).tag(0)
                    ForEach([32, 64, 128, 256, 512], id: \.self) { Text(String($0)).tag($0) }
                }.fixedSize()
                Spacer()
                Picker(String(localized: "回答要求"), selection: $compact) {
                    Text(String(localized: "完整短语")).tag(false)
                    Text(String(localized: "精简摘录")).tag(true)
                }.fixedSize()
            }.font(.posControl)
            HStack {
                Button(String(localized: "运行本地评测")) {
                    let request = evaluation
                    start {
                        result = try await RetrievalLab.run(request)
                        replies.removeAll()
                        route = ""
                    }
                }.buttonStyle(POSChoice(primary: true))
            }.font(.posControl)
            if let result, let summary = result.summary, let rows = result.rows {
                RetrievalMetrics(report: result, summary: summary)
                modelActions(result)
                HStack {
                    Text(String(localized: "逐题复查")).font(.posTitle)
                    Spacer()
                    Toggle(String(localized: "仅看异常"), isOn: $onlyIssues).font(.posControl)
                }
                if onlyIssues && !rows.contains(where: \.needsReview) { note(String(localized: "当前检查未发现异常。")) }
                LazyVStack(alignment: .leading, spacing: POS.posSpace12) {
                    ForEach(rows.filter { !onlyIssues || $0.needsReview }) { row in
                        RetrievalCaseView(row: row) {
                            profileID = ""
                            question = row.question
                            suite = row.suite
                            page = 1
                        }
                    }
                }
            } else {
                note(String(localized: "40 道基础题和 18 道留出题。先在本机检查证据命中、缺漏和混淆。生成回答需要另行选择模型或导入回答。"))
            }
        }
    }

    private func modelActions(_ report: RetrievalLab.Report) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack {
                Button(String(localized: "用分析模型作答")) {
                    start {
                        await pa.loadIfNeeded()
                        try Task.checkCancellation()
                        guard let model = pa.active else {
                            throw LocalFailure(String(localized: "请先在「分析模型」选择供应商模型。评测不会启动外部 Agent。"))
                        }
                        pending = model
                    }
                }.buttonStyle(POSChoice()).disabled(report.pinned != true)
                Spacer()
                Menu(String(localized: "导入与导出")) {
                    Button(String(localized: "导出模型输入")) { save(report.jobs, "prompts") }
                    Button(String(localized: "导入回答并评分")) { loadReplies() }
                    Button(String(localized: "导出回答")) { save(replies, "replies") }.disabled(replies.isEmpty)
                    Button(String(localized: "导出评测报告")) { save(report, "report") }
                }.fixedSize()
            }
            if !route.isEmpty, !replies.isEmpty, replies.count != report.jobs?.count {
                note(String(localized: "已保留本次的部分回答。选择同一个模型可继续，也可导出后离线评分。"))
            } else if report.facts == nil {
                note(String(localized: "尚未评测回答。缺证题返回相关资料，不代表模型会编造答案。"))
            }
        }
    }

    private func start(_ operation: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        failure = nil
        task = Task { @MainActor in
            defer { task = nil; generating = false }
            do { try await operation() }
            catch is CancellationError {}
            catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func generate(_ model: PAModel) {
        guard let report = result else { return }
        let revision = pa.revision
        start {
            generating = true
            if route != model.historyID || replies.count == report.jobs?.count { replies = [:] }
            route = model.historyID
            let outputs = try await RetrievalLab.generate(report, replies: replies) { job in
                guard try await canSend() else {
                    throw LocalFailure(String(localized: "外部资料分析已暂停。可在「设置 → 访问权限」中开启。"))
                }
                guard revision == pa.revision, pa.active?.historyID == model.historyID else {
                    throw LocalFailure(String(localized: "分析模型已更改，请重新评测。"))
                }
                return try await PicoHarness.activity(model, instructions: job.instructions, prompt: job.prompt)
            } progress: { replies = $0 }
            try await score(outputs, provider: model.id)
        }
    }

    private func score(_ outputs: [String: String], provider: String) async throws {
        var request = evaluation
        request.replay = outputs
        var scored = try await RetrievalLab.run(request)
        scored.provider = provider
        result = scored
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "personos-" + name + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: url, options: .atomic)
        } catch { failure = error.localizedDescription }
    }

    private func loadOptions() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: 4097), let options = RetrievalOptions.imported(data) else {
                throw LocalFailure(String(localized: "无法读取检索配置。请选择完整的 v1 JSON 文件。"))
            }
            draft = options
            previousDraft = nil
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func loadReplies() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        start {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: 1_048_577), bytes.count <= 1_048_576,
                  let values = try? JSONDecoder().decode([String: String].self, from: bytes),
                  !values.isEmpty else {
                throw LocalFailure(String(localized: "请选择不超过 1 MB 的回答 JSON 文件。"))
            }
            try await score(values, provider: String(localized: "离线回放"))
            replies = values
            route = ""
        }
    }
}

struct RetrievalTraceView: View {
    let trace: RetrievalLab.Trace
    let baseline: RetrievalLab.Trace?

    private func context(_ trace: RetrievalLab.Trace) -> String {
        [trace.contextType?.retrievalTitle, trace.intent?.retrievalTitle,
         trace.maxChars.map { String(localized: "正文上限") + " " + String($0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func reason(_ c: RetrievalLab.Candidate) -> String {
        switch c.reason {
        case "returned": return "#" + String(c.rank ?? 0)
        case "limit": return String(localized: "超出上限")
        case "scope": return String(localized: "上下文不符")
        case "weak": return String(localized: "匹配较弱")
        case "draft": return String(localized: "排除草案")
        case "revision": return String(localized: "版本不符")
        case "copy": return String(localized: "重复") + " " + (c.representative ?? "")
        default: return c.reason
        }
    }

    private func stage(_ name: String) -> String {
        switch name {
        case "question": return String(localized: "问句补充")
        case "supplement": return String(localized: "邻近词补充")
        case "text": return String(localized: "文本检索")
        default: return name
        }
    }

    private func version(_ c: RetrievalLab.Candidate) -> String {
        switch c.state {
        case -1: return String(localized: "草案")
        case 1: return String(localized: "已确认")
        case 2: return String(localized: "更正")
        default: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            let scope = trace.history ? String(localized: "追溯历史") :
                trace.current ? String(localized: "优先现行版本") : String(localized: "未限定版本")
            let mode = trace.multiple ? String(localized: "多项问题") :
                trace.isQuestion ? String(localized: "单项问题") : String(localized: "关键词")
            Text([mode, scope, String(localized: "可见原件 \(String(trace.visible)) 份"),
                  String(format: "%.2f ms", trace.ms)].joined(separator: " · ")).font(.posTitle)
            if !context(trace).isEmpty { Text(context(trace)) }
            Text(trace.terms.joined(separator: " / ")).foregroundStyle(Color.hint)
            ForEach(trace.probes.indices, id: \.self) { i in
                let probe = trace.probes[i]
                Text(stage(probe.origin) + "  " + String(probe.count) + "  ·  " + String(format: "%.2f ms", probe.ms))
            }
            if let baseline {
                if context(baseline) != context(trace), !context(baseline).isEmpty {
                    Text(String(localized: "默认返回") + "  " + context(baseline)).foregroundStyle(Color.hint)
                }
                Text(String(localized: "默认返回") + "  " + baseline.returned.joined(separator: " → "))
            }
            Text(String(localized: "当前返回") + "  " + (trace.returned.isEmpty ? "—" : trace.returned.joined(separator: " → ")))
                .fontWeight(.medium)
            if trace.candidates.isEmpty { Text(String(localized: "未找到候选原件。")).foregroundStyle(Color.hint) }
            ForEach(trace.candidates) { c in
                Rule()
                HStack {
                    Text(c.id + "  " + c.title).font(.posTitle)
                    Spacer()
                    Text(reason(c)).foregroundStyle(c.rank == nil ? Color.hint : POS.posTextSuccess)
                }
                Text(c.excerpt)
                let detail = [c.source, String(c.at.prefix(10)), version(c), stage(c.origin),
                              String(localized: "匹配强度") + String(format: " %.3f", c.strength),
                              String(localized: "优先级") + " " + String(c.priority)]
                Text(detail.filter { !$0.isEmpty }.joined(separator: " · ")).font(.posMeta).foregroundStyle(Color.hint)
            }
        }.font(.posControl).textSelection(.enabled)
    }
}

struct RetrievalMetrics: View {
    let report: RetrievalLab.Report
    let summary: RetrievalLab.Summary

    private func pair(_ title: String, _ n: Int, _ total: Int, _ baseline: Int? = nil) -> some View {
        GridRow {
            Text(title)
            Text(total > 0 ? "\(n) / \(total)" : "—")
            if let baseline { Text("\(baseline) / \(total)").foregroundStyle(Color.hint) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Grid(alignment: .leading, horizontalSpacing: POS.posSpace24, verticalSpacing: POS.posSpace8) {
                GridRow {
                    Text(String(localized: "证据检索"))
                    Text(String(localized: "当前"))
                    if report.baseline != nil { Text(String(localized: "默认")) }
                }.font(.posTitle)
                pair(String(localized: "至少命中一项"), summary.hit, summary.answerable, report.baseline?.hit)
                pair(String(localized: "证据齐全"), summary.complete, summary.answerable, report.baseline?.complete)
                pair(String(localized: "多证据齐全"), summary.multi_complete, summary.multi, report.baseline?.multi_complete)
                pair(String(localized: "缺证题有候选"), summary.insufficient_nonempty, summary.insufficient,
                     report.baseline?.insufficient_nonempty)
                if let delivered = report.delivered {
                    pair(String(localized: "截取后证据齐全"), delivered.complete, delivered.answerable)
                }
            }
            let flags = [("duplicate", String(localized: "重复")), ("stale", String(localized: "过时")),
                         ("namesake", String(localized: "同名混淆")), ("other_project", String(localized: "项目混淆"))]
            Text(flags.map { $1 + " " + String(summary.flags[$0]?.results ?? 0) }.joined(separator: "  ·  "))
            if let engine = report.runtime {
                Text(engine.engine + "  ·  Kristal " + engine.kristal + "  ·  TiMem " + engine.timem)
                    .foregroundStyle(Color.hint).font(.posMeta)
            }
            if let facts = report.facts, let strict = report.strict {
                Rule()
                Text((report.provider.map { $0 + "  ·  " } ?? "") + String(localized: "已评 \(String(facts.evaluated)) / \(String(summary.questions)) 题"))
                    .font(.posTitle)
                Grid(alignment: .leading, horizontalSpacing: POS.posSpace24, verticalSpacing: POS.posSpace8) {
                    pair(String(localized: "严格摘录"), strict.correct, facts.evaluated)
                    pair(String(localized: "事实与拒答"), facts.correct, facts.evaluated)
                    pair(String(localized: "端到端正确"), facts.end_to_end, facts.evaluated)
                    pair(String(localized: "缺证题正确拒答"), strict.negative_abstained, strict.negative_cases)
                    pair(String(localized: "有问题的引文"), facts.bad_citations, facts.citations)
                    pair(String(localized: "未引全来源"), facts.incomplete_sources, facts.answers)
                }
            }
        }.font(.posControl).monospacedDigit().textSelection(.enabled)
    }
}

struct RetrievalCaseView: View {
    let row: RetrievalLab.Row
    let inspect: () -> Void

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                if let why = row.why { Text(why) }
                ForEach(row.need.keys.sorted(), id: \.self) { key in
                    Text(key + "  " + (row.need[key] ?? ""))
                        .foregroundStyle(row.missing.contains(key) ? POS.posTextWarning : POS.posTextSuccess)
                }
                if let hits = row.defaultHits {
                    Text(String(localized: "默认返回") + "  " + hits.joined(separator: " → ")).foregroundStyle(Color.hint)
                }
                ForEach(row.hits) { hit in
                    Text(([String(hit.rank), hit.id, hit.source, hit.excerpt] + hit.flags).joined(separator: "  "))
                    if row.excerpts[hit.id] != hit.excerpt {
                        let sent = row.excerpts[hit.id] ?? "—"
                        Text(String(localized: "截取后") + "  " + sent).foregroundStyle(POS.posTextWarning)
                    }
                }
                if let grade = row.grade {
                    Text(grade.raw).font(.system(.caption, design: .monospaced))
                    Text(String(localized: "严格摘录") + "  " + (grade.correct ? "✓" : grade.errors.joined(separator: ", ")))
                    Text(String(localized: "事实与拒答") + "  " +
                         (grade.facts.correct ? "✓" : grade.facts.errors.joined(separator: ", ")))
                    if !grade.facts.uncited.isEmpty {
                        Text(String(localized: "未引全来源") + "  " + grade.facts.uncited.joined(separator: ", "))
                    }
                }
                Button(String(localized: "调试这道题"), action: inspect).buttonStyle(POSChoice())
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, POS.posSpace8).textSelection(.enabled)
        } label: {
            HStack {
                Text(row.id).foregroundStyle(Color.hint)
                Text(row.question)
                Spacer()
                if row.needsReview { Image(systemName: "exclamationmark.circle").foregroundStyle(POS.posTextWarning) }
            }
        }.font(.posControl)
    }
}
