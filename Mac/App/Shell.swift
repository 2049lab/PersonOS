import AppKit
import SwiftUI

extension Color {
  init(po n: Int) {
    self.init(
      .sRGB, red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255,
      blue: Double(n & 255) / 255)
  }
  static let ink = POS.posTextMain
  static let muted = POS.posTextMuted
  static let hint = POS.posTextSecond
  static let line = POS.posLineLight
  static let soft = POS.posSurfaceSubtle
  static let lavender = POS.posSurfaceWash
  static let iris = POS.posTextAccent
}
struct Mark: View {
  var size: CGFloat = 32
  var inverse = false

  // Template rendering lets the menu bar adjust to the wallpaper and selection.
  static let menuImage: NSImage? = {
    let image = NSImage(named: "PersonMark")?.copy() as? NSImage
    image?.size = NSSize(width: 18, height: 18)
    image?.isTemplate = true
    image?.accessibilityDescription = "PersonOS"
    return image
  }()

  var body: some View {
    Image("PersonMark").renderingMode(inverse ? .template : .original)
      .resizable().frame(width: size, height: size).foregroundStyle(.white)
      .accessibilityHidden(true)
  }
}
struct PersonWord: View {
  var height: CGFloat = 18
  var body: some View {
    Image("PersonWord").resizable().scaledToFit()
      .frame(width: height * 588 / 114, height: height)
      .accessibilityLabel("PersonOS")
  }
}
struct Rule: View { var body: some View { Color.line.frame(height: 1) } }
struct POIcon: View {
  let icon: String
  var fill: Color = .soft
  var size: CGFloat = 44
  var body: some View {
    Image(systemName: icon).font(.system(size: size * 0.45)).frame(width: size, height: size)
      .background(fill, in: RoundedRectangle(cornerRadius: size * 0.29))
  }
}
struct POShell: View {
  @ObservedObject var m: PersonModel
  @AppStorage("compactSidebar") private var compact = true
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hovered: SectionID?
  @State private var hoverBrand = false
  @ObservedObject private var pa: PASettings
  private var desk: PicoDesk { m.desk }

  init(m: PersonModel) {
    self.m = m
    self.pa = m.replies
  }

  var body: some View {
    Group {
      if let stage = m.setupStage {
        AgentSetupView(m: m, sync: m.agents, stage: stage)
      } else {
        workspace
      }
    }.scrollIndicators(.never).task { m.agents.start(m) }
      .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
      .preferredColorScheme(.light).ignoresSafeArea(.container, edges: .top)
  }
  private var workspace: some View {
    HStack(spacing: POS.posSpace16) {
      if m.collapsed {
        POSIconButton(symbol: "sidebar.left", label: "显示侧边栏") { m.collapsed = false }
          .frame(maxHeight: .infinity, alignment: .top).padding(.top, POS.posSpace8)
      } else {
        sidebar.frame(width: compact ? POS.posSizeRail : POS.posSizeSidebar)
          .padding(.bottom, POS.posSpace16)
          .transition(.move(edge: .leading).combined(with: .opacity))
      }

      VStack(spacing: 0) {
        if m.page == .settings {
          POSPageHeader(m.page.rawValue, actions: {}).padding(.bottom, POS.posSpace12)
        }
        if m.page == .timeline || m.page == .memory {
          page
        } else {
          page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        WorkspaceActions(m: m)
      }
      .padding(.bottom, POS.posSpace16)
    }
    .padding(.top, POS.posSizeTitlebar)
    .padding(.leading, POS.posSpace12).padding(.trailing, POS.posSpace20)
    .environmentObject(pa)
    .onReceive(m.cloud.$sessionID.dropFirst()) { _ in
      guard pa.active != nil else { return }
      desk.resetReads()
    }
    .onChange(of: pa.revision) { _, _ in
      desk.resetReads()
      if desk.pending != nil { desk.cancel() }
    }
    .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
    .background { POSBackdrop() }
    .ignoresSafeArea(.container, edges: .top)
    .overlay(alignment: .bottom) {
      if !m.feedback.isEmpty {
        Text(m.feedback).font(.posControl).foregroundStyle(.white).padding(
          .horizontal, 22
        ).padding(.vertical, 12).background(Color.ink, in: Capsule()).shadow(radius: 6).padding(
          .bottom, 24
        ).allowsHitTesting(false)
      }
    }
    .disabled(m.detail?.inGallery == true)
    .accessibilityHidden(m.detail?.inGallery == true)
    .overlay {
      if let viewed = m.detail, viewed.inGallery {
        MediaViewer(m: m, event: viewed)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .ignoresSafeArea()
          .transition(reduce ? .identity : .opacity.combined(with: .scale(scale: 0.975)))
      }
    }
    .animation(reduce ? nil : .smooth(duration: POS.posDurationSlide), value: m.detail?.inGallery == true)
    .sheet(
      item: Binding(
        get: { m.detail?.inGallery == true ? nil : m.detail },
        set: { item in
          if m.detail?.inGallery != true { m.detail = item }
        })
    ) { e in
      if e.kind == .session { SessionOriginal(m: m, event: e).preferredColorScheme(.light) }
      else { OriginalView(m: m, e: e).preferredColorScheme(.light) }
    }
    .sheet(item: $m.questionStory) { ref in
      QuestionStoryView(reference: ref, model: m)
    }
    .alert(
      "PersonOS", isPresented: Binding(get: { !m.error.isEmpty }, set: { if !$0 { m.error = "" } })
    ) {
      Button("好") { m.error = "" }
    } message: {
      Text(m.error)
    }
    .frame(minWidth: 1000, minHeight: 650)
    .preferredColorScheme(.light)
  }
  @ViewBuilder private var page: some View {
    switch m.page {
    case .timeline: Timeline(m: m)
    case .insights: DecisionWorkspace(model: m.timeStories, open: m.open)
    case .memory:
      InsightsMemoryView(
        m: m, file: m.memory, search: { await LocalStore.shared.evidence($0) }, open: m.open)
    case .sources, .settings, .access: ControlCenterView(m: m).id(m.page)
    }
  }
  private func resizeSidebar() {
    withAnimation(reduce ? nil : .smooth(duration: POS.posDurationSlide)) { compact.toggle() }
  }

  private var sidebar: some View {
    VStack(spacing: POS.posSpace12) {
      VStack(spacing: POS.posSpace8) {
        Button(action: resizeSidebar) {
          HStack(spacing: POS.posSpace8) {
            if compact && hoverBrand {
              Image(systemName: "sidebar.left").font(.posSection)
            } else {
              Mark(size: compact ? POS.posSpace24 : POS.posSpace20)
            }
            if !compact {
              PersonWord(height: 15)
              Spacer(minLength: 0)
              Image(systemName: "sidebar.left").font(.posControl)
                .foregroundStyle(hoverBrand ? Color.ink : Color.hint)
            }
          }
          .padding(.horizontal, compact ? 0 : POS.posSpace12)
          .frame(maxWidth: .infinity).frame(height: POS.posSizeTile)
          .foregroundStyle(Color.ink)
          .background(POS.posTextMain.opacity(hoverBrand ? 0.045 : 0),
                      in: RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous))
          .contentShape(Rectangle())
        }.help(compact ? "展开侧边栏" : "使用窄栏").accessibilityLabel("切换侧边栏宽度")
          .onHover { hoverBrand = $0 }
        nav(.timeline)
        nav(.memory)
        nav(.insights)
        nav(.sources)
      }.railGroup()
      Spacer(minLength: POS.posSpace12)
      VStack(spacing: POS.posSpace8) {
        Button { m.lockNow?() } label: {
          HStack(spacing: 10) {
            Image(systemName: "lock").font(.system(size: POS.posSizeSymbol)).frame(width: 20, height: 20)
            if !compact { Text("立即锁定").font(.posBody).fixedSize() }
          }
          .padding(.horizontal, compact ? 0 : POS.posSpace12)
          .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
          .frame(height: POS.posSizeTile).foregroundStyle(Color.hint).contentShape(Rectangle())
        }.help("立即锁定  ⌘ L").accessibilityLabel("立即锁定")
        nav(.access)
        nav(.settings)
      }.railGroup()
    }
    .posSelectionTrack(raised: true)
    .buttonStyle(POSNavigationButton())
    .contextMenu {
      Button(compact ? "展开侧边栏" : "使用窄栏", action: resizeSidebar)
      Button("隐藏侧边栏") { m.collapsed = true }
    }
  }

  private func nav(_ id: SectionID) -> some View {
    let selected = m.page == id
    let title = id.rawValue
    let shape = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
    return Button {
      if id == .settings { m.settingsKey = 0 }
      m.route(id)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: id.icon)
          .font(.system(size: POS.posSizeSymbol, weight: .regular))
          .frame(width: 20, height: 20)
        if !compact { Text(title).font(.posBody).lineLimit(1).fixedSize() }
      }
      .foregroundStyle(selected || hovered == id ? Color.ink : Color.hint)
      .padding(.horizontal, compact ? 0 : POS.posSpace12)
      .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
      .frame(height: POS.posSizeTile)
      .background(shape.fill(POS.posTextMain.opacity(!selected && hovered == id ? 0.045 : 0)))
      .contentShape(shape)
      .posSelectionAnchor(selected)
    }
    .onHover { over in
      if over { hovered = id } else if hovered == id { hovered = nil }
    }
    .accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
    .help(id == .insights ? "洞察  ⌘ 2" : id.rawValue)
  }
}

private extension View {
  func railGroup() -> some View {
    padding(.horizontal, POS.posSpace8).padding(.vertical, POS.posSpace4)
  }
}
