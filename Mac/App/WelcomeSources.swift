import SwiftUI

/// Reuse the same entry point for real settings throughout the sample scenes.
struct SetupLink: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title)
        Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
      }
      .font(.posReading.weight(.medium)).foregroundStyle(Color.iris)
      .frame(minHeight: 28).contentShape(Rectangle())
    }.buttonStyle(SetupButtonStyle(kind: .plain))
  }
}

/// Preview and setup share the same sources, without treating a Hub grant as
/// permission to read a native agent's conversation directory.
enum WelcomeSource: Hashable, Identifiable {
  case agent(LocalAgent), package(HubEntry)

  var id: String {
    switch self {
    case .agent(let agent): agent.key
    case .package(let item): item.id
    }
  }

  var name: String {
    switch self {
    case .agent(let agent): agent.name
    case .package(let item): item.displayName
    }
  }

  @ViewBuilder func icon(size: CGFloat) -> some View {
    switch self {
    case .agent(let agent): Connector.agent(agent).icon(size: size)
    case .package(let item): item.marketIcon(size: size)
    }
  }

  static func supportsSession(_ item: HubEntry) -> Bool {
    !item.managementOnly && AgentSessionPackage.accepts(item) && (item.installed || item.canInstall)
  }

  static func agents(in entries: [HubEntry]) -> [Self] {
    let packages = entries.filter(supportsSession)
    return LocalAgent.allCases.map(Self.agent) + AgentSessionPackage.allCases.compactMap { source in
      packages.first { $0.package.id == source.id }.map(Self.package)
    }
  }
}

struct WelcomeAgents: View {
  static func column(_ index: Int, count: Int) -> Double {
    (Double(index) - Double(count - 1) / 2) * (752.0 / Double(count))
  }

  let layer: WelcomeFrame.Layer
  let agents: [WelcomeSource]
  @Binding var selected: WelcomeSource
  let discover: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var instructions: String {
    switch selected {
    case .agent(let agent):
      AgentPlugin.supports(agent) ? String(localized: "可以只同步对话，也可以同时安装 PersonOS 插件。")
        : String(localized: "勾选后，直接从本机读取会话记录，无需安装插件。")
    case .package(let item):
      item.supportsAgentHook ? String(localized: "安装插件并授权后，只记录新对话。")
        : String(localized: "安装插件后，选择一个本机会话目录。")
    }
  }

  private func label(_ source: WelcomeSource) -> String {
    switch source {
    case .agent(.claude): "Claude"
    case .agent(.dsh): "DSH"
    case .agent(.gemini): "Gemini"
    case .agent(.kimi): "Kimi"
    case .package(let item) where item.package.id == "copilot": "Copilot"
    case .package(let item) where item.package.id == "trae": "TRAE"
    default: source.name
    }
  }

  var body: some View {
    let launch = layer.toward(.opening)
    let focus = (1 - launch).cue(0.26, 0.95)
    let next: WelcomePaper? = layer.other == .capture ? .clip : layer.other == .local ? .folder : nil
    VStack(spacing: 18) {
      HStack(spacing: 8) {
        ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
          let active = agent == selected
          let x = Self.column(index, count: agents.count)
          let delay = Double(index) * 0.19 / Double(agents.count - 1)
          let rise = (1 - max(launch, layer.toward(.capture))).cue(0.18 + delay, 0.8 + delay)
          let slide = layer.toward(.local).cue(delay, 0.7 + delay)
          let show = active && launch > 0 ? (1 - launch).cue(0.04, 0.24) : rise
          Button { selected = agent } label: {
            VStack(spacing: 8) {
              agent.icon(size: 44)
                .shadow(color: .ink.opacity(0.07), radius: 5, y: 3)
              Text(label(agent)).font(.posControl.weight(active ? .medium : .regular))
                .lineLimit(1).minimumScaleFactor(0.82)
                .foregroundStyle(active ? Color.iris : Color.hint)
            }
            .frame(width: 752 / Double(agents.count) - 8, height: 91)
            .background(.white.opacity(active ? 0.86 : 0), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
          }
          .buttonStyle(SetupButtonStyle(kind: .plain))
          .accessibilityLabel(agent.name)
          .accessibilityAddTraits(active ? .isSelected : [])
          .scaleEffect(1 - 0.25 * slide)
          .offset(x: -(1 - rise) * x * 0.7 - slide * (x + 247),
                  y: (1 - rise) * 48 + slide * (Double(index) * 36 + 32))
          .opacity(show * (1 - slide))
        }
      }
      HStack(spacing: 24) {
        VStack(alignment: .leading, spacing: 12) {
          Text(selected.name).font(.system(size: 21, weight: .medium))
          if Library.separateInstall {
            Text(String(localized: "独立资料库不会自动读取本机的 Agent 对话。"))
              .font(.posReading).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(Color.hint)
          } else {
            Text(instructions)
              .font(.posReading).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(Color.hint)
            SetupLink(title: String(localized: "查找本机 Agent"), action: discover)
          }
        }.frame(width: 216, alignment: .leading)
        Color.line.frame(width: 1, height: 132)
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            selected.icon(size: 26)
              .opacity(next != nil && layer.away > 0 ? 0 : 1)
            Text(String(localized: "会话存档示例"))
            Spacer()
            Text(SampleRecord.session.date + "   " + SampleRecord.session.clock).font(.posTime)
          }.font(.posControl).foregroundStyle(Color.muted)
          Text(SampleRecord.session.headline).font(.system(size: 17, weight: .medium))
            .opacity(layer.time.cue(0, 0.52))
          Text(SampleRecord.session.excerpt).font(.posReading).lineSpacing(4).foregroundStyle(Color.hint)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(layer.time.cue(0.17, 0.86)).offset(y: 12 * (1 - layer.time.cue(0.17, 0.86)))
        }
      }
      .padding(.horizontal, 28).frame(width: 684, height: 184)
      .travelingPaper(.agent, to: next, layer: layer)
      .offset(y: 36 * (1 - focus)).opacity(focus)
    }
    .animation(reduce ? nil : .smooth(duration: 0.25), value: selected)
  }
}

enum LocalSource: CaseIterable {
  case folder, browser, health

  var item: Connector {
    switch self {
    case .folder: .folder
    case .browser: .browser
    case .health: .health
    }
  }

  var summary: String {
    switch self {
    case .folder: String(localized: "照片、行程单")
    case .browser: String(localized: "网页、在线对话")
    case .health: String(localized: "步数、睡眠")
    }
  }

  var title: String {
    switch self {
    case .folder: String(localized: "把旅行资料放在一起")
    case .browser: String(localized: "把喜欢的攻略存下来")
    case .health: String(localized: "看看那天走了多少步")
    }
  }

  var steps: [String] {
    switch self {
    case .folder:
      [String(localized: "点「添加文件夹」，选一个目录，比如「周末去海边」。"),
       String(localized: "确认范围后，行程单和子文件夹里的照片会一起保存。"),
       String(localized: "旅行结束后，把新照片放进去，PersonOS 会自动更新。")]
    case .browser:
      [String(localized: "允许访问剪藏，选择 Chrome 或 Dia。"),
       String(localized: "从商店安装 PersonOS，或按提示加载预览版。"),
       String(localized: "打开攻略，点工具栏的 PersonOS，预览后保存。")]
    case .health:
      [String(localized: "先把 iPhone 和这台 Mac 配对。"),
       String(localized: "在手机上选中步数等类别，开启健康同步。"),
       String(localized: "两端直连后，在 Mac 查看记录。副本加密保存在本机。")]
    }
  }
}

struct WelcomeLocal: View {
  let layer: WelcomeFrame.Layer
  @Binding var selected: LocalSource
  let configure: (Connector) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let next: WelcomePaper? = layer.other == .agents ? .agent : nil
    let move = layer.toward(.agents)
    let launch = layer.toward(.opening)
    let close = layer.toward(.timeline).cue(0.01, 0.68)
    HStack(spacing: 22) {
      VStack(spacing: 10) {
        ForEach(Array(LocalSource.allCases.enumerated()), id: \.offset) { index, source in
          let active = source == selected
          let delay = 0.065 * Double(index)
          let fold = move.cue(delay, delay + 0.56)
          Button { selected = source } label: {
            HStack(spacing: 10) {
              source.item.icon(size: 36)
              VStack(alignment: .leading, spacing: 6) {
                Text(source.item.name).font(.posReading.weight(.medium))
                Text(source.summary).font(.posControl).foregroundStyle(Color.hint)
              }
              Spacer()
              Image(systemName: "chevron.right").font(.posControl).opacity(active ? 1 : 0)
                .accessibilityHidden(true)
            }.padding(.horizontal, 12).frame(width: 204, height: 78)
              .foregroundStyle(active ? Color.iris : Color.hint)
              .background(.white.opacity(active ? 0.94 : 0), in: RoundedRectangle(cornerRadius: 17))
              .contentShape(Rectangle())
          }.buttonStyle(SetupButtonStyle(kind: .plain)).accessibilityAddTraits(active ? .isSelected : [])
            .offset(x: (36 + 46 * Double(index)) * fold, y: -fold * (10 + 78 * Double(index)))
            .scaleEffect(1 - 0.14 * fold).opacity(1 - fold)
        }
      }
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 12) {
          selected.item.icon(size: 44).opacity(move > 0 ? 0 : 1)
          Text(selected.title).font(.system(size: 21, weight: .medium))
        }.padding(.bottom, 16)
        ForEach(Array(selected.steps.enumerated()), id: \.offset) { index, step in
          let start = Double(index) * 0.19
          let reveal = layer.time.cue(start, start + 0.46)
          HStack(spacing: 12) {
            Text(String(index + 1)).font(.posControl.weight(.medium))
              .foregroundStyle(Color.iris).frame(width: 24, height: 24)
              .background(Color.lavender, in: Circle())
            Text(step).font(.posReading).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
          }.frame(height: 43).offset(x: 20 * (1 - reveal)).opacity(reveal)
        }
        Rule().padding(.top, 11).padding(.bottom, 12)
        SetupLink(title: String(localized: "打开 \(selected.item.name) 设置")) { configure(selected.item) }
      }
      .padding(.horizontal, 26).frame(width: 472, height: 296, alignment: .leading)
      .id(selected).transition(.opacity.combined(with: .offset(y: 8)))
      .travelingPaper(.folder, to: next, layer: layer)
    }
    .opacity((1 - launch.cue(0.05, 0.48)) * (1 - close))
    .offset(y: -26 * close)
    .scaleEffect(1 - 0.12 * close)
    .animation(reduce ? nil : .smooth(duration: 0.3), value: selected)
  }
}

/// Freeze the list for each walkthrough so assistant icons stay in place.
/// A separate library doesn't consult the catalog, even when the main library is open.
struct WelcomeCatalog {
  let agents: [WelcomeSource]
  let loaded: Bool

  init() {
    agents = []
    loaded = false
  }

  init(entries: [HubEntry]) {
    agents = WelcomeSource.agents(in: entries)
    loaded = !entries.isEmpty
  }
}

/// Browsing and opening the sheet never install a package or grant access.
struct WelcomeHubSettings: View {
  let id: String
  @ObservedObject private var hub = HubStore.shared
  @Environment(\.dismiss) private var dismiss
  @State private var review: HubReview?
  @State private var issue = ""

  var body: some View {
    let item = hub.entries.first { $0.id == id && WelcomeSource.supportsSession($0) }
    VStack(alignment: .leading, spacing: POS.posSpace20) {
      HStack(spacing: POS.posSpace12) {
        if let item { item.marketIcon(size: POS.posSizeHeader) }
        Text(item?.displayName ?? "PersonOS Hub").font(.posPage)
        Spacer()
        POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if let item {
        Text(item.snapshotSummary + "。" + item.snapshotMethod)
          .font(.posReading).foregroundStyle(Color.hint).lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true)
        if !item.installed {
          Text(String(localized: "安装后需另行授权才会开始采集。")).font(.posControl).foregroundStyle(Color.hint)
        }
        if !issue.isEmpty {
          Text(issue).font(.posControl).foregroundStyle(POS.posTextWarning)
        }
        Rule()
        HStack(spacing: POS.posSpace12) {
          Text(item.active ? String(localized: "正在同步") : item.installed ? String(localized: "已安装") : "PersonOS Hub")
            .font(.posControl).foregroundStyle(Color.hint)
          Spacer()
          if hub.busy { ProgressView().controlSize(.small) }
          if item.installed { HubSnapshotActions(item: item, hub: hub) }
          if item.canInstall {
            Button(item.isUpdate ? String(localized: "更新") : String(localized: "安装")) { review = .install(item) }
              .buttonStyle(POSChoice(primary: true))
          }
        }.disabled(hub.busy)
      } else {
        Text(String(localized: "此插件已不可用，请在「连接器」中查看当前目录。")).font(.posReading).foregroundStyle(Color.hint)
      }
    }
    .padding(POS.posSpace24).frame(width: 520, alignment: .leading)
    .background(Color.white).foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
    .sheet(item: $review) { change in
      HubReviewView(change: change) {
        review = nil
        Task {
          await hub.install(change.item)
          issue = hub.issue
        }
      }.preferredColorScheme(.light)
    }
  }
}
