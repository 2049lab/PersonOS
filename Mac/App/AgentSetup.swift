import SwiftUI

struct AgentSetupView: View {
  @ObservedObject var m: PersonModel
  @ObservedObject var sync: AgentSync
  @ObservedObject private var hub = HubStore.shared
  @State private var story: WelcomeStory
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var stage: AgentSetupStage { story.separateInstall ? .welcome : (m.setupStage ?? .welcome) }
  @State private var selection = Set<LocalAgent>()
  @State private var settings: Connector?
  @State private var packageSettings: HubEntry?
  @State private var installPlugins = false
  @State private var saving = false
  @State private var addedSource = false

  init(m: PersonModel, sync: AgentSync, separateInstall: Bool = Library.separateInstall) {
    self.m = m
    self.sync = sync
    _story = State(initialValue: WelcomeStory(separateInstall: separateInstall))
  }

  private var backdropChapter: WelcomeStory.Chapter {
    switch stage {
    case .welcome: story.chapter
    case .select: .agents
    case .result: .ready
    }
  }

  private func connected(_ source: WelcomeSource) -> Bool {
    switch source {
    case .agent(let agent): sync.connected.contains(agent)
    case .package(let item): item.active
    }
  }
  private func detected(_ source: WelcomeSource) -> Bool {
    switch source {
    case .agent(let agent): sync.available(agent)
    case .package(let item): sync.available(packageID: item.package.id)
    }
  }
  private var sources: [WelcomeSource] { WelcomeSource.agents(in: hub.entries) }
  private var connectedCount: Int { sources.filter(connected).count }
  private var agents: [WelcomeSource] {
    let all = sources
    if stage == .result { return all.filter(connected) }
    if busy { return all }
    // Keep detected sources above the fold, including those with a separate grant.
    func found(_ source: WelcomeSource) -> Bool { connected(source) || detected(source) }
    return all.filter(found) + all.filter { !found($0) }
  }
  private var busy: Bool { sync.scanning && stage == .select }
  private var noSources: Bool {
    stage == .select && !busy && connectedCount == 0
      && sync.discoveries.count == LocalAgent.allCases.count && !sources.contains(where: detected)
  }
  private var connecting: Bool { stage == .result && !sync.configuring.isEmpty }
  private var title: String {
    if busy { return String(localized: "正在查找本机的 Agent…") }
    if noSources { return String(localized: "未找到可连接的 Agent") }
    if connecting { return String(localized: "正在连接 Agent…") }
    if stage == .result { return String(localized: "已连接 \(connectedCount.formatted()) 个来源") }
    return String(localized: "连接你的 Agent")
  }
  private var caption: String {
    if sync.paused && !sync.connected.isEmpty { return String(localized: "同步已暂停") }
    if stage == .result {
      let remaining = sync.progress.values.reduce(0) { $0 + $1.pending }
      if remaining > 0 { return String(localized: "\(remaining.formatted()) 份记录待导入") }
      if sync.progress.values.contains(where: { !$0.issue.isEmpty }) { return String(localized: "部分记录未导入") }
      if sync.progress.values.contains(where: { $0.scanning }) { return String(localized: "正在检查更新") }
      return ""
    }
    if noSources { return String(localized: "你可以先写手记，之后在「连接器」中添加来源。") }
    return String(localized: "选择要同步的对话。需要插件的来源会单独请求授权。")
  }

  private var choices: some View {
    let items = agents
    return VStack(spacing: 0) {
      ForEach(items) { source in
        if source != items.first { Rule().padding(.leading, stage == .select && !noSources ? 94 : 68) }
        switch source {
        case .agent(let agent): row(agent)
        case .package(let item): packageRow(item)
        }
      }
    }.padding(.vertical, POS.posSpace4)
  }

  var body: some View {
    ZStack {
      WelcomeBackdrop(chapter: backdropChapter)
      if stage == .welcome {
        WelcomeFilm(story: $story, perform: perform)
          .sheet(item: $settings) { item in
            SetupConnection(item: item, m: m)
              .environment(\.posPrimaryColors, (label: Color(po: 0x943415), fill: Color(po: 0xFFE5D6)))
              .preferredColorScheme(.light)
          }
      } else {
        setup
      }
    }.foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
      .animation(reduce ? nil : .smooth(duration: POS.posDurationChange), value: stage)
  }

  private func perform(_ action: WelcomeStory.Action) {
    guard m.canPresent, m.setupStage != nil, story.allows(action) else { return }
    switch action {
    case .skip: m.finishSetup()
    case .timeline: finish(.timeline)
    case .compose:
      m.finishSetup()
      m.localAccess.personalHost.remoteView = false
      m.compose()
    case .importRecords:
      m.finishSetup()
      m.localAccess.personalHost.remoteView = false
      m.showOriginals(on: m.selected)
      m.showImport = true
    case .sources: finish(.sources)
    case .agents:
      story.playback.settle()
      m.setupStage = .select
    case .personalHost:
      m.finishSetup()
      m.localAccess.personalHost.presenting = true
    case .originals: m.openOriginals()
    case .configure(let item): settings = item
    }
  }

  private var setup: some View {
    VStack(spacing: 0) {
      HStack {
        if stage == .select {
          Button { m.setupStage = .welcome } label: {
            Label(String(localized: "返回"), systemImage: "chevron.left")
          }.disabled(saving)
          Spacer()
          Button {
            selection.removeAll()
            Task { await sync.discover() }
          } label: {
            Label(String(localized: "重新查找"), systemImage: "arrow.clockwise")
          }.disabled(busy || saving)
        } else {
          Mark(size: 24)
          PersonWord()
          Spacer()
        }
      }.font(.posReading).foregroundStyle(Color.hint).frame(height: 30)
      HStack(spacing: 10) {
        if busy || connecting { ProgressView().controlSize(.small) }
        Text(title).font(.system(size: 25, weight: .medium))
      }.padding(.top, 9)
      Text(caption).font(.posReading).foregroundStyle(Color.hint).frame(height: 32)
      Spacer(minLength: 6)
      ScrollView(.vertical) { choices }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: min(354, CGFloat(agents.count) * 59 + 8))
        .posPaper().frame(width: 570)
      if !sync.issue.isEmpty {
        Text(sync.issue).font(.posMeta).foregroundStyle(POS.posTextDanger)
          .lineLimit(2).help(sync.issue).padding(.top, 8)
      }
      Spacer(minLength: 6)
      actions.frame(width: 570)
    }
    .padding(.horizontal, 38).padding(.vertical, 28)
    .overlay {
      if stage == .result && addedSource && !connecting && sync.issue.isEmpty && connectedCount > 0 {
        SetupShot(duration: PaperBurst.duration) { PaperBurst(time: $0) }.allowsHitTesting(false)
      }
    }
    .onChange(of: selection) { _, _ in installPlugins = false }
    .sheet(item: $packageSettings) { item in
      WelcomeHubSettings(id: item.id).preferredColorScheme(.light)
    }
    .task(id: stage) {
      if stage == .select {
        hub.start()
        await sync.discover()
      }
    }
  }

  private var offersPlugins: Bool {
    selection.contains { AgentPlugin.supports($0) && !sync.connected.contains($0) }
  }
  private var connectTitle: String {
    if selection.isEmpty { return connectedCount == 0 ? String(localized: "连接") : String(localized: "完成") }
    return offersPlugins && installPlugins ? String(localized: "安装插件并同步") : String(localized: "连接并同步")
  }
  private func finish(_ target: SectionID) {
    m.finishSetup()
    m.route(target)
    m.reload()
  }
  @ViewBuilder private var actions: some View {
    HStack(spacing: 8) {
      if stage == .result {
        Button(String(localized: "回到介绍")) { m.setupStage = .welcome }.font(.posBody).foregroundStyle(Color.iris)
        Button(String(localized: "管理来源")) {
          selection = []
          m.setupStage = .select
        }.font(.posBody).foregroundStyle(Color.muted)
        Spacer()
        Button(String(localized: "查看时间线")) { finish(.timeline) }.buttonStyle(SetupButtonStyle(kind: .primary))
      } else if noSources {
        WelcomeRecordActions(perform: perform).buttonStyle(SetupButtonStyle(kind: .secondary))
        Spacer()
        Button(String(localized: "进入时间线")) { finish(.timeline) }.buttonStyle(SetupButtonStyle(kind: .primary))
          .keyboardShortcut(.defaultAction)
      } else {
        if offersPlugins {
          Toggle(String(localized: "同时安装插件"), isOn: $installPlugins)
            .toggleStyle(.checkbox).font(.posReading).disabled(saving)
            .help(String(localized: "仅为选中的 Codex 或 Claude Code 安装插件。读取资料仍需单独确认。"))
        }
        Spacer()
        Button(String(localized: "跳过")) { finish(.timeline) }.buttonStyle(SetupButtonStyle(kind: .secondary)).disabled(saving)
        Button(connectTitle) {
          saving = true
          Task {
            let toConnect = selection.subtracting(sync.connected)
            if !toConnect.isEmpty { await sync.connect(toConnect, installPlugins: installPlugins) }
            installPlugins = false
            saving = false
            guard m.canPresent, m.setupStage == .select else { return }
            selection.subtract(sync.connected)
            if connectedCount > 0 && (toConnect.isEmpty || sync.issue.isEmpty) {
              addedSource = !toConnect.isDisjoint(with: sync.connected)
              m.setupStage = .result
            }
          }
        }.buttonStyle(SetupButtonStyle(kind: .primary))
          .disabled(saving || busy || (selection.isEmpty ? connectedCount == 0 : sync.paused))
      }
    }
  }

  private func packageRow(_ item: HubEntry) -> some View {
    let found = sync.available(packageID: item.package.id)
    let status = item.active ? String(localized: "已连接")
      : !found ? String(localized: "未发现")
      : item.supportsAgentHook ? String(localized: "已找到本机配置") : String(localized: "已找到会话文件")
    return Button { packageSettings = item } label: {
      HStack(spacing: 14) {
        item.marketIcon(size: 38).opacity(item.active || found ? 1 : 0.6)
          .padding(.leading, stage == .select && !item.active && !noSources ? 30 : 0)
        VStack(alignment: .leading, spacing: 5) {
          Text(item.displayName).font(.posReading)
          Text(busy ? String(localized: "正在查找") : status).font(.posMeta).foregroundStyle(Color.muted)
        }
        Spacer(minLength: 0)
        Text(item.active ? String(localized: "管理") : String(localized: "连接设置"))
          .font(.posMeta).foregroundStyle(Color.iris)
      }
      .padding(.horizontal, 16).frame(height: 58).contentShape(Rectangle())
    }
    .disabled(busy || saving || hub.busy)
    .padding(.horizontal, POS.posSpace4)
  }

  private func row(_ agent: LocalAgent) -> some View {
    let active = sync.connected.contains(agent)
    let available = sync.available(agent)
    let enabled =
      !saving && !sync.paused && available && !active && !busy && !sync.configuring.contains(agent)
    let selected = selection.contains(agent)
    return HStack(spacing: 12) {
      let contents = HStack(spacing: 14) {
        if stage == .select && !active && !noSources {
          Image(systemName: selected ? "checkmark.square.fill" : "square")
            .font(.system(size: 16)).foregroundStyle(selected ? Color.iris : Color.muted)
            .opacity(available ? 1 : 0).accessibilityHidden(true)
        }
        Connector.agent(agent).icon(size: 38).opacity(active || available ? 1 : 0.6)
        VStack(alignment: .leading, spacing: 5) {
          Text(agent.name).font(.posReading)
          Text(sync.detail(agent)).font(.posMeta).foregroundStyle(Color.muted).lineLimit(2)
        }
        Spacer(minLength: 0)
      }.contentShape(Rectangle())
      if active {
        contents.accessibilityElement(children: .combine).accessibilityValue(String(localized: "已连接"))
      } else if !available {
        contents.accessibilityElement(children: .combine)
      } else {
        Button {
          if selected { selection.remove(agent) } else { selection.insert(agent) }
        } label: {
          contents
        }
        .disabled(!enabled).accessibilityValue(selected ? String(localized: "已选") : String(localized: "未选"))
      }
      if active {
        if let state = sync.progress[agent], !state.issue.isEmpty {
          Button(String(localized: "重试导入")) { sync.enqueue(agent) }.font(.posMeta).foregroundStyle(Color.iris)
        }
        let plugin = sync.plugins[agent]
        if let plugin, let action = plugin.installLabel {
          Button(action) { sync.configure(agent, action: plugin.checkOnly ? .status : .install) }
            .font(.posMeta).foregroundStyle(Color.iris).disabled(sync.paused)
        }
        Text(plugin?.label ?? String(localized: "目录同步")).font(.posMeta).foregroundStyle(
          plugin == .missing ? Color.muted : plugin?.installLabel != nil ? POS.posTextWarning : POS.posTextSuccess)
        if stage == .select {
          Button(String(localized: "断开")) { Task { await sync.disconnect(agent) } }.font(.posMeta).disabled(
            sync.configuring.contains(agent))
        }
      } else if sync.plugins[agent] == .removalFailed {
        Button(String(localized: "重试卸载")) { sync.configure(agent, action: .remove) }.font(.posMeta)
      } else if sync.configuring.contains(agent) || sync.discoveries[agent] == nil {
        ProgressView().controlSize(.small)
      }
    }.padding(.horizontal, 16).frame(height: 58)
      .background(selected ? Color.lavender : .clear, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
      .padding(.horizontal, POS.posSpace4)
  }
}

/// Present the real connector in place, retaining the selected source and chapter.
/// Only browser setup needs a channel toggle. Agent setup uses its own selection step.
private struct SetupConnection: View {
  let item: Connector
  let m: PersonModel
  @State private var permissions = [String: Bool]()
  @State private var issue = ""
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Group {
      if item == .folder {
        FolderConnectorView(connector: m.folders)
      } else if item == .browser && permissions.isEmpty {
        VStack(spacing: 16) {
          if issue.isEmpty { ProgressView() }
          Button(String(localized: "返回介绍")) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(32).frame(width: 420)
      } else {
        ConnectorDetail(item: item, m: m, sync: m.agents, permissions: $permissions, allow: allow)
      }
    }
    .task {
      guard item == .browser else { return }
      do { permissions = try await m.local.sourcePermissions() }
      catch { issue = error.localizedDescription }
    }
    .alert(String(localized: "无法更新浏览器连接"), isPresented: Binding(
      get: { !issue.isEmpty }, set: { if !$0 { issue = "" } }
    )) {
      Button(String(localized: "好")) { if permissions.isEmpty { dismiss() } }
    } message: { Text(issue) }
  }

  private func allow(_ channel: String, _ enabled: Bool) {
    guard channel == "browser" else { return }
    Task {
      do {
        try await m.local.access(channel, enable: enabled)
        permissions[channel] = enabled
        m.reload()
      } catch { issue = error.localizedDescription }
    }
  }
}
