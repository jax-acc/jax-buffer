import Cocoa
import Observation
import PetCore
import SwiftUI

/// Single tactile Clay pill option displayed inside a timed Quick-Beat Event (QBE) card.
public struct QuickBeatOption: Identifiable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let isPrimary: Bool

  public init(id: String, label: String, isPrimary: Bool = false) {
    self.id = id
    self.label = label
    self.isPrimary = isPrimary
  }
}

/// Compact, non-intrusive Pure-Clay timed interactive cue ("QBE" — Quick-Beat Event) floated above Naiwa
/// ONLY during sustained dramatic story-fork states (`emotion.grievance` / `sleep.prone`).
/// While visible, this card is the exclusive decision fork (clicking Naiwa's body softly nudges & highlights the card).
/// Ignoring the card lets the 2.5pt warm amber-honey bar drain cleanly and follow `defaultTrajectoryHint`.
public struct QuickBeatEventSpec: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let sceneKey: String
  public let promptText: String
  public let defaultTrajectoryHint: String
  public let options: [QuickBeatOption]
  public let duration: TimeInterval

  public init(
    id: UUID = UUID(),
    sceneKey: String,
    promptText: String,
    defaultTrajectoryHint: String = "",
    options: [QuickBeatOption],
    duration: TimeInterval = 5.0
  ) {
    self.id = id
    self.sceneKey = sceneKey
    self.promptText = promptText
    self.defaultTrajectoryHint = defaultTrajectoryHint
    self.options = Array(options.prefix(2))
    self.duration = max(2.5, min(10.0, duration))
  }
}

@MainActor
@Observable
final class AccessoryBadgeState {
  var queueCount = 0
}

/// Lightweight observable signal driving a subtle warm-amber glow pulse on the active QBE card
/// when the user pokes Naiwa's body while the card is visible (Axiom 2).
@MainActor
@Observable
final class QuickBeatCardHighlightState {
  var pulseTick: Int = 0
}

/// Screen-space floating Clay speech-choice & Quick-Beat Event (QBE) controller,
/// anchored cleanly ABOVE the active pet (never behind host windows, never stealing focus, never clipped).
@MainActor
public final class PetChoiceBubbleController {
  public static let shared = PetChoiceBubbleController()

  private(set) var panel: NSPanel?
  private var autoDismissTask: Task<Void, Never>?
  private var activePromptId: UUID?
  private var activeQuickBeatId: UUID?
  private var activeHighlightState: QuickBeatCardHighlightState?

  private var accessoryIsPersistent: Bool?
  private let accessoryState = AccessoryBadgeState()
  private var fadingStory = false
  var onStorySlotReleased: (() -> Void)?

  private init() {}

  enum Slot { case none, transient, persistent, story }

  var occupiedSlot: Slot {
    if let accessoryIsPersistent { return accessoryIsPersistent ? .persistent : .transient }
    if activePromptId != nil || activeQuickBeatId != nil || fadingStory { return .story }
    return .none
  }

  func dismissAccessory() {
    if accessoryIsPersistent != nil { dismiss() }
  }

  func setAccessoryCount(_ count: Int) {
    if accessoryState.queueCount != count { accessoryState.queueCount = count }
  }

  /// The stage owns the slot, anchor, timeout and fade. The contributing module builds its content.
  func presentAccessory<Content: View>(
    above anchor: NSRect, persistent: Bool, collapsed: Bool, timeout: TimeInterval,
    onSelect: @escaping @MainActor (String) -> Void,
    makeContent: @escaping @MainActor (AccessoryBadgeState, Bool, @escaping (String) -> Void) -> Content
  ) {
    guard occupiedSlot != .story else { return }
    autoDismissTask?.cancel()
    accessoryIsPersistent = persistent
    isFadingAccessory = false
    latestAccessoryAnchor = anchor
    let redisplay: @MainActor (Bool) -> Void = { [weak self] collapsed in
      guard let self else { return }
      self.presentAccessory(above: self.latestAccessoryAnchor ?? anchor, persistent: persistent,
                            collapsed: collapsed, timeout: timeout, onSelect: onSelect, makeContent: makeContent)
    }
    let content = makeContent(accessoryState, collapsed) { [weak self] option in
      guard let self, !self.isFadingAccessory else { return }
      if collapsed { redisplay(false) } else { self.fadeAccessory(option: option, completion: onSelect) }
    }
    let hosting = NSHostingView(rootView: content)
    hosting.safeAreaRegions = []
    let size = Self.accessoryPanelSize(fitting: hosting.fittingSize)
    let frame = Self.anchoredRect(panelSize: size, above: anchor)
    if let panel {
      panel.contentView = hosting
      panel.setFrame(frame, display: true)
      panel.alphaValue = 1
      panel.orderFrontRegardless()
    } else {
      panel = Self.makePanel(rect: frame, contentView: hosting)
    }

    guard !collapsed else { return }
    autoDismissTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      guard !Task.isCancelled, let self else { return }
      if persistent {
        redisplay(true)
      } else {
        self.fadeAccessory(option: "timeout", completion: onSelect)
      }
    }
  }

  static func accessoryPanelSize(fitting size: NSSize) -> NSSize {
    // Leave room for the shadow's soft edge beyond the view's own padding.
    let shadowMargin: CGFloat = 12
    return NSSize(width: ceil(size.width) + 2 * shadowMargin, height: ceil(size.height) + 2 * shadowMargin)
  }

  private var latestAccessoryAnchor: NSRect?
  private var isFadingAccessory = false
  private var fadingStoryPanel: NSPanel?

  private func fadeAccessory(option: String, completion: @escaping @MainActor (String) -> Void) {
    guard let panel, !isFadingAccessory else { return }
    autoDismissTask?.cancel()
    isFadingAccessory = true
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.18
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.panel === panel, self.isFadingAccessory else { return }
        self.dismiss()
        completion(option)
      }
    }
  }

  public var activePanelWindowNumber: Int? {
    guard let n = panel?.windowNumber, n > 0 else { return nil }
    return n
  }

  public var isQuickBeatEventVisible: Bool {
    activeQuickBeatId != nil && panel != nil
  }

  public func present(
    spec: ChoicePromptSpec,
    anchorFrame: NSRect,
    theme: ThemeController,
    onSelect: @escaping @MainActor (String) -> Void
  ) {
    guard accessoryIsPersistent == nil else {
      onSelect("dismiss")
      return
    }
    dismiss()
    activePromptId = spec.promptId

    let content = ClayChoiceBubbleContentView(
      spec: spec,
      theme: theme,
      onSelect: { [weak self] optionId in
        self?.dismiss()
        onSelect(optionId)
      },
      onDismiss: { [weak self] in
        self?.dismiss()
        onSelect("dismiss")
      }
    )

    let hosting = NSHostingView(rootView: content)
    hosting.layoutSubtreeIfNeeded()
    let fit = hosting.fittingSize
    let panelSize = NSSize(
      width: min(320, max(210, ceil(fit.width) + 4)),
      height: min(170, max(78, ceil(fit.height) + 4))
    )

    let rect = Self.anchoredRect(panelSize: panelSize, above: anchorFrame)
    let p = Self.makePanel(rect: rect, contentView: hosting)
    panel = p

    // Safety auto-dismiss if user walks away so bubble never stays frozen indefinitely
    autoDismissTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 45_000_000_000)
      guard !Task.isCancelled else { return }
      self?.dismiss()
    }
  }

  public func presentQuickBeatEvent(
    spec: QuickBeatEventSpec,
    anchorFrame: NSRect,
    theme: ThemeController,
    onSelect: @escaping @MainActor (String) -> Void,
    onTimeout: @escaping @MainActor () -> Void
  ) {
    guard accessoryIsPersistent == nil else {
      onTimeout()
      return
    }
    dismiss()
    activeQuickBeatId = spec.id
    let startDate = Date()
    let highlight = QuickBeatCardHighlightState()
    activeHighlightState = highlight

    let content = ClayQuickBeatCardView(
      spec: spec,
      startDate: startDate,
      theme: theme,
      highlightState: highlight,
      onSelect: { [weak self] optionId in
        guard let self, self.activeQuickBeatId == spec.id else { return }
        self.dismiss()
        onSelect(optionId)
      }
    )

    let hosting = NSHostingView(rootView: content)
    hosting.layoutSubtreeIfNeeded()
    let fit = hosting.fittingSize
    let panelSize = NSSize(
      width: min(324, max(214, ceil(fit.width) + 4)),
      height: min(160, max(82, ceil(fit.height) + 4))
    )

    let rect = Self.anchoredRect(panelSize: panelSize, above: anchorFrame)
    let p = Self.makePanel(rect: rect, contentView: hosting)
    panel = p

    let durationNs = UInt64(max(0.5, spec.duration) * 1_000_000_000)
    autoDismissTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: durationNs)
      guard !Task.isCancelled, let self, self.activeQuickBeatId == spec.id else { return }
      self.fadeOutAndDismiss(expectedQuickBeatId: spec.id, completion: onTimeout)
    }
  }

  public func repositionQuickBeatEventIfVisible(anchorFrame: NSRect) {
    guard activeQuickBeatId != nil || accessoryIsPersistent != nil, let p = panel, p.isVisible else { return }
    if accessoryIsPersistent != nil { latestAccessoryAnchor = anchorFrame }
    let nextRect = Self.anchoredRect(panelSize: p.frame.size, above: anchorFrame)
    if abs(p.frame.origin.x - nextRect.origin.x) > 0.5 || abs(p.frame.origin.y - nextRect.origin.y) > 0.5 {
      p.setFrameOrigin(nextRect.origin)
    }
  }

  /// Triggers a subtle warm-amber border glow & gentle nudge on the active QBE card
  /// when the user pokes Naiwa's body while the card is lit (Axiom 2).
  public func pulseQuickBeatCardHighlight() {
    guard activeQuickBeatId != nil else { return }
    activeHighlightState?.pulseTick &+= 1
  }

  public func dismissQuickBeatEvent() {
    guard activeQuickBeatId != nil else { return }
    dismiss()
  }

  func dismiss(promptId: UUID) {
    if activePromptId == promptId { dismiss() }
  }

  public func dismiss() {
    let hadStory = occupiedSlot == .story
    autoDismissTask?.cancel()
    autoDismissTask = nil
    activePromptId = nil
    activeQuickBeatId = nil
    activeHighlightState = nil
    accessoryIsPersistent = nil
    latestAccessoryAnchor = nil
    isFadingAccessory = false
    fadingStory = false
    fadingStoryPanel?.orderOut(nil)
    fadingStoryPanel = nil
    if let p = panel {
      p.orderOut(nil)
      panel = nil
    }
    if hadStory { onStorySlotReleased?() }
  }

  private func fadeOutAndDismiss(expectedQuickBeatId: UUID, completion: @escaping @MainActor () -> Void) {
    guard activeQuickBeatId == expectedQuickBeatId else { return }
    activeQuickBeatId = nil
    autoDismissTask?.cancel()
    autoDismissTask = nil
    guard let p = panel else {
      completion()
      return
    }
    panel = nil
    fadingStory = true
    fadingStoryPanel = p
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = 0.18
      ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
      p.animator().alphaValue = 0.0
    }, completionHandler: {
      Task { @MainActor in
        p.orderOut(nil)
        if self.fadingStoryPanel === p {
          self.fadingStoryPanel = nil
          self.fadingStory = false
          self.onStorySlotReleased?()
        }
        completion()
      }
    })
  }

  private static func anchoredRect(panelSize: NSSize, above anchorFrame: NSRect) -> NSRect {
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) }) ?? NSScreen.main
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

    let desiredX = anchorFrame.midX - panelSize.width * 0.5
    let desiredY = anchorFrame.maxY - 10.0
    var clampedX = min(max(vf.minX + 12, desiredX), vf.maxX - panelSize.width - 12)
    let clampedY: CGFloat
    if desiredY + panelSize.height <= vf.maxY - 8 {
      clampedY = desiredY
    } else {
      // If pet is near top of screen, float cleanly beside Naiwa instead of clipping the menu bar
      let sideRightX = anchorFrame.maxX + 8
      if sideRightX + panelSize.width <= vf.maxX - 12 {
        clampedX = sideRightX
        clampedY = min(max(vf.minY + 12, anchorFrame.midY - panelSize.height * 0.5), vf.maxY - panelSize.height - 12)
      } else {
        let sideLeftX = anchorFrame.minX - panelSize.width - 8
        if sideLeftX >= vf.minX + 12 {
          clampedX = sideLeftX
        }
        clampedY = max(vf.minY + 12, vf.maxY - panelSize.height - 12)
      }
    }
    return NSRect(origin: NSPoint(x: round(clampedX), y: round(clampedY)), size: panelSize)
  }

  private static func makePanel(rect: NSRect, contentView: NSView) -> NSPanel {
    let p = NSPanel(
      contentRect: rect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    p.isFloatingPanel = true
    p.hidesOnDeactivate = false
    p.level = WindowLayerRole.choiceBubble.level
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    p.backgroundColor = .clear
    p.isOpaque = false
    p.hasShadow = false
    contentView.frame = NSRect(origin: .zero, size: rect.size)
    p.contentView = contentView

    p.alphaValue = 0.0
    p.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.20
      ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
      p.animator().alphaValue = 1.0
    }
    return p
  }
}

struct ClayQuickBeatCardView: View {
  let spec: QuickBeatEventSpec
  let startDate: Date
  let theme: ThemeController
  let highlightState: QuickBeatCardHighlightState
  let onSelect: (String) -> Void

  @State private var hoveredOptionId: String? = nil
  @State private var isHighlightPulsing: Bool = false

  private var isDark: Bool { theme.isDark }

  private var honeyBarColor: Color {
    isDark
      ? Color(red: 0.94, green: 0.72, blue: 0.28)
      : Color(red: 0.87, green: 0.61, blue: 0.15)
  }

  private var trackBgColor: Color {
    isDark
      ? Color.white.opacity(0.09)
      : Color(red: 0.78, green: 0.66, blue: 0.44, opacity: 0.22)
  }

  private var primaryPillBg: Color {
    isDark
      ? Color(red: 0.92, green: 0.70, blue: 0.27)
      : Color(red: 0.88, green: 0.63, blue: 0.17)
  }

  private var primaryPillHoverBg: Color {
    isDark
      ? Color(red: 0.96, green: 0.76, blue: 0.35)
      : Color(red: 0.82, green: 0.56, blue: 0.12)
  }

  private var primaryPillInk: Color {
    isDark
      ? Color(red: 0.12, green: 0.10, blue: 0.07)
      : Color.white
  }

  private var secondaryPillBg: Color {
    isDark
      ? Color.white.opacity(0.085)
      : Color(red: 0.95, green: 0.915, blue: 0.85, opacity: 0.92)
  }

  private var secondaryPillHoverBg: Color {
    isDark
      ? Color.white.opacity(0.145)
      : Color(red: 0.92, green: 0.865, blue: 0.77, opacity: 0.98)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 6) {
        Circle()
          .fill(honeyBarColor)
          .frame(width: 6, height: 6)
        Text(spec.promptText)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(theme.bubbleText)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack(spacing: 6) {
        ForEach(spec.options) { option in
          optionPillButton(option)
        }
      }

      countdownFooter
    }
    .padding(.horizontal, 11)
    .padding(.top, 9)
    .padding(.bottom, 8)
    .background(theme.bubbleBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(
          isHighlightPulsing ? honeyBarColor : theme.bubbleBorder,
          lineWidth: isHighlightPulsing ? 1.8 : 1.0
        )
    )
    .scaleEffect(isHighlightPulsing ? 1.028 : 1.0)
    .shadow(
      color: isHighlightPulsing
        ? honeyBarColor.opacity(isDark ? 0.42 : 0.32)
        : ThemeColorParser.color(hex: theme.activeTheme.bubbleShadowHex, alpha: theme.activeTheme.bubbleShadowAlpha),
      radius: isHighlightPulsing ? 9 : 6,
      y: 3
    )
    .padding(7)
    .environment(\.colorScheme, isDark ? .dark : .light)
    .onChange(of: highlightState.pulseTick) { _, newTicket in
      withAnimation(.easeOut(duration: 0.11)) {
        isHighlightPulsing = true
      }
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 170_000_000)
        guard highlightState.pulseTick == newTicket else { return }
        withAnimation(.easeOut(duration: 0.22)) {
          isHighlightPulsing = false
        }
      }
    }
  }

  private func optionPillButton(_ option: QuickBeatOption) -> some View {
    let hovered = (hoveredOptionId == option.id)
    let fillColor: Color = option.isPrimary
      ? (hovered ? primaryPillHoverBg : primaryPillBg)
      : (hovered ? secondaryPillHoverBg : secondaryPillBg)
    let strokeColor: Color = option.isPrimary ? Color.clear : theme.bubbleBorder.opacity(0.85)
    return Button {
      onSelect(option.id)
    } label: {
      Text(option.label)
        .font(.system(size: 11, weight: option.isPrimary ? .bold : .semibold))
        .foregroundStyle(option.isPrimary ? primaryPillInk : theme.bubbleText)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(fillColor, in: Capsule())
        .overlay(
          Capsule()
            .strokeBorder(strokeColor, lineWidth: 0.8)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .onHover { over in
      hoveredOptionId = over ? option.id : (hoveredOptionId == option.id ? nil : hoveredOptionId)
    }
  }

  private var countdownFooter: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !spec.defaultTrajectoryHint.isEmpty {
        Text(spec.defaultTrajectoryHint)
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(theme.inkMuted)
          .lineLimit(1)
      }
      TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
        let elapsed = max(0.0, timeline.date.timeIntervalSince(startDate))
        let remaining = max(0.0, min(1.0, 1.0 - elapsed / max(0.2, spec.duration)))
        GeometryReader { geo in
          ZStack(alignment: .leading) {
            Capsule().fill(trackBgColor)
            Capsule()
              .fill(honeyBarColor)
              .frame(width: max(0, geo.size.width * CGFloat(remaining)))
          }
        }
        .frame(height: 2.5)
      }
    }
    .padding(.top, 1)
  }
}

struct ClayChoiceBubbleContentView: View {
  let spec: ChoicePromptSpec
  let theme: ThemeController
  let onSelect: (String) -> Void
  let onDismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(spec.title).font(ClayMetrics.fontSegment).foregroundStyle(theme.bubbleText)
          .fixedSize(horizontal: false, vertical: true)
        Spacer()
        ClayActionChip(title: "关闭", theme: theme, action: onDismiss)
      }
      HStack(spacing: 6) {
        ForEach(spec.options, id: \.id) { option in
          ClayActionChip(title: option.label, theme: theme, primary: option.id == spec.options.first?.id) {
            onSelect(option.id)
          }
        }
      }
    }
    .padding(10)
    .background(theme.bubbleBg, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow))
    .overlay(RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow).strokeBorder(theme.bubbleBorder))
    .shadow(color: ThemeColorParser.color(hex: theme.activeTheme.bubbleShadowHex, alpha: theme.activeTheme.bubbleShadowAlpha), radius: 4, y: 2)
    .padding(6)
    .environment(\.colorScheme, theme.isDark ? .dark : .light)
  }
}
