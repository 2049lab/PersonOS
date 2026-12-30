import SwiftUI

/// Only the unlocked desktop owns this schedule. Existing standalone installs
/// retain their own lifecycle and are never implicitly adopted by the app.
@MainActor final class SessionOrganizer: ObservableObject {
    private weak var owner: PersonModel?
    @Published private var policy: SessionPolicy?
    @Published private(set) var running = false
    @Published private(set) var statusText = "正在检查本机会话"
    @Published private(set) var issue: String?
    @Published private(set) var l1Count: Int?
    @Published private(set) var l2Count: Int?
    @Published private(set) var pendingCount: Int?
    @Published private(set) var blockedCount: Int?
    @Published private(set) var projectStatus: String?
    @Published private(set) var progress: SessionProgress?
    @Published private var savingPause = false
    var loaded: Bool { policy != nil }
    var modelID: String { policy?.modelID ?? "" }
    var boundRoute: String { policy?.route ?? "" }
    var l2Enabled: Bool { policy?.l2 == true }
    var historyEnabled: Bool { policy?.history == true }
    var l3Enabled: Bool { policy?.l3 == true }
    var legacy: Bool { policy?.legacy == true }
    var paused: Bool { policy?.paused == true && !legacy }
    var pausing: Bool { paused && running }
    var canPause: Bool {
        active && owner?.canPresent == true && loaded && !legacy && !changing && !savingPause && !pausing
    }
    var showProgress: Bool {
        guard active, owner?.canPresent == true else { return false }
        return running || paused || issue != nil || (pendingCount ?? 0) > 0 ||
            (progress.map { ["running", "failed", "interrupted", "paused"].contains($0.state) || $0.pending > 0 } ?? false)
    }
    var progressTitle: String {
        if pausing { return "正在暂停，等待本轮收尾" }
        if paused { return "会话整理已暂停" }
        if let progress {
            if progress.state == "running" { return progress.stageTitle }
            if progress.state == "interrupted" { return "上次整理中断" }
            if legacy && progress.state == "failed" { return "独立任务未完成" }
            if legacy && progress.state == "paused" { return "独立任务已暂停" }
        }
        return statusText
    }

    private var active = false
    private var changing = false
    private var dirty = false
    private var generation = UUID()
    private var work: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private var wakeAt: ContinuousClock.Instant?
    private var timeout: Task<Void, Never>?
    private var observing: Task<Void, Never>?

    init(owner: PersonModel) { self.owner = owner }

    func resume() {
        guard owner?.canPresent == true else { return }
        active = true
        changing = false
        if work == nil { schedule(after: 1) }
    }

    func suspend() {
        active = false
        pauseForChange()
        policy = nil
        issue = nil
        statusText = "正在检查本机会话"
        resetCounts()
    }

    private func resetCounts() {
        l1Count = nil
        l2Count = nil
        pendingCount = nil
        blockedCount = nil
        projectStatus = nil
    }

    func pauseForChange() {
        changing = true
        generation = UUID()
        scheduled?.cancel()
        scheduled = nil
        wakeAt = nil
        timeout?.cancel()
        timeout = nil
        observing?.cancel()
        observing = nil
        progress = nil
        savingPause = false
        work?.cancel()
        work = nil
        running = false
        dirty = false
    }

    func sourcesChanged() {
        guard active, !changing, !legacy, !paused else { return }
        if running { dirty = true }
        else { schedule(after: 3) }
    }

    func retry() {
        guard active, !running else { return }
        changing = false
        schedule(after: 0)
    }

    /// Do not cancel the child or rotate its lease on a user pause. The worker
    /// checks the durable switch before dispatch and drains requests in flight.
    func setPaused(_ value: Bool) async {
        guard canPause, paused != value else { return }
        let token = generation
        savingPause = true
        defer { if token == generation { savingPause = false } }
        do {
            let current = try await LocalStore.shared.setSessionPaused(value)
            guard active, token == generation else { return }
            policy = current
            issue = nil
            owner?.timeStories.retrySourceActivity()
            if value {
                scheduled?.cancel()
                scheduled = nil
                wakeAt = nil
                dirty = false
            } else {
                observing?.cancel()
                observing = nil
                progress = nil
                statusText = "正在接续上次进度"
                schedule(after: 0)
            }
        } catch {
            guard token == generation else { return }
            issue = "无法保存暂停状态，请重试。"
        }
    }

    func catalogChanged() {
        guard active, !changing, !legacy, l2Enabled else { return }
        pauseForChange()
        retry()
    }

    func configure(model: PAModel?, history: Bool, l3: Bool) async {
        if let model, owner?.analysisSettings.sessionModels.first(where: { $0.id == model.id })?.sessionRoute != model.sessionRoute {
            issue = "收件方已变化，请重新选择模型。"
            return
        }
        await save(model: model, history: history, l3: l3, stopCluesOnly: false)
    }

    func disableClues() async {
        await save(model: nil, history: false, l3: false, stopCluesOnly: true)
    }

    private func save(model: PAModel?, history: Bool, l3: Bool, stopCluesOnly: Bool) async {
        guard active, !changing, owner?.canPresent == true, !legacy else { return }
        pauseForChange()
        let token = generation
        do {
            let updated = try await LocalStore.shared.saveSessionPolicy(for: model, history: history,
                                                                        l3: l3, stopCluesOnly: stopCluesOnly)
            guard token == generation, active else { return }
            policy = updated
            issue = nil
            resetCounts()
            owner?.sessionReadingStore.clear()
            owner?.revision += 1
            retry()
        } catch {
            guard token == generation else { return }
            changing = false
            issue = (error as? LocalFailure)?.message ?? "无法保存会话授权，请重试。"
            statusText = "设置未保存"
        }
    }

    private func schedule(after seconds: Int) {
        guard active, !changing, work == nil else { return }
        // A long import can post changes faster than the debounce interval.
        // Bring the next pass forward without postponing an earlier wake-up.
        let due = ContinuousClock.now.advanced(by: .seconds(seconds))
        if let wakeAt, wakeAt <= due { return }
        scheduled?.cancel()
        wakeAt = due
        scheduled = Task { [weak self] in
            do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled, wakeAt == due else { return }
            wakeAt = nil
            scheduled = nil
            guard active, !changing, owner?.canPresent == true else { return }
            start()
        }
    }

    private func start() {
        guard work == nil else { return }
        let token = generation
        dirty = false
        running = true
        issue = nil
        work = Task { [weak self] in
            guard let self else { return }
            defer {
                if token == generation {
                    running = false
                    timeout?.cancel()
                    timeout = nil
                    work = nil
                    if !legacy && !paused { schedule(after: dirty ? 5 : 120) }
                }
            }
            do {
                let current = try await LocalStore.shared.sessionPolicy()
                guard token == generation, owner?.canPresent == true else { return }
                policy = current
                if current.legacy || current.paused {
                    statusText = current.legacy ? "已由独立任务托管" : "会话整理已暂停"
                    observeStoredProgress(current)
                    return
                }
                progress = nil
                var selected: PAModel?
                if current.canSend, let settings = owner?.analysisSettings {
                    selected = await settings.sessionModel(id: current.modelID)
                }
                guard token == generation, owner?.canPresent == true, !paused else { return }
                let request = try SessionWorker.Request(policy: current, selected: selected)
                statusText = request.action == "index" ? "正在本机统计" : "正在整理已授权的会话"
                let result = try await SessionWorker.run(request) { [weak self] snapshot in
                    guard let self, active, token == generation, owner?.canPresent == true, current.agents else { return }
                    record(snapshot)
                }
                guard token == generation, owner?.canPresent == true, !Task.isCancelled else { return }
                if result.paused == true && !paused {
                    let latest = try await LocalStore.shared.sessionPolicy()
                    guard token == generation, owner?.canPresent == true else { return }
                    policy = latest
                }
                show(result, for: current, sent: request.action == "run")
            } catch {
                guard token == generation, !Task.isCancelled else { return }
                progress = nil
                statusText = "本轮整理未完成"
                issue = (error as? LocalFailure)?.message ?? "请检查本机组件后重试。"
            }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1200)) } catch { return }
            guard let self, generation == token, running else { return }
            work?.cancel()
            progress = nil
            statusText = "本轮整理超时"
            issue = "处理时间过长，稍后会自动接续。"
        }
    }

    private func record(_ snapshot: SessionProgress?) {
        if progress != snapshot { progress = snapshot }
        // Until the inventory check finishes, the worker hasn't counted the
        // sessions yet. Keep the previous pass's totals during that window.
        guard let snapshot, snapshot.stage != "inventory" || snapshot.state != "running" else { return }
        if let count = snapshot.l1Sessions, count != l1Count { l1Count = count }
        if let count = snapshot.l2Sessions, count != l2Count { l2Count = count }
    }

    /// A standalone installation may predate progress snapshots. Its counts
    /// remain readable, but this observer never starts or controls that worker.
    private func observeStoredProgress(_ current: SessionPolicy) {
        observing?.cancel()
        guard current.agents else {
            progress = nil
            resetCounts()
            statusText = "本地 AI 会话访问已暂停"
            return
        }
        let token = generation
        observing = Task { [weak self] in
            var refreshCounts = ContinuousClock.now
            while !Task.isCancelled {
                let refresh = ContinuousClock.now >= refreshCounts
                let (snapshot, counts) = await Task.detached(priority: .utility) {
                    let snapshot = SessionProgress.read()
                    let needsCounts = snapshot?.l1Sessions == nil || snapshot?.l2Sessions == nil
                    let counts = refresh && needsCounts ? Result { try SessionWorker.storedCounts(legacy: current.legacy) } : nil
                    return (snapshot, counts)
                }.value
                guard let self, !Task.isCancelled, token == generation, active,
                      owner?.canPresent == true, legacy || paused else { return }
                record(snapshot)
                if let counts {
                    refreshCounts = .now.advanced(by: .seconds(30))
                    switch counts {
                    case .success(let values):
                        l1Count = snapshot?.l1Sessions ?? values?.total
                        l2Count = snapshot?.l2Sessions ?? values?.summaries
                        pendingCount = legacy ? values?.pending : nil
                        blockedCount = legacy ? values?.blocked : nil
                        issue = nil
                    case .failure:
                        if legacy {
                            issue = snapshot == nil
                                ? "暂时读不到独立任务的进度。任务更新后会自动检查。"
                                : "已显示独立任务的进度，暂时无法读取会话总数。"
                        } else {
                            issue = "暂时无法读取会话整理进度。"
                        }
                    }
                } else if snapshot?.l1Sessions != nil, snapshot?.l2Sessions != nil {
                    if pendingCount != nil { pendingCount = nil }
                    if blockedCount != nil { blockedCount = nil }
                    if issue != nil { issue = nil }
                }
                guard legacy else { return }
                do { try await Task.sleep(for: .seconds(snapshot?.state == "running" ? 2 : 5)) }
                catch { return }
            }
        }
    }

    private func show(_ result: SessionWorker.Reply, for current: SessionPolicy, sent: Bool) {
        if !current.agents || result.state == "waiting" {
            resetCounts()
            if current.agents { l1Count = 0 }
        }
        else if let total = result.l1_sessions {
            l1Count = total
            l2Count = result.l2_sessions
            pendingCount = current.l2 ? result.pending : nil
            blockedCount = current.l2 ? result.blocked : nil
            projectStatus = nil
            if current.l3, let paths = result.paths, !paths.isEmpty {
                let stages = [("done", "已分析"), ("screened", "本机筛除"), ("pending", "待分析"), ("invalid", "未通过校验")]
                let counts = stages.compactMap { key, label -> String? in
                    guard let count = paths[key], count > 0 else { return nil }
                    return "\(label) \(count.formatted()) 份"
                }
                if !counts.isEmpty { projectStatus = "项目与目标 · " + counts.joined(separator: "  ·  ") }
            }
        }
        if !current.agents { statusText = "本地 AI 会话访问已暂停" }
        else if current.l2 && !current.chat { statusText = "外部资料分析已暂停" }
        else if current.canSend && !sent {
            statusText = "仅在本机统计"
            issue = "已绑定的模型、地址或凭据不可用，请检查分析模型。"
        } else if let code = result.issue {
            statusText = "本轮整理未完成"
            issue = Self.explain(code)
        } else if result.state == "busy" { statusText = "已有整理任务，稍后自动检查" }
        else if result.state == "refreshing" { statusText = "正在核对会话变化" }
        else if result.state == "failed" || result.state == "paused" {
            statusText = "本轮整理未完成"
            issue = "请检查模型与访问权限。"
        } else if result.state == "waiting" || l1Count == 0 { statusText = "等待接入会话原件" }
        else if result.empty == l1Count && l1Count != nil { statusText = "已收录会话，暂无可供阅读的发言" }
        else if !sent { statusText = "已在本机统计" }
        else if (pendingCount ?? 0) > 0 || (current.l3 && (result.paths?["pending"] ?? 0) > 0) {
            statusText = "本轮结束，稍后自动接续"
        }
        else if (blockedCount ?? 0) > 0 || (progress?.blocked ?? 0) > 0 {
            statusText = "部分结果未通过校验"
        }
        else if l2Count == 0 { statusText = "等待符合授权范围的会话" }
        else { statusText = "已完成本轮整理" }
    }

    private static func explain(_ code: String) -> String {
        switch code {
        case "401", "403", "missing_model": "请检查模型 ID、密钥和调用权限。"
        case "429": "模型服务已限流，稍后自动重试。"
        case "codex_login": "请在本机 Codex 使用 ChatGPT 账户登录后重试。"
        case "codex_unavailable", "codex_unsupported": "请检查本机 ChatGPT 中的 Codex 是否可用。"
        case "invalid_response", "model_mismatch": "模型返回的格式或型号与绑定不符。"
        case "route_changed", "invalid_request": "请核对会话整理模型和服务地址。"
        case "busy": "资料库正忙，稍后自动重试。"
        case "revoked": "授权范围已变化，请重新检查。"
        case "legacy": "已有独立的会话整理任务。"
        case "transport", "provider": "暂时无法连接模型服务，请检查网络与服务状态。"
        default: "本轮未完成，请检查配置后重试。"
        }
    }
}
