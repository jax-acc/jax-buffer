import Foundation
@testable import JaxBufferApp
import PetCore
import XCTest

@MainActor
final class DeclarativeCatalogAndPrivilegeTests: XCTestCase {
  private let files = FileManager.default

  private func temporaryDirectory() throws -> URL {
    let url = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: url) }
    return url.resolvingSymlinksInPath()
  }

  func testWriterAndActionCapsSurviveCatalogOverridesAndWildcardSelfLoops() throws {
    let catalog = AssetRootLocator.defaultCatalog
    for writer in [PetStateWriteSource.autonomousFastBrain, .autonomousSlowBrain, .directPoke] {
      let request = PetStateTransitionRequest(targetIntent: "pose.high_kick", source: writer,
                                              priority: .p1ExplicitUser, reason: "续演")
      XCTAssertEqual(request.priority, writer.defaultPriority)
      XCTAssertEqual(catalog.capped(request).priority, writer.defaultPriority)
      XCTAssertEqual(catalog.capped(request, policy: .init(actionSource: .autonomous,
        priorityCap: .p3Autonomous)).priority, .p3Autonomous)
    }
    let routine = try JSONDecoder().decode(PoseRoutine.self, from: Data("""
      {"actionId":"demo","pool":["pose.kungfu","pose.high_kick"],"followUps":[
        {"intentId":"pose.kungfu","source":"重复"},
        {"intentId":"pose.high_kick","source":"有效后续"}]}
      """.utf8))
    XCTAssertEqual(routine.followUp(after: "pose.kungfu", energy: 80, mood: 80, hasWindow: false)?.intentId,
                   "pose.high_kick")
    XCTAssertEqual(routine.followUp(after: "pose.high_kick", energy: 80, mood: 80, hasWindow: false)?.intentId,
                   "pose.kungfu")
  }

  private func completedPose(
    _ app: AppRuntimeBootstrap, next: String, owner: UUID? = nil,
    policy: PlaybackActionPolicy? = nil, writer: PetStateWriteSource = .autonomousFastBrain
  ) throws -> UInt64 {
    app.kernel.start()
    app.floatingStage.setActive(true)
    let actor = app.autonomyController
    actor.skipsQuickBeatDelayForTesting = true
    let view = try XCTUnwrap(app.floatingStage.primaryActorPanel?.petView)
    view.setFrameScheduler(ImmediateFrameDecodeScheduler())
    let result = actor.transitions.commitPrimaryTransition(
      .init(targetIntent: "pose.kungfu", source: writer, reason: "动作编排"),
      policy: policy, owner: owner, restart: true)
    XCTAssertTrue(result.accepted)
    actor.transitions.replaceFollowUps([(next, "后续", next == "sleep.prone" ? 60 : 0, "喂食菜单")])
    view.tick(dt: 10, blackboard: app.kernel.blackboard)
    XCTAssertEqual(view.playbackSession?.stage, .completed)
    return result.generation
  }

  private func flushCompletion() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }

  func testAutonomousFollowUpPreservesWriterPolicyAndActivationIncludingSleep() async throws {
    for next in ["pose.high_kick", "sleep.prone"] {
      let app = AppRuntimeBootstrap(forDiagnostics: true)
      defer { app.floatingStage.setActive(false); app.stop() }
      let actor = app.autonomyController
      let owner = UUID()
      app.floatingStage.playbackEvents.activate("test.routine", as: owner)
      let policy = PlaybackActionPolicy(actionSource: .autonomous, priorityCap: .p3Autonomous,
                                        protectionOwner: .reminderPerformance)
      let generation = try completedPose(app, next: next, owner: owner, policy: policy)
      await flushCompletion()
      XCTAssertEqual(actor.currentPrimaryIntent, next)
      XCTAssertEqual(actor.stateMachine.transitionGeneration, generation + 1)
      XCTAssertEqual(actor.stateMachine.activeOwnerPriority, .p3Autonomous)
      XCTAssertEqual(actor.transitions.activeAuthority?.writeSource, .autonomousFastBrain)
      XCTAssertEqual(actor.transitions.playbackPolicy, policy)
      XCTAssertEqual(app.floatingStage.primaryActorPanel?.petView.playbackIdentity?.ownerActivationID, owner)
      XCTAssertNil(actor.transitions.userTriggeredPerformanceIntent)
      XCTAssertNil(NativeAudioPlayer.shared.explicitUserAudioIntent)
      if next == "sleep.prone" {
        XCTAssertEqual(actor.activeBehaviorRemainingSeconds, 60)
        XCTAssertTrue(actor.auditLog.contains { $0.detail.contains("自主安静入睡") })
      }
    }
  }

  func testRejectedOrSelfReferencingFollowUpSettlesExactlyOnceWithoutOverwritingReplacement() async throws {
    enum Failure: CaseIterable { case same, focused, inactive, grace, replaced }
    for failure in Failure.allCases {
      let app = AppRuntimeBootstrap(forDiagnostics: true)
      defer { app.floatingStage.setActive(false); app.stop() }
      let actor = app.autonomyController
      let owner = UUID()
      app.floatingStage.playbackEvents.activate("test.routine", as: owner)
      let next = failure == .same ? "pose.kungfu" : "pose.high_kick"
      let generation = try completedPose(app, next: next, owner: owner)
      switch failure {
      case .same: break
      case .focused:
        actor.updateFocusProtectionEnabled(true)
        actor.behavior.isSimulatedFocusLocked = true
      case .inactive:
        app.floatingStage.playbackEvents.activate("test.routine", as: UUID())
      case .grace:
        let afterAnimation = actor.stateMachine.nowMs() + 10_000
        actor.stateMachine.nowMsProvider = { afterAnimation }
        _ = actor.stateMachine.handleDirectInput(.poke)
      case .replaced:
        actor.triggerManualState("walk.normal", suppressThought: true)
      }
      let rejected = actor.stateMachine.arbitrationRejectCount
      await flushCompletion()
      await flushCompletion()
      XCTAssertEqual(actor.currentPrimaryIntent, failure == .replaced ? "walk.normal" : "idle.front", "\(failure)")
      XCTAssertEqual(actor.stateMachine.transitionGeneration, generation + 1, "\(failure)")
      XCTAssertTrue(actor.pendingFollowUpStages.isEmpty)
      if failure == .grace { XCTAssertGreaterThan(actor.stateMachine.arbitrationRejectCount, rejected) }
    }
  }

  func testCancellingDelayedFollowUpSettlesOnlyTheOriginalGeneration() async throws {
    for replace in [false, true] {
      let app = AppRuntimeBootstrap(forDiagnostics: true)
      defer { app.floatingStage.setActive(false); app.stop() }
      let actor = app.autonomyController
      let generation = try completedPose(app, next: "pose.high_kick")
      actor.skipsQuickBeatDelayForTesting = false
      await flushCompletion()
      XCTAssertEqual(actor.stateMachine.transitionGeneration, generation)
      XCTAssertTrue(actor.pendingFollowUpStages.isEmpty)
      actor.transitions.cancelPendingPreludeLaunch()
      if replace { actor.triggerManualState("walk.normal", suppressThought: true) }
      await flushCompletion()
      XCTAssertEqual(actor.currentPrimaryIntent, replace ? "walk.normal" : "idle.front")
      XCTAssertEqual(actor.stateMachine.transitionGeneration, generation + 1)
    }
  }

  func testLiveMenusAudioAndTitlesRetainReviewedOrder() throws {
    let (_, registry) = try bundledBuiltInPack()
    let catalog = try XCTUnwrap(registry.catalog)
    XCTAssertTrue(catalog.diagnostics.isEmpty, "\(catalog.diagnostics)")
    XCTAssertFalse(AssetRootLocator.defaultCatalog.isFallback)
    XCTAssertEqual(BasicDanceCatalog.orderedDances.map(\.0), [
      "dance.world_abandons_me", "dance.synchronized_crew", "dance.social_shuffle", "dance.kpop_sync",
      "dance.shadow_flow", "dance.mvp", "dance.victory",
    ])
    XCTAssertEqual(BasicDanceCatalog.orderedDances.map(\.1), ["世界抛弃我", "齐舞", "社会摇", "K-pop 齐舞", "影流之舞", "MVP 舞", "胜利之舞"])
    XCTAssertEqual(BasicDanceCatalog.extraMusicalIntents, ["dance.hip", "action.rain_walk", "emotion.laugh"])
    XCTAssertEqual(BasicDanceCatalog.performanceIDs.count, 8)
    XCTAssertFalse(BasicDanceCatalog.isMusicalIntent(BasicDanceCatalog.water))
    for item in catalog.intents {
      XCTAssertEqual(PetAutonomyController.intentTitle(item.intentId), item.title)
      XCTAssertEqual(BasicDanceCatalog.isMusicalIntent(item.intentId), item.audioSync != nil)
      if let audio = item.audioSync {
        XCTAssertNotNil(registry.resolveAudioURL(forKey: audio.audioKey))
        XCTAssertEqual(audio.samplesPerFrame, audio.mode == .audioClocked ? 800 : nil)
      }
    }
    XCTAssertEqual(PetAutonomyController.intentTitle("plugin.buffer.swallow"), "吞卡入肚")
    XCTAssertEqual(PetAutonomyController.intentTitle("plugin.buffer.spit"), "噗地吐卡")
    XCTAssertEqual(PetAutonomyController.intentTitle("missing.intent"), "missing.intent")
    XCTAssertEqual(PetAutonomyController.intentTitle("pose.typing_work"), "赛博敲键盘")
    XCTAssertEqual(NaiwaExpansionPoseCatalog.orderedPoses.last?.title, "陪我敲键盘")
    XCTAssertFalse(NaiwaExpansionPoseCatalog.isPlayable("pose.typing_work", in: registry, formId: "adult_naiwa"))
    XCTAssertEqual(NaiwaExpansionPoseCatalog.pokeCounterIntents, [
      "pose.defiance", "pose.finger_wag", "pose.arms_crossed", "pose.kungfu", "pose.battle_stance",
      "pose.high_kick", "pose.shadow_box", "pose.green_gloves",
    ])
  }

  func testAllThirtySixStagesAndCustomLineSemantics() throws {
    let baseline: [(String, [Int], [Double], Double)] = [
      ("pose.chin_rest_stand", [62, 162, 257], [1.55, 0.9, 1.5], 0.95),
      ("pose.chin_rest_squat", [78, 215, 324], [1.55, 0.92, 1.48], 1.15),
      ("pose.chin_rest_prone", [65, 170, 257], [1.5, 0.88, 1.45], 1.2),
      ("pose.cheek_rest", [68, 182, 267], [1.42, 0.86, 1.42], 1.05),
      ("pose.kungfu", [72, 188, 297], [1.72, 1, 1.55], 0.9),
      ("pose.battle_stance", [66, 192, 297], [1.8, 1.04, 1.55], 0.85),
      ("pose.high_kick", [62, 145, 292], [1.65, 2.1, 1.48], 0.7),
      ("pose.shadow_box", [70, 218, 317], [1.6, 1.92, 1.48], 0.55),
      ("pose.green_gloves", [78, 195, 307], [1.6, 1.48, 1.55], 0.85),
      ("pose.defiance", [64, 182, 282], [1.72, 0.92, 1.75], 1.1),
      ("pose.finger_wag", [60, 176, 272], [1.65, 1.15, 1.6], 0.9),
      ("pose.arms_crossed", [66, 196, 297], [1.6, 0.85, 1.48], 1.2),
    ]
    XCTAssertEqual(NaiwaExpansionPoseCatalog.orderedPoses.map(\.id), baseline.map(\.0) + ["pose.typing_work"])
    for (id, ends, speeds, hold) in baseline {
      let pose = try XCTUnwrap(AssetRootLocator.defaultCatalog.choreographies[id])
      let value = try XCTUnwrap(NaiwaPoseChoreographyCatalog.choreography(for: id))
      XCTAssertEqual(value.stages.map(\.id), ["entry", "peak", "exit"])
      XCTAssertEqual(value.stages.map(\.startFrame), [0, ends[0] + 1, ends[1] + 1])
      XCTAssertEqual(value.stages.map(\.endFrame), ends)
      XCTAssertEqual(value.stages.map(\.speedMultiplier), speeds)
      XCTAssertEqual(value.stages.map(\.holdAtEndSeconds), [0, hold, 0])
      for (stage, spec) in zip(value.stages, pose.stages) {
        XCTAssertTrue(spec.lines.contains(try XCTUnwrap(stage.bubbleText)))
        XCTAssertEqual(stage.bubbleDuration, spec.bubbleDuration)
        XCTAssertEqual(stage.jellyImpulse, spec.jellyImpulse)
        XCTAssertEqual(stage.foleyCue?.rawValue, spec.foleyCue?.rawValue)
        if let mood = spec.mood { XCTAssertEqual(stage.bubbleStyle, .thought(mood: try XCTUnwrap(PetThoughtMood(rawValue: mood.rawValue)))) }
      }
      let custom = try XCTUnwrap(NaiwaPoseChoreographyCatalog.choreography(for: id, customEntryLine: "甲", customPeakLine: "乙"))
      XCTAssertEqual(custom.stages.prefix(2).compactMap(\.bubbleText), ["甲", "乙"])
      XCTAssertNotEqual(value.stages.last?.bubbleText, custom.stages.last?.bubbleText)
    }
    XCTAssertNil(NaiwaPoseChoreographyCatalog.choreography(for: "pose.typing_work"))
    XCTAssertNil(NaiwaPoseChoreographyCatalog.choreography(for: "idle.front"))
  }

  func testThinkingCadenceKeywordPriorityAndPoseChainThresholds() throws {
    let catalog = AssetRootLocator.defaultCatalog
    XCTAssertEqual(catalog.thinking.minimumSeconds, 1.35)
    XCTAssertEqual(catalog.thinking.stepSeconds, 3.8)
    XCTAssertEqual(catalog.thinking.initialDuration, 16)
    XCTAssertEqual(catalog.thinking.rollingDuration, 12)
    let beats = NaiwaThinkingTheater.makeBeatSequence(for: "  DANCE 代码  ", seed: -12)
    XCTAssertEqual(beats.map(\.mood), [.music, .thinking, .laugh, .thinking])
    XCTAssertEqual(beats.map(\.text), [
      "行吧…既然是你开口，那就稍微放飞一下…", "刚才那句太像客套话了，撕掉重写，要真诚一点…",
      "刚才那版太正经了，偷偷加一点点奶蛙私货…", "深呼吸…好，就决定发这一版绝不改了…",
    ])
    let warm = try XCTUnwrap(catalog.routines["pose.martial_warmup"])
    XCTAssertEqual(warm.followUp(after: "pose.kungfu", energy: 72, mood: 68, hasWindow: false)?.intentId, "pose.high_kick")
    XCTAssertEqual(warm.followUp(after: "pose.green_gloves", energy: 72, mood: 68, hasWindow: true)?.intentId, "pose.shadow_box")
    XCTAssertNil(warm.followUp(after: "pose.kungfu", energy: 71, mood: 68, hasWindow: false))
    XCTAssertNil(warm.followUp(after: "pose.kungfu", energy: 72, mood: 67, hasWindow: false))
    let rest = try XCTUnwrap(catalog.routines["pose.chin_rest_companion"])
    XCTAssertEqual(rest.followUp(after: "pose.cheek_rest", energy: 42, mood: 40, hasWindow: false)?.intentId, "sleep.prone")
    XCTAssertNil(rest.followUp(after: "pose.cheek_rest", energy: 42, mood: 40, hasWindow: true))
    XCTAssertNil(rest.followUp(after: "pose.cheek_rest", energy: 43, mood: 40, hasWindow: false))
  }

  func testCorruptAndAbsentCatalogFallbackPreservesBasePackButNeverUsesExternalAssets() throws {
    let original = try AssetRootLocator.current.get()
    let bundle = try temporaryDirectory().appendingPathComponent("Fixture.app")
    let resources = bundle.appendingPathComponent("Contents/Resources")
    let assets = resources.appendingPathComponent("assets", isDirectory: true)
    try files.createDirectory(at: resources, withIntermediateDirectories: true)
    try files.copyItem(at: original.root, to: assets)
    for (i, name) in CatalogLoader.filenames.enumerated() {
      let url = assets.appendingPathComponent("packs/builtin/default_naiwa/" + name)
      let bytes = try Data(contentsOf: url)
      try files.removeItem(at: url)
      if i == 1 { try Data("{".utf8).write(to: url) }
      if i == 2 { try (bytes + Data(" ".utf8)).write(to: url) } // parseable but unverified
      let local = try AssetRootLocator.locate(bundleURL: bundle, resourceURL: resources,
        packageRoot: AssetRootLocator.sourcePackageRoot, environment: ["JAX_BUFFER_ASSETS_DIR": original.root.path])
      XCTAssertEqual(local.root, assets)
      XCTAssertTrue(local.catalog.isFallback)
      XCTAssertTrue(local.catalog.diagnostics.joined().contains(name))
      let registry = PackRegistry()
      registry.verifyBuiltinCatalog = local.verifyCatalog
      registry.registerPackDirectory(local.builtInPack, layer: .builtIn)
      let fallback = try XCTUnwrap(registry.catalog)
      XCTAssertTrue(fallback.isFallback)
      XCTAssertEqual(fallback.independentAI, ["idle.front"])
      XCTAssertTrue(fallback.choreographies.isEmpty)
      XCTAssertFalse(fallback.thinking.beats(for: "hi", seed: .min).isEmpty)
      for id in ["idle.front", "fidget.wink", "emotion.happy"] {
        XCTAssertEqual(registry.resolvePerformance(intentId: id, forFormId: "adult_naiwa", audioAllowed: false)?.resolvedIntent, id)
      }
      try bytes.write(to: url)
      registry.reloadAll()
      XCTAssertEqual(registry.catalog?.choreographies.count, 12)
    }
  }

  func testMountedPluginCannotGrantAIOrP0OrSurviveRollback() throws {
    let (_, registry) = try bundledBuiltInPack()
    let root = try temporaryDirectory()
    let plugin = root.appendingPathComponent("plugin")
    try files.copyItem(at: AssetRootLocator.current.get().plugins.appendingPathComponent("buffer_charge"), to: plugin)
    let overlay = """
    {"schemaVersion":1,"intents":[
      {"intentId":"plugin.buffer.spit","title":"临时吐卡","group":"other","priorityCap":0},
      {"intentId":"fidget.wink","title":"插件眨眼","group":"other","priorityCap":0}
    ],"independentAI":["plugin.buffer.spit","pose.kungfu","pickup.fall","action.offer_water"],
      "directChatExtras":["pickup.flail","plugin.buffer.spit"]}
    """
    try Data(overlay.utf8).write(to: plugin.appendingPathComponent("intent_catalog.json"))
    XCTAssertTrue(registry.registerPluginPack(moduleId: "fixture", directory: plugin))
    let mounted = try XCTUnwrap(registry.catalog)
    XCTAssertFalse(mounted.isFallback, "\(mounted.diagnostics)")
    XCTAssertEqual(mounted.title(for: "plugin.buffer.spit"), "临时吐卡")
    XCTAssertEqual(mounted.title(for: "fidget.wink"), "插件眨眼")
    XCTAssertEqual(mounted.priority(for: "plugin.buffer.spit", source: .explicitMenu), .p3Autonomous)
    XCTAssertEqual(mounted.independentAI, NaiwaBrainActionWhitelist.allowedActionIds)
    for id in ["plugin.buffer.spit", "pickup.fall", "pickup.flail", "pose.kungfu", "action.offer_water"] {
      XCTAssertEqual(mounted.allowedAIAction(id, directChat: false), "idle.front")
    }
    XCTAssertEqual(mounted.allowedAIAction("pose.kungfu", directChat: true), "pose.kungfu")
    XCTAssertEqual(mounted.allowedAIAction("plugin.buffer.spit", directChat: true), "idle.front")
    let user = root.appendingPathComponent("user")
    try files.createDirectory(at: user, withIntermediateDirectories: true)
    try Data(#"{"schemaVersion":1,"packId":"test.override","displayName":"Override"}"#.utf8)
      .write(to: user.appendingPathComponent("pack.json"))
    let document = user.appendingPathComponent("intent_catalog.json")
    try Data(#"{"schemaVersion":1,"intents":[{"intentId":"plugin.buffer.spit","title":"覆盖","group":"other","priorityCap":2}]}"#.utf8)
      .write(to: document)
    registry.registerPackDirectory(user, layer: .userOverride)
    XCTAssertEqual(registry.catalog?.title(for: "plugin.buffer.spit"), "覆盖")
    registry.unregisterPluginPack(moduleId: "fixture")
    for rollback in [false, true] {
      if rollback {
        try Data("{".utf8).write(to: document)
        registry.reloadAll()
      }
      let restored = try XCTUnwrap(registry.catalog)
      XCTAssertFalse(restored.isFallback)
      XCTAssertEqual(restored.title(for: "plugin.buffer.spit"), "plugin.buffer.spit")
      XCTAssertEqual(restored.title(for: "fidget.wink"), "得意眨眼")
      XCTAssertFalse(restored.intents.contains { $0.intentId.hasPrefix("plugin.") })
      XCTAssertFalse(restored.diagnostics.isEmpty)
      XCTAssertFalse(registry.isPluginPackMounted(moduleId: "fixture"))
    }
  }
}
