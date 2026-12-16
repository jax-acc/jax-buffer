import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain

/// Activity measured by the host. Modules add their own scheduling and presentation policy.
struct PetActivitySnapshot {
  var currentIntent = "idle.front"
  var isMidairLocked = false
  var isTransitionLocked = false
  var isInteractingOrThinking = false
  var activeInteractionDurationSec: TimeInterval = 0
  var isUserTriggeredPerformance = false
  var isFullscreenOrMeeting = false
  var isGamingApp = false
}

/// Owns gestures, lift sessions and scene cues. A new interaction supersedes outstanding beats.
@MainActor
@Observable
final class PetInteractionController {
  private unowned let facade: PetAutonomyController

  @ObservationIgnored private var pickupGeneration: UInt64 = 0
  @ObservationIgnored private var awaitingPickupLanding = false

  init(facade: PetAutonomyController) {
    self.facade = facade
    facade.floatingStage.onActorPickupCancelled = { [weak self] in self?.cancelActivePickup() }
  }

  func resetPickupForSuspension() {
    pickupGeneration &+= 1
    awaitingPickupLanding = false
    pickupShowcaseReleaseWorkItem?.cancel()
    pickupShowcaseReleaseWorkItem = nil
    isLiftedNow = false
    pendingLiftShakeDizzy = false
    liftedElapsedSeconds = 0
    lastLiftSamplePoint = nil
    lastLiftSampleMs = 0
    lastLiftDirX = 0
    liftShakeReversals = 0
    lastLiftShakeBubbleMs = 0
    desktopLiftShake.resetLiftSession()
  }

  /// Cancellation never performs a drop, shakes a card loose or schedules a fall.
  func cancelActivePickup() {
    guard isLiftedNow || awaitingPickupLanding || activeLiftToken != nil else { return }
    let wasLifted = isLiftedNow
    let releasePhysics = isLiftedNow || awaitingPickupLanding
    let lastPoint = lastLiftSamplePoint ?? .zero
    resetPickupForSuspension()
    facade.locomotion.invalidateSpatialRequest()
    facade.windowGeometrySensor.cancelDrag(generation: facade.windowGeometrySensor.dragGeneration)
    endLiftFeedback()
    if wasLifted {
      // End the telemetry recognizer and clear its blackboard velocities.
      facade.telemetryProducer.handleActorPickupDrop(at: lastPoint)
      onDesktopLiftShakeSessionEnded?()
    }
    guard releasePhysics else { return }
    facade.locomotion.clearPinnedWindowHost()
    facade.locomotion.endPickupFall()
    facade.floatingStage.cancelActiveGravityFall()
    facade.floatingStage.hideWindowDropLedgeIndicator()
    facade.floatingStage.dismissPrimaryBubble()
    facade.behavior.updateBehaviorTitle(nil)
    facade.transitions.commitLanding(intent: "idle.front", reason: "取消拎起", nowMs: CoreClock.nowMs())
    facade.behavior.rescheduleDecision()
  }

  func advanceLiftReaction() {
    if isLiftedNow {
      liftedElapsedSeconds += 1
      if liftedElapsedSeconds == 4 {
        let dangleThoughts = ["行吧…挂着看风景也行…", "再不放我下去，脚丫都要晃酸啦…"]
        facade.floatingStage.showPrimaryThought(dangleThoughts[facade.behavior.thoughtCycleIndex % dangleThoughts.count], mood: .curious, duration: 3.4)
        facade.behavior.advanceThoughtCycle()
      } else if liftedElapsedSeconds == 9 {
        facade.floatingStage.showPrimaryBubble("你到底要把我搬去哪儿呀…", style: .speech, duration: 2.8)
      }
    } else {
      liftedElapsedSeconds = 0
    }
  }

  func recordInteraction(_ summary: String) { lastInteractionSummary = summary }
  func setSilentSleep(_ active: Bool) { isContinuousSilentSleep = active }
  func resetDreamClock() { sleepDreamThoughtSeconds = 0 }
  func advanceDreamClock() {
    sleepDreamThoughtSeconds += 1
    if sleepDreamThoughtSeconds >= 32 {
      sleepDreamThoughtSeconds = 0
      let dreamLines = ["zZ…", "活着就行，偶尔喘气…", "梦里飘过一块香脆燕麦饼…"]
      facade.floatingStage.showPrimaryThought(dreamLines[facade.behavior.thoughtCycleIndex % dreamLines.count], mood: .cozy, duration: 3.6)
      facade.behavior.advanceThoughtCycle()
    }
  }

  func clearPendingDizziness() { pendingLiftShakeDizzy = false }

  private var pickupShowcaseReleaseWorkItem: DispatchWorkItem?
  private var rapidPokeEscalationCount: Int = 0
  private var petRubPoseRotationCount: Int = 0
  private(set) var isLiftedNow: Bool = false
  private(set) var lastInteractionSummary: String = "等待互动"
  @ObservationIgnored private var interactionStartedAt: Date?
  private var lastTouchAt: Date?
  private var liftedElapsedSeconds: Int = 0
  private var desktopLiftShake = DesktopLiftShakeTracker()
  private(set) var pendingLiftShakeDizzy: Bool = false
  private var lastLiftSamplePoint: NSPoint? = nil
  private var lastLiftSampleMs: Int64 = 0
  private var lastLiftDirX: Int = 0
  private var liftShakeReversals: Int = 0
  private var lastLiftShakeBubbleMs: Int64 = 0

  // Pure-Clay Declarative QBE & Beat Choreography State (Axiom 2: ONLY sustained story-fork states)
  private(set) var qbeSceneGeneration: UInt64 = 0
  private var scheduledBeatTasks: [Task<Void, Never>] = []
  private var pendingQBETriggerForTesting: (@MainActor () -> Void)? = nil
  private var sleepDreamThoughtSeconds: Int = 0
  private(set) var isContinuousSilentSleep: Bool = false
  /// Set `true` in headless unit tests so QBE beat cues fire synchronously via `fireScheduledQBEForTesting()` without real sleeps.
  var skipsQuickBeatDelayForTesting: Bool = false

  var isFeedingEnabled: Bool {
    facade.registry.feedingAdapter.isEnabled
  }

  var hungerPace: HungerPace {
    facade.registry.feedingAdapter.hungerPace
  }

  func setFeedingEnabled(_ enabled: Bool) {
    let nowMs = CoreClock.nowMs()
    facade.registry.setFeedingEnabled(enabled, nowMs: nowMs)
    facade.rules.feedingEnabled = enabled
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    facade.behavior.syncTracesFromHub()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  func setHungerPace(_ pace: HungerPace) {
    let nowMs = CoreClock.nowMs()
    facade.registry.setHungerPace(pace, nowMs: nowMs)
    facade.rules.hungerPace = pace
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    facade.behavior.syncTracesFromHub()
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  func activeCravingSnapshot() -> (snack: SnackKind, line: String)? {
    facade.registry.feedingAdapter.activeCravingSnapshot(nowMs: CoreClock.nowMs())
  }

  /// Slice 2+: Feeds a snack to Adult Naiwa with 3D prop parabolic toss, flavor chemistry, craving fulfillment & pre-wired eat-clip slots!
  @discardableResult
  func feedSnack(_ snack: SnackKind, source: String = "观测台", launchScreenPoint: NSPoint? = nil) -> FeedingOutcome {
    let nowMs = CoreClock.nowMs()
    if !facade.floatingStage.isActive {
      facade.floatingStage.setActive(true)
    }
    let beforeAffect = facade.behavior.affectState
    let outcome = facade.registry.feedingAdapter.feed(snack, currentAffect: beforeAffect, nowMs: nowMs)
    facade.behavior.recordAffect(.fedSnack(outcome: outcome), nowMs: nowMs)
    facade.registry.memoryAdapter.syncPersistentAffection(facade.behavior.affectState.affection)

    if outcome.accepted {
      facade.registry.memoryAdapter.recordEpisodicEvent("feed", nowMs: nowMs)
      let memTitle = outcome.fulfilledCraving
        ? "命中嘴馋心愿：\(snack.displayName)"
        : (outcome.isPickyRepeat
          ? "连吃 \(outcome.consecutiveSameCount) 次\(snack.displayName)（有点腻）"
          : "刚吃了\(snack.displayName)")
      let memDetail = outcome.triggersSpicyDance
        ? "吃了神秘辣椒，辣得停不下来！"
        : (outcome.isPickyRepeat ? "同款连吃超过 2 次，下次换个口味吧" : "味觉记忆保持 45 秒")
      facade.registry.memoryAdapter.recordWorking(
        kind: "recent_snack",
        title: memTitle,
        detail: memDetail,
        ttlSeconds: 45,
        intensity: outcome.triggersSpicyDance || outcome.fulfilledCraving ? 1.5 : 1.0,
        nowMs: nowMs
      )
    } else if outcome.isTooFull {
      facade.registry.memoryAdapter.recordWorking(
        kind: "too_full",
        title: "吃太饱啦（饱食 \(Int(round(beforeAffect.satiety)))）",
        detail: "触发吃撑消食保护，稍后再喂主食吧",
        ttlSeconds: 20,
        intensity: 0.9,
        nowMs: nowMs
      )
    }

    lastInteractionSummary = outcome.accepted
      ? "投喂「\(snack.displayName)」→ \(outcome.reactionKind.rawValue)"
      : "吃撑消食「\(snack.displayName)」"

    // Beat 0 (0ms toss anticipation on live throw): quick lively reaction while snack arcs in mid-air!
    if !facade.floatingStage.skipsSnackFlightAnimationForTesting && outcome.accepted && !facade.behavior.isFocusProtectedNow {
      let catchCues = ["哇，有零嘴！", "接住！", "飞过来啦！", "张嘴接招！"]
      let cue = catchCues[facade.behavior.thoughtCycleIndex % catchCues.count]
      facade.behavior.advanceThoughtCycle()
      facade.floatingStage.showPrimaryBubble(cue, style: .spark, duration: 0.85)
    }

    let formIdForToss = self.facade.kernel.stateStore.profile.activeFormId
    let eatSlotAvailable = self.facade.kernel.packRegistry.preferredIntent(
      snack.preferredEatClipIntent,
      fallback: "__missing_eat_slot__",
      formId: formIdForToss
    ) == snack.preferredEatClipIntent
    let curIntentForToss = self.facade.currentPrimaryIntent
    let willPlayBespokeEatClip = outcome.accepted
      && !outcome.isPickyRepeat
      && outcome.reactionKind != .dryBiscuitWater
      && curIntentForToss != "emotion.grievance"
      && !(curIntentForToss == "sleep.prone" && snack != .warmMilk)
      && eatSlotAvailable

    facade.floatingStage.tossSnackToPrimaryActor(
      snack,
      from: launchScreenPoint,
      outcome: outcome,
      willPlayBespokeEatClip: willPlayBespokeEatClip
    ) { [weak self] in
      guard let self else { return }
      let feedNowMs = self.facade.transitions.stateMachine.nowMs()
      let prevIntent = self.facade.currentPrimaryIntent
      let formId = self.facade.kernel.stateStore.profile.activeFormId

      let resolveOrFallbackEatSlot: @MainActor (String) -> String = { fallback in
        self.facade.kernel.packRegistry.preferredIntent(snack.preferredEatClipIntent, fallback: fallback, formId: formId)
      }

      let scheduleSnackAftertasteThought: @MainActor (String?, TimeInterval) -> Void = { expectedIntent, delay in
        guard !self.facade.behavior.isFocusProtectedNow, outcome.reactionKind != .dryBiscuitWater else { return }
        let gen = self.qbeSceneGeneration
        let aftertaste = self.feedingAftertasteThought(for: snack, reactionKind: outcome.reactionKind)
        self.scheduleBeatCue(delaySeconds: delay, expectedIntent: expectedIntent, generation: gen) { [weak self] in
          guard let self,
                !self.isLiftedNow,
                !self.facade.behavior.isFocusProtectedNow,
                self.facade.transitions.stateMachine.activeQBESceneKey == nil,
                self.facade.transitions.activeScheduledPerformance == nil else { return }
          self.facade.floatingStage.showPrimaryThought(aftertaste.line, mood: aftertaste.mood, duration: 3.8)
        }
      }

      let commitFeedPerformance: @MainActor (String, String, Int, String?, [(intentId: String, title: String, holdSeconds: Int, source: String)]) -> Void = { targetIntent, reason, holdSeconds, bubble, followUps in
        self.cancelAllSceneChoreography(dismissQBE: true)
        self.facade.locomotion.stopSprintModeIfActive()
        self.facade.transitions.replaceFollowUps(followUps)
        if let bubble, !bubble.isEmpty {
          let isSparkReaction: Bool
          switch outcome.reactionKind {
          case .spicyRainWalk, .spicyDoubleDance, .iceFireComboLaugh, .poppingDanceBox, .cravingFulfilled, .energyOverloadDance:
            isSparkReaction = true
          default:
            isSparkReaction = false
          }
          self.facade.floatingStage.showPrimaryBubble(bubble, style: isSparkReaction ? .spark : .speech, duration: 3.8)
        }
        if targetIntent == "walk.normal" || targetIntent == "walk.strut" || targetIntent == "action.rain_walk" {
          self.facade.floatingStage.resetPatrolLegDistance()
        }
        let res = self.facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: targetIntent, source: .feeding, reason: reason))
        if res.accepted {
          if targetIntent == BasicDanceCatalog.water {
            self.facade.transitions.armHoldingCue(generation: res.generation)
          }
          self.facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: targetIntent, animated: true)
          self.facade.behavior.setBehavior(PetAutonomyController.intentTitle(targetIntent), seconds: PetAutonomyController.isOneShotIntent(targetIntent) ? 0 : holdSeconds)
          // Fire peak clay particles aligned to the brisk retimed bite/sip/pop/spicy beat inside bespoke 60fps eat.* clips!
          if targetIntent.hasPrefix("eat.") && !self.facade.floatingStage.skipsSnackFlightAnimationForTesting {
            let gen = self.qbeSceneGeneration
            let peakDelay: TimeInterval = (targetIntent == "eat.spicy_burst") ? 2.35 : 1.85
            let particleStyle: LayeredPetView.ClayFeedingParticleStyle = (targetIntent == "eat.spicy_burst") ? .spicySteam : .happyHearts
            self.scheduleBeatCue(delaySeconds: peakDelay, expectedIntent: targetIntent, generation: gen) { [weak self] in
              guard let self, !self.isLiftedNow else { return }
              self.facade.floatingStage.triggerPrimaryFeedingParticles(style: particleStyle)
            }
          }
          if BasicDanceCatalog.titles[targetIntent] != nil {
            scheduleSnackAftertasteThought(targetIntent, 5.4)
          } else if targetIntent != BasicDanceCatalog.water && !targetIntent.hasPrefix("eat.") {
            // Bespoke eat.* clips emit their warm wrap-up thought naturally on clip completion via PetSceneScript.naturalExitPolicy!
            scheduleSnackAftertasteThought(nil, 4.4)
          }
        }
        self.facade.behavior.rescheduleDecision()
      }

      // 1. Overfull digestion: cozy belly digest instead of sulky grievance!
      if outcome.isTooFull || outcome.reactionKind == .overfullDigest {
        self.facade.locomotion.stopSprintModeIfActive()
        self.facade.transitions.cancelFollowUps()
        self.facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
        self.facade.floatingStage.showPrimaryBubble(outcome.reactionBubble, style: .speech, duration: 3.4)
        if self.facade.locomotion.activeWindowHost != nil && prevIntent == "idle.front" {
          let res = self.facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .feeding, reason: "吃撑窗沿消食"))
          if res.accepted {
            self.facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
            self.facade.behavior.setBehavior("吃撑消食", seconds: 16)
          }
        } else {
          self.facade.floatingStage.setPrimaryLivingEmotion("happy")
        }
        self.facade.behavior.rescheduleDecision()
        return
      }

      // 2. Picky repeat complaint (respects grievance cooldown; showcases tsundere poses when grievance cools down!)
      if outcome.isPickyRepeat && !outcome.triggersSpicyDance {
        self.facade.locomotion.stopSprintModeIfActive()
        self.facade.transitions.cancelFollowUps()
        self.facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
        let grievanceCoolingDown = self.facade.behavior.memorySnapshot.hasActiveKind("recent_grievance")
          || self.facade.transitions.stateMachine.stimulusField.snapshot(at: feedNowMs).agitationCooldownRemainingMs > 0
        if prevIntent != "sit.ledge" && !grievanceCoolingDown {
          self.enterGrievanceScene(
            source: "挑食委屈",
            writeSource: .feeding,
            entryBubble: outcome.reactionBubble,
            holdSeconds: 20,
            nowMs: feedNowMs
          )
        } else if let tsunderePose = self.facade.transitions.pickPlayablePose(from: [NaiwaExpansionPoseCatalog.armsCrossed, NaiwaExpansionPoseCatalog.fingerWag]) {
          _ = self.facade.transitions.armExpansionPoseChoreographyIfNeeded(for: tsunderePose, customEntryLine: outcome.reactionBubble)
          let res = self.facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: tsunderePose, source: .feeding, reason: "挑食傲娇拒吃"))
          if res.accepted {
            self.facade.behavior.setBehavior(PetAutonomyController.intentTitle(tsunderePose), seconds: 0)
          }
          self.facade.behavior.rescheduleDecision()
        } else {
          self.facade.floatingStage.showPrimaryBubble(outcome.reactionBubble, style: .speech, duration: 3.2)
          self.facade.floatingStage.setPrimaryLivingEmotion("grumpy")
          self.facade.behavior.setBehavior(nil, seconds: 0)
          self.facade.behavior.rescheduleDecision()
        }
        return
      }

      // 3. Emotional rescues while grieving or napping
      if prevIntent == "emotion.grievance" && outcome.accepted && !outcome.triggersSpicyDance {
        self.forgiveGrievanceScene(source: "投喂哄好", writeSource: .feeding, nowMs: feedNowMs)
        return
      }
      if prevIntent == "sleep.prone" && outcome.accepted && snack != .warmMilk {
        self.triggerCaughtNappingWake(source: "投喂叫醒", writeSource: .feeding, nowMs: feedNowMs)
        return
      }

      // 4. Distinct 6-snack flavor chemistry & combo performances (bespoke 60fps eat.* first, chaining combo follow-ups)!
      self.facade.transitions.stateMachine.stimulusField.applyCareRelief(agitationRelief: 30, warmthGain: 22, nowMs: feedNowMs)
      switch outcome.reactionKind {
      case .spicyRainWalk:
        let target = resolveOrFallbackEatSlot("action.rain_walk")
        var followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] = []
        if target.hasPrefix("eat.") {
          let spicyPool = [
            NaiwaExpansionPoseCatalog.highKick,
            NaiwaExpansionPoseCatalog.shadowBox,
            "action.rain_walk",
          ]
          let chosen = spicyPool[self.facade.behavior.thoughtCycleIndex % spicyPool.count]
          self.facade.behavior.advanceThoughtCycle()
          if chosen == "action.rain_walk" || NaiwaExpansionPoseCatalog.isPlayable(chosen, in: self.facade.kernel.packRegistry, formId: formId) {
            followUps = [(intentId: chosen, title: PetAutonomyController.intentTitle(chosen), holdSeconds: 0, source: "辣劲散热功夫")]
          }
        }
        commitFeedPerformance(target, "神秘辣椒散热跑", 0, outcome.reactionBubble, followUps)

      case .spicyDoubleDance:
        let dance = self.facade.nextRotatedMusicDance(from: ["dance.social_shuffle", "dance.shadow_flow"]) ?? "action.rain_walk"
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: PetAutonomyController.intentTitle(dance), holdSeconds: 0, source: "双倍辣椒后劲大舞")] : []
        commitFeedPerformance(target, "双倍辣椒失控大舞", 0, outcome.reactionBubble, followUps)

      case .iceFireComboLaugh:
        let target = resolveOrFallbackEatSlot("emotion.laugh")
        let followUps = (target != "emotion.laugh") ? [(intentId: "emotion.laugh", title: PetAutonomyController.intentTitle("emotion.laugh"), holdSeconds: 0, source: "冰火组合破防大笑")] : []
        commitFeedPerformance(target, "辣+冰果汁冰火组合", 0, outcome.reactionBubble, followUps)

      case .dryBiscuitWater:
        let waterPlayable = BasicDanceCatalog.isPlayable(BasicDanceCatalog.water, in: self.facade.kernel.packRegistry, formId: formId)
        let target = waterPlayable ? BasicDanceCatalog.water : "emotion.happy"
        commitFeedPerformance(target, "连吃干饼干端水彩蛋", 0, outcome.reactionBubble, [])

      case .strutDigest:
        let target = resolveOrFallbackEatSlot("walk.strut")
        let followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] =
          target.hasPrefix("eat.")
          ? [(intentId: "walk.strut", title: PetAutonomyController.intentTitle("walk.strut"), holdSeconds: 8, source: "吃饱燕麦饼拽步消食")]
          : []
        commitFeedPerformance(target, "吃饱燕麦饼拽步消食", 10, outcome.reactionBubble, followUps)

      case .hipDanceBoost:
        let target = resolveOrFallbackEatSlot("dance.hip")
        var followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] = []
        if target.hasPrefix("eat.") {
          let boostChoices = ["dance.hip", NaiwaExpansionPoseCatalog.shadowBox, NaiwaExpansionPoseCatalog.greenGloves]
          let picked = boostChoices[self.facade.behavior.thoughtCycleIndex % boostChoices.count]
          self.facade.behavior.advanceThoughtCycle()
          if picked == "dance.hip" {
            followUps = [(intentId: "dance.hip", title: PetAutonomyController.intentTitle("dance.hip"), holdSeconds: 8, source: "元气果汁顶胯热身")]
          } else if NaiwaExpansionPoseCatalog.isPlayable(picked, in: self.facade.kernel.packRegistry, formId: formId) {
            followUps = [(intentId: picked, title: PetAutonomyController.intentTitle(picked), holdSeconds: 0, source: "元气果汁满电热身")]
          }
        }
        commitFeedPerformance(target, "元气果汁顶胯热身", 10, outcome.reactionBubble, followUps)

      case .energyOverloadDance:
        let dance = self.facade.nextRotatedMusicDance(from: ["dance.kpop_sync", "dance.synchronized_crew"]) ?? "dance.hip"
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: PetAutonomyController.intentTitle(dance), holdSeconds: 10, source: "满电元气汁律动大舞")] : []
        commitFeedPerformance(target, "满电元气汁律动大舞", 10, outcome.reactionBubble, followUps)

      case .cozyMilkNap:
        let eatTarget = resolveOrFallbackEatSlot("__none__")
        if eatTarget == snack.preferredEatClipIntent {
          let napIntent = (self.facade.locomotion.activeWindowHost != nil) ? "sit.ledge" : "sleep.prone"
          let napHold = (self.facade.locomotion.activeWindowHost != nil) ? 20 : self.resolveUndisturbedSleepSeconds(isManualTrigger: true)
          commitFeedPerformance(
            eatTarget,
            "热牛奶睡前咕嘟",
            0,
            outcome.reactionBubble,
            [(intentId: napIntent, title: PetAutonomyController.intentTitle(napIntent), holdSeconds: napHold, source: "热牛奶哄睡")]
          )
        } else {
          self.cancelAllSceneChoreography(dismissQBE: true)
          self.facade.locomotion.stopSprintModeIfActive()
          self.facade.transitions.cancelFollowUps()
          self.facade.floatingStage.showPrimaryBubble(outcome.reactionBubble, style: .speech, duration: 3.8)
          if self.facade.locomotion.activeWindowHost != nil {
            let res = self.facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .feeding, reason: "热牛奶窗沿放空"))
            if res.accepted {
              self.facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
              self.facade.behavior.setBehavior(PetAutonomyController.intentTitle("sit.ledge"), seconds: 20)
              scheduleSnackAftertasteThought("sit.ledge", 4.6)
            }
          } else {
            let hold = self.resolveUndisturbedSleepSeconds(isManualTrigger: true)
            _ = self.enterSleepProneScene(
              source: "热牛奶哄睡",
              writeSource: .feeding,
              isManualTrigger: true,
              explicitHoldSeconds: hold,
              suppressEntryThoughts: true,
              nowMs: feedNowMs
            )
            scheduleSnackAftertasteThought("sleep.prone", 4.6)
          }
          self.facade.behavior.rescheduleDecision()
        }

      case .poppingDanceBox:
        let dance = self.facade.nextRotatedMusicDance() ?? "dance.hip"
        let bubble = (dance == "dance.world_abandons_me")
          ? "嘶——抽到超酸跳跳糖了！感觉整个世界抛弃了我…"
          : outcome.reactionBubble
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: PetAutonomyController.intentTitle(dance), holdSeconds: 10, source: "跳跳糖解锁大舞盲盒")] : []
        commitFeedPerformance(target, "跳跳糖随机大舞盲盒", 10, bubble, followUps)

      case .cravingFulfilled:
        let dance = self.facade.nextRotatedMusicDance() ?? "emotion.laugh"
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: PetAutonomyController.intentTitle(dance), holdSeconds: 10, source: "嘴馋心愿高光加演")] : []
        commitFeedPerformance(target, "满足嘴馋心愿高光演出", 10, outcome.reactionBubble, followUps)

      case .bellyLaugh:
        let target = resolveOrFallbackEatSlot("emotion.laugh")
        let followUps = (target != "emotion.laugh") ? [(intentId: "emotion.laugh", title: PetAutonomyController.intentTitle("emotion.laugh"), holdSeconds: 0, source: "甜食开心破防大笑")] : []
        commitFeedPerformance(target, "投喂破防大笑", 0, outcome.reactionBubble, followUps)

      case .warmSmile, .overfullDigest, .pickyComplain:
        let fallback = (self.facade.behavior.affectState.mood >= 90) ? "emotion.laugh" : "emotion.happy"
        let target = resolveOrFallbackEatSlot(fallback)
        var followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] = []
        if snack == .creamCandy,
           target.hasPrefix("eat."),
           self.facade.behavior.affectState.mood >= 72,
           let sweetPose = self.facade.transitions.pickPlayablePose(from: [NaiwaExpansionPoseCatalog.cheekRest, NaiwaExpansionPoseCatalog.chinRestSquat]) {
          followUps = [(intentId: sweetPose, title: PetAutonomyController.intentTitle(sweetPose), holdSeconds: 0, source: "甜食开心托腮")]
        }
        commitFeedPerformance(target, "投喂开心", 0, outcome.reactionBubble, followUps)
      }
    }

    let deltaLine = "饱食 \(Int(round(beforeAffect.satiety)))→\(Int(round(facade.behavior.affectState.satiety))) · 精力 \(Int(round(beforeAffect.energy)))→\(Int(round(facade.behavior.affectState.energy))) · 心情 \(Int(round(beforeAffect.mood)))→\(Int(round(facade.behavior.affectState.mood)))"
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: source,
      headline: outcome.accepted ? "投喂「\(snack.displayName)」" : "吃撑消食「\(snack.displayName)」",
      humanSummary: outcome.summary,
      steps: [
        CausalTraceStep(stage: "1. 投喂输入", headline: snack.displayName, detail: "来源：\(source) · \(snack.tagline)"),
        CausalTraceStep(stage: "2. 口味化学", headline: "反应：\(outcome.reactionKind.rawValue)（连续 \(outcome.consecutiveSameCount) 次）", detail: outcome.fulfilledCraving ? "命中嘴馋心愿，亲密翻倍" : (outcome.isTooFull ? "饱食 ≥ 92 触发消食保护" : "风味反应正常触发")),
        CausalTraceStep(stage: "3. 代谢演化", headline: facade.behavior.affectState.emotion.label, detail: deltaLine),
        CausalTraceStep(stage: "4. 具身演出", headline: outcome.reactionBubble, detail: "吃相演出：\(PetAutonomyController.intentTitle(snack.preferredEatClipIntent))（\(snack.preferredEatClipIntent)）"),
      ],
      nowMs: nowMs
    )
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return outcome
  }

  func activitySnapshot() -> PetActivitySnapshot {
    var snapshot = PetActivitySnapshot()
    snapshot.currentIntent = facade.currentPrimaryIntent
    snapshot.isMidairLocked = facade.transitions.stateMachine.phase.isMidairLocked || facade.floatingStage.isPerformingAnyMidairPhysics
      || isLiftedNow || facade.locomotion.isFallingFromPickup
    snapshot.isTransitionLocked = facade.transitions.stateMachine.phase.isLockedTransition || facade.transitions.isPlayingTransitionQueue
    let now = Date()
    let rubbing = facade.floatingStage.primaryActorPanel?.petView.isActivelyHeadRubbing == true
    let touching = lastTouchAt.map { now.timeIntervalSince($0) < 0.35 } ?? false
    let interacts = facade.theater.isBrainThinking || rubbing || touching
    if interacts && interactionStartedAt == nil {
      interactionStartedAt = facade.theater.chatThinkingStartedAt ?? now
    } else if !interacts {
      interactionStartedAt = nil
    }
    snapshot.isInteractingOrThinking = interacts
    snapshot.activeInteractionDurationSec = interactionStartedAt.map { now.timeIntervalSince($0) } ?? 0
    snapshot.isUserTriggeredPerformance = facade.transitions.userTriggeredPerformanceIntent == snapshot.currentIntent &&
      BasicDanceCatalog.protectedUserPerformances.contains(snapshot.currentIntent)
    snapshot.isFullscreenOrMeeting = facade.behavior.isFocusProtectedNow
    snapshot.isGamingApp = facade.behavior.worldState.appCategory == .gaming
    return snapshot
  }

  func injectSandboxRapidPoke() {
    let nowMs = facade.transitions.stateMachine.nowMs()
    var count = 0
    for i in 0..<4 {
      let t = nowMs + Int64(i * 150)
      count = facade.registry.memoryAdapter.recordPoke(nowMs: t)
      _ = facade.transitions.stateMachine.stimulusField.applyPoke(allowsAgitationEdge: true, nowMs: t)
    }
    facade.behavior.recordAffect(.singleTap(rapidCount: count), nowMs: nowMs + 600)
    facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.44)
    facade.transitions.cancelFollowUps()
    facade.locomotion.stopSprintModeIfActive()
    if facade.currentPrimaryIntent != "sit.ledge" {
      enterGrievanceScene(
        source: "连戳委屈",
        writeSource: .explicitMenu,
        entryBubble: "哼…戳这么多下，肚皮都快扁了…",
        holdSeconds: 22,
        nowMs: nowMs + 600
      )
    } else {
      facade.floatingStage.setPrimaryLivingEmotion("grumpy")
      facade.behavior.setBehavior(nil, seconds: 0)
      facade.floatingStage.showPrimaryBubble("哼…戳这么多下，肚皮都快扁了…", duration: 2.4)
    }
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: "沙盒实验",
      headline: "注入「连戳 \(count) 次」→ 进入委屈抱肚",
      humanSummary: "已写入工作记忆（22s 遗忘），进入 60fps 委屈抱肚并挂载 QBE 等哄",
      steps: [
        CausalTraceStep(stage: "1. 感知输入", headline: "模拟连戳 \(count) 次", detail: "8 秒窗口内高频点击"),
        CausalTraceStep(stage: "2. 记忆写入", headline: "工作记忆：连续被戳 \(count) 次", detail: "TTL 22 秒，驱动情绪切至「\(facade.behavior.affectState.emotion.label)」"),
        CausalTraceStep(stage: "3. 情感演化", headline: "心情降至 \(Int(round(facade.behavior.affectState.mood)))", detail: facade.behavior.affectState.innerMonologue),
      ],
      nowMs: nowMs + 600
    )
    facade.refreshAllPlaneSnapshots(nowMs: nowMs + 600, applySpatialMovement: false)
  }

  func resumeSleepCountdownIfLeavingSilentLock() {
    guard facade.currentPrimaryIntent == "sleep.prone", isContinuousSilentSleep, facade.behavior.initiativeLevel != .silent, !facade.behavior.isFocusProtectedNow else { return }
    isContinuousSilentSleep = false
    if facade.behavior.activeBehaviorRemainingSeconds == 0 {
      facade.behavior.updateRemainingSeconds(resolveUndisturbedSleepSeconds(isManualTrigger: false))
    }
  }

  // MARK: - Direct Manual State Trigger (Console / Right-Click Menu)

  func cancelPickupShowcaseAndFall() {
    pickupShowcaseReleaseWorkItem?.cancel()
    pickupShowcaseReleaseWorkItem = nil
    facade.locomotion.endPickupFall()
    facade.floatingStage.cancelActiveGravityFall()
    facade.floatingStage.hideWindowDropLedgeIndicator()
    facade.transitions.releaseCancelledFlight()
  }
  var liftFeedbackOwner: (() -> UUID?)?
  var onCancelLiftEffects: ((LiftSessionToken) -> Void)?
  private(set) var activeLiftToken: LiftSessionToken?

  /// A host may deliver a physical lift via the local pickup recognizer or the external
  /// drag recognizer's first reversal. Both end at the same release/cancel boundary.
  func beginLiftFeedback(owner: UUID) {
    guard let view = facade.floatingStage.primaryActorPanel?.petView, facade.floatingStage.isActive else { return }
    if let activeLiftToken, activeLiftToken.mountGeneration == view.mountGeneration,
       activeLiftToken.ownerActivationID == owner { return }
    activeLiftToken = LiftSessionToken(sessionID: UUID(), mountGeneration: view.mountGeneration,
                                       ownerActivationID: owner)
  }

  func endLiftFeedback() {
    if let activeLiftToken { onCancelLiftEffects?(activeLiftToken) }
    activeLiftToken = nil
    facade.floatingStage.primaryActorPanel?.petView.endTimedOverlay()
  }

  func handlePointerStartleMicroReaction() {
    let calmStartleEligible = (facade.currentPrimaryIntent == "idle.front" || facade.currentPrimaryIntent == "sit.ledge" || facade.currentPrimaryIntent == "walk.normal")
    guard !isLiftedNow,
          !facade.locomotion.isFallingFromPickup,
          !facade.locomotion.isSidePeekInTransit,
          !facade.floatingStage.isPerformingAnyMidairPhysics,
          !facade.floatingStage.isQuickBeatEventActive,
          !facade.transitions.stateMachine.phase.isLockedTransition,
          facade.behavior.activeBlockReason == nil,
          calmStartleEligible else { return }
    let nowMs = CoreClock.nowMs()
    if facade.currentPrimaryIntent == "idle.front" {
      facade.floatingStage.setPrimaryLivingEmotion("curious")
    }
    // Keep startle spark crisp & non-spammy (>= 25s cooldown), escalating into defensive martial poses when idle!
    if nowMs - facade.behavior.lastStartleBubbleMs >= 25_000 {
      facade.behavior.lastStartleBubbleMs = nowMs
      if facade.currentPrimaryIntent == "idle.front",
         facade.behavior.affectState.energy >= 45,
         !facade.behavior.memorySnapshot.hasActiveKind("recent_startle_pose") {
        facade.registry.memoryAdapter.recordWorking(
          kind: "recent_startle_pose",
          title: "刚被突然吓出条件反射防守姿态",
          detail: "65 秒冷却，保留惊喜感",
          ttlSeconds: 65,
          intensity: 0.9,
          nowMs: nowMs
        )
        facade.behavior.refreshMemory(nowMs: nowMs)
        let defensivePool = [
          NaiwaExpansionPoseCatalog.battleStance,
          NaiwaExpansionPoseCatalog.kungfu,
          NaiwaExpansionPoseCatalog.defiance,
        ]
        if let posed = facade.transitions.launchExpansionPoseReaction(
          from: defensivePool,
          source: "受惊防守反射",
          writeSource: .autonomousTimer,
          customEntryLine: "哇吓我一跳！条件反射进入防卫姿态！",
          nowMs: nowMs
        ) {
          NativeAudioPlayer.shared.playFoley(.gasp, nowMs: nowMs)
          lastInteractionSummary = "鼠标突袭 → \(PetAutonomyController.intentTitle(posed))"
          return
        }
      }
      let msg = (facade.currentPrimaryIntent == "sit.ledge") ? "哇，差点从窗沿滑下去！" : "哇，吓我一跳！"
      facade.floatingStage.showPrimaryBubble(msg, style: .spark, duration: 2.0)
    }
  }

  private func feedingAftertasteThought(
    for snack: SnackKind,
    reactionKind: FeedingReactionKind
  ) -> (line: String, mood: PetThoughtMood) {
    let pick: ([String]) -> String = { [self] lines in
      let line = lines[self.facade.behavior.thoughtCycleIndex % lines.count]
      self.facade.behavior.advanceThoughtCycle()
      return line
    }
    switch reactionKind {
    case .spicyDoubleDance, .energyOverloadDance, .poppingDanceBox, .cravingFulfilled:
      return (
        pick([
          "这零嘴后劲太足了，脚底跟装了弹簧似的♪",
          "节奏彻底带起来了！你看着我跳是不是很解压♪",
          "嘴里还留着香味，顺手把今天份快乐拉满♪",
        ]),
        .music
      )
    case .spicyRainWalk:
      return (pick(["嘶哈…还是有点辣，但淋完雨好痛快呀…", "下次吃辣椒之前，是不是得先备杯冰果汁…"]), .curious)
    case .iceFireComboLaugh, .bellyLaugh:
      return (pick(["哈哈哈回想起来还是觉得太爽了…", "圆肚皮都被逗得一抖一抖的，今天真开心…"]), .laugh)
    case .cozyMilkNap:
      return (pick(["zZ…嘴角还留着暖暖的奶香味…", "热牛奶的后劲上来了，世界变得毛茸茸的…"]), .cozy)
    case .strutDigest:
      return (pick(["燕麦脆饼真的顶饿，巡街步伐都更有底气了…", "吃饱溜达两步，感觉圆肚皮刚刚好…"]), .cozy)
    case .hipDanceBoost:
      return (pick(["元气汁喝完神清气爽，精神状态领先版本♪", "嗯哼，电量满格，陪你继续冲刺！"]), .music)
    default:
      switch snack {
      case .creamCandy:
        return (pick(["嘴里还留着一丝奶油甜味，偷偷开心一会儿…", "被投喂甜食的感觉，像晒到了暖烘烘的太阳…"]), .cozy)
      default:
        return (pick(["刚刚那口零嘴真不错，谢谢投喂呀～", "被好好惦记着的感觉真好…"]), .cozy)
      }
    }
  }

  /// Axiom 1: 0ms instant left-click handler — ZERO double-click wait timer, ZERO hidden body-zone split.
  func handleActorTap(clickCount: Int, zone: PetBodyZone = .head) {
    _ = clickCount
    _ = zone
    handlePoke()
  }

  /// Compatibility entry point forwarding directly to 0ms `handlePoke()`.
  func executeSingleClickAction(zone: PetBodyZone = .head) {
    _ = zone
    handlePoke()
  }

  /// Layer 1 -> Layer 4 unified 0ms left-click physical Poke.
  func handlePoke() {
    lastTouchAt = Date()
    if facade.locomotion.isFallingFromPickup || facade.floatingStage.isPerformingAnyMidairPhysics || isLiftedNow { return }
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.syncTestLifecycleOverrideIfNeeded()

    switch facade.rules.singleClickAction {
    case .disabled:
      lastInteractionSummary = "左键轻戳已忽略（规则关闭）"
      facade.behavior.appendAudit(category: .blocked, source: "左键轻戳", headline: "忽略轻戳", detail: "规则配置为「关闭」")
      return
    case .idle:
      let previous = facade.currentPrimaryIntent
      let res = facade.transitions.commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: "idle.front",
          source: .directPoke,
          priority: .p1ExplicitUser,
          reason: "左键回待机",
          applyRefractoryLock: false
        ),
        beforeKernelTransition: { [weak self] in
          self?.facade.transitions.cancelFollowUps()
          self?.cancelAllSceneChoreography(dismissQBE: true)
          self?.facade.floatingStage.clearPrimaryOneShotChoreography()
        }
      )
      guard res.accepted else { return }
      facade.transitions.stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
      facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
      facade.behavior.setBehavior(nil, seconds: 0)
      facade.behavior.rescheduleDecision()
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
      facade.floatingStage.showPrimaryBubble("收到，站好～", duration: 1.7)
      lastInteractionSummary = "轻戳 → 回待机"
      facade.behavior.appendAudit(category: .interaction, source: "左键轻戳", headline: "打断 \(PetAutonomyController.intentTitle(previous)) → 松弛待机", detail: "按规则配置直接回待机")
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    case .think:
      break
    }

    // Graceful 2nd-poke escape hatch for long 10–29s music performances so the user can always pause cleanly.
    if BasicDanceCatalog.titles[facade.currentPrimaryIntent] != nil,
       facade.transitions.stateMachine.phase == .performing(intent: facade.currentPrimaryIntent),
       facade.transitions.stateMachine.inStatePokeResponseCount >= 1 {
      NativeAudioPlayer.shared.playFoley(.poke, nowMs: nowMs)
      facade.stopActivePerformance(source: "轻戳收舞", bubble: "行吧先收势，等你忙完再跳～")
      return
    }

    if (facade.currentPrimaryIntent == "idle.front" || facade.currentPrimaryIntent == "emotion.happy" || facade.floatingStage.playbackEvents.isDropIntent(facade.currentPrimaryIntent)),
       facade.onRecentPluginPokeIntercept?() == true {
      NativeAudioPlayer.shared.playFoley(.poke, nowMs: nowMs)
      facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    let directive = facade.transitions.admitInput(
      .poke,
      nowMs: nowMs
    )
    // Alternate flagship `emotion.grievance` story-fork (1st, 3rd...) with feisty Phase 2 counter-stances (2nd, 4th...)
    // so both sulky belly-hug QBE and `以下犯上 / 功夫奶蛙 / 战斗姿态` shine naturally on repeated teasing.
    if case .transition(let out, _, _, _) = directive,
       out.targetIntent == "emotion.grievance" {
      let escalation = rapidPokeEscalationCount
      rapidPokeEscalationCount += 1
      if escalation % 2 == 1, let counterPose = pickPlayablePokeCounterPose() {
        NativeAudioPlayer.shared.playFoley(.gasp, nowMs: nowMs)
        let line = facade.catalog.choreographies[counterPose]?.pokeLine
        cancelAllSceneChoreography(dismissQBE: true)
        facade.floatingStage.clearPrimaryOneShotChoreography()
        _ = facade.transitions.armExpansionPoseChoreographyIfNeeded(for: counterPose, customEntryLine: line)
        let res = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: counterPose, source: .directPoke, reason: "连戳反击", applyRefractoryLock: true)
        )
        if res.accepted {
          facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: counterPose, animated: true)
          facade.behavior.setBehavior(PetAutonomyController.intentTitle(counterPose), seconds: 0)
          facade.behavior.rescheduleDecision()
        }
        facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
        return
      }
    }
    if case .transition(let out, _, _, _) = directive, out.targetIntent == "emotion.grievance" {
      NativeAudioPlayer.shared.playFoley(.gasp, nowMs: nowMs)
    } else if case .suppress = directive {
      // suppressed silently
    } else {
      NativeAudioPlayer.shared.playFoley(.poke, nowMs: nowMs)
    }
    executeDirective(directive, sourceLabel: "左键轻戳", nowMs: nowMs)
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Layer 1 -> Layer 4 unified whole-body hover back-and-forth PetRub (soothe / pet / tickle).
  func handlePetRubGesture(reversals: Int = 3, totalTravelPt: Double = 80.0) {
    if facade.locomotion.isFallingFromPickup || facade.floatingStage.isPerformingAnyMidairPhysics || isLiftedNow { return }
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.syncTestLifecycleOverrideIfNeeded()

    let directive = facade.transitions.admitInput(
      .petRub(reversals: max(1, reversals), totalTravelPt: max(1.0, totalTravelPt)),
      nowMs: nowMs
    )
    // Rotate warm affectionate poses (`cheek_rest` / `chin_rest_squat`) on every 3rd idle rub
    // while keeping the signature tsundere head-pet dodge intact on 1st & 2nd rubs!
    if facade.currentPrimaryIntent == "idle.front",
       case .transition(let out, _, _, _) = directive,
       out.armsHeadPetChoreography {
      petRubPoseRotationCount += 1
      if petRubPoseRotationCount % 3 == 0 {
        NativeAudioPlayer.shared.playFoley(.rubWarm, nowMs: nowMs)
        if let poseId = facade.transitions.launchExpansionPoseReaction(
          from: [NaiwaExpansionPoseCatalog.cheekRest, NaiwaExpansionPoseCatalog.chinRestSquat],
          source: "顺毛贴贴",
          writeSource: .directPetRub,
          customEntryLine: "唔…手心暖暖的，那就乖乖歪头给你多贴一会儿～",
          applyRefractoryLock: true,
          nowMs: nowMs
        ) {
          facade.behavior.recordAffect(.slowBrainImpulse(moodDelta: 6, affectionDelta: 4, innerMonologue: "被顺毛揉得软乎乎的"), nowMs: nowMs)
          facade.registry.memoryAdapter.syncPersistentAffection(facade.behavior.affectState.affection)
          lastInteractionSummary = "来回轻抚 → \(PetAutonomyController.intentTitle(poseId))"
          facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
          return
        }
      }
    }
    if case .suppress = directive {
      // suppressed silently
    } else {
      NativeAudioPlayer.shared.playFoley(.rubWarm, nowMs: nowMs)
    }
    executeDirective(directive, sourceLabel: "来回轻抚", nowMs: nowMs)
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Deprecated alias kept strictly for external callers; routes identically into whole-body `handlePetRubGesture`.
  func handleHeadRubGesture() {
    handlePetRubGesture(reversals: 3, totalTravelPt: 80.0)
  }

  /// Explicit P1 handler when user clicks a pill on an active Pure-Clay QBE card.
  func handleQuickBeatOptionSelection(sceneKey: String, optionId: String) {
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.syncTestLifecycleOverrideIfNeeded()
    let directive = facade.transitions.admitInput(
      .explicitChoice(.quickBeatOption(sceneKey: sceneKey, optionId: optionId)),
      nowMs: nowMs
    )
    if optionId == "catch_awake" {
      NativeAudioPlayer.shared.playFoley(.gasp, nowMs: nowMs)
    } else if case .suppress = directive {
      // suppressed
    } else {
      NativeAudioPlayer.shared.playFoley(.qbeSelect, nowMs: nowMs)
    }
    executeDirective(directive, sourceLabel: "QBE明牌选择", nowMs: nowMs)
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Executes one pure `PetEngineDirective` produced by `PetCore.PetActionStateMachine`.
  private func executeDirective(_ directive: PetEngineDirective, sourceLabel: String, nowMs: Int64) {
    switch directive {
    case .tactileInPlace(
      let jelly,
      let bubbleTone,
      let line,
      let holdExt,
      let maxHold,
      let energyDelta,
      let moodDelta,
      let affectionDelta,
      let livingEmotionHint,
      let dismissesQBE,
      let auditHeadline
    ):
      if dismissesQBE {
        facade.floatingStage.dismissPrimaryQuickBeatEvent()
      }
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      if energyDelta != 0 {
        let nextE = min(100.0, max(0.0, facade.behavior.affectState.energy + energyDelta))
        facade.behavior.setEnergy(nextE, nowMs: nowMs)
      }
      if moodDelta != 0 || affectionDelta != 0 {
        facade.behavior.recordAffect(.slowBrainImpulse(moodDelta: moodDelta, affectionDelta: affectionDelta, innerMonologue: line), nowMs: nowMs)
        facade.registry.memoryAdapter.syncPersistentAffection(facade.behavior.affectState.affection)
      }
      if holdExt > 0 {
        facade.behavior.updateRemainingSeconds(min(maxHold, max(10, facade.behavior.activeBehaviorRemainingSeconds + holdExt)))
      }
      if let hint = livingEmotionHint, facade.currentPrimaryIntent == "idle.front" {
        facade.behavior.activeLivingEmotionKey = hint
        facade.floatingStage.setPrimaryLivingEmotion(hint)
      }
      if let tone = bubbleTone, let text = line, !text.isEmpty {
        showScriptBubble(text, tone: tone, intentHint: facade.currentPrimaryIntent, duration: tone == .thought ? 3.2 : 2.6)
      }
      lastInteractionSummary = auditHeadline
      facade.behavior.appendAudit(category: .interaction, source: sourceLabel, headline: auditHeadline, detail: line ?? "软泥轻触微弹")

    case .tactileAndPulseQBE(let jelly, let sceneKey, let reason):
      // Axiom 2 Single-Source QBE Contract: zero hidden body logic while QBE card is lit!
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      facade.floatingStage.pulsePrimaryQuickBeatCardHighlight()
      lastInteractionSummary = "QBE 明牌亮起中 · 轻戳微弹并微亮提示卡片"
      facade.behavior.appendAudit(category: .interaction, source: sourceLabel, headline: "身体轻戳提示明牌 QBE（\(sceneKey)）", detail: reason)

    case .transition(let outcome, let priority, let writeSource, let dismissesQBE):
      let previous = facade.currentPrimaryIntent
      if outcome.targetIntent == "emotion.grievance" {
        if outcome.jellyStrength > 0.01 {
          facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(outcome.jellyStrength))
        }
        facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
        _ = enterGrievanceScene(
          source: outcome.reason,
          writeSource: writeSource,
          entryBubble: outcome.entryLine.isEmpty ? "哼…戳这么多下，肚皮都快扁了…" : outcome.entryLine,
          holdSeconds: Int.random(in: 18...25),
          nowMs: nowMs
        )
        return
      }
      if outcome.targetIntent == "idle.front" && previous == "emotion.grievance" {
        forgiveGrievanceScene(source: outcome.reason, writeSource: writeSource, nowMs: nowMs)
        return
      }
      if outcome.targetIntent == "idle.front" && previous == "sleep.prone" {
        triggerCaughtNappingWake(source: outcome.reason, writeSource: writeSource, nowMs: nowMs)
        return
      }

      let res = facade.transitions.commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: outcome.targetIntent,
          source: writeSource,
          priority: priority,
          reason: outcome.reason,
          applyRefractoryLock: outcome.targetIntent != "idle.front"
        ),
        beforeKernelTransition: { [weak self] in
          guard let self else { return }
          self.facade.transitions.cancelFollowUps()
          self.facade.locomotion.stopSprintModeIfActive()
          self.cancelAllSceneChoreography(dismissQBE: dismissesQBE)
          if outcome.armsHeadPetChoreography {
            self.armHeadPetChoreography(generation: self.qbeSceneGeneration)
          } else {
            self.facade.floatingStage.clearPrimaryOneShotChoreography()
          }
        }
      )
      guard res.accepted else { return }

      if outcome.jellyStrength > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(outcome.jellyStrength))
      }
      if outcome.energyDelta != 0 {
        let nextE = min(100.0, max(0.0, facade.behavior.affectState.energy + outcome.energyDelta))
        facade.behavior.setEnergy(nextE, nowMs: nowMs)
      }
      if outcome.moodDelta != 0 || outcome.affectionDelta != 0 {
        facade.behavior.recordAffect(.slowBrainImpulse(moodDelta: outcome.moodDelta, affectionDelta: outcome.affectionDelta, innerMonologue: outcome.entryLine), nowMs: nowMs)
        facade.registry.memoryAdapter.syncPersistentAffection(facade.behavior.affectState.affection)
      }
      if let memKind = outcome.workingMemoryKind,
         let memTitle = outcome.workingMemoryTitle,
         let memDetail = outcome.workingMemoryDetail {
        facade.registry.memoryAdapter.recordWorking(
          kind: memKind,
          title: memTitle,
          detail: memDetail,
          ttlSeconds: outcome.workingMemoryTTL,
          intensity: 0.9,
          nowMs: nowMs
        )
      }

      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: outcome.targetIntent, animated: true)
      if outcome.targetIntent == "idle.front" {
        facade.behavior.setBehavior(nil, seconds: 0)
      } else if PetAutonomyController.isOneShotIntent(outcome.targetIntent) {
        facade.behavior.setBehavior(outcome.armsHeadPetChoreography ? "傲娇躲摸头" : PetAutonomyController.intentTitle(outcome.targetIntent), seconds: 0)
      } else {
        let targetScript = facade.transitions.stateMachine.scriptRegistry.script(for: outcome.targetIntent)
        if case .sustained(let minS, let maxS, _) = targetScript.playbackKind {
          facade.behavior.updateRemainingSeconds(Int.random(in: minS...max(minS, maxS)))
        } else {
          facade.behavior.updateRemainingSeconds(0)
        }
        facade.behavior.updateBehaviorTitle(targetScript.displayName)
      }
      facade.behavior.rescheduleDecision()

      if !outcome.armsHeadPetChoreography && !outcome.entryLine.isEmpty {
        showScriptBubble(outcome.entryLine, tone: outcome.bubbleTone, intentHint: outcome.targetIntent, duration: 2.8)
      }
      if let followUp = outcome.followUpLine, !followUp.isEmpty {
        let gen = qbeSceneGeneration
        if skipsQuickBeatDelayForTesting {
          showScriptBubble(followUp, tone: .speech, intentHint: outcome.targetIntent, duration: 3.2)
        } else {
          scheduleBeatCue(delaySeconds: max(0.3, outcome.followUpDelaySeconds), expectedIntent: outcome.targetIntent, generation: gen) { [weak self] in
            self?.showScriptBubble(followUp, tone: .speech, intentHint: outcome.targetIntent, duration: 3.2)
          }
        }
      }

      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      lastInteractionSummary = "\(sourceLabel) → \(outcome.armsHeadPetChoreography ? "傲娇躲摸头" : PetAutonomyController.intentTitle(outcome.targetIntent))"
      facade.behavior.appendAudit(
        category: .interaction,
        source: sourceLabel,
        headline: "\(PetAutonomyController.intentTitle(previous)) → \(PetAutonomyController.intentTitle(outcome.targetIntent))（\(outcome.reason)）",
        detail: chain.isEmpty ? outcome.entryLine : "衔接：\(chain.joined(separator: " → "))"
      )
      facade.behavior.recordCausalTrace(
        category: .interaction,
        source: sourceLabel,
        headline: "\(sourceLabel) → \(PetAutonomyController.intentTitle(outcome.targetIntent))",
        humanSummary: "\(outcome.reason) · 心情 \(Int(round(facade.behavior.affectState.mood)))",
        steps: [
          CausalTraceStep(stage: "1. 物理手势", headline: sourceLabel, detail: "零冲突 3 手势引擎"),
          CausalTraceStep(stage: "2. 刺激场与脚本", headline: outcome.reason, detail: "烦躁 \(Int(round(facade.transitions.stateMachine.stimulusField.agitation))) · 愉悦 \(Int(round(facade.transitions.stateMachine.stimulusField.sootheWarmth)))"),
          CausalTraceStep(stage: "5. 具身输出", headline: PetAutonomyController.intentTitle(outcome.targetIntent), detail: chain.isEmpty ? "直接进入" : chain.joined(separator: " → ")),
        ],
        nowMs: nowMs
      )

    case .openQBE(let policy, let jelly, let fallbackThought):
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      if allowsQuickBeatPopup {
        presentDeclarativeQBE(policy, generation: qbeSceneGeneration)
        lastInteractionSummary = "\(sourceLabel) → 弹出明牌 QBE（\(policy.sceneKey)）"
        facade.behavior.appendAudit(
          category: .interaction,
          source: sourceLabel,
          headline: "弹出明牌分叉卡片（\(policy.sceneKey)）",
          detail: "\(policy.promptText)｜\(policy.defaultTrajectoryHint)"
        )
      } else {
        facade.floatingStage.showPrimaryThought(fallbackThought, mood: .cozy, duration: 3.0)
        lastInteractionSummary = "\(sourceLabel) → 静默轻声回应"
      }

    case .extendChoreography(let extraHold, let jelly, let tone, let line, let extIndex):
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      facade.floatingStage.extendPrimaryChoreographyHold(by: extraHold)
      showScriptBubble(line, tone: tone, intentHint: facade.currentPrimaryIntent, duration: 3.4)
      lastInteractionSummary = extIndex >= 2 ? "持续顺毛 → 嘴硬松口" : "持续顺毛 → 延长傲娇定格"
      facade.behavior.appendAudit(
        category: .interaction,
        source: sourceLabel,
        headline: "顺毛追击互动（第 \(extIndex) 次）",
        detail: "延长定格 +\(String(format: "%.2f", extraHold))s｜气泡「\(line)」"
      )

    case .bufferedInExitTail(let jelly, let remainingMs, let reason):
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      lastInteractionSummary = "退场尾段防吃键缓冲（剩 \(remainingMs)ms）"
      facade.behavior.appendAudit(category: .interaction, source: "退场尾段缓冲(\(sourceLabel))", headline: "已接住退场尾段输入", detail: reason)

    case .degradeTactileOnly(let jelly, let reason):
      if jelly > 0.01 {
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      lastInteractionSummary = "防呆降级（软泥微弹）：\(reason)"
      facade.behavior.appendAudit(category: .blocked, source: "4层引擎门控(\(sourceLabel))", headline: "已拦截过渡期/上限冗余输入", detail: reason)

    case .suppress(let reason):
      facade.behavior.appendAudit(category: .blocked, source: "4层引擎门控(\(sourceLabel))", headline: "静默吞掉输入", detail: reason)
    }
  }

  func showScriptBubble(_ text: String, tone: SceneBubbleTone, intentHint: String, duration: TimeInterval) {
    switch tone {
    case .speech:
      facade.floatingStage.showPrimaryBubble(text, style: .speech, duration: duration)
    case .spark:
      facade.floatingStage.showPrimaryBubble(text, style: .spark, duration: duration)
    case .thought:
      facade.floatingStage.showPrimaryThought(text, mood: facade.behavior.resolveThoughtMood(for: intentHint), duration: duration)
    }
  }

  // MARK: - Declarative Sustained-State QBE & Head-Pet Choreography (Axiom 2)

  var allowsQuickBeatPopup: Bool {
    !facade.behavior.isFocusProtectedNow && facade.behavior.initiativeLevel != .silent && !isLiftedNow && !facade.locomotion.isFallingFromPickup
  }

  /// Deterministic test helper: fires the currently armed delayed QBE popup synchronously in unit tests
  /// (representing that the sustained-state beat delay has elapsed cleanly past any short entry refractory lock).
  @discardableResult
  func fireScheduledQBEForTesting() -> Bool {
    guard let trigger = pendingQBETriggerForTesting else { return false }
    pendingQBETriggerForTesting = nil
    facade.transitions.stateMachine.clearRefractoryWindowForSimulatedAdvance()
    trigger()
    return facade.floatingStage.isQuickBeatEventActive
  }

  /// Tiered undisturbed sleep duration policy for `N3 · sleep.prone`:
  /// - Silent companion mode or fullscreen focus lock -> continuous (0 countdown, never auto-wakes until exited/woken)
  /// - Manual quick-menu/console trigger -> 60s
  /// - Late-night (23:00–06:00) or low energy (< 30) -> 180–300s
  /// - Daytime autonomous -> 45–90s
  func resolveUndisturbedSleepSeconds(isManualTrigger: Bool) -> Int {
    if facade.behavior.initiativeLevel == .silent || facade.behavior.isFocusProtectedNow {
      return 0
    }
    if isManualTrigger {
      return 60
    }
    if facade.behavior.worldState.dayPhase == .lateNight || facade.behavior.affectState.energy < 30 {
      return Int.random(in: 180...300)
    }
    return Int.random(in: 45...90)
  }

  func cancelAllSceneChoreography(dismissQBE: Bool) {
    qbeSceneGeneration &+= 1
    facade.transitions.cancelPendingPreludeLaunch()
    for task in scheduledBeatTasks {
      task.cancel()
    }
    scheduledBeatTasks.removeAll()
    pendingQBETriggerForTesting = nil
    if dismissQBE {
      facade.transitions.stateMachine.reportQBEVisibilityChanged(sceneKey: nil)
      facade.floatingStage.dismissPrimaryQuickBeatEvent()
    }
  }

  func scheduleBeatCue(
    delaySeconds: TimeInterval,
    expectedIntent: String?,
    generation: UInt64,
    isQBE: Bool = false,
    block: @escaping @MainActor () -> Void
  ) {
    if skipsQuickBeatDelayForTesting {
      if isQBE {
        pendingQBETriggerForTesting = { [weak self] in
          guard let self, self.qbeSceneGeneration == generation else { return }
          if let exp = expectedIntent, self.facade.currentPrimaryIntent != exp { return }
          block()
        }
      }
      return
    }
    let delayNs = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
    let task = Task { [weak self] in
      try? await Task.sleep(nanoseconds: delayNs)
      guard !Task.isCancelled, let self, self.qbeSceneGeneration == generation else { return }
      if let exp = expectedIntent, self.facade.currentPrimaryIntent != exp { return }
      block()
    }
    scheduledBeatTasks.append(task)
  }

  /// Presents a declarative Layer 4 `SceneQBEPolicy` card and binds its lifecycle 1:1 with `stateMachine.activeQBESceneKey`.
  func presentDeclarativeQBE(_ policy: SceneQBEPolicy, generation: UInt64) {
    guard qbeSceneGeneration == generation, allowsQuickBeatPopup else { return }
    let spec = QuickBeatEventSpec(
      sceneKey: policy.sceneKey,
      promptText: policy.promptText,
      defaultTrajectoryHint: policy.defaultTrajectoryHint,
      options: policy.options.map { QuickBeatOption(id: $0.id, label: $0.label, isPrimary: $0.isPrimary) },
      duration: policy.durationSeconds
    )
    facade.transitions.stateMachine.reportQBEVisibilityChanged(sceneKey: policy.sceneKey)
    NativeAudioPlayer.shared.playFoley(.qbeBead, nowMs: facade.transitions.stateMachine.nowMs())
    facade.floatingStage.showPrimaryQuickBeatEvent(
      spec,
      onSelect: { [weak self] optionId in
        guard let self else { return }
        self.facade.transitions.stateMachine.reportQBEVisibilityChanged(sceneKey: nil)
        self.handleQuickBeatOptionSelection(sceneKey: policy.sceneKey, optionId: optionId)
      },
      onTimeout: { [weak self] in
        guard let self else { return }
        if self.facade.transitions.stateMachine.activeQBESceneKey == policy.sceneKey {
          self.facade.transitions.stateMachine.reportQBEVisibilityChanged(sceneKey: nil)
        }
        self.facade.behavior.appendAudit(
          category: .interaction,
          source: "QBE默认走势",
          headline: policy.timeoutAuditSummary,
          detail: policy.defaultTrajectoryHint
        )
      }
    )
  }

  /// Arms the frame-locked tsundere head-pet choreography (`t_idle_to_headpet`: `f105 -> f165 spark -> f345 1.5s freeze -> f400`).
  /// Axiom 2: ZERO QBE popup on transient head-pet! `f165` unlocks `.entering` so chasing with `PetRub` extends the hold smoothly.
  private func armHeadPetChoreography(generation: UInt64) {
    facade.floatingStage.dismissPrimaryBubble()
    facade.floatingStage.armPrimaryOneShotChoreography(
      LayeredPetView.OneShotBeatChoreography(
        intentId: "emotion.happy",
        leadInClipAsset: "clips/t_idle_to_headpet.webp",
        startFrameIndex: 105,
        cueFrameIndex: 165,
        holdFrameIndex: 345,
        holdDuration: 1.50,
        onCueReached: { [weak self] in
          guard let self, self.qbeSceneGeneration == generation, self.facade.currentPrimaryIntent == "emotion.happy" else { return }
          self.facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.16)
          self.facade.floatingStage.showPrimaryBubble("才不要让你摸呢！", style: .spark, duration: 3.6)
        }
      )
    )
  }

  // Scene 1 · N4 Grievance (委屈抱肚 — Sustained Story Fork #1)
  @discardableResult
  func enterGrievanceScene(
    source: String,
    writeSource: PetStateWriteSource = .directPoke,
    entryBubble: String,
    holdSeconds: Int,
    suppressEntryBubble: Bool = false,
    nowMs: Int64
  ) -> Bool {
    let clampedHold = max(12, holdSeconds)
    let previous = facade.currentPrimaryIntent
    let res = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "emotion.grievance",
        source: writeSource,
        reason: source,
        requestedHoldSeconds: clampedHold
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return false }

    let gen = qbeSceneGeneration
    isContinuousSilentSleep = false
    facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
    facade.transitions.stateMachine.stimulusField.suppressAgitationEscalation(cooldownMs: 240_000, nowMs: nowMs)
    facade.registry.memoryAdapter.recordWorking(
      kind: "recent_grievance",
      title: "刚委屈抱肚过",
      detail: "4 分钟冷却，保持淡定不反复委屈",
      ttlSeconds: 240,
      intensity: 0.9,
      nowMs: nowMs
    )
    facade.behavior.refreshMemory(nowMs: nowMs)
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "emotion.grievance", animated: true)

    facade.behavior.setBehavior(PetAutonomyController.intentTitle("emotion.grievance"), seconds: clampedHold)
    facade.behavior.rescheduleDecision()
    lastInteractionSummary = "\(source) → 委屈抱肚（\(clampedHold)s）"

    if !suppressEntryBubble {
      scheduleBeatCue(delaySeconds: 1.8, expectedIntent: "emotion.grievance", generation: gen) { [weak self] in
        self?.facade.floatingStage.showPrimaryBubble(entryBubble, style: .speech, duration: 2.8)
      }
      if skipsQuickBeatDelayForTesting {
        facade.floatingStage.showPrimaryBubble(entryBubble, style: .speech, duration: 2.8)
      }
    }

    if let qbePolicy = facade.transitions.stateMachine.scriptRegistry.script(for: "emotion.grievance").qbePolicy,
       case .afterDelay(let delaySec) = qbePolicy.trigger {
      scheduleBeatCue(delaySeconds: delaySec, expectedIntent: "emotion.grievance", generation: gen, isQBE: true) { [weak self] in
        guard let self, self.facade.currentPrimaryIntent == "emotion.grievance" else { return }
        self.presentDeclarativeQBE(qbePolicy, generation: gen)
      }
    }

    facade.behavior.appendAudit(
      category: .interaction,
      source: source,
      headline: "\(PetAutonomyController.intentTitle(previous)) → 委屈抱肚（\(clampedHold)s）",
      detail: chain.isEmpty ? "已按声明式剧本挂载委屈 QBE" : "已按声明式剧本挂载委屈 QBE｜衔接：\(chain.joined(separator: " → "))"
    )
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "进入 60fps「委屈抱肚」（\(clampedHold)s）",
      humanSummary: "1.8s 委屈气泡 → 4.5s 明牌 QBE（顺毛哄哄 / 再逗一下，默认自愈）→ 来回顺毛也可直接哄好",
      steps: [
        CausalTraceStep(stage: "1. 触发来源", headline: source, detail: "持续 \(clampedHold)s，支持来回顺毛/喂食/QBE 哄好"),
        CausalTraceStep(stage: "5. 具身输出", headline: "委屈抱肚 + 声明式明牌 QBE", detail: chain.isEmpty ? "直接进入" : chain.joined(separator: " → ")),
      ],
      nowMs: nowMs
    )
    return true
  }

  private func forgiveGrievanceScene(
    source: String,
    writeSource: PetStateWriteSource = .directPetRub,
    nowMs: Int64
  ) {
    let res = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: writeSource,
        reason: source,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return }

    let gen = qbeSceneGeneration
    facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: true)
    facade.transitions.stateMachine.stimulusField.suppressAgitationEscalation(cooldownMs: 240_000, nowMs: nowMs)
    facade.behavior.recordAffect(.slowBrainImpulse(moodDelta: 12, affectionDelta: 4, innerMonologue: "深刻反省了三秒，行吧原谅你"), nowMs: nowMs)
    facade.registry.memoryAdapter.syncPersistentAffection(facade.behavior.affectState.affection)
    facade.registry.memoryAdapter.recordWorking(
      kind: "recent_grievance",
      title: "刚被哄好原谅你了",
      detail: "4 分钟冷却，心情 +12 / 亲密 +4",
      ttlSeconds: 240,
      intensity: 0.9,
      nowMs: nowMs
    )

    facade.behavior.setBehavior(nil, seconds: 0)
    facade.behavior.rescheduleDecision()
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)

    // Timed cues across 6s N4-B v2 deadpan forgive clip (`phase1_t_grievance_to_idle.webp`)
    if skipsQuickBeatDelayForTesting {
      facade.floatingStage.showPrimaryBubble("深刻反省了三秒，行吧原谅你（下次还敢）", style: .speech, duration: 3.2)
    } else {
      scheduleBeatCue(delaySeconds: 0.2, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.facade.floatingStage.showPrimaryThought("……突然哄我干嘛", mood: .cozy, duration: 2.0)
      }
      scheduleBeatCue(delaySeconds: 2.6, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.facade.floatingStage.showPrimaryBubble("深刻反省了三秒，行吧原谅你（下次还敢）", style: .speech, duration: 3.2)
      }
    }

    lastInteractionSummary = "\(source) → 冷面原谅回正（心情 +12 / 亲密 +4）"
    facade.behavior.appendAudit(category: .interaction, source: source, headline: "哄好委屈奶蛙 → 冷面原谅回正", detail: "播放 6s N4-B v2 原谅收势，心情 +12 / 亲密 +4")
  }

  // Scene 2 · N3 Sleep Prone (坐地打盹 — Sustained Story Fork #2: Poke opens Caught-Napping QBE, PetRub deepens sleep!)
  @discardableResult
  func enterSleepProneScene(
    source: String,
    writeSource: PetStateWriteSource = .explicitMenu,
    isManualTrigger: Bool,
    explicitHoldSeconds: Int,
    suppressEntryThoughts: Bool = false,
    nowMs: Int64
  ) -> Bool {
    let previous = facade.currentPrimaryIntent
    let res = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "sleep.prone",
        source: writeSource,
        reason: source,
        requestedHoldSeconds: explicitHoldSeconds > 0 ? explicitHoldSeconds : nil
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return false }

    let gen = qbeSceneGeneration
    sleepDreamThoughtSeconds = 0
    isContinuousSilentSleep = (explicitHoldSeconds == 0)

    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "sleep.prone", animated: true)

    facade.behavior.setBehavior(PetAutonomyController.intentTitle("sleep.prone"), seconds: explicitHoldSeconds)
    facade.behavior.rescheduleDecision()
    lastInteractionSummary = isContinuousSilentSleep
      ? "\(source) → 安静持续坐地打盹"
      : "\(source) → 坐地打盹（\(explicitHoldSeconds)s）"

    if !suppressEntryThoughts {
      if skipsQuickBeatDelayForTesting {
        facade.floatingStage.showPrimaryThought("唔…眼皮好重，还能再撑五分钟…", mood: .cozy, duration: 3.4)
      } else {
        scheduleBeatCue(delaySeconds: 0.6, expectedIntent: "sleep.prone", generation: gen) { [weak self] in
          self?.facade.floatingStage.showPrimaryThought("唔…眼皮好重，还能再撑五分钟…", mood: .cozy, duration: 3.4)
        }
        scheduleBeatCue(delaySeconds: 5.4, expectedIntent: "sleep.prone", generation: gen) { [weak self] in
          guard let self, !self.facade.floatingStage.isQuickBeatEventActive else { return }
          self.facade.floatingStage.showPrimaryThought("算了，肉身彻底淡化…先眯一小会儿", mood: .cozy, duration: 3.4)
        }
      }
    }

    // Axiom 2: Sleep NEVER pops an unsolicited QBE on entry (neither autonomous nor manual).
    // Poking Naiwa while napping explicitly surfaces the Caught-Napping QBE; rubbing gently deepens his sleep!
    facade.behavior.appendAudit(
      category: .interaction,
      source: source,
      headline: "\(PetAutonomyController.intentTitle(previous)) → 坐地打盹（\(isContinuousSilentSleep ? "静默长眠" : "\(explicitHoldSeconds)s")）",
      detail: (isManualTrigger ? "手动入睡（轻戳触发抓包 QBE，轻抚睡更香）" : "自主安静入睡（绝不弹窗打扰）") + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
    )
    facade.behavior.recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "进入 60fps「坐地打盹」",
      humanSummary: isContinuousSilentSleep ? "静音/专注持续陪睡，直到解除或主动叫醒" : "无人打扰将安睡 \(explicitHoldSeconds)s 后自然醒来",
      steps: [
        CausalTraceStep(stage: "1. 触发策略", headline: isManualTrigger ? "手动入睡" : "自主犯困", detail: "不弹无端打扰卡；轻戳触发抓包 QBE，轻抚安睡不吵醒"),
        CausalTraceStep(stage: "5. 具身输出", headline: "坐地打盹（N3-A v2）", detail: chain.isEmpty ? "直接进入" : chain.joined(separator: " → ")),
      ],
      nowMs: nowMs
    )
    return true
  }

  private func triggerCaughtNappingWake(
    source: String,
    writeSource: PetStateWriteSource = .quickBeatChoice,
    nowMs: Int64
  ) {
    let res = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: writeSource,
        reason: source,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return }

    let gen = qbeSceneGeneration
    facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
    isContinuousSilentSleep = false
    facade.behavior.setBehavior(nil, seconds: 0)
    facade.behavior.rescheduleDecision()
    facade.registry.memoryAdapter.recordWorking(
      kind: "recent_sleep",
      title: "打盹被当场抓包",
      detail: "50 秒内强装清醒不敢再睡",
      ttlSeconds: 50,
      intensity: 1.0,
      nowMs: nowMs
    )
    facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.36)
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)

    // Frame-timed caught-napping comedy across 6s N3-B v2 (`wave1_t_sleep_prone_to_idle.webp`)
    if skipsQuickBeatDelayForTesting {
      facade.floatingStage.showPrimaryBubble("！！我没睡！", style: .spark, duration: 1.5)
    } else {
      scheduleBeatCue(delaySeconds: 1.0, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.facade.floatingStage.showPrimaryBubble("！！我没睡！", style: .spark, duration: 1.5)
      }
      scheduleBeatCue(delaySeconds: 2.6, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.facade.floatingStage.showPrimaryBubble("刚才是在深度闭目复盘，你看我眼睛睁这么大…", style: .speech, duration: 3.4)
      }
    }

    lastInteractionSummary = "\(source) → ！！我没睡！（惊醒装正经）"
    facade.behavior.appendAudit(category: .interaction, source: source, headline: "当场抓包打盹 → 惊醒装没睡（N3-B v2）", detail: "1.0s「！！我没睡！」→ 2.6s「刚才是在深度闭目复盘…」")
  }

  func handlePickupStart(at screenPoint: NSPoint) {
    guard facade.rules.allowDragPickup else { return }
    pickupGeneration &+= 1
    awaitingPickupLanding = false
    let nowMs = facade.transitions.stateMachine.nowMs()
    NativeAudioPlayer.shared.playFoley(.lift, nowMs: nowMs)
    facade.locomotion.cancelPendingMoves()
    facade.transitions.cancelFollowUps()
    facade.floatingStage.cancelActiveJump()
    cancelPickupShowcaseAndFall()
    facade.locomotion.stopSprintModeIfActive()
    facade.locomotion.detachForPickup()
    isLiftedNow = true
    endLiftFeedback()
    if let owner = liftFeedbackOwner?() {
      beginLiftFeedback(owner: owner)
    }
    liftedElapsedSeconds = 0
    pendingLiftShakeDizzy = false
    desktopLiftShake.reset(at: screenPoint.x, now: CACurrentMediaTime())
    liftShakeReversals = 0
    lastLiftDirX = 0
    lastLiftSamplePoint = screenPoint
    lastLiftSampleMs = nowMs
    let wasSleeping = (facade.currentPrimaryIntent == "sleep.prone")
    facade.registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
    isContinuousSilentSleep = false
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("pickup.flail"), seconds: 0)

    facade.behavior.recordAffect(.pickupStart, nowMs: nowMs)
    facade.telemetryProducer.handleActorPickupStart(at: screenPoint)
    _ = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "pickup.flail",
        source: .pickupLift,
        reason: "拎起悬空扑腾",
        locksMidair: true,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
    let liftLines = ["诶诶诶！别拎我头皮！", "等等、脚离地了啦！", "哇——怎么突然把我拎起来了！"]
    let liftMsg = wasSleeping ? "诶诶诶刚睡着怎么飞起来了！！" : liftLines[facade.behavior.bubbleCycleIndex % liftLines.count]
    facade.floatingStage.showPrimaryBubble(liftMsg, style: .spark, duration: 2.2)
    facade.behavior.advanceBubbleCycle()
    lastInteractionSummary = "被拎起悬空扑腾中"
    facade.behavior.appendAudit(
      category: .interaction,
      source: "拖拽拎起",
      headline: "开始拎起拖拽（P0 悬空扑腾接管）",
      detail: "已暂停自主倒计时，松手后将按真实重力加速下坠至底部并缓冲落地"
    )
  }

  func handleLiftMoved(at screenPoint: NSPoint) {
    guard facade.rules.allowDragPickup, isLiftedNow else { return }
    let nowMs = CoreClock.nowMs()
    facade.telemetryProducer.handleActorLiftMoved(at: screenPoint)
    // Detect brisk mid-air back-and-forth shaking -> dizzy interactive reaction!
    if let prevPt = lastLiftSamplePoint {
      if nowMs - lastLiftSampleMs > 1200 {
        liftShakeReversals = 0
        lastLiftDirX = 0
      }
      let dx = screenPoint.x - prevPt.x
      if abs(dx) >= 18.0 {
        let dir = dx > 0 ? 1 : -1
        if lastLiftDirX != 0 && dir != lastLiftDirX {
          liftShakeReversals += 1
          if liftShakeReversals >= 3 && (nowMs - lastLiftShakeBubbleMs) >= 4500 {
            lastLiftShakeBubbleMs = nowMs
            liftShakeReversals = 0
            pendingLiftShakeDizzy = true
            facade.floatingStage.showPrimaryBubble("头晕晕的别晃啦，脑花都要摇匀了！", style: .spark, duration: 2.4)
          }
        }
        lastLiftDirX = dir
        lastLiftSamplePoint = screenPoint
        lastLiftSampleMs = nowMs
      }
    } else {
      lastLiftSamplePoint = screenPoint
      lastLiftSampleMs = nowMs
    }
    let previousReversals = desktopLiftShake.currentReversalCount
    if desktopLiftShake.sample(x: screenPoint.x, now: CACurrentMediaTime()) {
      let handledByCapability = facade.onDesktopLiftShakeDetected?() ?? false
      if !handledByCapability {
        pendingLiftShakeDizzy = true
        if (nowMs - lastLiftShakeBubbleMs) >= 3500 {
          lastLiftShakeBubbleMs = nowMs
          facade.floatingStage.showPrimaryBubble("别摇啦别摇啦，放下就要冒星星啦！", style: .spark, duration: 2.4)
        }
      }
    } else if desktopLiftShake.currentReversalCount > previousReversals {
      _ = facade.onDesktopLiftShakeProgress?(desktopLiftShake.currentReversalCount)
    }
    // Real-time window-ledge landing indicator while dragging overhead (async off-main-thread, 0ms drag hitch!)
    if let panelFrame = facade.floatingStage.primaryActorScreenFrame {
      let excluded = facade.floatingStage.mountedActorWindowNumbers
      let footY = facade.floatingStage.primaryFootLocalY
      let generation = pickupGeneration
      facade.windowGeometrySensor.queryWindowLedgeBelowAsync(
        panelFrame: panelFrame,
        footLocalY: footY,
        excludedWindowNumbers: excluded,
        nowMs: nowMs
      ) { [weak self] win in
        guard let self, self.pickupGeneration == generation, self.isLiftedNow else { return }
        if let win, let liveFrame = self.facade.floatingStage.primaryActorScreenFrame {
          self.facade.floatingStage.showWindowDropLedgeIndicator(windowFrame: win.frame, petMidX: liveFrame.midX)
        } else {
          self.facade.floatingStage.hideWindowDropLedgeIndicator()
        }
      }
    } else {
      facade.floatingStage.hideWindowDropLedgeIndicator()
    }
  }

  /// Launches real physical `"被拎起体验"`: hoists the floating panel upward into midair (`+130pt`) while flailing,
  /// then releases into real 60fps gravity freefall back down to its starting floor.
  func triggerPhysicalPickupShowcase(source: String) {
    let nowMs = CoreClock.nowMs()
    cancelPickupShowcaseAndFall()
    facade.floatingStage.cancelActiveJump()
    let previous = facade.currentPrimaryIntent
    let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let startFloorY = round(panelFrame.origin.y)

    facade.behavior.setBehavior("被拎起悬空体验", seconds: 0)
    _ = facade.transitions.commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "pickup.flail",
        source: .pickupLift,
        reason: source,
        locksMidair: true,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.facade.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
    facade.floatingStage.showPrimaryBubble("诶诶诶，谁拎我起来了！", duration: 1.7)
    lastInteractionSummary = "被拎起体验（悬空扑腾 → 物理下坠）"
    facade.behavior.appendAudit(
      category: .interaction,
      source: source,
      headline: "\(PetAutonomyController.intentTitle(previous)) → 被拎起物理体验",
      detail: "拉升 +320pt 悬空扑腾 1.25s 后松手自由落体缓冲落地"
    )

    facade.floatingStage.hoistPrimaryForShowcase(liftDeltaY: 320.0, duration: 0.55) { [weak self] in
      guard let self else { return }
      let releaseBlock = { [weak self] in
        guard let self else { return }
        self.pickupShowcaseReleaseWorkItem = nil
        self.facade.locomotion.beginGravityFreefallToFloor(
          targetFloorY: startFloorY,
          landedWindow: nil,
          source: source,
          detachedWindowCooldown: false,
          dropScreenPoint: self.facade.floatingStage.primaryActorScreenFrame?.origin ?? .zero
        )
      }
      if self.facade.floatingStage.skipsGravityFallAnimationForTesting {
        releaseBlock()
      } else {
        let item = DispatchWorkItem(block: releaseBlock)
        self.pickupShowcaseReleaseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: item)
      }
    }
    facade.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  var onDesktopLiftShakeSessionEnded: (() -> Void)?

  func markPendingLiftShakeDizzyFromPlugin() {
    pendingLiftShakeDizzy = true
  }

  func handlePickupDrop(at screenPoint: NSPoint) {
    guard isLiftedNow else { return }
    let generation = pickupGeneration
    awaitingPickupLanding = true
    endLiftFeedback()
    onDesktopLiftShakeSessionEnded?()
    desktopLiftShake.resetLiftSession()
    desktopLiftShake.reset(at: screenPoint.x, now: CACurrentMediaTime())
    let nowMs = CoreClock.nowMs()
    isLiftedNow = false
    facade.behavior.updateBehaviorTitle(nil)
    facade.floatingStage.hideWindowDropLedgeIndicator()
    facade.telemetryProducer.handleActorPickupDrop(at: screenPoint)

    let panelFrame = facade.floatingStage.primaryActorScreenFrame ?? NSRect(x: screenPoint.x - 98, y: screenPoint.y - 98, width: 196, height: 196)
    facade.locomotion.queryDropTarget(panelFrame, nowMs: nowMs) { controller, resolved in
      guard controller.interaction.pickupGeneration == generation, controller.interaction.awaitingPickupLanding else { return }
      controller.interaction.awaitingPickupLanding = false
      controller.interaction.finishPickupDrop(at: screenPoint, resolved: resolved, nowMs: nowMs)
    }
  }

  func finishPickupDrop(at screenPoint: NSPoint, resolved: PetLocomotionController.DropTarget, nowMs: Int64) {

    // If user dragged Naiwa off a perched window onto empty desktop (no window underneath), add 25s detach cooldown!
    var detachedFromWindow = false
    if facade.locomotion.wasPerchedOnWindow && resolved.landedWindow == nil {
      detachedFromWindow = true
      facade.locomotion.clearPreviousPerch()
      facade.floatingStage.patrolBoundsOverride = nil
      facade.floatingStage.setPrimaryPerchedOnWindowEdge(false)
      facade.registry.activeSpatialAdapter.resetTracking()
      facade.registry.memoryAdapter.recordWorking(
        kind: "window_detached_cooldown",
        title: "刚被拖离窗顶",
        detail: "25 秒内不主动吸回窗口，尊重你的位置摆放",
        ttlSeconds: 25,
        intensity: 1.0,
        nowMs: nowMs
      )
      facade.behavior.recordAffect(.windowDetachedByDrag, nowMs: nowMs)
      facade.behavior.recordCausalTrace(
        category: .spatial,
        source: "拖拽脱离",
        headline: "手动拖离窗顶 → 进入 25s 防吸回冷却并物理落地",
        humanSummary: "已写入工作记忆，松手后自然物理下坠并留在桌面新位置",
        steps: [
          CausalTraceStep(stage: "1. 物理交互", headline: "松手位置 (\(Int(screenPoint.x)), \(Int(screenPoint.y)))", detail: "检测到从窗顶拖至桌面"),
          CausalTraceStep(stage: "2. 记忆写入", headline: "window_detached_cooldown (25s)", detail: "25 秒后重新允许自动落站"),
        ],
        nowMs: nowMs
      )
    } else {
      facade.behavior.recordAffect(.pickupDrop, nowMs: nowMs)
    }

    facade.locomotion.beginGravityFreefallToFloor(
      targetFloorY: resolved.targetFloorY,
      landedWindow: resolved.landedWindow,
      source: "拖拽拎起",
      detachedWindowCooldown: detachedFromWindow,
      dropScreenPoint: screenPoint
    )
  }

  /// Plays the legacy 1.38s wink clip strictly as a one-shot playful fidget (`fidget.wink`),
  /// never looping on resting idle.
  func triggerCheekyWink(source: String = "彩蛋动作") {
    facade.transitions.cancelFollowUps()
    facade.locomotion.stopSprintModeIfActive()
    _ = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "fidget.wink", source: .explicitMenu, reason: source))
    facade.behavior.setBehavior(PetAutonomyController.intentTitle("fidget.wink"), seconds: 2)
  }

  private func pickPlayablePokeCounterPose() -> String? {
    let formId = facade.kernel.stateStore.profile.activeFormId
    let playable = facade.catalog.pokeCounterIntents.filter {
      NaiwaExpansionPoseCatalog.isPlayable($0, in: facade.kernel.packRegistry, formId: formId)
    }
    guard !playable.isEmpty else { return nil }
    let chosen = playable[facade.behavior.bubbleCycleIndex % playable.count]
    facade.behavior.advanceBubbleCycle()
    return chosen
  }
}

// Track turning points so high-frequency mouse events accumulate toward a swing,
struct DesktopLiftShakeTracker {
  private let swingDistance: CGFloat = 38
  private let window: TimeInterval = 0.95
  private let initialCooldown: TimeInterval = 0.85
  private let continuousCooldown: TimeInterval = 0.58
  private var extreme: CGFloat = 0
  private var direction: CGFloat = 0
  private var lastTurn: TimeInterval = 0
  private var reversals: [TimeInterval] = []
  private var lastShake: TimeInterval = -.infinity
  private var hasTriggeredInCurrentLift: Bool = false

  var currentReversalCount: Int { reversals.count }

  mutating func resetLiftSession() {
    hasTriggeredInCurrentLift = false
    reversals.removeAll(keepingCapacity: true)
    direction = 0
  }

  mutating func reset(at x: CGFloat, now: TimeInterval) {
    hasTriggeredInCurrentLift = false
    resetSwing(at: x, now: now)
  }

  private mutating func resetSwing(at x: CGFloat, now: TimeInterval) {
    extreme = x
    direction = 0
    lastTurn = now
    reversals.removeAll(keepingCapacity: true)
  }

  mutating func sample(x: CGFloat, now: TimeInterval) -> Bool {
    if now - lastTurn > window { resetSwing(at: extreme, now: now) }
    let distance = x - extreme
    if direction == 0 {
      if abs(distance) >= swingDistance {
        direction = distance > 0 ? 1 : -1
        extreme = x
        lastTurn = now
      }
      return false
    }
    if distance * direction > 0 {
      extreme = x
      return false
    }
    guard distance * direction <= -swingDistance else { return false }
    direction = -direction
    extreme = x
    lastTurn = now
    reversals.removeAll { now - $0 > window }
    reversals.append(now)
    let requiredReversals = hasTriggeredInCurrentLift ? 2 : 3
    let activeCooldown = hasTriggeredInCurrentLift ? continuousCooldown : initialCooldown
    guard reversals.count >= requiredReversals, now - lastShake >= activeCooldown else { return false }
    lastShake = now
    hasTriggeredInCurrentLift = true
    resetSwing(at: x, now: now)
    return true
  }
}
