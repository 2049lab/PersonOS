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
  @State private var hoverBrand = false
  private let pa: PASettings
  @ObservedObject private var personalHost: PersonalHostGateway
  private var remote: Bool { personalHost.remoteView && (personalHost.browsing || personalHost.config.hosting) && (m.page == .timeline || m.page == .memory) }

  init(m: PersonModel) {
    self.m = m
    self.pa = m.analysisSettings
    self.personalHost = m.localAccess.personalHost
  }

  var body: some View {
    workspace
      .disabled(m.setupStage != nil)
      .accessibilityHidden(m.setupStage != nil)
      .overlay {
        if m.setupStage != nil {
          Rectangle().fill(.regularMaterial).ignoresSafeArea()
        }
      }
      .scrollIndicators(.never).task { m.agents.start(m) }
      .task(id: readingScope) {
        guard !Task.isCancelled else { return }
        guard readingScope != nil else { m.sessionReadingStore.clear(); return }
        await m.sessionReadingStore.observe(m)
      }
      .task(id: connectorScope) {
        guard !Task.isCancelled else { return }
        guard connectorScope != nil else { m.timelineContext.clear(); return }
        await m.timelineContext.observe(m)
      }
      .onChange(of: personalHost.remoteView) { _, remote in
        if remote && personalHost.browsing { m.timeStories.conceal() }
        else if !remote && m.canPresent { m.reload() }
      }
      .sheet(isPresented: $personalHost.presenting) {
        PersonalHostSettings(personalHost: personalHost, sync: m.agents) {
          m.route(.timeline)
        }
      }
      .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
      .preferredColorScheme(.light).ignoresSafeArea(.container, edges: .top)
  }
  private var readingScope: Int? {
    !remote && m.page == .memory ? m.revision : nil
  }
  // Keep the same observation when the chart opens a connector day.
  private var connectorScope: Int? {
    if !remote, m.page == .timeline, m.timelineSource != nil { return m.revision }
    return readingScope
  }
  private var localTimeline: Bool { m.page == .timeline && !remote }

  private var workspace: some View {
    HStack(spacing: POS.posSpace16) {
      if m.collapsed {
        POSIconButton(symbol: "sidebar.left", label: String(localized: "显示侧边栏")) { m.collapsed = false }
          .frame(maxHeight: .infinity, alignment: .top).padding(.top, POS.posSpace8)
      } else {
        sidebar.frame(width: compact ? POS.posSizeRail : POS.posSizeSidebar)
          .padding(.bottom, POS.posSpace16)
          .transition(.move(edge: .leading).combined(with: .opacity))
      }

      VStack(spacing: 0) {
        if m.page == .settings {
          POSPageHeader(m.page.title, actions: {}).padding(.bottom, POS.posSpace12)
        }
        if remote {
          PersonalHostReader(personalHost: personalHost, memory: m.page == .memory).id(m.page)
        } else if m.page == .timeline || m.page == .memory {
          page
        } else {
          page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
      }
      .padding(.top, localTimeline ? 0 : POS.posSpace20)
      .padding(.bottom, POS.posSpace16)
    }
    .padding(.top, POS.posSizeTitlebar)
    .padding(.leading, POS.posSpace12).padding(.trailing, POS.posSpace20)
    .overlay(alignment: .topTrailing) {
      if !localTimeline {
        WorkspaceSearch(m: m, localTimeline: false)
          .padding(.trailing, POS.posSpace20).padding(.top, POS.posSpace12)
      }
    }
    .environmentObject(pa)
    .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
    .background { POSBackdrop() }
    .ignoresSafeArea(.container, edges: .top)
    .overlay(alignment: .bottom) {
      if m.archiveIssue != nil {
        ArchiveRecoveryBar(model: m)
      } else if !m.feedback.isEmpty {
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
    .sheet(item: $m.wechatDetail) { hit in
      WeChatSearchDetail(hit: hit, link: m.wechat).preferredColorScheme(.light)
    }
    .sheet(isPresented: $m.showImport) { ImportCenter(m: m).preferredColorScheme(.light) }
    .alert(
      "PersonOS", isPresented: Binding(get: { !m.error.isEmpty }, set: { if !$0 { m.error = "" } })
    ) {
      Button(String(localized: "好")) { m.error = "" }
    } message: {
      Text(m.error)
    }
    .frame(minWidth: 1000, minHeight: 650)
    .preferredColorScheme(.light)
  }
  @ViewBuilder private var page: some View {
    switch m.page {
    case .timeline: Timeline(m: m)
    case .memory:
      InsightsMemoryView(
        m: m, file: m.memory, search: { await LocalStore.shared.evidence($0) }, open: m.open)
    case .sources, .audit, .settings: ControlCenterView(m: m).id(m.page)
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
        }.help(compact ? String(localized: "展开侧边栏") : String(localized: "使用窄栏")).accessibilityLabel(String(localized: "切换侧边栏宽度"))
          .onHover { hoverBrand = $0 }
        nav(.timeline, help: String(localized: "时间线  ⌘ 1"))
        nav(.memory, help: String(localized: "记忆  ⌘ 2"))
        if personalHost.browsing || personalHost.config.hosting {
          SidebarItem(title: String(localized: "个人主机"), icon: "desktopcomputer", compact: compact, selected: remote) {
            if remote { personalHost.presenting = true }
            else { personalHost.remoteView = true; m.route(.timeline) }
          }.help(remote ? String(localized: "管理个人主机") : String(localized: "查看主机资料"))
        }
        ConnectorSidebarItem(compact: compact, selected: m.page == .sources) { m.route(.sources) }
        AuditSidebarItem(access: m.localAccess, compact: compact, selected: m.page == .audit) {
          m.route(.audit)
        }
      }.railGroup()
      Spacer(minLength: POS.posSpace12)
      VStack(spacing: POS.posSpace8) {
        SidebarItem(title: String(localized: "立即锁定"), icon: "lock", compact: compact, selected: false) { m.lockNow?() }
          .help(String(localized: "立即锁定  ⌘ L"))
        nav(.settings, help: String(localized: "设置  ⌘ ,"))
      }.railGroup()
    }
    .posSelectionTrack(raised: true)
    .buttonStyle(POSNavigationButton())
    .contextMenu {
      Button(compact ? String(localized: "展开侧边栏") : String(localized: "使用窄栏"), action: resizeSidebar)
      Button(String(localized: "隐藏侧边栏")) { m.collapsed = true }
    }
  }

  private func nav(_ id: SectionID, help: String? = nil) -> some View {
    SidebarItem(title: id.title, icon: id.icon, compact: compact, selected: m.page == id && !remote) {
      if id == .settings { m.openSettings(.general) }
      else { m.route(id) }
    }.help(help ?? id.title)
  }
}

private struct AuditSidebarItem: View {
  @ObservedObject var access: LocalAccess
  let compact: Bool
  let selected: Bool
  let action: () -> Void

  var body: some View {
    let section = SectionID.audit
    let count = access.pendingReviews.count
    let status = count > 0 ? String(localized: "\(count.formatted()) 条待审批") : ""
    SidebarItem(title: section.title, icon: section.icon, compact: compact, selected: selected, action: action)
      .overlay(alignment: compact ? .topTrailing : .trailing) {
        if count > 0 {
          Group {
            if compact {
              Circle().fill(POS.posTextAccent)
                .frame(width: POS.posSpace8, height: POS.posSpace8)
                .padding(POS.posSpace4)
            } else {
              Text(count.formatted()).font(.posMeta.monospacedDigit()).foregroundStyle(POS.posTextAccent)
                .padding(.horizontal, POS.posSpace4)
                .frame(minWidth: POS.posSpace20, minHeight: POS.posSpace20)
                .background(POS.posSurfaceWash, in: Capsule())
                .padding(.trailing, POS.posSpace12)
            }
          }.allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .accessibilityValue(status)
      .help(count > 0 ? section.title + " · " + status : section.title)
  }
}

private struct ConnectorSidebarItem: View {
  @ObservedObject private var hub = HubStore.shared
  let compact: Bool
  let selected: Bool
  let action: () -> Void

  var body: some View {
    let section = SectionID.sources
    let unread = hub.unseenUpdateCount
    let status = unread > 0 ? String(localized: "\(unread.formatted()) 个插件有更新") : ""
    SidebarItem(title: section.title, icon: section.icon, compact: compact, selected: selected, action: action)
      .overlay(alignment: compact ? .topTrailing : .trailing) {
        if unread > 0 {
          Circle().fill(Color.iris).frame(width: 7, height: 7)
            .padding(.top, compact ? POS.posSpace4 : 0)
            .padding(.trailing, compact ? POS.posSpace4 : POS.posSpace12)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .accessibilityValue(status)
      .help(unread > 0 ? section.title + " · " + status : section.title)
  }
}

private struct SidebarItem: View {
  let title: String
  let icon: String
  let compact: Bool
  let selected: Bool
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: icon)
          .font(.system(size: POS.posSizeSymbol, weight: .regular))
          .frame(width: POS.posSpace20, height: POS.posSpace20)
        if !compact { Text(title).font(.posBody).lineLimit(1).fixedSize() }
      }
      .foregroundStyle(selected || hovered ? Color.ink : Color.hint)
      .padding(.horizontal, compact ? 0 : POS.posSpace12)
      .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
      .frame(height: POS.posSizeTile)
      .background(shape.fill(POS.posTextMain.opacity(!selected && hovered ? 0.045 : 0)))
      .contentShape(shape)
      .posSelectionAnchor(selected)
    }
    .onHover { hovered = $0 }
    .accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private extension View {
  func railGroup() -> some View {
    padding(.horizontal, POS.posSpace8).padding(.vertical, POS.posSpace4)
  }
}
