import Foundation

// MARK: - 5-Plane Taxonomy & Mandatory White-Box Adapter Contract

public enum DigitalHumanPlane: String, CaseIterable, Sendable, Codable, Equatable {
  case perception
  case affect
  case memory
  case cognition
  case spatial
  case capability

  public var displayName: String {
    switch self {
    case .perception: return "感知与世界模型"
    case .affect: return "情感与驱力"
    case .memory: return "记忆系统"
    case .cognition: return "双速认知大脑"
    case .spatial: return "空间物理锚定"
    case .capability: return "能力插件总线"
    }
  }
}

public enum AdapterHealth: String, Sendable, Codable, Equatable {
  case active
  case standby
  case degraded
  case disabled

  public var label: String {
    switch self {
    case .active: return "运行中"
    case .standby: return "待命"
    case .degraded: return "已降级"
    case .disabled: return "已停用"
    }
  }
}

public struct AdapterTelemetry: Identifiable, Sendable, Equatable {
  public var id: String { adapterId }
  public let adapterId: String
  public let displayName: String
  public let plane: DigitalHumanPlane
  public let version: String
  public let health: AdapterHealth
  public let summary: String
  public let metrics: [String: String]
  public let updatedAtMs: Int64

  public init(
    adapterId: String,
    displayName: String,
    plane: DigitalHumanPlane,
    version: String = "1.0",
    health: AdapterHealth,
    summary: String,
    metrics: [String: String] = [:],
    updatedAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.adapterId = adapterId
    self.displayName = displayName
    self.plane = plane
    self.version = version
    self.health = health
    self.summary = summary
    self.metrics = metrics
    self.updatedAtMs = updatedAtMs
  }
}

/// Mandatory white-box contract enforced across every pluggable adapter in the 5-Plane Digital Human foundation.
@MainActor
public protocol ObservableAdapter: AnyObject {
  var adapterId: String { get }
  var displayName: String { get }
  var plane: DigitalHumanPlane { get }
  var version: String { get }
  var health: AdapterHealth { get }
  func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry
}

public extension ObservableAdapter {
  var version: String { "1.0" }
}

// MARK: - Plane 1: Perception & World Model

public enum DayPhase: String, CaseIterable, Sendable, Codable, Equatable {
  case morning
  case afternoon
  case evening
  case lateNight

  public var label: String {
    switch self {
    case .morning: return "上午"
    case .afternoon: return "下午"
    case .evening: return "傍晚"
    case .lateNight: return "深夜"
    }
  }

  public static func fromHour(_ hour: Int) -> DayPhase {
    switch hour {
    case 6..<12: return .morning
    case 12..<18: return .afternoon
    case 18..<23: return .evening
    default: return .lateNight
    }
  }
}

public enum UserPresenceState: String, CaseIterable, Sendable, Codable, Equatable {
  case active
  case idle
  case away
  case justReturned

  public var label: String {
    switch self {
    case .active: return "活跃中"
    case .idle: return "短时停手"
    case .away: return "暂时离开"
    case .justReturned: return "刚回到电脑前"
    }
  }
}

/// Pure geometric snapshot of an external foreground window in AppKit bottom-left screen coordinates.
public struct WindowGeometrySnapshot: Sendable, Codable, Equatable {
  public let windowNumber: Int
  public let ownerPID: Int32
  public let ownerName: String
  public let bundleId: String
  /// AppKit bottom-left coordinate frame (`y` grows upward; `topEdgeY == frame.y + frame.height`).
  public let frame: CoreRect
  /// Visible frame of the display containing this window (AppKit bottom-left coordinates).
  public let screenVisibleFrame: CoreRect
  public let isOnScreen: Bool
  public let isMinimized: Bool
  public let isFullscreen: Bool
  public let capturedAtMs: Int64

  public init(
    windowNumber: Int,
    ownerPID: Int32,
    ownerName: String,
    bundleId: String,
    frame: CoreRect,
    screenVisibleFrame: CoreRect,
    isOnScreen: Bool = true,
    isMinimized: Bool = false,
    isFullscreen: Bool = false,
    capturedAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.windowNumber = windowNumber
    self.ownerPID = ownerPID
    self.ownerName = ownerName
    self.bundleId = bundleId
    self.frame = frame
    self.screenVisibleFrame = screenVisibleFrame
    self.isOnScreen = isOnScreen
    self.isMinimized = isMinimized
    self.isFullscreen = isFullscreen
    self.capturedAtMs = capturedAtMs
  }

  public var topEdgeY: Double { frame.y + frame.height }
  public var maxX: Double { frame.x + frame.width }
  public var topHeadroom: Double { (screenVisibleFrame.y + screenVisibleFrame.height) - topEdgeY }
}

/// Unified read-only World Model produced by all active `WorldSensorAdapter` plugins.
public struct WorldState: Sendable, Equatable {
  public var frontmostAppName: String
  public var frontmostBundleId: String
  public var appCategory: AppContextCategory
  public var isFullscreenOrMeeting: Bool
  public var isSimulatedFocusLocked: Bool
  public var userIdleSeconds: Double
  public var userPresence: UserPresenceState
  public var dayPhase: DayPhase
  public var frontmostWindow: WindowGeometrySnapshot?
  public var sensorEnabledFlags: [String: Bool]
  public var updatedAtMs: Int64

  public init(
    frontmostAppName: String = "桌面",
    frontmostBundleId: String = "",
    appCategory: AppContextCategory = .general,
    isFullscreenOrMeeting: Bool = false,
    isSimulatedFocusLocked: Bool = false,
    userIdleSeconds: Double = 0,
    userPresence: UserPresenceState = .active,
    dayPhase: DayPhase = .afternoon,
    frontmostWindow: WindowGeometrySnapshot? = nil,
    sensorEnabledFlags: [String: Bool] = [:],
    updatedAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.frontmostAppName = frontmostAppName
    self.frontmostBundleId = frontmostBundleId
    self.appCategory = appCategory
    self.isFullscreenOrMeeting = isFullscreenOrMeeting
    self.isSimulatedFocusLocked = isSimulatedFocusLocked
    self.userIdleSeconds = userIdleSeconds
    self.userPresence = userPresence
    self.dayPhase = dayPhase
    self.frontmostWindow = frontmostWindow
    self.sensorEnabledFlags = sensorEnabledFlags
    self.updatedAtMs = updatedAtMs
  }

  public var isFocusProtectedRaw: Bool {
    isFullscreenOrMeeting || isSimulatedFocusLocked
  }

  public var appSceneLabel: String {
    switch appCategory {
    case .coding: return "编程专注"
    case .writing: return "文档写作"
    case .meeting: return "会议影音"
    case .gaming: return "游戏"
    case .general: return "桌面日常"
    }
  }

  public var humanSummary: String {
    let scene = frontmostAppName.isEmpty ? "桌面" : "\(frontmostAppName)（\(appSceneLabel)）"
    let focusPart = isFocusProtectedRaw ? " · 专注全屏" : ""
    return "\(scene) · \(userPresence.label) · \(dayPhase.label)\(focusPart)"
  }
}

/// Pluggable sensor writing one slice of `WorldState`.
@MainActor
public protocol WorldSensorAdapter: ObservableAdapter {
  var isEnabled: Bool { get }
  func setEnabled(_ enabled: Bool)
  func sample(into world: inout WorldState, nowMs: Int64)
}

public extension WorldSensorAdapter {
  var plane: DigitalHumanPlane { .perception }
}

// MARK: - Plane 2A: Self, Affect & Drives

public enum AffectDrive: String, CaseIterable, Sendable, Codable, Equatable {
  case energy
  case satiety
  case mood
  case boredom
  case affection

  public var label: String {
    switch self {
    case .energy: return "精力"
    case .satiety: return "饱食"
    case .mood: return "心情"
    case .boredom: return "无聊"
    case .affection: return "亲密"
    }
  }
}

public enum AffectTrend: String, Sendable, Codable, Equatable {
  case rising
  case steady
  case falling

  public var arrow: String {
    switch self {
    case .rising: return "↑"
    case .steady: return "·"
    case .falling: return "↓"
    }
  }
}

public enum DerivedEmotion: String, CaseIterable, Sendable, Codable, Equatable {
  case content
  case smug
  case restless
  case hungry
  case annoyed
  case drowsy
  case focusedGuard
  case delighted

  public var label: String {
    switch self {
    case .content: return "惬意"
    case .smug: return "得意"
    case .restless: return "蠢蠢欲动"
    case .hungry: return "嘴馋"
    case .annoyed: return "略炸毛"
    case .drowsy: return "犯困"
    case .focusedGuard: return "静默守候"
    case .delighted: return "超开心"
    }
  }
}

public enum AffectEvent: Sendable, Equatable {
  case singleTap(rapidCount: Int)
  case doubleClickDance
  case pickupStart
  case pickupDrop
  case patrolCompleted
  case danceCompleted
  case windowPerched(appName: String)
  case windowDetachedByDrag
  case userReturned(awaySeconds: Double)
  case userIdleLong
  case fedSnack(outcome: FeedingOutcome)
  case slowBrainImpulse(moodDelta: Double, affectionDelta: Double, innerMonologue: String?)
  case manualOverride(drive: AffectDrive, value: Double)
}

public struct AffectState: Sendable, Equatable {
  public var energy: Double
  public var satiety: Double
  public var mood: Double
  public var boredom: Double
  public var affection: Double

  public var energyTrend: AffectTrend
  public var satietyTrend: AffectTrend
  public var moodTrend: AffectTrend
  public var boredomTrend: AffectTrend
  public var affectionTrend: AffectTrend

  public var emotion: DerivedEmotion
  public var innerMonologue: String
  public var updatedAtMs: Int64

  public init(
    energy: Double = 82,
    satiety: Double = 78,
    mood: Double = 72,
    boredom: Double = 28,
    affection: Double = 55,
    energyTrend: AffectTrend = .steady,
    satietyTrend: AffectTrend = .steady,
    moodTrend: AffectTrend = .steady,
    boredomTrend: AffectTrend = .steady,
    affectionTrend: AffectTrend = .steady,
    emotion: DerivedEmotion = .smug,
    innerMonologue: String = "状态挺好，先得意地守在桌面边上",
    updatedAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.energy = Self.clamp(energy)
    self.satiety = Self.clamp(satiety)
    self.mood = Self.clamp(mood)
    self.boredom = Self.clamp(boredom)
    self.affection = Self.clamp(affection)
    self.energyTrend = energyTrend
    self.satietyTrend = satietyTrend
    self.moodTrend = moodTrend
    self.boredomTrend = boredomTrend
    self.affectionTrend = affectionTrend
    self.emotion = emotion
    self.innerMonologue = innerMonologue
    self.updatedAtMs = updatedAtMs
  }

  public func value(for drive: AffectDrive) -> Double {
    switch drive {
    case .energy: return energy
    case .satiety: return satiety
    case .mood: return mood
    case .boredom: return boredom
    case .affection: return affection
    }
  }

  public func trend(for drive: AffectDrive) -> AffectTrend {
    switch drive {
    case .energy: return energyTrend
    case .satiety: return satietyTrend
    case .mood: return moodTrend
    case .boredom: return boredomTrend
    case .affection: return affectionTrend
    }
  }

  public static func clamp(_ v: Double) -> Double {
    min(100, max(0, v))
  }
}

@MainActor
public protocol AffectEngineAdapter: ObservableAdapter {
  var currentState: AffectState { get }
  @discardableResult
  func step(
    dt: TimeInterval,
    world: WorldState,
    currentIntent: String,
    focusProtected: Bool,
    satietyDrainRate: Double,
    nowMs: Int64
  ) -> AffectState
  @discardableResult
  func apply(event: AffectEvent, world: WorldState, nowMs: Int64) -> AffectState
  @discardableResult
  func setDrive(_ drive: AffectDrive, to value: Double, world: WorldState, nowMs: Int64) -> AffectState
}

public extension AffectEngineAdapter {
  var plane: DigitalHumanPlane { .affect }

  @discardableResult
  func step(
    dt: TimeInterval,
    world: WorldState,
    currentIntent: String,
    focusProtected: Bool,
    nowMs: Int64
  ) -> AffectState {
    step(dt: dt, world: world, currentIntent: currentIntent, focusProtected: focusProtected, satietyDrainRate: 0.0, nowMs: nowMs)
  }
}

// MARK: - Plane 2B: Three-Tier Memory System

public struct WorkingMemoryItem: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let kind: String
  public let title: String
  public let detail: String
  public let createdAtMs: Int64
  public let expiresAtMs: Int64
  public let intensity: Double

  public init(
    id: UUID = UUID(),
    kind: String,
    title: String,
    detail: String,
    createdAtMs: Int64,
    ttlSeconds: Double,
    intensity: Double = 1.0
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.detail = detail
    self.createdAtMs = createdAtMs
    self.expiresAtMs = createdAtMs + Int64(max(1.0, ttlSeconds) * 1000.0)
    self.intensity = intensity
  }

  public func remainingSeconds(nowMs: Int64) -> Int {
    max(0, Int(ceil(Double(expiresAtMs - nowMs) / 1000.0)))
  }
}

public struct EpisodicSummary: Sendable, Codable, Equatable {
  public var dateKey: String
  public var tapCount: Int
  public var patrolCount: Int
  public var danceCount: Int
  public var perchCount: Int
  public var feedCount: Int
  public var returnGreetings: Int

  public init(
    dateKey: String = "today",
    tapCount: Int = 0,
    patrolCount: Int = 0,
    danceCount: Int = 0,
    perchCount: Int = 0,
    feedCount: Int = 0,
    returnGreetings: Int = 0
  ) {
    self.dateKey = dateKey
    self.tapCount = tapCount
    self.patrolCount = patrolCount
    self.danceCount = danceCount
    self.perchCount = perchCount
    self.feedCount = feedCount
    self.returnGreetings = returnGreetings
  }
}

public struct MemorySnapshot: Sendable, Equatable {
  public let workingItems: [WorkingMemoryItem]
  public let episodic: EpisodicSummary
  public let rapidPokeCount: Int
  public let persistentAffection: Double
  public let lifetimeInteractions: Int

  public init(
    workingItems: [WorkingMemoryItem] = [],
    episodic: EpisodicSummary = EpisodicSummary(),
    rapidPokeCount: Int = 0,
    persistentAffection: Double = 55,
    lifetimeInteractions: Int = 0
  ) {
    self.workingItems = workingItems
    self.episodic = episodic
    self.rapidPokeCount = rapidPokeCount
    self.persistentAffection = persistentAffection
    self.lifetimeInteractions = lifetimeInteractions
  }

  public func hasActiveKind(_ kind: String) -> Bool {
    workingItems.contains { $0.kind == kind }
  }

  public func remainingSeconds(forKind kind: String, nowMs: Int64) -> Int {
    workingItems
      .filter { $0.kind == kind }
      .map { $0.remainingSeconds(nowMs: nowMs) }
      .max() ?? 0
  }
}

@MainActor
public protocol MemoryStoreAdapter: ObservableAdapter {
  func snapshot(nowMs: Int64) -> MemorySnapshot
  func pruneExpired(nowMs: Int64)
  func recordWorking(kind: String, title: String, detail: String, ttlSeconds: Double, intensity: Double, nowMs: Int64)
  func recordPoke(nowMs: Int64) -> Int
  func consumeRecentPokes(clearWorkingTag: Bool)
  func recordEpisodicEvent(_ kind: String, nowMs: Int64)
  func syncPersistentAffection(_ value: Double)
  func clearWorkingMemory()
}

public extension MemoryStoreAdapter {
  var plane: DigitalHumanPlane { .memory }
}

// MARK: - Plane 3: Dual-Process Cognition (System 1 Utility AI + System 2 Slow Brain Slot)

public enum SpatialPreference: String, Sendable, Codable, Equatable {
  case keepCurrent
  case freeDesktop
  case preferWindowTop
}

public struct UtilityFactor: Identifiable, Sendable, Equatable {
  public let id: String
  public let label: String
  public let delta: Double
  public let reason: String

  public init(label: String, delta: Double, reason: String) {
    self.id = "\(label)|\(Int((delta * 10).rounded()))|\(reason)"
    self.label = label
    self.delta = delta
    self.reason = reason
  }
}

public struct CandidateUtilityScore: Identifiable, Sendable, Equatable {
  public var id: String { actionId }
  public let actionId: String
  public let label: String
  public let intentId: String
  public let totalScore: Double
  public let isBlocked: Bool
  public let blockReason: String?
  public let factors: [UtilityFactor]
  public let recommendedHoldSeconds: Int
  public let spatialPreference: SpatialPreference

  public init(
    actionId: String,
    label: String,
    intentId: String,
    totalScore: Double,
    isBlocked: Bool = false,
    blockReason: String? = nil,
    factors: [UtilityFactor] = [],
    recommendedHoldSeconds: Int = 0,
    spatialPreference: SpatialPreference = .keepCurrent
  ) {
    self.actionId = actionId
    self.label = label
    self.intentId = intentId
    self.totalScore = totalScore
    self.isBlocked = isBlocked
    self.blockReason = blockReason
    self.factors = factors
    self.recommendedHoldSeconds = recommendedHoldSeconds
    self.spatialPreference = spatialPreference
  }
}

public struct CognitionContext: Sendable, Equatable {
  public let world: WorldState
  public let affect: AffectState
  public let memory: MemorySnapshot
  public let initiativeLevel: InitiativeLevel
  public let focusProtected: Bool
  public let focusBlockReason: String?
  public let currentIntent: String
  public let allowPatrol: Bool
  public let allowDance: Bool
  public let patrolDurationSeconds: Int
  public let windowPerchEnabled: Bool
  public let isCurrentlyPerchedOnWindow: Bool
  public let canPerchOnWindowNow: Bool
  public let windowPerchRejectReason: String?
  public let feedingEnabled: Bool
  public let nowMs: Int64

  public init(
    world: WorldState,
    affect: AffectState,
    memory: MemorySnapshot,
    initiativeLevel: InitiativeLevel,
    focusProtected: Bool,
    focusBlockReason: String? = nil,
    currentIntent: String = "idle.front",
    allowPatrol: Bool = true,
    allowDance: Bool = true,
    patrolDurationSeconds: Int = 19,
    windowPerchEnabled: Bool = false,
    isCurrentlyPerchedOnWindow: Bool = false,
    canPerchOnWindowNow: Bool = false,
    windowPerchRejectReason: String? = nil,
    feedingEnabled: Bool = false,
    nowMs: Int64 = CoreClock.nowMs()
  ) {
    self.world = world
    self.affect = affect
    self.memory = memory
    self.initiativeLevel = initiativeLevel
    self.focusProtected = focusProtected
    self.focusBlockReason = focusBlockReason
    self.currentIntent = currentIntent
    self.allowPatrol = allowPatrol
    self.allowDance = allowDance
    self.patrolDurationSeconds = patrolDurationSeconds
    self.windowPerchEnabled = windowPerchEnabled
    self.isCurrentlyPerchedOnWindow = isCurrentlyPerchedOnWindow
    self.canPerchOnWindowNow = canPerchOnWindowNow
    self.windowPerchRejectReason = windowPerchRejectReason
    self.feedingEnabled = feedingEnabled
    self.nowMs = nowMs
  }
}

public struct CognitionDecision: Sendable, Equatable {
  public let traceId: String
  public let adapterId: String
  public let adapterName: String
  public let chosenAction: CandidateUtilityScore?
  public let candidates: [CandidateUtilityScore]
  public let summary: String
  public let wasBlocked: Bool
  public let blockReason: String?
  public let decidedAtMs: Int64

  public init(
    traceId: String = UUID().uuidString.prefix(8).lowercased(),
    adapterId: String,
    adapterName: String,
    chosenAction: CandidateUtilityScore?,
    candidates: [CandidateUtilityScore],
    summary: String,
    wasBlocked: Bool = false,
    blockReason: String? = nil,
    decidedAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.traceId = traceId
    self.adapterId = adapterId
    self.adapterName = adapterName
    self.chosenAction = chosenAction
    self.candidates = candidates
    self.summary = summary
    self.wasBlocked = wasBlocked
    self.blockReason = blockReason
    self.decidedAtMs = decidedAtMs
  }
}

@MainActor
public protocol CognitionAdapter: ObservableAdapter {
  func evaluate(context: CognitionContext) -> CognitionDecision
}

public extension CognitionAdapter {
  var plane: DigitalHumanPlane { .cognition }
}

/// Async System 2 Slow Brain extension slot (LLM / VLM / Agent planner).
/// Zero blocking: when unavailable or timed out, runtime stays cleanly on System 1 fast brain.
public struct SlowBrainSuggestion: Sendable, Equatable {
  public let preferredActionId: String?
  public let bubbleText: String?
  public let rationale: String
  public let innerMonologue: String?
  public let moodDelta: Double
  public let affectionDelta: Double
  public let memoryNote: String?
  public let modelId: String?
  public let latencyMs: Int?

  public init(
    preferredActionId: String?,
    bubbleText: String?,
    rationale: String,
    innerMonologue: String? = nil,
    moodDelta: Double = 0,
    affectionDelta: Double = 0,
    memoryNote: String? = nil,
    modelId: String? = nil,
    latencyMs: Int? = nil
  ) {
    self.preferredActionId = preferredActionId
    self.bubbleText = bubbleText
    self.rationale = rationale
    self.innerMonologue = innerMonologue
    self.moodDelta = moodDelta
    self.affectionDelta = affectionDelta
    self.memoryNote = memoryNote
    self.modelId = modelId
    self.latencyMs = latencyMs
  }
}

@MainActor
public protocol SlowBrainCognitionSlot: ObservableAdapter {
  var isConfigured: Bool { get }
  func propose(context: CognitionContext) async -> SlowBrainSuggestion?
}

public extension SlowBrainCognitionSlot {
  var plane: DigitalHumanPlane { .cognition }
}

// MARK: - Plane 4: Spatial Grounding & Pluggable Anchor Adapters

public enum SpatialAnchorMode: String, CaseIterable, Sendable, Codable, Equatable {
  case freeDesktop
  case windowTopEdge

  public var label: String {
    switch self {
    case .freeDesktop: return "自由桌面"
    case .windowTopEdge: return "窗顶吸附"
    }
  }
}

public struct SpatialAnchorContext: Sendable, Equatable {
  public let currentPanelFrame: CoreRect
  public let screenVisibleFrame: CoreRect
  public let footLocalY: Double
  public let world: WorldState
  public let detachCooldownRemainingSeconds: Int
  public let isUserDraggingPet: Bool
  public let nowMs: Int64

  public init(
    currentPanelFrame: CoreRect,
    screenVisibleFrame: CoreRect,
    footLocalY: Double,
    world: WorldState,
    detachCooldownRemainingSeconds: Int = 0,
    isUserDraggingPet: Bool = false,
    nowMs: Int64 = CoreClock.nowMs()
  ) {
    self.currentPanelFrame = currentPanelFrame
    self.screenVisibleFrame = screenVisibleFrame
    self.footLocalY = footLocalY
    self.world = world
    self.detachCooldownRemainingSeconds = detachCooldownRemainingSeconds
    self.isUserDraggingPet = isUserDraggingPet
    self.nowMs = nowMs
  }
}

public struct SpatialAnchorResolution: Sendable, Equatable {
  public let mode: SpatialAnchorMode
  public let targetOrigin: CorePoint?
  public let patrolMinX: Double
  public let patrolMaxX: Double
  public let isPerchedOnWindow: Bool
  public let perchedWindowName: String?
  public let perchedWindowNumber: Int?
  public let fallbackReason: String?
  public let statusSummary: String

  public init(
    mode: SpatialAnchorMode,
    targetOrigin: CorePoint?,
    patrolMinX: Double,
    patrolMaxX: Double,
    isPerchedOnWindow: Bool,
    perchedWindowName: String? = nil,
    perchedWindowNumber: Int? = nil,
    fallbackReason: String? = nil,
    statusSummary: String
  ) {
    self.mode = mode
    self.targetOrigin = targetOrigin
    self.patrolMinX = patrolMinX
    self.patrolMaxX = patrolMaxX
    self.isPerchedOnWindow = isPerchedOnWindow
    self.perchedWindowName = perchedWindowName
    self.perchedWindowNumber = perchedWindowNumber
    self.fallbackReason = fallbackReason
    self.statusSummary = statusSummary
  }
}

@MainActor
public protocol SpatialAnchorAdapter: ObservableAdapter {
  var mode: SpatialAnchorMode { get }
  func resolve(context: SpatialAnchorContext) -> SpatialAnchorResolution
  func resetTracking()
}

public extension SpatialAnchorAdapter {
  var plane: DigitalHumanPlane { .spatial }
}

// MARK: - Cross-Cutting Plane: Structured White-Box Causal Observability Hub

public enum CausalTraceCategory: String, CaseIterable, Sendable, Codable, Equatable {
  case all
  case decision
  case perception
  case interaction
  case spatial
  case blocked
  case adapter

  public var label: String {
    switch self {
    case .all: return "全部"
    case .decision: return "决策"
    case .perception: return "感知"
    case .interaction: return "交互"
    case .spatial: return "空间"
    case .blocked: return "拦截"
    case .adapter: return "插槽"
    }
  }
}

public struct CausalTraceStep: Identifiable, Sendable, Equatable {
  public let id: String
  public let stage: String
  public let headline: String
  public let detail: String

  public init(stage: String, headline: String, detail: String) {
    self.id = "\(stage)|\(headline)|\(detail)"
    self.stage = stage
    self.headline = headline
    self.detail = detail
  }
}

public struct CausalTraceRecord: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let traceId: String
  public let timestampMs: Int64
  public let category: CausalTraceCategory
  public let source: String
  public let headline: String
  public let humanSummary: String
  public let steps: [CausalTraceStep]
  public let candidatesSnapshot: [CandidateUtilityScore]

  public init(
    id: UUID = UUID(),
    traceId: String = String(UUID().uuidString.prefix(8)).lowercased(),
    timestampMs: Int64 = CoreClock.nowMs(),
    category: CausalTraceCategory,
    source: String,
    headline: String,
    humanSummary: String,
    steps: [CausalTraceStep] = [],
    candidatesSnapshot: [CandidateUtilityScore] = []
  ) {
    self.id = id
    self.traceId = traceId
    self.timestampMs = timestampMs
    self.category = category
    self.source = source
    self.headline = headline
    self.humanSummary = humanSummary
    self.steps = steps
    self.candidatesSnapshot = candidatesSnapshot
  }
}

/// Central structured observability hub storing full 5-step causal chains (zero black boxes!).
@MainActor
public final class ObservabilityHub {
  public private(set) var traces: [CausalTraceRecord] = []
  public let maxTraces: Int

  public init(maxTraces: Int = 80) {
    self.maxTraces = max(20, maxTraces)
  }

  public func record(_ trace: CausalTraceRecord) {
    traces.insert(trace, at: 0)
    if traces.count > maxTraces {
      traces.removeLast(traces.count - maxTraces)
    }
  }

  public func filteredTraces(category: CausalTraceCategory) -> [CausalTraceRecord] {
    guard category != .all else { return traces }
    return traces.filter { $0.category == category }
  }

  public func clear() {
    traces.removeAll()
  }
}
