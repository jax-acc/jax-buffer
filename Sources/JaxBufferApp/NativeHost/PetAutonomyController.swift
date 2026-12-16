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
  @ObservationIgnored private(set) lazy var transitions = PetTransitionCoordinator(facade: self)
  @ObservationIgnored private(set) lazy var behavior = PetBehaviorScheduler(facade: self)
  @ObservationIgnored private(set) lazy var locomotion = PetLocomotionController(facade: self)
  @ObservationIgnored private(set) lazy var interaction = PetInteractionController(facade: self)
  @ObservationIgnored private(set) lazy var theater = NaiwaThinkingTheater(facade: self)

  let kernel: PetKernel
  var catalog: DeclarativeCatalog { kernel.packRegistry.catalog ?? AssetRootLocator.defaultCatalog }
  let settingsStore: SettingsStore
  let floatingStage: DesktopFloatingStageAdapter
  let telemetryProducer: DesktopTelemetryProducer

  // Pluggable 5-Plane Adapter Registry & Built-In Sensors
  public let registry: DigitalHumanAdapterRegistry
  public let appContextSensor: MacOSAppContextSensor
  public let userIdleSensor: MacOSUserIdleSensor
  public let windowGeometrySensor: MacOSWindowGeometrySensor
  public let brainSecretStore: any BrainSecretStore
  public let brainProviderRegistry: BrainProviderRegistry
  public let slowBrainSlot: ModelBackedSlowBrainSlot
  /// Single authoritative 4-layer PetCore interaction & lifecycle state machine
  /// (Layer 1 Gesture -> Layer 2 Stimulus Field -> Layer 3 P0-P3 Arbiter & 350ms Exit Buffer -> Layer 4 Declarative Scene Scripts).
  public var stateMachine: PetActionStateMachine { transitions.stateMachine }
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

  public var activeSidePeekHost: SidePeekWindowHost? { locomotion.activeSidePeekHost }
  public var isSidePeekInTransit: Bool { locomotion.isSidePeekInTransit }
  public var activeWindowHost: PerchedWindowHost? { locomotion.activeWindowHost }
  public var isSprintPreviewActive: Bool { locomotion.isSprintPreviewActive }

  public var rules: PetM2RulesConfig
  public var isAutonomyPausedManually: Bool {
    get { behavior.isAutonomyPausedManually }
    set { behavior.isAutonomyPausedManually = newValue }
  }
  public var isSimulatedFocusLocked: Bool {
    get { behavior.isSimulatedFocusLocked }
    set { behavior.isSimulatedFocusLocked = newValue }
  }
  public var observedAppName: String { behavior.observedAppName }
  public var observedAppFullscreen: Bool { behavior.observedAppFullscreen }
  public var isLiftedNow: Bool { interaction.isLiftedNow }
  public var isFallingFromPickup: Bool { locomotion.isFallingFromPickup }
  public var lastInteractionSummary: String { interaction.lastInteractionSummary }

  public var secondsUntilNextDecision: Int { behavior.secondsUntilNextDecision }
  public var activeBehaviorRemainingSeconds: Int { behavior.activeBehaviorRemainingSeconds }
  public var activeBehaviorTitle: String? { behavior.activeBehaviorTitle }
  /// Optional queued follow-up stages (used by 2-stage patrol & full 4-state locomotion showcase!).
  public var pendingFollowUpStages: [(intentId: String, title: String, holdSeconds: Int, source: String)] { transitions.pendingFollowUpStages }
  public var pendingFollowUpStage: (intentId: String, title: String, holdSeconds: Int, source: String)? { transitions.pendingFollowUpStage }
  public var auditLog: [PetAuditEntry] { behavior.auditLog }

  // Live White-Box Snapshots consumed by the Human-Centered Observability Console
  public var worldState: WorldState { behavior.worldState }
  public var affectState: AffectState { behavior.affectState }
  public var memorySnapshot: MemorySnapshot { behavior.memorySnapshot }
  public var liveDecisionPreview: CognitionDecision? { behavior.liveDecisionPreview }
  public var lastExecutedDecision: CognitionDecision? { behavior.lastExecutedDecision }
  public var spatialResolution: SpatialAnchorResolution { locomotion.spatialResolution }
  public var causalTraces: [CausalTraceRecord] { behavior.causalTraces }
  public var adapterTelemetries: [AdapterTelemetry] { behavior.adapterTelemetries }
  public var activeLivingEmotionKey: String { behavior.activeLivingEmotionKey }

  // Model-Agnostic System 2 Slow Brain State (Pluggable conversation capability)
  public var allowsAutonomousReflection: Bool = false
  public private(set) var brainConfig: BrainAdapterConfig
  var handleNaturalCommand: ((String) -> String?)?
  public var isBrainThinking: Bool { theater.isBrainThinking }
  public var pendingUserChatMessage: String? { theater.pendingUserChatMessage }
  public var activeThinkingThought: String? { theater.activeThinkingThought }
  public private(set) var brainChatTurns: [BrainChatTurn] = []
  public private(set) var lastBrainTestResult: BrainConnectionTestResult? = nil
  func refreshChatHistory() { brainChatTurns = slowBrainSlot.chatHistory }
  func refreshBrainStatus() { lastBrainStatusText = slowBrainSlot.configurationHint }

  public private(set) var lastBrainStatusText: String = "待填写接口"
  /// Minimum organic reaction beat (seconds) so ultra-fast/offline replies still bloom a lively
  /// thinking cloud + pondering posture before speaking. Automatically `0` in XCTest / diagnostics.
  public var minimumChatThinkingSeconds: TimeInterval {
    get { theater.minimumChatThinkingSeconds }
    set { theater.minimumChatThinkingSeconds = newValue }
  }
  /// Calm reading interval between rolling inner-thought beats while awaiting a slow remote model.
  public var thinkingBeatStepSeconds: TimeInterval {
    get { theater.thinkingBeatStepSeconds }
    set { theater.thinkingBeatStepSeconds = newValue }
  }

  /// Set `false` in headless deterministic unit tests where no tick timer drains `segmentQueue`.
  public var waitsForTransitionQueueBeforeCountdown: Bool {
    get { transitions.waitsForTransitionQueueBeforeCountdown }
    set { transitions.waitsForTransitionQueueBeforeCountdown = newValue }
  }
  public var onOpenInspectorRequested: (() -> Void)?
  var isPluginFeedbackContextBlocked: (() -> Bool)?
  public var onDesktopLiftShakeDetected: (@MainActor () -> Bool)?
  public var onDesktopLiftShakeProgress: (@MainActor (_ step: Int) -> Bool)?
  func recordPluginInteraction(_ summary: String) { interaction.recordInteraction(summary) }
  public var onRecentPluginPokeIntercept: (@MainActor () -> Bool)?
  /// Set `true` in headless unit tests so QBE beat cues fire synchronously via `fireScheduledQBEForTesting()` without real sleeps.
  public var skipsQuickBeatDelayForTesting: Bool {
    get { interaction.skipsQuickBeatDelayForTesting }
    set { interaction.skipsQuickBeatDelayForTesting = newValue }
  }
  /// Optional deterministic roll (`0.0..<1.0`) for testing the 3-loop vertical screen portal freefall easter egg.
  public var portalFallRollOverrideForTesting: Double? {
    get { locomotion.portalFallRollOverrideForTesting }
    set { locomotion.portalFallRollOverrideForTesting = newValue }
  }
  public var lastPortalFallWrapCountForTesting: Int { locomotion.lastPortalFallWrapCountForTesting }

  /// White-box snapshot of the authoritative 4-layer PetCore state machine & continuous stimulus field.
  public var stateMachineSnapshot: PetStateMachineSnapshot { transitions.stateMachineSnapshot }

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

    transitions.stateMachine.sceneDialogueLines = { [weak kernel] key in
      kernel?.packRegistry.dialogueCatalog[key]?.map(\.text)
    }

    reg.registerSensor(appSensor)
    reg.registerSensor(idleSensor)
    reg.registerSensor(winSensor)

    self.behavior.initializeCadence(initiative: settingsStore.settings.petPolicy.initiativeLevel, pace: loadedRules.paceTier)
    self.floatingStage.setAllowsDragPickup(loadedRules.allowDragPickup)

    idleSensor.onUserReturned = { [weak self] awaySec in
      self?.behavior.handleUserReturned(awaySeconds: awaySec)
    }
    idleSensor.onUserBecameLongIdle = { [weak self] in
      self?.behavior.handleUserLongIdle()
    }
    winSensor.onAsyncWindowSnapshotUpdated = { [weak self] moved in
      guard let self else { return }
      let nowMs = CoreClock.nowMs()
      self.behavior.refreshFrontmostWindow()
      if moved {
        self.locomotion.fastTrackingUntilMs = nowMs + 1_200
      }
      if self.locomotion.activeWindowHost == nil && self.locomotion.activeSidePeekHost == nil && self.registry.activeSpatialMode == .windowTopEdge {
        self.locomotion.resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: true, animate: !moved)
      }
    }
    floatingStage.onPrimaryPointerProximityChanged = { [weak self] close in
      guard let self else { return }
      if !close {
        self.behavior.resetPointerStare()
      }
      self.behavior.syncLivingEmotionToStage()
    }
    floatingStage.onPrimaryPointerStartle = { [weak self] in
      self?.interaction.handlePointerStartleMicroReaction()
    }
    floatingStage.onPrimaryOneShotFinished = { [weak self] generation, finishedIntent in
      self?.transitions.reportOneShotSequenceFinished(finishedIntent, generation: generation)
    }
    floatingStage.onPrimaryOneShotFrameAdvanced = { [weak self] generation, intentId, frameIndex in
      self?.transitions.handlePrimaryOneShotFrameAdvanced(generation: generation, intentId: intentId, frameIndex: frameIndex)
    }
    floatingStage.onPrimaryWindowLedgeSitBlendChanged = { [weak self] _ in
      self?.locomotion.syncActiveWindowHostPostureIfNeeded(forIntent: self?.currentPrimaryIntent ?? "idle.front", animated: false)
    }
    floatingStage.onPrimaryPetRubGesture = { [weak self] reversals, totalTravelPt in
      self?.interaction.handlePetRubGesture(reversals: reversals, totalTravelPt: totalTravelPt)
    }
    transitions.connectStageCallbacks()
    floatingStage.onPrimaryHorizontalPortalWrap = { [weak self] exitedLeft in
      self?.locomotion.handleHorizontalPortalWrap(exitedLeft: exitedLeft)
    }

    NativeAudioPlayer.shared.preloadFoleyAssets(baseDirectories: kernel.packRegistry.prioritizedNonPluginAssetDirectories)
    behavior.syncAudioSilenceContext()
    behavior.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
  }

  // MARK: - Lifecycle

  public func start() {
    behavior.start()
  }

  public func stop() {
    behavior.stop()
  }

  // MARK: - Live Configuration & White-box Introspection

  public var initiativeLevel: InitiativeLevel { behavior.initiativeLevel }

  public var focusProtectionEnabled: Bool { behavior.focusProtectionEnabled }

  public var isFocusProtectedNow: Bool { behavior.isFocusProtectedNow }

  public var companionModeLabel: String { behavior.companionModeLabel }

  public var activeSpatialMode: SpatialAnchorMode { locomotion.activeSpatialMode }

  public var activeCognitionAdapterId: String {
    registry.activeCognitionAdapterId
  }

  public var activeLocomotionStyle: LocomotionStyle { locomotion.activeLocomotionStyle }

  public var isFeedingEnabled: Bool { interaction.isFeedingEnabled }

  public var hungerPace: HungerPace { interaction.hungerPace }

  public var locomotionConfig: LocomotionConfig { locomotion.locomotionConfig }

  public var liveAutonomyStatusText: String { behavior.liveAutonomyStatusText }

  public var activeBlockReason: String? { behavior.activeBlockReason }

  public func effectiveBehaviorDistribution() -> [WeightedBehaviorOption] {
    behavior.effectiveBehaviorDistribution()
  }

  public var effectiveWeightsSummary: String { behavior.effectiveWeightsSummary }

  // MARK: - Hot-Swappable Adapter & Rule Controls (Zero Restart!)

  var hostObstacleRects: @MainActor () -> [NSRect] {
    get { locomotion.hostObstacleRects }
    set { locomotion.hostObstacleRects = newValue }
  }

  /// Cancel pending spatial work before moving so the previous host or a late
  /// seat/drag query cannot immediately snap the pet back behind the workspace.
  @discardableResult
  func relocatePetToClearSpot(in visibleFrames: [NSRect]) -> Bool {
    locomotion.relocatePetToClearSpot(in: visibleFrames)
  }

  public func swapSpatialMode(_ mode: SpatialAnchorMode) {
    locomotion.swapSpatialMode(mode)
  }

  public func swapCognitionAdapter(to adapterId: String) {
    behavior.swapCognitionAdapter(to: adapterId)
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
      behavior.recordCausalTrace(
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
    behavior.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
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
    behavior.recordCausalTrace(
      category: .adapter,
      source: "钥匙串安全存储",
      headline: ok ? "已安全更新 API 密钥（\(BrainModelProfile.preset(id: pid).shortLabel)）" : "API 密钥写入钥匙串失败",
      humanSummary: "密钥仅存入 macOS Keychain，绝不落盘至配置文件或日志",
      steps: [CausalTraceStep(stage: "凭据管理", headline: "profile.\(pid)", detail: ok ? "钥匙串已保存" : "保存失败")],
      nowMs: nowMs
    )
    behavior.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
    return ok
  }

  @discardableResult
  public func clearBrainAPIKey(forProfileId profileId: String? = nil) -> Bool {
    let pid = profileId ?? brainConfig.activeProfileId
    let ok = brainSecretStore.deleteKey(forProfileId: pid)
    slowBrainSlot.updateConfig(brainConfig)
    lastBrainStatusText = slowBrainSlot.configurationHint
    lastBrainTestResult = nil
    behavior.refreshAllPlaneSnapshots(nowMs: CoreClock.nowMs(), applySpatialMovement: false)
    return ok
  }

  @discardableResult
  public func testBrainConnection() async -> BrainConnectionTestResult {
    theater.setThinking(true)
    let result = await slowBrainSlot.testConnection()
    theater.setThinking(false)
    lastBrainTestResult = result
    lastBrainStatusText = result.message
    let nowMs = CoreClock.nowMs()
    behavior.recordCausalTrace(
      category: .adapter,
      source: "慢脑连通测试",
      headline: result.success ? "连接成功 · \(result.modelUsed)（\(result.latencyMs)ms）" : "连接检测未通过",
      humanSummary: result.message,
      steps: [
        CausalTraceStep(stage: "协议检测", headline: activeBrainProfile.displayName, detail: result.message),
      ],
      nowMs: nowMs
    )
    behavior.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: false)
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
    await theater.sendChatMessageToNaiwa(text)
  }

  /// Manually triggers one autonomous slow-brain reflection (for console testing).
  public func triggerSlowBrainReflectionNow() async {
    await behavior.triggerSlowBrainReflectionNow()
  }

  @discardableResult
  public func runAutonomousSlowBrainReflection(trigger: String, ignoreThrottle: Bool) async -> SlowBrainSuggestion? {
    await behavior.runAutonomousSlowBrainReflection(trigger: trigger, ignoreThrottle: ignoreThrottle)
  }

  public func swapLocomotionStyle(_ style: LocomotionStyle) {
    locomotion.swapLocomotionStyle(style)
  }

  public func updateJumpArcTier(_ tier: JumpArcTier) {
    locomotion.updateJumpArcTier(tier)
  }

  public func updateLandingDustEnabled(_ enabled: Bool) {
    locomotion.updateLandingDustEnabled(enabled)
  }

  public func setFeedingEnabled(_ enabled: Bool) {
    interaction.setFeedingEnabled(enabled)
  }

  public func setHungerPace(_ pace: HungerPace) {
    interaction.setHungerPace(pace)
  }

  public func activeCravingSnapshot() -> (snack: SnackKind, line: String)? {
    interaction.activeCravingSnapshot()
  }

  /// Non-repeating shuffle-bag selector across playable 60fps music performances.
  public func nextRotatedMusicDance(from subset: [String]? = nil) -> String? {
    behavior.nextRotatedMusicDance(from: subset)
  }

  /// User-facing "随机整一段": rotates all playable 60fps music performances (falling back to `dance.hip`).
  public func triggerRandomPerformance(source: String = "随手整活") {
    behavior.triggerRandomPerformance(source: source)
  }

  /// Gracefully stops an active performance (music dance / offer_water) back to `idle.front`.
  public func stopActivePerformance(source: String = "收势歇会儿", bubble: String? = "行吧先收势，等你忙完再跳～") {
    transitions.stopActivePerformance(source: source, bubble: bubble)
  }

  /// Whether Naiwa is currently performing a long music dance (used by Quick Card `"先停舞"` escape hatch).
  public var isPlayingMusicDance: Bool { transitions.isPlayingMusicDance }

  /// Slice 2+: Feeds a snack to Adult Naiwa with 3D prop parabolic toss, flavor chemistry, craving fulfillment & pre-wired eat-clip slots!
  @discardableResult
  public func feedSnack(_ snack: SnackKind, source: String = "观测台", launchScreenPoint: NSPoint? = nil) -> FeedingOutcome {
    interaction.feedSnack(snack, source: source, launchScreenPoint: launchScreenPoint)
  }

  func activitySnapshot() -> PetActivitySnapshot { interaction.activitySnapshot() }

  func exitPluginIntentForUnload(ownedIntents: Set<String>) {
    transitions.exitPluginIntentForUnload(ownedIntents: ownedIntents)
  }

  func reconcileAfterPackAssetRefresh() {
    transitions.reconcileAfterPackAssetRefresh()
  }

  /// Gives the user 0.65s to move the cursor anywhere on screen, then leaps parabolically beside the pointer!
  public func triggerJumpNearMouseWithCountdown(source: String = "观测台") {
    locomotion.triggerJumpNearMouseWithCountdown(source: source)
  }

  /// Deterministic parabolic jump to an exact screen point (feet align to `screenPoint.y`, clamped to screen visibleFrame).
  @discardableResult
  public func jumpToScreenPoint(_ screenPoint: NSPoint, source: String = "观测台") -> ParabolicJumpPlan? {
    locomotion.jumpToScreenPoint(screenPoint, source: source)
  }

  /// Real alternating sprint locomotion (`run.sprint` #14.1 + authored acceleration & standing brake).
  public func triggerSprintPreview(source: String = "观测台", durationSeconds: Int = 8) {
    locomotion.triggerSprintPreview(source: source, durationSeconds: durationSeconds)
  }

  /// Plays the complete 4-state locomotion ladder: walk.normal (3s) -> walk.strut (4s) -> run.sprint (5s) -> brake to idle.
  public func startFullLocomotionShowcase(source: String = "观测台") {
    locomotion.startFullLocomotionShowcase(source: source)
  }
  /// Seats Naiwa cleanly on a window ledge:
  /// 1. If already perched on a window host, sits IN PLACE right on THAT window (smoothly dropping the panel by ~29.4pt
  ///    so butt + palms lock flush onto the top border while dangling webbed feet hang unclipped over the titlebar!).
  /// 2. If currently on the desktop, scans all visible unoccluded standable windows front-to-back (even if a maximized
  ///    0-headroom window is in front) and leaps onto the topmost available window edge to sit!
  /// 3. Only if zero standable windows exist anywhere on screen, sits calmly in place on the desktop.
  public func triggerWindowLedgeSit(source: String = "观测台") {
    locomotion.triggerWindowLedgeSit(source: source)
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
    locomotion.triggerWindowSidePeek(source: source, writeSource: writeSource, explicitHoldSeconds: explicitHoldSeconds, suppressEntryThoughts: suppressEntryThoughts)
  }

  public func setSensorEnabled(id: String, enabled: Bool) {
    behavior.setSensorEnabled(id: id, enabled: enabled)
  }

  public func triggerPerchOnCurrentWindowNow() {
    locomotion.triggerPerchOnCurrentWindowNow()
  }

  // MARK: - Live Direct-Manipulation Sandbox Experiments

  public func setAffectDrive(_ drive: AffectDrive, to value: Double) {
    behavior.setAffectDrive(drive, to: value)
  }

  public func injectSandboxRapidPoke() {
    interaction.injectSandboxRapidPoke()
  }

  public func injectSandboxUserReturn() {
    behavior.injectSandboxUserReturn()
  }

  public func updateRules(_ mutate: (inout PetM2RulesConfig) -> Void) {
    behavior.updateRules(mutate)
  }

  public func updateCompanionMode(_ level: InitiativeLevel) {
    behavior.updateCompanionMode(level)
  }

  public func updateFocusProtectionEnabled(_ enabled: Bool) {
    behavior.updateFocusProtectionEnabled(enabled)
  }

  public func setSimulatedFocusLocked(_ locked: Bool) {
    behavior.setSimulatedFocusLocked(locked)
  }

  public func updateObservedWorkspace(
    appName: String,
    bundleId: String = "",
    category: AppContextCategory? = nil,
    isFullscreen: Bool
  ) {
    behavior.updateObservedWorkspace(appName: appName, bundleId: bundleId, category: category, isFullscreen: isFullscreen)
  }

  public func clearAuditLog() {
    behavior.clearAuditLog()
  }

  // MARK: - Autonomous Heartbeat, Affect Evolution & Utility AI Execution

  /// Set `true` only while the Developer Studio / White-Box inspector UI is visible so the 1Hz
  /// heartbeat skips redundant Utility AI previews & adapter telemetry rebuilds in background operation.
  public var isObservabilityUIActive: Bool {
    get { behavior.isObservabilityUIActive }
    set { behavior.isObservabilityUIActive = newValue }
  }

  public func invalidateCachedScreenGeometry() {
    locomotion.invalidateCachedScreenGeometry()
  }

  public func refreshObservabilityIfNeeded() {
    behavior.refreshObservabilityIfNeeded()
  }

  public func tickOneSecond(rollOverride: Double? = nil) {
    behavior.tickOneSecond(rollOverride: rollOverride)
  }

  /// Evaluates the active `CognitionAdapter` (Utility AI or QuietGuard) and executes its winning action,
  /// emitting a full 5-step causal chain to `ObservabilityHub`.
  @discardableResult
  public func executeCognitionDecision(trigger: String) -> String? {
    behavior.executeCognitionDecision(trigger: trigger)
  }

  /// Launches the unified 2-stage patrol flow:
  /// Stage 1: short steady `walk.normal` warmup (`patrolWarmupSeconds`)
  /// Stage 2: long back-and-forth `walk.strut` (`patrolStrutSeconds`, strictly longer than warmup!)
  /// Stage 3: smooth automatic brake & lookback to `idle.front`.
  public func startPatrolSequence(source: String, detailPrefix: String? = nil, emitOwnCausalTrace: Bool = true) {
    locomotion.startPatrolSequence(source: source, detailPrefix: detailPrefix, emitOwnCausalTrace: emitOwnCausalTrace)
  }

  /// Immediately runs one Utility AI brain decision (wired to the Console's "立即决策" button).
  public func triggerAutonomousDecisionNow(roll: Double? = nil) {
    behavior.triggerAutonomousDecisionNow(roll: roll)
  }

  /// Backward-compatible deterministic weighted decision entry point preserved for legacy tests.
  @discardableResult
  public func performAutonomousDecision(trigger: String, roll: Double) -> String? {
    behavior.performAutonomousDecision(trigger: trigger, roll: roll)
  }

  var playbackPolicy: PlaybackActionPolicy? { transitions.playbackPolicy }
  var liftFeedbackOwner: (() -> UUID?)? {
    get { interaction.liftFeedbackOwner }
    set { interaction.liftFeedbackOwner = newValue }
  }
  var onCancelLiftEffects: ((LiftSessionToken) -> Void)? {
    get { interaction.onCancelLiftEffects }
    set { interaction.onCancelLiftEffects = newValue }
  }
  var activeLiftToken: LiftSessionToken? { interaction.activeLiftToken }

  /// A host may deliver a physical lift via the local pickup recognizer or the external
  /// drag recognizer's first reversal. Both end at the same release/cancel boundary.
  func beginLiftFeedback(owner: UUID) {
    interaction.beginLiftFeedback(owner: owner)
  }

  func endLiftFeedback() {
    interaction.endLiftFeedback()
  }

  /// Presentation clients can query this without starting a performance.
  public func canPlayPluginFeedbackAnimation(allowInterruptingRoutine: Bool = false) -> Bool {
    transitions.canPlayPluginFeedbackAnimation(allowInterruptingRoutine: allowInterruptingRoutine)
  }

  @discardableResult
  func admitPluginPlayback(
    _ intent: String, action: PlaybackActionSource, source: String, owner: UUID, requestID: UUID = UUID(),
    performanceID: UUID? = nil
  ) -> PlaybackAdmission {
    transitions.admitPluginPlayback(intent, action: action, source: source, owner: owner, requestID: requestID, performanceID: performanceID)
  }

  public func playPluginOneShotFeedback(
    _ intent: String,
    source: String,
    allowInterruptingRoutine: Bool = false,
    preludeBubble: String? = nil,
    suppressThought: Bool? = nil
  ) {
    transitions.playPluginOneShotFeedback(intent, source: source, allowInterruptingRoutine: allowInterruptingRoutine, preludeBubble: preludeBubble, suppressThought: suppressThought)
  }

  func recordPluginReward(
    moodGain: Double, affectionGain: Double, boredomRelief: Double,
    kind: String, title: String, detail: String
  ) {
    behavior.recordPluginReward(moodGain: moodGain, affectionGain: affectionGain, boredomRelief: boredomRelief, kind: kind, title: title, detail: detail)
  }

  /// Gently hops desktop Naiwa over beside a target app window (e.g. canvas board) when free and idle,
  /// or gives a playful jelly bounce in place if already nearby — never disrupting focus, midair, or perched states.
  public func hopNearScreenRect(_ targetRect: NSRect, source: String) {
    locomotion.hopNearScreenRect(targetRect, source: source)
  }

  /// Pure geometric solver computing a visible desktop origin beside `windowFrame` that is
  /// mathematically guaranteed NOT to intersect `avoidingScreenRect` (e.g., the real crying frog ±110pt).
  public nonisolated static func computeNonOccludingCanvasJumpOrigin(
    petSize: NSSize,
    windowFrame: NSRect,
    avoidingScreenRect: NSRect?,
    visibleFrame: NSRect
  ) -> (origin: NSPoint, faceLeft: Bool) {
    PetLocomotionController.computeNonOccludingCanvasJumpOrigin(petSize: petSize, windowFrame: windowFrame, avoidingScreenRect: avoidingScreenRect, visibleFrame: visibleFrame)
  }

  /// Hops desktop Naiwa beside the canvas window to physically taunt & interact with the player
  /// while mathematically guaranteeing ZERO occlusion of `avoidingScreenRect` (the real crying frog)!
  public func hopNearCanvasWindow(
    windowFrame: NSRect,
    avoidingScreenRect: NSRect?,
    tauntPoseIntent: String?,
    tauntLine: String?,
    source: String
  ) {
    locomotion.hopNearCanvasWindow(windowFrame: windowFrame, avoidingScreenRect: avoidingScreenRect, tauntPoseIntent: tauntPoseIntent, tauntLine: tauntLine, source: source)
  }

  public func triggerManualState(
    _ intentId: String, source: String = "观测台", holdSeconds: Int = 0, suppressThought: Bool = false
  ) {
    transitions.triggerManualState(intentId, source: source, holdSeconds: holdSeconds, suppressThought: suppressThought)
  }

  /// Generates a lively, context-aware Thought Cloud reflecting what Naiwa is actually thinking
  /// during every motion (`sit.ledge`, `action.rain_walk`, `emotion.happy`, `emotion.laugh`, `idle.front`).
  public func emitContextualThought(
    for intentId: String,
    hostAppName: String? = nil,
    respectAmbientCooldown: Bool = false
  ) {
    behavior.emitContextualThought(for: intentId, hostAppName: hostAppName, respectAmbientCooldown: respectAmbientCooldown)
  }

  public static func isOneShotIntent(_ intentId: String) -> Bool {
    if BasicDanceCatalog.performanceIDs.contains(intentId) { return true }
    if intentId.hasPrefix("eat.") { return true }
    if intentId.hasPrefix("pose.") { return true }
    if CapabilityIntentCatalog.oneShots.contains(intentId) { return true }
    switch intentId {
    case "emotion.happy", "emotion.shy", "emotion.laugh", "emotion.calm_heal", "pickup.showcase", "fidget.wink", "action.rain_walk", "jump.land":
      return true
    default:
      return false
    }
  }

  /// Axiom 1: 0ms instant left-click handler — ZERO double-click wait timer, ZERO hidden body-zone split.
  public func handleActorTap(clickCount: Int, zone: PetBodyZone = .head) {
    interaction.handleActorTap(clickCount: clickCount, zone: zone)
  }

  /// Compatibility entry point forwarding directly to 0ms `handlePoke()`.
  public func executeSingleClickAction(zone: PetBodyZone = .head) {
    interaction.executeSingleClickAction(zone: zone)
  }

  /// Layer 1 -> Layer 4 unified 0ms left-click physical Poke.
  public func handlePoke() {
    interaction.handlePoke()
  }

  /// Layer 1 -> Layer 4 unified whole-body hover back-and-forth PetRub (soothe / pet / tickle).
  public func handlePetRubGesture(reversals: Int = 3, totalTravelPt: Double = 80.0) {
    interaction.handlePetRubGesture(reversals: reversals, totalTravelPt: totalTravelPt)
  }

  /// Deprecated alias kept strictly for external callers; routes identically into whole-body `handlePetRubGesture`.
  public func handleHeadRubGesture() {
    interaction.handleHeadRubGesture()
  }

  /// Deterministic test helper: fires the currently armed delayed QBE popup synchronously in unit tests
  /// (representing that the sustained-state beat delay has elapsed cleanly past any short entry refractory lock).
  @discardableResult
  public func fireScheduledQBEForTesting() -> Bool {
    interaction.fireScheduledQBEForTesting()
  }

  /// Tiered undisturbed sleep duration policy for `N3 · sleep.prone`:
  /// - Silent companion mode or fullscreen focus lock -> continuous (0 countdown, never auto-wakes until exited/woken)
  /// - Manual quick-menu/console trigger -> 60s
  /// - Late-night (23:00–06:00) or low energy (< 30) -> 180–300s
  /// - Daytime autonomous -> 45–90s
  public func resolveUndisturbedSleepSeconds(isManualTrigger: Bool) -> Int {
    interaction.resolveUndisturbedSleepSeconds(isManualTrigger: isManualTrigger)
  }

  public func handlePickupStart(at screenPoint: NSPoint) {
    interaction.handlePickupStart(at: screenPoint)
  }

  public func handleLiftMoved(at screenPoint: NSPoint) {
    interaction.handleLiftMoved(at: screenPoint)
  }

  public var onDesktopLiftShakeSessionEnded: (() -> Void)? {
    get { interaction.onDesktopLiftShakeSessionEnded }
    set { interaction.onDesktopLiftShakeSessionEnded = newValue }
  }

  public func markPendingLiftShakeDizzyFromPlugin() {
    interaction.markPendingLiftShakeDizzyFromPlugin()
  }

  public func handlePickupDrop(at screenPoint: NSPoint) {
    interaction.handlePickupDrop(at: screenPoint)
  }

  /// Tracks the currently pinned host window (`activeWindowHost`) for movement, resize, occlusion,
  /// menu-bar headroom loss, or close/minimize — triggering realistic physical reactions automatically!
  public func pollActiveWindowHostNow(nowMs: Int64 = CoreClock.nowMs()) {
    locomotion.pollActiveWindowHostNow(nowMs: nowMs)
  }

  /// Tracks the active floating window side edge while in `peek.edge` so Naiwa's 3 fingers stay
  /// 0.00px glued when the user moves/resizes the window, and smoothly self-retracts if closed/occluded!
  public func pollActiveSidePeekHostNow(nowMs: Int64 = CoreClock.nowMs()) {
    locomotion.pollActiveSidePeekHostNow(nowMs: nowMs)
  }

  public func resolveSpatialAnchorIfNeeded(
    nowMs: Int64,
    applyMovement: Bool,
    animate: Bool,
    isExplicitSpatialCommand: Bool = false
  ) {
    locomotion.resolveSpatialAnchorIfNeeded(nowMs: nowMs, applyMovement: applyMovement, animate: animate, isExplicitSpatialCommand: isExplicitSpatialCommand)
  }

  // MARK: - User Presence Event Hooks

  public func handleUserReturned(awaySeconds: Double) {
    behavior.handleUserReturned(awaySeconds: awaySeconds)
  }

  public func handleUserLongIdle() {
    behavior.handleUserLongIdle()
  }

  public func refreshAllPlaneSnapshots(
    nowMs: Int64,
    applySpatialMovement: Bool,
    animatePerch: Bool = false,
    isExplicitSpatialCommand: Bool = false
  ) {
    behavior.refreshAllPlaneSnapshots(nowMs: nowMs, applySpatialMovement: applySpatialMovement, animatePerch: animatePerch, isExplicitSpatialCommand: isExplicitSpatialCommand)
  }

  public var currentPrimaryIntent: String {
    kernel.currentPrimaryIntent ?? "idle.front"
  }

  /// Maps live `AffectState`, short-term working memory, and continuous Layer 2 stimulus field into one of the
  /// 5 sculpted stop-motion clay resting expressions (`calm`, `happy`, `curious`, `drowsy`, `grumpy`).
  public func syncLivingEmotionToStage() {
    behavior.syncLivingEmotionToStage()
  }

  /// Plays the legacy 1.38s wink clip strictly as a one-shot playful fidget (`fidget.wink`),
  /// never looping on resting idle.
  public func triggerCheekyWink(source: String = "彩蛋动作") {
    interaction.triggerCheekyWink(source: source)
  }

  public nonisolated static func intentTitle(_ intentId: String) -> String {
    AssetRootLocator.defaultCatalog.title(for: intentId)
  }
}
