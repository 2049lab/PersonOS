import SwiftUI

extension EnvironmentValues {
  @Entry var posPrimaryColors = (label: POS.posTextInverse, fill: POS.posSurfaceSelected)
}

struct POSChoice: ButtonStyle {
  @Environment(\.posPrimaryColors) private var colors
  var primary = false
  var danger = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous)
    configuration.label.font(.posControl)
      .foregroundStyle(primary && !danger ? colors.label : primary ? POS.posTextInverse : POS.posTextMain)
      .padding(.horizontal, POS.posSpace16).frame(minHeight: POS.posSizeButton)
      .background(danger ? POS.posTextDanger : primary ? colors.fill : POS.posSurfacePaper, in: shape)
      .overlay(shape.strokeBorder(primary ? .clear : POS.posLineLight, lineWidth: 0.75))
      .overlay(shape.fill(POS.posTextMain.opacity(hover && !primary ? 0.04 : 0)).allowsHitTesting(false))
      .opacity(enabled ? (configuration.isPressed ? 0.68 : hover && primary ? 0.88 : 1) : 0.4)
      .animation(reduce ? nil : .easeOut(duration: POS.posDurationPress), value: hover)
      .onHover { hover = $0 }
      .contentShape(shape)
  }
}

struct POSIconButton: View {
  let symbol: String
  let label: String
  var filled = false
  let run: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: run) {
      Image(systemName: symbol).font(.system(size: POS.posSizeIcon, weight: .regular))
        .foregroundStyle(hover ? POS.posTextMain : POS.posTextSecond)
        .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
        .background(
          hover ? POS.posTextMain.opacity(0.07) : (filled ? POS.posSurfacePaper.opacity(0.78) : .clear), in: RoundedRectangle(cornerRadius: POS.posRadiusSmall)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityLabel(label).help(label)
  }
}

/// A selection determines the adjacent detail. Both belong to one surface.
struct POSSplitView<Directory: View, Detail: View>: View {
  var showsDirectory = true
  @ViewBuilder let directory: () -> Directory
  @ViewBuilder let detail: () -> Detail

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      if showsDirectory {
        directory()
          .padding(.horizontal, POS.posSpace12)
          .padding(.top, POS.posSpace20)
          .padding(.bottom, POS.posSpace12)
          .frame(width: POS.posSizeDirectory)
          .frame(maxHeight: .infinity, alignment: .top)
        POS.posLineLight.frame(width: 1)
      }
      detail().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(POS.posSpace24)
    }.posCanvas()
  }
}

struct POSDirectoryRows<Rows: View>: View {
  @ViewBuilder let rows: () -> Rows

  var body: some View {
    ScrollView {
      LazyVStack(spacing: POS.posSpace4) { rows() }
        .posSelectionTrack()
    }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
  }
}

struct POSValueMenu: View {
  let label: String
  let choices: [String]
  let current: String
  let select: (Int) -> Void

  var body: some View {
    Menu {
      ForEach(choices.indices, id: \.self) { i in
        Button { select(i) } label: {
          if choices[i] == current { Label(choices[i], systemImage: "checkmark") }
          else { Text(choices[i]) }
        }
      }
    } label: {
      HStack(spacing: POS.posSpace8) {
        Text(current)
        Image(systemName: "chevron.up.chevron.down").font(.posMeta)
      }
    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(POSChoice()).fixedSize()
      .accessibilityLabel(label).accessibilityValue(current)
  }
}

/// Rows own their actions. The group owns the inset, material and separators.
struct POSFormGroup<Rows: View>: View {
  @ViewBuilder let rows: () -> Rows

  var body: some View {
    VStack(spacing: 0) {
      Group(subviews: rows()) { items in
        ForEach(items) { item in
          if item.id != items.first?.id { Rule() }
          item.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, POS.posSpace16)
    .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusCard, style: .continuous))
  }
}

struct POSFormRow<Accessory: View>: View {
  let title: String
  let icon: String
  @ViewBuilder let accessory: () -> Accessory

  var body: some View {
    HStack(spacing: POS.posSpace12) {
      Image(systemName: icon).font(.posTitle).foregroundStyle(Color.hint)
        .frame(width: POS.posSpace20).accessibilityHidden(true)
      Text(title)
      Spacer(minLength: POS.posSpace4)
      accessory()
    }.font(.posControl).frame(minHeight: POS.posSizeRow).contentShape(Rectangle())
  }
}

struct POSNavigationRow: View {
  let title: String
  let icon: String
  var value = ""
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      POSFormRow(title: title, icon: icon) {
        if !value.isEmpty { Text(value).foregroundStyle(Color.hint) }
        Image(systemName: "chevron.right").font(.posMeta).foregroundStyle(Color.muted)
      }.foregroundStyle(hovered ? Color.iris : Color.ink)
    }.buttonStyle(.plain).onHover { hovered = $0 }
  }
}

/// The indicator owns motion. Pressing a destination never changes its label opacity.
struct POSNavigationButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private struct POSSelectedBounds: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = nextValue() ?? value
  }
}

private struct POSSelectionIndicator: View {
  let rect: CGRect
  let raised: Bool
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let still = reduce
    let narrowest: CGFloat = raised ? (rect.width < 60 ? 0.46 : 0.84) : 0.92
    let shape = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
    Group {
      if raised { shape.fill(POS.posSurfacePaper).posRaised() }
      else { shape.fill(POS.posSurfaceWash) }
    }
    .frame(width: rect.width, height: rect.height)
    .keyframeAnimator(initialValue: CGFloat(1), trigger: rect.midY) { content, width in
      content.scaleEffect(x: still ? 1 : width, y: still ? 1 : 1 + (1 - width) * 0.48)
    } keyframes: { _ in
      CubicKeyframe(narrowest, duration: POS.posDurationGlide * 0.42)
      CubicKeyframe(raised ? 1.04 : 1.015, duration: POS.posDurationGlide * 0.38)
      CubicKeyframe(1, duration: POS.posDurationGlide * 0.20)
    }
    .position(x: rect.midX, y: rect.midY)
    .animation(reduce ? nil : .smooth(duration: POS.posDurationGlide), value: rect.midY)
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

private struct DirectorySelection: ViewModifier {
  let selected: Bool
  let sliding: Bool
  @State private var hovered = false

  func body(content: Content) -> some View {
    content
      .background(selected && !sliding ? POS.posSurfaceWash : hovered && !selected ? POS.posTextMain.opacity(0.04) : .clear,
                  in: RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous))
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
      .posSelectionAnchor(sliding && selected)
  }
}

extension View {
  func posSelection(_ selected: Bool, sliding: Bool = false) -> some View {
    modifier(DirectorySelection(selected: selected, sliding: sliding))
  }
  func posSelectionAnchor(_ selected: Bool) -> some View {
    anchorPreference(key: POSSelectedBounds.self, value: .bounds) { selected ? $0 : nil }
  }
  func posSelectionTrack(raised: Bool = false) -> some View {
    backgroundPreferenceValue(POSSelectedBounds.self) { target in
      GeometryReader { geometry in
        if let target { POSSelectionIndicator(rect: geometry[target], raised: raised) }
      }.allowsHitTesting(false)
    }
  }
}

/// Center peer views on the content panel regardless of the title and action widths.
struct POSPageHeader<Switcher: View, Actions: View>: View {
  let title: String
  let switcher: Switcher
  let actions: Actions

  init(_ title: String, @ViewBuilder switcher: () -> Switcher = { EmptyView() },
       @ViewBuilder actions: () -> Actions) {
    self.title = title
    self.switcher = switcher()
    self.actions = actions()
  }

  var body: some View {
    HStack(spacing: POS.posSpace12) {
      Text(title).font(.posPage).padding(.leading, POS.posSpace8)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      actions
    }
    .posHeader()
    .overlay { switcher }
  }
}

/// Fixed button frames abut. Only the selection background follows a drag.
struct POSSegments: View {
  let labels: [String]
  let selected: Int
  var symbols: [String] = []
  let width: CGFloat
  var onPaper = false
  var capsule = false
  let select: (Int) -> Void
  @GestureState private var pointer: CGFloat?
  @State private var hovered: Int?
  @Environment(\.accessibilityReduceMotion) private var reduce

  private func position(_ x: CGFloat) -> CGFloat {
    min(CGFloat(labels.count - 1), max(0, x / width - 0.5))
  }

  var body: some View {
    let offset = pointer.map(position) ?? CGFloat(selected)
    let active = Int(offset.rounded())
    let height = capsule ? POS.posSizeTile : POS.posSizeButton
    let tile = RoundedRectangle(cornerRadius: capsule ? height / 2 : POS.posRadiusControl, style: .continuous)
    HStack(spacing: 0) {
      ForEach(labels.indices, id: \.self) { i in
        Button { select(i) } label: {
          HStack(spacing: POS.posSpace4) {
            if symbols.indices.contains(i) {
              Image(systemName: symbols[i]).font(.posMeta).accessibilityHidden(true)
            }
            Text(labels[i]).font(.posControl).lineLimit(1)
          }
          .foregroundStyle(active == i && onPaper ? POS.posTextAccent :
                           active == i || hovered == i ? POS.posTextMain : POS.posTextSecond)
          .frame(width: width, height: POS.posSizeHeader)
          .contentShape(Rectangle())
        }
        .buttonStyle(POSNavigationButton())
        .background {
          if pointer == nil && hovered == i && i != selected {
            tile.fill(POS.posTextMain.opacity(0.035))
              .frame(width: width - POS.posSpace4, height: height)
              .allowsHitTesting(false)
          }
        }
        .onHover { over in
          if over { hovered = i } else if hovered == i { hovered = nil }
        }
        .accessibilityAddTraits(i == selected ? .isSelected : [])
      }
    }
    .background(alignment: .leading) {
      Group {
        if capsule { tile.fill(POS.posTextMain.opacity(0.06)) }
        else if onPaper { tile.fill(POS.posSurfaceWash) }
        else { tile.fill(POS.posSurfacePaper).posRaised() }
      }
        .frame(width: width - POS.posSpace4, height: height)
        .offset(x: offset * width + POS.posSpace4 / 2)
        .animation(reduce || pointer != nil ? nil : .smooth(duration: POS.posDurationSlide), value: offset)
        .allowsHitTesting(false)
    }
    .highPriorityGesture(DragGesture(minimumDistance: 5)
      .updating($pointer) { gesture, value, _ in value = gesture.location.x }
      .onEnded { gesture in select(Int(position(gesture.location.x).rounded())) })
  }
}

extension View {
  func posHeader() -> some View {
    frame(height: POS.posSizeHeader)
  }

  func posPaper() -> some View {
    background {
      RoundedRectangle(cornerRadius: POS.posRadiusPanel, style: .continuous)
        .fill(POS.posSurfacePaper.opacity(POS.posOpacityPaper)).posRaised()
    }
  }

  func posCanvas() -> some View {
    let shape = RoundedRectangle(cornerRadius: POS.posRadiusGroup, style: .continuous)
    return background(POS.posSurfacePaper.opacity(POS.posOpacityPaper)).clipShape(shape).posRaised()
  }

  func posEditor(focused: Bool) -> some View {
    posPaper().overlay(RoundedRectangle(cornerRadius: POS.posRadiusPanel, style: .continuous)
      .strokeBorder(focused ? POS.posLineFocus.opacity(POS.posOpacityFocus) : .clear)
      .allowsHitTesting(false))
  }
}

/// One fixed light source behind the workspace. Never apply this wash to individual cards.
struct POSBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  var body: some View {
    GeometryReader { proxy in
      let span = max(proxy.size.width, proxy.size.height)
      ZStack {
        POS.posSurfaceBase
        if !opaque {
          RadialGradient(colors: [POS.posSurfaceSky.opacity(0.23), .clear], center: UnitPoint(x: 0.62, y: 0),
                         startRadius: 0, endRadius: span * 0.73)
          RadialGradient(colors: [POS.posSurfaceRose.opacity(0.26), .clear], center: UnitPoint(x: 0, y: 0.74),
                         startRadius: 0, endRadius: span * 0.64)
          RadialGradient(colors: [POS.posSurfaceMist.opacity(0.32), .clear], center: UnitPoint(x: 0.84, y: 1),
                         startRadius: 0, endRadius: span * 0.62)
        }
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct POSSubmit: View {
  let label: String
  let available: Bool
  var stopping = false
  let run: () -> Void

  var body: some View {
    Button(action: run) {
      Image(systemName: stopping ? "stop.fill" : "arrow.up")
        .font(.system(size: POS.posSizeIcon, weight: .medium))
        .frame(width: POS.posSizeInput, height: POS.posSizeInput)
        .foregroundStyle(available ? POS.posTextInverse : POS.posTextMuted)
        .background(available ? POS.posSurfaceSelected : POS.posLineLight,
                    in: RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous))
    }.buttonStyle(.plain).disabled(!available)
      .accessibilityLabel(label).help(label + "  ⌘↩")
  }
}

struct POSConfirmation: View {
  let title: String
  var subject = ""
  let message: String
  let action: String
  let confirm: () async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var pending = false
  @State private var error = ""

  var body: some View {
    VStack(alignment: .leading, spacing: POS.posSpace16) {
      HStack(spacing: POS.posSpace12) {
        Image(systemName: "trash").font(.posSection).foregroundStyle(POS.posTextDanger)
          .frame(width: POS.posSpace36, height: POS.posSpace36)
          .background(POS.posTextDanger.opacity(0.08), in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
        Text(title).font(.posSection)
      }
      VStack(alignment: .leading, spacing: POS.posSpace8) {
        if !subject.isEmpty { Text(subject).lineLimit(2).truncationMode(.middle) }
        Text(error.isEmpty ? message : error).foregroundStyle(error.isEmpty ? POS.posTextSecond : POS.posTextDanger)
          .fixedSize(horizontal: false, vertical: true)
      }.font(.posBody)
      HStack(spacing: POS.posSpace8) {
        Spacer()
        Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
        Button(action) {
          pending = true
          Task {
            do { try await confirm(); dismiss() }
            catch { self.error = error.localizedDescription; pending = false }
          }
        }.buttonStyle(POSChoice(primary: true, danger: true))
      }.padding(.top, POS.posSpace4)
    }.disabled(pending).interactiveDismissDisabled(pending).foregroundStyle(POS.posTextMain)
      .padding(POS.posSpace24).frame(width: 360).background(POS.posSurfacePaper)
  }
}
