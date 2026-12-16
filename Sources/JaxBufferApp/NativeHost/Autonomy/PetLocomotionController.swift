import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain

/// Owns spatial tracking, patrol, trajectories and window anchors. Geometry replies are scoped to the current move.
@MainActor
@Observable
final class PetLocomotionController {
  private unowned let facade: PetAutonomyController

  init(facade: PetAutonomyController) { self.facade = facade }

  func invalidateSpatialRequest() { spatialRequest &+= 1 }

  func cancelPendingMoves() {
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    pendingMouseJumpWorkItem?.cancel()
    pendingMouseJumpWorkItem = nil
  }

  func detachForPickup() {
    if activeWindowHost != nil {
      wasPerchedOnWindow = true
      activeWindowHost = nil
    }
    if activeSidePeekHost != nil || isSidePeekInTransit {
      // User literally plucked Naiwa straight out from behind the window edge -> keep live drag position!
      cancelSidePeekTransit(clearOcclusion: true)
      activeSidePeekHost = nil
      hasTriggeredPeekHoverCaughtQBE = false
      facade.floatingStage.setPrimaryFacing(left: false)
    }
    facade.windowGeometrySensor.beginDrag()
    spatialRequest &+= 1
  }

  func clearPreviousPerch() {
    wasPerchedOnWindow = false
    lastPerchedWindowNumber = nil
  }

  func endPickupFall() { isFallingFromPickup = false }
  func markPeekCaught() { hasTriggeredPeekHoverCaughtQBE = true }
  func beginSprintPreview() { isSprintPreviewActive = true }

  private var spatialTrackingTimer: Timer?
  private var currentSpatialPollInterval: TimeInterval = 0
  var fastTrackingUntilMs: Int64 = 0
  private var pendingMouseJumpWorkItem: DispatchWorkItem?

  private(set) var activeSidePeekHost: PetAutonomyController.SidePeekWindowHost? = nil
  private(set) var isSidePeekInTransit: Bool = false
  private(set) var hasTriggeredPeekHoverCaughtQBE: Bool = false
  private var pendingSidePeekEnterTask: Task<Void, Never>? = nil
  private(set) var sidePeekTransitGeneration: UInt64 = 0

  private var lastDesktopRestingOrigin: NSPoint? = nil
  private(set) var wasPerchedOnWindow: Bool = false
  private var lastPerchedWindowNumber: Int? = nil
  private var lastLoggedFallbackReason: String? = nil
  private(set) var activeWindowHost: PetAutonomyController.PerchedWindowHost? = nil
  private(set) var isSprintPreviewActive: Bool = false
  private(set) var isFallingFromPickup: Bool = false
  private(set) var spatialResolution: SpatialAnchorResolution = SpatialAnchorResolution(
    mode: .freeDesktop,
    targetOrigin: nil,
    patrolMinX: 12,
    patrolMaxX: 1200,
    isPerchedOnWindow: false,
    statusSummary: "自由停靠桌面"
  )
  /// Optional deterministic roll (`0.0..<1.0`) for testing the 3-loop vertical screen portal freefall easter egg.
  var portalFallRollOverrideForTesting: Double? = nil
  private(set) var lastPortalFallWrapCountForTesting: Int = 0
  private var lastHorizontalPortalBubbleMs: Int64 = 0
  private var pendingWindowSitWorkItem: DispatchWorkItem?

  var activeSpatialMode: SpatialAnchorMode {
    facade.registry.activeSpatialMode
  }

  var activeLocomotionStyle: LocomotionStyle {
    facade.registry.activeLocomotionStyle
  }

  var locomotionConfig: LocomotionConfig {
    LocomotionConfig(
      style: facade.registry.activeLocomotionStyle,
      arcTier: facade.rules.jumpArcTier,
      landingDustEnabled: facade.rules.landingDustEnabled
    )
  }

  // MARK: - Hot-Swappable Adapter & Rule Controls (Zero Restart!)

  var hostObstacleRects: @MainActor () -> [NSRect] {
    get { facade.floatingStage.hostObstacleRects }
    set { facade.floatingStage.hostObstacleRects = newValue }
  }

  /// Cancel pending spatial work before moving so the previous host or a late
  /// seat/drag query cannot immediately snap the pet back behind the workspace.
  @discardableResult
  func relocatePetToClearSpot(in visibleFrames: [NSRect]) -> Bool {
    guard !facade.interaction.isLiftedNow else { return false }
    if !facade.floatingStage.isActive { facade.floatingStage.setActive(true) }
    guard let destination = facade.floatingStage.clearSpot(in: visibleFrames) else { return false }
    spatialRequest &+= 1
    facade.windowGeometrySensor.cancelDrag(generation: facade.windowGeometrySensor.dragGeneration)
    pendingMouseJumpWorkItem?.cancel()
    pendingMouseJumpWorkItem = nil
    clearPinnedWindowHost()
    clearSidePeekHost(restorePosition: false)
    facade.interaction.cancelPickupShowcaseAndFall()
    facade.registry.activeSpatialAdapter.resetTracking()
    let now = CoreClock.nowMs()
    facade.registry.memoryAdapter.recordWorking(
      kind: "window_detached_cooldown", title: "移回桌面空位", detail: "暂缓重新吸附到窗沿",
      ttlSeconds: 15, intensity: 0.8, nowMs: now
    )
    facade.behavior.refreshMemory(nowMs: now)
    facade.floatingStage.relocatePetToClearSpot(at: destination)
    lastDesktopRestingOrigin = destination
    return true
  }

  func swapSpatialMode(_ mode: SpatialAnchorMode) {
    guard mode != facade.registry.activeSpatialMode else { return }
    let nowMs = CoreClock.nowMs()
    if mode == .windowTopEdge, let curFrame = facade.floatingStage.primaryActorScreenFrame, !wasPerchedOnWindow {
      lastDesktopRestingOrigin = curFrame.origin
    }
    facade.registry.swapSpatialAdapter(to: mode, nowMs: nowMs)
    facade.rules.spatialAnchorMode = mode
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    lastLoggedFallbackReason = nil
    facade.behavior.syncTracesFromHub()

    if mode == .freeDesktop {
      clearSidePeekHost(restorePosition: true)
      activeWindowHost = nil
      facade.floatingStage.patrolBoundsOverride = nil
      facade.floatingStage.setPrimaryPerchedOnWindowEdge(false)
      if wasPerchedOnWindow {
        wasPerchedOnWindow = false
        lastPerchedWindowNumber = nil
        returnPetToDesktopRestingSpot(animated: true)
      }
      stopSpatialTrackingTimer()
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    } else {
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: true, animatePerch: true, isExplicitSpatialCommand: true)
      refreshSpatialTrackingTimerCadence()
    }
  }

  func swapLocomotionStyle(_ style: LocomotionStyle) {
    guard style != facade.registry.activeLocomotionStyle else { return }
    let nowMs = CoreClock.nowMs()
    facade.floatingStage.cancelActiveJump()
    facade.registry.swapLocomotionStyle(to: style, nowMs: nowMs)
    facade.rules.locomotionStyle = style
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    facade.behavior.syncTracesFromHub()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  func updateJumpArcTier(_ tier: JumpArcTier) {
    guard tier != facade.rules.jumpArcTier else { return }
    facade.rules.jumpArcTier = tier
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    facade.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  func updateLandingDustEnabled(_ enabled: Bool) {
    guard enabled != facade.rules.landingDustEnabled else { return }
    facade.rules.landingDustEnabled = enabled
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    facade.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  private var focusLeapTarget: FollowFocusPlacement.Target? {
    guard let frame = facade.floatingStage.primaryActorScreenFrame else { return nil }
    let cursor = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) else { return nil }
    let activeWindow = facade.behavior.worldState.frontmostWindow?.frame
    return FollowFocusPlacement.computeTarget(
      cursor: cursor,
      activeWindowFrame: activeWindow.map { NSRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) },
      visibleFrame: screen.visibleFrame, currentPetFrame: frame, panelSize: frame.size,
      footLocalY: facade.floatingStage.primaryFootLocalY, isFocusProtected: facade.behavior.isFocusProtectedNow,
      isOnSameScreen: screen.frame.contains(NSPoint(x: frame.midX, y: frame.midY))
    )
  }

  var shouldLeapToFocus: Bool { focusLeapTarget?.shouldLeap == true }

  func leapToFocus(source: String, title: String, isProtected: () -> Bool) async {
    let owner = facade
    defer { withExtendedLifetime(owner) {} }
    guard !isProtected(), let target = focusLeapTarget, target.shouldLeap else { return }
    let nowMs = CoreClock.nowMs()
    clearPinnedWindowHost()
    if activeSidePeekHost != nil { clearSidePeekHost(restorePosition: false) }
    facade.registry.activeSpatialAdapter.resetTracking()
    facade.registry.memoryAdapter.recordWorking(
      kind: "window_detached_cooldown", title: title, detail: "留在当前焦点旁",
      ttlSeconds: 15, intensity: 0.8, nowMs: nowMs
    )
    lastDesktopRestingOrigin = target.origin
    _ = performLocomotionMove(to: target.origin, source: source, label: "跳到当前焦点旁",
                             nowMs: nowMs, preferParabola: true)
    while facade.floatingStage.isPerformingParabolicJump && !Task.isCancelled {
      if isProtected() {
        facade.floatingStage.cancelActiveJump()
        return
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    if Task.isCancelled {
      facade.floatingStage.cancelActiveJump()
      return
    }
    try? await Task.sleep(for: .milliseconds(150))
    while facade.transitions.isPlayingTransitionQueue && !Task.isCancelled && !isProtected() {
      try? await Task.sleep(for: .milliseconds(40))
    }
  }

  /// Gives the user 0.65s to move the cursor anywhere on screen, then leaps parabolically beside the pointer!
  func triggerJumpNearMouseWithCountdown(source: String = "观测台") {
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    pendingMouseJumpWorkItem?.cancel()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    facade.floatingStage.showPrimaryBubble("瞄准鼠标，准备起跳！", duration: 0.9)
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.pendingMouseJumpWorkItem = nil
        self.jumpToScreenPoint(NSEvent.mouseLocation, source: source)
      }
    }
    pendingMouseJumpWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
  }

  /// Deterministic parabolic jump to an exact screen point (feet align to `screenPoint.y`, clamped to screen visibleFrame).
  @discardableResult
  func jumpToScreenPoint(_ screenPoint: NSPoint, source: String = "观测台") -> ParabolicJumpPlan? {
    let nowMs = CoreClock.nowMs()
    stopSprintModeIfActive()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    if activeWindowHost != nil || wasPerchedOnWindow {
      clearPinnedWindowHost()
      facade.registry.activeSpatialAdapter.resetTracking()
      facade.registry.memoryAdapter.recordWorking(
        kind: "window_detached_cooldown",
        title: "刚主动跳离窗顶",
        detail: "15 秒内留在目标位置，不立刻吸回窗口",
        ttlSeconds: 15,
        intensity: 0.8,
        nowMs: nowMs
      )
    }
    let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let panelW = facade.floatingStage.primaryActorScreenFrame?.width ?? 196
    let footY = facade.floatingStage.primaryFootLocalY

    let curMidX = facade.floatingStage.primaryActorScreenFrame?.midX ?? (vf.maxX - 140)
    let sideOffset: CGFloat = (screenPoint.x >= curMidX) ? -42 : 42
    let rawX = screenPoint.x + sideOffset - panelW * 0.5
    let rawY = screenPoint.y - footY
    let targetX = round(min(max(vf.minX + 14, rawX), vf.maxX - panelW - 14))
    let targetY = round(min(max(vf.minY + 18, rawY), vf.maxY - panelW * 0.86))
    let targetOrigin = NSPoint(x: targetX, y: targetY)
    lastDesktopRestingOrigin = targetOrigin

    let jumpLandLines = ["嘿咻，稳稳落位！", "蹦过来陪你啦！", "精准降落，满分！"]
    let landMsg = jumpLandLines[facade.behavior.bubbleCycleIndex % jumpLandLines.count]
    facade.behavior.advanceBubbleCycle()
    let plan = performLocomotionMove(
      to: targetOrigin,
      source: source,
      label: "跃至鼠标旁",
      nowMs: nowMs,
      playLandingPose: true,
      onLandedBubble: (landMsg, .spark, 2.6)
    )
    if plan == nil {
      facade.floatingStage.showPrimaryBubble(landMsg, style: .speech, duration: 2.2)
    }
    facade.interaction.recordInteraction("跳去鼠标旁（(\(Int(targetX)), \(Int(targetY)))）")
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return plan
  }

  /// Real alternating sprint locomotion (`run.sprint` #14.1 + authored acceleration & standing brake).
  func triggerSprintPreview(source: String = "观测台", durationSeconds: Int = 8) {
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.cancelFollowUps()
    facade.interaction.cancelPickupShowcaseAndFall()
    facade.floatingStage.cancelActiveJump()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    facade.floatingStage.resetPatrolLegDistance()
    isSprintPreviewActive = true
    facade.floatingStage.setPrimarySprintMode(active: true, speedMultiplier: 1.0, leanDegrees: 0.0)
    let result = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "run.sprint", source: .explicitMenu, reason: source, requestedHoldSeconds: max(4, durationSeconds)))
    guard result.accepted else { return }
    let chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("run.sprint"), seconds: max(4, durationSeconds))
    facade.behavior.rescheduleDecision()
    facade.floatingStage.showPrimaryBubble("开跑冲刺！", duration: 1.6)
    facade.interaction.recordInteraction("奔跑冲刺（\(durationSeconds)s）")
    facade.behavior.recordCausalTrace(
      category: .spatial,
      source: source,
      headline: "启动奔跑冲刺（\(durationSeconds)s）",
      humanSummary: "进入左右交替奔跑，结束后自动减速转正回待机",
      steps: [
        CausalTraceStep(stage: "运动路由", headline: "奔跑冲刺", detail: chain.isEmpty ? "直接进入奔跑" : "衔接：\(chain.joined(separator: " → "))"),
      ],
      nowMs: nowMs
    )
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Plays the complete 4-state locomotion ladder: walk.normal (3s) -> walk.strut (4s) -> run.sprint (5s) -> brake to idle.
  func startFullLocomotionShowcase(source: String = "观测台") {
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.interaction.cancelPickupShowcaseAndFall()
    facade.floatingStage.cancelActiveJump()
    stopSprintModeIfActive()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    if let frame = facade.floatingStage.primaryActorScreenFrame {
      if let bounds = facade.floatingStage.patrolBoundsOverride {
        let mid = (bounds.minX + bounds.maxX) * 0.5
        facade.floatingStage.setPrimaryFacing(left: frame.minX > mid)
      } else if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main {
        facade.floatingStage.setPrimaryFacing(left: frame.midX > screen.visibleFrame.midX)
      }
    }
    facade.floatingStage.resetPatrolLegDistance()
    let result = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: .explicitMenu, reason: source))
    guard result.accepted else { return }
    let chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: "walk.normal", animated: true)
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("walk.normal"), seconds: 3)
    facade.transitions.replaceFollowUps([
      (intentId: "walk.strut", title: PetAutonomyController.intentTitle("walk.strut"), holdSeconds: 4, source: source),
      (intentId: "run.sprint", title: PetAutonomyController.intentTitle("run.sprint"), holdSeconds: 5, source: source),
    ])
    facade.behavior.rescheduleDecision()
    facade.floatingStage.showPrimaryBubble("出发！散步 → 拽步 → 开跑！", duration: 2.0)
    facade.interaction.recordInteraction("全段连走（步行→拽步→跑步）")
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "启动全段连走体验",
      humanSummary: "自然步行 3s → 拽步走路 4s → 奔跑冲刺 5s → 减速转正回待机",
      steps: [
        CausalTraceStep(stage: "动作串联", headline: "步行 → 拽步 → 跑步 → 待机", detail: chain.isEmpty ? "顺序提速衔接" : "起势：\(chain.joined(separator: " → "))"),
      ],
      nowMs: nowMs
    )
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  // An interactive lookup may be superseded by a new command, pickup, or stage.
  // The sensor also discards failed/obsolete scans. An actor hidden behind a
  // window, or held for final drop verification, must have a bounded escape.
  private var spatialRequest: UInt64 = 0

  private func requestGeometry<Value>(
    fallback: Value,
    requiresActiveStage: Bool = true,
    issue: (@escaping @MainActor (Value) -> Void) -> Void,
    receive: @escaping @MainActor (PetAutonomyController, Value) -> Void
  ) {
    spatialRequest &+= 1
    let ticket = spatialRequest, transition = facade.transitions.stateMachine.transitionGeneration
    let panel = facade.floatingStage.primaryActorPanel
    let resolve: @MainActor (Value) -> Void = { [weak self, weak panel] result in
      guard let self, self.spatialRequest == ticket,
            self.facade.transitions.stateMachine.transitionGeneration == transition,
            self.facade.floatingStage.primaryActorPanel === panel,
            (!requiresActiveStage || self.facade.floatingStage.isActive), !self.facade.interaction.isLiftedNow else { return }
      self.spatialRequest &+= 1
      receive(facade, result)
    }
    if !facade.floatingStage.isActive || !facade.windowGeometrySensor.isEnabled || (!facade.windowGeometrySensor.hasSyntheticOverride && NSScreen.screens.isEmpty) {
      resolve(fallback)
      return
    }
    issue(resolve)
    guard spatialRequest == ticket else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(220)) { resolve(fallback) }
  }

  private func querySeat(
    nowMs: Int64, receive: @escaping @MainActor (PetAutonomyController, WindowGeometrySnapshot?) -> Void
  ) {
    requestGeometry(fallback: nil, issue: { reply in
      facade.windowGeometrySensor.queryBestStandableWindowForSitAsync(
        excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers, nowMs: nowMs, completion: reply)
    }, receive: receive)
  }

  func commitPinnedSit(_ win: WindowGeometrySnapshot, source: String, nowMs: Int64) {
    guard let frame = facade.floatingStage.primaryActorScreenFrame,
          let seat = facade.floatingStage.windowSeat(on: win, frame: frame, preferredX: frame.minX) else { return }
    let result = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .explicitMenu, reason: source))
    guard result.accepted else { return }
    facade.floatingStage.patrolBoundsOverride = (seat.minX, seat.maxX)
    activeWindowHost = PetAutonomyController.PerchedWindowHost(
      windowNumber: win.windowNumber,
      ownerName: win.ownerName,
      lastFrame: win.frame,
      occludedSinceMs: nil
    )
    wasPerchedOnWindow = true
    lastPerchedWindowNumber = win.windowNumber
    facade.floatingStage.setPrimaryPerchedOnWindowEdge(true)
    let contact = facade.floatingStage.primaryWindowContactLocalY(forIntent: "sit.ledge")
    let origin = NSPoint(x: seat.origin.x, y: round(win.frame.y + win.frame.height - contact - 1.5))
    facade.floatingStage.setPrimaryActorOrigin(origin, animated: facade.floatingStage.canRoam(from: frame, to: origin), duration: 0.68)
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: 0)
    facade.behavior.rescheduleDecision()
    facade.behavior.resetPerchThoughts()
    facade.emitContextualThought(for: "sit.ledge", hostAppName: win.ownerName)
    facade.interaction.recordInteraction("窗沿垂脚坐（\(win.ownerName)）")
    refreshSpatialTrackingTimerCadence()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }
  /// Seats Naiwa cleanly on a window ledge:
  /// 1. If already perched on a window host, sits IN PLACE right on THAT window (smoothly dropping the panel by ~29.4pt
  ///    so butt + palms lock flush onto the top border while dangling webbed feet hang unclipped over the titlebar!).
  /// 2. If currently on the desktop, scans all visible unoccluded standable windows front-to-back (even if a maximized
  ///    0-headroom window is in front) and leaps onto the topmost available window edge to sit!
  /// 3. Only if zero standable windows exist anywhere on screen, sits calmly in place on the desktop.
  func triggerWindowLedgeSit(source: String = "观测台") {
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.cancelFollowUps()
    facade.interaction.cancelPickupShowcaseAndFall()
    stopSprintModeIfActive()
    clearSidePeekHost(restorePosition: false)
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }

    let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)

    // Case 1: Already perched on a window host (pinned host OR foreground-adapter host) -> sit down RIGHT HERE on the exact same window!
    if let existingNum = activeWindowHost?.windowNumber ?? (wasPerchedOnWindow ? lastPerchedWindowNumber : nil) {
      requestGeometry(fallback: MacOSWindowGeometrySensor.TrackedWindowStatus.vanished, issue: { reply in
        facade.windowGeometrySensor.queryTrackedWindowStatusAsync(
          windowNumber: existingNum, petMidX: panelFrame.midX,
          excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers, nowMs: nowMs, completion: reply)
      }) { controller, status in
        if case .visible(let win) = status {
          controller.locomotion.commitPinnedSit(win, source: source, nowMs: nowMs)
          return
        }
        controller.locomotion.clearPinnedWindowHost()
        controller.locomotion.findSeat(panelFrame: panelFrame, source: source, nowMs: nowMs)
      }
    } else {
      findSeat(panelFrame: panelFrame, source: source, nowMs: nowMs)
    }
  }

  func findSeat(panelFrame: NSRect, source: String, nowMs: Int64) {
    querySeat(nowMs: nowMs) { controller, seat in
      controller.locomotion.commitSit(at: seat, panelFrame: panelFrame, source: source, nowMs: nowMs)
    }
  }

  /// Admission to a jump does not establish a host. Recheck the window and
  /// obstacles at touchdown, then publish the posture and tracking together.
  @discardableResult
  private func approachWindowSeat(
    _ win: WindowGeometrySnapshot, source: String, nowMs: Int64, autonomousHold: Int? = nil
  ) -> Bool {
    let stage = facade.floatingStage
    guard let frame = stage.primaryActorScreenFrame,
          let seat = stage.windowSeat(on: win, frame: frame,
                                      preferredX: win.frame.x + win.frame.width * 0.65 - frame.width / 2)
    else { return false }
    let generation = facade.transitions.stateMachine.transitionGeneration
    let request = spatialRequest
    let arrived: @MainActor () -> Void = { [weak self] in
      guard let self, self.spatialRequest == request,
            self.facade.transitions.stateMachine.transitionGeneration == generation,
            let current = self.facade.floatingStage.primaryActorScreenFrame else { return }
      self.requestGeometry(fallback: MacOSWindowGeometrySensor.TrackedWindowStatus.vanished, issue: { reply in
        self.facade.windowGeometrySensor.queryTrackedWindowStatusAsync(
          windowNumber: win.windowNumber, petMidX: current.midX,
          excludedWindowNumbers: self.facade.floatingStage.mountedActorWindowNumbers, completion: reply)
      }) { controller, status in
        guard case .visible(let live) = status, live.windowNumber == win.windowNumber, live.ownerPID == win.ownerPID,
              controller.locomotion.finishWindowSeat(live, from: frame.origin, source: source, autonomousHold: autonomousHold)
        else {
          controller.locomotion.returnPetToDesktopRestingSpot(animated: true)
          return
        }
      }
    }
    if stage.skipsGravityFallAnimationForTesting {
      stage.setPrimaryActorOrigin(seat.origin, animated: false)
      return finishWindowSeat(win, from: frame.origin, source: source, autonomousHold: autonomousHold)
    }
    _ = performLocomotionMove(to: seat.origin, source: source, label: "跃上「\(win.ownerName)」窗沿坐下",
                              nowMs: nowMs, playLandingPose: false, onArrival: arrived)
    return true
  }

  private func finishWindowSeat(
    _ win: WindowGeometrySnapshot, from origin: NSPoint, source: String, autonomousHold: Int?
  ) -> Bool {
    let stage = facade.floatingStage
    guard let frame = stage.primaryActorScreenFrame,
          let seat = stage.windowSeat(on: win, frame: frame, preferredX: frame.minX),
          abs(seat.origin.x - frame.minX) <= 0.5, abs(seat.origin.y - frame.minY) <= 0.5 else { return false }
    let result = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(
      targetIntent: "sit.ledge", source: autonomousHold == nil ? .explicitMenu : .autonomousFastBrain, reason: source))
    guard result.accepted else { return false }
    lastDesktopRestingOrigin = origin
    activeWindowHost = PetAutonomyController.PerchedWindowHost(
      windowNumber: win.windowNumber, ownerName: win.ownerName, lastFrame: win.frame, occludedSinceMs: nil)
    wasPerchedOnWindow = true
    lastPerchedWindowNumber = win.windowNumber
    stage.patrolBoundsOverride = (seat.minX, seat.maxX)
    stage.setPrimaryPerchedOnWindowEdge(true)
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: autonomousHold ?? 0)
    facade.behavior.rescheduleDecision()
    facade.behavior.resetPerchThoughts()
    facade.emitContextualThought(for: "sit.ledge", hostAppName: win.ownerName)
    facade.interaction.recordInteraction("窗沿垂脚坐（\(win.ownerName)）")
    refreshSpatialTrackingTimerCadence()
    facade.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
    return true
  }

  func commitSit(at seat: WindowGeometrySnapshot?, panelFrame: NSRect, source: String, nowMs: Int64) {
    if let win = seat {
      approachWindowSeat(win, source: source, nowMs: nowMs)
      return
    }

    // Case 3: No standable window anywhere on screen -> sit calmly in place on the desktop
    let result = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .explicitMenu, reason: source))
    guard result.accepted else { return }
    clearPinnedWindowHost()
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: 0)
    facade.behavior.rescheduleDecision()
    facade.behavior.resetPerchThoughts()
    facade.emitContextualThought(for: "sit.ledge")
    facade.interaction.recordInteraction("自然垂脚坐")
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  func clearPinnedWindowHost() {
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    activeWindowHost = nil
    wasPerchedOnWindow = false
    lastPerchedWindowNumber = nil
    facade.floatingStage.patrolBoundsOverride = nil
    facade.floatingStage.setPrimaryPerchedOnWindowEdge(false)
  }

  /// Autonomous `sit.ledge`: if already on a window, sits in place; if currently on desktop,
  /// actively discovers the frontmost standable window edge and leaps up to sit on it!
  @discardableResult
  func enterAutonomousWindowLedgeSit(
    source: String,
    holdSeconds: Int,
    nowMs: Int64
  ) -> (accepted: Bool, routeDetail: String) {
    let clampedHold = max(14, holdSeconds)
    if activeWindowHost != nil || wasPerchedOnWindow {
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: source))
      guard res.accepted else { return (false, "") }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
      facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: clampedHold)
      facade.behavior.rescheduleDecision()
      facade.behavior.resetPerchThoughts()
      facade.emitContextualThought(for: "sit.ledge", hostAppName: activeWindowHost?.ownerName)
      let detail = chain.isEmpty ? "窗沿托腮发呆（\(clampedHold)s）" : "衔接：\(chain.joined(separator: " → "))"
      return (true, detail)
    }

    var decision = (true, "正在确认窗沿")
    querySeat(nowMs: nowMs) { controller, win in
      decision = controller.locomotion.commitAutonomousSit(win, source: source, clampedHold: clampedHold, nowMs: nowMs)
    }
    return decision
  }

  func commitAutonomousSit(
    _ window: WindowGeometrySnapshot?, source: String, clampedHold: Int, nowMs: Int64
  ) -> (Bool, String) {
    if let win = window {
      guard approachWindowSeat(win, source: source, nowMs: nowMs, autonomousHold: clampedHold)
      else { return (false, "") }
      return (true, "跃上「\(win.ownerName)」窗沿托腮发呆（\(clampedHold)s）")
    }

    let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: source))
    guard res.accepted else { return (false, "") }
    clearPinnedWindowHost()
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: clampedHold)
    facade.behavior.rescheduleDecision()
    facade.behavior.resetPerchThoughts()
    facade.emitContextualThought(for: "sit.ledge")
    let detail = chain.isEmpty ? "桌面托腮发呆（\(clampedHold)s）" : "衔接：\(chain.joined(separator: " → "))"
    return (true, detail)
  }

  /// Gently settles Naiwa into a cozy `sit.ledge` shortly after landing on a window top edge
  /// (works even in `.silent` mode since quiet window-edge sitting IS signature calm companionship!).
  private func scheduleCozyWindowSitAfterLanding(
    windowNumber: Int,
    ownerName: String,
    delaySeconds: TimeInterval = 2.0
  ) {
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    guard !facade.floatingStage.skipsGravityFallAnimationForTesting,
          ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.pendingWindowSitWorkItem = nil
        let stillOnSameWindow = (self.activeWindowHost?.windowNumber == windowNumber)
          || (self.wasPerchedOnWindow && self.lastPerchedWindowNumber == windowNumber)
        guard stillOnSameWindow,
              self.facade.floatingStage.isActive,
              !self.facade.interaction.isLiftedNow,
              !self.isFallingFromPickup,
              !self.facade.floatingStage.isPerformingAnyMidairPhysics,
              !self.facade.behavior.isFocusProtectedNow,
              self.facade.currentPrimaryIntent == "idle.front",
              self.facade.transitions.stateMachine.activeQBESceneKey == nil,
              self.facade.transitions.activeScheduledPerformance == nil else { return }
        let res = self.facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: "落站窗顶自然落座")
        )
        guard res.accepted else { return }
        self.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
        self.facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: (self.facade.behavior.initiativeLevel == .silent) ? 0 : 22)
        self.facade.behavior.resetPerchThoughts()
        self.facade.emitContextualThought(for: "sit.ledge", hostAppName: ownerName)
        self.facade.refreshAllPlaneSnapshots(nowMs: self.facade.transitions.stateMachine.nowMs(), applySpatialMovement: false)
      }
    }
    pendingWindowSitWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: work)
  }

  /// Cancels any in-flight Act 1 behind-window leap, hidden suspense beat, or Act 3 masked walk-out cleanly.
  func cancelSidePeekTransit(clearOcclusion: Bool = true) {
    sidePeekTransitGeneration &+= 1
    pendingSidePeekEnterTask?.cancel()
    pendingSidePeekEnterTask = nil
    isSidePeekInTransit = false
    facade.floatingStage.cancelSidePeekWalkOut(clearOcclusion: clearOcclusion)
    if clearOcclusion {
      facade.floatingStage.setPrimaryWindowOcclusionRect(nil)
      facade.floatingStage.setPrimaryPanelVisible(true)
    }
  }

  /// Clears active Plan A side-peek docking; optionally restores Naiwa's resting origin right away
  /// (when interrupted by non-idle commands; normal `peek.edge -> idle.front` walks smoothly out from behind the window!).
  func clearSidePeekHost(restorePosition: Bool) {
    cancelSidePeekTransit(clearOcclusion: true)
    guard let host = activeSidePeekHost else { return }
    activeSidePeekHost = nil
    hasTriggeredPeekHoverCaughtQBE = false
    facade.floatingStage.setPrimaryFacing(left: false)
    if restorePosition {
      restoreOriginAfterSidePeek(host)
    }
    refreshSpatialTrackingTimerCadence()
  }

  func restoreOriginAfterSidePeek(_ host: PetAutonomyController.SidePeekWindowHost) {
    let fallbackScreen = NSScreen.main ?? NSScreen.screens.first
    let vf = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let panelW = facade.floatingStage.primaryActorScreenFrame?.width ?? 196
    let clampedX = min(max(vf.minX + 18, host.returnOrigin.x), vf.maxX - panelW - 18)
    let clampedY = min(max(vf.minY + 24, host.returnOrigin.y), vf.maxY - panelW - 24)
    facade.floatingStage.setPrimaryActorOrigin(NSPoint(x: round(clampedX), y: round(clampedY)), animated: false)
  }

  /// Act 3 continuous exit called the exact frame `t_peek_to_hidden.webp` `f131` (100% hidden behind window) finishes:
  /// instead of flashing/teleporting back, Naiwa slowly walks out from behind the SAME window edge (`walk_normal_34` -> `t_walk_34_to_idle`)!
  func finishSidePeekReturnToRestingSpot(_ host: PetAutonomyController.SidePeekWindowHost) {
    let generation = sidePeekTransitGeneration
    guard let winNum = host.windowNumber else { return finishSidePeekExit(host, status: nil) }
    let midY = facade.floatingStage.primaryActorScreenFrame?.midY ?? (CGFloat(host.lastFrame.y) + CGFloat(host.lastFrame.height) * 0.62)
    requestGeometry(fallback: MacOSWindowGeometrySensor.TrackedSidePeekStatus.vanished, issue: { reply in
      facade.windowGeometrySensor.queryTrackedSidePeekStatusAsync(
        windowNumber: winNum, edge: host.edge, targetCenterY: midY,
        excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers, nowMs: facade.transitions.stateMachine.nowMs(), completion: reply)
    }) { controller, status in
      guard controller.locomotion.sidePeekTransitGeneration == generation else { return }
      controller.locomotion.finishSidePeekExit(host, status: status)
    }
  }

  func finishSidePeekExit(
    _ host: PetAutonomyController.SidePeekWindowHost, status: MacOSWindowGeometrySensor.TrackedSidePeekStatus?
  ) {
    var latestFrame = host.lastFrame
    var latestVF = host.screenVisibleFrame
    let currentPeekY = facade.floatingStage.primaryActorScreenFrame?.origin.y ?? host.returnOrigin.y
    if let status {
      switch status {
      case .visible(let win), .occluded(let win), .clearanceTooTight(let win):
        latestFrame = win.frame
        latestVF = win.screenVisibleFrame
      case .vanished:
        // Host window closed/minimized mid-exit -> no window left to walk out from; restore smoothly onto desktop!
        activeSidePeekHost = nil
        hasTriggeredPeekHoverCaughtQBE = false
        isSidePeekInTransit = false
        facade.floatingStage.setPrimaryWindowOcclusionRect(nil)
        facade.floatingStage.setPrimaryFacing(left: false)
        restoreOriginAfterSidePeek(host)
        refreshSpatialTrackingTimerCadence()
        return
      }
    }

    activeSidePeekHost = nil
    hasTriggeredPeekHoverCaughtQBE = false
    isSidePeekInTransit = true
    sidePeekTransitGeneration &+= 1
    let gen = sidePeekTransitGeneration

    facade.floatingStage.performSidePeekWalkOut(
      windowFrame: latestFrame,
      edge: host.edge,
      peekOriginY: currentPeekY,
      screenVisibleFrame: latestVF
    ) { [weak self] finalOrigin in
      guard let self, self.sidePeekTransitGeneration == gen else { return }
      self.isSidePeekInTransit = false
      self.lastDesktopRestingOrigin = finalOrigin
      self.refreshSpatialTrackingTimerCadence()
      self.facade.refreshAllPlaneSnapshots(nowMs: self.facade.transitions.stateMachine.nowMs(), applySpatialMovement: false)
    }
    refreshSpatialTrackingTimerCadence()
  }

  /// Flagship Plan A Floating-Window 3D-Overlap Peeking (`peek.edge` — "窗边暗中观察"):
  /// Act 1: Finds the best floating window & nearest unoccluded side edge -> leaps in a real 60fps parabolic arc
  ///        BEHIND the window edge (masked by hardware window-rect occlusion so she genuinely disappears behind it!).
  /// Act 2: After a brief `0.24s` hidden suspense beat, 3 olive-brown fingers sneak out onto the front of the window
  ///        (`t_hidden_to_peek` `3.03s` -> `peek_edge_v6` `9-11s` + timed thought clouds + hover QBE / click / rub / drag!).
  /// Act 3: After `t_peek_to_hidden` (`2.20s`) slips completely behind the window, Naiwa slowly walks out from behind
  ///        the window edge (`walk_normal_34` -> `t_walk_34_to_idle`) into resting `idle.front` (ZERO flash/teleport!).
  @discardableResult
  func triggerWindowSidePeek(
    source: String = "观测台",
    writeSource: PetStateWriteSource = .explicitMenu,
    explicitHoldSeconds: Int? = nil,
    suppressEntryThoughts: Bool = false
  ) -> Bool {
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.cancelFollowUps()
    facade.interaction.cancelPickupShowcaseAndFall()
    cancelSidePeekTransit(clearOcclusion: true)
    stopSprintModeIfActive()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }

    let currentFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let generation = sidePeekTransitGeneration
    var accepted = true
    requestGeometry(fallback: nil as MacOSWindowGeometrySensor.SidePeekWindowTarget?, issue: { reply in
      facade.windowGeometrySensor.queryBestWindowForSidePeekAsync(
        excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers,
        preferredEdge: .left, petCenter: NSPoint(x: currentFrame.midX, y: currentFrame.midY),
        nowMs: nowMs, completion: reply)
    }) { controller, target in
      guard controller.locomotion.sidePeekTransitGeneration == generation else { return }
      accepted = controller.locomotion.beginSidePeek(target, currentFrame: currentFrame, nowMs: nowMs,
        source: source, writeSource: writeSource, explicitHoldSeconds: explicitHoldSeconds,
        suppressEntryThoughts: suppressEntryThoughts)
    }
    return accepted
  }

  func beginSidePeek(
    _ target: MacOSWindowGeometrySensor.SidePeekWindowTarget?, currentFrame: NSRect, nowMs: Int64,
    source: String, writeSource: PetStateWriteSource, explicitHoldSeconds: Int?, suppressEntryThoughts: Bool
  ) -> Bool {
    let isExplicitTrigger = (writeSource == .explicitMenu || writeSource == .directChat)
    let currentOrigin = currentFrame.origin
    let savedReturnOrigin = activeSidePeekHost?.returnOrigin ?? lastDesktopRestingOrigin ?? currentOrigin
    let wasPerched = activeSidePeekHost?.wasPerchedBeforePeek ?? (activeWindowHost != nil)
    if target == nil && !isExplicitTrigger {
      return false
    }

    let host: PetAutonomyController.SidePeekWindowHost
    let peekOrigin: NSPoint
    let hostAppName: String?

    if let target {
      peekOrigin = facade.floatingStage.primarySidePeekOrigin(
        for: target.window.frame,
        edge: target.edge,
        screenVisibleFrame: target.window.screenVisibleFrame
      )
      hostAppName = target.window.ownerName
      host = PetAutonomyController.SidePeekWindowHost(
        windowNumber: target.window.windowNumber,
        ownerName: target.window.ownerName,
        edge: target.edge,
        lastFrame: target.window.frame,
        screenVisibleFrame: target.window.screenVisibleFrame,
        occludedSinceMs: nil,
        returnOrigin: savedReturnOrigin,
        wasPerchedBeforePeek: wasPerched
      )
    } else {
      let fallbackScreen = NSScreen.main ?? NSScreen.screens.first
      let vfNS = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
      let vf = CoreRect(x: vfNS.origin.x, y: vfNS.origin.y, width: vfNS.width, height: vfNS.height)
      peekOrigin = facade.floatingStage.primarySidePeekFallbackScreenOrigin(screenVisibleFrame: vf)
      hostAppName = nil
      host = PetAutonomyController.SidePeekWindowHost(
        windowNumber: nil,
        ownerName: "屏幕右侧",
        edge: .left,
        lastFrame: CoreRect(x: vf.x + vf.width, y: vf.y + vf.height * 0.18, width: 300, height: vf.height * 0.64),
        screenVisibleFrame: vf,
        occludedSinceMs: nil,
        returnOrigin: savedReturnOrigin,
        wasPerchedBeforePeek: wasPerched
      )
    }

    let hold = max(7, min(20, explicitHoldSeconds ?? (isExplicitTrigger ? 10 : Int.random(in: 9...11))))

    // Deterministic unit tests skip the live 60fps leap timer and commit Act 2 synchronously.
    if facade.floatingStage.skipsGravityFallAnimationForTesting {
      return commitSidePeekPoseAfterHiddenBehindWindow(
        host: host,
        peekOrigin: peekOrigin,
        hostAppName: hostAppName,
        hold: hold,
        source: source,
        writeSource: writeSource,
        suppressEntryThoughts: suppressEntryThoughts
      )
    }

    // Live Act 1: Real 60fps parabolic leap BEHIND the target window border until 100% hidden!
    let panelDim = currentFrame.width
    let petScale = facade.floatingStage.petScale
    let hiddenOrigin = DesktopFloatingStageAdapter.sidePeekHiddenBehindOrigin(
      for: host.lastFrame,
      edge: host.edge,
      peekOriginY: peekOrigin.y,
      petScale: petScale
    )
    let outsideOrigin = DesktopFloatingStageAdapter.sidePeekOutsideLaunchOrigin(
      for: host.lastFrame,
      edge: host.edge,
      peekOriginY: peekOrigin.y,
      screenVisibleFrame: host.screenVisibleFrame,
      petScale: petScale
    )
    let winNSRect = NSRect(x: host.lastFrame.x, y: host.lastFrame.y, width: host.lastFrame.width, height: host.lastFrame.height)
    let bodyProbeRect = NSRect(
      x: currentFrame.midX - 42.0 * petScale,
      y: currentFrame.minY + 12.0 * petScale,
      width: 84.0 * petScale,
      height: 112.0 * petScale
    )
    let startedOverlappingWindow = bodyProbeRect.intersects(winNSRect)
    let jumper = ParabolicJumpLocomotionAdapter()
    let jumpCfg = LocomotionConfig(style: .parabolicJump, arcTier: .standard, landingDustEnabled: true)

    var plans: [ParabolicJumpPlan] = []
    var occRects: [NSRect?] = []

    if startedOverlappingWindow {
      // Case B: Started in front of the window -> Leg 1 hops cleanly OUTSIDE the border (no instant clip),
      // Leg 2 dives swiftly BEHIND the border with hardware occlusion ON!
      if let leg1 = jumper.planMove(
        from: CorePoint(x: currentOrigin.x, y: currentOrigin.y),
        to: CorePoint(x: outsideOrigin.x, y: outsideOrigin.y),
        panelSize: Double(panelDim),
        screenVisibleFrame: host.screenVisibleFrame,
        config: jumpCfg,
        nowMs: nowMs
      ) {
        plans.append(leg1)
        occRects.append(nil)
      }
      if let leg2 = jumper.planMove(
        from: CorePoint(x: plans.isEmpty ? currentOrigin.x : outsideOrigin.x, y: plans.isEmpty ? currentOrigin.y : outsideOrigin.y),
        to: CorePoint(x: hiddenOrigin.x, y: hiddenOrigin.y),
        panelSize: Double(panelDim),
        screenVisibleFrame: host.screenVisibleFrame,
        config: LocomotionConfig(style: .parabolicJump, arcTier: .low, landingDustEnabled: false),
        nowMs: nowMs
      ) {
        plans.append(leg2)
        occRects.append(winNSRect)
      }
    } else {
      // Case A: Started outside the window -> 1 crisp parabolic arc diving straight BEHIND the window border!
      if let leg = jumper.planMove(
        from: CorePoint(x: currentOrigin.x, y: currentOrigin.y),
        to: CorePoint(x: hiddenOrigin.x, y: hiddenOrigin.y),
        panelSize: Double(panelDim),
        screenVisibleFrame: host.screenVisibleFrame,
        config: jumpCfg,
        nowMs: nowMs
      ) {
        plans.append(leg)
        occRects.append(winNSRect)
      }
    }

    guard !plans.isEmpty else {
      return commitSidePeekPoseAfterHiddenBehindWindow(
        host: host,
        peekOrigin: peekOrigin,
        hostAppName: hostAppName,
        hold: hold,
        source: source,
        writeSource: writeSource,
        suppressEntryThoughts: suppressEntryThoughts
      )
    }

    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    facade.floatingStage.clearPrimaryOneShotChoreography()
    clearPinnedWindowHost()
    lastDesktopRestingOrigin = savedReturnOrigin
    activeSidePeekHost = host
    isSidePeekInTransit = true
    sidePeekTransitGeneration &+= 1
    let transitGen = sidePeekTransitGeneration
    facade.interaction.recordInteraction("跃入「\(host.ownerName)」窗后藏匿…")

    facade.floatingStage.performParabolicJumpSequence(
      plans: plans,
      showLandingDust: true,
      legOcclusionRects: occRects,
      preserveOverrideOnLand: true
    ) { [weak self] in
      guard let self, self.sidePeekTransitGeneration == transitGen, !self.facade.interaction.isLiftedNow, !self.isFallingFromPickup else {
        return
      }
      // Naiwa is now 100% hidden BEHIND `winNSRect` at `hiddenOrigin`!
      // Atomically blackout the panel during the 0.24s hidden pause + `hiddenOrigin -> peekOrigin` swap so
      // WindowServer can NEVER composite even 1 single flash frame of standing idle outside the window!
      self.facade.floatingStage.setPrimaryPanelVisible(false)
      self.facade.floatingStage.setPrimaryWindowOcclusionRect(host.lastFrame)
      self.pendingSidePeekEnterTask?.cancel()
      self.pendingSidePeekEnterTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 240_000_000)
        guard !Task.isCancelled, let self, self.sidePeekTransitGeneration == transitGen,
              !self.facade.interaction.isLiftedNow, !self.isFallingFromPickup else { return }

        let finish: @MainActor (PetAutonomyController, MacOSWindowGeometrySensor.TrackedSidePeekStatus?) -> Void = {
          controller, status in
          guard controller.locomotion.sidePeekTransitGeneration == transitGen, controller.isSidePeekInTransit,
                !controller.isLiftedNow, !controller.isFallingFromPickup else { return }
          var liveHost = host
          var livePeekOrigin = peekOrigin
          if let status {
            switch status {
            case .visible(let win):
              liveHost.lastFrame = win.frame
              liveHost.screenVisibleFrame = win.screenVisibleFrame
              livePeekOrigin = controller.floatingStage.primarySidePeekOrigin(
                for: win.frame,
                edge: liveHost.edge,
                screenVisibleFrame: win.screenVisibleFrame
              )
            case .vanished, .occluded, .clearanceTooTight:
              // Window moved away or vanished during jump -> step cleanly back out into view
              controller.locomotion.isSidePeekInTransit = false
              controller.locomotion.activeSidePeekHost = nil
              controller.floatingStage.cancelSidePeekWalkOut(clearOcclusion: true)
              controller.floatingStage.setPrimaryWindowOcclusionRect(nil)
              controller.floatingStage.setPrimaryFacing(left: false)
              controller.locomotion.restoreOriginAfterSidePeek(liveHost)
              controller.floatingStage.setPrimaryPanelVisible(true)
              return
            }
          }

          // Do NOT clear `jumpOverrideImage` before `commitPrimaryTransition`: keep panel alpha=0 while
          // `commitSidePeekPoseAfterHiddenBehindWindow` atomically loads transparent `t_hidden_to_peek[0]`!
          controller.locomotion.isSidePeekInTransit = false
          let committed = controller.locomotion.commitSidePeekPoseAfterHiddenBehindWindow(
            host: liveHost,
            peekOrigin: livePeekOrigin,
            hostAppName: hostAppName,
            hold: hold,
            source: source,
            writeSource: writeSource,
            suppressEntryThoughts: suppressEntryThoughts
          )
          if !committed {
            controller.floatingStage.setPrimaryWindowOcclusionRect(nil)
            controller.floatingStage.setPrimaryPanelVisible(true)
          }
        }
        guard let winNum = host.windowNumber else { return finish(facade, nil) }
        self.requestGeometry(fallback: .some(.vanished), issue: { reply in
          self.facade.windowGeometrySensor.queryTrackedSidePeekStatusAsync(
            windowNumber: winNum, edge: host.edge,
            targetCenterY: CGFloat(host.lastFrame.y) + CGFloat(host.lastFrame.height) * 0.62,
            excludedWindowNumbers: self.facade.floatingStage.mountedActorWindowNumbers, nowMs: self.facade.transitions.stateMachine.nowMs()
          ) { reply($0) }
        }, receive: finish)
      }
    }
    return true
  }

  /// Commits Act 2 (`peek.edge` -> `t_hidden_to_peek.webp` -> `peek_edge_v6.webp`) once Naiwa is hidden behind the window border.
  @discardableResult
  func commitSidePeekPoseAfterHiddenBehindWindow(
    host: PetAutonomyController.SidePeekWindowHost,
    peekOrigin: NSPoint,
    hostAppName: String?,
    hold: Int,
    source: String,
    writeSource: PetStateWriteSource,
    suppressEntryThoughts: Bool
  ) -> Bool {
    let nowMs = facade.transitions.stateMachine.nowMs()
    let previous = facade.currentPrimaryIntent
    let facingLeft = (host.edge == .right)

    let res = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "peek.edge",
        source: writeSource,
        reason: source,
        requestedHoldSeconds: hold
      ),
      beforeKernelTransition: { [weak self] in
        guard let self else { return }
        self.facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
        self.facade.floatingStage.clearPrimaryOneShotChoreography()
        self.clearPinnedWindowHost()
        self.lastDesktopRestingOrigin = host.returnOrigin
        self.facade.floatingStage.setPrimaryFacing(left: facingLeft)
        self.facade.floatingStage.setPrimaryActorOrigin(peekOrigin, animated: false)
      }
    )
    // Clear behind-window mask AFTER `t_hidden_to_peek[0]` (100% transparent) is atomically installed,
    // flush CoreAnimation, and THEN restore panel alpha=1.0 -> 0.000% chance of standing-idle flash!
    facade.floatingStage.setPrimaryWindowOcclusionRect(nil)
    CATransaction.flush()
    facade.floatingStage.setPrimaryPanelVisible(true)
    guard res.accepted else { return false }

    activeSidePeekHost = host
    isSidePeekInTransit = false
    hasTriggeredPeekHoverCaughtQBE = false
    facade.behavior.resetPointerStare()
    facade.interaction.setSilentSleep(false)
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("peek.edge"), seconds: hold)
    facade.behavior.rescheduleDecision()

    let gen = facade.interaction.qbeSceneGeneration
    if !suppressEntryThoughts {
      if facade.interaction.skipsQuickBeatDelayForTesting {
        facade.emitContextualThought(for: "peek.edge", hostAppName: hostAppName)
      } else {
        // Beat 1 (~2.4s): right as Naiwa's head finishes leaning out from behind the window edge
        facade.interaction.scheduleBeatCue(delaySeconds: 2.4, expectedIntent: "peek.edge", generation: gen) { [weak self] in
          guard let self, self.facade.currentPrimaryIntent == "peek.edge", self.facade.transitions.stateMachine.activeQBESceneKey == nil else { return }
          self.facade.emitContextualThought(for: "peek.edge", hostAppName: hostAppName)
        }
        // Beat 2 (~7.2s): synced onto `peek_edge_v6` classic half-lidded judgmental stare ("盯——")
        facade.interaction.scheduleBeatCue(delaySeconds: 7.2, expectedIntent: "peek.edge", generation: gen) { [weak self] in
          guard let self, self.facade.currentPrimaryIntent == "peek.edge", self.facade.transitions.stateMachine.activeQBESceneKey == nil else { return }
          let stareLines = ["盯——", "嗯，看懂了，但没完全看懂…", "（半眯眼暗中观察中…）"]
          let line = stareLines[self.facade.behavior.thoughtCycleIndex % stareLines.count]
          self.facade.behavior.advanceThoughtCycle()
          self.facade.floatingStage.showPrimaryThought(line, mood: .daydream, duration: 3.4)
        }
      }
    }

    let sideLabel = (host.edge == .left) ? "左沿" : "右沿"
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.interaction.recordInteraction("窗边暗中观察（\(host.ownerName)\(host.windowNumber == nil ? "" : "·\(sideLabel)") · \(hold)s）")
    facade.behavior.appendAudit(
      category: .routing,
      source: source,
      headline: "\(PetAutonomyController.intentTitle(previous)) → 窗边偷瞄（\(host.ownerName)\(host.windowNumber == nil ? "" : sideLabel)）",
      detail: chain.isEmpty ? "跳进窗后 → Plan A 3D 叠压探头（\(hold)s）" : "跳进窗后隐藏 → \(chain.joined(separator: " → "))｜三指压窗沿（\(hold)s）"
    )
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "窗边暗中观察：「\(host.ownerName)」\(host.windowNumber == nil ? "" : sideLabel)（\(hold)s）",
      humanSummary: "抛物线跳入窗后藏匿 → 3s 慢慢探出 → \(hold)s 稳态偷瞄（剧本气泡/悬停抓包/点击速退/摸头延长）→ 2.2s 缩回 → 慢慢走出窗外",
      steps: [
        CausalTraceStep(stage: "1. 跳入窗后", headline: "\(host.ownerName)（\(sideLabel)）", detail: "硬件窗口遮罩跳入窗背隐藏，再 0px 贴边探出"),
        CausalTraceStep(stage: "5. 具身输出", headline: "60fps 窗边偷瞄三幕闭环", detail: chain.isEmpty ? "直接进入" : chain.joined(separator: " → ")),
      ],
      nowMs: nowMs
    )
    refreshSpatialTrackingTimerCadence()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return true
  }

  /// Aligns the floating panel flush to `win`'s top edge using the active posture's exact physical contact Y
  /// (`primarySeatLocalY` for `sit.ledge` so butt & palms rest on the frame; `primaryFootLocalY` for standing/sleeping).
  private func syncWindowHostPosturePosition(for win: WindowGeometrySnapshot, intentId: String, animated: Bool) {
    guard let panelFrame = facade.floatingStage.primaryActorScreenFrame else { return }
    let edgeInset: CGFloat = (intentId == "sleep.prone" || intentId == "sleep.supine") ? 26.0 : 12.0
    let minX = CGFloat(win.frame.x) + edgeInset
    let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - edgeInset)
    facade.floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)

    let contactLocalY = facade.floatingStage.primaryWindowContactLocalY(forIntent: intentId)
    let targetX = round(min(max(panelFrame.origin.x, minX), maxX))
    let targetY = round(CGFloat(win.frame.y + win.frame.height) - contactLocalY - 1.5)
    let sitSyncDur: TimeInterval = (intentId == "sit.ledge") ? 0.68 : 0.24
    facade.floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: targetY), animated: animated, duration: sitSyncDur)
  }

  /// Convenience sync called right after any intent switch while perched on an active window host.
  func syncActiveWindowHostPostureIfNeeded(forIntent intentId: String, animated: Bool) {
    guard let host = activeWindowHost,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          intentId != "action.rain_walk" else { return }
    guard let panelFrame = facade.floatingStage.primaryActorScreenFrame else { return }
    let edgeInset: CGFloat = (intentId == "sleep.prone" || intentId == "sleep.supine") ? 26.0 : 12.0
    let minX = CGFloat(host.lastFrame.x) + edgeInset
    let maxX = max(minX, CGFloat(host.lastFrame.x + host.lastFrame.width) - panelFrame.width - edgeInset)
    facade.floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)
    let contactLocalY = facade.floatingStage.primaryWindowContactLocalY(forIntent: intentId)
    let targetX = round(min(max(panelFrame.origin.x, minX), maxX))
    let targetY = round(CGFloat(host.lastFrame.y + host.lastFrame.height) - contactLocalY - 1.5)
    let isVerticalSitShift = abs(panelFrame.origin.y - targetY) > 8.0
    facade.floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: targetY), animated: animated, duration: isVerticalSitShift ? 0.68 : 0.22)
  }

  func stopSprintModeIfActive() {
    guard isSprintPreviewActive || facade.floatingStage.isSprintModeActive else { return }
    isSprintPreviewActive = false
    facade.floatingStage.setPrimarySprintMode(active: false)
  }

  func triggerPerchOnCurrentWindowNow() {
    let nowMs = CoreClock.nowMs()
    // Clear manual detach cooldown & any stale host so user's explicit perch request always responds right away
    activeWindowHost = nil
    if facade.behavior.memorySnapshot.hasActiveKind("window_detached_cooldown") {
      facade.registry.memoryAdapter.clearWorkingMemory()
    }
    if facade.registry.activeSpatialMode != .windowTopEdge {
      swapSpatialMode(.windowTopEdge)
    } else {
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: true, animatePerch: true, isExplicitSpatialCommand: true)
    }
    if spatialResolution.isPerchedOnWindow, let app = spatialResolution.perchedWindowName {
      facade.floatingStage.showPrimaryBubble("稳稳踩上「\(app)」啦！", duration: 1.8)
    } else if let reason = spatialResolution.fallbackReason {
      facade.floatingStage.showPrimaryBubble("暂时上不去：\(reason)", duration: 2.2)
    }
  }
  @ObservationIgnored private var cachedFreeDesktopPanelOrigin: NSPoint? = nil
  @ObservationIgnored private var cachedFreeDesktopVisibleFrame: NSRect? = nil
  @ObservationIgnored private var cachedFreeDesktopScreenAt: CFTimeInterval = 0

  func invalidateCachedScreenGeometry() {
    cachedFreeDesktopPanelOrigin = nil
    cachedFreeDesktopVisibleFrame = nil
    cachedFreeDesktopScreenAt = 0
  }

  /// Launches the unified 2-stage patrol flow:
  /// Stage 1: short steady `walk.normal` warmup (`patrolWarmupSeconds`)
  /// Stage 2: long back-and-forth `walk.strut` (`patrolStrutSeconds`, strictly longer than warmup!)
  /// Stage 3: smooth automatic brake & lookback to `idle.front`.
  func startPatrolSequence(source: String, detailPrefix: String? = nil, emitOwnCausalTrace: Bool = true) {
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    let writeSource: PetStateWriteSource = (source.contains("自主") || source.contains("效用")) ? .autonomousFastBrain : .explicitMenu

    if let frame = facade.floatingStage.primaryActorScreenFrame {
      if let bounds = facade.floatingStage.patrolBoundsOverride {
        let mid = (bounds.minX + bounds.maxX) * 0.5
        facade.floatingStage.setPrimaryFacing(left: frame.minX > mid)
      } else if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main {
        facade.floatingStage.setPrimaryFacing(left: frame.midX > screen.visibleFrame.midX)
      }
    }
    facade.floatingStage.resetPatrolLegDistance()

    let previous = facade.currentPrimaryIntent
    let warmup = facade.rules.patrolWarmupSeconds
    let strut = max(facade.rules.patrolStrutSeconds, warmup + 4)

    if previous == "walk.normal" || previous == "walk.strut" {
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.strut", source: writeSource, reason: source))
      guard res.accepted else { return }
      facade.transitions.cancelFollowUps()
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.behavior.setBehavior("拽步来回走", seconds: strut)
      facade.behavior.rescheduleDecision()
      let extra = [detailPrefix, chain.isEmpty ? nil : "衔接：\(chain.joined(separator: " → "))"].compactMap { $0 }.joined(separator: "｜")
      facade.behavior.appendAudit(
        category: source.contains("自主") || source.contains("效用") ? .autonomy : .interaction,
        source: source,
        headline: "\(PetAutonomyController.intentTitle(previous)) → 拽步来回走（\(strut)s）",
        detail: extra.isEmpty ? "主力拽步巡逻中，遇边界自动掉头" : extra
      )
      return
    }

    let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: writeSource, reason: source))
    guard res.accepted else { return }
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: "walk.normal", animated: true)
    let warmupHold = max(2, warmup)
    facade.behavior.setBehavior("常步热身巡逻", seconds: warmupHold)
    facade.transitions.replaceFollowUps([
      (intentId: "walk.strut", title: "臭屁拽步巡逻", holdSeconds: strut, source: source),
    ])
    facade.behavior.rescheduleDecision()
    facade.behavior.resetWalkThoughts()
    facade.emitContextualThought(for: "walk.normal", hostAppName: activeWindowHost?.ownerName)

    let summary = "两段式巡街：常步热身 \(warmupHold)s → 拽步巡逻 \(strut)s（\(spatialResolution.statusSummary)）"
    let extra = [detailPrefix, summary, chain.isEmpty ? nil : "衔接：\(chain.joined(separator: " → "))"].compactMap { $0 }.joined(separator: "｜")
    facade.behavior.appendAudit(
      category: source.contains("自主") || source.contains("效用") ? .autonomy : .interaction,
      source: source,
      headline: "\(PetAutonomyController.intentTitle(previous)) → 启动两段式拽步巡街（\(warmupHold)s → \(strut)s）",
      detail: extra
    )
    if emitOwnCausalTrace {
      facade.behavior.recordCausalTrace(
        category: .interaction,
        source: source,
        headline: "触发两段式拽步巡街",
        humanSummary: summary,
        steps: [
          CausalTraceStep(stage: "触发来源", headline: source, detail: spatialResolution.statusSummary),
          CausalTraceStep(stage: "动作路由", headline: "常步热身 \(warmupHold)s → 拽步巡逻 \(strut)s", detail: chain.isEmpty ? "直接进入" : "衔接：\(chain.joined(separator: " → "))"),
        ]
      )
    }
  }

  /// Gently hops desktop Naiwa over beside a target app window (e.g. canvas board) when free and idle,
  /// or gives a playful jelly bounce in place if already nearby — never disrupting focus, midair, or perched states.
  func hopNearScreenRect(_ targetRect: NSRect, source: String) {
    guard facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.behavior.isFocusProtectedNow,
          !facade.floatingStage.isPerformingParabolicJump,
          !facade.transitions.stateMachine.phase.isLockedTransition,
          facade.currentPrimaryIntent == "idle.front",
          activeWindowHost == nil,
          activeSidePeekHost == nil,
          let currentFrame = facade.floatingStage.primaryActorScreenFrame else {
      if facade.floatingStage.isActive && !facade.behavior.isFocusProtectedNow {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      }
      return
    }
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(targetRect) }) ?? NSScreen.main
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let panelW = currentFrame.width
    let panelH = currentFrame.height
    let margin: CGFloat = 12.0
    let candidateRightX = targetRect.maxX + 8.0
    let candidateLeftX = targetRect.minX - panelW - 8.0
    let targetX: CGFloat
    if candidateRightX + panelW <= visible.maxX - margin {
      targetX = candidateRightX
    } else if candidateLeftX >= visible.minX + margin {
      targetX = candidateLeftX
    } else {
      targetX = max(visible.minX + margin, min(visible.maxX - panelW - margin, targetRect.midX - panelW * 0.5))
    }
    let targetY = max(visible.minY + margin, min(visible.maxY - panelH - margin, targetRect.minY))
    let dist = hypot(targetX - currentFrame.minX, targetY - currentFrame.minY)
    guard dist >= 88.0 else {
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.34)
      return
    }
    let jumper = ParabolicJumpLocomotionAdapter()
    let coreVisible = CoreRect(
      x: Double(visible.minX), y: Double(visible.minY),
      width: Double(visible.width), height: Double(visible.height)
    )
    if let plan = jumper.planMove(
      from: CorePoint(x: Double(currentFrame.minX), y: Double(currentFrame.minY)),
      to: CorePoint(x: Double(targetX), y: Double(targetY)),
      panelSize: Double(panelW),
      screenVisibleFrame: coreVisible,
      config: LocomotionConfig(style: .parabolicJump, arcTier: .low, landingDustEnabled: true),
      nowMs: facade.transitions.stateMachine.nowMs()
    ) {
      facade.interaction.recordInteraction("\(source) → 凑近窗边围观")
      facade.floatingStage.performParabolicJump(plan: plan, showLandingDust: true) { [weak self] in
        self?.facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      }
    } else {
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.32)
    }
  }

  /// Pure geometric solver computing a visible desktop origin beside `windowFrame` that is
  /// mathematically guaranteed NOT to intersect `avoidingScreenRect` (e.g., the real crying frog ±110pt).
  nonisolated static func computeNonOccludingCanvasJumpOrigin(
    petSize: NSSize,
    windowFrame: NSRect,
    avoidingScreenRect: NSRect?,
    visibleFrame: NSRect
  ) -> (origin: NSPoint, faceLeft: Bool) {
    let margin: CGFloat = 12.0
    let gap: CGFloat = 10.0
    let w = max(40.0, petSize.width)
    let h = max(40.0, petSize.height)
    let minX = visibleFrame.minX + margin
    let maxX = max(minX, visibleFrame.maxX - w - margin)
    let minY = visibleFrame.minY + margin
    let maxY = max(minY, visibleFrame.maxY - h - margin)

    func clamp(_ pt: NSPoint) -> NSPoint {
      NSPoint(
        x: round(min(max(minX, pt.x), maxX)),
        y: round(min(max(minY, pt.y), maxY))
      )
    }

    let preferRightOfFrog = avoidingScreenRect.map { $0.midX < windowFrame.midX } ?? true
    let midY = clamp(NSPoint(x: minX, y: windowFrame.midY - h * 0.5)).y
    let lowY = clamp(NSPoint(x: minX, y: windowFrame.minY)).y
    let highY = clamp(NSPoint(x: minX, y: windowFrame.maxY - h)).y

    var candidates: [NSPoint] = []
    let rightX = windowFrame.maxX + gap
    let leftX = windowFrame.minX - w - gap
    if preferRightOfFrog {
      if rightX <= maxX {
        candidates.append(contentsOf: [NSPoint(x: rightX, y: midY), NSPoint(x: rightX, y: lowY), NSPoint(x: rightX, y: highY)])
      }
      if leftX >= minX {
        candidates.append(contentsOf: [NSPoint(x: leftX, y: midY), NSPoint(x: leftX, y: lowY), NSPoint(x: leftX, y: highY)])
      }
    } else {
      if leftX >= minX {
        candidates.append(contentsOf: [NSPoint(x: leftX, y: midY), NSPoint(x: leftX, y: lowY), NSPoint(x: leftX, y: highY)])
      }
      if rightX <= maxX {
        candidates.append(contentsOf: [NSPoint(x: rightX, y: midY), NSPoint(x: rightX, y: lowY), NSPoint(x: rightX, y: highY)])
      }
    }

    // Also include bottom/top window edges & the 4 screen corners as fallbacks for giant/full-width canvas windows!
    let bottomY = windowFrame.minY - h - gap
    let topY = windowFrame.maxY + gap
    if bottomY >= minY {
      candidates.append(clamp(NSPoint(x: windowFrame.minX + 16, y: bottomY)))
      candidates.append(clamp(NSPoint(x: windowFrame.maxX - w - 16, y: bottomY)))
    }
    if topY <= maxY {
      candidates.append(clamp(NSPoint(x: windowFrame.minX + 16, y: topY)))
      candidates.append(clamp(NSPoint(x: windowFrame.maxX - w - 16, y: topY)))
    }
    candidates.append(contentsOf: [
      NSPoint(x: maxX, y: minY),
      NSPoint(x: minX, y: minY),
      NSPoint(x: maxX, y: maxY),
      NSPoint(x: minX, y: maxY),
    ])

    let clampedCandidates = candidates.map(clamp)
    let chosen: NSPoint
    if let avoid = avoidingScreenRect, !avoid.isEmpty {
      let safe = clampedCandidates.filter { pt in
        !NSRect(origin: pt, size: NSSize(width: w, height: h)).intersects(avoid)
      }
      if let bestSafe = safe.first {
        chosen = bestSafe
      } else {
        // Extreme fallback: pick the clamped corner farthest from the crying frog center!
        let corners = [
          NSPoint(x: minX, y: minY),
          NSPoint(x: maxX, y: minY),
          NSPoint(x: minX, y: maxY),
          NSPoint(x: maxX, y: maxY),
        ]
        chosen = corners.max(by: {
          hypot($0.x + w * 0.5 - avoid.midX, $0.y + h * 0.5 - avoid.midY)
            < hypot($1.x + w * 0.5 - avoid.midX, $1.y + h * 0.5 - avoid.midY)
        }) ?? clamp(NSPoint(x: maxX, y: minY))
      }
    } else {
      chosen = clampedCandidates.first ?? clamp(NSPoint(x: maxX, y: minY))
    }

    let faceLeft = (chosen.x + w * 0.5) > windowFrame.midX
    return (origin: chosen, faceLeft: faceLeft)
  }

  /// Hops desktop Naiwa beside the canvas window to physically taunt & interact with the player
  /// while mathematically guaranteeing ZERO occlusion of `avoidingScreenRect` (the real crying frog)!
  func hopNearCanvasWindow(
    windowFrame: NSRect,
    avoidingScreenRect: NSRect?,
    tauntPoseIntent: String?,
    tauntLine: String?,
    source: String
  ) {
    guard facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.behavior.isFocusProtectedNow,
          !facade.floatingStage.isPerformingParabolicJump,
          !facade.transitions.stateMachine.phase.isLockedTransition,
          !BasicDanceCatalog.isMusicalIntent(facade.currentPrimaryIntent),
          let currentFrame = facade.floatingStage.primaryActorScreenFrame else {
      if facade.floatingStage.isActive && !facade.behavior.isFocusProtectedNow {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      }
      return
    }

    let screen = NSScreen.screens.first(where: { $0.frame.intersects(windowFrame) }) ?? NSScreen.main
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let placement = Self.computeNonOccludingCanvasJumpOrigin(
      petSize: currentFrame.size,
      windowFrame: windowFrame,
      avoidingScreenRect: avoidingScreenRect,
      visibleFrame: visible
    )

    let performTauntAtSpot: @MainActor () -> Void = { [weak self] in
      guard let self, !self.facade.interaction.isLiftedNow, !self.facade.behavior.isFocusProtectedNow else { return }
      self.facade.floatingStage.setPrimaryFacing(left: placement.faceLeft)
      let formId = self.facade.kernel.stateStore.profile.activeFormId
      if let pose = tauntPoseIntent,
         NaiwaExpansionPoseCatalog.isPlayable(pose, in: self.facade.kernel.packRegistry, formId: formId) {
        self.facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
        self.facade.floatingStage.clearPrimaryOneShotChoreography()
        _ = self.facade.transitions.armExpansionPoseChoreographyIfNeeded(for: pose, customEntryLine: tauntLine)
        let res = self.facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: pose, source: .autonomousFastBrain, reason: source, applyRefractoryLock: false)
        )
        if res.accepted {
          self.facade.behavior.setBehavior(PetAutonomyController.intentTitle(pose), seconds: 0)
          self.facade.behavior.rescheduleDecision()
          return
        }
      }
      self.facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.32)
      if let tauntLine, !tauntLine.isEmpty {
        self.facade.floatingStage.showPrimaryBubble(tauntLine, style: .speech, duration: 3.0)
      }
    }

    let currentOccludesFrog = avoidingScreenRect.map { currentFrame.intersects($0) } ?? false
    let dist = hypot(placement.origin.x - currentFrame.minX, placement.origin.y - currentFrame.minY)
    if !currentOccludesFrog && dist < 84.0 {
      performTauntAtSpot()
      return
    }

    // Release side-peek or walking states cleanly before hopping beside the canvas window
    if activeSidePeekHost != nil {
      clearSidePeekHost(restorePosition: false)
    }
    if activeWindowHost != nil || wasPerchedOnWindow {
      clearPinnedWindowHost()
      facade.registry.activeSpatialAdapter.resetTracking()
      facade.registry.memoryAdapter.recordWorking(
        kind: "window_detached_cooldown",
        title: "跳来小游戏旁吐槽",
        detail: "12 秒内留在游戏窗旁，不立刻吸回原窗顶",
        ttlSeconds: 12,
        intensity: 0.7,
        nowMs: facade.transitions.stateMachine.nowMs()
      )
    }
    if facade.currentPrimaryIntent != "idle.front" {
      _ = facade.transitions.commitPrimaryTransition(
        PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: source, applyRefractoryLock: false)
      )
    }

    let jumper = ParabolicJumpLocomotionAdapter()
    let coreVisible = CoreRect(
      x: Double(visible.minX), y: Double(visible.minY),
      width: Double(visible.width), height: Double(visible.height)
    )
    if let plan = jumper.planMove(
      from: CorePoint(x: Double(currentFrame.minX), y: Double(currentFrame.minY)),
      to: CorePoint(x: Double(placement.origin.x), y: Double(placement.origin.y)),
      panelSize: Double(currentFrame.width),
      screenVisibleFrame: coreVisible,
      config: LocomotionConfig(style: .parabolicJump, arcTier: .low, landingDustEnabled: true),
      nowMs: facade.transitions.stateMachine.nowMs()
    ) {
      facade.interaction.recordInteraction("\(source) → 跳到窗边不挡视野吐槽")
      facade.floatingStage.performParabolicJump(plan: plan, showLandingDust: true) {
        performTauntAtSpot()
      }
    } else {
      facade.floatingStage.setPrimaryActorOrigin(placement.origin, animated: true)
      performTauntAtSpot()
    }
  }

  /// Smart surface-aware drop target resolver:
  /// 1. If ANY visible, unoccluded standable window top edge sits directly beneath Naiwa's vertical drop path
  ///    (regardless of height — including Jax Buffer's own console window!), automatically extend drop distance
  ///    all the way down onto that window's top edge!
  /// 2. If NO standable window lies below:
  ///    - Near screen bottom (`<= 220pt`): fall cleanly onto the bottom desktop floor (`bottomFloorY`).
  ///    - High up in open air (`> 220pt`): fall an expressive moderate distance (`140pt`) and settle cleanly there!
  typealias DropTarget = (targetFloorY: CGFloat, landedWindow: WindowGeometrySnapshot?)

  func queryDropTarget(
    _ frame: NSRect, nowMs: Int64, completion: @escaping @MainActor (PetAutonomyController, DropTarget) -> Void
  ) {
    let generation = facade.windowGeometrySensor.dragGeneration
    requestGeometry(fallback: nil as WindowGeometrySnapshot?, requiresActiveStage: false, issue: { reply in
      facade.windowGeometrySensor.queryWindowLedgeBelowAsync(
        dragGeneration: generation, isFinal: true, panelFrame: frame, footLocalY: facade.floatingStage.primaryFootLocalY,
        excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers, nowMs: nowMs
      ) { win, result in
        reply(result == .failed ? nil : win)
      }
    }) { controller, win in
      controller.windowGeometrySensor.cancelDrag(generation: generation)
      completion(controller, controller.locomotion.resolveDropTarget(for: frame, window: win))
    }
  }

  func resolveDropTarget(for panelFrame: NSRect, window: WindowGeometrySnapshot?) -> DropTarget {
    let bottomFloorY = facade.floatingStage.computeDesktopBottomFloorOriginY(for: panelFrame)
    if let win = window {
      let ledgeOriginY = round(CGFloat(win.frame.y + win.frame.height) - facade.floatingStage.primaryFootLocalY - 1.5)
      if ledgeOriginY >= bottomFloorY - 8.0 {
        return (ledgeOriginY, win)
      }
    }

    let altitude = max(0, panelFrame.origin.y - bottomFloorY)
    if altitude <= GravityFallKinematics.nearBottomSnapAltitudePt {
      return (bottomFloorY, nil)
    }
    let openAirTargetY = round(max(bottomFloorY, panelFrame.origin.y - GravityFallKinematics.openAirDropDistancePt))
    return (openAirTargetY, nil)
  }

  func handleHorizontalPortalWrap(exitedLeft: Bool) {
    let nowMs = facade.transitions.stateMachine.nowMs()
    guard nowMs - lastHorizontalPortalBubbleMs >= 6_000,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isQuickBeatEventActive,
          !facade.floatingStage.isThoughtBubbleVisible else {
      return
    }
    lastHorizontalPortalBubbleMs = nowMs
    let lines = exitedLeft
      ? ["地球果然是圆的…", "左边钻出去，右边就出来了♪", "虫洞通勤，抄个近道…"]
      : ["右边溜出去，左边再逛回来♪", "原来屏幕两头是连着的…", "绕地球半圈回来继续巡视…"]
    let line = lines[facade.behavior.thoughtCycleIndex % lines.count]
    facade.behavior.advanceThoughtCycle()
    facade.floatingStage.showPrimaryThought(line, mood: .curious, duration: 3.4)
  }

  private func shouldTriggerVerticalPortalFall(
    dropHeight: CGFloat,
    landedWindow: WindowGeometrySnapshot?,
    releaseVelocity: CGPoint,
    nowMs: Int64
  ) -> Bool {
    guard landedWindow == nil else { return false }
    guard !facade.behavior.memorySnapshot.hasActiveKind("recent_portal_fall") else { return false }
    let isDownwardPull = (releaseVelocity.y <= -220.0)
    guard isDownwardPull || dropHeight >= 150.0 else { return false }
    let threshold: Double = isDownwardPull ? 0.48 : 0.28
    let roll: Double
    if let override = portalFallRollOverrideForTesting {
      roll = override
    } else if facade.floatingStage.skipsGravityFallAnimationForTesting {
      // Keep deterministic non-portal drop tests flake-free unless explicitly testing portal fall!
      return false
    } else {
      roll = Double.random(in: 0.0..<1.0)
    }
    return roll < threshold
  }

  func beginGravityFreefallToFloor(
    targetFloorY: CGFloat,
    landedWindow: WindowGeometrySnapshot?,
    source: String,
    detachedWindowCooldown: Bool,
    dropScreenPoint: NSPoint
  ) {
    let nowMs = CoreClock.nowMs()
    let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: targetFloorY, width: 196, height: 196)
    let releaseVelocity = facade.floatingStage.latestDragReleaseVelocity
    let rawDropHeight = max(0, panelFrame.origin.y - targetFloorY)
    let triggeredPortalFall = shouldTriggerVerticalPortalFall(
      dropHeight: rawDropHeight,
      landedWindow: landedWindow,
      releaseVelocity: releaseVelocity,
      nowMs: nowMs
    )
    let triggeredShakeDizzy = facade.interaction.pendingLiftShakeDizzy && landedWindow == nil
    facade.interaction.clearPendingDizziness()
    let portalWraps = triggeredPortalFall ? 3 : 0
    let effectiveFloorY = triggeredPortalFall
      ? facade.floatingStage.computeDesktopBottomFloorOriginY(for: panelFrame)
      : targetFloorY
    let dropHeight = max(0, panelFrame.origin.y - effectiveFloorY)
    lastPortalFallWrapCountForTesting = 0

    let horizontalBounds: (minX: CGFloat, maxX: CGFloat)? = landedWindow.map { win in
      let minX = CGFloat(win.frame.x) + 12.0
      let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - 12.0)
      return (minX, maxX)
    }

    let applyPostLandingState: @MainActor (_ fallenDistance: CGFloat, _ impactSpeed: CGFloat) -> Void = { [weak self] fallenDistance, impactSpeed in
      guard let self else { return }
      let landMs = self.facade.transitions.stateMachine.nowMs()
      self.isFallingFromPickup = false
      let enterDizzyCrash = ((triggeredPortalFall || triggeredShakeDizzy) && landedWindow == nil)
      let landingIntent = enterDizzyCrash ? "crash.dizzy" : "idle.front"
      self.facade.behavior.setBehavior(enterDizzyCrash ? PetAutonomyController.intentTitle("crash.dizzy") : nil, seconds: enterDizzyCrash ? 8 : 0)
      self.facade.transitions.commitLanding(
        intent: landingIntent,
        reason: triggeredPortalFall ? "三次穿屏重摔坐瘫冒星" : (triggeredShakeDizzy ? "拎起晃晕落地冒星" : "触底缓冲落地回待机"),
        nowMs: landMs
      )
      if enterDizzyCrash {
        NativeAudioPlayer.shared.playFoley(.gasp, nowMs: landMs)
      }
      if let win = landedWindow {
        self.activeWindowHost = PetAutonomyController.PerchedWindowHost(
          windowNumber: win.windowNumber,
          ownerName: win.ownerName,
          lastFrame: win.frame,
          occludedSinceMs: nil
        )
        self.wasPerchedOnWindow = true
        self.lastPerchedWindowNumber = win.windowNumber
        let bMinX = CGFloat(win.frame.x) + 12.0
        let bMaxX = max(bMinX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - 12.0)
        self.facade.floatingStage.patrolBoundsOverride = (minX: bMinX, maxX: bMaxX)
        self.facade.floatingStage.setPrimaryPerchedOnWindowEdge(true)
        self.refreshSpatialTrackingTimerCadence()
        self.facade.floatingStage.showPrimaryBubble("稳稳落到「\(win.ownerName)」窗顶啦！", style: .speech, duration: 2.6)
        self.scheduleCozyWindowSitAfterLanding(windowNumber: win.windowNumber, ownerName: win.ownerName, delaySeconds: 1.8)
        self.facade.interaction.recordInteraction("物理下坠 \(Int(round(fallenDistance)))pt 落至「\(win.ownerName)」窗顶")
        self.facade.behavior.appendAudit(
          category: .interaction,
          source: source,
          headline: "自由落体稳落「\(win.ownerName)」窗顶",
          detail: "下坠高度 \(Int(round(fallenDistance)))pt｜触底速度 \(Int(round(impactSpeed)))pt/s"
        )
      } else {
        self.activeWindowHost = nil
        self.facade.floatingStage.setPrimaryPerchedOnWindowEdge(false)
        if let landedFrame = self.facade.floatingStage.primaryActorScreenFrame {
          self.lastDesktopRestingOrigin = landedFrame.origin
        }
        if triggeredPortalFall {
          self.facade.registry.memoryAdapter.recordWorking(
            kind: "recent_portal_fall",
            title: "刚经历了三次屏幕穿越摔落",
            detail: "30 秒冷却，保留虫洞彩蛋惊喜感",
            ttlSeconds: 30,
            intensity: 1.0,
            nowMs: landMs
          )
          self.facade.behavior.refreshMemory(nowMs: landMs)
          self.facade.floatingStage.showPrimaryBubble("咚！……天旋地转，刚才是不是穿越了三次…？", style: .speech, duration: 3.8)
          self.facade.interaction.recordInteraction("触发 3 次竖向屏幕穿越后重摔落地！")
          self.facade.behavior.appendAudit(
            category: .interaction,
            source: "屏幕虫洞彩蛋",
            headline: "连续 3 次上下穿屏后重摔桌面",
            detail: "累计坠落 \(Int(round(fallenDistance)))pt｜触底速度 \(Int(round(impactSpeed)))pt/s"
          )
        } else if triggeredShakeDizzy {
          self.facade.floatingStage.showPrimaryBubble("呜哇——被你晃晕了，眼前全是小星星…轻抚一下扶我醒神…", style: .speech, duration: 3.6)
          self.facade.interaction.recordInteraction("拎起晃晕落地冒星！")
          self.facade.behavior.appendAudit(
            category: .interaction,
            source: "拎起摇晃彩蛋",
            headline: "拎起剧烈摇晃后落地眩晕冒星",
            detail: "可通过顺毛轻抚立即扶醒，或 8 秒后自然回神"
          )
          self.facade.behavior.recordCausalTrace(
            category: .interaction,
            source: "屏幕虫洞彩蛋",
            headline: "拖拽下落触发 3 次上下屏幕穿越！",
            humanSummary: "底部钻出 → 顶部掉出 ×3 → 最终咚地摔回桌面（30 秒冷却）",
            steps: [
              CausalTraceStep(stage: "1. 物理释放", headline: "自由下坠触发竖向虫洞", detail: "循环穿越屏幕 3 圈"),
              CausalTraceStep(stage: "2. 摔晕冒星", headline: "快速坐瘫摇头晃脑 + 3D 星环", detail: "「咚！……天旋地转，刚才是不是穿越了三次…？」（轻抚可提前扶醒）"),
            ],
            nowMs: landMs
          )
        } else if detachedWindowCooldown {
          self.facade.floatingStage.showPrimaryBubble("好嘞，落到这里先乖乖待着～", style: .speech, duration: 2.6)
        } else if fallenDistance >= 140 {
          if fallenDistance >= 180,
             self.facade.behavior.activeBlockReason == nil,
             !self.facade.behavior.memorySnapshot.hasActiveKind("recent_drop_pose") {
            self.facade.registry.memoryAdapter.recordWorking(
              kind: "recent_drop_pose",
              title: "高空落地摆出防御收势",
              detail: "55 秒冷却",
              ttlSeconds: 55,
              intensity: 0.9,
              nowMs: landMs
            )
            self.facade.behavior.refreshMemory(nowMs: landMs)
            let dropPool = [
              NaiwaExpansionPoseCatalog.kungfu,
              NaiwaExpansionPoseCatalog.fingerWag,
              NaiwaExpansionPoseCatalog.armsCrossed,
            ]
            let chosen = dropPool[self.facade.behavior.bubbleCycleIndex % dropPool.count]
            self.facade.behavior.advanceBubbleCycle()
            let dropLine: String
            switch chosen {
            case NaiwaExpansionPoseCatalog.kungfu:
              dropLine = "还好本蛙下盘稳，高空落地直接扎马步！"
            case NaiwaExpansionPoseCatalog.fingerWag:
              dropLine = "喂！下次这么高松手先打招呼，圆肚皮都震麻啦！"
            default:
              dropLine = "哼，说松手就松手，我要抱臂记小本本了！"
            }
            if self.facade.transitions.launchExpansionPoseReaction(
              from: [chosen],
              source: "高空落地收势",
              writeSource: .gravityFall,
              customEntryLine: dropLine,
              nowMs: landMs
            ) != nil {
              self.facade.interaction.recordInteraction("高空落地 → \(PetAutonomyController.intentTitle(chosen))")
            } else {
              self.facade.floatingStage.showPrimaryBubble(dropLine, style: .spark, duration: 3.2)
            }
          } else {
            let highDropLines = ["哎哟…差点把圆肚皮摔扁了！", "哼，摔得圆肚皮一颤一颤的…"]
            self.facade.floatingStage.showPrimaryBubble(highDropLines[self.facade.behavior.bubbleCycleIndex % highDropLines.count], style: .spark, duration: 3.2)
            self.facade.behavior.advanceBubbleCycle()
          }
        } else {
          let gentleLines = ["哼，算你轻手轻脚放下我！", "脚踏实地的感觉真好～"]
          self.facade.floatingStage.showPrimaryBubble(gentleLines[self.facade.behavior.bubbleCycleIndex % gentleLines.count], style: .speech, duration: 2.6)
          self.facade.behavior.advanceBubbleCycle()
        }
        if !triggeredPortalFall {
          self.facade.interaction.recordInteraction(fallenDistance > GravityFallKinematics.minDropThresholdPt
            ? "物理下坠 \(Int(round(fallenDistance)))pt 后稳稳落地"
            : "贴底松手落地（(\(Int(dropScreenPoint.x)), \(Int(dropScreenPoint.y)))）")
          self.facade.behavior.appendAudit(
            category: .interaction,
            source: source,
            headline: fallenDistance > GravityFallKinematics.minDropThresholdPt ? "自由落体缓冲落地回待机" : "贴底松手直接落地回待机",
            detail: "下坠高度 \(Int(round(fallenDistance)))pt｜触底速度 \(Int(round(impactSpeed)))pt/s｜恢复自主倒计时 \(self.facade.behavior.secondsUntilNextDecision)s"
          )
        }
      }
      self.facade.behavior.rescheduleDecision()
      self.facade.refreshAllPlaneSnapshots(nowMs: landMs, applySpatialMovement: false)
    }

    let handlePortalWrap: @MainActor (_ passIndex: Int) -> Void = { [weak self] passIndex in
      guard let self else { return }
      self.lastPortalFallWrapCountForTesting = passIndex
      NativeAudioPlayer.shared.playFoley(.gasp, nowMs: self.facade.transitions.stateMachine.nowMs())
      let line: String
      switch passIndex {
      case 1:
        line = "诶？！我怎么从屏幕顶上掉出来了？！"
      case 2:
        line = "等等——怎么还在无限循环啊救命！！"
      default:
        line = "第三次了！！屏幕是不是出 BUG 啦——！"
      }
      self.facade.floatingStage.showPrimaryBubble(line, style: .spark, duration: 1.6)
    }

    if triggeredPortalFall || dropHeight > GravityFallKinematics.minDropThresholdPt {
      isFallingFromPickup = true
      facade.behavior.setBehavior(triggeredPortalFall ? "屏幕穿越下坠" : PetAutonomyController.intentTitle("pickup.fall"), seconds: 0)
      if triggeredPortalFall {
        facade.floatingStage.showPrimaryBubble("哇——刹不住车掉出屏幕啦！", style: .spark, duration: 1.4)
      } else if dropHeight >= 200 {
        facade.floatingStage.showPrimaryBubble("哇——要掉下去啦！", style: .spark, duration: 1.0)
      } else {
        facade.floatingStage.dismissPrimaryBubble()
      }
      _ = facade.transitions.commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: "pickup.fall",
          source: .gravityFall,
          reason: triggeredPortalFall ? "触发 3 次竖向屏幕穿越下坠" : "松手自由落体下坠",
          locksMidair: true,
          applyRefractoryLock: false
        )
      )
      facade.floatingStage.startPrimaryGravityFall(
        targetFloorOriginY: effectiveFloorY,
        horizontalBounds: horizontalBounds,
        verticalPortalWraps: portalWraps,
        onPortalWrap: triggeredPortalFall ? handlePortalWrap : nil,
        onImpact: applyPostLandingState
      )
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    } else {
      facade.floatingStage.startPrimaryGravityFall(
        targetFloorOriginY: effectiveFloorY,
        horizontalBounds: horizontalBounds,
        onImpact: applyPostLandingState
      )
    }
  }

  // MARK: - Spatial Anchor Resolution & Low-CPU Adaptive Window Tracking (Phase B)

  func refreshSpatialTrackingTimerCadence() {
    let hasPinnedHost = (activeWindowHost != nil) || (activeSidePeekHost?.windowNumber != nil)
    let needsTracking = hasPinnedHost
      || (facade.registry.activeSpatialMode == .windowTopEdge && facade.windowGeometrySensor.isEnabled)
    let nowMs = CoreClock.nowMs()
    let isMouseDraggingAnything = NSEvent.pressedMouseButtons != 0
    // Only enter fast-tracking cadence when a window actually moved recently OR user is dragging while perched on a pinned host.
    let wantsFastCadence = (nowMs < fastTrackingUntilMs) || (hasPinnedHost && isMouseDraggingAnything)
    // When not perched on a pinned window, app-activation events already wake the sensor immediately;
    // poll passively at 2.0s instead of 0.65s to cut background CGWindowListCopyWindowInfo load by 3x.
    let desiredInterval: TimeInterval
    let throttleMs: Int64
    if !needsTracking {
      desiredInterval = 0
      throttleMs = 5_000
    } else if wantsFastCadence {
      desiredInterval = 0.12
      throttleMs = 120
    } else if hasPinnedHost {
      desiredInterval = 0.65
      throttleMs = 480
    } else {
      desiredInterval = 2.0
      throttleMs = 1_800
    }
    facade.windowGeometrySensor.passiveWindowListThrottleMs = throttleMs
    guard needsTracking, facade.behavior.heartbeatTimer != nil else {
      stopSpatialTrackingTimer()
      return
    }
    guard spatialTrackingTimer == nil || abs(currentSpatialPollInterval - desiredInterval) > 0.01 else { return }

    stopSpatialTrackingTimer()
    currentSpatialPollInterval = desiredInterval
    let t = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.tickSpatialTracking()
      }
    }
    t.tolerance = desiredInterval * 0.25
    RunLoop.main.add(t, forMode: .common)
    spatialTrackingTimer = t
  }

  func stopSpatialTrackingTimer() {
    spatialTrackingTimer?.invalidate()
    spatialTrackingTimer = nil
    currentSpatialPollInterval = 0
  }

  /// Tracks the currently pinned host window (`activeWindowHost`) for movement, resize, occlusion,
  /// menu-bar headroom loss, or close/minimize — triggering realistic physical reactions automatically!
  func pollActiveWindowHostNow(nowMs: Int64 = CoreClock.nowMs()) {
    guard let host = activeWindowHost,
          facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = facade.floatingStage.primaryActorScreenFrame else {
      return
    }
    if !facade.windowGeometrySensor.hasSyntheticOverride && NSScreen.screens.isEmpty {
      applyTrackedWindowHostStatus(.vanished, expectedWindowNumber: host.windowNumber, nowMs: nowMs)
      return
    }
    facade.windowGeometrySensor.queryTrackedWindowStatusAsync(
      windowNumber: host.windowNumber, petMidX: panelFrame.midX,
      excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers, nowMs: nowMs
    ) { [weak self] status in
      self?.applyTrackedWindowHostStatus(status, expectedWindowNumber: host.windowNumber, nowMs: nowMs)
    }
  }

  private func pollActiveWindowHostAsync(nowMs: Int64 = CoreClock.nowMs()) {
    guard let host = activeWindowHost,
          facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = facade.floatingStage.primaryActorScreenFrame else {
      return
    }
    let targetWinNum = host.windowNumber
    facade.windowGeometrySensor.queryTrackedWindowStatusAsync(
      windowNumber: targetWinNum,
      petMidX: panelFrame.midX,
      excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    ) { [weak self] status in
      self?.applyTrackedWindowHostStatus(status, expectedWindowNumber: targetWinNum, nowMs: CoreClock.nowMs())
    }
  }

  private func applyTrackedWindowHostStatus(
    _ status: MacOSWindowGeometrySensor.TrackedWindowStatus,
    expectedWindowNumber: Int,
    nowMs: Int64
  ) {
    guard var host = activeWindowHost,
          host.windowNumber == expectedWindowNumber,
          facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = facade.floatingStage.primaryActorScreenFrame else {
      return
    }

    switch status {
    case .visible(let win):
      host.occludedSinceMs = nil
      let deltaX = CGFloat(win.frame.x - host.lastFrame.x)
      let deltaY = CGFloat((win.frame.y + win.frame.height) - (host.lastFrame.y + host.lastFrame.height))
      let windowMoved = abs(deltaX) > 0.5 || abs(deltaY) > 0.5 || abs(win.frame.width - host.lastFrame.width) > 0.5
      if windowMoved {
        fastTrackingUntilMs = nowMs + 1_200
      }
      host.lastFrame = win.frame
      activeWindowHost = host
      facade.floatingStage.setPrimaryPerchedOnWindowEdge(true)

      let intent = facade.currentPrimaryIntent
      let edgeInset: CGFloat = (intent == "sleep.prone" || intent == "sleep.supine") ? 26.0 : 12.0
      let minX = CGFloat(win.frame.x) + edgeInset
      let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - edgeInset)
      facade.floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)

      // Follow horizontal drag of host window while letting walk/rain_walk move freely inside [minX, maxX]
      let shiftedX = windowMoved ? (panelFrame.origin.x + deltaX) : panelFrame.origin.x
      let targetX = round(min(max(shiftedX, minX), maxX))

      if intent != "action.rain_walk" {
        let contactLocalY = facade.floatingStage.primaryWindowContactLocalY(forIntent: intent)
        let targetY = round(CGFloat(win.frame.y + win.frame.height) - contactLocalY - 1.5)
        if abs(panelFrame.origin.x - targetX) > 0.5 || abs(panelFrame.origin.y - targetY) > 0.5 {
          facade.floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: targetY), animated: !windowMoved)
        }
      } else if abs(panelFrame.origin.x - targetX) > 0.5 {
        facade.floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: panelFrame.origin.y), animated: false)
      }

    case .vanished:
      // Host window closed or minimized -> support surface vanished -> startled physical freefall!
      let oldOwner = host.ownerName
      clearPinnedWindowHost()
      facade.floatingStage.showPrimaryBubble("诶？「\(oldOwner)」凳子怎么没啦！", duration: 1.9)
      facade.windowGeometrySensor.beginDrag()
      queryDropTarget(panelFrame, nowMs: nowMs) { controller, resolved in
        controller.locomotion.beginGravityFreefallToFloor(
          targetFloorY: resolved.targetFloorY, landedWindow: resolved.landedWindow,
          source: "宿主窗口消失", detachedWindowCooldown: false, dropScreenPoint: panelFrame.origin)
        controller.locomotion.refreshSpatialTrackingTimerCadence()
      }

    case .headroomTooTight(let win):
      // Host window dragged tight against menu bar (< 28pt) or maximized/fullscreen -> hop gracefully down to desktop
      clearPinnedWindowHost()
      facade.floatingStage.showPrimaryBubble("「\(win.ownerName)」顶到菜单栏啦，我先下来～", duration: 1.9)
      if facade.currentPrimaryIntent == "sit.ledge" {
        _ = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "顶边空间不足回待机", applyRefractoryLock: false)
        )
      }
      returnPetToDesktopRestingSpot(animated: true)
      refreshSpatialTrackingTimerCadence()

    case .occluded(let win):
      // Another higher-Z window covered Naiwa's perch spot -> after 400ms grace, never float sitting on thin air!
      let since = host.occludedSinceMs ?? nowMs
      host.occludedSinceMs = since
      activeWindowHost = host
      guard nowMs - since >= 400 else { return }

      clearPinnedWindowHost()
      if facade.currentPrimaryIntent == "sit.ledge" {
        _ = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "窗沿被遮挡起身", applyRefractoryLock: false)
        )
      }
      if facade.registry.activeSpatialMode == .windowTopEdge {
        querySeat(nowMs: nowMs) { controller, alt in
          controller.locomotion.resumeAfterOcclusion(alt, previous: win, panelFrame: panelFrame, nowMs: nowMs)
        }
      } else {
        resumeAfterOcclusion(nil, previous: win, panelFrame: panelFrame, nowMs: nowMs)
      }
    }
  }

  func resumeAfterOcclusion(
    _ alt: WindowGeometrySnapshot?, previous win: WindowGeometrySnapshot, panelFrame: NSRect, nowMs: Int64
  ) {
    guard activeWindowHost == nil, !isFallingFromPickup else { return }
    if let alt, facade.registry.activeSpatialMode == .windowTopEdge {
      let edgeInset: CGFloat = 14.0
      let minX = CGFloat(alt.frame.x) + edgeInset
      let maxX = max(minX, CGFloat(alt.frame.x + alt.frame.width) - panelFrame.width - edgeInset)
      let destX = round(min(max(CGFloat(alt.frame.x) + CGFloat(alt.frame.width) * 0.65 - panelFrame.width * 0.5, minX), maxX))
      let destY = round(CGFloat(alt.frame.y + alt.frame.height) - facade.floatingStage.primaryFootLocalY - 1.5)
      activeWindowHost = PetAutonomyController.PerchedWindowHost(windowNumber: alt.windowNumber, ownerName: alt.ownerName, lastFrame: alt.frame, occludedSinceMs: nil)
      wasPerchedOnWindow = true
      lastPerchedWindowNumber = alt.windowNumber
      facade.floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)
      facade.floatingStage.setPrimaryPerchedOnWindowEdge(true)
      _ = performLocomotionMove(to: NSPoint(x: destX, y: destY), source: "遮挡自动换窗", label: "避让跃至「\(alt.ownerName)」", nowMs: nowMs)
      facade.floatingStage.showPrimaryBubble("被挡住啦，跳到「\(alt.ownerName)」这边～", duration: 1.8)
    } else {
      facade.floatingStage.showPrimaryBubble("「\(win.ownerName)」被挡住啦，先回桌面～", duration: 1.8)
      returnPetToDesktopRestingSpot(animated: true)
    }
    refreshSpatialTrackingTimerCadence()
  }

  /// Tracks the active floating window side edge while in `peek.edge` so Naiwa's 3 fingers stay
  /// 0.00px glued when the user moves/resizes the window, and smoothly self-retracts if closed/occluded!
  func pollActiveSidePeekHostNow(nowMs: Int64 = CoreClock.nowMs()) {
    guard !isSidePeekInTransit,
          let host = activeSidePeekHost,
          let winNum = host.windowNumber,
          facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = facade.floatingStage.primaryActorScreenFrame else {
      return
    }
    if !facade.windowGeometrySensor.hasSyntheticOverride && NSScreen.screens.isEmpty {
      applyTrackedSidePeekStatus(.vanished, expectedWindowNumber: winNum, nowMs: nowMs)
      return
    }
    facade.windowGeometrySensor.queryTrackedSidePeekStatusAsync(
      windowNumber: winNum, edge: host.edge, targetCenterY: panelFrame.midY,
      excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers, nowMs: nowMs
    ) { [weak self] status in
      self?.applyTrackedSidePeekStatus(status, expectedWindowNumber: winNum, nowMs: nowMs)
    }
  }

  private func pollActiveSidePeekHostAsync(nowMs: Int64 = CoreClock.nowMs()) {
    guard !isSidePeekInTransit,
          let host = activeSidePeekHost,
          let winNum = host.windowNumber,
          facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = facade.floatingStage.primaryActorScreenFrame else {
      return
    }
    facade.windowGeometrySensor.queryTrackedSidePeekStatusAsync(
      windowNumber: winNum,
      edge: host.edge,
      targetCenterY: panelFrame.midY,
      excludedWindowNumbers: facade.floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    ) { [weak self] status in
      self?.applyTrackedSidePeekStatus(status, expectedWindowNumber: winNum, nowMs: CoreClock.nowMs())
    }
  }

  private func applyTrackedSidePeekStatus(
    _ status: MacOSWindowGeometrySensor.TrackedSidePeekStatus,
    expectedWindowNumber: Int,
    nowMs: Int64
  ) {
    guard !isSidePeekInTransit,
          var host = activeSidePeekHost,
          host.windowNumber == expectedWindowNumber,
          facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics else {
      return
    }
    switch status {
    case .visible(let win):
      host.occludedSinceMs = nil
      let moved = abs(win.frame.x - host.lastFrame.x) > 0.5
        || abs(win.frame.y - host.lastFrame.y) > 0.5
        || abs(win.frame.width - host.lastFrame.width) > 0.5
        || abs(win.frame.height - host.lastFrame.height) > 0.5
      host.lastFrame = win.frame
      host.screenVisibleFrame = win.screenVisibleFrame
      activeSidePeekHost = host
      if moved {
        fastTrackingUntilMs = nowMs + 1_200
        let newOrigin = facade.floatingStage.primarySidePeekOrigin(
          for: win.frame,
          edge: host.edge,
          screenVisibleFrame: win.screenVisibleFrame
        )
        facade.floatingStage.setPrimaryActorOrigin(newOrigin, animated: false)
      }
    case .occluded:
      let since = host.occludedSinceMs ?? nowMs
      host.occludedSinceMs = since
      activeSidePeekHost = host
      guard nowMs - since >= 350 else { return }
      if facade.currentPrimaryIntent == "peek.edge" {
        facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
        facade.behavior.setBehavior(nil, seconds: 0)
        _ = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "偷瞄窗边被遮挡缩回", applyRefractoryLock: false)
        )
        facade.floatingStage.showPrimaryThought("被挡住啦，先缩回去…", mood: .curious, duration: 2.2)
      }
    case .clearanceTooTight, .vanished:
      if facade.currentPrimaryIntent == "peek.edge" {
        facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
        facade.behavior.setBehavior(nil, seconds: 0)
        let msg = (status == .vanished) ? "诶？窗口收起来了，先撤～" : "窗边空间不够啦，先缩回去～"
        _ = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "偷瞄窗口变化自动缩回", applyRefractoryLock: false)
        )
        facade.floatingStage.showPrimaryThought(msg, mood: .curious, duration: 2.2)
        if status == .vanished {
          finishSidePeekReturnToRestingSpot(host)
        }
      } else {
        finishSidePeekReturnToRestingSpot(host)
      }
    }
  }

  private func tickSpatialTracking() {
    let t0 = CACurrentMediaTime()
    defer {
      PetPerfLogger.shared.recordMainThreadTask(
        kind: "autonomy.spatialTick",
        ms: (CACurrentMediaTime() - t0) * 1000.0
      )
    }
    guard facade.floatingStage.isActive,
          !facade.interaction.isLiftedNow,
          !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics else {
      return
    }
    let nowMs = CoreClock.nowMs()
    if activeSidePeekHost != nil {
      pollActiveSidePeekHostAsync(nowMs: nowMs)
      refreshSpatialTrackingTimerCadence()
      return
    }
    if activeWindowHost != nil {
      pollActiveWindowHostAsync(nowMs: nowMs)
      refreshSpatialTrackingTimerCadence()
      return
    }
    guard facade.registry.activeSpatialMode == .windowTopEdge, facade.windowGeometrySensor.isEnabled else {
      stopSpatialTrackingTimer()
      return
    }
    facade.behavior.sampleWindow(nowMs: nowMs)
    if facade.windowGeometrySensor.lastPollDidMove {
      fastTrackingUntilMs = nowMs + 1_200
    }
    if facade.windowGeometrySensor.hasSyntheticOverride {
      resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: !facade.windowGeometrySensor.lastPollDidMove)
    }
    refreshSpatialTrackingTimerCadence()
  }

  func resolveSpatialAnchorIfNeeded(
    nowMs: Int64,
    applyMovement: Bool,
    animate: Bool,
    isExplicitSpatialCommand: Bool = false
  ) {
    // While actively docked to a floating window's side edge (`peek.edge` or its retract clip),
    // never let the top-edge adapter yank Naiwa away from her 3D-overlap border!
    if let peekHost = activeSidePeekHost {
      let sideLabel = (peekHost.edge == .left) ? "左沿" : "右沿"
      let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
      spatialResolution = SpatialAnchorResolution(
        mode: facade.registry.activeSpatialMode,
        targetOrigin: CorePoint(x: Double(panelFrame.origin.x), y: Double(panelFrame.origin.y)),
        patrolMinX: Double(panelFrame.origin.x),
        patrolMaxX: Double(panelFrame.origin.x),
        isPerchedOnWindow: peekHost.windowNumber != nil,
        statusSummary: peekHost.windowNumber != nil
          ? "窗边暗中观察 · 贴靠「\(peekHost.ownerName)」\(sideLabel)"
          : "窗边暗中观察 · 贴靠屏幕右侧"
      )
      return
    }

    // If pinned to a specific visible window host (via manual drop or window-ledge sit), do NOT let
    // the foreground-only adapter kick Naiwa off when another maximized window is active!
    if let host = activeWindowHost {
      facade.floatingStage.setPrimaryPerchedOnWindowEdge(true)
      let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
      let edgeInset: Double = (facade.currentPrimaryIntent == "sleep.prone" || facade.currentPrimaryIntent == "sleep.supine") ? 26.0 : 12.0
      let minX = host.lastFrame.x + edgeInset
      let maxX = max(minX, host.lastFrame.x + host.lastFrame.width - Double(panelFrame.width) - edgeInset)
      let contactY = Double(facade.floatingStage.primaryWindowContactLocalY(forIntent: facade.currentPrimaryIntent))
      let targetY = round(host.lastFrame.y + host.lastFrame.height - contactY - 1.5)
      spatialResolution = SpatialAnchorResolution(
        mode: facade.registry.activeSpatialMode,
        targetOrigin: CorePoint(x: Double(panelFrame.origin.x), y: targetY),
        patrolMinX: minX,
        patrolMaxX: maxX,
        isPerchedOnWindow: true,
        perchedWindowName: host.ownerName,
        perchedWindowNumber: host.windowNumber,
        fallbackReason: nil,
        statusSummary: "已落站：「\(host.ownerName)」窗顶"
      )
      if applyMovement {
        if facade.windowGeometrySensor.hasSyntheticOverride {
          pollActiveWindowHostNow(nowMs: nowMs)
        } else {
          pollActiveWindowHostAsync(nowMs: nowMs)
        }
      }
      return
    }
    let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let vf: NSRect
    let nowWall = CACurrentMediaTime()
    if !isExplicitSpatialCommand,
       facade.registry.activeSpatialMode == .freeDesktop,
       let cachedOrigin = cachedFreeDesktopPanelOrigin,
       let cachedVF = cachedFreeDesktopVisibleFrame,
       abs(cachedOrigin.x - panelFrame.origin.x) < 1.0,
       abs(cachedOrigin.y - panelFrame.origin.y) < 1.0,
       (nowWall - cachedFreeDesktopScreenAt) < 10.0 {
      vf = cachedVF
    } else {
      let screen = NSScreen.screens.first(where: { $0.frame.intersects(panelFrame) })
        ?? NSScreen.main ?? NSScreen.screens.first
      vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
      cachedFreeDesktopPanelOrigin = panelFrame.origin
      cachedFreeDesktopVisibleFrame = vf
      cachedFreeDesktopScreenAt = nowWall
    }

    let detachRem = facade.behavior.memorySnapshot.remainingSeconds(forKind: "window_detached_cooldown", nowMs: nowMs)
    let ctx = SpatialAnchorContext(
      currentPanelFrame: CoreRect(x: panelFrame.origin.x, y: panelFrame.origin.y, width: panelFrame.width, height: panelFrame.height),
      screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
      footLocalY: Double(facade.floatingStage.primaryWindowContactLocalY(forIntent: facade.currentPrimaryIntent)),
      world: facade.behavior.worldState,
      detachCooldownRemainingSeconds: detachRem,
      isUserDraggingPet: facade.interaction.isLiftedNow,
      nowMs: nowMs
    )
    let resolved = facade.registry.activeSpatialAdapter.resolve(context: ctx)
    if resolved != spatialResolution {
      spatialResolution = resolved
    }
    if facade.registry.activeSpatialMode == .windowTopEdge {
      facade.floatingStage.setPrimaryPerchedOnWindowEdge(resolved.isPerchedOnWindow)
    }

    // Never yank Naiwa off mid-performance (`emotion.laugh` / `emotion.happy` / `action.rain_walk` / `sleep.prone` /
    // `emotion.grievance` / active QBE / transitions / side-peek transit) when the user merely switches foreground windows!
    // Explicit user commands ("站到窗顶") still allow perching from sustained states like `emotion.grievance`.
    let deferAutomaticSpatialMove = isSidePeekInTransit
      || PetAutonomyController.isOneShotIntent(facade.currentPrimaryIntent)
      || facade.transitions.stateMachine.phase.isLockedTransition
      || (!isExplicitSpatialCommand && (
        facade.transitions.stateMachine.activeQBESceneKey != nil
        || facade.currentPrimaryIntent == "sleep.prone"
        || facade.currentPrimaryIntent == "emotion.grievance"
        || facade.currentPrimaryIntent == "crash.dizzy"
      ))

    guard applyMovement, facade.floatingStage.isActive, !facade.interaction.isLiftedNow, !isFallingFromPickup,
          !facade.floatingStage.isPerformingAnyMidairPhysics, !deferAutomaticSpatialMove else { return }

    if resolved.isPerchedOnWindow, let target = resolved.targetOrigin {
      if !wasPerchedOnWindow {
        lastDesktopRestingOrigin = panelFrame.origin
      }
      facade.floatingStage.patrolBoundsOverride = (minX: CGFloat(resolved.patrolMinX), maxX: CGFloat(resolved.patrolMaxX))
      let newlyPerched = !wasPerchedOnWindow
      let switchedWindow = wasPerchedOnWindow && (lastPerchedWindowNumber != nil && lastPerchedWindowNumber != resolved.perchedWindowNumber)
      wasPerchedOnWindow = true
      lastPerchedWindowNumber = resolved.perchedWindowNumber
      lastLoggedFallbackReason = nil

      let dest = NSPoint(x: target.x, y: target.y)
      if newlyPerched || switchedWindow {
        let app = resolved.perchedWindowName ?? "前台窗口"
        _ = performLocomotionMove(
          to: dest,
          source: "窗顶吸附适配器",
          label: switchedWindow ? "跨窗跃至「\(app)」" : "跃上「\(app)」窗顶",
          nowMs: nowMs,
          playLandingPose: true,
          onLandedBubble: (switchedWindow ? "跳来「\(app)」这边陪你～" : "一跃上「\(app)」窗顶，视野真不错！", .speech, 2.6)
        )
        facade.behavior.recordAffect(.windowPerched(appName: app), nowMs: nowMs)
        facade.registry.memoryAdapter.recordEpisodicEvent("perch", nowMs: nowMs)
        if let winNum = resolved.perchedWindowNumber {
          scheduleCozyWindowSitAfterLanding(windowNumber: winNum, ownerName: app, delaySeconds: 2.4)
        }
      } else {
        // Same window being dragged smoothly by user: follow glued to titlebar with zero jump jitter!
        facade.floatingStage.setPrimaryActorOrigin(dest, animated: animate)
      }
    } else {
      facade.floatingStage.patrolBoundsOverride = nil
      if wasPerchedOnWindow {
        wasPerchedOnWindow = false
        lastPerchedWindowNumber = nil
        returnPetToDesktopRestingSpot(animated: true)
        let reason = resolved.fallbackReason ?? "切换回自由桌面"
        if lastLoggedFallbackReason != reason {
          lastLoggedFallbackReason = reason
          facade.behavior.recordCausalTrace(
            category: .spatial,
            source: "窗顶吸附适配器",
            headline: "安全退回桌面",
            humanSummary: "降级原因：\(reason)",
            steps: [
              CausalTraceStep(stage: "空间门控", headline: "触发安全退回", detail: reason),
              CausalTraceStep(stage: "具身恢复", headline: "回到桌面基线", detail: "恢复自由桌面可见区巡逻"),
            ],
            nowMs: nowMs
          )
        }
      } else if facade.registry.activeSpatialMode == .windowTopEdge, let reason = resolved.fallbackReason, lastLoggedFallbackReason != reason {
        lastLoggedFallbackReason = reason
        facade.behavior.recordCausalTrace(
          category: .spatial,
          source: "窗顶吸附适配器",
          headline: "暂未吸附窗顶",
          humanSummary: "原因：\(reason)",
          steps: [CausalTraceStep(stage: "空间门控", headline: "保持桌面停靠", detail: reason)],
          nowMs: nowMs
        )
      }
    }
  }

  private func returnPetToDesktopRestingSpot(animated: Bool) {
    let fallbackScreen = NSScreen.main ?? NSScreen.screens.first
    let vf = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let panelW = facade.floatingStage.primaryActorScreenFrame?.width ?? 196
    let resting: NSPoint
    if let saved = lastDesktopRestingOrigin {
      let clampedX = min(max(vf.minX + 18, saved.x), vf.maxX - panelW - 18)
      let clampedY = min(max(vf.minY + 24, saved.y), vf.maxY - panelW - 24)
      resting = NSPoint(x: round(clampedX), y: round(clampedY))
    } else {
      resting = NSPoint(x: round(vf.maxX - panelW - 48), y: round(vf.minY + 28))
    }
    if animated {
      _ = performLocomotionMove(to: resting, source: "空间回落", label: "跃回桌面停靠点", nowMs: CoreClock.nowMs())
    } else {
      facade.floatingStage.setPrimaryActorOrigin(resting, animated: false)
    }
  }

  /// Routes any major spatial transition through the active pluggable `LocomotionAdapter`
  /// (`ParabolicJumpLocomotionAdapter` <-> `SmoothSlideLocomotionAdapter`) with full causal trace!
  @discardableResult
  private func performLocomotionMove(
    to targetOrigin: NSPoint,
    source: String,
    label: String,
    nowMs: Int64,
    playLandingPose: Bool = true,
    onLandedBubble: (text: String, style: PetBubbleStyle, duration: TimeInterval)? = nil,
    preferParabola: Bool = false,
    onArrival: (@MainActor () -> Void)? = nil
  ) -> ParabolicJumpPlan? {
    let currentFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let screen = NSScreen.screens.first(where: { $0.frame.contains(targetOrigin) })
      ?? NSScreen.screens.first(where: { $0.frame.intersects(currentFrame) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)

    guard let targetOrigin = facade.floatingStage.clearLanding(at: targetOrigin, for: currentFrame, within: vf) else { return nil }
    let fromPt = CorePoint(x: currentFrame.origin.x, y: currentFrame.origin.y)
    let toPt = CorePoint(x: targetOrigin.x, y: targetOrigin.y)
    let cfg = locomotionConfig

    let screenCoreRect = CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height)
    let hopWaypoints = ParabolicJumpLocomotionAdapter.splitMultiHopTargets(from: fromPt, to: toPt)
    let locomotion = preferParabola ? ParabolicJumpLocomotionAdapter() : facade.registry.activeLocomotionAdapter
    var plannedLegs: [ParabolicJumpPlan] = []
    var legStart = fromPt
    for waypoint in hopWaypoints {
      guard let safe = facade.floatingStage.clearLanding(at: NSPoint(x: waypoint.x, y: waypoint.y),
                                                  for: currentFrame, within: vf) else { return nil }
      let waypoint = CorePoint(x: safe.x, y: safe.y)
      if let leg = locomotion.planMove(
        from: legStart,
        to: waypoint,
        panelSize: Double(currentFrame.width),
        screenVisibleFrame: screenCoreRect,
        config: cfg,
        nowMs: nowMs
      ) {
        plannedLegs.append(leg)
        legStart = waypoint
      }
    }

    if let firstPlan = plannedLegs.first {
      facade.transitions.stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
      facade.floatingStage.performParabolicJumpSequence(
        plans: plannedLegs,
        showLandingDust: cfg.landingDustEnabled,
        onLanded: { [weak self] in
          guard let self, !self.facade.interaction.isLiftedNow, !self.isFallingFromPickup else { return }
          if playLandingPose {
            _ = self.facade.transitions.commitPrimaryTransition(
              PetStateTransitionRequest(targetIntent: "jump.land", source: .spatialSafety, reason: "\(label)缓冲落地", applyRefractoryLock: false)
            )
            self.facade.behavior.setBehavior(PetAutonomyController.intentTitle("jump.land"), seconds: 0)
          }
          if let b = onLandedBubble {
            self.facade.floatingStage.showPrimaryBubble(b.text, style: b.style, duration: b.duration)
          }
          onArrival?()
          self.facade.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
        }
      )
      let totalDist = plannedLegs.reduce(0.0) { $0 + $1.distancePt }
      let maxArc = plannedLegs.map(\.arcHeightAboveHighest).max() ?? firstPlan.arcHeightAboveHighest
      let totalMs = Int(round(plannedLegs.reduce(0.0) { $0 + $1.totalSeconds } * 1000))
      let hopBadge = plannedLegs.count > 1 ? "二连蛙跳抛物线" : "抛物线跳跃"
      facade.behavior.recordCausalTrace(
        category: .spatial,
        source: source,
        headline: "\(label)（\(hopBadge)）",
        humanSummary: "跨距 \(Int(round(totalDist)))pt · 弧高 \(Int(round(maxArc)))pt · 历时 \(totalMs)ms（恒定重力真抛物线）",
        steps: [
          CausalTraceStep(stage: "1. 起跳规划", headline: "(\(Int(fromPt.x)), \(Int(fromPt.y))) → (\(Int(toPt.x)), \(Int(toPt.y)))", detail: "适配器：\(locomotion.displayName) · 跳数 \(plannedLegs.count)"),
          CausalTraceStep(stage: "2. 抛物线物理", headline: "蓄力 \(Int(round(firstPlan.anticipationSeconds * 1000)))ms + 上升 \(Int(round(firstPlan.ascentSeconds * 1000)))ms / 下落 \(Int(round(firstPlan.descentSeconds * 1000)))ms", detail: "弧高档位：\(cfg.arcTier.label)（\(Int(round(maxArc)))pt）· 落地尘土：\(cfg.landingDustEnabled ? "开启" : "关闭")"),
        ],
        nowMs: nowMs
      )
      return firstPlan
    }

    facade.floatingStage.setPrimaryActorOrigin(targetOrigin, animated: true, onArrival: onArrival)
    facade.floatingStage.triggerPrimaryLandingBounce()
    facade.behavior.recordCausalTrace(
      category: .spatial,
      source: source,
      headline: "\(label)（柔和滑动）",
      humanSummary: "使用 \(facade.registry.activeLocomotionAdapter.displayName) 平滑到达 (\(Int(toPt.x)), \(Int(toPt.y)))",
      steps: [
        CausalTraceStep(stage: "位移执行", headline: facade.registry.activeLocomotionAdapter.displayName, detail: "目标：(\(Int(toPt.x)), \(Int(toPt.y)))"),
      ],
      nowMs: nowMs
    )
    return nil
  }
}
