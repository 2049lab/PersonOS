import SwiftUI

struct AgentSetupView: View {
  @ObservedObject var m: PersonModel
  @ObservedObject var sync: AgentSync
  let stage: AgentSetupStage
  @State private var selection = Set<LocalAgent>()
  @State private var saving = false

  private var agents: [LocalAgent] {
    LocalAgent.allCases.filter { stage != .result || sync.connected.contains($0) }
  }
  private var busy: Bool { sync.scanning && stage == .select }
  private var noSources: Bool {
    stage == .select && !busy && sync.connected.isEmpty
      && sync.discoveries.count == LocalAgent.allCases.count && !agents.contains { sync.available($0) }
  }
  private var connecting: Bool { stage == .result && !sync.configuring.isEmpty }
  private var title: String {
    if stage == .welcome { return "把你的记录留在这台 Mac" }
    if busy { return "正在查找本机的 Agent…" }
    if noSources { return "未找到可连接的 Agent" }
    if connecting { return "正在连接 Agent…" }
    if stage == .result { return "已连接 \(sync.connected.count) 个来源" }
    return "连接你的 Agent"
  }
  private var caption: String {
    if stage == .welcome { return "可以直接写手记，也可以连接本机 Agent，导入对话。" }
    if busy { return "\(sync.discoveries.count) / \(LocalAgent.allCases.count)" }
    if sync.paused { return "同步已暂停" }
    if stage == .result {
      let remaining = sync.progress.values.reduce(0) { $0 + $1.pending }
      if remaining > 0 { return "\(remaining.formatted()) 份记录待导入" }
      if sync.progress.values.contains(where: { !$0.issue.isEmpty }) { return "部分记录未导入" }
      if sync.progress.values.contains(where: { $0.scanning }) { return "正在检查更新" }
      return ""
    }
    if noSources { return "你可以先写手记，之后在「连接器」中添加来源。" }
    return "历史和新增对话会同步到这台 Mac。插件读取资料需另行授权。"
  }

  private func choices(compact: Bool) -> some View {
    VStack(spacing: 0) {
      ForEach(agents) { agent in
        if agent != agents.first { Rule().padding(.leading, stage == .select && !noSources ? 94 : 68) }
        row(agent, compact: compact)
      }
    }.padding(.vertical, POS.posSpace4)
  }

  var body: some View {
    GeometryReader { geo in
      let small = geo.size.height < 715
      VStack(spacing: 0) {
        HStack(spacing: 7) {
          Mark(size: 24)
          PersonWord()
          Spacer()
          if stage == .select {
            Button {
              selection.removeAll()
              Task { await sync.discover() }
            } label: {
              Label("重新查找", systemImage: "arrow.clockwise")
            }.font(.posBody).foregroundStyle(Color.muted).disabled(busy || saving)
          }
        }.padding(.horizontal, 26).padding(.top, 36)
        Spacer(minLength: 10)
        VStack(spacing: 0) {
          ZStack {
            Circle().fill(POS.posSurfaceWash)
            if busy || connecting {
              ProgressView().controlSize(.small)
            } else {
              Image(
                systemName: stage == .welcome
                  ? "internaldrive" : stage == .result ? "checkmark.circle" : "brain"
              )
              .font(.system(size: 22, weight: .regular))
              .foregroundStyle(stage == .result ? POS.posTextSuccess : .iris)
            }
          }.frame(width: small ? 48 : 62, height: small ? 48 : 62)
          Text(title).font(.posPage).padding(.top, small ? 14 : 23)
          if !caption.isEmpty {
            Text(caption).font(.posBody).foregroundStyle(Color.muted).padding(.top, 9)
          }
          if stage == .welcome {
            welcome.padding(.top, 30)
          } else {
            choices(compact: small).posPaper()
              .padding(.top, small ? 20 : 30)
          }
          if !sync.issue.isEmpty {
            Text(sync.issue).font(.posMeta).foregroundStyle(POS.posTextDanger).padding(.top, 8)
          }
          actions.padding(.top, small ? 18 : 28)
        }.frame(width: 520)
        Spacer(minLength: 24)
        Color.clear.frame(height: small ? 18 : 44)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.background { POSBackdrop() }
      .task(id: stage) {
        if stage == .select { await sync.discover() }
      }
  }

  private var welcome: some View {
    HStack(spacing: 14) {
      Image(systemName: "laptopcomputer").font(.posSection)
      Text("本机原件库").font(.posControl)
      Spacer()
      Button("在访达中查看") { m.openOriginals() }
        .font(.posBody).foregroundStyle(Color.iris)
    }.padding(POS.posSpace20).posPaper()
  }
  private var connectTitle: String {
    if selection.isEmpty { return sync.connected.isEmpty ? "连接" : "完成" }
    return selection.contains(where: \.hasPlugin) ? "安装插件并同步" : "连接并同步"
  }
  private func finish(_ target: SectionID) {
    if ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil {
      UserDefaults.standard.set(true, forKey: AgentSetupStage.preference)
    }
    m.route(target)
    m.reload()
  }
  @ViewBuilder private var actions: some View {
    HStack(spacing: 8) {
      if stage == .result {
        Button("管理来源") {
          selection = []
          m.setupStage = .select
        }.font(.posBody).foregroundStyle(Color.muted)
        Spacer()
        Button("提问") { finish(.timeline); m.openActions() }.buttonStyle(POSChoice())
        Button("查看时间线") { finish(.timeline) }.buttonStyle(POSChoice(primary: true))
      } else if stage == .welcome || noSources {
        Spacer()
        if stage == .welcome {
          Button("连接个人主机") { m.localAccess.studio.presenting = true }.buttonStyle(POSChoice())
          Button("查找本机 Agent") { m.setupStage = .select }.buttonStyle(POSChoice())
        }
        Button("进入时间线") { finish(.timeline) }.buttonStyle(POSChoice(primary: true))
          .keyboardShortcut(.defaultAction)
      } else {
        Spacer()
        Button("跳过") { finish(.timeline) }.buttonStyle(POSChoice()).disabled(saving)
        Button(connectTitle) {
          saving = true
          Task {
            await sync.connect(selection)
            saving = false
            guard m.setupStage == .select else { return }
            selection.subtract(sync.connected)
            if !sync.connected.isEmpty && sync.issue.isEmpty {
              m.setupStage = .result
            }
          }
        }.buttonStyle(POSChoice(primary: true))
          .disabled(saving || busy || (selection.isEmpty && sync.connected.isEmpty) || sync.paused)
      }
    }
  }

  private func row(_ agent: LocalAgent, compact: Bool) -> some View {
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
        contents.accessibilityElement(children: .combine).accessibilityValue("已连接")
      } else if !available {
        contents.accessibilityElement(children: .combine)
      } else {
        Button {
          if selected { selection.remove(agent) } else { selection.insert(agent) }
        } label: {
          contents
        }
        .disabled(!enabled).accessibilityValue(selected ? "已选" : "未选")
      }
      if active {
        if let state = sync.progress[agent], !state.issue.isEmpty {
          Button("重试导入") { sync.enqueue(agent) }.font(.posMeta).foregroundStyle(Color.iris)
        }
        let plugin = sync.plugins[agent]
        if let plugin, let action = plugin.installLabel {
          Button(action) { sync.configure(agent, action: plugin.checkOnly ? .status : .install) }
            .font(.posMeta).foregroundStyle(Color.iris).disabled(sync.paused)
        }
        Text(plugin?.label ?? "目录同步").font(.posMeta).foregroundStyle(
          plugin?.installLabel != nil ? POS.posTextWarning : POS.posTextSuccess)
        if stage == .select {
          Button("断开") { Task { await sync.disconnect(agent) } }.font(.posMeta).disabled(
            sync.configuring.contains(agent))
        }
      } else if sync.plugins[agent] == .removalFailed {
        Button("重试卸载") { sync.configure(agent, action: .remove) }.font(.posMeta)
      } else if sync.configuring.contains(agent) || sync.discoveries[agent] == nil {
        ProgressView().controlSize(.small)
      }
    }.padding(.horizontal, 16).frame(height: compact ? 58 : 68)
      .background(selected ? Color.lavender : .clear, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
      .padding(.horizontal, POS.posSpace4)
  }
}
