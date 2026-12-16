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
  /// Hidden hosts retain their AppKit hierarchy. Only the active page handles
  /// timers, drag handles and scrolling.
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

private struct FlyoutSlotKey: Hashable {
  let target: NaiwaQuickFlyoutTarget
  let activationID: UUID?
}

/// Zero-flicker hover & pin coordinator governing Level-1 -> Level-2 flyout transitions.
@MainActor
@Observable
public final class NaiwaQuickFlyoutCoordinator: CapabilityActivationObserver {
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
  @ObservationIgnored var onEvict: ((NaiwaQuickFlyoutTarget) -> Void)?
  @ObservationIgnored var onPinnedTargetChanged: ((NaiwaQuickFlyoutTarget?) -> Void)?
  @ObservationIgnored private var mountedSet = Set<NaiwaQuickFlyoutTarget>()
  @ObservationIgnored private var cachedPluginViews: [FlyoutSlotKey: AnyView] = [:]
  @ObservationIgnored private weak var registry: CapabilityRegistry?

  func bindRegistry(_ registry: CapabilityRegistry?) {
    guard self.registry !== registry else { return }
    self.registry?.removeActivationObserver(self)
    for case .pluginModule(let id) in mountedTargets { evictMountedTarget(.pluginModule(id)) }
    self.registry = registry
    registry?.observeActivations(self)
  }

  func activationChanged(moduleId: String, activationID: UUID?) {
    let target = NaiwaQuickFlyoutTarget.pluginModule(moduleId)
    if activationID == nil || mountedSet.contains(target) || cachedPluginViews.keys.contains(where: { $0.target == target }) {
      evictMountedTarget(target)
    }
    bumpRefreshRevision()
  }

  fileprivate func slotKey(_ target: NaiwaQuickFlyoutTarget) -> FlyoutSlotKey {
    if case .pluginModule(let id) = target {
      return FlyoutSlotKey(target: target, activationID: registry?.context.playbackActivation(for: id))
    }
    return FlyoutSlotKey(target: target, activationID: nil)
  }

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

  /// Cached plugin views capture the current action box. Discard them together
  /// with their hosts on explicit teardown or when changing theme controllers.
  func resetMountedPages() {
    onEvict = nil
    mountedSet.removeAll()
    mountedTargets.removeAll()
    cachedPluginViews.removeAll()
  }

  public func evictMountedTarget(_ target: NaiwaQuickFlyoutTarget) {
    if hoveredTrigger == target {
      pendingOpenTask?.cancel()
      pendingOpenTask = nil
      hoveredTrigger = nil
    }
    mountedSet.remove(target)
    mountedTargets.removeAll { $0 == target }
    cachedPluginViews = cachedPluginViews.filter { $0.key.target != target }
    onEvict?(target)
    if activeTarget == target { close() }
  }

  public func cachedOrBuildPluginView(
    forModule moduleId: String,
    builder: () -> AnyView?
  ) -> AnyView? {
    let key = slotKey(.pluginModule(moduleId))
    guard registry == nil || key.activationID != nil else { return nil }
    if let hit = cachedPluginViews[key] { return hit }
    guard let built = builder(), slotKey(key.target) == key else { return nil }
    cachedPluginViews[key] = built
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
    guard let activeTarget, !isPinnedByInteraction else { return }
    isPinnedByInteraction = true
    onPinnedTargetChanged?(activeTarget)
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
    if notify && isPinnedByInteraction { onPinnedTargetChanged?(nil) }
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
    if pinned && (!isPinnedByInteraction || activeTarget != target) { onPinnedTargetChanged?(target) }
    isPinnedByInteraction = pinned
    let wasWarm = !mountedSet.insert(target).inserted
    lastCommitWasWarmCacheHit = wasWarm
    if !wasWarm {
      mountedTargets.append(target)
    }
    let changed = (activeTarget != target)
    if changed { activeTarget = target }
    if changed || forceNotify {
      onTargetChanged?(target)
    }
  }

  private func scheduleExitIfEligible() {
    guard activeTarget != nil,
          !isPinnedByInteraction,
          !isPointerInsideSecondary,
          hoveredTrigger == nil,
          !DesktopInputOwnershipController.shared.isInternalDragSessionActive else { return }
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
            !DesktopInputOwnershipController.shared.isInternalDragSessionActive else { return }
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
  private typealias PageHost = InstrumentedMenuHostingView<QuickFlyoutPage>
  private var pages: [FlyoutSlotKey: PageHost] = [:]
  private var activePage: PageHost?
  private var actionsBox: NaiwaQuickSecondaryActionsBox?
  private var isCurrentlyShown = false
  var activePageID: ObjectIdentifier? { activePage.map(ObjectIdentifier.init) }
  var mountedPageCount: Int { pages.count }

  public init() {
    super.init(
      contentRect: NSRect(origin: .zero, size: NaiwaQuickFlyoutGeometry.fixedPanelSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = WindowLayerRole.quickPanel.level
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    isMovableByWindowBackground = false
  }

  public override func sendEvent(_ event: NSEvent) {
    DesktopPointerRouting.shared.panelEvent(event, in: self)
    super.sendEvent(event)
  }

  public override func cancelOperation(_ sender: Any?) {
    DesktopPointerRouting.shared.release(.cancel, from: self)
    super.cancelOperation(sender)
  }

  public override func orderOut(_ sender: Any?) {
    DesktopPointerRouting.shared.release(.hide, from: self)
    super.orderOut(sender)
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

  private func deactivatePage() {
    guard let page = activePage else { return }
    if let responder = firstResponder as? NSView, responder.isDescendant(of: page) {
      makeFirstResponder(nil)
    }
    page.rootView.activation.isActive = false
    page.isHidden = true
    activePage = nil
  }

  private func evict(_ target: NaiwaQuickFlyoutTarget) {
    for key in pages.keys.filter({ $0.target == target }) {
      guard let page = pages.removeValue(forKey: key) else { continue }
      if activePage === page { deactivatePage() }
      page.removeFromSuperview()
    }
  }

  /// Each page owns its environment and SwiftUI identity. The static clay
  /// background is a sibling, so switching never invalidates the other pages.
  func activate(
    _ target: NaiwaQuickFlyoutTarget, coordinator: NaiwaQuickFlyoutCoordinator,
    theme: ThemeController, actions: NaiwaQuickMenuActions
  ) {
    let start = CACurrentMediaTime()
    coordinator.bindRegistry(CapabilityRegistry.registry(for: theme))
    let key = coordinator.slotKey(target)
    let warm = pages[key] != nil
    let box: NaiwaQuickSecondaryActionsBox
    if let existing = actionsBox {
      box = existing
    } else {
      box = NaiwaQuickSecondaryActionsBox(actions: actions)
      actionsBox = box
      let container = NSView(frame: NSRect(origin: .zero, size: NaiwaQuickFlyoutGeometry.fixedPanelSize))
      container.wantsLayer = true
      let shell = NSHostingView(rootView: QuickFlyoutShell(theme: theme))
      shell.safeAreaRegions = []
      // Both layers have a fixed AppKit frame. Do not ask SwiftUI to compute
      // ideal, min and max sizes again for every activation.
      shell.sizingOptions = []
      shell.frame = container.bounds
      container.addSubview(shell)
      contentView = container
      coordinator.onEvict = { [weak self] in self?.evict($0) }
    }
    let page: PageHost
    if let cached = pages[key] {
      page = cached
    } else {
      page = PageHost(rootView: QuickFlyoutPage(
        target: target, coordinator: coordinator, theme: theme, actionsBox: box
      ))
      page.safeAreaRegions = []
      page.sizingOptions = []
      page.wantsLayer = true
      page.layer?.backgroundColor = NSColor.clear.cgColor
      page.frame = NSRect(origin: .zero, size: NaiwaQuickFlyoutGeometry.fixedPanelSize)
      contentView?.addSubview(page)
      pages[key] = page
    }
    if activePage !== page {
      deactivatePage()
      coordinator.isEditingInlineText = false
      activePage = page
      page.rootView.activation.isActive = true
      page.isHidden = false
    }
    page.armMenuMetric(
      kind: isCurrentlyShown ? "L2_SWITCH" : "L2_OPEN",
      target: target.perfLabel, startedAt: start,
      commitMs: (CACurrentMediaTime() - start) * 1000,
      waitMs: coordinator.lastCommitWaitMs, warmHit: warm
    )
  }

  func updateActions(_ actions: NaiwaQuickMenuActions) { actionsBox?.actions = actions }

  public func attachAndShow(
    beside primaryPanel: NSPanel,
    preferredSide: NaiwaQuickFlyoutSide,
    coordinator: NaiwaQuickFlyoutCoordinator,
    theme: ThemeController,
    actions: NaiwaQuickMenuActions,
    animated: Bool = true,
    resolvedFrame: NSRect? = nil
  ) {
    guard let target = coordinator.activeTarget else { return }
    let targetFrame: NSRect
    if let resolvedFrame {
      targetFrame = resolvedFrame
      coordinator.setResolvedSide(preferredSide)
    } else {
      let placement = NaiwaQuickFlyoutGeometry.secondaryPanelFrame(
        primaryFrame: primaryPanel.frame, preferredSide: preferredSide,
        visibleFrame: primaryPanel.screen?.visibleFrame ?? BufferWindowController.fallbackVisibleFrame
      )
      targetFrame = placement.frame
      coordinator.setResolvedSide(placement.side)
    }
    let desiredAppearance = theme.nsAppearance
    if appearance?.name != desiredAppearance?.name { appearance = desiredAppearance }
    updateActions(actions)
    activate(target, coordinator: coordinator, theme: theme, actions: actions)
    if parent !== primaryPanel {
      parent?.removeChildWindow(self)
      primaryPanel.addChildWindow(self, ordered: .above)
    }
    if frame != targetFrame { setFrame(targetFrame, display: false) }
    guard !isCurrentlyShown else { return }
    isCurrentlyShown = true
    alphaValue = animated ? 0 : 1
    orderFrontRegardless()
    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.09
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
        animator().alphaValue = 1.0
      }
    }
  }

  public func hide(detachFrom primaryPanel: NSPanel?, animated: Bool = false) {
    guard isCurrentlyShown || isVisible else { return }
    isCurrentlyShown = false
    DesktopPointerRouting.shared.release(.hide, from: self)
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
          self.deactivatePage()
          self.alphaValue = 1.0
        }
      })
    } else {
      orderOut(nil)
      deactivatePage()
      alphaValue = 1.0
    }
  }

  public func teardown(from primaryPanel: NSPanel?) {
    hide(detachFrom: primaryPanel, animated: false)
    pages.removeAll()
    activePage = nil
    actionsBox = nil
    contentView = nil
  }

  public func flushLayoutForTesting() {
    contentView?.layoutSubtreeIfNeeded()
  }

  public func renderBitmapRep() -> NSBitmapImageRep? {
    guard let host = contentView else { return nil }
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
    coordinator.bindRegistry(CapabilityRegistry.registry(for: theme))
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
    ZStack {
      QuickFlyoutShell(theme: theme)
      if let target = coordinator.activeTarget {
        QuickFlyoutPage(target: target, coordinator: coordinator, theme: theme, actionsBox: actionsBox)
      }
    }
  }
}

private struct QuickFlyoutShell: View {
  let theme: ThemeController

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
        .fill(theme.windowBackground)
        .shadow(color: Color.black.opacity(theme.isDark ? 0.42 : 0.14), radius: 12, x: 0, y: 5)
      ClayPaperGrainOverlay(isDark: theme.isDark)
        .clipShape(RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous))
    }
    .frame(width: NaiwaQuickFlyoutGeometry.cardWidth, height: NaiwaQuickFlyoutGeometry.cardHeight)
    .overlay(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
        .stroke(theme.borderColor, lineWidth: 0.8)
    )
    .padding(NaiwaQuickFlyoutGeometry.shadowMargin)
    .preferredColorScheme(theme.isDark ? .dark : .light)
  }
}

@MainActor @Observable
private final class QuickFlyoutActivation {
  var isActive = true
  let close: @MainActor () -> Void
  let editingChanged: @MainActor (Bool) -> Void

  init(coordinator: NaiwaQuickFlyoutCoordinator, target: NaiwaQuickFlyoutTarget) {
    close = { [weak coordinator] in
      guard coordinator?.activeTarget == target else { return }
      coordinator?.close()
    }
    editingChanged = { [weak coordinator] editing in
      guard coordinator?.activeTarget == target else { return }
      coordinator?.isEditingInlineText = editing
    }
  }
}

private struct QuickFlyoutPage: View {
  let activation: QuickFlyoutActivation
  private let layout: QuickFlyoutPageLayout

  init(target: NaiwaQuickFlyoutTarget, coordinator: NaiwaQuickFlyoutCoordinator,
       theme: ThemeController, actionsBox: NaiwaQuickSecondaryActionsBox) {
    activation = QuickFlyoutActivation(coordinator: coordinator, target: target)
    layout = QuickFlyoutPageLayout(
      activation: activation,
      content: _NaiwaQuickFlyoutSlot(key: coordinator.slotKey(target), coordinator: coordinator, theme: theme, actionsBox: actionsBox)
    )
  }

  var body: some View {
    layout.environment(\.quickFlyoutIsActive, activation.isActive)
  }
}

/// Keep gesture and editing handlers out of the activation observation.
private struct QuickFlyoutPageLayout: View {
  let activation: QuickFlyoutActivation
  let content: _NaiwaQuickFlyoutSlot

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.clear.contentShape(Rectangle()).onTapGesture(count: 2) { content.actionsBox.actions.onDismiss() }
      content
        .environment(\.quickFlyoutCloseAction, activation.close)
        .environment(\.quickFlyoutEditingChanged, activation.editingChanged)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(width: NaiwaQuickFlyoutGeometry.cardWidth, height: NaiwaQuickFlyoutGeometry.cardHeight,
           alignment: .topLeading)
    .clipped()
    .padding(NaiwaQuickFlyoutGeometry.shadowMargin)
    .onHover { content.coordinator.hoverChangedOnSecondary($0) }
    .simultaneousGesture(TapGesture().onEnded { content.coordinator.markInteracted() })
    .preferredColorScheme(content.theme.isDark ? .dark : .light)
  }
}

/// Persistent flyout slot that resolves plugin `AnyView` ONCE via coordinator cache
/// and keeps the mounted SwiftUI/AppKit subtree alive across sibling hover switches.
private struct _NaiwaQuickFlyoutSlot: View {
  let key: FlyoutSlotKey
  let coordinator: NaiwaQuickFlyoutCoordinator
  let theme: ThemeController
  let actionsBox: NaiwaQuickSecondaryActionsBox

  var body: some View {
    switch key.target {
    case .pluginModule(let moduleId):
      if key == coordinator.slotKey(key.target),
         let pluginView = coordinator.cachedOrBuildPluginView(forModule: moduleId, builder: {
        actionsBox.actions.pluginFlyoutViewProvider(
          moduleId,
          { [weak actionsBox] in actionsBox?.actions.onDismiss() },
          { [weak coordinator] in coordinator?.markInteracted() }
        )
      }) {
        pluginView.id(key)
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
    let updated = actions.pluginToggleItemsProvider()
    if items != updated { items = updated }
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
    .onChange(of: theme.activeTheme.themeId) { _, _ in
      if isFlyoutActive { reload() }
    }
  }

  private func reload() {
    let updated = actions.workspacePrefsProvider()
    if prefs != updated { prefs = updated }
  }
}
