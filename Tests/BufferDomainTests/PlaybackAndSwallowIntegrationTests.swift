import BufferDomain
import Cocoa
import os
import PetCore
import XCTest
@testable import JaxBufferApp

/// Fence mask work, then let AppKit commit its result before probing the real hit regions.
final class SilhouetteTestScheduler: FrameDecodeScheduling {
  private let worker = DispatchQueue(label: "buffer.tests.silhouette", qos: .userInitiated)
  func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) {
    worker.async(execute: work)
  }

  @MainActor func flush(_ view: LayeredPetView) async {
    // The stage timer can advance a looping clip during either queue hop.
    // Fence the current pixels, not a fixed number of discarded earlier frames.
    for _ in 0..<12 {
      let pixels = view.geometry.currentSpriteHitPlacement()?.cgImage
      _ = view.currentInteractiveSilhouetteBoundingRect
      await withCheckedContinuation { continuation in
        worker.async { DispatchQueue.main.async { continuation.resume() } }
      }
      if let pixels, pixels === view.geometry.currentSpriteHitPlacement()?.cgImage,
         !view.currentInteractiveSilhouetteBoundingRect.isEmpty { return }
    }
    XCTFail("No silhouette committed for the currently displayed image")
  }
}

private final class HeldFrames: FrameDecodeScheduling {
  private let jobs = OSAllocatedUnfairLock(initialState: [@Sendable () -> Void]())
  func schedule(priority: FrameDecodePriority, _ work: @escaping @Sendable () -> Void) {
    jobs.withLock { $0.append(work) }
  }

  var count: Int { jobs.withLock { $0.count } }

  @MainActor func runLast() throws {
    try XCTUnwrap(jobs.withLock { $0.popLast() })()
  }

  @MainActor func drain() {
    while let work = jobs.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { work() }
  }
}

private final class FailableStore: BufferPersistence {
  private let blocked = OSAllocatedUnfairLock(initialState: false)
  private let memory = InMemoryBufferPersistence()
  func block(_ value: Bool) { blocked.withLock { $0 = value } }
  func load() throws -> BufferSnapshot? { try memory.load() }
  func save(_ snapshot: BufferSnapshot) throws {
    if blocked.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
    try memory.save(snapshot)
  }
}

@MainActor
final class PlaybackAndSwallowIntegrationTests: XCTestCase {
  private let buffer = CapabilityModuleId.bufferCharge
  private let reminders = CapabilityModuleId.wellnessReminder
  private let swallow = "plugin.buffer.swallow"

  private func start(buffer enabled: Bool = true) -> AppRuntimeBootstrap {
    _ = NSApplication.shared
    let app = AppRuntimeBootstrap(forDiagnostics: true)
    app.autonomyController.windowGeometrySensor.setSyntheticWindow(nil)
    app.kernel.start()
    if enabled { app.capabilityRegistry.setModuleEnabled(buffer, enabled: true) }
    app.floatingStage.setActive(true)
    return app
  }

  private func stop(_ app: AppRuntimeBootstrap) {
    app.floatingStage.setActive(false)
    app.stop()
    PetChoiceBubbleController.shared.dismissReminderCard()
    ClayBufferFXController.shared.cancelAll()
  }

  private func pet(_ app: AppRuntimeBootstrap) throws -> LayeredPetView {
    try XCTUnwrap(app.floatingStage.primaryActorPanel?.petView)
  }

  private func feed(_ module: BufferChargeCapabilityModule, _ text: String = "收好") throws -> BufferItem {
    let item = try XCTUnwrap(module.createCard(text: text, pendingAttachments: []))
    module.swallowCard(itemId: item.id, source: "充能卡片", launchFromScreenPoint: CGPoint(x: 60, y: 480))
    return item
  }

  private func advance(_ app: AppRuntimeBootstrap, by frames: Int) throws {
    try pet(app).tick(dt: Double(frames) / 60, blackboard: app.kernel.blackboard)
  }

  private func remind(_ app: AppRuntimeBootstrap, scheduler: HeldFrames) throws -> String {
    app.capabilityRegistry.setModuleEnabled(reminders, enabled: true)
    let view = try pet(app)
    view.setFrameScheduler(scheduler)
    let module = app.reminderModule
    module.addCustomCountdown(title: "交材料", minutes: 1, urgency: "strict")
    let rule = try XCTUnwrap(module.rules.first { !$0.isPreset })
    app.scheduler.stepTick(dt: 1, nowDate: Date().addingTimeInterval(61), hidIdleSeconds: 0)
    module.advanceDelivery()
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, rule.id)
    XCTAssertEqual(view.playbackSession?.stage, .acceptedPending)
    XCTAssertTrue(view.hasAcceptedOrPlayingOneShot)
    XCTAssertEqual(view.playbackIdentity?.ownerActivationID,
                   NativeAudioPlayer.shared.ownerActivationID(for: reminders))
    XCTAssertNotNil(view.playbackIdentity?.ownerActivationID)
    XCTAssertGreaterThan(scheduler.count, 0)
    return rule.id
  }

  func testR2_04PendingReminderCancellationConsumesNeitherCardNorReplay() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let held = HeldFrames()
    let id = try remind(app, scheduler: held)
    let view = try pet(app), module = app.reminderModule
    let ticket = try XCTUnwrap(view.playbackIdentity)
    let generation = app.autonomyController.stateMachine.transitionGeneration
    for _ in 0..<3 { module.advanceDelivery() }
    XCTAssertEqual(module.deliveryCoordinator.pendingCount, 0)
    XCTAssertEqual(view.playbackIdentity, ticket)
    module.setRuleEnabled(id: id, enabled: false)
    held.drain()
    app.floatingStage.onPrimaryOneShotFinished?(generation, ticket.resolvedIntent)
    for _ in 0..<3 { module.advanceDelivery() }
    XCTAssertNotEqual(view.playbackIdentity?.performanceID, ticket.performanceID)
    XCTAssertNil(module.deliveryCoordinator.foreground)
    XCTAssertEqual(module.deliveryCoordinator.pendingCount, 0)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    XCTAssertEqual(app.autonomyController.currentPrimaryIntent, "idle.front")
  }

  func testR2_11UnloadReminderStopsPendingBuiltInMusicAcrossRemount() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let held = HeldFrames()
    _ = try remind(app, scheduler: held)
    let view = try pet(app), old = try XCTUnwrap(view.playbackIdentity)
    XCTAssertTrue(BasicDanceCatalog.performanceIDs.contains(old.resolvedIntent))
    app.capabilityRegistry.setModuleEnabled(reminders, enabled: false)
    XCTAssertEqual(app.autonomyController.currentPrimaryIntent, "idle.front")
    app.capabilityRegistry.setModuleEnabled(reminders, enabled: true)
    held.drain()
    XCTAssertNotEqual(NativeAudioPlayer.shared.ownerActivationID(for: reminders), old.ownerActivationID)
    XCTAssertNotEqual(view.playbackIdentity?.performanceID, old.performanceID)
    XCTAssertNil(view.danceAudioTime)
    XCTAssertNil(app.reminderModule.deliveryCoordinator.foreground)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
  }

  func testR2_10UnrelatedMountAndUnmountPreservePendingAndCommittedDance() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let view = try pet(app), held = HeldFrames()
    app.settingsStore.update { $0.petPresentation.audioEnabled = false }
    view.setFrameScheduler(held)
    app.autonomyController.triggerManualState("dance.mvp", suppressThought: true)
    let initial = try XCTUnwrap(view.playbackIdentity)
    let catalog = view.globalRegistryRevision
    XCTAssertNil(initial.ownerActivationID)
    XCTAssertEqual(view.playbackSession?.stage, .acceptedPending)
    app.capabilityRegistry.setModuleEnabled(buffer, enabled: true)
    XCTAssertNotEqual(view.globalRegistryRevision, catalog)
    XCTAssertEqual(view.playbackIdentity, initial)
    held.drain()
    try advance(app, by: 15)
    held.drain()
    XCTAssertEqual(view.committedBodyFrame, 15)
    XCTAssertEqual(view.decodeBucketPx, 384)
    app.capabilityRegistry.setModuleEnabled(buffer, enabled: false)
    XCTAssertEqual(view.playbackIdentity, initial)
    XCTAssertEqual(view.committedBodyFrame, 15)
    try advance(app, by: 10)
    held.drain()
    XCTAssertEqual(view.committedBodyFrame, 25)
  }

  private func sequence(
    _ paths: [String], app: AppRuntimeBootstrap, extraDirectories: [URL] = []
  ) -> ComposedActorState {
    let id = "test.chain"
    let pose = ResolvedPerformance(
      actorId: ActorRef.primaryPet.id, formId: "adult_naiwa", requestedIntent: id, resolvedIntent: id,
      didFallback: false, recipe: .init(intentId: id, frameAssets: paths, frameRate: 60),
      resolvedText: nil, resolvedAudioURL: nil, audioAllowed: false,
      assetBaseDirectories: extraDirectories + app.kernel.packRegistry.prioritizedAssetDirectories)
    return ComposedActorState(actorId: pose.actorId, formId: pose.formId, pose: pose)
  }

  func testControllerCommitsEveryFrameAcrossFourLapsAndRejectsAnOldTail() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    for (intent, count) in [("walk.normal", 230), ("dance.hip", 113), ("pickup.flail", 154)] {
      let pose = try XCTUnwrap(app.kernel.packRegistry.resolvePerformance(
        intentId: intent, forFormId: "adult_naiwa", audioAllowed: false))
      let state = ComposedActorState(actorId: pose.actorId, formId: pose.formId, pose: pose)
      let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
                                actorId: pose.actorId, scheduler: ImmediateFrameDecodeScheduler())
      view.apply(state: state)
      XCTAssertEqual(view.playbackTelemetry.frameCount, count)
      XCTAssertEqual(view.committedBodyFrame, 0)
      for tick in 1...(4 * count) {
        view.tick(dt: 1.0 / 60, blackboard: app.kernel.blackboard)
        guard view.committedBodyFrame == tick % count,
              view.playbackSession?.committedFrame?.identity.frameRequestSequence == UInt64(tick) else {
          return XCTFail("\(intent) failed to advance at tick \(tick)")
        }
      }
      XCTAssertEqual(view.playbackSession?.stage, .playing)
      let held = HeldFrames()
      view.setFrameScheduler(held)
      view.apply(state: state)
      held.drain()
      view.tick(dt: Double(count - 1) / 60, blackboard: app.kernel.blackboard)
      XCTAssertGreaterThan(held.count, 0)
      view.tick(dt: 2.0 / 60, blackboard: app.kernel.blackboard)
      held.drain()
      XCTAssertEqual(view.committedBodyFrame, 1)
      XCTAssertEqual(view.playbackSession?.committedFrame?.identity.frameRequestSequence, 2)
    }
  }

  func testNonzeroLoopStartSkipsIntroAndHandlesWholeLapJump() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let pose = try XCTUnwrap(app.kernel.packRegistry.resolvePerformance(
      intentId: "dance.hip", forFormId: "adult_naiwa", audioAllowed: false))
    let looping = ResolvedPerformance(actorId: pose.actorId, formId: pose.formId,
      requestedIntent: "dance.hip", resolvedIntent: "dance.hip", didFallback: false,
      recipe: .init(intentId: "dance.hip", clipAsset: pose.recipe.clipAsset, loopStartIndex: 7,
                    frameRate: 60, looping: true), resolvedText: nil, resolvedAudioURL: nil,
      audioAllowed: false, assetBaseDirectories: pose.assetBaseDirectories)
    let view = LayeredPetView(frame: .zero, actorId: pose.actorId, scheduler: ImmediateFrameDecodeScheduler())
    view.apply(state: .init(actorId: pose.actorId, formId: pose.formId, pose: looping))
    for (delta, expected) in [(112, 112), (1, 7), (106, 7), (105, 112), (1, 7)] {
      view.tick(dt: Double(delta) / 60, blackboard: app.kernel.blackboard)
      XCTAssertEqual(view.committedBodyFrame, expected)
    }
    XCTAssertEqual(view.playbackSession?.committedFrame?.identity.frameRequestSequence, 5)
  }

  func testRealSecondTickFreezesUntilTheBodyActuallyCommits() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let view = try pet(app), held = HeldFrames(), actor = app.autonomyController
    view.setFrameScheduler(held)
    let result = actor.transitions.commitPrimaryTransition(
      .init(targetIntent: "dance.hip", source: .explicitMenu, reason: "延迟首帧"), restart: true)
    XCTAssertTrue(result.accepted)
    actor.behavior.setBehavior("顶胯舞", seconds: 10)
    XCTAssertTrue(view.playbackTelemetry.queuedLabels.isEmpty)
    XCTAssertTrue(view.playback.isFirstFramePending)
    XCTAssertEqual(view.playbackIdentity?.segmentKind, .body)
    for _ in 0..<12 { actor.tickOneSecond() }
    XCTAssertEqual(actor.currentPrimaryIntent, "dance.hip")
    XCTAssertEqual(actor.activeBehaviorRemainingSeconds, 10)
    held.drain()
    XCTAssertFalse(view.playback.isFirstFramePending)
    actor.tickOneSecond()
    XCTAssertEqual(actor.activeBehaviorRemainingSeconds, 9)
  }

  func testBrokenRequiredBodyRejectsEntireChainAndPendingFrameKeepsOutgoingIdentity() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let held = HeldFrames()
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
                              actorId: ActorRef.primaryPet.id, scheduler: held, subscribeToSystemPressure: false)
    view.apply(state: try mvp(app, audio: false))
    held.drain()
    view.tick(dt: 5.0 / 60, blackboard: app.kernel.blackboard)
    let outgoing = try XCTUnwrap(view.playback.activeSegment?.label)
    let image = view.sprites.baseImage
    view.apply(state: sequence(["clips/living_idle/true_calm_eyeless.webp"], app: app))
    XCTAssertTrue(view.playback.isFirstFramePending)
    XCTAssertEqual(view.playback.activeSegment?.label, outgoing)
    XCTAssertEqual(view.playback.currentFrameIndex, 5)
    XCTAssertTrue(view.sprites.baseImage === image)
    var failures: [PlaybackIdentity] = []
    view.onPlaybackFailure = { failures.append($0) }
    let good = "clips/dance_hip_60.webp"
    for paths in [["missing.webp"], [good, "missing.webp", good]] {
      let request = UUID(), owner = UUID()
      view.preparePlayback(requestID: request, ownerActivationID: owner)
      let pose = ResolvedPerformance(actorId: ActorRef.primaryPet.id, formId: "adult_naiwa",
        requestedIntent: "dance.hip", resolvedIntent: "dance.hip", didFallback: false,
        recipe: .init(intentId: "dance.hip", clipAssets: paths, frameRate: 60, audioKey: "dance.hip"),
        resolvedText: nil, resolvedAudioURL: nil, audioAllowed: true,
        assetBaseDirectories: app.kernel.packRegistry.prioritizedAssetDirectories)
      view.apply(state: .init(actorId: pose.actorId, formId: pose.formId, pose: pose,
                              oneShotAudioURL: URL(fileURLWithPath: "/virtual/hip.m4a")))
      held.drain()
      XCTAssertEqual(view.playbackSession?.stage, .failed)
      XCTAssertEqual(failures.last?.requestID, request)
      XCTAssertEqual(failures.last?.ownerActivationID, owner)
      XCTAssertEqual(failures.last?.segmentOrdinal, paths.firstIndex(of: "missing.webp"))
      XCTAssertNil(view.committedBodyFrame)
      XCTAssertNil(view.committedOverlayFrame)
      XCTAssertTrue(view.playbackTelemetry.queuedLabels.isEmpty)
      XCTAssertTrue(view.sprites.baseImage === image)
    }
    XCTAssertEqual(failures.count, 2)
  }

  func testBodyResolutionFailureRecoversThroughArbiterAndRespectsReplacement() async throws {
    for replace in [false, true] {
      let app = start(buffer: false)
      defer { stop(app) }
      let actor = app.autonomyController, view = try pet(app)
      view.setFrameScheduler(ImmediateFrameDecodeScheduler())
      let intent = "pose.kungfu"
      let result = actor.transitions.commitPrimaryTransition(
        .init(targetIntent: intent, source: .explicitMenu, reason: "素材失效"), restart: true)
      XCTAssertTrue(result.accepted)
      actor.transitions.replaceFollowUps([("pose.high_kick", "后续", 0, "动作编排")])
      let pose = ResolvedPerformance(actorId: ActorRef.primaryPet.id, formId: "adult_naiwa",
        requestedIntent: intent, resolvedIntent: intent, didFallback: false,
        recipe: .init(intentId: intent, clipAsset: "missing-body.webp", frameRate: 60),
        resolvedText: nil, resolvedAudioURL: nil, audioAllowed: false,
        assetBaseDirectories: app.kernel.packRegistry.prioritizedAssetDirectories)
      view.apply(state: .init(actorId: pose.actorId, formId: pose.formId, pose: pose))
      XCTAssertEqual(view.playbackSession?.stage, .failed)
      if replace { actor.triggerManualState("walk.normal", suppressThought: true) }
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      XCTAssertEqual(actor.currentPrimaryIntent, replace ? "walk.normal" : "idle.front")
      XCTAssertEqual(actor.stateMachine.transitionGeneration, result.generation + 1)
      XCTAssertTrue(actor.pendingFollowUpStages.isEmpty)
      XCTAssertNotEqual(view.playbackSession?.stage, .failed)
    }
  }

  func testR2_05UnreadableFinalFrameNeverCompletes() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("truncated".utf8).write(to: directory.appendingPathComponent("broken.webp"))
    let held = HeldFrames()
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
                              actorId: ActorRef.primaryPet.id, scheduler: held, subscribeToSystemPressure: false)
    var finished = 0, failed = 0
    view.onOneShotSequenceFinished = { _, _ in finished += 1 }
    view.onPlaybackFailure = { _ in failed += 1 }
    view.apply(state: sequence(["clips/living_idle/true_calm_eyeless.webp", "broken.webp"],
                               app: app, extraDirectories: [directory]))
    try held.runLast()
    XCTAssertEqual(view.committedBodyFrame, 0)
    view.tick(dt: 1, blackboard: app.kernel.blackboard)
    XCTAssertEqual(view.playbackSession?.stage, .playing)
    XCTAssertEqual(finished, 0)
    held.drain()
    for _ in 0..<3 { view.tick(dt: 1, blackboard: app.kernel.blackboard) }
    XCTAssertEqual(view.playbackSession?.stage, .failed)
    XCTAssertEqual(failed, 1)
    XCTAssertEqual(finished, 0)
  }

  func testCrossingBeyondEndHonoursEachBoundaryHoldIncludingFinalFrame() {
    let app = start(buffer: false)
    defer { stop(app) }
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
                              actorId: ActorRef.primaryPet.id, scheduler: ImmediateFrameDecodeScheduler())
    var entries: [String] = [], finished = 0
    view.armMultiStageChoreography(.init(intentId: "test.chain", stages: [
      .init(id: "first", startFrame: 0, endFrame: 2, holdAtEndSeconds: 0.2),
      .init(id: "middle", startFrame: 3, endFrame: 4, holdAtEndSeconds: 0.1),
      .init(id: "last", startFrame: 5, endFrame: 6, holdAtEndSeconds: 0.2),
    ], onStageEntered: { entries.append($0.id) }))
    view.onOneShotSequenceFinished = { _, _ in finished += 1 }
    view.apply(state: sequence(Array(repeating: "clips/living_idle/true_calm_eyeless.webp", count: 7), app: app))
    for boundary in [2, 4, 6] {
      view.tick(dt: 1, blackboard: app.kernel.blackboard)
      XCTAssertEqual(view.committedBodyFrame, boundary)
      XCTAssertTrue(view.isMultiStageHoldActiveForTesting)
      view.tick(dt: 0.05, blackboard: app.kernel.blackboard)
      XCTAssertEqual(view.committedBodyFrame, boundary)
      XCTAssertEqual(finished, 0)
      view.tick(dt: 0.2, blackboard: app.kernel.blackboard)
    }
    view.tick(dt: 0.05, blackboard: app.kernel.blackboard)
    XCTAssertEqual(entries, ["first", "middle", "last"])
    XCTAssertEqual(finished, 1)
    XCTAssertEqual(view.playbackSession?.stage, .completed)
  }

  func testFourEntrancesAndMixedDeliveryGate() throws {
    let app = start()
    defer { stop(app) }
    let module = app.bufferModule, view = try pet(app), actor = app.autonomyController
    let store = try XCTUnwrap(module.store)
    XCTAssertTrue(module.ingestDrop(text: "草稿", fileURLs: [], images: [], fromDesktopPet: false))
    let draft = try XCTUnwrap(module.canvasItems.first)
    XCTAssertEqual(draft.lifecycle, .staged)
    XCTAssertEqual(actor.currentPrimaryIntent, "emotion.happy")
    XCTAssertEqual(actor.playbackPolicy?.actionSource, .pluginIngest)
    let affection = actor.affectState.affection

    XCTAssertTrue(module.ingestExternalDrop(text: "桌面投喂", fileURLs: [], imageData: nil, fromDesktopPet: true))
    let staged = try XCTUnwrap(module.canvasItems.first { $0.id != draft.id })
    XCTAssertEqual(view.playbackIdentity?.resolvedIntent, swallow)
    XCTAssertEqual(actor.playbackPolicy?.actionSource, .desktopDrop)
    XCTAssertEqual(staged.lifecycle, .staged)
    XCTAssertNil(staged.swallowedAtMs)
    XCTAssertTrue(module.bellyItems.isEmpty)
    XCTAssertEqual(module.bellyBounceRevision, 0)
    XCTAssertEqual(actor.affectState.affection, affection)
    XCTAssertFalse(module.handleRecentSwallowBellyPoke())
    XCTAssertTrue(store.freshBellyItems(withinMs: 60_000).isEmpty)
    try advance(app, by: 36)
    try advance(app, by: 149)
    try advance(app, by: 21)
    XCTAssertTrue(module.patFrames.isEmpty)
    module.swallowCard(itemId: draft.id, source: "手动收好")
    XCTAssertEqual(module.bellyItems.map(\.id), [draft.id])
    XCTAssertGreaterThan(actor.affectState.affection, affection)
    XCTAssertEqual(module.bellyBounceRevision, 1)
    XCTAssertTrue(module.handleRecentSwallowBellyPoke())
    XCTAssertEqual(view.committedBodyFrame, 0)

    module.autoSwallowAfterDelivery = true
    let mixed = try XCTUnwrap(store.createItem(text: "混排", attachments: [
      .init(name: "文档", path: "/fixture/document.txt", kind: .file)
    ]))
    let delivery = try XCTUnwrap(module.deliveryContext())
    let previous = view.playbackIdentity
    for outcome in [BufferTrailingTextOutcome.pending, .cancelled, .copiedToClipboardFallback, .notApplicable] {
      let attempt = try XCTUnwrap(delivery.begin(for: mixed))
      delivery.onOutcome(attempt, outcome, .zero, nil)
      XCTAssertTrue(module.canvasItems.contains { $0.id == mixed.id && $0.sentCount == 0 })
      XCTAssertEqual(view.playbackIdentity, previous)
      XCTAssertEqual(module.bellyBounceRevision, 1)
      XCTAssertEqual(module.deliveredStampRevision, 0)
    }
    module.markCardDeliveredExternally(itemId: mixed.id, trailingTextOutcome: .autoPasteDispatched,
                                        fileDeliveryOutcome: .failed)
    XCTAssertEqual(module.bellyBounceRevision, 1)
    let complete = try XCTUnwrap(delivery.begin(for: mixed))
    delivery.onOutcome(complete, .pending, .zero, nil)
    delivery.onOutcome(complete, .autoPasteDispatched, .zero, nil)
    delivery.onOutcome(complete, .autoPasteDispatched, .zero, nil)
    XCTAssertEqual(module.bellyBounceRevision, 2)
    XCTAssertEqual(module.deliveredStampRevision, 1)
    XCTAssertEqual(module.bellyItems.first { $0.id == mixed.id }?.sentCount, 1)
    XCTAssertEqual(module.canvasItems.map(\.id), [staged.id])
    XCTAssertEqual(view.playbackIdentity?.resolvedIntent, swallow)
  }

  func testR2_12FailedManualAndAutomaticSavesNeverPlayOrPublishInventory() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let disk = FailableStore()
    let module = BufferChargeCapabilityModule(persistence: disk)
    module.activate(context: app.capabilityContext)
    defer { module.deactivate(context: app.capabilityContext) }
    let view = try pet(app)
    let card = try XCTUnwrap(module.createCard(text: "磁盘占满", pendingAttachments: []))
    module.autoSwallowAfterDelivery = true
    let old = view.playbackIdentity, affection = app.autonomyController.affectState.affection
    let flights = ClayBufferFXController.shared.flightStarts
    disk.block(true)
    module.swallowCard(itemId: card.id, source: "卡片菜单", launchFromScreenPoint: .zero)
    module.markCardDeliveredExternally(itemId: card.id)
    XCTAssertEqual(module.store?.pendingLocalRecoveryIds, [card.id])
    XCTAssertEqual(view.playbackIdentity, old)
    XCTAssertEqual(module.canvasItems, [card])
    XCTAssertEqual(module.bellyItems.count, 0)
    XCTAssertEqual(module.bellyBounceRevision, 0)
    XCTAssertEqual(module.deliveredStampRevision, 0)
    XCTAssertNil(module.lastPostSwallowTierForTesting)
    XCTAssertEqual(app.autonomyController.affectState.affection, affection)
    XCTAssertEqual(ClayBufferFXController.shared.flightStarts, flights)
    XCTAssertFalse(module.handleRecentSwallowBellyPoke())
    XCTAssertEqual(try disk.load()?.items, [card])
  }

  func testAdmissionPreemptsApproachCrossedArmsLedgeWalkingAndOtherPoses() throws {
    for previous in ["pose.arms_crossed", "sit.ledge", "walk.normal", "pose.cheek_rest", "idle.front"] {
      let app = start()
      defer { stop(app) }
      let actor = app.autonomyController, view = try pet(app)
      if previous == "pose.arms_crossed" {
        actor.admitPluginPlayback(previous, action: .pluginApproach, source: "接近",
                                  owner: try XCTUnwrap(app.bufferModule.activationID))
        XCTAssertEqual(actor.playbackPolicy?.actionSource, .pluginApproach)
      } else if previous != "idle.front" {
        actor.triggerManualState(previous, suppressThought: true)
      }
      XCTAssertEqual(actor.currentPrimaryIntent, previous)
      _ = try feed(app.bufferModule)
      XCTAssertEqual(actor.currentPrimaryIntent, swallow, previous)
      XCTAssertEqual(view.playbackIdentity?.resolvedIntent, swallow, previous)
      XCTAssertEqual(view.committedBodyFrame, 0, previous)
      XCTAssertEqual(actor.playbackPolicy?.actionSource, .userSwallow)
      XCTAssertEqual(app.floatingStage.currentStageTickHzForTesting, 60)
    }
  }

  func testContactAbsorptionMouthMotionVortexSkippingAndBothPatsFollowSubmittedFrames() throws {
    let app = start()
    defer { stop(app) }
    let module = app.bufferModule, view = try pet(app), fx = ClayBufferFXController.shared
    _ = try feed(module)
    XCTAssertEqual(fx.currentCard?.bodyFrame, 0)
    try advance(app, by: 23)
    XCTAssertNil(view.committedOverlayFrame)
    try advance(app, by: 1)
    XCTAssertEqual(view.committedOverlayFrame, 0)
    try advance(app, by: 11)
    for frame in 35...37 {
      if frame > 35 { try advance(app, by: 1) }
      let card = try XCTUnwrap(fx.currentCard)
      XCTAssertEqual(card.bodyFrame, frame)
      XCTAssertGreaterThan(card.opacity, 0.8)
      let mouth = try XCTUnwrap(app.floatingStage.primaryMouthScreenPoint)
      XCTAssertEqual(card.center.x, mouth.x, accuracy: 1)
      XCTAssertEqual(card.center.y, mouth.y, accuracy: 1)
      XCTAssertEqual(view.committedOverlayFrame, frame - 24)
    }
    let early = try XCTUnwrap(fx.currentCard)
    try advance(app, by: 4)
    let late = try XCTUnwrap(fx.currentCard)
    XCTAssertLessThan(late.scaleX, early.scaleX)
    XCTAssertLessThan(late.scaleY, early.scaleY)
    XCTAssertNotEqual(late.angle, early.angle)
    XCTAssertLessThan(late.opacity, early.opacity)
    XCTAssertGreaterThan(late.opacity, 0)
    try advance(app, by: 1)
    XCTAssertNil(fx.currentCard)
    try advance(app, by: 30)
    XCTAssertLessThan(try XCTUnwrap(view.mouthScreenPoint).y, early.mouth.y)
    try advance(app, by: 23)
    XCTAssertEqual(view.committedOverlayFrame, 71)
    try advance(app, by: 3)
    XCTAssertEqual(view.committedBodyFrame, 98)
    XCTAssertNil(view.committedOverlayFrame)
    try advance(app, by: 86)
    XCTAssertTrue(module.patFrames.isEmpty)
    try advance(app, by: 1)
    XCTAssertEqual(module.patFrames, [185])
    try advance(app, by: 20)
    XCTAssertEqual(module.patFrames, [185])
    try advance(app, by: 1)
    try advance(app, by: 2)
    XCTAssertEqual(module.patFrames, [185, 206])
  }

  func testR2_13RestartAt150AndCoalesceOnlyBefore34() throws {
    let app = start()
    defer { stop(app) }
    let module = app.bufferModule, view = try pet(app), fx = ClayBufferFXController.shared
    let flights = fx.flightStarts
    _ = try feed(module, "第一张")
    let first = try XCTUnwrap(view.playbackIdentity)
    try advance(app, by: 150)
    XCTAssertEqual(view.committedBodyFrame, 36)
    try advance(app, by: 0)
    XCTAssertEqual(view.committedBodyFrame, 150)
    XCTAssertNil(fx.currentCard)
    _ = try feed(module, "第二张")
    let second = try XCTUnwrap(view.playbackIdentity)
    XCTAssertNotEqual(second.performanceID, first.performanceID)
    XCTAssertEqual(view.committedBodyFrame, 0)
    XCTAssertNil(view.committedOverlayFrame)
    XCTAssertEqual(fx.currentCard?.bodyFrame, 0)
    XCTAssertEqual(fx.flightStarts, flights + 2)
    try advance(app, by: 33)
    _ = try feed(module, "允许合并")
    XCTAssertEqual(view.playbackIdentity, second)
    XCTAssertEqual(view.committedBodyFrame, 33)
    try advance(app, by: 1)
    _ = try feed(module, "新一轮")
    XCTAssertNotEqual(view.playbackIdentity?.performanceID, second.performanceID)
    XCTAssertEqual(fx.flightStarts, flights + 3)
    XCTAssertEqual(view.committedBodyFrame, 0)
    XCTAssertEqual(module.bellyItems.count, 4)
    XCTAssertEqual(module.bellyBounceRevision, 4)
    XCTAssertTrue(module.patFrames.isEmpty)
  }

  func testR2_11InterruptionHideAndUnloadInstantlyRevokeOnlyVisualEffects() throws {
    for kind in ["replace", "hide", "unload"] {
      let app = start()
      defer { stop(app) }
      let module = app.bufferModule, view = try pet(app)
      let item = try feed(module)
      try advance(app, by: 30)
      XCTAssertEqual(view.committedOverlayFrame, 6)
      XCTAssertNotNil(ClayBufferFXController.shared.currentCard)
      switch kind {
      case "replace": app.autonomyController.triggerManualState("idle.front", suppressThought: true)
      case "hide": app.floatingStage.setActive(false)
      default: app.capabilityRegistry.setModuleEnabled(buffer, enabled: false)
      }
      XCTAssertNil(view.committedOverlayFrame, kind)
      XCTAssertNil(ClayBufferFXController.shared.currentCard, kind)
      view.tick(dt: 5, blackboard: app.kernel.blackboard)
      if kind == "unload" { app.capabilityRegistry.setModuleEnabled(buffer, enabled: true) }
      XCTAssertEqual(module.bellyItems.map(\.id), [item.id])
      XCTAssertTrue(module.patFrames.isEmpty, kind)
    }
  }

  func testR2_14TwoShakes600msApartKeepOnePhysicalLiftAndFinishBothFlights() async throws {
    let app = start()
    defer { stop(app) }
    let module = app.bufferModule, view = try pet(app), actor = app.autonomyController
    let fx = ClayBufferFXController.shared, store = try XCTUnwrap(module.store)
    let ids = try ["甲", "乙"].map { try XCTUnwrap(store.createItem(text: $0)).id }
    XCTAssertEqual(store.swallowItemsCommit(ids: ids), .committed(itemIds: ids))
    module.isBufferPanelOpenProvider = { true }
    module.bufferOpenPanelDestinationProvider = { CGPoint(x: 310, y: 140) }
    actor.handlePickupStart(at: .zero)
    let token = try XCTUnwrap(actor.activeLiftToken)
    let physical = actor.currentPrimaryIntent, ticket = view.playbackIdentity
    let starts = fx.flightStarts, ends = fx.flightCompletions
    let epoch = CoreClock.nowMs()
    for i in 0..<2 {
      let now = epoch + Int64(i * 600)
      XCTAssertTrue(module.handleDesktopLiftShakeProgress(step: 2, nowMs: now))
      XCTAssertTrue(module.handleDesktopPetShaken(nowMs: now))
      XCTAssertEqual(view.lastOverlayChannel, BufferChargeEffects.spit.channel)
      XCTAssertTrue(view.isOverlayActive)
      XCTAssertEqual(actor.activeLiftToken, token)
      XCTAssertTrue(actor.isLiftedNow)
      XCTAssertTrue(actor.stateMachine.phase.isMidairLocked)
      XCTAssertEqual(actor.currentPrimaryIntent, physical)
      XCTAssertEqual(view.playbackIdentity?.performanceID, ticket?.performanceID)
      XCTAssertNotEqual(view.playbackIdentity?.resolvedIntent, "plugin.buffer.spit")
      XCTAssertEqual(fx.flightStarts, starts + i + 1)
      try await Task.sleep(for: .milliseconds(600))
      XCTAssertEqual(fx.flightCompletions, ends + i + 1)
      XCTAssertFalse(view.isOverlayActive)
    }
    XCTAssertTrue(module.bellyItems.isEmpty)
    XCTAssertEqual(Set(module.canvasItems.map(\.id)), Set(ids))
    actor.handlePickupDrop(at: .zero)
    XCTAssertNil(actor.activeLiftToken)
  }


  private final class TestAudioDevice: AudioBackendControlling {
    private let inbox = OSAllocatedUnfairLock(initialState: [AudioBackendCommand]())
    func submit(_ command: AudioBackendCommand) { inbox.withLock { $0.append(command) } }

    var preparations: [(AudioDance, AudioBackendReply)] {
      inbox.withLock { commands in commands.compactMap {
        if case .prepare(let track, let reply) = $0 { return (track, reply) }
        return nil
      } }
    }
    var reservations: [(TimeInterval, AudioStartReply)] {
      inbox.withLock { commands in commands.compactMap {
        if case .schedule(_, let time?, let reply) = $0 { return (time, reply) }
        return nil
      } }
    }
  }

  @MainActor private final class Clock {
    var now: TimeInterval = 0
    var timeout: (@MainActor @Sendable () -> Void)?
  }

  private func mvp(_ app: AppRuntimeBootstrap, audio: Bool) throws -> ComposedActorState {
    let pose = try XCTUnwrap(app.kernel.packRegistry.resolvePerformance(
      intentId: "dance.mvp", forFormId: "adult_naiwa", audioAllowed: audio))
    return .init(actorId: pose.actorId, formId: pose.formId, pose: pose, stateRevision: 1,
                 restartsPose: true, oneShotAudioURL: audio ? pose.resolvedAudioURL : nil)
  }

  func testR2_06And07JointStartLateAudioAndMuteKeepAForwardOnlyVisualClock() throws {
    let app = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(app) }
    let state = try mvp(app, audio: true)
    for scenario in ["timeout", "mute", "ready"] {
      let device = TestAudioDevice(), clock = Clock(), held = HeldFrames()
      let player = NativeAudioPlayer(backend: device, now: { clock.now }) { delay, action in
        XCTAssertEqual(delay, 0.180, accuracy: 0.000001)
        clock.timeout = action
      }
      let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
                                actorId: ActorRef.primaryPet.id, scheduler: held,
                                audio: player, hostTime: { clock.now })
      view.apply(state: state)
      let (track, ready) = try XCTUnwrap(device.preparations.first)
      XCTAssertEqual(track.request.performanceID, view.playbackIdentity?.performanceID)
      XCTAssertNil(view.committedBodyFrame)
      if scenario == "timeout" {
        held.drain()
        XCTAssertEqual(view.playbackSession?.stage, .acceptedPending)
        clock.now = 0.180
        try XCTUnwrap(clock.timeout)()
        XCTAssertEqual(view.committedBodyFrame, 0)
        clock.now = 0.181
        ready(.init(started: 0, completed: clock.now, cached: false, succeeded: true))
        XCTAssertTrue(device.reservations.isEmpty)
        XCTAssertEqual(view.playbackSession?.readiness.audioState, .timedOut)
        view.tick(dt: 0.2, blackboard: app.kernel.blackboard)
        held.drain()
        XCTAssertEqual(view.committedBodyFrame, 12)
        continue
      }
      clock.now = 0.1
      ready(.init(started: 0, completed: clock.now, cached: true, succeeded: true))
      XCTAssertTrue(device.reservations.isEmpty)
      held.drain()
      XCTAssertEqual(device.reservations.count, 1)
      let (anchor, start) = try XCTUnwrap(device.reservations.first)
      XCTAssertGreaterThan(anchor, clock.now)
      func sample(_ seq: UInt64, position: Double, playing: Bool) -> AudioClockSnapshot {
        .init(sampleSequence: seq, performanceID: track.request.performanceID, backendGeneration: 1,
              isActuallyPlaying: playing, sampledAudioTime: position, sampledHostTime: clock.now, anchorHostTime: anchor)
      }
      let first = sample(1, position: 0, playing: false)
      track.clock.publish(first)
      start(first)
      XCTAssertNil(view.committedBodyFrame)
      if scenario == "mute" {
        player.isEnabled = false
        XCTAssertTrue(track.clock.isCancelled)
        view.tick(dt: 0.01, blackboard: app.kernel.blackboard)
        XCTAssertEqual(view.committedBodyFrame, 0)
        XCTAssertEqual(view.playbackSession?.readiness.audioState, .muted)
        XCTAssertNil(view.danceAudioTime)
        continue
      }
      clock.now = anchor
      view.tick(dt: 0.02, blackboard: app.kernel.blackboard)
      XCTAssertEqual(view.committedBodyFrame, 0)
      clock.now += 0.5
      track.clock.publish(sample(2, position: 0.5, playing: true))
      view.tick(dt: 0.01, blackboard: app.kernel.blackboard)
      held.drain()
      XCTAssertEqual(view.committedBodyFrame, 30)
      try XCTUnwrap(clock.timeout)()
      track.clock.publish(sample(3, position: 0.25, playing: true))
      view.tick(dt: 0.01, blackboard: app.kernel.blackboard)
      held.drain()
      XCTAssertEqual(view.committedBodyFrame, 30)
      player.isEnabled = false
      view.tick(dt: 0.1, blackboard: app.kernel.blackboard)
      held.drain()
      XCTAssertEqual(view.committedBodyFrame, 36)
      XCTAssertEqual(device.reservations.count, 1)
    }
  }

  func testFiftyDeviceSamplesDriveSixtyDistinctCommittedMVPFrames() throws {
    let app = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(app) }
    let device = TestAudioDevice(), clock = Clock()
    let player = NativeAudioPlayer(backend: device, now: { clock.now })
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
      actorId: ActorRef.primaryPet.id, scheduler: ImmediateFrameDecodeScheduler(),
      audio: player, hostTime: { clock.now })
    view.apply(state: try mvp(app, audio: true))
    let (track, ready) = try XCTUnwrap(device.preparations.first)
    ready(.init(started: 0, completed: 0, cached: true, succeeded: true))
    let (anchor, start) = try XCTUnwrap(device.reservations.first)
    var drift = AppDelegate.PerformanceDrift(fps: 60)
    for tick in 0..<60 {
      clock.now = anchor + Double(tick) / 60
      let sampleIndex = tick * 50 / 60
      let position = Double(sampleIndex) / 50
      let raw = AudioClockSnapshot(sampleSequence: UInt64(sampleIndex + 1), performanceID: track.request.performanceID,
        backendGeneration: 1, isActuallyPlaying: true, sampledAudioTime: position,
        sampledHostTime: anchor + position, anchorHostTime: anchor)
      track.clock.publish(raw)
      if tick == 0 { start(raw) }
      view.tick(dt: 1.0 / 60, blackboard: app.kernel.blackboard)
      let committed = try XCTUnwrap(view.committedBodyFrame)
      XCTAssertEqual(committed, tick)
      let sample = try XCTUnwrap(view.playback.danceAudioSnapshot)
      XCTAssertEqual(sample, raw)
      XCTAssertTrue(drift.record(sample: sample, committedFrame: committed))
    }
    XCTAssertEqual(drift.errors.count, 50)
    XCTAssertLessThan(try XCTUnwrap(drift.percentile95()), 0.05)
  }

  func testProductionQueueRealMVPDecodeAndSilhouetteNeverRunOnMain() async throws {
    let app = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(app) }
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196),
                              actorId: ActorRef.primaryPet.id, scheduler: ConcurrentFrameDecodeScheduler.shared)
    let state = try mvp(app, audio: false)
    let logger = PetPerfLogger.shared
    let sink = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log")
    logger.resetForTesting(logURL: sink)
    defer { try? FileManager.default.removeItem(at: sink) }
    view.apply(state: state)
    XCTAssertEqual(view.playbackSession?.stage, .acceptedPending)
    XCTAssertNil(view.committedBodyFrame)
    for _ in 0..<200 {
      if view.committedBodyFrame == 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(view.committedBodyFrame, 0)
    XCTAssertEqual(view.decodeBucketPx, 384)
    _ = view.currentInteractiveSilhouetteBoundingRect
    for _ in 0..<200 {
      if logger.snapshotStats().backgroundSilhouetteBuilds > 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    for _ in 0..<12 {
      view.tick(dt: 1.0 / 60, blackboard: app.kernel.blackboard)
      _ = view.currentInteractiveSilhouetteBoundingRect
      try await Task.sleep(for: .milliseconds(3))
    }
    let stats = logger.snapshotStats()
    XCTAssertGreaterThan(view.committedBodyFrame ?? -1, 0)
    XCTAssertGreaterThan(stats.decodeMisses, 0)
    XCTAssertGreaterThan(stats.decodeHits, 0)
    XCTAssertGreaterThan(stats.backgroundSilhouetteBuilds, 0)
    XCTAssertEqual(stats.silhouetteBuilds, stats.backgroundSilhouetteBuilds)
    XCTAssertLessThanOrEqual(stats.silhouetteBuilds, 4)
    XCTAssertEqual(stats.mainThreadSilhouetteBuilds, 0)
    XCTAssertEqual(stats.mainColdDecodeCalls, 0)
    XCTAssertEqual(stats.mainAudioHwCalls, 0)
    XCTAssertEqual(stats.mainWindowIPCCalls, 0)
  }

  func testSpitAndCancelledPendingSwallowHaveNoIndependentInwardVortex() throws {
    let app = start()
    defer { stop(app) }
    let view = try pet(app), module = app.bufferModule
    let held = HeldFrames(), fx = ClayBufferFXController.shared
    let starts = fx.flightStarts
    view.setFrameScheduler(held)
    let item = try feed(module)
    XCTAssertEqual(view.playbackSession?.stage, .acceptedPending)
    XCTAssertNil(fx.currentCard)
    XCTAssertNil(view.committedOverlayFrame)
    module.restoreCardFromBelly(itemId: item.id, targetScreenPoint: CGPoint(x: 10, y: 60))
    held.drain()
    XCTAssertEqual(view.playbackIdentity?.resolvedIntent, "plugin.buffer.spit")
    XCTAssertEqual(fx.flightStarts, starts)
    XCTAssertNil(view.committedOverlayFrame)
    try advance(app, by: 71)
    held.drain()
    XCTAssertNil(view.committedOverlayFrame)
    try advance(app, by: 1)
    held.drain()
    XCTAssertEqual(view.committedOverlayFrame, 0)
    XCTAssertEqual(view.lastOverlayChannel, BufferChargeEffects.spit.channel)
    try advance(app, by: 41)
    held.drain()
    XCTAssertEqual(fx.flightStarts, starts)
    try advance(app, by: 1)
    held.drain()
    XCTAssertEqual(fx.flightStarts, starts + 1)
    XCTAssertEqual(fx.lastFlightDirectionForTesting, .fromPet)
    XCTAssertEqual(module.canvasItems.map(\.id), [item.id])
    XCTAssertTrue(module.bellyItems.isEmpty)
  }


  func testLateEarlierFrameAndRevokedPluginDecodeCannotPublish() throws {
    let app = start()
    defer { stop(app) }
    let view = try pet(app), held = HeldFrames(), module = app.bufferModule
    view.setFrameScheduler(held)
    view.apply(state: try mvp(app, audio: false))
    held.drain()
    try advance(app, by: 38)
    try advance(app, by: 1)
    try held.runLast()
    XCTAssertEqual(view.committedBodyFrame, 39)
    held.drain()
    XCTAssertEqual(view.committedBodyFrame, 39)

    _ = try feed(module)
    let old = try XCTUnwrap(view.playbackIdentity)
    XCTAssertEqual(old.resolvedIntent, swallow)
    XCTAssertEqual(view.playbackSession?.stage, .acceptedPending)
    app.capabilityRegistry.setModuleEnabled(buffer, enabled: false)
    app.capabilityRegistry.setModuleEnabled(buffer, enabled: true)
    held.drain()
    XCTAssertNil(view.committedOverlayFrame)
    XCTAssertNil(ClayBufferFXController.shared.currentCard)
    _ = try feed(module, "重装后")
    held.drain()
    let new = try XCTUnwrap(view.playbackIdentity)
    XCTAssertNotEqual(new.ownerActivationID, old.ownerActivationID)
    XCTAssertNotEqual(new.dependentAssetRevision, old.dependentAssetRevision)
    XCTAssertEqual(view.committedBodyFrame, 0)
    try advance(app, by: 36)
    held.drain()
    try advance(app, by: 148)
    held.drain()
    XCTAssertEqual(view.committedBodyFrame, 184)
    XCTAssertTrue(module.patFrames.isEmpty)
    try advance(app, by: 26)
    held.drain()
    XCTAssertEqual(module.patFrames, [206])
  }

  func testStageDriverShutdownRevokesPendingWorkAndRestartsOnlyOnce() throws {
    let app = start()
    defer { stop(app) }
    let view = try pet(app), held = HeldFrames(), actor = app.autonomyController
    view.setFrameScheduler(held)
    actor.triggerManualState("walk.normal", suppressThought: true)
    XCTAssertEqual(app.floatingStage.currentStageTickHzForTesting, 60)
    let old = try XCTUnwrap(view.playbackIdentity)
    actor.stop()
    actor.stop()
    held.drain()
    XCTAssertEqual(app.floatingStage.currentStageTickHzForTesting, 0)
    XCTAssertEqual(view.playbackSession?.stage, .cancelled)
    actor.start()
    held.drain()
    let new = try XCTUnwrap(view.playbackIdentity)
    XCTAssertNotEqual(new.mountGeneration, old.mountGeneration)
    XCTAssertGreaterThan(app.floatingStage.currentStageTickHzForTesting, 0)
    actor.start()
    XCTAssertEqual(view.playbackIdentity, new)
  }

  func testCrossWindowDrawRequestCannotSurviveRemount() throws {
    let app = start(buffer: false)
    defer { stop(app) }
    let view = try pet(app)
    var committed = 0, cancelled = 0
    let token = try XCTUnwrap(view.notifyAfterNextDraw(generation: 11, onDraw: { _ in
      committed += 1
    }, onCancel: { cancelled += 1 }))
    XCTAssertEqual(token.windowNumber, view.window?.windowNumber)
    XCTAssertEqual(token.generation, 11)
    XCTAssertEqual(token.frameIdentity, view.playbackSession?.committedFrame?.identity)
    app.floatingStage.setActive(false)
    app.floatingStage.setActive(true)
    XCTAssertEqual(cancelled, 1)
    XCTAssertEqual(committed, 0)
    XCTAssertNotEqual(view.mountGeneration, token.frameIdentity.mountGeneration)
  }

  func testDiscardedAsynchronousAttachmentDoesNotLeakIntoNextDraft() async throws {
    let app = start()
    defer { stop(app) }
    let module = app.bufferModule
    let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
    try Data("草稿附件".utf8).write(to: input)
    defer { try? FileManager.default.removeItem(at: input) }
    var stagedPath: String?
    await withCheckedContinuation { done in
      let accepted = module.stageAttachments(files: [input], images: [], onFinish: { done.resume() }) {
        stagedPath = $0.first?.path
        return false
      }
      XCTAssertTrue(accepted)
      if !accepted { done.resume() }
    }
    let copy = try XCTUnwrap(stagedPath)
    XCTAssertNotEqual(copy, input.path)
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy))
    XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    XCTAssertTrue(module.canvasItems.isEmpty)
    XCTAssertTrue(module.bellyItems.isEmpty)
  }
}
