import AppKit
@testable import JaxBufferApp
import PetCore
@preconcurrency import QuickLookUI
import SwiftUI
import XCTest

@MainActor
final class OptionBPanelAndSpatialIntegrationTests: XCTestCase {
  private let wide = NSRect(x: 0, y: 0, width: 1600, height: 900)
  private let pet = NSRect(x: 202, y: 170, width: 196, height: 196)

  private func panel() -> NaiwaQuickMenuPanel {
    _ = NSApplication.shared
    let panel = NaiwaQuickMenuPanel()
    let name = "option-b-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    panel.stateStore = NaiwaQuickMenuStateStore(defaults: defaults)
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    panel.visibleFramesProvider = { [wide] in [wide] }
    return panel
  }

  private func snapshot(_ flyout: NaiwaQuickFlyoutTarget? = nil) -> NaiwaQuickMenuSnapshot {
    NaiwaQuickMenuSnapshot(
      emotionLabel: "松弛", innerMonologue: "和你一起慢慢来", isPerchedOnWindow: false,
      initiativeLevel: .balanced, feedingEnabled: true, audioEnabled: true, isDark: false,
      initialFlyoutTarget: flyout
    )
  }

  private func actions() -> NaiwaQuickMenuActions {
    NaiwaQuickMenuActions(
      onSendQuickChat: { _ in }, onFeedSnack: { _ in }, onJumpNearMouse: {},
      onToggleWindowPerch: {}, onSelectCompanionMode: { _ in }, onOpenCompanionWindow: {},
      onHidePet: {}, onDismiss: {}
    )
  }

  private func event(_ type: NSEvent.EventType, in panel: NSPanel, at point: NSPoint) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
    ))
  }

  func testConcreteDesktopWindowLevelsAndLifecycle() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let hub = JaxBufferPanel(contentRect: wide, styleMask: [.borderless], backing: .buffered, defer: false)
    hub.reassertActiveSpaceBehavior()
    let actor = runtime.floatingStage.acquirePrimaryPanelForSingleWindowLeap()
    let thought = PetThoughtBubblePanel()
    let choice = PetChoiceBubbleController.shared
    let fx = ClayBufferFXController.shared
    defer { choice.dismiss(); fx.cancelAll(); quick.dismiss(forceTeardown: true) }
    choice.presentReminderCard(
      spec: .init(title: "喝水", message: "喝口温水吧", primaryLabel: "好", isStrict: false),
      anchorFrame: pet, theme: runtime.themeController, onSelect: { _ in }
    )
    fx.showExternalDropLandingFX(at: pet.origin, targetAppName: nil,
                                 needsAccessibilityForText: false, theme: runtime.themeController.activeTheme)
    let preview: NSPanel
    if NSScreen.screens.isEmpty {
      // The system Quick Look service requires a desktop. Exercise its actual
      // level setter on a native panel even on headless build machines.
      preview = NSPanel(contentRect: pet, styleMask: [.borderless], backing: .buffered, defer: false)
    } else {
      preview = try XCTUnwrap(QLPreviewPanel.shared())
    }
    AttachmentQuickLookController.configurePreviewLevel(preview)
    let surfaces: [NSPanel] = [hub, quick, actor, thought, try XCTUnwrap(choice.panel),
                               try XCTUnwrap(fx.landingFXPanels.last), preview]
    let levels = surfaces.map { $0.level.rawValue }
    XCTAssertEqual(levels.map { $0 - NSWindow.Level.floating.rawValue }, [0, 1, 2, 3, 4, 5, 6])
    XCTAssertEqual(NaiwaQuickSecondaryPanel().level, quick.level)
    let roles = WindowLayerRole.allCases
    XCTAssertEqual(roles.count, 8)
    XCTAssertEqual(levels, roles.dropLast().map { $0.level.rawValue })
    XCTAssertEqual(WindowLayerRole.tooltip.level.rawValue - NSWindow.Level.floating.rawValue, 10)
    XCTAssertTrue(zip(levels, levels.dropFirst()).allSatisfy(<))
    XCTAssertGreaterThan(WindowLayerRole.tooltip.level.rawValue, preview.level.rawValue)
    actor.level = WindowLayerRole.level(for: .parasiteDocked(hostLevel: hub.level))
    XCTAssertEqual(actor.level, hub.level)
    actor.level = WindowLayerRole.level(for: .parasiteLifted)
    XCTAssertEqual(actor.level, WindowLayerRole.petActor.level)
    actor.reassertActiveSpaceBehavior()
    XCTAssertEqual(actor.level, WindowLayerRole.petActor.level)

    if !NSScreen.screens.isEmpty {
      let tooltip = ClayHoverTooltipController.shared
      defer { tooltip.hideAll() }
      tooltip.show(token: UUID(), text: "轻触", anchorScreenRect: pet, theme: runtime.themeController.activeTheme)
      let top = try XCTUnwrap(NSApp.windows.first {
        $0.isVisible && $0.contentView.map { String(describing: type(of: $0)).contains("ClayTooltipBubble") } == true
      })
      XCTAssertEqual(top.level, WindowLayerRole.tooltip.level)
      XCTAssertGreaterThan(top.level.rawValue, preview.level.rawValue)
    }
  }

  private func prepareSilhouette(_ actor: ActorSlotPanel, runtime: AppRuntimeBootstrap) async {
    let scheduler = SilhouetteTestScheduler()
    actor.petView.silhouetteScheduler = scheduler
    actor.tickRenderer(dt: 1 / 60, blackboard: runtime.kernel.blackboard)
    for _ in 0..<12 {
      await scheduler.flush(actor.petView)
      if !actor.petView.currentInteractiveSilhouetteBoundingRect.isEmpty { return }
    }
    XCTFail("No committed silhouette for the displayed actor")
  }

  func testR2_17OverlappingPressAndHeaderDragNeverBecomeActorHits() async throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    let router = DesktopPointerRouting.shared
    let input = DesktopInputOwnershipController.shared
    defer {
      router.release(.cancel)
      quick.dismiss(forceTeardown: true)
      stage.setActive(false)
      runtime.stop()
    }
    stage.setActive(true)
    stage.setAcceptsExternalDropFeed(true)
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    await prepareSilhouette(actor, runtime: runtime)
    quick.present(snapshot: snapshot(.workspaceQuickPrefs), theme: runtime.themeController, anchorPetFrame: pet,
                  actions: actions(), animated: false)
    let secondary = try XCTUnwrap(quick.secondaryPanel)
    let header = NaiwaQuickMenuPanel.headerDragWindowRect
    let center = NSPoint(x: 150, y: 200)
    let probes: [(NSPanel, NSPoint, DesktopInputOwnership)] = [
      (quick, NSPoint(x: header.midX, y: header.maxY - 3), .panelHeaderDrag),
      (quick, NSPoint(x: header.maxX - 24, y: header.maxY - 22), .panelButtonPress),
      (quick, center, .panelButtonPress), (secondary, center, .panelButtonPress),
    ]
    for (surface, point, expected) in probes {
      surface.contentView?.layoutSubtreeIfNeeded()
      actor.setFrameOrigin(surface.frame.origin)
      let body = NSPoint(x: actor.frame.midX, y: actor.frame.midY - 18)
      XCTAssertTrue(surface.frame.contains(body))
      XCTAssertTrue(actor.syncMousePassThroughAndCursor(screenMouse: body, isLeftButtonPressed: false, isAnyButtonPressed: false))
      router.panelEvent(try event(.leftMouseDown, in: surface, at: point), in: surface)
      XCTAssertEqual(input.owner, expected)
      XCTAssertNil(input.beginDrag(.externalFileDrag))
      XCTAssertNil(input.beginDrag(.internalCardDrag))
      for at in [body, actor.frame.origin, NSPoint(x: actor.frame.maxX + 10, y: body.y)] {
        XCTAssertFalse(actor.syncMousePassThroughAndCursor(screenMouse: at, isLeftButtonPressed: true, isAnyButtonPressed: true))
        XCTAssertTrue(actor.ignoresMouseEvents)
      }
      router.panelEvent(try event(.leftMouseUp, in: surface, at: point), in: surface)
      XCTAssertFalse(input.isPressed)
    }
    var headerOwner: DesktopInputOwnership?
    quick.onHeaderDragForTesting = { _ in headerOwner = input.owner }
    quick.sendEvent(try event(.leftMouseDown, in: quick, at: NSPoint(x: header.midX, y: header.maxY - 3)))
    XCTAssertEqual(headerOwner, .panelHeaderDrag)
    XCTAssertFalse(input.isPressed, "The tracking loop consumed mouse-up")
    quick.onHeaderDragForTesting = nil
    router.press(.panelButtonPress, in: quick)
    router.reconcileButtonState(isLeftPressed: true)
    XCTAssertEqual(input.owner, .panelButtonPress)
    router.reconcileButtonState(isLeftPressed: false)
    XCTAssertFalse(input.isPressed)
    router.press(.petPickupDrag, in: actor, bodyHit: true)
    XCTAssertTrue(router.ownsPickup(actor))
    stage.setPrimaryPanelVisible(false)
    XCTAssertFalse(input.isPressed)
    XCTAssertTrue(actor.ignoresMouseEvents)
    stage.setPrimaryPanelVisible(true)
    for reason in [DesktopInputOwnershipController.ReleaseReason.escape, .cancel, .spaceChanged, .hide] {
      router.press(.panelButtonPress, in: quick)
      if case .hide = reason { quick.dismiss() } else { router.release(reason) }
      XCTAssertFalse(input.isPressed)
      XCTAssertEqual(input.owner, .none)
    }
  }

  func testDragSourceProximityBodyRecheckAndBusinessTail() async throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    stage.setActive(true)
    stage.setAcceptsExternalDropFeed(true)
    let input = DesktopInputOwnershipController.shared
    let delivery = DeliveryEngine.shared
    defer {
      DesktopPointerRouting.shared.release(.cancel)
      stage.setActive(false)
      runtime.stop()
    }
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    await prepareSilhouette(actor, runtime: runtime)
    let silhouette = actor.petView.currentInteractiveSilhouetteBoundingRect
    let near = actor.convertPoint(toScreen: NSPoint(x: silhouette.minX - 5, y: silhouette.midY))
    let body = NSPoint(x: actor.frame.midX, y: actor.frame.midY - 18)
    let outside = NSPoint(x: actor.frame.maxX + 1, y: actor.frame.midY)
    func captures(_ at: NSPoint) -> Bool {
      actor.syncMousePassThroughAndCursor(screenMouse: at, isLeftButtonPressed: true, isAnyButtonPressed: true)
      return !actor.ignoresMouseEvents
    }
    XCTAssertFalse(captures(near))
    let press = try XCTUnwrap(stage.syncPrimaryPointerPassThroughForTesting(
      screenPoint: near, isLeftButtonPressed: true, dragSource: nil
    ))
    XCTAssertTrue(press.ignoresMouseEvents)
    XCTAssertTrue(actor.frame.contains(near))
    let card = NativeBufferDragHandleNSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let source = NaiwaQuickSecondaryPanel()
    source.contentView = card
    DesktopPointerRouting.shared.panelEvent(try event(.leftMouseDown, in: source, at: NSPoint(x: 10, y: 10)), in: source)
    XCTAssertTrue(input.isPressed)
    XCTAssertEqual(input.owner, .none)
    let token = delivery.beginInternalDrag()
    XCTAssertTrue(delivery.isInternalDragSessionActive)
    XCTAssertFalse(captures(outside))
    XCTAssertTrue(captures(near))
    XCTAssertTrue(captures(body))
    delivery.releaseInternalDragInput(generation: token)
    XCTAssertTrue(delivery.isInternalDragActive)
    XCTAssertFalse(delivery.isInternalDragSessionActive)
    XCTAssertFalse(captures(near))
    XCTAssertFalse(captures(outside))
    await delivery.endInternalDrag(generation: token)
    XCTAssertFalse(delivery.isInternalDragActive)
    XCTAssertNotNil(input.beginDrag(.externalFileDrag))
    XCTAssertTrue(captures(near))
    XCTAssertFalse(captures(outside))
    XCTAssertFalse(actor.acceptExternalDrop(at: near))
    XCTAssertFalse(input.isPressed)
    XCTAssertNotNil(input.beginDrag(.externalFileDrag))
    XCTAssertTrue(actor.acceptExternalDrop(at: body))
    XCTAssertFalse(input.isPressed)
  }

  func testL2DropOnSiblingOrHubStaysInApp() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let delegate = AppDelegate()
    let hub = JaxBufferPanel(contentRect: NSRect(x: 40, y: 630, width: 520, height: 240),
                             styleMask: [.borderless], backing: .buffered, defer: false)
    defer { hub.orderOut(nil); quick.dismiss(forceTeardown: true); runtime.stop() }
    hub.orderFrontRegardless()
    quick.present(snapshot: snapshot(.workspaceQuickPrefs), theme: runtime.themeController, anchorPetFrame: pet,
                  actions: actions(), animated: false)
    let secondary = try XCTUnwrap(quick.secondaryPanel)
    XCTAssertEqual(quick.visiblePanelFrames, [quick.frame, secondary.frame])
    let frames = delegate.ownWindowFrames
    for window in [hub as NSPanel, quick, secondary] {
      XCTAssertTrue(frames.contains(window.frame))
      let point = NSPoint(x: window.frame.midX, y: window.frame.midY)
      XCTAssertEqual(DeliveryEngine.localDropTarget(
        at: point, operation: .copy, petBodyHit: false, internalReorder: false, ownWindowFrames: frames
      ), .internalPanel)
    }
    quick.dismiss()
    XCTAssertTrue(quick.visiblePanelFrames.isEmpty)
    XCTAssertFalse(delegate.ownWindowFrames.contains(secondary.frame))
    XCTAssertTrue(delegate.ownWindowFrames.contains(hub.frame))
  }

  func testR2_19ReopenAvoidsPetAndRestoresPinnedPageAcrossDisplayChanges() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { quick.dismiss(forceTeardown: true); runtime.stop() }
    let store = quick.stateStore
    store.saveOrigin(pet.origin)
    store.savePreferredSide(.left)
    store.saveFlyoutTarget(.workspaceQuickPrefs)
    let original = store.state
    let actions = actions()
    func open() {
      quick.present(snapshot: snapshot(), theme: runtime.themeController, anchorPetFrame: pet,
                    actions: actions, animated: false, preservePersistedState: true)
    }
    open()
    let sec = try XCTUnwrap(quick.secondaryPanel)
    let id = try XCTUnwrap(sec.activePageID)
    let initial = quick.frame
    XCTAssertNotEqual(quick.resolvedOrigin, original.preferredOrigin)
    XCTAssertEqual(quick.preferredSide, .left)
    XCTAssertEqual(quick.resolvedSide, sec.frame.midX < quick.frame.midX ? .left : .right)
    XCTAssertFalse(quick.frame.intersects(sec.frame))
    for frame in [quick.frame, sec.frame] {
      XCTAssertTrue(wide.contains(frame))
      XCTAssertFalse(pet.insetBy(dx: -12, dy: -12).intersects(frame))
    }
    quick.dismiss()
    open()
    XCTAssertEqual(quick.frame, initial)
    XCTAssertEqual(sec.activePageID, id)
    quick.visibleFramesProvider = { [NSRect(x: 0, y: 0, width: 860, height: 600)] }
    quick.reflowForScreenChange()
    XCTAssertTrue(quick.isVisible)
    XCTAssertFalse(quick.isSecondaryPanelVisible)
    XCTAssertNil(quick.resolvedFlyoutTarget)
    XCTAssertEqual(quick.preferredPinnedFlyoutTarget, .workspaceQuickPrefs)
    XCTAssertEqual(store.state, original)
    quick.dismiss()
    open()
    XCTAssertFalse(quick.isSecondaryPanelVisible)
    quick.visibleFramesProvider = { [wide] in [wide] }
    quick.reflowForScreenChange()
    XCTAssertTrue(quick.isSecondaryPanelVisible)
    XCTAssertTrue(quick.flyoutCoordinator.isPinnedByInteraction)
    XCTAssertEqual(sec.activePageID, id)
    XCTAssertEqual(quick.resolvedFlyoutTarget, .workspaceQuickPrefs)
    XCTAssertEqual(store.state, original)
    quick.visibleFramesProvider = { [NSRect(x: 0, y: 0, width: 320, height: 460)] }
    quick.reflowForScreenChange()
    XCTAssertFalse(quick.isVisible)
    XCTAssertEqual(store.state, original)
  }

  func testPrewarmAndHoverDoNotWritePreferencesOrStealFocus() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { quick.dismiss(forceTeardown: true); runtime.stop() }
    let actions = actions()
    let prior = quick.stateStore.state
    let priorKey = NSApp.keyWindow
    let cold = CACurrentMediaTime()
    quick.prewarm(snapshot: snapshot(), theme: runtime.themeController, actions: actions)
    let prewarmMs = (CACurrentMediaTime() - cold) * 1000
    let host = try XCTUnwrap(quick.hostingViewObjectIdForTesting)
    XCTAssertFalse(quick.isVisible)
    XCTAssertTrue(NSApp.keyWindow === priorKey)
    XCTAssertEqual(quick.stateStore.state, prior)
    let warm = CACurrentMediaTime()
    quick.present(snapshot: snapshot(), theme: runtime.themeController, anchorPetFrame: pet,
                  actions: actions, animated: false, preservePersistedState: true)
    quick.contentView?.layoutSubtreeIfNeeded()
    print("L1 prewarm ms", prewarmMs, "first present and layout ms", (CACurrentMediaTime() - warm) * 1000)
    XCTAssertEqual(quick.hostingViewObjectIdForTesting, host)
    quick.flyoutCoordinator.openImmediately(.pluginManager, pinned: false)
    XCTAssertTrue(quick.isSecondaryPanelVisible)
    XCTAssertEqual(quick.stateStore.state, prior)
    quick.flyoutCoordinator.markInteracted()
    XCTAssertEqual(quick.stateStore.state.preferredPinnedFlyoutTarget, .pluginManager)
    quick.flyoutCoordinator.close()
    XCTAssertNil(quick.stateStore.state.preferredPinnedFlyoutTarget)
  }

  func testPickupCancellationClearsPhysicalStateAndRejectsOldMouseUp() async throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    let controller = runtime.autonomyController
    let router = DesktopPointerRouting.shared
    defer { router.release(.cancel); stage.setActive(false); runtime.stop() }
    runtime.kernel.start()
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
    stage.setActive(true)
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    let view = actor.petView
    stage.onActorPickupStart = { _, point in controller.handlePickupStart(at: point) }
    stage.onActorLiftMoved = { _, point in controller.handleLiftMoved(at: point) }
    var drops = 0, shakeEnds = 0
    stage.onActorPickupDrop = { _, _ in drops += 1 }
    controller.onDesktopLiftShakeSessionEnded = { shakeEnds += 1 }
    let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY - 18)
    var oldUp: NSEvent?
    for reason in [DesktopInputOwnershipController.ReleaseReason.escape, .spaceChanged, .hide, .cancel] {
      stage.setPrimaryPanelVisible(true)
      await prepareSilhouette(actor, runtime: runtime)
      router.press(.petPickupDrag, in: actor, bodyHit: true)
      view.mouseDown(with: try event(.leftMouseDown, in: actor, at: center))
      let generation = view.pickupGeneration
      view.mouseDragged(with: try event(.leftMouseDragged, in: actor, at: NSPoint(x: center.x + 16, y: center.y)))
      XCTAssertTrue(view.isActivelyDragging)
      XCTAssertTrue(controller.isLiftedNow)
      XCTAssertTrue(controller.stateMachine.phase.isMidairLocked)
      XCTAssertNotNil(controller.activeLiftToken)
      if let oldUp {
        actor.sendEvent(oldUp)
        XCTAssertTrue(router.ownsPickup(actor))
        XCTAssertTrue(view.isActivelyDragging)
      }
      controller.markPendingLiftShakeDizzyFromPlugin()
      let pending = runtime.autonomyController.windowGeometrySensor.dragGeneration
      let up = try event(.leftMouseUp, in: actor, at: center)
      switch reason {
      case .hide: stage.setPrimaryPanelVisible(false)
      case .cancel: actor.cancelOperation(nil)
      default: router.release(reason)
      }
      XCTAssertGreaterThan(view.pickupGeneration, generation)
      XCTAssertFalse(router.ownsPickup(actor))
      XCTAssertFalse(view.isPointerPressActive)
      XCTAssertFalse(controller.isLiftedNow)
      XCTAssertFalse(controller.isFallingFromPickup)
      XCTAssertFalse(controller.stateMachine.phase.isMidairLocked)
      XCTAssertFalse(controller.interaction.pendingLiftShakeDizzy)
      XCTAssertNil(controller.activeLiftToken)
      XCTAssertGreaterThan(controller.windowGeometrySensor.dragGeneration, pending)
      XCTAssertEqual(runtime.kernel.blackboard.value(for: BlackboardKey.isLifted(actorId: ActorRef.primaryPet.id)), .bool(false))
      view.mouseUp(with: up)
      XCTAssertEqual(drops, 0)
      oldUp = up
    }
    XCTAssertEqual(shakeEnds, 4)
  }

  func testBlockedWindowSeatDoesNotCommitHostOrPoseAndPartialSeatStaysOnLedge() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    let controller = runtime.autonomyController
    defer { stage.setActive(false); runtime.stop() }
    runtime.kernel.start()
    stage.skipsGravityFallAnimationForTesting = true
    stage.setActive(true)
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    let seat = WindowGeometrySnapshot(
      windowNumber: 28, ownerPID: 18, ownerName: "Editor", bundleId: "test.editor",
      frame: CoreRect(x: 250, y: 80, width: 800, height: 320),
      screenVisibleFrame: CoreRect(x: 0, y: 0, width: 1600, height: 900))
    let start = actor.frame
    let intent = controller.currentPrimaryIntent
    let obstruction = NSRect(x: 240, y: 340, width: 840, height: 300)
    controller.hostObstacleRects = { [obstruction] }
    controller.locomotion.commitSit(at: seat, panelFrame: start, source: "test", nowMs: CoreClock.nowMs())
    XCTAssertEqual(actor.frame, start)
    XCTAssertEqual(controller.currentPrimaryIntent, intent)
    XCTAssertNil(controller.activeWindowHost)
    XCTAssertFalse(controller.locomotion.wasPerchedOnWindow)
    XCTAssertNil(stage.patrolBoundsOverride)
    XCTAssertFalse(stage.isPerformingParabolicJump)
    XCTAssertFalse(controller.locomotion.commitAutonomousSit(seat, source: "test", clampedHold: 16,
                                                             nowMs: CoreClock.nowMs()).0)
    let part = NSRect(x: 680, y: 340, width: 400, height: 300)
    controller.hostObstacleRects = { [part] }
    controller.locomotion.commitSit(at: seat, panelFrame: start, source: "test", nowMs: CoreClock.nowMs())
    XCTAssertEqual(controller.activeWindowHost?.windowNumber, seat.windowNumber)
    XCTAssertTrue(controller.locomotion.wasPerchedOnWindow)
    XCTAssertEqual(controller.currentPrimaryIntent, "sit.ledge")
    XCTAssertEqual(actor.frame.minY, round(400 - stage.primarySeatLocalY - 1.5))
    XCTAssertGreaterThanOrEqual(actor.frame.minX, 264)
    XCTAssertLessThanOrEqual(actor.frame.maxX, part.minX - 12)
  }

  func testPatrolJumpAndRescueUseCurrentHostObstacles() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    let controller = runtime.autonomyController
    defer { stage.setActive(false); runtime.stop() }
    stage.setActive(true)
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    actor.setFrameOrigin(NSPoint(x: 50, y: 200))
    let obstacle = NSRect(x: 400, y: 0, width: 400, height: 600)
    let hub = NSRect(x: 1200, y: 0, width: 400, height: 600)
    controller.hostObstacleRects = { [obstacle, hub] }
    let far = NSPoint(x: 900, y: 200)
    XCTAssertFalse(stage.canRoam(from: actor.frame, to: far))
    XCTAssertTrue(stage.canRoam(from: actor.frame, to: NSPoint(x: 80, y: 200)))
    XCTAssertEqual(stage.clearLanding(at: far, for: actor.frame, within: wide), far)
    let safe = try XCTUnwrap(stage.clearLanding(at: obstacle.origin, for: actor.frame, within: wide))
    XCTAssertFalse(NSRect(origin: safe, size: actor.frame.size).intersects(obstacle.insetBy(dx: -12, dy: -12)))
    let start = actor.frame
    stage.patrolBoundsOverride = (minX: 0, maxX: 1300)
    XCTAssertEqual(actor.petView.advancePatrol?(850), 0)
    XCTAssertEqual(actor.frame, start)
    stage.setPrimaryPerchedOnWindowEdge(true)
    stage.patrolBoundsOverride = (minX: 30, maxX: 360)
    stage.setPrimaryActorOrigin(NSPoint(x: 340, y: 200), animated: false)
    XCTAssertEqual(actor.frame.minY, 200)
    XCTAssertGreaterThan(actor.frame.minX, start.minX)
    XCTAssertLessThanOrEqual(actor.frame.maxX, obstacle.minX - 12)
    stage.setPrimaryPerchedOnWindowEdge(false)
    actor.setFrameOrigin(start.origin)
    let jump = try XCTUnwrap(controller.jumpToScreenPoint(NSPoint(x: obstacle.midX, y: obstacle.midY)))
    let landing = NSRect(origin: NSPoint(x: jump.to.x, y: jump.to.y), size: actor.frame.size)
    XCTAssertTrue(stage.isPerformingParabolicJump)
    XCTAssertFalse(landing.intersects(obstacle.insetBy(dx: -12, dy: -12)))
    XCTAssertFalse(landing.intersects(hub.insetBy(dx: -12, dy: -12)))
    actor.setFrameOrigin(hub.origin)
    XCTAssertTrue(controller.relocatePetToClearSpot(in: [wide]))
    XCTAssertFalse(stage.isPerformingParabolicJump)
    XCTAssertTrue(wide.contains(actor.frame))
    XCTAssertFalse(hub.insetBy(dx: -12, dy: -12).intersects(actor.frame))
    XCTAssertFalse(obstacle.insetBy(dx: -12, dy: -12).intersects(actor.frame))
    XCTAssertNil(stage.patrolBoundsOverride)
    let last = actor.frame
    controller.hostObstacleRects = { [wide] in [wide] }
    XCTAssertFalse(controller.relocatePetToClearSpot(in: [wide]))
    XCTAssertEqual(last, actor.frame)
  }

  func testThoughtConfigurationRebuildsAtMostOnceAndSkipsEqualValues() {
    let view = PetThoughtBubbleView(frame: pet)
    let style = PetBubbleStyle.thought(mood: .curious)
    view.configure(text: "想一想", style: style, theme: .fallbackMidnight, duration: 3, tailOnLeft: true)
    XCTAssertEqual(view.layoutRebuildCountForTesting, 1)
    let size = view.preferredCanvasSize
    view.configure(text: "想一想", style: style, theme: .fallbackMidnight, duration: 6, tailOnLeft: false)
    view.morphInPlace(text: "想一想", style: style, theme: .fallbackMidnight, extendDuration: 2)
    XCTAssertEqual(view.layoutRebuildCountForTesting, 1)
    XCTAssertEqual(view.preferredCanvasSize, size)
    XCTAssertFalse(view.tailOnLeft)
    view.morphInPlace(text: "慢慢想，慢慢来", style: .speech, theme: .fallbackMidnight, extendDuration: 2)
    XCTAssertEqual(view.layoutRebuildCountForTesting, 2)
    view.text = "换句话说"
    view.theme = .fallbackMidnight
    XCTAssertEqual(view.layoutRebuildCountForTesting, 3)
  }

  func testPerformanceDriftUsesDistinctBackendPositionsAndCommittedFrames() throws {
    let mailbox = AudioClockMailbox()
    let id = UUID()
    var drift = AppDelegate.PerformanceDrift(fps: 60)
    XCTAssertNil(drift.percentile95())
    for sample in 1...50 {
      let time = Double(sample) / 50
      mailbox.publish(AudioClockSnapshot(
        sampleSequence: UInt64(sample), performanceID: id, backendGeneration: 1, isActuallyPlaying: true,
        sampledAudioTime: time, sampledHostTime: 10 + time, anchorHostTime: 10
      ))
      for delay in [0.001, 0.011] {
        let position = mailbox.read(at: 10 + time + delay, samplesOnly: true)
        XCTAssertTrue(drift.record(audioTime: position, committedFrame: sample * 60 / 50))
      }
    }
    XCTAssertEqual(drift.errors.count, 50)
    XCTAssertEqual(try XCTUnwrap(drift.percentile95()), 0.8 / 60, accuracy: 0.000_001)
    XCTAssertFalse(drift.record(audioTime: 1, committedFrame: 59))
    XCTAssertFalse(drift.record(audioTime: 0.98, committedFrame: 60))
    XCTAssertEqual(drift.lastFrame, 60)
  }

  func testR2_16DesktopQueryOffMainRejectsStaleGenerationAndFailure() async throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { quick.dismiss(forceTeardown: true); runtime.stop() }
    let point = NSPoint(x: wide.maxX - 5, y: wide.maxY - 5)
    let bounds = wide
    let before = PetPerfLogger.shared.snapshotMainThreadCalls().mainWindowIPCCalls
    var responses = 0
    func bind(_ reader: @escaping WindowListIPC.Reader) {
      let ipc = WindowListIPC(screens: { [.init(frame: bounds, visibleFrame: bounds)] }, reader: reader)
      quick.queryVisibleWindows = { generation, current, completion in
        ipc.queryPanel(presentationGeneration: generation, currentPresentationGeneration: {
          responses += 1
          return current()
        }, completion: completion)
      }
    }
    func wait(for count: Int) async throws {
      let deadline = ContinuousClock.now + .seconds(3)
      while responses < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertEqual(responses, count)
    }
    func open() {
      quick.present(snapshot: snapshot(), theme: runtime.themeController, anchorPetFrame: pet,
                    actions: actions(), animated: false)
    }
    open()
    bind { XCTAssertFalse(Thread.isMainThread); return [] }
    quick.handleExternalDoubleClick(at: point)
    let generation = quick.presentationGeneration
    quick.dismiss()
    open()
    XCTAssertGreaterThan(quick.presentationGeneration, generation)
    try await wait(for: 1)
    XCTAssertTrue(quick.isVisible)
    bind { XCTAssertFalse(Thread.isMainThread); return nil }
    quick.handleExternalDoubleClick(at: point)
    try await wait(for: 2)
    XCTAssertTrue(quick.isVisible)
    bind { XCTAssertFalse(Thread.isMainThread); return [] }
    quick.ownWindowFramesProvider = { [bounds] }
    quick.handleExternalDoubleClick(at: point)
    try await wait(for: 3)
    XCTAssertTrue(quick.isVisible)
    quick.ownWindowFramesProvider = { [] }
    quick.handleExternalDoubleClick(at: point)
    try await wait(for: 4)
    XCTAssertFalse(quick.isVisible)
    XCTAssertEqual(PetPerfLogger.shared.snapshotMainThreadCalls().mainWindowIPCCalls, before)
  }

  func testLightAndDarkQuickCardsAndLiveSlotsRenderAtTheLockedSize() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { quick.dismiss(forceTeardown: true); runtime.stop() }
    let theme = runtime.themeController
    var actions = actions()
    actions.workspacePrefsProvider = { .init(selectedThemeId: theme.activeTheme.themeId) }
    let output = ProcessInfo.processInfo.environment["JAX_BUFFER_TEST_SNAPSHOTS"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    for id in ["morning_cream", "midnight_frog"] {
      theme.selectTheme(id: id)
      var snap = snapshot(.workspaceQuickPrefs)
      snap.isDark = theme.isDark
      quick.present(snapshot: snap, theme: theme, anchorPetFrame: pet, actions: actions, animated: false)
      let secondary = try XCTUnwrap(quick.secondaryPanel)
      quick.flushSecondaryLayoutForTesting()
      XCTAssertEqual(secondary.frame.size, NaiwaQuickFlyoutGeometry.fixedPanelSize)
      XCTAssertEqual(secondary.contentView?.bounds.size, secondary.frame.size)
      XCTAssertEqual(quick.frame.size, NaiwaQuickMenuPanel.fixedPanelSize)
      XCTAssertTrue(quick.isSecondaryPanelVisible)
      let composite = HStack(spacing: NaiwaQuickFlyoutGeometry.visualGap) {
        NaiwaQuickMenuRootView(snapshot: snap, theme: theme, actions: actions)
        NaiwaQuickSecondaryRootView(coordinator: quick.flyoutCoordinator, theme: theme, actions: actions)
      }
      let image = try XCTUnwrap(ImageRenderer(content: composite).cgImage)
      XCTAssertEqual(image.width, Int(quick.frame.width + secondary.frame.width + NaiwaQuickFlyoutGeometry.visualGap))
      XCTAssertEqual(image.height, Int(quick.frame.height))
      if let output {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: output.appendingPathComponent("\(id).png"))
        XCTAssertTrue(quick.captureContentSnapshotPNG(to: output.appendingPathComponent("\(id)-live.png")))
      }
      quick.dismiss()
    }
  }

  func testHiddenPluginPageIsEvictedOnRegistryUnloadAndRebuiltWithNewActivation() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { quick.dismiss(forceTeardown: true); runtime.stop() }
    let id = CapabilityModuleId.bufferCharge
    let registry = runtime.capabilityRegistry
    let target = NaiwaQuickFlyoutTarget.pluginModule(id)
    registry.setModuleEnabled(id, enabled: true)
    let old = try XCTUnwrap(runtime.bufferModule.activationID)
    var builds = 0
    var actions = actions()
    actions.pluginFlyoutViewProvider = { moduleId, dismiss, interact in
      builds += 1
      return registry.makeQuickFlyoutView(forModule: moduleId, onDismissAll: dismiss, onInteract: interact)
    }
    func open() {
      quick.present(snapshot: snapshot(target), theme: runtime.themeController, anchorPetFrame: pet,
                    actions: actions, animated: false)
      quick.flushSecondaryLayoutForTesting()
    }
    open()
    let secondary = try XCTUnwrap(quick.secondaryPanel)
    XCTAssertEqual(secondary.mountedPageCount, 1)
    quick.dismiss()
    open()
    XCTAssertEqual(builds, 1)
    quick.dismiss()
    registry.setModuleEnabled(id, enabled: false)
    XCTAssertFalse(quick.flyoutCoordinator.mountedTargets.contains(target))
    XCTAssertEqual(secondary.mountedPageCount, 0)
    registry.setModuleEnabled(id, enabled: true)
    XCTAssertNotEqual(old, runtime.bufferModule.activationID)
    open()
    XCTAssertEqual(builds, 2)
    XCTAssertEqual(secondary.mountedPageCount, 1)
    registry.deactivateAll()
    XCTAssertEqual(secondary.mountedPageCount, 0)
    XCTAssertNil(quick.flyoutCoordinator.activeTarget)
  }

  func testSixIndependentPagesStayMountedAndSwitchWithinBudget() throws {
    let quick = panel()
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { quick.dismiss(forceTeardown: true); runtime.stop() }
    let ids = [CapabilityModuleId.bufferCharge, CapabilityModuleId.wellnessReminder,
               CapabilityModuleId.miniGame, CapabilityModuleId.aiChat]
    let targets = ids.map(NaiwaQuickFlyoutTarget.pluginModule) + [.pluginManager, .workspaceQuickPrefs]
    for id in ids { runtime.capabilityRegistry.setModuleEnabled(id, enabled: true) }
    var builds = 0
    var actions = actions()
    actions.pluginFlyoutViewProvider = { id, dismiss, interact in
      builds += 1
      return runtime.capabilityRegistry.makeQuickFlyoutView(forModule: id, onDismissAll: dismiss, onInteract: interact)
    }
    quick.present(snapshot: snapshot(.pluginManager), theme: runtime.themeController, anchorPetFrame: pet,
                  actions: actions, animated: false)
    let secondary = try XCTUnwrap(quick.secondaryPanel)
    var pages: [NaiwaQuickFlyoutTarget: ObjectIdentifier] = [:]
    for target in targets {
      quick.openFlyoutForTesting(target)
      quick.flushSecondaryLayoutForTesting()
      pages[target] = try XCTUnwrap(secondary.activePageID)
    }
    XCTAssertEqual(Set(pages.values).count, 6)
    XCTAssertEqual(secondary.mountedPageCount, 6)
    let host = try XCTUnwrap(secondary.contentView)
    var elapsed: [Double] = []
    for _ in 0..<8 {
      for target in targets {
        let start = CACurrentMediaTime()
        quick.openFlyoutForTesting(target)
        quick.flushSecondaryLayoutForTesting()
        elapsed.append((CACurrentMediaTime() - start) * 1000)
        XCTAssertEqual(secondary.activePageID, pages[target])
        XCTAssertEqual(host.subviews.filter { !$0.isHidden }.count, 2, "Only the clay shell and the active page are visible")
      }
    }
    let average = elapsed.reduce(0, +) / Double(elapsed.count)
    print("L2 hot switches", elapsed.count, "mean ms", average, "p95 ms", elapsed.sorted()[elapsed.count * 95 / 100])
    XCTAssertLessThan(average, 6)
    XCTAssertEqual(builds, 4)
    quick.flyoutCoordinator.evictMountedTarget(targets[0])
    XCTAssertEqual(secondary.mountedPageCount, 5)
    quick.dismiss(forceTeardown: true)
    XCTAssertTrue(quick.flyoutCoordinator.mountedTargets.isEmpty)
    XCTAssertEqual(secondary.mountedPageCount, 0)
    quick.present(snapshot: snapshot(targets[1]), theme: runtime.themeController, anchorPetFrame: pet,
                  actions: actions, animated: false)
    quick.flushSecondaryLayoutForTesting()
    XCTAssertEqual(builds, 5)
  }
}
