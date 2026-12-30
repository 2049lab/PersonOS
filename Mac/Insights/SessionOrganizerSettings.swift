import SwiftUI

/// Keep only the scope and route shown in the prompt. Recheck both before handing
/// the current model to the organizer, including after a provider reimport.
struct SessionOrganizerConsent: Equatable {
    enum Stage { case summaries, clues }

    let stage: Stage
    let history: Bool
    let modelID: String
    let endpoint: URL
    let revision: UUID
    let recipient: String

    init?(stage: Stage, model: PAModel, revision: UUID, history: Bool) {
        guard model.sessionCompatible, let endpoint = model.sessionEndpoint else { return nil }
        self.stage = stage
        self.history = history
        self.revision = revision
        self.modelID = model.id
        self.endpoint = endpoint
        recipient = "\(model.providerName) · \(model.model)"
    }

    var title: String {
        stage == .summaries ? "持续发送会话片段生成摘要？" : "额外发送摘要和原话提取线索？"
    }

    var message: String {
        let scope = history ? "包含历史会话和新建会话" : "仅限开启摘要后新建的会话，旧会话中的后续发言也会排除"
        let content = stage == .summaries
            ? "将自动发送筛选后的用户和助手发言，生成带出处的摘要。"
            : "在摘要的授权范围内，将额外发送短标题、摘要和本人发言摘录。已生成的摘要也会参与整理。"
        return """
        \(recipient)
        \(endpoint.absoluteString)

        适用于这台 Mac 上获准整理的 AI 会话。\(scope)。\(content)

        片段可能含私人信息，服务商可能收取费用。开启后会持续发送，无需逐次确认。可随时在「会话整理」中关闭。
        """
    }
}

struct SessionOrganizerSettings: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var organizer: SessionOrganizer
    let permissions: [String: Bool]
    @EnvironmentObject private var pa: PASettings
    @State private var selectedID: String?
    @State private var history = false
    @State private var confirmation: SessionOrganizerConsent?
    @State private var saving = false

    private func accepts(_ model: PAModel) -> Bool {
        model.sessionCompatible && (!organizer.l2Enabled || model.sessionRoute == organizer.boundRoute)
    }
    private var selected: PAModel? {
        let id = organizer.l2Enabled ? organizer.modelID : (selectedID ?? pa.sessionPreferredID)
        return pa.sessionModels.first { $0.id == id && accepts($0) }
    }
    private var enabled: Bool {
        !organizer.paused && permissions["agents"] == true && permissions["chat"] == true && selected != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            if !organizer.loaded && organizer.issue == nil {
                ProgressView("正在检查会话整理状态").controlSize(.small)
            } else {
                status
                if organizer.legacy {
                    Text("此 Mac 的会话已由独立后台任务托管。请通过原任务管理模型和权限，应用不会重复整理。")
                        .font(.posControl).foregroundStyle(Color.hint)
                } else if organizer.loaded && pa.loaded {
                    configuration.disabled(saving)
                } else if organizer.loaded {
                    ProgressView("正在读取模型配置").controlSize(.small)
                }
            }
            LocalEmbeddingSettings()
        }
        .task(id: organizer.loaded && !organizer.legacy) {
            if organizer.loaded && !organizer.legacy { await pa.loadIfNeeded() }
        }
        .onChange(of: organizer.l2Enabled) { history = false }
        .onDisappear { confirmation = nil }
        .alert(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { proposal in
            Button("取消", role: .cancel) {}
            Button("允许持续发送") {
                guard let model = selected, consent(proposal.stage) == proposal else { return }
                save {
                    await organizer.configure(model: model, history: proposal.history, l3: proposal.stage == .clues)
                }
            }
        } message: { proposal in
            Text(verbatim: proposal.message)
        }
    }

    private var status: some View {
        POSFormGroup {
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                HStack(spacing: POS.posSpace8) {
                    if saving || ((organizer.running || organizer.progress?.state == "running") && organizer.progress?.fraction == nil) {
                        ProgressView().controlSize(.small)
                    }
                    Text(organizer.progressTitle).font(.posBody.weight(.medium))
                    Spacer(minLength: 0)
                    taskActions
                }
                if let item = organizer.progress {
                    SessionStageProgress(item: item, showsStage: item.stageTitle != organizer.progressTitle)
                }
                if let issue = organizer.issue {
                    Text(issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                }
                if !counts.isEmpty { Text(counts).font(.posControl).foregroundStyle(Color.hint) }
                if let status = organizer.projectStatus {
                    Text(status).font(.posMeta).foregroundStyle(Color.hint)
                        .help("按会话计数。分析后没有可核实的依据时，不生成线索。")
                }
                nextStep
            }.padding(.vertical, POS.posSpace12)
            if organizer.loaded && !organizer.legacy {
                row("本机统计 · L1", "仅在本机统计你在 AI 会话中的发言频率和活跃时间。") {
                    if permissions["agents"] == false {
                        Text("已暂停").foregroundStyle(Color.hint)
                    } else if organizer.paused {
                        Text(organizer.pausing ? "正在暂停" : "已暂停").foregroundStyle(Color.hint)
                    } else if organizer.l1Count == 0 {
                        Button("接入会话") { owner.route(.sources) }.buttonStyle(POSChoice())
                    } else {
                        Text("自动整理").foregroundStyle(Color.hint)
                    }
                }
            }
        }
    }

    @ViewBuilder private var taskActions: some View {
        if !organizer.legacy {
            if !organizer.running && !organizer.paused {
                Button(organizer.issue == nil ? "立即检查" : "重试") { organizer.retry() }
                    .buttonStyle(POSChoice()).disabled(saving)
            }
            if organizer.loaded {
                Button(organizer.pausing ? "正在暂停" : organizer.paused ? "继续" : "暂停") {
                    let pause = !organizer.paused
                    Task { await organizer.setPaused(pause) }
                }
                .buttonStyle(POSChoice(primary: organizer.paused && !organizer.pausing))
                .disabled(!organizer.canPause || saving)
                .help("暂停后不再启动新请求。已发出的请求会完成并保存，继续时从未完成处接续。")
            }
        }
    }

    @ViewBuilder private var nextStep: some View {
        Group {
            if organizer.paused {
                Text(organizer.pausing ? "已停止发送新请求，正在保存已返回的结果。" : "已保存进度，重新打开应用后仍会暂停。")
            } else if !organizer.legacy && !organizer.running && organizer.issue == nil && permissions["agents"] == true {
                if organizer.l1Count == 0 {
                    Text("先接入一个 Agent，导入会话后就能搜索原文。")
                } else if (organizer.blockedCount ?? 0) > 0 {
                    Text("未通过校验的片段已停止自动重试，已生成的摘要仍可查看。")
                } else if !organizer.l2Enabled && organizer.l2Count == 0 {
                    Text("想查看第一份摘要？在下方选择模型，并确认允许发送的范围。")
                } else if organizer.l2Enabled && !organizer.historyEnabled && organizer.l2Count == 0 {
                    Text("只整理开启摘要后新建的会话。可以在已连接的 Agent 中开始一段新对话。")
                }
            }
        }.font(.posControl).foregroundStyle(Color.hint)
        if (organizer.l2Count ?? 0) > 0 && permissions["agents"] == true {
            HStack(spacing: POS.posSpace16) {
                Button("查看会话摘要") { open(.summaries) }
                if organizer.l3Enabled || organizer.legacy {
                    Button("项目与目标") { open(.manual(.project)) }
                    Button("变化记录") { open(.changes) }
                }
            }.buttonStyle(.plain).font(.posControl).foregroundStyle(Color.iris)
        }
    }

    private func open(_ tab: MemoryTab) {
        owner.showCurrentMemory()
        owner.localAccess.studio.remoteView = false
        owner.memoryTab = tab
        owner.route(.memory)
    }

    private var counts: String {
        [organizer.l1Count.map { "已统计 \($0.formatted()) 份会话" },
         organizer.l2Count.map { "摘要 \($0.formatted()) 份" },
         organizer.pendingCount.flatMap { !organizer.running && $0 > 0 ? "待处理 \($0.formatted()) 份" : nil },
         organizer.blockedCount.flatMap { !organizer.running && $0 > 0 ? "\($0.formatted()) 个片段未通过校验" : nil }]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }

    @ViewBuilder private var configuration: some View {
        if permissions["agents"] == false || permissions["chat"] == false {
            Text("请在「授权 → 访问权限」中开启「本地 AI 会话」和「外部资料分析」后再发送。")
                .font(.posControl).foregroundStyle(POS.posTextWarning)
        }
        POSFormGroup {
            modelRow
            if let error = pa.failure {
                Text(error).font(.posControl).foregroundStyle(POS.posTextWarning).padding(.vertical, POS.posSpace8)
            }
            if organizer.l2Enabled {
                row("会话范围", "更换模型或调整范围前，请先关闭会话摘要。") {
                    Text(organizer.historyEnabled ? "历史和新建会话" : "仅新建会话")
                }
            } else {
                row("包含历史会话", history ? "授权后也会发送历史会话，工作量和费用可能增加。" : "仅发送开启摘要后新建的会话。") {
                    Toggle("包含历史会话", isOn: $history).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
        }
        POSFormGroup {
            row("会话摘要 · L2", "持续发送筛选后的对话片段。关闭后同时停止提取线索，原件和已生成的摘要保留在本机。") {
                if organizer.l2Enabled {
                    Button("关闭摘要") {
                        save { await organizer.configure(model: nil, history: false, l3: false) }
                    }.buttonStyle(POSChoice())
                } else {
                    Button("开启摘要…") { confirmation = consent(.summaries) }
                        .buttonStyle(POSChoice(primary: true)).disabled(!enabled)
                }
            }
            row("项目与目标线索 · L3", "另行发送摘要和本人摘录，提取项目、目标、变化和研究方法。关闭后隐藏自动线索。") {
                if organizer.l3Enabled {
                    Button("关闭线索") { save { await organizer.disableClues() } }.buttonStyle(POSChoice())
                } else {
                    Button("开启线索…") { confirmation = consent(.clues) }
                        .buttonStyle(POSChoice()).disabled(!organizer.l2Enabled || !enabled)
                        .help("先开启会话摘要，再单独授权提取线索。")
                }
            }
        }
    }

    @ViewBuilder private var modelRow: some View {
        let models = pa.sessionModels.filter(accepts)
        if organizer.l2Enabled, selected == nil {
            row("整理模型不可用", "关闭摘要后可以重新选择模型。") { EmptyView() }
        } else if models.isEmpty {
            row(pa.sessionModels.isEmpty ? "添加整理模型" : "暂无兼容模型", "需要支持 HTTPS Chat Completions 的模型和 API 密钥。") {
                Button("管理模型") { owner.settingsKey = ControlCenterView.assistantIndex }.buttonStyle(POSChoice())
            }.help("使用标准请求头和 max_tokens。模型 ID 仅限英文字母、数字、点号、下划线和连字符，最多 96 个字符。")
        } else {
            row("整理模型", selected?.sessionEndpoint?.host ?? "选择接收会话片段的服务。") {
                Picker("整理模型", selection: Binding(get: { selected?.id ?? "" }, set: { selectedID = $0 })) {
                    if !organizer.l2Enabled { Text("选择模型").tag("") }
                    ForEach(models) { model in Text("\(model.providerName) · \(model.model)").tag(model.id) }
                }
                .pickerStyle(.menu).labelsHidden().disabled(organizer.l2Enabled)
                .frame(maxWidth: 310, alignment: .trailing)
            }
        }
    }

    private func row<Accessory: View>(_ title: String, _ detail: String,
                                      @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: POS.posSpace16) {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                Text(title).font(.posBody)
                Text(detail).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            accessory().fixedSize(horizontal: false, vertical: true)
        }.font(.posControl).padding(.vertical, POS.posSpace12)
    }

    private func consent(_ stage: SessionOrganizerConsent.Stage) -> SessionOrganizerConsent? {
        guard enabled, let selected, !organizer.legacy, !saving, organizer.loaded,
              organizer.l2Enabled == (stage == .clues), !organizer.l3Enabled else { return nil }
        return SessionOrganizerConsent(stage: stage, model: selected, revision: pa.revision,
                                       history: stage == .clues ? organizer.historyEnabled : history)
    }

    private func save(_ change: @escaping @MainActor () async -> Void) {
        guard !saving, owner.canPresent, !organizer.legacy else { return }
        saving = true
        Task {
            defer { saving = false }
            guard owner.canPresent else { return }
            await change()
        }
    }
}

private struct SessionStageProgress: View {
    let item: SessionProgress
    let showsStage: Bool

    private var detail: String {
        var parts = [String]()
        if showsStage { parts.append(item.stageTitle) }
        if item.fraction != nil {
            parts.append("\(item.unitTitle) \(item.completed.formatted()) / \(item.total.formatted())")
        } else if item.completed > 0 {
            parts.append("\(item.unitTitle)已完成 \(item.completed.formatted())")
        }
        if item.pending > 0 { parts.append("待处理 \(item.pending.formatted())") }
        if item.inFlight > 0 { parts.append("请求中 \(item.inFlight.formatted())") }
        if item.retry > 0 { parts.append("待重试 \(item.retry.formatted())") }
        if item.blocked > 0 { parts.append("未通过 \(item.blocked.formatted())") }
        let duration = Duration.seconds(item.elapsed)
        parts.append("本轮用时 " + duration.formatted(.time(pattern: item.elapsed >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if let value = item.fraction {
                ProgressView(value: value).progressViewStyle(.linear).accessibilityLabel(item.stageTitle)
            }
            Text(detail).font(.posMeta.monospacedDigit()).foregroundStyle(Color.hint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SessionOrganizerHint: View {
    @ObservedObject var organizer: SessionOrganizer
    let summaries: Bool
    let open: () -> Void

    private var label: String {
        if organizer.paused { return organizer.progressTitle }
        if organizer.legacy { return "会话已由独立任务托管" }
        if let issue = organizer.issue { return issue }
        if !organizer.l2Enabled {
            return summaries ? "选择模型并授权发送会话片段后，可在这里查看摘要。" : "要从会话中提取线索，先选择模型并授权生成摘要。"
        }
        if !summaries && !organizer.l3Enabled { return "开启线索后可查看会话中的项目、目标和变化。" }
        return organizer.statusText
    }

    var body: some View {
        if organizer.loaded || organizer.issue != nil {
            HStack(spacing: POS.posSpace12) {
                Text(label).foregroundStyle(Color.hint).lineLimit(1).help(label)
                Spacer(minLength: 0)
                Button("会话整理设置", action: open).foregroundStyle(Color.iris).buttonStyle(.plain)
            }.font(.posControl).padding(.horizontal, POS.posSpace8)
        }
    }
}
