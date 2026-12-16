import Foundation

// MARK: - Layer 3: Single Authoritative Lifecycle State Machine & P0-P3 Priority Arbiter

/// Authoritative playback lifecycle phase owned by `PetCore`'s `PetActionStateMachine`,
/// updated directly by View segment-completion and progress callbacks.
public enum PetLifecyclePhase: Equatable, Sendable {
  /// Settled at the `idle.front` hub.
  case resting
  /// Playing authored Enter transition clip(s) into `targetIntent`.
  case entering(targetIntent: String, remainingMs: Int64)
  /// Actively performing `intent` (looping sustained clip or one-shot clip).
  case performing(intent: String)
  /// Playing authored Exit transition clip(s) leaving `fromIntent` toward `targetIntent`.
  case exiting(fromIntent: String, targetIntent: String, remainingMs: Int64)
  /// Owned by P0 physical lift/drag/freefall/parabolic jump.
  case midairLocked(intent: String)

  public var isLockedTransition: Bool {
    switch self {
    case .entering, .exiting, .midairLocked:
      return true
    case .resting, .performing:
      return false
    }
  }

  public var isMidairLocked: Bool {
    if case .midairLocked = self { return true }
    return false
  }

  public var displayLabel: String {
    switch self {
    case .resting:
      return "静息待机"
    case .entering(let to, let rem):
      return "入场过渡(\(to) · \(rem)ms)"
    case .performing(let intent):
      return "演播中(\(intent))"
    case .exiting(let from, _, let rem):
      return "退场回正(\(from) · \(rem)ms)"
    case .midairLocked(let intent):
      return "物理滞空锁定(\(intent))"
    }
  }
}

/// Strict 4-tier priority hierarchy arbitrating ALL state writers across the pet runtime.
/// Lower rawValue = higher priority (`P0 > P1 > P2 > P3`).
public enum PetActionPriority: Int, Comparable, Sendable, CaseIterable {
  /// P0: Physical lift/drag, gravity fall, vanished host window, fullscreen focus lock / silent-mode safety.
  case p0PhysicalOrSafety = 0
  /// P1: Explicit user decision — QBE pill click, Quick Menu / Inspector state button, snack feeding, direct 2A chat.
  case p1ExplicitUser = 1
  /// P2: Direct physical touch — 0ms left-click Poke & back-and-forth hover PetRub.
  case p2DirectTouch = 2
  /// P3: Autonomous & background drivers — Utility AI fast brain, slow brain background reflection, duration auto-settle.
  case p3Autonomous = 3

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public var shortTag: String {
    switch self {
    case .p0PhysicalOrSafety: return "P0"
    case .p1ExplicitUser: return "P1"
    case .p2DirectTouch: return "P2"
    case .p3Autonomous: return "P3"
    }
  }
}

/// Typed writer identity for white-box auditing & priority arbitration.
public enum PetStateWriteSource: String, Equatable, Sendable {
  case pickupLift
  case gravityFall
  case focusSafetyLock
  case spatialSafety
  case quickBeatChoice
  case explicitMenu
  case feeding
  case directChat
  case directPoke
  case directPetRub
  case autonomousFastBrain
  case autonomousSlowBrain
  case autonomousTimer
  case oneShotNaturalReturn

  public var defaultPriority: PetActionPriority {
    switch self {
    case .pickupLift, .gravityFall, .focusSafetyLock, .spatialSafety:
      return .p0PhysicalOrSafety
    case .quickBeatChoice, .explicitMenu, .feeding, .directChat:
      return .p1ExplicitUser
    case .directPoke, .directPetRub:
      return .p2DirectTouch
    case .autonomousFastBrain, .autonomousSlowBrain, .autonomousTimer, .oneShotNaturalReturn:
      return .p3Autonomous
    }
  }
}

/// Single-slot input buffer captured during the final ~350ms of `.exiting` so user inputs right before settle are never eaten.
public struct BufferedExitInput: Equatable, Sendable {
  public let input: PetPhysicalInput
  public let priority: PetActionPriority
  public let capturedAtMs: Int64
  public let remainingExitMsAtCapture: Int64

  public init(
    input: PetPhysicalInput,
    priority: PetActionPriority,
    capturedAtMs: Int64,
    remainingExitMsAtCapture: Int64
  ) {
    self.input = input
    self.priority = priority
    self.capturedAtMs = capturedAtMs
    self.remainingExitMsAtCapture = remainingExitMsAtCapture
  }
}

/// Structured state-transition request submitted by ANY writer to the P0-P3 arbiter.
public struct PetStateTransitionRequest: Equatable, Sendable {
  public let targetIntent: String
  public let source: PetStateWriteSource
  public let priority: PetActionPriority
  public let reason: String
  public let locksMidair: Bool
  public let isNaturalCompletionReturn: Bool
  /// If true, returns to `idle.front` without arming a post-transition refractory lock.
  public let applyRefractoryLock: Bool
  /// Optional explicit hold duration preserved when an `.explicitMenu` request is buffered in the 350ms exit tail.
  public let requestedHoldSeconds: Int?

  public init(
    targetIntent: String,
    source: PetStateWriteSource,
    priority: PetActionPriority? = nil,
    reason: String,
    locksMidair: Bool = false,
    isNaturalCompletionReturn: Bool = false,
    applyRefractoryLock: Bool = true,
    requestedHoldSeconds: Int? = nil
  ) {
    self.targetIntent = targetIntent
    self.source = source
    // Numeric overrides can only reduce the authority of the actual writer.
    self.priority = max(source.defaultPriority, priority ?? source.defaultPriority)
    self.reason = reason
    self.locksMidair = locksMidair && (source == .pickupLift || source == .gravityFall)
    self.isNaturalCompletionReturn = isNaturalCompletionReturn && targetIntent == "idle.front"
    self.applyRefractoryLock = applyRefractoryLock
    self.requestedHoldSeconds = requestedHoldSeconds
  }
}

/// Result of submitting a transition request to the P0-P3 arbiter.
public enum PetArbitrationVerdict: Equatable, Sendable {
  /// Transition committed; caller should drive `PetKernel` & renderer with `generation`.
  case accept(generation: UInt64, dismissedQBE: Bool)
  /// Request captured in the 350ms exit tail single-slot buffer; will auto-flush on exit completion.
  case bufferedForExitTail(remainingMs: Int64, reason: String)
  /// Same active/entering intent — idempotent soft-clay degrade, NEVER restarts clip back to frame 0.
  case degradeIdempotent(jellyStrength: Double, reason: String)
  /// Rejected by priority / lock / QBE / grace guard.
  case reject(reason: String)
}

/// Declarative execution directive produced by `PetActionStateMachine.handleDirectInput(...)`
/// so the host runtime executes pure side-effects (jelly, bubble, QBE, kernel transition) without duplicating logic.
public enum PetEngineDirective: Equatable, Sendable {
  /// Soft-clay tactile response in place (no state switch).
  case tactileInPlace(
    jellyStrength: Double,
    bubbleTone: SceneBubbleTone?,
    line: String?,
    holdExtensionSeconds: Int,
    maxHoldSeconds: Int,
    energyDelta: Double,
    moodDelta: Double,
    affectionDelta: Double,
    livingEmotionHint: String?,
    dismissesQBE: Bool,
    auditHeadline: String
  )
  /// Active QBE card owns the decision fork — body click ONLY bounces softly & gently highlights the QBE card!
  case tactileAndPulseQBE(
    jellyStrength: Double,
    sceneKey: String,
    reason: String
  )
  /// Transition to a new intent driven by Layer 2 stimulus edge or Layer 4 declarative script.
  case transition(
    outcome: SceneTransitionOutcomeSpec,
    priority: PetActionPriority,
    source: PetStateWriteSource,
    dismissesQBE: Bool
  )
  /// Open the state's declarative QBE card (e.g. Poke while `sleep.prone`).
  case openQBE(
    policy: SceneQBEPolicy,
    jellyStrength: Double,
    suppressedFallbackThought: String
  )
  /// Extend active beat choreography hold (head-pet dodge).
  case extendChoreography(
    extraHoldSeconds: Double,
    jellyStrength: Double,
    bubbleTone: SceneBubbleTone,
    line: String,
    extensionIndex: Int
  )
  /// Captured in the single-slot ~350ms exit tail input buffer (anti-eaten-click).
  case bufferedInExitTail(
    jellyStrength: Double,
    remainingMs: Int64,
    reason: String
  )
  /// Degraded to throttled soft-clay bounce (e.g. entering/early-exiting lock, refractory, or reaction cap).
  case degradeTactileOnly(
    jellyStrength: Double,
    reason: String
  )
  /// Silently dropped (e.g. P0 midair lock, stale QBE option).
  case suppress(reason: String)
}

/// Immutable white-box observability snapshot of the entire 4-layer engine.
public struct PetStateMachineSnapshot: Equatable, Sendable {
  public let currentIntent: String
  public let phase: PetLifecyclePhase
  public let transitionGeneration: UInt64
  public let activeOwnerPriority: PetActionPriority
  public let activeQBESceneKey: String?
  public let hasBufferedExitInput: Bool
  public let stimulus: StimulusFieldSnapshot
  public let inStatePokeResponseCount: Int
  public let inStateRubResponseCount: Int
  public let degradedCount: Int
  public let suppressedCount: Int
  public let bufferedInputCaptureCount: Int
  public let bufferedInputFlushCount: Int
  public let qbeBodyRedirectCount: Int
  public let arbitrationRejectCount: Int
}

/// Single Authoritative Pet State Machine (Layer 3) unifying:
/// - Authoritative `Entering / Performing / Exiting / Resting / MidairLocked` lifecycle driven by View segment callbacks
/// - Layer 2 `InteractionStimulusField` (continuous agitation & sootheWarmth with rising-edge auto-consumption)
/// - Layer 4 `PetSceneScriptRegistry` (data-driven declarative interaction & QBE contracts)
/// - Unified P0–P3 Priority Arbiter gating ALL state writers
/// - Single-slot `350ms` exit tail input buffer (zero eaten inputs at end of exit animations)
/// - Single-source QBE contract (body clicks during QBE pulse card & never run hidden logic)
@MainActor
public final class PetActionStateMachine {
  public struct Config: Equatable, Sendable {
    /// Post-transition refractory window absorbing hardware bounce after switching to a new non-idle state.
    public var transitionRefractoryMs: Int64
    /// Single-slot exit tail input buffer window (~350ms before `.exiting` settles into `.resting`).
    public var exitInputBufferWindowMs: Int64
    /// Maximum age of a buffered exit input before it is considered stale on flush.
    public var exitInputBufferMaxAgeMs: Int64
    /// Minimum spacing between tactile-only soft-clay jelly impulses when spamming during locked transitions.
    public var tactileJellyThrottleMs: Int64
    /// Minimum spacing between casual idle poke speech bubbles.
    public var idleBubbleThrottleMs: Int64
    /// Grace window after user direct interaction during which P3 autonomous brain will not hijack.
    public var autonomousPostInteractionGraceMs: Int64

    public init(
      transitionRefractoryMs: Int64 = 380,
      exitInputBufferWindowMs: Int64 = 350,
      exitInputBufferMaxAgeMs: Int64 = 900,
      tactileJellyThrottleMs: Int64 = 180,
      idleBubbleThrottleMs: Int64 = 850,
      autonomousPostInteractionGraceMs: Int64 = 1_500
    ) {
      self.transitionRefractoryMs = max(0, transitionRefractoryMs)
      self.exitInputBufferWindowMs = max(50, exitInputBufferWindowMs)
      self.exitInputBufferMaxAgeMs = max(self.exitInputBufferWindowMs + 100, exitInputBufferMaxAgeMs)
      self.tactileJellyThrottleMs = max(40, tactileJellyThrottleMs)
      self.idleBubbleThrottleMs = max(100, idleBubbleThrottleMs)
      self.autonomousPostInteractionGraceMs = max(0, autonomousPostInteractionGraceMs)
    }
  }

  public var config: Config
  public var scriptRegistry: PetSceneScriptRegistry
  public var sceneDialogueLines: ((String) -> [String]?)?

  public func registerPluginScripts(_ scripts: [PetSceneScript], owner: String) {
    scriptRegistry.register(scripts, owner: owner)
  }

  public func unregisterPluginScripts(owner: String) {
    scriptRegistry.unregisterScripts(owner: owner)
  }
  public var stimulusField: InteractionStimulusField
  public var nowMsProvider: () -> Int64 = { CoreClock.nowMs() }

  // Authoritative State
  public private(set) var currentIntent: String = "idle.front"
  public private(set) var phase: PetLifecyclePhase = .resting
  public private(set) var transitionGeneration: UInt64 = 0
  public private(set) var activeOwnerPriority: PetActionPriority = .p3Autonomous
  private var activeWriter: PetStateWriteSource?
  public private(set) var activeQBESceneKey: String? = nil
  public private(set) var bufferedExitInput: BufferedExitInput? = nil

  // Generic per-visit counters (automatically reset on EVERY state change — zero state-name-specific fields!)
  public private(set) var inStatePokeResponseCount: Int = 0
  public private(set) var inStatePokeCapLineEmitted: Bool = false
  public private(set) var inStateRubResponseCount: Int = 0
  public private(set) var inStateChoreoExtendCount: Int = 0
  private var lastInStatePokeResponseMs: Int64 = 0
  private var lastInStateRubResponseMs: Int64 = 0
  private var lastBubbleEmissionMs: Int64 = 0
  private var lastTactileJellyMs: Int64 = 0
  private var stateTransitionRefractoryUntilMs: Int64 = 0
  private var lastUserInteractionAtMs: Int64 = 0
  private var lineCycleIndex: Int = 0

  // White-box diagnostic counters
  public private(set) var degradedCount: Int = 0
  public private(set) var suppressedCount: Int = 0
  public private(set) var bufferedInputCaptureCount: Int = 0
  public private(set) var bufferedInputFlushCount: Int = 0
  public private(set) var qbeBodyRedirectCount: Int = 0
  public private(set) var arbitrationRejectCount: Int = 0

  public init(
    config: Config = Config(),
    scriptRegistry: PetSceneScriptRegistry = .adultNaiwaPurePool,
    stimulusField: InteractionStimulusField = InteractionStimulusField()
  ) {
    self.config = config
    self.scriptRegistry = scriptRegistry
    self.stimulusField = stimulusField
  }

  public func nowMs() -> Int64 {
    nowMsProvider()
  }

  public func snapshot(nowMs explicitNowMs: Int64? = nil) -> PetStateMachineSnapshot {
    let now = explicitNowMs ?? nowMsProvider()
    return PetStateMachineSnapshot(
      currentIntent: currentIntent,
      phase: phase,
      transitionGeneration: transitionGeneration,
      activeOwnerPriority: activeOwnerPriority,
      activeQBESceneKey: activeQBESceneKey,
      hasBufferedExitInput: bufferedExitInput != nil,
      stimulus: stimulusField.snapshot(at: now),
      inStatePokeResponseCount: inStatePokeResponseCount,
      inStateRubResponseCount: inStateRubResponseCount,
      degradedCount: degradedCount,
      suppressedCount: suppressedCount,
      bufferedInputCaptureCount: bufferedInputCaptureCount,
      bufferedInputFlushCount: bufferedInputFlushCount,
      qbeBodyRedirectCount: qbeBodyRedirectCount,
      arbitrationRejectCount: arbitrationRejectCount
    )
  }

  /// Synchronizes active QBE card visibility with Layer 3 so the Single-Source QBE Contract is always authoritative.
  public func reportQBEVisibilityChanged(sceneKey: String?) {
    activeQBESceneKey = sceneKey
  }

  /// Advances continuous Layer 2 stimulus decay on heartbeat ticks.
  public func tickDecay(nowMs explicitNowMs: Int64? = nil) {
    let now = explicitNowMs ?? nowMsProvider()
    stimulusField.advance(to: now)
  }

  /// Clears refractory window when deterministic unit tests simulate elapsed scene beats without advancing wall clock.
  public func clearRefractoryWindowForSimulatedAdvance() {
    stateTransitionRefractoryUntilMs = 0
  }

  /// Deterministic test helper to force a specific authoritative lifecycle phase directly.
  public func setLifecyclePhaseForTesting(_ testPhase: PetLifecyclePhase) {
    phase = testPhase
    switch testPhase {
    case .resting:
      currentIntent = "idle.front"
    case .entering(let target, _):
      currentIntent = target
    case .performing(let intent):
      currentIntent = intent
    case .exiting(_, let target, _):
      currentIntent = target
    case .midairLocked(let intent):
      currentIntent = intent
    }
  }

  // MARK: - View Playback Lifecycle Callbacks (View -> Layer 3)

  /// Synchronizes the exact authored transition queue duration reported synchronously by the renderer
  /// immediately after `arbitrateTransition` accepts and `PetKernel.transitionPrimaryActor` mounts the new segments.
  public func syncCommittedTransitionPlayback(
    generation: UInt64,
    previousIntent: String,
    hasAuthoredTransitionSegments: Bool,
    transitionDurationMs: Int64
  ) {
    guard generation == transitionGeneration, !phase.isMidairLocked else { return }
    let clampedMs = max(0, transitionDurationMs)
    if currentIntent == "idle.front" {
      if hasAuthoredTransitionSegments && clampedMs > 0 {
        phase = .exiting(fromIntent: previousIntent, targetIntent: "idle.front", remainingMs: clampedMs)
      } else {
        phase = .resting
      }
    } else {
      if hasAuthoredTransitionSegments && clampedMs > 0 {
        phase = .entering(targetIntent: currentIntent, remainingMs: clampedMs)
      } else {
        phase = .performing(intent: currentIntent)
      }
    }
  }

  /// Called by the renderer during `.entering` or `.exiting` playback to keep `remainingMs` exact down to the frame.
  public func reportTransitionProgress(
    generation: UInt64? = nil,
    remainingMs: Int64,
    nowMs explicitNowMs: Int64? = nil
  ) {
    if let gen = generation, gen != transitionGeneration { return }
    let clampedRem = max(0, remainingMs)
    switch phase {
    case .entering(let target, _):
      phase = .entering(targetIntent: target, remainingMs: clampedRem)
    case .exiting(let from, let target, _):
      phase = .exiting(fromIntent: from, targetIntent: target, remainingMs: clampedRem)
    case .resting, .performing, .midairLocked:
      break
    }
    _ = explicitNowMs
  }

  /// Called by the renderer when all Enter transition segments have finished and the target state clip begins.
  public func reportEnterSegmentCompleted(
    generation: UInt64? = nil,
    intentId: String,
    nowMs explicitNowMs: Int64? = nil
  ) {
    if let gen = generation, gen != transitionGeneration { return }
    guard case .entering(let target, _) = phase, target == intentId else { return }
    phase = (target == "idle.front") ? .resting : .performing(intent: target)
    _ = explicitNowMs
  }

  /// Called by the renderer when all Exit transition segments have finished and the target state (`idle.front`) is settled.
  /// Atomically pops and returns any valid single-slot input captured during the final ~350ms exit tail!
  @discardableResult
  public func reportExitSegmentCompleted(
    generation: UInt64? = nil,
    targetIntent: String = "idle.front",
    nowMs explicitNowMs: Int64? = nil
  ) -> BufferedExitInput? {
    if let gen = generation, gen != transitionGeneration { return nil }
    guard case .exiting(_, let expectedTarget, _) = phase, expectedTarget == targetIntent else { return nil }
    let now = explicitNowMs ?? nowMsProvider()
    phase = (targetIntent == "idle.front") ? .resting : .performing(intent: targetIntent)
    currentIntent = targetIntent
    if targetIntent == "idle.front" {
      activeOwnerPriority = .p3Autonomous
    }

    guard let pending = bufferedExitInput else { return nil }
    bufferedExitInput = nil
    if (now - pending.capturedAtMs) <= config.exitInputBufferMaxAgeMs {
      bufferedInputFlushCount += 1
      return pending
    }
    return nil
  }

  /// Reconciles the state machine back to a clean steady phase when the floating stage is hidden,
  /// suspended for macOS sleep, or its transient transition/midair animations are forcibly reset.
  /// Prevents permanent `.entering` / `.exiting` / `.midairLocked` or ghost-QBE soft locks!
  @discardableResult
  public func reconcileSteadyPhaseAfterStageReset(
    currentIntent intent: String,
    nowMs explicitNowMs: Int64? = nil
  ) -> UInt64 {
    let now = explicitNowMs ?? nowMsProvider()
    transitionGeneration &+= 1
    currentIntent = intent
    phase = (intent == "idle.front") ? .resting : .performing(intent: intent)
    if intent == "idle.front" {
      activeOwnerPriority = .p3Autonomous
    }
    activeQBESceneKey = nil
    bufferedExitInput = nil
    stateTransitionRefractoryUntilMs = 0
    stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: now)
    return transitionGeneration
  }

  /// Releases P0 midair lock once physical gravity landing touchdown completes.
  public func releaseMidairLock(
    toIntent targetIntent: String = "idle.front",
    hasExitSegments: Bool,
    exitDurationMs: Int64,
    nowMs explicitNowMs: Int64? = nil
  ) -> UInt64 {
    let now = explicitNowMs ?? nowMsProvider()
    let prevIntent = currentIntent
    transitionGeneration &+= 1
    currentIntent = targetIntent
    activeQBESceneKey = nil
    bufferedExitInput = nil
    resetPerVisitStateCounters()
    stateTransitionRefractoryUntilMs = 0

    if targetIntent == "idle.front" {
      activeOwnerPriority = .p3Autonomous
      if hasExitSegments && exitDurationMs > 0 {
        phase = .exiting(fromIntent: prevIntent, targetIntent: "idle.front", remainingMs: exitDurationMs)
      } else {
        phase = .resting
      }
    } else {
      activeOwnerPriority = .p0PhysicalOrSafety
      phase = hasExitSegments && exitDurationMs > 0
        ? .entering(targetIntent: targetIntent, remainingMs: exitDurationMs)
        : .performing(intent: targetIntent)
    }
    stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: now)
    return transitionGeneration
  }

  // MARK: - Unified P0-P3 Transition Arbiter (ALL Writers Pass Through Here!)

  /// Arbitrates ANY state transition request across P0–P3.
  public func arbitrateTransition(
    _ request: PetStateTransitionRequest,
    hasAuthoredTransitionSegments: Bool = false,
    transitionDurationMs: Int64 = 0,
    continuingGeneration: UInt64? = nil,
    nowMs explicitNowMs: Int64? = nil
  ) -> PetArbitrationVerdict {
    let now = explicitNowMs ?? nowMsProvider()
    stimulusField.advance(to: now)

    if let generation = continuingGeneration,
       generation != transitionGeneration || request.source != activeWriter {
      arbitrationRejectCount += 1
      return .reject(reason: "原动作已被替换")
    }

    // 1. P0 Physical & Safety Override ALWAYS preempts unconditionally!
    if request.priority == .p0PhysicalOrSafety {
      return commitAcceptedTransition(
        request,
        hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
        transitionDurationMs: transitionDurationMs,
        now: now
      )
    }

    // 2. Active P0 Midair Lock strictly blocks all P1/P2/P3 transitions.
    if phase.isMidairLocked {
      suppressedCount += 1
      arbitrationRejectCount += 1
      return .reject(reason: "P0 物理滞空/下坠锁定中，拒绝 \(request.priority.shortTag) 写入")
    }

    // 3. Same-State Idempotency: NEVER restart an already-active or already-entering state back to frame 0!
    if request.targetIntent != "idle.front" {
      if case .entering(let to, _) = phase, to == request.targetIntent {
        degradedCount += 1
        return .degradeIdempotent(jellyStrength: nextThrottledJelly(base: 0.16, now: now), reason: "正在进入「\(request.targetIntent)」，幂等免重播")
      }
      if case .performing(let active) = phase, active == request.targetIntent {
        degradedCount += 1
        return .degradeIdempotent(jellyStrength: nextThrottledJelly(base: 0.18, now: now), reason: "已在「\(request.targetIntent)」演播中，幂等免重播")
      }
    } else if !request.isNaturalCompletionReturn {
      if phase == .resting {
        return .degradeIdempotent(jellyStrength: 0.0, reason: "已在待机中")
      }
      if case .exiting(_, let target, _) = phase, target == "idle.front" {
        degradedCount += 1
        return .degradeIdempotent(jellyStrength: 0.0, reason: "正在退场回待机，幂等不打断")
      }
    }

    // 4. Priority-specific rules:
    switch request.priority {
    case .p0PhysicalOrSafety:
      break // handled above

    case .p1ExplicitUser:
      if case .exiting(let from, _, let remainingMs) = phase {
        if request.source == .quickBeatChoice {
          suppressedCount += 1
          arbitrationRejectCount += 1
          return .reject(reason: "正在退场回正(\(from))，忽略过期 QBE 选项")
        }
        // In final 350ms exit tail, buffer explicit non-idle menu request (preserving requestedHoldSeconds)
        // so exit finishes seamlessly; feeding & directChat keep their custom bubbles/effects by committing directly!
        if request.source == .explicitMenu && remainingMs <= config.exitInputBufferWindowMs && request.targetIntent != "idle.front" {
          let buffered = BufferedExitInput(
            input: .explicitChoice(.manualIntent(intentId: request.targetIntent, holdSeconds: request.requestedHoldSeconds)),
            priority: .p1ExplicitUser,
            capturedAtMs: now,
            remainingExitMsAtCapture: remainingMs
          )
          bufferedExitInput = buffered
          bufferedInputCaptureCount += 1
          return .bufferedForExitTail(remainingMs: remainingMs, reason: "退场尾段(\(remainingMs)ms)防吃键缓冲「\(request.targetIntent)」")
        }
      }
      // Explicit P1 user commands (menu/feed/chat/QBE) targeting a NEW state are accepted cleanly!
      return commitAcceptedTransition(
        request,
        hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
        transitionDurationMs: transitionDurationMs,
        now: now
      )

    case .p2DirectTouch:
      if case .entering(let to, _) = phase {
        degradedCount += 1
        arbitrationRejectCount += 1
        return .reject(reason: "入场过渡锁定(\(to))，禁止 P2 中途截断")
      }
      if case .exiting(let from, _, _) = phase {
        degradedCount += 1
        arbitrationRejectCount += 1
        return .reject(reason: "退场回正锁定(\(from))，禁止 P2 中途截断")
      }
      return commitAcceptedTransition(
        request,
        hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
        transitionDurationMs: transitionDurationMs,
        now: now
      )

    case .p3Autonomous:
      // P3 NEVER interrupts in-flight transitions!
      if phase.isLockedTransition {
        arbitrationRejectCount += 1
        return .reject(reason: "过渡期锁定中，拦截 P3 自主写入")
      }
      // Natural completion settlement (one-shot finished or hold timer expired -> idle.front)
      if request.isNaturalCompletionReturn {
        if activeQBESceneKey != nil {
          arbitrationRejectCount += 1
          return .reject(reason: "QBE 明牌分叉进行中，延后 P3 自然收势")
        }
        return commitAcceptedTransition(
          request,
          hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
          transitionDurationMs: transitionDurationMs,
          now: now
        )
      }
      // Autonomous brain / slow brain background reflection must NEVER hijack active QBE or fresh user interactions!
      if activeQBESceneKey != nil {
        arbitrationRejectCount += 1
        return .reject(reason: "QBE 明牌分叉进行中，拦截 P3 自主决策")
      }
      if lastUserInteractionAtMs > 0 && (now - lastUserInteractionAtMs) < config.autonomousPostInteractionGraceMs {
        arbitrationRejectCount += 1
        return .reject(reason: "用户刚互动完保护期内，拦截 P3 自主抢占")
      }
      // The host supplies this generation only on actual completion or expiry.
      // A continuation still passes QBE, interaction grace and owner checks above/below.
      if continuingGeneration == transitionGeneration, activeOwnerPriority == .p3Autonomous,
         case .performing(let intent) = phase, intent == currentIntent {
        return commitAcceptedTransition(request, hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
                                        transitionDurationMs: transitionDurationMs, now: now)
      }
      let currentScript = scriptRegistry.script(for: currentIntent)
      if phase != .resting {
        arbitrationRejectCount += 1
        if currentScript.isOneShot {
          return .reject(reason: "当前单遍演出「\(currentIntent)」必须完整播完，拦截 P3 抢占")
        }
        if activeOwnerPriority < .p3Autonomous {
          return .reject(reason: "当前正演播高优状态(\(activeOwnerPriority.shortTag)·\(currentIntent))，拦截 P3 自主覆盖")
        }
        return .reject(reason: "当前正演播「\(currentIntent)」，等自然收势后再决策，拦截 P3 中途插队")
      }
      return commitAcceptedTransition(
        request,
        hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
        transitionDurationMs: transitionDurationMs,
        now: now
      )
    }

    return commitAcceptedTransition(
      request,
      hasAuthoredTransitionSegments: hasAuthoredTransitionSegments,
      transitionDurationMs: transitionDurationMs,
      now: now
    )
  }

  // MARK: - Unified Direct Input Processing (Layer 1 -> Layer 2 -> Layer 3 -> Layer 4)

  /// Processes a normalized Layer 1 physical input (`.poke`, `.petRub`, or `.explicitChoice(.quickBeatOption)`)
  /// through the continuous stimulus field, lifecycle locks, 350ms exit tail buffer, QBE single-source contract,
  /// and declarative scene script, returning one pure `PetEngineDirective`.
  public func handleDirectInput(
    _ input: PetPhysicalInput,
    isInHeadPetChoreography: Bool = false,
    nowMs explicitNowMs: Int64? = nil
  ) -> PetEngineDirective {
    let now = explicitNowMs ?? nowMsProvider()
    stimulusField.advance(to: now)

    // 1. Midair P0 lock always suppresses normal touches & choices.
    if phase.isMidairLocked {
      suppressedCount += 1
      return .suppress(reason: "P0 物理滞空/下坠锁定中")
    }

    // 2. Explicit QBE Pill Selection (P1 Mingpai Choice)
    if case .explicitChoice(.quickBeatOption(let sceneKey, let optionId)) = input {
      if case .exiting(let from, _, _) = phase {
        suppressedCount += 1
        return .suppress(reason: "正在退场回正(\(from))，忽略过期 QBE 选项")
      }
      let script = scriptRegistry.script(for: currentIntent)
      guard let qbe = script.qbePolicy, qbe.sceneKey == sceneKey, let option = qbe.option(id: optionId) else {
        suppressedCount += 1
        return .suppress(reason: "无效或已过期的 QBE 选项(\(sceneKey):\(optionId))")
      }
      lastUserInteractionAtMs = now
      activeQBESceneKey = nil
      switch option.outcome {
      case .transition(let spec):
        if spec.agitationCooldownMs > 0 {
          stimulusField.suppressAgitationEscalation(cooldownMs: spec.agitationCooldownMs, nowMs: now)
        } else {
          stimulusField.applyCareRelief(agitationRelief: 25, warmthGain: max(0, spec.affectionDelta * 4), nowMs: now)
        }
        return .transition(outcome: spec, priority: .p1ExplicitUser, source: .quickBeatChoice, dismissesQBE: true)
      case .stayWithReaction(let jelly, let holdExt, let maxHold, let moodDelta, let affDelta, let tone, let line):
        if holdExt > 0 {
          inStatePokeResponseCount += 1
          lastInStatePokeResponseMs = now
        }
        return .tactileInPlace(
          jellyStrength: jelly,
          bubbleTone: tone,
          line: line,
          holdExtensionSeconds: holdExt,
          maxHoldSeconds: maxHold,
          energyDelta: 0,
          moodDelta: moodDelta,
          affectionDelta: affDelta,
          livingEmotionHint: nil,
          dismissesQBE: true,
          auditHeadline: "QBE 明牌选择「\(option.label)」"
        )
      }
    }

    // 3. Explicit Manual Intent (e.g. flushed from exit buffer)
    if case .explicitChoice(.manualIntent(let targetIntent, _)) = input {
      lastUserInteractionAtMs = now
      let script = scriptRegistry.script(for: targetIntent)
      return .transition(
        outcome: SceneTransitionOutcomeSpec(
          targetIntent: targetIntent,
          reason: "退场尾段缓冲衔接「\(script.displayName)」",
          jellyStrength: 0.22,
          bubbleTone: .speech,
          entryLine: ""
        ),
        priority: .p1ExplicitUser,
        source: .explicitMenu,
        dismissesQBE: true
      )
    }

    // 4. Transition Commit Lock + Single-Slot 350ms Exit Tail Input Buffer (Axiom 3)
    switch phase {
    case .entering(let toIntent, _):
      degradedCount += 1
      return .degradeTactileOnly(
        jellyStrength: nextThrottledJelly(base: 0.16, now: now),
        reason: "入场过渡锁定(\(toIntent))，降级为软泥微弹"
      )
    case .exiting(let fromIntent, _, let remainingMs):
      if remainingMs <= config.exitInputBufferWindowMs && (input == .poke || isPetRub(input)) {
        bufferedExitInput = BufferedExitInput(
          input: input,
          priority: .p2DirectTouch,
          capturedAtMs: now,
          remainingExitMsAtCapture: remainingMs
        )
        bufferedInputCaptureCount += 1
        return .bufferedInExitTail(
          jellyStrength: nextThrottledJelly(base: 0.14, now: now),
          remainingMs: remainingMs,
          reason: "退场尾段(\(remainingMs)ms ≤ \(config.exitInputBufferWindowMs)ms)单槽防吃键缓冲"
        )
      }
      degradedCount += 1
      return .degradeTactileOnly(
        jellyStrength: nextThrottledJelly(base: 0.16, now: now),
        reason: "退场回正锁定(\(fromIntent) · 剩 \(remainingMs)ms)，降级为软泥微弹"
      )
    case .midairLocked:
      suppressedCount += 1
      return .suppress(reason: "物理滞空锁定中")
    case .resting, .performing:
      break
    }

    // 5. QBE Single-Source Mingpai Contract (Axiom 2):
    //    While a QBE card is lit, direct clicking (`.poke`) on Naiwa's body NEVER runs hidden logic —
    //    only gives lightweight soft-clay bounce and gently highlights/pulses the QBE card!
    if let qbeSceneKey = activeQBESceneKey, input == .poke {
      qbeBodyRedirectCount += 1
      lastUserInteractionAtMs = now
      return .tactileAndPulseQBE(
        jellyStrength: nextThrottledJelly(base: 0.16, now: now),
        sceneKey: qbeSceneKey,
        reason: "QBE 卡片亮起期间以卡片为唯一明牌分叉，身体轻戳仅微弹并微亮提示卡片"
      )
    }

    // 6. Post-Transition Refractory Window (absorbs trailing clicks immediately after entering a new non-idle state)
    if now < stateTransitionRefractoryUntilMs {
      degradedCount += 1
      return .degradeTactileOnly(
        jellyStrength: nextThrottledJelly(base: 0.16, now: now),
        reason: "切态防抖不应期（剩 \(stateTransitionRefractoryUntilMs - now)ms），降级为软泥微弹"
      )
    }

    lastUserInteractionAtMs = now
    let script = scriptRegistry.script(for: currentIntent)

    // 7. Evaluate Layer 1 input through Layer 2 continuous stimulus field & Layer 4 declarative scene script!
    switch input {
    case .poke:
      return evaluatePoke(script: script, now: now)
    case .petRub(let reversals, _):
      return evaluatePetRub(script: script, reversals: reversals, isInHeadPetChoreography: isInHeadPetChoreography, now: now)
    case .liftDragStart, .liftDragEnd, .explicitChoice:
      return .suppress(reason: "非直接触碰输入")
    }
  }

  // MARK: - Private Layer 2 + Layer 4 Evaluators

  private func evaluatePoke(script: PetSceneScript, now: Int64) -> PetEngineDirective {
    switch script.pokePolicy {
    case .ignore:
      suppressedCount += 1
      return .suppress(reason: "当前状态「\(script.displayName)」忽略轻戳")

    case .openQBE(let sceneKey, let jelly, let fallbackThought):
      guard let qbe = script.qbePolicy, qbe.sceneKey == sceneKey else {
        return .tactileInPlace(
          jellyStrength: jelly,
          bubbleTone: .thought,
          line: fallbackThought,
          holdExtensionSeconds: 0,
          maxHoldSeconds: 0,
          energyDelta: 0,
          moodDelta: 0,
          affectionDelta: 0,
          livingEmotionHint: nil,
          dismissesQBE: false,
          auditHeadline: "轻戳「\(script.displayName)」轻声回应"
        )
      }
      return .openQBE(policy: qbe, jellyStrength: jelly, suppressedFallbackThought: fallbackThought)

    case .stimulusDriven:
      // Resting Hub Idle (`idle.front`): 0ms instant physical bounce; sustained rapid poking peaks agitation -> `emotion.grievance`!
      let update = stimulusField.applyPoke(allowsAgitationEdge: true, nowMs: now)
      if case .agitationPeaked = update.edgeEvent {
        let outcome = SceneTransitionOutcomeSpec(
          targetIntent: "emotion.grievance",
          reason: "持续频繁轻戳刺激冲顶",
          jellyStrength: 0.42,
          moodDelta: -10,
          affectionDelta: 0,
          bubbleTone: .speech,
          entryLine: "哼…戳这么多下，肚皮都快扁了…"
        )
        return .transition(outcome: outcome, priority: .p2DirectTouch, source: .directPoke, dismissesQBE: true)
      }

      let ag = update.snapshot.agitation
      let inAgitationCooldown = update.snapshot.agitationCooldownRemainingMs > 0
      let warnThreshold = stimulusField.config.agitationPeakThreshold * 0.76
      let curiousThreshold = stimulusField.config.agitationPeakThreshold * 0.45
      let enteredWarningEdge = !inAgitationCooldown && update.agitationBefore < warnThreshold && ag >= warnThreshold

      let emotionHint: String
      let linePool: [String]
      let tone: SceneBubbleTone
      let moodDelta: Double
      let affectionDelta: Double
      if inAgitationCooldown {
        emotionHint = ag >= curiousThreshold ? "curious" : "happy"
        tone = .speech
        moodDelta = 1
        affectionDelta = 0.5
        linePool = ["刚哄好呢，这会儿大度不跟你计较～", "戳吧戳吧，刚原谅你心情好着呢～"]
      } else if ag >= warnThreshold {
        emotionHint = "grumpy"
        tone = .spark
        moodDelta = -3
        affectionDelta = 0
        linePool = ["再戳一下我可真要委屈了…", "喂！圆肚皮快被戳出小坑啦！"]
      } else if ag >= curiousThreshold {
        emotionHint = "curious"
        tone = .speech
        moodDelta = 1
        affectionDelta = 1.5
        linePool = ["诶呀圆肚皮软绵绵的～", "戳来戳去的，在喊我吗？"]
      } else {
        emotionHint = "happy"
        tone = .speech
        moodDelta = 3
        affectionDelta = 1.5
        linePool = ["戳我干嘛呀～", "在呢在呢，随时待命！", "嘿嘿，轻轻戳一下算陪工补贴哦～"]
      }

      // Emit bubble on the rising edge into warning OR when throttle window has elapsed (never unthrottled spam!).
      let emitLine: String?
      if enteredWarningEdge || (now - lastBubbleEmissionMs) >= config.idleBubbleThrottleMs {
        emitLine = nextLine(from: linePool)
        lastBubbleEmissionMs = now
      } else {
        emitLine = nil
      }

      return .tactileInPlace(
        jellyStrength: 0.36,
        bubbleTone: emitLine == nil ? nil : tone,
        line: emitLine,
        holdExtensionSeconds: 0,
        maxHoldSeconds: 0,
        energyDelta: 0,
        moodDelta: moodDelta,
        affectionDelta: affectionDelta,
        livingEmotionHint: emotionHint,
        dismissesQBE: false,
        auditHeadline: "0ms 轻戳即时弹动（刺激度 \(Int(round(ag)))）"
      )

    case .tactileReaction(let spec):
      // Optionally accumulate agitation and check rising-edge overflow (e.g. rapid pokes in `emotion.happy` / `walk.normal` / `sit.ledge`).
      let update = stimulusField.applyPoke(
        allowsAgitationEdge: spec.allowsAgitationOverflowToGrievance || spec.inPlaceAgitationPeakLine != nil,
        nowMs: now
      )
      if case .agitationPeaked = update.edgeEvent {
        if spec.allowsAgitationOverflowToGrievance {
          let outcome = SceneTransitionOutcomeSpec(
            targetIntent: "emotion.grievance",
            reason: "持续频繁轻戳刺激冲顶",
            jellyStrength: 0.42,
            moodDelta: -10,
            affectionDelta: 0,
            bubbleTone: .speech,
            entryLine: "哼…戳这么多下，肚皮都快扁了…"
          )
          return .transition(outcome: outcome, priority: .p2DirectTouch, source: .directPoke, dismissesQBE: true)
        } else if let peakLine = spec.inPlaceAgitationPeakLine {
          lastInStatePokeResponseMs = now
          lastBubbleEmissionMs = now
          return .tactileInPlace(
            jellyStrength: 0.36,
            bubbleTone: .spark,
            line: peakLine,
            holdExtensionSeconds: 0,
            maxHoldSeconds: spec.maxHoldSeconds,
            energyDelta: 0,
            moodDelta: -4,
            affectionDelta: 0,
            livingEmotionHint: "grumpy",
            dismissesQBE: false,
            auditHeadline: "「\(script.displayName)」刺激冲顶原地微炸毛"
          )
        }
      }

      if lastInStatePokeResponseMs > 0 && (now - lastInStatePokeResponseMs) < spec.cooldownMs {
        degradedCount += 1
        return .degradeTactileOnly(
          jellyStrength: nextThrottledJelly(base: 0.16, now: now),
          reason: "「\(script.displayName)」轻戳防抖冷却中"
        )
      }

      if let maxResp = spec.maxResponses {
        if inStatePokeResponseCount >= maxResp {
          if let capLine = spec.capLine, !inStatePokeCapLineEmitted {
            inStatePokeCapLineEmitted = true
            lastInStatePokeResponseMs = now
            lastBubbleEmissionMs = now
            return .tactileInPlace(
              jellyStrength: 0.22,
              bubbleTone: .speech,
              line: capLine,
              holdExtensionSeconds: 0,
              maxHoldSeconds: spec.maxHoldSeconds,
              energyDelta: 0,
              moodDelta: 0,
              affectionDelta: 0,
              livingEmotionHint: nil,
              dismissesQBE: false,
              auditHeadline: "「\(script.displayName)」触碰达上限收敛"
            )
          }
          degradedCount += 1
          return .degradeTactileOnly(
            jellyStrength: nextThrottledJelly(base: 0.15, now: now),
            reason: "「\(script.displayName)」触碰反应已达上限，收敛为静音软泥微弹"
          )
        }
      }

      inStatePokeResponseCount += 1
      lastInStatePokeResponseMs = now
      lastBubbleEmissionMs = now
      return .tactileInPlace(
        jellyStrength: spec.jellyStrength,
        bubbleTone: spec.bubbleTone,
        line: nextLine(from: spec.dialogueKey.flatMap { sceneDialogueLines?($0) } ?? spec.lines),
        holdExtensionSeconds: spec.holdExtensionSeconds,
        maxHoldSeconds: spec.maxHoldSeconds,
        energyDelta: spec.energyDelta,
        moodDelta: spec.moodDelta,
        affectionDelta: spec.affectionDelta,
        livingEmotionHint: nil,
        dismissesQBE: false,
        auditHeadline: "「\(script.displayName)」轻戳回应（第 \(inStatePokeResponseCount) 次）"
      )

    case .transition(let spec):
      if spec.agitationCooldownMs > 0 {
        stimulusField.suppressAgitationEscalation(cooldownMs: spec.agitationCooldownMs, nowMs: now)
      }
      return .transition(outcome: spec, priority: .p2DirectTouch, source: .directPoke, dismissesQBE: true)

    case .extendChoreography:
      degradedCount += 1
      return .degradeTactileOnly(jellyStrength: nextThrottledJelly(base: 0.20, now: now), reason: "演播微弹")
    }
  }

  private func evaluatePetRub(
    script: PetSceneScript,
    reversals: Int,
    isInHeadPetChoreography: Bool,
    now: Int64
  ) -> PetEngineDirective {
    switch script.petRubPolicy {
    case .ignore:
      suppressedCount += 1
      return .suppress(reason: "当前状态「\(script.displayName)」忽略轻抚")

    case .stimulusDriven:
      // Hub Idle (`idle.front`):
      // - Sustained affectionate rubbing crosses warmthMeltThreshold -> bursts into `emotion.laugh`!
      // - First cozy rub -> `emotion.happy` tsundere head-pet dodge choreography (`t_idle_to_headpet`, ZERO QBE popup!)
      let update = stimulusField.applyPetRub(reversals: reversals, allowsWarmthMeltEdge: true, nowMs: now)
      if case .warmthMelted = update.edgeEvent {
        let laughOutcome = SceneTransitionOutcomeSpec(
          targetIntent: "emotion.laugh",
          reason: "持续顺毛愉悦冲顶笑翻",
          jellyStrength: 0.36,
          moodDelta: 10,
          affectionDelta: 4,
          bubbleTone: .spark,
          entryLine: "哈哈哈哈好痒被你揉破防啦！"
        )
        return .transition(outcome: laughOutcome, priority: .p2DirectTouch, source: .directPetRub, dismissesQBE: true)
      }
      let headPetOutcome = SceneTransitionOutcomeSpec(
        targetIntent: "emotion.happy",
        reason: "来回轻抚傲娇躲摸头",
        jellyStrength: 0.28,
        moodDelta: 5,
        affectionDelta: 3,
        bubbleTone: .spark,
        entryLine: "才不要让你摸呢！",
        armsHeadPetChoreography: true
      )
      return .transition(outcome: headPetOutcome, priority: .p2DirectTouch, source: .directPetRub, dismissesQBE: true)

    case .extendChoreography(let spec):
      // Allow warmth melt once outside head-pet choreography OR after completing both tsundere extensions,
      // so continuous affectionate rubbing naturally escalates: dodge -> extend -> soften -> burst into `emotion.laugh`!
      let canMeltNow = !isInHeadPetChoreography || inStateChoreoExtendCount >= spec.maxExtensions
      let update = stimulusField.applyPetRub(reversals: reversals, allowsWarmthMeltEdge: canMeltNow, nowMs: now)
      if isInHeadPetChoreography {
        if lastInStateRubResponseMs > 0 && (now - lastInStateRubResponseMs) < spec.cooldownMs {
          degradedCount += 1
          return .degradeTactileOnly(
            jellyStrength: nextThrottledJelly(base: 0.18, now: now),
            reason: "轻抚追击防抖冷却中"
          )
        }
        if inStateChoreoExtendCount >= spec.maxExtensions {
          if case .warmthMelted = update.edgeEvent {
            let laughOutcome = SceneTransitionOutcomeSpec(
              targetIntent: spec.fallbackWarmthMeltIntent,
              reason: "持续揉搓彻底破防笑翻",
              jellyStrength: 0.36,
              moodDelta: 10,
              affectionDelta: 4,
              bubbleTone: .spark,
              entryLine: spec.fallbackWarmthMeltLine
            )
            return .transition(outcome: laughOutcome, priority: .p2DirectTouch, source: .directPetRub, dismissesQBE: true)
          }
          degradedCount += 1
          return .degradeTactileOnly(
            jellyStrength: nextThrottledJelly(base: 0.18, now: now),
            reason: "轻抚追击已达上限，柔和收势中"
          )
        }
        inStateChoreoExtendCount += 1
        inStateRubResponseCount += 1
        lastInStateRubResponseMs = now
        let isMelt = (inStateChoreoExtendCount >= spec.maxExtensions)
        return .extendChoreography(
          extraHoldSeconds: spec.extraHoldSeconds,
          jellyStrength: spec.jellyStrength,
          bubbleTone: isMelt ? .speech : .spark,
          line: isMelt ? spec.meltLine : spec.firstLine,
          extensionIndex: inStateChoreoExtendCount
        )
      }

      // Not in head-pet freeze (e.g. normal smile): sustained warmth melts into `emotion.laugh`!
      if case .warmthMelted = update.edgeEvent {
        let laughOutcome = SceneTransitionOutcomeSpec(
          targetIntent: spec.fallbackWarmthMeltIntent,
          reason: "开心时持续顺毛笑翻",
          jellyStrength: 0.36,
          moodDelta: 10,
          affectionDelta: 4,
          bubbleTone: .spark,
          entryLine: spec.fallbackWarmthMeltLine
        )
        return .transition(outcome: laughOutcome, priority: .p2DirectTouch, source: .directPetRub, dismissesQBE: true)
      }
      if lastInStateRubResponseMs > 0 && (now - lastInStateRubResponseMs) < spec.cooldownMs {
        degradedCount += 1
        return .degradeTactileOnly(jellyStrength: nextThrottledJelly(base: 0.16, now: now), reason: "轻抚冷却中")
      }
      inStateRubResponseCount += 1
      lastInStateRubResponseMs = now
      return .tactileInPlace(
        jellyStrength: 0.24,
        bubbleTone: .speech,
        line: "呼…再揉两下本蛙就要笑翻了…",
        holdExtensionSeconds: 0,
        maxHoldSeconds: 0,
        energyDelta: 0,
        moodDelta: 4,
        affectionDelta: 2,
        livingEmotionHint: nil,
        dismissesQBE: false,
        auditHeadline: "微笑中继续顺毛升温（愉悦度 \(Int(round(update.snapshot.sootheWarmth)))）"
      )

    case .transition(let spec):
      _ = stimulusField.applyPetRub(reversals: reversals, allowsWarmthMeltEdge: false, nowMs: now)
      if spec.agitationCooldownMs > 0 {
        stimulusField.suppressAgitationEscalation(cooldownMs: spec.agitationCooldownMs, nowMs: now)
      }
      return .transition(outcome: spec, priority: .p2DirectTouch, source: .directPetRub, dismissesQBE: true)

    case .tactileReaction(let spec):
      _ = stimulusField.applyPetRub(reversals: reversals, allowsWarmthMeltEdge: false, nowMs: now)
      let hadOpenQBE = (activeQBESceneKey != nil)
      if hadOpenQBE {
        // Gentle soothing rub while a QBE card (e.g. `sleep.prone.peek`) is lit cleanly dismisses the card and soothes!
        activeQBESceneKey = nil
      }
      if !hadOpenQBE && lastInStateRubResponseMs > 0 && (now - lastInStateRubResponseMs) < spec.cooldownMs {
        degradedCount += 1
        return .degradeTactileOnly(
          jellyStrength: nextThrottledJelly(base: 0.14, now: now),
          reason: "「\(script.displayName)」轻抚安抚节流中"
        )
      }
      if !hadOpenQBE, let maxResp = spec.maxResponses, inStateRubResponseCount >= maxResp {
        degradedCount += 1
        return .degradeTactileOnly(
          jellyStrength: nextThrottledJelly(base: 0.14, now: now),
          reason: "「\(script.displayName)」轻抚反应已达上限"
        )
      }
      inStateRubResponseCount += 1
      lastInStateRubResponseMs = now
      lastBubbleEmissionMs = now
      return .tactileInPlace(
        jellyStrength: spec.jellyStrength,
        bubbleTone: spec.bubbleTone,
        line: nextLine(from: spec.dialogueKey.flatMap { sceneDialogueLines?($0) } ?? spec.lines),
        holdExtensionSeconds: spec.holdExtensionSeconds,
        maxHoldSeconds: spec.maxHoldSeconds,
        energyDelta: spec.energyDelta,
        moodDelta: spec.moodDelta,
        affectionDelta: spec.affectionDelta,
        livingEmotionHint: nil,
        dismissesQBE: hadOpenQBE,
        auditHeadline: "「\(script.displayName)」顺毛安抚"
      )

    case .openQBE(let sceneKey, let jelly, let fallbackThought):
      guard let qbe = script.qbePolicy, qbe.sceneKey == sceneKey else {
        return .tactileInPlace(
          jellyStrength: jelly,
          bubbleTone: .thought,
          line: fallbackThought,
          holdExtensionSeconds: 0,
          maxHoldSeconds: 0,
          energyDelta: 0,
          moodDelta: 0,
          affectionDelta: 0,
          livingEmotionHint: nil,
          dismissesQBE: false,
          auditHeadline: "顺毛回应"
        )
      }
      return .openQBE(policy: qbe, jellyStrength: jelly, suppressedFallbackThought: fallbackThought)
    }
  }

  // MARK: - Private Transition Commit & Helpers

  private func commitAcceptedTransition(
    _ request: PetStateTransitionRequest,
    hasAuthoredTransitionSegments: Bool,
    transitionDurationMs: Int64,
    now: Int64
  ) -> PetArbitrationVerdict {
    let prevIntent = currentIntent
    let hadQBE = (activeQBESceneKey != nil)

    transitionGeneration &+= 1
    currentIntent = request.targetIntent
    activeOwnerPriority = (request.targetIntent == "idle.front") ? .p3Autonomous : request.priority
    activeWriter = request.source
    activeQBESceneKey = nil
    bufferedExitInput = nil
    switch request.source {
    case .directPoke, .directPetRub, .quickBeatChoice, .explicitMenu, .feeding, .directChat:
      lastUserInteractionAtMs = now
    case .autonomousFastBrain, .autonomousSlowBrain, .autonomousTimer, .oneShotNaturalReturn,
         .pickupLift, .gravityFall, .focusSafetyLock, .spatialSafety:
      if request.isNaturalCompletionReturn {
        lastUserInteractionAtMs = 0
      }
    }
    if prevIntent != request.targetIntent || request.priority == .p0PhysicalOrSafety {
      resetPerVisitStateCounters()
    }

    if request.locksMidair {
      phase = .midairLocked(intent: request.targetIntent)
      stateTransitionRefractoryUntilMs = 0
      stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: now)
    } else if request.targetIntent == "idle.front" {
      stateTransitionRefractoryUntilMs = 0
      if hasAuthoredTransitionSegments && transitionDurationMs > 0 {
        phase = .exiting(fromIntent: prevIntent, targetIntent: "idle.front", remainingMs: transitionDurationMs)
      } else {
        phase = .resting
      }
    } else {
      if hasAuthoredTransitionSegments && transitionDurationMs > 0 {
        phase = .entering(targetIntent: request.targetIntent, remainingMs: transitionDurationMs)
      } else {
        phase = .performing(intent: request.targetIntent)
      }
      if request.applyRefractoryLock {
        stateTransitionRefractoryUntilMs = now + config.transitionRefractoryMs
      } else {
        stateTransitionRefractoryUntilMs = 0
      }
    }

    if request.targetIntent == "idle.front" {
      lastBubbleEmissionMs = 0
    }
    return .accept(generation: transitionGeneration, dismissedQBE: hadQBE)
  }

  private func resetPerVisitStateCounters() {
    inStatePokeResponseCount = 0
    inStatePokeCapLineEmitted = false
    inStateRubResponseCount = 0
    inStateChoreoExtendCount = 0
    lastInStatePokeResponseMs = 0
    lastInStateRubResponseMs = 0
  }

  private func nextThrottledJelly(base: Double, now: Int64) -> Double {
    if lastTactileJellyMs > 0 && (now - lastTactileJellyMs) < config.tactileJellyThrottleMs {
      return 0.0
    }
    lastTactileJellyMs = now
    return base
  }

  private func nextLine(from pool: [String]) -> String? {
    guard !pool.isEmpty else { return nil }
    let line = pool[lineCycleIndex % pool.count]
    lineCycleIndex += 1
    return line
  }

  private func isPetRub(_ input: PetPhysicalInput) -> Bool {
    if case .petRub = input { return true }
    return false
  }
}
