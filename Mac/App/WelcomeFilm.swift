import SwiftUI

/// The walkthrough uses examples and the local Hub directory. Only an explicit action
/// may cross over to real setup or open the workspace.
struct WelcomeStory {
  enum Action {
    case skip, timeline, compose, importRecords, sources, agents, personalHost, originals, configure(Connector)
  }

  enum Chapter: Int, CaseIterable {
    case opening, capture, agents, local, cloud, timeline, memory, devices, ready

    var duration: TimeInterval {
      switch self {
      case .opening: 6
      case .capture: 4.6
      case .agents: 2.6
      case .local, .cloud: 1.8
      case .timeline, .memory: 1.6
      case .devices: 4.8
      case .ready: PaperBurst.duration
      }
    }

    var title: String {
      switch self {
      case .opening: String(localized: "你的个人记忆库")
      case .capture: String(localized: "记下想去的地方，存好攻略")
      case .agents: String(localized: "留住和 AI 敲定的行程")
      case .local: String(localized: "把旅行资料收进 Mac")
      case .cloud: String(localized: "出发前，查一查预订和日程")
      case .timeline: String(localized: "搜「海边」，找回三份原件")
      case .memory: String(localized: "当时为什么选了东门？")
      case .devices: String(localized: "多台 Mac，共用一份资料库")
      case .ready: String(localized: "开始使用 PersonOS")
      }
    }

    var caption: String {
      switch self {
      case .opening:
        String(localized: "周末想带爸妈去海边看日落。从记下这个念头，到选好路线，\n看看 PersonOS 怎么把手记、攻略和对话串起来。")
      case .capture:
        String(localized: "按 ⌥ 空格随手记，也能在时间线用 ⌘ N 写手记、⌘ Return 保存。\n在 Chrome 或 Dia 里，点 PersonOS 扩展就能剪藏网页和对话。")
      case .agents:
        String(localized: "和 Agent 商量好几点集合。开启同步，历史和新增对话都会\n留在这台 Mac。以后搜「灯塔」，就能找到当时定好的行程。")
      case .local:
        String(localized: "选一个来源，看看如何保存旅行照片、收藏网页或同步步数。\n只想导入一次？在时间线用「导入」添加文档、照片或录音。")
      case .cloud:
        String(localized: "点图标或搜索应用，看看能同步哪些内容。安装插件并授权后，\nPersonOS 会定时同步，例如 Gmail 的邮件标题和 Google 日历的日程。")
      case .timeline:
        String(localized: "按 ⌘ F 跨日期搜索，手记、剪藏和对话都能按原文找回来。\n点一张卡片，看看这条路线是怎么定下来的。")
      case .memory:
        String(localized: "西门更近，但爸妈走台阶吃力。东门的木栈道平坦，适合一起走。\n「记忆」按主题串起每次决定。点左侧日期，对照当时的原文。")
      case .devices:
        String(localized: "一台 Mac 就能开始。也可以把常开的 Mac 设为个人主机。\n其他设备配对后，再分别选择要浏览的资料和要同步的对话。")
      case .ready:
        String(localized: "⌘ N 写手记　　⌘ I 导入资料　　⌘ F 查原文")
      }
    }

    var entryTitle: String {
      switch self {
      case .opening, .capture: String(localized: "开始体验")
      case .agents: String(localized: "保存对话")
      case .local: String(localized: "本机来源")
      case .cloud: String(localized: "云端应用")
      case .timeline: String(localized: "查看时间线")
      case .memory: String(localized: "查看主线")
      case .devices: String(localized: "多台设备")
      case .ready: String(localized: "完成体验")
      }
    }
  }

  let separateInstall: Bool
  let chapters: [Chapter]
  var guide: SampleRecord { separateInstall ? .file : .clip }
  var records: [SampleRecord] { [.note, guide, .session] }
  var playback = WelcomePlayback()
  var chapter: Chapter {
    get { playback.target }
    set {
      guard chapters.contains(newValue) else { return }
      playback.turn(to: newValue, at: Date.timeIntervalSinceReferenceDate)
    }
  }
  var original = SampleRecord.note
  var agent = LocalAgent.codex
  var local = LocalSource.folder
  private(set) var catalog = WelcomeCatalog(entries: [])
  var cloud: HubEntry?
  var device = SampleDevices.Role.client

  @MainActor init(separateInstall: Bool = Library.separateInstall) {
    self.separateInstall = separateInstall
    chapters = separateInstall ? [.opening, .capture, .timeline, .memory, .ready] : Chapter.allCases
    if !separateInstall { populateCatalog(HubStore.shared.entries) }
  }

  func allows(_ action: Action) -> Bool {
    switch action {
    case .skip, .timeline, .compose, .importRecords: true
    case .sources, .agents, .personalHost, .originals, .configure: !separateInstall
    }
  }

  func caption(for page: Chapter) -> String {
    guard separateInstall else { return page.caption }
    switch page {
    case .opening:
      return String(localized: "体验版使用独立资料库。写一条手记，或导入一份已有的资料。\n也可以先看看「周末带爸妈去海边」的示例，示例不会存入资料库。")
    case .capture:
      return String(localized: "在时间线按 ⌘ N 写手记，按 ⌘ Return 保存。\n按 ⌘ I 选择文件、照片或对话记录，预览后再确认导入。")
    case .timeline:
      return String(localized: "按 ⌘ F 跨日期查找手记和导入的资料。\n点一张示例卡片，看看这条路线是怎么定下来的。")
    default: return page.caption
    }
  }

  mutating func populateCatalog(_ entries: [HubEntry]) {
    guard !separateInstall, catalog.entries.isEmpty, !entries.isEmpty else { return }
    catalog = WelcomeCatalog(entries: entries)
    cloud = catalog.featured.first
  }

  private func neighbor(of page: Chapter, step: Int) -> Chapter? {
    guard let index = chapters.firstIndex(of: page), chapters.indices.contains(index + step) else { return nil }
    return chapters[index + step]
  }

  func nextTitle(after page: Chapter) -> String {
    neighbor(of: page, step: 1)?.entryTitle ?? String(localized: "进入时间线")
  }

  mutating func move(_ step: Int) {
    if let next = neighbor(of: chapter, step: step) { chapter = next }
  }

  mutating func showOriginal(_ record: SampleRecord) {
    original = record
    chapter = .memory
  }
}

struct WelcomeFilm: View {
  @Binding var story: WelcomeStory
  let perform: (WelcomeStory.Action) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce

  @State private var idle = false

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: idle || reduce)) { tick in
      let frame = story.playback.frame(at: tick.date.timeIntervalSinceReferenceDate, reduce: reduce)
      WelcomeScreen(story: $story, frame: frame, perform: perform)
    }
    .task {
      guard !story.separateInstall, story.catalog.entries.isEmpty else { return }
      await HubStore.shared.start()?.value
      guard !Task.isCancelled else { return }
      story.populateCatalog(HubStore.shared.entries)
    }
    .task(id: story.chapter) {
      idle = false
      do { try await Task.sleep(for: .seconds(story.chapter.duration + 1.35)) } catch { return }
      idle = true
    }
  }
}

struct WelcomeScreen: View {
  @Binding var story: WelcomeStory
  let frame: WelcomeFrame
  let perform: (WelcomeStory.Action) -> Void
  private var ready: Bool { story.chapter == .ready }

  var body: some View {
    ZStack {
      ForEach(frame.layers) { layer in
        let show = layer.jump ? layer.away.cue(0, 0.86) : 0
        let active = layer.page == story.chapter && layer.away < 0.3
        WelcomeScene(layer: layer, story: active ? $story : .constant(story), perform: perform)
          .zIndex(layer.page == .opening || layer.page == .ready ? 2 : 0)
          .scaleEffect(1 - 0.09 * show)
          .offset(x: -layer.direction * show * 150)
          .opacity(1 - show)
          .allowsHitTesting(active).accessibilityHidden(!active)
      }
      if let outgoing = frame.leaving, !outgoing.jump {
        let forward = outgoing.direction > 0
        WelcomeBadge(start: forward ? outgoing.page : frame.current.page,
                     progress: forward ? outgoing.away : frame.current.away,
                     story: story)
          .offset(y: -44).zIndex(3).allowsHitTesting(false).accessibilityHidden(true)
      }
      VStack(spacing: 0) {
        header
        Spacer()
        ZStack(alignment: .bottom) {
          if frame.layers.contains(where: { $0.page != .ready }) {
            let t = frame.layers.first { $0.page == .ready }.map { 1 - $0.away } ?? 0
            footer.opacity(1 - t.cue(0, 0.42)).offset(y: 20 * t.cue(0, 0.5))
              .allowsHitTesting(!ready).accessibilityHidden(ready)
          }
          if let finish = frame.layers.first(where: { $0.page == .ready }) {
            let progress = (1 - finish.away).cue(0.33, 0.94)
            completion.opacity(progress).offset(y: 28 * (1 - progress))
              .allowsHitTesting(ready && progress > 0.8).accessibilityHidden(!ready)
          }
        }
      }
      .padding(.horizontal, 40).padding(.top, 28).padding(.bottom, 36).zIndex(4)
    }
    .foregroundStyle(Color.ink).buttonStyle(.plain).tint(.iris)
  }

  private var header: some View {
    HStack(spacing: 7) {
      Mark(size: 26)
      PersonWord()
      Spacer()
      Button { perform(.skip) } label: {
        if ready {
          Image(systemName: "xmark").frame(width: 30, height: 30).accessibilityLabel(String(localized: "关闭"))
        } else {
          Text(String(localized: "跳过介绍")).frame(height: 30)
        }
      }
      .font(.posReading).foregroundStyle(Color.hint).keyboardShortcut(.cancelAction)
    }
    .overlay {
      HStack(spacing: 0) {
        ForEach(Array(story.chapters.enumerated()), id: \.element) { index, page in
          let current = page == story.chapter
          Button { story.chapter = page } label: {
            Circle().fill(Color.iris.opacity(0.22))
              .frame(width: 6, height: 6)
              .frame(width: 25, height: 28).contentShape(Rectangle())
          }
          .help(page.title)
          .accessibilityLabel(String(localized: "第 \(String(index + 1)) 步，\(page.title)"))
          .accessibilityAddTraits(current ? .isSelected : [])
        }
      }
      .overlay {
        Capsule().fill(Color.iris).frame(width: 21, height: 6)
          .offset(x: (frame.cursor(in: story.chapters) - Double(story.chapters.count - 1) / 2) * 25)
          .allowsHitTesting(false)
      }
    }
  }

  private var footer: some View {
    HStack(alignment: .bottom, spacing: 8) {
      ZStack(alignment: .bottomLeading) {
        ForEach(frame.layers.filter { $0.page != .ready }) { layer in
          let title = layer.direction > 0 ? layer.away.cue(0.04, 0.31) : layer.away.cue(0.41, 0.7)
          let caption = layer.direction > 0 ? layer.away.cue(0.08, 0.36) : layer.away.cue(0.32, 0.65)
          VStack(alignment: .leading, spacing: 11) {
            Text(layer.page.title).font(.system(size: layer.page == .opening ? 38 : 32, weight: .medium))
              .tracking(-0.6).accessibilityAddTraits(.isHeader)
              .offset(y: -layer.direction * 14 * title).opacity(1 - title)
            Text(story.caption(for: layer.page)).font(.system(size: 15)).lineSpacing(5)
              .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
              .offset(y: -layer.direction * 12 * caption).opacity(1 - caption)
          }.accessibilityHidden(layer.page != story.chapter)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if frame.layers.contains(where: { $0.page != .opening }) {
        let appear = frame.layers.first { $0.page == .opening }?.away.cue(0.24, 0.88) ?? 1
        Button { story.move(-1) } label: {
          Image(systemName: "arrow.left").frame(width: 46, height: 46)
            .background(.white.opacity(0.8), in: Circle()).contentShape(Circle())
        }.buttonStyle(SetupButtonStyle(kind: .plain)).help(String(localized: "上一步")).accessibilityLabel(String(localized: "上一步"))
          .keyboardShortcut(.leftArrow, modifiers: [])
          .offset(x: 15 * (1 - appear)).opacity(appear).disabled(story.chapter == .opening)
      }
      Button { story.move(1) } label: {
        ZStack {
          ForEach(frame.layers.filter { $0.page != .ready }) { layer in
            let shift = layer.direction > 0 ? layer.away.cue(0.2, 0.56) : layer.away.cue(0.44, 0.8)
            Text(story.nextTitle(after: layer.page)).lineLimit(1).minimumScaleFactor(0.85).offset(y: -layer.direction * 23 * shift)
          }
        }.frame(width: 82, height: 21).clipped()
      }.buttonStyle(SetupButtonStyle(kind: .primary))
        .accessibilityLabel(story.nextTitle(after: story.chapter))
        .keyboardShortcut(.defaultAction).disabled(ready)
    }
  }

  private var completion: some View {
    VStack(spacing: 0) {
      Text(WelcomeStory.Chapter.ready.title).font(.system(size: 32, weight: .medium))
        .accessibilityAddTraits(.isHeader)
      Text(WelcomeStory.Chapter.ready.caption).font(.posReading).foregroundStyle(Color.hint).padding(.top, 16)
      HStack(spacing: 12) {
        if story.separateInstall {
          WelcomeRecordActions(perform: perform).buttonStyle(SetupButtonStyle(kind: .secondary))
        } else {
          Button(String(localized: "打开连接器")) { perform(.sources) }.buttonStyle(SetupButtonStyle(kind: .secondary))
          Button(String(localized: "查找本机 Agent")) { perform(.agents) }.buttonStyle(SetupButtonStyle(kind: .secondary))
        }
        Button(String(localized: "进入时间线")) { perform(.timeline) }
          .buttonStyle(SetupButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction).disabled(!ready)
      }.padding(.top, 32)
      if !story.separateInstall {
        HStack(spacing: 24) {
          WelcomeRecordActions(perform: perform)
          Button(String(localized: "连接个人主机")) { perform(.personalHost) }
          Button(String(localized: "在访达中查看原件库")) { perform(.originals) }
        }.font(.posBody).foregroundStyle(Color.hint).padding(.top, 36)
      }
    }.frame(maxWidth: .infinity).padding(.bottom, 22)
  }
}

struct WelcomeRecordActions: View {
  let perform: (WelcomeStory.Action) -> Void

  var body: some View {
    Button(String(localized: "写第一条手记")) { perform(.compose) }
    Button(String(localized: "导入资料")) { perform(.importRecords) }
  }
}
