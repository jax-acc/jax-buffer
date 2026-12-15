import AppKit
import Observation
import PetCore
import QuartzCore
import SettingsDomain
import SwiftUI

private struct QuickFlyoutIsActiveKey: EnvironmentKey {
  static let defaultValue = true
}

private struct QuickFlyoutCloseActionKey: EnvironmentKey {
  static let defaultValue: (@MainActor () -> Void)? = nil
}

private struct QuickFlyoutEditingChangedKey: EnvironmentKey {
  static let defaultValue: (@MainActor (Bool) -> Void)? = nil
}

extension EnvironmentValues {
  /// `true` for the currently active Level-2 flyout slot inside the persistent page deck.
  /// Inactive slots stay mounted off-stage so sibling switches are sub-millisecond with zero
  /// AppKit `NSView` teardown/recreation, while gating timers, 1Hz ticks, drag handles & scrolling.
  public var quickFlyoutIsActive: Bool {
    get { self[QuickFlyoutIsActiveKey.self] }
    set { self[QuickFlyoutIsActiveKey.self] = newValue }
  }

  /// Collapses the currently open Level-2 flyout without closing Level-1 (also clears persisted L2 target).
  public var quickFlyoutCloseAction: (@MainActor () -> Void)? {
    get { self[QuickFlyoutCloseActionKey.self] }
    set { self[QuickFlyoutCloseActionKey.self] = newValue }
  }

  /// Reports whether a Level-2 inline card editor is active so `Esc` cancels inline edit instead of closing Quick Panel.
  public var quickFlyoutEditingChanged: (@MainActor (Bool) -> Void)? {
    get { self[QuickFlyoutEditingChangedKey.self] }
    set { self[QuickFlyoutEditingChangedKey.self] = newValue }
  }
}

/// Compact Clay circular close button placed at the trailing edge of Level-2 flyout headers
/// so users can collapse a remembered/pinned Level-2 card without closing the Level-1 Quick Card.
@MainActor
public struct ClayFlyoutCloseButton: View {
  @Bindable var theme: ThemeController
  @Environment(\.quickFlyoutCloseAction) private var closeFlyout
  @State private var isHovered = false

  public init(theme: ThemeController) {
    self.theme = theme
  }

  public var body: some View {
    if let closeFlyout {
      Button {
        closeFlyout()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 8.5, weight: .bold))
          .foregroundStyle(isHovered ? theme.inkPrimary : theme.inkMuted)
          .frame(width: 20, height: 20)
          .background(
            Circle()
              .fill(isHovered ? theme.itemHoverSurface : theme.controlTrackSurface)
          )
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("收起二级面板（下次右键仅打开主面板）", theme: theme)
      .onHover { isHovered = $0 }
    }
  }
}

/// Which side of the Level-1 Quick Card the Level-2 hover flyout panel attaches to.
public enum NaiwaQuickFlyoutSide: Equatable, Sendable {
  case right
  case left
}

/// Identifies which Level-2 hover flyout card is currently presented beside `NaiwaQuickMenuPanel`.
public enum NaiwaQuickFlyoutTarget: Equatable, Hashable, Sendable {
  case pluginModule(String)
  case pluginManager
  case workspaceQuickPrefs

  public var perfLabel: String {
    switch self {
    case .pluginModule(let id): return "plugin:\(id)"
    case .pluginManager: return "pluginManager"
    case .workspaceQuickPrefs: return "workspaceQuickPrefs"
    }
  }

  public var serializedKey: String { perfLabel }

  public init?(serializedKey: String) {
    if serializedKey == "pluginManager" {
      self = .pluginManager
    } else if serializedKey == "workspaceQuickPrefs" {
      self = .workspaceQuickPrefs
    } else if serializedKey.hasPrefix("plugin:") {
      let id = String(serializedKey.dropFirst("plugin:".count))
      guard !id.isEmpty else { return nil }
      self = .pluginModule(id)
    } else {
      return nil
    }
  }
}

/// Lightweight preference snapshot rendered inside the Level-2 `工作台` hover quick-prefs card.
public struct NaiwaQuickWorkspacePrefsSnapshot: Equatable, Sendable {
  public struct ThemeOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let isDark: Bool

    public init(id: String, title: String, isDark: Bool) {
      self.id = id
      self.title = title
      self.isDark = isDark
    }
  }

  public var selectedThemeId: String
  public var availableThemes: [ThemeOption]
  public var petScale: Double
  public var focusProtectionEnabled: Bool
  public var audioEnabled: Bool
  public var audioVolume: Float
  public var developerDebugMode: Bool

  public init(
    selectedThemeId: String = "morning_cream",
    availableThemes: [ThemeOption] = [
      .init(id: "morning_cream", title: "晨霜奶纸", isDark: false),
      .init(id: "midnight_frog", title: "夜炭奶蛙", isDark: true),
    ],
    petScale: Double = 1.0,
    focusProtectionEnabled: Bool = true,
    audioEnabled: Bool = true,
    audioVolume: Float = 0.55,
    developerDebugMode: Bool = false
  ) {
    self.selectedThemeId = selectedThemeId
    self.availableThemes = availableThemes
    self.petScale = petScale
    self.focusProtectionEnabled = focusProtectionEnabled
    self.audioEnabled = audioEnabled
    self.audioVolume = audioVolume
    self.developerDebugMode = developerDebugMode
  }
}

/// Pure, unit-testable screen-edge placement & diagonal safe-triangle geometry for Level-2 flyouts.
public enum NaiwaQuickFlyoutGeometry {
  public static let cardWidth: CGFloat = 368
  public static let cardHeight: CGFloat = 486
  public static let shadowMargin: CGFloat = 12
  public static let visualGap: CGFloat = 4
  public static let fixedPanelSize = NSSize(
    width: cardWidth + shadowMargin * 2,
    height: cardHeight + shadowMargin * 2
  )

  /// Computes a screen-safe, edge-flipping frame aligned identically to the Level-1 Quick Card height.
  public static func secondaryPanelFrame(
    primaryFrame: NSRect,
    secondarySize: NSSize = fixedPanelSize,
    preferredSide: NaiwaQuickFlyoutSide = .right,
    visibleFrame vf: NSRect
  ) -> (frame: NSRect, side: NaiwaQuickFlyoutSide) {
    let margin: CGFloat = 10
    let primaryVisual = primaryFrame.insetBy(dx: shadowMargin, dy: shadowMargin)
    let secondaryVisualW = max(1, secondarySize.width - shadowMargin * 2)
    let secondaryVisualH = max(1, secondarySize.height - shadowMargin * 2)

    let rightVisualX = primaryVisual.maxX + visualGap
    let leftVisualX = primaryVisual.minX - visualGap - secondaryVisualW

    let fitsRight = (rightVisualX + secondaryVisualW <= vf.maxX - margin)
    let fitsLeft = (leftVisualX >= vf.minX + margin)

    let chosenSide: NaiwaQuickFlyoutSide
    if preferredSide == .right {
      if fitsRight {
        chosenSide = .right
      } else if fitsLeft {
        chosenSide = .left
      } else {
        let rightSpace = vf.maxX - primaryVisual.maxX
        let leftSpace = primaryVisual.minX - vf.minX
        chosenSide = (rightSpace >= leftSpace) ? .right : .left
      }
    } else {
      if fitsLeft {
        chosenSide = .left
      } else if fitsRight {
        chosenSide = .right
      } else {
        let rightSpace = vf.maxX - primaryVisual.maxX
        let leftSpace = primaryVisual.minX - vf.minX
        chosenSide = (leftSpace >= rightSpace) ? .left : .right
      }
    }

    let rawVisualX = (chosenSide == .right) ? rightVisualX : leftVisualX
    let minVisualX = vf.minX + margin
    let maxVisualX = max(minVisualX, vf.maxX - margin - secondaryVisualW)
    let clampedVisualX = round(min(max(minVisualX, rawVisualX), maxVisualX))

    let minVisualY = vf.minY + margin
    let maxVisualY = max(minVisualY, vf.maxY - margin - secondaryVisualH)
    let clampedVisualY = round(min(max(minVisualY, primaryVisual.minY), maxVisualY))

    let frame = NSRect(
      x: clampedVisualX - shadowMargin,
      y: clampedVisualY - shadowMargin,
      width: secondarySize.width,
      height: secondarySize.height
    )
    return (frame, chosenSide)
  }

  /// Diagonal Safe-Triangle (Aim-Cone) check preventing accidental row flicker when the user moves
  /// their cursor diagonally from a Level-1 row into the open Level-2 panel.
  public static func isPointInsideAimTriangle(
    point p: NSPoint,
    anchor a: NSPoint,
    secondaryVisualRect rect: NSRect,
    side: NaiwaQuickFlyoutSide,
    verticalPad: CGFloat = 28
  ) -> Bool {
    guard rect.width > 1, rect.height > 1 else { return false }

    // Bridge zone directly between primary edge & secondary near edge
    let bridgeMinY = rect.minY - 8
    let bridgeMaxY = rect.maxY + 8
    if p.y >= bridgeMinY && p.y <= bridgeMaxY {
      if side == .right && p.x >= rect.minX - visualGap - 8 && p.x <= rect.maxX {
        return true
      }
      if side == .left && p.x <= rect.maxX + visualGap + 8 && p.x >= rect.minX {
        return true
      }
    }

    // Must be moving toward the secondary panel (not away from it)
    let targetEdgeX = (side == .right) ? rect.minX : rect.maxX
    if side == .right && (p.x < a.x - 2 || a.x >= targetEdgeX) { return false }
    if side == .left && (p.x > a.x + 2 || a.x <= targetEdgeX) { return false }

    let b = NSPoint(x: targetEdgeX, y: rect.maxY + verticalPad)
    let c = NSPoint(x: targetEdgeX, y: rect.minY - verticalPad)
    return pointInTriangle(p, a, b, c)
  }

  /// Distinguishes true horizontal/diagonal transit toward Level-2 from pure vertical row scanning
  /// inside Level-1 so moving straight up/down between sibling rows never suffers aim-hold lag.
  public static func isHeadingTowardSecondary(
    from prev: NSPoint,
    to curr: NSPoint,
    side: NaiwaQuickFlyoutSide
  ) -> Bool {
    let dx = curr.x - prev.x
    let dy = curr.y - prev.y
    let towardDelta = (side == .right) ? dx : -dx
    guard towardDelta > 2.0 else { return false }
    return towardDelta >= abs(dy) * 0.65
  }

  private static func pointInTriangle(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint, _ c: NSPoint) -> Bool {
    @inline(__always) func cross(_ p1: NSPoint, _ p2: NSPoint, _ p3: NSPoint) -> CGFloat {
      (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
    }
    let d1 = cross(p, a, b)
    let d2 = cross(p, b, c)
    let d3 = cross(p, c, a)
    let hasNeg = (d1 < 0) || (d2 < 0) || (d3 < 0)
    let hasPos = (d1 > 0) || (d2 > 0) || (d3 > 0)
    return !(hasNeg && hasPos)
  }
}

/// Zero-flicker hover & pin coordinator governing Level-1 -> Level-2 flyout transitions.
@MainActor
@Observable
public final class NaiwaQuickFlyoutCoordinator {
  public private(set) var activeTarget: NaiwaQuickFlyoutTarget? = nil
  /// Persistent ordered deck of Level-2 targets visited during the current Quick Card session.
  /// Keeping visited slots mounted eliminates AppKit `NSView` / `NSScrollView` / `NSTextField`
  /// teardown & recreation stutter when hovering back and forth between sibling Level-2 cards.
  public private(set) var mountedTargets: [NaiwaQuickFlyoutTarget] = []
  public private(set) var isPinnedByInteraction: Bool = false
  public private(set) var resolvedSide: NaiwaQuickFlyoutSide = .right
  public private(set) var refreshRevision: Int = 0
  @ObservationIgnored public var isEditingInlineText: Bool = false

  @ObservationIgnored public var enterDelayMs: Int = 50
  @ObservationIgnored public var switchDelayMs: Int = 24
  @ObservationIgnored public var aimHoldMs: Int = 150
  @ObservationIgnored public var exitGraceMs: Int = 380

  @ObservationIgnored public var primaryVisualRectProvider: (() -> NSRect?)?
  @ObservationIgnored public var secondaryVisualRectProvider: (() -> NSRect?)?
  @ObservationIgnored public var onTargetChanged: ((NaiwaQuickFlyoutTarget?) -> Void)?
  @ObservationIgnored public var onRequestPrimaryRefresh: (() -> Void)?

  @ObservationIgnored private var hoveredTrigger: NaiwaQuickFlyoutTarget? = nil
  @ObservationIgnored private var isPointerInsideSecondary: Bool = false
  @ObservationIgnored private var lastOpenedAnchorScreen: NSPoint? = nil
  @ObservationIgnored private var lastPointerSample: (point: NSPoint, time: CFTimeInterval)? = nil
  @ObservationIgnored private var previousPointerSample: (point: NSPoint, time: CFTimeInterval)? = nil
  @ObservationIgnored private var lastHoverEnterTime: CFTimeInterval? = nil
  @ObservationIgnored public private(set) var lastCommitWaitMs: Double = 0
  @ObservationIgnored public private(set) var lastCommitWasWarmCacheHit: Bool = false
  @ObservationIgnored private var pendingOpenTask: Task<Void, Never>?
  @ObservationIgnored private var pendingExitTask: Task<Void, Never>?
  @ObservationIgnored private var cachedPluginViews: [String: AnyView] = [:]

  public init() {}

  public func setResolvedSide(_ side: NaiwaQuickFlyoutSide) {
    if resolvedSide != side {
      resolvedSide = side
    }
  }

  public func bumpRefreshRevision() {
    refreshRevision &+= 1
    onRequestPrimaryRefresh?()
  }

  public func evictMountedTarget(_ target: NaiwaQuickFlyoutTarget) {
    mountedTargets.removeAll { $0 == target }
    if case .pluginModule(let id) = target {
      cachedPluginViews.removeValue(forKey: id)
    }
    if activeTarget == target {
      activeTarget = nil
      onTargetChanged?(nil)
    }
  }

  public func cachedOrBuildPluginView(
    forModule moduleId: String,
    builder: () -> AnyView?
  ) -> AnyView? {
    if let hit = cachedPluginViews[moduleId] { return hit }
    let built = builder()
    if let built {
      cachedPluginViews[moduleId] = built
    }
    return built
  }

  private func recordPointerSample(_ point: NSPoint, now: CFTimeInterval = CACurrentMediaTime()) {
    if let last = lastPointerSample {
      if hypot(point.x - last.point.x, point.y - last.point.y) >= 2.0 {
        previousPointerSample = last
        lastPointerSample = (point, now)
      }
    } else {
      lastPointerSample = (point, now)
    }
  }

  public func hoverEnteredTrigger(_ target: NaiwaQuickFlyoutTarget, pointerScreen: NSPoint = NSEvent.mouseLocation) {
    // Never let incidental cursor movement across another trigger un-pin or hijack an actively pinned
    // (or persisted-restored) Level-2 panel; users switch pinned Level-2 explicitly via click!
    guard !isPinnedByInteraction else { return }
    let now = CACurrentMediaTime()
    let prevPoint = lastPointerSample?.point
    recordPointerSample(pointerScreen, now: now)
    hoveredTrigger = target
    lastHoverEnterTime = now
    pendingExitTask?.cancel()
    pendingExitTask = nil

    if activeTarget == target {
      pendingOpenTask?.cancel()
      pendingOpenTask = nil
      lastOpenedAnchorScreen = pointerScreen
      return
    }

    pendingOpenTask?.cancel()
    let delayMs: Int
    if activeTarget == nil {
      delayMs = enterDelayMs
    } else if let anchor = lastOpenedAnchorScreen,
              let secRect = secondaryVisualRectProvider?(),
              NaiwaQuickFlyoutGeometry.isPointInsideAimTriangle(
                point: pointerScreen,
                anchor: anchor,
                secondaryVisualRect: secRect,
                side: resolvedSide
              ),
              let motionOrigin = prevPoint ?? previousPointerSample?.point,
              NaiwaQuickFlyoutGeometry.isHeadingTowardSecondary(
                from: motionOrigin,
                to: pointerScreen,
                side: resolvedSide
              ) {
      delayMs = aimHoldMs
    } else {
      delayMs = switchDelayMs
    }

    pendingOpenTask = Task { [weak self] in
      if delayMs > 0 {
        do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
      }
      guard !Task.isCancelled, let self, self.hoveredTrigger == target else { return }
      guard !self.isPointerInsideSecondary else { return }
      self.commitTarget(target, pinned: false, anchorScreen: NSEvent.mouseLocation)
    }
  }

  public func hoverExitedTrigger(_ target: NaiwaQuickFlyoutTarget) {
    guard hoveredTrigger == target else { return }
    hoveredTrigger = nil
    pendingOpenTask?.cancel()
    pendingOpenTask = nil
    scheduleExitIfEligible()
  }

  /// Immediate open (e.g. clicking an expandable row or restoring a persisted Level-2 panel on reopen).
  /// Pass `forceNotify: true` when re-attaching a warm coordinator whose `activeTarget` was preserved
  /// across `suspendForPersistentHide()` so `NaiwaQuickMenuPanel` always re-shows the secondary panel.
  public func openImmediately(
    _ target: NaiwaQuickFlyoutTarget,
    pinned: Bool = true,
    forceNotify: Bool = false
  ) {
    pendingOpenTask?.cancel()
    pendingOpenTask = nil
    pendingExitTask?.cancel()
    pendingExitTask = nil
    lastHoverEnterTime = nil
    commitTarget(target, pinned: pinned, anchorScreen: NSEvent.mouseLocation, forceNotify: forceNotify)
  }

  /// Toggles a pinned target closed if already pinned open, otherwise pins it open immediately.
  public func toggleOrOpenImmediately(_ target: NaiwaQuickFlyoutTarget) {
    if activeTarget == target && isPinnedByInteraction {
      close(notify: true)
    } else {
      openImmediately(target, pinned: true)
    }
  }

  /// Suspends hover timers while hiding the persistent panel WITHOUT tearing down mounted Level-2 views.
  public func suspendForPersistentHide() {
    pendingOpenTask?.cancel()
    pendingOpenTask = nil
    pendingExitTask?.cancel()
    pendingExitTask = nil
    hoveredTrigger = nil
    isPointerInsideSecondary = false
    isEditingInlineText = false
  }

  public func hoverChangedOnSecondary(_ hovering: Bool) {
    isPointerInsideSecondary = hovering
    if hovering {
      pendingExitTask?.cancel()
      pendingExitTask = nil
      pendingOpenTask?.cancel()
      pendingOpenTask = nil
    } else {
      scheduleExitIfEligible()
    }
  }

  /// Authoritative AppKit screen-space pointer tracker — completely immune to SwiftUI `.onHover`
  /// dropouts on non-key child `NSPanel` windows and wide diagonal transits across Level-1 -> Level-2!
  public func handlePointerMoved(screenPoint: NSPoint) {
    guard activeTarget != nil else { return }
    recordPointerSample(screenPoint)
    if let secRect = secondaryVisualRectProvider?() {
      let insideSecondary = secRect.insetBy(dx: -10, dy: -10).contains(screenPoint)
      if insideSecondary {
        isPointerInsideSecondary = true
        pendingExitTask?.cancel()
        pendingExitTask = nil
        pendingOpenTask?.cancel()
        pendingOpenTask = nil
        return
      } else if isPointerInsideSecondary {
        isPointerInsideSecondary = false
      }
    }
    if isPointerProtectedInCorridor(screenPoint) {
      pendingExitTask?.cancel()
      pendingExitTask = nil
    } else {
      scheduleExitIfEligible()
    }
  }

  /// Returns `true` while the cursor is inside Level-2, inside Level-1, or inside the bridge strip
  /// connecting the two cards, so traversing from ANY trigger row (even across to a left-flipped flyout)
  /// NEVER prematurely collapses the hover panel!
  public func isPointerProtectedInCorridor(_ screenPoint: NSPoint) -> Bool {
    guard activeTarget != nil else { return false }
    if let secRect = secondaryVisualRectProvider?() {
      if secRect.insetBy(dx: -10, dy: -10).contains(screenPoint) {
        return true
      }
      if let primRect = primaryVisualRectProvider?() {
        if primRect.insetBy(dx: -6, dy: -6).contains(screenPoint) {
          return true
        }
        let bridge = primRect.union(secRect).insetBy(dx: -8, dy: -10)
        if bridge.contains(screenPoint) {
          return true
        }
      }
      if let anchor = lastOpenedAnchorScreen,
         NaiwaQuickFlyoutGeometry.isPointInsideAimTriangle(
           point: screenPoint,
           anchor: anchor,
           secondaryVisualRect: secRect,
           side: resolvedSide
         ) {
        return true
      }
    }
    return false
  }

  /// Auto-pins the open secondary panel once the user clicks, focuses an input, toggles, or drags inside it.
  public func markInteracted() {
    guard activeTarget != nil else { return }
    isPinnedByInteraction = true
    pendingExitTask?.cancel()
    pendingExitTask = nil
  }

  public func close(notify: Bool = true) {
    pendingOpenTask?.cancel()
    pendingOpenTask = nil
    pendingExitTask?.cancel()
    pendingExitTask = nil
    hoveredTrigger = nil
    isPointerInsideSecondary = false
    isPinnedByInteraction = false
    isEditingInlineText = false
    lastOpenedAnchorScreen = nil
    lastPointerSample = nil
    previousPointerSample = nil
    lastHoverEnterTime = nil
    if activeTarget != nil {
      activeTarget = nil
      if notify {
        onTargetChanged?(nil)
      }
    }
  }

  private func commitTarget(
    _ target: NaiwaQuickFlyoutTarget,
    pinned: Bool,
    anchorScreen: NSPoint,
    forceNotify: Bool = false
  ) {
    let now = CACurrentMediaTime()
    lastCommitWaitMs = lastHoverEnterTime.map { max(0, (now - $0) * 1000.0) } ?? 0
    lastHoverEnterTime = nil
    ClayHoverTooltipController.shared.hideAll()
    lastOpenedAnchorScreen = anchorScreen
    isPinnedByInteraction = pinned
    let wasWarm = mountedTargets.contains(target)
    lastCommitWasWarmCacheHit = wasWarm
    if !wasWarm {
      mountedTargets.append(target)
    }
    let changed = (activeTarget != target)
    activeTarget = target
    if changed || forceNotify {
      onTargetChanged?(target)
    }
  }

  private func scheduleExitIfEligible() {
    guard activeTarget != nil,
          !isPinnedByInteraction,
          !isPointerInsideSecondary,
          hoveredTrigger == nil,
          !DeliveryEngine.shared.isInternalDragActive else { return }
    if isPointerProtectedInCorridor(NSEvent.mouseLocation) {
      pendingExitTask?.cancel()
      pendingExitTask = nil
      return
    }
    // Never cancel & re-allocate an exit Task on every pixel of pointer movement!
    guard pendingExitTask == nil else { return }
    let grace = exitGraceMs
    pendingExitTask = Task { [weak self] in
      if grace > 0 {
        do { try await Task.sleep(for: .milliseconds(grace)) } catch { return }
      }
      guard !Task.isCancelled, let self else { return }
      self.pendingExitTask = nil
      guard !self.isPinnedByInteraction,
            !self.isPointerInsideSecondary,
            self.hoveredTrigger == nil,
            !DeliveryEngine.shared.isInternalDragActive else { return }
      if self.isPointerProtectedInCorridor(NSEvent.mouseLocation) {
        return
      }
      self.close()
    }
  }
}

/// `NSHostingView` subclass that measures exact SwiftUI layout latency during Level-1 / Level-2
/// menu opens & target switches and reports it to `PetPerfLogger` (zero overhead when idle).
@MainActor
final class InstrumentedMenuHostingView<Content: View>: NSHostingView<Content> {
  private struct PendingMetric {
    let id: UInt64
    let kind: String
    let target: String
    let startedAt: CFTimeInterval
    let commitMs: Double
    let waitMs: Double
    let warmHit: Bool
  }

  private var nextMetricID: UInt64 = 0
  private var pendingMetric: PendingMetric?

  func armMenuMetric(
    kind: String,
    target: String,
    startedAt: CFTimeInterval,
    commitMs: Double,
    waitMs: Double,
    warmHit: Bool
  ) {
    nextMetricID &+= 1
    let id = nextMetricID
    let metric = PendingMetric(
      id: id,
      kind: kind,
      target: target,
      startedAt: startedAt,
      commitMs: commitMs,
      waitMs: waitMs,
      warmHit: warmHit
    )
    pendingMetric = metric
    // Fallback if a pure-layer warm switch skips AppKit `layout()` altogether.
    DispatchQueue.main.async { [weak self] in
      guard let self, let pending = self.pendingMetric, pending.id == id else { return }
      self.pendingMetric = nil
      let totalMs = (CACurrentMediaTime() - pending.startedAt) * 1000.0
      PetPerfLogger.shared.recordMenuAction(
        kind: pending.kind,
        target: pending.target,
        ms: max(pending.commitMs, totalMs),
        waitMs: pending.waitMs,
        detail: String(
          format: "commit=%.2fms layout=0.00ms warm=%d subviews=%d",
          pending.commitMs, pending.warmHit ? 1 : 0, Self.countRecursiveSubviews(self)
        )
      )
    }
  }

  override func layout() {
    guard let metric = pendingMetric else {
      super.layout()
      return
    }
    pendingMetric = nil
    let tLayout = CACurrentMediaTime()
    super.layout()
    let tEnd = CACurrentMediaTime()
    let layoutMs = (tEnd - tLayout) * 1000.0
    let totalMs = (tEnd - metric.startedAt) * 1000.0
    PetPerfLogger.shared.recordMenuAction(
      kind: metric.kind,
      target: metric.target,
      ms: max(layoutMs, totalMs),
      waitMs: metric.waitMs,
      detail: String(
        format: "commit=%.2fms layout=%.2fms warm=%d subviews=%d",
        metric.commitMs, layoutMs, metric.warmHit ? 1 : 0, Self.countRecursiveSubviews(self)
      )
    )
  }

  private static func countRecursiveSubviews(_ view: NSView) -> Int {
    var total = 0
    for child in view.subviews {
      total += 1 + countRecursiveSubviews(child)
    }
    return total
  }
}

/// Mutable reference box allowing the reused warm Level-2 `NSHostingView` to always invoke the
/// latest `NaiwaQuickMenuActions` closures across close/reopen without rebuilding SwiftUI subtrees.
@MainActor
final class NaiwaQuickSecondaryActionsBox {
  var actions: NaiwaQuickMenuActions
  init(actions: NaiwaQuickMenuActions) {
    self.actions = actions
  }
}

/// Persistent single-instance borderless `NSPanel` mounted as a `childWindow` beside `NaiwaQuickMenuPanel`.
/// Reuses ONE window instance and ONE persistent page deck across all sibling hover transitions.
@MainActor
public final class NaiwaQuickSecondaryPanel: NSPanel {
  private var hostingView: InstrumentedMenuHostingView<NaiwaQuickSecondaryRootView>?
  private var actionsBox: NaiwaQuickSecondaryActionsBox?
  private var isCurrentlyShown: Bool = false
  private var lastPositionedPrimaryFrame: NSRect? = nil
  private var lastPositionedPreferredSide: NaiwaQuickFlyoutSide? = nil

  public init() {
    super.init(
      contentRect: NSRect(origin: .zero, size: NaiwaQuickFlyoutGeometry.fixedPanelSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 4)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    isMovableByWindowBackground = false
  }

  public override var canBecomeKey: Bool { true }
  public override var canBecomeMain: Bool { false }

  /// Visual card rect in screen coordinates (excluding invisible shadow padding) for safe-triangle tests.
  public var visualScreenRect: NSRect {
    frame.insetBy(dx: NaiwaQuickFlyoutGeometry.shadowMargin, dy: NaiwaQuickFlyoutGeometry.shadowMargin)
  }

  public var isShowingAttached: Bool {
    isCurrentlyShown
  }

  public func attachAndShow(
    beside primaryPanel: NSPanel,
    preferredSide: NaiwaQuickFlyoutSide,
    coordinator: NaiwaQuickFlyoutCoordinator,
    theme: ThemeController,
    actions: NaiwaQuickMenuActions,
    animated: Bool = true
  ) {
    let tStart = CACurrentMediaTime()
    let targetLabel = coordinator.activeTarget?.perfLabel ?? "none"
    let wasAlreadyShown = isCurrentlyShown

    // Only update NSWindow.appearance when it actually differs (avoids expensive AppKit full-tree relayout).
    let desiredAppearance = theme.nsAppearance
    if appearance?.name != desiredAppearance?.name {
      appearance = desiredAppearance
    }

    if let box = actionsBox {
      box.actions = actions
    }

    // Ultra-fast O(1) path when Level-2 is already visible and Level-1 hasn't moved:
    // ZERO NSScreen scans, ZERO setFrame, ZERO WindowServer IPC!
    if isCurrentlyShown,
       hostingView != nil,
       lastPositionedPrimaryFrame == primaryPanel.frame,
       lastPositionedPreferredSide == preferredSide {
      let commitMs = (CACurrentMediaTime() - tStart) * 1000.0
      hostingView?.armMenuMetric(
        kind: "L2_SWITCH",
        target: targetLabel,
        startedAt: tStart,
        commitMs: commitMs,
        waitMs: coordinator.lastCommitWaitMs,
        warmHit: coordinator.lastCommitWasWarmCacheHit
      )
      return
    }

    let screen = primaryPanel.screen
      ?? NSScreen.screens.first(where: { $0.frame.intersects(primaryPanel.frame) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let placement = NaiwaQuickFlyoutGeometry.secondaryPanelFrame(
      primaryFrame: primaryPanel.frame,
      secondarySize: NaiwaQuickFlyoutGeometry.fixedPanelSize,
      preferredSide: preferredSide,
      visibleFrame: vf
    )
    coordinator.setResolvedSide(placement.side)
    lastPositionedPrimaryFrame = primaryPanel.frame
    lastPositionedPreferredSide = preferredSide

    if hostingView == nil {
      let box = NaiwaQuickSecondaryActionsBox(actions: actions)
      actionsBox = box
      let root = NaiwaQuickSecondaryRootView(
        coordinator: coordinator,
        theme: theme,
        actionsBox: box
      )
      let host = InstrumentedMenuHostingView(rootView: root)
      host.safeAreaRegions = []
      host.wantsLayer = true
      host.layer?.backgroundColor = NSColor.clear.cgColor
      contentView = host
      hostingView = host
    }

    if isCurrentlyShown {
      // Already visible, only primary frame/edge moved: update origin cleanly without re-ordering!
      if abs(frame.minX - placement.frame.minX) > 1 || abs(frame.minY - placement.frame.minY) > 1 {
        setFrame(placement.frame, display: false)
      }
      let commitMs = (CACurrentMediaTime() - tStart) * 1000.0
      hostingView?.armMenuMetric(
        kind: "L2_SWITCH",
        target: targetLabel,
        startedAt: tStart,
        commitMs: commitMs,
        waitMs: coordinator.lastCommitWaitMs,
        warmHit: coordinator.lastCommitWasWarmCacheHit
      )
      return
    }

    isCurrentlyShown = true
    if parent !== primaryPanel {
      parent?.removeChildWindow(self)
      primaryPanel.addChildWindow(self, ordered: .above)
    }

    setFrame(placement.frame, display: false)
    if animated {
      // Pure GPU compositor opacity fade (NO `animator().setFrame(..., display: true)` relayout hitch!).
      alphaValue = 0.0
      orderFrontRegardless()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.09
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
        animator().alphaValue = 1.0
      }
    } else {
      alphaValue = 1.0
      orderFrontRegardless()
    }

    let commitMs = (CACurrentMediaTime() - tStart) * 1000.0
    hostingView?.armMenuMetric(
      kind: wasAlreadyShown ? "L2_SWITCH" : "L2_OPEN",
      target: targetLabel,
      startedAt: tStart,
      commitMs: commitMs,
      waitMs: coordinator.lastCommitWaitMs,
      warmHit: coordinator.lastCommitWasWarmCacheHit
    )
  }

  public func hide(detachFrom primaryPanel: NSPanel?, animated: Bool = false) {
    guard isCurrentlyShown || isVisible else { return }
    isCurrentlyShown = false
    lastPositionedPrimaryFrame = nil
    lastPositionedPreferredSide = nil
    if let p = primaryPanel, parent === p {
      p.removeChildWindow(self)
    } else {
      parent?.removeChildWindow(self)
    }
    if animated {
      NSAnimationContext.runAnimationGroup({ ctx in
        ctx.duration = 0.08
        animator().alphaValue = 0.0
      }, completionHandler: { [weak self] in
        Task { @MainActor in
          guard let self, !self.isCurrentlyShown else { return }
          self.orderOut(nil)
          self.alphaValue = 1.0
        }
      })
    } else {
      orderOut(nil)
      alphaValue = 1.0
    }
  }

  public func teardown(from primaryPanel: NSPanel?) {
    hide(detachFrom: primaryPanel, animated: false)
    hostingView = nil
    actionsBox = nil
    contentView = nil
  }

  public func flushLayoutForTesting() {
    hostingView?.layoutSubtreeIfNeeded()
  }

  public func renderBitmapRep() -> NSBitmapImageRep? {
    guard let host = hostingView else { return nil }
    host.layoutSubtreeIfNeeded()
    displayIfNeeded()
    CATransaction.flush()
    let bounds = host.bounds
    guard bounds.width > 1, bounds.height > 1,
          let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
      return nil
    }
    host.cacheDisplay(in: bounds, to: rep)
    return rep
  }
}

// MARK: - Level-2 Root Shell (100% Clay UI Kit v1.0, Persistent Zero-Teardown Page Deck)

public struct NaiwaQuickSecondaryRootView: View {
  @Bindable var coordinator: NaiwaQuickFlyoutCoordinator
  @Bindable var theme: ThemeController
  private let actionsBox: NaiwaQuickSecondaryActionsBox

  public init(
    coordinator: NaiwaQuickFlyoutCoordinator,
    theme: ThemeController,
    actions: NaiwaQuickMenuActions
  ) {
    self.coordinator = coordinator
    self.theme = theme
    self.actionsBox = NaiwaQuickSecondaryActionsBox(actions: actions)
  }

  init(
    coordinator: NaiwaQuickFlyoutCoordinator,
    theme: ThemeController,
    actionsBox: NaiwaQuickSecondaryActionsBox
  ) {
    self.coordinator = coordinator
    self.theme = theme
    self.actionsBox = actionsBox
  }

  public var body: some View {
    ZStack(alignment: .topLeading) {
      // Blank-space double-click inside Level-2 dismisses the persistent panel cleanly without touching foreground controls.
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
          actionsBox.actions.onDismiss()
        }

      if coordinator.mountedTargets.isEmpty {
        Color.clear
      } else {
        ForEach(coordinator.mountedTargets, id: \.self) { target in
          let isActive = (coordinator.activeTarget == target)
          _NaiwaQuickFlyoutSlot(
            target: target,
            coordinator: coordinator,
            theme: theme,
            actionsBox: actionsBox
          )
          .environment(\.quickFlyoutIsActive, isActive)
          .environment(\.quickFlyoutCloseAction, { coordinator.close(notify: true) })
          .environment(\.quickFlyoutEditingChanged, { editing in
            coordinator.isEditingInlineText = editing
          })
          .opacity(isActive ? 1 : 0)
          .offset(x: isActive ? 0 : 2048)
          .allowsHitTesting(isActive)
          .disabled(!isActive)
          .accessibilityHidden(!isActive)
          .zIndex(isActive ? 1 : 0)
        }
      }
    }
    .animation(nil, value: coordinator.activeTarget)
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(
      width: NaiwaQuickFlyoutGeometry.cardWidth,
      height: NaiwaQuickFlyoutGeometry.cardHeight,
      alignment: .topLeading
    )
    .clipped()
    .background {
      ZStack {
        // Shadow strictly on the static RoundedRectangle so CA uses a static shadowPath
        // instead of offscreen-blurring live child ScrollViews / TextFields on every frame!
        RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
          .fill(theme.windowBackground)
          .shadow(color: Color.black.opacity(theme.isDark ? 0.42 : 0.14), radius: 12, x: 0, y: 5)
        ClayPaperGrainOverlay(isDark: theme.isDark)
          .clipShape(RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous))
      }
    }
    .overlay(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
        .stroke(theme.borderColor, lineWidth: 0.8)
    )
    .padding(NaiwaQuickFlyoutGeometry.shadowMargin)
    .onHover { hovering in
      coordinator.hoverChangedOnSecondary(hovering)
    }
    .simultaneousGesture(
      TapGesture().onEnded {
        coordinator.markInteracted()
      }
    )
    .preferredColorScheme(theme.isDark ? .dark : .light)
  }
}

/// Persistent flyout slot that resolves plugin `AnyView` ONCE via coordinator cache
/// and keeps the mounted SwiftUI/AppKit subtree alive across sibling hover switches.
private struct _NaiwaQuickFlyoutSlot: View {
  let target: NaiwaQuickFlyoutTarget
  let coordinator: NaiwaQuickFlyoutCoordinator
  let theme: ThemeController
  let actionsBox: NaiwaQuickSecondaryActionsBox

  var body: some View {
    switch target {
    case .pluginModule(let moduleId):
      if let pluginView = coordinator.cachedOrBuildPluginView(forModule: moduleId, builder: {
        actionsBox.actions.pluginFlyoutViewProvider(
          moduleId,
          { actionsBox.actions.onDismiss() },
          { coordinator.markInteracted() }
        )
      }) {
        pluginView
      } else {
        VStack(alignment: .leading, spacing: 8) {
          Text("模块未就绪")
            .font(ClayMetrics.fontSubTitle)
            .foregroundStyle(theme.inkPrimary)
          Text("该扩展模块暂未开启或未提供快捷二级面板。")
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkMuted)
          Spacer(minLength: 0)
        }
      }

    case .pluginManager:
      QuickPluginManagerFlyoutView(
        coordinator: coordinator,
        theme: theme,
        actionsBox: actionsBox
      )

    case .workspaceQuickPrefs:
      QuickWorkspacePrefsFlyoutView(
        coordinator: coordinator,
        theme: theme,
        actionsBox: actionsBox
      )
    }
  }
}

// MARK: - Built-in Level-2 View A: 扩展模块管理 (Zero-Jump Live Toggles)

private struct QuickPluginManagerFlyoutView: View {
  @Bindable var coordinator: NaiwaQuickFlyoutCoordinator
  @Bindable var theme: ThemeController
  let actionsBox: NaiwaQuickSecondaryActionsBox

  private var actions: NaiwaQuickMenuActions { actionsBox.actions }

  @Environment(\.quickFlyoutIsActive) private var isFlyoutActive
  @State private var items: [NaiwaQuickPluginToggleItem] = []

  var body: some View {
    let enabledCount = items.filter(\.isEnabled).count
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "square.grid.2x2.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(theme.accentPrimary)
        Text("管理扩展模块")
          .font(ClayMetrics.fontSubTitle)
          .foregroundStyle(theme.inkPrimary)
        Spacer(minLength: 4)
        Text("\(enabledCount)/\(items.count) 已开启")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 6.5)
          .padding(.vertical, 2)
          .background(theme.activeWashSurface, in: Capsule())
        ClayFlyoutCloseButton(theme: theme)
      }

      Text("按需开启，关闭后零后台驻留；开启后悬停左侧模块行即可原地操作。")
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.inkMuted)
        .lineLimit(2)

      ScrollView(.vertical) {
        VStack(spacing: 6) {
          ForEach(items) { item in
            HStack(spacing: 8) {
              VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                  .font(ClayMetrics.fontSegment)
                  .foregroundStyle(theme.inkPrimary)
                  .lineLimit(1)
                Text(item.subtitle)
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(theme.inkMuted)
                  .lineLimit(2)
              }
              Spacer(minLength: 4)
              ClayToggle(
                isOn: Binding(
                  get: { item.isEnabled },
                  set: { next in
                    coordinator.markInteracted()
                    actions.onTogglePluginModule(item.id, next)
                    if !next {
                      coordinator.evictMountedTarget(.pluginModule(item.id))
                    }
                    reload()
                    coordinator.bumpRefreshRevision()
                  }
                ),
                theme: theme
              )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
          }
        }
        .padding(.bottom, 2)
      }
      .scrollIndicators(.hidden)
      .scrollDisabled(!isFlyoutActive)
    }
    .onAppear { reload() }
    .onChange(of: isFlyoutActive) { _, active in
      if active { reload() }
    }
    .onChange(of: coordinator.refreshRevision) { _, _ in reload() }
  }

  private func reload() {
    items = actions.pluginToggleItemsProvider()
  }
}

// MARK: - Built-in Level-2 View B: 桌面快调 & 工作台直达 (Hover on `工作台`)

private struct QuickWorkspacePrefsFlyoutView: View {
  @Bindable var coordinator: NaiwaQuickFlyoutCoordinator
  @Bindable var theme: ThemeController
  let actionsBox: NaiwaQuickSecondaryActionsBox

  private var actions: NaiwaQuickMenuActions { actionsBox.actions }

  @Environment(\.quickFlyoutIsActive) private var isFlyoutActive
  @State private var prefs: NaiwaQuickWorkspacePrefsSnapshot = .init()

  var body: some View {
    let scaleTier = PetScaleTier(scale: prefs.petScale)

    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "slider.horizontal.3")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(theme.accentPrimary)
        Text("桌面快调")
          .font(ClayMetrics.fontSubTitle)
          .foregroundStyle(theme.inkPrimary)
        Spacer(minLength: 4)
        Button {
          actions.onDismiss()
          actions.onOpenCompanionWindow()
        } label: {
          HStack(spacing: 3) {
            Text("大工作台")
              .font(ClayMetrics.fontTag)
            Image(systemName: "arrow.up.right")
              .font(.system(size: 8.5, weight: .semibold))
          }
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip("打开完整奶蛙伴侣与偏好大工作台", theme: theme)
        ClayFlyoutCloseButton(theme: theme)
      }

      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 6) {
          // 1. Paper Theme (single compact row — saves ~26pt so bottom jump buttons never clip!)
          HStack(spacing: 8) {
            Text("纸面主题")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .fixedSize()
            HStack(spacing: 3) {
              ForEach(prefs.availableThemes) { opt in
                let isSelected = (prefs.selectedThemeId == opt.id)
                Button {
                  coordinator.markInteracted()
                  prefs.selectedThemeId = opt.id
                  actions.onSelectTheme(opt.id)
                } label: {
                  Text(opt.title)
                    .font(ClayMetrics.fontTag)
                    .foregroundStyle(isSelected ? theme.onAccentText : theme.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(
                      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                        .fill(isSelected ? theme.accentPrimary : theme.controlTrackSurface)
                    )
                }
                .buttonStyle(.clayPlain)
                .focusEffectDisabled()
                .clayHoverTooltip(opt.isDark ? "切换为柔雾夜炭深色暖纸面" : "切换为燕麦奶纸浅色暖纸面", theme: theme)
              }
            }
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))

          // 2. Pet Scale
          VStack(alignment: .leading, spacing: 4.5) {
            HStack {
              Text("奶蛙体型")
                .font(ClayMetrics.fontTag)
                .foregroundStyle(theme.inkMuted)
              Spacer(minLength: 4)
              Text("\(Int((scaleTier.scale * 100).rounded()))%")
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(theme.inkSecondary)
            }
            HStack(spacing: 3) {
              ForEach(PetScaleTier.allCases, id: \.self) { tier in
                let isSelected = (scaleTier == tier)
                Button {
                  coordinator.markInteracted()
                  prefs.petScale = tier.scale
                  actions.onSelectPetScale(tier.scale)
                } label: {
                  Text(tier.label)
                    .font(ClayMetrics.fontTag)
                    .foregroundStyle(isSelected ? theme.onAccentText : theme.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(
                      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                        .fill(isSelected ? theme.accentPrimary : theme.controlTrackSurface)
                    )
                }
                .buttonStyle(.clayPlain)
                .focusEffectDisabled()
                .clayHoverTooltip("\(tier.label)体型（\(Int((tier.scale * 100).rounded()))%）", theme: theme)
              }
            }
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))

          // 3. Focus Protection & Audio Volume
          VStack(spacing: 6) {
            HStack(spacing: 8) {
              VStack(alignment: .leading, spacing: 1) {
                Text("专注避让")
                  .font(ClayMetrics.fontSegment)
                  .foregroundStyle(theme.inkPrimary)
                Text("全屏或会议时自动静音退居一旁")
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(theme.inkMuted)
                  .lineLimit(1)
              }
              Spacer(minLength: 4)
              ClayToggle(
                isOn: Binding(
                  get: { prefs.focusProtectionEnabled },
                  set: { next in
                    coordinator.markInteracted()
                    prefs.focusProtectionEnabled = next
                    actions.onToggleFocusProtection(next)
                  }
                ),
                theme: theme
              )
            }
            .clayHoverTooltip("开启后，进入全屏播放、视频会议或游戏时自动安静避让", theme: theme)

            if prefs.audioEnabled {
              HStack(spacing: 8) {
                Text("音量")
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(theme.inkMuted)
                ClaySlider(
                  value: Binding(
                    get: { Double(prefs.audioVolume) },
                    set: { val in
                      coordinator.markInteracted()
                      prefs.audioVolume = Float(val)
                      actions.onSetAudioVolume(Float(val))
                    }
                  ),
                  in: 0.05...1.0,
                  step: 0.05,
                  defaultValue: 0.55,
                  theme: theme
                )
              }
              .clayHoverTooltip("调节音乐大舞与粘土交互拟音的音量（双击滑块恢复默认）", theme: theme)
            }
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))

          // 4. Quick Jump Routes into Big Workspace
          VStack(alignment: .leading, spacing: 4.5) {
            Text("直达大窗页面")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
            let jumps: [(id: String, title: String, tip: String)] = {
              var list = [
                ("companion", "陪伴主页", "查看奶蛙心情状态、互动偏好与行为规则"),
                ("settings", "完整偏好", "管理快捷键、外观声音、扩展与系统选项"),
              ]
              if prefs.developerDebugMode {
                list.append(("studio", "演播室", "开发者动作台与全状态预览"))
                list.append(("whitebox", "白盒观测", "开发者决策轨迹与驱动状态监控"))
              }
              return list
            }()
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 4.5) {
              ForEach(jumps, id: \.id) { item in
                Button {
                  actions.onDismiss()
                  actions.onOpenWorkspaceTab(item.id)
                } label: {
                  HStack(spacing: 4) {
                    Text(item.title)
                      .font(ClayMetrics.fontTag)
                      .foregroundStyle(theme.inkPrimary)
                      .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                      .font(.system(size: 8.5, weight: .medium))
                      .foregroundStyle(theme.inkMuted)
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 5)
                  .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
                }
                .buttonStyle(.clayPlain)
                .focusEffectDisabled()
                .clayHoverTooltip(item.tip, theme: theme)
              }
            }
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
        }
        .padding(.bottom, 1)
      }
      .scrollIndicators(.hidden)
      .scrollDisabled(!isFlyoutActive)
    }
    .onAppear { reload() }
    .onChange(of: isFlyoutActive) { _, active in
      if active { reload() }
    }
    .onChange(of: coordinator.refreshRevision) { _, _ in reload() }
  }

  private func reload() {
    prefs = actions.workspacePrefsProvider()
  }
}
