import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain

public enum PetAuditCategory: String, CaseIterable, Sendable, Equatable {
  case all
  case autonomy
  case interaction
  case blocked
  case routing

  public var label: String {
    switch self {
    case .all: return "全部"
    case .autonomy: return "自主"
    case .interaction: return "交互"
    case .blocked: return "拦截"
    case .routing: return "路由"
    }
  }
}

public struct PetAuditEntry: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let timestampMs: Int64
  public let category: PetAuditCategory
  public let source: String
  public let headline: String
  public let detail: String

  public init(
    id: UUID = UUID(),
    timestampMs: Int64 = CoreClock.nowMs(),
    category: PetAuditCategory,
    source: String,
    headline: String,
    detail: String
  ) {
    self.id = id
    self.timestampMs = timestampMs
    self.category = category
    self.source = source
    self.headline = headline
    self.detail = detail
  }
}

public enum PetPaceTier: String, CaseIterable, Sendable, Equatable {
  case fast
  case normal
  case slow

  public var label: String {
    switch self {
    case .fast: return "快 8-15s"
    case .normal: return "中 15-30s"
    case .slow: return "慢 30-60s"
    }
  }

  public var shortLabel: String {
    switch self {
    case .fast: return "快"
    case .normal: return "中"
    case .slow: return "慢"
    }
  }

  public var intervalRange: ClosedRange<Int> {
    switch self {
    case .fast: return 8...15
    case .normal: return 15...30
    case .slow: return 30...60
    }
  }
}

public enum PetSingleClickAction: String, CaseIterable, Sendable, Equatable {
  case think
  case idle
  case disabled

  public var label: String {
    switch self {
    case .think: return "轻戳回应"
    case .idle: return "回待机"
    case .disabled: return "关闭"
    }
  }
}

public enum PetDoubleClickAction: String, CaseIterable, Sendable, Equatable {
  case dance
  case strut
  case inspector

  public var label: String {
    switch self {
    case .dance: return "顶胯舞"
    case .strut: return "去拽步"
    case .inspector: return "观测台"
    }
  }
}

public struct PetM2RulesConfig: Sendable, Equatable {
  public static let moduleKey = "pet.m2"

  public var paceTier: PetPaceTier
  public var allowAutonomousPatrol: Bool
  public var patrolWarmupSeconds: Int
  public var patrolStrutSeconds: Int
  public var allowAutonomousDance: Bool
  public var singleClickAction: PetSingleClickAction
  public var doubleClickAction: PetDoubleClickAction
  public var allowDragPickup: Bool
  public var spatialAnchorMode: SpatialAnchorMode
  public var cognitionAdapterId: String
  public var locomotionStyle: LocomotionStyle
  public var jumpArcTier: JumpArcTier
  public var landingDustEnabled: Bool
  public var feedingEnabled: Bool
  public var hungerPace: HungerPace

  public init(
    paceTier: PetPaceTier = .normal,
    allowAutonomousPatrol: Bool = true,
    patrolWarmupSeconds: Int = 3,
    patrolStrutSeconds: Int = 16,
    allowAutonomousDance: Bool = true,
    singleClickAction: PetSingleClickAction = .think,
    doubleClickAction: PetDoubleClickAction = .dance,
    allowDragPickup: Bool = true,
    spatialAnchorMode: SpatialAnchorMode = .freeDesktop,
    cognitionAdapterId: String = "cognition.system1.utility_ai",
    locomotionStyle: LocomotionStyle = .parabolicJump,
    jumpArcTier: JumpArcTier = .standard,
    landingDustEnabled: Bool = true,
    feedingEnabled: Bool = true,
    hungerPace: HungerPace = .gentle
  ) {
    self.paceTier = paceTier
    self.allowAutonomousPatrol = allowAutonomousPatrol
    self.patrolWarmupSeconds = max(1, min(10, patrolWarmupSeconds))
    self.patrolStrutSeconds = max(6, min(40, patrolStrutSeconds))
    self.allowAutonomousDance = allowAutonomousDance
    self.singleClickAction = singleClickAction
    self.doubleClickAction = doubleClickAction
    self.allowDragPickup = allowDragPickup
    self.spatialAnchorMode = spatialAnchorMode
    self.cognitionAdapterId = cognitionAdapterId
    self.locomotionStyle = locomotionStyle
    self.jumpArcTier = jumpArcTier
    self.landingDustEnabled = landingDustEnabled
    self.feedingEnabled = feedingEnabled
    self.hungerPace = hungerPace
  }

  public static func load(from settings: AppSettings) -> PetM2RulesConfig {
    let map = settings.moduleSettings[moduleKey] ?? [:]
    let pace = map["paceTier"]?.stringValue.flatMap(PetPaceTier.init(rawValue:)) ?? .normal
    let patrol = map["allowAutonomousPatrol"]?.boolValue ?? true
    let warmup = map["patrolWarmupSeconds"]?.doubleValue.map { Int($0.rounded()) } ?? 3
    let strut = map["patrolStrutSeconds"]?.doubleValue.map { Int($0.rounded()) } ?? 16
    let dance = map["allowAutonomousDance"]?.boolValue ?? true
    let single = map["singleClickAction"]?.stringValue.flatMap(PetSingleClickAction.init(rawValue:)) ?? .think
    let doubleAct = map["doubleClickAction"]?.stringValue.flatMap(PetDoubleClickAction.init(rawValue:)) ?? .dance
    let drag = map["allowDragPickup"]?.boolValue ?? true
    let spatial = map["spatialAnchorMode"]?.stringValue.flatMap(SpatialAnchorMode.init(rawValue:)) ?? .freeDesktop
    let cog = map["cognitionAdapterId"]?.stringValue ?? "cognition.system1.utility_ai"
    let loco = map["locomotionStyle"]?.stringValue.flatMap(LocomotionStyle.init(rawValue:)) ?? .parabolicJump
    let arc = map["jumpArcTier"]?.stringValue.flatMap(JumpArcTier.init(rawValue:)) ?? .standard
    let dust = map["landingDustEnabled"]?.boolValue ?? true
    let feedOn = map["feedingEnabled"]?.boolValue ?? true
    let hPace = map["hungerPace"]?.stringValue.flatMap(HungerPace.init(rawValue:)) ?? .gentle
    return PetM2RulesConfig(
      paceTier: pace,
      allowAutonomousPatrol: patrol,
      patrolWarmupSeconds: warmup,
      patrolStrutSeconds: strut,
      allowAutonomousDance: dance,
      singleClickAction: single,
      doubleClickAction: doubleAct,
      allowDragPickup: drag,
      spatialAnchorMode: spatial,
      cognitionAdapterId: cog,
      locomotionStyle: loco,
      jumpArcTier: arc,
      landingDustEnabled: dust,
      feedingEnabled: feedOn,
      hungerPace: hPace
    )
  }

  public func write(into settings: inout AppSettings) {
    settings.moduleSettings[Self.moduleKey] = [
      "paceTier": .string(paceTier.rawValue),
      "allowAutonomousPatrol": .bool(allowAutonomousPatrol),
      "patrolWarmupSeconds": .number(Double(patrolWarmupSeconds)),
      "patrolStrutSeconds": .number(Double(patrolStrutSeconds)),
      "allowAutonomousDance": .bool(allowAutonomousDance),
      "singleClickAction": .string(singleClickAction.rawValue),
      "doubleClickAction": .string(doubleClickAction.rawValue),
      "allowDragPickup": .bool(allowDragPickup),
      "spatialAnchorMode": .string(spatialAnchorMode.rawValue),
      "cognitionAdapterId": .string(cognitionAdapterId),
      "locomotionStyle": .string(locomotionStyle.rawValue),
      "jumpArcTier": .string(jumpArcTier.rawValue),
      "landingDustEnabled": .bool(landingDustEnabled),
      "feedingEnabled": .bool(feedingEnabled),
      "hungerPace": .string(hungerPace.rawValue),
    ]
  }
}

public struct WeightedBehaviorOption: Sendable, Equatable {
  public let intentId: String
  public let label: String
  public let weight: Double
  public let holdSeconds: Int
}

/// Pluggable 5-Plane Embodied AI Digital Human Runtime Orchestrator.
/// Connects:
/// - Plane 1: `MacOSAppContextSensor` + `MacOSUserIdleSensor` + `MacOSWindowGeometrySensor` -> `WorldState`
/// - Plane 2: `HomeostaticAffectAdapter` + `LayeredMemoryStore` -> `AffectState` + `MemorySnapshot`
/// - Plane 3: Hot-swappable `CognitionAdapter` (`UtilityAICognitionAdapter` <-> `QuietGuardCognitionAdapter`) + `SlowBrainCognitionSlot`
/// - Plane 4: Hot-swappable `SpatialAnchorAdapter` (`FreeDesktopAnchorAdapter` <-> `WindowTopEdgeAnchorAdapter`) -> `DesktopFloatingStageAdapter`
/// - Cross-Cutting: `ObservabilityHub` emitting full structured 5-step causal chains (zero black boxes!)
@MainActor
@Observable
public final class PetAutonomyController {
  private let kernel: PetKernel
  private let settingsStore: SettingsStore
  private let floatingStage: DesktopFloatingStageAdapter
  private let telemetryProducer: DesktopTelemetryProducer

  // Pluggable 5-Plane Adapter Registry & Built-In Sensors
  public let registry: DigitalHumanAdapterRegistry
  public let appContextSensor: MacOSAppContextSensor
  public let userIdleSensor: MacOSUserIdleSensor
  public let windowGeometrySensor: MacOSWindowGeometrySensor
  public let brainSecretStore: any BrainSecretStore
  public let brainProviderRegistry: BrainProviderRegistry
  public let slowBrainSlot: ModelBackedSlowBrainSlot

  private var heartbeatTimer: Timer?
  private var spatialTrackingTimer: Timer?
  private var currentSpatialPollInterval: TimeInterval = 0
  private var fastTrackingUntilMs: Int64 = 0
  private var pendingMouseJumpWorkItem: DispatchWorkItem?
  private var pendingPreludeWorkItem: DispatchWorkItem?
  private var pickupShowcaseReleaseWorkItem: DispatchWorkItem?
  private var autonomousBrainTask: Task<Void, Never>?
  /// Single authoritative 4-layer PetCore interaction & lifecycle state machine
  /// (Layer 1 Gesture -> Layer 2 Stimulus Field -> Layer 3 P0-P3 Arbiter & 350ms Exit Buffer -> Layer 4 Declarative Scene Scripts).
  public let stateMachine = PetActionStateMachine()
  private var appliedTestingPhaseOverride: PetLifecyclePhase? = nil
  private var rapidPokeEscalationCount: Int = 0
  private var petRubPoseRotationCount: Int = 0
  private var bubbleCycleIndex: Int = 0
  /// Unified single-source host representing a specific visible macOS window top edge Naiwa is currently perched on.
  public struct PerchedWindowHost: Sendable, Equatable {
    public var windowNumber: Int
    public var ownerName: String
    public var lastFrame: CoreRect
    public var occludedSinceMs: Int64?
  }

  /// Active Plan A floating-window side-edge host for `peek.edge` ("窗边暗中观察").
  /// `windowNumber == nil` represents the right screen-bezel fallback when no floating window has side clearance.
  public struct SidePeekWindowHost: Sendable, Equatable {
    public var windowNumber: Int?
    public var ownerName: String
    public var edge: MacOSWindowGeometrySensor.WindowSideEdge
    public var lastFrame: CoreRect
    public var screenVisibleFrame: CoreRect
    public var occludedSinceMs: Int64?
    public var returnOrigin: NSPoint
    public var wasPerchedBeforePeek: Bool
  }

  public private(set) var activeSidePeekHost: SidePeekWindowHost? = nil
  public private(set) var isSidePeekInTransit: Bool = false
  private var hasTriggeredPeekHoverCaughtQBE: Bool = false
  private var pendingSidePeekEnterTask: Task<Void, Never>? = nil
  private var sidePeekTransitGeneration: UInt64 = 0

  private var lastDesktopRestingOrigin: NSPoint? = nil
  private var wasPerchedOnWindow: Bool = false
  private var lastPerchedWindowNumber: Int? = nil
  private var lastLoggedFallbackReason: String? = nil
  public private(set) var activeWindowHost: PerchedWindowHost? = nil
  public private(set) var isSprintPreviewActive: Bool = false

  public var rules: PetM2RulesConfig
  public var isAutonomyPausedManually: Bool = false
  public var isSimulatedFocusLocked: Bool = false
  public private(set) var observedAppName: String = "桌面"
  public private(set) var observedAppFullscreen: Bool = false
  public private(set) var isLiftedNow: Bool = false
  public private(set) var isFallingFromPickup: Bool = false
  public private(set) var lastInteractionSummary: String = "等待互动"

  public private(set) var secondsUntilNextDecision: Int = 18
  public private(set) var activeBehaviorRemainingSeconds: Int = 0
  public private(set) var activeBehaviorTitle: String? = nil
  /// Optional queued follow-up stages (used by 2-stage patrol & full 4-state locomotion showcase!).
  public private(set) var pendingFollowUpStages: [(intentId: String, title: String, holdSeconds: Int, source: String)] = []
  public var pendingFollowUpStage: (intentId: String, title: String, holdSeconds: Int, source: String)? {
    pendingFollowUpStages.first
  }
  public private(set) var auditLog: [PetAuditEntry] = []

  // Live White-Box Snapshots consumed by the Human-Centered Observability Console
  public private(set) var worldState: WorldState = WorldState()
  public private(set) var affectState: AffectState = AffectState()
  public private(set) var memorySnapshot: MemorySnapshot = MemorySnapshot()
  public private(set) var liveDecisionPreview: CognitionDecision? = nil
  public private(set) var lastExecutedDecision: CognitionDecision? = nil
  public private(set) var spatialResolution: SpatialAnchorResolution = SpatialAnchorResolution(
    mode: .freeDesktop,
    targetOrigin: nil,
    patrolMinX: 12,
    patrolMaxX: 1200,
    isPerchedOnWindow: false,
    statusSummary: "自由停靠桌面"
  )
  public private(set) var causalTraces: [CausalTraceRecord] = []
  public private(set) var adapterTelemetries: [AdapterTelemetry] = []
  public private(set) var activeLivingEmotionKey: String = "calm"

  // Model-Agnostic System 2 Slow Brain State (Pluggable AI Chat module)
  public var isAIChatModuleActive: Bool = false
  public private(set) var brainConfig: BrainAdapterConfig
  var handleNaturalReminder: ((String) -> String?)?
  private var chatThinkingStartedAt: Date?
  @ObservationIgnored private var reminderInteractionStartedAt: Date?
  private var lastReminderTouchAt: Date?
  private var userTriggeredPerformanceIntent: String?
  private var pendingReminderCompletion: (intent: String, deadline: Date)?
  public private(set) var isBrainThinking: Bool = false
  public private(set) var pendingUserChatMessage: String? = nil
  public private(set) var activeThinkingThought: String? = nil
  public private(set) var brainChatTurns: [BrainChatTurn] = []
  public private(set) var lastBrainTestResult: BrainConnectionTestResult? = nil
  public private(set) var lastBrainStatusText: String = "待填写接口"
  /// Minimum organic reaction beat (seconds) so ultra-fast/offline replies still bloom a lively
  /// thinking cloud + pondering posture before speaking. Automatically `0` in XCTest / diagnostics.
  public var minimumChatThinkingSeconds: TimeInterval =
    (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ? 0.0 : 1.35)
  /// Calm reading interval between rolling inner-thought beats while awaiting a slow remote model.
  public var thinkingBeatStepSeconds: TimeInterval = 3.80
  private var thinkingBeatSequenceCursor: Int = 0
  private var lastAmbientThoughtMs: Int64 = 0

  /// Set `false` in headless deterministic unit tests where no tick timer drains `segmentQueue`.
  public var waitsForTransitionQueueBeforeCountdown: Bool = true
  public var onOpenInspectorRequested: (() -> Void)?
  private var pointerCloseStareSeconds: Int = 0
  private var lastStartleBubbleMs: Int64 = 0
  private var thoughtCycleIndex: Int = 0
  private var sitThoughtSeconds: Int = 0
  private var idleThoughtSeconds: Int = 0
  private var walkThoughtSeconds: Int = 0
  private var liftedElapsedSeconds: Int = 0
  var isPluginFeedbackContextBlocked: (() -> Bool)?
  public var onDesktopLiftShakeDetected: (@MainActor () -> Bool)?
  public var onDesktopLiftShakeProgress: (@MainActor (_ step: Int) -> Bool)?
  public var onRecentPluginPokeIntercept: (@MainActor () -> Bool)?
  private var bufferLiftShake = DesktopLiftShakeTracker()
  private var pendingLiftShakeDizzy: Bool = false
  private var danceRotationDeck: [String] = []
  private var lastLiftSamplePoint: NSPoint? = nil
  private var lastLiftSampleMs: Int64 = 0
  private var lastLiftDirX: Int = 0
  private var liftShakeReversals: Int = 0
  private var lastLiftShakeBubbleMs: Int64 = 0

  // Pure-Clay Declarative QBE & Beat Choreography State (Axiom 2: ONLY sustained story-fork states)
  private var qbeSceneGeneration: UInt64 = 0
  private var scheduledBeatTasks: [Task<Void, Never>] = []
  private var pendingQBETriggerForTesting: (@MainActor () -> Void)? = nil
  private var sleepDreamThoughtSeconds: Int = 0
  private var isContinuousSilentSleep: Bool = false
  /// Set `true` in headless unit tests so QBE beat cues fire synchronously via `fireScheduledQBEForTesting()` without real sleeps.
  public var skipsQuickBeatDelayForTesting: Bool = false
  /// Optional deterministic roll (`0.0..<1.0`) for testing the 3-loop vertical screen portal freefall easter egg.
  public var portalFallRollOverrideForTesting: Double? = nil
  public private(set) var lastPortalFallWrapCountForTesting: Int = 0
  private var lastHorizontalPortalBubbleMs: Int64 = 0
  private var pendingWindowSitWorkItem: DispatchWorkItem?

  /// White-box snapshot of the authoritative 4-layer PetCore state machine & continuous stimulus field.
  public var stateMachineSnapshot: PetStateMachineSnapshot {
    stateMachine.snapshot()
  }

  public init(
    kernel: PetKernel,
    settingsStore: SettingsStore,
    floatingStage: DesktopFloatingStageAdapter,
    telemetryProducer: DesktopTelemetryProducer,
    brainSecretStore: any BrainSecretStore = KeychainBrainSecretStore(),
    brainProviderRegistry: BrainProviderRegistry = BrainProviderRegistry.makeDefault()
  ) {
    self.kernel = kernel
    self.settingsStore = settingsStore
    self.floatingStage = floatingStage
    self.telemetryProducer = telemetryProducer
    self.brainSecretStore = brainSecretStore
    self.brainProviderRegistry = brainProviderRegistry
    stateMachine.sceneDialogueLines = { [weak kernel] key in
      kernel?.packRegistry.dialogueCatalog[key]?.map(\.text)
    }

    let loadedRules = PetM2RulesConfig.load(from: settingsStore.settings)
    self.rules = loadedRules

    let loadedBrainConfig = settingsStore.decodeModuleSettings(
      BrainAdapterConfig.self,
      moduleId: BrainAdapterConfig.moduleKey
    ) ?? BrainAdapterConfig()
    self.brainConfig = loadedBrainConfig
    let brainSlot = ModelBackedSlowBrainSlot(
      config: loadedBrainConfig,
      providerRegistry: brainProviderRegistry,
      secretStore: brainSecretStore
    )
    self.slowBrainSlot = brainSlot
    self.lastBrainStatusText = brainSlot.configurationHint

    let memoryStore = LayeredMemoryStore(stateStore: kernel.stateStore)
    let affectEngine = HomeostaticAffectAdapter(
      initialState: AffectState(
        energy: 82,
        mood: 72,
        boredom: 28,
        affection: memoryStore.snapshot(nowMs: CoreClock.nowMs()).persistentAffection
      )
    )
    let reg = DigitalHumanAdapterRegistry(
      affectAdapter: affectEngine,
      memoryAdapter: memoryStore,
      initialCognitionId: loadedRules.cognitionAdapterId,
      slowBrainSlot: brainSlot,
      initialSpatialMode: loadedRules.spatialAnchorMode,
      initialLocomotionStyle: loadedRules.locomotionStyle,
      feedingAdapter: TasteMemoryFeedingAdapter(enabled: loadedRules.feedingEnabled, pace: loadedRules.hungerPace)
    )
    self.registry = reg

    let appSensor = MacOSAppContextSensor()
    let idleSensor = MacOSUserIdleSensor()
    let winSensor = MacOSWindowGeometrySensor()
    self.appContextSensor = appSensor
    self.userIdleSensor = idleSensor
    self.windowGeometrySensor = winSensor

    reg.registerSensor(appSensor)
    reg.registerSensor(idleSensor)
    reg.registerSensor(winSensor)

    self.secondsUntilNextDecision = Self.initialCountdown(for: settingsStore.settings.petPolicy.initiativeLevel, pace: loadedRules.paceTier)
    self.floatingStage.setAllowsDragPickup(loadedRules.allowDragPickup)

    idleSensor.onUserReturned = { [weak self] awaySec in
      self?.handleUserReturned(awaySeconds: awaySec)
    }
    idleSensor.onUserBecameLongIdle = { [weak self] in
      self?.handleUserLongIdle()
    }
    winSensor.onAsyncWindowSnapshotUpdated = { [weak self] moved in
      guard let self else { return }
      let nowMs = CoreClock.nowMs()
      var nextWorld = self.worldState
      nextWorld.frontmostWindow = self.windowGeometrySensor.lastWindowSnapshot
      self.worldState = nextWorld
      if moved {
        self.fastTrackingUntilMs = nowMs + 1_200
      }
      if self.activeWindowHost == nil && self.activeSidePeekHost == nil && self.registry.activeSpatialMode == .windowTopEdge {
        self.resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: !moved)
      }
    }
    floatingStage.onPrimaryPointerProximityChanged = { [weak self] close in
      guard let self else { return }
      if !close {
        self.pointerCloseStareSeconds = 0
      }
      self.syncLivingEmotionToStage()
    }
    floatingStage.onPrimaryPointerStartle = { [weak self] in
      self?.handlePointerStartleMicroReaction()
    }
    floatingStage.onPrimaryOneShotFinished = { [weak self] generation, finishedIntent in
      self?.reportOneShotSequenceFinished(finishedIntent, generation: generation)
    }
    floatingStage.onPrimaryOneShotFrameAdvanced = { [weak self] generation, intentId, frameIndex in
      self?.handlePrimaryOneShotFrameAdvanced(generation: generation, intentId: intentId, frameIndex: frameIndex)
    }
    floatingStage.onPrimaryWindowLedgeSitBlendChanged = { [weak self] _ in
      self?.syncActiveWindowHostPostureIfNeeded(forIntent: self?.currentPrimaryIntent ?? "idle.front", animated: false)
    }
    floatingStage.onPrimaryPetRubGesture = { [weak self] reversals, totalTravelPt in
      self?.handlePetRubGesture(reversals: reversals, totalTravelPt: totalTravelPt)
    }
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
    floatingStage.onPrimaryHorizontalPortalWrap = { [weak self] exitedLeft in
      self?.handleHorizontalPortalWrap(exitedLeft: exitedLeft)
    }

    NativeAudioPlayer.shared.preloadFoleyAssets(baseDirectories: kernel.packRegistry.prioritizedNonPluginAssetDirectories)
    syncAudioSilenceContext()
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  // MARK: - Lifecycle

  public func start() {
    if heartbeatTimer == nil {
      let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.tickOneSecond()
        }
      }
      t.tolerance = 0.15
      RunLoop.main.add(t, forMode: .common)
      heartbeatTimer = t
    }
    refreshSpatialTrackingTimerCadence()
  }

  public func stop() {
    heartbeatTimer?.invalidate()
    heartbeatTimer = nil
    stopSpatialTrackingTimer()
    cancelSidePeekTransit(clearOcclusion: true)
    floatingStage.cancelActiveJump()
    stopSprintModeIfActive()
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    pendingMouseJumpWorkItem?.cancel()
    pendingMouseJumpWorkItem = nil
    autonomousBrainTask?.cancel()
    autonomousBrainTask = nil
    cancelAllSceneChoreography(dismissQBE: true)
  }

  // MARK: - Live Configuration & White-box Introspection

  public var initiativeLevel: InitiativeLevel {
    settingsStore.settings.petPolicy.initiativeLevel
  }

  public var focusProtectionEnabled: Bool {
    settingsStore.settings.petPolicy.suppressAutonomousWhileFocused
  }

  public var isFocusProtectedNow: Bool {
    focusProtectionEnabled && (isSimulatedFocusLocked || observedAppFullscreen)
  }

  public var companionModeLabel: String {
    switch initiativeLevel {
    case .silent: return "打盹"
    case .low: return "偷瞄"
    case .balanced, .custom: return "搭话"
    }
  }

  public var activeSpatialMode: SpatialAnchorMode {
    registry.activeSpatialMode
  }

  public var activeCognitionAdapterId: String {
    registry.activeCognitionAdapterId
  }

  public var activeLocomotionStyle: LocomotionStyle {
    registry.activeLocomotionStyle
  }

  public var isFeedingEnabled: Bool {
    registry.feedingAdapter.isEnabled
  }

  public var hungerPace: HungerPace {
    registry.feedingAdapter.hungerPace
  }

  public var locomotionConfig: LocomotionConfig {
    LocomotionConfig(
      style: registry.activeLocomotionStyle,
      arcTier: rules.jumpArcTier,
      landingDustEnabled: rules.landingDustEnabled
    )
  }

  public var liveAutonomyStatusText: String {
    if let reason = activeBlockReason {
      return "已暂停 · \(reason)"
    }
    if activeBehaviorRemainingSeconds > 0, let title = activeBehaviorTitle {
      if isPlayingTransitionQueue {
        return "衔接过渡中 → 即将「\(title)」(\(activeBehaviorRemainingSeconds)s)"
      }
      if let next = pendingFollowUpStage {
        return "「\(title)」\(activeBehaviorRemainingSeconds)s → 下段「\(next.title)」(\(next.holdSeconds)s)"
      }
      return "执行「\(title)」中 · \(activeBehaviorRemainingSeconds)s 后自动收势"
    }
    return "运行中 · \(secondsUntilNextDecision)s 后下次大脑评估"
  }

  private var isPlayingTransitionQueue: Bool {
    guard waitsForTransitionQueueBeforeCountdown,
          let tel = floatingStage.primaryPlaybackTelemetry else { return false }
    return !tel.queuedLabels.isEmpty
  }

  public var activeBlockReason: String? {
    if isLiftedNow { return "正在拎起拖拽" }
    if isFallingFromPickup || floatingStage.isPerformingAnyMidairPhysics { return "物理滞空/下坠中" }
    if !floatingStage.isActive { return "桌面奶蛙已隐藏" }
    if isAutonomyPausedManually { return "手动暂停自主" }
    if initiativeLevel == .silent { return "打盹模式（安静陪伴）" }
    if isFocusProtectedNow {
      return isSimulatedFocusLocked ? "模拟全屏专注保护" : "全屏专注保护（\(observedAppName)）"
    }
    return nil
  }

  public func effectiveBehaviorDistribution() -> [WeightedBehaviorOption] {
    guard initiativeLevel != .silent else { return [] }
    let isLively = (initiativeLevel == .balanced || initiativeLevel == .custom)
    let isPerched = (activeWindowHost != nil) || wasPerchedOnWindow
    var raw: [WeightedBehaviorOption]
    if isPerched {
      // Pure 11-state 60fps Living Pool on window edges: favor calm ledge chin-rest sitting, side peeking & relaxed edge strolling!
      raw = [
        WeightedBehaviorOption(intentId: "idle.front", label: "窗顶待机", weight: isLively ? 0.18 : 0.30, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "sit.ledge", label: "窗沿托腮坐", weight: isLively ? 0.28 : 0.27, holdSeconds: 18),
        WeightedBehaviorOption(intentId: "peek.edge", label: "窗边偷瞄", weight: isLively ? 0.10 : 0.12, holdSeconds: 10),
        WeightedBehaviorOption(intentId: "emotion.happy", label: "开心微笑", weight: isLively ? 0.10 : 0.08, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "sleep.prone", label: "坐地打盹", weight: isLively ? 0.06 : 0.08, holdSeconds: resolveUndisturbedSleepSeconds(isManualTrigger: false)),
        WeightedBehaviorOption(intentId: "emotion.grievance", label: "委屈抱肚", weight: 0.008, holdSeconds: 22),
      ]
      if rules.allowAutonomousPatrol {
        raw.append(WeightedBehaviorOption(intentId: "walk.normal", label: "沿边自然闲逛", weight: isLively ? 0.10 : 0.07, holdSeconds: 9))
        raw.append(WeightedBehaviorOption(intentId: "walk.strut", label: "沿边拽步巡街", weight: isLively ? 0.05 : 0.03, holdSeconds: 10))
        raw.append(WeightedBehaviorOption(intentId: "action.rain_walk", label: "雨中漫步", weight: isLively ? 0.03 : 0.02, holdSeconds: 0))
      }
      if rules.allowAutonomousDance {
        raw.append(WeightedBehaviorOption(intentId: "dance.hip", label: "左右顶胯舞", weight: isLively ? 0.03 : 0.015, holdSeconds: 10))
        raw.append(WeightedBehaviorOption(intentId: "emotion.laugh", label: "卸防大笑", weight: isLively ? 0.03 : 0.015, holdSeconds: 0))
      }
    } else {
      // Pure 11-state 60fps Living Pool on desktop: all 60fps Flow/Wan-Animate remastered states!
      raw = [
        WeightedBehaviorOption(intentId: "idle.front", label: "继续待机", weight: isLively ? 0.19 : 0.31, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "peek.edge", label: "窗边偷瞄", weight: isLively ? 0.10 : 0.13, holdSeconds: 10),
        WeightedBehaviorOption(intentId: "emotion.happy", label: "开心微笑", weight: isLively ? 0.12 : 0.11, holdSeconds: 0),
        WeightedBehaviorOption(intentId: "sleep.prone", label: "坐地打盹", weight: isLively ? 0.08 : 0.11, holdSeconds: resolveUndisturbedSleepSeconds(isManualTrigger: false)),
        WeightedBehaviorOption(intentId: "emotion.grievance", label: "委屈抱肚", weight: 0.01, holdSeconds: 22),
      ]
      if rules.allowAutonomousPatrol {
        raw.append(WeightedBehaviorOption(intentId: "walk.normal", label: "桌面自由闲逛", weight: isLively ? 0.15 : 0.13, holdSeconds: 15))
        raw.append(WeightedBehaviorOption(intentId: "walk.strut", label: "臭屁拽步巡街", weight: isLively ? 0.10 : 0.07, holdSeconds: 12))
        raw.append(WeightedBehaviorOption(intentId: "action.rain_walk", label: "雨中漫步", weight: isLively ? 0.07 : 0.05, holdSeconds: 0))
      }
      if rules.allowAutonomousDance {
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

  public var effectiveWeightsSummary: String {
    if initiativeLevel == .silent {
      return "打盹模式下不触发任何自主行为（原地守候 100%）"
    }
    if let top = liveDecisionPreview?.chosenAction {
      return "当前大脑「\(registry.activeCognitionAdapter.displayName)」首选：\(top.label)（\(Int(round(top.totalScore)))分）"
    }
    return "效用大脑就绪"
  }

  // MARK: - Hot-Swappable Adapter & Rule Controls (Zero Restart!)

  public func swapSpatialMode(_ mode: SpatialAnchorMode) {
    guard mode != registry.activeSpatialMode else { return }
    let nowMs = CoreClock.nowMs()
    if mode == .windowTopEdge, let curFrame = floatingStage.primaryActorScreenFrame, !wasPerchedOnWindow {
      lastDesktopRestingOrigin = curFrame.origin
    }
    registry.swapSpatialAdapter(to: mode, nowMs: nowMs)
    rules.spatialAnchorMode = mode
    settingsStore.update { s in rules.write(into: &s) }
    lastLoggedFallbackReason = nil
    syncTracesFromHub()

    if mode == .freeDesktop {
      clearSidePeekHost(restorePosition: true)
      activeWindowHost = nil
      floatingStage.patrolBoundsOverride = nil
      floatingStage.setPrimaryPerchedOnWindowEdge(false)
      if wasPerchedOnWindow {
        wasPerchedOnWindow = false
        lastPerchedWindowNumber = nil
        returnPetToDesktopRestingSpot(animated: true)
      }
      stopSpatialTrackingTimer()
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    } else {
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: true, animatePerch: true, isExplicitSpatialCommand: true)
      refreshSpatialTrackingTimerCadence()
    }
  }

  public func swapCognitionAdapter(to adapterId: String) {
    guard adapterId != registry.activeCognitionAdapterId else { return }
    let nowMs = CoreClock.nowMs()
    registry.swapCognitionAdapter(to: adapterId, nowMs: nowMs)
    rules.cognitionAdapterId = adapterId
    settingsStore.update { s in rules.write(into: &s) }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  // MARK: - Model-Agnostic System 2 Slow Brain Controls (Zero Restart!)

  public var isSlowBrainConfigured: Bool {
    slowBrainSlot.isConfigured
  }

  public var activeBrainProfile: BrainModelProfile {
    brainConfig.resolvedActiveProfile
  }

  public func hasBrainAPIKey(forProfileId profileId: String? = nil) -> Bool {
    let pid = profileId ?? brainConfig.activeProfileId
    return brainSecretStore.hasKey(forProfileId: pid)
  }

  public func updateBrainConfig(_ mutate: (inout BrainAdapterConfig) -> Void) {
    let prevProfile = brainConfig.resolvedActiveProfile
    var next = brainConfig
    mutate(&next)
    guard next != brainConfig else { return }
    brainConfig = next
    settingsStore.encodeModuleSettings(next, moduleId: BrainAdapterConfig.moduleKey)
    slowBrainSlot.updateConfig(next)
    lastBrainStatusText = slowBrainSlot.configurationHint
    lastBrainTestResult = nil

    let newProfile = next.resolvedActiveProfile
    let nowMs = CoreClock.nowMs()
    if prevProfile.id != newProfile.id || prevProfile.modelId != newProfile.modelId || prevProfile.baseURL != newProfile.baseURL {
      recordCausalTrace(
        category: .adapter,
        source: "慢脑适配器",
        headline: "切换慢脑模型：\(newProfile.shortLabel) · \(newProfile.modelId.isEmpty ? "未填" : newProfile.modelId)",
        humanSummary: "零重启热切换模型配置；灵魂提示词、记忆与动作白名单零改动",
        steps: [
          CausalTraceStep(stage: "模型预设", headline: newProfile.displayName, detail: "隐私脱敏：\(next.privacyRedacted ? "开启" : "关闭") · 反思间隔：\(next.autonomyIntervalSeconds > 0 ? "\(next.autonomyIntervalSeconds)s" : "仅主动对话")"),
        ],
        nowMs: nowMs
      )
    }
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  public func selectBrainProfile(_ profileId: String) {
    let preset = BrainModelProfile.preset(id: profileId)
    updateBrainConfig { cfg in
      cfg.activeProfileId = preset.id
      if preset.isExternalCloud {
        cfg.privacyRedacted = true
      }
    }
  }

  @discardableResult
  public func saveBrainAPIKey(_ rawKey: String, forProfileId profileId: String? = nil) -> Bool {
    let pid = profileId ?? brainConfig.activeProfileId
    let ok = brainSecretStore.saveKey(rawKey, forProfileId: pid)
    slowBrainSlot.updateConfig(brainConfig)
    lastBrainStatusText = ok ? slowBrainSlot.configurationHint : "钥匙串写入失败，请重试"
    lastBrainTestResult = nil
    let nowMs = CoreClock.nowMs()
    recordCausalTrace(
      category: .adapter,
      source: "钥匙串安全存储",
      headline: ok ? "已安全更新 API 密钥（\(BrainModelProfile.preset(id: pid).shortLabel)）" : "API 密钥写入钥匙串失败",
      humanSummary: "密钥仅存入 macOS Keychain，绝不落盘至配置文件或日志",
      steps: [CausalTraceStep(stage: "凭据管理", headline: "profile.\(pid)", detail: ok ? "钥匙串已保存" : "保存失败")],
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return ok
  }

  @discardableResult
  public func clearBrainAPIKey(forProfileId profileId: String? = nil) -> Bool {
    let pid = profileId ?? brainConfig.activeProfileId
    let ok = brainSecretStore.deleteKey(forProfileId: pid)
    slowBrainSlot.updateConfig(brainConfig)
    lastBrainStatusText = slowBrainSlot.configurationHint
    lastBrainTestResult = nil
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
    return ok
  }

  @discardableResult
  public func testBrainConnection() async -> BrainConnectionTestResult {
    isBrainThinking = true
    let result = await slowBrainSlot.testConnection()
    isBrainThinking = false
    lastBrainTestResult = result
    lastBrainStatusText = result.message
    let nowMs = CoreClock.nowMs()
    recordCausalTrace(
      category: .adapter,
      source: "慢脑连通测试",
      headline: result.success ? "连接成功 · \(result.modelUsed)（\(result.latencyMs)ms）" : "连接检测未通过",
      humanSummary: result.message,
      steps: [
        CausalTraceStep(stage: "协议检测", headline: activeBrainProfile.displayName, detail: result.message),
      ],
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return result
  }

  public func clearBrainChatHistory() {
    slowBrainSlot.clearChatHistory()
    brainChatTurns = []
  }

  /// Direct 2A quiet chat with INFP Naiwa — opens with an instant tactile perk + rolling
  /// INFP inner-thought cloud (`• ○ ☁`), runs model-agnostic slow brain (or authentic offline
  /// INFP fallback), then lands into a curved speech bubble + Zero-Gate-verified 60fps action.
  @discardableResult
  public func sendChatMessageToNaiwa(_ text: String) async -> BrainChatOutcome? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isBrainThinking else { return nil }
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }

    if let reply = handleNaturalReminder?(trimmed) {
      slowBrainSlot.recordLocalChatExchange(userMessage: trimmed, reply: reply)
      brainChatTurns = slowBrainSlot.chatHistory
      if !isLiftedNow && !isFallingFromPickup {
        floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
      }
      NativeAudioPlayer.shared.playFoley(.qbeSelect)
      floatingStage.showPrimaryBubble(reply, duration: 4.5)
      return BrainChatOutcome(
        suggestion: SlowBrainSuggestion(preferredActionId: nil, bubbleText: reply, rationale: "本地提醒"),
        usedRemoteModel: false
      )
    }

    let nowMs = CoreClock.nowMs()
    let ctx = buildCognitionContext(nowMs: nowMs)

    // 1. Instant 0ms tactile feedback: optimistic user turn + attentive pondering posture + Beat-0 thinking cloud!
    thinkingBeatSequenceCursor &+= 1
    let beats = NaiwaThinkingTheater.makeBeatSequence(for: trimmed, seed: thinkingBeatSequenceCursor)
    let firstBeat = beats.first ?? NaiwaThinkingBeat(text: "小脑瓜正在偷偷组织语言…", mood: .thinking)

    isBrainThinking = true
    chatThinkingStartedAt = Date()
    pendingUserChatMessage = trimmed
    activeThinkingThought = firstBeat.text

    // If strolling around when the user talks to her, halt cleanly so she turns to listen & ponder instead of walking off!
    if currentPrimaryIntent == "walk.normal" || currentPrimaryIntent == "walk.strut" || currentPrimaryIntent == "run.sprint" {
      _ = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .directChat, reason: "停步倾听"))
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = nil
    }
    floatingStage.setPrimaryThinkingActive(true)

    if !isLiftedNow && !isFallingFromPickup {
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.26)
    }
    NativeAudioPlayer.shared.playFoley(.qbeBead, volumeMultiplier: 0.68)
    floatingStage.showPrimaryThought(firstBeat.text, mood: firstBeat.mood, duration: 16.0)

    // 2. Calm rolling multi-beat brain theater while waiting on slower remote LLMs (in-place morph, zero blink!)
    let stepSeconds = max(0.25, thinkingBeatStepSeconds)
    let rollingTask = Task { @MainActor [weak self] in
      guard beats.count > 1 else { return }
      for beat in beats.dropFirst() {
        try? await Task.sleep(for: .milliseconds(Int(stepSeconds * 1000)))
        guard !Task.isCancelled, let self, self.isBrainThinking else { return }
        self.activeThinkingThought = beat.text
        self.floatingStage.morphPrimaryThought(beat.text, mood: beat.mood, duration: 12.0)
        if !self.isLiftedNow && !self.isFallingFromPickup {
          self.floatingStage.triggerPrimaryJellyImpulse(strength: 0.16)
        }
        NativeAudioPlayer.shared.playFoley(.qbeBead, volumeMultiplier: 0.34)
      }
    }

    let startedAt = CACurrentMediaTime()
    let outcome = await slowBrainSlot.converse(userMessage: trimmed, context: ctx)

    // Give offline / ultra-fast models a crisp natural reaction beat so the thinking cloud + pondering posture
    // actually breathe before replying rather than teleporting mechanically at 0ms.
    let minBeat = max(0.0, minimumChatThinkingSeconds)
    if minBeat > 0.01 {
      let elapsed = CACurrentMediaTime() - startedAt
      let remaining = minBeat - elapsed
      if remaining > 0.04 {
        try? await Task.sleep(for: .milliseconds(Int(remaining * 1000)))
      }
    }

    rollingTask.cancel()
    floatingStage.setPrimaryThinkingActive(false)
    isBrainThinking = false
    chatThinkingStartedAt = nil
    pendingUserChatMessage = nil
    activeThinkingThought = nil
    brainChatTurns = slowBrainSlot.chatHistory
    lastBrainStatusText = slowBrainSlot.configurationHint

    // 3. Reply landing feel: crisp confirmation bead + expressive micro-bounce + curved speech bubble!
    NativeAudioPlayer.shared.playFoley(.qbeSelect, volumeMultiplier: 0.60)
    if !isLiftedNow && !isFallingFromPickup {
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
    }

    applySlowBrainSuggestion(
      outcome.suggestion,
      source: outcome.usedRemoteModel ? "INFP慢脑对话" : "离线快脑对话",
      isDirectChat: true,
      userPromptPreview: trimmed,
      nowMs: CoreClock.nowMs()
    )
    if (outcome.suggestion.bubbleText ?? "").isEmpty && (outcome.suggestion.innerMonologue ?? "").isEmpty {
      floatingStage.dismissPrimaryBubble()
    }
    return outcome
  }

  /// Manually triggers one autonomous slow-brain reflection (for console testing).
  public func triggerSlowBrainReflectionNow() async {
    await runAutonomousSlowBrainReflection(trigger: "手动慢脑反思", ignoreThrottle: true)
  }

  @discardableResult
  public func runAutonomousSlowBrainReflection(trigger: String, ignoreThrottle: Bool) async -> SlowBrainSuggestion? {
    guard (isAIChatModuleActive || ignoreThrottle), activeBlockReason == nil, !isBrainThinking else { return nil }
    let nowMs = CoreClock.nowMs()
    let ctx = buildCognitionContext(nowMs: nowMs)
    isBrainThinking = true
    let suggestion = await slowBrainSlot.propose(context: ctx, ignoreThrottle: ignoreThrottle)
    isBrainThinking = false
    lastBrainStatusText = slowBrainSlot.configurationHint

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

  private func applySlowBrainSuggestion(
    _ suggestion: SlowBrainSuggestion,
    source: String,
    isDirectChat: Bool,
    userPromptPreview: String?,
    nowMs: Int64
  ) {
    if !isDirectChat {
      if activeBlockReason != nil
        || isLiftedNow
        || isFallingFromPickup
        || isSidePeekInTransit
        || stateMachine.phase != .resting
        || activeBehaviorRemainingSeconds > 0
        || Self.isOneShotIntent(currentPrimaryIntent) {
        return
      }
    }

    // 1. Update continuous affect & persistent affection
    affectState = registry.affectAdapter.apply(
      event: .slowBrainImpulse(
        moodDelta: suggestion.moodDelta,
        affectionDelta: suggestion.affectionDelta,
        innerMonologue: suggestion.innerMonologue
      ),
      world: worldState,
      nowMs: nowMs
    )
    registry.memoryAdapter.syncPersistentAffection(affectState.affection)

    // 2. Write optional long-lived working memory note so future ticks remember
    if let note = suggestion.memoryNote, !note.isEmpty {
      registry.memoryAdapter.recordWorking(
        kind: "brain_memory",
        title: "奶蛙记住的事",
        detail: note,
        ttlSeconds: 180,
        intensity: 1.1,
        nowMs: nowMs
      )
    }

    // 3. Enforce Zero-Gate-verified 60fps action whitelist (11-state autonomous, 20-action direct chat!)
    var actionId = isDirectChat
      ? NaiwaBrainActionWhitelist.sanitizeForDirectChat(suggestion.preferredActionId)
      : NaiwaBrainActionWhitelist.sanitize(suggestion.preferredActionId)
    if BasicDanceCatalog.performanceIDs.contains(actionId),
       !BasicDanceCatalog.isPlayable(actionId, in: kernel.packRegistry, formId: kernel.stateStore.profile.activeFormId) {
      actionId = "dance.hip"
    }
    if !isDirectChat && actionId == "emotion.grievance" {
      let inGrievanceCooldown = memorySnapshot.hasActiveKind("recent_grievance")
        || stateMachine.stimulusField.snapshot(at: nowMs).agitationCooldownRemainingMs > 0
      if affectState.mood >= 35 || inGrievanceCooldown {
        // Keep autonomous slow-brain reflections calm and avoid unsolicited frequent grievance episodes!
        actionId = "idle.front"
      }
    }
    let writeSource: PetStateWriteSource = isDirectChat ? .directChat : .autonomousSlowBrain
    let hasCustomExpression = !(suggestion.bubbleText ?? "").isEmpty || !(suggestion.innerMonologue ?? "").isEmpty
    if actionId != currentPrimaryIntent || actionId != "idle.front" {
      let accepted: Bool
      var chain: [String] = []
      if actionId == "emotion.grievance" {
        pendingFollowUpStages.removeAll()
        stopSprintModeIfActive()
        accepted = enterGrievanceScene(
          source: source,
          writeSource: writeSource,
          entryBubble: suggestion.bubbleText ?? "唔…有点委屈，肚皮抱紧自己…",
          holdSeconds: Int.random(in: 18...25),
          suppressEntryBubble: hasCustomExpression,
          nowMs: nowMs
        )
      } else if actionId == "sleep.prone" {
        pendingFollowUpStages.removeAll()
        stopSprintModeIfActive()
        let hold = resolveUndisturbedSleepSeconds(isManualTrigger: isDirectChat)
        accepted = enterSleepProneScene(
          source: source,
          writeSource: writeSource,
          isManualTrigger: isDirectChat,
          explicitHoldSeconds: hold,
          suppressEntryThoughts: hasCustomExpression,
          nowMs: nowMs
        )
      } else if actionId == "peek.edge" {
        pendingFollowUpStages.removeAll()
        stopSprintModeIfActive()
        accepted = triggerWindowSidePeek(
          source: source,
          writeSource: writeSource,
          explicitHoldSeconds: 10,
          suppressEntryThoughts: hasCustomExpression
        )
      } else if actionId == "crash.dizzy" {
        pendingFollowUpStages.removeAll()
        stopSprintModeIfActive()
        let result = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "crash.dizzy", source: writeSource, reason: source)
        )
        accepted = result.accepted
        chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        if accepted {
          syncActiveWindowHostPostureIfNeeded(forIntent: "crash.dizzy", animated: true)
          activeBehaviorRemainingSeconds = 8
          activeBehaviorTitle = Self.intentTitle("crash.dizzy")
        }
      } else {
        let result = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: actionId, source: writeSource, reason: source)
        )
        accepted = result.accepted
        chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        if accepted {
          pendingFollowUpStages.removeAll()
          stopSprintModeIfActive()
          if actionId == "walk.normal" || actionId == "walk.strut" || actionId == "action.rain_walk" {
            floatingStage.resetPatrolLegDistance()
            walkThoughtSeconds = 0
          }
          if actionId == BasicDanceCatalog.water {
            armedWaterHoldingCueGeneration = result.generation
          }
          syncActiveWindowHostPostureIfNeeded(forIntent: actionId, animated: true)
          if Self.isOneShotIntent(actionId) {
            activeBehaviorRemainingSeconds = 0
            activeBehaviorTitle = Self.intentTitle(actionId)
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
            activeBehaviorTitle = Self.intentTitle(actionId)
          }
        }
      }
      if !accepted && !isDirectChat {
        refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
        return
      }
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)

      // 4. Dual-track expression: spoken reply -> curved Speech Bubble; silent inner monologue -> billowing Thought Cloud!
      if let bubble = suggestion.bubbleText, !bubble.isEmpty {
        let duration = max(2.8, min(6.4, Double(bubble.count) * 0.14 + 1.8))
        floatingStage.showPrimaryBubble(bubble, style: .speech, duration: duration)
      } else if let mono = suggestion.innerMonologue, !mono.isEmpty {
        let mood = resolveThoughtMood(for: actionId)
        let duration = max(3.6, min(6.0, Double(mono.count) * 0.16 + 2.2))
        floatingStage.showPrimaryThought(mono, mood: mood, duration: duration)
      }

      let modelTag = suggestion.modelId ?? activeBrainProfile.modelId
      let latencyTag = suggestion.latencyMs.map { "\($0)ms" } ?? "离线"
      lastInteractionSummary = isDirectChat
        ? "轻对话 → \(Self.intentTitle(actionId))"
        : "慢脑反思 → \(Self.intentTitle(actionId))"

      var steps: [CausalTraceStep] = []
      if let prompt = userPromptPreview {
        steps.append(CausalTraceStep(stage: "1. 用户搭话", headline: String(prompt.prefix(32)), detail: "隐私脱敏：\(brainConfig.privacyRedacted ? "已开启" : "关闭")"))
      } else {
        steps.append(CausalTraceStep(stage: "1. 场景上下文", headline: brainConfig.privacyRedacted ? worldState.appSceneLabel : worldState.humanSummary, detail: "隐私脱敏：\(brainConfig.privacyRedacted ? "已隐藏窗口名" : "完整上下文")"))
      }
      steps.append(CausalTraceStep(stage: "2. 慢脑推理", headline: "\(modelTag)（\(latencyTag)）", detail: suggestion.innerMonologue ?? suggestion.rationale))
      if let note = suggestion.memoryNote, !note.isEmpty {
        steps.append(CausalTraceStep(stage: "3. 记忆写入", headline: note, detail: "工作记忆 TTL 180s"))
      }
      steps.append(CausalTraceStep(
        stage: "4. 白名单演绎",
        headline: Self.intentTitle(actionId),
        detail: (suggestion.bubbleText.map { "气泡：「\($0)」" } ?? "80% 安静演戏（无气泡）") + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
      ))

      recordCausalTrace(
        category: isDirectChat ? .interaction : .decision,
        source: source,
        headline: isDirectChat
          ? "回复并演绎「\(Self.intentTitle(actionId))」"
          : "慢脑选定「\(Self.intentTitle(actionId))」",
        humanSummary: suggestion.innerMonologue ?? suggestion.rationale,
        steps: steps,
        nowMs: nowMs
      )
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    if let bubble = suggestion.bubbleText, !bubble.isEmpty {
      let duration = max(2.8, min(6.4, Double(bubble.count) * 0.14 + 1.8))
      floatingStage.showPrimaryBubble(bubble, style: .speech, duration: duration)
    } else if let mono = suggestion.innerMonologue, !mono.isEmpty {
      let mood = resolveThoughtMood(for: actionId)
      let duration = max(3.6, min(6.0, Double(mono.count) * 0.16 + 2.2))
      floatingStage.showPrimaryThought(mono, mood: mood, duration: duration)
    }
    let modelTag = suggestion.modelId ?? activeBrainProfile.modelId
    let latencyTag = suggestion.latencyMs.map { "\($0)ms" } ?? "离线"
    lastInteractionSummary = isDirectChat
      ? "轻对话 → \(Self.intentTitle(actionId))"
      : "慢脑反思 → \(Self.intentTitle(actionId))"
    var steps: [CausalTraceStep] = []
    if let prompt = userPromptPreview {
      steps.append(CausalTraceStep(stage: "1. 用户搭话", headline: String(prompt.prefix(32)), detail: "隐私脱敏：\(brainConfig.privacyRedacted ? "已开启" : "关闭")"))
    } else {
      steps.append(CausalTraceStep(stage: "1. 场景上下文", headline: brainConfig.privacyRedacted ? worldState.appSceneLabel : worldState.humanSummary, detail: "隐私脱敏：\(brainConfig.privacyRedacted ? "已隐藏窗口名" : "完整上下文")"))
    }
    steps.append(CausalTraceStep(stage: "2. 慢脑推理", headline: "\(modelTag)（\(latencyTag)）", detail: suggestion.innerMonologue ?? suggestion.rationale))
    if let note = suggestion.memoryNote, !note.isEmpty {
      steps.append(CausalTraceStep(stage: "3. 记忆写入", headline: note, detail: "工作记忆 TTL 180s"))
    }
    steps.append(CausalTraceStep(
      stage: "4. 白名单演绎",
      headline: Self.intentTitle(actionId),
      detail: suggestion.bubbleText.map { "气泡：「\($0)」" } ?? "80% 安静演戏（无气泡）"
    ))
    recordCausalTrace(
      category: isDirectChat ? .interaction : .decision,
      source: source,
      headline: isDirectChat
        ? "回复并演绎「\(Self.intentTitle(actionId))」"
        : "慢脑选定「\(Self.intentTitle(actionId))」",
      humanSummary: suggestion.innerMonologue ?? suggestion.rationale,
      steps: steps,
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  public func swapLocomotionStyle(_ style: LocomotionStyle) {
    guard style != registry.activeLocomotionStyle else { return }
    let nowMs = CoreClock.nowMs()
    floatingStage.cancelActiveJump()
    registry.swapLocomotionStyle(to: style, nowMs: nowMs)
    rules.locomotionStyle = style
    settingsStore.update { s in rules.write(into: &s) }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  public func updateJumpArcTier(_ tier: JumpArcTier) {
    guard tier != rules.jumpArcTier else { return }
    rules.jumpArcTier = tier
    settingsStore.update { s in rules.write(into: &s) }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  public func updateLandingDustEnabled(_ enabled: Bool) {
    guard enabled != rules.landingDustEnabled else { return }
    rules.landingDustEnabled = enabled
    settingsStore.update { s in rules.write(into: &s) }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  public func setFeedingEnabled(_ enabled: Bool) {
    let nowMs = CoreClock.nowMs()
    registry.setFeedingEnabled(enabled, nowMs: nowMs)
    rules.feedingEnabled = enabled
    settingsStore.update { s in rules.write(into: &s) }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  public func setHungerPace(_ pace: HungerPace) {
    let nowMs = CoreClock.nowMs()
    registry.setHungerPace(pace, nowMs: nowMs)
    rules.hungerPace = pace
    settingsStore.update { s in rules.write(into: &s) }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  public func activeCravingSnapshot() -> (snack: SnackKind, line: String)? {
    registry.feedingAdapter.activeCravingSnapshot(nowMs: CoreClock.nowMs())
  }

  /// Non-repeating shuffle-bag selector across playable 60fps music performances.
  public func nextRotatedMusicDance(from subset: [String]? = nil) -> String? {
    let formId = kernel.stateStore.profile.activeFormId
    let playable = BasicDanceCatalog.orderedDances.map(\.0).filter {
      BasicDanceCatalog.isPlayable($0, in: kernel.packRegistry, formId: formId)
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
      if danceRotationDeck.count > 1, danceRotationDeck.first == currentPrimaryIntent {
        danceRotationDeck.append(danceRotationDeck.removeFirst())
      }
    }
    return danceRotationDeck.isEmpty ? playable.first : danceRotationDeck.removeFirst()
  }

  /// User-facing "随机整一段": rotates all playable 60fps music performances (falling back to `dance.hip`).
  public func triggerRandomPerformance(source: String = "随手整活") {
    let target = nextRotatedMusicDance() ?? "dance.hip"
    triggerManualState(target, source: source, suppressThought: false)
  }

  /// Gracefully stops an active performance (music dance / offer_water) back to `idle.front`.
  public func stopActivePerformance(source: String = "收势歇会儿", bubble: String? = "行吧先收势，等你忙完再跳～") {
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: .explicitMenu,
        priority: .p1ExplicitUser,
        reason: source,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.pendingFollowUpStages.removeAll()
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return }
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = nil
    stopSprintModeIfActive()
    syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
    if let bubble, !bubble.isEmpty {
      floatingStage.showPrimaryBubble(bubble, duration: 2.2)
    }
    refreshAllPlaneSnapshots(nowMs: stateMachine.nowMs(), applySpatialMovement: false)
  }

  /// Whether Naiwa is currently performing a long music dance (used by Quick Card `"先停舞"` escape hatch).
  public var isPlayingMusicDance: Bool {
    BasicDanceCatalog.titles[currentPrimaryIntent] != nil
  }

  /// Slice 2+: Feeds a snack to Adult Naiwa with 3D prop parabolic toss, flavor chemistry, craving fulfillment & pre-wired eat-clip slots!
  @discardableResult
  public func feedSnack(_ snack: SnackKind, source: String = "观测台", launchScreenPoint: NSPoint? = nil) -> FeedingOutcome {
    let nowMs = CoreClock.nowMs()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    let beforeAffect = affectState
    let outcome = registry.feedingAdapter.feed(snack, currentAffect: beforeAffect, nowMs: nowMs)
    affectState = registry.affectAdapter.apply(event: .fedSnack(outcome: outcome), world: worldState, nowMs: nowMs)
    registry.memoryAdapter.syncPersistentAffection(affectState.affection)

    if outcome.accepted {
      registry.memoryAdapter.recordEpisodicEvent("feed", nowMs: nowMs)
      let memTitle = outcome.fulfilledCraving
        ? "命中嘴馋心愿：\(snack.displayName)"
        : (outcome.isPickyRepeat
          ? "连吃 \(outcome.consecutiveSameCount) 次\(snack.displayName)（有点腻）"
          : "刚吃了\(snack.displayName)")
      let memDetail = outcome.triggersSpicyDance
        ? "吃了神秘辣椒，辣得停不下来！"
        : (outcome.isPickyRepeat ? "同款连吃超过 2 次，下次换个口味吧" : "味觉记忆保持 45 秒")
      registry.memoryAdapter.recordWorking(
        kind: "recent_snack",
        title: memTitle,
        detail: memDetail,
        ttlSeconds: 45,
        intensity: outcome.triggersSpicyDance || outcome.fulfilledCraving ? 1.5 : 1.0,
        nowMs: nowMs
      )
    } else if outcome.isTooFull {
      registry.memoryAdapter.recordWorking(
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
    if !floatingStage.skipsSnackFlightAnimationForTesting && outcome.accepted && !isFocusProtectedNow {
      let catchCues = ["哇，有零嘴！", "接住！", "飞过来啦！", "张嘴接招！"]
      let cue = catchCues[thoughtCycleIndex % catchCues.count]
      thoughtCycleIndex += 1
      floatingStage.showPrimaryBubble(cue, style: .spark, duration: 0.85)
    }

    let formIdForToss = self.kernel.stateStore.profile.activeFormId
    let eatSlotAvailable = self.kernel.packRegistry.preferredIntent(
      snack.preferredEatClipIntent,
      fallback: "__missing_eat_slot__",
      formId: formIdForToss
    ) == snack.preferredEatClipIntent
    let curIntentForToss = self.currentPrimaryIntent
    let willPlayBespokeEatClip = outcome.accepted
      && !outcome.isPickyRepeat
      && outcome.reactionKind != .dryBiscuitWater
      && curIntentForToss != "emotion.grievance"
      && !(curIntentForToss == "sleep.prone" && snack != .warmMilk)
      && eatSlotAvailable

    floatingStage.tossSnackToPrimaryActor(
      snack,
      from: launchScreenPoint,
      outcome: outcome,
      willPlayBespokeEatClip: willPlayBespokeEatClip
    ) { [weak self] in
      guard let self else { return }
      let feedNowMs = self.stateMachine.nowMs()
      let prevIntent = self.currentPrimaryIntent
      let formId = self.kernel.stateStore.profile.activeFormId

      let resolveOrFallbackEatSlot: @MainActor (String) -> String = { fallback in
        self.kernel.packRegistry.preferredIntent(snack.preferredEatClipIntent, fallback: fallback, formId: formId)
      }

      let scheduleSnackAftertasteThought: @MainActor (String?, TimeInterval) -> Void = { expectedIntent, delay in
        guard !self.isFocusProtectedNow, outcome.reactionKind != .dryBiscuitWater else { return }
        let gen = self.qbeSceneGeneration
        let aftertaste = self.feedingAftertasteThought(for: snack, reactionKind: outcome.reactionKind)
        self.scheduleBeatCue(delaySeconds: delay, expectedIntent: expectedIntent, generation: gen) { [weak self] in
          guard let self,
                !self.isLiftedNow,
                !self.isFocusProtectedNow,
                self.stateMachine.activeQBESceneKey == nil,
                self.activeReminderDance == nil else { return }
          self.floatingStage.showPrimaryThought(aftertaste.line, mood: aftertaste.mood, duration: 3.8)
        }
      }

      let commitFeedPerformance: @MainActor (String, String, Int, String?, [(intentId: String, title: String, holdSeconds: Int, source: String)]) -> Void = { targetIntent, reason, holdSeconds, bubble, followUps in
        self.cancelAllSceneChoreography(dismissQBE: true)
        self.stopSprintModeIfActive()
        self.pendingFollowUpStages = followUps
        if let bubble, !bubble.isEmpty {
          let isSparkReaction: Bool
          switch outcome.reactionKind {
          case .spicyRainWalk, .spicyDoubleDance, .iceFireComboLaugh, .poppingDanceBox, .cravingFulfilled, .energyOverloadDance:
            isSparkReaction = true
          default:
            isSparkReaction = false
          }
          self.floatingStage.showPrimaryBubble(bubble, style: isSparkReaction ? .spark : .speech, duration: 3.8)
        }
        if targetIntent == "walk.normal" || targetIntent == "walk.strut" || targetIntent == "action.rain_walk" {
          self.floatingStage.resetPatrolLegDistance()
        }
        let res = self.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: targetIntent, source: .feeding, reason: reason))
        if res.accepted {
          if targetIntent == BasicDanceCatalog.water {
            self.armedWaterHoldingCueGeneration = res.generation
          }
          self.syncActiveWindowHostPostureIfNeeded(forIntent: targetIntent, animated: true)
          self.activeBehaviorTitle = Self.intentTitle(targetIntent)
          self.activeBehaviorRemainingSeconds = Self.isOneShotIntent(targetIntent) ? 0 : holdSeconds
          // Fire peak clay particles aligned to the brisk retimed bite/sip/pop/spicy beat inside bespoke 60fps eat.* clips!
          if targetIntent.hasPrefix("eat.") && !self.floatingStage.skipsSnackFlightAnimationForTesting {
            let gen = self.qbeSceneGeneration
            let peakDelay: TimeInterval = (targetIntent == "eat.spicy_burst") ? 2.35 : 1.85
            let particleStyle: LayeredPetView.ClayFeedingParticleStyle = (targetIntent == "eat.spicy_burst") ? .spicySteam : .happyHearts
            self.scheduleBeatCue(delaySeconds: peakDelay, expectedIntent: targetIntent, generation: gen) { [weak self] in
              guard let self, !self.isLiftedNow else { return }
              self.floatingStage.triggerPrimaryFeedingParticles(style: particleStyle)
            }
          }
          if BasicDanceCatalog.titles[targetIntent] != nil {
            scheduleSnackAftertasteThought(targetIntent, 5.4)
          } else if targetIntent != BasicDanceCatalog.water && !targetIntent.hasPrefix("eat.") {
            // Bespoke eat.* clips emit their warm wrap-up thought naturally on clip completion via PetSceneScript.naturalExitPolicy!
            scheduleSnackAftertasteThought(nil, 4.4)
          }
        }
        self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
      }

      // 1. Overfull digestion: cozy belly digest instead of sulky grievance!
      if outcome.isTooFull || outcome.reactionKind == .overfullDigest {
        self.stopSprintModeIfActive()
        self.pendingFollowUpStages.removeAll()
        self.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
        self.floatingStage.showPrimaryBubble(outcome.reactionBubble, style: .speech, duration: 3.4)
        if self.activeWindowHost != nil && prevIntent == "idle.front" {
          let res = self.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .feeding, reason: "吃撑窗沿消食"))
          if res.accepted {
            self.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
            self.activeBehaviorTitle = "吃撑消食"
            self.activeBehaviorRemainingSeconds = 16
          }
        } else {
          self.floatingStage.setPrimaryLivingEmotion("happy")
        }
        self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
        return
      }

      // 2. Picky repeat complaint (respects grievance cooldown; showcases tsundere poses when grievance cools down!)
      if outcome.isPickyRepeat && !outcome.triggersSpicyDance {
        self.stopSprintModeIfActive()
        self.pendingFollowUpStages.removeAll()
        self.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
        let grievanceCoolingDown = self.memorySnapshot.hasActiveKind("recent_grievance")
          || self.stateMachine.stimulusField.snapshot(at: feedNowMs).agitationCooldownRemainingMs > 0
        if prevIntent != "sit.ledge" && !grievanceCoolingDown {
          self.enterGrievanceScene(
            source: "挑食委屈",
            writeSource: .feeding,
            entryBubble: outcome.reactionBubble,
            holdSeconds: 20,
            nowMs: feedNowMs
          )
        } else if let tsunderePose = self.pickPlayablePose(from: [NaiwaExpansionPoseCatalog.armsCrossed, NaiwaExpansionPoseCatalog.fingerWag]) {
          _ = self.armExpansionPoseChoreographyIfNeeded(for: tsunderePose, customEntryLine: outcome.reactionBubble)
          let res = self.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: tsunderePose, source: .feeding, reason: "挑食傲娇拒吃"))
          if res.accepted {
            self.activeBehaviorTitle = Self.intentTitle(tsunderePose)
            self.activeBehaviorRemainingSeconds = 0
          }
          self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
        } else {
          self.floatingStage.showPrimaryBubble(outcome.reactionBubble, style: .speech, duration: 3.2)
          self.floatingStage.setPrimaryLivingEmotion("grumpy")
          self.activeBehaviorTitle = nil
          self.activeBehaviorRemainingSeconds = 0
          self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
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
      self.stateMachine.stimulusField.applyCareRelief(agitationRelief: 30, warmthGain: 22, nowMs: feedNowMs)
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
          let chosen = spicyPool[self.thoughtCycleIndex % spicyPool.count]
          self.thoughtCycleIndex += 1
          if chosen == "action.rain_walk" || NaiwaExpansionPoseCatalog.isPlayable(chosen, in: self.kernel.packRegistry, formId: formId) {
            followUps = [(intentId: chosen, title: Self.intentTitle(chosen), holdSeconds: 0, source: "辣劲散热功夫")]
          }
        }
        commitFeedPerformance(target, "神秘辣椒散热跑", 0, outcome.reactionBubble, followUps)

      case .spicyDoubleDance:
        let dance = self.nextRotatedMusicDance(from: ["dance.social_shuffle", "dance.shadow_flow"]) ?? "action.rain_walk"
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: Self.intentTitle(dance), holdSeconds: 0, source: "双倍辣椒后劲大舞")] : []
        commitFeedPerformance(target, "双倍辣椒失控大舞", 0, outcome.reactionBubble, followUps)

      case .iceFireComboLaugh:
        let target = resolveOrFallbackEatSlot("emotion.laugh")
        let followUps = (target != "emotion.laugh") ? [(intentId: "emotion.laugh", title: Self.intentTitle("emotion.laugh"), holdSeconds: 0, source: "冰火组合破防大笑")] : []
        commitFeedPerformance(target, "辣+冰果汁冰火组合", 0, outcome.reactionBubble, followUps)

      case .dryBiscuitWater:
        let waterPlayable = BasicDanceCatalog.isPlayable(BasicDanceCatalog.water, in: self.kernel.packRegistry, formId: formId)
        let target = waterPlayable ? BasicDanceCatalog.water : "emotion.happy"
        commitFeedPerformance(target, "连吃干饼干端水彩蛋", 0, outcome.reactionBubble, [])

      case .strutDigest:
        let target = resolveOrFallbackEatSlot("walk.strut")
        let followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] =
          target.hasPrefix("eat.")
          ? [(intentId: "walk.strut", title: Self.intentTitle("walk.strut"), holdSeconds: 8, source: "吃饱燕麦饼拽步消食")]
          : []
        commitFeedPerformance(target, "吃饱燕麦饼拽步消食", 10, outcome.reactionBubble, followUps)

      case .hipDanceBoost:
        let target = resolveOrFallbackEatSlot("dance.hip")
        var followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] = []
        if target.hasPrefix("eat.") {
          let boostChoices = ["dance.hip", NaiwaExpansionPoseCatalog.shadowBox, NaiwaExpansionPoseCatalog.greenGloves]
          let picked = boostChoices[self.thoughtCycleIndex % boostChoices.count]
          self.thoughtCycleIndex += 1
          if picked == "dance.hip" {
            followUps = [(intentId: "dance.hip", title: Self.intentTitle("dance.hip"), holdSeconds: 8, source: "元气果汁顶胯热身")]
          } else if NaiwaExpansionPoseCatalog.isPlayable(picked, in: self.kernel.packRegistry, formId: formId) {
            followUps = [(intentId: picked, title: Self.intentTitle(picked), holdSeconds: 0, source: "元气果汁满电热身")]
          }
        }
        commitFeedPerformance(target, "元气果汁顶胯热身", 10, outcome.reactionBubble, followUps)

      case .energyOverloadDance:
        let dance = self.nextRotatedMusicDance(from: ["dance.kpop_sync", "dance.synchronized_crew"]) ?? "dance.hip"
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: Self.intentTitle(dance), holdSeconds: 10, source: "满电元气汁律动大舞")] : []
        commitFeedPerformance(target, "满电元气汁律动大舞", 10, outcome.reactionBubble, followUps)

      case .cozyMilkNap:
        let eatTarget = resolveOrFallbackEatSlot("__none__")
        if eatTarget == snack.preferredEatClipIntent {
          let napIntent = (self.activeWindowHost != nil) ? "sit.ledge" : "sleep.prone"
          let napHold = (self.activeWindowHost != nil) ? 20 : self.resolveUndisturbedSleepSeconds(isManualTrigger: true)
          commitFeedPerformance(
            eatTarget,
            "热牛奶睡前咕嘟",
            0,
            outcome.reactionBubble,
            [(intentId: napIntent, title: Self.intentTitle(napIntent), holdSeconds: napHold, source: "热牛奶哄睡")]
          )
        } else {
          self.cancelAllSceneChoreography(dismissQBE: true)
          self.stopSprintModeIfActive()
          self.pendingFollowUpStages.removeAll()
          self.floatingStage.showPrimaryBubble(outcome.reactionBubble, style: .speech, duration: 3.8)
          if self.activeWindowHost != nil {
            let res = self.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .feeding, reason: "热牛奶窗沿放空"))
            if res.accepted {
              self.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
              self.activeBehaviorTitle = Self.intentTitle("sit.ledge")
              self.activeBehaviorRemainingSeconds = 20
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
          self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
        }

      case .poppingDanceBox:
        let dance = self.nextRotatedMusicDance() ?? "dance.hip"
        let bubble = (dance == "dance.world_abandons_me")
          ? "嘶——抽到超酸跳跳糖了！感觉整个世界抛弃了我…"
          : outcome.reactionBubble
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: Self.intentTitle(dance), holdSeconds: 10, source: "跳跳糖解锁大舞盲盒")] : []
        commitFeedPerformance(target, "跳跳糖随机大舞盲盒", 10, bubble, followUps)

      case .cravingFulfilled:
        let dance = self.nextRotatedMusicDance() ?? "emotion.laugh"
        let target = resolveOrFallbackEatSlot(dance)
        let followUps = (target != dance) ? [(intentId: dance, title: Self.intentTitle(dance), holdSeconds: 10, source: "嘴馋心愿高光加演")] : []
        commitFeedPerformance(target, "满足嘴馋心愿高光演出", 10, outcome.reactionBubble, followUps)

      case .bellyLaugh:
        let target = resolveOrFallbackEatSlot("emotion.laugh")
        let followUps = (target != "emotion.laugh") ? [(intentId: "emotion.laugh", title: Self.intentTitle("emotion.laugh"), holdSeconds: 0, source: "甜食开心破防大笑")] : []
        commitFeedPerformance(target, "投喂破防大笑", 0, outcome.reactionBubble, followUps)

      case .warmSmile, .overfullDigest, .pickyComplain:
        let fallback = (self.affectState.mood >= 90) ? "emotion.laugh" : "emotion.happy"
        let target = resolveOrFallbackEatSlot(fallback)
        var followUps: [(intentId: String, title: String, holdSeconds: Int, source: String)] = []
        if snack == .creamCandy,
           target.hasPrefix("eat."),
           self.affectState.mood >= 72,
           let sweetPose = self.pickPlayablePose(from: [NaiwaExpansionPoseCatalog.cheekRest, NaiwaExpansionPoseCatalog.chinRestSquat]) {
          followUps = [(intentId: sweetPose, title: Self.intentTitle(sweetPose), holdSeconds: 0, source: "甜食开心托腮")]
        }
        commitFeedPerformance(target, "投喂开心", 0, outcome.reactionBubble, followUps)
      }
    }

    let deltaLine = "饱食 \(Int(round(beforeAffect.satiety)))→\(Int(round(affectState.satiety))) · 精力 \(Int(round(beforeAffect.energy)))→\(Int(round(affectState.energy))) · 心情 \(Int(round(beforeAffect.mood)))→\(Int(round(affectState.mood)))"
    recordCausalTrace(
      category: .interaction,
      source: source,
      headline: outcome.accepted ? "投喂「\(snack.displayName)」" : "吃撑消食「\(snack.displayName)」",
      humanSummary: outcome.summary,
      steps: [
        CausalTraceStep(stage: "1. 投喂输入", headline: snack.displayName, detail: "来源：\(source) · \(snack.tagline)"),
        CausalTraceStep(stage: "2. 口味化学", headline: "反应：\(outcome.reactionKind.rawValue)（连续 \(outcome.consecutiveSameCount) 次）", detail: outcome.fulfilledCraving ? "命中嘴馋心愿，亲密翻倍" : (outcome.isTooFull ? "饱食 ≥ 92 触发消食保护" : "风味反应正常触发")),
        CausalTraceStep(stage: "3. 代谢演化", headline: affectState.emotion.label, detail: deltaLine),
        CausalTraceStep(stage: "4. 具身演出", headline: outcome.reactionBubble, detail: "吃相演出：\(Self.intentTitle(snack.preferredEatClipIntent))（\(snack.preferredEatClipIntent)）"),
      ],
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return outcome
  }

  func reminderArbitrationSnapshot() -> ReminderArbitrationSnapshot {
    var snapshot = ReminderArbitrationSnapshot()
    snapshot.currentIntent = currentPrimaryIntent
    snapshot.isMidairLocked = stateMachine.phase.isMidairLocked || floatingStage.isPerformingAnyMidairPhysics
      || isLiftedNow || isFallingFromPickup
    snapshot.isTransitionLocked = stateMachine.phase.isLockedTransition || isPlayingTransitionQueue
    let now = Date()
    let rubbing = floatingStage.primaryActorPanel?.petView.isActivelyHeadRubbing == true
    let touching = lastReminderTouchAt.map { now.timeIntervalSince($0) < 0.35 } ?? false
    let interacts = isBrainThinking || rubbing || touching
    if interacts && reminderInteractionStartedAt == nil {
      reminderInteractionStartedAt = chatThinkingStartedAt ?? now
    } else if !interacts {
      reminderInteractionStartedAt = nil
    }
    snapshot.isInteractingOrThinking = interacts
    snapshot.activeInteractionDurationSec = reminderInteractionStartedAt.map { now.timeIntervalSince($0) } ?? 0
    snapshot.isUserTriggeredPerformance = userTriggeredPerformanceIntent == snapshot.currentIntent &&
      ReminderDeliveryCoordinator.performanceIntents.contains(snapshot.currentIntent)
    snapshot.isFullscreenOrMeeting = isFocusProtectedNow
    snapshot.isGamingApp = worldState.appCategory == .gaming
    return snapshot
  }

  func exitPerformanceForReminder() {
    let result = commitPrimaryTransition(.init(targetIntent: "idle.front", source: .spatialSafety,
                                               reason: "定时提醒", applyRefractoryLock: false))
    if result.accepted {
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = nil
      stopSprintModeIfActive()
    }
  }

  func playReminderCompletion(_ intent: String) {
    pendingReminderCompletion = (intent, Date().addingTimeInterval(20))
    _ = playPendingReminderCompletion()
  }

  final class ReminderDancePlayback {
    let intent: String
    let generation: UInt64
    let poseRevision: UInt64
    weak var view: LayeredPetView?
    fileprivate(set) var completed = false

    init(intent: String, generation: UInt64, poseRevision: UInt64, view: LayeredPetView) {
      self.intent = intent
      self.generation = generation
      self.poseRevision = poseRevision
      self.view = view
    }
  }

  private weak var activeReminderDance: ReminderDancePlayback?
  private static let waterHoldingBubbleOwner = "action.offer_water.holding"
  private static let waterHoldingCueFrame = 180
  private static let waterHoldingFallbackLines: [String] = [
    "快喝一口吧…这杯子比我还沉…",
    "我很淡定，真的，只是脚有点稳不住…",
    "水都快晃出来了，先抿一口嘛…",
    "再不接过去，我胳膊要酸啦…",
    "盯——半小时了，该补水了哦…",
    "这杯满的，帮我喝掉一点吧…",
  ]
  private var armedWaterHoldingCueGeneration: UInt64?
  private var waterHoldingLineCursor: Int = 0

  private func nextWaterHoldingLine() -> String {
    let entries = kernel.packRegistry.dialogueCatalog["reminder.water.holding"] ?? []
    let pool = entries.map(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let lines = pool.isEmpty ? Self.waterHoldingFallbackLines : pool
    let line = lines[waterHoldingLineCursor % lines.count]
    waterHoldingLineCursor += 1
    return line
  }

  /// Optional frame-accurate beat observers for active `plugin.*` one-shot performances (e.g. Buffer Charge black-hole spit).
  public var onPluginOneShotFrameAdvanced: ((_ intentId: String, _ frameIndex: Int) -> Void)?
  public var onPluginOneShotEnded: ((_ intentId: String) -> Void)?

  private func handlePrimaryOneShotFrameAdvanced(generation: UInt64, intentId: String, frameIndex: Int) {
    if generation == stateMachine.transitionGeneration,
       currentPrimaryIntent == intentId,
       intentId.hasPrefix("plugin.") {
      onPluginOneShotFrameAdvanced?(intentId, frameIndex)
    }
    guard intentId == BasicDanceCatalog.water,
          generation == stateMachine.transitionGeneration,
          currentPrimaryIntent == BasicDanceCatalog.water,
          armedWaterHoldingCueGeneration == generation,
          frameIndex >= Self.waterHoldingCueFrame else {
      return
    }
    armedWaterHoldingCueGeneration = nil
    floatingStage.showPrimaryBubble(
      nextWaterHoldingLine(),
      style: .thought(mood: .curious),
      duration: 6.2,
      owner: Self.waterHoldingBubbleOwner
    )
  }

  func startReminderDance(_ intent: String) -> ReminderDancePlayback? {
    guard floatingStage.isActive, canPlayPluginFeedbackAnimation(),
          let view = floatingStage.primaryActorPanel?.petView else { return nil }
    let result = commitPrimaryTransition(.init(targetIntent: intent, source: .autonomousTimer,
      reason: "提醒舞蹈", applyRefractoryLock: false))
    guard result.accepted else { return nil }
    guard view.hasOneShotSequence(for: intent) else {
      exitPerformanceForReminder()
      return nil
    }
    pendingFollowUpStages.removeAll()
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = Self.intentTitle(intent)
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    if intent == BasicDanceCatalog.water {
      armedWaterHoldingCueGeneration = result.generation
    } else if !isFocusProtectedNow && !floatingStage.isThoughtBubbleVisible {
      emitContextualThought(for: intent, hostAppName: activeWindowHost?.ownerName)
    }
    let playback = ReminderDancePlayback(intent: intent, generation: result.generation,
      poseRevision: view.posePlaybackRevision, view: view)
    activeReminderDance = playback
    return playback
  }

  func isPlayingReminderDance(_ playback: ReminderDancePlayback) -> Bool {
    guard let view = playback.view, floatingStage.primaryActorPanel?.petView === view else { return false }
    return floatingStage.isActive && stateMachine.transitionGeneration == playback.generation &&
      currentPrimaryIntent == playback.intent &&
      view.posePlaybackRevision == playback.poseRevision
  }

  func cancelReminderDance(_ playback: ReminderDancePlayback) {
    guard stateMachine.transitionGeneration == playback.generation, currentPrimaryIntent == playback.intent else { return }
    exitPerformanceForReminder()
  }

  func clearReminderCompletion() {
    pendingReminderCompletion = nil
  }

  func exitPluginIntentForUnload(ownedIntents: Set<String>) {
    if let pending = pendingReminderCompletion, ownedIntents.contains(pending.intent) {
      clearReminderCompletion()
    }
    pendingFollowUpStages.removeAll { ownedIntents.contains($0.intentId) }
    let pose = kernel.compositor.composedState(
      for: ActorRef.primaryPet.id, equippedAttachments: kernel.stateStore.profile.equippedAttachments
    )?.pose
    guard ownedIntents.contains(currentPrimaryIntent) ||
      pose.map({ ownedIntents.contains($0.requestedIntent) }) == true else { return }
    if currentPrimaryIntent.hasPrefix("plugin.") {
      onPluginOneShotEnded?(currentPrimaryIntent)
    }
    cancelAllSceneChoreography(dismissQBE: true)
    floatingStage.clearPrimaryOneShotChoreography()
    floatingStage.dismissPrimaryBubble()
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = nil
    userTriggeredPerformanceIntent = nil
    stopSprintModeIfActive()
    let generation = stateMachine.reconcileSteadyPhaseAfterStageReset(currentIntent: "idle.front")
    floatingStage.setPrimaryTransitionGeneration(generation)
    kernel.transitionPrimaryActor(toIntent: "idle.front", reason: "卸载扩展模块", audioAllowed: false, playsTransition: false)
  }

  func reconcileAfterPackAssetRefresh() {
    switch stateMachine.phase {
    case .entering, .exiting:
      let generation = stateMachine.reconcileSteadyPhaseAfterStageReset(currentIntent: currentPrimaryIntent)
      floatingStage.setPrimaryTransitionGeneration(generation)
    default:
      break
    }
  }

  @discardableResult
  private func playPendingReminderCompletion() -> Bool {
    guard let pending = pendingReminderCompletion else { return false }
    guard pending.deadline > Date(), floatingStage.isActive else {
      pendingReminderCompletion = nil
      return false
    }
    let state = reminderArbitrationSnapshot()
    guard !state.isMidairLocked, !state.isTransitionLocked, !state.isInteractingOrThinking,
          !state.isUserTriggeredPerformance, !state.isFullscreenOrMeeting, !state.isGamingApp,
          !BasicDanceCatalog.performanceIDs.contains(state.currentIntent),
          PetChoiceBubbleController.shared.activeCardKind == .none else { return false }
    pendingReminderCompletion = nil
    triggerManualState(pending.intent, source: "完成提醒",
                       holdSeconds: pending.intent == "dance.hip" ? 5 : 3, suppressThought: true)
    return true
  }

  private var reminderLeapTarget: FollowFocusPlacement.Target? {
    guard let frame = floatingStage.primaryActorScreenFrame else { return nil }
    let cursor = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) else { return nil }
    let activeWindow = worldState.frontmostWindow?.frame
    return FollowFocusPlacement.computeTarget(
      cursor: cursor,
      activeWindowFrame: activeWindow.map { NSRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) },
      visibleFrame: screen.visibleFrame, currentPetFrame: frame, panelSize: frame.size,
      footLocalY: floatingStage.primaryFootLocalY, isFocusProtected: isFocusProtectedNow,
      isOnSameScreen: screen.frame.contains(NSPoint(x: frame.midX, y: frame.midY))
    )
  }

  var shouldLeapForReminder: Bool { reminderLeapTarget?.shouldLeap == true }

  func leapForReminder(isProtected: () -> Bool) async {
    guard !isProtected(), let target = reminderLeapTarget, target.shouldLeap else { return }
    let nowMs = CoreClock.nowMs()
    clearPinnedWindowHost()
    if activeSidePeekHost != nil { clearSidePeekHost(restorePosition: false) }
    registry.activeSpatialAdapter.resetTracking()
    registry.memoryAdapter.recordWorking(
      kind: "window_detached_cooldown", title: "留在提醒位置", detail: "留在当前焦点旁",
      ttlSeconds: 15, intensity: 0.8, nowMs: nowMs
    )
    lastDesktopRestingOrigin = target.origin
    _ = performLocomotionMove(to: target.origin, source: "定时提醒", label: "跳到当前焦点旁",
                             nowMs: nowMs, preferParabola: true)
    while floatingStage.isPerformingParabolicJump && !Task.isCancelled {
      if isProtected() {
        floatingStage.cancelActiveJump()
        return
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    if Task.isCancelled {
      floatingStage.cancelActiveJump()
      return
    }
    try? await Task.sleep(for: .milliseconds(150))
    while isPlayingTransitionQueue && !Task.isCancelled && !isProtected() {
      try? await Task.sleep(for: .milliseconds(40))
    }
  }

  /// Gives the user 0.65s to move the cursor anywhere on screen, then leaps parabolically beside the pointer!
  public func triggerJumpNearMouseWithCountdown(source: String = "观测台") {
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    pendingMouseJumpWorkItem?.cancel()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    floatingStage.showPrimaryBubble("瞄准鼠标，准备起跳！", duration: 0.9)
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
  public func jumpToScreenPoint(_ screenPoint: NSPoint, source: String = "观测台") -> ParabolicJumpPlan? {
    let nowMs = CoreClock.nowMs()
    stopSprintModeIfActive()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    if activeWindowHost != nil || wasPerchedOnWindow {
      clearPinnedWindowHost()
      registry.activeSpatialAdapter.resetTracking()
      registry.memoryAdapter.recordWorking(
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
    let panelW = floatingStage.primaryActorScreenFrame?.width ?? 196
    let footY = floatingStage.primaryFootLocalY

    // Offset slightly beside the cursor so Naiwa lands right next to it without swallowing the pointer
    let curMidX = floatingStage.primaryActorScreenFrame?.midX ?? (vf.maxX - 140)
    let sideOffset: CGFloat = (screenPoint.x >= curMidX) ? -42 : 42
    let rawX = screenPoint.x + sideOffset - panelW * 0.5
    let rawY = screenPoint.y - footY
    let targetX = round(min(max(vf.minX + 14, rawX), vf.maxX - panelW - 14))
    let targetY = round(min(max(vf.minY + 18, rawY), vf.maxY - panelW * 0.86))
    let targetOrigin = NSPoint(x: targetX, y: targetY)
    lastDesktopRestingOrigin = targetOrigin

    let jumpLandLines = ["嘿咻，稳稳落位！", "蹦过来陪你啦！", "精准降落，满分！"]
    let landMsg = jumpLandLines[bubbleCycleIndex % jumpLandLines.count]
    bubbleCycleIndex += 1
    let plan = performLocomotionMove(
      to: targetOrigin,
      source: source,
      label: "跃至鼠标旁",
      nowMs: nowMs,
      playLandingPose: true,
      onLandedBubble: (landMsg, .spark, 2.6)
    )
    if plan == nil {
      floatingStage.showPrimaryBubble(landMsg, style: .speech, duration: 2.2)
    }
    lastInteractionSummary = "跳去鼠标旁（(\(Int(targetX)), \(Int(targetY)))）"
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return plan
  }

  /// Real alternating sprint locomotion (`run.sprint` #14.1 + authored acceleration & standing brake).
  public func triggerSprintPreview(source: String = "观测台", durationSeconds: Int = 8) {
    let nowMs = stateMachine.nowMs()
    pendingFollowUpStages.removeAll()
    cancelPickupShowcaseAndFall()
    floatingStage.cancelActiveJump()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    floatingStage.resetPatrolLegDistance()
    isSprintPreviewActive = true
    floatingStage.setPrimarySprintMode(active: true, speedMultiplier: 1.0, leanDegrees: 0.0)
    let result = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "run.sprint", source: .explicitMenu, reason: source, requestedHoldSeconds: max(4, durationSeconds)))
    guard result.accepted else { return }
    let chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    activeBehaviorTitle = Self.intentTitle("run.sprint")
    activeBehaviorRemainingSeconds = max(4, durationSeconds)
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    floatingStage.showPrimaryBubble("开跑冲刺！", duration: 1.6)
    lastInteractionSummary = "奔跑冲刺（\(durationSeconds)s）"
    recordCausalTrace(
      category: .spatial,
      source: source,
      headline: "启动奔跑冲刺（\(durationSeconds)s）",
      humanSummary: "进入左右交替奔跑，结束后自动减速转正回待机",
      steps: [
        CausalTraceStep(stage: "运动路由", headline: "奔跑冲刺", detail: chain.isEmpty ? "直接进入奔跑" : "衔接：\(chain.joined(separator: " → "))"),
      ],
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Plays the complete 4-state locomotion ladder: walk.normal (3s) -> walk.strut (4s) -> run.sprint (5s) -> brake to idle.
  public func startFullLocomotionShowcase(source: String = "观测台") {
    let nowMs = stateMachine.nowMs()
    cancelPickupShowcaseAndFall()
    floatingStage.cancelActiveJump()
    stopSprintModeIfActive()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    if let frame = floatingStage.primaryActorScreenFrame {
      if let bounds = floatingStage.patrolBoundsOverride {
        let mid = (bounds.minX + bounds.maxX) * 0.5
        floatingStage.setPrimaryFacing(left: frame.minX > mid)
      } else if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main {
        floatingStage.setPrimaryFacing(left: frame.midX > screen.visibleFrame.midX)
      }
    }
    floatingStage.resetPatrolLegDistance()
    let result = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: .explicitMenu, reason: source))
    guard result.accepted else { return }
    let chain = (result.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: "walk.normal", animated: true)
    activeBehaviorTitle = Self.intentTitle("walk.normal")
    activeBehaviorRemainingSeconds = 3
    pendingFollowUpStages = [
      (intentId: "walk.strut", title: Self.intentTitle("walk.strut"), holdSeconds: 4, source: source),
      (intentId: "run.sprint", title: Self.intentTitle("run.sprint"), holdSeconds: 5, source: source),
    ]
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    floatingStage.showPrimaryBubble("出发！散步 → 拽步 → 开跑！", duration: 2.0)
    lastInteractionSummary = "全段连走（步行→拽步→跑步）"
    recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "启动全段连走体验",
      humanSummary: "自然步行 3s → 拽步走路 4s → 奔跑冲刺 5s → 减速转正回待机",
      steps: [
        CausalTraceStep(stage: "动作串联", headline: "步行 → 拽步 → 跑步 → 待机", detail: chain.isEmpty ? "顺序提速衔接" : "起势：\(chain.joined(separator: " → "))"),
      ],
      nowMs: nowMs
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Seats Naiwa cleanly on a window ledge:
  /// 1. If already perched on a window host, sits IN PLACE right on THAT window (smoothly dropping the panel by ~29.4pt
  ///    so butt + palms lock flush onto the top border while dangling webbed feet hang unclipped over the titlebar!).
  /// 2. If currently on the desktop, scans all visible unoccluded standable windows front-to-back (even if a maximized
  ///    0-headroom window is in front) and leaps onto the topmost available window edge to sit!
  /// 3. Only if zero standable windows exist anywhere on screen, sits calmly in place on the desktop.
  public func triggerWindowLedgeSit(source: String = "观测台") {
    let nowMs = stateMachine.nowMs()
    pendingFollowUpStages.removeAll()
    cancelPickupShowcaseAndFall()
    stopSprintModeIfActive()
    clearSidePeekHost(restorePosition: false)
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }

    let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)

    // Case 1: Already perched on a window host (pinned host OR foreground-adapter host) -> sit down RIGHT HERE on the exact same window!
    if let existingNum = activeWindowHost?.windowNumber ?? (wasPerchedOnWindow ? lastPerchedWindowNumber : nil) {
      let status = windowGeometrySensor.queryTrackedWindowStatus(
        windowNumber: existingNum,
        petMidX: panelFrame.midX,
        excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
        nowMs: nowMs
      )
      if case .visible(let win) = status {
        let result = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .explicitMenu, reason: source))
        guard result.accepted else { return }
        activeWindowHost = PerchedWindowHost(
          windowNumber: win.windowNumber,
          ownerName: win.ownerName,
          lastFrame: win.frame,
          occludedSinceMs: nil
        )
        wasPerchedOnWindow = true
        lastPerchedWindowNumber = win.windowNumber
        floatingStage.setPrimaryPerchedOnWindowEdge(true)
        syncWindowHostPosturePosition(for: win, intentId: "sit.ledge", animated: true)
        activeBehaviorTitle = Self.intentTitle("sit.ledge")
        activeBehaviorRemainingSeconds = 0
        secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
        sitThoughtSeconds = 0
        emitContextualThought(for: "sit.ledge", hostAppName: win.ownerName)
        lastInteractionSummary = "窗沿垂脚坐（\(win.ownerName)）"
        refreshSpatialTrackingTimerCadence()
        refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
        return
      }
      // Host vanished/occluded right as user clicked sit -> clear stale host and search for another window below
      clearPinnedWindowHost()
    }

    // Case 2: Currently on desktop -> find the frontmost visible unoccluded standable window!
    if let win = windowGeometrySensor.queryBestStandableWindowForSit(
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    ) {
      let result = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .explicitMenu, reason: source))
      guard result.accepted else { return }
      lastDesktopRestingOrigin = panelFrame.origin
      let edgeInset: CGFloat = 14.0
      let minX = CGFloat(win.frame.x) + edgeInset
      let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - edgeInset)
      let desiredX = round(min(max(CGFloat(win.frame.x) + CGFloat(win.frame.width) * 0.65 - panelFrame.width * 0.5, minX), maxX))
      let landingContactY = floatingStage.skipsGravityFallAnimationForTesting
        ? floatingStage.primarySeatLocalY
        : floatingStage.primaryFootLocalY
      let seatY = round(CGFloat(win.frame.y + win.frame.height) - landingContactY - 1.5)
      let dest = NSPoint(x: desiredX, y: seatY)

      activeWindowHost = PerchedWindowHost(
        windowNumber: win.windowNumber,
        ownerName: win.ownerName,
        lastFrame: win.frame,
        occludedSinceMs: nil
      )
      wasPerchedOnWindow = true
      lastPerchedWindowNumber = win.windowNumber
      floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)
      floatingStage.setPrimaryPerchedOnWindowEdge(true)

      _ = performLocomotionMove(
        to: dest,
        source: source,
        label: "跃上「\(win.ownerName)」窗沿坐下",
        nowMs: nowMs,
        playLandingPose: false
      )
      activeBehaviorTitle = Self.intentTitle("sit.ledge")
      activeBehaviorRemainingSeconds = 0
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      sitThoughtSeconds = 0
      emitContextualThought(for: "sit.ledge", hostAppName: win.ownerName)
      lastInteractionSummary = "窗沿垂脚坐（\(win.ownerName)）"
      refreshSpatialTrackingTimerCadence()
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    // Case 3: No standable window anywhere on screen -> sit calmly in place on the desktop
    let result = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .explicitMenu, reason: source))
    guard result.accepted else { return }
    floatingStage.setPrimaryPerchedOnWindowEdge(false)
    activeBehaviorTitle = Self.intentTitle("sit.ledge")
    activeBehaviorRemainingSeconds = 0
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    sitThoughtSeconds = 0
    emitContextualThought(for: "sit.ledge")
    lastInteractionSummary = "自然垂脚坐"
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  private func clearPinnedWindowHost() {
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    activeWindowHost = nil
    wasPerchedOnWindow = false
    lastPerchedWindowNumber = nil
    floatingStage.patrolBoundsOverride = nil
    floatingStage.setPrimaryPerchedOnWindowEdge(false)
  }

  /// Autonomous `sit.ledge`: if already on a window, sits in place; if currently on desktop,
  /// actively discovers the frontmost standable window edge and leaps up to sit on it!
  @discardableResult
  private func enterAutonomousWindowLedgeSit(
    source: String,
    holdSeconds: Int,
    nowMs: Int64
  ) -> (accepted: Bool, routeDetail: String) {
    let clampedHold = max(14, holdSeconds)
    if activeWindowHost != nil || wasPerchedOnWindow {
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: source))
      guard res.accepted else { return (false, "") }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
      activeBehaviorRemainingSeconds = clampedHold
      activeBehaviorTitle = Self.intentTitle("sit.ledge")
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      sitThoughtSeconds = 0
      emitContextualThought(for: "sit.ledge", hostAppName: activeWindowHost?.ownerName)
      let detail = chain.isEmpty ? "窗沿托腮发呆（\(clampedHold)s）" : "衔接：\(chain.joined(separator: " → "))"
      return (true, detail)
    }

    if let win = windowGeometrySensor.queryBestStandableWindowForSit(
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    ) {
      let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: source))
      guard res.accepted else { return (false, "") }
      lastDesktopRestingOrigin = panelFrame.origin
      let edgeInset: CGFloat = 14.0
      let minX = CGFloat(win.frame.x) + edgeInset
      let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - edgeInset)
      let desiredX = round(min(max(CGFloat(win.frame.x) + CGFloat(win.frame.width) * 0.65 - panelFrame.width * 0.5, minX), maxX))
      let landingContactY = floatingStage.skipsGravityFallAnimationForTesting
        ? floatingStage.primarySeatLocalY
        : floatingStage.primaryFootLocalY
      let seatY = round(CGFloat(win.frame.y + win.frame.height) - landingContactY - 1.5)
      let dest = NSPoint(x: desiredX, y: seatY)

      activeWindowHost = PerchedWindowHost(
        windowNumber: win.windowNumber,
        ownerName: win.ownerName,
        lastFrame: win.frame,
        occludedSinceMs: nil
      )
      wasPerchedOnWindow = true
      lastPerchedWindowNumber = win.windowNumber
      floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)
      floatingStage.setPrimaryPerchedOnWindowEdge(true)

      _ = performLocomotionMove(
        to: dest,
        source: source,
        label: "自主跃上「\(win.ownerName)」窗沿坐下",
        nowMs: nowMs,
        playLandingPose: false
      )
      activeBehaviorRemainingSeconds = clampedHold
      activeBehaviorTitle = Self.intentTitle("sit.ledge")
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      sitThoughtSeconds = 0
      emitContextualThought(for: "sit.ledge", hostAppName: win.ownerName)
      refreshSpatialTrackingTimerCadence()
      return (true, "跃上「\(win.ownerName)」窗沿托腮发呆（\(clampedHold)s）")
    }

    let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: source))
    guard res.accepted else { return (false, "") }
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    activeBehaviorRemainingSeconds = clampedHold
    activeBehaviorTitle = Self.intentTitle("sit.ledge")
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    sitThoughtSeconds = 0
    emitContextualThought(for: "sit.ledge")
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
    guard !floatingStage.skipsGravityFallAnimationForTesting,
          ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.pendingWindowSitWorkItem = nil
        let stillOnSameWindow = (self.activeWindowHost?.windowNumber == windowNumber)
          || (self.wasPerchedOnWindow && self.lastPerchedWindowNumber == windowNumber)
        guard stillOnSameWindow,
              self.floatingStage.isActive,
              !self.isLiftedNow,
              !self.isFallingFromPickup,
              !self.floatingStage.isPerformingAnyMidairPhysics,
              !self.isFocusProtectedNow,
              self.currentPrimaryIntent == "idle.front",
              self.stateMachine.activeQBESceneKey == nil,
              self.activeReminderDance == nil else { return }
        let res = self.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: "落站窗顶自然落座")
        )
        guard res.accepted else { return }
        self.syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
        self.activeBehaviorTitle = Self.intentTitle("sit.ledge")
        self.activeBehaviorRemainingSeconds = (self.initiativeLevel == .silent) ? 0 : 22
        self.sitThoughtSeconds = 0
        self.emitContextualThought(for: "sit.ledge", hostAppName: ownerName)
        self.refreshAllPlaneSnapshots(nowMs: self.stateMachine.nowMs(), applySpatialMovement: false)
      }
    }
    pendingWindowSitWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: work)
  }

  /// Cancels any in-flight Act 1 behind-window leap, hidden suspense beat, or Act 3 masked walk-out cleanly.
  private func cancelSidePeekTransit(clearOcclusion: Bool = true) {
    sidePeekTransitGeneration &+= 1
    pendingSidePeekEnterTask?.cancel()
    pendingSidePeekEnterTask = nil
    isSidePeekInTransit = false
    floatingStage.cancelSidePeekWalkOut(clearOcclusion: clearOcclusion)
    if clearOcclusion {
      floatingStage.setPrimaryWindowOcclusionRect(nil)
      floatingStage.setPrimaryPanelVisible(true)
    }
  }

  /// Clears active Plan A side-peek docking; optionally restores Naiwa's resting origin right away
  /// (when interrupted by non-idle commands; normal `peek.edge -> idle.front` walks smoothly out from behind the window!).
  private func clearSidePeekHost(restorePosition: Bool) {
    cancelSidePeekTransit(clearOcclusion: true)
    guard let host = activeSidePeekHost else { return }
    activeSidePeekHost = nil
    hasTriggeredPeekHoverCaughtQBE = false
    floatingStage.setPrimaryFacing(left: false)
    if restorePosition {
      restoreOriginAfterSidePeek(host)
    }
    refreshSpatialTrackingTimerCadence()
  }

  private func restoreOriginAfterSidePeek(_ host: SidePeekWindowHost) {
    let fallbackScreen = NSScreen.main ?? NSScreen.screens.first
    let vf = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let panelW = floatingStage.primaryActorScreenFrame?.width ?? 196
    let clampedX = min(max(vf.minX + 18, host.returnOrigin.x), vf.maxX - panelW - 18)
    let clampedY = min(max(vf.minY + 24, host.returnOrigin.y), vf.maxY - panelW - 24)
    floatingStage.setPrimaryActorOrigin(NSPoint(x: round(clampedX), y: round(clampedY)), animated: false)
  }

  /// Act 3 continuous exit called the exact frame `t_peek_to_hidden.webp` `f131` (100% hidden behind window) finishes:
  /// instead of flashing/teleporting back, Naiwa slowly walks out from behind the SAME window edge (`walk_normal_34` -> `t_walk_34_to_idle`)!
  private func finishSidePeekReturnToRestingSpot(_ host: SidePeekWindowHost) {
    let nowMs = stateMachine.nowMs()
    var latestFrame = host.lastFrame
    var latestVF = host.screenVisibleFrame
    let currentPeekY = floatingStage.primaryActorScreenFrame?.origin.y ?? host.returnOrigin.y

    if let winNum = host.windowNumber {
      let panelMidY = floatingStage.primaryActorScreenFrame?.midY ?? (CGFloat(latestFrame.y) + CGFloat(latestFrame.height) * 0.62)
      let status = windowGeometrySensor.queryTrackedSidePeekStatus(
        windowNumber: winNum,
        edge: host.edge,
        targetCenterY: panelMidY,
        excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
        nowMs: nowMs
      )
      switch status {
      case .visible(let win), .occluded(let win), .clearanceTooTight(let win):
        latestFrame = win.frame
        latestVF = win.screenVisibleFrame
      case .vanished:
        // Host window closed/minimized mid-exit -> no window left to walk out from; restore smoothly onto desktop!
        activeSidePeekHost = nil
        hasTriggeredPeekHoverCaughtQBE = false
        isSidePeekInTransit = false
        floatingStage.setPrimaryWindowOcclusionRect(nil)
        floatingStage.setPrimaryFacing(left: false)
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

    floatingStage.performSidePeekWalkOut(
      windowFrame: latestFrame,
      edge: host.edge,
      peekOriginY: currentPeekY,
      screenVisibleFrame: latestVF
    ) { [weak self] finalOrigin in
      guard let self, self.sidePeekTransitGeneration == gen else { return }
      self.isSidePeekInTransit = false
      self.lastDesktopRestingOrigin = finalOrigin
      self.refreshSpatialTrackingTimerCadence()
      self.refreshAllPlaneSnapshots(nowMs: self.stateMachine.nowMs(), applySpatialMovement: false)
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
  public func triggerWindowSidePeek(
    source: String = "观测台",
    writeSource: PetStateWriteSource = .explicitMenu,
    explicitHoldSeconds: Int? = nil,
    suppressEntryThoughts: Bool = false
  ) -> Bool {
    let nowMs = stateMachine.nowMs()
    pendingFollowUpStages.removeAll()
    cancelPickupShowcaseAndFall()
    cancelSidePeekTransit(clearOcclusion: true)
    stopSprintModeIfActive()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }

    let isExplicitTrigger = (writeSource == .explicitMenu || writeSource == .directChat)
    let currentFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let currentOrigin = currentFrame.origin
    let savedReturnOrigin = activeSidePeekHost?.returnOrigin ?? lastDesktopRestingOrigin ?? currentOrigin
    let wasPerched = activeSidePeekHost?.wasPerchedBeforePeek ?? (activeWindowHost != nil)

    let target = windowGeometrySensor.queryBestWindowForSidePeek(
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
      preferredEdge: .left,
      petCenter: NSPoint(x: currentFrame.midX, y: currentFrame.midY),
      nowMs: nowMs
    )
    // Autonomous P3 triggers require a real floating window with side clearance (never randomly peek from an empty screen edge)
    if target == nil && !isExplicitTrigger {
      return false
    }

    let host: SidePeekWindowHost
    let peekOrigin: NSPoint
    let hostAppName: String?

    if let target {
      peekOrigin = floatingStage.primarySidePeekOrigin(
        for: target.window.frame,
        edge: target.edge,
        screenVisibleFrame: target.window.screenVisibleFrame
      )
      hostAppName = target.window.ownerName
      host = SidePeekWindowHost(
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
      peekOrigin = floatingStage.primarySidePeekFallbackScreenOrigin(screenVisibleFrame: vf)
      hostAppName = nil
      host = SidePeekWindowHost(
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
    if floatingStage.skipsGravityFallAnimationForTesting {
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
    let petScale = floatingStage.petScale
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

    cancelAllSceneChoreography(dismissQBE: true)
    floatingStage.clearPrimaryOneShotChoreography()
    clearPinnedWindowHost()
    lastDesktopRestingOrigin = savedReturnOrigin
    activeSidePeekHost = host
    isSidePeekInTransit = true
    sidePeekTransitGeneration &+= 1
    let transitGen = sidePeekTransitGeneration
    lastInteractionSummary = "跃入「\(host.ownerName)」窗后藏匿…"

    floatingStage.performParabolicJumpSequence(
      plans: plans,
      showLandingDust: true,
      legOcclusionRects: occRects,
      preserveOverrideOnLand: true
    ) { [weak self] in
      guard let self, self.sidePeekTransitGeneration == transitGen, !self.isLiftedNow, !self.isFallingFromPickup else {
        return
      }
      // Naiwa is now 100% hidden BEHIND `winNSRect` at `hiddenOrigin`!
      // Atomically blackout the panel during the 0.24s hidden pause + `hiddenOrigin -> peekOrigin` swap so
      // WindowServer can NEVER composite even 1 single flash frame of standing idle outside the window!
      self.floatingStage.setPrimaryPanelVisible(false)
      self.floatingStage.setPrimaryWindowOcclusionRect(host.lastFrame)
      self.pendingSidePeekEnterTask?.cancel()
      self.pendingSidePeekEnterTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 240_000_000)
        guard !Task.isCancelled, let self, self.sidePeekTransitGeneration == transitGen,
              !self.isLiftedNow, !self.isFallingFromPickup else { return }

        var liveHost = host
        var livePeekOrigin = peekOrigin
        if let winNum = liveHost.windowNumber {
          let probeY = CGFloat(liveHost.lastFrame.y) + CGFloat(liveHost.lastFrame.height) * 0.62
          let status = self.windowGeometrySensor.queryTrackedSidePeekStatus(
            windowNumber: winNum,
            edge: liveHost.edge,
            targetCenterY: probeY,
            excludedWindowNumbers: self.floatingStage.mountedActorWindowNumbers,
            nowMs: self.stateMachine.nowMs()
          )
          switch status {
          case .visible(let win):
            liveHost.lastFrame = win.frame
            liveHost.screenVisibleFrame = win.screenVisibleFrame
            livePeekOrigin = self.floatingStage.primarySidePeekOrigin(
              for: win.frame,
              edge: liveHost.edge,
              screenVisibleFrame: win.screenVisibleFrame
            )
          case .vanished, .occluded, .clearanceTooTight:
            // Window moved away or vanished during jump -> step cleanly back out into view
            self.isSidePeekInTransit = false
            self.activeSidePeekHost = nil
            self.floatingStage.cancelSidePeekWalkOut(clearOcclusion: true)
            self.floatingStage.setPrimaryWindowOcclusionRect(nil)
            self.floatingStage.setPrimaryFacing(left: false)
            self.restoreOriginAfterSidePeek(liveHost)
            self.floatingStage.setPrimaryPanelVisible(true)
            return
          }
        }

        // Do NOT clear `jumpOverrideImage` before `commitPrimaryTransition`: keep panel alpha=0 while
        // `commitSidePeekPoseAfterHiddenBehindWindow` atomically loads transparent `t_hidden_to_peek[0]`!
        self.isSidePeekInTransit = false
        let committed = self.commitSidePeekPoseAfterHiddenBehindWindow(
          host: liveHost,
          peekOrigin: livePeekOrigin,
          hostAppName: hostAppName,
          hold: hold,
          source: source,
          writeSource: writeSource,
          suppressEntryThoughts: suppressEntryThoughts
        )
        if !committed {
          self.floatingStage.setPrimaryWindowOcclusionRect(nil)
          self.floatingStage.setPrimaryPanelVisible(true)
        }
      }
    }
    return true
  }

  /// Commits Act 2 (`peek.edge` -> `t_hidden_to_peek.webp` -> `peek_edge_v6.webp`) once Naiwa is hidden behind the window border.
  @discardableResult
  private func commitSidePeekPoseAfterHiddenBehindWindow(
    host: SidePeekWindowHost,
    peekOrigin: NSPoint,
    hostAppName: String?,
    hold: Int,
    source: String,
    writeSource: PetStateWriteSource,
    suppressEntryThoughts: Bool
  ) -> Bool {
    let nowMs = stateMachine.nowMs()
    let previous = currentPrimaryIntent
    let facingLeft = (host.edge == .right)

    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "peek.edge",
        source: writeSource,
        reason: source,
        requestedHoldSeconds: hold
      ),
      beforeKernelTransition: { [weak self] in
        guard let self else { return }
        self.cancelAllSceneChoreography(dismissQBE: true)
        self.floatingStage.clearPrimaryOneShotChoreography()
        self.clearPinnedWindowHost()
        self.lastDesktopRestingOrigin = host.returnOrigin
        self.floatingStage.setPrimaryFacing(left: facingLeft)
        self.floatingStage.setPrimaryActorOrigin(peekOrigin, animated: false)
      }
    )
    // Clear behind-window mask AFTER `t_hidden_to_peek[0]` (100% transparent) is atomically installed,
    // flush CoreAnimation, and THEN restore panel alpha=1.0 -> 0.000% chance of standing-idle flash!
    floatingStage.setPrimaryWindowOcclusionRect(nil)
    CATransaction.flush()
    floatingStage.setPrimaryPanelVisible(true)
    guard res.accepted else { return false }

    activeSidePeekHost = host
    isSidePeekInTransit = false
    hasTriggeredPeekHoverCaughtQBE = false
    pointerCloseStareSeconds = 0
    isContinuousSilentSleep = false
    activeBehaviorRemainingSeconds = hold
    activeBehaviorTitle = Self.intentTitle("peek.edge")
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)

    let gen = qbeSceneGeneration
    if !suppressEntryThoughts {
      if skipsQuickBeatDelayForTesting {
        emitContextualThought(for: "peek.edge", hostAppName: hostAppName)
      } else {
        // Beat 1 (~2.4s): right as Naiwa's head finishes leaning out from behind the window edge
        scheduleBeatCue(delaySeconds: 2.4, expectedIntent: "peek.edge", generation: gen) { [weak self] in
          guard let self, self.currentPrimaryIntent == "peek.edge", self.stateMachine.activeQBESceneKey == nil else { return }
          self.emitContextualThought(for: "peek.edge", hostAppName: hostAppName)
        }
        // Beat 2 (~7.2s): synced onto `peek_edge_v6` classic half-lidded judgmental stare ("盯——")
        scheduleBeatCue(delaySeconds: 7.2, expectedIntent: "peek.edge", generation: gen) { [weak self] in
          guard let self, self.currentPrimaryIntent == "peek.edge", self.stateMachine.activeQBESceneKey == nil else { return }
          let stareLines = ["盯——", "嗯，看懂了，但没完全看懂…", "（半眯眼暗中观察中…）"]
          let line = stareLines[self.thoughtCycleIndex % stareLines.count]
          self.thoughtCycleIndex += 1
          self.floatingStage.showPrimaryThought(line, mood: .daydream, duration: 3.4)
        }
      }
    }

    let sideLabel = (host.edge == .left) ? "左沿" : "右沿"
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    lastInteractionSummary = "窗边暗中观察（\(host.ownerName)\(host.windowNumber == nil ? "" : "·\(sideLabel)") · \(hold)s）"
    appendAudit(
      category: .routing,
      source: source,
      headline: "\(Self.intentTitle(previous)) → 窗边偷瞄（\(host.ownerName)\(host.windowNumber == nil ? "" : sideLabel)）",
      detail: chain.isEmpty ? "跳进窗后 → Plan A 3D 叠压探头（\(hold)s）" : "跳进窗后隐藏 → \(chain.joined(separator: " → "))｜三指压窗沿（\(hold)s）"
    )
    recordCausalTrace(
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
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return true
  }

  /// Aligns the floating panel flush to `win`'s top edge using the active posture's exact physical contact Y
  /// (`primarySeatLocalY` for `sit.ledge` so butt & palms rest on the frame; `primaryFootLocalY` for standing/sleeping).
  private func syncWindowHostPosturePosition(for win: WindowGeometrySnapshot, intentId: String, animated: Bool) {
    guard let panelFrame = floatingStage.primaryActorScreenFrame else { return }
    let edgeInset: CGFloat = (intentId == "sleep.prone" || intentId == "sleep.supine") ? 26.0 : 12.0
    let minX = CGFloat(win.frame.x) + edgeInset
    let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - edgeInset)
    floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)

    let contactLocalY = floatingStage.primaryWindowContactLocalY(forIntent: intentId)
    let targetX = round(min(max(panelFrame.origin.x, minX), maxX))
    let targetY = round(CGFloat(win.frame.y + win.frame.height) - contactLocalY - 1.5)
    let sitSyncDur: TimeInterval = (intentId == "sit.ledge") ? 0.68 : 0.24
    floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: targetY), animated: animated, duration: sitSyncDur)
  }

  /// Convenience sync called right after any intent switch while perched on an active window host.
  private func syncActiveWindowHostPostureIfNeeded(forIntent intentId: String, animated: Bool) {
    guard let host = activeWindowHost,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics,
          intentId != "action.rain_walk" else { return }
    guard let panelFrame = floatingStage.primaryActorScreenFrame else { return }
    let edgeInset: CGFloat = (intentId == "sleep.prone" || intentId == "sleep.supine") ? 26.0 : 12.0
    let minX = CGFloat(host.lastFrame.x) + edgeInset
    let maxX = max(minX, CGFloat(host.lastFrame.x + host.lastFrame.width) - panelFrame.width - edgeInset)
    floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)
    let contactLocalY = floatingStage.primaryWindowContactLocalY(forIntent: intentId)
    let targetX = round(min(max(panelFrame.origin.x, minX), maxX))
    let targetY = round(CGFloat(host.lastFrame.y + host.lastFrame.height) - contactLocalY - 1.5)
    let isVerticalSitShift = abs(panelFrame.origin.y - targetY) > 8.0
    floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: targetY), animated: animated, duration: isVerticalSitShift ? 0.68 : 0.22)
  }

  private func stopSprintModeIfActive() {
    guard isSprintPreviewActive || floatingStage.isSprintModeActive else { return }
    isSprintPreviewActive = false
    floatingStage.setPrimarySprintMode(active: false)
  }

  public func setSensorEnabled(id: String, enabled: Bool) {
    let nowMs = CoreClock.nowMs()
    registry.setSensorEnabled(id: id, enabled: enabled, nowMs: nowMs)
    if id == MacOSAppContextSensor.id && !enabled {
      observedAppFullscreen = false
      kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = isSimulatedFocusLocked }
    }
    if id == MacOSWindowGeometrySensor.id && !enabled {
      floatingStage.cancelActiveJump()
      clearPinnedWindowHost()
      clearSidePeekHost(restorePosition: true)
    }
    syncTracesFromHub()
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: true, animatePerch: true, isExplicitSpatialCommand: true)
    refreshSpatialTrackingTimerCadence()
  }

  public func triggerPerchOnCurrentWindowNow() {
    let nowMs = CoreClock.nowMs()
    // Clear manual detach cooldown & any stale host so user's explicit perch request always responds right away
    activeWindowHost = nil
    if memorySnapshot.hasActiveKind("window_detached_cooldown") {
      registry.memoryAdapter.clearWorkingMemory()
    }
    if registry.activeSpatialMode != .windowTopEdge {
      swapSpatialMode(.windowTopEdge)
    } else {
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: true, animatePerch: true, isExplicitSpatialCommand: true)
    }
    if spatialResolution.isPerchedOnWindow, let app = spatialResolution.perchedWindowName {
      floatingStage.showPrimaryBubble("稳稳踩上「\(app)」啦！", duration: 1.8)
    } else if let reason = spatialResolution.fallbackReason {
      floatingStage.showPrimaryBubble("暂时上不去：\(reason)", duration: 2.2)
    }
  }

  // MARK: - Live Direct-Manipulation Sandbox Experiments

  public func setAffectDrive(_ drive: AffectDrive, to value: Double) {
    let nowMs = CoreClock.nowMs()
    affectState = registry.affectAdapter.setDrive(drive, to: value, world: worldState, nowMs: nowMs)
    if drive == .affection {
      registry.memoryAdapter.syncPersistentAffection(affectState.affection)
    }
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  public func injectSandboxRapidPoke() {
    let nowMs = stateMachine.nowMs()
    var count = 0
    for i in 0..<4 {
      let t = nowMs + Int64(i * 150)
      count = registry.memoryAdapter.recordPoke(nowMs: t)
      _ = stateMachine.stimulusField.applyPoke(allowsAgitationEdge: true, nowMs: t)
    }
    affectState = registry.affectAdapter.apply(event: .singleTap(rapidCount: count), world: worldState, nowMs: nowMs + 600)
    floatingStage.triggerPrimaryJellyImpulse(strength: 0.44)
    pendingFollowUpStages.removeAll()
    stopSprintModeIfActive()
    if currentPrimaryIntent != "sit.ledge" {
      enterGrievanceScene(
        source: "连戳委屈",
        writeSource: .explicitMenu,
        entryBubble: "哼…戳这么多下，肚皮都快扁了…",
        holdSeconds: 22,
        nowMs: nowMs + 600
      )
    } else {
      floatingStage.setPrimaryLivingEmotion("grumpy")
      activeBehaviorTitle = nil
      activeBehaviorRemainingSeconds = 0
      floatingStage.showPrimaryBubble("哼…戳这么多下，肚皮都快扁了…", duration: 2.4)
    }
    recordCausalTrace(
      category: .interaction,
      source: "沙盒实验",
      headline: "注入「连戳 \(count) 次」→ 进入委屈抱肚",
      humanSummary: "已写入工作记忆（22s 遗忘），进入 60fps 委屈抱肚并挂载 QBE 等哄",
      steps: [
        CausalTraceStep(stage: "1. 感知输入", headline: "模拟连戳 \(count) 次", detail: "8 秒窗口内高频点击"),
        CausalTraceStep(stage: "2. 记忆写入", headline: "工作记忆：连续被戳 \(count) 次", detail: "TTL 22 秒，驱动情绪切至「\(affectState.emotion.label)」"),
        CausalTraceStep(stage: "3. 情感演化", headline: "心情降至 \(Int(round(affectState.mood)))", detail: affectState.innerMonologue),
      ],
      nowMs: nowMs + 600
    )
    refreshAllPlaneSnapshots(nowMs: nowMs + 600, applySpatialMovement: false)
  }

  public func injectSandboxUserReturn() {
    let nowMs = CoreClock.nowMs()
    userIdleSensor.triggerSimulatedReturn(awaySeconds: 720, nowMs: nowMs)
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    // Immediately evaluate cognition so the user sees Utility AI react right away!
    _ = executeCognitionDecision(trigger: "久离归来实验")
  }

  public func updateRules(_ mutate: (inout PetM2RulesConfig) -> Void) {
    let oldPace = rules.paceTier
    mutate(&rules)
    settingsStore.update { s in
      rules.write(into: &s)
    }
    floatingStage.setAllowsDragPickup(rules.allowDragPickup)
    if oldPace != rules.paceTier {
      secondsUntilNextDecision = Self.initialCountdown(for: initiativeLevel, pace: rules.paceTier)
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  public func updateCompanionMode(_ level: InitiativeLevel) {
    settingsStore.update { $0.petPolicy.initiativeLevel = level }
    kernel.updatePolicy { $0.initiativeLevel = level }
    secondsUntilNextDecision = Self.initialCountdown(for: level, pace: rules.paceTier)
    if level == .silent {
      settleToIdleIfActive(source: "陪伴模式", reason: "切至「打盹」模式，收势回待机")
    } else {
      resumeSleepCountdownIfLeavingSilentLock()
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

  public func updateFocusProtectionEnabled(_ enabled: Bool) {
    settingsStore.update { $0.petPolicy.suppressAutonomousWhileFocused = enabled }
    kernel.updatePolicy { $0.suppressAutonomousWhileFocused = enabled }
    if isFocusProtectedNow {
      settleToIdleIfActive(source: "专注保护", reason: "开启专注保护，当前全屏窗口拦截自主活动")
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: true, animatePerch: true)
  }

  public func setSimulatedFocusLocked(_ locked: Bool) {
    isSimulatedFocusLocked = locked
    appContextSensor.setSimulatedFocusLocked(locked)
    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = locked || observedAppFullscreen }
    if locked && focusProtectionEnabled {
      settleToIdleIfActive(source: "专注保护", reason: "开启模拟全屏锁定，拦截自主活动并回待机")
    } else {
      resumeSleepCountdownIfLeavingSilentLock()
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

  public func updateObservedWorkspace(
    appName: String,
    bundleId: String = "",
    category: AppContextCategory? = nil,
    isFullscreen: Bool
  ) {
    let wasProtected = isFocusProtectedNow
    let prevApp = observedAppName
    observedAppName = appName.isEmpty ? "桌面" : appName
    observedAppFullscreen = isFullscreen
    appContextSensor.updateObservedApp(appName: observedAppName, bundleId: bundleId, category: category, isFullscreen: isFullscreen)
    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = isFullscreen || isSimulatedFocusLocked }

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
      settleToIdleIfActive(source: "专注保护", reason: "检测到全屏窗口「\(observedAppName)」，自动收势保持安静")
    } else if wasProtected && !isFocusProtectedNow {
      resumeSleepCountdownIfLeavingSilentLock()
    }
    refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: true, animatePerch: true)
  }

  private func resumeSleepCountdownIfLeavingSilentLock() {
    guard currentPrimaryIntent == "sleep.prone", isContinuousSilentSleep, initiativeLevel != .silent, !isFocusProtectedNow else { return }
    isContinuousSilentSleep = false
    if activeBehaviorRemainingSeconds == 0 {
      activeBehaviorRemainingSeconds = resolveUndisturbedSleepSeconds(isManualTrigger: false)
    }
  }

  public func clearAuditLog() {
    auditLog.removeAll()
    registry.observability.clear()
    causalTraces = []
  }

  // MARK: - Autonomous Heartbeat, Affect Evolution & Utility AI Execution

  /// Set `true` only while the Developer Studio / White-Box inspector UI is visible so the 1Hz
  /// heartbeat skips redundant Utility AI previews & adapter telemetry rebuilds in background operation.
  @ObservationIgnored public var isObservabilityUIActive: Bool = false
  @ObservationIgnored private var cachedFreeDesktopPanelOrigin: NSPoint? = nil
  @ObservationIgnored private var cachedFreeDesktopVisibleFrame: NSRect? = nil
  @ObservationIgnored private var cachedFreeDesktopScreenAt: CFTimeInterval = 0

  public func invalidateCachedScreenGeometry() {
    cachedFreeDesktopPanelOrigin = nil
    cachedFreeDesktopVisibleFrame = nil
    cachedFreeDesktopScreenAt = 0
  }

  public func refreshObservabilityIfNeeded() {
    let nowMs = stateMachine.nowMs()
    if liveDecisionPreview == nil || adapterTelemetries.isEmpty || isObservabilityUIActive {
      liveDecisionPreview = registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
      adapterTelemetries = registry.allAdapterTelemetries(nowMs: nowMs)
    }
  }

  private func cancelPendingPreludeLaunch() {
    pendingPreludeWorkItem?.cancel()
    pendingPreludeWorkItem = nil
  }

  /// Unified Performance Prelude Director: guarantees Naiwa ALWAYS speaks a contextual prelude line
  /// with a brief anticipation beat (~0.56s live, 0s in tests) before launching post-feeding combos,
  /// autonomous spotlight dances, or chained performances.
  private func schedulePerformanceWithPrelude(
    preludeLine: String,
    style: PetBubbleStyle = .speech,
    duration: TimeInterval = 2.8,
    delaySeconds: TimeInterval = 0.56,
    launch: @escaping @MainActor () -> Void
  ) {
    cancelPendingPreludeLaunch()
    if !isFocusProtectedNow && !preludeLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      floatingStage.showPrimaryBubble(preludeLine, style: style, duration: duration)
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.16)
    }
    if skipsQuickBeatDelayForTesting || delaySeconds <= 0.01 {
      launch()
      return
    }
    let gen = qbeSceneGeneration
    let item = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.pendingPreludeWorkItem = nil
        guard self.qbeSceneGeneration == gen,
              !self.isLiftedNow,
              !self.isFallingFromPickup,
              !self.isFocusProtectedNow else { return }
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
      let title = Self.intentTitle(intentId)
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
    if intentId == NaiwaExpansionPoseCatalog.highKick {
      if source.contains("连招") || source.contains("收尾") {
        return ("马步热身完毕！接我一记收尾绝世飞踢——哈呀！", .spark)
      }
      return ("辣劲冲头！看我一记功夫飞踢把火气踢散！", .spark)
    }
    if intentId == NaiwaExpansionPoseCatalog.shadowBox {
      if source.contains("拳套") || source.contains("连拳") {
        return ("手套碰拳完毕！左右直拳把屏幕 Bug 全打飞！", .spark)
      }
      if source.contains("元气") {
        return ("喝完元气汁浑身是劲！原地打套空气拳热热身！", .spark)
      }
      return ("浑身发热！原地打套空气拳消消食！", .spark)
    }
    if intentId == NaiwaExpansionPoseCatalog.greenGloves {
      return ("电量直接爆表！掏出限定绿拳套碰两下！", .spark)
    }
    if intentId == NaiwaExpansionPoseCatalog.cheekRest {
      return ("甜滋滋的…忍不住托着腮帮冲你笑一会儿～", .speech)
    }
    if intentId == NaiwaExpansionPoseCatalog.chinRestSquat {
      return ("含着奶油糖蹲下来托腮陪你，今天也要顺顺利利～", .thought(mood: .cozy))
    }
    return ("好耶，接下来看我表演「\(Self.intentTitle(intentId))」～", .speech)
  }

  /// Arms the multi-stage variable-speed narrative choreography whenever playing any of the 12 expansion poses (`pose.*`).
  @discardableResult
  private func armExpansionPoseChoreographyIfNeeded(
    for intentId: String,
    customEntryLine: String? = nil,
    customPeakLine: String? = nil
  ) -> Bool {
    guard intentId.hasPrefix("pose."),
          let choreo = NaiwaPoseChoreographyCatalog.choreography(
            for: intentId,
            customEntryLine: customEntryLine,
            customPeakLine: customPeakLine,
            onStageEntered: { [weak self] stage in
              guard let self,
                    !self.isFocusProtectedNow,
                    !self.isLiftedNow,
                    self.stateMachine.activeQBESceneKey == nil,
                    let text = stage.bubbleText,
                    !text.isEmpty else { return }
              self.floatingStage.showPrimaryBubble(text, style: stage.bubbleStyle, duration: stage.bubbleDuration)
            }
          ) else {
      return false
    }
    floatingStage.armPrimaryMultiStageChoreography(choreo)
    return true
  }

  /// Picks a playable expansion pose from a candidate pool, rotating cleanly without repeats.
  private func pickPlayablePose(from pool: [String]) -> String? {
    let formId = kernel.stateStore.profile.activeFormId
    let playable = pool.filter { NaiwaExpansionPoseCatalog.isPlayable($0, in: kernel.packRegistry, formId: formId) }
    guard !playable.isEmpty else { return nil }
    let chosen = playable[thoughtCycleIndex % playable.count]
    thoughtCycleIndex += 1
    return chosen
  }

  /// Unified helper launching a multi-stage 60fps expansion pose with optional follow-up stage chain.
  @discardableResult
  private func launchExpansionPoseReaction(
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
    cancelAllSceneChoreography(dismissQBE: true)
    stopSprintModeIfActive()
    floatingStage.clearPrimaryOneShotChoreography()
    pendingFollowUpStages = followUps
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
      pendingFollowUpStages.removeAll()
      return nil
    }
    syncActiveWindowHostPostureIfNeeded(forIntent: poseId, animated: true)
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = Self.intentTitle(poseId)
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return poseId
  }

  public func tickOneSecond(rollOverride: Double? = nil) {
    let tickStart = CACurrentMediaTime()
    defer {
      PetPerfLogger.shared.recordMainThreadTask(
        kind: "autonomy.tick1s",
        ms: (CACurrentMediaTime() - tickStart) * 1000.0
      )
    }
    let nowMs = stateMachine.nowMs()
    stateMachine.tickDecay(nowMs: nowMs)
    // Always sample into a local copy before committing to `worldState` (zero Swift exclusivity conflict with sensor callbacks!)
    var nextWorld = worldState
    registry.sampleWorld(into: &nextWorld, nowMs: nowMs)
    if nextWorld != worldState {
      worldState = nextWorld
    }
    registry.memoryAdapter.pruneExpired(nowMs: nowMs)
    let satietyDrain = registry.feedingAdapter.satietyDrainPerSecond(
      currentIntent: currentPrimaryIntent,
      focusProtected: isFocusProtectedNow
    )
    let nextAffect = registry.affectAdapter.step(
      dt: 1.0,
      world: worldState,
      currentIntent: currentPrimaryIntent,
      focusProtected: isFocusProtectedNow,
      satietyDrainRate: satietyDrain,
      nowMs: nowMs
    )
    if nextAffect != affectState {
      affectState = nextAffect
    }
    let nextMemory = registry.memoryAdapter.snapshot(nowMs: nowMs)
    if nextMemory != memorySnapshot {
      memorySnapshot = nextMemory
    }
    syncLivingEmotionToStage()
    resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: true)
    if isObservabilityUIActive {
      liveDecisionPreview = registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
      adapterTelemetries = registry.allAdapterTelemetries(nowMs: nowMs)
    }

    // Living mid-air dangle mood evolution when held aloft for a few seconds
    if isLiftedNow {
      liftedElapsedSeconds += 1
      if liftedElapsedSeconds == 4 {
        let dangleThoughts = ["行吧…挂着看风景也行…", "再不放我下去，脚丫都要晃酸啦…"]
        floatingStage.showPrimaryThought(dangleThoughts[thoughtCycleIndex % dangleThoughts.count], mood: .curious, duration: 3.4)
        thoughtCycleIndex += 1
      } else if liftedElapsedSeconds == 9 {
        floatingStage.showPrimaryBubble("你到底要把我搬去哪儿呀…", style: .speech, duration: 2.8)
      }
    } else {
      liftedElapsedSeconds = 0
    }

    if activeBlockReason != nil {
      pointerCloseStareSeconds = 0
      // In `.silent` mode (and NOT physically lifted/falling/focus-locked/paused), still let explicit
      // user-triggered finite actions (feeding strut/dance, manual peek, dizzy) finish & settle cleanly
      // while keeping `sleep.prone` continuous silent sleep & autonomous decisions untouched!
      let blockedOnlyBySilent = (initiativeLevel == .silent)
        && !isLiftedNow
        && !isFallingFromPickup
        && !floatingStage.isPerformingAnyMidairPhysics
        && floatingStage.isActive
        && !isAutonomyPausedManually
        && !isFocusProtectedNow
        && !isSidePeekInTransit
      if blockedOnlyBySilent && !(currentPrimaryIntent == "sleep.prone" && isContinuousSilentSleep) {
        _ = tickActiveBehaviorCountdownIfNeeded(nowMs: nowMs)
      }
      return
    }
    if isSidePeekInTransit {
      return
    }

    // Real-time INFP micro-interaction #1: Mouse hover caught while peeking from window edge (`peek.edge`)!
    if floatingStage.isPointerCloseToPrimaryActor && currentPrimaryIntent == "peek.edge" && !isLiftedNow && !isPlayingTransitionQueue && stateMachine.activeQBESceneKey == nil {
      pointerCloseStareSeconds += 1
      if pointerCloseStareSeconds >= 2 && !hasTriggeredPeekHoverCaughtQBE {
        pointerCloseStareSeconds = 0
        hasTriggeredPeekHoverCaughtQBE = true
        floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
        if allowsQuickBeatPopup,
           let qbePolicy = stateMachine.scriptRegistry.script(for: "peek.edge").qbePolicy {
          presentDeclarativeQBE(qbePolicy, generation: qbeSceneGeneration)
          lastInteractionSummary = "窗边偷瞄被悬停发现 → 弹出明牌分叉"
          appendAudit(
            category: .interaction,
            source: "鼠标悬停抓包",
            headline: "窗边偷瞄被发现，弹出明牌 QBE",
            detail: "\(qbePolicy.promptText)｜\(qbePolicy.defaultTrajectoryHint)"
          )
        } else {
          floatingStage.showPrimaryThought("……被发现了。", mood: .curious, duration: 3.0)
        }
        return
      }
    } else if floatingStage.isPointerCloseToPrimaryActor && currentPrimaryIntent == "idle.front" && !isLiftedNow && activeBehaviorRemainingSeconds == 0 {
      pointerCloseStareSeconds += 1
      if pointerCloseStareSeconds >= 5 && !memorySnapshot.hasActiveKind("recent_stare_react") {
        pointerCloseStareSeconds = 0
        registry.memoryAdapter.recordWorking(
          kind: "recent_stare_react",
          title: "被一直盯着看，有点不好意思",
          detail: "50 秒冷却，保持自然留白",
          ttlSeconds: 50,
          intensity: 0.85,
          nowMs: nowMs
        )
        memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
        floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
        if affectState.mood < 52,
           launchExpansionPoseReaction(
             from: [NaiwaExpansionPoseCatalog.fingerWag, NaiwaExpansionPoseCatalog.armsCrossed],
             source: "久盯傲娇反击",
             writeSource: .autonomousTimer,
             customEntryLine: "喂喂，一直盯着本蛙可要收眼神费的！",
             nowMs: nowMs
           ) != nil {
          lastInteractionSummary = "被久盯 → 傲娇反盯提醒"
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
           launchExpansionPoseReaction(
             from: [chosenStare],
             source: "久盯害羞歪头",
             writeSource: .autonomousTimer,
             customEntryLine: chosenStare == NaiwaExpansionPoseCatalog.cheekRest
               ? "一直盯着我看干嘛啦…耳朵都要发烫了"
               : "好呀，那我也蹲下来反盯着你，看谁先害羞～",
             nowMs: nowMs
           ) != nil {
          lastInteractionSummary = "被久盯 → \(Self.intentTitle(chosenStare))"
          return
        }
        if affectState.mood >= 65 {
          let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "emotion.happy", source: .autonomousTimer, reason: "久盯破功微笑"))
          if res.accepted {
            syncActiveWindowHostPostureIfNeeded(forIntent: "emotion.happy", animated: true)
            activeBehaviorTitle = Self.intentTitle("emotion.happy")
            activeBehaviorRemainingSeconds = 0
          }
        } else {
          floatingStage.setPrimaryLivingEmotion("curious")
        }
        let lines = ["一直盯着我看干嘛啦…", "耳朵都有点发烫了，没划走的对吧…"]
        floatingStage.showPrimaryThought(lines[bubbleCycleIndex % lines.count], mood: .cozy, duration: 3.6)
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
    if !isBrainThinking && !isLiftedNow && !isFallingFromPickup && !floatingStage.isThoughtBubbleVisible && !floatingStage.isQuickBeatEventActive {
      if currentPrimaryIntent == "sleep.prone" {
        sitThoughtSeconds = 0
        idleThoughtSeconds = 0
        walkThoughtSeconds = 0
        sleepDreamThoughtSeconds += 1
        if sleepDreamThoughtSeconds >= 32 {
          sleepDreamThoughtSeconds = 0
          let dreamLines = ["zZ…", "活着就行，偶尔喘气…", "梦里飘过一块香脆燕麦饼…"]
          floatingStage.showPrimaryThought(dreamLines[thoughtCycleIndex % dreamLines.count], mood: .cozy, duration: 3.6)
          thoughtCycleIndex += 1
        }
      } else if currentPrimaryIntent == "sit.ledge" {
        sleepDreamThoughtSeconds = 0
        sitThoughtSeconds += 1
        idleThoughtSeconds = 0
        walkThoughtSeconds = 0
        if sitThoughtSeconds >= (isLivelyMode ? 16 : 24) {
          sitThoughtSeconds = 0
          emitContextualThought(for: "sit.ledge", hostAppName: activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
      } else if currentPrimaryIntent == "walk.normal" || currentPrimaryIntent == "walk.strut" {
        sleepDreamThoughtSeconds = 0
        sitThoughtSeconds = 0
        idleThoughtSeconds = 0
        walkThoughtSeconds += 1
        if walkThoughtSeconds >= 12 {
          walkThoughtSeconds = 0
          emitContextualThought(for: currentPrimaryIntent, hostAppName: activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
      } else if currentPrimaryIntent == "idle.front" && activeBehaviorRemainingSeconds == 0 {
        sleepDreamThoughtSeconds = 0
        sitThoughtSeconds = 0
        walkThoughtSeconds = 0
        idleThoughtSeconds += 1
        if idleThoughtSeconds >= (isLivelyMode ? 22 : 34) {
          idleThoughtSeconds = 0
          emitContextualThought(for: "idle.front", hostAppName: activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
      } else {
        sleepDreamThoughtSeconds = 0
        sitThoughtSeconds = 0
        idleThoughtSeconds = 0
        walkThoughtSeconds = 0
      }
    } else {
      sleepDreamThoughtSeconds = 0
      sitThoughtSeconds = 0
      idleThoughtSeconds = 0
      walkThoughtSeconds = 0
    }

    if playPendingReminderCompletion() { return }

    if currentPrimaryIntent == "sleep.prone" && isContinuousSilentSleep {
      return
    }

    if tickActiveBehaviorCountdownIfNeeded(nowMs: nowMs) {
      return
    }

    // Never tick autonomous decisions or launch slow-brain reflection while a one-shot performance
    // (`emotion.laugh` / `emotion.happy` / `action.rain_walk` / `jump.land`), transition clip, or QBE card is active!
    if Self.isOneShotIntent(currentPrimaryIntent)
      || stateMachine.phase.isLockedTransition
      || stateMachine.activeQBESceneKey != nil {
      return
    }

    if secondsUntilNextDecision > 1 {
      secondsUntilNextDecision -= 1
      if !isBrainThinking && slowBrainSlot.shouldRunAutonomousReflection(nowMs: nowMs) {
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

  /// Advances any finite `activeBehaviorRemainingSeconds` countdown and settles back to `idle.front`
  /// with `exitPolicy.settleLines`. Returns `true` when an active countdown consumed this tick.
  private func tickActiveBehaviorCountdownIfNeeded(nowMs: Int64) -> Bool {
    guard activeBehaviorRemainingSeconds > 0 else { return false }
    if isPlayingTransitionQueue || stateMachine.activeQBESceneKey != nil {
      return true
    }
    activeBehaviorRemainingSeconds -= 1
    if activeBehaviorRemainingSeconds == 0 {
      let finishedTitle = activeBehaviorTitle ?? "自主动作"
      if !pendingFollowUpStages.isEmpty {
        let next = pendingFollowUpStages.removeFirst()
        floatingStage.resetPatrolLegDistance()
        if next.intentId == "run.sprint" {
          isSprintPreviewActive = true
          floatingStage.setPrimarySprintMode(active: true, speedMultiplier: 1.0, leanDegrees: 0.0)
        } else {
          stopSprintModeIfActive()
        }
        let res = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: next.intentId, source: .explicitMenu, reason: next.source)
        )
        let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        activeBehaviorTitle = next.title
        activeBehaviorRemainingSeconds = next.holdSeconds
        if next.intentId == "walk.strut" || next.intentId == "dance.hip" {
          walkThoughtSeconds = 0
          emitContextualThought(for: next.intentId, hostAppName: activeWindowHost?.ownerName, respectAmbientCooldown: true)
        }
        appendAudit(
          category: .routing,
          source: next.source,
          headline: "\(finishedTitle)完成 → \(next.title)（\(next.holdSeconds)s）",
          detail: chain.isEmpty ? "自动切入下一阶段" : "衔接：\(chain.joined(separator: " → "))"
        )
        return true
      }

      activeBehaviorTitle = nil
      stopSprintModeIfActive()
      let current = currentPrimaryIntent
      if current == "walk.strut" || current == "walk.normal" || current == "run.sprint" {
        floatingStage.clampPrimaryActorInsideVisibleScreenIfStraddlingBezel(animated: true)
        registry.memoryAdapter.recordWorking(
          kind: "recent_patrol",
          title: "刚完成巡逻",
          detail: "短时冷却，避免连续不停走动",
          ttlSeconds: 38,
          intensity: 0.9,
          nowMs: nowMs
        )
        registry.memoryAdapter.recordEpisodicEvent("patrol", nowMs: nowMs)
        affectState = registry.affectAdapter.apply(event: .patrolCompleted, world: worldState, nowMs: nowMs)
      } else if current == "dance.hip" {
        registry.memoryAdapter.recordWorking(
          kind: "recent_dance",
          title: "刚跳完招牌顶胯舞",
          detail: "保留彩蛋稀缺感",
          ttlSeconds: 45,
          intensity: 1.0,
          nowMs: nowMs
        )
        registry.memoryAdapter.recordEpisodicEvent("dance", nowMs: nowMs)
        affectState = registry.affectAdapter.apply(event: .danceCompleted, world: worldState, nowMs: nowMs)
      }

      if current != "idle.front" {
        cancelAllSceneChoreography(dismissQBE: true)
        let script = stateMachine.scriptRegistry.script(for: current)
        let exitPolicy = script.naturalExitPolicy
        if exitPolicy.suppressesAgitationCooldownMs > 0 {
          stateMachine.stimulusField.suppressAgitationEscalation(cooldownMs: exitPolicy.suppressesAgitationCooldownMs, nowMs: nowMs)
        }
        if exitPolicy.energyDelta != 0 {
          let restoredEnergy = min(100.0, max(0.0, affectState.energy + exitPolicy.energyDelta))
          affectState = registry.affectAdapter.setDrive(.energy, to: restoredEnergy, world: worldState, nowMs: nowMs)
        }
        if let memKind = exitPolicy.workingMemoryKind,
           let memTitle = exitPolicy.workingMemoryTitle,
           let memDetail = exitPolicy.workingMemoryDetail {
          registry.memoryAdapter.recordWorking(
            kind: memKind,
            title: memTitle,
            detail: memDetail,
            ttlSeconds: exitPolicy.workingMemoryTTL,
            intensity: 0.9,
            nowMs: nowMs
          )
        }
        if current == "sleep.prone" {
          isContinuousSilentSleep = false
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
        syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
        if let tone = exitPolicy.bubbleTone, !exitPolicy.settleLines.isEmpty {
          let line = exitPolicy.settleLines[thoughtCycleIndex % exitPolicy.settleLines.count]
          thoughtCycleIndex += 1
          showScriptBubble(line, tone: tone, intentHint: current, duration: 3.8)
        }
        appendAudit(
          category: .routing,
          source: "自动收势",
          headline: "\(finishedTitle)结束 → 松弛待机",
          detail: chain.isEmpty ? "直接回到待机枢纽" : "衔接：\(chain.joined(separator: " → "))"
        )
        recordCausalTrace(
          category: .decision,
          source: "自动收势",
          headline: "「\(finishedTitle)」结束 → 回到松弛待机",
          humanSummary: "已更新情感驱力并写入短期冷却记忆",
          steps: [
            CausalTraceStep(stage: "动作收势", headline: "\(finishedTitle) → 松弛待机", detail: chain.isEmpty ? "原地收势" : "过渡：\(chain.joined(separator: " → "))"),
            CausalTraceStep(stage: "情感反馈", headline: affectState.emotion.label, detail: "精力 \(Int(round(affectState.energy))) · 心情 \(Int(round(affectState.mood))) · 无聊 \(Int(round(affectState.boredom)))"),
          ],
          nowMs: nowMs
        )
      }
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
      liveDecisionPreview = registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
    }
    return true
  }

  /// Evaluates the active `CognitionAdapter` (Utility AI or QuietGuard) and executes its winning action,
  /// emitting a full 5-step causal chain to `ObservabilityHub`.
  @discardableResult
  public func executeCognitionDecision(trigger: String) -> String? {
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
          CausalTraceStep(stage: "1. 感知世界", headline: worldState.humanSummary, detail: spatialResolution.statusSummary),
          CausalTraceStep(stage: "4. 门控裁决", headline: "拦截执行", detail: reason),
        ],
        candidatesSnapshot: liveDecisionPreview?.candidates ?? [],
        nowMs: nowMs
      )
      return nil
    }

    let ctx = buildCognitionContext(nowMs: nowMs)
    let decision = registry.activeCognitionAdapter.evaluate(context: ctx)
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
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      return nil
    }

    let winner = decision.chosenAction!
    let routeDetail: String

    switch winner.actionId {
    case "perch.window":
      resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: true)
      if let app = spatialResolution.perchedWindowName {
        floatingStage.showPrimaryBubble("上去陪你看「\(app)」～", duration: 1.8)
        routeDetail = "空间锚定落站到「\(app)」窗口顶边"
      } else {
        routeDetail = spatialResolution.statusSummary
      }
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)

    case "beg.food":
      pendingFollowUpStages.removeAll()
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
      if currentPrimaryIntent != "sit.ledge" && currentPrimaryIntent != "idle.front" {
        _ = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: "馋嘴讨食"))
        syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
      }
      floatingStage.setPrimaryLivingEmotion("curious")
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = "馋嘴讨食"
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      _ = registry.feedingAdapter.refreshCravingIfNeeded(
        currentAffect: affectState,
        dayPhase: worldState.dayPhase,
        force: true,
        nowMs: nowMs
      )
      let craving = registry.feedingAdapter.activeCravingSnapshot(nowMs: nowMs)
      let craveBubble = craving?.line ?? "肚子咕噜噜了，想啃块小饼干…"
      registry.memoryAdapter.recordWorking(
        kind: "recent_beg_food",
        title: craving.map { "嘴馋想吃\($0.snack.displayName)" } ?? "刚撒娇讨过零食",
        detail: "礼貌冷却 45 秒，右键卡片对应零食已亮心愿提示",
        ttlSeconds: 45,
        intensity: 0.9,
        nowMs: nowMs
      )
      memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
      floatingStage.showPrimaryBubble(craveBubble, duration: 3.2)
      routeDetail = craving.map { "点名嘴馋「\($0.snack.displayName)」" } ?? "活眼微弹撒娇讨食"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「馋嘴讨食」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "sit.ledge":
      pendingFollowUpStages.removeAll()
      let sitRes = enterAutonomousWindowLedgeSit(
        source: decision.adapterName,
        holdSeconds: max(14, winner.recommendedHoldSeconds),
        nowMs: nowMs
      )
      guard sitRes.accepted else { return nil }
      routeDetail = sitRes.routeDetail
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「窗沿托腮发呆」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "peek.edge":
      pendingFollowUpStages.removeAll()
      guard triggerWindowSidePeek(
        source: decision.adapterName,
        writeSource: .autonomousFastBrain,
        explicitHoldSeconds: max(9, winner.recommendedHoldSeconds)
      ) else {
        return nil
      }
      routeDetail = "贴靠「\(activeSidePeekHost?.ownerName ?? "悬浮窗")」窗边暗中观察（\(activeBehaviorRemainingSeconds)s）"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「窗边偷瞄」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "walk.normal":
      pendingFollowUpStages.removeAll()
      floatingStage.resetPatrolLegDistance()
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: "walk.normal", animated: true)
      activeBehaviorRemainingSeconds = max(7, winner.recommendedHoldSeconds)
      activeBehaviorTitle = Self.intentTitle("walk.normal")
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      walkThoughtSeconds = 0
      emitContextualThought(for: "walk.normal", hostAppName: activeWindowHost?.ownerName)
      routeDetail = chain.isEmpty ? "3/4 悠哉闲逛（\(activeBehaviorRemainingSeconds)s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「自然闲逛溜达」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "walk.strut":
      pendingFollowUpStages.removeAll()
      floatingStage.resetPatrolLegDistance()
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.strut", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: "walk.strut", animated: true)
      activeBehaviorRemainingSeconds = max(10, winner.recommendedHoldSeconds)
      activeBehaviorTitle = Self.intentTitle("walk.strut")
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      walkThoughtSeconds = 0
      emitContextualThought(for: "walk.strut", hostAppName: activeWindowHost?.ownerName)
      routeDetail = chain.isEmpty ? "臭屁高抬膝拽步巡街（\(activeBehaviorRemainingSeconds)s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「臭屁拽步巡逻」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "dance.hip":
      pendingFollowUpStages.removeAll()
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "dance.hip", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: "dance.hip", animated: true)
      activeBehaviorRemainingSeconds = max(9, winner.recommendedHoldSeconds)
      activeBehaviorTitle = Self.intentTitle("dance.hip")
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      emitContextualThought(for: "dance.hip", hostAppName: activeWindowHost?.ownerName)
      routeDetail = chain.isEmpty ? "淡人反差顶胯舞（\(activeBehaviorRemainingSeconds)s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「左右顶胯舞」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "sleep.prone":
      pendingFollowUpStages.removeAll()
      let hold = resolveUndisturbedSleepSeconds(isManualTrigger: false)
      guard enterSleepProneScene(source: decision.adapterName, writeSource: .autonomousFastBrain, isManualTrigger: false, explicitHoldSeconds: hold, nowMs: nowMs) else { return nil }
      routeDetail = isContinuousSilentSleep ? "静默持续坐地打盹" : "自主坐地打盹（\(hold)s）"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「坐地打盹」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "emotion.grievance":
      pendingFollowUpStages.removeAll()
      let hold = Int.random(in: 18...25)
      guard enterGrievanceScene(
        source: decision.adapterName,
        writeSource: .autonomousFastBrain,
        entryBubble: "唔…有点委屈，肚皮抱紧自己…",
        holdSeconds: hold,
        nowMs: nowMs
      ) else { return nil }
      routeDetail = "委屈抱肚偷瞄等哄（\(hold)s）"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「委屈抱肚」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "action.rain_walk":
      pendingFollowUpStages.removeAll()
      floatingStage.resetPatrolLegDistance()
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "action.rain_walk", source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: "action.rain_walk", animated: true)
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = Self.intentTitle("action.rain_walk")
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      emitContextualThought(for: "action.rain_walk")
      routeDetail = chain.isEmpty ? "雨中漫步单遍放飞（~8.7s）" : "衔接：\(chain.joined(separator: " → "))"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「雨中漫步放飞」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "dance.spotlight":
      pendingFollowUpStages.removeAll()
      let target = nextRotatedMusicDance() ?? "dance.hip"
      let preludeLine = "突然心情爆棚！安全区没人看，先来段《\(Self.intentTitle(target))》♪"
      registry.memoryAdapter.recordWorking(
        kind: "recent_music_dance",
        title: "刚自主演完「\(Self.intentTitle(target))」",
        detail: "30 分钟冷却，保持大舞稀缺惊喜感",
        ttlSeconds: 1_800,
        intensity: 1.0,
        nowMs: nowMs
      )
      memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      schedulePerformanceWithPrelude(preludeLine: preludeLine, style: .spark, duration: 3.0, delaySeconds: 0.56) { [weak self] in
        guard let self else { return }
        let res = self.commitPrimaryTransition(PetStateTransitionRequest(targetIntent: target, source: .autonomousFastBrain, reason: decision.adapterName))
        guard res.accepted else { return }
        self.syncActiveWindowHostPostureIfNeeded(forIntent: target, animated: true)
        self.activeBehaviorRemainingSeconds = Self.isOneShotIntent(target) ? 0 : 10
        self.activeBehaviorTitle = Self.intentTitle(target)
      }
      routeDetail = "开场白预备 → 安全区稀缺高光舞「\(Self.intentTitle(target))」"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「\(Self.intentTitle(target))」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "pose.chin_rest_companion", "pose.martial_warmup", "pose.tsundere_mood":
      pendingFollowUpStages.removeAll()
      let posePool: [String]
      switch winner.actionId {
      case "pose.chin_rest_companion":
        posePool = [winner.intentId, NaiwaExpansionPoseCatalog.chinRestStand, NaiwaExpansionPoseCatalog.chinRestSquat, NaiwaExpansionPoseCatalog.chinRestProne, NaiwaExpansionPoseCatalog.cheekRest]
      case "pose.martial_warmup":
        posePool = [winner.intentId, NaiwaExpansionPoseCatalog.kungfu, NaiwaExpansionPoseCatalog.shadowBox, NaiwaExpansionPoseCatalog.highKick, NaiwaExpansionPoseCatalog.battleStance, NaiwaExpansionPoseCatalog.greenGloves]
      default:
        posePool = [winner.intentId, NaiwaExpansionPoseCatalog.armsCrossed, NaiwaExpansionPoseCatalog.fingerWag, NaiwaExpansionPoseCatalog.defiance]
      }
      let targetPose = pickPlayablePose(from: posePool) ?? "idle.front"
      guard targetPose != "idle.front" else { return nil }
      // Rich multi-stage story chains leveraging explicit 2-hop `pose.* -> idle.front -> authored enter` transitions!
      let formId = kernel.stateStore.profile.activeFormId
      if winner.actionId == "pose.martial_warmup" && affectState.energy >= 72 && affectState.mood >= 68 {
        if targetPose == NaiwaExpansionPoseCatalog.kungfu,
           NaiwaExpansionPoseCatalog.isPlayable(NaiwaExpansionPoseCatalog.highKick, in: kernel.packRegistry, formId: formId) {
          pendingFollowUpStages = [(intentId: NaiwaExpansionPoseCatalog.highKick, title: Self.intentTitle(NaiwaExpansionPoseCatalog.highKick), holdSeconds: 0, source: "功夫连招收尾飞踢")]
        } else if targetPose == NaiwaExpansionPoseCatalog.greenGloves,
                  NaiwaExpansionPoseCatalog.isPlayable(NaiwaExpansionPoseCatalog.shadowBox, in: kernel.packRegistry, formId: formId) {
          pendingFollowUpStages = [(intentId: NaiwaExpansionPoseCatalog.shadowBox, title: Self.intentTitle(NaiwaExpansionPoseCatalog.shadowBox), holdSeconds: 0, source: "绿拳套连拳组合")]
        }
      } else if winner.actionId == "pose.chin_rest_companion" && affectState.energy <= 42 && activeWindowHost == nil {
        let napHold = resolveUndisturbedSleepSeconds(isManualTrigger: false)
        pendingFollowUpStages = [(intentId: "sleep.prone", title: Self.intentTitle("sleep.prone"), holdSeconds: napHold, source: "放空发呆犯困打盹")]
      }
      _ = armExpansionPoseChoreographyIfNeeded(for: targetPose)
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: targetPose, source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else {
        pendingFollowUpStages.removeAll()
        return nil
      }
      syncActiveWindowHostPostureIfNeeded(forIntent: targetPose, animated: true)
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = Self.intentTitle(targetPose)
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      registry.memoryAdapter.recordWorking(
        kind: "recent_expansion_pose",
        title: "刚演绎「\(Self.intentTitle(targetPose))」",
        detail: "100 秒冷却，与发呆/散步自然穿插",
        ttlSeconds: 100,
        intensity: 0.85,
        nowMs: nowMs
      )
      memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
      routeDetail = "多阶段名场面演绎「\(Self.intentTitle(targetPose))」"
      appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「\(Self.intentTitle(targetPose))」(\(Int(round(winner.totalScore)))分)", detail: decision.summary)

    case "patrol.sequence":
      startPatrolSequence(
        source: "效用大脑（\(trigger)）",
        detailPrefix: "\(winner.label) \(Int(round(winner.totalScore)))分",
        emitOwnCausalTrace: false
      )
      routeDetail = "启动两段式来回巡逻（常步 \(rules.patrolWarmupSeconds)s → 拽步 \(rules.patrolStrutSeconds)s）"

    case "idle.front":
      let current = currentPrimaryIntent
      if activeWindowHost != nil && current == "idle.front" && affectState.boredom >= 20 {
        let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "sit.ledge", source: .autonomousFastBrain, reason: "窗顶自然落座"))
        guard res.accepted else { return nil }
        let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
        syncActiveWindowHostPostureIfNeeded(forIntent: "sit.ledge", animated: true)
        activeBehaviorRemainingSeconds = 18
        activeBehaviorTitle = Self.intentTitle("sit.ledge")
        secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
        sitThoughtSeconds = 0
        emitContextualThought(for: "sit.ledge", hostAppName: activeWindowHost?.ownerName)
        routeDetail = chain.isEmpty ? "窗顶托腮发呆（18s）" : "衔接：\(chain.joined(separator: " → "))"
        appendAudit(category: .autonomy, source: decision.adapterName, headline: "窗顶自主落座「窗沿托腮坐」", detail: decision.summary)
      } else {
        if current != "idle.front" {
          let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: decision.adapterName))
          let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
          syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
          routeDetail = chain.isEmpty ? "回到自然待机" : "衔接：\(chain.joined(separator: " → "))"
        } else {
          routeDetail = "保持自然待机"
        }
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
        secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
        appendAudit(category: .autonomy, source: decision.adapterName, headline: "效用选定「原地守候」", detail: decision.summary)
      }

    default:
      pendingFollowUpStages.removeAll()
      let safeIntent = NaiwaBrainActionWhitelist.sanitize(winner.intentId)
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: safeIntent, source: .autonomousFastBrain, reason: decision.adapterName))
      guard res.accepted else { return nil }
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      syncActiveWindowHostPostureIfNeeded(forIntent: safeIntent, animated: true)
      activeBehaviorRemainingSeconds = Self.isOneShotIntent(safeIntent) ? 0 : winner.recommendedHoldSeconds
      activeBehaviorTitle = (safeIntent == "idle.front") ? nil : winner.label
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      if safeIntent != "idle.front" {
        emitContextualThought(for: safeIntent, hostAppName: activeWindowHost?.ownerName)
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
    adapterTelemetries = registry.allAdapterTelemetries(nowMs: nowMs)
    return winner.actionId
  }

  /// Launches the unified 2-stage patrol flow:
  /// Stage 1: short steady `walk.normal` warmup (`patrolWarmupSeconds`)
  /// Stage 2: long back-and-forth `walk.strut` (`patrolStrutSeconds`, strictly longer than warmup!)
  /// Stage 3: smooth automatic brake & lookback to `idle.front`.
  public func startPatrolSequence(source: String, detailPrefix: String? = nil, emitOwnCausalTrace: Bool = true) {
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    let writeSource: PetStateWriteSource = (source.contains("自主") || source.contains("效用")) ? .autonomousFastBrain : .explicitMenu

    if let frame = floatingStage.primaryActorScreenFrame {
      if let bounds = floatingStage.patrolBoundsOverride {
        let mid = (bounds.minX + bounds.maxX) * 0.5
        floatingStage.setPrimaryFacing(left: frame.minX > mid)
      } else if let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main {
        floatingStage.setPrimaryFacing(left: frame.midX > screen.visibleFrame.midX)
      }
    }
    floatingStage.resetPatrolLegDistance()

    let previous = currentPrimaryIntent
    let warmup = rules.patrolWarmupSeconds
    let strut = max(rules.patrolStrutSeconds, warmup + 4)

    if previous == "walk.normal" || previous == "walk.strut" {
      let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.strut", source: writeSource, reason: source))
      guard res.accepted else { return }
      pendingFollowUpStages.removeAll()
      let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
      activeBehaviorTitle = "拽步来回走"
      activeBehaviorRemainingSeconds = strut
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      let extra = [detailPrefix, chain.isEmpty ? nil : "衔接：\(chain.joined(separator: " → "))"].compactMap { $0 }.joined(separator: "｜")
      appendAudit(
        category: source.contains("自主") || source.contains("效用") ? .autonomy : .interaction,
        source: source,
        headline: "\(Self.intentTitle(previous)) → 拽步来回走（\(strut)s）",
        detail: extra.isEmpty ? "主力拽步巡逻中，遇边界自动掉头" : extra
      )
      return
    }

    let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "walk.normal", source: writeSource, reason: source))
    guard res.accepted else { return }
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: "walk.normal", animated: true)
    let warmupHold = max(2, warmup)
    activeBehaviorTitle = "常步热身巡逻"
    activeBehaviorRemainingSeconds = warmupHold
    pendingFollowUpStages = [
      (intentId: "walk.strut", title: "臭屁拽步巡逻", holdSeconds: strut, source: source),
    ]
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    walkThoughtSeconds = 0
    emitContextualThought(for: "walk.normal", hostAppName: activeWindowHost?.ownerName)

    let summary = "两段式巡街：常步热身 \(warmupHold)s → 拽步巡逻 \(strut)s（\(spatialResolution.statusSummary)）"
    let extra = [detailPrefix, summary, chain.isEmpty ? nil : "衔接：\(chain.joined(separator: " → "))"].compactMap { $0 }.joined(separator: "｜")
    appendAudit(
      category: source.contains("自主") || source.contains("效用") ? .autonomy : .interaction,
      source: source,
      headline: "\(Self.intentTitle(previous)) → 启动两段式拽步巡街（\(warmupHold)s → \(strut)s）",
      detail: extra
    )
    if emitOwnCausalTrace {
      recordCausalTrace(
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

  /// Immediately runs one Utility AI brain decision (wired to the Console's "立即决策" button).
  public func triggerAutonomousDecisionNow(roll: Double? = nil) {
    if let roll {
      _ = performAutonomousDecision(trigger: "手动试跑", roll: roll)
    } else {
      _ = executeCognitionDecision(trigger: "手动试跑")
    }
  }

  /// Backward-compatible deterministic weighted decision entry point preserved for legacy tests.
  @discardableResult
  public func performAutonomousDecision(trigger: String, roll: Double) -> String? {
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

    let current = currentPrimaryIntent
    let rollStr = String(format: "%.2f", clampedRoll)
    let pct = Int(round(chosen.weight * 100))

    if chosen.intentId == "idle.front" {
      if current != "idle.front" {
        let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "idle.front", source: .autonomousFastBrain, reason: "自主大脑"))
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
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      return "idle.front"
    }

    if chosen.intentId == "patrol.sequence" {
      startPatrolSequence(source: "自主大脑（\(trigger)）", detailPrefix: "掷点 \(rollStr)（权重 \(pct)%）")
      return "patrol.sequence"
    }

    let nowMs = stateMachine.nowMs()
    pendingFollowUpStages.removeAll()
    if chosen.intentId == "emotion.grievance" {
      if memorySnapshot.hasActiveKind("recent_grievance")
        || stateMachine.stimulusField.snapshot(at: nowMs).agitationCooldownRemainingMs > 0 {
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
        secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
        return "idle.front"
      }
      let hold = chosen.holdSeconds > 0 ? chosen.holdSeconds : Int.random(in: 18...25)
      guard enterGrievanceScene(
        source: "自主大脑（\(trigger)）",
        writeSource: .autonomousFastBrain,
        entryBubble: "唔…有点委屈，肚皮抱紧自己…",
        holdSeconds: hold,
        nowMs: nowMs
      ) else { return nil }
      return chosen.intentId
    }
    if chosen.intentId == "sleep.prone" {
      let hold = chosen.holdSeconds > 0 ? chosen.holdSeconds : resolveUndisturbedSleepSeconds(isManualTrigger: false)
      guard enterSleepProneScene(
        source: "自主大脑（\(trigger)）",
        writeSource: .autonomousFastBrain,
        isManualTrigger: false,
        explicitHoldSeconds: hold,
        nowMs: nowMs
      ) else { return nil }
      return chosen.intentId
    }

    if chosen.intentId == "sit.ledge" {
      let sitRes = enterAutonomousWindowLedgeSit(
        source: "自主大脑（\(trigger)）",
        holdSeconds: max(14, chosen.holdSeconds),
        nowMs: nowMs
      )
      guard sitRes.accepted else { return nil }
      appendAudit(
        category: .autonomy,
        source: "自主大脑（\(trigger)）",
        headline: "\(Self.intentTitle(current)) → \(chosen.label)（\(activeBehaviorRemainingSeconds)s）",
        detail: "掷点 \(rollStr)（权重 \(pct)%）｜\(sitRes.routeDetail)"
      )
      return chosen.intentId
    }

    let res = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: chosen.intentId, source: .autonomousFastBrain, reason: "自主大脑"))
    guard res.accepted else { return nil }
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: chosen.intentId, animated: true)
    activeBehaviorRemainingSeconds = chosen.holdSeconds
    activeBehaviorTitle = chosen.label
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    emitContextualThought(for: chosen.intentId, hostAppName: activeWindowHost?.ownerName)

    let holdSuffix = chosen.holdSeconds > 0 ? "（\(chosen.holdSeconds)s）" : "（单遍自然回待机）"
    appendAudit(
      category: .autonomy,
      source: "自主大脑（\(trigger)）",
      headline: "\(Self.intentTitle(current)) → \(chosen.label)\(holdSuffix)",
      detail: "掷点 \(rollStr)（权重 \(pct)%）" + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
    )
    return chosen.intentId
  }

  // MARK: - Direct Manual State Trigger (Console / Right-Click Menu)

  private func cancelPickupShowcaseAndFall() {
    pickupShowcaseReleaseWorkItem?.cancel()
    pickupShowcaseReleaseWorkItem = nil
    isFallingFromPickup = false
    floatingStage.cancelActiveGravityFall()
    floatingStage.hideWindowDropLedgeIndicator()
    // Release any non-user-dragged `.midairLocked` (e.g. cancelled showcase hoist or freefall) so stateMachine never soft-locks!
    if stateMachine.phase.isMidairLocked && !isLiftedNow {
      let gen = stateMachine.releaseMidairLock(
        toIntent: currentPrimaryIntent,
        hasExitSegments: false,
        exitDurationMs: 0,
        nowMs: stateMachine.nowMs()
      )
      floatingStage.setPrimaryTransitionGeneration(gen)
    }
  }

  private func handleStageDeactivatedOrSuspended() {
    syncAudioSilenceContext()
    pickupShowcaseReleaseWorkItem?.cancel()
    pickupShowcaseReleaseWorkItem = nil
    isLiftedNow = false
    isFallingFromPickup = false
    cancelAllSceneChoreography(dismissQBE: false)
    if BasicDanceCatalog.performanceIDs.contains(currentPrimaryIntent) {
      exitPerformanceForReminder()
    }
    let gen = stateMachine.reconcileSteadyPhaseAfterStageReset(
      currentIntent: currentPrimaryIntent,
      nowMs: stateMachine.nowMs()
    )
    floatingStage.setPrimaryTransitionGeneration(gen)
  }

  public func canPlayPluginFeedbackAnimation(allowInterruptingRoutine: Bool = false) -> Bool {
    guard !isLiftedNow && !isFallingFromPickup && !isFocusProtectedNow &&
      !floatingStage.isPerformingParabolicJump && !stateMachine.phase.isLockedTransition &&
      isPluginFeedbackContextBlocked?() != true &&
      PetChoiceBubbleController.shared.activeCardKind == .none else { return false }
    if currentPrimaryIntent == "idle.front" { return true }
    guard allowInterruptingRoutine else { return false }
    if BasicDanceCatalog.isMusicalIntent(currentPrimaryIntent) { return false }
    return currentPrimaryIntent == "emotion.happy"
      || currentPrimaryIntent == "think.front"
      || currentPrimaryIntent == "walk.normal"
      || currentPrimaryIntent.hasPrefix("plugin.buffer.")
  }

  public func playPluginOneShotFeedback(
    _ intent: String,
    source: String,
    allowInterruptingRoutine: Bool = false,
    preludeBubble: String? = nil,
    suppressThought: Bool? = nil
  ) {
    guard canPlayPluginFeedbackAnimation(allowInterruptingRoutine: allowInterruptingRoutine) else {
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.18)
      return
    }
    if intent == "idle.front" {
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      return
    }
    if let preludeBubble, !preludeBubble.isEmpty, !isFocusProtectedNow {
      floatingStage.showPrimaryBubble(preludeBubble, style: .spark, duration: 2.8)
    }
    let effectiveSuppress = suppressThought ?? (intent.hasPrefix("plugin.") || preludeBubble != nil)
    triggerManualState(intent, source: source, suppressThought: effectiveSuppress)
  }

  /// Mild warm affect uplift when user entrusts cards into Naiwa's belly (capped cleanly).
  public func noteBufferSwallowNourishment(bellyCount: Int) {
    let nowMs = CoreClock.nowMs()
    var next = affectState
    next.mood = min(98, next.mood + (bellyCount <= 6 ? 2.5 : 1.0))
    next.affection = min(100, next.affection + 0.6)
    next.boredom = max(0, next.boredom - 3.0)
    affectState = next
    registry.memoryAdapter.syncPersistentAffection(next.affection)
    registry.memoryAdapter.recordWorking(
      kind: "buffer_belly",
      title: "肚皮里藏了 \(bellyCount) 张能量卡",
      detail: bellyCount >= 7 ? "肚皮有点撑，摇一摇就能吐回来" : "稳稳收在肚皮里保管中",
      ttlSeconds: 30,
      intensity: 0.6,
      nowMs: nowMs
    )
  }

  /// Gently hops desktop Naiwa over beside a target app window (e.g. Mini-Game board) when free and idle,
  /// or gives a playful jelly bounce in place if already nearby — never disrupting focus, midair, or perched states.
  public func hopNearScreenRect(_ targetRect: NSRect, source: String) {
    guard floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !isFocusProtectedNow,
          !floatingStage.isPerformingParabolicJump,
          !stateMachine.phase.isLockedTransition,
          currentPrimaryIntent == "idle.front",
          activeWindowHost == nil,
          activeSidePeekHost == nil,
          let currentFrame = floatingStage.primaryActorScreenFrame else {
      if floatingStage.isActive && !isFocusProtectedNow {
        floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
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
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.34)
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
      nowMs: stateMachine.nowMs()
    ) {
      lastInteractionSummary = "\(source) → 凑近窗边围观"
      floatingStage.performParabolicJump(plan: plan, showLandingDust: true) { [weak self] in
        self?.floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      }
    } else {
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.32)
    }
  }

  /// Pure geometric solver computing a visible desktop origin beside `windowFrame` that is
  /// mathematically guaranteed NOT to intersect `avoidingScreenRect` (e.g., the real crying frog ±110pt).
  public nonisolated static func computeNonOccludingMiniGameJumpOrigin(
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

    // Also include bottom/top window edges & the 4 screen corners as fallbacks for giant/full-width game windows!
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

  /// Hops desktop Naiwa beside the Mini-Game window to physically taunt & interact with the player
  /// while mathematically guaranteeing ZERO occlusion of `avoidingScreenRect` (the real crying frog)!
  public func hopNearMiniGameWindow(
    windowFrame: NSRect,
    avoidingScreenRect: NSRect?,
    tauntPoseIntent: String?,
    tauntLine: String?,
    source: String
  ) {
    guard floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !isFocusProtectedNow,
          !floatingStage.isPerformingParabolicJump,
          !stateMachine.phase.isLockedTransition,
          !BasicDanceCatalog.isMusicalIntent(currentPrimaryIntent),
          let currentFrame = floatingStage.primaryActorScreenFrame else {
      if floatingStage.isActive && !isFocusProtectedNow {
        floatingStage.triggerPrimaryJellyImpulse(strength: 0.28)
      }
      return
    }

    let screen = NSScreen.screens.first(where: { $0.frame.intersects(windowFrame) }) ?? NSScreen.main
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let placement = Self.computeNonOccludingMiniGameJumpOrigin(
      petSize: currentFrame.size,
      windowFrame: windowFrame,
      avoidingScreenRect: avoidingScreenRect,
      visibleFrame: visible
    )

    let performTauntAtSpot: @MainActor () -> Void = { [weak self] in
      guard let self, !self.isLiftedNow, !self.isFocusProtectedNow else { return }
      self.floatingStage.setPrimaryFacing(left: placement.faceLeft)
      let formId = self.kernel.stateStore.profile.activeFormId
      if let pose = tauntPoseIntent,
         NaiwaExpansionPoseCatalog.isPlayable(pose, in: self.kernel.packRegistry, formId: formId) {
        self.cancelAllSceneChoreography(dismissQBE: true)
        self.floatingStage.clearPrimaryOneShotChoreography()
        _ = self.armExpansionPoseChoreographyIfNeeded(for: pose, customEntryLine: tauntLine)
        let res = self.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: pose, source: .autonomousFastBrain, reason: source, applyRefractoryLock: false)
        )
        if res.accepted {
          self.activeBehaviorTitle = Self.intentTitle(pose)
          self.activeBehaviorRemainingSeconds = 0
          self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
          return
        }
      }
      self.floatingStage.triggerPrimaryJellyImpulse(strength: 0.32)
      if let tauntLine, !tauntLine.isEmpty {
        self.floatingStage.showPrimaryBubble(tauntLine, style: .speech, duration: 3.0)
      }
    }

    let currentOccludesFrog = avoidingScreenRect.map { currentFrame.intersects($0) } ?? false
    let dist = hypot(placement.origin.x - currentFrame.minX, placement.origin.y - currentFrame.minY)
    if !currentOccludesFrog && dist < 84.0 {
      performTauntAtSpot()
      return
    }

    // Release side-peek or walking states cleanly before hopping beside the game window
    if activeSidePeekHost != nil {
      clearSidePeekHost(restorePosition: false)
    }
    if activeWindowHost != nil || wasPerchedOnWindow {
      clearPinnedWindowHost()
      registry.activeSpatialAdapter.resetTracking()
      registry.memoryAdapter.recordWorking(
        kind: "window_detached_cooldown",
        title: "跳来小游戏旁吐槽",
        detail: "12 秒内留在游戏窗旁，不立刻吸回原窗顶",
        ttlSeconds: 12,
        intensity: 0.7,
        nowMs: stateMachine.nowMs()
      )
    }
    if currentPrimaryIntent != "idle.front" {
      _ = commitPrimaryTransition(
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
      nowMs: stateMachine.nowMs()
    ) {
      lastInteractionSummary = "\(source) → 跳到窗边不挡视野吐槽"
      floatingStage.performParabolicJump(plan: plan, showLandingDust: true) {
        performTauntAtSpot()
      }
    } else {
      floatingStage.setPrimaryActorOrigin(placement.origin, animated: true)
      performTauntAtSpot()
    }
  }

  public func triggerManualState(
    _ intentId: String, source: String = "观测台", holdSeconds: Int = 0, suppressThought: Bool = false
  ) {
    if BasicDanceCatalog.performanceIDs.contains(intentId),
       !BasicDanceCatalog.isPlayable(intentId, in: kernel.packRegistry, formId: kernel.stateStore.profile.activeFormId) {
      return
    }
    if intentId == "sit.ledge" {
      triggerWindowLedgeSit(source: source)
      return
    }
    if intentId == "peek.edge" {
      _ = triggerWindowSidePeek(
        source: source,
        writeSource: .explicitMenu,
        explicitHoldSeconds: holdSeconds > 0 ? holdSeconds : nil
      )
      return
    }
    if isSidePeekInTransit {
      cancelSidePeekTransit(clearOcclusion: true)
      if activeSidePeekHost != nil && currentPrimaryIntent != "peek.edge" {
        clearSidePeekHost(restorePosition: true)
      }
    }
    if activeSidePeekHost != nil && intentId != "idle.front" {
      clearSidePeekHost(restorePosition: true)
    }
    let nowMs = stateMachine.nowMs()
    pendingFollowUpStages.removeAll()
    cancelPickupShowcaseAndFall()
    if !floatingStage.isActive {
      floatingStage.setActive(true)
    }
    if intentId == "pickup.showcase" {
      triggerPhysicalPickupShowcase(source: source)
      return
    }
    if intentId == "emotion.grievance" {
      let hold = holdSeconds > 0 ? holdSeconds : Int.random(in: 18...25)
      _ = enterGrievanceScene(
        source: source,
        writeSource: .explicitMenu,
        entryBubble: "哼…戳这么多下，肚皮都快扁了…",
        holdSeconds: hold,
        nowMs: nowMs
      )
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }
    if intentId == "sleep.prone" {
      let hold = holdSeconds > 0 ? holdSeconds : resolveUndisturbedSleepSeconds(isManualTrigger: true)
      _ = enterSleepProneScene(
        source: source,
        writeSource: .explicitMenu,
        isManualTrigger: true,
        explicitHoldSeconds: hold,
        nowMs: nowMs
      )
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    let previous = currentPrimaryIntent
    cancelAllSceneChoreography(dismissQBE: true)
    floatingStage.clearPrimaryOneShotChoreography()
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
      if armedPoseChoreo { floatingStage.clearPrimaryOneShotChoreography() }
      return
    }

    if intentId == "idle.front" {
      registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
      stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
    }
    if intentId == "run.sprint" {
      isSprintPreviewActive = true
      floatingStage.setPrimarySprintMode(active: true, speedMultiplier: 1.0, leanDegrees: 0.0)
    } else {
      stopSprintModeIfActive()
    }
    if intentId == "walk.normal" || intentId == "walk.strut" || intentId == "run.sprint" || intentId == "action.rain_walk" {
      floatingStage.resetPatrolLegDistance()
      walkThoughtSeconds = 0
    }

    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: intentId, animated: true)

    if isRegisteredOneShotIntent(intentId) {
      // Let `handleOneShotSequenceFinished` settle cleanly back to idle right after the final authored frame!
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = Self.intentTitle(intentId)
    } else if holdSeconds > 0 && intentId != "idle.front" {
      activeBehaviorRemainingSeconds = holdSeconds
      activeBehaviorTitle = Self.intentTitle(intentId)
    } else if intentId == "walk.normal" {
      // Natural full-screen angled stroll arc: 3s authored Enter -> ~15s full-screen diagonal roaming (with left↔right portal wrap) -> Exit back to idle.
      activeBehaviorRemainingSeconds = 15
      activeBehaviorTitle = Self.intentTitle(intentId)
    } else if intentId == "walk.strut" {
      // 60fps Jerry-swagger high-knee strut arc: 3s authored Enter -> ~12s full-screen swagger patrol -> 2.7s authored brake & lookback to idle.
      activeBehaviorRemainingSeconds = 12
      activeBehaviorTitle = Self.intentTitle(intentId)
    } else if intentId == "dance.hip" {
      // 60fps deadpan-face hip-bump dance arc: 3s authored Enter -> ~10s rhythmic loop -> 2.4s smooth return to idle.
      activeBehaviorRemainingSeconds = 10
      activeBehaviorTitle = Self.intentTitle(intentId)
    } else {
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = (intentId == "idle.front") ? nil : Self.intentTitle(intentId)
    }
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    if !suppressThought && !armedPoseChoreo && intentId != "idle.front" && intentId != "pickup.showcase" {
      if intentId == BasicDanceCatalog.water {
        armedWaterHoldingCueGeneration = stateMachine.transitionGeneration
      } else {
        emitContextualThought(for: intentId, hostAppName: activeWindowHost?.ownerName)
        // Schedule a lively mid-dance inner monologue so 10–29s music dances stay expressive throughout!
        if BasicDanceCatalog.titles[intentId] != nil && !isFocusProtectedNow {
          let gen = qbeSceneGeneration
          scheduleBeatCue(delaySeconds: 6.5, expectedIntent: intentId, generation: gen) { [weak self] in
            guard let self,
                  self.currentPrimaryIntent == intentId,
                  !self.isLiftedNow,
                  !self.isFocusProtectedNow,
                  self.stateMachine.activeQBESceneKey == nil else { return }
            let midLines = [
              "副歌到啦！跟着节拍再加点劲♪",
              "这卡点是不是帅呆了…快偷偷夸我两句♪",
              "别停别停，脚丫自己踩着鼓点呢♪",
              "表面稳如老狗，其实全场节拍都在我手里♪",
            ]
            let line = midLines[self.thoughtCycleIndex % midLines.count]
            self.thoughtCycleIndex += 1
            self.floatingStage.showPrimaryThought(line, mood: .music, duration: 3.8)
          }
        }
      }
    }

    appendAudit(
      category: .routing,
      source: source,
      headline: "\(Self.intentTitle(previous)) → \(Self.intentTitle(intentId))",
      detail: chain.isEmpty ? "已在目标态或直接切换" : "衔接：\(chain.joined(separator: " → "))"
    )
    recordCausalTrace(
      category: .interaction,
      source: source,
      headline: "手动切换：\(Self.intentTitle(previous)) → \(Self.intentTitle(intentId))",
      humanSummary: chain.isEmpty ? "直接进入目标姿态" : "自动衔接：\(chain.joined(separator: " → "))",
      steps: [
        CausalTraceStep(stage: "指令来源", headline: source, detail: "目标动作：\(Self.intentTitle(intentId))"),
        CausalTraceStep(stage: "具身路由", headline: Self.intentTitle(intentId), detail: chain.isEmpty ? "无需中间段" : chain.joined(separator: " → ")),
      ]
    )
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  private func reportOneShotSequenceFinished(_ finishedIntent: String, generation: UInt64) {
    guard generation == stateMachine.transitionGeneration, currentPrimaryIntent == finishedIntent,
          let view = floatingStage.primaryActorPanel?.petView else { return }
    var wasReminderDance = false
    if let playback = activeReminderDance, isPlayingReminderDance(playback) {
      playback.completed = true
      wasReminderDance = true
    }
    if finishedIntent == BasicDanceCatalog.water {
      armedWaterHoldingCueGeneration = nil
      floatingStage.dismissPrimaryBubble(owner: Self.waterHoldingBubbleOwner)
    }
    if finishedIntent.hasPrefix("plugin.") {
      onPluginOneShotEnded?(finishedIntent)
    }
    // Record completion on the final rendered frame. Defer the pose change until after the render tick.
    let revision = view.posePlaybackRevision
    DispatchQueue.main.async { [weak self, weak view] in
      guard let self, let view, self.floatingStage.primaryActorPanel?.petView === view,
            view.posePlaybackRevision == revision else { return }
      self.handleOneShotSequenceFinished(finishedIntent, generation: generation, suppressSettleBubble: wasReminderDance)
    }
  }

  private func handleOneShotSequenceFinished(
    _ finishedIntent: String,
    generation: UInt64,
    suppressSettleBubble: Bool = false
  ) {
    guard generation == stateMachine.transitionGeneration, !isLiftedNow,
          currentPrimaryIntent == finishedIntent,
          isRegisteredOneShotIntent(finishedIntent) else {
      return
    }
    let nowMs = stateMachine.nowMs()
    if !pendingFollowUpStages.isEmpty {
      let next = pendingFollowUpStages.removeFirst()
      cancelAllSceneChoreography(dismissQBE: true)
      let prelude = preludeLineForFollowUp(intentId: next.intentId, source: next.source)
      let preludeDelay: TimeInterval = (next.intentId == "sleep.prone" || next.intentId == "sit.ledge") ? 0.48 : 0.58
      schedulePerformanceWithPrelude(
        preludeLine: prelude.text,
        style: prelude.style,
        duration: 2.9,
        delaySeconds: preludeDelay
      ) { [weak self] in
        guard let self else { return }
        let launchNowMs = self.stateMachine.nowMs()
        if next.intentId == "sleep.prone" {
          _ = self.enterSleepProneScene(
            source: next.source,
            writeSource: .feeding,
            isManualTrigger: true,
            explicitHoldSeconds: next.holdSeconds,
            suppressEntryThoughts: true,
            nowMs: launchNowMs
          )
          self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
          self.refreshAllPlaneSnapshots(nowMs: launchNowMs, applySpatialMovement: false)
          return
        }
        if next.intentId == "walk.normal" || next.intentId == "walk.strut" || next.intentId == "action.rain_walk" {
          self.floatingStage.resetPatrolLegDistance()
        }
        if next.intentId.hasPrefix("pose.") {
          _ = self.armExpansionPoseChoreographyIfNeeded(for: next.intentId, customEntryLine: prelude.text)
        }
        let res = self.commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: next.intentId, source: .feeding, reason: next.source, applyRefractoryLock: false)
        )
        if res.accepted {
          self.syncActiveWindowHostPostureIfNeeded(forIntent: next.intentId, animated: true)
          self.activeBehaviorTitle = next.title
          self.activeBehaviorRemainingSeconds = self.isRegisteredOneShotIntent(next.intentId) ? 0 : next.holdSeconds
          self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
          self.refreshAllPlaneSnapshots(nowMs: launchNowMs, applySpatialMovement: false)
        }
      }
      return
    }
    let script = stateMachine.scriptRegistry.script(for: finishedIntent)
    let exitPolicy = script.naturalExitPolicy
    if let memKind = exitPolicy.workingMemoryKind,
       let memTitle = exitPolicy.workingMemoryTitle,
       let memDetail = exitPolicy.workingMemoryDetail {
      registry.memoryAdapter.recordWorking(
        kind: memKind,
        title: memTitle,
        detail: memDetail,
        ttlSeconds: exitPolicy.workingMemoryTTL,
        intensity: 0.85,
        nowMs: nowMs
      )
    }
    if finishedIntent == "action.rain_walk" {
      affectState = registry.affectAdapter.apply(event: .patrolCompleted, world: worldState, nowMs: nowMs)
    } else if finishedIntent == "emotion.laugh" || BasicDanceCatalog.titles[finishedIntent] != nil {
      affectState = registry.affectAdapter.apply(event: .danceCompleted, world: worldState, nowMs: nowMs)
    }
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = nil
    cancelAllSceneChoreography(dismissQBE: true)
    _ = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: .oneShotNaturalReturn,
        reason: "完整演绎自然回待机",
        isNaturalCompletionReturn: true,
        applyRefractoryLock: false
      )
    )
    syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
    if !suppressSettleBubble,
       !isFocusProtectedNow,
       stateMachine.activeQBESceneKey == nil,
       let tone = exitPolicy.bubbleTone,
       !exitPolicy.settleLines.isEmpty {
      let line = exitPolicy.settleLines[thoughtCycleIndex % exitPolicy.settleLines.count]
      thoughtCycleIndex += 1
      showScriptBubble(line, tone: tone, intentHint: finishedIntent, duration: 3.8)
    }
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  private func handlePointerStartleMicroReaction() {
    let calmStartleEligible = (currentPrimaryIntent == "idle.front" || currentPrimaryIntent == "sit.ledge" || currentPrimaryIntent == "walk.normal")
    guard !isLiftedNow,
          !isFallingFromPickup,
          !isSidePeekInTransit,
          !floatingStage.isPerformingAnyMidairPhysics,
          !floatingStage.isQuickBeatEventActive,
          !stateMachine.phase.isLockedTransition,
          activeBlockReason == nil,
          calmStartleEligible else { return }
    let nowMs = CoreClock.nowMs()
    if currentPrimaryIntent == "idle.front" {
      floatingStage.setPrimaryLivingEmotion("curious")
    }
    // Keep startle spark crisp & non-spammy (>= 25s cooldown), escalating into defensive martial poses when idle!
    if nowMs - lastStartleBubbleMs >= 25_000 {
      lastStartleBubbleMs = nowMs
      if currentPrimaryIntent == "idle.front",
         affectState.energy >= 45,
         !memorySnapshot.hasActiveKind("recent_startle_pose") {
        registry.memoryAdapter.recordWorking(
          kind: "recent_startle_pose",
          title: "刚被突然吓出条件反射防守姿态",
          detail: "65 秒冷却，保留惊喜感",
          ttlSeconds: 65,
          intensity: 0.9,
          nowMs: nowMs
        )
        memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
        let defensivePool = [
          NaiwaExpansionPoseCatalog.battleStance,
          NaiwaExpansionPoseCatalog.kungfu,
          NaiwaExpansionPoseCatalog.defiance,
        ]
        if let posed = launchExpansionPoseReaction(
          from: defensivePool,
          source: "受惊防守反射",
          writeSource: .autonomousTimer,
          customEntryLine: "哇吓我一跳！条件反射进入防卫姿态！",
          nowMs: nowMs
        ) {
          NativeAudioPlayer.shared.playFoley(.gasp, nowMs: nowMs)
          lastInteractionSummary = "鼠标突袭 → \(Self.intentTitle(posed))"
          return
        }
      }
      let msg = (currentPrimaryIntent == "sit.ledge") ? "哇，差点从窗沿滑下去！" : "哇，吓我一跳！"
      floatingStage.showPrimaryBubble(msg, style: .spark, duration: 2.0)
    }
  }

  /// Generates a lively, context-aware Thought Cloud reflecting what Naiwa is actually thinking
  /// during every motion (`sit.ledge`, `action.rain_walk`, `emotion.happy`, `emotion.laugh`, `idle.front`).
  public func emitContextualThought(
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

    case NaiwaExpansionPoseCatalog.chinRestStand:
      pool = ["托着下巴认真思考一下…这事儿表面简单，实则另有隐情…", "等一下，让我先理一理头绪…"]
    case NaiwaExpansionPoseCatalog.chinRestSquat:
      pool = ["噗通蹲好捧着腮帮陪你，你认真干活的样子其实挺有意思的…", "换个蹲姿悄悄看你，绝不乱说话…"]
    case NaiwaExpansionPoseCatalog.chinRestProne:
      pool = ["干脆趴下来当一只咸鱼奶蛙，双脚晃呀晃…", "趴着放空十秒钟，世界都温柔了一点…"]
    case NaiwaExpansionPoseCatalog.cheekRest:
      pool = ["诶？你刚刚是不是在看我？那我就乖乖歪头陪你呆一会儿～", "留下的都是喜欢我的对吧～"]
    case NaiwaExpansionPoseCatalog.kungfu:
      pool = ["别动！看我祖传功夫马步起手式——哈！", "上掌下拳气沉丹田，功夫奶蛙可不是吹的！"]
    case NaiwaExpansionPoseCatalog.battleStance:
      pool = ["双拳护胸！别以为我圆滚滚的就好欺负！", "进入战斗警戒姿态！有本事再戳一下试试？"]
    case NaiwaExpansionPoseCatalog.highKick:
      pool = ["哈呀——！接我一记绝世功夫飞踢！", "看脚！把今天的烦心事一脚踢出屏幕！"]
    case NaiwaExpansionPoseCatalog.shadowBox:
      pool = ["左直拳！右勾拳！把今天的 Bug 全当空气沙袋打飞！", "手痒了，原地热身打套空气拳！"]
    case NaiwaExpansionPoseCatalog.greenGloves:
      pool = ["亮出限定亮绿拳击手套！砰砰碰拳，桌面拳王正式登场！", "淡定脸戴手套，气场直接拉满！"]
    case NaiwaExpansionPoseCatalog.defiance:
      pool = ["以下犯上警告！今天这片桌面到底听谁的，你自己心里清楚…", "招牌双指一上一下，冷漠审视你三秒！"]
    case NaiwaExpansionPoseCatalog.fingerWag:
      pool = ["你没资格管！本蛙想干嘛就干嘛！", "摇摇食指表示否定——这件事按我说的算！"]
    case NaiwaExpansionPoseCatalog.armsCrossed:
      pool = ["哼，双臂抱紧宣布开始生闷气！除非给小零食…", "上眼皮下压 50%，现在哄我还来得及…"]

    default:
      pool = [affectState.innerMonologue]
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
    floatingStage.showPrimaryThought(line, mood: mood, duration: duration)
  }

  private func feedingAftertasteThought(
    for snack: SnackKind,
    reactionKind: FeedingReactionKind
  ) -> (line: String, mood: PetThoughtMood) {
    let pick: ([String]) -> String = { [self] lines in
      let line = lines[self.thoughtCycleIndex % lines.count]
      self.thoughtCycleIndex += 1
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

  private func resolveThoughtMood(for intentId: String) -> PetThoughtMood {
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

  public static func isOneShotIntent(_ intentId: String) -> Bool {
    if BasicDanceCatalog.performanceIDs.contains(intentId) { return true }
    if intentId.hasPrefix("eat.") { return true }
    if intentId.hasPrefix("pose.") { return true }
    if intentId == "plugin.buffer.swallow" || intentId == "plugin.buffer.spit" { return true }
    switch intentId {
    case "emotion.happy", "emotion.shy", "emotion.laugh", "emotion.calm_heal", "pickup.showcase", "fidget.wink", "action.rain_walk", "jump.land":
      return true
    default:
      return false
    }
  }

  private func isRegisteredOneShotIntent(_ intentId: String) -> Bool {
    stateMachine.scriptRegistry.script(for: intentId).playbackKind == .oneShot || Self.isOneShotIntent(intentId)
  }

  // MARK: - Layer 3 Unified P0–P3 Transition Arbiter & 4-Layer Direct Interaction Engine

  private struct TransitionCommitResult {
    let accepted: Bool
    let generation: UInt64
    let composed: ComposedActorState?
    let verdict: PetArbitrationVerdict
  }

  /// Syncs any explicit `floatingStage.testingLifecyclePhaseOverride` into `stateMachine` for deterministic unit tests,
  /// and restores steady-state phase automatically once the test clears the override back to `nil`.
  private func syncTestLifecycleOverrideIfNeeded() {
    if let override = floatingStage.testingLifecyclePhaseOverride {
      appliedTestingPhaseOverride = override
      stateMachine.setLifecyclePhaseForTesting(override)
    } else if appliedTestingPhaseOverride != nil {
      appliedTestingPhaseOverride = nil
      let cur = currentPrimaryIntent
      stateMachine.setLifecyclePhaseForTesting(cur == "idle.front" ? .resting : .performing(intent: cur))
    }
  }

  /// Authoritative single choke-point through which ALL P0–P3 state transitions pass.
  /// No caller should mutate `kernel.transitionPrimaryActor` directly without passing through `stateMachine`.
  private func commitPrimaryTransition(
    _ request: PetStateTransitionRequest,
    beforeKernelTransition: (() -> Void)? = nil
  ) -> TransitionCommitResult {
    syncTestLifecycleOverrideIfNeeded()
    let nowMs = stateMachine.nowMs()
    let previousIntent = currentPrimaryIntent
    let verdict = stateMachine.arbitrateTransition(
      request,
      hasAuthoredTransitionSegments: false,
      transitionDurationMs: 0,
      nowMs: nowMs
    )
    switch verdict {
    case .accept(let generation, let dismissedQBE):
      if armedWaterHoldingCueGeneration != nil || previousIntent == BasicDanceCatalog.water {
        armedWaterHoldingCueGeneration = nil
        floatingStage.dismissPrimaryBubble(owner: Self.waterHoldingBubbleOwner)
      }
      let activeFormId = kernel.stateStore.profile.activeFormId
      let targetHasDeclaredAudio = kernel.packRegistry.resolvePerformance(
        intentId: request.targetIntent,
        forFormId: activeFormId,
        audioAllowed: true
      )?.resolvedAudioURL != nil
      userTriggeredPerformanceIntent = request.priority == .p1ExplicitUser ? request.targetIntent : nil
      NativeAudioPlayer.shared.explicitUserAudioIntent =
        (request.priority == .p1ExplicitUser && targetHasDeclaredAudio)
          ? request.targetIntent
          : nil
      if dismissedQBE {
        floatingStage.dismissPrimaryQuickBeatEvent()
      }
      floatingStage.setPrimaryTransitionGeneration(generation)
      beforeKernelTransition?()
      // Action + audio are an indivisible unit declared by the active pack:
      // always sync the single authoritative silence context before mounting any pose with audio,
      // and resolve audio unconditionally so NativeAudioPlayer enforces mute / volume / hidden stage / silent / focus.
      if targetHasDeclaredAudio { syncAudioSilenceContext() }
      let composed = kernel.transitionPrimaryActor(
        toIntent: request.targetIntent,
        reason: request.reason,
        audioAllowed: true
      )
      if waitsForTransitionQueueBeforeCountdown && !request.locksMidair && floatingStage.testingLifecyclePhaseOverride == nil {
        let remMs = floatingStage.primaryRemainingTransitionMs
        stateMachine.syncCommittedTransitionPlayback(
          generation: generation,
          previousIntent: previousIntent,
          hasAuthoredTransitionSegments: remMs > 0,
          transitionDurationMs: remMs
        )
      }
      return TransitionCommitResult(accepted: true, generation: generation, composed: composed, verdict: verdict)

    case .bufferedForExitTail(let remainingMs, let reason):
      lastInteractionSummary = "退场尾段防吃键缓冲（剩 \(remainingMs)ms）"
      appendAudit(
        category: .interaction,
        source: "优先级仲裁(\(request.priority.shortTag))",
        headline: "退场尾段单槽缓冲「\(Self.intentTitle(request.targetIntent))」",
        detail: reason
      )
      return TransitionCommitResult(accepted: false, generation: stateMachine.transitionGeneration, composed: nil, verdict: verdict)

    case .degradeIdempotent(let jelly, let reason):
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      appendAudit(
        category: .blocked,
        source: "优先级仲裁(\(request.priority.shortTag))",
        headline: "同态幂等免重播（\(Self.intentTitle(request.targetIntent))）",
        detail: reason
      )
      return TransitionCommitResult(accepted: false, generation: stateMachine.transitionGeneration, composed: nil, verdict: verdict)

    case .reject(let reason):
      appendAudit(
        category: .blocked,
        source: "优先级仲裁(\(request.priority.shortTag))",
        headline: "仲裁拦截「\(Self.intentTitle(request.targetIntent))」",
        detail: reason
      )
      return TransitionCommitResult(accepted: false, generation: stateMachine.transitionGeneration, composed: nil, verdict: verdict)
    }
  }

  /// Axiom 1: 0ms instant left-click handler — ZERO double-click wait timer, ZERO hidden body-zone split.
  public func handleActorTap(clickCount: Int, zone: PetBodyZone = .head) {
    _ = clickCount
    _ = zone
    handlePoke()
  }

  /// Compatibility entry point forwarding directly to 0ms `handlePoke()`.
  public func executeSingleClickAction(zone: PetBodyZone = .head) {
    _ = zone
    handlePoke()
  }

  /// Layer 1 -> Layer 4 unified 0ms left-click physical Poke.
  public func handlePoke() {
    lastReminderTouchAt = Date()
    if isFallingFromPickup || floatingStage.isPerformingAnyMidairPhysics || isLiftedNow { return }
    let nowMs = stateMachine.nowMs()
    syncTestLifecycleOverrideIfNeeded()

    switch rules.singleClickAction {
    case .disabled:
      lastInteractionSummary = "左键轻戳已忽略（规则关闭）"
      appendAudit(category: .blocked, source: "左键轻戳", headline: "忽略轻戳", detail: "规则配置为「关闭」")
      return
    case .idle:
      let previous = currentPrimaryIntent
      let res = commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: "idle.front",
          source: .directPoke,
          priority: .p1ExplicitUser,
          reason: "左键回待机",
          applyRefractoryLock: false
        ),
        beforeKernelTransition: { [weak self] in
          self?.pendingFollowUpStages.removeAll()
          self?.cancelAllSceneChoreography(dismissQBE: true)
          self?.floatingStage.clearPrimaryOneShotChoreography()
        }
      )
      guard res.accepted else { return }
      stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
      registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
      syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = nil
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
      floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
      floatingStage.showPrimaryBubble("收到，站好～", duration: 1.7)
      lastInteractionSummary = "轻戳 → 回待机"
      appendAudit(category: .interaction, source: "左键轻戳", headline: "打断 \(Self.intentTitle(previous)) → 松弛待机", detail: "按规则配置直接回待机")
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    case .think:
      break
    }

    // Graceful 2nd-poke escape hatch for long 10–29s music performances so the user can always pause cleanly.
    if BasicDanceCatalog.titles[currentPrimaryIntent] != nil,
       stateMachine.phase == .performing(intent: currentPrimaryIntent),
       stateMachine.inStatePokeResponseCount >= 1 {
      NativeAudioPlayer.shared.playFoley(.poke, nowMs: nowMs)
      stopActivePerformance(source: "轻戳收舞", bubble: "行吧先收势，等你忙完再跳～")
      return
    }

    // Post-swallow belly-poke easter egg (only when idle or mid-happy/buffer reaction, never stealing dance/sleep/grievance).
    if (currentPrimaryIntent == "idle.front" || currentPrimaryIntent == "emotion.happy" || currentPrimaryIntent.hasPrefix("plugin.buffer.")),
       onRecentPluginPokeIntercept?() == true {
      NativeAudioPlayer.shared.playFoley(.poke, nowMs: nowMs)
      lastInteractionSummary = "刚吞完卡被戳肚皮"
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
      return
    }

    let directive = stateMachine.handleDirectInput(
      .poke,
      isInHeadPetChoreography: floatingStage.isPrimaryInAnyChoreography,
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
        let line: String
        switch counterPose {
        case NaiwaExpansionPoseCatalog.defiance: line = "以下犯上！今天这桌面听我的！"
        case NaiwaExpansionPoseCatalog.fingerWag: line = "你没资格管！不准再戳了！"
        case NaiwaExpansionPoseCatalog.armsCrossed: line = "哼！抱臂生闷气中，别碰我！"
        case NaiwaExpansionPoseCatalog.kungfu: line = "别戳了！看我功夫马步起手式——哈！"
        case NaiwaExpansionPoseCatalog.highKick: line = "哈呀——！接我一记功夫飞踢！"
        case NaiwaExpansionPoseCatalog.shadowBox: line = "看我左右直拳打空气警告你！"
        case NaiwaExpansionPoseCatalog.greenGloves: line = "亮出绿色拳击手套砰砰两下！还敢戳吗！"
        default: line = "双拳护胸！别逼我出手啊…我练过的！"
        }
        cancelAllSceneChoreography(dismissQBE: true)
        floatingStage.clearPrimaryOneShotChoreography()
        _ = armExpansionPoseChoreographyIfNeeded(for: counterPose, customEntryLine: line)
        let res = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: counterPose, source: .directPoke, reason: "连戳反击", applyRefractoryLock: true)
        )
        if res.accepted {
          syncActiveWindowHostPostureIfNeeded(forIntent: counterPose, animated: true)
          activeBehaviorRemainingSeconds = 0
          activeBehaviorTitle = Self.intentTitle(counterPose)
          secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
        }
        refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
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
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Layer 1 -> Layer 4 unified whole-body hover back-and-forth PetRub (soothe / pet / tickle).
  public func handlePetRubGesture(reversals: Int = 3, totalTravelPt: Double = 80.0) {
    if isFallingFromPickup || floatingStage.isPerformingAnyMidairPhysics || isLiftedNow { return }
    let nowMs = stateMachine.nowMs()
    syncTestLifecycleOverrideIfNeeded()

    let directive = stateMachine.handleDirectInput(
      .petRub(reversals: max(1, reversals), totalTravelPt: max(1.0, totalTravelPt)),
      isInHeadPetChoreography: floatingStage.isPrimaryInAnyChoreography,
      nowMs: nowMs
    )
    // Rotate warm affectionate poses (`cheek_rest` / `chin_rest_squat`) on every 3rd idle rub
    // while keeping the signature tsundere head-pet dodge intact on 1st & 2nd rubs!
    if currentPrimaryIntent == "idle.front",
       case .transition(let out, _, _, _) = directive,
       out.armsHeadPetChoreography {
      petRubPoseRotationCount += 1
      if petRubPoseRotationCount % 3 == 0 {
        NativeAudioPlayer.shared.playFoley(.rubWarm, nowMs: nowMs)
        if let poseId = launchExpansionPoseReaction(
          from: [NaiwaExpansionPoseCatalog.cheekRest, NaiwaExpansionPoseCatalog.chinRestSquat],
          source: "顺毛贴贴",
          writeSource: .directPetRub,
          customEntryLine: "唔…手心暖暖的，那就乖乖歪头给你多贴一会儿～",
          applyRefractoryLock: true,
          nowMs: nowMs
        ) {
          affectState = registry.affectAdapter.apply(
            event: .slowBrainImpulse(moodDelta: 6, affectionDelta: 4, innerMonologue: "被顺毛揉得软乎乎的"),
            world: worldState,
            nowMs: nowMs
          )
          registry.memoryAdapter.syncPersistentAffection(affectState.affection)
          lastInteractionSummary = "来回轻抚 → \(Self.intentTitle(poseId))"
          refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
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
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// Deprecated alias kept strictly for external callers; routes identically into whole-body `handlePetRubGesture`.
  public func handleHeadRubGesture() {
    handlePetRubGesture(reversals: 3, totalTravelPt: 80.0)
  }

  /// Explicit P1 handler when user clicks a pill on an active Pure-Clay QBE card.
  private func handleQuickBeatOptionSelection(sceneKey: String, optionId: String) {
    let nowMs = stateMachine.nowMs()
    syncTestLifecycleOverrideIfNeeded()
    let directive = stateMachine.handleDirectInput(
      .explicitChoice(.quickBeatOption(sceneKey: sceneKey, optionId: optionId)),
      isInHeadPetChoreography: floatingStage.isPrimaryInAnyChoreography,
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
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  /// View -> Layer 3 callback fired when the final Exit clip frame settles into `idle.front`.
  /// Automatically pops and replays any single-slot input captured during the final ~350ms exit tail!
  private func handleAuthoritativeExitCompleted(generation: UInt64, targetIntent: String) {
    if targetIntent == "idle.front", let peekHost = activeSidePeekHost {
      finishSidePeekReturnToRestingSpot(peekHost)
    }
    let nowMs = stateMachine.nowMs()
    guard let flushed = stateMachine.reportExitSegmentCompleted(
      generation: generation,
      targetIntent: targetIntent,
      nowMs: nowMs
    ) else {
      return
    }
    appendAudit(
      category: .interaction,
      source: "退场尾段防吃键缓冲",
      headline: "退场完成，自动衔接缓冲输入",
      detail: "捕获于退场尾段 \(flushed.remainingExitMsAtCapture)ms，现已无损执行"
    )
    switch flushed.input {
    case .poke:
      handlePoke()
    case .petRub(let reversals, let travel):
      handlePetRubGesture(reversals: reversals, totalTravelPt: travel)
    case .explicitChoice(.manualIntent(let intentId, let holdSeconds)):
      triggerManualState(intentId, source: "退场缓冲衔接", holdSeconds: holdSeconds ?? 0)
    case .explicitChoice(.quickBeatOption(let sceneKey, let optionId)):
      handleQuickBeatOptionSelection(sceneKey: sceneKey, optionId: optionId)
    case .liftDragStart, .liftDragEnd:
      break
    }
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
        floatingStage.dismissPrimaryQuickBeatEvent()
      }
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      if energyDelta != 0 {
        let nextE = min(100.0, max(0.0, affectState.energy + energyDelta))
        affectState = registry.affectAdapter.setDrive(.energy, to: nextE, world: worldState, nowMs: nowMs)
      }
      if moodDelta != 0 || affectionDelta != 0 {
        affectState = registry.affectAdapter.apply(
          event: .slowBrainImpulse(moodDelta: moodDelta, affectionDelta: affectionDelta, innerMonologue: line),
          world: worldState,
          nowMs: nowMs
        )
        registry.memoryAdapter.syncPersistentAffection(affectState.affection)
      }
      if holdExt > 0 {
        activeBehaviorRemainingSeconds = min(maxHold, max(10, activeBehaviorRemainingSeconds + holdExt))
      }
      if let hint = livingEmotionHint, currentPrimaryIntent == "idle.front" {
        activeLivingEmotionKey = hint
        floatingStage.setPrimaryLivingEmotion(hint)
      }
      if let tone = bubbleTone, let text = line, !text.isEmpty {
        showScriptBubble(text, tone: tone, intentHint: currentPrimaryIntent, duration: tone == .thought ? 3.2 : 2.6)
      }
      lastInteractionSummary = auditHeadline
      appendAudit(category: .interaction, source: sourceLabel, headline: auditHeadline, detail: line ?? "软泥轻触微弹")

    case .tactileAndPulseQBE(let jelly, let sceneKey, let reason):
      // Axiom 2 Single-Source QBE Contract: zero hidden body logic while QBE card is lit!
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      floatingStage.pulsePrimaryQuickBeatCardHighlight()
      lastInteractionSummary = "QBE 明牌亮起中 · 轻戳微弹并微亮提示卡片"
      appendAudit(category: .interaction, source: sourceLabel, headline: "身体轻戳提示明牌 QBE（\(sceneKey)）", detail: reason)

    case .transition(let outcome, let priority, let writeSource, let dismissesQBE):
      let previous = currentPrimaryIntent
      if outcome.targetIntent == "emotion.grievance" {
        if outcome.jellyStrength > 0.01 {
          floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(outcome.jellyStrength))
        }
        registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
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

      let res = commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: outcome.targetIntent,
          source: writeSource,
          priority: priority,
          reason: outcome.reason,
          applyRefractoryLock: outcome.targetIntent != "idle.front"
        ),
        beforeKernelTransition: { [weak self] in
          guard let self else { return }
          self.pendingFollowUpStages.removeAll()
          self.stopSprintModeIfActive()
          self.cancelAllSceneChoreography(dismissQBE: dismissesQBE)
          if outcome.armsHeadPetChoreography {
            self.armHeadPetChoreography(generation: self.qbeSceneGeneration)
          } else {
            self.floatingStage.clearPrimaryOneShotChoreography()
          }
        }
      )
      guard res.accepted else { return }

      if outcome.jellyStrength > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(outcome.jellyStrength))
      }
      if outcome.energyDelta != 0 {
        let nextE = min(100.0, max(0.0, affectState.energy + outcome.energyDelta))
        affectState = registry.affectAdapter.setDrive(.energy, to: nextE, world: worldState, nowMs: nowMs)
      }
      if outcome.moodDelta != 0 || outcome.affectionDelta != 0 {
        affectState = registry.affectAdapter.apply(
          event: .slowBrainImpulse(moodDelta: outcome.moodDelta, affectionDelta: outcome.affectionDelta, innerMonologue: outcome.entryLine),
          world: worldState,
          nowMs: nowMs
        )
        registry.memoryAdapter.syncPersistentAffection(affectState.affection)
      }
      if let memKind = outcome.workingMemoryKind,
         let memTitle = outcome.workingMemoryTitle,
         let memDetail = outcome.workingMemoryDetail {
        registry.memoryAdapter.recordWorking(
          kind: memKind,
          title: memTitle,
          detail: memDetail,
          ttlSeconds: outcome.workingMemoryTTL,
          intensity: 0.9,
          nowMs: nowMs
        )
      }

      syncActiveWindowHostPostureIfNeeded(forIntent: outcome.targetIntent, animated: true)
      if outcome.targetIntent == "idle.front" {
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
      } else if Self.isOneShotIntent(outcome.targetIntent) {
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = outcome.armsHeadPetChoreography ? "傲娇躲摸头" : Self.intentTitle(outcome.targetIntent)
      } else {
        let targetScript = stateMachine.scriptRegistry.script(for: outcome.targetIntent)
        if case .sustained(let minS, let maxS, _) = targetScript.playbackKind {
          activeBehaviorRemainingSeconds = Int.random(in: minS...max(minS, maxS))
        } else {
          activeBehaviorRemainingSeconds = 0
        }
        activeBehaviorTitle = targetScript.displayName
      }
      secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)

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
      lastInteractionSummary = "\(sourceLabel) → \(outcome.armsHeadPetChoreography ? "傲娇躲摸头" : Self.intentTitle(outcome.targetIntent))"
      appendAudit(
        category: .interaction,
        source: sourceLabel,
        headline: "\(Self.intentTitle(previous)) → \(Self.intentTitle(outcome.targetIntent))（\(outcome.reason)）",
        detail: chain.isEmpty ? outcome.entryLine : "衔接：\(chain.joined(separator: " → "))"
      )
      recordCausalTrace(
        category: .interaction,
        source: sourceLabel,
        headline: "\(sourceLabel) → \(Self.intentTitle(outcome.targetIntent))",
        humanSummary: "\(outcome.reason) · 心情 \(Int(round(affectState.mood)))",
        steps: [
          CausalTraceStep(stage: "1. 物理手势", headline: sourceLabel, detail: "零冲突 3 手势引擎"),
          CausalTraceStep(stage: "2. 刺激场与脚本", headline: outcome.reason, detail: "烦躁 \(Int(round(stateMachine.stimulusField.agitation))) · 愉悦 \(Int(round(stateMachine.stimulusField.sootheWarmth)))"),
          CausalTraceStep(stage: "5. 具身输出", headline: Self.intentTitle(outcome.targetIntent), detail: chain.isEmpty ? "直接进入" : chain.joined(separator: " → ")),
        ],
        nowMs: nowMs
      )

    case .openQBE(let policy, let jelly, let fallbackThought):
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      if allowsQuickBeatPopup {
        presentDeclarativeQBE(policy, generation: qbeSceneGeneration)
        lastInteractionSummary = "\(sourceLabel) → 弹出明牌 QBE（\(policy.sceneKey)）"
        appendAudit(
          category: .interaction,
          source: sourceLabel,
          headline: "弹出明牌分叉卡片（\(policy.sceneKey)）",
          detail: "\(policy.promptText)｜\(policy.defaultTrajectoryHint)"
        )
      } else {
        floatingStage.showPrimaryThought(fallbackThought, mood: .cozy, duration: 3.0)
        lastInteractionSummary = "\(sourceLabel) → 静默轻声回应"
      }

    case .extendChoreography(let extraHold, let jelly, let tone, let line, let extIndex):
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      floatingStage.extendPrimaryChoreographyHold(by: extraHold)
      showScriptBubble(line, tone: tone, intentHint: currentPrimaryIntent, duration: 3.4)
      lastInteractionSummary = extIndex >= 2 ? "持续顺毛 → 嘴硬松口" : "持续顺毛 → 延长傲娇定格"
      appendAudit(
        category: .interaction,
        source: sourceLabel,
        headline: "顺毛追击互动（第 \(extIndex) 次）",
        detail: "延长定格 +\(String(format: "%.2f", extraHold))s｜气泡「\(line)」"
      )

    case .bufferedInExitTail(let jelly, let remainingMs, let reason):
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      lastInteractionSummary = "退场尾段防吃键缓冲（剩 \(remainingMs)ms）"
      appendAudit(category: .interaction, source: "退场尾段缓冲(\(sourceLabel))", headline: "已接住退场尾段输入", detail: reason)

    case .degradeTactileOnly(let jelly, let reason):
      if jelly > 0.01 {
        floatingStage.triggerPrimaryJellyImpulse(strength: CGFloat(jelly))
      }
      lastInteractionSummary = "防呆降级（软泥微弹）：\(reason)"
      appendAudit(category: .blocked, source: "4层引擎门控(\(sourceLabel))", headline: "已拦截过渡期/上限冗余输入", detail: reason)

    case .suppress(let reason):
      appendAudit(category: .blocked, source: "4层引擎门控(\(sourceLabel))", headline: "静默吞掉输入", detail: reason)
    }
  }

  private func showScriptBubble(_ text: String, tone: SceneBubbleTone, intentHint: String, duration: TimeInterval) {
    switch tone {
    case .speech:
      floatingStage.showPrimaryBubble(text, style: .speech, duration: duration)
    case .spark:
      floatingStage.showPrimaryBubble(text, style: .spark, duration: duration)
    case .thought:
      floatingStage.showPrimaryThought(text, mood: resolveThoughtMood(for: intentHint), duration: duration)
    }
  }

  // MARK: - Declarative Sustained-State QBE & Head-Pet Choreography (Axiom 2)

  private var allowsQuickBeatPopup: Bool {
    !isFocusProtectedNow && initiativeLevel != .silent && !isLiftedNow && !isFallingFromPickup
  }

  /// Deterministic test helper: fires the currently armed delayed QBE popup synchronously in unit tests
  /// (representing that the sustained-state beat delay has elapsed cleanly past any short entry refractory lock).
  @discardableResult
  public func fireScheduledQBEForTesting() -> Bool {
    guard let trigger = pendingQBETriggerForTesting else { return false }
    pendingQBETriggerForTesting = nil
    stateMachine.clearRefractoryWindowForSimulatedAdvance()
    trigger()
    return floatingStage.isQuickBeatEventActive
  }

  /// Tiered undisturbed sleep duration policy for `N3 · sleep.prone`:
  /// - Silent companion mode or fullscreen focus lock -> continuous (0 countdown, never auto-wakes until exited/woken)
  /// - Manual quick-menu/console trigger -> 60s
  /// - Late-night (23:00–06:00) or low energy (< 30) -> 180–300s
  /// - Daytime autonomous -> 45–90s
  public func resolveUndisturbedSleepSeconds(isManualTrigger: Bool) -> Int {
    if initiativeLevel == .silent || isFocusProtectedNow {
      return 0
    }
    if isManualTrigger {
      return 60
    }
    if worldState.dayPhase == .lateNight || affectState.energy < 30 {
      return Int.random(in: 180...300)
    }
    return Int.random(in: 45...90)
  }

  private func cancelAllSceneChoreography(dismissQBE: Bool) {
    qbeSceneGeneration &+= 1
    cancelPendingPreludeLaunch()
    for task in scheduledBeatTasks {
      task.cancel()
    }
    scheduledBeatTasks.removeAll()
    pendingQBETriggerForTesting = nil
    if dismissQBE {
      stateMachine.reportQBEVisibilityChanged(sceneKey: nil)
      floatingStage.dismissPrimaryQuickBeatEvent()
    }
  }

  private func scheduleBeatCue(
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
          if let exp = expectedIntent, self.currentPrimaryIntent != exp { return }
          block()
        }
      }
      return
    }
    let delayNs = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
    let task = Task { [weak self] in
      try? await Task.sleep(nanoseconds: delayNs)
      guard !Task.isCancelled, let self, self.qbeSceneGeneration == generation else { return }
      if let exp = expectedIntent, self.currentPrimaryIntent != exp { return }
      block()
    }
    scheduledBeatTasks.append(task)
  }

  /// Presents a declarative Layer 4 `SceneQBEPolicy` card and binds its lifecycle 1:1 with `stateMachine.activeQBESceneKey`.
  private func presentDeclarativeQBE(_ policy: SceneQBEPolicy, generation: UInt64) {
    guard qbeSceneGeneration == generation, allowsQuickBeatPopup else { return }
    let spec = QuickBeatEventSpec(
      sceneKey: policy.sceneKey,
      promptText: policy.promptText,
      defaultTrajectoryHint: policy.defaultTrajectoryHint,
      options: policy.options.map { QuickBeatOption(id: $0.id, label: $0.label, isPrimary: $0.isPrimary) },
      duration: policy.durationSeconds
    )
    stateMachine.reportQBEVisibilityChanged(sceneKey: policy.sceneKey)
    NativeAudioPlayer.shared.playFoley(.qbeBead, nowMs: stateMachine.nowMs())
    floatingStage.showPrimaryQuickBeatEvent(
      spec,
      onSelect: { [weak self] optionId in
        guard let self else { return }
        self.stateMachine.reportQBEVisibilityChanged(sceneKey: nil)
        self.handleQuickBeatOptionSelection(sceneKey: policy.sceneKey, optionId: optionId)
      },
      onTimeout: { [weak self] in
        guard let self else { return }
        if self.stateMachine.activeQBESceneKey == policy.sceneKey {
          self.stateMachine.reportQBEVisibilityChanged(sceneKey: nil)
        }
        self.appendAudit(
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
    floatingStage.dismissPrimaryBubble()
    floatingStage.armPrimaryOneShotChoreography(
      LayeredPetView.OneShotBeatChoreography(
        intentId: "emotion.happy",
        leadInClipAsset: "clips/t_idle_to_headpet.webp",
        startFrameIndex: 105,
        cueFrameIndex: 165,
        holdFrameIndex: 345,
        holdDuration: 1.50,
        onCueReached: { [weak self] in
          guard let self, self.qbeSceneGeneration == generation, self.currentPrimaryIntent == "emotion.happy" else { return }
          self.floatingStage.triggerPrimaryJellyImpulse(strength: 0.16)
          self.floatingStage.showPrimaryBubble("才不要让你摸呢！", style: .spark, duration: 3.6)
        }
      )
    )
  }

  // Scene 1 · N4 Grievance (委屈抱肚 — Sustained Story Fork #1)
  @discardableResult
  private func enterGrievanceScene(
    source: String,
    writeSource: PetStateWriteSource = .directPoke,
    entryBubble: String,
    holdSeconds: Int,
    suppressEntryBubble: Bool = false,
    nowMs: Int64
  ) -> Bool {
    let clampedHold = max(12, holdSeconds)
    let previous = currentPrimaryIntent
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "emotion.grievance",
        source: writeSource,
        reason: source,
        requestedHoldSeconds: clampedHold
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return false }

    let gen = qbeSceneGeneration
    isContinuousSilentSleep = false
    registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
    stateMachine.stimulusField.suppressAgitationEscalation(cooldownMs: 240_000, nowMs: nowMs)
    registry.memoryAdapter.recordWorking(
      kind: "recent_grievance",
      title: "刚委屈抱肚过",
      detail: "4 分钟冷却，保持淡定不反复委屈",
      ttlSeconds: 240,
      intensity: 0.9,
      nowMs: nowMs
    )
    memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: "emotion.grievance", animated: true)

    activeBehaviorRemainingSeconds = clampedHold
    activeBehaviorTitle = Self.intentTitle("emotion.grievance")
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    lastInteractionSummary = "\(source) → 委屈抱肚（\(clampedHold)s）"

    if !suppressEntryBubble {
      scheduleBeatCue(delaySeconds: 1.8, expectedIntent: "emotion.grievance", generation: gen) { [weak self] in
        self?.floatingStage.showPrimaryBubble(entryBubble, style: .speech, duration: 2.8)
      }
      if skipsQuickBeatDelayForTesting {
        floatingStage.showPrimaryBubble(entryBubble, style: .speech, duration: 2.8)
      }
    }

    if let qbePolicy = stateMachine.scriptRegistry.script(for: "emotion.grievance").qbePolicy,
       case .afterDelay(let delaySec) = qbePolicy.trigger {
      scheduleBeatCue(delaySeconds: delaySec, expectedIntent: "emotion.grievance", generation: gen, isQBE: true) { [weak self] in
        guard let self, self.currentPrimaryIntent == "emotion.grievance" else { return }
        self.presentDeclarativeQBE(qbePolicy, generation: gen)
      }
    }

    appendAudit(
      category: .interaction,
      source: source,
      headline: "\(Self.intentTitle(previous)) → 委屈抱肚（\(clampedHold)s）",
      detail: chain.isEmpty ? "已按声明式剧本挂载委屈 QBE" : "已按声明式剧本挂载委屈 QBE｜衔接：\(chain.joined(separator: " → "))"
    )
    recordCausalTrace(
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
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: writeSource,
        reason: source,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return }

    let gen = qbeSceneGeneration
    registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: true)
    stateMachine.stimulusField.suppressAgitationEscalation(cooldownMs: 240_000, nowMs: nowMs)
    affectState = registry.affectAdapter.apply(
      event: .slowBrainImpulse(moodDelta: 12, affectionDelta: 4, innerMonologue: "深刻反省了三秒，行吧原谅你"),
      world: worldState,
      nowMs: nowMs
    )
    registry.memoryAdapter.syncPersistentAffection(affectState.affection)
    registry.memoryAdapter.recordWorking(
      kind: "recent_grievance",
      title: "刚被哄好原谅你了",
      detail: "4 分钟冷却，心情 +12 / 亲密 +4",
      ttlSeconds: 240,
      intensity: 0.9,
      nowMs: nowMs
    )

    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = nil
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)

    // Timed cues across 6s N4-B v2 deadpan forgive clip (`phase1_t_grievance_to_idle.webp`)
    if skipsQuickBeatDelayForTesting {
      floatingStage.showPrimaryBubble("深刻反省了三秒，行吧原谅你（下次还敢）", style: .speech, duration: 3.2)
    } else {
      scheduleBeatCue(delaySeconds: 0.2, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.floatingStage.showPrimaryThought("……突然哄我干嘛", mood: .cozy, duration: 2.0)
      }
      scheduleBeatCue(delaySeconds: 2.6, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.floatingStage.showPrimaryBubble("深刻反省了三秒，行吧原谅你（下次还敢）", style: .speech, duration: 3.2)
      }
    }

    lastInteractionSummary = "\(source) → 冷面原谅回正（心情 +12 / 亲密 +4）"
    appendAudit(category: .interaction, source: source, headline: "哄好委屈奶蛙 → 冷面原谅回正", detail: "播放 6s N4-B v2 原谅收势，心情 +12 / 亲密 +4")
  }

  // Scene 2 · N3 Sleep Prone (坐地打盹 — Sustained Story Fork #2: Poke opens Caught-Napping QBE, PetRub deepens sleep!)
  @discardableResult
  private func enterSleepProneScene(
    source: String,
    writeSource: PetStateWriteSource = .explicitMenu,
    isManualTrigger: Bool,
    explicitHoldSeconds: Int,
    suppressEntryThoughts: Bool = false,
    nowMs: Int64
  ) -> Bool {
    let previous = currentPrimaryIntent
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "sleep.prone",
        source: writeSource,
        reason: source,
        requestedHoldSeconds: explicitHoldSeconds > 0 ? explicitHoldSeconds : nil
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return false }

    let gen = qbeSceneGeneration
    sleepDreamThoughtSeconds = 0
    isContinuousSilentSleep = (explicitHoldSeconds == 0)

    let chain = (res.composed?.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    syncActiveWindowHostPostureIfNeeded(forIntent: "sleep.prone", animated: true)

    activeBehaviorRemainingSeconds = explicitHoldSeconds
    activeBehaviorTitle = Self.intentTitle("sleep.prone")
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    lastInteractionSummary = isContinuousSilentSleep
      ? "\(source) → 安静持续坐地打盹"
      : "\(source) → 坐地打盹（\(explicitHoldSeconds)s）"

    if !suppressEntryThoughts {
      if skipsQuickBeatDelayForTesting {
        floatingStage.showPrimaryThought("唔…眼皮好重，还能再撑五分钟…", mood: .cozy, duration: 3.4)
      } else {
        scheduleBeatCue(delaySeconds: 0.6, expectedIntent: "sleep.prone", generation: gen) { [weak self] in
          self?.floatingStage.showPrimaryThought("唔…眼皮好重，还能再撑五分钟…", mood: .cozy, duration: 3.4)
        }
        scheduleBeatCue(delaySeconds: 5.4, expectedIntent: "sleep.prone", generation: gen) { [weak self] in
          guard let self, !self.floatingStage.isQuickBeatEventActive else { return }
          self.floatingStage.showPrimaryThought("算了，肉身彻底淡化…先眯一小会儿", mood: .cozy, duration: 3.4)
        }
      }
    }

    // Axiom 2: Sleep NEVER pops an unsolicited QBE on entry (neither autonomous nor manual).
    // Poking Naiwa while napping explicitly surfaces the Caught-Napping QBE; rubbing gently deepens his sleep!
    appendAudit(
      category: .interaction,
      source: source,
      headline: "\(Self.intentTitle(previous)) → 坐地打盹（\(isContinuousSilentSleep ? "静默长眠" : "\(explicitHoldSeconds)s")）",
      detail: (isManualTrigger ? "手动入睡（轻戳触发抓包 QBE，轻抚睡更香）" : "自主安静入睡（绝不弹窗打扰）") + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
    )
    recordCausalTrace(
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
    let res = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "idle.front",
        source: writeSource,
        reason: source,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    guard res.accepted else { return }

    let gen = qbeSceneGeneration
    registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
    isContinuousSilentSleep = false
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = nil
    secondsUntilNextDecision = Self.nextRandomInterval(for: rules.paceTier)
    registry.memoryAdapter.recordWorking(
      kind: "recent_sleep",
      title: "打盹被当场抓包",
      detail: "50 秒内强装清醒不敢再睡",
      ttlSeconds: 50,
      intensity: 1.0,
      nowMs: nowMs
    )
    floatingStage.triggerPrimaryJellyImpulse(strength: 0.36)
    syncActiveWindowHostPostureIfNeeded(forIntent: "idle.front", animated: true)

    // Frame-timed caught-napping comedy across 6s N3-B v2 (`wave1_t_sleep_prone_to_idle.webp`)
    if skipsQuickBeatDelayForTesting {
      floatingStage.showPrimaryBubble("！！我没睡！", style: .spark, duration: 1.5)
    } else {
      scheduleBeatCue(delaySeconds: 1.0, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.floatingStage.showPrimaryBubble("！！我没睡！", style: .spark, duration: 1.5)
      }
      scheduleBeatCue(delaySeconds: 2.6, expectedIntent: "idle.front", generation: gen) { [weak self] in
        self?.floatingStage.showPrimaryBubble("刚才是在深度闭目复盘，你看我眼睛睁这么大…", style: .speech, duration: 3.4)
      }
    }

    lastInteractionSummary = "\(source) → ！！我没睡！（惊醒装正经）"
    appendAudit(category: .interaction, source: source, headline: "当场抓包打盹 → 惊醒装没睡（N3-B v2）", detail: "1.0s「！！我没睡！」→ 2.6s「刚才是在深度闭目复盘…」")
  }

  public func handlePickupStart(at screenPoint: NSPoint) {
    guard rules.allowDragPickup else { return }
    let nowMs = stateMachine.nowMs()
    NativeAudioPlayer.shared.playFoley(.lift, nowMs: nowMs)
    pendingWindowSitWorkItem?.cancel()
    pendingWindowSitWorkItem = nil
    pendingMouseJumpWorkItem?.cancel()
    pendingMouseJumpWorkItem = nil
    pendingFollowUpStages.removeAll()
    floatingStage.cancelActiveJump()
    cancelPickupShowcaseAndFall()
    stopSprintModeIfActive()
    if activeWindowHost != nil {
      wasPerchedOnWindow = true
      activeWindowHost = nil
    }
    if activeSidePeekHost != nil || isSidePeekInTransit {
      // User literally plucked Naiwa straight out from behind the window edge -> keep live drag position!
      cancelSidePeekTransit(clearOcclusion: true)
      activeSidePeekHost = nil
      hasTriggeredPeekHoverCaughtQBE = false
      floatingStage.setPrimaryFacing(left: false)
    }
    isLiftedNow = true
    liftedElapsedSeconds = 0
    pendingLiftShakeDizzy = false
    bufferLiftShake.reset(at: screenPoint.x, now: CACurrentMediaTime())
    liftShakeReversals = 0
    lastLiftDirX = 0
    lastLiftSamplePoint = screenPoint
    lastLiftSampleMs = nowMs
    let wasSleeping = (currentPrimaryIntent == "sleep.prone")
    registry.memoryAdapter.consumeRecentPokes(clearWorkingTag: false)
    isContinuousSilentSleep = false
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = Self.intentTitle("pickup.flail")

    affectState = registry.affectAdapter.apply(event: .pickupStart, world: worldState, nowMs: nowMs)
    telemetryProducer.handleActorPickupStart(at: screenPoint)
    _ = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "pickup.flail",
        source: .pickupLift,
        reason: "拎起悬空扑腾",
        locksMidair: true,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
    let liftLines = ["诶诶诶！别拎我头皮！", "等等、脚离地了啦！", "哇——怎么突然把我拎起来了！"]
    let liftMsg = wasSleeping ? "诶诶诶刚睡着怎么飞起来了！！" : liftLines[bubbleCycleIndex % liftLines.count]
    floatingStage.showPrimaryBubble(liftMsg, style: .spark, duration: 2.2)
    bubbleCycleIndex += 1
    lastInteractionSummary = "被拎起悬空扑腾中"
    appendAudit(
      category: .interaction,
      source: "拖拽拎起",
      headline: "开始拎起拖拽（P0 悬空扑腾接管）",
      detail: "已暂停自主倒计时，松手后将按真实重力加速下坠至底部并缓冲落地"
    )
  }

  public func handleLiftMoved(at screenPoint: NSPoint) {
    guard rules.allowDragPickup, isLiftedNow else { return }
    let nowMs = CoreClock.nowMs()
    telemetryProducer.handleActorLiftMoved(at: screenPoint)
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
            floatingStage.showPrimaryBubble("头晕晕的别晃啦，脑花都要摇匀了！", style: .spark, duration: 2.4)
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
    let prevBufferReversals = bufferLiftShake.currentReversalCount
    if bufferLiftShake.sample(x: screenPoint.x, now: CACurrentMediaTime()) {
      let handledByBuffer = onDesktopLiftShakeDetected?() ?? false
      if !handledByBuffer {
        pendingLiftShakeDizzy = true
        if (nowMs - lastLiftShakeBubbleMs) >= 3500 {
          lastLiftShakeBubbleMs = nowMs
          floatingStage.showPrimaryBubble("别摇啦别摇啦，放下就要冒星星啦！", style: .spark, duration: 2.4)
        }
      }
    } else if bufferLiftShake.currentReversalCount > prevBufferReversals {
      _ = onDesktopLiftShakeProgress?(bufferLiftShake.currentReversalCount)
    }
    // Real-time window-ledge landing indicator while dragging overhead (async off-main-thread, 0ms drag hitch!)
    if let panelFrame = floatingStage.primaryActorScreenFrame {
      let excluded = floatingStage.mountedActorWindowNumbers
      let footY = floatingStage.primaryFootLocalY
      windowGeometrySensor.queryWindowLedgeBelowAsync(
        panelFrame: panelFrame,
        footLocalY: footY,
        excludedWindowNumbers: excluded,
        nowMs: nowMs
      ) { [weak self] win in
        guard let self, self.isLiftedNow else {
          self?.floatingStage.hideWindowDropLedgeIndicator()
          return
        }
        if let win, let liveFrame = self.floatingStage.primaryActorScreenFrame {
          self.floatingStage.showWindowDropLedgeIndicator(windowFrame: win.frame, petMidX: liveFrame.midX)
        } else {
          self.floatingStage.hideWindowDropLedgeIndicator()
        }
      }
    } else {
      floatingStage.hideWindowDropLedgeIndicator()
    }
  }

  /// Smart surface-aware drop target resolver:
  /// 1. If ANY visible, unoccluded standable window top edge sits directly beneath Naiwa's vertical drop path
  ///    (regardless of height — including Jax Buffer's own console window!), automatically extend drop distance
  ///    all the way down onto that window's top edge!
  /// 2. If NO standable window lies below:
  ///    - Near screen bottom (`<= 220pt`): fall cleanly onto the bottom desktop floor (`bottomFloorY`).
  ///    - High up in open air (`> 220pt`): fall an expressive moderate distance (`140pt`) and settle cleanly there!
  private func resolveDropTarget(
    for panelFrame: NSRect,
    nowMs: Int64
  ) -> (targetFloorY: CGFloat, landedWindow: WindowGeometrySnapshot?) {
    let bottomFloorY = floatingStage.computeDesktopBottomFloorOriginY(for: panelFrame)

    if let win = windowGeometrySensor.queryWindowLedgeBelow(
      panelFrame: panelFrame,
      footLocalY: floatingStage.primaryFootLocalY,
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    ) {
      let ledgeOriginY = round(CGFloat(win.frame.y + win.frame.height) - floatingStage.primaryFootLocalY - 1.5)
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

  /// Launches real physical `"被拎起体验"`: hoists the floating panel upward into midair (`+130pt`) while flailing,
  /// then releases into real 60fps gravity freefall back down to its starting floor.
  private func triggerPhysicalPickupShowcase(source: String) {
    let nowMs = CoreClock.nowMs()
    cancelPickupShowcaseAndFall()
    floatingStage.cancelActiveJump()
    let previous = currentPrimaryIntent
    let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let startFloorY = round(panelFrame.origin.y)

    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = "被拎起悬空体验"
    _ = commitPrimaryTransition(
      PetStateTransitionRequest(
        targetIntent: "pickup.flail",
        source: .pickupLift,
        reason: source,
        locksMidair: true,
        applyRefractoryLock: false
      ),
      beforeKernelTransition: { [weak self] in
        self?.cancelAllSceneChoreography(dismissQBE: true)
        self?.floatingStage.clearPrimaryOneShotChoreography()
      }
    )
    floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
    floatingStage.showPrimaryBubble("诶诶诶，谁拎我起来了！", duration: 1.7)
    lastInteractionSummary = "被拎起体验（悬空扑腾 → 物理下坠）"
    appendAudit(
      category: .interaction,
      source: source,
      headline: "\(Self.intentTitle(previous)) → 被拎起物理体验",
      detail: "拉升 +320pt 悬空扑腾 1.25s 后松手自由落体缓冲落地"
    )

    floatingStage.hoistPrimaryForShowcase(liftDeltaY: 320.0, duration: 0.55) { [weak self] in
      guard let self else { return }
      let releaseBlock = { [weak self] in
        guard let self else { return }
        self.pickupShowcaseReleaseWorkItem = nil
        self.beginGravityFreefallToFloor(
          targetFloorY: startFloorY,
          landedWindow: nil,
          source: source,
          detachedWindowCooldown: false,
          dropScreenPoint: self.floatingStage.primaryActorScreenFrame?.origin ?? .zero
        )
      }
      if self.floatingStage.skipsGravityFallAnimationForTesting {
        releaseBlock()
      } else {
        let item = DispatchWorkItem(block: releaseBlock)
        self.pickupShowcaseReleaseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: item)
      }
    }
    refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
  }

  private func handleHorizontalPortalWrap(exitedLeft: Bool) {
    let nowMs = stateMachine.nowMs()
    guard nowMs - lastHorizontalPortalBubbleMs >= 6_000,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isQuickBeatEventActive,
          !floatingStage.isThoughtBubbleVisible else {
      return
    }
    lastHorizontalPortalBubbleMs = nowMs
    let lines = exitedLeft
      ? ["地球果然是圆的…", "左边钻出去，右边就出来了♪", "虫洞通勤，抄个近道…"]
      : ["右边溜出去，左边再逛回来♪", "原来屏幕两头是连着的…", "绕地球半圈回来继续巡视…"]
    let line = lines[thoughtCycleIndex % lines.count]
    thoughtCycleIndex += 1
    floatingStage.showPrimaryThought(line, mood: .curious, duration: 3.4)
  }

  private func shouldTriggerVerticalPortalFall(
    dropHeight: CGFloat,
    landedWindow: WindowGeometrySnapshot?,
    releaseVelocity: CGPoint,
    nowMs: Int64
  ) -> Bool {
    guard landedWindow == nil else { return false }
    guard !memorySnapshot.hasActiveKind("recent_portal_fall") else { return false }
    let isDownwardPull = (releaseVelocity.y <= -220.0)
    guard isDownwardPull || dropHeight >= 150.0 else { return false }
    let threshold: Double = isDownwardPull ? 0.48 : 0.28
    let roll: Double
    if let override = portalFallRollOverrideForTesting {
      roll = override
    } else if floatingStage.skipsGravityFallAnimationForTesting {
      // Keep deterministic non-portal drop tests flake-free unless explicitly testing portal fall!
      return false
    } else {
      roll = Double.random(in: 0.0..<1.0)
    }
    return roll < threshold
  }

  private func beginGravityFreefallToFloor(
    targetFloorY: CGFloat,
    landedWindow: WindowGeometrySnapshot?,
    source: String,
    detachedWindowCooldown: Bool,
    dropScreenPoint: NSPoint
  ) {
    let nowMs = CoreClock.nowMs()
    let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: targetFloorY, width: 196, height: 196)
    let releaseVelocity = floatingStage.latestDragReleaseVelocity
    let rawDropHeight = max(0, panelFrame.origin.y - targetFloorY)
    let triggeredPortalFall = shouldTriggerVerticalPortalFall(
      dropHeight: rawDropHeight,
      landedWindow: landedWindow,
      releaseVelocity: releaseVelocity,
      nowMs: nowMs
    )
    let triggeredShakeDizzy = pendingLiftShakeDizzy && landedWindow == nil
    pendingLiftShakeDizzy = false
    let portalWraps = triggeredPortalFall ? 3 : 0
    let effectiveFloorY = triggeredPortalFall
      ? floatingStage.computeDesktopBottomFloorOriginY(for: panelFrame)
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
      let landMs = self.stateMachine.nowMs()
      self.isFallingFromPickup = false
      let enterDizzyCrash = ((triggeredPortalFall || triggeredShakeDizzy) && landedWindow == nil)
      let landingIntent = enterDizzyCrash ? "crash.dizzy" : "idle.front"
      self.activeBehaviorTitle = enterDizzyCrash ? Self.intentTitle("crash.dizzy") : nil
      self.activeBehaviorRemainingSeconds = enterDizzyCrash ? 8 : 0
      _ = self.kernel.transitionPrimaryActor(
        toIntent: landingIntent,
        reason: triggeredPortalFall ? "三次穿屏重摔坐瘫冒星" : (triggeredShakeDizzy ? "拎起晃晕落地冒星" : "触底缓冲落地回待机")
      )
      let remMs = self.waitsForTransitionQueueBeforeCountdown ? self.floatingStage.primaryRemainingTransitionMs : 0
      let landGen = self.stateMachine.releaseMidairLock(
        toIntent: landingIntent,
        hasExitSegments: remMs > 0,
        exitDurationMs: remMs,
        nowMs: landMs
      )
      self.floatingStage.setPrimaryTransitionGeneration(landGen)
      if enterDizzyCrash {
        NativeAudioPlayer.shared.playFoley(.gasp, nowMs: landMs)
      }
      if let win = landedWindow {
        self.activeWindowHost = PerchedWindowHost(
          windowNumber: win.windowNumber,
          ownerName: win.ownerName,
          lastFrame: win.frame,
          occludedSinceMs: nil
        )
        self.wasPerchedOnWindow = true
        self.lastPerchedWindowNumber = win.windowNumber
        let bMinX = CGFloat(win.frame.x) + 12.0
        let bMaxX = max(bMinX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - 12.0)
        self.floatingStage.patrolBoundsOverride = (minX: bMinX, maxX: bMaxX)
        self.floatingStage.setPrimaryPerchedOnWindowEdge(true)
        self.refreshSpatialTrackingTimerCadence()
        self.floatingStage.showPrimaryBubble("稳稳落到「\(win.ownerName)」窗顶啦！", style: .speech, duration: 2.6)
        self.scheduleCozyWindowSitAfterLanding(windowNumber: win.windowNumber, ownerName: win.ownerName, delaySeconds: 1.8)
        self.lastInteractionSummary = "物理下坠 \(Int(round(fallenDistance)))pt 落至「\(win.ownerName)」窗顶"
        self.appendAudit(
          category: .interaction,
          source: source,
          headline: "自由落体稳落「\(win.ownerName)」窗顶",
          detail: "下坠高度 \(Int(round(fallenDistance)))pt｜触底速度 \(Int(round(impactSpeed)))pt/s"
        )
      } else {
        self.activeWindowHost = nil
        self.floatingStage.setPrimaryPerchedOnWindowEdge(false)
        if let landedFrame = self.floatingStage.primaryActorScreenFrame {
          self.lastDesktopRestingOrigin = landedFrame.origin
        }
        if triggeredPortalFall {
          self.registry.memoryAdapter.recordWorking(
            kind: "recent_portal_fall",
            title: "刚经历了三次屏幕穿越摔落",
            detail: "30 秒冷却，保留虫洞彩蛋惊喜感",
            ttlSeconds: 30,
            intensity: 1.0,
            nowMs: landMs
          )
          self.memorySnapshot = self.registry.memoryAdapter.snapshot(nowMs: landMs)
          self.floatingStage.showPrimaryBubble("咚！……天旋地转，刚才是不是穿越了三次…？", style: .speech, duration: 3.8)
          self.lastInteractionSummary = "触发 3 次竖向屏幕穿越后重摔落地！"
          self.appendAudit(
            category: .interaction,
            source: "屏幕虫洞彩蛋",
            headline: "连续 3 次上下穿屏后重摔桌面",
            detail: "累计坠落 \(Int(round(fallenDistance)))pt｜触底速度 \(Int(round(impactSpeed)))pt/s"
          )
        } else if triggeredShakeDizzy {
          self.floatingStage.showPrimaryBubble("呜哇——被你晃晕了，眼前全是小星星…轻抚一下扶我醒神…", style: .speech, duration: 3.6)
          self.lastInteractionSummary = "拎起晃晕落地冒星！"
          self.appendAudit(
            category: .interaction,
            source: "拎起摇晃彩蛋",
            headline: "拎起剧烈摇晃后落地眩晕冒星",
            detail: "可通过顺毛轻抚立即扶醒，或 8 秒后自然回神"
          )
          self.recordCausalTrace(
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
          self.floatingStage.showPrimaryBubble("好嘞，落到这里先乖乖待着～", style: .speech, duration: 2.6)
        } else if fallenDistance >= 140 {
          if fallenDistance >= 180,
             self.activeBlockReason == nil,
             !self.memorySnapshot.hasActiveKind("recent_drop_pose") {
            self.registry.memoryAdapter.recordWorking(
              kind: "recent_drop_pose",
              title: "高空落地摆出防御收势",
              detail: "55 秒冷却",
              ttlSeconds: 55,
              intensity: 0.9,
              nowMs: landMs
            )
            self.memorySnapshot = self.registry.memoryAdapter.snapshot(nowMs: landMs)
            let dropPool = [
              NaiwaExpansionPoseCatalog.kungfu,
              NaiwaExpansionPoseCatalog.fingerWag,
              NaiwaExpansionPoseCatalog.armsCrossed,
            ]
            let chosen = dropPool[self.bubbleCycleIndex % dropPool.count]
            self.bubbleCycleIndex += 1
            let dropLine: String
            switch chosen {
            case NaiwaExpansionPoseCatalog.kungfu:
              dropLine = "还好本蛙下盘稳，高空落地直接扎马步！"
            case NaiwaExpansionPoseCatalog.fingerWag:
              dropLine = "喂！下次这么高松手先打招呼，圆肚皮都震麻啦！"
            default:
              dropLine = "哼，说松手就松手，我要抱臂记小本本了！"
            }
            if self.launchExpansionPoseReaction(
              from: [chosen],
              source: "高空落地收势",
              writeSource: .gravityFall,
              customEntryLine: dropLine,
              nowMs: landMs
            ) != nil {
              self.lastInteractionSummary = "高空落地 → \(Self.intentTitle(chosen))"
            } else {
              self.floatingStage.showPrimaryBubble(dropLine, style: .spark, duration: 3.2)
            }
          } else {
            let highDropLines = ["哎哟…差点把圆肚皮摔扁了！", "哼，摔得圆肚皮一颤一颤的…"]
            self.floatingStage.showPrimaryBubble(highDropLines[self.bubbleCycleIndex % highDropLines.count], style: .spark, duration: 3.2)
            self.bubbleCycleIndex += 1
          }
        } else {
          let gentleLines = ["哼，算你轻手轻脚放下我！", "脚踏实地的感觉真好～"]
          self.floatingStage.showPrimaryBubble(gentleLines[self.bubbleCycleIndex % gentleLines.count], style: .speech, duration: 2.6)
          self.bubbleCycleIndex += 1
        }
        if !triggeredPortalFall {
          self.lastInteractionSummary = fallenDistance > GravityFallKinematics.minDropThresholdPt
            ? "物理下坠 \(Int(round(fallenDistance)))pt 后稳稳落地"
            : "贴底松手落地（(\(Int(dropScreenPoint.x)), \(Int(dropScreenPoint.y)))）"
          self.appendAudit(
            category: .interaction,
            source: source,
            headline: fallenDistance > GravityFallKinematics.minDropThresholdPt ? "自由落体缓冲落地回待机" : "贴底松手直接落地回待机",
            detail: "下坠高度 \(Int(round(fallenDistance)))pt｜触底速度 \(Int(round(impactSpeed)))pt/s｜恢复自主倒计时 \(self.secondsUntilNextDecision)s"
          )
        }
      }
      self.secondsUntilNextDecision = Self.nextRandomInterval(for: self.rules.paceTier)
      self.refreshAllPlaneSnapshots(nowMs: landMs, applySpatialMovement: false)
    }

    let handlePortalWrap: @MainActor (_ passIndex: Int) -> Void = { [weak self] passIndex in
      guard let self else { return }
      self.lastPortalFallWrapCountForTesting = passIndex
      NativeAudioPlayer.shared.playFoley(.gasp, nowMs: self.stateMachine.nowMs())
      let line: String
      switch passIndex {
      case 1:
        line = "诶？！我怎么从屏幕顶上掉出来了？！"
      case 2:
        line = "等等——怎么还在无限循环啊救命！！"
      default:
        line = "第三次了！！屏幕是不是出 BUG 啦——！"
      }
      self.floatingStage.showPrimaryBubble(line, style: .spark, duration: 1.6)
    }

    if triggeredPortalFall || dropHeight > GravityFallKinematics.minDropThresholdPt {
      isFallingFromPickup = true
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = triggeredPortalFall ? "屏幕穿越下坠" : Self.intentTitle("pickup.fall")
      if triggeredPortalFall {
        floatingStage.showPrimaryBubble("哇——刹不住车掉出屏幕啦！", style: .spark, duration: 1.4)
      } else if dropHeight >= 200 {
        floatingStage.showPrimaryBubble("哇——要掉下去啦！", style: .spark, duration: 1.0)
      } else {
        floatingStage.dismissPrimaryBubble()
      }
      _ = commitPrimaryTransition(
        PetStateTransitionRequest(
          targetIntent: "pickup.fall",
          source: .gravityFall,
          reason: triggeredPortalFall ? "触发 3 次竖向屏幕穿越下坠" : "松手自由落体下坠",
          locksMidair: true,
          applyRefractoryLock: false
        )
      )
      floatingStage.startPrimaryGravityFall(
        targetFloorOriginY: effectiveFloorY,
        horizontalBounds: horizontalBounds,
        verticalPortalWraps: portalWraps,
        onPortalWrap: triggeredPortalFall ? handlePortalWrap : nil,
        onImpact: applyPostLandingState
      )
      refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    } else {
      floatingStage.startPrimaryGravityFall(
        targetFloorOriginY: effectiveFloorY,
        horizontalBounds: horizontalBounds,
        onImpact: applyPostLandingState
      )
    }
  }

  /// Invoked when a midair lift-and-shake session ends (pet released) so Buffer Charge resets continuous spit counters.
  public var onDesktopLiftShakeSessionEnded: (() -> Void)?

  /// Allows Buffer Charge continuous shake-to-spit to ensure Naiwa lands dizzy after vigorous shaking.
  public func markPendingLiftShakeDizzyFromPlugin() {
    pendingLiftShakeDizzy = true
  }

  public func handlePickupDrop(at screenPoint: NSPoint) {
    onDesktopLiftShakeSessionEnded?()
    bufferLiftShake.resetLiftSession()
    guard isLiftedNow else { return }
    bufferLiftShake.reset(at: screenPoint.x, now: CACurrentMediaTime())
    let nowMs = CoreClock.nowMs()
    isLiftedNow = false
    activeBehaviorTitle = nil
    floatingStage.hideWindowDropLedgeIndicator()
    telemetryProducer.handleActorPickupDrop(at: screenPoint)

    let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: screenPoint.x - 98, y: screenPoint.y - 98, width: 196, height: 196)
    let resolved = resolveDropTarget(for: panelFrame, nowMs: nowMs)

    // If user dragged Naiwa off a perched window onto empty desktop (no window underneath), add 25s detach cooldown!
    var detachedFromWindow = false
    if wasPerchedOnWindow && resolved.landedWindow == nil {
      detachedFromWindow = true
      wasPerchedOnWindow = false
      lastPerchedWindowNumber = nil
      floatingStage.patrolBoundsOverride = nil
      floatingStage.setPrimaryPerchedOnWindowEdge(false)
      registry.activeSpatialAdapter.resetTracking()
      registry.memoryAdapter.recordWorking(
        kind: "window_detached_cooldown",
        title: "刚被拖离窗顶",
        detail: "25 秒内不主动吸回窗口，尊重你的位置摆放",
        ttlSeconds: 25,
        intensity: 1.0,
        nowMs: nowMs
      )
      affectState = registry.affectAdapter.apply(event: .windowDetachedByDrag, world: worldState, nowMs: nowMs)
      recordCausalTrace(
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
      affectState = registry.affectAdapter.apply(event: .pickupDrop, world: worldState, nowMs: nowMs)
    }

    beginGravityFreefallToFloor(
      targetFloorY: resolved.targetFloorY,
      landedWindow: resolved.landedWindow,
      source: "拖拽拎起",
      detachedWindowCooldown: detachedFromWindow,
      dropScreenPoint: screenPoint
    )
  }

  // MARK: - Spatial Anchor Resolution & Low-CPU Adaptive Window Tracking (Phase B)

  private func refreshSpatialTrackingTimerCadence() {
    let hasPinnedHost = (activeWindowHost != nil) || (activeSidePeekHost?.windowNumber != nil)
    let needsTracking = hasPinnedHost
      || (registry.activeSpatialMode == .windowTopEdge && windowGeometrySensor.isEnabled)
    let nowMs = CoreClock.nowMs()
    let isMouseDraggingAnything = NSEvent.pressedMouseButtons != 0
    // Only enter fast-tracking cadence when a window actually moved recently OR user is dragging while perched on a pinned host.
    let wantsFastCadence = (nowMs < fastTrackingUntilMs) || (hasPinnedHost && isMouseDraggingAnything)
    windowGeometrySensor.passiveWindowListThrottleMs = needsTracking ? (wantsFastCadence ? 120 : 480) : 5_000
    guard needsTracking, heartbeatTimer != nil else {
      stopSpatialTrackingTimer()
      return
    }
    let desiredInterval: TimeInterval = wantsFastCadence ? 0.12 : 0.65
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

  private func stopSpatialTrackingTimer() {
    spatialTrackingTimer?.invalidate()
    spatialTrackingTimer = nil
    currentSpatialPollInterval = 0
  }

  /// Tracks the currently pinned host window (`activeWindowHost`) for movement, resize, occlusion,
  /// menu-bar headroom loss, or close/minimize — triggering realistic physical reactions automatically!
  public func pollActiveWindowHostNow(nowMs: Int64 = CoreClock.nowMs()) {
    guard let host = activeWindowHost,
          floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = floatingStage.primaryActorScreenFrame else {
      return
    }
    let status = windowGeometrySensor.queryTrackedWindowStatus(
      windowNumber: host.windowNumber,
      petMidX: panelFrame.midX,
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    )
    applyTrackedWindowHostStatus(status, expectedWindowNumber: host.windowNumber, nowMs: nowMs)
  }

  private func pollActiveWindowHostAsync(nowMs: Int64 = CoreClock.nowMs()) {
    guard let host = activeWindowHost,
          floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = floatingStage.primaryActorScreenFrame else {
      return
    }
    let targetWinNum = host.windowNumber
    windowGeometrySensor.queryTrackedWindowStatusAsync(
      windowNumber: targetWinNum,
      petMidX: panelFrame.midX,
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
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
          floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = floatingStage.primaryActorScreenFrame else {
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
      floatingStage.setPrimaryPerchedOnWindowEdge(true)

      let intent = currentPrimaryIntent
      let edgeInset: CGFloat = (intent == "sleep.prone" || intent == "sleep.supine") ? 26.0 : 12.0
      let minX = CGFloat(win.frame.x) + edgeInset
      let maxX = max(minX, CGFloat(win.frame.x + win.frame.width) - panelFrame.width - edgeInset)
      floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)

      // Follow horizontal drag of host window while letting walk/rain_walk move freely inside [minX, maxX]
      let shiftedX = windowMoved ? (panelFrame.origin.x + deltaX) : panelFrame.origin.x
      let targetX = round(min(max(shiftedX, minX), maxX))

      if intent != "action.rain_walk" {
        let contactLocalY = floatingStage.primaryWindowContactLocalY(forIntent: intent)
        let targetY = round(CGFloat(win.frame.y + win.frame.height) - contactLocalY - 1.5)
        if abs(panelFrame.origin.x - targetX) > 0.5 || abs(panelFrame.origin.y - targetY) > 0.5 {
          floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: targetY), animated: !windowMoved)
        }
      } else if abs(panelFrame.origin.x - targetX) > 0.5 {
        floatingStage.setPrimaryActorOrigin(NSPoint(x: targetX, y: panelFrame.origin.y), animated: false)
      }

    case .vanished:
      // Host window closed or minimized -> support surface vanished -> startled physical freefall!
      let oldOwner = host.ownerName
      clearPinnedWindowHost()
      floatingStage.showPrimaryBubble("诶？「\(oldOwner)」凳子怎么没啦！", duration: 1.9)
      let resolved = resolveDropTarget(for: panelFrame, nowMs: nowMs)
      beginGravityFreefallToFloor(
        targetFloorY: resolved.targetFloorY,
        landedWindow: resolved.landedWindow,
        source: "宿主窗口消失",
        detachedWindowCooldown: false,
        dropScreenPoint: panelFrame.origin
      )
      refreshSpatialTrackingTimerCadence()

    case .headroomTooTight(let win):
      // Host window dragged tight against menu bar (< 28pt) or maximized/fullscreen -> hop gracefully down to desktop
      clearPinnedWindowHost()
      floatingStage.showPrimaryBubble("「\(win.ownerName)」顶到菜单栏啦，我先下来～", duration: 1.9)
      if currentPrimaryIntent == "sit.ledge" {
        _ = commitPrimaryTransition(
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
      if currentPrimaryIntent == "sit.ledge" {
        _ = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "窗沿被遮挡起身", applyRefractoryLock: false)
        )
      }
      if registry.activeSpatialMode == .windowTopEdge,
         let alt = windowGeometrySensor.queryBestStandableWindowForSit(
           excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
           nowMs: nowMs
         ) {
        let edgeInset: CGFloat = 14.0
        let minX = CGFloat(alt.frame.x) + edgeInset
        let maxX = max(minX, CGFloat(alt.frame.x + alt.frame.width) - panelFrame.width - edgeInset)
        let destX = round(min(max(CGFloat(alt.frame.x) + CGFloat(alt.frame.width) * 0.65 - panelFrame.width * 0.5, minX), maxX))
        let destY = round(CGFloat(alt.frame.y + alt.frame.height) - floatingStage.primaryFootLocalY - 1.5)
        activeWindowHost = PerchedWindowHost(windowNumber: alt.windowNumber, ownerName: alt.ownerName, lastFrame: alt.frame, occludedSinceMs: nil)
        wasPerchedOnWindow = true
        lastPerchedWindowNumber = alt.windowNumber
        floatingStage.patrolBoundsOverride = (minX: minX, maxX: maxX)
        floatingStage.setPrimaryPerchedOnWindowEdge(true)
        _ = performLocomotionMove(to: NSPoint(x: destX, y: destY), source: "遮挡自动换窗", label: "避让跃至「\(alt.ownerName)」", nowMs: nowMs)
        floatingStage.showPrimaryBubble("被挡住啦，跳到「\(alt.ownerName)」这边～", duration: 1.8)
      } else {
        floatingStage.showPrimaryBubble("「\(win.ownerName)」被挡住啦，先回桌面～", duration: 1.8)
        returnPetToDesktopRestingSpot(animated: true)
      }
      refreshSpatialTrackingTimerCadence()
    }
  }

  /// Tracks the active floating window side edge while in `peek.edge` so Naiwa's 3 fingers stay
  /// 0.00px glued when the user moves/resizes the window, and smoothly self-retracts if closed/occluded!
  public func pollActiveSidePeekHostNow(nowMs: Int64 = CoreClock.nowMs()) {
    guard !isSidePeekInTransit,
          let host = activeSidePeekHost,
          let winNum = host.windowNumber,
          floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = floatingStage.primaryActorScreenFrame else {
      return
    }
    let status = windowGeometrySensor.queryTrackedSidePeekStatus(
      windowNumber: winNum,
      edge: host.edge,
      targetCenterY: panelFrame.midY,
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
      nowMs: nowMs
    )
    applyTrackedSidePeekStatus(status, expectedWindowNumber: winNum, nowMs: nowMs)
  }

  private func pollActiveSidePeekHostAsync(nowMs: Int64 = CoreClock.nowMs()) {
    guard !isSidePeekInTransit,
          let host = activeSidePeekHost,
          let winNum = host.windowNumber,
          floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics,
          let panelFrame = floatingStage.primaryActorScreenFrame else {
      return
    }
    windowGeometrySensor.queryTrackedSidePeekStatusAsync(
      windowNumber: winNum,
      edge: host.edge,
      targetCenterY: panelFrame.midY,
      excludedWindowNumbers: floatingStage.mountedActorWindowNumbers,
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
          floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics else {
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
        let newOrigin = floatingStage.primarySidePeekOrigin(
          for: win.frame,
          edge: host.edge,
          screenVisibleFrame: win.screenVisibleFrame
        )
        floatingStage.setPrimaryActorOrigin(newOrigin, animated: false)
      }
    case .occluded:
      let since = host.occludedSinceMs ?? nowMs
      host.occludedSinceMs = since
      activeSidePeekHost = host
      guard nowMs - since >= 350 else { return }
      if currentPrimaryIntent == "peek.edge" {
        cancelAllSceneChoreography(dismissQBE: true)
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
        _ = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "偷瞄窗边被遮挡缩回", applyRefractoryLock: false)
        )
        floatingStage.showPrimaryThought("被挡住啦，先缩回去…", mood: .curious, duration: 2.2)
      }
    case .clearanceTooTight, .vanished:
      if currentPrimaryIntent == "peek.edge" {
        cancelAllSceneChoreography(dismissQBE: true)
        activeBehaviorRemainingSeconds = 0
        activeBehaviorTitle = nil
        let msg = (status == .vanished) ? "诶？窗口收起来了，先撤～" : "窗边空间不够啦，先缩回去～"
        _ = commitPrimaryTransition(
          PetStateTransitionRequest(targetIntent: "idle.front", source: .spatialSafety, reason: "偷瞄窗口变化自动缩回", applyRefractoryLock: false)
        )
        floatingStage.showPrimaryThought(msg, mood: .curious, duration: 2.2)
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
    guard floatingStage.isActive,
          !isLiftedNow,
          !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics else {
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
    guard registry.activeSpatialMode == .windowTopEdge, windowGeometrySensor.isEnabled else {
      stopSpatialTrackingTimer()
      return
    }
    var nextWorld = worldState
    windowGeometrySensor.sample(into: &nextWorld, nowMs: nowMs)
    worldState = nextWorld
    if windowGeometrySensor.lastPollDidMove {
      fastTrackingUntilMs = nowMs + 1_200
    }
    if windowGeometrySensor.hasSyntheticOverride {
      resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: !windowGeometrySensor.lastPollDidMove)
    }
    refreshSpatialTrackingTimerCadence()
  }

  public func resolveSpatialAnchorIfNeeded(
    nowMs: Int64,
    applyMovement: Bool,
    animate: Bool,
    isExplicitSpatialCommand: Bool = false
  ) {
    // While actively docked to a floating window's side edge (`peek.edge` or its retract clip),
    // never let the top-edge adapter yank Naiwa away from her 3D-overlap border!
    if let peekHost = activeSidePeekHost {
      let sideLabel = (peekHost.edge == .left) ? "左沿" : "右沿"
      let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
      spatialResolution = SpatialAnchorResolution(
        mode: registry.activeSpatialMode,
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
      floatingStage.setPrimaryPerchedOnWindowEdge(true)
      let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
      let edgeInset: Double = (currentPrimaryIntent == "sleep.prone" || currentPrimaryIntent == "sleep.supine") ? 26.0 : 12.0
      let minX = host.lastFrame.x + edgeInset
      let maxX = max(minX, host.lastFrame.x + host.lastFrame.width - Double(panelFrame.width) - edgeInset)
      let contactY = Double(floatingStage.primaryWindowContactLocalY(forIntent: currentPrimaryIntent))
      let targetY = round(host.lastFrame.y + host.lastFrame.height - contactY - 1.5)
      spatialResolution = SpatialAnchorResolution(
        mode: registry.activeSpatialMode,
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
        if windowGeometrySensor.hasSyntheticOverride {
          pollActiveWindowHostNow(nowMs: nowMs)
        } else {
          pollActiveWindowHostAsync(nowMs: nowMs)
        }
      }
      return
    }
    let panelFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let vf: NSRect
    let nowWall = CACurrentMediaTime()
    if !isExplicitSpatialCommand,
       registry.activeSpatialMode == .freeDesktop,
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

    let detachRem = memorySnapshot.remainingSeconds(forKind: "window_detached_cooldown", nowMs: nowMs)
    let ctx = SpatialAnchorContext(
      currentPanelFrame: CoreRect(x: panelFrame.origin.x, y: panelFrame.origin.y, width: panelFrame.width, height: panelFrame.height),
      screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
      footLocalY: Double(floatingStage.primaryWindowContactLocalY(forIntent: currentPrimaryIntent)),
      world: worldState,
      detachCooldownRemainingSeconds: detachRem,
      isUserDraggingPet: isLiftedNow,
      nowMs: nowMs
    )
    let resolved = registry.activeSpatialAdapter.resolve(context: ctx)
    if resolved != spatialResolution {
      spatialResolution = resolved
    }
    if registry.activeSpatialMode == .windowTopEdge {
      floatingStage.setPrimaryPerchedOnWindowEdge(resolved.isPerchedOnWindow)
    }

    // Never yank Naiwa off mid-performance (`emotion.laugh` / `emotion.happy` / `action.rain_walk` / `sleep.prone` /
    // `emotion.grievance` / active QBE / transitions / side-peek transit) when the user merely switches foreground windows!
    // Explicit user commands ("站到窗顶") still allow perching from sustained states like `emotion.grievance`.
    let deferAutomaticSpatialMove = isSidePeekInTransit
      || Self.isOneShotIntent(currentPrimaryIntent)
      || stateMachine.phase.isLockedTransition
      || (!isExplicitSpatialCommand && (
        stateMachine.activeQBESceneKey != nil
        || currentPrimaryIntent == "sleep.prone"
        || currentPrimaryIntent == "emotion.grievance"
        || currentPrimaryIntent == "crash.dizzy"
      ))

    guard applyMovement, floatingStage.isActive, !isLiftedNow, !isFallingFromPickup,
          !floatingStage.isPerformingAnyMidairPhysics, !deferAutomaticSpatialMove else { return }

    if resolved.isPerchedOnWindow, let target = resolved.targetOrigin {
      if !wasPerchedOnWindow {
        lastDesktopRestingOrigin = panelFrame.origin
      }
      floatingStage.patrolBoundsOverride = (minX: CGFloat(resolved.patrolMinX), maxX: CGFloat(resolved.patrolMaxX))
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
        affectState = registry.affectAdapter.apply(event: .windowPerched(appName: app), world: worldState, nowMs: nowMs)
        registry.memoryAdapter.recordEpisodicEvent("perch", nowMs: nowMs)
        if let winNum = resolved.perchedWindowNumber {
          scheduleCozyWindowSitAfterLanding(windowNumber: winNum, ownerName: app, delaySeconds: 2.4)
        }
      } else {
        // Same window being dragged smoothly by user: follow glued to titlebar with zero jump jitter!
        floatingStage.setPrimaryActorOrigin(dest, animated: animate)
      }
    } else {
      floatingStage.patrolBoundsOverride = nil
      if wasPerchedOnWindow {
        wasPerchedOnWindow = false
        lastPerchedWindowNumber = nil
        returnPetToDesktopRestingSpot(animated: true)
        let reason = resolved.fallbackReason ?? "切换回自由桌面"
        if lastLoggedFallbackReason != reason {
          lastLoggedFallbackReason = reason
          recordCausalTrace(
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
      } else if registry.activeSpatialMode == .windowTopEdge, let reason = resolved.fallbackReason, lastLoggedFallbackReason != reason {
        lastLoggedFallbackReason = reason
        recordCausalTrace(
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
    let panelW = floatingStage.primaryActorScreenFrame?.width ?? 196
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
      floatingStage.setPrimaryActorOrigin(resting, animated: false)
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
    preferParabola: Bool = false
  ) -> ParabolicJumpPlan? {
    let currentFrame = floatingStage.primaryActorScreenFrame ?? NSRect(x: 1100, y: 28, width: 196, height: 196)
    let screen = NSScreen.screens.first(where: { $0.frame.contains(targetOrigin) })
      ?? NSScreen.screens.first(where: { $0.frame.intersects(currentFrame) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)

    let fromPt = CorePoint(x: currentFrame.origin.x, y: currentFrame.origin.y)
    let toPt = CorePoint(x: targetOrigin.x, y: targetOrigin.y)
    let cfg = locomotionConfig

    let screenCoreRect = CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height)
    let hopWaypoints = ParabolicJumpLocomotionAdapter.splitMultiHopTargets(from: fromPt, to: toPt)
    let locomotion = preferParabola ? ParabolicJumpLocomotionAdapter() : registry.activeLocomotionAdapter
    var plannedLegs: [ParabolicJumpPlan] = []
    var legStart = fromPt
    for waypoint in hopWaypoints {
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
      stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
      floatingStage.performParabolicJumpSequence(
        plans: plannedLegs,
        showLandingDust: cfg.landingDustEnabled,
        onLanded: { [weak self] in
          guard let self, !self.isLiftedNow, !self.isFallingFromPickup else { return }
          if playLandingPose {
            _ = self.commitPrimaryTransition(
              PetStateTransitionRequest(targetIntent: "jump.land", source: .spatialSafety, reason: "\(label)缓冲落地", applyRefractoryLock: false)
            )
            self.activeBehaviorRemainingSeconds = 0
            self.activeBehaviorTitle = Self.intentTitle("jump.land")
          }
          if let b = onLandedBubble {
            self.floatingStage.showPrimaryBubble(b.text, style: b.style, duration: b.duration)
          }
          self.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
        }
      )
      let totalDist = plannedLegs.reduce(0.0) { $0 + $1.distancePt }
      let maxArc = plannedLegs.map(\.arcHeightAboveHighest).max() ?? firstPlan.arcHeightAboveHighest
      let totalMs = Int(round(plannedLegs.reduce(0.0) { $0 + $1.totalSeconds } * 1000))
      let hopBadge = plannedLegs.count > 1 ? "二连蛙跳抛物线" : "抛物线跳跃"
      recordCausalTrace(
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

    floatingStage.setPrimaryActorOrigin(targetOrigin, animated: true)
    floatingStage.triggerPrimaryLandingBounce()
    recordCausalTrace(
      category: .spatial,
      source: source,
      headline: "\(label)（柔和滑动）",
      humanSummary: "使用 \(registry.activeLocomotionAdapter.displayName) 平滑到达 (\(Int(toPt.x)), \(Int(toPt.y)))",
      steps: [
        CausalTraceStep(stage: "位移执行", headline: registry.activeLocomotionAdapter.displayName, detail: "目标：(\(Int(toPt.x)), \(Int(toPt.y)))"),
      ],
      nowMs: nowMs
    )
    return nil
  }

  // MARK: - User Presence Event Hooks

  public func handleUserReturned(awaySeconds: Double) {
    let nowMs = CoreClock.nowMs()
    let mins = max(1, Int(round(awaySeconds / 60.0)))
    registry.memoryAdapter.recordWorking(
      kind: "user_returned",
      title: "主人离开 \(mins) 分钟刚回来",
      detail: "迎客记忆生效 35 秒，提升顶胯舞迎客意愿",
      ttlSeconds: 35,
      intensity: 1.5,
      nowMs: nowMs
    )
    registry.memoryAdapter.recordEpisodicEvent("return_greeting", nowMs: nowMs)
    affectState = registry.affectAdapter.apply(event: .userReturned(awaySeconds: awaySeconds), world: worldState, nowMs: nowMs)

    if currentPrimaryIntent == "idle.front",
       activeBlockReason == nil,
       !isLiftedNow,
       !isFallingFromPickup,
       activeBehaviorRemainingSeconds == 0 {
      if awaySeconds >= 1_200 {
        let longPool = [NaiwaExpansionPoseCatalog.armsCrossed, NaiwaExpansionPoseCatalog.chinRestProne]
        let entry = "哼，丢下我整整 \(mins) 分钟才回来…才没有一直在等你呢"
        if launchExpansionPoseReaction(
          from: longPool,
          source: "久别重逢迎客",
          writeSource: .autonomousTimer,
          customEntryLine: entry,
          nowMs: nowMs
        ) == nil {
          floatingStage.showPrimaryBubble(entry, duration: 3.0)
        }
      } else {
        let warmPool = [NaiwaExpansionPoseCatalog.cheekRest, NaiwaExpansionPoseCatalog.chinRestSquat]
        let entry = "你回来啦！我在这儿乖乖守了 \(mins) 分钟～"
        if launchExpansionPoseReaction(
          from: warmPool,
          source: "归来暖心迎客",
          writeSource: .autonomousTimer,
          customEntryLine: entry,
          nowMs: nowMs
        ) == nil {
          floatingStage.showPrimaryBubble(entry, duration: 2.6)
        }
      }
    } else {
      floatingStage.showPrimaryBubble("你回来啦！本蛙等你好久～", duration: 2.2)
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

  public func handleUserLongIdle() {
    let nowMs = CoreClock.nowMs()
    affectState = registry.affectAdapter.apply(event: .userIdleLong, world: worldState, nowMs: nowMs)
    if currentPrimaryIntent == "idle.front",
       activeBlockReason == nil,
       !isLiftedNow,
       !isFallingFromPickup,
       activeBehaviorRemainingSeconds == 0 {
      let soloPool = [
        NaiwaExpansionPoseCatalog.chinRestProne,
        NaiwaExpansionPoseCatalog.chinRestSquat,
        NaiwaExpansionPoseCatalog.shadowBox,
      ]
      _ = launchExpansionPoseReaction(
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

  private func syncAudioSilenceContext() {
    NativeAudioPlayer.shared.isStageHidden = !floatingStage.isActive
    NativeAudioPlayer.shared.isContextSilenced =
      isFocusProtectedNow || initiativeLevel == .silent || !floatingStage.isActive
  }

  public func refreshAllPlaneSnapshots(
    nowMs: Int64,
    applySpatialMovement: Bool,
    animatePerch: Bool = false,
    isExplicitSpatialCommand: Bool = false
  ) {
    syncAudioSilenceContext()
    var nextWorld = worldState
    registry.sampleWorld(into: &nextWorld, nowMs: nowMs)
    worldState = nextWorld
    registry.memoryAdapter.pruneExpired(nowMs: nowMs)
    memorySnapshot = registry.memoryAdapter.snapshot(nowMs: nowMs)
    affectState = registry.affectAdapter.currentState
    syncLivingEmotionToStage()
    resolveSpatialAnchorIfNeeded(
      nowMs: nowMs,
      applyMovement: applySpatialMovement,
      animate: animatePerch,
      isExplicitSpatialCommand: isExplicitSpatialCommand
    )
    liveDecisionPreview = registry.activeCognitionAdapter.evaluate(context: buildCognitionContext(nowMs: nowMs))
    adapterTelemetries = registry.allAdapterTelemetries(nowMs: nowMs)
    syncTracesFromHub()
  }

  private func buildCognitionContext(nowMs: Int64) -> CognitionContext {
    // Evaluate if window perching is currently feasible (even when mode is freeDesktop or already resolved)
    let canPerch: Bool
    let rejectReason: String?
    if registry.activeSpatialMode == .windowTopEdge {
      canPerch = spatialResolution.isPerchedOnWindow || (spatialResolution.fallbackReason == nil && worldState.frontmostWindow != nil)
      rejectReason = spatialResolution.fallbackReason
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
      currentIntent: currentPrimaryIntent,
      allowPatrol: rules.allowAutonomousPatrol,
      allowDance: rules.allowAutonomousDance,
      patrolDurationSeconds: rules.patrolWarmupSeconds + max(rules.patrolStrutSeconds, rules.patrolWarmupSeconds + 4),
      windowPerchEnabled: registry.activeSpatialMode == .windowTopEdge,
      isCurrentlyPerchedOnWindow: spatialResolution.isPerchedOnWindow,
      canPerchOnWindowNow: canPerch,
      windowPerchRejectReason: rejectReason,
      feedingEnabled: registry.feedingAdapter.isEnabled,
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
      CausalTraceStep(stage: "1. 感知世界", headline: worldState.humanSummary, detail: spatialResolution.statusSummary),
      CausalTraceStep(stage: "2. 情感记忆", headline: "\(affectState.emotion.label)（精\(Int(round(affectState.energy))) 心\(Int(round(affectState.mood))) 聊\(Int(round(affectState.boredom))) 亲\(Int(round(affectState.affection)))）", detail: memText),
      CausalTraceStep(stage: "3. 效用打分", headline: decision.adapterName, detail: topScores),
      CausalTraceStep(stage: "4. 门控裁决", headline: decision.wasBlocked ? "已拦截" : "放行执行", detail: decision.blockReason ?? decision.summary),
      CausalTraceStep(stage: "5. 具身路由", headline: decision.chosenAction?.label ?? "原地守候", detail: routeDetail),
    ]
  }

  private func recordCausalTrace(
    category: CausalTraceCategory,
    source: String,
    headline: String,
    humanSummary: String,
    steps: [CausalTraceStep],
    candidatesSnapshot: [CandidateUtilityScore] = [],
    traceId: String = String(UUID().uuidString.prefix(8)).lowercased(),
    nowMs: Int64 = CoreClock.nowMs()
  ) {
    registry.observability.record(CausalTraceRecord(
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

  private func syncTracesFromHub() {
    causalTraces = registry.observability.traces
  }

  public var currentPrimaryIntent: String {
    kernel.currentPrimaryIntent ?? "idle.front"
  }

  private func settleToIdleIfActive(source: String, reason: String) {
    let nowMs = stateMachine.nowMs()
    pendingFollowUpStages.removeAll()
    cancelSidePeekTransit(clearOcclusion: true)
    cancelAllSceneChoreography(dismissQBE: true)
    stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: false, nowMs: nowMs)
    stopSprintModeIfActive()
    let current = currentPrimaryIntent
    if current == "sleep.prone" {
      // Preserve calm continuous sleep when entering silent mode or fullscreen focus lock (zero jarring wake-up!)
      isContinuousSilentSleep = true
      activeBehaviorRemainingSeconds = 0
      activeBehaviorTitle = Self.intentTitle("sleep.prone")
      appendAudit(category: .blocked, source: source, headline: "静默保持坐地打盹", detail: reason)
      return
    }
    activeBehaviorRemainingSeconds = 0
    activeBehaviorTitle = nil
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
      appendAudit(
        category: .blocked,
        source: source,
        headline: "拦截并收势：\(Self.intentTitle(current)) → 得意待机",
        detail: reason + (chain.isEmpty ? "" : "｜衔接：\(chain.joined(separator: " → "))")
      )
      recordCausalTrace(
        category: .blocked,
        source: source,
        headline: "专注保护收势 → 得意待机",
        humanSummary: reason,
        steps: [CausalTraceStep(stage: "专注门控", headline: "收势待机", detail: reason)]
      )
    } else {
      appendAudit(
        category: .blocked,
        source: source,
        headline: "自主大脑已静默锁定",
        detail: reason
      )
      recordCausalTrace(
        category: .blocked,
        source: source,
        headline: "静默锁定",
        humanSummary: reason,
        steps: [CausalTraceStep(stage: "专注门控", headline: "保持静默", detail: reason)]
      )
    }
  }

  private func appendAudit(category: PetAuditCategory, source: String, headline: String, detail: String) {
    auditLog.insert(
      PetAuditEntry(category: category, source: source, headline: headline, detail: detail),
      at: 0
    )
    if auditLog.count > 60 {
      auditLog.removeLast(auditLog.count - 60)
    }
  }

  private static func initialCountdown(for level: InitiativeLevel, pace: PetPaceTier) -> Int {
    let r = pace.intervalRange
    switch level {
    case .silent: return r.upperBound
    case .low: return (r.lowerBound + r.upperBound) / 2
    case .balanced, .custom: return r.lowerBound
    }
  }

  private static func nextRandomInterval(for pace: PetPaceTier) -> Int {
    Int.random(in: pace.intervalRange)
  }

  /// Maps live `AffectState`, short-term working memory, and continuous Layer 2 stimulus field into one of the
  /// 5 sculpted stop-motion clay resting expressions (`calm`, `happy`, `curious`, `drowsy`, `grumpy`).
  public func syncLivingEmotionToStage() {
    let hasRapidPoke = memorySnapshot.workingItems.contains { $0.kind == "rapid_poke" }
    let hasRecentFeed = memorySnapshot.workingItems.contains { $0.kind == "recent_feed" }
    let stim = stateMachine.stimulusField.snapshot(at: stateMachine.nowMs())
    let peakThreshold = stateMachine.stimulusField.config.agitationPeakThreshold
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
    floatingStage.setPrimaryLivingEmotion(nextKey)
  }

  /// Plays the legacy 1.38s wink clip strictly as a one-shot playful fidget (`fidget.wink`),
  /// never looping on resting idle.
  public func triggerCheekyWink(source: String = "彩蛋动作") {
    pendingFollowUpStages.removeAll()
    stopSprintModeIfActive()
    _ = commitPrimaryTransition(PetStateTransitionRequest(targetIntent: "fidget.wink", source: .explicitMenu, reason: source))
    activeBehaviorTitle = Self.intentTitle("fidget.wink")
    activeBehaviorRemainingSeconds = 2
  }

  public nonisolated static func intentTitle(_ intentId: String) -> String {
    if intentId == BasicDanceCatalog.water { return "递水提醒" }
    if let title = BasicDanceCatalog.titles[intentId] { return title }
    switch intentId {
    case "idle.front": return "松弛待机"
    case "fidget.wink": return "得意眨眼"
    case "emotion.happy": return "开心微笑"
    case "emotion.shy": return "害羞脸红"
    case "emotion.laugh": return "大笑打滚"
    case "emotion.curious": return "好奇盯看"
    case "emotion.drowsy": return "犯困打盹"
    case "emotion.grievance": return "委屈抱肚"
    case "emotion.calm_heal": return "忧郁释怀"
    case "sit.ledge": return "窗沿坐姿"
    case "peek.edge": return "探头偷瞄"
    case "sleep.prone": return "坐地打盹"
    case "sleep.supine": return "仰面睡觉"
    case "think.front": return "托腮审视"
    case "walk.normal": return "自然步行"
    case "walk.strut": return "拽步走路"
    case "run.sprint": return "奔跑冲刺"
    case "dance.hip": return "左右顶胯舞"
    case "pickup.flail": return "被拎起扑腾"
    case "pickup.fall": return "悬空下坠"
    case "pickup.showcase": return "被拎起全戏"
    case "jump.land": return "腾跃稳落"
    case "action.rain_walk": return "在雨中漫步"
    case "crash.dizzy": return "摔晕冒星"
    case "eat.chew_sweet": return "咔嚓啃零嘴"
    case "eat.drink_sip": return "咕嘟吸果汁"
    case "eat.pop_zing": return "噼啪跳跳糖"
    case "eat.spicy_burst": return "嘶哈喷火辣"
    case "plugin.buffer.swallow": return "吞卡入肚"
    case "plugin.buffer.spit": return "噗地吐卡"
    case NaiwaExpansionPoseCatalog.chinRestStand: return "单手托腮"
    case NaiwaExpansionPoseCatalog.chinRestSquat: return "蹲姿托腮"
    case NaiwaExpansionPoseCatalog.chinRestProne: return "趴地托腮"
    case NaiwaExpansionPoseCatalog.cheekRest: return "歪头托腮"
    case NaiwaExpansionPoseCatalog.kungfu: return "功夫马步"
    case NaiwaExpansionPoseCatalog.battleStance: return "战斗双拳"
    case NaiwaExpansionPoseCatalog.highKick: return "功夫飞踢"
    case NaiwaExpansionPoseCatalog.shadowBox: return "打空气拳"
    case NaiwaExpansionPoseCatalog.greenGloves: return "绿手套拳"
    case NaiwaExpansionPoseCatalog.defiance: return "以下犯上"
    case NaiwaExpansionPoseCatalog.fingerWag: return "单指挑衅"
    case NaiwaExpansionPoseCatalog.armsCrossed: return "抱臂不爽"
    case NaiwaExpansionPoseCatalog.typingWork: return "赛博敲键盘"
    default: return intentId
    }
  }

  private func pickPlayablePokeCounterPose() -> String? {
    let formId = kernel.stateStore.profile.activeFormId
    let playable = NaiwaExpansionPoseCatalog.pokeCounterIntents.filter {
      NaiwaExpansionPoseCatalog.isPlayable($0, in: kernel.packRegistry, formId: formId)
    }
    guard !playable.isEmpty else { return nil }
    let chosen = playable[bubbleCycleIndex % playable.count]
    bubbleCycleIndex += 1
    return chosen
  }
}

/// One staged inner-thought beat displayed inside Naiwa's billowing Thought Cloud while composing a reply.
public struct NaiwaThinkingBeat: Equatable, Sendable {
  public let text: String
  public let mood: PetThoughtMood

  public init(text: String, mood: PetThoughtMood) {
    self.text = text
    self.mood = mood
  }
}

/// Creative, authentic INFP Naiwa inner-monologue theater triggered the instant the user sends a message.
/// Zero generic AI clichés ("正在思考中"); instead blends context-aware Beat-0 reactions with whimsical
/// overthinking escalations when a remote model takes longer.
public enum NaiwaThinkingTheater {
  public static func makeBeatSequence(for userMessage: String, seed: Int) -> [NaiwaThinkingBeat] {
    let lower = userMessage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let s = abs(seed &+ lower.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })

    let beat0 = pickBeat0(for: lower, seed: s)
    let beat1 = escalationBeat1[s % escalationBeat1.count]
    let beat2 = escalationBeat2[(s / 3) % escalationBeat2.count]
    let beat3 = escalationBeat3[(s / 7) % escalationBeat3.count]
    return [beat0, beat1, beat2, beat3]
  }

  private static func pickBeat0(for lower: String, seed: Int) -> NaiwaThinkingBeat {
    if containsAny(lower, ["顶胯", "扭胯", "跳舞", "跳个舞", "跳段舞", "扭一扭", "拽步", "巡街", "六亲不认", "dance", "strut"]) {
      let pool = [
        "欸…点名要看这个吗，先确认下周围没人…",
        "表面装作犹豫三秒，其实腿已经先准备好了…",
        "虽然脸上毫无波澜，但内心已经起拍子了…",
        "行吧…既然是你开口，那就稍微放飞一下…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .music)
    }
    if containsAny(lower, ["可爱", "喜欢", "夸", "乖", "好棒", "爱", "萌", "厉害", "优秀", "真好", "贴贴", "抱抱"]) {
      let pool = [
        "欸…突然夸我干嘛，先别慌，装作很淡定…",
        "等等，这算偏爱吗…嘴角压不住了压一下…",
        "完了完了，该谦虚还是直接承认啊…",
        "耳朵有点发烫…让我把表情先摆正再回你…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .cozy)
    }
    if containsAny(lower, ["累", "烦", "难过", "崩", "加班", "熬夜", "压力", "好困", "头疼", "难受", "丧", "焦虑", "emo", "委屈"]) {
      let pool = [
        "听起来好辛苦…我要怎么接才不像敷衍的安慰…",
        "先抱抱还是先递块燕麦饼呢…好纠结…",
        "想说句真正能让你松一口气的话，认真攒一下…",
        "悄悄收起发癫模式，组织一句暖一点的回应…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .cozy)
    }
    if containsAny(lower, ["吃", "饿", "饭", "奶茶", "咖啡", "零食", "烧烤", "火锅", "宵夜", "甜品", "饼", "面"]) {
      let pool = [
        "说到吃的…肚子怎么比脑子先反应了…",
        "等下，先想怎么回你，别只顾着馋…",
        "脑子里已经飘过一盘热乎乎的宵夜了…",
        "偷偷咽一下口水，假装自己在认真思考…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .hungry)
    }
    if containsAny(lower, ["代码", "bug", "报错", "需求", "上线", "接口", "gpu", "模型", "设计", "面板", "测试", "编译", "程序"]) {
      let pool = [
        "听起来是硬核正事…把小绿眼眯起来认真想想…",
        "假装自己也是资深架构蛙，先点头沉思…",
        "在内存里疯狂翻找一句不拖后腿的回应…",
        "大脑 CPU 拉满了，顺便帮你盯紧别出 bug…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .coding)
    }
    if containsAny(lower, ["笨", "傻", "丑", "胖", "哈哈", "笑死", "发癫", "摸鱼", "懒", "菜", "调皮", "欠揍"]) {
      let pool = [
        "等一下，这是在逗我还是嫌弃我？先记小本本…",
        "脑子里闪过三条反击，但都不太敢发…",
        "装高冷还是顺势装傻呢…在线急…",
        "小爪子已经攥紧了，容我想一句体面回嘴…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .laugh)
    }
    if containsAny(lower, ["?", "？", "怎么", "为什么", "啥", "什么", "哪里", "吗", "能不能", "是不是"]) {
      let pool = [
        "这个问题有点深度…让我翻翻小脑瓜库存…",
        "等等，先假装很懂地捋一遍逻辑…",
        "唔…要是答错了会不会被嫌弃呆啊…",
        "小绿眼转了两圈，正在拼一个靠谱答案…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .curious)
    }
    if lower.count <= 6 && containsAny(lower, ["你好", "嗨", "hi", "hello", "在吗", "早安", "晚安", "早", "喂", "奶蛙", "哈喽"]) {
      let pool = [
        "在的在的！刚刚其实没发呆…大概吧…",
        "终于叫我了，先清清嗓子再自然地回…",
        "秒回会不会显得太闲了，默数一秒…",
        "收到信号！正把两只小短手放整齐准备接话…",
      ]
      return NaiwaThinkingBeat(text: pool[seed % pool.count], mood: .thinking)
    }
    let generalPool: [NaiwaThinkingBeat] = [
      NaiwaThinkingBeat(text: "打好了三句话，全删了，重新组织一下…", mood: .thinking),
      NaiwaThinkingBeat(text: "等等，回复带句号会不会显得太冷漠啊…", mood: .curious),
      NaiwaThinkingBeat(text: "脑内已经演完五集连续剧，现实还没吐出第一个字…", mood: .thinking),
      NaiwaThinkingBeat(text: "刚才飘过一个绝妙的点子——坏了，一眨眼飞走了…", mood: .daydream),
      NaiwaThinkingBeat(text: "如果突然说“宇宙的尽头是燕麦饼”会不会很怪…", mood: .daydream),
      NaiwaThinkingBeat(text: "正在把满脑子感叹号翻译成克制的一句话…", mood: .thinking),
      NaiwaThinkingBeat(text: "这句听起来像不像正常人类…哦我是奶蛙那没事了…", mood: .laugh),
      NaiwaThinkingBeat(text: "小脑瓜正在超频运转，顺便走神了 0.3 秒…", mood: .thinking),
      NaiwaThinkingBeat(text: "一边想怎么回你，一边偷偷瞄你有没有在等…", mood: .curious),
      NaiwaThinkingBeat(text: "先深呼吸，把乱七八糟的脑补叠整齐再递给你…", mood: .thinking),
    ]
    return generalPool[seed % generalPool.count]
  }

  private static let escalationBeat1: [NaiwaThinkingBeat] = [
    NaiwaThinkingBeat(text: "打好了两版草稿又全删了，再换个自然点的说法…", mood: .thinking),
    NaiwaThinkingBeat(text: "加波浪号会不会太热情，不加又像在冷战…", mood: .curious),
    NaiwaThinkingBeat(text: "脑子突然拐弯想到昨晚的燕麦饼，拉回来拉回来…", mood: .hungry),
    NaiwaThinkingBeat(text: "刚才那句太像客套话了，撕掉重写，要真诚一点…", mood: .thinking),
    NaiwaThinkingBeat(text: "小爪子在空气里比划了半天，快把句子拼顺了…", mood: .thinking),
  ]

  private static let escalationBeat2: [NaiwaThinkingBeat] = [
    NaiwaThinkingBeat(text: "头顶好像有点冒烟了，快拼好最后半句了…", mood: .thinking),
    NaiwaThinkingBeat(text: "正在把三百字内心戏压缩成一小句，稍等一下下…", mood: .thinking),
    NaiwaThinkingBeat(text: "小绿眼已经在转圈圈了，灵感马上落地…", mood: .curious),
    NaiwaThinkingBeat(text: "刚才那版太正经了，偷偷加一点点奶蛙私货…", mood: .laugh),
  ]

  private static let escalationBeat3: [NaiwaThinkingBeat] = [
    NaiwaThinkingBeat(text: "不是卡住了！是在极其慎重地斟酌用词…", mood: .thinking),
    NaiwaThinkingBeat(text: "深呼吸…好，就决定发这一版绝不改了…", mood: .thinking),
    NaiwaThinkingBeat(text: "再给我一眨眼，马上把想好的话端出来…", mood: .thinking),
  ]

  private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
    keywords.contains { text.contains($0) }
  }
}


// Track turning points so high-frequency mouse events accumulate toward a swing,
// supporting continuous multi-spit while held aloft (3 reversals for 1st spit, then every 2 reversals >= 0.58s).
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
