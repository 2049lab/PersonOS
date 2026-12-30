import SwiftUI

struct WelcomeScene: View {
  let layer: WelcomeFrame.Layer
  @Binding var story: WelcomeStory
  let perform: (WelcomeStory.Action) -> Void

  var body: some View {
    ZStack {
      switch layer.page {
      case .opening:
        SourceFlow(layer: layer, story: $story).offset(y: -46)
        if story.separateInstall {
          HStack(spacing: 12) { WelcomeRecordActions(perform: perform) }
            .buttonStyle(SetupButtonStyle(kind: .secondary))
            .offset(y: 84).opacity(1 - layer.away.cue(0, 0.34))
        }
      case .capture:
        SampleCapture(layer: layer, guide: story.guide, perform: perform).offset(y: -44)
      case .agents:
        WelcomeAgents(layer: layer, selected: $story.agent) { perform(.agents) }.offset(y: -44)
      case .local:
        WelcomeLocal(layer: layer, selected: $story.local) { perform(.configure($0)) }.offset(y: -44)
      case .cloud:
        WelcomeCloud(layer: layer, catalog: story.catalog, selected: $story.cloud).offset(y: -44)
      case .timeline:
        SampleTimeline(layer: layer, agent: story.agent, records: story.records, selected: story.original) {
          story.showOriginal($0)
        }.offset(y: -44)
      case .memory:
        SampleMemory(layer: layer, agent: story.agent, records: story.records, record: $story.original).offset(y: -44)
      case .devices:
        SampleDevices(layer: layer, role: $story.device) { perform(.personalHost) }.offset(y: -44)
      case .ready:
        let appear = (1 - layer.toward(.devices)).cue(0.1, 0.95)
        let settle = layer.time
        PaperBurst(time: settle).opacity(appear)
        WelcomeIcon()
          .frame(width: 166, height: 166)
          .scaleEffect((0.16 + 0.84 * appear) * (1 + 0.035 * settle.cue(0, 0.28) - 0.035 * settle.cue(0.28, 0.58)))
          .offset(x: 188 * (1 - appear), y: -111 + 41 * (1 - appear) - 27 * sin(.pi * appear))
          .opacity(appear.cue(0, 0.18))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
  }
}

private struct WelcomeIcon: View {
  var body: some View {
    Group {
      if let icon = AppIcon.image(at: "PersonOS.icns") {
        Image(nsImage: icon).resizable().scaledToFit()
      } else {
        Image("PersonMark").resizable().scaledToFit()
      }
    }.shadow(color: Color(po: 0xCF4013).opacity(0.22), radius: 21, y: 14).accessibilityHidden(true)
  }
}

/// The paths and the moving highlights use the same cubic curve in window coordinates.
private struct SourceFlow: View {
  let layer: WelcomeFrame.Layer
  @Binding var story: WelcomeStory
  private var time: TimeInterval { layer.time }
  private typealias Tile = (item: HubCard, x: Double, y: Double, size: Double)
  private var sources: [Tile] {
    guard !story.separateInstall else { return [] }
    var tiles: [Tile] = [
      (.connector(.agent(.claude)), -196, -112, 64), (.connector(.agent(.codex)), 252, -53, 80)
    ]
    let positions: [(Double, Double, Double)] = [
      (-213, 43, 55), (-300, -38, 68), (298, 71, 58),
      (147, -116, 54), (-132, 123, 48), (156, 113, 64)
    ]
    for (app, position) in zip(story.catalog.featured, positions) {
      tiles.append((.package(app), position.0, position.1, position.2))
    }
    return tiles
  }

  @ViewBuilder private func icon(_ item: HubCard, size: CGFloat) -> some View {
    switch item {
    case .connector(let source): source.icon(size: size)
    case .package(let entry): entry.marketIcon(size: size)
    case .device(let device): AppIcon(logo: device.logo, symbol: device.symbol, size: size)
    }
  }

  private func show(_ item: HubCard) {
    switch item {
    case .connector(.agent(let agent)):
      story.agent = agent
      story.chapter = .agents
    case .package(let app):
      story.cloud = app
      story.chapter = .cloud
    default: break
    }
  }

  var body: some View {
    let sources = self.sources
    let zoom = time.cue(0, 1.15)
    let direct = max(layer.toward(.agents), layer.toward(.cloud))
    let gather = max(layer.toward(.capture), direct)
    let fold = gather.cue(0.18, 0.88)
    let tuck = gather.cue(0.28, 0.89)
    let iconZoom = story.separateInstall ? 1 : 1.94 - zoom * 0.98 + 0.04 * time.cue(1.15, 1.64)
    let iconScale = iconZoom * (1 + 0.07 * gather.cue(0, 0.26) - 0.83 * fold)
    let iconY = -103.4 * tuck - 40 * sin(.pi * tuck)
    ZStack {
      Canvas { context, size in
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        context.translateBy(x: center.x, y: center.y)
        for (i, source) in sources.enumerated() {
          let spread = travelDistance(index: i, item: source.item)
          let start = CGPoint(x: source.x * spread, y: source.y * spread)
          var wire = Path()
          wire.move(to: start)
          wire.addCurve(to: .zero, control1: .init(x: start.x * 0.55, y: start.y),
                        control2: .init(x: start.x * 0.6, y: 0))
          context.stroke(wire, with: .color(.white.opacity(0.92)), lineWidth: 2)
          let travel = (time * 0.54 + Double(i) * 0.29).truncatingRemainder(dividingBy: 1)
          let glow = wire.trimmedPath(from: max(0, travel - 0.21), to: travel)
          context.opacity = (1 - time.cue(4.9, 6)) * travel.cue(0, 0.19)
          context.stroke(glow, with: .color(Color(po: 0xFF6136).opacity(0.78)),
                         style: .init(lineWidth: 2.6, lineCap: .round))
          context.opacity = 1
        }
      }.opacity(zoom * (1 - gather.cue(0.08, 0.43)))
      ForEach(sources.indices, id: \.self) { i in
        tile(sources[i], index: i, direct: direct, gather: gather)
      }
      WelcomeIcon().frame(width: 176, height: 176)
        .rotation3DEffect(.degrees(-34 * (1 - zoom)), axis: (x: 0.4, y: 1, z: 0.2))
        .scaleEffect(iconScale)
        .offset(x: -157.5 * tuck, y: iconY)
        .opacity(1 - max(gather.cue(0.74, 0.95), direct.cue(0.04, 0.4)))
    }

  }

  private func tile(_ source: Tile, index: Int, direct: Double, gather: Double) -> some View {
    let reveal = travelDistance(index: index, item: source.item)
    let glide = direct.cue(0.02, 0.92)
    let landing = destination(for: source.item)
    let flying = landing != nil && direct > 0
    let angle = (index.isMultiple(of: 2) ? -1.0 : 1.0) * (24 - 17 * reveal)
    let scale = flying ? 1 + glide * ((landing?.size ?? source.size) / source.size - 1) : 0.7 + reveal * 0.3
    let opacity = flying ? 1 - direct.cue(0.76, 0.96) : min(1, reveal) * (1 - gather.cue(0.16, 0.52))
    let x = source.x * reveal + glide * (landing?.x ?? 0)
    let y = source.y * reveal + glide * (landing?.y ?? 0) - (flying ? 32 * sin(.pi * glide) : 0)
    return Button { show(source.item) } label: {
      icon(source.item, size: source.size)
        .clipShape(RoundedRectangle(cornerRadius: source.size * 0.25, style: .continuous))
    }
    .buttonStyle(SetupButtonStyle(kind: .plain)).help(source.item.name)
    .accessibilityLabel(String(localized: "了解如何接入 \(source.item.name)"))
    .shadow(color: Color.ink.opacity(0.12), radius: 15, y: 10)
    .shadow(color: Color.ink.opacity(0.06), radius: 1, y: 1)
    .rotationEffect(.degrees(angle * (1 - glide)))
    .scaleEffect(scale).opacity(opacity)
    .offset(x: x, y: y).zIndex(flying ? 2 : 0)
  }

  private func destination(for item: HubCard) -> (x: Double, y: Double, size: Double)? {
    if layer.other == .agents, case .connector(.agent(let agent)) = item, agent == story.agent,
       let index = LocalAgent.allCases.firstIndex(of: agent) {
      return (WelcomeAgents.column(index), -110, 44)
    }
    if layer.other == .cloud, case .package(let app) = item, app == story.cloud,
       let index = story.catalog.featured.firstIndex(of: app) {
      return ((Double(index) - 2.5) * 116, -119, 48)
    }
    return nil
  }

  private func travelDistance(index: Int, item: HubCard) -> Double {
    let start = 0.12 + Double(index % 4) * 0.11
    let spread = 1.04 * time.cue(start, start + 1.06) - 0.04 * time.cue(start + 1.06, start + 1.42)
    let delay = 0.035 * Double(index % 4)
    if destination(for: item) != nil {
      return spread * (1 - layer.away.cue(0.02, 0.92))
    }
    return spread * (1 - (layer.jump ? 0 : layer.away).cue(delay, 0.5 + delay))
  }
}

/// All scenes share the same records. Switching dates never invokes a real search.
enum SampleRecord {
  case note, clip, file, session
  var column: Double {
    switch self { case .note: -236; case .clip, .file: 0; case .session: 236 }
  }

  var category: Category {
    switch self {
    case .note: .journal
    case .clip: .web
    case .file: .file
    case .session: .session
    }
  }
  var clock: String {
    switch self {
    case .note: "09:12"
    case .clip, .file: "13:40"
    case .session: "21:05"
    }
  }
  var date: String {
    switch self {
    case .note: String(localized: "11 月 16 日")
    case .clip, .file: String(localized: "11 月 19 日")
    case .session: String(localized: "11 月 28 日")
    }
  }
  var step: String {
    switch self {
    case .note: String(localized: "出游心愿")
    case .clip, .file: String(localized: "路线攻略")
    case .session: String(localized: "出发时间")
    }
  }
  var headline: String {
    switch self {
    case .note: String(localized: "周末带爸妈去海边")
    case .clip, .file: String(localized: "海边灯塔步行路线")
    case .session: String(localized: "灯塔日落行程")
    }
  }
  var excerpt: String {
    switch self {
    case .note: String(localized: "想带爸妈去海边看日落。选条平坦的路，少爬台阶。")
    case .clip, .file: String(localized: "从东门沿海边木栈道走，约 15 分钟到灯塔。西门近一些，但有一段长台阶。")
    case .session: String(localized: "16:30 东门集合，沿海边木栈道步行。16:45 到达灯塔，拍照、等日落。")
    }
  }
  @ViewBuilder func icon(agent: LocalAgent) -> some View {
    if self == .session {
      Connector.agent(agent).icon(size: 28)
    } else {
      Image(systemName: category.icon).font(.system(size: 14, weight: .medium))
        .foregroundStyle(category.marker).frame(width: 28, height: 28)
        .background(category.fill, in: RoundedRectangle(cornerRadius: 8))
    }
  }

  func stamp(agent: LocalAgent, hideIcon: Bool = false) -> some View {
    HStack(spacing: 8) {
      icon(agent: agent).opacity(hideIcon ? 0 : 1)
      Text(self == .session ? agent.name : category.title).font(.posReading)
        .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(Color.hint)
    }
  }
}

/// The same record is the hero in both layouts. Its stamp and headline
/// travel with the paper while the two text measures trade places.
private struct RecordFace: View {
  let record: SampleRecord
  let agent: LocalAgent
  let focus: Double
  var hideIcon = false

  var body: some View {
    let margin = 18 + 7 * focus
    let rect = WelcomePaper.entry(record).moving(to: .original, by: focus)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 4) {
        record.stamp(agent: agent, hideIcon: hideIcon)
        Spacer(minLength: 0)
        HStack(spacing: 8) {
          if focus > 0.5 {
            Text(record.date).opacity(focus.cue(0.5, 0.91))
          }
          Text(record.clock)
        }.font(.posTime).foregroundStyle(Color.muted).lineLimit(1)
      }
      Rule().opacity(focus).offset(y: 18 * focus)
      Text(record.headline).font(.system(size: 17 + 3 * focus, weight: .medium))
        .padding(.top, 11 + 27 * focus)
      ZStack(alignment: .topLeading) {
        Text(record.excerpt).font(.posReading).lineSpacing(4)
          .frame(width: 186, alignment: .leading).opacity(1 - focus.cue(0.3, 0.55))
        Text(record.excerpt).font(.system(size: 16)).lineSpacing(6)
          .frame(width: 308, alignment: .leading).opacity(focus.cue(0.45, 0.76))
      }
      .fixedSize().foregroundStyle(Color.hint).padding(.top, 12 + 7 * focus)
      .frame(width: rect.width - 2 * margin, alignment: .leading).clipped()
    }
    .padding(margin)
    .frame(width: rect.width, height: rect.height, alignment: .topLeading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(String(localized: "\(record.headline)，\(record.excerpt)"))
  }
}

private struct SampleTimeline: View {
  let layer: WelcomeFrame.Layer
  let agent: LocalAgent
  let records: [SampleRecord]
  let selected: SampleRecord
  let open: (SampleRecord) -> Void

  var body: some View {
    let enter = 1 - layer.toward(.cloud)
    let focus = layer.toward(.memory).cue(0.04, 0.94)
    let heading = enter.cue(0.55, 0.95) * (1 - focus.cue(0, 0.63))
    ZStack {
      HStack(spacing: 14) {
        Label(String(localized: "时间线示例"), systemImage: SectionID.timeline.icon)
        Text(String(localized: "11 月")).fontWeight(.medium)
        Spacer()
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
          Text(String(localized: "海边"))
          Text(String(localized: "3 条原件")).foregroundStyle(Color.muted).padding(.leading, 22)
        }.padding(.horizontal, 14).frame(height: 32).background(.white.opacity(0.78), in: Capsule())
      }.font(.posReading).foregroundStyle(Color.hint).frame(width: 678)
        .offset(y: -121 - 20 * (1 - heading)).opacity(heading)
      Capsule().fill(.white).frame(width: 468 * heading, height: 2).offset(y: -69.5).zIndex(-2)
      ForEach(Array(records.enumerated()), id: \.offset) { index, record in
        let delay = Double(index) * 0.08
        let sort = enter.cue(0.13 + delay, 0.83 + delay)
        let move = layer.toward(.memory).cue(delay, 0.72 + delay)
        HStack(spacing: 6) {
          Circle().fill(record.category.marker).frame(width: 7, height: 7)
          Text(record.date).monospacedDigit().font(.posReading)
        }.padding(.horizontal, 12).frame(height: 28).background(.white, in: Capsule())
          .offset(x: record.column * sort * (1 - move) - 226 * move,
                  y: -69.5 + (53 + 55 * Double(index)) * move)
          .opacity(sort.cue(0.55, 1) * (1 - move.cue(0.66, 1))).zIndex(-1)
        entry(record, index: index, sort: sort, focus: focus)
      }
    }
  }

  private func entry(_ record: SampleRecord, index: Int, sort: Double, focus: Double) -> some View {
    let active = record == selected
    let p = active ? focus : 0
    let rect = WelcomePaper.entry(record).moving(to: .original, by: p)
    let stack = active ? 0 : focus.cue(0, 0.6)
    return Button { open(record) } label: {
      RecordFace(record: record, agent: agent, focus: p)
        .background(RoundedRectangle(cornerRadius: rect.radius, style: .continuous).fill(.white).posFloating())
    }
    .buttonStyle(SetupButtonStyle(kind: .plain)).help(String(localized: "在记忆主线中查看原文"))
    .scaleEffect(0.84 + 0.16 * sort - 0.32 * stack)
    .rotationEffect(.degrees((Double(index) - 1) * (11 * (1 - sort) + 6 * stack)))
    .offset(x: rect.x * sort + (-205 - rect.x) * stack,
            y: rect.y + 60 * (1 - sort) - 26 * sin(.pi * p) - 22 * stack)
    .opacity(sort.cue(0.08, 0.47) * (1 - stack)).zIndex(active ? 1 : 0)
  }
}

private struct SampleMemory: View {
  let layer: WelcomeFrame.Layer
  let agent: LocalAgent
  let records: [SampleRecord]
  @Binding var record: SampleRecord
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let arrange = layer.toward(.timeline)
    let pack = layer.toward(.devices)
    let heading = 1 - max(arrange, pack).cue(0.08, 0.65)
    return HStack(spacing: 24) {
      VStack(alignment: .leading, spacing: 14) {
        Label(String(localized: "记忆主线示例"), systemImage: SectionID.memory.icon)
          .font(.posReading).foregroundStyle(Color.iris)
        Text(String(localized: "周末去海边")).font(.system(size: 24, weight: .medium)).padding(.bottom, 5)
        ForEach(records, id: \.self) { item in
          let active = item == record
          Button {
            withAnimation(reduce ? nil : .smooth(duration: POS.posDurationChange)) { record = item }
          } label: {
            HStack {
              Text(item.date).font(.posControl).monospacedDigit()
              Spacer()
              Text(item.step).font(.posReading)
              Image(systemName: "chevron.right").font(.posMeta)
            }.padding(.horizontal, 12).frame(width: 228, height: 41)
              .foregroundStyle(active ? Color.iris : Color.hint)
              .background(active ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 12))
              .contentShape(Rectangle())
          }.accessibilityAddTraits(active ? .isSelected : [])
          .opacity(1 - arrange.cue(0.12, 0.42))
        }
      }
      .opacity(heading).offset(x: -24 * (1 - heading))
      RecordFace(record: record, agent: agent, focus: 1, hideIcon: pack > 0)
        .id(record).transition(.opacity.combined(with: .offset(y: 10)))
        .travelingPaper(.original, to: layer.other == .devices ? .laptop : nil, layer: layer)
        .opacity(layer.other == .timeline ? 0 : 1)
    }
  }
}
