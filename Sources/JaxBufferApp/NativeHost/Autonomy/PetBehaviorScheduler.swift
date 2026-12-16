import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain

/// Owns the heartbeat, decision cadence, focus policy, live snapshots and bounded causal history.
@MainActor
@Observable
final class PetBehaviorScheduler {
  private unowned let facade: PetAutonomyController

  init(facade: PetAutonomyController) { self.facade = facade }

  func initializeCadence(initiative: InitiativeLevel, pace: PetPaceTier) {
    secondsUntilNextDecision = Self.initialCountdown(for: initiative, pace: pace)
  }

  func rescheduleDecision() {
    secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
  }

  func setBehavior(_ title: String?, seconds: Int) {
    activeBehaviorRemainingSeconds = seconds
    activeBehaviorTitle = title
  }

  func updateRemainingSeconds(_ seconds: Int) { activeBehaviorRemainingSeconds = seconds }
  func updateBehaviorTitle(_ title: String?) { activeBehaviorTitle = title }
  func countDownBehavior() { activeBehaviorRemainingSeconds -= 1 }
  func advanceThoughtCycle() { thoughtCycleIndex += 1 }
  func advanceBubbleCycle() { bubbleCycleIndex += 1 }
  func resetPerchThoughts() { sitThoughtSeconds = 0 }
  func resetWalkThoughts() { walkThoughtSeconds = 0 }
  func resetPointerStare() { pointerCloseStareSeconds = 0 }

  func recordAffect(_ event: AffectEvent, nowMs: Int64) {
    affectState = facade.registry.affectAdapter.apply(event: event, world: worldState, nowMs: nowMs)
  }

  func setEnergy(_ value: Double, nowMs: Int64) {
    affectState = facade.registry.affectAdapter.setDrive(.energy, to: value, world: worldState, nowMs: nowMs)
  }

  func refreshMemory(nowMs: Int64) {
    memorySnapshot = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
  }

  func sampleWindow(nowMs: Int64) {
    var nextWorld = worldState
    facade.windowGeometrySensor.sample(into: &nextWorld, nowMs: nowMs)
    worldState = nextWorld
  }

  func refreshDecisionPreview(nowMs: Int64) {
    liveDecisionPreview = facade.registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
  }

  func refreshFrontmostWindow() {
    worldState.frontmostWindow = facade.windowGeometrySensor.lastWindowSnapshot
  }

  private(set) var heartbeatTimer: Timer?
  private var autonomousBrainTask: Task<Void, Never>?
  private(set) var bubbleCycleIndex: Int = 0
  var isAutonomyPausedManually: Bool = false
  var isSimulatedFocusLocked: Bool = false
  private(set) var observedAppName: String = "桌面"
  private(set) var observedAppFullscreen: Bool = false

  private(set) var secondsUntilNextDecision: Int = 18
  private(set) var activeBehaviorRemainingSeconds: Int = 0
  private(set) var activeBehaviorTitle: String? = nil
  private(set) var auditLog: [PetAuditEntry] = []

  // Live White-Box Snapshots consumed by the Human-Centered Observability Console
  private(set) var worldState: WorldState = WorldState()
  private(set) var affectState: AffectState = AffectState()
  private(set) var memorySnapshot: MemorySnapshot = MemorySnapshot()
  private(set) var liveDecisionPreview: CognitionDecision? = nil
  private(set) var lastExecutedDecision: CognitionDecision? = nil
  private(set) var causalTraces: [CausalTraceRecord] = []
  private(set) var adapterTelemetries: [AdapterTelemetry] = []
  var activeLivingEmotionKey: String = "calm"
  private var lastAmbientThoughtMs: Int64 = 0
  private var pointerCloseStareSeconds: Int = 0
  var lastStartleBubbleMs: Int64 = 0
  private(set) var thoughtCycleIndex: Int = 0
  private var sitThoughtSeconds: Int = 0
  private var idleThoughtSeconds: Int = 0
  private var walkThoughtSeconds: Int = 0
  private var danceRotationDeck: [String] = []

  // MARK: - Lifecycle

  func start() {
    facade.floatingStage.setControllerPlaybackRunning(true)
    if heartbeatTimer == nil {
      let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.tickOneSecond()
        }
      }
      t.tolerance = 0.15
      RunLoop.main.add(t, forMode: .common)
      heartbeatTimer = t
      facade.transitions.warmPlaybackCatalogs()
    }
    facade.locomotion.refreshSpatialTrackingTimerCadence()
  }

  func stop() {
    facade.locomotion.invalidateSpatialRequest()
    facade.windowGeometrySensor.cancelDrag(generation: facade.windowGeometrySensor.dragGeneration)
    facade.endLiftFeedback()
    facade.floatingStage.setControllerPlaybackRunning(false)
    heartbeatTimer?.invalidate()
    heartbeatTimer = nil
    facade.locomotion.stopSpatialTrackingTimer()
    facade.locomotion.cancelSidePeekTransit(clearOcclusion: true)
    facade.floatingStage.cancelActiveJump()
    facade.locomotion.stopSprintModeIfActive()
    facade.locomotion.cancelPendingMoves()
    autonomousBrainTask?.cancel()
    autonomousBrainTask = nil
    facade.interaction.cancelAllSceneChoreography(dismissQBE: true)
  }

  // MARK: - Live Configuration & White-box Introspection

  var initiativeLevel: InitiativeLevel {
    facade.settingsStore.settings.petPolicy.initiativeLevel
  }

  var focusProtectionEnabled: Bool {
    facade.settingsStore.settings.petPolicy.suppressAutonomousWhileFocused
  }

  var isFocusProtectedNow: Bool {
    focusProtectionEnabled && (isSimulatedFocusLocked || observedAppFullscreen)
  }

  var companionModeLabel: String {
    switch initiativeLevel {
    case .silent: return "打盹"
    case .low: return "偷瞄"
    case .balanced, .custom: return "搭话"
    }
  }

  var liveAutonomyStatusText: String {
    if let reason = activeBlockReason {
      return "已暂停 · \(reason)"
    }
    if activeBehaviorRemainingSeconds > 0, let title = activeBehaviorTitle {
      if facade.transitions.isPlayingTransitionQueue {
        return "衔接过渡中 → 即将「\(title)」(\(activeBehaviorRemainingSeconds)s)"
      }
      if let next = facade.transitions.pendingFollowUpStage {
        return "「\(title)」\(activeBehaviorRemainingSeconds)s → 下段「\(next.title)」(\(next.holdSeconds)s)"
      }
      return "执行「\(title)」中 · \(activeBehaviorRemainingSeconds)s 后自动收势"
    }
    return "运行中 · \(secondsUntilNextDecision)s 后下次大脑评估"
  }

  var activeBlockReason: String? {
    if facade.interaction.isLiftedNow { return "正在拎起拖拽" }
    if facade.locomotion.isFallingFromPickup || facade.floatingStage.isPerformingAnyMidairPhysics { return "物理滞空/下坠中" }
    if !facade.floatingStage.isActive { return "桌面奶蛙已隐藏" }
    if isAutonomyPausedManually { return "手动暂停自主" }
    if initiativeLevel == .silent { return "打盹模式（安静陪伴）" }
    if isFocusProtectedNow {
      return isSimulatedFocusLocked ? "模拟全屏专注保护" : "全屏专注保护（\(observedAppName)）"
    }
    return nil
  }

  func effectiveBehaviorDistribution() -> [WeightedBehaviorOption] {
    guard initiativeLevel != .silent else { return [] }
    let isLively = (initiativeLevel == .balanced || initiativeLevel == .custom)
    let isPerched = (facade.locomotion.activeWindowHost != nil) || facade.locomotion.wasPerchedOnWindow
    var raw: [WeightedBehaviorOption]
    if isPerched {
      // Pure 11-state 60fps Living Pool on window edges: favor calm ledge chin-rest sitting, side peeking & relaxed edge strolling!
      raw = [
        WeightedBehaviorOption(intentId: "idle.front", label: "窗顶待机", weight: isLively ? 0.18 : 0.30, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "sit.ledge", label: "窗沿托腮坐", weight: isLively ? 0.28 : 0.27, holdSeconds: 18),
        WeightedBehaviorOption(intentId: "peek.edge", label: "窗边偷瞄", weight: isLively ? 0.10 : 0.12, holdSeconds: 10),
        WeightedBehaviorOption(intentId: "emotion.happy", label: "开心微笑", weight: isLively ? 0.10 : 0.08, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "sleep.prone", label: "坐地打盹", weight: isLively ? 0.06 : 0.08, holdSeconds: facade.resolveUndisturbedSleepSeconds(isManualTrigger: false)),
        WeightedBehaviorOption(intentId: "emotion.grievance", label: "委屈抱肚", weight: 0.008, holdSeconds: 22),
      ]
      if facade.rules.allowAutonomousPatrol {
        raw.append(WeightedBehaviorOption(intentId: "walk.normal", label: "沿边自然闲逛", weight: isLively ? 0.10 : 0.07, holdSeconds: 9))
        raw.append(WeightedBehaviorOption(intentId: "walk.strut", label: "沿边拽步巡街", weight: isLively ? 0.05 : 0.03, holdSeconds: 10))
        raw.append(WeightedBehaviorOption(intentId: "action.rain_walk", label: "雨中漫步", weight: isLively ? 0.03 : 0.02, holdSeconds: 0))
      }
      if facade.rules.allowAutonomousDance {
        raw.append(WeightedBehaviorOption(intentId: "dance.hip", label: "左右顶胯舞", weight: isLively ? 0.03 : 0.015, holdSeconds: 10))
        raw.append(WeightedBehaviorOption(intentId: "emotion.laugh", label: "卸防大笑", weight: isLively ? 0.03 : 0.015, holdSeconds: 0))
      }
    } else {
      // Pure 11-state 60fps Living Pool on desktop: all 60fps Flow/Wan-Animate remastered states!
      raw = [
        WeightedBehaviorOption(intentId: "idle.front", label: "继续待机", weight: isLively ? 0.19 : 0.31, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "peek.edge", label: "窗边偷瞄", weight: isLively ? 0.10 : 0.13, holdSeconds: 10),
        WeightedBehaviorOption(intentId: "emotion.happy", label: "开心微笑", weight: isLively ? 0.12 : 0.11, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "sleep.prone", label: "坐地打盹", weight: isLively ? 0.08 : 0.11, holdSeconds: facade.resolveUndisturbedSleepSeconds(isManualTrigger: false)),
        WeightedBehaviorOption(intentId: "emotion.grievance", label: "委屈抱肚", weight: 0.01, holdSeconds: 22),
      ]
      if facade.rules.allowAutonomousPatrol {
        raw.append(WeightedBehaviorOption(intentId: "walk.normal", label: "桌面自由闲逛", weight: isLively ? 0.15 : 0.13, holdSeconds: 15))
        raw.append(WeightedBehaviorOption(intentId: "walk.strut", label: "臭屁拽步巡街", weight: isLively ? 0.10 : 0.07, holdSeconds: 12))
        raw.append(WeightedBehaviorOption(intentId: "action.rain_walk", label: "雨中漫步", weight: isLively ? 0.07 : 0.05, holdSeconds: 0))
      }
      if facade.rules.allowAutonomousDance {
        raw.append(WeightedBehaviorOption(intentId: "dance.hip", label: "左右顶胯舞", weight: isLively ? 0.07 : 0.045, holdSeconds: 10))
        raw.append(WeightedBehaviorOption(intentId: "emotion.laugh", label: "卸防大笑", weight: isLively ? 0.07 : 0.045, holdSeconds: 0))
      }
    }
    let total = raw.reduce(0.0) { $0 + $1.weight }
    guard total > 0 else { return [] }
    return raw.map {
      WeightedBehaviorOption(intentId: $0.intentId, label: $0.label, weight: $0.weight / total, holdSeconds: $0.holdSeconds)
    }
  }

  var effectiveWeightsSummary: String {
    if initiativeLevel == .silent {
      return "打盹模式下不触发任何自主行为（原地守候 100%）"
    }
    if let top = liveDecisionPreview?.chosenAction {
      return "当前大脑「\(facade.registry.activeCognitionAdapter.displayName)」首选：\(top.label)（\(Int(round(top.totalScore)))分）"
    }
    return "效用大脑就绪"
  }

  func swapCognitionAdapter(to adapterId: String) {
    guard adapterId != facade.registry.activeCognitionAdapterId else { return }
    let nowMs = CoreClock.nowMs()
    facade.registry.swapCognitionAdapter(to: adapterId, nowMs: nowMs)
    facade.rules.cognitionAdapterId = adapterId
    facade.settingsStore.update { s in facade.rules.write(into: &s) }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Manually triggers one autonomous slow-brain reflection (for console testing).
  func triggerSlowBrainReflectionNow() async {
    let owner = facade
    defer { withExtendedLifetime(owner) {} }
    await runAutonomousSlowBrainReflection(trigger: "手动慢脑反思", ignoreThrottle: true)
  }

  @discardableResult
  func runAutonomousSlowBrainReflection(trigger: String, ignoreThrottle: Bool) async -> SlowBrainSuggestion? {
    let owner = facade
    defer { withExtendedLifetime(owner) {} }
    guard (facade.allowsAutonomousReflection || ignoreThrottle), activeBlockReason == nil, !facade.theater.isBrainThinking else { return nil }
    let nowMs = CoreClock.nowMs()
    let ctx = buildCognitionContext(nowMs: nowMs)
    facade.theater.setThinking(true)
    let suggestion = await facade.slowBrainSlot.propose(context: ctx, ignoreThrottle: ignoreThrottle)
    facade.theater.setThinking(false)
    facade.refreshBrainStatus()

    guard let suggestion else {
      refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
      return nil
    }
    applySlowBrainSuggestion(
      suggestion,
      source: trigger,
      isDirectChat: false,
      userPromptPreview: nil,
      nowMs: CoreClock.nowMs()
    )
    return suggestion
  }

  func applySlowBrainSuggestion(
    _ suggestion: SlowBrainSuggestion,
    source: String,
    isDirectChat: Bool,
    userPromptPreview: String?,
    nowMs: Int64
  ) {
    if !isDirectChat {
      if activeBlockReason != nil
        || facade.interaction.isLiftedNow
        || facade.locomotion.isFallingFromPickup
        || facade.locomotion.isSidePeekInTransit
        || facade.transitions.stateMachine.phase != .resting
        || activeBehaviorRemainingSeconds > 0
        || PetAutonomyController.isOneShotIntent(facade.currentPrimaryIntent) {
        return
      }
    }

    // 1. Update continuous affect & persistent affection
    affectState = facade.registry.affectAdapter.apply(
      event: .slowBrainImpulse(
        moodDelta: suggestion.moodDelta,
        affectionDelta: suggestion.affectionDelta,
        innerMonologue: suggestion.innerMonologue
      ),
      world: worldState,
      nowMs: nowMs
    )
    facade.registry.memoryAdapter.syncPersistentAffection(affectState.affection)

    // 2. Write optional long-lived working memory note so future ticks remember
    if let note = suggestion.memoryNote, !note.isEmpty {
      facade.registry.memoryAdapter.recordWorking(
        kind: "brain_memory",
        title: "奶蛙记住的事",
        detail: note,
        ttlSeconds: 180,
        intensity: 1.1,
        nowMs: nowMs
      )
    }

    // 3. Resolve aliases first. The effective catalog can only narrow the kernel-approved actions.
    var actionId = isDirectChat
      ? NaiwaBrainActionWhitelist.sanitizeForDirectChat(suggestion.preferredActionId)
      : NaiwaBrainActionWhitelist.sanitize(suggestion.preferredActionId)
    if BasicDanceCatalog.performanceIDs.contains(actionId),
       !BasicDanceCatalog.isPlayable(actionId, in: facade.kernel.packRegistry, formId: facade.kernel.stateStore.profile.activeFormId) {
      actionId = "dance.hip"
    }
    actionId = facade.catalog.allowedAIAction(actionId, directChat: isDirectChat)
    if !isDirectChat && actionId == "emotion.grievance" {
      let inGrievanceCooldown = memorySnapshot.hasActiveKind("recent_grievance")
        || facade.transitions.stateMachine.stimulusField.snapshot(at: nowMs).agitationCooldownRemainingMs > 0
      if affectState.mood >= 35 || inGrievanceCooldown {
        // Keep autonomous slow-brain reflections calm and avoid unsolicited frequent grievance episodes!
        actionId = "idle.front"
      }
    }
    let writeSource: PetStateWriteSource = isDirectChat ? .directChat : .autonomousSlowBrain
    let hasCustomExpression = !(suggestion.bubbleText ?? "").isEmpty || !(suggestion.innerMonologue ?? "").isEmpty
    if actionId != facade.currentPrimaryIntent || actionId != "idle.front" {
      let accepted: Bool
      var chain: [String] = []
      if actionId == "emotion.grievance" {
        facade.transitions.cancelFollowUps()
        facade.locomotion.stopSprintModeIfActive()
        accepted = facade.interaction.enterGrievanceScene(
          source: source,
          writeSource: writeSource,
          entryBubble: suggestion.bubbleText ?? "唔…有点委屈，肚皮抱紧自己…",
          holdSeconds: Int.random(in: 18...25),
          suppressEntryBubble: hasCustomExpression,
          nowMs: nowMs
        )
      } else if actionId == "sleep.prone" {
        facade.transitions.cancelFollowUps()
        facade.locomotion.stopSprintModeIfActive()
        let hold = facade.resolveUndisturbedSleepSeconds(isManualTrigger: isDirectChat)
        accepted = facade.interaction.enterSleepProneScene(
          source: source,
          writeSource: writeSource,
          isManualTrigger: isDirectChat,
          explicitHoldSeconds: hold,
          suppressEntryThoughts: hasCustomExpression,
          nowMs: nowMs
        )
      } else if actionId == "peek.edge" {
        facade.transitions.cancelFollowUps()
        facade.locomotion.stopSprintModeIfActive()
        accepted = facade.triggerWindowSidePeek(
          source: source,
          writeSource: writeSource,
          explicitHoldSeconds: 10,
          suppressEntryThoughts: hasCustomExpression
        )
      } else if actionId == "crash.dizzy" {
        facade.transitions.cancelFollowUps()
        facade.locomotion.stopSprintModeIfActive()
        let result = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "crash.dizzy", source: writeSource, reason: source)
        )
        accepted = result.accepted
        chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        if accepted {
          facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "crash.dizzy", animated: true)
          activeBehaviorRemainingSeconds = 8
          activeBehaviorTitle = PetAutonomyController.intentTitle("crash.dizzy")
        }
      } else {
        let result = facade.transitions.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: actionId, source: writeSource, reason: source)
        )
        accepted = result.accepted
        chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        if accepted {
          facade.transitions.cancelFollowUps()
          facade.locomotion.stopSprintModeIfActive()
          if actionId == "walk.normal" || actionId == "walk.strut" || actionId == "action.rain_walk" {
            facade.floatingStage.resetPatrolLegDistance()
            walkThoughtSeconds = 0
          }
          if actionId == BasicDanceCatalog.water {
            facade.transitions.armHoldingCue(generation: result.generation)
          }
          facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: actionId, animated: true)
          if PetAutonomyController.isOneShotIntent(actionId) {
            activeBehaviorRemainingSeconds = 0
            activeBehaviorTitle = PetAutonomyController.intentTitle(actionId)
          } else if actionId == "idle.front" {
            activeBehaviorRemainingSeconds = 0
            activeBehaviorTitle = nil
          } else {
            let hold: Int
            switch actionId {
            case "sit.ledge": hold = 14
            case "walk.strut": hold = 12
            case "dance.hip": hold = 10
            default: hold = 8
            }
            activeBehaviorRemainingSeconds = hold
            activeBehaviorTitle = PetAutonomyController.intentTitle(actionId)
          }
        }
      }
      if !accepted && !isDirectChat {
        refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
        return
      }
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)

      // 4. Dual-track expression: spoken reply -> curved Speech Bubble; silent inner monologue -> billowing Thought Cloud!
      if let bubble = suggestion.bubbleText, !bubble.isEmpty {
        let duration = max(2.8, min(6.4, Double(bubble.count) * 0.14 + 1.8))
        facade.floatingStage.showPrimaryBubble(bubble, style: .speech, duration: duration)
      } else if let mono = suggestion.innerMonologue, !mono.isEmpty {
        let mood = resolveThoughtMood(for: actionId)
        let duration = max(3.6, min(6.0, Double(mono.count) * 0.16 + 2.2))
        facade.floatingStage.showPrimaryThought(mono, mood: mood, duration: duration)
      }

      let modelTag = suggestion.modelId ?? facade.activeBrainProfile.modelId
      let latencyTag = suggestion.latencyMs.map { "\($0)ms" } ?? "离线"
      facade.interaction.recordInteraction(isDirectChat
        ? "轻对话 → \(PetAutonomyController.intentTitle(actionId))"
        : "慢脑反思 → \(PetAutonomyController.intentTitle(actionId))")

      var steps: [CausalTraceStep] = []
      if let prompt = userPromptPreview {
        steps.append(CausalTraceStep(stage: "1. 用户搭话", headline: String(prompt.prefix(32)), detail: "隐私脱敏：\(facade.brainConfig.privacyRedacted ? "已开启" : "关闭")"))
      } else {
        steps.append(CausalTraceStep(stage: "1. 场景上下文", headline: facade.brainConfig.privacyRedacted ? worldState.appSceneLabel : worldState.humanSummary, detail: "隐私脱敏：\(facade.brainConfig.privacyRedacted ? "已隐藏窗口名" : "完整上下文")"))
      }
      steps.append(CausalTraceStep(stage: "2. 慢脑推理", headline: "\(modelTag)（\(latencyTag)）", detail: suggestion.innerMonologue ?? suggestion.rationale))
      if let note = suggestion.memoryNote, !note.isEmpty {
        steps.append(CausalTraceStep(stage: "3. 记忆写入", headline: note, detail: "工作记忆 TTL 180s"))
      }
      steps.append(CausalTraceStep(
        stage: "4. 白名单演绎",
        headline: PetAutonomyController.intentTitle(actionId),
        detail: (suggestion.bubbleText.map { "气泡：「\($0)」" } ?? "80% 安静演戏（无气泡）") + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
      ))

      recordCausalTrace(
        category: isDirectChat ? .interaction : .decision,
        source: source,
        headline: isDirectChat
          ? "回复并演绎「\(PetAutonomyController.intentTitle(actionId))」"
          : "慢脑选定「\(PetAutonomyController.intentTitle(actionId))」",
        humanSummary: suggestion.innerMonologue ?? suggestion.rationale,
        steps: steps,
        nowMs: nowMs
      )
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
    if let bubble = suggestion.bubbleText, !bubble.isEmpty {
      let duration = max(2.8, min(6.4, Double(bubble.count) * 0.14 + 1.8))
      facade.floatingStage.showPrimaryBubble(bubble, style: .speech, duration: duration)
    } else if let mono = suggestion.innerMonologue, !mono.isEmpty {
      let mood = resolveThoughtMood(for: actionId)
      let duration = max(3.6, min(6.0, Double(mono.count) * 0.16 + 2.2))
      facade.floatingStage.showPrimaryThought(mono, mood: mood, duration: duration)
    }
    let modelTag = suggestion.modelId ?? facade.activeBrainProfile.modelId
    let latencyTag = suggestion.latencyMs.map { "\($0)ms" } ?? "离线"
    facade.interaction.recordInteraction(isDirectChat
      ? "轻对话 → \(PetAutonomyController.intentTitle(actionId))"
      : "慢脑反思 → \(PetAutonomyController.intentTitle(actionId))")
    var steps: [CausalTraceStep] = []
    if let prompt = userPromptPreview {
      steps.append(CausalTraceStep(stage: "1. 用户搭话", headline: String(prompt.prefix(32)), detail: "隐私脱敏：\(facade.brainConfig.privacyRedacted ? "已开启" : "关闭")"))
    } else {
      steps.append(CausalTraceStep(stage: "1. 场景上下文", headline: facade.brainConfig.privacyRedacted ? worldState.appSceneLabel : worldState.humanSummary, detail: "隐私脱敏：\(facade.brainConfig.privacyRedacted ? "已隐藏窗口名" : "完整上下文")"))
    }
    steps.append(CausalTraceStep(stage: "2. 慢脑推理", headline: "\(modelTag)（\(latencyTag)）", detail: suggestion.innerMonologue ?? suggestion.rationale))
    if let note = suggestion.memoryNote, !note.isEmpty {
      steps.append(CausalTraceStep(stage: "3. 记忆写入", headline: note, detail: "工作记忆 TTL 180s"))
    }
    steps.append(CausalTraceStep(
      stage: "4. 白名单演绎",
      headline: PetAutonomyController.intentTitle(actionId),
      detail: suggestion.bubbleText.map { "气泡：「\($0)」" } ?? "80% 安静演戏（无气泡）"
    ))
    recordCausalTrace(
      category: isDirectChat ? .interaction : .decision,
      source: source,
      headline: isDirectChat
        ? "回复并演绎「\(PetAutonomyController.intentTitle(actionId))」"
        : "慢脑选定「\(PetAutonomyController.intentTitle(actionId))」",
      humanSummary: suggestion.innerMonologue ?? suggestion.rationale,
      steps: steps,
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Non-repeating shuffle-bag selector across playable 60fps music performances.
  func nextRotatedMusicDance(from subset: [String]? = nil) -> String? {
    let formId = facade.kernel.stateStore.profile.activeFormId
    let playable = BasicDanceCatalog.orderedDances.map(\.0).filter {
      BasicDanceCatalog.isPlayable($0, in: facade.kernel.packRegistry, formId: formId)
    }
    guard !playable.isEmpty else { return nil }
    if let subset, !subset.isEmpty {
      let filtered = subset.filter { playable.contains($0) }
      if !filtered.isEmpty {
        if let idx = danceRotationDeck.firstIndex(where: { filtered.contains($0) }) {
          return danceRotationDeck.remove(at: idx)
        }
        return filtered.randomElement()
      }
    }
    danceRotationDeck = danceRotationDeck.filter { playable.contains($0) }
    if danceRotationDeck.isEmpty {
      danceRotationDeck = playable.shuffled()
      if danceRotationDeck.count > 1, danceRotationDeck.first == facade.currentPrimaryIntent {
        danceRotationDeck.append(danceRotationDeck.removeFirst())
      }
    }
    return danceRotationDeck.isEmpty ? playable.first : danceRotationDeck.removeFirst()
  }

  /// User-facing "随机整一段": rotates all playable 60fps music performances (falling back to `dance.hip`).
  func triggerRandomPerformance(source: String = "随手整活") {
    let target = nextRotatedMusicDance() ?? "dance.hip"
    facade.triggerManualState(target, source: source, suppressThought: false)
  }

  func setSensorEnabled(id: String, enabled: Bool) {
    let nowMs = CoreClock.nowMs()
    facade.registry.setSensorEnabled(id: id, enabled: enabled, nowMs: nowMs)
    if id == MacOSAppContextSensor.id && !enabled {
      observedAppFullscreen = false
      facade.kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = isSimulatedFocusLocked }
    }
    if id == MacOSWindowGeometrySensor.id && !enabled {
      facade.floatingStage.cancelActiveJump()
      facade.locomotion.clearPinnedWindowHost()
      facade.locomotion.clearSidePeekHost(restorePosition: true)
    }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: true, animatePerch: true, isExplicitSpatialCommand: true)
    facade.locomotion.refreshSpatialTrackingTimerCadence()
  }

  // MARK: - Live Direct-Manipulation Sandbox Experiments

  func setAffectDrive(_ drive: AffectDrive, to value: Double) {
    let nowMs = CoreClock.nowMs()
    affectState = facade.registry.affectAdapter.setDrive(drive, to: value, world: worldState, nowMs: nowMs)
    if drive == .affection {
      facade.registry.memoryAdapter.syncPersistentAffection(affectState.affection)
    }
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  func injectSandboxUserReturn() {
    let nowMs = CoreClock.nowMs()
    facade.userIdleSensor.triggerSimulatedReturn(awaySeconds: 720, nowMs: nowMs)
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    // Immediately evaluate cognition so the user sees Utility AI react right away!
    _ = executeCognitionDecision(trigger: "久离归来实验")
  }

  func updateRules(_ mutate: (inout PetM2RulesConfig) -> Void) {
    let oldPace = facade.rules.paceTier
    mutate(&facade.rules)
    facade.settingsStore.update { s in
      facade.rules.write(into: &s)
    }
    facade.floatingStage.setAllowsDragPickup(facade.rules.allowDragPickup)
    if oldPace != facade.rules.paceTier {
      secondsUntilNextDecision = Self.initialCountdown(for: initiativeLevel, pace: facade.rules.paceTier)
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  func updateCompanionMode(_ level: InitiativeLevel) {
    facade.settingsStore.update { $0.petPolicy.initiativeLevel = level }
    facade.kernel.updatePolicy { $0.initiativeLevel = level }
    secondsUntilNextDecision = Self.initialCountdown(for: level, pace: facade.rules.paceTier)
    if level == .silent {
      facade.transitions.settleToIdleIfActive(source: "陪伴模式", reason: "切至「打盹」模式，收势回待机")
    } else {
      facade.interaction.resumeSleepCountdownIfLeavingSilentLock()
      appendAudit(
        category: .autonomy,
        source: "陪伴模式",
        headline: "切换为「\(companionModeLabel)」",
        detail: effectiveWeightsSummary
      )
      recordCausalTrace(
        category: .adapter,
        source: "陪伴模式",
        headline: "切换陪伴模式为「\(companionModeLabel)」",
        humanSummary: "系统已同步调整效用大脑活跃度基线",
        steps: [CausalTraceStep(stage: "策略变更", headline: companionModeLabel, detail: effectiveWeightsSummary)]
      )
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  func updateFocusProtectionEnabled(_ enabled: Bool) {
    facade.settingsStore.update { $0.petPolicy.suppressAutonomousWhileFocused = enabled }
    facade.kernel.updatePolicy { $0.suppressAutonomousWhileFocused = enabled }
    if isFocusProtectedNow {
      facade.transitions.settleToIdleIfActive(source: "专注保护", reason: "开启专注保护，当前全屏窗口拦截自主活动")
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: true, animatePerch: true)
  }

  func setSimulatedFocusLocked(_ locked: Bool) {
    isSimulatedFocusLocked = locked
    facade.appContextSensor.setSimulatedFocusLocked(locked)
    facade.kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = locked || observedAppFullscreen }
    if locked && focusProtectionEnabled {
      facade.transitions.settleToIdleIfActive(source: "专注保护", reason: "开启模拟全屏锁定，拦截自主活动并回待机")
    } else {
      facade.interaction.resumeSleepCountdownIfLeavingSilentLock()
      appendAudit(
        category: .blocked,
        source: "专注保护",
        headline: locked ? "模拟全屏已开启（保护未勾选）" : "模拟全屏已解除",
        detail: locked ? "当前未开启专注保护开关" : "自主大脑恢复正常倒计时（\(secondsUntilNextDecision)s）"
      )
      recordCausalTrace(
        category: .blocked,
        source: "专注保护",
        headline: locked ? "开启模拟全屏锁" : "解除模拟全屏锁",
        humanSummary: locked ? "当前专注锁状态已更新" : "自主大脑与窗顶吸附已恢复正常",
        steps: [CausalTraceStep(stage: "专注门控", headline: locked ? "锁定" : "解除", detail: "专注保护开关：\(focusProtectionEnabled ? "开启" : "关闭")")]
      )
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: true, animatePerch: true)
  }

  func updateObservedWorkspace(
    appName: String,
    bundleId: String = "",
    category: AppContextCategory? = nil,
    isFullscreen: Bool
  ) {
    let wasProtected = isFocusProtectedNow
    let prevApp = observedAppName
    observedAppName = appName.isEmpty ? "桌面" : appName
    observedAppFullscreen = isFullscreen
    facade.appContextSensor.updateObservedApp(appName: observedAppName, bundleId: bundleId, category: category, isFullscreen: isFullscreen)
    facade.kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = isFullscreen || isSimulatedFocusLocked }

    if prevApp != observedAppName {
      recordCausalTrace(
        category: .perception,
        source: "应用感知",
        headline: "前景切换：\(prevApp) → \(observedAppName)",
        humanSummary: isFullscreen ? "进入全屏场景，触发专注静默保护" : "世界模型已更新当前工作场景",
        steps: [CausalTraceStep(stage: "1. 感知输入", headline: observedAppName, detail: "全屏：\(isFullscreen ? "是" : "否")｜Bundle：\(bundleId.isEmpty ? "默认" : bundleId)")]
      )
    }

    if !wasProtected && isFocusProtectedNow {
      facade.transitions.settleToIdleIfActive(source: "专注保护", reason: "检测到全屏窗口「\(observedAppName)」，自动收势保持安静")
    } else if wasProtected && !isFocusProtectedNow {
      facade.interaction.resumeSleepCountdownIfLeavingSilentLock()
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: true, animatePerch: true)
  }

  func clearAuditLog() {
    auditLog.removeAll()
    facade.registry.observability.clear()
    causalTraces = []
  }

  // MARK: - Autonomous Heartbeat, Affect Evolution & Utility AI Execution

  /// Set `true` only while the Developer Studio / White-Box inspector UI is visible so the 1Hz
  /// heartbeat skips redundant Utility AI previews & adapter telemetry rebuilds in background operation.
  @ObservationIgnored var isObservabilityUIActive: Bool = false

  func refreshObservabilityIfNeeded() {
    let nowMs = facade.transitions.stateMachine.nowMs()
    if liveDecisionPreview == nil || adapterTelemetries.isEmpty || isObservabilityUIActive {
      liveDecisionPreview = facade.registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
      adapterTelemetries = facade.registry.allAdapterTelemetries(nowMs: nowMs)
    }
  }

  func tickOneSecond(rollOverride: Double? = nil) {
    let tickStart = CACurrentMediaTime()
    defer {
      PetPerfLogger.shared.recordMainThreadTask(
        kind: "autonomy.tick1s",
        ms: (CACurrentMediaTime() - tickStart) * 1000.0
      )
    }
    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.stateMachine.tickDecay(nowMs: nowMs)
    // Always sample into a local copy before committing to `worldState` (zero Swift exclusivity conflict with sensor callbacks!)
    var nextWorld = worldState
    facade.registry.sampleWorld(into: &nextWorld, nowMs: nowMs)
    if nextWorld != worldState {
      worldState = nextWorld
    }
    facade.registry.memoryAdapter.pruneExpired(nowMs: nowMs)
    let satietyDrain = facade.registry.feedingAdapter.satietyDrainPerSecond(
      currentIntent: facade.currentPrimaryIntent,
      focusProtected: isFocusProtectedNow
    )
    let nextAffect = facade.registry.affectAdapter.step(
      dt: 1.0,
      world: worldState,
      currentIntent: facade.currentPrimaryIntent,
      focusProtected: isFocusProtectedNow,
      satietyDrainRate: satietyDrain,
      nowMs: nowMs
    )
    if nextAffect != affectState {
      affectState = nextAffect
    }
    let nextMemory = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
    if nextMemory != memorySnapshot {
      memorySnapshot = nextMemory
    }
    syncLivingEmotionToStage()
    facade.resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: true)
    if isObservabilityUIActive {
      liveDecisionPreview = facade.registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
      adapterTelemetries = facade.registry.allAdapterTelemetries(nowMs: nowMs)
    }

    facade.interaction.advanceLiftReaction()

    // Keep sensors and physical input live, but neither the silent nor the regular
    // path may charge a second to a behavior that has not displayed its first frame.
    if facade.floatingStage.primaryActorPanel?.petView.playback.isFirstFramePending == true { return }

    if activeBlockReason != nil {
      pointerCloseStareSeconds = 0
      // In `.silent` mode (and NOT physically lifted/falling/focus-locked/paused), still let explicit
      // user-triggered finite actions (feeding strut/dance, manual peek, dizzy) finish & settle cleanly
      // while keeping `sleep.prone` continuous silent sleep & autonomous decisions untouched!
      let blockedOnlyBySilent = (initiativeLevel == .silent)
        && !facade.interaction.isLiftedNow
        && !facade.locomotion.isFallingFromPickup
        && !facade.floatingStage.isPerformingAnyMidairPhysics
        && facade.floatingStage.isActive
        && !isAutonomyPausedManually
        && !isFocusProtectedNow
        && !facade.locomotion.isSidePeekInTransit
      if blockedOnlyBySilent && !(facade.currentPrimaryIntent == "sleep.prone" && facade.interaction.isContinuousSilentSleep) {
        _ = facade.transitions.tickActiveBehaviorCountdownIfNeeded(nowMs: nowMs)
      }
      return
    }
    if facade.locomotion.isSidePeekInTransit {
      return
    }

    // Real-time INFP micro-interaction #1: Mouse hover caught while peeking from window edge (`peek.edge`)!
    if facade.floatingStage.isPointerCloseToPrimaryActor && facade.currentPrimaryIntent == "peek.edge" && !facade.interaction.isLiftedNow && !facade.transitions.isPlayingTransitionQueue && facade.transitions.stateMachine.activeQBESceneKey == nil {
      pointerCloseStareSeconds += 1
      if pointerCloseStareSeconds >= 2 && !facade.locomotion.hasTriggeredPeekHoverCaughtQBE {
        pointerCloseStareSeconds = 0
        facade.locomotion.markPeekCaught()
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
        if facade.interaction.allowsQuickBeatPopup,
           let qbePolicy = facade.transitions.stateMachine.scriptRegistry.script(for: "peek.edge").qbePolicy {
          facade.interaction.presentDeclarativeQBE(qbePolicy, generation: facade.interaction.qbeSceneGeneration)
          facade.interaction.recordInteraction("窗边偷瞄被悬停发现 → 弹出明牌分叉")
          appendAudit(
            category: .interaction,
            source: "鼠标悬停抓包",
            headline: "窗边偷瞄被发现，弹出明牌 QBE",
            detail: "\(qbePolicy.promptText)｜\(qbePolicy.defaultTrajectoryHint)"
          )
        } else {
          facade.floatingStage.showPrimaryThought("……被发现了。", mood: .curious, duration: 3.0)
        }
        return
      }
    } else if facade.floatingStage.isPointerCloseToPrimaryActor && facade.currentPrimaryIntent == "idle.front" && !facade.interaction.isLiftedNow && activeBehaviorRemainingSeconds == 0 {
      pointerCloseStareSeconds += 1
      if pointerCloseStareSeconds >= 5 && !memorySnapshot.hasActiveKind("recent_stare_react") {
        pointerCloseStareSeconds = 0
        facade.registry.memoryAdapter.recordWorking(
          kind: "recent_stare_react",
          title: "被一直盯着看，有点不好意思",
          detail: "50 秒冷却，保持自然留白",
          ttlSeconds: 50,
          intensity: 0.85,
          nowMs: nowMs
        )
        memorySnapshot = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
        facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
        if affectState.mood < 52,
           facade.transitions.launchExpansionPoseReaction(
             from: [NaiwaExpansionPoseCatalog.fingerWag, NaiwaExpansionPoseCatalog.armsCrossed],
             source: "久盯傲娇反击",
             writeSource: .autonomousTimer,
             customEntryLine: "喂喂，一直盯着本蛙可要收眼神费的！",
             nowMs: nowMs
           ) != nil {
          facade.interaction.recordInteraction("被久盯 → 傲娇反盯提醒")
          return
        }
        let starePool = [
          NaiwaExpansionPoseCatalog.cheekRest,
          NaiwaExpansionPoseCatalog.chinRestSquat,
          "emotion.happy",
        ]
        let chosenStare = starePool[bubbleCycleIndex % starePool.count]
        bubbleCycleIndex += 1
        if chosenStare.hasPrefix("pose."),
           facade.transitions.launchExpansionPoseReaction(
             from: [chosenStare],
             source: "久盯害羞歪头",
             writeSource: .autonomousTimer,
             customEntryLine: chosenStare == NaiwaExpansionPoseCatalog.cheekRest
               ? "一直盯着我看干嘛啦…耳朵都要发烫了"
               : "好呀，那我也蹲下来反盯着你，看谁先害羞～",
             nowMs: nowMs
           ) != nil {
          facade.interaction.recordInteraction("被久盯 → \(PetAutonomyController.intentTitle(chosenStare))")
          return
        }
        if affectState.mood >= 65 {
          let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "emotion.happy", source: .autonomousTimer, reason: "久盯破功微笑"))
          if res.accepted {
            facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "emotion.happy", animated: true)
            activeBehaviorTitle = PetAutonomyController.intentTitle("emotion.happy")
            activeBehaviorRemainingSeconds = 0
          }
        } else {
          facade.floatingStage.setPrimaryLivingEmotion("curious")
        }
        let lines = ["一直盯着我看干嘛啦…", "耳朵都有点发烫了，没划走的对吧…"]
        facade.floatingStage.showPrimaryThought(lines[bubbleCycleIndex % lines.count], mood: .cozy, duration: 3.6)
        bubbleCycleIndex += 1
        return
      }
    } else {
      pointerCloseStareSeconds = 0
    }

    // Living Inner-Life Heartbeat (responsive yet gentle cadence scaled to companion mode):
    // - `sit.ledge`: 16s (balanced) / 24s (low)
    // - `walk.normal` / `walk.strut`: 12s
    // - `sleep.prone`: 32s gentle dream bubble
    // - `idle.front`: 22s (balanced) / 34s (low)
    let isLivelyMode = (initiativeLevel == .balanced || initiativeLevel == .custom)
    if !facade.theater.isBrainThinking && !facade.interaction.isLiftedNow && !facade.locomotion.isFallingFromPickup && !facade.floatingStage.isThoughtBubbleVisible && !facade.floatingStage.isQuickBeatEventActive {
      if facade.currentPrimaryIntent == "sleep.prone" {
        sitThoughtSeconds = 0
        idleThoughtSeconds = 0
        walkThoughtSeconds = 0
        facade.interaction.advanceDreamClock()
      } else if facade.currentPrimaryIntent == "sit.ledge" {
        facade.interaction.resetDreamClock()
        sitThoughtSeconds += 1
        idleThoughtSeconds = 0
        walkThoughtSeconds = 0
        if sitThoughtSeconds >= (isLivelyMode ? 16 : 24) {
          sitThoughtSeconds = 0
          emitContextualThought(for: "sit.ledge", hostAppName: facade.locomotion.activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
      } else if facade.currentPrimaryIntent == "walk.normal" || facade.currentPrimaryIntent == "walk.strut" {
        facade.interaction.resetDreamClock()
        sitThoughtSeconds = 0
        idleThoughtSeconds = 0
        walkThoughtSeconds += 1
        if walkThoughtSeconds >= 12 {
          walkThoughtSeconds = 0
          emitContextualThought(for: facade.currentPrimaryIntent, hostAppName: facade.locomotion.activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
      } else if facade.currentPrimaryIntent == "idle.front" && activeBehaviorRemainingSeconds == 0 {
        facade.interaction.resetDreamClock()
        sitThoughtSeconds = 0
        walkThoughtSeconds = 0
        idleThoughtSeconds += 1
        if idleThoughtSeconds >= (isLivelyMode ? 22 : 34) {
          idleThoughtSeconds = 0
          emitContextualThought(for: "idle.front", hostAppName: facade.locomotion.activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
      } else {
        facade.interaction.resetDreamClock()
        sitThoughtSeconds = 0
        idleThoughtSeconds = 0
        walkThoughtSeconds = 0
      }
    } else {
      facade.interaction.resetDreamClock()
      sitThoughtSeconds = 0
      idleThoughtSeconds = 0
      walkThoughtSeconds = 0
    }

    if facade.transitions.playPendingScheduledCompletion() { return }

    if facade.currentPrimaryIntent == "sleep.prone" && facade.interaction.isContinuousSilentSleep {
      return
    }

    if facade.transitions.tickActiveBehaviorCountdownIfNeeded(nowMs: nowMs) {
      return
    }

    // Never tick autonomous decisions or launch slow-brain reflection while a one-shot performance
    // (`emotion.laugh` / `emotion.happy` / `action.rain_walk` / `jump.land`), transition clip, or QBE card is active!
    if PetAutonomyController.isOneShotIntent(facade.currentPrimaryIntent)
      || facade.transitions.stateMachine.phase.isLockedTransition
      || facade.transitions.stateMachine.activeQBESceneKey != nil {
      return
    }

    if secondsUntilNextDecision > 1 {
      secondsUntilNextDecision -= 1
      if !facade.theater.isBrainThinking && facade.slowBrainSlot.shouldRunAutonomousReflection(nowMs: nowMs) {
        autonomousBrainTask?.cancel()
        autonomousBrainTask = Task { @MainActor [weak self] in
          guard let self else { return }
          await self.runAutonomousSlowBrainReflection(trigger: "慢脑定时反思", ignoreThrottle: false)
        }
      }
      return
    }

    if let rollOverride {
      performAutonomousDecision(trigger: "定时心跳", roll: rollOverride)
    } else {
      _ = executeCognitionDecision(trigger: "定时心跳")
    }
  }

  /// Evaluates the active `CognitionAdapter` (Utility AI or QuietGuard) and executes its winning action,
  /// emitting a full 5-step causal chain to `ObservabilityHub`.
  @discardableResult
  func executeCognitionDecision(trigger: String) -> String? {
    let nowMs = CoreClock.nowMs()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)

    if let reason = activeBlockReason {
      appendAudit(
        category: .blocked,
        source: "认知大脑（\(trigger)）",
        headline: "拦截自主决策",
        detail: "原因：\(reason)"
      )
      recordCausalTrace(
        category: .blocked,
        source: "认知大脑（\(trigger)）",
        headline: "门控拦截自主决策",
        humanSummary: "原因：\(reason)",
        steps: [
          CausalTraceStep(stage: "1. 感知世界", headline: worldState.humanSummary, detail: facade.locomotion.spatialResolution.statusSummary),
          CausalTraceStep(stage: "4. 门控裁决", headline: "拦截执行", detail: reason),
        ],
        candidatesSnapshot: liveDecisionPreview?.candidates ?? [],
        nowMs: nowMs
      )
      return nil
    }

    let ctx = buildCognitionContext(nowMs: nowMs)
    let decision = facade.registry.activeCognitionAdapter.evaluate(context: ctx)
    liveDecisionPreview = decision
    lastExecutedDecision = decision

    if decision.wasBlocked || decision.chosenAction == nil {
      let reason = decision.blockReason ?? "无可执行候选"
      appendAudit(category: .blocked, source: decision.adapterName, headline: "拦截自主决策", detail: reason)
      recordCausalTrace(
        category: .blocked,
        source: decision.adapterName,
        headline: "决策被门控拦截",
        humanSummary: decision.summary,
        steps: buildFiveStepChain(decision: decision, routeDetail: "保持原地守候"),
        candidatesSnapshot: decision.candidates,
        nowMs: nowMs
      )
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      return nil
    }

    let winner = decision.chosenAction!
    let routeDetail: String

    switch winner.actionId {
    case "perch.window":
      facade.resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: true)
      if let app = facade.locomotion.spatialResolution.perchedWindowName {
        facade.floatingStage.showPrimaryBubble("上去陪你看「\(app)」～", duration: 1.8)
        routeDetail = "空间锚定落站到「\(app)」窗口顶边"
      } else {
        routeDetail = facade.locomotion.spatialResolution.statusSummary
      }
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)

    case "beg.food":
      facade.transitions.cancelFollowUps()
      facade.floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
      if facade.currentPrimaryIntent != "sit.ledge" && facade.currentPrimaryIntent != "idle.front" {
        _ = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: "馋嘴讨食"))
        facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
      }
      facade.floatingStage.setPrimaryLivingEmotion("curious")
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = "馋嘴讨食"
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      _ = facade.registry.feedingAdapter.refreshCravingIfNeeded(
        currentAffect: affectState,
        dayPhase: worldState.dayPhase,
        force: true,
        nowMs: nowMs
      )
      let craving = facade.registry.feedingAdapter.activeCravingSnapshot(nowMs: nowMs)
      let craveBubble = craving?.line ?? "肚子咕噜噜了，想啃块小饼干…"
      facade.registry.memoryAdapter.recordWorking(
        kind: "recent_beg_food",
        title: craving.map { "嘴馋想吃\($0.snack.displayName)" } ?? "刚撒娇讨过零食",
        detail: "礼貌冷却 45 秒，右键卡片对应零食已亮心愿提示",
        ttlSeconds: 45,
        intensity: 0.9,
        nowMs: nowMs
      )
      memorySnapshot = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
      facade.floatingStage.showPrimaryBubble(craveBubble, duration: 3.2)
      routeDetail = craving.map { "点名嘴馋「\($0.snack.displayName)」" } ?? "活眼微弹撒娇讨食"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「馋嘴讨食」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "sit.ledge":
      facade.transitions.cancelFollowUps()
      let sitRes = facade.locomotion.enterAutonomousWindowLedgeSit(
        source: decision.adapterName,
        holdSeconds: max(14, winner.recommendedHoldSeconds),
        nowMs: nowMs
      )
      guard sitRes.accepted else { return nil }
      routeDetail = sitRes.routeDetail
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「窗沿托腮发呆」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "peek.edge":
      facade.transitions.cancelFollowUps()
      guard facade.triggerWindowSidePeek(
        source: decision.adapterName,
        writeSource: .autonomousFastBrain,
        explicitHoldSeconds: max(9, winner.recommendedHoldSeconds)
      ) else {
        return nil
      }
      routeDetail = "贴靠「\(facade.locomotion.activeSidePeekHost?.ownerName ?? "悬浮窗")」窗边暗中观察（\(activeBehaviorRemainingSeconds)s）"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「窗边偷瞄」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "walk.normal":
      facade.transitions.cancelFollowUps()
      facade.floatingStage.resetPatrolLegDistance()
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "walk.normal", animated: true)
      activeBehaviorRemainingSeconds = max(7, winner.recommendedHoldSeconds)
      activeBehaviorTitle = PetAutonomyController.intentTitle("walk.normal")
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      walkThoughtSeconds = 0
      emitContextualThought(for: "walk.normal", hostAppName: facade.locomotion.activeWindowHost?.ownerName)
      routeDetail = chain.isEmpty ? "3/4 悠哉闲逛（\(activeBehaviorRemainingSeconds)s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「自然闲逛溜达」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "walk.strut":
      facade.transitions.cancelFollowUps()
      facade.floatingStage.resetPatrolLegDistance()
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.strut", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "walk.strut", animated: true)
      activeBehaviorRemainingSeconds = max(10, winner.recommendedHoldSeconds)
      activeBehaviorTitle = PetAutonomyController.intentTitle("walk.strut")
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      walkThoughtSeconds = 0
      emitContextualThought(for: "walk.strut", hostAppName: facade.locomotion.activeWindowHost?.ownerName)
      routeDetail = chain.isEmpty ? "臭屁高抬膝拽步巡街（\(activeBehaviorRemainingSeconds)s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「臭屁拽步巡逻」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "dance.hip":
      facade.transitions.cancelFollowUps()
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "dance.hip", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "dance.hip", animated: true)
      activeBehaviorRemainingSeconds = max(9, winner.recommendedHoldSeconds)
      activeBehaviorTitle = PetAutonomyController.intentTitle("dance.hip")
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      emitContextualThought(for: "dance.hip", hostAppName: facade.locomotion.activeWindowHost?.ownerName)
      routeDetail = chain.isEmpty ? "淡人反差顶胯舞（\(activeBehaviorRemainingSeconds)s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「左右顶胯舞」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "sleep.prone":
      facade.transitions.cancelFollowUps()
      let hold = facade.resolveUndisturbedSleepSeconds(isManualTrigger: false)
      guard facade.interaction.enterSleepProneScene(source: decision.adapterName, writeSource: .autonomousFastBrain, isManualTrigger: false, explicitHoldSeconds: hold, nowMs: nowMs) else { return nil }
      routeDetail = facade.interaction.isContinuousSilentSleep ? "静默持续坐地打盹" : "自主坐地打盹（\(hold)s）"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「坐地打盹」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "emotion.grievance":
      facade.transitions.cancelFollowUps()
      let hold = Int.random(in: 18...25)
      guard facade.interaction.enterGrievanceScene(
        source: decision.adapterName,
        writeSource: .autonomousFastBrain,
        entryBubble: "唔…有点委屈，肚皮抱紧自己…",
        holdSeconds: hold,
        nowMs: nowMs
      ) else { return nil }
      routeDetail = "委屈抱肚偷瞄等哄（\(hold)s）"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「委屈抱肚」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "action.rain_walk":
      facade.transitions.cancelFollowUps()
      facade.floatingStage.resetPatrolLegDistance()
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "action.rain_walk", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "action.rain_walk", animated: true)
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = PetAutonomyController.intentTitle("action.rain_walk")
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      emitContextualThought(for: "action.rain_walk")
      routeDetail = chain.isEmpty ? "雨中漫步单遍放飞（~8.7s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「雨中漫步放飞」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "dance.spotlight":
      facade.transitions.cancelFollowUps()
      let target = nextRotatedMusicDance() ?? "dance.hip"
      let preludeLine = "突然心情爆棚！安全区没人看，先来段《\(PetAutonomyController.intentTitle(target))》♪"
      facade.registry.memoryAdapter.recordWorking(
        kind: "recent_music_dance",
        title: "刚自主演完「\(PetAutonomyController.intentTitle(target))」",
        detail: "30 分钟冷却，保持大舞稀缺惊喜感",
        ttlSeconds: 1_800,
        intensity: 1.0,
        nowMs: nowMs
      )
      memorySnapshot = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      facade.transitions.schedulePerformanceWithPrelude(preludeLine: preludeLine, style: .spark, duration: 3.0, delaySeconds: 0.56) { [weak self] in
        guard let self else { return }
        let res = self.facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: target, source: .autonomousFastBrain, reason: decision.adapterName))
        guard res.accepted else { return }
        self.facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: target, animated: true)
        self.activeBehaviorRemainingSeconds = PetAutonomyController.isOneShotIntent(target) ? 0 : 10
        self.activeBehaviorTitle = PetAutonomyController.intentTitle(target)
      }
      routeDetail = "开场白预备 → 安全区稀缺高光舞「\(PetAutonomyController.intentTitle(target))」"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「\(PetAutonomyController.intentTitle(target))」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "pose.chin_rest_companion", "pose.martial_warmup", "pose.tsundere_mood":
      facade.transitions.cancelFollowUps()
      guard let routine = facade.catalog.routines[winner.actionId],
            let targetPose = facade.transitions.pickPlayablePose(from: [winner.intentId] + routine.pool),
            targetPose != "idle.front" else { return nil }
      _ = facade.transitions.armExpansionPoseChoreographyIfNeeded(for: targetPose)
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: targetPose, source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else {
        facade.transitions.cancelFollowUps()
        return nil
      }
      if let next = routine.followUp(after: targetPose, energy: affectState.energy,
                                     mood: affectState.mood, hasWindow: facade.locomotion.activeWindowHost != nil),
         next.intentId == "sleep.prone" || NaiwaExpansionPoseCatalog.isPlayable(
           next.intentId, in: facade.kernel.packRegistry, formId: facade.kernel.stateStore.profile.activeFormId) {
        let hold = next.intentId == "sleep.prone" ? facade.resolveUndisturbedSleepSeconds(isManualTrigger: false) : 0
        facade.transitions.replaceFollowUps([(intentId: next.intentId, title: facade.catalog.title(for: next.intentId),
                                  holdSeconds: hold, source: next.source)])
      }
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: targetPose, animated: true)
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = PetAutonomyController.intentTitle(targetPose)
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      facade.registry.memoryAdapter.recordWorking(
        kind: "recent_expansion_pose",
        title: "刚演绎「\(PetAutonomyController.intentTitle(targetPose))」",
        detail: "100 秒冷却，与发呆/散步自然穿插",
        ttlSeconds: 100,
        intensity: 0.85,
        nowMs: nowMs
      )
      memorySnapshot = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
      routeDetail = "多阶段名场面演绎「\(PetAutonomyController.intentTitle(targetPose))」"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「\(PetAutonomyController.intentTitle(targetPose))」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "patrol.sequence":
      facade.startPatrolSequence(
        source: "效用大脑（\(trigger)）",
        detailPrefix: "\(winner.label) \(Int(round(winner.totalScore)))分",
        emitOwnCausalTrace: false
      )
      routeDetail = "启动两段式来回巡逻（常步 \(facade.rules.patrolWarmupSeconds)s → 拽步 \(facade.rules.patrolStrutSeconds)s）"

    case "idle.front":
      let current = facade.currentPrimaryIntent
      if facade.locomotion.activeWindowHost != nil && current == "idle.front" && affectState.boredom >= 20 {
        let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: "窗顶自然落座"))
        guard res.accepted else { return nil }
        let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
        activeBehaviorRemainingSeconds = 18
        activeBehaviorTitle = PetAutonomyController.intentTitle("sit.ledge")
        secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
        sitThoughtSeconds = 0
        emitContextualThought(for: "sit.ledge", hostAppName: facade.locomotion.activeWindowHost?.ownerName)
        routeDetail = chain.isEmpty ? "窗顶托腮发呆（18s）" : "衔接：\(chain.joined(separator: " → "))"
        appendAudit(category: .autonomy, source: decision.adapterName, headline: "窗顶自主落座「窗沿托腮坐」", detail: decision.summary)
      } else {
        if current != "idle.front" {
          let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: decision.adapterName))
          let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
          facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
          routeDetail = chain.isEmpty ? "回到自然待机" : "衔接：\(chain.joined(separator: " → "))"
        } else {
          routeDetail = "保持自然待机"
        }
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
        secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
        appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「原地守候」", detail: decision.summary)
      }

    default:
      facade.transitions.cancelFollowUps()
      let safeIntent = facade.catalog.allowedAIAction(NaiwaBrainActionWhitelist.sanitize(winner.intentId), directChat: false)
      let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: safeIntent, source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: safeIntent, animated: true)
      activeBehaviorRemainingSeconds = PetAutonomyController.isOneShotIntent(safeIntent) ? 0 : winner.recommendedHoldSeconds
      activeBehaviorTitle = (safeIntent == "idle.front") ? nil : winner.label
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      if safeIntent != "idle.front" {
        emitContextualThought(for: safeIntent, hostAppName: facade.locomotion.activeWindowHost?.ownerName)
      }
      routeDetail = chain.isEmpty ? "切换至 \(winner.label)" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「\(winner.label)」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)
    }

    recordCausalTrace(
      category: .decision,
      source: "\(decision.adapterName)（\(trigger)）",
      headline: "选定「\(winner.label)」(\(Int(round(winner.totalScore)))分)",
      humanSummary: decision.summary,
      steps: buildFiveStepChain(decision: decision, routeDetail: routeDetail),
      candidatesSnapshot: decision.candidates,
      traceId: decision.traceId,
      nowMs: nowMs
    )
    adapterTelemetries = facade.registry.allAdapterTelemetries(nowMs: nowMs)
    return winner.actionId
  }

  /// Immediately runs one Utility AI brain decision (wired to the Console's "立即决策" button).
  func triggerAutonomousDecisionNow(roll: Double? = nil) {
    if let roll {
      _ = performAutonomousDecision(trigger: "手动试跑", roll: roll)
    } else {
      _ = executeCognitionDecision(trigger: "手动试跑")
    }
  }

  /// Backward-compatible deterministic weighted decision entry point preserved for legacy tests.
  @discardableResult
  func performAutonomousDecision(trigger: String, roll: Double) -> String? {
    if let reason = activeBlockReason {
      appendAudit(
        category: .blocked,
        source: "自主大脑（\(trigger)）",
        headline: "拦截自主决策",
        detail: "原因：\(reason)"
      )
      return nil
    }

    let options = effectiveBehaviorDistribution()
    guard !options.isEmpty else { return nil }

    let clampedRoll = max(0.0, min(0.9999, roll))
    var acc = 0.0
    var chosen = options.last!
    for opt in options {
      acc += opt.weight
      if clampedRoll < acc {
        chosen = opt
        break
      }
    }

    let current = facade.currentPrimaryIntent
    let rollStr = String(format: "%.2f", clampedRoll)
    let pct = Int(round(chosen.weight * 100))

    if chosen.intentId == "idle.front" {
      if current != "idle.front" {
        let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: "自主大脑"))
        guard res.accepted else { return nil }
        let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        appendAudit(
          category: .autonomy,
          source: "自主大脑（\(trigger)）",
          headline: "命中「继续待机」→ 得意待机",
          detail: "掷点 \(rollStr)（权重 \(pct)%）" + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
        )
      } else {
        appendAudit(
          category: .autonomy,
          source: "自主大脑（\(trigger)）",
          headline: "保持「得意待机」",
          detail: "掷点 \(rollStr)（权重 \(pct)%），继续安静陪伴"
        )
      }
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = nil
      secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
      return "idle.front"
    }

    if chosen.intentId == "patrol.sequence" {
      facade.startPatrolSequence(source: "自主大脑（\(trigger)）", detailPrefix: "掷点 \(rollStr)（权重 \(pct)%）")
      return "patrol.sequence"
    }

    let nowMs = facade.transitions.stateMachine.nowMs()
    facade.transitions.cancelFollowUps()
    if chosen.intentId == "emotion.grievance" {
      if memorySnapshot.hasActiveKind("recent_grievance")
        || facade.transitions.stateMachine.stimulusField.snapshot(at: nowMs).agitationCooldownRemainingMs > 0 {
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
        secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
        return "idle.front"
      }
      let hold = chosen.holdSeconds > 0 ? chosen.holdSeconds : Int.random(in: 18...25)
      guard facade.interaction.enterGrievanceScene(
        source: "自主大脑（\(trigger)）",
        writeSource: .autonomousFastBrain,
        entryBubble: "唔…有点委屈，肚皮抱紧自己…",
        holdSeconds: hold,
        nowMs: nowMs
      ) else { return nil }
      return chosen.intentId
    }
    if chosen.intentId == "sleep.prone" {
      let hold = chosen.holdSeconds > 0 ? chosen.holdSeconds : facade.resolveUndisturbedSleepSeconds(isManualTrigger: false)
      guard facade.interaction.enterSleepProneScene(
        source: "自主大脑（\(trigger)）",
        writeSource: .autonomousFastBrain,
        isManualTrigger: false,
        explicitHoldSeconds: hold,
        nowMs: nowMs
      ) else { return nil }
      return chosen.intentId
    }

    if chosen.intentId == "sit.ledge" {
      let sitRes = facade.locomotion.enterAutonomousWindowLedgeSit(
        source: "自主大脑（\(trigger)）",
        holdSeconds: max(14, chosen.holdSeconds),
        nowMs: nowMs
      )
      guard sitRes.accepted else { return nil }
      appendAudit(
        category: .autonomy,
        source: "自主大脑（\(trigger)）",
        headline: "\(PetAutonomyController.intentTitle(current)) → \(chosen.label)（\(activeBehaviorRemainingSeconds)s）",
        detail: "掷点 \(rollStr)（权重 \(pct)%）｜\(sitRes.routeDetail)"
      )
      return chosen.intentId
    }

    let res = facade.transitions.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: chosen.intentId, source: .autonomousFastBrain, reason: "自主大脑"))
    guard res.accepted else { return nil }
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    facade.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: chosen.intentId, animated: true)
    activeBehaviorRemainingSeconds = chosen.holdSeconds
    activeBehaviorTitle = chosen.label
    secondsUntilNextDecision = Self.nextRandomInterval(for: facade.rules.paceTier)
    emitContextualThought(for: chosen.intentId, hostAppName: facade.locomotion.activeWindowHost?.ownerName)

    let holdSuffix = chosen.holdSeconds > 0 ? "（\(chosen.holdSeconds)s）" : "（单遍自然回待机）"
    appendAudit(
      category: .autonomy,
      source: "自主大脑（\(trigger)）",
      headline: "\(PetAutonomyController.intentTitle(current)) → \(chosen.label)\(holdSuffix)",
      detail: "掷点 \(rollStr)（权重 \(pct)%）" + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
    )
    return chosen.intentId
  }

  func recordPluginReward(
    moodGain: Double, affectionGain: Double, boredomRelief: Double,
    kind: String, title: String, detail: String
  ) {
    let nowMs = CoreClock.nowMs()
    var next = affectState
    next.mood = min(98, next.mood + moodGain)
    next.affection = min(100, next.affection + affectionGain)
    next.boredom = max(0, next.boredom - boredomRelief)
    affectState = next
    facade.registry.memoryAdapter.syncPersistentAffection(next.affection)
    facade.registry.memoryAdapter.recordWorking(kind: kind, title: title, detail: detail,
                                         ttlSeconds: 30, intensity: 0.6, nowMs: nowMs)
  }

  /// Generates a lively, context-aware Thought Cloud reflecting what Naiwa is actually thinking
  /// during every motion (`sit.ledge`, `action.rain_walk`, `emotion.happy`, `emotion.laugh`, `idle.front`).
  func emitContextualThought(
    for intentId: String,
    hostAppName: String? = nil,
    respectAmbientCooldown: Bool = false
  ) {
    let app = (hostAppName ?? worldState.frontmostAppName).trimmingCharacters(in: .whitespacesAndNewlines)
    let hasApp = !app.isEmpty && app != "Desktop" && app != "Finder" && app != "Jax Buffer"
    let mood = resolveThoughtMood(for: intentId)

    let pool: [String]
    switch intentId {
    case "sit.ledge":
      var lines: [String] = []
      if worldState.appCategory == .coding && hasApp {
        lines.append("看着你在 \(app) 敲代码，这行逻辑好像有点绕…")
        lines.append("托腮认真围观一下…敲键盘的声音其实挺解压的")
      } else if worldState.appCategory == .writing && hasApp {
        lines.append("你在 \(app) 写东西好认真呀，我安安静静帮你攒灵感…")
      } else if hasApp && (app.contains("Safari") || app.contains("Chrome") || app.contains("Arc")) {
        lines.append("你在 \(app) 看什么有意思的呀，我也偷偷瞄一眼…")
      } else if hasApp {
        lines.append("乖乖坐在「\(app)」边上托腮发呆，不打扰你…")
      }
      if affectState.satiety < 45 {
        lines.append("脚丫晃着晃着…突然好想啃块燕麦小饼干…")
      }
      if affectState.energy < 42 {
        lines.append("吹着桌面微风，眼皮好像有点重重的…")
      }
      lines.append("托着下巴发一会儿呆，世界慢下来真好…")
      lines.append("小脚丫悬空晃呀晃，今天也算认真陪工了…")
      lines.append("在想如果外面下起小雨，踩水坑会是什么声音…")
      pool = lines

    case "peek.edge":
      var lines: [String] = []
      if worldState.appCategory == .coding && hasApp {
        lines.append("让我看看你在 \(app) 憋什么大招…")
        lines.append("我就瞄一眼这行代码，真就一眼…")
      } else if worldState.appCategory == .writing && hasApp {
        lines.append("在「\(app)」写什么呢，我就窗边瞄一眼…")
      } else if hasApp && (app.contains("Safari") || app.contains("Chrome") || app.contains("Arc")) {
        lines.append("让我瞅瞅你在 \(app) 刷什么好东西…")
      } else if hasApp {
        lines.append("我就从「\(app)」边上瞄一眼，绝不打扰…")
      }
      lines.append("我就看一眼，真就一眼…")
      lines.append("先探个头，侦察一下桌面动静…")
      pool = lines

    case "walk.normal":
      var lines: [String] = []
      if worldState.appCategory == .coding && hasApp {
        lines.append("路过瞅一眼 \(app)，这行先放你一马…")
        lines.append("嗯…起来巡视一圈，顺便看看你摸没摸鱼")
      } else if hasApp {
        lines.append("沿着「\(app)」慢慢巡视两步，风平浪静…")
      }
      if affectState.satiety < 45 {
        lines.append("溜达着寻摸一下…桌角有没有掉小饼干")
      }
      lines.append("坐久了，去那边溜达两步挪个地儿…")
      lines.append("嗯哼，桌面领地巡视中，一切尽在掌握…")
      lines.append("慢慢晃，不着急，这边光线看着还行…")
      lines.append("随便走走，看一眼屏幕另一边什么风向…")
      pool = lines

    case "walk.strut":
      var lines: [String] = []
      if worldState.appCategory == .coding && hasApp {
        lines.append("顺路从 \(app) 前面拽过去，假装我也很懂这行代码…")
      } else if hasApp {
        lines.append("在「\(app)」面前大摇大摆走一圈，领地主权拉满…")
      }
      lines.append("表面是个淡人，但步子必须六亲不认…")
      lines.append("腰板挺直、肚皮在前，精神状态领先版本…")
      lines.append("虽然内心已经躺平，但巡街气场绝不能输…")
      lines.append("膝盖抬高点，这片桌面暂时归我罩着…")
      pool = lines

    case "dance.hip":
      var lines: [String] = []
      if worldState.appCategory == .coding && hasApp {
        lines.append("你在 \(app) 憋需求，我先替你把精神状态顶到位…")
      } else if hasApp {
        lines.append("趁「\(app)」没注意，在桌边淡定顶两拍…")
      }
      lines.append("脸上毫无波澜，其实胯已经先跳起来了…")
      lines.append("既然安全区没人看，那就稍微抽象两拍…")
      lines.append("左顶胯，右顶胯，把今天的内耗全顶飞…")
      lines.append("情绪非常稳定，只是身体自带 BGM…")
      pool = lines

    case "action.rain_walk":
      pool = [
        "滴答滴答♪ 踩水坑最开心啦！",
        "闷了好久，出来在雨里撒欢跑一圈♪",
        "不管啦，转个圈把小烦恼全甩掉♪",
        "脚丫噼里啪啦踩水花，超自在的！",
      ]

    case "emotion.happy":
      pool = [
        "嘴角自己翘起来了，压都压不住…",
        "被留在桌边好好陪着，心里暖呼呼的…",
        "偷偷乐一下，今天状态真不错…",
      ]

    case "emotion.laugh":
      pool = [
        "哈哈哈哈不行了，突然想到件超好笑的事！",
        "彻底卸防！先笑翻打个滚再说！",
        "憋不住啦哈哈哈，圆肚皮都在颤！",
      ]

    case "emotion.grievance":
      pool = [
        "哼…戳这么多下，肚皮都快扁了…",
        "（偷瞄）…居然还不来哄我吗…",
        "深刻反省了三秒，决定先抱着肚皮不理你…",
      ]

    case "sleep.prone":
      pool = [
        "zZ…",
        "活着就行，偶尔喘气…",
      ]

    case "dance.world_abandons_me":
      pool = [
        "算了…哪怕整个世界抛弃我，BGM 也绝不能停♪",
        "情绪戏拉满！先演一段破碎感淡人独舞♪",
        "世界抛弃我？那我就用舞步反手抛弃内耗♪",
      ]

    case "dance.synchronized_crew":
      pool = [
        "灯光打好！本蛙一人就是一整支齐舞男团♪",
        "注意看我卡点，这齐舞走位零误差♪",
        "节拍响起来了，看我把桌面变成排练室♪",
      ]

    case "dance.social_shuffle":
      pool = [
        "谁把音响拧大了？！脚已经不听使唤开始社会摇了♪",
        "气氛到位！先摇一段把今天班味甩干净♪",
        "摇起来摇起来，桌面最靓的芒果球登场♪",
      ]

    case "dance.kpop_sync":
      pool = [
        "练习室灯光就位！K-pop 刀群舞走起♪",
        "表情管理在线，手脚卡点满分，快看我直拍♪",
        "这支 K-pop 专门偷偷练了好久，接好舞台♪",
      ]

    case "dance.shadow_flow":
      pool = [
        "影流之舞开大！一蛙舞出三个残影的气势♪",
        "丝滑走位启动，看我原地拉满魔性节奏♪",
        "别眨眼哦，影流步法现在正式上线♪",
      ]

    case "dance.mvp":
      pool = [
        "全场最佳已就位！今天桌面 MVP 必须颁给我♪",
        "MVP 专属返场秀！掌声先借我听两秒♪",
        "高光时刻降临，允许你多看两眼本蛙的帅气♪",
      ]

    case "dance.victory":
      pool = [
        "耶！胜利之舞开跳，今天顺风顺水♪",
        "拿下拿下！跳支小舞庆祝一下好心情♪",
        "胜利的节拍响起来了，分你一半好运气♪",
      ]

    case "idle.front":
      if affectState.satiety < 40 {
        pool = [
          "肚子悄悄咕噜了一声…一会儿要不要讨块饼干呢…",
          "感觉电量还有，就是胃里空落落的…",
        ]
      } else if affectState.energy < 38 {
        pool = [
          "有点犯困了…但还想再陪你一会儿…",
          "眼皮微微打架中，撑住再看你敲两行…",
        ]
      } else if memorySnapshot.hasActiveKind("recent_snack") {
        pool = [
          "刚刚那口零嘴还挺香的，回味一下…",
          "吃饱圆肚皮暖烘烘的，干活都更有精神陪你了…",
          "舔舔嘴角…下次还可以点播别的口味哦…",
        ]
      } else if worldState.dayPhase == .lateNight {
        pool = [
          "夜深了呀，忙完这一段记得早点休息哦…",
          "深夜桌面安安静静的，我守在角落陪着你…",
        ]
      } else if worldState.appCategory == .coding && hasApp {
        pool = [
          "你在 \(app) 好专注呀，那我安安静静站着回回血…",
          "嗯…写累了记得摸摸我，或者喝口水呀…",
          "偷偷围观你敲 \(app)，感觉这波一定能一次跑通…",
        ]
      } else {
        pool = [
          "今天桌面的光线挺温柔的，先发会儿呆…",
          "左右瞄一眼，领地巡视一切正常…",
          "要是一会儿无聊了，就去雨里撒欢跑一圈吧…",
          "右键点我还能投喂零嘴或者点支舞哦…",
        ]
      }

    default:
      pool = facade.catalog.choreographies[intentId]?.openingLines ?? [affectState.innerMonologue]
    }

    guard !pool.isEmpty else { return }
    let nowMs = CoreClock.nowMs()
    if respectAmbientCooldown && lastAmbientThoughtMs > 0 && (nowMs - lastAmbientThoughtMs) < 10_000 {
      return
    }
    lastAmbientThoughtMs = nowMs
    let line = pool[thoughtCycleIndex % pool.count]
    thoughtCycleIndex += 1
    let duration: TimeInterval = (intentId == "sit.ledge") ? 4.8 : 4.0
    facade.floatingStage.showPrimaryThought(line, mood: mood, duration: duration)
  }

  func resolveThoughtMood(for intentId: String) -> PetThoughtMood {
    if BasicDanceCatalog.titles[intentId] != nil {
      return .music
    }
    switch intentId {
    case "sit.ledge":
      if affectState.satiety < 45 { return .hungry }
      if worldState.appCategory == .coding { return .coding }
      return .daydream
    case "peek.edge":
      if worldState.appCategory == .coding { return .coding }
      return .curious
    case "walk.normal":
      if affectState.satiety < 45 { return .hungry }
      return .curious
    case "walk.strut":
      return .curious
    case "dance.hip":
      return .music
    case "action.rain_walk":
      return .music
    case "emotion.happy":
      return .cozy
    case "emotion.laugh":
      return .laugh
    case "emotion.grievance":
      return .daydream
    case "sleep.prone":
      return .cozy
    case "idle.front":
      if affectState.satiety < 40 { return .hungry }
      if worldState.appCategory == .coding { return .coding }
      return .daydream
    default:
      return .curious
    }
  }

  // MARK: - User Presence Event Hooks

  func handleUserReturned(awaySeconds: Double) {
    let nowMs = CoreClock.nowMs()
    let mins = max(1, Int(round(awaySeconds / 60.0)))
    facade.registry.memoryAdapter.recordWorking(
      kind: "user_returned",
      title: "主人离开 \(mins) 分钟刚回来",
      detail: "迎客记忆生效 35 秒，提升顶胯舞迎客意愿",
      ttlSeconds: 35,
      intensity: 1.5,
      nowMs: nowMs
    )
    facade.registry.memoryAdapter.recordEpisodicEvent("return_greeting", nowMs: nowMs)
    affectState = facade.registry.affectAdapter.apply(event: .userReturned(awaySeconds: awaySeconds), world: worldState, nowMs: nowMs)

    if facade.currentPrimaryIntent == "idle.front",
       activeBlockReason == nil,
       !facade.interaction.isLiftedNow,
       !facade.locomotion.isFallingFromPickup,
       activeBehaviorRemainingSeconds == 0 {
      if awaySeconds >= 1_200 {
        let longPool = [NaiwaExpansionPoseCatalog.armsCrossed, NaiwaExpansionPoseCatalog.chinRestProne]
        let entry = "哼，丢下我整整 \(mins) 分钟才回来…才没有一直在等你呢"
        if facade.transitions.launchExpansionPoseReaction(
          from: longPool,
          source: "久别重逢迎客",
          writeSource: .autonomousTimer,
          customEntryLine: entry,
          nowMs: nowMs
        ) == nil {
          facade.floatingStage.showPrimaryBubble(entry, duration: 3.0)
        }
      } else {
        let warmPool = [NaiwaExpansionPoseCatalog.cheekRest, NaiwaExpansionPoseCatalog.chinRestSquat]
        let entry = "你回来啦！我在这儿乖乖守了 \(mins) 分钟～"
        if facade.transitions.launchExpansionPoseReaction(
          from: warmPool,
          source: "归来暖心迎客",
          writeSource: .autonomousTimer,
          customEntryLine: entry,
          nowMs: nowMs
        ) == nil {
          facade.floatingStage.showPrimaryBubble(entry, duration: 2.6)
        }
      }
    } else {
      facade.floatingStage.showPrimaryBubble("你回来啦！本蛙等你好久～", duration: 2.2)
    }

    recordCausalTrace(
      category: .perception,
      source: "键鼠活跃感知",
      headline: "检测到主人离开 \(mins) 分钟归来",
      humanSummary: "心情 +14、亲密 +5，写入「迎客」工作记忆并触发归来演绎",
      steps: [
        CausalTraceStep(stage: "1. 感知输入", headline: "离线 \(mins) 分钟后恢复活跃", detail: "触发 UserPresence.justReturned"),
        CausalTraceStep(stage: "2. 记忆与情感", headline: affectState.emotion.label, detail: affectState.innerMonologue),
      ],
      nowMs: nowMs
    )
  }

  func handleUserLongIdle() {
    let nowMs = CoreClock.nowMs()
    affectState = facade.registry.affectAdapter.apply(event: .userIdleLong, world: worldState, nowMs: nowMs)
    if facade.currentPrimaryIntent == "idle.front",
       activeBlockReason == nil,
       !facade.interaction.isLiftedNow,
       !facade.locomotion.isFallingFromPickup,
       activeBehaviorRemainingSeconds == 0 {
      let soloPool = [
        NaiwaExpansionPoseCatalog.chinRestProne,
        NaiwaExpansionPoseCatalog.chinRestSquat,
        NaiwaExpansionPoseCatalog.shadowBox,
      ]
      _ = facade.transitions.launchExpansionPoseReaction(
        from: soloPool,
        source: "挂机自娱自乐",
        writeSource: .autonomousTimer,
        customEntryLine: "主人暂时走开啦…趁没人看自己找点乐子～",
        nowMs: nowMs
      )
    }
    recordCausalTrace(
      category: .perception,
      source: "键鼠活跃感知",
      headline: "主人超过 3 分钟未操作",
      humanSummary: "无聊度自然升高，自娱自乐切换闲暇姿态",
      steps: [CausalTraceStep(stage: "1. 感知输入", headline: "进入暂时离开态", detail: "无聊值升至 \(Int(round(affectState.boredom)))")],
      nowMs: nowMs
    )
  }

  // MARK: - Helpers & Snapshot Builder

  func syncAudioSilenceContext() {
    NativeAudioPlayer.shared.isStageHidden = !facade.floatingStage.isActive
    NativeAudioPlayer.shared.isContextSilenced =
      isFocusProtectedNow || initiativeLevel == .silent || !facade.floatingStage.isActive
  }

  func refreshAllPlaneSnapshots(
    nowMs: Int64,
    applySpatialMovement: Bool,
    animatePerch: Bool = false,
    isExplicitSpatialCommand: Bool = false
  ) {
    syncAudioSilenceContext()
    var nextWorld = worldState
    facade.registry.sampleWorld(into: &nextWorld, nowMs: nowMs)
    worldState = nextWorld
    facade.registry.memoryAdapter.pruneExpired(nowMs: nowMs)
    memorySnapshot = facade.registry.memoryAdapter.snapshot(nowMs: nowMs)
    affectState = facade.registry.affectAdapter.currentState
    syncLivingEmotionToStage()
    facade.resolveSpatialAnchorIfNeeded(
      nowMs: nowMs,
      applyMovement: applySpatialMovement,
      animate: animatePerch,
      isExplicitSpatialCommand: isExplicitSpatialCommand
    )
    liveDecisionPreview = facade.registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
    adapterTelemetries = facade.registry.allAdapterTelemetries(nowMs: nowMs)
    syncTracesFromHub()
  }

  func buildCognitionContext(nowMs: Int64) -> CognitionContext {
    // Evaluate if window perching is currently feasible (even when mode is freeDesktop or already resolved)
    let canPerch: Bool
    let rejectReason: String?
    if facade.registry.activeSpatialMode == .windowTopEdge {
      canPerch = facade.locomotion.spatialResolution.isPerchedOnWindow || (facade.locomotion.spatialResolution.fallbackReason == nil && worldState.frontmostWindow != nil)
      rejectReason = facade.locomotion.spatialResolution.fallbackReason
    } else {
      canPerch = false
      rejectReason = "当前为自由桌面模式"
    }

    return CognitionContext(
      world: worldState,
      affect: affectState,
      memory: memorySnapshot,
      initiativeLevel: initiativeLevel,
      focusProtected: isFocusProtectedNow,
      focusBlockReason: activeBlockReason,
      currentIntent: facade.currentPrimaryIntent,
      allowPatrol: facade.rules.allowAutonomousPatrol,
      allowDance: facade.rules.allowAutonomousDance,
      patrolDurationSeconds: facade.rules.patrolWarmupSeconds + max(facade.rules.patrolStrutSeconds, facade.rules.patrolWarmupSeconds + 4),
      windowPerchEnabled: facade.registry.activeSpatialMode == .windowTopEdge,
      isCurrentlyPerchedOnWindow: facade.locomotion.spatialResolution.isPerchedOnWindow,
      canPerchOnWindowNow: canPerch,
      windowPerchRejectReason: rejectReason,
      feedingEnabled: facade.registry.feedingAdapter.isEnabled,
      nowMs: nowMs
    )
  }

  private func buildFiveStepChain(decision: CognitionDecision, routeDetail: String) -> [CausalTraceStep] {
    let memText = memorySnapshot.workingItems.isEmpty
      ? "当前无活跃短期记忆"
      : memorySnapshot.workingItems.prefix(3).map { "\($0.title)(\($0.remainingSeconds(nowMs: decision.decidedAtMs))s)" }.joined(separator: " · ")
    let topScores = decision.candidates.prefix(3).map {
      $0.isBlocked ? "\($0.label)[拦]" : "\($0.label) \(Int(round($0.totalScore)))分"
    }.joined(separator: " / ")
    return [
      CausalTraceStep(stage: "1. 感知世界", headline: worldState.humanSummary, detail: facade.locomotion.spatialResolution.statusSummary),
      CausalTraceStep(stage: "2. 情感记忆", headline: "\(affectState.emotion.label)（精\(Int(round(affectState.energy))) 心\(Int(round(affectState.mood))) 聊\(Int(round(affectState.boredom))) 亲\(Int(round(affectState.affection)))）", detail: memText),
      CausalTraceStep(stage: "3. 效用打分", headline: decision.adapterName, detail: topScores),
      CausalTraceStep(stage: "4. 门控裁决", headline: decision.wasBlocked ? "已拦截" : "放行执行", detail: decision.blockReason ?? decision.summary),
      CausalTraceStep(stage: "5. 具身路由", headline: decision.chosenAction?.label ?? "原地守候", detail: routeDetail),
    ]
  }

  func recordCausalTrace(
    category: CausalTraceCategory,
    source: String,
    headline: String,
    humanSummary: String,
    steps: [CausalTraceStep],
    candidatesSnapshot: [CandidateUtilityScore] = [],
    traceId: String = String(UUID().uuidString.prefix(8)).lowercased(),
    nowMs: Int64 = CoreClock.nowMs()
  ) {
    facade.registry.observability.record(CausalTraceRecord(
      traceId: traceId,
      timestampMs: nowMs,
      category: category,
      source: source,
      headline: headline,
      humanSummary: humanSummary,
      steps: steps,
      candidatesSnapshot: candidatesSnapshot
    ))
    syncTracesFromHub()
  }

  func syncTracesFromHub() {
    causalTraces = facade.registry.observability.traces
  }

  func appendAudit(category: PetAuditCategory, source: String, headline: String, detail: String) {
    auditLog.insert(
      PetAuditEntry(category: category, source: source, headline: headline, detail: detail),
      at: 0
    )
    if auditLog.count > 60 {
      auditLog.removeLast(auditLog.count - 60)
    }
  }

  static func initialCountdown(for level: InitiativeLevel, pace: PetPaceTier) -> Int {
    let r = pace.intervalRange
    switch level {
    case .silent: return r.upperBound
    case .low: return (r.lowerBound + r.upperBound) / 2
    case .balanced, .custom: return r.lowerBound
    }
  }

  static func nextRandomInterval(for pace: PetPaceTier) -> Int {
    Int.random(in: pace.intervalRange)
  }

  /// Maps live `AffectState`, short-term working memory, and continuous Layer 2 stimulus field into one of the
  /// 5 sculpted stop-motion clay resting expressions (`calm`, `happy`, `curious`, `drowsy`, `grumpy`).
  func syncLivingEmotionToStage() {
    let hasRapidPoke = memorySnapshot.workingItems.contains { $0.kind == "rapid_poke" }
    let hasRecentFeed = memorySnapshot.workingItems.contains { $0.kind == "recent_feed" }
    let stim = facade.transitions.stateMachine.stimulusField.snapshot(at: facade.transitions.stateMachine.nowMs())
    let peakThreshold = facade.transitions.stateMachine.stimulusField.config.agitationPeakThreshold
    let inAgCooldown = stim.agitationCooldownRemainingMs > 0
    let nextKey: String
    if affectState.emotion == .annoyed || affectState.mood < 42 || hasRapidPoke || (!inAgCooldown && stim.agitation >= peakThreshold * 0.76) {
      nextKey = "grumpy"
    } else if affectState.emotion == .drowsy || affectState.energy < 34 {
      nextKey = "drowsy"
    } else if affectState.emotion == .hungry || (stim.agitation >= peakThreshold * 0.45 && (inAgCooldown || stim.agitation < peakThreshold * 0.76)) {
      nextKey = "curious"
    } else if affectState.emotion == .delighted || (affectState.emotion == .smug && affectState.mood >= 76) || hasRecentFeed || stim.sootheWarmth >= 30 || stim.agitation >= 18 {
      nextKey = "happy"
    } else {
      nextKey = "calm"
    }
    if nextKey != activeLivingEmotionKey {
      activeLivingEmotionKey = nextKey
    }
    facade.floatingStage.setPrimaryLivingEmotion(nextKey)
  }
}
