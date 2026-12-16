import QuartzCore
import Cocoa
import ImageIO
import os
import PetCore

/// A single source of stage time. A hidden window cannot supply display-link callbacks.
@MainActor
final class StageFrameDriver: NSObject {
  private final class Target: NSObject {
    weak var owner: StageFrameDriver?
    @MainActor @objc func fire(_ link: CADisplayLink) { owner?.display(link) }
  }

  private let target = Target()
  private weak var window: NSWindow?
  private var timer: Timer?
  private var link: CADisplayLink?
  private var generation: UInt64 = 0
  private var lastFire = 0.0
  private var action: ((TimeInterval) -> Void)?
  private(set) var hz: Double = 0
  var active: Bool { hz > 0 }
  var usesDisplayLink: Bool { link != nil }

  func start(window: NSWindow?, hz: Double, tick: @escaping (TimeInterval) -> Void) {
    stop()
    self.window = window
    self.hz = hz
    action = tick
    if let window {
      for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification,
                   NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(rebind), name: name, object: window)
      }
    }
    rebind()
  }

  func stop() {
    NotificationCenter.default.removeObserver(self)
    invalidate()
    hz = 0
    action = nil
    window = nil
  }

  private func invalidate() {
    generation &+= 1
    timer?.invalidate()
    timer = nil
    link?.invalidate()
    link = nil
  }

  @objc private func rebind() {
    invalidate()
    guard active else { return }
    lastFire = CACurrentMediaTime()
    if #available(macOS 14.0, *), hz == 60, let window, window.screen != nil,
       window.isVisible, window.occlusionState.contains(.visible), !window.isMiniaturized {
      target.owner = self
      let source = window.displayLink(target: target, selector: #selector(Target.fire(_:)))
      source.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
      source.add(to: .main, forMode: .common)
      link = source
    } else {
      let epoch = generation
      let timer = Timer(timeInterval: 1 / hz, repeats: true) { [weak self] timer in
        guard let self else { timer.invalidate(); return }
        MainActor.assumeIsolated {
          guard self.generation == epoch else { return }
          self.step()
        }
      }
      timer.tolerance = hz == 12 ? 0.025 : (hz == 30 ? 0.004 : 0.001)
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  }

  private func display(_ source: CADisplayLink) {
    guard link === source else { return }
    step()
  }

  private func step() {
    let now = CACurrentMediaTime()
    let dt = now - lastFire
    lastFire = now
    action?(hz == 60 ? dt : min(0.10, max(1 / 60, dt)))
  }
}

/// Pluggable AppKit 2.5D layered renderer implementing `PetRenderer`.
/// Enforces the visual continuity baseline:
/// - Declarative `PoseTransitionSpec` intermediate frame playback (`viaFrames`) before target pose
/// - Multi-frame sprite sequence playback (`frameAssets` + `frameRate`)
/// - Continuous 60fps/30fps-adaptive Living Idle breathing layer anchored at feet
/// - Second-order damped harmonic jelly spring physics + unified ambient shadow
@MainActor
public final class LayeredPetView: NSView, PetRenderer {
  private(set) lazy var playback = PetPlaybackSessionController(stageView: self)
  private(set) lazy var overlays = PetOverlayRenderer(stageView: self)
  private(set) lazy var geometry = PetHitTestGeometry(stageView: self)
  private(set) lazy var sprites = PetSpriteLayerRenderer(stageView: self)

  public struct PlaybackTelemetry: Equatable, Sendable {
    public let intentId: String
    public let activeLabel: String
    public let frameIndex: Int
    public let frameCount: Int
    public let fps: Double
    public let isLooping: Bool
    public let queuedLabels: [String]
    public let facingLeft: Bool
  }

  var patrolDirection: (() -> CGFloat)?
  var advancePatrol: ((CGFloat) -> CGFloat)?

  public var isFacingLeft: Bool { sprites.isFacingLeft }

  public func setPreferredFacing(left: Bool) {
    sprites.setPreferredFacing(left: left)
  }

  public var playbackTelemetry: PlaybackTelemetry { playback.playbackTelemetry }

  /// True while actively stepping a multi-frame transition or pose clip authored above 30fps (e.g. 60fps transitions & animations),
  /// allowing `DesktopFloatingStageAdapter` to run at native 60Hz instead of dropping half the frames at 30Hz!
  public var prefers60HzPlayback: Bool { playback.prefers60HzPlayback }

  /// Current stage tick cadence (12 / 30 / 60 Hz) reported by the hosting stage adapter for perf telemetry.
  public var reportedStageCadenceHz: Double {
    get { playback.reportedStageCadenceHz }
    set { playback.reportedStageCadenceHz = newValue }
  }

  func hasOneShotSequence(for intent: String) -> Bool {
    playback.hasOneShotSequence(for: intent)
  }

  /// Exact remaining duration (ms) of all in-flight Enter/Exit transition clips ahead of the target pose segment
  /// (including any un-fired choreography opening cue frames up to `cueFrameIndex`).
  public var remainingTransitionMs: Int64 { playback.remainingTransitionMs }

  /// Exact playback lifecycle phase (`.entering` / `.exiting` while transition clips or opening choreography cue run!).
  public var actionLifecyclePhase: PetLifecyclePhase { playback.actionLifecyclePhase }

  public static func smoothstep(_ t: CGFloat) -> CGFloat {
    let clamped = max(0.0, min(1.0, t))
    return clamped * clamped * (3.0 - 2.0 * clamped)
  }

  /// Alpha-preserving symmetric overlap crossfade envelope for Porter-Duff `sourceOver` (`incoming` over `outgoing`).
  /// Keeps combined interior opacity `>= 0.9994` across the entire `u ∈ [0, 1]` range so dark desktop backgrounds
  /// NEVER bleed through the character silhouette as an exposure dip/flash, while non-overlapping limbs dissolve smoothly.
  public static func crossfadeOpacities(forNormalizedProgress rawU: CGFloat) -> (outAlpha: CGFloat, inAlpha: CGFloat) {
    let u = max(0.0, min(1.0, rawU))
    let inAlpha = smoothstep(u / 0.55)
    let outAlpha = 1.0 - smoothstep((u - 0.45) / 0.55)
    return (outAlpha: outAlpha, inAlpha: inAlpha)
  }

  /// Exact 60Hz window-ledge drop/rise blend (`0.0` = standing at `primaryFootLocalY`, `1.0` = seated at `primarySeatLocalY`)
  /// synchronized with T1 `t_idle_to_sit_chin.webp` (`u ∈ [0.20, 0.48]`) and `t_sit_chin_to_idle.webp` (`u ∈ [0.54, 0.74]`).
  public static func windowLedgeSitBlend(forClipAssetPath path: String, progress u: CGFloat) -> CGFloat? {
    if path.contains("t_idle_to_sit_chin") {
      return smoothstep((u - 0.20) / 0.28)
    }
    if path.contains("t_sit_chin_to_idle") {
      return 1.0 - smoothstep((u - 0.54) / 0.20)
    }
    if path.contains("sit_ledge") {
      return 1.0
    }
    return nil
  }

  public func windowLedgeSitBlend(forTargetIntent targetIntent: String) -> CGFloat {
    playback.windowLedgeSitBlend(forTargetIntent: targetIntent)
  }

  /// Direct 60fps flight pose override used during single-window cross-window leaps.
  /// Shares the exact bottom-center anchor and ambient shadow of normal rendering so
  /// exiting flight override into resting idle produces bit-for-bit identical pixels with ZERO handoff flicker!
  public struct FlightFrameOverride {
    public var image: NSImage?
    public var imageLabel: String
    public var targetHeight: CGFloat
    public var scaleX: CGFloat
    public var scaleY: CGFloat
    public var horizontalFlip: CGFloat
    public var rotationRad: CGFloat

    public init(
      image: NSImage?,
      imageLabel: String,
      targetHeight: CGFloat,
      scaleX: CGFloat = 1.0,
      scaleY: CGFloat = 1.0,
      horizontalFlip: CGFloat = 1.0,
      rotationRad: CGFloat = 0.0
    ) {
      self.image = image
      self.imageLabel = imageLabel
      self.targetHeight = targetHeight
      self.scaleX = scaleX
      self.scaleY = scaleY
      self.horizontalFlip = horizontalFlip
      self.rotationRad = rotationRad
    }
  }

  public let actorId: String
  public var showsLeftQuickAdd: Bool = false { didSet { needsDisplay = true } }
  /// Optional minimum local X/Y coordinates eligible for pointer hits (used by window-perched
  /// panels positioned `.above` the host window so transparent edge pixels pass clicks straight through!).
  public var minimumHitX: CGFloat = 0.0
  public var minimumHitY: CGFloat = 0.0
  public var theme: UIThemeManifest = .fallbackMidnight {
    didSet {
      sprites.lastShadowGeometryKey = ""
      if !sprites.syncGPULayersIfEligible() {
        needsDisplay = true
      }
    }
  }
  public var flightOverride: FlightFrameOverride? = nil {
    didSet {
      if let flightOverride {
        flightIdentity = PlaybackIdentity(
          requestID: UUID(), performanceID: UUID(), segmentOrdinal: 0, mountGeneration: playback.mountGeneration,
          assetRevision: playback.assetRevision, dependentAssetRevision: playback.dependentAssetRevision,
          variantIdentity: flightOverride.imageLabel, poseRevision: playback.posePlaybackRevision,
          resolvedIntent: "crossWindowLeap", segmentKind: .body)
      } else {
        flightCenterOffset = 0
        flightIdentity = nil
      }
      if !sprites.syncGPULayersIfEligible() {
        needsDisplay = true
      }
    }
  }
  var flightCenterOffset: CGFloat = 0

  /// Frame-locked interactive choreography attached to a one-shot pose (e.g. head-pet dodge):
  /// optionally plays a seamless lead-in clip (`leadInClipAsset`) into `startFrameIndex`,
  /// triggers a callback right when a beat frame lands, and pauses cleanly ("freezes")
  /// on a dramatic pose frame before resuming recovery frames.
  public struct OneShotBeatChoreography {
    public let intentId: String
    public let leadInClipAsset: String?
    public let startFrameIndex: Int
    public let cueFrameIndex: Int
    public var holdFrameIndex: Int
    public var holdDuration: TimeInterval
    public var onCueReached: (@MainActor () -> Void)?

    public init(
      intentId: String,
      leadInClipAsset: String? = nil,
      startFrameIndex: Int = 0,
      cueFrameIndex: Int = 0,
      holdFrameIndex: Int = 0,
      holdDuration: TimeInterval = 0,
      onCueReached: (@MainActor () -> Void)? = nil
    ) {
      self.intentId = intentId
      self.leadInClipAsset = leadInClipAsset
      self.startFrameIndex = startFrameIndex
      self.cueFrameIndex = cueFrameIndex
      self.holdFrameIndex = holdFrameIndex
      self.holdDuration = holdDuration
      self.onCueReached = onCueReached
    }
  }

  /// Multi-stage variable-speed choreography driving a 60fps one-shot clip with per-stage speed
  /// multipliers, living breathing pose holds, foley cues, jelly impulses, and narrative bubbles.
  public struct MultiStageClipChoreography {
    public struct Stage: Equatable {
      public let id: String
      public let startFrame: Int
      public let endFrame: Int
      public let speedMultiplier: Double
      public let holdAtEndSeconds: TimeInterval
      public let bubbleText: String?
      public let bubbleStyle: PetBubbleStyle
      public let bubbleDuration: TimeInterval
      public let foleyCue: PetFoleyCue?
      public let jellyImpulse: CGFloat

      public init(
        id: String,
        startFrame: Int,
        endFrame: Int,
        speedMultiplier: Double = 1.0,
        holdAtEndSeconds: TimeInterval = 0.0,
        bubbleText: String? = nil,
        bubbleStyle: PetBubbleStyle = .speech,
        bubbleDuration: TimeInterval = 2.4,
        foleyCue: PetFoleyCue? = nil,
        jellyImpulse: CGFloat = 0.0
      ) {
        self.id = id
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.speedMultiplier = speedMultiplier
        self.holdAtEndSeconds = holdAtEndSeconds
        self.bubbleText = bubbleText
        self.bubbleStyle = bubbleStyle
        self.bubbleDuration = bubbleDuration
        self.foleyCue = foleyCue
        self.jellyImpulse = jellyImpulse
      }
    }

    public let intentId: String
    public let stages: [Stage]
    public var onStageEntered: (@MainActor (_ stage: Stage) -> Void)?

    public init(
      intentId: String,
      stages: [Stage],
      onStageEntered: (@MainActor (_ stage: Stage) -> Void)? = nil
    ) {
      self.intentId = intentId
      self.stages = stages
      self.onStageEntered = onStageEntered
    }

    public func stageIndex(forFrame frameIndex: Int) -> Int? {
      guard !stages.isEmpty else { return nil }
      if let hit = stages.firstIndex(where: { frameIndex >= $0.startFrame && frameIndex <= $0.endFrame }) {
        return hit
      }
      if frameIndex < stages[0].startFrame { return 0 }
      return stages.count - 1
    }
  }

  public var onTapActor: ((_ actorId: String, _ clickCount: Int) -> Void)?
  public var onTapActorZone: ((_ actorId: String, _ clickCount: Int, _ zone: PetBodyZone) -> Void)?
  public var onPetRubGesture: ((_ reversals: Int, _ totalTravelPt: Double) -> Void)?
  public var onLifecycleTransitionProgress: ((_ generation: UInt64, _ remainingMs: Int64) -> Void)?
  public var onEnterTransitionCompleted: ((_ generation: UInt64, _ intentId: String) -> Void)?
  public var onExitTransitionCompleted: ((_ generation: UInt64, _ targetIntent: String) -> Void)?
  /// Monotonic transition generation token bound by `PetActionStateMachine` so stale renderer callbacks are ignored.
  public var activeTransitionGeneration: UInt64 = 0
  public var onDragStart: ((_ screenPoint: NSPoint) -> Void)?
  public var onDragToOrigin: ((_ targetOrigin: NSPoint) -> Void)?
  public var onDragMoved: ((_ dx: CGFloat, _ dy: CGFloat) -> Void)?
  public var onDragSample: ((_ screenPoint: NSPoint) -> Void)?
  public var onDragEnded: ((_ screenPoint: NSPoint) -> Void)?
  public var onTapLeftQuickAdd: (() -> Void)?
  public var onRightClick: ((NSEvent) -> Void)?
  public var onOneShotSequenceFinished: ((_ generation: UInt64, _ intentId: String) -> Void)?
  public var onOneShotFrameAdvanced: ((_ generation: UInt64, _ intentId: String, _ frameIndex: Int) -> Void)?
  var posePlaybackRevision: UInt64 { playback.posePlaybackRevision }
  public var onWindowLedgeSitBlendChanged: ((_ sitBlend: CGFloat) -> Void)?
  var lastNotifiedSitBlend: CGFloat = -1.0
  public var isPerchedOnWindowEdge: Bool = false {
    didSet {
      guard isPerchedOnWindowEdge != oldValue else { return }
      sprites.lastShadowGeometryKey = ""
      if !sprites.syncGPULayersIfEligible() {
        needsDisplay = true
      }
    }
  }
  public var allowsDragPickup: Bool = true
  public var isDraggingNow: Bool { didDrag }
  public var currentPendulumDegrees: Double { Double(sprites.pendulumAngle) * 180.0 / .pi }
  public var acceptsExternalDropFeed = false { didSet { refreshDropRegistration() } }
  var internalDropTypes: [NSPasteboard.PasteboardType] = [] { didSet { refreshDropRegistration() } }
  var onInternalDrop: ((any PetInternalDragSource) -> Bool)?

  private func refreshDropRegistration() {
    var types = internalDropTypes
    if acceptsExternalDropFeed { types += [.fileURL, .URL, .string, .png, .tiff] }
    if types.isEmpty {
      unregisterDraggedTypes()
      overlays.clearDropEffects()
    } else {
      registerForDraggedTypes(types)
    }
  }
  public var onExternalDropHoverChanged: ((Bool) -> Void)?
  public var onExternalDropReceived: ((_ text: String?, _ fileURLs: [URL], _ imageData: Data?, _ screenPoint: NSPoint) -> Bool)?
  public var lastOverlayChannel: OverlayEffectChannel? { overlays.lastOverlayChannel }
  public var isOverlayActive: Bool { overlays.isOverlayActive }
  /// Screen-space rectangle of a macOS window currently occluding Naiwa from behind (used during
  /// `peek.edge` Act 1 leap-in behind window and Act 3 walk-out from behind window!).
  public var windowOcclusionScreenRect: NSRect? {
    get { sprites.windowOcclusionScreenRect }
    set { sprites.windowOcclusionScreenRect = newValue }
  }

  // Pure-GPU 60Hz Expressive Chat-Thinking Choreography (pondering eye-darts + curiosity head-tilt + rising matte-clay thought beads)
  public var isThinkingActive: Bool {
    get { sprites.isThinkingActive }
    set { sprites.isThinkingActive = newValue }
  }
  let liftedBlackboardKey: String
  let dragVxBlackboardKey: String
  let gazeXBlackboardKey: String
  let gazeYBlackboardKey: String
  let hoveredBlackboardKey: String
  public var livingEmotionKey: String { sprites.livingEmotionKey }

  var activeVariantPatchName: String? { playback.activeVariantPatchName }
  var danceAudioTime: TimeInterval? { playback.danceAudioTime }
  var bubbleText: String?
  var bubbleAlpha: CGFloat = 0.0
  private var transientBubbleHideTask: DispatchWorkItem?
  private var activeChoice: (spec: ChoicePromptSpec, onSelect: @MainActor (String) -> Void)?
  private(set) var choiceButtons: [NSButton] = []

  private(set) var quickAddAlpha: CGFloat = 0.0
  private(set) var quickAddHovered: Bool = false
  private var mouseDownScreen: NSPoint = .zero
  private var grabOffsetInPanel: NSPoint = .zero
  var isPointerInsidePet: Bool = false
  private(set) var didDrag = false
  private var pressedQuickAdd = false
  private var pressedValidBodyHit = false
  private(set) var pickupGeneration: UInt64 = 0
  private var press: (generation: UInt64, timestamp: TimeInterval)?
  var onPickupCancelled: (() -> Void)?
  private var pressedBodyZone: PetBodyZone = .belly

  public var isMultiStageHoldActiveForTesting: Bool { playback.isMultiStageHoldActiveForTesting }
  public var activeMultiStageSpeedForTesting: Double { playback.activeMultiStageSpeedForTesting }
  public var firedMultiStageIndicesForTesting: Set<Int> { playback.firedMultiStageIndicesForTesting }

  // Layer 1 PetCore back-and-forth body rub recognizer (replaces ad-hoc head-only tracking!)
  var petRubRecognizer = PetRubGestureRecognizer()

  public var hasActiveChoreography: Bool { playback.hasActiveChoreography }

  public var isInActiveChoreographyAfterCue: Bool { playback.isInActiveChoreographyAfterCue }

  public var activeChoreographyHoldRemaining: TimeInterval { playback.activeChoreographyHoldRemaining }

  public var isActivelyHeadRubbing: Bool { playback.isActivelyHeadRubbing }

  public func armOneShotChoreography(_ choreography: OneShotBeatChoreography) {
    playback.armOneShotChoreography(choreography)
  }

  public func clearOneShotChoreography() {
    playback.clearOneShotChoreography()
  }

  public func armMultiStageChoreography(_ choreography: MultiStageClipChoreography) {
    playback.armMultiStageChoreography(choreography)
  }

  public func clearMultiStageChoreography() {
    playback.clearMultiStageChoreography()
  }

  public func extendActiveChoreographyHold(by extraSeconds: TimeInterval) {
    playback.extendActiveChoreographyHold(by: extraSeconds)
  }

  func samplePetRubMotion(
    localPoint: NSPoint,
    insideBody: Bool,
    isMouseButtonPressed: Bool = false,
    now: TimeInterval = CACurrentMediaTime()
  ) {
    let outcome = petRubRecognizer.sampleHover(
      x: Double(localPoint.x),
      y: Double(localPoint.y),
      insideBody: insideBody,
      isMouseButtonPressed: isMouseButtonPressed,
      now: now
    )
    switch outcome {
    case .none:
      break
    case .warmingUp(let reversals):
      // First-principles physical signifier: on the very 1st back-and-forth reversal (never on 0-reversal pass-through),
      // give an unmistakable gentle clay yield + cozy lean + half-squint + 2 warm-amber GPU motes so users feel immediately
      // that hovering back-and-forth without clicking is petting Naiwa!
      sprites.triggerJellyImpulse(strength: reversals <= 1 ? 0.15 : 0.18)
      let towardCursorSign: CGFloat = (localPoint.x >= bounds.midX) ? -1.0 : 1.0
      overlays.rubWarmupLeanRad = towardCursorSign * 0.056
      overlays.rubWarmupLidDroop = max(overlays.rubWarmupLidDroop, 0.28)
      overlays.spawnGPURubWarmupMotes(near: localPoint)
      NativeAudioPlayer.shared.playFoley(.rubWarm, volumeMultiplier: 0.72)
      if !sprites.syncGPULayersIfEligible() {
        needsDisplay = true
      }
    case .triggered(let reversals, let totalTravelPt):
      onPetRubGesture?(reversals, totalTravelPt)
    }
  }

  public var activeRubWarmupIntensityForTesting: CGFloat { overlays.activeRubWarmupIntensityForTesting }

  public var activeRubWarmupMoteCountForTesting: Int { overlays.activeRubWarmupMoteCountForTesting }
  public var isUsingJumpClipOverride: Bool { sprites.isUsingJumpClipOverride }
  public var activeJumpClipTelemetry: (clipAsset: String, frameIndex: Int, facingLeft: Bool)? { sprites.activeJumpClipTelemetry }
  public var locomotionSpeedMultiplier: CGFloat {
    get { sprites.locomotionSpeedMultiplier }
    set { sprites.locomotionSpeedMultiplier = newValue }
  }
  public var sprintLeanRadians: CGFloat {
    get { sprites.sprintLeanRadians }
    set { sprites.sprintLeanRadians = newValue }
  }
  // Pixel storage is shared by all consumers of a frame. NSImage is a presentation wrapper only.
  var frameScheduler: any FrameDecodeScheduling
  var frameCache: PetFrameCache
  let audio: NativeAudioPlayer
  let hostTime: @MainActor () -> TimeInterval
  var globalRegistryRevision: UInt64 { playback.globalRegistryRevision }
  var mountGeneration: UInt64 { playback.mountGeneration }
  var decodeBucketPx: Int { playback.decodeBucketPx }
  var silhouetteScheduler: any FrameDecodeScheduling {
    get { geometry.silhouetteScheduler }
    set { geometry.silhouetteScheduler = newValue }
  }
  var actualStageCommitHz: Double { playback.actualStageCommitHz }
  var playbackSession: PlaybackSessionStateMachine? { playback.playbackSession }
  weak var playbackEvents: PlaybackEventRouter?
  var onPlaybackFailure: ((PlaybackIdentity) -> Void)?
  var onPlaybackCadenceChanged: (() -> Void)?
  var playbackIdentity: PlaybackIdentity? { playback.playbackIdentity }
  var committedBodyFrame: Int? { playback.committedBodyFrame }
  var hasAcceptedOrPlayingOneShot: Bool { playback.hasAcceptedOrPlayingOneShot }
  var committedOverlayFrame: Int? { overlays.committedOverlayFrame }

  func preparePlayback(requestID: UUID, ownerActivationID: UUID?, performanceID: UUID? = nil) {
    playback.preparePlayback(requestID: requestID, ownerActivationID: ownerActivationID, performanceID: performanceID)
  }

  func setFrameScheduler(_ scheduler: any FrameDecodeScheduling) {
    playback.setFrameScheduler(scheduler)
  }

  func setPresentationEnabled(_ enabled: Bool) {
    playback.setPresentationEnabled(enabled)
  }

  func registryDidChange(_ registry: PackRegistry) {
    playback.registryDidChange(registry)
  }

  /// Leap preparation shares frame ownership with the stage, including in-flight requests.
  func prepareFlightSprites(
    _ urls: [String: URL], ready: @escaping @MainActor ([String: NSImage]) -> Void
  ) {
    playback.prepareFlightSprites(urls, ready: ready)
  }

  /// True when resting peacefully in living idle with stationary cursor and zero active motion/particles —
  /// lets `DesktopFloatingStageAdapter` drop timer cadence from 30Hz to 12Hz low-power coalesced mode!
  public var isCalmStationaryIdleForLowPower: Bool {
    sprites.isLivingIdleActive
      && !sprites.isSpringActiveForDraw
      && !sprites.isLivingBlinking
      && sprites.gpuCrossfade == nil
      && overlays.gpuRubMotes.isEmpty
      && abs(overlays.rubWarmupLeanRad) < 0.001
      && abs(overlays.approachLeanRad) < 0.001
      && !overlays.isDropApproachActive
      && overlays.rubWarmupLidDroop < 0.004
      && sprites.shyLidDroop < 0.005
      && abs(sprites.targetEmotionRestingLidDroop - sprites.emotionRestingLidDroop) < 0.005
      && sprites.idleReturnSoftLockRemaining <= 0.001
      && sprites.idleGazeRampProgress >= 0.999
      && sprites.gazeIdleSeconds >= 2.2
      && !isPointerInsidePet
      && overlays.sparkParticles.isEmpty
      && overlays.sleepZzzParticles.isEmpty
      && !overlays.isDizzyStarVisualActive
      && !sprites.isThinkingActive
      && sprites.thinkingIntensity < 0.005
      && overlays.activeOverlayClip == nil
  }

  /// Releases transient 60fps video frame caches after settling in calm idle, keeping `living_idle` & its silhouettes warm.
  public func pruneTransientVideoFrameCaches() {
    playback.pruneTransientVideoFrameCaches()
  }

  public var pinnedLivingPlateCountForTesting: Int { playback.pinnedLivingPlateCountForTesting }
  public func hasPinnedLivingPlateForTesting(named asset: String) -> Bool {
    playback.hasPinnedLivingPlateForTesting(named: asset)
  }

  public var leftQuickAddRect: NSRect {
    NSRect(x: bounds.minX + 12, y: 14, width: 26, height: 26)
  }

  /// Shared rendering geometry & ambient shadow constants matching `CrossWindowLeapController` pixel-for-pixel.
  /// Desktop floating panels override these slightly to reserve a clean sky zone above head-top wearables for bubbles.
  public static let defaultRenderedHeightRatio: CGFloat = 0.74
  public static let defaultBaseVerticalOffset: CGFloat = -4.0
  public var renderedHeightRatio: CGFloat = LayeredPetView.defaultRenderedHeightRatio
  public var baseVerticalOffset: CGFloat = LayeredPetView.defaultBaseVerticalOffset
  public static let ambientShadowOffset = CGSize(width: 0, height: -4)
  public static let ambientShadowBlur: CGFloat = 10.0
  public static let ambientShadowAlpha: CGFloat = 0.22

  public convenience init(frame: NSRect, actorId: String = ActorRef.primaryPet.id) {
    // Select only the executor for synchronous XCTest fixtures. Every request still reserves,
    // decodes, passes the same readiness barrier, commits pixels, and advances the real timeline.
    let scheduler: any FrameDecodeScheduling = ProcessInfo.processInfo.processName.lowercased().contains("xctest")
      ? ImmediateFrameDecodeScheduler() : ConcurrentFrameDecodeScheduler.shared
    self.init(frame: frame, actorId: actorId, scheduler: scheduler)
  }

  init(frame: NSRect, actorId: String = ActorRef.primaryPet.id, scheduler: any FrameDecodeScheduling,
       audio: NativeAudioPlayer = .shared, hostTime: @escaping @MainActor () -> TimeInterval = { CACurrentMediaTime() },
       subscribeToSystemPressure: Bool = true) {
    self.frameScheduler = scheduler
    self.frameCache = PetFrameCache(scheduler: scheduler, label: actorId, subscribeToSystemPressure: subscribeToSystemPressure)
    self.audio = audio
    self.hostTime = hostTime
    self.actorId = actorId
    self.liftedBlackboardKey = BlackboardKey.isLifted(actorId: actorId)
    self.dragVxBlackboardKey = BlackboardKey.dragVelocityX(actorId: actorId)
    self.gazeXBlackboardKey = BlackboardKey.gazeX(actorId: actorId)
    self.gazeYBlackboardKey = BlackboardKey.gazeY(actorId: actorId)
    self.hoveredBlackboardKey = BlackboardKey.isHovered(actorId: actorId)
    super.init(frame: frame)
    playback.configureFrameCacheRecovery()
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    sprites.configureLayers()
    sprites.attachSprites()
    let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
    overlays.attachMoodLayers(backingScale: backingScale)
    sprites.attachQuickAdd(backingScale: backingScale)
    overlays.attachEffects(backingScale: backingScale)
  }

  public override func layout() {
    super.layout()
    overlays.layout()
    sprites.lastShadowGeometryKey = ""
    sprites.syncWindowOcclusionMask()
    if !sprites.syncGPULayersIfEligible() {
      geometry.refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: true)
    }
  }

  /// Hardware-accelerated even-odd `CAShapeLayer` mask cutting out `windowOcclusionScreenRect` (with macOS 10pt window corners)
  /// so Naiwa genuinely disappears BEHIND the macOS window on leap-in and genuinely emerges OUT FROM BEHIND it on walk-out!
  public func syncWindowOcclusionMask() {
    sprites.syncWindowOcclusionMask()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func updateFormSlots(
    _ slots: [String: AttachmentSlotSpec],
    assetOverrides: [String: [String: AttachmentSlotSpec]] = [:]
  ) {
    sprites.updateFormSlots(slots, assetOverrides: assetOverrides)
  }

  public func updateFormContext(
    _ form: FormManifest?,
    attachmentCatalog: [String: AttachmentItemSpec]
  ) {
    playback.updateFormContext(form, attachmentCatalog: attachmentCatalog)
  }

  public func updateLiveEyes(_ spec: LiveEyeRigSpec?) {
    sprites.updateLiveEyes(spec)
  }

  /// The active plate is requested first. All plates use the same budgeted cache as body frames.
  public func updateLivingIdle(_ spec: LivingIdleRigSpec?, baseDirectories: [URL]) {
    sprites.updateLivingIdle(spec, baseDirectories: baseDirectories)
  }

  /// Switches the live sculpted clay facial expression while in living idle (`calm`, `happy`, `curious`, `drowsy`, `grumpy`).
  public func setLivingEmotion(_ emotionKey: String) {
    sprites.setLivingEmotion(emotionKey)
  }

  public var isLivingIdleCurrentlyActive: Bool { sprites.isLivingIdleCurrentlyActive }
  public var isUsingGPUFastPathNow: Bool { sprites.isUsingGPUFastPathNow }
  public var isGPUCrossfadeActiveNow: Bool { sprites.isGPUCrossfadeActiveNow }

  /// Applies optional pack-declared custom hover/grab cursors (`FormVisualOverrides`),
  /// seamlessly falling back to the standard macOS cursors when unset or missing.
  public func updateVisualOverrides(_ overrides: FormVisualOverrides?, baseDirectories: [URL]) {
    geometry.updateVisualOverrides(overrides, baseDirectories: baseDirectories)
  }

  /// Clears cached pack images so hot-reloading an external/override pack updates visuals on the next frame!
  public func clearAssetCache() {
    playback.clearAssetCache()
  }

  func installPrewarmedClips(_ snapshot: PetPlaybackSessionController.PrewarmedClipSnapshot) {
    playback.installPrewarmedClips(snapshot)
  }

  public func syncIdlePhase(_ phase: TimeInterval = 0.0) {
    sprites.syncIdlePhase(phase)
  }

  struct DrawRequest {
    let token: CrossWindowDrawToken
    let done: @MainActor (CrossWindowDrawToken) -> Void
    let cancelled: @MainActor () -> Void
  }
  private(set) var pendingDrawCommitCallbacks: [UUID: DrawRequest] = [:]
  private var flightIdentity: PlaybackIdentity?

  private var drawIdentity: PlaybackIdentity? {
    if flightOverride != nil { return flightIdentity }
    return playback.playbackSession?.committedFrame?.identity
  }

  func invalidateDraws() {
    let requests = pendingDrawCommitCallbacks.values
    pendingDrawCommitCallbacks.removeAll()
    for request in requests { request.cancelled() }
  }

  public func notifyAfterNextDraw(_ callback: @escaping @MainActor () -> Void) {
    notifyAfterNextDraw(generation: playback.mountGeneration, onDraw: { _ in callback() }, onCancel: {})
  }

  @discardableResult
  func notifyAfterNextDraw(
    generation: UInt64, onDraw: @escaping @MainActor (CrossWindowDrawToken) -> Void,
    onCancel: @escaping @MainActor () -> Void
  ) -> CrossWindowDrawToken? {
    guard let window, let id = drawIdentity ?? playback.playbackIdentity else { onCancel(); return nil }
    let token = CrossWindowDrawToken(drawRequestID: UUID(), windowNumber: window.windowNumber,
                                     generation: generation, frameIdentity: id)
    pendingDrawCommitCallbacks[token.drawRequestID] = DrawRequest(token: token, done: onDraw, cancelled: onCancel)
    sprites.disableGPULayerFastPathIfNeeded()
    needsDisplay = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
      self?.pendingDrawCommitCallbacks.removeValue(forKey: token.drawRequestID)?.cancelled()
    }
    return token
  }

  func cancelDraw(_ token: CrossWindowDrawToken) {
    pendingDrawCommitCallbacks.removeValue(forKey: token.drawRequestID)
  }

  func acknowledgeDraw() {
    guard let drawn = drawIdentity, let window, window.isVisible else { return }
    let tokens = pendingDrawCommitCallbacks.values.map(\.token).filter {
      $0.windowNumber == window.windowNumber && $0.frameIdentity == drawn
    }
    guard !tokens.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      for token in tokens {
        guard let request = pendingDrawCommitCallbacks.removeValue(forKey: token.drawRequestID) else { continue }
        guard self.window?.windowNumber == token.windowNumber, self.drawIdentity == token.frameIdentity,
              self.playback.mountGeneration == token.frameIdentity.mountGeneration else { request.cancelled(); continue }
        request.done(token)
      }
    }
  }

  /// Clears all stale visual & hover state before offscreen reuse so Paint-Before-Reveal
  /// never carries over an old sprite, lingering bubble, or hover `+` button from a prior session.
  public func resetTransientVisualState() {
    playback.beginRemount()
    invalidateDraws()
    overlays.endTimedOverlay()
    flightOverride = nil
    sprites.prepareForRemount()
    playback.resetSegments()
    resetPickupPress()
    overlays.resetParticles()
    bubbleText = nil
    bubbleAlpha = 0.0
    quickAddAlpha = 0.0
    quickAddHovered = false
    petRubRecognizer.resetAll()
    needsDisplay = true
  }

  /// Seamlessly pins the underlying idle sprite before clearing `flightOverride` so
  /// exiting single-window flight into resting idle has zero frame gap or reload delay.
  public func settleFromFlightOverride(
    restingImage: NSImage?,
    restingAssetName: String,
    restingIntentSignature: String
  ) {
    sprites.pinRestingSprite(restingImage, named: restingAssetName)
    playback.settleFromFlight(restingIntentSignature: restingIntentSignature)
    sprites.settleFromFlight()
    flightOverride = nil
    if !sprites.syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  public func triggerLandingBounce(impactStrength: CGFloat = 1.0) {
    sprites.triggerLandingBounce(impactStrength: impactStrength)
  }

  /// Coalesces multiple visual mutations (facing + jump frame + physics + state handoff) into ONE atomic GPU `CATransaction`,
  /// eliminating multi-commit frame tearing and intermediate shadow/scale snaps during takeoff and landing.
  public func performBatchedVisualUpdate(_ body: () -> Void) {
    sprites.performBatchedVisualUpdate(body)
  }

  /// Atomically updates both the phase-locked jump/fall clip frame and GPU squash/tilt/shadow overrides in ONE transaction.
  @discardableResult
  public func applyParabolicJumpStep(
    clipAsset: String,
    progress: Double,
    facingLeft: Bool,
    baseDirectories: [URL],
    scaleX: CGFloat,
    scaleY: CGFloat,
    tiltRad: CGFloat,
    shadowOpacity: CGFloat,
    skipCrossfade: Bool = false
  ) -> Bool {
    sprites.applyParabolicJumpStep(clipAsset: clipAsset, progress: progress, facingLeft: facingLeft, baseDirectories: baseDirectories, scaleX: scaleX, scaleY: scaleY, tiltRad: tiltRad, shadowOpacity: shadowOpacity, skipCrossfade: skipCrossfade)
  }

  /// Applies pure-GPU CoreAnimation squash/stretch/tilt/shadow overrides during a parabolic jump (zero CPU redraw!).
  public func applyJumpPhysics(scaleX: CGFloat, scaleY: CGFloat, tiltRad: CGFloat, shadowOpacity: CGFloat) {
    sprites.applyJumpPhysics(scaleX: scaleX, scaleY: scaleY, tiltRad: tiltRad, shadowOpacity: shadowOpacity)
  }

  /// Phase-locks an authored 60fps O(1) 3/4 jump WebP (`jump_anticipation_34` / `jump_airborne_34`) directly
  /// to `ParabolicJumpPlan` normalized progress `u in [0, 1]`, automatically mirroring left/right!
  @discardableResult
  public func applyParabolicJumpFrame(
    clipAsset: String,
    progress: Double,
    facingLeft: Bool,
    baseDirectories: [URL],
    skipCrossfade: Bool = false
  ) -> Bool {
    sprites.applyParabolicJumpFrame(clipAsset: clipAsset, progress: progress, facingLeft: facingLeft, baseDirectories: baseDirectories, skipCrossfade: skipCrossfade)
  }

  public func clearParabolicJumpClipOverride() {
    sprites.clearParabolicJumpClipOverride()
  }

  /// Resets synthetic jump squash/tilt/shadow while preserving `jumpOverrideImage` until the
  /// incoming landing pose (`jump.land` or `t_fall_to_idle_60`) commits on the exact same transaction (0-frame flash!).
  public func resetJumpTransformPreservingOverride() {
    sprites.resetJumpTransformPreservingOverride()
  }

  public func resetJumpPhysics() {
    sprites.resetJumpPhysics()
  }

  /// Spawns subtle GPU-animated warm-clay dust puffs right under the soles on touchdown (0.28s, zero draw(_:)!).
  public func triggerClayLandingDust(intensity: CGFloat = 1.0) {
    overlays.triggerClayLandingDust(intensity: intensity)
  }

  /// Spawns a compact backward push-off dust puff right as the soles leave the floor on parabolic jump takeoff.
  public func triggerClayTakeoffDust(horizontalSign: CGFloat, intensity: CGFloat = 0.85) {
    overlays.triggerClayTakeoffDust(horizontalSign: horizontalSign, intensity: intensity)
  }

  public enum ClayFeedingParticleStyle {
    case happyHearts
    case spicySteam
    case pickyDrops
  }

  /// Plays a crisp 3-beat GPU Q-bounce chewing rhythm (`0.0s / 0.17s / 0.34s`, zero draw(_:)!).
  public func triggerChewSequence(accepted: Bool) {
    sprites.triggerChewSequence(accepted: accepted)
  }

  /// Spawns GPU-animated warm-clay feeding particles above Naiwa's head (0.82s self-cleaning, zero draw(_:)!).
  public func triggerFeedingParticles(style: ClayFeedingParticleStyle) {
    overlays.triggerFeedingParticles(style: style)
  }

  public func triggerJellyImpulse(strength: CGFloat = 0.42) {
    sprites.triggerJellyImpulse(strength: strength)
  }

  /// Displays a lightweight transient Clay speech bubble above the pet without disturbing active animation tracks.
  public func showTransientBubble(_ text: String, duration: TimeInterval = 2.0) {
    transientBubbleHideTask?.cancel()
    bubbleText = text
    bubbleAlpha = 0.05
    sprites.disableGPULayerFastPathIfNeeded()
    needsDisplay = true
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.bubbleText = nil
      self.bubbleAlpha = 0.0
      if !self.sprites.syncGPULayersIfEligible() {
        self.needsDisplay = true
      }
    }
    transientBubbleHideTask = work
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0.6, duration), execute: work)
  }

  func nudgeAttentionGaze() {
    sprites.nudgeAttentionGaze()
  }

  func mouthCenter() -> CGPoint {
    overlays.mouthCenter()
  }

  var mouthScreenPoint: CGPoint? { overlays.mouthScreenPoint }

  func revokePresentation(owner: UUID) {
    overlays.revokePresentation(owner: owner)
  }

  func beginTimedOverlay(_ spec: AnimatedOverlayEffectSpec, token: LiftSessionToken) {
    overlays.beginTimedOverlay(spec, token: token)
  }

  func endTimedOverlay() {
    overlays.endTimedOverlay()
  }

  public var activeApproachLeanForTesting: CGFloat { overlays.activeApproachLeanForTesting }

  public func setApproachStance(_ stance: ApproachStanceSpec?) {
    overlays.setApproachStance(stance)
  }
  public func setDropHoverAura(_ active: Bool) {
    overlays.setDropHoverAura(active)
  }

  public func emitParticles(_ spec: ProceduralParticleSpec) {
    overlays.emitParticles(spec)
  }

  func clearDropEffects(owner: UUID? = nil) {
    overlays.clearDropEffects(owner: owner)
  }

  func emitRadialSparks() {
    overlays.emitRadialSparks()
  }

  /// Emits particles for a presentation that requests a celebration effect.
  public func triggerCelebrationSparks() {
    overlays.triggerCelebrationSparks()
  }

  public func apply(state: ComposedActorState) {
    playback.apply(state: state)
  }

  public func tick(dt: TimeInterval, blackboard: any ContextBlackboard) {
    // During single-window flight, CrossWindowLeapController drives 60fps animation directly
    if flightOverride != nil || !playback.presentationEnabled { return }
    let tickStart = CACurrentMediaTime()
    playback.beginTick()
    geometry.beginTick()
    let prevFrameIdx = playback.currentFrameIndex
    let prevSegLabel = playback.activeSegment?.label
    var frameJump = 0
    var dirty = false
    let clampedDt = min(0.05, max(0.001, dt))

    // 0. Smooth bubble entrance fade (no harsh 1-frame bubble pop!)
    if let text = bubbleText, !text.isEmpty, bubbleAlpha < 0.999 {
      bubbleAlpha = min(1.0, bubbleAlpha + CGFloat(clampedDt) * 5.2)
      dirty = true
    }

    sprites.advanceBlend(clampedDt: clampedDt, dirty: &dirty)
    playback.advancePlayback(dt: dt, clampedDt: clampedDt, dirty: &dirty)
    sprites.advanceSpring(clampedDt: clampedDt, dirty: &dirty)
    overlays.advanceStance(clampedDt: clampedDt, dirty: &dirty)
    sprites.advanceGaze(dt: dt, clampedDt: clampedDt, blackboard: blackboard, dirty: &dirty)
    sprites.advanceMotion(dt: dt, clampedDt: clampedDt, blackboard: blackboard, dirty: &dirty)
    overlays.advanceParticles(dt: dt, clampedDt: clampedDt, dirty: &dirty)
    sprites.advanceBreathing(dt: dt, clampedDt: clampedDt, dirty: &dirty)
    // 4. Hover-revealed left-side quick-add `+` button
    if showsLeftQuickAdd, let win = window {
      let mouse = NSEvent.mouseLocation
      let inside = win.frame.contains(mouse)
      let target: CGFloat = (inside && !didDrag) ? 1.0 : 0.0
      if abs(quickAddAlpha - target) > 0.01 {
        quickAddAlpha += (target - quickAddAlpha) * min(1.0, CGFloat(clampedDt) * 16.0)
        dirty = true
      }
      let local = NSPoint(x: mouse.x - win.frame.minX, y: mouse.y - win.frame.minY)
      let hoverPlus = inside && leftQuickAddRect.insetBy(dx: -4, dy: -4).contains(local)
      if hoverPlus != quickAddHovered {
        quickAddHovered = hoverPlus
        dirty = true
      }
    }

    let advanceMs = (CACurrentMediaTime() - tickStart) * 1000.0
    var gpuSyncMs: Double = 0
    if dirty {
      let gpuStart = CACurrentMediaTime()
      if !sprites.syncGPULayersIfEligible() {
        needsDisplay = true
      }
      gpuSyncMs = (CACurrentMediaTime() - gpuStart) * 1000.0
    }
    if let seg = playback.activeSegment, seg.label == prevSegLabel, seg.count > 1 {
      let delta = playback.currentFrameIndex - prevFrameIdx
      if delta > 1 {
        frameJump = delta
      }
    }
    let totalMs = (CACurrentMediaTime() - tickStart) * 1000.0
    let clipLabel: String
    if let seg = playback.activeSegment {
      if case .animatedClip(let p, _, _) = seg.source {
        clipLabel = (p as NSString).lastPathComponent
      } else {
        clipLabel = seg.label
      }
    } else {
      clipLabel = sprites.isLivingIdleActive ? "living_idle" : sprites.baseImageName
    }
    PetPerfLogger.shared.recordFrameTick(
      totalMs: totalMs,
      advanceMs: advanceMs,
      decodeMs: playback.currentTickDecodeMs,
      gpuSyncMs: gpuSyncMs + playback.currentTickGPUSyncMs,
      silhouetteMs: geometry.currentTickSilhouetteMs,
      cursorMs: geometry.currentTickCursorMs,
      intent: playback.displayedIntent ?? "idle.front",
      clip: clipLabel,
      frameIndex: playback.currentFrameIndex,
      frameJump: frameJump,
      cadenceHz: playback.reportedStageCadenceHz
    )
  }

  /// Tight view-local bounding rect of Naiwa's actual visible silhouette pixels (used for drop-approach & tracking).
  public var currentInteractiveSilhouetteBoundingRect: CGRect { geometry.currentInteractiveSilhouetteBoundingRect }

  /// Tight scanline cursor rects currently registered for Naiwa's visible silhouette (exposed for deterministic unit tests).
  public var currentSilhouetteCursorBandsForTesting: [CGRect] { geometry.currentSilhouetteCursorBandsForTesting }

  /// True while the pointer is hovered over Naiwa, actively dragging, or holding a non-arrow pet cursor.
  public var hasActiveHoverOrDragState: Bool { geometry.hasActiveHoverOrDragState }

  /// Unmounted layout previews can ask for a zone before loading an image.
  /// Mouse and drop handlers always use the committed silhouette directly.
  public func bodyZone(at localPoint: NSPoint) -> PetBodyZone? {
    if window == nil, geometry.currentSpriteHitPlacement() == nil, playback.currentFormManifest != nil {
      return geometry.previewZone(at: localPoint)
    }
    return geometry.bodyZone(at: localPoint)
  }

  public func hitTest(localPoint: CorePoint, for actorId: String) -> String? {
    geometry.hitTest(localPoint: localPoint, for: actorId)
  }

  public func showChoicePrompt(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {
    clearChoicePrompt()
    activeChoice = (spec, onSelect)
    bubbleText = spec.title

    let count = spec.options.count
    guard count > 0 else { return }
    let btnW: CGFloat = min(76, (bounds.width - 16) / CGFloat(count) - 4)
    let totalW = CGFloat(count) * btnW + CGFloat(max(0, count - 1)) * 6
    let startX = (bounds.width - totalW) / 2

    for (idx, opt) in spec.options.enumerated() {
      let btn = NSButton(title: opt.label, target: self, action: #selector(handleChoiceButton(_:)))
      btn.bezelStyle = .rounded
      btn.controlSize = .small
      btn.identifier = NSUserInterfaceItemIdentifier(opt.id)
      btn.frame = NSRect(x: startX + CGFloat(idx) * (btnW + 6), y: 6, width: btnW, height: 22)
      addSubview(btn)
      choiceButtons.append(btn)
    }
    needsDisplay = true
  }

  public func clearChoicePrompt() {
    for btn in choiceButtons { btn.removeFromSuperview() }
    choiceButtons.removeAll()
    activeChoice = nil
  }

  @objc private func handleChoiceButton(_ sender: NSButton) {
    guard let optId = sender.identifier?.rawValue, let active = activeChoice else { return }
    clearChoicePrompt()
    active.onSelect(optId)
  }

  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  public override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    for btn in choiceButtons where btn.frame.contains(local) {
      return btn
    }
    if geometry.hitTest(localPoint: CorePoint(x: local.x, y: local.y), for: actorId) != nil {
      return self
    }
    return nil
  }

  /// True if `localPoint` hits a visible quick-add button or choice button (excludes main body silhouette).
  func hasNonBodyInteractiveHit(at localPoint: NSPoint) -> Bool {
    geometry.hasNonBodyInteractiveHit(at: localPoint)
  }

  /// True if `localPoint` hits Naiwa's visible pixel silhouette, visible quick-add control, or choice buttons.
  public func hasInteractiveHit(at localPoint: NSPoint) -> Bool {
    geometry.hasInteractiveHit(at: localPoint)
  }

  var onPresentedHitGeometryChanged: (() -> Void)?

  func refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: Bool = false) {
    if !force { onPresentedHitGeometryChanged?() }
    geometry.refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: force)
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    geometry.rebuildTrackingAreas()
  }

  public var isActivelyDragging: Bool { didDrag }
  public var isPointerPressActive: Bool { didDrag || pressedValidBodyHit || pressedQuickAdd }

  /// Reinforces the sculpted hand cursor immediately on window-delivered pointer/cursor events.
  func reinforceCursorForWindowEvent(_ event: NSEvent) {
    geometry.reinforceCursorForWindowEvent(event)
  }

  /// Actively synchronizes hover cursor & passive PetRub sampling at pointer-move latency so
  /// moving onto Naiwa's exact visible silhouette immediately triggers the sculpted hand cursor
  /// and moving off cleanly yields control back to the desktop / underlying window!
  @discardableResult
  public func syncExternalHoverCursor(
    localPoint: NSPoint,
    isInsideWindow: Bool,
    isMouseButtonPressed: Bool = false,
    now: TimeInterval = CACurrentMediaTime(),
    precomputedZone: PetBodyZone?? = nil
  ) -> Bool {
    geometry.syncExternalHoverCursor(localPoint: localPoint, isInsideWindow: isInsideWindow, isMouseButtonPressed: isMouseButtonPressed, now: now, precomputedZone: precomputedZone)
  }

  public override func resetCursorRects() {
    geometry.rebuildCursorRects()
  }

  public override func cursorUpdate(with event: NSEvent) {
    geometry.applyClayCursor(for: convert(event.locationInWindow, from: nil), forceSet: true)
  }

  public override func mouseEntered(with event: NSEvent) {
    geometry.applyClayCursor(for: convert(event.locationInWindow, from: nil), forceSet: true)
  }

  public override func mouseMoved(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    geometry.applyClayCursor(for: local, forceSet: false)
    if !didDrag {
      let pressed = (NSEvent.pressedMouseButtons != 0)
      samplePetRubMotion(localPoint: local, insideBody: geometry.bodyZone(at: local) != nil, isMouseButtonPressed: pressed)
    }
  }

  public override func mouseExited(with event: NSEvent) {
    isPointerInsidePet = false
    if !didDrag {
      geometry.clearCursor()
    }
  }

  /// Locks the absolute grab anchor directly to Naiwa's top-center scruff (used when peeling off a window edge)
  /// so rapid trackpad shakes NEVER accumulate cursor-to-pet drift!
  public func lockGrabAnchorToScruff() {
    grabOffsetInPanel = NSPoint(x: bounds.width * 0.5, y: bounds.height * 0.76)
  }

  func resetPickupPress() {
    pickupGeneration &+= 1
    press = nil
    pressedQuickAdd = false
    pressedValidBodyHit = false
    didDrag = false
    mouseDownScreen = .zero
    grabOffsetInPanel = .zero
    petRubRecognizer.resetAll()
  }

  func cancelActivePickup() {
    let wasPressed = isPointerPressActive
    resetPickupPress()
    if wasPressed {
      isPointerInsidePet = false
      geometry.clearCursor(force: true)
      window?.invalidateCursorRects(for: self)
    }
    onPickupCancelled?()
  }

  func matchesPickup(_ event: NSEvent) -> Bool {
    guard let press else { return false }
    return press.generation == pickupGeneration && event.timestamp >= press.timestamp
  }

  public override func mouseDown(with event: NSEvent) {
    if isPointerPressActive { cancelActivePickup() }
    pickupGeneration &+= 1
    let local = convert(event.locationInWindow, from: nil)
    if showsLeftQuickAdd && quickAddAlpha > 0.2 && leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(local) {
      press = (pickupGeneration, event.timestamp)
      pressedQuickAdd = true
      pressedValidBodyHit = false
      return
    }
    pressedQuickAdd = false
    guard let zone = geometry.bodyZone(at: local) else {
      pressedValidBodyHit = false
      return
    }
    press = (pickupGeneration, event.timestamp)
    pressedValidBodyHit = true
    pressedBodyZone = zone
    petRubRecognizer.notePointerClick(at: CACurrentMediaTime())
    didDrag = false
    mouseDownScreen = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    if let win = window {
      grabOffsetInPanel = NSPoint(
        x: mouseDownScreen.x - win.frame.minX,
        y: mouseDownScreen.y - win.frame.minY
      )
    }
    // Keep the current body-zone cursor crisp on click; switch to grab fist only once drag crosses 6pt!
    geometry.applyClayCursor(for: local, forceSet: false)
  }

  public override func mouseDragged(with event: NSEvent) {
    guard matchesPickup(event), !pressedQuickAdd, pressedValidBodyHit, allowsDragPickup else { return }
    let cur = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    let dx = cur.x - mouseDownScreen.x
    let dy = cur.y - mouseDownScreen.y
    if !didDrag && hypot(dx, dy) > 6.0 {
      didDrag = true
      petRubRecognizer.noteLiftDragStarted()
      geometry.beginGrab()
      onDragStart?(cur)
      guard matchesPickup(event) else { return }
    }
    if didDrag {
      let targetOrigin = NSPoint(
        x: round(cur.x - grabOffsetInPanel.x),
        y: round(cur.y - grabOffsetInPanel.y)
      )
      if let onDragToOrigin {
        onDragToOrigin(targetOrigin)
      } else {
        onDragMoved?(dx, dy)
      }
      onDragSample?(cur)
      mouseDownScreen = cur
    }
  }

  public override func mouseUp(with event: NSEvent) {
    guard matchesPickup(event) else { return }
    press = nil
    let local = convert(event.locationInWindow, from: nil)
    if pressedQuickAdd {
      pressedQuickAdd = false
      if leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(local) {
        onTapLeftQuickAdd?()
      }
      return
    }
    guard pressedValidBodyHit || didDrag else { return }
    pressedValidBodyHit = false
    if didDrag {
      didDrag = false
      window?.invalidateCursorRects(for: self)
      if geometry.bodyZone(at: local) != nil {
        geometry.applyClayCursor(for: local, forceSet: true)
      } else {
        isPointerInsidePet = false
        geometry.clearCursor(force: true)
      }
      onDragEnded?(window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
      return
    }
    if geometry.bodyZone(at: local) != nil {
      geometry.applyClayCursor(for: local, forceSet: true)
    }
    petRubRecognizer.notePointerClick(at: CACurrentMediaTime())
    if let onTapActorZone {
      onTapActorZone(actorId, event.clickCount, pressedBodyZone)
    } else {
      onTapActor?(actorId, event.clickCount)
    }
  }

  public override func rightMouseUp(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    guard geometry.hitTest(localPoint: CorePoint(x: local.x, y: local.y), for: actorId) != nil else { return }
    onRightClick?(event)
  }

  // MARK: - Persistent Real Desktop Drag-and-Drop Feed (NSDraggingDestination)

  public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }

  public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let operation = dropOperation(sender)
    onExternalDropHoverChanged?(!operation.isEmpty)
    return operation
  }

  public override func draggingExited(_ sender: NSDraggingInfo?) {
    onExternalDropHoverChanged?(false)
  }

  public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    onExternalDropHoverChanged?(false)
    let operation = dropOperation(sender)
    if operation == .move, let source = sender.draggingSource as? any PetInternalDragSource {
      return onInternalDrop?(source) ?? false
    }
    guard operation == .copy else { return false }
    let pb = sender.draggingPasteboard
    let (fileURLs, imageData) = PetDropPayload.filesAndImage(pb)
    let rawText = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = rawText?.isEmpty == false ? rawText : pb.string(forType: .URL)
    let screenPoint = window?.convertPoint(toScreen: sender.draggingLocation) ?? NSEvent.mouseLocation
    return onExternalDropReceived?(text, fileURLs, imageData, screenPoint) ?? false
  }

  private func dropOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
    dropOperation(at: convert(sender.draggingLocation, from: nil),
                  isInternal: sender.draggingSource is any PetInternalDragSource,
                  hasExternalContent: hasFeedablePasteboardContent(sender.draggingPasteboard))
  }

  func dropOperation(at local: NSPoint, isInternal: Bool, hasExternalContent: @autoclosure () -> Bool) -> NSDragOperation {
    guard geometry.isBodyDropTarget(at: local) else { return [] }
    let input = DesktopInputOwnershipController.shared
    if isInternal {
      return !internalDropTypes.isEmpty && (input.isInternalDragSessionActive || input.internalDropPending) ? .move : []
    }
    guard !input.internalDropPending else { return [] }
    return acceptsExternalDropFeed && hasExternalContent() ? .copy : []
  }

  private func hasFeedablePasteboardContent(_ pb: NSPasteboard) -> Bool {
    if let types = pb.types {
      if types.contains(.fileURL) || types.contains(.URL) || types.contains(.string) || types.contains(.png) || types.contains(.tiff) {
        return true
      }
    }
    return false
  }

  var flightDrawCount: Int { sprites.flightDrawCount }

  public override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    sprites.draw(dirtyRect)
  }

  func computeCanonicalSpriteGeometry(for img: NSImage, rig: PoseRigSpec?, physics: [String: Double]? = nil) -> (width: CGFloat, height: CGFloat, baselineLift: CGFloat) {
    sprites.computeCanonicalSpriteGeometry(for: img, rig: rig, physics: physics)
  }

  /// Renders a real engine diagnostic tile for one `(form, sprite, attachments)` cell used by `--diag-attachment-matrix`.
  public static func renderAttachmentMatrixCell(
    spriteName: String,
    form: FormManifest,
    attachmentCatalog: [String: AttachmentItemSpec],
    equippedAttachments: [String: String],
    baseDirectories: [URL],
    cellSize: NSSize = NSSize(width: 240, height: 240)
  ) -> NSImage? {
    PetSpriteLayerRenderer.renderAttachmentMatrixCell(spriteName: spriteName, form: form, attachmentCatalog: attachmentCatalog, equippedAttachments: equippedAttachments, baseDirectories: baseDirectories, cellSize: cellSize)
  }

  /// Renders a live engine mid-transition frame at progress `t` (`0...1`) between two sprites
  /// to visually prove smooth equal-energy crossfade & wearable landmark gliding!
  public static func renderTransitionSampleCell(
    fromSprite: String,
    toSprite: String,
    progress t: Double,
    form: FormManifest,
    attachmentCatalog: [String: AttachmentItemSpec],
    equippedAttachments: [String: String],
    baseDirectories: [URL],
    cellSize: NSSize = NSSize(width: 180, height: 180)
  ) -> NSImage? {
    PetSpriteLayerRenderer.renderTransitionSampleCell(fromSprite: fromSprite, toSprite: toSprite, progress: t, form: form, attachmentCatalog: attachmentCatalog, equippedAttachments: equippedAttachments, baseDirectories: baseDirectories, cellSize: cellSize)
  }

  var visualURLResolver: ((String) -> URL?)?
  var pluginAssetOwner: ((URL) -> String?)?
}
