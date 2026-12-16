import AppKit
import BufferDomain
@testable import JaxBufferApp
import os
import PetCore
import XCTest

/// Block the first worker, never the main actor. Other readers can complete in any order.
private final class FirstQueryGate: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)
  private let gate = DispatchSemaphore(value: 0)
  var calls: Int { count.withLock { $0 } }
  func release() { gate.signal() }
  func enter() {
    let index = count.withLock { count in count += 1; return count }
    if index == 1, gate.wait(timeout: .now() + 5) != .success {
      XCTFail("A later interaction could not finish while the first query was blocked")
    }
  }
}

@MainActor
final class WindowIPCAndDropClassificationTests: XCTestCase {
  private static var screens: [ScreenGeomSnapshot] {
    let display = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    return [ScreenGeomSnapshot(frame: display, visibleFrame: display)]
  }

  private nonisolated static func window(
    _ id: Int = 11, pid: pid_t = 521, x: CGFloat = 100, y: CGFloat = 300
  ) -> [String: Any] {
    [
      kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
      kCGWindowOwnerName as String: "Editor", kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0,
      kCGWindowBounds as String: CGRect(x: x, y: y, width: 400, height: 300).dictionaryRepresentation,
    ]
  }

  private func logger() -> PetPerfLogger {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let logger = PetPerfLogger(logURL: url)
    addTeardownBlock {
      logger.flushSynchronouslyForTesting()
      try? FileManager.default.removeItem(at: url)
    }
    return logger
  }

  private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition() {
      guard ContinuousClock.now < deadline else {
        XCTFail("Timed out waiting for query", file: file, line: line)
        return
      }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  func testOnlyCommittedBodyAcceptsExternalAndInternalDropsAndFirstPressPassesThrough() async throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    defer { DesktopPointerRouting.shared.release(.cancel); stage.setActive(false); runtime.stop() }
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
    stage.setActive(true)
    stage.setAcceptsExternalDropFeed(true)
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    let view = actor.petView
    let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY - 18)
    let mouse = NSEvent.mouseLocation
    actor.setFrameOrigin(NSPoint(x: mouse.x - center.x, y: mouse.y - center.y))
    view.showsLeftQuickAdd = true
    let scheduler = SilhouetteTestScheduler()
    view.silhouetteScheduler = scheduler
    actor.tickRenderer(dt: 1 / 60, blackboard: runtime.kernel.blackboard)
    view.geometry.clearAssetCache()
    let screenCenter = actor.convertPoint(toScreen: center)
    actor.ignoresMouseEvents = false
    view.refreshSilhouetteTrackingAndCursorRectsIfNeeded()
    XCTAssertTrue(actor.ignoresMouseEvents, "Changing the image must retire a stationary pointer's previous capture")
    actor.ignoresMouseEvents = false
    XCTAssertNil(view.bodyZone(at: center))
    XCTAssertFalse(actor.syncMousePassThroughAndCursor(screenMouse: screenCenter,
      isLeftButtonPressed: false, isAnyButtonPressed: false))
    XCTAssertTrue(actor.ignoresMouseEvents)
    XCTAssertFalse(actor.acceptExternalDrop(at: screenCenter))
    XCTAssertTrue(view.dropOperation(at: center, isInternal: false, hasExternalContent: true).isEmpty)
    for _ in 0..<12 {
      await scheduler.flush(view)
      if view.geometry.isBodyDropTarget(at: center) { break }
    }
    let button = NSPoint(x: view.leftQuickAddRect.midX, y: view.leftQuickAddRect.midY)
    XCTAssertEqual(view.hitTest(localPoint: CorePoint(x: button.x, y: button.y), for: ActorRef.primaryPet.id),
                   "control.leftQuickAdd")
    XCTAssertFalse(actor.acceptExternalDrop(at: actor.convertPoint(toScreen: button)))
    XCTAssertTrue(view.dropOperation(at: button, isInternal: false, hasExternalContent: true).isEmpty)
    XCTAssertTrue(actor.acceptExternalDrop(at: screenCenter))
    XCTAssertEqual(view.dropOperation(at: center, isInternal: false, hasExternalContent: true), .copy)
    let engine = DeliveryEngine.shared
    let token = engine.beginInternalDrag()
    XCTAssertEqual(view.dropOperation(at: center, isInternal: true, hasExternalContent: false), .move)
    XCTAssertTrue(view.dropOperation(at: button, isInternal: true, hasExternalContent: false).isEmpty)
    view.geometry.clearAssetCache()
    XCTAssertTrue(view.dropOperation(at: center, isInternal: true, hasExternalContent: false).isEmpty)
    await engine.endInternalDrag(generation: token)
  }

  func testWindowLayerRoleOrderingAndSpecialLifetimes() {
    let roles: [WindowLayerRole] = [
      .mainHub, .quickPanel, .petActor, .thoughtBubble, .choiceBubble, .flightFX, .quickLook, .tooltip,
    ]
    XCTAssertEqual(roles, WindowLayerRole.allCases)
    XCTAssertEqual(roles.map { $0.level.rawValue - NSWindow.Level.floating.rawValue }, [0, 1, 2, 3, 4, 5, 6, 10])
    XCTAssertTrue(WindowLayerRole.isStrictlyOrdered())
    XCTAssertFalse(WindowLayerRole.isStrictlyOrdered([.petActor, .petActor]))
    XCTAssertFalse(WindowLayerRole.isStrictlyOrdered([.petActor, .quickPanel]))
    let resolve = WindowLayerRole.level(for:)
    XCTAssertEqual(resolve(.parasiteDocked(hostLevel: .normal)), .normal)
    XCTAssertEqual(resolve(.parasiteDocked(hostLevel: .modalPanel)), .modalPanel)
    XCTAssertEqual(resolve(.parasiteLifted), WindowLayerRole.petActor.level)
    XCTAssertEqual(resolve(.crossWindowLeapFX).rawValue, NSWindow.Level.popUpMenu.rawValue + 1)
    XCTAssertEqual(resolve(.crossWindowLeapActor).rawValue, NSWindow.Level.popUpMenu.rawValue + 2)
  }

  func testR2_15InteractiveQueriesDoNotWaitForPassivePoll() async throws {
    let gate = FirstQueryGate()
    defer { gate.release() }
    let perf = logger()
    let ipc = WindowListIPC(logger: perf, screens: { Self.screens }) {
      XCTAssertFalse(Thread.isMainThread)
      gate.enter()
      return [Self.window()]
    }
    let sensor = MacOSWindowGeometrySensor(ipc: ipc)
    sensor.noteObservedFrontmostApp(pid: 521, bundleId: "app.editor", appName: "Editor")
    var world = WorldState()
    sensor.sample(into: &world, nowMs: 1_000)
    try await waitUntil { gate.calls == 1 }
    var finished: Set<String> = []
    sensor.queryWindowLedgeBelowAsync(panelFrame: CGRect(x: 180, y: 800, width: 80, height: 80), footLocalY: 0) {
      XCTAssertEqual($0?.windowNumber, 11)
      finished.insert("drag")
    }
    sensor.queryTrackedWindowStatusAsync(windowNumber: 11, petMidX: 220) {
      guard case .visible = $0 else { return XCTFail("Missing ledge") }
      finished.insert("top")
    }
    sensor.queryTrackedSidePeekStatusAsync(windowNumber: 11, edge: .left, targetCenterY: 500) {
      guard case .visible = $0 else { return XCTFail("Missing side") }
      finished.insert("side")
    }
    ipc.queryPanel(presentationGeneration: 1, currentPresentationGeneration: { 1 }) {
      XCTAssertEqual($0.records?.first?.frame, CGRect(x: 100, y: 400, width: 400, height: 300))
      finished.insert("panel")
    }
    let engine = DeliveryEngine(ipc: ipc)
    let drop = await engine.classifyDropTargetAsync(
      at: CGPoint(x: -10000, y: -10000), operation: .copy,
      petBodyHit: false, internalReorder: false, ownWindowFrames: []
    )
    XCTAssertEqual(drop, .desktop)
    try await waitUntil { finished.count == 4 }
    XCTAssertNil(sensor.lastWindowSnapshot)
    gate.release()
    try await waitUntil { perf.snapshotStats().asyncStageCount == 6 }
    XCTAssertEqual(sensor.lastWindowSnapshot?.windowNumber, 11)
    XCTAssertEqual(perf.snapshotStats().backgroundWindowListIPCs, 6)
    XCTAssertEqual(perf.snapshotMainThreadCalls().mainWindowIPCCalls, 0)
    perf.flushSynchronouslyForTesting()
    let log = try String(contentsOf: perf.logURL, encoding: .utf8)
    XCTAssertFalse(log.contains("ASYNC.INVALID"))
    let stages = log.split(separator: "\n").filter { $0.contains("ASYNC.STAGES") }
    XCTAssertEqual(stages.count, 6)
    for stamp in ["requestCreated=", "queueEnqueued=", "executionStarted=", "completed=", "mainReceived=", "applied="] {
      XCTAssertTrue(stages.allSatisfy { $0.contains(stamp) })
    }
  }

  func testR2_15NewerPreviewWinsAndMouseUpUsesItsOwnFinalPoint() async throws {
    let gate = FirstQueryGate()
    defer { gate.release() }
    let perf = logger()
    let ipc = WindowListIPC(logger: perf, screens: { Self.screens }) {
      gate.enter()
      return [Self.window(), Self.window(22, x: 650)]
    }
    let sensor = MacOSWindowGeometrySensor(ipc: ipc)
    let generation = sensor.beginDrag()
    let first = CGRect(x: 180, y: 800, width: 80, height: 80)
    let second = CGRect(x: 700, y: 800, width: 80, height: 80)
    var applied: [Int] = []
    sensor.queryWindowLedgeBelowAsync(dragGeneration: generation, panelFrame: first, footLocalY: 0, nowMs: 100) { _, _ in
      XCTFail("Late preview was applied")
    }
    try await waitUntil { gate.calls == 1 }
    sensor.queryWindowLedgeBelowAsync(dragGeneration: generation, panelFrame: second, footLocalY: 0, nowMs: 200) {
      applied.append($0?.windowNumber ?? -1)
      XCTAssertNotEqual($1, .failed)
    }
    try await waitUntil { applied == [22] }
    XCTAssertEqual(sensor.querySequence, 2)
    gate.release()
    try await waitUntil { perf.snapshotStats().asyncStageCount == 2 }
    sensor.queryWindowLedgeBelowAsync(
      dragGeneration: generation, isFinal: true, panelFrame: first, footLocalY: 0, nowMs: 201
    ) { ledge, _ in applied.append(ledge?.windowNumber ?? -1) }
    try await waitUntil { applied.count == 2 }
    XCTAssertEqual(applied, [22, 11])
    XCTAssertNotEqual(generation, sensor.dragGeneration)
    sensor.queryWindowLedgeBelowAsync(dragGeneration: generation, panelFrame: second, footLocalY: 0) { _, _ in
      XCTFail("Released generation reopened")
    }
    XCTAssertEqual(gate.calls, 3)
    perf.flushSynchronouslyForTesting()
    let log = try String(contentsOf: perf.logURL, encoding: .utf8)
    XCTAssertTrue(log.split(separator: "\n").contains { $0.contains("queryWindowLedgeBelow.drag") && $0.contains("discarded=1") })
  }

  func testR2_15ReleaseBypassesBlockedPreviewAndCancelInvalidatesGeneration() async throws {
    let gate = FirstQueryGate()
    defer { gate.release() }
    let perf = logger()
    let sensor = MacOSWindowGeometrySensor(ipc: WindowListIPC(logger: perf, screens: { Self.screens }) {
      gate.enter()
      return [Self.window()]
    })
    let point = CGRect(x: 180, y: 800, width: 80, height: 80)
    let generation = sensor.beginDrag()
    sensor.queryWindowLedgeBelowAsync(dragGeneration: generation, panelFrame: point, footLocalY: 0) { _, _ in
      XCTFail("Preview raced mouse up")
    }
    try await waitUntil { gate.calls == 1 }
    var released = false
    sensor.queryWindowLedgeBelowAsync(
      dragGeneration: generation, isFinal: true, panelFrame: point.offsetBy(dx: 600, dy: 0), footLocalY: 0
    ) { ledge, result in
      XCTAssertNil(ledge)
      XCTAssertNotEqual(result, .failed)
      released = true
    }
    try await waitUntil { released }
    let next = sensor.beginDrag()
    sensor.cancelDrag(generation: generation)
    XCTAssertEqual(sensor.dragGeneration, next)
    sensor.cancelDrag(generation: next)
    XCTAssertNotEqual(sensor.dragGeneration, next)
    gate.release()
    try await waitUntil { perf.snapshotStats().asyncStageCount == 2 }
  }

  func testR2_16DiscardClosedPanelAndOldScreenCoordinatesIncludingABA() async throws {
    let perf = logger()
    let ipc = WindowListIPC(logger: perf, screens: { Self.screens }) { [Self.window()] }
    let sensor = MacOSWindowGeometrySensor(ipc: ipc)
    @MainActor final class Panel {
      var generation: UInt64 = 7
    }
    let panel = Panel()
    ipc.queryPanel(presentationGeneration: panel.generation, currentPresentationGeneration: { panel.generation }) { _ in
      XCTFail("Reopened panel received its predecessor's dismissal")
    }
    panel.generation += 1
    try await waitUntil { perf.snapshotStats().asyncStageCount == 1 }
    ipc.queryPanel(presentationGeneration: panel.generation, currentPresentationGeneration: { panel.generation }) { _ in
      XCTFail("Stale layout reached the panel")
    }
    sensor.queryWindowLedgeBelowAsync(panelFrame: CGRect(x: 180, y: 800, width: 80, height: 80), footLocalY: 0) { _ in
      XCTFail("Stale layout reached the ledge")
    }
    let previous = sensor.screenLayoutRevision
    // Same geometries after a hot-plug cycle must still invalidate the pending snapshots.
    ipc.invalidateScreenLayout()
    ipc.invalidateScreenLayout()
    XCTAssertGreaterThan(sensor.screenLayoutRevision, previous)
    try await waitUntil { perf.snapshotStats().asyncStageCount == 3 }
    perf.flushSynchronouslyForTesting()
    let log = try String(contentsOf: perf.logURL, encoding: .utf8)
    XCTAssertEqual(log.split(separator: "\n").filter { $0.contains("discarded=1") }.count, 3)
  }

  func testR2_16FailedEmptyAndExternalPanelListsStayDistinct() async throws {
    let perf = logger()
    let readers: [WindowListIPC.Reader] = [
      { nil }, { [] }, { [Self.window(pid: ProcessInfo.processInfo.processIdentifier)] },
      { [Self.window(31, x: -240, y: -300)] }, { [[:]] },
    ]
    var results: [WindowListQueryResult] = []
    for reader in readers {
      let ipc = WindowListIPC(logger: perf, screens: { Self.screens }, reader: reader)
      let value = await withCheckedContinuation { continuation in
        ipc.queryPanel(presentationGeneration: 2, currentPresentationGeneration: { 2 }) {
          continuation.resume(returning: $0)
        }
      }
      results.append(value)
    }
    XCTAssertEqual(results, [
      .failed, .empty, .empty,
      .windows([WindowRectInfo(
        windowNumber: 31, ownerPID: 521, ownerName: "Editor", frame: CGRect(x: -240, y: 1000, width: 400, height: 300)
      )]), .failed,
    ])
    XCTAssertEqual(perf.snapshotMainThreadCalls().mainWindowIPCCalls, 0)
    let failed = WindowListIPC(logger: perf, screens: { Self.screens }) { nil }
    XCTAssertEqual(failed.readSync(caller: "syncFailure").0, .failed)
    XCTAssertEqual(perf.snapshotMainThreadCalls().mainWindowIPCCalls, 1)
  }

  func testR2_16FailedPollPreservesKnownHostAndEmptyPollClearsIt() async throws {
    let perf = logger()
    let count = OSAllocatedUnfairLock(initialState: 0)
    let ipc = WindowListIPC(logger: perf, screens: { Self.screens }) {
      switch count.withLock({ value in value += 1; return value }) {
      case 1: return [Self.window()]
      case 2: return nil
      default: return []
      }
    }
    let sensor = MacOSWindowGeometrySensor(ipc: ipc)
    sensor.noteObservedFrontmostApp(pid: 521, bundleId: "app.editor", appName: "Editor")
    var world = WorldState()
    var callbacks = 0
    sensor.onAsyncWindowSnapshotUpdated = { _ in callbacks += 1 }
    for step in 1...3 {
      sensor.sample(into: &world, nowMs: Int64(step * 6_000))
      try await waitUntil { perf.snapshotStats().asyncStageCount == step }
      XCTAssertEqual(sensor.lastWindowSnapshot?.windowNumber, step < 3 ? 11 : nil)
      XCTAssertEqual(callbacks, step < 3 ? 1 : 2)
    }
  }

  func testSyntheticOverrideReturnsSynchronouslyWithoutWindowIPC() {
    let perf = logger()
    let sensor = MacOSWindowGeometrySensor(ipc: WindowListIPC(logger: perf, screens: {
      XCTFail("Synthetic path read NSScreen")
      return []
    }) {
      XCTFail("Synthetic path performed IPC")
      return nil
    })
    let window = WindowGeometrySnapshot(
      windowNumber: 11, ownerPID: 521, ownerName: "Editor", bundleId: "app.editor",
      frame: CoreRect(x: 100, y: 400, width: 400, height: 300),
      screenVisibleFrame: CoreRect(x: 0, y: 0, width: 1600, height: 1000)
    )
    sensor.setSyntheticWindow(window)
    let panel = CGRect(x: 180, y: 800, width: 80, height: 80)
    var world = WorldState()
    sensor.sample(into: &world, nowMs: 1)
    XCTAssertEqual(world.frontmostWindow, window)
    XCTAssertEqual(sensor.queryWindowLedgeBelow(panelFrame: panel, footLocalY: 0), window)
    XCTAssertEqual(sensor.queryBestStandableWindowForSit(), window)
    XCTAssertEqual(sensor.queryBestWindowForSidePeek()?.window, window)
    XCTAssertEqual(sensor.queryTrackedWindowStatus(windowNumber: 11, petMidX: 220), .visible(window))
    XCTAssertEqual(sensor.queryTrackedSidePeekStatus(windowNumber: 11, edge: .left, targetCenterY: 500), .visible(window))
    var count = 0
    for _ in 0..<2 {
      sensor.queryWindowLedgeBelowAsync(panelFrame: panel, footLocalY: 0, nowMs: 1) {
        XCTAssertEqual($0, window)
        count += 1
      }
    }
    sensor.queryBestStandableWindowForSitAsync { XCTAssertEqual($0, window); count += 1 }
    sensor.queryBestWindowForSidePeekAsync { XCTAssertEqual($0?.window, window); count += 1 }
    sensor.queryTrackedWindowStatusAsync(windowNumber: 11, petMidX: 220) {
      XCTAssertEqual($0, .visible(window))
      count += 1
    }
    sensor.queryTrackedSidePeekStatusAsync(windowNumber: 11, edge: .right, targetCenterY: 500) {
      XCTAssertEqual($0, .visible(window))
      count += 1
    }
    XCTAssertEqual(count, 6)
    XCTAssertEqual(perf.snapshotStats().asyncStageCount, 0)
    XCTAssertEqual(perf.snapshotStats().backgroundWindowListIPCs, 0)
    XCTAssertEqual(perf.snapshotMainThreadCalls().mainWindowIPCCalls, 0)
  }

  func testR2_17PanelPressAndHeaderCannotBeHijacked() {
    let input = DesktopInputOwnershipController()
    func policy(_ inside: Bool, _ hit: Bool, _ near: Bool) -> DesktopInputOwnershipController.HitPolicy {
      input.hitPolicy(insideFrame: inside, committedBodyHit: hit, nearSilhouette: near)
    }
    XCTAssertTrue(policy(true, false, true).ignoresMouseEvents)
    XCTAssertTrue(policy(false, true, true).ignoresMouseEvents)
    XCTAssertFalse(policy(true, true, true).ignoresMouseEvents)
    for panel in [DesktopInputOwnership.panelButtonPress, .panelHeaderDrag] {
      for reason in [DesktopInputOwnershipController.ReleaseReason.mouseUp, .escape, .cancel, .spaceChanged, .hide] {
        XCTAssertEqual(input.mouseDown(panel), panel)
        XCTAssertEqual(input.mouseDown(.petPickupDrag, insideFrame: true, committedBodyHit: true), panel)
        XCTAssertNil(input.beginDrag(.internalCardDrag))
        XCTAssertNil(input.beginDrag(.externalFileDrag))
        XCTAssertEqual(input.owner, panel)
        let overBody = policy(true, true, true)
        XCTAssertTrue(overBody.ignoresMouseEvents)
        XCTAssertFalse(overBody.preactivateDrop)
        XCTAssertFalse(overBody.acceptsDrop)
        input.release(reason)
        XCTAssertFalse(input.isPressed)
        XCTAssertEqual(input.owner, .none)
      }
    }
    XCTAssertEqual(input.mouseDown(.petPickupDrag, insideFrame: true, committedBodyHit: false), .none)
    XCTAssertTrue(policy(true, true, true).ignoresMouseEvents)
    input.release(.mouseUp)
    XCTAssertEqual(input.mouseDown(.petPickupDrag, insideFrame: true, committedBodyHit: true), .petPickupDrag)
    XCTAssertFalse(policy(false, false, false).ignoresMouseEvents)
    input.release(.escape)
    XCTAssertTrue(policy(false, false, false).ignoresMouseEvents)
  }

  func testR2_17OnlyRealAdjacentDragsPreactivateAndFinalHitIsRequired() throws {
    let input = DesktopInputOwnershipController()
    for owner in [DesktopInputOwnership.internalCardDrag, .externalFileDrag] {
      XCTAssertEqual(input.mouseDown(owner), .none)
      let generation = try XCTUnwrap(input.beginDrag(owner))
      for inside in [false, true] {
        for near in [false, true] {
          let policy = input.hitPolicy(insideFrame: inside, committedBodyHit: false, nearSilhouette: near)
          XCTAssertEqual(policy.preactivateDrop, inside && near)
          XCTAssertEqual(policy.ignoresMouseEvents, !(inside && near))
          XCTAssertFalse(policy.acceptsDrop)
        }
      }
      XCTAssertTrue(input.hitPolicy(insideFrame: true, committedBodyHit: true, nearSilhouette: true).acceptsDrop)
      input.release(.cancel, generation: generation)
      XCTAssertFalse(input.hitPolicy(insideFrame: true, committedBodyHit: true, nearSilhouette: true).acceptsDrop)
    }
  }

  func testR2_17DedupDoesNotExtendCaptureOrEndANewerSession() async {
    let input = DesktopInputOwnershipController()
    let delivery = DeliveryEngine(input: input)
    let first = delivery.beginInternalDrag()
    XCTAssertTrue(delivery.isInternalDragSessionActive)
    XCTAssertEqual(input.owner, .internalCardDrag)
    delivery.releaseInternalDragInput(generation: first)
    XCTAssertTrue(delivery.isInternalDragActive)
    XCTAssertFalse(delivery.isInternalDragSessionActive)
    XCTAssertEqual(input.owner, .none)
    XCTAssertTrue(input.hitPolicy(insideFrame: true, committedBodyHit: false, nearSilhouette: true).ignoresMouseEvents)
    let next = delivery.beginInternalDrag()
    await delivery.endInternalDrag(generation: first)
    XCTAssertEqual(input.owner, .internalCardDrag)
    XCTAssertTrue(delivery.isInternalDragActive)
    delivery.releaseInternalDragInput(generation: next)
    input.mouseDown(.panelHeaderDrag)
    await delivery.endInternalDrag(generation: next)
    XCTAssertEqual(input.owner, .panelHeaderDrag)
    XCTAssertFalse(delivery.isInternalDragActive)
    _ = delivery.beginInternalDrag()
    XCTAssertEqual(input.owner, .panelHeaderDrag)
    XCTAssertFalse(delivery.isInternalDragSessionActive)
    XCTAssertFalse(delivery.isInternalDragActive)
  }

  func testR2_18AllSevenDropTargetsAndEveryOwnWindow() {
    let main = CGRect(x: 0, y: 0, width: 300, height: 500)
    let l1 = main.offsetBy(dx: 320, dy: 0)
    let l2 = main.offsetBy(dx: 640, dy: 0)
    let external = WindowRectInfo(windowNumber: 31, ownerPID: 73, frame: CGRect(x: 0, y: 0, width: 1500, height: 800))
    let target = DeliveryEngine.ExternalDropTarget(pid: 73, bundleIdentifier: "editor", localizedName: nil, windowNumber: 31)
    func classify(
      _ x: CGFloat, op: NSDragOperation = .copy, pet: Bool = false, reorder: Bool = false,
      result: WindowListQueryResult? = nil
    ) -> BufferDropTargetClassification {
      DeliveryEngine.classifyDropTarget(
        at: CGPoint(x: x, y: 100), operation: op, petBodyHit: pet, internalReorder: reorder,
        ownWindowFrames: [l2, l1, main], windowList: result ?? .windows([external]), ownPID: 71
      ) { _ in target }
    }
    XCTAssertEqual(classify(20, op: [], pet: true), .cancelled)
    XCTAssertEqual(classify(20, pet: true), .petBody)
    XCTAssertEqual(classify(700, reorder: true), .internalReorder)
    for x: CGFloat in [100, 400, 700] {
      XCTAssertEqual(classify(x), .internalPanel)
      XCTAssertEqual(classify(x, result: .failed), .internalPanel)
    }
    XCTAssertEqual(classify(1000), .externalApplication(target))
    XCTAssertEqual(classify(1700), .desktop)
    XCTAssertEqual(classify(1000, result: .empty), .desktop)
    XCTAssertEqual(classify(1000, result: .failed), .unknown)
    let own = WindowRectInfo(windowNumber: 32, ownerPID: 71, frame: external.frame)
    XCTAssertEqual(classify(1000, result: .windows([own, external])), .internalPanel)
  }

  func testR2_18AsyncDeliveryDoesNotTreatIPCFailureAsDesktopOrScanLocalDrops() async {
    let perf = logger()
    let engine = DeliveryEngine(ipc: WindowListIPC(logger: perf, screens: { Self.screens }) { nil })
    let point = CGPoint(x: -20_000, y: -20_000)
    let local = await engine.classifyDropTargetAsync(
      at: point, operation: .copy, petBodyHit: false, internalReorder: false,
      ownWindowFrames: [CGRect(origin: point, size: CGSize(width: 100, height: 100))]
    )
    XCTAssertEqual(local, .internalPanel)
    XCTAssertEqual(perf.snapshotStats().backgroundWindowListIPCs, 0)
    let unknown = await engine.classifyDropTargetAsync(
      at: point, operation: .copy, petBodyHit: false, internalReorder: false, ownWindowFrames: []
    )
    XCTAssertEqual(unknown, .unknown)
    XCTAssertEqual(perf.snapshotStats().backgroundWindowListIPCs, 1)
    XCTAssertEqual(perf.snapshotMainThreadCalls().mainWindowIPCCalls, 0)
  }

  func testR2_18RejectChangedWindowApplicationAndLayout() {
    func target(_ pid: pid_t = 1, _ bundle: String = "editor", _ window: Int = 7, _ revision: UInt64 = 3)
      -> DeliveryEngine.ExternalDropTarget {
      .init(pid: pid, bundleIdentifier: bundle, localizedName: "Editor", windowNumber: window, screenLayoutRevision: revision)
    }
    XCTAssertTrue(target().matches(target()))
    XCTAssertFalse(target().matches(target(2)))
    XCTAssertFalse(target().matches(target(1, "other")))
    XCTAssertFalse(target().matches(target(1, "editor", 8)))
    XCTAssertFalse(target().matches(target(1, "editor", 7, 4)))
  }

  func testR2_18MixedPasteRechecksLiveOwnerAndEditableFocusAcrossSuspension() async throws {
    let store = BufferStore()
    let item = try XCTUnwrap(store.createItem(text: "original"))
    let activation = UUID()
    let target = DeliveryEngine.ExternalDropTarget(pid: 73, bundleIdentifier: "editor", localizedName: nil, windowNumber: 7)
    let attempt = try XCTUnwrap(store.beginDeliveryAttempt(itemId: item.id, activationID: activation))
    let current = { @MainActor in store.isCurrentDeliveryAttempt(attempt, activationID: activation) }
    let verified = await DeliveryEngine.revalidateTrailingText(
      initial: target, isCurrent: current, resolve: { target }, hasSameEditableFocus: { _ in true }
    )
    XCTAssertTrue(verified)
    let changedFocus = await DeliveryEngine.revalidateTrailingText(
      initial: target, isCurrent: current, resolve: { target }, hasSameEditableFocus: { _ in false }
    )
    XCTAssertFalse(changedFocus)
    let changedDuringQuery = await DeliveryEngine.revalidateTrailingText(
      initial: target, isCurrent: current,
      resolve: {
        await Task.yield()
        _ = store.beginDeliveryAttempt(itemId: item.id, activationID: activation)
        return target
      },
      hasSameEditableFocus: { _ in
        XCTFail("Stale owner reached AX")
        return true
      }
    )
    XCTAssertFalse(changedDuringQuery)
  }

  func testR2_18StaleMixedAttemptCannotReachClipboardOrAX() async throws {
    let store = BufferStore()
    let file = BufferAttachment(name: "a", path: "/tmp/example", kind: .file)
    let item = try XCTUnwrap(store.createItem(text: "original", attachments: [file]))
    let activation = UUID()
    let engine = DeliveryEngine(ipc: WindowListIPC(screens: { Self.screens }) {
      XCTFail("Invalid ticket started an external query")
      return nil
    })
    let target = DeliveryEngine.ExternalDropTarget(pid: 73, bundleIdentifier: "editor", localizedName: "Editor")
    func paste(_ attempt: BufferDeliveryAttempt, activationID: UUID?) async -> BufferTrailingTextOutcome {
      await engine.deliverTrailingTextAfterFileDrop(
        text: item.text, target: target, dropScreenPoint: .zero, attempt: attempt, store: store,
        currentActivationID: { activationID }
      )
    }
    let first = try XCTUnwrap(store.beginDeliveryAttempt(itemId: item.id, activationID: activation))
    let latest = try XCTUnwrap(store.beginDeliveryAttempt(itemId: item.id, activationID: activation))
    let superseded = await paste(first, activationID: activation)
    let inactive = await paste(latest, activationID: nil)
    let reactivated = await paste(latest, activationID: UUID())
    store.updateItemText(itemId: item.id, text: "changed")
    let edited = await paste(latest, activationID: activation)
    XCTAssertEqual([superseded, inactive, reactivated, edited], Array(repeating: .cancelled, count: 4))
    XCTAssertTrue(store.bellyItems.isEmpty)
  }

  func testAnimatedClipKeepsSilhouetteAcross60fpsFramesWithoutFlappingAndResetsOnPoseChange() async throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    defer { DesktopPointerRouting.shared.release(.cancel); stage.setActive(false); runtime.stop() }
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
    stage.setActive(true)
    stage.setAcceptsExternalDropFeed(true)
    let actor = try XCTUnwrap(stage.primaryActorPanel)
    let view = actor.petView
    let scheduler = SilhouetteTestScheduler()
    view.silhouetteScheduler = scheduler
    view.setFrameScheduler(ImmediateFrameDecodeScheduler())
    runtime.autonomyController.triggerManualState("walk.strut", suppressThought: true)
    let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY - 18)
    let mouse = NSEvent.mouseLocation
    actor.setFrameOrigin(NSPoint(x: mouse.x - center.x, y: mouse.y - center.y))
    let screenCenter = actor.convertPoint(toScreen: center)
    actor.tickRenderer(dt: 1.0 / 60, blackboard: runtime.kernel.blackboard)
    await scheduler.flush(view)
    XCTAssertNotNil(view.bodyZone(at: center))
    XCTAssertTrue(actor.syncMousePassThroughAndCursor(
      screenMouse: screenCenter, isLeftButtonPressed: false, isAnyButtonPressed: false
    ))
    XCTAssertFalse(actor.ignoresMouseEvents)

    // Advance consecutive 60fps frames without re-flushing silhouette between each frame:
    // hit-testing, ignoresMouseEvents, and external drops must stay continuous without flapping.
    let initialCG = try XCTUnwrap(view.geometry.currentSpriteHitPlacement()?.cgImage)
    var sawDistinctFrame = false
    for _ in 0..<6 {
      actor.tickRenderer(dt: 1.0 / 60, blackboard: runtime.kernel.blackboard)
      if let liveCG = view.geometry.currentSpriteHitPlacement()?.cgImage, liveCG !== initialCG {
        sawDistinctFrame = true
      }
      XCTAssertNotNil(view.bodyZone(at: center), "60fps clip must not black out body hit-testing between frames")
      XCTAssertFalse(actor.ignoresMouseEvents, "60fps clip must not flap ignoresMouseEvents to true")
      XCTAssertTrue(actor.acceptExternalDrop(at: screenCenter))
      XCTAssertEqual(view.dropOperation(at: center, isInternal: false, hasExternalContent: true), .copy)
    }
    XCTAssertTrue(sawDistinctFrame)

    // Clearing the asset cache or switching pose must still engage conservative pass-through immediately.
    view.geometry.clearAssetCache()
    view.refreshSilhouetteTrackingAndCursorRectsIfNeeded()
    XCTAssertNil(view.bodyZone(at: center))
    XCTAssertTrue(actor.ignoresMouseEvents)
    XCTAssertFalse(actor.acceptExternalDrop(at: screenCenter))
  }
}
