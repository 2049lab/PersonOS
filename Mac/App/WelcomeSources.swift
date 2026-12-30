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

struct WelcomeAgents: View {
  static let pitch = 752.0 / Double(LocalAgent.allCases.count)
  static func column(_ index: Int) -> Double {
    (Double(index) - Double(LocalAgent.allCases.count - 1) / 2) * pitch
  }

  let layer: WelcomeFrame.Layer
  @Binding var selected: LocalAgent
  let discover: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let launch = layer.toward(.opening)
    let focus = (1 - launch).cue(0.26, 0.95)
    let next: WelcomePaper? = layer.other == .capture ? .clip : layer.other == .local ? .folder : nil
    VStack(spacing: 18) {
      HStack(spacing: 8) {
        ForEach(Array(LocalAgent.allCases.enumerated()), id: \.element) { index, agent in
          let active = agent == selected
          let delay = Double(index) * 0.19 / Double(LocalAgent.allCases.count - 1)
          let rise = (1 - max(launch, layer.toward(.capture))).cue(0.18 + delay, 0.8 + delay)
          let slide = layer.toward(.local).cue(delay, 0.7 + delay)
          let show = active && launch > 0 ? (1 - launch).cue(0.04, 0.24) : rise
          Button { selected = agent } label: {
            VStack(spacing: 8) {
              Connector.agent(agent).icon(size: 44)
                .shadow(color: .ink.opacity(0.07), radius: 5, y: 3)
              Text(agent == .dsh ? "DSH" : agent.name).font(.posControl.weight(active ? .medium : .regular))
                .lineLimit(1).minimumScaleFactor(0.92)
                .foregroundStyle(active ? Color.iris : Color.hint)
            }
            .frame(width: Self.pitch - 8, height: 91)
            .background(.white.opacity(active ? 0.86 : 0), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
          }
          .buttonStyle(SetupButtonStyle(kind: .plain))
          .accessibilityLabel(agent.name)
          .accessibilityAddTraits(active ? .isSelected : [])
          .scaleEffect(1 - 0.25 * slide)
          .offset(x: -(1 - rise) * Self.column(index) * 0.7 - slide * (Self.column(index) + 247),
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
            Text(AgentPlugin.supports(selected) ? String(localized: "可以只同步对话，也可以同时安装 PersonOS 插件。")
                 : String(localized: "勾选后，直接从本机读取会话记录，无需安装插件。"))
              .font(.posReading).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(Color.hint)
            SetupLink(title: String(localized: "查找本机 Agent"), action: discover)
          }
        }.frame(width: 216, alignment: .leading)
        Color.line.frame(width: 1, height: 132)
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Connector.agent(selected).icon(size: 26)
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
    let next: WelcomePaper? = layer.other == .agents ? .agent : layer.other == .cloud ? .cloud : nil
    let move = next == nil ? 0 : layer.away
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
    .animation(reduce ? nil : .smooth(duration: 0.3), value: selected)
  }
}

/// Freeze the official account directory for the tour so badges keep their slots
/// during transitions. Settings look up the live package again before any action.
struct WelcomeCatalog {
  let entries: [HubEntry]
  let featured: [HubEntry]

  static func supports(_ item: HubEntry) -> Bool {
    item.source.isDefault && item.snapshotProfile && !item.limitedMetadata && !item.snapshotUsesFile
      && item.package.permissions.contains("network") && (item.installed || item.canInstall)
  }

  init(entries: [HubEntry]) {
    let available = entries.filter(Self.supports)
    self.entries = available
    let preferred = ["gmail", "notion", "todoist", "readwise", "github", "googlecalendar"]
    let primary = preferred.compactMap { id in available.first { $0.package.id == id } }
    featured = primary + available.filter { !preferred.contains($0.package.id) }.prefix(6 - primary.count)
  }
}

struct WelcomeCloud: View {
  let layer: WelcomeFrame.Layer
  let catalog: WelcomeCatalog
  @Binding var selected: HubEntry?
  @State private var browsing = false
  @State private var settings: HubEntry?
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var choices: [HubEntry] {
    guard let selected, !catalog.featured.contains(selected) else { return catalog.featured }
    return Array(catalog.featured.dropLast()) + [selected]
  }

  var body: some View {
    let launch = layer.toward(.opening)
    let focus = (1 - launch).cue(0.32, 0.97)
    let next: WelcomePaper? = layer.other == .local ? .folder : nil
    let close = layer.toward(.timeline).cue(0.01, 0.68)
    VStack(spacing: 16) {
      HStack(spacing: 6) {
        ForEach(Array(choices.enumerated()), id: \.element) { i, app in
          let start = Double(i) * 0.045
          let active = selected == app
          let enter = (1 - max(launch, layer.toward(.local))).cue(0.13 + start, 0.74 + start)
          let reveal = active && launch > 0 ? (1 - launch).cue(0.04, 0.24) : enter
          Button { selected = app } label: {
            VStack(spacing: 8) {
              app.marketIcon(size: 48)
                .shadow(color: Color.ink.opacity(0.07), radius: 6, y: 4)
              Text(app.displayName)
                .lineLimit(1).font(.posControl.weight(active ? .medium : .regular))
                .foregroundStyle(active ? Color.iris : Color.hint)
              Capsule().fill(active ? Color.iris : .clear).frame(width: 17, height: 3)
            }.frame(width: 110).contentShape(Rectangle())
          }.buttonStyle(SetupButtonStyle(kind: .plain)).accessibilityAddTraits(active ? .isSelected : [])
            .scaleEffect(0.68 + 0.32 * reveal - 0.24 * close).opacity(reveal * (1 - close))
            .offset(x: (2.5 - Double(i)) * 72 * (1 - reveal) + close * (4.6 - Double(i)) * 95,
                    y: 36 * (1 - reveal) - 26 * close)
        }
      }
      if let app = selected {
        detail(app)
          .id(app).transition(.opacity.combined(with: .offset(y: 8)))
          .travelingPaper(.cloud, to: next, layer: layer)
          .scaleEffect(1 - 0.6 * close, anchor: .topTrailing)
          .opacity(focus * (1 - close)).offset(y: 36 * (1 - focus) - 66 * close)
      } else {
        Text(String(localized: "暂时无法加载应用目录。你仍然可以连接本机来源。")).font(.posReading)
      }
    }.animation(reduce ? nil : .smooth(duration: 0.3), value: selected)
      .sheet(isPresented: $browsing) {
        WelcomeCloudPicker(entries: catalog.entries) { app in
          if let app { selected = app }
          browsing = false
        }.preferredColorScheme(.light)
      }
      .sheet(item: $settings) { app in
        WelcomeHubSettings(id: app.id).preferredColorScheme(.light)
      }
  }

  private func detail(_ app: HubEntry) -> some View {
    let reveal = layer.time.cue(0.05, 0.75)
    return VStack(spacing: 14) {
      HStack(spacing: 22) {
        VStack(alignment: .leading, spacing: 12) {
          HStack(spacing: 10) {
            app.marketIcon(size: 32).opacity(layer.toward(.local) > 0 ? 0 : 1)
            Text(app.displayName).font(.system(size: 21, weight: .medium)).lineLimit(1).minimumScaleFactor(0.78)
          }
          Text(app.snapshotSummary).font(.posReading).lineSpacing(4).foregroundStyle(Color.hint)
            .fixedSize(horizontal: false, vertical: true)
        }.frame(width: 284, alignment: .leading)
        VStack(alignment: .leading, spacing: 12) {
          Label(example(app) == nil ? String(localized: "同步方式") : String(localized: "旅行示例"), systemImage: "eye").font(.posControl).foregroundStyle(Color.iris)
          Text(example(app) ?? app.snapshotMethod).font(.system(size: 15, weight: .medium)).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 18).frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: 94).background(Color.lavender.opacity(0.64), in: RoundedRectangle(cornerRadius: 15))
          .opacity(reveal).scaleEffect(0.86 + 0.14 * reveal)
      }
      Rule()
      HStack {
        SetupLink(title: String(localized: "打开 \(app.displayName) 设置")) { settings = app }
        Spacer()
        Button { browsing = true } label: {
          HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            Text(String(localized: "搜索全部 \(catalog.entries.count.formatted()) 个云应用"))
          }.font(.posControl).foregroundStyle(Color.hint).frame(minHeight: 28)
        }.help(String(localized: "搜索应用和可同步的内容"))
      }
    }
    .padding(.horizontal, 25).frame(width: 672, height: 191)
  }

  private func example(_ app: HubEntry) -> String? {
    switch app.package.id {
    case "gmail": String(localized: "预订确认 · 海边民宿，周六入住")
    case "notion": String(localized: "周末出游清单 · 灯塔步行路线")
    case "todoist": String(localized: "出发前给相机充电")
    case "readwise": String(localized: "《海边手记》里的划线")
    case "github": String(localized: "修复导出行程时的日期错误")
    case "googlecalendar": String(localized: "周六 16:30　东门集合")
    default: nil
    }
  }
}

/// Search the shipped directory offline, without opening a login or reading account data.
private struct WelcomeCloudPicker: View {
  let entries: [HubEntry]
  let select: (HubEntry?) -> Void
  @State private var query = ""
  @FocusState private var focused: Bool

  var body: some View {
    let matches = entries.filter {
      $0.matchesMarket(query) || HubCategory.category(for: $0).title.localizedCaseInsensitiveContains(query)
    }
    VStack(spacing: 14) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
        TextField(String(localized: "搜索应用、类别或可同步的内容"), text: $query)
          .textFieldStyle(.plain).focused($focused)
          .onSubmit { if let first = matches.first { select(first) } }
        Button(String(localized: "取消")) { select(nil) }.keyboardShortcut(.cancelAction).foregroundStyle(Color.iris)
      }.font(.posReading).frame(height: 30)
      Rule()
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(matches) { app in
            Button { select(app) } label: {
              HStack(spacing: 12) {
                app.marketIcon(size: 34)
                Text(app.displayName).font(.posReading)
                Spacer()
                Text(app.snapshotSummary).font(.posControl).foregroundStyle(Color.hint).lineLimit(1)
                Image(systemName: "chevron.right").font(.posMeta).foregroundStyle(Color.muted)
              }.padding(.horizontal, 6).frame(height: 48).contentShape(Rectangle())
            }.buttonStyle(SetupButtonStyle(kind: .plain))
          }
        }
      }
      .id(query)
      .overlay {
        if matches.isEmpty { Text(String(localized: "没有匹配的应用，试试「邮件」或「文档」。")).foregroundStyle(Color.hint) }
      }
    }
    .onAppear { focused = true }
    .padding(22).frame(width: 508, height: 410)
    .background(.white).foregroundStyle(Color.ink).buttonStyle(.plain)
  }
}

/// Browsing and opening the sheet never install a package or grant access.
private struct WelcomeHubSettings: View {
  let id: String
  @ObservedObject private var hub = HubStore.shared
  @Environment(\.dismiss) private var dismiss
  @State private var review: HubReview?
  @State private var issue = ""

  var body: some View {
    let item = hub.entries.first { $0.id == id && WelcomeCatalog.supports($0) }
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
          Text(String(localized: "安装后，需另行连接账号并允许采集。")).font(.posControl).foregroundStyle(Color.hint)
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
