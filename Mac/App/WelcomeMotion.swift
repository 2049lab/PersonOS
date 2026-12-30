import SwiftUI

/// A turn has two live endpoints. Reversing a turn runs exactly the same paths
/// backwards. A third destination replaces the pending one, never the visible pair.
struct WelcomePlayback {
  typealias Page = WelcomeStory.Chapter
  struct Shot {
    var page: Page
    var start: TimeInterval

    func elapsed(_ now: TimeInterval) -> Double {
      min(page.duration, max(0, now - start))
    }
  }

  private var first: Shot
  private var second: Shot
  private var start: TimeInterval
  private var duration = 0.0
  private var initial = 0.0
  private var pending: Page?
  var target: Page { pending ?? second.page }

  init(page: Page = .opening, at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
    first = Shot(page: page, start: now)
    second = first
    start = now
  }

  private func progress(_ now: TimeInterval) -> Double {
    guard duration > 0 else { return 1 }
    return initial + (1 - initial) * min(1, max(0, (now - start) / duration))
  }

  private mutating func begin(_ page: Page, at now: TimeInterval) {
    first = second
    initial = 0
    start = now
    duration = first.page == .opening && page == .capture ? 1.06 : 0.88
    if abs(page.rawValue - first.page.rawValue) > 1 && first.page != .opening { duration = 0.62 }
    // Look back at complete records, without typing them again.
    let delay = page.rawValue < first.page.rawValue ? -page.duration : duration * 0.67
    second = Shot(page: page, start: now + delay)
  }

  private func resolved(_ now: TimeInterval) -> Self {
    guard let pending, now >= start + duration else { return self }
    var next = self
    next.pending = nil
    next.begin(pending, at: start + duration)
    return next
  }

  mutating func turn(to page: Page, at now: TimeInterval) {
    guard page != target else { return }
    self = resolved(now)
    let p = progress(now)
    pending = nil
    if page == second.page { return }
    if p == 1 {
      begin(page, at: now)
    } else if page == first.page {
      let old = first
      first = second
      second = old
      start = now
      initial = 1 - p
      duration = p * 0.88
    } else {
      pending = page
      initial = p
      duration = min(start + duration - now, 0.20)
      start = now
    }
  }

  /// Freeze the shot before leaving the tour to configure a real source.
  mutating func settle() {
    self = Self(page: target, at: -target.duration)
  }

  func frame(at now: TimeInterval, reduce: Bool = false) -> WelcomeFrame {
    let route = resolved(now)
    let p = route.progress(now)
    let end = reduce ? target : route.second.page
    let time = reduce ? end.duration : route.second.elapsed(now)
    let active = WelcomeFrame.Layer(page: end, time: time,
                                    other: reduce || p == 1 ? nil : route.first.page,
                                    away: reduce ? 0 : 1 - p)
    guard !reduce, p < 1 else { return WelcomeFrame(current: active) }
    return WelcomeFrame(current: active, leaving: .init(page: route.first.page,
                        time: route.first.elapsed(now), other: end, away: p))
  }
}

struct WelcomeFrame {
  typealias Page = WelcomeStory.Chapter
  struct Layer: Identifiable {
    let page: Page
    let time: TimeInterval
    let other: Page?
    /// Zero at this chapter's resting layout, one at its neighbor's.
    let away: Double
    var id: Page { page }
    func toward(_ neighbor: Page) -> Double { other == neighbor ? away : 0 }
    var direction: Double { (other?.rawValue ?? 0) > page.rawValue ? 1 : -1 }
    var jump: Bool {
      guard let other, abs(page.rawValue - other.rawValue) > 1 else { return false }
      let pair: Set<Page> = [page, other]
      return pair != [.opening, .agents] && pair != [.opening, .cloud]
    }
  }

  let current: Layer
  var leaving: Layer?
  var layers: [Layer] { leaving.map { [$0, current] } ?? [current] }
  func cursor(in chapters: [Page]) -> Double {
    let destination = Double(chapters.firstIndex(of: current.page) ?? 0)
    guard let leaving, let origin = chapters.firstIndex(of: leaving.page) else { return destination }
    return destination + (Double(origin) - destination) * current.away.cue(0, 1)
  }
}

/// Window-relative poses for the same sheet of paper. Text always lays out at
/// its final width. Only the paper's outline stretches between aspect ratios.
struct WelcomePaper {
  let x, y, width, height: Double
  var radius = 22.0
  static let clip = Self(x: 176, y: -12, width: 328, height: 244)
  static let agent = Self(x: 0, y: 54.5, width: 684, height: 184)
  static let folder = Self(x: 113, y: 0, width: 472, height: 296)
  static let cloud = Self(x: 0, y: 49.5, width: 672, height: 191)
  static let original = Self(x: 126, y: 0, width: 358, height: 254)
  static let laptop = Self(x: -188, y: -20, width: 122, height: 106, radius: 24)
  static func entry(_ record: SampleRecord) -> Self {
    Self(x: record.column, y: 47.5, width: 222, height: 180, radius: 19)
  }

  func moving(to other: Self, by p: Double) -> Self {
    Self(x: x + (other.x - x) * p, y: y + (other.y - y) * p,
         width: width + (other.width - width) * p, height: height + (other.height - height) * p,
         radius: radius + (other.radius - radius) * p)
  }
}

extension View {
  /// Both endpoints share the same path and hand over one shadow at the midpoint.
  func travelingPaper(_ home: WelcomePaper, to other: WelcomePaper?, layer: WelcomeFrame.Layer) -> some View {
    let t = other == nil ? 0 : layer.away
    let p = t.cue(0.08, 0.92)
    let rect = home.moving(to: other ?? home, by: p)
    let drawsPaper = t < 0.5 || (t == 0.5 && layer.direction > 0)
    return self
      .frame(width: home.width, height: home.height)
      .scaleEffect(min(rect.width / home.width, rect.height / home.height, 1))
      .offset(y: -layer.direction * 16 * p)
      .opacity(1 - t.cue(0.08, 0.51))
      .background {
        if drawsPaper {
          RoundedRectangle(cornerRadius: rect.radius, style: .continuous)
            .fill(.white).frame(width: rect.width, height: rect.height).posFloating()
        }
      }
      .offset(x: rect.x - home.x, y: rect.y - home.y - 18 * sin(.pi * p))
  }
}

/// Keep a visual handle on each sheet while its labels change. These are the
/// badges from the two actual records, with a short arc between their slots.
struct WelcomeBadge: View {
  let start: WelcomeStory.Chapter
  let progress: Double
  let story: WelcomeStory

  private struct Slot {
    let x, y, size: Double
  }

  var body: some View {
    let agent = Slot(x: -36, y: 14, size: 26)
    let folder = Slot(x: -75, y: -98, size: 44)
    switch start {
    case .capture:
      flight(from: Slot(x: 49, y: -97, size: 28), to: agent, center: .init(x: 88, y: 4)) {
        SampleRecord.clip.icon(agent: story.agent)
      } destination: {
        Connector.agent(story.agent).icon(size: 26)
      }
    case .agents:
      flight(from: agent, to: folder, center: .init(x: 50, y: 0)) {
        Connector.agent(story.agent).icon(size: 26)
      } destination: {
        story.local.item.icon(size: 44)
      }
    case .local:
      if let app = story.cloud {
        flight(from: folder, to: Slot(x: -295, y: -3, size: 32), center: .init(x: 12, y: 0)) {
          story.local.item.icon(size: 44)
        } destination: {
          app.marketIcon(size: 32)
        }
      }
    case .memory:
      let t = progress.cue(0.1, 0.81)
      story.original.icon(agent: story.agent)
        .scaleEffect(1 + 0.76 * sin(.pi * t) - 0.46 * t)
        .offset(x: -14 - 174 * t, y: -88 + 65 * t - 8 * sin(.pi * t))
        .opacity(1 - t.cue(0.86, 1))
    default: EmptyView()
    }
  }

  private func flight<Source: View, Destination: View>(
    from a: Slot, to b: Slot, center: CGPoint,
    @ViewBuilder source: () -> Source, @ViewBuilder destination: () -> Destination
  ) -> some View {
    let t = progress.cue(0.07, 0.9)
    let lift = pow(sin(.pi * t), 2)
    let x = a.x + (b.x - a.x) * t
    let y = a.y + (b.y - a.y) * t
    let size = a.size + (b.size - a.size) * t + 38 * lift
    let turn = progress.cue(0.33, 0.59)
    return ZStack {
      source().scaleEffect(size / a.size).opacity(1 - turn)
      destination().scaleEffect(size / b.size).opacity(turn)
    }
    .rotation3DEffect(.degrees(-25 * sin(2 * .pi * turn)), axis: (x: 0, y: 1, z: 0))
    .shadow(color: .ink.opacity(0.12 * lift), radius: 9, y: 7)
    .offset(x: x + lift * (center.x - x), y: y + lift * (center.y - y))
  }
}
