import SwiftUI

struct SampleCapture: View {
  let layer: WelcomeFrame.Layer
  let guide: SampleRecord
  private var time: TimeInterval { layer.time }
  let perform: (WelcomeStory.Action) -> Void

  var body: some View {
    let returning = layer.toward(.opening)
    let unfold = (1 - returning).cue(0.21, 0.87)
    let expand = (1 - returning).cue(0.24, 0.87)
    let archive = layer.toward(.agents)
    let collect = archive.cue(0, 0.47)
    let pullBack = max(time.cue(1.84, 3.04), collect) * expand
    let show = max(time.cue(2, 3.12), collect) * expand
    let offset = 176 * (1 - pullBack)
    HStack(spacing: 24) {
      page(.note) {
        let excerpt = SampleRecord.note.excerpt
        let count = Int(Double(excerpt.count) * time.cue(0.14, 1.99))
        let typed = String(excerpt.prefix(count))
        Text(typed + (count < excerpt.count ? "▏" : ""))
      } action: {
        SetupLink(title: String(localized: "去写手记")) { perform(.compose) }
        Spacer()
        Label("⌘ Return", systemImage: "checkmark.circle.fill")
          .font(.posControl).foregroundStyle(POS.posTextSuccess).opacity(time.cue(1.74, 2.18))
      }
      .opacity((1 - returning).cue(0.52, 0.89))
      .background {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .fill(.white).posFloating()
      }
      .scaleEffect(x: 0.27 + unfold * 0.73, y: 0.35 + unfold * 0.65)
      .rotationEffect(.degrees(-6 * (1 - unfold) + 5 * collect))
      .opacity(unfold.cue(0, 0.28) * (1 - collect.cue(0.47, 1)))
      .offset(x: 235 * collect, y: 12 * pullBack + 23 * collect)
      page(guide) {
        let marker = time.cue(3.04, 4.32)
        Text(guide.excerpt)
          .textRenderer(ClipHighlight(progress: marker))
      } action: {
        if guide == .file {
          SetupLink(title: String(localized: "导入资料")) { perform(.importRecords) }
        } else {
          SetupLink(title: String(localized: "设置浏览器剪藏")) { perform(.configure(.browser)) }
        }
        Spacer()
        Mark(size: 20)
      }
      .travelingPaper(.clip, to: layer.other == .agents ? .agent : nil, layer: layer)
      .offset(y: -12 + (1 - show) * 66).opacity(show)
      .rotation3DEffect(.degrees((1 - show) * -32), axis: (x: 0.3, y: 1, z: 0))
    }
    .offset(x: offset)
    .scaleEffect(1.24 - 0.24 * pullBack)
  }

  private func page<Body: View, Actions: View>(
    _ record: SampleRecord, @ViewBuilder body: () -> Body, @ViewBuilder action: () -> Actions
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        record.stamp(agent: .agent(.codex), hideIcon: record == .clip && layer.toward(.agents) > 0)
        Spacer()
        Text(record.date + "  " + record.clock).font(.posTime).foregroundStyle(Color.muted)
      }
      Text(record.headline).font(.system(size: 20, weight: .medium)).padding(.top, 22)
      body().font(.system(size: 16)).lineSpacing(6).foregroundStyle(Color.hint)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 11)
      Spacer(minLength: 6)
      Rule()
      HStack { action() }.padding(.top, 10)
    }
    .padding(23).frame(width: 328, height: 244)
  }
}

/// Reveal the selection along the actual line fragments, including wrapped text.
private struct ClipHighlight: TextRenderer {
  let progress: Double
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for (index, line) in layout.enumerated() {
      var rect = line.typographicBounds.rect
      rect.size.width *= min(1, max(0, progress * Double(layout.count) - Double(index)))
      context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color(po: 0xFFE9BC)))
      context.draw(line)
    }
  }
}

/// The choice changes the illustration only. Pairing always starts in the personal host settings.
struct SampleDevices: View {
  enum Role: CaseIterable {
    case client, host

    var title: String { self == .client ? String(localized: "连接已有主机") : String(localized: "这台 Mac 托管") }

    var explanation: String {
      switch self {
      case .client: String(localized: "查找主机，发起配对。主机确认后，选择要同步的会话来源。")
      case .host: String(localized: "在常开的 Mac 上开启托管，逐台确认接入设备和同步范围。")
      }
    }
  }

  let layer: WelcomeFrame.Layer
  private var time: TimeInterval { layer.time }
  @Binding var role: Role
  let open: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let arrival = 1 - layer.toward(.memory)
    let finish = layer.toward(.ready)
    let pullBack = arrival.cue(0.37, 0.98) * (1 - finish.cue(0.04, 0.55))
    VStack(spacing: 17) {
      HStack(spacing: 2) {
        ForEach(Role.allCases, id: \.self) { option in
          let current = option == role
          Button { role = option } label: {
            Text(option.title).font(.posReading.weight(current ? .medium : .regular))
              .foregroundStyle(current ? Color.iris : Color.hint)
              .frame(width: 145, height: 34)
              .background(.white.opacity(current ? 1 : 0), in: Capsule())
              .contentShape(Capsule())
          }.accessibilityAddTraits(current ? .isSelected : [])
        }
      }.padding(4).background(.white.opacity(0.48), in: Capsule())
        .opacity(pullBack).offset(y: -26 * (1 - pullBack))
      HStack(spacing: 0) {
        machine("laptopcomputer", title: role == .client ? String(localized: "这台 Mac") : String(localized: "另一台 Mac"), host: false)
        VStack(spacing: 13) {
          Text(String(localized: "选中的会话")).font(.posControl).foregroundStyle(Color.hint)
          transfer
          Text(String(localized: "同步示例")).font(.posControl).foregroundStyle(Color.muted)
        }.opacity(pullBack).offset(y: -16)
        machine("desktopcomputer", title: role == .host ? String(localized: "这台 Mac · 个人主机") : String(localized: "个人主机"), host: true)
          .opacity(arrival.cue(0.43, 0.91) * (1 - finish.cue(0.18, 0.68)))
          .offset(x: -128 * (1 - arrival.cue(0.25, 0.95)))
      }
      VStack(spacing: 6) {
        Text(role.explanation).font(.system(size: 15)).foregroundStyle(Color.hint)
        SetupLink(title: String(localized: "打开个人主机设置"), action: open)
      }.opacity(pullBack).offset(y: 24 * (1 - pullBack))
    }
    .animation(reduce ? nil : .smooth(duration: 0.28), value: role)
  }

  private func machine(_ symbol: String, title: String, host: Bool) -> some View {
    let active = (role == .host) == host
    return VStack(spacing: 12) {
      Image(systemName: symbol).font(.system(size: 56, weight: .light))
        .foregroundStyle(active ? Color.iris : Color.hint)
        .frame(width: 122, height: 106)
        .overlay {
          if host { Mark(size: 25).offset(y: -6).opacity(1 - layer.toward(.ready).cue(0.08, 0.27)) }
        }
        .travelingPaper(.laptop, to: !host && layer.other == .memory ? .original : nil, layer: layer)
        .accessibilityHidden(true)
      Text(title).font(.posReading.weight(.medium))
        .foregroundStyle(active ? Color.iris : Color.hint)
        .opacity((1 - layer.toward(.memory)).cue(0.53, 0.95))
    }.frame(width: 166)
      .offset(x: host ? 0 : 134 * layer.toward(.ready).cue(0, 0.58))
      .opacity(host ? 1 : 1 - layer.toward(.ready).cue(0, 0.51))
  }

  private var transfer: some View {
    ZStack {
      Capsule().fill(.white).frame(height: 3)
      ForEach(0..<3) { index in
        let start = 0.85 + Double(index) * 1.05
        let progress = time.cue(start, start + 1.65)
        Image(systemName: "doc.text.fill").font(.system(size: 15))
          .foregroundStyle(Color.iris).frame(width: 32, height: 32)
          .background(.white, in: Circle()).posFloating()
          .offset(x: 196 * (progress - 0.5))
          .opacity(progress.cue(0, 0.1) * (1 - progress.cue(0.9, 1)))
      }
      Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold))
        .foregroundStyle(Color.iris).offset(x: 104)
    }.frame(width: 210, height: 30).accessibilityHidden(true)
  }
}
