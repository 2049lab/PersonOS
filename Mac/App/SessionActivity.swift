import SwiftUI

/// The main window and its popover observe the same controller as Settings.
/// Dismiss the popover with the workspace when the Mac locks.
struct SessionActivityIndicator: View {
    let owner: PersonModel
    @ObservedObject var organizer: SessionOrganizer
    @State private var expanded = false

    private var visible: Bool { owner.canPresent && owner.setupStage == nil && organizer.showProgress }
    private var phase: SessionActivity.Phase {
        if organizer.pausing { return .pausing }
        if organizer.paused || (organizer.legacy && organizer.progress?.state == "paused") { return .paused }
        if organizer.issue != nil || organizer.progress?.state == "interrupted" ||
            organizer.progress?.state == "failed" { return .interrupted }
        return organizer.running || organizer.progress?.state == "running" ? .active : .waiting
    }
    private var activity: SessionActivity {
        SessionActivity(title: organizer.progressTitle, progress: organizer.progress, phase: phase,
                        canPause: organizer.canPause, legacy: organizer.legacy, hasResults: (organizer.l2Count ?? 0) > 0)
    }

    var body: some View {
        if visible {
            SessionActivityButton(activity: activity, expanded: expanded) { expanded.toggle() }
                .popover(isPresented: $expanded, arrowEdge: .bottom) {
                    if visible { SessionActivityPanel(activity: activity, perform: perform) }
                }
                .onDisappear { expanded = false }
        }
    }

    private func perform(_ action: SessionActivity.Action) {
        guard visible else { return }
        switch action {
        case .pause(let paused):
            Task { @MainActor in
                guard visible, activity.pauseTarget == paused else { return }
                await organizer.setPaused(paused)
            }
        case .settings:
            expanded = false
            owner.settingsKey = ControlCenterView.sessionIndexKey
            owner.route(.settings)
        case .results(let tab):
            expanded = false
            owner.localAccess.studio.remoteView = false
            owner.showCurrentMemory()
            owner.memoryTab = tab
            owner.route(.memory)
        }
    }
}

/// Counts describe a single stage. Do not combine summaries and project
/// evidence into an overall percentage or display raw worker output here.
struct SessionActivity {
    enum Phase { case active, pausing, paused, interrupted, waiting }
    enum Action: Equatable { case pause(Bool), settings, results(MemoryTab) }

    var title: String
    var progress: SessionProgress?
    var phase: Phase
    var canPause, legacy, hasResults: Bool

    var pauseTarget: Bool? { !legacy && canPause && phase != .pausing ? phase != .paused : nil }
    var count: String? {
        guard let p = progress, p.fraction != nil else { return nil }
        return "\(p.completed.formatted()) / \(p.total.formatted())"
    }
    var stageCaption: String {
        guard let p = progress, p.fraction != nil else { return title }
        if phase == .pausing { return p.stageTitle + " · 正在暂停" }
        if phase == .paused { return p.stageTitle + " · 已暂停" }
        return title
    }
    var resultTab: MemoryTab {
        switch progress?.stage {
        case "changes": .changes
        case "paths", "structure", "assignments": .manual(.project)
        default: .summaries
        }
    }
    var explanation: String? {
        if legacy { return "本机的独立任务正在管理会话整理。" }
        switch phase {
        case .pausing:
            if let p = progress, p.inFlight > 0 {
                return "已停止发送新请求，正在等待 \(p.inFlight.formatted()) 个请求完成。"
            }
            return "正在保存进度，稍后暂停。"
        case .paused: return "进度已保存，继续后接着处理剩余内容。"
        case .interrupted: return "在会话整理设置中查看原因和重试方式。"
        case .active, .waiting: return nil
        }
    }
    var accessibilityValue: String {
        var parts = [stageCaption]
        if let p = progress {
            if p.fraction != nil { parts.append("\(p.unitTitle)已完成 \(p.completed) 项，共 \(p.total) 项") }
            if p.pending > 0 { parts.append("待处理 \(p.pending) 项") }
            if p.inFlight > 0 { parts.append("\(p.inFlight) 个请求正在处理") }
        }
        return parts.joined(separator: "，")
    }
}

struct SessionActivityButton: View {
    let activity: SessionActivity
    let expanded: Bool
    let toggle: () -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Button(action: toggle) {
            label.background(Color.ink.opacity(hover || expanded ? 0.05 : 0),
                             in: RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(activity.accessibilityValue)
        .accessibilityLabel("本机会话整理")
        .accessibilityValue(activity.accessibilityValue)
        .accessibilityHint("打开会话整理进度和操作")
        .privacySensitive()
        .frame(maxWidth: 238, alignment: .trailing).frame(height: POS.posSizeTitlebar)
    }

    private var label: some View {
        HStack(spacing: 6) {
            Group {
                switch activity.phase {
                case .paused: Image(systemName: "pause.circle")
                case .pausing: Image(systemName: "hourglass")
                case .interrupted: Image(systemName: "exclamationmark.circle")
                case .waiting: Image(systemName: "clock")
                case .active:
                    if let fraction = activity.progress?.fraction {
                        ZStack {
                            Circle().stroke(Color.line, lineWidth: 2)
                            Circle().trim(from: 0, to: fraction).stroke(Color.iris, style: .init(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }.padding(1)
                    } else if reduce {
                        Image(systemName: "clock")
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
            }.font(.system(size: POS.posSizeIcon)).frame(width: 14, height: 14)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(activity.title)
                    if let count = activity.count { Text(count).font(.posTime).foregroundStyle(Color.muted) }
                }.fixedSize()
                if activity.phase == .active, let fraction = activity.progress?.fraction {
                    let percent = Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down)).font(.posTime)
                    HStack(spacing: 6) { Text(activity.progress?.stageTitle ?? activity.title); percent }.fixedSize()
                    percent
                } else {
                    Text(activity.title).lineLimit(1)
                }
            }
        }
        .font(.posMeta).foregroundStyle(Color.hint)
        .padding(.horizontal, POS.posSpace8).frame(height: POS.posSizeBadge)
        .contentShape(Rectangle())
    }
}

struct SessionActivityPanel: View {
    let activity: SessionActivity
    let perform: (SessionActivity.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack {
                Text("本机会话整理").font(.posTitle)
                Spacer()
                if !activity.legacy {
                    Button(activity.phase == .paused ? "继续" : activity.phase == .pausing ? "正在暂停" : "暂停",
                           systemImage: activity.phase == .paused ? "play.fill" : "pause.fill") {
                        if let target = activity.pauseTarget { perform(.pause(target)) }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(activity.pauseTarget == nil)
                }
            }
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                if let count = activity.count, let p = activity.progress {
                    let text = Text("\(p.unitTitle) \(count)").font(.posTime).foregroundStyle(Color.hint)
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(activity.stageCaption).font(.posBody).fixedSize()
                            Spacer(minLength: POS.posSpace8)
                            text.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: POS.posSpace4) {
                            Text(activity.stageCaption).font(.posBody)
                            text
                        }
                    }
                } else {
                    Text(activity.stageCaption).font(.posBody)
                }
                if let p = activity.progress {
                    if let fraction = p.fraction {
                        ProgressView(value: fraction).tint(activity.phase == .active ? Color.iris : Color.muted)
                            .accessibilityLabel(p.stageTitle)
                    }
                    HStack(spacing: POS.posSpace12) {
                        Text("待处理 \(p.pending.formatted())")
                        Text("请求中 \(p.inFlight.formatted())")
                        Spacer(minLength: 0)
                        Text("已用 \(Duration.seconds(p.elapsed).formatted(.time(pattern: .minuteSecond)))")
                    }.font(.posTime).foregroundStyle(Color.hint)
                }
                if let note = activity.explanation {
                    Text(note).font(.posMeta).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            HStack {
                Button("整理过程") { perform(.results(.flow)) }
                Spacer()
                Button("设置") { perform(.settings) }
                if activity.hasResults {
                    Button("查看结果") { perform(.results(activity.resultTab)) }
                }
            }.buttonStyle(.link).font(.posControl)
        }
        .padding(POS.posSpace16).frame(width: 304).foregroundStyle(Color.ink)
        .privacySensitive()
    }
}
