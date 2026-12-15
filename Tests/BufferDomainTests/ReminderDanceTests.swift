import AppKit
import AVFoundation
import Foundation
import PetCore
import XCTest
@testable import JaxBufferApp

@MainActor
final class ReminderDanceTests: XCTestCase {
  private let formId = "adult_naiwa"
  private let dance = "dance.victory"

  func testBundledDancesUseMatchingNativeAudioAndIndependentFrames() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    let registry = runtime.kernel.packRegistry
    let counts = [1064, 1315, 691, 1744, 1228, 607, 844]
    XCTAssertEqual(BasicDanceCatalog.playableIntents(in: registry, formId: formId), Set(BasicDanceCatalog.titles.keys))
    XCTAssertEqual(BasicDanceCatalog.orderedDances.count, counts.count)
    for ((id, _), count) in zip(BasicDanceCatalog.orderedDances, counts) {
      let performance = try XCTUnwrap(registry.resolvePerformance(intentId: id, forFormId: formId, audioAllowed: true))
      let recipe = performance.recipe
      XCTAssertEqual(recipe.frameRate, 60)
      XCTAssertEqual(recipe.clipFrameCount, count)
      XCTAssertEqual(recipe.audioKey, id)
      XCTAssertFalse(recipe.looping)
      let asset = try XCTUnwrap(recipe.clipAsset)
      let url = try XCTUnwrap(registry.resolveNonPluginVisualURL(named: asset))
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url))
      XCTAssertTrue(clip.isFastRandomAccess)
      XCTAssertEqual(clip.frameCount, count)
      let expectedDim = (id == "dance.mvp") ? 768 : 384
      XCTAssertEqual(clip.pixelWidth, expectedDim)
      XCTAssertEqual(clip.pixelHeight, expectedDim)
      XCTAssertNotNil(clip.decodeCGImage(at: count / 2))
      let audio = try AVAudioFile(forReading: XCTUnwrap(performance.resolvedAudioURL))
      XCTAssertEqual(audio.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatAppleLossless)
      XCTAssertEqual(audio.fileFormat.channelCount, 2)
      XCTAssertEqual(audio.fileFormat.sampleRate, 48000)
      XCTAssertEqual(audio.length, Int64(count * 800))
      XCTAssertNil(registry.resolvePerformance(intentId: id, forFormId: formId, audioAllowed: false)?.resolvedAudioURL)
    }
  }

  func testWaterRotatesOncePerPlaybackAndKeepsSingleClock() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    runtime.floatingStage.setActive(true)
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    let cups: [String?] = [nil, "offer_water_green.webp", "offer_water_tongue.webp", "offer_water_brown.webp", nil]
    let idle = view.computeCanonicalSpriteGeometry(for: NSImage(size: .init(width: 768, height: 768)), rig: nil)
    let water = view.computeCanonicalSpriteGeometry(for: NSImage(size: .init(width: 576, height: 384)), rig: nil)
    XCTAssertGreaterThan(idle.height, 0)
    XCTAssertEqual(water.height, idle.height, accuracy: 0.001)
    XCTAssertEqual(water.baselineLift, idle.baselineLift, accuracy: 0.001)
    for cup in cups {
      runtime.autonomyController.triggerManualState(BasicDanceCatalog.water, suppressThought: true)
      XCTAssertEqual(view.playbackTelemetry.intentId, BasicDanceCatalog.water)
      XCTAssertEqual(view.activeVariantPatchName, cup)
      XCTAssertEqual(view.playbackTelemetry.frameCount, 840)
      XCTAssertTrue(view.playbackTelemetry.queuedLabels.isEmpty)
      tick(view, 45, in: runtime)
      XCTAssertEqual(view.activeVariantPatchName, cup)
      XCTAssertNil(view.danceAudioTime)
      runtime.autonomyController.triggerManualState("idle.front", suppressThought: true)
    }
  }

  func testScheduledWaterDeliversCupBeforeCard() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    module.updateInterval(id: "preset.water", minutes: 1)
    runtime.scheduler.stepTick(dt: 60, hidIdleSeconds: 0)
    module.advanceDelivery()
    XCTAssertEqual(view.playbackTelemetry.intentId, BasicDanceCatalog.water)
    XCTAssertEqual(view.playbackTelemetry.frameCount, 840)
    XCTAssertEqual(view.playbackTelemetry.fps, 60)
    XCTAssertNil(view.danceAudioTime)
    XCTAssertEqual(runtime.floatingStage.currentStageTickHzForTesting, 60)
    // Before frame 180 (~3s landing with heavy mug), neither holding thought nor card should appear.
    tick(view, 170, in: runtime)
    XCTAssertNil(runtime.floatingStage.lastShownBubbleText)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    // Right around frame 180, Naiwa lands holding the heavy cup and pops a lightweight overhead thought cloud.
    tick(view, 15, in: runtime)
    XCTAssertNotNil(runtime.floatingStage.lastShownBubbleText)
    XCTAssertEqual(runtime.floatingStage.lastShownBubbleStyle, .thought(mood: .curious))
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    // Complete remaining frames through 839 before the reminder card appears.
    tick(view, 654, in: runtime)
    module.advanceDelivery()
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    tick(view, 2, in: runtime)
    await flushRenderCallbacks()
    module.advanceDelivery()
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.kind, .water)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, "idle.front")
    XCTAssertLessThan(runtime.floatingStage.currentStageTickHzForTesting, 60)
  }

  func testManualMutedDanceCanBeInterruptedWithoutLosingItsClock() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    runtime.settingsStore.update { $0.petPresentation.audioEnabled = false }
    runtime.floatingStage.setActive(true)
    runtime.autonomyController.triggerManualState(dance, suppressThought: true)
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    XCTAssertNil(view.danceAudioTime)
    view.tick(dt: 0.25, blackboard: runtime.kernel.blackboard)
    XCTAssertEqual(view.playbackTelemetry.frameIndex, 15)
    runtime.autonomyController.triggerManualState("idle.front", suppressThought: true)
    XCTAssertEqual(view.playbackTelemetry.intentId, "idle.front")
    XCTAssertNil(view.danceAudioTime)
  }

  func testCatalogRequiresInstalledIndependentBasePose() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    try installDanceFixture(in: runtime, usable: true)
    let registry = runtime.kernel.packRegistry
    XCTAssertEqual(BasicDanceCatalog.playableIntents(in: registry, formId: formId), [dance])
    XCTAssertEqual(PetAutonomyController.intentTitle("dance.social_shuffle"), "社会摇")
    XCTAssertEqual(PetAutonomyController.intentTitle("dance.shadow_flow"), "影流之舞")
    XCTAssertEqual(PetAutonomyController.intentTitle(dance), "胜利之舞")
    XCTAssertTrue(BasicDanceCatalog.playableIntents(in: registry, formId: "milk_egg").isEmpty)
    let inspector = PetInspectorModel(kernel: runtime.kernel, floatingStage: runtime.floatingStage,
      autonomyController: runtime.autonomyController)
    XCTAssertEqual(inspector.availableIntentIds.intersection(BasicDanceCatalog.titles.keys), [dance])

    try installDanceFixture(in: runtime, usable: false)
    XCTAssertTrue(BasicDanceCatalog.playableIntents(in: registry, formId: formId).isEmpty)
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let pluginOnly = PerformanceRecipe(intentId: dance, clipAsset: "clips/rain_walk.webp", frameRate: 60)
    let otherRegistry = PackRegistry()
    let form = FormManifest(formId: formId, displayName: "测试形态", defaultIntentId: dance, intents: [dance: pluginOnly])
    otherRegistry.registerInMemoryPluginPack(moduleId: "test.dance", manifest: .init(packId: "test.dance",
      displayName: "测试扩展", forms: [formId: form]), rootDirectory: root)
    XCTAssertNotNil(otherRegistry.forms[formId]?.intents[dance])
    XCTAssertFalse(BasicDanceCatalog.isPlayable(dance, in: otherRegistry, formId: formId))
  }

  func testReminderWaitsForRealFramesAndExitBeforeShowingItsOwnRule() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    module.updateInterval(id: "preset.water", minutes: 1)
    module.updateInterval(id: "preset.stretch", minutes: 1)
    runtime.scheduler.stepTick(dt: 60, hidIdleSeconds: 0)
    module.advanceDelivery()
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, dance)
    XCTAssertEqual(module.deliveryCoordinator.pendingRuleIds, ["preset.water"])
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)

    let firstClipFrames = view.playbackTelemetry.frameCount
    tick(view, firstClipFrames + 2, in: runtime)
    await flushRenderCallbacks()
    module.advanceDelivery()
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, dance)

    tick(view, view.playbackTelemetry.frameCount + 2, in: runtime)
    await flushRenderCallbacks()
    module.advanceDelivery()
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, "idle.front")
    XCTAssertGreaterThan(view.remainingTransitionMs, 0)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)

    tick(view, view.playbackTelemetry.frameCount + 2, in: runtime)
    module.advanceDelivery()
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    let displayed = try XCTUnwrap(module.deliveryCoordinator.foreground)
    XCTAssertEqual(displayed.items.map(\.rule.id), ["preset.stretch"])
    XCTAssertEqual(displayed.message, module.rules.first { $0.id == "preset.stretch" }?.message)
    XCTAssertEqual(module.deliveryCoordinator.pendingRuleIds, ["preset.water"])

    module.checkInFromDashboard(displayed.items[0].rule)
    module.advanceDelivery()
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, BasicDanceCatalog.water)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.map(\.rule.id), ["preset.water"])
  }

  func testManualDanceAndStaleCallbackCannotPresentReminder() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    let autonomy = runtime.autonomyController
    XCTAssertFalse(runtime.reminderModule.isActive)
    autonomy.triggerManualState(dance, suppressThought: true)
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    XCTAssertEqual(autonomy.currentPrimaryIntent, dance)
    tick(view, 460, in: runtime)
    await flushRenderCallbacks()
    XCTAssertEqual(autonomy.currentPrimaryIntent, "idle.front")
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)

    tick(view, 220, in: runtime)
    autonomy.triggerManualState(dance, suppressThought: true)
    let staleGeneration = autonomy.stateMachine.transitionGeneration
    autonomy.triggerManualState("idle.front", suppressThought: true)
    tick(view, 220, in: runtime)
    autonomy.triggerManualState(dance, suppressThought: true)
    runtime.floatingStage.onPrimaryOneShotFinished?(staleGeneration, dance)
    XCTAssertEqual(autonomy.currentPrimaryIntent, dance)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
  }

  func testInterruptedDanceRestartsBeforeShowingReminder() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let autonomy = runtime.autonomyController
    var animationClock = CoreClock.nowMs()
    autonomy.stateMachine.nowMsProvider = { animationClock }
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    module.triggerRuleTestNow(id: "preset.water")
    let interrupted = autonomy.stateMachine.transitionGeneration
    tick(view, 10, in: runtime)
    autonomy.triggerManualState("idle.front", suppressThought: true)
    module.advanceDelivery()
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    tick(view, 220, in: runtime)
    animationClock += 2_000
    module.advanceDelivery()
    XCTAssertEqual(autonomy.currentPrimaryIntent, BasicDanceCatalog.water)
    XCTAssertGreaterThan(autonomy.stateMachine.transitionGeneration, interrupted)
    XCTAssertEqual(view.playbackTelemetry.frameIndex, 0)
    runtime.floatingStage.onPrimaryOneShotFinished?(interrupted, BasicDanceCatalog.water)
    module.advanceDelivery()
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    await finishDance(in: runtime, view: view)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, "preset.water")
    XCTAssertEqual(autonomy.currentPrimaryIntent, "idle.front")
  }

  func testDisablingPluginDuringDanceClearsDeliveryAndLeavesManualDanceAvailable() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let autonomy = runtime.autonomyController
    let id = CapabilityModuleId.wellnessReminder
    module.addCustomCountdown(title: "交材料", minutes: 1, urgency: "strict")
    let rule = try XCTUnwrap(module.rules.first { !$0.isPreset })
    runtime.scheduler.stepTick(dt: 1, nowDate: Date().addingTimeInterval(61), hidIdleSeconds: 0)
    module.advanceDelivery()
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, rule.id)
    XCTAssertEqual(autonomy.currentPrimaryIntent, dance)
    let inFlight = autonomy.stateMachine.transitionGeneration
    runtime.capabilityRegistry.setModuleEnabled(id, enabled: false)
    XCTAssertEqual(autonomy.currentPrimaryIntent, "idle.front")
    runtime.floatingStage.onPrimaryOneShotFinished?(inFlight, dance)
    module.advanceDelivery()
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    XCTAssertNil(module.deliveryCoordinator.foreground)
    XCTAssertEqual(module.deliveryCoordinator.pendingCount, 0)
    autonomy.triggerManualState(dance, suppressThought: true)
    XCTAssertEqual(autonomy.currentPrimaryIntent, dance)
  }

  func testSleepDuringDanceRequiresFullReplayOnWake() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    module.triggerRuleTestNow(id: "preset.eyes")
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, dance)
    tick(view, 10, in: runtime)
    module.handleSystemWillSleep()
    runtime.floatingStage.setSuspendedForSystemSleep(true)
    XCTAssertEqual(module.deliveryCoordinator.pendingRuleIds, ["preset.eyes"])
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)

    runtime.floatingStage.setSuspendedForSystemSleep(false)
    tick(view, 220, in: runtime)
    module.handleSystemDidWake()
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, dance)
    XCTAssertEqual(view.playbackTelemetry.frameIndex, 0)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    await finishDance(in: runtime, view: view)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, "preset.eyes")
  }

  func testSleepAfterFinalFramePreservesCompletionBeforeNaturalReturn() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    module.triggerRuleTestNow(id: "preset.eyes")
    tick(view, 460, in: runtime)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    module.handleSystemWillSleep()
    runtime.floatingStage.setSuspendedForSystemSleep(true)
    await flushRenderCallbacks()
    runtime.floatingStage.setSuspendedForSystemSleep(false)
    tick(view, 220, in: runtime)
    let beforeWake = runtime.autonomyController.stateMachine.transitionGeneration
    module.handleSystemDidWake()
    XCTAssertEqual(runtime.autonomyController.stateMachine.transitionGeneration, beforeWake)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, "preset.eyes")
  }

  func testStrictCustomAndPreviewWaitThroughAnOverlayOpportunity() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let autonomy = runtime.autonomyController
    var animationClock = CoreClock.nowMs()
    autonomy.stateMachine.nowMsProvider = { animationClock }
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    autonomy.triggerManualState("walk.strut", holdSeconds: 60, suppressThought: true)
    XCTAssertEqual(autonomy.currentPrimaryIntent, "walk.strut")
    tick(view, 220, in: runtime)

    module.triggerRuleTestNow(id: "preset.eyes")
    module.addCustomCountdown(title: "交材料", minutes: 1, urgency: "strict")
    let custom = try XCTUnwrap(module.rules.first { !$0.isPreset })
    runtime.scheduler.stepTick(dt: 1, nowDate: Date().addingTimeInterval(61), hidIdleSeconds: 0)
    module.advanceDelivery()
    XCTAssertEqual(module.deliveryCoordinator.pendingRuleIds, [custom.id, "preset.eyes"])
    XCTAssertEqual(autonomy.currentPrimaryIntent, "walk.strut")
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)

    autonomy.triggerManualState("idle.front", suppressThought: true)
    tick(view, 220, in: runtime)
    animationClock += 2_000
    let settledAt = Date()
    module.advanceDelivery(at: settledAt)
    XCTAssertEqual(autonomy.currentPrimaryIntent, dance)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    await finishDance(in: runtime, view: view)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .strictReminder)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, custom.id)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.message, custom.message)
    module.checkInFromDashboard(custom)
    module.advanceDelivery(at: settledAt.addingTimeInterval(2))
    XCTAssertEqual(autonomy.currentPrimaryIntent, dance)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    await finishDance(in: runtime, view: view)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, "preset.eyes")
  }

  func testProtectionAfterFinalFrameDefersCardWithoutReplayingDance() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    module.triggerRuleTestNow(id: "preset.eyes")
    tick(view, 460, in: runtime)
    runtime.capabilityContext.isMiniGameSessionActive = true
    await flushRenderCallbacks()
    tick(view, 220, in: runtime)
    runtime.capabilityContext.notifyMiniGameRoundEnded()
    module.advanceDelivery(at: Date().addingTimeInterval(4))
    XCTAssertEqual(module.deliveryCoordinator.pendingRuleIds, ["preset.eyes"])
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)

    let afterDance = runtime.autonomyController.stateMachine.transitionGeneration
    runtime.capabilityContext.isMiniGameSessionActive = false
    module.advanceDelivery(at: Date().addingTimeInterval(4))
    XCTAssertEqual(runtime.autonomyController.stateMachine.transitionGeneration, afterDance)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(module.deliveryCoordinator.foreground?.items.first?.rule.id, "preset.eyes")
  }

  func testExpiryDuringDanceDropsReminder() async throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: true)
    enableReminders(in: runtime)
    let module = runtime.reminderModule
    let now = Date()
    let rule = try XCTUnwrap(module.rules.first { $0.id == "preset.water" })
    module.deliveryCoordinator.enqueue(.init(rule: rule, expiresAt: now.addingTimeInterval(30), manualPreview: true))
    module.advanceDelivery(at: now)
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, BasicDanceCatalog.water)
    module.advanceDelivery(at: now.addingTimeInterval(31))
    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    await finishDance(in: runtime, view: view)
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .none)
    XCTAssertNil(module.deliveryCoordinator.foreground)
    XCTAssertEqual(module.deliveryCoordinator.pendingCount, 0)
  }

  func testEmptyLibraryShowsReminderImmediately() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { stop(runtime) }
    try installDanceFixture(in: runtime, usable: false)
    enableReminders(in: runtime)
    runtime.reminderModule.triggerRuleTestNow(id: "preset.eyes")
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, "idle.front")
    XCTAssertEqual(PetChoiceBubbleController.shared.activeCardKind, .gentleReminder)
    XCTAssertEqual(runtime.reminderModule.deliveryCoordinator.foreground?.items.first?.rule.id, "preset.eyes")
  }

  private func installDanceFixture(in runtime: AppRuntimeBootstrap, usable: Bool) throws {
    let root = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let registry = runtime.kernel.packRegistry
    let idle = try XCTUnwrap(registry.forms[formId]?.intents["idle.front"])
    let realClip = "clips/rain_walk.webp"
    let missing = "clips/no-test-file.webp"
    var recipes = Dictionary(uniqueKeysWithValues: BasicDanceCatalog.titles.keys.map { intent in
      (intent, PerformanceRecipe(intentId: intent, clipAssets: [realClip, missing], frameRate: 60))
    })
    recipes[idle.intentId] = idle
    if usable {
      recipes[dance] = .init(intentId: dance, clipAssets: [realClip, realClip], frameRate: 60)
      recipes["dance.mvp"] = .init(intentId: "dance.mvp", clipAsset: realClip, frameRate: 60, looping: true)
    }
    let exit = PoseTransitionSpec(fromIntent: dance, toIntent: "idle.front", frameRate: 60,
      segments: [TransitionSegmentSpec(label: "收势", clipAsset: "clips/t_idle_to_happy.webp", reversed: true, frameRate: 60)])
    let form = FormManifest(formId: formId, displayName: "测试形态", defaultIntentId: idle.intentId,
      intents: recipes, transitions: [exit])
    registry.registerInMemoryPack(.init(packId: "test.dances", displayName: "运行时测试", forms: [formId: form]),
      layer: .userOverride, rootDirectory: root)
  }

  private func enableReminders(in runtime: AppRuntimeBootstrap) {
    runtime.floatingStage.setActive(true)
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: true)
  }

  private func stop(_ runtime: AppRuntimeBootstrap) {
    runtime.stop()
    runtime.floatingStage.setActive(false)
    PetChoiceBubbleController.shared.dismissReminderCard()
  }

  private func tick(_ view: LayeredPetView, _ frames: Int, in runtime: AppRuntimeBootstrap) {
    for _ in 0..<frames { view.tick(dt: 1.0 / 60, blackboard: runtime.kernel.blackboard) }
  }

  private func flushRenderCallbacks() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }

  private func finishDance(in runtime: AppRuntimeBootstrap, view: LayeredPetView) async {
    // Dance fixtures can chain multiple clips, while water has one longer segment.
    for _ in 0...view.playbackTelemetry.queuedLabels.count {
      let state = view.playbackTelemetry
      tick(view, state.frameCount - state.frameIndex + 1, in: runtime)
    }
    await flushRenderCallbacks()
    tick(view, 220, in: runtime)
    runtime.reminderModule.advanceDelivery()
  }
}
