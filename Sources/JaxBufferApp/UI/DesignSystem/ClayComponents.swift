import BufferDomain
import Cocoa
import PetCore
import SwiftUI

/// Subtle 2.4% tactile bisque/cotton paper grain rendered via a one-time cached 128×128@2x tile CGImage
/// (zero per-layout CPU redraw and zero `.drawingGroup()` offscreen Metal allocation!).
public struct ClayPaperGrainOverlay: View {
  let isDark: Bool

  public init(isDark: Bool) {
    self.isDark = isDark
  }

  private static let lightTile: CGImage? = makeGrainTile(isDark: false)
  private static let darkTile: CGImage? = makeGrainTile(isDark: true)

  private static func makeGrainTile(isDark: Bool) -> CGImage? {
    let dim = 256 // 128pt @2x
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
      data: nil,
      width: dim,
      height: dim,
      bitsPerComponent: 8,
      bytesPerRow: dim * 4,
      space: cs,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return nil
    }
    var seed: UInt64 = isDark ? 0x9E3779B97F4A7C15 : 0xBF58476D1CE4E5B9
    let lightAlpha: CGFloat = isDark ? 0.014 : 0.028
    let darkAlpha: CGFloat = isDark ? 0.018 : 0.016
    let lightColor = CGColor(colorSpace: cs, components: [1, 1, 1, lightAlpha])
    let darkColor = CGColor(colorSpace: cs, components: [0, 0, 0, darkAlpha])
    for i in 0..<420 {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      let x = CGFloat((seed >> 33) % UInt64(dim))
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      let y = CGFloat((seed >> 33) % UInt64(dim))
      if let col = (i % 2 == 0) ? lightColor : darkColor {
        ctx.setFillColor(col)
        ctx.fill(CGRect(x: x, y: y, width: 2.0, height: 2.0))
      }
    }
    return ctx.makeImage()
  }

  public var body: some View {
    if let tile = isDark ? Self.darkTile : Self.lightTile {
      Image(decorative: tile, scale: 2.0)
        .resizable(resizingMode: .tile)
        .allowsHitTesting(false)
    }
  }
}

public enum ClayTooltipEdge {
  case top
  case bottom
  case bottomTrailing
  case bottomLeading
  case leading
}

/// Click-through floating screen-space tooltip panel that ALWAYS renders strictly ABOVE the hovered
/// element (never occluded by NSWindow top-bar/ScrollView clip bounds, and never blocking the cursor,
/// adjacent buttons, or content below!).
@MainActor
public final class ClayHoverTooltipController {
  public static let shared = ClayHoverTooltipController()

  private var panel: NSPanel?
  private var bubbleView: _ClayTooltipBubbleNSView?
  private var activeToken: UUID?

  private init() {}

  public func show(token: UUID, text: String, anchorScreenRect: NSRect, theme: UIThemeManifest) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, anchorScreenRect.width > 0.5, anchorScreenRect.height > 0.5 else {
      hide(token: token)
      return
    }
    activeToken = token

    let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    let textSize = (trimmed as NSString).size(withAttributes: [.font: font])
    let pillW = ceil(textSize.width) + 18.0
    let pillH = max(22.0, ceil(textSize.height) + 9.0)
    let shadowPad: CGFloat = 10.0
    let panelW = pillW + shadowPad * 2.0
    let panelH = pillH + shadowPad * 2.0

    let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorScreenRect) })
      ?? NSScreen.main ?? NSScreen.screens.first!
    let vf = screen.visibleFrame

    // Strictly ABOVE the hovered element (`anchorScreenRect.maxY + 6`), only falling back below
    // if the hovered element is literally touching the top menu bar of the display.
    let gap: CGFloat = 6.0
    var pillBottomY = anchorScreenRect.maxY + gap
    if pillBottomY + pillH > vf.maxY - 2.0 {
      pillBottomY = max(vf.minY + 4.0, anchorScreenRect.minY - pillH - gap)
    }
    let rawPillMinX = anchorScreenRect.midX - pillW * 0.5
    let clampedPillMinX = max(vf.minX + 8.0, min(vf.maxX - pillW - 8.0, rawPillMinX))

    let panelFrame = NSRect(
      x: round(clampedPillMinX - shadowPad),
      y: round(pillBottomY - shadowPad),
      width: panelW,
      height: panelH
    )

    let p: NSPanel
    let bv: _ClayTooltipBubbleNSView
    if let existing = panel, let existingView = bubbleView {
      p = existing
      bv = existingView
    } else {
      let created = NSPanel(
        contentRect: panelFrame,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      created.isFloatingPanel = true
      created.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 10)
      created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      created.backgroundColor = .clear
      created.isOpaque = false
      created.hasShadow = false
      created.hidesOnDeactivate = false
      created.ignoresMouseEvents = true
      let v = _ClayTooltipBubbleNSView(frame: NSRect(origin: .zero, size: panelFrame.size))
      v.autoresizingMask = [.width, .height]
      created.contentView = v
      self.panel = created
      self.bubbleView = v
      p = created
      bv = v
    }

    bv.shadowPad = shadowPad
    bv.text = trimmed
    bv.theme = theme
    p.setFrame(panelFrame, display: false)
    bv.frame = NSRect(origin: .zero, size: panelFrame.size)
    bv.needsDisplay = true
    p.orderFrontRegardless()
  }

  public func hide(token: UUID) {
    guard activeToken == token else { return }
    activeToken = nil
    panel?.orderOut(nil)
  }

  public func hideAll() {
    activeToken = nil
    panel?.orderOut(nil)
  }
}

@MainActor
private final class _ClayTooltipBubbleNSView: NSView {
  var text: String = ""
  var theme: UIThemeManifest = .fallbackMidnight
  var shadowPad: CGFloat = 10.0

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }

    let pillRect = bounds.insetBy(dx: shadowPad, dy: shadowPad)
    let radius = CGFloat(max(4.0, theme.surfaceCornerRadius - 1.5))
    let bgColor = ThemeColorParser.nsColor(hex: theme.tooltipBackgroundHex, alpha: 0.98)
    let inkColor = ThemeColorParser.nsColor(hex: theme.tooltipTextHex, alpha: 1.0)
    let borderColor = ThemeColorParser.nsColor(
      hex: theme.bubbleBorderHex,
      alpha: theme.appearanceMode == .dark ? 0.22 : 0.16
    )

    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -2.0),
      blur: 6.0,
      color: NSColor.black.withAlphaComponent(0.24).cgColor
    )
    let path = NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius)
    bgColor.setFill()
    path.fill()
    ctx.restoreGState()

    borderColor.setStroke()
    let border = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
    border.lineWidth = 0.8
    border.stroke()

    let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: inkColor,
    ]
    let str = NSAttributedString(string: text, attributes: attrs)
    let sz = str.size()
    str.draw(at: NSPoint(
      x: round(pillRect.midX - sz.width * 0.5),
      y: round(pillRect.midY - sz.height * 0.5 + 0.5)
    ))
  }
}

@MainActor
private final class _TooltipAnchorBox {
  weak var view: NSView?

  func screenRect() -> NSRect? {
    guard let view, let win = view.window, view.bounds.width > 0.5, view.bounds.height > 0.5 else { return nil }
    let inWin = view.convert(view.bounds, to: nil)
    return win.convertToScreen(inWin)
  }
}

private struct _TooltipAnchorView: NSViewRepresentable {
  let box: _TooltipAnchorBox

  func makeNSView(context: Context) -> _TooltipAnchorNSView {
    let v = _TooltipAnchorNSView()
    box.view = v
    return v
  }

  func updateNSView(_ nsView: _TooltipAnchorNSView, context: Context) {
    if box.view !== nsView {
      box.view = nsView
    }
  }
}

private final class _TooltipAnchorNSView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct ClayNativeTooltipAnchorKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  var clayUsesNativeTooltipAnchors: Bool {
    get { self[ClayNativeTooltipAnchorKey.self] }
    set { self[ClayNativeTooltipAnchorKey.self] = newValue }
  }
}

private struct ClayAboveHoverTooltipModifier: ViewModifier {
  let text: String
  let theme: ThemeController
  @Environment(\.clayUsesNativeTooltipAnchors) private var usesNativeAnchors
  @State private var token = UUID()
  @State private var isHovered = false
  @State private var anchorBox = _TooltipAnchorBox()
  @State private var showTask: Task<Void, Never>?

  private static let dwellDelayMs = 190

  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      .background {
        // Lazy-mount the AppKit anchor NSView ONLY while actively hovered so unhovered cards,
        // menus, and Level-2 flyouts mount ZERO per-button NSViewRepresentable views!
        if usesNativeAnchors && isHovered && !text.isEmpty {
          _TooltipAnchorView(box: anchorBox)
            .allowsHitTesting(false)
        }
      }
      .onHover { hovering in
        isHovered = hovering
        showTask?.cancel()
        showTask = nil
        guard hovering, !text.isEmpty else {
          ClayHoverTooltipController.shared.hide(token: token)
          return
        }
        let targetText = text
        let activeTheme = theme.activeTheme
        let myToken = token
        let box = anchorBox
        showTask = Task { @MainActor in
          do { try await Task.sleep(for: .milliseconds(Self.dwellDelayMs)) } catch { return }
          guard !Task.isCancelled, let rect = box.screenRect() else { return }
          ClayHoverTooltipController.shared.show(
            token: myToken,
            text: targetText,
            anchorScreenRect: rect,
            theme: activeTheme
          )
        }
      }
      .onChange(of: text) { _, next in
        if next.isEmpty {
          showTask?.cancel()
          showTask = nil
          ClayHoverTooltipController.shared.hide(token: token)
        } else if isHovered, let rect = anchorBox.screenRect() {
          ClayHoverTooltipController.shared.show(
            token: token,
            text: next,
            anchorScreenRect: rect,
            theme: theme.activeTheme
          )
        }
      }
      .onDisappear {
        isHovered = false
        showTask?.cancel()
        showTask = nil
        ClayHoverTooltipController.shared.hide(token: token)
      }
  }
}

public extension View {
  /// Displays a theme-matched instant hover tooltip strictly ABOVE the hovered element in screen space
  /// (never clipped by window edges and never blocking the cursor or underlying UI).
  func clayHoverTooltip(_ text: String, theme: ThemeController) -> some View {
    modifier(ClayAboveHoverTooltipModifier(text: text, theme: theme))
  }
}

/// Fast, theme-matched hover micro-tooltip without generic OS 1s delay.
public struct ClayMicroTooltip: View {
  let text: String
  let theme: ThemeController

  public var body: some View {
    Text(text)
      .font(ClayMetrics.fontTooltip)
      .foregroundStyle(theme.tooltipInk)
      .fixedSize()
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .fill(theme.tooltipBg)
          .shadow(color: Color.black.opacity(0.20), radius: 6, x: 0, y: 3)
      )
      .allowsHitTesting(false)
  }
}

/// Drop-in replacement for `.buttonStyle(.plain)` on macOS SwiftUI that enforces
/// 100% full-bounds click & hover hit-testing across the button's entire visual container
/// (including padding, `.frame(maxWidth: .infinity)`, and `Color.clear` unselected states)
/// instead of restricting clicks to opaque text or icon glyphs.
public struct ClayPlainButtonStyle: ButtonStyle {
  public var pressScale: CGFloat

  public init(pressScale: CGFloat = 1.0) {
    self.pressScale = pressScale
  }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(pressScale != 1.0 && configuration.isPressed ? pressScale : 1.0)
      .animation(pressScale != 1.0 ? .easeOut(duration: 0.10) : nil, value: configuration.isPressed)
      .contentShape(Rectangle())
  }
}

public extension ButtonStyle where Self == ClayPlainButtonStyle {
  static var clayPlain: ClayPlainButtonStyle { ClayPlainButtonStyle() }

  static func clayPlain(pressScale: CGFloat) -> ClayPlainButtonStyle {
    ClayPlainButtonStyle(pressScale: pressScale)
  }
}

struct ClayActionChip: View {
  let title: String
  let theme: ThemeController
  var primary = false
  var minHeight: CGFloat = 0
  var tooltip: String? = nil
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(ClayMetrics.fontSegment)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(primary ? theme.onAccentText : theme.inkPrimary)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .frame(minHeight: minHeight)
        .background(
          primary ? theme.accentPrimary : theme.controlTrackSurface,
          in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .fixedSize(horizontal: true, vertical: false)
    .clayHoverTooltip(tooltip ?? "", theme: theme)
  }
}

/// Tactile focus-ring-free Clay button with built-in instant ABOVE-target hover tooltip & subtle press squish.
public struct ClayIconButton<Content: View>: View {
  let theme: ThemeController
  let tooltip: String
  var tooltipEdge: ClayTooltipEdge = .top
  var isActive: Bool = false
  var horizontalPadding: CGFloat = 0
  var minWidth: CGFloat = 28
  var height: CGFloat = 28
  let action: () -> Void
  @ViewBuilder let content: () -> Content

  @State private var isHovered: Bool = false

  public init(
    theme: ThemeController,
    tooltip: String,
    tooltipEdge: ClayTooltipEdge = .top,
    isActive: Bool = false,
    horizontalPadding: CGFloat = 0,
    minWidth: CGFloat = 28,
    height: CGFloat = 28,
    action: @escaping () -> Void,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.theme = theme
    self.tooltip = tooltip
    self.tooltipEdge = tooltipEdge
    self.isActive = isActive
    self.horizontalPadding = horizontalPadding
    self.minWidth = minWidth
    self.height = height
    self.action = action
    self.content = content
  }

  public var body: some View {
    Button(action: action) {
      content()
        .padding(.horizontal, horizontalPadding)
        .frame(minWidth: minWidth, minHeight: height)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .fill(backgroundColor)
        )
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
    .buttonStyle(.clayPlain(pressScale: 0.93))
    .focusEffectDisabled()
    .accessibilityLabel(tooltip)
    .onHover { hovering in
      isHovered = hovering
    }
    .clayHoverTooltip(tooltip, theme: theme)
  }

  private var backgroundColor: Color {
    if isActive { return theme.activeWashSurface }
    if isHovered { return theme.itemHoverSurface }
    return Color.clear
  }
}

/// Standard `32 × 18 pt` harmonized Honey-Butter toggle switch (ZERO discordant green/blue).
public struct ClayToggle: View {
  @Binding var isOn: Bool
  let theme: ThemeController

  public init(isOn: Binding<Bool>, theme: ThemeController) {
    self._isOn = isOn
    self.theme = theme
  }

  public var body: some View {
    Button {
      withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
        isOn.toggle()
      }
    } label: {
      ZStack(alignment: isOn ? .trailing : .leading) {
        Capsule()
          .fill(isOn ? theme.accentPrimary : theme.switchOffSurface)
          .frame(width: ClayMetrics.toggleWidth, height: ClayMetrics.toggleHeight)
        Circle()
          .fill(isOn ? theme.switchKnobOn : theme.switchKnobOff)
          .frame(width: ClayMetrics.toggleKnobSize, height: ClayMetrics.toggleKnobSize)
          .padding(2)
      }
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
  }
}

/// Compact inline single-row text segmented pill matching the confirmed Fig 2 proportion.
public struct ClayTextSegmentedOption<Value: Hashable>: Identifiable {
  public let id: Value
  public let label: String
  public let tooltip: String?

  public init(value: Value, label: String, tooltip: String? = nil) {
    self.id = value
    self.label = label
    self.tooltip = tooltip
  }
}

public struct ClayTextSegmentedControl<Value: Hashable>: View {
  @Binding var selection: Value
  let options: [ClayTextSegmentedOption<Value>]
  let theme: ThemeController
  let horizontalPadding: CGFloat
  let equalWidth: Bool

  public init(
    selection: Binding<Value>,
    options: [ClayTextSegmentedOption<Value>],
    theme: ThemeController,
    horizontalPadding: CGFloat = 10,
    equalWidth: Bool = false
  ) {
    self._selection = selection
    self.options = options
    self.theme = theme
    self.horizontalPadding = horizontalPadding
    self.equalWidth = equalWidth
  }

  public var body: some View {
    HStack(spacing: 3) {
      ForEach(options) { option in
        let isSelected = (selection == option.id)
        Button {
          withAnimation(.easeOut(duration: 0.15)) {
            selection = option.id
          }
        } label: {
          Text(option.label)
            .font(ClayMetrics.fontSegment)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isSelected ? theme.onAccentText : theme.inkSecondary)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 5.5)
            .frame(maxWidth: equalWidth ? .infinity : nil)
            .background(
              RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                .fill(isSelected ? theme.accentPrimary : Color.clear)
            )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip(option.tooltip ?? "", theme: theme)
      }
    }
    .padding(3)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(theme.controlTrackSurface)
    )
    .fixedSize(horizontal: !equalWidth, vertical: equalWidth)
  }
}

/// Compact inline 3-state Naiwa face selector matching the confirmed Fig 2 proportion.
public struct ClayVibeSegmentedControl: View {
  @Binding var selection: InitiativeLevel
  let theme: ThemeController
  var onChanged: ((InitiativeLevel) -> Void)? = nil

  private let levels: [(level: InitiativeLevel, tip: String)] = [
    (.silent, "安静打盹"),
    (.low, "偶尔偷瞄"),
    (.balanced, "常来搭话"),
  ]

  public init(
    selection: Binding<InitiativeLevel>,
    theme: ThemeController,
    onChanged: ((InitiativeLevel) -> Void)? = nil
  ) {
    self._selection = selection
    self.theme = theme
    self.onChanged = onChanged
  }

  public var body: some View {
    HStack(spacing: 2) {
      ForEach(levels, id: \.level) { entry in
        let isSelected = (selection == entry.level || (entry.level == .balanced && selection == .custom))
        ClayIconButton(
          theme: theme,
          tooltip: entry.tip,
          tooltipEdge: .top,
          isActive: isSelected,
          horizontalPadding: 6,
          minWidth: 30,
          height: 26,
          action: {
            withAnimation(.easeOut(duration: 0.15)) {
              selection = entry.level
            }
            onChanged?(entry.level)
          }
        ) {
          ClayVibeFaceIcon(level: entry.level, theme: theme, active: isSelected, size: 19)
        }
      }
    }
    .padding(2)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(theme.controlTrackSurface)
    )
  }
}

/// Harmonized warm-clay inline proportional slider (`ClayUI` — ZERO system blue).
/// Clicking the percentage pill snaps cleanly back to `100%`.
public struct ClaySlider: View {
  @Binding var value: Double
  let range: ClosedRange<Double>
  let step: Double
  let defaultValue: Double
  let theme: ThemeController

  @State private var isDragging: Bool = false

  public init(
    value: Binding<Double>,
    in range: ClosedRange<Double> = 0.70...1.60,
    step: Double = 0.05,
    defaultValue: Double = 1.0,
    theme: ThemeController
  ) {
    self._value = value
    self.range = range
    self.step = step
    self.defaultValue = defaultValue
    self.theme = theme
  }

  public var body: some View {
    HStack(spacing: 10) {
      GeometryReader { geo in
        let trackW = max(1, geo.size.width)
        let knobSize: CGFloat = 16
        let usableW = max(1, trackW - knobSize)
        let norm = CGFloat((clampedValue - range.lowerBound) / max(0.0001, range.upperBound - range.lowerBound))
        let fillW = knobSize * 0.5 + usableW * norm

        ZStack(alignment: .leading) {
          Capsule()
            .fill(theme.controlTrackSurface)
            .frame(height: 6)

          Capsule()
            .fill(theme.accentPrimary)
            .frame(width: max(6, fillW), height: 6)

          Circle()
            .fill(theme.accentPrimary)
            .overlay(
              Circle()
                .fill(theme.switchKnobOn)
                .padding(3)
            )
            .frame(width: knobSize, height: knobSize)
            .scaleEffect(isDragging ? 1.12 : 1.0)
            .offset(x: usableW * norm)
            .animation(.easeOut(duration: 0.12), value: isDragging)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { drag in
              isDragging = true
              let fraction = Double(max(0, min(1, (drag.location.x - knobSize * 0.5) / usableW)))
              let raw = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
              let snapped = (raw / step).rounded() * step
              value = max(range.lowerBound, min(range.upperBound, snapped))
            }
            .onEnded { _ in
              isDragging = false
            }
        )
      }
      .frame(width: 124, height: 24)

      Button {
        withAnimation(.easeOut(duration: 0.16)) {
          value = defaultValue
        }
      } label: {
        Text("\(Int((clampedValue * 100).rounded()))%")
          .font(ClayMetrics.fontMonoCount)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .foregroundStyle(abs(clampedValue - defaultValue) < 0.01 ? theme.inkMuted : (theme.isDark ? theme.accentPrimary : theme.inkPrimary))
          .frame(minWidth: 44, minHeight: 22, alignment: .trailing)
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("点击重置为 100%", theme: theme)
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  private var clampedValue: Double {
    max(range.lowerBound, min(range.upperBound, value))
  }
}

/// Interactive warm-clay vital gauge bar (`0...100`) supporting click/drag direct manipulation
/// for white-box digital human affect experimentation (100% ThemeController tokens, zero system blue).
public struct ClayMetricGaugeSlider: View {
  let label: String
  let value: Double
  let trendArrow: String
  let emphasized: Bool
  let theme: ThemeController
  let onChange: (Double) -> Void

  @State private var isDragging: Bool = false

  public init(
    label: String,
    value: Double,
    trendArrow: String = "·",
    emphasized: Bool = false,
    theme: ThemeController,
    onChange: @escaping (Double) -> Void
  ) {
    self.label = label
    self.value = value
    self.trendArrow = trendArrow
    self.emphasized = emphasized
    self.theme = theme
    self.onChange = onChange
  }

  public var body: some View {
    let clamped = max(0, min(100, value))
    HStack(spacing: 10) {
      Text(label)
        .font(ClayMetrics.fontSettingCaption)
        .lineLimit(1)
        .foregroundStyle(theme.inkSecondary)
        .frame(width: 38, alignment: .leading)

      GeometryReader { geo in
        let trackW = max(1, geo.size.width)
        let norm = CGFloat(clamped / 100.0)
        let fillW = max(4, trackW * norm)

        ZStack(alignment: .leading) {
          RoundedRectangle(cornerRadius: ClayMetrics.radiusPill, style: .continuous)
            .fill(theme.controlTrackSurface)
            .frame(height: 7)

          RoundedRectangle(cornerRadius: ClayMetrics.radiusPill, style: .continuous)
            .fill(emphasized ? theme.accentPrimary : theme.stampMuted)
            .frame(width: fillW, height: 7)

          Circle()
            .fill(emphasized ? theme.accentPrimary : theme.inkSecondary)
            .frame(width: isDragging ? 13 : 10, height: isDragging ? 13 : 10)
            .offset(x: max(0, min(trackW - (isDragging ? 13 : 10), fillW - (isDragging ? 6.5 : 5))))
            .animation(.easeOut(duration: 0.10), value: isDragging)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { drag in
              isDragging = true
              let fraction = Double(max(0, min(1, drag.location.x / trackW)))
              onChange((fraction * 100.0).rounded())
            }
            .onEnded { _ in
              isDragging = false
            }
        )
      }
      .frame(height: 20)

      HStack(spacing: 3) {
        Text("\(Int(clamped.rounded()))")
          .font(ClayMetrics.fontMonoCount)
          .foregroundStyle(emphasized ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkPrimary)
        Text(trendArrow)
          .font(ClayMetrics.fontMonoMeta)
          .foregroundStyle(trendArrow == "·" ? theme.inkFaint : theme.inkMuted)
      }
      .frame(width: 44, alignment: .trailing)
    }
  }
}

/// Unified compact Setting Row enforcing left-title (+ optional 1-line subtitle) + right inline control.
public struct ClaySettingRow<Control: View>: View {
  let title: String
  var subtitle: String? = nil
  let theme: ThemeController
  @ViewBuilder let control: () -> Control

  public init(
    title: String,
    subtitle: String? = nil,
    theme: ThemeController,
    @ViewBuilder control: @escaping () -> Control
  ) {
    self.title = title
    self.subtitle = subtitle
    self.theme = theme
    self.control = control
  }

  public var body: some View {
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(ClayMetrics.fontSettingTitle)
          .foregroundStyle(theme.inkPrimary)
          .lineLimit(1)
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      control()
        .layoutPriority(1)
    }
  }
}

/// Lightweight section header for scrollable Settings pages (zero divider lines).
public struct ClaySectionHeader: View {
  let title: String
  let theme: ThemeController

  public init(_ title: String, theme: ThemeController) {
    self.title = title
    self.theme = theme
  }

  public var body: some View {
    Text(title)
      .font(ClayMetrics.fontSectionHeader)
      .foregroundStyle(theme.inkMuted)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Horizontal category jump pill bar for the dedicated scalable Settings page.
public struct ClayAnchorItem: Identifiable, Equatable {
  public let id: String
  public let label: String
  public let badgeCount: Int?
  public let hasHighlightDot: Bool
  public let tooltip: String?

  public init(
    id: String,
    label: String,
    badgeCount: Int? = nil,
    hasHighlightDot: Bool = false,
    tooltip: String? = nil
  ) {
    self.id = id
    self.label = label
    self.badgeCount = badgeCount
    self.hasHighlightDot = hasHighlightDot
    self.tooltip = tooltip
  }
}

public struct ClayAnchorBar: View {
  let items: [ClayAnchorItem]
  @Binding var activeId: String
  let theme: ThemeController
  let onSelect: (String) -> Void

  var scrolls = true

  public var body: some View {
    if scrolls {
      ScrollView(.horizontal, showsIndicators: false) { tabs }
    } else {
      tabs.frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var tabs: some View {
    HStack(spacing: 6) {
      ForEach(items) { item in
        let isActive = (activeId == item.id)
        Button {
          withAnimation(.easeOut(duration: 0.14)) {
            activeId = item.id
          }
          onSelect(item.id)
        } label: {
          HStack(spacing: 4) {
            Text(item.label)
              .font(ClayMetrics.fontSegment)
            if item.hasHighlightDot {
              Circle().fill(theme.accentPrimary).frame(width: 4, height: 4)
                .accessibilityHidden(true)
            }
            if let count = item.badgeCount {
              Text(count.formatted())
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(theme.inkMuted)
            }
          }
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .foregroundStyle(isActive ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkMuted)
          .padding(.horizontal, 13)
          .padding(.vertical, 6)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
              .fill(isActive ? theme.activeWashSurface : Color.clear)
          )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip(item.tooltip ?? "", theme: theme)
      }
    }
  }
}

/// Borderless warm clay input bar (`inputSurface` -> `inputFocusSurface`, zero heavy border).
public struct ClayInputStrip: View {
  @Binding var text: String
  let placeholder: String
  var hasPendingAttachments: Bool = false
  let theme: ThemeController
  var onAttachFiles: (() -> Void)? = nil
  let onSubmit: () -> Void

  @SwiftUI.FocusState private var isFocused: Bool

  public init(
    text: Binding<String>,
    placeholder: String,
    hasPendingAttachments: Bool = false,
    theme: ThemeController,
    onAttachFiles: (() -> Void)? = nil,
    onSubmit: @escaping () -> Void
  ) {
    self._text = text
    self.placeholder = placeholder
    self.hasPendingAttachments = hasPendingAttachments
    self.theme = theme
    self.onAttachFiles = onAttachFiles
    self.onSubmit = onSubmit
  }

  public var body: some View {
    let hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasPendingAttachments
    HStack(spacing: 8) {
      Circle()
        .fill(hasContent || isFocused ? theme.accentPrimary : theme.inkFaint)
        .frame(width: 5.5, height: 5.5)
        .animation(.easeOut(duration: 0.15), value: hasContent || isFocused)

      ZStack(alignment: .leading) {
        if text.isEmpty {
          Text(placeholder)
            .font(ClayMetrics.fontBody)
            .foregroundStyle(theme.inkMuted)
            .allowsHitTesting(false)
        }
        TextField("", text: $text)
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          .focused($isFocused)
          .font(ClayMetrics.fontBody)
          .foregroundStyle(theme.inkPrimary)
          .onSubmit(onSubmit)
      }

      if let onAttachFiles {
        ClayIconButton(
          theme: theme,
          tooltip: "添加图片或文件",
          tooltipEdge: .leading,
          minWidth: 22,
          height: 22,
          action: onAttachFiles
        ) {
          ClayPaperclipIcon(theme: theme, size: 13)
        }
      }

      if hasContent {
        ClayIconButton(
          theme: theme,
          tooltip: "存入充能 (Enter)",
          tooltipEdge: .leading,
          minWidth: 22,
          height: 22,
          action: onSubmit
        ) {
          ClayEnterArrowIcon(color: theme.accentPrimary, size: 15)
        }
        .transition(.opacity)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8.5)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(isFocused ? theme.inputFocusSurface : theme.inputSurface)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    )
  }
}

/// Interactive warm-clay attachment pill supporting click-to-preview (Quick Look),
/// hover inline copy & remove actions, and native right-click menu.
public struct ClayAttachmentChip: View {
  let attachment: BufferAttachment
  let theme: ThemeController
  var onPreview: (() -> Void)? = nil
  var onCopy: (() -> Void)? = nil
  var onRevealInFinder: (() -> Void)? = nil
  var onDelete: (() -> Void)? = nil

  @State private var isHovered: Bool = false

  public init(
    attachment: BufferAttachment,
    theme: ThemeController,
    onPreview: (() -> Void)? = nil,
    onCopy: (() -> Void)? = nil,
    onRevealInFinder: (() -> Void)? = nil,
    onDelete: (() -> Void)? = nil
  ) {
    self.attachment = attachment
    self.theme = theme
    self.onPreview = onPreview
    self.onCopy = onCopy
    self.onRevealInFinder = onRevealInFinder
    self.onDelete = onDelete
  }

  public var body: some View {
    HStack(spacing: 4) {
      Button {
        onPreview?()
      } label: {
        HStack(spacing: 5) {
          if let thumbPath = attachment.thumbnailPath, let img = NSImage(contentsOfFile: thumbPath) {
            Image(nsImage: img)
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: 16, height: 16)
              .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
          } else {
            ClayPaperclipIcon(theme: theme, size: 11)
          }
          Text(attachment.name)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(isHovered ? theme.inkPrimary : theme.inkSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 118, alignment: .leading)
        }
        .padding(.leading, 6)
        .padding(.trailing, isHovered && (onCopy != nil || onDelete != nil) ? 2 : 6)
        .padding(.vertical, 3)
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("点击预览 \(attachment.name)", theme: theme)

      if isHovered {
        if let onCopy {
          Button(action: onCopy) {
            ClayCopySheetsIcon(theme: theme, size: 12)
              .frame(width: 18, height: 18)
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("复制附件", theme: theme)
        }
        if let onDelete {
          Button(action: onDelete) {
            Text("×")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(theme.inkMuted)
              .frame(width: 18, height: 18)
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("删除附件", theme: theme)
        }
      }
    }
    .padding(.trailing, isHovered && (onCopy != nil || onDelete != nil) ? 4 : 0)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(isHovered ? theme.activeWashSurface : theme.controlTrackSurface)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    )
    .onHover { hovering in
      isHovered = hovering
    }
    .contextMenu {
      if let onPreview {
        Button("预览") { onPreview() }
      }
      if let onCopy {
        Button("复制附件") { onCopy() }
      }
      if let onRevealInFinder {
        Button("在访达中显示") { onRevealInFinder() }
      }
      if let onDelete {
        Button("删除附件", role: .destructive) { onDelete() }
      }
    }
  }
}

/// Feather-light borderless Charge / Vault list item (`itemSurface` -> `itemHoverSurface`, `6pt` radius).
/// Strictly caps default text height (`collapsedLineLimit = 3`) so long prompts NEVER blow up list height.
/// Supports inline editing, interactive attachment preview/copy/delete chips, and subtle tactile drag handle.
public struct ClayItemRow<Trailing: View>: View {
  let text: String
  let attachments: [BufferAttachment]
  let isDelivered: Bool
  let isHighlighted: Bool
  let isEditing: Bool
  let collapsedLineLimit: Int
  let theme: ThemeController
  let leadingGrip: AnyView?
  var bodyDragOverlay: ((_ onSingleClick: @escaping () -> Void, _ onDoubleClick: @escaping () -> Void) -> AnyView)? = nil
  var editText: Binding<String>? = nil
  var onDoubleClickEdit: (() -> Void)? = nil
  var onSaveEdit: (() -> Void)? = nil
  var onCancelEdit: (() -> Void)? = nil
  var onAddAttachmentInEdit: (() -> Void)? = nil
  var onPreviewAttachment: ((Int) -> Void)? = nil
  var onCopyAttachment: ((BufferAttachment) -> Void)? = nil
  var onRevealAttachment: ((BufferAttachment) -> Void)? = nil
  var onDeleteAttachment: ((BufferAttachment) -> Void)? = nil
  @ViewBuilder let trailing: (_ isHovered: Bool) -> Trailing

  @State private var isHovered: Bool = false
  @State private var isExpanded: Bool = false

  public init(
    text: String,
    attachments: [BufferAttachment] = [],
    isDelivered: Bool = false,
    isHighlighted: Bool = false,
    isEditing: Bool = false,
    collapsedLineLimit: Int = 3,
    theme: ThemeController,
    leadingGrip: AnyView? = nil,
    bodyDragOverlay: ((_ onSingleClick: @escaping () -> Void, _ onDoubleClick: @escaping () -> Void) -> AnyView)? = nil,
    editText: Binding<String>? = nil,
    onDoubleClickEdit: (() -> Void)? = nil,
    onSaveEdit: (() -> Void)? = nil,
    onCancelEdit: (() -> Void)? = nil,
    onAddAttachmentInEdit: (() -> Void)? = nil,
    onPreviewAttachment: ((Int) -> Void)? = nil,
    onCopyAttachment: ((BufferAttachment) -> Void)? = nil,
    onRevealAttachment: ((BufferAttachment) -> Void)? = nil,
    onDeleteAttachment: ((BufferAttachment) -> Void)? = nil,
    @ViewBuilder trailing: @escaping (_ isHovered: Bool) -> Trailing
  ) {
    self.text = text
    self.attachments = attachments
    self.isDelivered = isDelivered
    self.isHighlighted = isHighlighted
    self.isEditing = isEditing
    self.collapsedLineLimit = collapsedLineLimit
    self.theme = theme
    self.leadingGrip = leadingGrip
    self.bodyDragOverlay = bodyDragOverlay
    self.editText = editText
    self.onDoubleClickEdit = onDoubleClickEdit
    self.onSaveEdit = onSaveEdit
    self.onCancelEdit = onCancelEdit
    self.onAddAttachmentInEdit = onAddAttachmentInEdit
    self.onPreviewAttachment = onPreviewAttachment
    self.onCopyAttachment = onCopyAttachment
    self.onRevealAttachment = onRevealAttachment
    self.onDeleteAttachment = onDeleteAttachment
    self.trailing = trailing
  }

  private var isLongContent: Bool {
    text.count > 68 || text.split(separator: "\n", omittingEmptySubsequences: false).count > collapsedLineLimit
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 8) {
      if let leadingGrip, !isEditing {
        leadingGrip
          .opacity(isHovered ? 0.85 : 0.28)
          .animation(.easeOut(duration: 0.14), value: isHovered)
          .padding(.top, 2)
      }

      VStack(alignment: .leading, spacing: 6) {
        if isEditing, let editBinding = editText {
          VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: editBinding)
              .font(ClayMetrics.fontBody)
              .foregroundStyle(theme.inkPrimary)
              .scrollContentBackground(.hidden)
              .frame(minHeight: 52, maxHeight: 128)
              .padding(6)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(theme.inputFocusSurface)
              )
              .onExitCommand {
                onCancelEdit?()
              }

            HStack(spacing: 6) {
              if let onAddAttachmentInEdit {
                Button(action: onAddAttachmentInEdit) {
                  HStack(spacing: 4) {
                    ClayPaperclipIcon(theme: theme, size: 11)
                    Text("添附件")
                      .font(ClayMetrics.fontTag)
                      .foregroundStyle(theme.inkSecondary)
                  }
                  .padding(.horizontal, 7)
                  .padding(.vertical, 3.5)
                  .background(
                    RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                      .fill(theme.controlTrackSurface)
                  )
                }
                .buttonStyle(.clayPlain)
                .focusEffectDisabled()
              }

              Spacer()

              Button {
                onCancelEdit?()
              } label: {
                Text("取消")
                  .font(ClayMetrics.fontSegment)
                  .foregroundStyle(theme.inkMuted)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3.5)
              }
              .buttonStyle(.clayPlain)
              .focusEffectDisabled()

              Button {
                onSaveEdit?()
              } label: {
                Text("保存")
                  .font(ClayMetrics.fontSegment)
                  .foregroundStyle(theme.onAccentText)
                  .padding(.horizontal, 10)
                  .padding(.vertical, 3.5)
                  .background(
                    RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                      .fill(theme.accentPrimary)
                  )
              }
              .buttonStyle(.clayPlain)
              .focusEffectDisabled()
              .keyboardShortcut(.return, modifiers: .command)
            }
          }
        } else {
          if !text.isEmpty {
            let toggleExpand: () -> Void = {
              guard isLongContent else { return }
              withAnimation(.easeOut(duration: 0.16)) {
                isExpanded.toggle()
              }
            }
            let doubleEdit: () -> Void = {
              onDoubleClickEdit?()
            }
            Text(text)
              .font(ClayMetrics.fontBody)
              .lineSpacing(3.5)
              .foregroundStyle(isDelivered ? theme.inkSecondary : theme.inkPrimary)
              .multilineTextAlignment(.leading)
              .lineLimit(isExpanded ? 12 : collapsedLineLimit)
              .truncationMode(.tail)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
              .overlay {
                if let bodyDragOverlay {
                  bodyDragOverlay(toggleExpand, doubleEdit)
                }
              }
              .onTapGesture(count: 2) {
                if bodyDragOverlay == nil {
                  doubleEdit()
                }
              }
              .onTapGesture(count: 1) {
                if bodyDragOverlay == nil {
                  toggleExpand()
                }
              }
          }

          if isLongContent && (isHovered || isExpanded) {
            Button {
              withAnimation(.easeOut(duration: 0.16)) {
                isExpanded.toggle()
              }
            } label: {
              Text(isExpanded ? "收起" : "展开全文")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.isDark ? theme.accentPrimary.opacity(0.88) : theme.accentPrimary)
                .padding(.vertical, 2)
                .padding(.trailing, 6)
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
          }
        }

        if !attachments.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(Array(attachments.enumerated()), id: \.element.id) { idx, att in
                ClayAttachmentChip(
                  attachment: att,
                  theme: theme,
                  onPreview: onPreviewAttachment.map { cb in { cb(idx) } },
                  onCopy: onCopyAttachment.map { cb in { cb(att) } },
                  onRevealInFinder: onRevealAttachment.map { cb in { cb(att) } },
                  onDelete: onDeleteAttachment.map { cb in { cb(att) } }
                )
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if !isEditing {
        trailing(isHovered)
          .frame(minHeight: ClayMetrics.rowActionButtonSize)
      }
    }
    .padding(ClayMetrics.itemPadding)
    .background {
      ZStack {
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(rowFillColor)
          .animation(.easeOut(duration: 0.18), value: isHovered)
          .animation(.easeOut(duration: 0.24), value: isHighlighted)
        if !isEditing, let bodyDragOverlay {
          bodyDragOverlay({}, { onDoubleClickEdit?() })
        }
      }
    }
    .contentShape(RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
    .onHover { hovering in
      isHovered = hovering
    }
    .zIndex(isHovered ? 20 : 0)
  }

  private var rowFillColor: Color {
    if isEditing || isHighlighted { return theme.activeWashSurface }
    if isHovered { return theme.itemHoverSurface }
    return theme.itemSurface
  }
}

/// Compact borderless single-line warm clay text input (`ClayUI` — ZERO system focus rings).
public struct ClayCompactTextField: View {
  @Binding var text: String
  let placeholder: String
  let theme: ThemeController
  var isMonospace: Bool = false
  var onSubmit: (() -> Void)? = nil

  @SwiftUI.FocusState private var isFocused: Bool

  public init(
    text: Binding<String>,
    placeholder: String,
    theme: ThemeController,
    isMonospace: Bool = false,
    onSubmit: (() -> Void)? = nil
  ) {
    self._text = text
    self.placeholder = placeholder
    self.theme = theme
    self.isMonospace = isMonospace
    self.onSubmit = onSubmit
  }

  public var body: some View {
    ZStack(alignment: .leading) {
      if text.isEmpty {
        Text(placeholder)
          .font(isMonospace ? ClayMetrics.fontMonoMeta : ClayMetrics.fontBody)
          .foregroundStyle(theme.inkFaint)
          .lineLimit(1)
          .allowsHitTesting(false)
      }
      TextField("", text: $text)
        .textFieldStyle(.plain)
        .focusEffectDisabled()
        .focused($isFocused)
        .tint(theme.accentPrimary)
        .font(isMonospace ? ClayMetrics.fontMonoMeta : ClayMetrics.fontBody)
        .foregroundStyle(theme.inkPrimary)
        .onSubmit {
          onSubmit?()
        }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(isFocused ? theme.inputFocusSurface : theme.controlTrackSurface)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    )
  }
}

/// Compact borderless single-line warm clay secure input for Keychain secrets (`ClayUI`).
public struct ClayCompactSecureField: View {
  @Binding var text: String
  let placeholder: String
  let theme: ThemeController
  var onSubmit: (() -> Void)? = nil

  @SwiftUI.FocusState private var isFocused: Bool

  public init(
    text: Binding<String>,
    placeholder: String,
    theme: ThemeController,
    onSubmit: (() -> Void)? = nil
  ) {
    self._text = text
    self.placeholder = placeholder
    self.theme = theme
    self.onSubmit = onSubmit
  }

  public var body: some View {
    ZStack(alignment: .leading) {
      if text.isEmpty {
        Text(placeholder)
          .font(ClayMetrics.fontMonoMeta)
          .foregroundStyle(theme.inkFaint)
          .lineLimit(1)
          .allowsHitTesting(false)
      }
      SecureField("", text: $text)
        .textFieldStyle(.plain)
        .focusEffectDisabled()
        .focused($isFocused)
        .tint(theme.accentPrimary)
        .font(ClayMetrics.fontMonoMeta)
        .foregroundStyle(theme.inkPrimary)
        .onSubmit {
          onSubmit?()
        }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(isFocused ? theme.inputFocusSurface : theme.controlTrackSurface)
        .animation(.easeOut(duration: 0.14), value: isFocused)
    )
  }
}

/// Subtle bottom-left warm clay toast whisper.
public struct ClayToastBanner: View {
  let message: String
  let theme: ThemeController

  public var body: some View {
    Text(message)
      .font(ClayMetrics.fontSegment)
      .foregroundStyle(theme.toastInk)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(theme.toastBg)
          .shadow(color: Color.black.opacity(0.22), radius: 8, x: 0, y: 3)
      )
      .allowsHitTesting(false)
  }
}
