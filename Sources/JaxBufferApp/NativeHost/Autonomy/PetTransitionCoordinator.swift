import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain

struct PerformanceBubbleCue {
  let intent: String
  let owner: String
  let frame: Int
  let dialogueKey: String
  let fallbackLines: [String]
}

/// Owns arbitration, transition generations, queues and completion. Stale callbacks cannot finish a replacement.
@MainActor
@Observable
final class PetTransitionCoordinator {
  private unowned let facade: PetAutonomyController

  init(facade: PetAutonomyController) { self.facade = facade }

  func connectStageCallbacks() {
    let floatingStage = facade.floatingStage
    floatingStage.onPrimaryTransitionProgress = { [weak self] generation, remainingMs in
      self?.stateMachine.reportTransitionProgress(generation: generation, remainingMs: remainingMs)
    }
    floatingStage.onPrimaryEnterCompleted = { [weak self] generation, intentId in
      self?.stateMachine.reportEnterSegmentCompleted(generation: generation, intentId: intentId)
    }
    floatingStage.onPrimaryExitCompleted = { [weak self] generation, targetIntent in
      self?.handleAuthoritativeExitCompleted(generation: generation, targetIntent: targetIntent)
    }
    floatingStage.onPrimaryStageDeactivatedOrSuspended = { [weak self] in
      self?.handleStageDeactivatedOrSuspended()
    }
  }

  func admitInput(_ input: PetPhysicalInput, nowMs: Int64) -> PetEngineDirective {
    stateMachine.handleDirectInput(input, isInHeadPetChoreography: facade.floatingStage.isPrimaryInAnyChoreography,
                                  nowMs: nowMs)
  }

  func commitLanding(intent: String, reason: String, nowMs: Int64) {
    _ = facade.kernel.transitionPrimaryActor(toIntent: intent, reason: reason)
    let remaining = waitsForTransitionQueueBeforeCountdown ? facade.floatingStage.primaryRemainingTransitionMs : 0
    releaseMidairLock(to: intent, remainingMs: remaining, nowMs: nowMs)
  }

  func releaseCancelledFlight() {
    guard stateMachine.phase.isMidairLocked, !facade.interaction.isLiftedNow else { return }
    releaseMidairLock(to: facade.currentPrimaryIntent, remainingMs: 0, nowMs: stateMachine.nowMs())
  }

  private func releaseMidairLock(to intent: String, remainingMs: Int64, nowMs: Int64) {
    let generation = stateMachine.releaseMidairLock(
      toIntent: intent, hasExitSegments: remainingMs > 0, exitDurationMs: remainingMs, nowMs: nowMs
    )
    facade.floatingStage.setPrimaryTransitionGeneration(generation)
  }

  private var pendingPreludeWorkItem: DispatchWorkItem?
  private var pendingPreludeCancellation: (@MainActor () -> Void)?
  /// Single authoritative 4-layer PetCore interaction & lifecycle state machine
  /// (Layer 1 Gesture -> Layer 2 Stimulus Field -> Layer 3 P0-P3 Arbiter & 350ms Exit Buffer -> Layer 4 Declarative Scene Scripts).
  let stateMachine = PetActionStateMachine()
  private var appliedTestingPhaseOverride: PetLifecyclePhase? = nil
  /// Optional queued follow-up stages (used by 2-stage patrol & full 4-state locomotion showcase!).
  typealias FollowUp = (intentId: String, title: String, holdSeconds: Int, source: String)
  struct FollowUpAuthority {
    let writeSource: PetStateWriteSource
    let policy: PlaybackActionPolicy
    let activationID: UUID?
    let generation: UInt64
    let scene: UInt64
  }

  struct PendingFollowUpStage {
    let step: FollowUp
    let authority: FollowUpAuthority
  }

  private(set) var activeAuthority: FollowUpAuthority?
  private var followUps: [PendingFollowUpStage] = []
  private var stagedSteps: (scene: UInt64, steps: [FollowUp])?
  private var launchingFollowUp: PendingFollowUpStage?
  var pendingFollowUpStages: [FollowUp] { followUps.map(\.step) }
  var pendingFollowUpStage: FollowUp? { followUps.first?.step }

  func cancelFollowUps() {
    stagedSteps = nil
    followUps.removeAll()
  }

  func replaceFollowUps(_ stages: [FollowUp]) {
    cancelFollowUps()
    guard !stages.isEmpty else { return }
    let scene = facade.interaction.qbeSceneGeneration
    // Feeding prepares its steps in a fresh scene immediately BEFORE arbitration.
    // Patrol and catalog routines register AFTER acceptance. Never infer a writer from text.
    guard let origin = activeAuthority, origin.scene == scene,
          origin.generation == stateMachine.transitionGeneration else {
      stagedSteps = (scene, stages)
      return
    }
    followUps = stages.map { PendingFollowUpStage(step: $0, authority: origin) }
  }

  private func takeFollowUp(after intent: String) -> PendingFollowUpStage? {
    while !followUps.isEmpty {
      let next = followUps.removeFirst()
      guard next.authority.generation == stateMachine.transitionGeneration else { continue }
      if next.step.intentId != intent { return next }
    }
    return nil
  }

  private(set) var userTriggeredPerformanceIntent: String?
  private var pendingScheduledCompletion: (intent: String, source: String, hold: Int, deadline: Date)?

  /// Set `false` in headless deterministic unit tests where no tick timer drains `segmentQueue`.
  var waitsForTransitionQueueBeforeCountdown: Bool = true

  /// White-box snapshot of the authoritative 4-layer PetCore state machine & continuous stimulus field.
  var stateMachineSnapshot: PetStateMachineSnapshot {
    stateMachine.snapshot()
  }

  var isPlayingTransitionQueue: Bool {
    guard waitsForTransitionQueueBeforeCountdown,
          let tel = facade.floatingStage.primaryPlaybackTelemetry else { return false }
    return !tel.queuedLabels.isEmpty
  }

  /// Gracefully stops an active performance (music dance / offer_water) back to `idle.front`.
  func stopActivePerformance(source: String = "收势歇会儿", bubble: String? = "行吧先收势，等你忙完再跳～") {
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: .explicitMenu,
        priority: .p1ExplicitUser,
        reason: source,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelFollowUps()
        self?.facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return }
    facade.behavior.setBehavior(nil, seconds: 0)
    facade.locomotion.stopSprintModeIfActive()
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
    if let bubble, !bubble.isEmpty {
      facade.floatingStage.showPrimaryBubble(bubble, duration: 2.2)
    }
    facade.refreshAllPlaneSnapshots(nowMs: stateMachine.nowMs(), applySpatialMovement: false)
  }

  /// Whether Naiwa is currently performing a long music dance (used by Quick Card `"先停舞"` escape hatch).
  var isPlayingMusicDance: Bool {
    BasicDanceCatalog.titles[facade.currentPrimaryIntent] != nil
  }

  func exitScheduledPerformance() {
    let result = commitPrimaryTransition(.init(targetIntent: "idle.front", source: .spatialSafety,
                                               reason: "定时提醒", applyRefractoryLock: false))
    if result.accepted {
      facade.behavior.setBehavior(nil, seconds: 0)
      facade.locomotion.stopSprintModeIfActive()
    }
  }

  func queueScheduledCompletion(_ intent: String, source: String, hold: Int, ttl: TimeInterval) {
    pendingScheduledCompletion = (intent, source, hold, Date().addingTimeInterval(ttl))
    _ = playPendingScheduledCompletion()
  }

  private var catalogWarmupScheduled = false

  func warmPlaybackCatalogs() {
    // Boot can mount several packs in a single turn. Only index the final registry revision.
    guard !catalogWarmupScheduled, facade.behavior.heartbeatTimer != nil || facade.floatingStage.isTimerRunning else { return }
    catalogWarmupScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      catalogWarmupScheduled = false
      guard facade.behavior.heartbeatTimer != nil || facade.floatingStage.isTimerRunning else { return }
      let registry = facade.kernel.packRegistry, form = facade.kernel.stateStore.profile.activeFormId
      _ = BasicDanceCatalog.availabilityState(in: registry, formId: form)
      _ = NaiwaExpansionPoseCatalog.availabilityState(in: registry, formId: form)
    }
  }

  final class ScheduledPlayback {
    let intent: String
    let generation: UInt64
    let poseRevision: UInt64
    let performanceID: UUID?
    weak var view: LayeredPetView?
    fileprivate(set) var completed = false

    @MainActor init(intent: String, generation: UInt64, poseRevision: UInt64, view: LayeredPetView) {
      self.intent = intent
      self.generation = generation
      self.poseRevision = poseRevision
      self.view = view
      self.performanceID = view.playbackIdentity?.performanceID
    }
  }

  private(set) weak var activeScheduledPerformance: ScheduledPlayback?
  private let holdingCue = PerformanceBubbleCue.defaultHolding
  private var armedHoldingCueGeneration: UInt64?
  func armHoldingCue(generation: UInt64) { armedHoldingCueGeneration = generation }
  private var holdingLineCursor: Int = 0

  private func nextHoldingLine() -> String {
    let entries = facade.kernel.packRegistry.dialogueCatalog[holdingCue.dialogueKey] ?? []
    let pool = entries.map(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let lines = pool.isEmpty ? holdingCue.fallbackLines : pool
    let line = lines[holdingLineCursor % lines.count]
    holdingLineCursor += 1
    return line
  }

  func handlePrimaryOneShotFrameAdvanced(generation: UInt64, intentId: String, frameIndex: Int) {
    guard intentId == holdingCue.intent,
          generation == stateMachine.transitionGeneration,
          facade.currentPrimaryIntent == holdingCue.intent,
          armedHoldingCueGeneration == generation,
          frameIndex >= holdingCue.frame else {
      return
    }
    armedHoldingCueGeneration = nil
    facade.floatingStage.showPrimaryBubble(
      nextHoldingLine(),
      style: .thought(mood: .curious),
      duration: 6.2,
      owner: holdingCue.owner
    )
  }

  func startScheduledPerformance(
    _ intent: String, owner: UUID?, reason: String, policy: PlaybackActionPolicy
  ) -> ScheduledPlayback? {
    guard facade.floatingStage.isActive, canPlayPluginFeedbackAnimation(),
          let view = facade.floatingStage.primaryActorPanel?.petView else { return nil }
    let result = commitPrimaryTransition(.init(targetIntent: intent, source: .autonomousTimer,
      reason: reason, applyRefractoryLock: false),
      policy: policy, owner: owner)
    guard result.accepted else { return nil }
    guard view.hasOneShotSequence(for: intent) else {
      exitScheduledPerformance()
      return nil
    }
    cancelFollowUps()
    facade.behavior.setBehavior(PetAutonomyController.intentTitle(intent), seconds: 0)
    facade.behavior.rescheduleDecision()
    if intent == holdingCue.intent {
      armedHoldingCueGeneration = result.generation
    } else if !facade.behavior.isFocusProtectedNow && !facade.floatingStage.isThoughtBubbleVisible {
      facade.emitContextualThought(for: intent, hostAppName: facade.locomotion.activeWindowHost?.ownerName)
    }
    let playback = ScheduledPlayback(intent: intent, generation: result.generation,
      poseRevision: view.posePlaybackRevision, view: view)
    activeScheduledPerformance = playback
    return playback
  }

  func isPlayingScheduledPerformance(_ playback: ScheduledPlayback) -> Bool {
    guard let view = playback.view, facade.floatingStage.primaryActorPanel?.petView === view else { return false }
    return facade.floatingStage.isActive && stateMachine.transitionGeneration == playback.generation &&
      facade.currentPrimaryIntent == playback.intent &&
      view.posePlaybackRevision == playback.poseRevision && view.playbackIdentity?.performanceID == playback.performanceID &&
      (view.hasAcceptedOrPlayingOneShot || view.playbackSession?.stage == .completed)
  }

  func cancelScheduledPerformance(_ playback: ScheduledPlayback) {
    guard stateMachine.transitionGeneration == playback.generation, facade.currentPrimaryIntent == playback.intent,
          playback.view?.playbackIdentity?.performanceID == playback.performanceID else { return }
    activeScheduledPerformance = nil
    exitScheduledPerformance()
  }

  func clearScheduledCompletion() {
    pendingScheduledCompletion = nil
  }

  func exitPluginIntentForUnload(ownedIntents: Set<String>) {
    if let pending = pendingScheduledCompletion, ownedIntents.contains(pending.intent) {
      clearScheduledCompletion()
    }
    followUps.removeAll { ownedIntents.contains($0.step.intentId) }
    stagedSteps?.steps.removeAll { ownedIntents.contains($0.intentId) }
    let pose = facade.kernel.compositor.composedState(
      for: ActorRef.primaryPet.id, equippedAttachments: facade.kernel.stateStore.profile.equippedAttachments
    )?.pose
    guard ownedIntents.contains(facade.currentPrimaryIntent) ||
      pose.map({ ownedIntents.contains($0.requestedIntent) }) == true else { return }
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    facade.floatingStage.clearPrimaryOneShotChoreography()
    facade.floatingStage.dismissPrimaryBubble()
    facade.behavior.setBehavior(nil, seconds: 0)
    userTriggeredPerformanceIntent = nil
    facade.locomotion.stopSprintModeIfActive()
    playbackPolicy = nil
    let generation = stateMachine.reconcileSteadyPhaseAfterStageReset(currentIntent: "idle.front")
    facade.floatingStage.setPrimaryTransitionGeneration(generation)
    facade.kernel.transitionPrimaryActor(toIntent: "idle.front", reason: "卸载扩展模块", audioAllowed: false, playsTransition: false)
  }

  func reconcileAfterPackAssetRefresh() {
    warmPlaybackCatalogs()
    if let view = facade.floatingStage.primaryActorPanel?.petView,
       view.playbackIdentity?.resolvedIntent == facade.currentPrimaryIntent,
       view.playbackSession?.stage.isTerminal == false { return }
    switch stateMachine.phase {
    case .entering, .exiting:
      let generation = stateMachine.reconcileSteadyPhaseAfterStageReset(currentIntent: facade.currentPrimaryIntent)
      facade.floatingStage.setPrimaryTransitionGeneration(generation)
    default:
      break
    }
  }

  @discardableResult
  func playPendingScheduledCompletion() -> Bool {
    guard let pending = pendingScheduledCompletion else { return false }
    guard pending.deadline > Date(), facade.floatingStage.isActive else {
      pendingScheduledCompletion = nil
      return false
    }
    let state = facade.activitySnapshot()
    guard !state.isMidairLocked, !state.isTransitionLocked, !state.isInteractingOrThinking,
          !state.isUserTriggeredPerformance, !state.isFullscreenOrMeeting, !state.isGamingApp,
          !BasicDanceCatalog.performanceIDs.contains(state.currentIntent),
          PetChoiceBubbleController.shared.occupiedSlot == .none else { return false }
    pendingScheduledCompletion = nil
    triggerManualState(pending.intent, source: pending.source,
                       holdSeconds: pending.hold, suppressThought: true)
    return true
  }

  func cancelPendingPreludeLaunch() {
    pendingPreludeWorkItem?.cancel()
    pendingPreludeWorkItem = nil
    if let cancelled = pendingPreludeCancellation {
      pendingPreludeCancellation = nil
      // Let any superseding transition publish its generation before attempting settlement.
      DispatchQueue.main.async { cancelled() }
    }
  }

  /// Unified Performance Prelude Director: guarantees Naiwa ALWAYS speaks a contextual prelude line
  /// with a brief anticipation beat (~0.56s live, 0s in tests) before launching post-feeding combos,
  /// autonomous spotlight dances, or chained performances.
  func schedulePerformanceWithPrelude(
    preludeLine: String,
    style: PetBubbleStyle = .speech,
    duration: TimeInterval = 2.8,
    delaySeconds: TimeInterval = 0.56,
    onCancelled: (@MainActor () -> Void)? = nil,
    launch: @escaping @MainActor () -> Void
  ) {
    cancelPendingPreludeLaunch()
    if !facade.behavior.isFocusProtectedNow && !preludeLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      facade.floatingStage.showPrimaryBubble(preludeLine, style: style, duration: duration)
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.16)
    }
    if facade.interaction.skipsQuickBeatDelayForTesting || delaySeconds <= 0.01 {
      launch()
      return
    }
    let gen = facade.interaction.qbeSceneGeneration
    pendingPreludeCancellation = onCancelled
    let item = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.pendingPreludeWorkItem = nil
        self.pendingPreludeCancellation = nil
        guard self.facade.interaction.qbeSceneGeneration == gen,
              !self.facade.interaction.isLiftedNow,
              !self.facade.locomotion.isFallingFromPickup,
              !self.facade.behavior.isFocusProtectedNow else { onCancelled?(); return }
        launch()
      }
    }
    pendingPreludeWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: item)
  }

  private func preludeLineForFollowUp(intentId: String, source: String) -> (text: String, style: PetBubbleStyle) {
    if intentId == "sleep.prone" {
      if source.contains("放空") {
        return ("托着下巴发着发着呆…眼皮怎么越来越重啦…", .thought(mood: .cozy))
      }
      return ("喝完热牛奶眼皮打架了…先坐下眯一小会儿…", .thought(mood: .cozy))
    }
    if intentId == "sit.ledge" {
      return ("热牛奶暖呼呼的…坐到窗沿上晃会儿脚丫发呆～", .thought(mood: .cozy))
    }
    if intentId == "emotion.laugh" {
      if source.contains("冰火") {
        return ("冰火两重天哈哈哈受不了啦，先笑翻打个滚！", .spark)
      }
      return ("甜到心里冒泡了哈哈哈，憋不住先大笑打个滚！", .spark)
    }
    if intentId == "dance.world_abandons_me" {
      return ("酸到灵魂出窍了！感觉整个世界抛弃了我…BGM起♪", .spark)
    }
    if BasicDanceCatalog.titles[intentId] != nil {
      let title = PetAutonomyController.intentTitle(intentId)
      if source.contains("辣椒") {
        return ("后劲太辣头顶冒烟了！必须跳段《\(title)》散散热♪", .spark)
      }
      if source.contains("跳跳糖") {
        return ("嘴里噼里啪啦的！盲盒解锁《\(title)》，走起♪", .spark)
      }
      if source.contains("元气") {
        return ("满格元气溢出啦！原地给你来段《\(title)》♪", .spark)
      }
      if source.contains("心愿") || source.contains("嘴馋") {
        return ("吃到最想吃的啦！高光返场《\(title)》献给你♪", .spark)
      }
      return ("吃完能量满格！这就给你来一段《\(title)》♪", .spark)
    }
    if intentId == "dance.hip" {
      if source.contains("元气") {
        return ("元气汁下肚直接满电！先顶两拍胯热热身♪", .spark)
      }
      return ("节拍在肚皮里响起来了，忍不住顶两拍胯♪", .speech)
    }
    if intentId == "walk.strut" {
      return ("吃饱喝足！迈着六亲不认的步子巡街消食去～", .speech)
    }
    if intentId == "action.rain_walk" {
      if source.contains("辣") {
        return ("辣到耳朵冒烟！冲进小雨里降降温♪", .spark)
      }
      return ("太上头了！必须冲进小雨里撒欢跑一圈♪", .spark)
    }
    if let line = facade.catalog.choreographies[intentId]?.prelude(for: source) {
      return (line.text, NaiwaPoseChoreographyCatalog.style(line.bubbleStyle, line.mood))
    }
    return ("好耶，接下来看我表演「\(PetAutonomyController.intentTitle(intentId))」～", .speech)
  }

  /// Arms the multi-stage variable-speed narrative choreography whenever playing any of the 12 expansion poses (`pose.*`).
  @discardableResult
  func armExpansionPoseChoreographyIfNeeded(
    for intentId: String,
    customEntryLine: String? = nil,
    customPeakLine: String? = nil
  ) -> Bool {
    guard intentId.hasPrefix("pose."),
          let choreo = NaiwaPoseChoreographyCatalog.choreography(
            for: intentId, in: facade.catalog,
            customEntryLine: customEntryLine,
            customPeakLine: customPeakLine,
            onStageEntered: { [weak self] stage in
              guard let self,
                    !self.facade.behavior.isFocusProtectedNow,
                    !self.facade.interaction.isLiftedNow,
                    self.stateMachine.activeQBESceneKey == nil,
                    let text = stage.bubbleText,
                    !text.isEmpty else { return }
              self.facade.floatingStage.showPrimaryBubble(text, style: stage.bubbleStyle, duration: stage.bubbleDuration)
            }
          ) else {
      return false
    }
    facade.floatingStage.armPrimaryMultiStageChoreography(choreo)
    return true
  }

  /// Picks a playable expansion pose from a candidate pool, rotating cleanly without repeats.
  func pickPlayablePose(from pool: [String]) -> String? {
    let formId = facade.kernel.stateStore.profile.activeFormId
    let playable = pool.filter { NaiwaExpansionPoseCatalog.isPlayable($0, in: facade.kernel.packRegistry, formId: formId) }
    guard !playable.isEmpty else { return nil }
    let chosen = playable[facade.behavior.thoughtCycleIndex % playable.count]
    facade.behavior.advanceThoughtCycle()
    return chosen
  }

  /// Unified helper launching a multi-stage 60fps expansion pose with optional follow-up stage chain.
  @discardableResult
  func launchExpansionPoseReaction(
    from pool: [String],
    source: String,
    writeSource: PetStateWriteSource,
    customEntryLine: String? = nil,
    customPeakLine: String? = nil,
    followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] = [],
    applyRefractoryLock: Bool = false,
    nowMs: Int64
  ) -> String? {
    guard let poseId = pickPlayablePose(from: pool) else { return nil }
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    facade.locomotion.stopSprintModeIfActive()
    facade.floatingStage.clearPrimaryOneShotChoreography()
    cancelFollowUps()
    _ = armExpansionPoseChoreographyIfNeeded(
      for: poseId,
      customEntryLine: customEntryLine,
      customPeakLine: customPeakLine
    )
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: poseId,
        source: writeSource,
        reason: source,
        applyRefractoryLock: applyRefractoryLock
      )
    )
    guard res.accepted else {
      cancelFollowUps()
      return nil
    }
    replaceFollowUps(followUps)
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: poseId, animated: true)
    facade.behavior.setBehavior(PetAutonomyController.intentTitle(poseId), seconds: 0)
    facade.behavior.rescheduleDecision()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return poseId
  }

  /// Advances any finite `activeBehaviorRemainingSeconds` countdown and settles back to `idle.front`
  /// with `exitPolicy.settleLines`. Returns `true` when an active countdown consumed this tick.
  func tickActiveBehaviorCountdownIfNeeded(nowMs: Int64) -> Bool {
    guard facade.behavior.activeBehaviorRemainingSeconds > 0 else { return false }
    if facade.floatingStage.primaryActorPanel?.petView.playback.isFirstFramePending == true ||
        isPlayingTransitionQueue || stateMachine.activeQBESceneKey != nil {
      return true
    }
    facade.behavior.countDownBehavior()
    if facade.behavior.activeBehaviorRemainingSeconds == 0 {
      let finishedTitle = facade.behavior.activeBehaviorTitle ?? "自主动作"
      let currentGeneration = stateMachine.transitionGeneration
      if let pending = takeFollowUp(after: facade.currentPrimaryIntent) {
        let next = pending.step
        if launchFollowUp(pending, prelude: nil) {
          if next.intentId == "run.sprint" {
            facade.locomotion.beginSprintPreview()
            facade.floatingStage.setPrimarySprintMode(active: true, speedMultiplier: 1.0, leanDegrees: 0.0)
          } else {
            facade.locomotion.stopSprintModeIfActive()
          }
          if next.intentId == "walk.strut" || next.intentId == "dance.hip" {
            facade.behavior.resetWalkThoughts()
            facade.emitContextualThought(for: next.intentId, hostAppName: facade.locomotion.activeWindowHost?.ownerName,
                                         respectAmbientCooldown: true)
          }
          facade.behavior.appendAudit(category: .routing, source: next.source,
            headline: "\(finishedTitle)完成 → \(next.title)（\(next.holdSeconds)s）", detail: "自动切入下一阶段")
          return true
        }
        guard currentGeneration == stateMachine.transitionGeneration else { return true }
        cancelFollowUps()
      }

      facade.behavior.updateBehaviorTitle(nil)
      facade.locomotion.stopSprintModeIfActive()
      let current = facade.currentPrimaryIntent
      if current == "walk.strut" || current == "walk.normal" || current == "run.sprint" {
        facade.floatingStage.clampPrimaryActorInsideVisibleScreenIfStraddlingBezel(animated: true)
        facade.registry.memoryAdapter.recordWorking(
          kind: "recent_patrol",
          title: "刚完成巡逻",
          detail: "短时冷却，避免连续不停走动",
          ttlSeconds: 38,
          intensity: 0.9,
          nowMs: nowMs
        )
        facade.registry.memoryAdapter.recordEpisodicEvent("patrol", nowMs: nowMs)
        facade.behavior.recordAffect(.patrolCompleted, nowMs: nowMs)
      } else if current == "dance.hip" {
        facade.registry.memoryAdapter.recordWorking(
          kind: "recent_dance",
          title: "刚跳完招牌顶胯舞",
          detail: "保留彩蛋稀缺感",
          ttlSeconds: 45,
          intensity: 1.0,
          nowMs: nowMs
        )
        facade.registry.memoryAdapter.recordEpisodicEvent("dance", nowMs: nowMs)
        facade.behavior.recordAffect(.danceCompleted, nowMs: nowMs)
      }

      if current != "idle.front" {
        facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
        let script = stateMachine.scriptRegistry.script(for: current)
        let exitPolicy = script.naturalExitPolicy
        if exitPolicy.suppressesAgitationCooldownMs > 0 {
          stateMachine.stimulusField.suppressAgitationEscalation(cooldownMs: exitPolicy.suppressesAgitationCooldownMs, nowMs: nowMs)
        }
        if exitPolicy.energyDelta != 0 {
          let restoredEnergy = min(100.0, max(0.0, facade.behavior.affectState.energy + exitPolicy.energyDelta))
          facade.behavior.setEnergy(restoredEnergy, nowMs: nowMs)
        }
        if let memKind = exitPolicy.workingMemoryKind,
           let memTitle = exitPolicy.workingMemoryTitle,
           let memDetail = exitPolicy.workingMemoryDetail {
          facade.registry.memoryAdapter.recordWorking(
            kind: memKind,
            title: memTitle,
            detail: memDetail,
            ttlSeconds: exitPolicy.workingMemoryTTL,
            intensity: 0.9,
            nowMs: nowMs
          )
        }
        if current == "sleep.prone" {
          facade.interaction.setSilentSleep(false)
        }
        let res = commitPrimaryTransition(
          PetStateTransitionRequest(
            targetIntent: "idle.front",
            source: .autonomousTimer,
            reason: "自动收势",
            isNaturalCompletionReturn: true,
            applyRefractoryLock: false
          )
        )
        let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
        if let tone = exitPolicy.bubbleTone, !exitPolicy.settleLines.isEmpty {
          let line = exitPolicy.settleLines[facade.behavior.thoughtCycleIndex % exitPolicy.settleLines.count]
          facade.behavior.advanceThoughtCycle()
          facade.interaction.showScriptBubble(line, tone: tone, intentHint: current, duration: 3.8)
        }
        facade.behavior.appendAudit(
          category: .routing,
          source: "自动收势",
          headline: "\(finishedTitle)结束 → 松弛待机",
          detail: chain.isEmpty ? "直接回到待机枢纽" : "衔接：\(chain.joined(separator: " → "))"
        )
        facade.behavior.recordCausalTrace(
          category: .decision,
          source: "自动收势",
          headline: "「\(finishedTitle)」结束 → 回到松弛待机",
          humanSummary: "已更新情感驱力并写入短期冷却记忆",
          steps: [
            CausalTraceStep(stage: "动作收势", headline: "\(finishedTitle) → 松弛待机", detail: chain.isEmpty ? "原地收势" : "过渡：\(chain.joined(separator: " → "))"),
            CausalTraceStep(stage: "情感反馈", headline: facade.behavior.affectState.emotion.label, detail: "精力 \(Int(round(facade.behavior.affectState.energy))) · 心情 \(Int(round(facade.behavior.affectState.mood))) · 无聊 \(Int(round(facade.behavior.affectState.boredom)))"),
          ],
          nowMs: nowMs
        )
      }
      facade.behavior.rescheduleDecision()
      facade.behavior.refreshMemory(nowMs: nowMs)
      facade.behavior.refreshDecisionPreview(nowMs: nowMs)
    }
    return true
  }

  func handleStageDeactivatedOrSuspended() {
    facade.locomotion.invalidateSpatialRequest()
    facade.windowGeometrySensor.cancelDrag(generation: facade.windowGeometrySensor.dragGeneration)
    facade.endLiftFeedback()
    facade.interaction.onDesktopLiftShakeSessionEnded?()
    playbackPolicy = nil
    facade.behavior.syncAudioSilenceContext()
    facade.interaction.resetPickupForSuspension()
    facade.locomotion.endPickupFall()
    facade.interaction.cancelAllSceneChoreography(dismissQBE: false)
    if facade.floatingStage.playbackEvents.isDropIntent(facade.currentPrimaryIntent) {
      exitPluginIntentForUnload(ownedIntents: [facade.currentPrimaryIntent])
    } else if BasicDanceCatalog.performanceIDs.contains(facade.currentPrimaryIntent) {
      exitScheduledPerformance()
    }
    let gen = stateMachine.reconcileSteadyPhaseAfterStageReset(
      currentIntent: facade.currentPrimaryIntent,
      nowMs: stateMachine.nowMs()
    )
    facade.floatingStage.setPrimaryTransitionGeneration(gen)
  }

  private(set) var playbackPolicy: PlaybackActionPolicy?

  private func feedbackBlock(for policy: PlaybackActionPolicy) -> PlaybackBlockReason? {
    if facade.interaction.isLiftedNow || facade.locomotion.isFallingFromPickup || facade.floatingStage.isPerformingParabolicJump ||
       stateMachine.phase.isMidairLocked { return .physicalLock }
    if facade.behavior.isFocusProtectedNow || facade.isPluginFeedbackContextBlocked?() == true { return .focusProtection }
    if PetChoiceBubbleController.shared.occupiedSlot != .none || playbackPolicy?.protectionOwner != nil ||
       (activeScheduledPerformance.map { isPlayingScheduledPerformance($0) } ?? false) { return .protectedPerformance }
    if policy.priorityCap > .p1ExplicitUser, stateMachine.phase.isLockedTransition { return .transition }
    if policy.priorityCap == .p3Autonomous && facade.currentPrimaryIntent != "idle.front" { return .priorityCap }
    return nil
  }

  /// Presentation clients can query this without starting a performance.
  func canPlayPluginFeedbackAnimation(allowInterruptingRoutine: Bool = false) -> Bool {
    feedbackBlock(for: .init(actionSource: .pluginIngest,
                              priorityCap: allowInterruptingRoutine ? .p1ExplicitUser : .p3Autonomous)) == nil
  }

  @discardableResult
  func admitPluginPlayback(
    _ intent: String, action: PlaybackActionSource, source: String, owner: UUID, requestID: UUID = UUID(),
    performanceID: UUID? = nil
  ) -> PlaybackAdmission {
    guard facade.floatingStage.isActive, let view = facade.floatingStage.primaryActorPanel?.petView else {
      return .unavailable(.notPlaying)
    }
    guard facade.floatingStage.playbackEvents.isActive(owner) else {
      return .rejected(.inactiveOwner)
    }
    facade.behavior.syncAudioSilenceContext()
    guard let cap = action.pluginPriorityCeiling else { return .rejected(.priorityCap) }
    let policy = PlaybackActionPolicy(actionSource: action,
      priorityCap: max(cap, facade.catalog.priority(for: intent, source: .feeding)))
    if let block = feedbackBlock(for: policy) { return .rejected(block) }
    guard let pose = facade.kernel.packRegistry.resolvePerformance(intentId: intent,
      forFormId: facade.kernel.stateStore.profile.activeFormId, audioAllowed: false) else { return .unavailable(.missingAsset) }
    let repeated = facade.currentPrimaryIntent == pose.resolvedIntent
    if repeated, pose.resolvedIntent == intent,
       let limit = facade.floatingStage.playbackEvents.effect(for: intent, owner: owner)?.coalesceBeforeFrame,
       let session = view.playbackSession, session.identity.ownerActivationID == owner,
       session.stage == .playing, let frame = session.committedBodyFrame, frame < limit,
       let ticket = session.committedFrame?.identity {
      return .coalesced(ticket)
    }
    if repeated && action == .pluginApproach { return .rejected(.priorityCap) }
    cancelFollowUps()
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    facade.floatingStage.clearPrimaryOneShotChoreography()
    if facade.locomotion.isSidePeekInTransit { facade.locomotion.cancelSidePeekTransit(clearOcclusion: true) }
    if facade.locomotion.activeSidePeekHost != nil { facade.locomotion.clearSidePeekHost(restorePosition: true) }
    if action == .pluginApproach { _ = armExpansionPoseChoreographyIfNeeded(for: intent) }
    let result = commitPrimaryTransition(
      .init(targetIntent: intent, source: cap == .p3Autonomous ? .autonomousTimer : .feeding,
            priority: policy.cappedPriority(.p1ExplicitUser), reason: source, applyRefractoryLock: false),
      policy: policy, owner: owner, requestID: requestID, performanceID: performanceID,
      restart: repeated && intent == pose.resolvedIntent)
    guard result.accepted, let ticket = view.playbackIdentity, ticket.requestID == requestID else {
      return .rejected(.transition)
    }
    facade.locomotion.stopSprintModeIfActive()
    facade.behavior.setBehavior(PetAutonomyController.intentTitle(ticket.resolvedIntent), seconds: 0)
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: ticket.resolvedIntent, animated: true)
    facade.behavior.appendAudit(category: .interaction, source: source, headline: "桌宠反馈 → \(intent)",
                detail: PetAutonomyController.intentTitle(ticket.resolvedIntent))
    return .accepted(ticket)
  }

  func playPluginOneShotFeedback(
    _ intent: String,
    source: String,
    allowInterruptingRoutine: Bool = false,
    preludeBubble: String? = nil,
    suppressThought: Bool? = nil
  ) {
    guard canPlayPluginFeedbackAnimation(allowInterruptingRoutine: allowInterruptingRoutine) else {
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.18)
      return
    }
    if intent == "idle.front" {
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      return
    }
    if let preludeBubble, !preludeBubble.isEmpty, !facade.behavior.isFocusProtectedNow {
      facade.floatingStage.showPrimaryBubble(preludeBubble, style: .spark, duration: 2.8)
    }
    let effectiveSuppress = suppressThought ?? (intent.hasPrefix("plugin.") || preludeBubble != nil)
    triggerManualState(intent, source: source, suppressThought: effectiveSuppress)
  }

  func triggerManualState(
    _ intentId: String, source: String = "观测台", holdSeconds: Int = 0, suppressThought: Bool = false
  ) {
    if BasicDanceCatalog.performanceIDs.contains(intentId),
       !BasicDanceCatalog.isPlayable(intentId, in: facade.kernel.packRegistry, formId: facade.kernel.stateStore.profile.activeFormId) {
      return
    }
    if intentId == "sit.ledge" {
      facade.triggerWindowLedgeSit(source: source)
      return
    }
    if intentId == "peek.edge" {
      _ = facade.triggerWindowSidePeek(
        source: source,
        writeSource: .explicitMenu,
        explicitHoldSeconds: holdSeconds > 0 ? holdSeconds : nil
      )
      return
    }
    if facade.locomotion.isSidePeekInTransit {
      facade.locomotion.cancelSidePeekTransit(clearOcclusion: true)
      if facade.locomotion.activeSidePeekHost != nil && facade.currentPrimaryIntent != "peek.edge" {
        facade.locomotion.clearSidePeekHost(restorePosition: true)
      }
    }
    if facade.locomotion.activeSidePeekHost != nil && intentId != "idle.front" {
      facade.locomotion.clearSidePeekHost(restorePosition: true)
    }
    let nowMs = stateMachine.nowMs()
    cancelFollowUps()
    facade.interaction.cancelPickupShowcaseAndFall()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    if intentId == "pickup.showcase" {
      facade.interaction.triggerPhysicalPickupShowcase(source: source)
      return
    }
    if intentId == "emotion.grievance" {
      let hold = holdSeconds > 0 ? holdSeconds : Int.random(in: 18...25)
      _ = facade.interaction.enterGrievanceScene(
        source: source,
        writeSource: .explicitMenu,
        entryBubble: "哼…戳这么多下，肚皮都快扁了…",
        holdSeconds: hold,
        nowMs: nowMs
      )
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }
    if intentId == "sleep.prone" {
      let hold = holdSeconds > 0 ? holdSeconds : facade.resolveUndisturbedSleepSeconds(isManualTrigger: true)
      _ = facade.interaction.enterSleepProneScene(
        source: source,
        writeSource: .explicitMenu,
        isManualTrigger: true,
        explicitHoldSeconds: hold,
        nowMs: nowMs
      )
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    let previous = facade.currentPrimaryIntent
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    facade.floatingStage.clearPrimaryOneShotChoreography()
    let armedPoseChoreo = intentId.hasPrefix("pose.") && armExpansionPoseChoreographyIfNeeded(for: intentId)
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: intentId,
        source: .explicitMenu,
        reason: source,
        applyRefractoryLock: intentId != "idle.front",
        requestedHoldSeconds: holdSeconds > 0 ? holdSeconds : nil
      )
    )
    guard res.accepted else {
      if armedPoseChoreo { facade.floatingStage.clearPrimaryOneShotChoreography() }
      return
    }

    if intentId == "idle.front" {
      facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
      stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
    }
    if intentId == "run.sprint" {
      facade.locomotion.beginSprintPreview()
      facade.floatingStage.setPrimarySprintMode(active: true, speedMultiplier: 1.0, leanDegrees: 0.0)
    } else {
      facade.locomotion.stopSprintModeIfActive()
    }
    if intentId == "walk.normal" || intentId == "walk.strut" || intentId == "run.sprint" || intentId == "action.rain_walk" {
      facade.floatingStage.resetPatrolLegDistance()
      facade.behavior.resetWalkThoughts()
    }

    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: intentId, animated: true)

    if isRegisteredOneShotIntent(intentId) {
      // Let `handleOneShotSequenceFinished` settle cleanly back to idle right after the final authored frame!
      facade.behavior.setBehavior(PetAutonomyController.intentTitle(intentId), seconds: 0)
    } else if holdSeconds > 0 && intentId != "idle.front" {
      facade.behavior.setBehavior(PetAutonomyController.intentTitle(intentId), seconds: holdSeconds)
    } else if intentId == "walk.normal" {
      // Natural full-screen angled stroll arc: 3s authored Enter -> ~15s full-screen diagonal roaming (with left↔right portal wrap) -> Exit back to idle.
      facade.behavior.setBehavior(PetAutonomyController.intentTitle(intentId), seconds: 15)
    } else if intentId == "walk.strut" {
      // 60fps Jerry-swagger high-knee strut arc: 3s authored Enter -> ~12s full-screen swagger patrol -> 2.7s authored brake & lookback to idle.
      facade.behavior.setBehavior(PetAutonomyController.intentTitle(intentId), seconds: 12)
    } else if intentId == "dance.hip" {
      // 60fps deadpan-face hip-bump dance arc: 3s authored Enter -> ~10s rhythmic loop -> 2.4s smooth return to idle.
      facade.behavior.setBehavior(PetAutonomyController.intentTitle(intentId), seconds: 10)
    } else {
      facade.behavior.setBehavior((intentId == "idle.front") ? nil : PetAutonomyController.intentTitle(intentId), seconds: 0)
    }
    facade.behavior.rescheduleDecision()
    if !suppressThought && !armedPoseChoreo && intentId != "idle.front" && intentId != "pickup.showcase" {
      if intentId == holdingCue.intent {
        armedHoldingCueGeneration = stateMachine.transitionGeneration
      } else {
        facade.emitContextualThought(for: intentId, hostAppName: facade.locomotion.activeWindowHost?.ownerName)
        // Schedule a lively mid-dance inner monologue so 10–29s music dances stay expressive throughout!
        if BasicDanceCatalog.titles[intentId] != nil && !facade.behavior.isFocusProtectedNow {
          let gen = facade.interaction.qbeSceneGeneration
          facade.interaction.scheduleBeatCue(delaySeconds: 6.5, expectedIntent: intentId, generation: gen) { [weak self] in
            guard let self,
                  self.facade.currentPrimaryIntent == intentId,
                  !self.facade.interaction.isLiftedNow,
                  !self.facade.behavior.isFocusProtectedNow,
                  self.stateMachine.activeQBESceneKey == nil else { return }
            let midLines = [
              "副歌到啦！跟着节拍再加点劲♪",
              "这卡点是不是帅呆了…快偷偷夸我两句♪",
              "别停别停，脚丫自己踩着鼓点呢♪",
              "表面稳如老狗，其实全场节拍都在我手里♪",
            ]
            let line = midLines[self.facade.behavior.thoughtCycleIndex % midLines.count]
            self.facade.behavior.advanceThoughtCycle()
            self.facade.floatingStage.showPrimaryThought(line, mood: .music, duration: 3.8)
          }
        }
      }
    }

    facade.behavior.appendAudit(
      category: .routing,
      source: source,
      headline: "\(PetAutonomyController.intentTitle(previous)) → \(PetAutonomyController.intentTitle(intentId))",
      detail: chain.isEmpty ? "已在目标态或直接切换" : "衔接：\(chain.joined(separator: " → "))"
    )
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "手动切换：\(PetAutonomyController.intentTitle(previous)) → \(PetAutonomyController.intentTitle(intentId))",
      humanSummary: chain.isEmpty ? "直接进入目标姿态" : "自动衔接：\(chain.joined(separator: " → "))",
      steps: [
        CausalTraceStep(stage: "指令来源", headline: source, detail: "目标动作：\(PetAutonomyController.intentTitle(intentId))"),
        CausalTraceStep(stage: "具身路由", headline: PetAutonomyController.intentTitle(intentId), detail: chain.isEmpty ? "无需中间段" : chain.joined(separator: " → ")),
      ]
    )
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  func reportOneShotSequenceFinished(_ finishedIntent: String, generation: UInt64) {
    guard generation == stateMachine.transitionGeneration, facade.currentPrimaryIntent == finishedIntent,
          let view = facade.floatingStage.primaryActorPanel?.petView,
          view.playbackSession?.stage == .completed else { return }
    // A committed final body frame also proves that its entry has ended, even
    // when a delayed choreography cue never cleared the matching entry lock.
    stateMachine.reportEnterSegmentCompleted(generation: generation, intentId: finishedIntent)
    var wasScheduledPerformance = false
    if let playback = activeScheduledPerformance, isPlayingScheduledPerformance(playback) {
      playback.completed = true
      wasScheduledPerformance = true
    }
    if finishedIntent == holdingCue.intent {
      armedHoldingCueGeneration = nil
      facade.floatingStage.dismissPrimaryBubble(owner: holdingCue.owner)
    }
    // Record completion on the final rendered frame. Defer the pose change until after the render tick.
    let revision = view.posePlaybackRevision
    DispatchQueue.main.async { [weak self, weak view] in
      guard let self, let view, self.facade.floatingStage.primaryActorPanel?.petView === view,
            view.posePlaybackRevision == revision else { return }
      self.handleOneShotSequenceFinished(finishedIntent, generation: generation, suppressSettleBubble: wasScheduledPerformance)
    }
  }

  private func handleOneShotSequenceFinished(
    _ finishedIntent: String,
    generation: UInt64,
    suppressSettleBubble: Bool = false
  ) {
    guard generation == stateMachine.transitionGeneration, !facade.interaction.isLiftedNow,
          facade.currentPrimaryIntent == finishedIntent,
          isRegisteredOneShotIntent(finishedIntent) else {
      return
    }
    let settle: @MainActor () -> Void = { [weak self] in
      self?.settleFinishedOneShot(finishedIntent, generation: generation, suppressBubble: suppressSettleBubble)
    }
    guard let next = takeFollowUp(after: finishedIntent) else { settle(); return }
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    let step = next.step
    let prelude = preludeLineForFollowUp(intentId: step.intentId, source: step.source)
    let delay: TimeInterval = (step.intentId == "sleep.prone" || step.intentId == "sit.ledge") ? 0.48 : 0.58
    schedulePerformanceWithPrelude(preludeLine: prelude.text, style: prelude.style,
                                   duration: 2.9, delaySeconds: delay, onCancelled: settle) { [weak self] in
      guard let self, self.stateMachine.transitionGeneration == generation,
            self.facade.currentPrimaryIntent == finishedIntent else { return }
      if !self.launchFollowUp(next, prelude: prelude.text) { settle() }
    }
  }

  private func launchFollowUp(_ pending: PendingFollowUpStage, prelude: String?) -> Bool {
    let next = pending.step, origin = pending.authority
    guard origin.generation == stateMachine.transitionGeneration,
          origin.writeSource.defaultPriority != .p0PhysicalOrSafety,
          next.intentId != facade.currentPrimaryIntent, !facade.behavior.isFocusProtectedNow,
          !facade.interaction.isLiftedNow, !facade.locomotion.isFallingFromPickup,
          facade.floatingStage.isActive,
          origin.activationID.map({ facade.floatingStage.playbackEvents.isActive($0) }) ?? true,
          facade.kernel.packRegistry.resolvePerformance(intentId: next.intentId,
            forFormId: facade.kernel.stateStore.profile.activeFormId, audioAllowed: false)?.resolvedIntent == next.intentId
    else { return false }

    // enterSleepProneScene also goes through commitPrimaryTransition, synchronously.
    // The authority is single-use and consumed before kernel callbacks can re-enter.
    launchingFollowUp = pending
    defer { launchingFollowUp = nil }
    let nowMs = stateMachine.nowMs()
    if next.intentId == "sleep.prone" {
      let accepted = facade.interaction.enterSleepProneScene(
        source: next.source, writeSource: origin.writeSource,
        isManualTrigger: origin.policy.priorityCap == .p1ExplicitUser,
        explicitHoldSeconds: next.holdSeconds, suppressEntryThoughts: true, nowMs: nowMs)
      if accepted { facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false) }
      return accepted
    }
    let res = commitPrimaryTransition(
      .init(targetIntent: next.intentId, source: origin.writeSource, priority: origin.policy.priorityCap,
            reason: next.source, applyRefractoryLock: false),
      beforeKernelTransition: { [weak self] in
        guard let self else { return }
        if ["walk.normal", "walk.strut", "run.sprint", "action.rain_walk"].contains(next.intentId) {
          self.facade.floatingStage.resetPatrolLegDistance()
        }
        if next.intentId.hasPrefix("pose.") {
          _ = self.armExpansionPoseChoreographyIfNeeded(for: next.intentId, customEntryLine: prelude)
        }
      })
    guard res.accepted else { return false }
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: next.intentId, animated: true)
    facade.behavior.setBehavior(next.title, seconds: isRegisteredOneShotIntent(next.intentId) ? 0 : next.holdSeconds)
    facade.behavior.rescheduleDecision()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return true
  }

  private func settleFinishedOneShot(_ finishedIntent: String, generation: UInt64, suppressBubble: Bool) {
    guard generation == stateMachine.transitionGeneration, facade.currentPrimaryIntent == finishedIntent,
          !stateMachine.phase.isMidairLocked, !facade.interaction.isLiftedNow,
          facade.floatingStage.primaryActorPanel?.petView.playbackSession?.stage == .completed else { return }
    cancelFollowUps()
    let nowMs = stateMachine.nowMs()
    let script = stateMachine.scriptRegistry.script(for: finishedIntent)
    let exitPolicy = script.naturalExitPolicy
    if let memKind = exitPolicy.workingMemoryKind,
       let memTitle = exitPolicy.workingMemoryTitle,
       let memDetail = exitPolicy.workingMemoryDetail {
      facade.registry.memoryAdapter.recordWorking(
        kind: memKind,
        title: memTitle,
        detail: memDetail,
        ttlSeconds: exitPolicy.workingMemoryTTL,
        intensity: 0.85,
        nowMs: nowMs
      )
    }
    if finishedIntent == "action.rain_walk" {
      facade.behavior.recordAffect(.patrolCompleted, nowMs: nowMs)
    } else if finishedIntent == "emotion.laugh" || BasicDanceCatalog.titles[finishedIntent] != nil {
      facade.behavior.recordAffect(.danceCompleted, nowMs: nowMs)
    }
    facade.behavior.setBehavior(nil, seconds: 0)
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    _ = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: .oneShotNaturalReturn,
        reason: "完整演绎自然回待机",
        isNaturalCompletionReturn: true,
        applyRefractoryLock: false
      )
    )
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
    if !suppressBubble,
       !facade.behavior.isFocusProtectedNow,
       stateMachine.activeQBESceneKey == nil,
       let tone = exitPolicy.bubbleTone,
       !exitPolicy.settleLines.isEmpty {
      let line = exitPolicy.settleLines[facade.behavior.thoughtCycleIndex % exitPolicy.settleLines.count]
      facade.behavior.advanceThoughtCycle()
      facade.interaction.showScriptBubble(line, tone: tone, intentHint: finishedIntent, duration: 3.8)
    }
    facade.behavior.rescheduleDecision()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  private func isRegisteredOneShotIntent(_ intentId: String) -> Bool {
    stateMachine.scriptRegistry.script(for: intentId).playbackKind == .oneShot || PetAutonomyController.isOneShotIntent(intentId)
  }

  // MARK: - Layer 3 Unified P0–P3 Transition Arbiter & 4-Layer Direct Interaction Engine

  struct TransitionCommitResult {
    let accepted: Bool
    let generation: UInt64
    let composed: ComposedActorState?
    let verdict: PetArbitrationVerdict
  }

  /// Syncs any explicit `floatingStage.testingLifecyclePhaseOverride` into `stateMachine` for deterministic unit tests,
  /// and restores steady-state phase automatically once the test clears the override back to `nil`.
  func syncTestLifecycleOverrideIfNeeded() {
    if let override = facade.floatingStage.testingLifecyclePhaseOverride {
      appliedTestingPhaseOverride = override
      stateMachine.setLifecyclePhaseForTesting(override)
    } else if appliedTestingPhaseOverride != nil {
      appliedTestingPhaseOverride = nil
      let cur = facade.currentPrimaryIntent
      stateMachine.setLifecyclePhaseForTesting(cur == "idle.front" ? .resting : .performing(intent: cur))
    }
  }

  /// Authoritative single choke-point through which ALL P0–P3 state transitions pass.
  /// No caller should mutate `kernel.transitionPrimaryActor` directly without passing through `stateMachine`.
  func commitPrimaryTransition(
    _ request: PetStateTransitionRequest,
    policy: PlaybackActionPolicy? = nil, owner: UUID? = nil, requestID: UUID? = nil, performanceID: UUID? = nil,
    restart: Bool = false, beforeKernelTransition: (() -> Void)? = nil
  ) -> TransitionCommitResult {
    let continuation = launchingFollowUp
    launchingFollowUp = nil
    let policy = continuation?.authority.policy ?? policy
    let owner = continuation?.authority.activationID ?? owner
    let request = facade.catalog.capped(request, policy: policy)
    let staged = stagedSteps
    stagedSteps = nil
    syncTestLifecycleOverrideIfNeeded()
    let nowMs = stateMachine.nowMs()
    let previousIntent = facade.currentPrimaryIntent
    let verdict: PetArbitrationVerdict
    if restart, request.priority == .p1ExplicitUser, !stateMachine.phase.isMidairLocked,
       previousIntent == request.targetIntent {
      // A new receipt after the contact window supersedes the visit, even with the same clip.
      let generation = stateMachine.reconcileSteadyPhaseAfterStageReset(currentIntent: previousIntent)
      verdict = .accept(generation: generation, dismissedQBE: false)
    } else {
      verdict = stateMachine.arbitrateTransition(request, hasAuthoredTransitionSegments: false,
                                                 transitionDurationMs: 0,
                                                 continuingGeneration: continuation?.authority.generation, nowMs: nowMs)
    }
    switch verdict {
    case .accept(let generation, let dismissedQBE):
      if armedHoldingCueGeneration != nil || previousIntent == holdingCue.intent {
        armedHoldingCueGeneration = nil
        facade.floatingStage.dismissPrimaryBubble(owner: holdingCue.owner)
      }
      let activeFormId = facade.kernel.stateStore.profile.activeFormId
      let targetHasDeclaredAudio = facade.kernel.packRegistry.resolvePerformance(
        intentId: request.targetIntent,
        forFormId: activeFormId,
        audioAllowed: true
      )?.resolvedAudioURL != nil
      let explicit = request.priority == .p1ExplicitUser && (policy == nil || policy?.actionSource == .explicitMenu)
      let resolvedPolicy = PlaybackActionPolicy(
        actionSource: policy?.actionSource ?? (explicit ? .explicitMenu :
          (request.priority == .p0PhysicalOrSafety ? .physicalOrSafety : .autonomous)),
        priorityCap: request.priority,
        protectionOwner: policy == nil ?
          (explicit && BasicDanceCatalog.isMusicalIntent(request.targetIntent) ? .explicitMusic : nil) : policy?.protectionOwner,
        audioExemption: request.priority == .p1ExplicitUser && targetHasDeclaredAudio && (policy?.audioExemption ?? explicit))
      playbackPolicy = resolvedPolicy
      userTriggeredPerformanceIntent = explicit ? request.targetIntent : nil
      NativeAudioPlayer.shared.explicitUserAudioIntent = resolvedPolicy.audioExemption ? request.targetIntent : nil
      if dismissedQBE {
        facade.floatingStage.dismissPrimaryQuickBeatEvent()
      }
      facade.floatingStage.setPrimaryTransitionGeneration(generation)
      beforeKernelTransition?()
      // Action + audio are an indivisible unit declared by the active pack:
      // always sync the single authoritative silence context before mounting any pose with audio,
      // and resolve audio unconditionally so NativeAudioPlayer enforces mute / volume / hidden stage / silent / focus.
      if targetHasDeclaredAudio { facade.behavior.syncAudioSilenceContext() }
      if let view = facade.floatingStage.primaryActorPanel?.petView {
        if requestID != nil || owner != nil {
          view.preparePlayback(requestID: requestID ?? UUID(), ownerActivationID: owner, performanceID: performanceID)
        }
        view.onPlaybackFailure = { [weak self, weak view] ticket in
          DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, self.facade.floatingStage.primaryActorPanel?.petView === view,
                  view.playbackIdentity?.isSameSegment(as: ticket) == true, view.playbackSession?.stage == .failed,
                  self.stateMachine.transitionGeneration == generation,
                  !self.stateMachine.phase.isMidairLocked else { return }
            self.cancelFollowUps()
            // Never recurse into the same broken idle recipe.
            guard self.facade.currentPrimaryIntent != "idle.front" else { return }
            self.exitScheduledPerformance()
          }
        }
      }
      let composed = facade.kernel.transitionPrimaryActor(
        toIntent: request.targetIntent,
        reason: request.reason,
        audioAllowed: true, playsTransition: !restart
      )
      if waitsForTransitionQueueBeforeCountdown && !request.locksMidair && facade.floatingStage.testingLifecyclePhaseOverride == nil {
        let remMs = facade.floatingStage.primaryRemainingTransitionMs
        stateMachine.syncCommittedTransitionPlayback(
          generation: generation,
          previousIntent: previousIntent,
          hasAuthoredTransitionSegments: remMs > 0,
          transitionDurationMs: remMs
        )
      }
      if stateMachine.transitionGeneration == generation {
        let scene = facade.interaction.qbeSceneGeneration
        let remaining = continuation != nil ? pendingFollowUpStages : (staged?.scene == scene ? staged?.steps ?? [] : [])
        activeAuthority = FollowUpAuthority(writeSource: request.source, policy: resolvedPolicy,
          activationID: owner ?? facade.floatingStage.primaryActorPanel?.petView.playbackIdentity?.ownerActivationID,
          generation: generation, scene: scene)
        replaceFollowUps(remaining)
      }
      return TransitionCommitResult(accepted: true, generation: generation, composed: composed, verdict: verdict)

    case .bufferedForExitTail(let remainingMs, let reason):
      facade.interaction.recordInteraction("退场尾段防吃键缓冲（剩 \(remainingMs)ms）")
      facade.behavior.appendAudit(
        category: .interaction,
        source: "优先级仲裁(\(request.priority.shortTag))",
        headline: "退场尾段单槽缓冲「\(PetAutonomyController.intentTitle(request.targetIntent))」",
        detail: reason
      )
      return TransitionCommitResult(accepted: false, generation: stateMachine.transitionGeneration, composed: nil, verdict: verdict)

    case .degradeIdempotent(let jelly, let reason):
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      facade.behavior.appendAudit(
        category: .blocked,
        source: "优先级仲裁(\(request.priority.shortTag))",
        headline: "同态幂等免重播（\(PetAutonomyController.intentTitle(request.targetIntent))）",
        detail: reason
      )
      return TransitionCommitResult(accepted: false, generation: stateMachine.transitionGeneration, composed: nil, verdict: verdict)

    case .reject(let reason):
      facade.behavior.appendAudit(
        category: .blocked,
        source: "优先级仲裁(\(request.priority.shortTag))",
        headline: "仲裁拦截「\(PetAutonomyController.intentTitle(request.targetIntent))」",
        detail: reason
      )
      return TransitionCommitResult(accepted: false, generation: stateMachine.transitionGeneration, composed: nil, verdict: verdict)
    }
  }

  /// View -> Layer 3 callback fired when the final Exit clip frame settles into `idle.front`.
  /// Automatically pops and replays any single-slot input captured during the final ~350ms exit tail!
  func handleAuthoritativeExitCompleted(generation: UInt64, targetIntent: String) {
    if targetIntent == "idle.front", let peekHost = facade.locomotion.activeSidePeekHost {
      facade.locomotion.finishSidePeekReturnToRestingSpot(peekHost)
    }
    let nowMs = stateMachine.nowMs()
    guard let flushed = stateMachine.reportExitSegmentCompleted(
      generation: generation,
      targetIntent: targetIntent,
      nowMs: nowMs
    ) else {
      return
    }
    facade.behavior.appendAudit(
      category: .interaction,
      source: "退场尾段防吃键缓冲",
      headline: "退场完成，自动衔接缓冲输入",
      detail: "捕获于退场尾段 \(flushed.remainingExitMsAtCapture)ms，现已无损执行"
    )
    switch flushed.input {
    case .poke:
      facade.handlePoke()
    case .petRub(let reversals, let travel):
      facade.handlePetRubGesture(reversals: reversals, totalTravelPt: travel)
    case .explicitChoice(.manualIntent(let intentId, let holdSeconds)):
      triggerManualState(intentId, source: "退场缓冲衔接", holdSeconds: holdSeconds ?? 0)
    case .explicitChoice(.quickBeatOption(let sceneKey, let optionId)):
      facade.interaction.handleQuickBeatOptionSelection(sceneKey: sceneKey, optionId: optionId)
    case .liftDragStart, .liftDragEnd:
      break
    }
  }

  func settleToIdleIfActive(source: String, reason: String) {
    let nowMs = stateMachine.nowMs()
    cancelFollowUps()
    facade.locomotion.cancelSidePeekTransit(clearOcclusion: true)
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
    stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
    facade.locomotion.stopSprintModeIfActive()
    let current = facade.currentPrimaryIntent
    if current == "sleep.prone" {
      // Preserve calm continuous sleep when entering silent mode or fullscreen focus lock (zero jarring wake-up!)
      facade.interaction.setSilentSleep(true)
      facade.behavior.setBehavior(PetAutonomyController.intentTitle("sleep.prone"), seconds: 0)
      facade.behavior.appendAudit(category: .blocked, source: source, headline: "静默保持坐地打盹", detail: reason)
      return
    }
    facade.behavior.setBehavior(nil, seconds: 0)
    if current != "idle.front" {
      let res = commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: "idle.front",
          source: .focusSafetyLock,
          reason: source,
          applyRefractoryLock: false
        )
      )
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.behavior.appendAudit(
        category: .blocked,
        source: source,
        headline: "拦截并收势：\(PetAutonomyController.intentTitle(current)) → 得意待机",
        detail: reason + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
      )
      facade.behavior.recordCausalTrace(
        category: .blocked,
        source: source,
        headline: "专注保护收势 → 得意待机",
        humanSummary: reason,
        steps: [CausalTraceStep(stage: "专注门控", headline: "收势待机", detail: reason)]
      )
    } else {
      facade.behavior.appendAudit(
        category: .blocked,
        source: source,
        headline: "自主大脑已静默锁定",
        detail: reason
      )
      facade.behavior.recordCausalTrace(
        category: .blocked,
        source: source,
        headline: "静默锁定",
        humanSummary: reason,
        steps: [CausalTraceStep(stage: "专注门控", headline: "保持静默", detail: reason)]
      )
    }
  }
}
