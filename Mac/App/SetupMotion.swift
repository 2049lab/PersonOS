import SwiftUI

/// A finite shot clock. Each composition can also render its final frame without motion.
struct SetupShot<Content: View>: View {
  let duration: TimeInterval
  @ViewBuilder let content: (TimeInterval) -> Content
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var start = Date()
  @State private var finished = false

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 60.0, paused: reduce || finished)) { tick in
      content(reduce || finished ? duration : max(0, min(duration, tick.date.timeIntervalSince(start))))
    }
    .task(id: reduce) {
      guard !reduce else { return }
      start = Date()
      finished = false
      do { try await Task.sleep(for: .seconds(duration)) } catch { return }
      finished = true
    }
  }
}

/// A single background outlives the chapter shots. A new turn starts at the visible
/// position, including when several progress dots are clicked in quick succession.
struct SetupFlow {
  private var start: TimeInterval = 0
  private var origin = 0.0
  private var destination = 0.0
  private var previousWarmth = 1.0
  private var warmth = 1.0
  private var chapter = WelcomeStory.Chapter.opening

  struct Position {
    var phase: Double
    var warm: Double
    var shift: Double
  }

  init(chapter: WelcomeStory.Chapter = .opening) {
    self.chapter = chapter
    warmth = Self.color(for: chapter)
    previousWarmth = warmth
  }

  private static func color(for page: WelcomeStory.Chapter) -> Double {
    switch page {
    case .opening, .capture, .local, .devices, .ready: 1
    case .agents, .cloud, .timeline, .memory: 0
    }
  }

  mutating func turn(to page: WelcomeStory.Chapter, at time: TimeInterval) {
    let current = position(at: time)
    origin = current.phase
    previousWarmth = current.warm
    initialShift = current.shift
    destination = origin + (page.rawValue > chapter.rawValue ? 1 : -1)
    warmth = Self.color(for: page)
    chapter = page
    start = time
  }

  private var initialShift = 0.0

  func position(at time: TimeInterval) -> Position {
    let progress = time.cue(start, start + 1.32)
    let distance = destination - origin
    return Position(
      phase: origin + distance * progress,
      warm: previousWarmth + (warmth - previousWarmth) * progress,
      shift: initialShift * (1 - progress) + 0.115 * distance * sin(.pi * progress))
  }
}

struct WelcomeBackdrop: View {
  let chapter: WelcomeStory.Chapter
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var start = Date()
  @State private var flow: SetupFlow

  init(chapter: WelcomeStory.Chapter) {
    self.chapter = chapter
    _flow = State(initialValue: SetupFlow(chapter: chapter))
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30.0, paused: reduce)) { tick in
      let time = reduce ? 0 : tick.date.timeIntervalSince(start)
      let position = (reduce ? SetupFlow(chapter: chapter) : flow).position(at: time)
      SetupWash(time: time, position: position)
    }
    .onChange(of: chapter) { _, page in flow.turn(to: page, at: Date().timeIntervalSince(start)) }
    .transaction { $0.animation = nil }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

/// Independent orbits keep the wash moving after a shot settles. The white veil
/// anchors the title and controls throughout both warm and cool chapters.
struct SetupWash: View {
  let time: TimeInterval
  let position: SetupFlow.Position

  var body: some View {
    let phase = 1.38 * position.phase
    let glow = POS.posScaleMid.mix(with: Color(po: 0xFF956D), by: position.warm)
    let amber = UnitPoint(x: 0.35 + 0.16 * sin(0.37 * time + phase) + position.shift,
                          y: 0.39 + 0.14 * sin(0.29 * time + phase + 0.3))
    let sky = UnitPoint(x: 0.82 + 0.15 * cos(0.32 * time + phase * 0.8) + position.shift * 0.7,
                        y: 0.22 + 0.16 * sin(0.39 * time - phase))
    let mist = UnitPoint(x: 0.67 + 0.2 * sin(0.27 * time - phase + 0.65) + position.shift * 0.55,
                         y: 0.57 + 0.13 * cos(0.41 * time + phase))
    ZStack {
      Color(po: 0xFAFAFC)
      RadialGradient(colors: [glow.opacity(0.46), .clear], center: amber,
                     startRadius: 0, endRadius: 345 + 34 * sin(0.35 * time + phase))
      RadialGradient(colors: [POS.posSurfaceSky, .clear], center: sky, startRadius: 0, endRadius: 410)
      RadialGradient(colors: [POS.posSurfaceMist.opacity(0.88), .clear], center: mist,
                     startRadius: 0, endRadius: 305 + 40 * sin(0.32 * time - phase))
      LinearGradient(colors: [.clear, .white.opacity(0.94)], startPoint: .center, endPoint: .bottom)
    }
  }
}

extension TimeInterval {
  /// Ease in and out between two cuts on the shot's local timeline.
  func cue(_ from: Double, _ to: Double) -> Double {
    let t = min(1, max(0, (self - from) / (to - from)))
    return t * t * (3 - 2 * t)
  }
}

/// Paired bursts of folded paper. The deterministic paths keep a piece's spin and color
/// stable across redraws, including when the underlying progress changes.
struct PaperBurst: View {
  static let duration = 3.4
  let time: TimeInterval

  var body: some View {
    Canvas { context, size in
      guard time < Self.duration else { return }
      let colors = [Color(po: 0xF6451F), Color(po: 0xFFAE49), POS.posScaleHigh,
                    POS.posMarkerVideo, Color(po: 0xFF8270)]
      for i in 0..<116 {
        let age = time - Double(i % 13) * 0.018
        guard age > 0 else { continue }
        let side = i.isMultiple(of: 2) ? 1.0 : -1.0
        let speed = 36 + Double(i * 71 % 455)
        let lift = 430 + Double(i * 139 % 315)
        let wind = 12 * sin(5 * age + Double(i))
        let x = size.width / 2 + side * (speed * (1 - exp(-1.65 * age)) - 18) + wind
        let y = size.height * 0.48 - lift * age + 335 * age * age
        guard y > -12, y < size.height + 12 else { continue }
        var piece = context
        piece.opacity = 1 - age.cue(1.45, 2.8)
        piece.translateBy(x: x, y: y)
        piece.rotate(by: .radians(Double(i) + side * age * Double(4 + i % 7)))
        let width = 1.2 + 4.8 * abs(cos(8 * age + Double(i)))
        let rect = CGRect(x: -width / 2, y: -5, width: width, height: i % 3 == 0 ? 6 : 11)
        piece.fill(Path(roundedRect: rect, cornerRadius: 1.4), with: .color(colors[i % colors.count]))
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

/// Warm glass keeps the label quiet. The arrow carries the mark's orange.
struct SetupButtonStyle: ButtonStyle {
  enum Kind { case plain, primary, secondary }
  let kind: Kind
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let pressed = configuration.isPressed
    return Group {
      switch kind {
      case .plain: configuration.label
      case .primary: primary(configuration.label, pressed: pressed)
      case .secondary:
        configuration.label.font(.system(size: 15, weight: .medium)).foregroundStyle(Color.hint)
          .padding(.horizontal, 22).frame(height: 46)
          .background(.white.opacity(opaque ? 1 : 0.87), in: Capsule())
          .overlay(Capsule().strokeBorder(Color.ink.opacity(0.07), lineWidth: 0.75))
          .contentShape(Capsule())
      }
    }
    .opacity(enabled ? (pressed ? 0.88 : 1) : 0.57)
    .scaleEffect(reduce || !enabled ? 1 : (pressed ? 0.97 : hovered ? 1.02 : 1))
    .animation(reduce ? nil : .smooth(duration: POS.posDurationChange), value: hovered)
    .animation(reduce ? nil : .easeOut(duration: POS.posDurationPress), value: pressed)
    .onHover { hovered = $0 }
  }

  private func primary(_ label: Configuration.Label, pressed: Bool) -> some View {
    let orange = Color(po: 0xF6451F)
    return HStack(spacing: 14) {
      label
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(enabled ? Color(po: 0x552E22) : Color.muted)
      Image(systemName: "arrow.right")
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white).frame(width: 30, height: 30)
        .background((enabled ? orange : Color.muted).gradient, in: Circle())
        .shadow(color: orange.opacity(enabled ? 0.19 : 0), radius: 4, y: 2)
        .offset(x: !reduce && hovered && !pressed ? 1.5 : 0)
        .accessibilityHidden(true)
    }
    .padding(.leading, 20).padding(.trailing, 8).frame(height: 46)
    .background {
      Capsule().fill(LinearGradient(
        colors: [.white.opacity(opaque ? 1 : 0.94), Color(po: 0xFFEADD).opacity(opaque ? 1 : 0.82)],
        startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(Capsule().strokeBorder(.white.opacity(0.91), lineWidth: 1))
        .overlay(Capsule().stroke(orange.opacity(hovered ? 0.28 : 0.12), lineWidth: 0.6))
        .shadow(color: orange.opacity(hovered ? 0.19 : 0.11), radius: pressed ? 3 : 10, y: pressed ? 1 : 5)
    }
    .contentShape(Capsule())
  }
}
