import AVFoundation
import Cocoa
import ImageIO
import os
import PetCore

/// Pluggable AppKit 2.5D layered renderer implementing `PetRenderer`.
/// Enforces the visual continuity baseline:
/// - Declarative `PoseTransitionSpec` intermediate frame playback (`viaFrames`) before target pose
/// - Multi-frame sprite sequence playback (`frameAssets` + `frameRate`)
/// - Continuous 60fps/30fps-adaptive Living Idle breathing layer anchored at feet
/// - Second-order damped harmonic jelly spring physics + unified ambient shadow
@MainActor
public final class LayeredPetView: NSView, PetRenderer {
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

  private enum FrameSource {
    case paths([String])
    case animatedClip(assetPath: String, clip: AnimatedWebPClip, reversed: Bool)

    var count: Int {
      switch self {
      case .paths(let list): return list.count
      case .animatedClip(_, let clip, _): return clip.frameCount
      }
    }

    func cacheKey(at index: Int) -> String {
      switch self {
      case .paths(let list):
        return list[index]
      case .animatedClip(let assetPath, let clip, let reversed):
        let actual = reversed ? (clip.frameCount - 1 - index) : index
        return "\(assetPath)#\(actual)"
      }
    }
  }

  private struct FrameSegment {
    let label: String
    let source: FrameSource
    let baseDirectories: [URL]
    let fps: Double
    let looping: Bool
    var mirrorsTravel = false
    var nativeFacingLeft = false
    var strideWidthRatio: Double? = nil
    var strideRampInStart: Double = 0.0
    var strideRampInEnd: Double = 0.0
    var strideRampOutStart: Double = 1.0
    var strideRampOutEnd: Double = 1.0
    var loopStartIndex = 0
    var variantPatch: AnimatedWebPClip?

    func cacheKey(at index: Int) -> String {
      let key = source.cacheKey(at: index)
      guard let variantPatch else { return key }
      return "\(key)|\(variantPatch.url.path)"
    }

    var count: Int { source.count }

    func strideEnvelopeMultiplier(atNormalizedProgress rawProgress: Double) -> Double {
      guard let ratio = strideWidthRatio, ratio.isFinite, ratio > 0 else { return 0.0 }
      let u = max(0.0, min(1.0, rawProgress))
      let inStart = max(0.0, min(1.0, strideRampInStart))
      let inEnd = max(inStart, min(1.0, strideRampInEnd))
      let outStart = max(0.0, min(1.0, strideRampOutStart))
      let outEnd = max(outStart, min(1.0, strideRampOutEnd))
      let rampIn: Double
      if u < inStart {
        rampIn = 0.0
      } else if inEnd > inStart && u < inEnd {
        let t = (u - inStart) / (inEnd - inStart)
        rampIn = t * t * (3.0 - 2.0 * t)
      } else {
        rampIn = 1.0
      }
      let rampOut: Double
      if u > outEnd {
        rampOut = 0.0
      } else if outEnd > outStart && u > outStart {
        let t = 1.0 - (u - outStart) / (outEnd - outStart)
        rampOut = t * t * (3.0 - 2.0 * t)
      } else {
        rampOut = 1.0
      }
      return max(0.0, min(1.0, rampIn * rampOut))
    }

    func index(for tick: Int) -> Int {
      let n = count
      if tick < n { return tick }
      guard looping else { return max(0, n - 1) }
      let start = min(max(0, loopStartIndex), max(0, n - 1))
      return start + (tick - n) % max(1, n - start)
    }
  }

  var patrolDirection: (() -> CGFloat)?
  var advancePatrol: ((CGFloat) -> CGFloat)?
  private var travelSign: CGFloat = -1
  private var manualTravelSign: CGFloat? = nil
  private var mirrorSign: CGFloat {
    if jumpOverrideClipPath != nil {
      return jumpOverrideFacingLeft ? -1 : 1
    }
    guard let seg = activeSegment, seg.mirrorsTravel else { return 1 }
    return seg.nativeFacingLeft ? -travelSign : travelSign
  }

  public var isFacingLeft: Bool { travelSign < 0 }

  public func setPreferredFacing(left: Bool) {
    let sign: CGFloat = left ? -1 : 1
    manualTravelSign = sign
    travelSign = sign
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  public var playbackTelemetry: PlaybackTelemetry {
    PlaybackTelemetry(
      intentId: displayedIntent ?? "idle.front",
      activeLabel: activeSegment?.label ?? baseImageName,
      frameIndex: currentFrameIndex,
      frameCount: activeSegment?.count ?? (baseImage == nil ? 0 : 1),
      fps: activeSegment?.fps ?? 0,
      isLooping: activeSegment?.looping ?? true,
      queuedLabels: segmentQueue.map(\.label),
      facingLeft: travelSign < 0
    )
  }

  /// True while actively stepping a multi-frame transition or pose clip authored above 30fps (e.g. 60fps transitions & animations),
  /// allowing `DesktopFloatingStageAdapter` to run at native 60Hz instead of dropping half the frames at 30Hz!
  public var prefers60HzPlayback: Bool {
    if bufferVortexClip != nil { return true }
    guard let seg = activeSegment else { return false }
    let playingMultiFrame = (seg.count > 1 || !segmentQueue.isEmpty)
      && (seg.looping || !segmentQueue.isEmpty || currentFrameIndex < seg.count - 1)
    guard playingMultiFrame else { return false }
    return seg.fps > 30.5
  }

  /// Current stage tick cadence (12 / 30 / 60 Hz) reported by the hosting stage adapter for perf telemetry.
  public var reportedStageCadenceHz: Double = 30.0

  func hasOneShotSequence(for intent: String) -> Bool {
    guard displayedIntent == intent, let tail = segmentQueue.last ?? activeSegment else { return false }
    return tail.label == intent && !tail.looping && tail.count > 1
  }

  /// Exact remaining duration (ms) of all in-flight Enter/Exit transition clips ahead of the target pose segment
  /// (including any un-fired choreography opening cue frames up to `cueFrameIndex`).
  public var remainingTransitionMs: Int64 {
    guard let seg = activeSegment else { return 0 }
    var totalSeconds = 0.0
    if !segmentQueue.isEmpty {
      let remFramesInActive = max(1, seg.count - currentFrameIndex)
      totalSeconds += Double(remFramesInActive) / max(1.0, seg.fps)
      if segmentQueue.count > 1 {
        for queued in segmentQueue.dropLast() {
          totalSeconds += Double(queued.count) / max(1.0, queued.fps)
        }
      }
      if let pending = pendingChoreography, let targetSeg = segmentQueue.last,
         pending.intentId == targetSeg.label, pending.cueFrameIndex > pending.startFrameIndex {
        totalSeconds += Double(pending.cueFrameIndex - pending.startFrameIndex) / max(1.0, targetSeg.fps)
      }
      return Int64(ceil(totalSeconds * 1000.0))
    }
    if let choreo = activeChoreography, !choreographyCueFired,
       choreo.intentId == seg.label, choreo.cueFrameIndex > currentFrameIndex {
      totalSeconds = Double(choreo.cueFrameIndex - currentFrameIndex) / max(1.0, seg.fps)
      return Int64(ceil(totalSeconds * 1000.0))
    }
    return 0
  }

  /// Exact playback lifecycle phase (`.entering` / `.exiting` while transition clips or opening choreography cue run!).
  public var actionLifecyclePhase: PetLifecyclePhase {
    let intent = displayedIntent ?? "idle.front"
    let rem = remainingTransitionMs
    if !segmentQueue.isEmpty || rem > 0 {
      if intent == "idle.front" {
        return .exiting(fromIntent: lastNonIdleDisplayedIntent, targetIntent: "idle.front", remainingMs: rem)
      }
      return .entering(targetIntent: intent, remainingMs: rem)
    }
    if intent == "idle.front" {
      return .resting
    }
    return .performing(intent: intent)
  }

  /// True ONLY while an authored multi-frame animation is actively stepping; once a one-shot
  /// sequence settles on its final resting frame (e.g. `rest.sleep` -> `sleep_5`), gentle breathing resumes!
  private var authoredSequence: Bool {
    guard let seg = activeSegment, seg.count > 1,
          currentFormManifest?.physicsParams["authoredFrameBlend"] != nil else { return false }
    if !segmentQueue.isEmpty || seg.looping { return true }
    return currentFrameIndex < seg.count - 1
  }
  private var isSleepingRestPose: Bool {
    guard let intent = displayedIntent else { return false }
    let sleepIntent = (intent == "rest.sleep" || intent == "ambient.meetingQuiet" || intent == "parasite.modeNap")
    return sleepIntent && !authoredSequence
  }
  private var showsSleepZzz: Bool {
    guard let intent = displayedIntent else { return false }
    return intent == "sleep.prone" || intent == "sleep.supine" || isSleepingRestPose
  }
  private var isLiftedVisualPose: Bool {
    isLiftedState || displayedIntent == "gesture.lifted" || displayedIntent == "physical.lifted" || displayedIntent == "pickup.flail"
  }
  private var isWindowLedgeSittingPose: Bool {
    isPerchedOnWindowEdge && windowLedgeSitBlend(forTargetIntent: displayedIntent ?? "idle.front") > 0.5
  }
  private var isSidePeekingPose: Bool {
    if displayedIntent == "peek.edge" { return true }
    if let seg = activeSegment, case .animatedClip(let path, _, _) = seg.source {
      return path.contains("t_hidden_to_peek") || path.contains("t_peek_to_hidden") || path.contains("peek_edge")
    }
    return false
  }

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
    if let seg = activeSegment, case .animatedClip(let assetPath, _, _) = seg.source {
      let denom = CGFloat(max(1, seg.count - 1))
      let u = CGFloat(min(max(0, currentFrameIndex), max(0, seg.count - 1))) / denom
      if let authored = Self.windowLedgeSitBlend(forClipAssetPath: assetPath, progress: u) {
        return authored
      }
    }
    return targetIntent == "sit.ledge" ? 1.0 : 0.0
  }

  private func notifyWindowLedgeSitBlendIfNeeded() {
    let blend = windowLedgeSitBlend(forTargetIntent: displayedIntent ?? "idle.front")
    guard abs(blend - lastNotifiedSitBlend) > 0.002 else { return }
    lastNotifiedSitBlend = blend
    onWindowLedgeSitBlendChanged?(blend)
  }
  private var isJoyHopIntent: Bool {
    displayedIntent == "progression.evolved"
  }

  private struct SparkParticle {
    var x: CGFloat
    var y: CGFloat
    var vx: CGFloat
    var vy: CGFloat
    var radius: CGFloat
    var life: TimeInterval
    var maxLife: TimeInterval
    var color: NSColor
  }

  private struct SleepZzzParticle {
    var x: CGFloat
    var y: CGFloat
    var life: TimeInterval
    var maxLife: TimeInterval
    var fontSize: CGFloat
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
      lastShadowGeometryKey = ""
      if !syncGPULayersIfEligible() {
        needsDisplay = true
      }
    }
  }
  public var flightOverride: FlightFrameOverride? = nil {
    didSet {
      if flightOverride == nil { flightCenterOffset = 0 }
      if !syncGPULayersIfEligible() {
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
  private(set) var posePlaybackRevision: UInt64 = 0
  public var onWindowLedgeSitBlendChanged: ((_ sitBlend: CGFloat) -> Void)?
  private var lastNotifiedSitBlend: CGFloat = -1.0
  public var isPerchedOnWindowEdge: Bool = false {
    didSet {
      guard isPerchedOnWindowEdge != oldValue else { return }
      lastShadowGeometryKey = ""
      if !syncGPULayersIfEligible() {
        needsDisplay = true
      }
    }
  }
  public var allowsDragPickup: Bool = true
  public var isDraggingNow: Bool { didDrag }
  public var currentPendulumDegrees: Double { Double(pendulumAngle) * 180.0 / .pi }
  public var acceptsExternalDropFeed: Bool = false {
    didSet {
      if acceptsExternalDropFeed {
        registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff, NativeBufferDragHandleNSView.internalRowType])
      } else {
        unregisterDraggedTypes()
        clearBufferDropEffects()
      }
    }
  }
  var acceptsInternalBufferCards = false
  public var onExternalDropHoverChanged: ((Bool) -> Void)?
  public var onExternalDropReceived: ((_ text: String?, _ fileURLs: [URL], _ imageData: Data?, _ screenPoint: NSPoint) -> Bool)?

  private struct ActiveSpriteMorph {
    let fromImage: NSImage
    let fromAssetName: String
    let fromRig: PoseRigSpec?
    let fromEyes: LiveEyeRigSpec?
    let fromLivingSockets: [EyeSocketSpec]
    let fromLookX: CGFloat
    let fromLookY: CGFloat
    let fromEffectiveLid: CGFloat
    let fromPhysics: [String: Double]
    var elapsed: TimeInterval
    let duration: TimeInterval
    let curve: String
  }

  private struct GPUCrossfadeTransition {
    let outgoingCGImage: CGImage
    let outgoingBounds: CGRect
    let outgoingAnchorPoint: CGPoint
    let outgoingPosition: CGPoint
    let outgoingTransform: CATransform3D
    let outgoingHadLiveEyes: Bool
    let outgoingSockets: [EyeSocketSpec]
    let outgoingLookX: CGFloat
    let outgoingLookY: CGFloat
    let outgoingEffectiveLid: CGFloat
    var elapsed: TimeInterval
    let duration: TimeInterval
    let startedAtMediaTime: TimeInterval
  }

  private var baseImage: NSImage?
  private var baseCGImage: CGImage?
  private var displayedForm: FormManifest?
  private var displayedIntent: String?
  private var baseImageName: String = "nil"
  private var activeMorph: ActiveSpriteMorph? = nil

  /// Blender Cycles 3D volumetric obsidian black-hole vortex overlay mode for Buffer Charge swallow/spit.
  public enum BufferBlackHoleVortexMode: String, Sendable, Equatable {
    case swallow
    case spit

    public var pluginAssetURI: String {
      switch self {
      case .swallow: return "plugin://buffer_charge/clips/buffer_vortex_swallow.webp"
      case .spit: return "plugin://buffer_charge/clips/buffer_vortex_spit.webp"
      }
    }
  }

  // Pure-GPU CoreAnimation fast-path layers (zero per-frame CPU rasterization AND zero-flicker GPU dual-layer dissolve!)
  private var bufferHoverRing: CAShapeLayer?
  private var bufferHoverInnerRing: CAShapeLayer?
  private var bufferHoverMotes: [CAShapeLayer] = []
  private let bufferEffectLayer = CALayer()
  private let bufferVortexLayer = CALayer()
  private var bufferVortexClip: AnimatedWebPClip? = nil
  private var bufferVortexMode: BufferBlackHoleVortexMode? = nil
  private var bufferVortexElapsed: TimeInterval = 0.0
  private var bufferVortexFrameIndex: Int = -1
  public private(set) var lastBufferBlackHoleVortexModeForTesting: BufferBlackHoleVortexMode? = nil
  public var isBufferBlackHoleVortexActiveForTesting: Bool { bufferVortexClip != nil }
  private let gpuShadowLayer = CAShapeLayer()
  private let gpuDizzyStarBackLayer = CALayer()
  private let gpuOutgoingSpriteLayer = CALayer()
  private let windowOcclusionMaskLayer = CAShapeLayer()
  /// Screen-space rectangle of a macOS window currently occluding Naiwa from behind (used during
  /// `peek.edge` Act 1 leap-in behind window and Act 3 walk-out from behind window!).
  public var windowOcclusionScreenRect: NSRect? = nil {
    didSet {
      syncWindowOcclusionMask()
    }
  }
  private var gpuOutgoingEyeSocketLayers: [(clip: CALayer, mask: CAShapeLayer, pupil: CALayer, eyelid: CALayer)] = []
  private var lastGPUOutgoingEyeLayoutKey: String = ""
  private let gpuSpriteLayer = CALayer()
  private let gpuDizzyStarFrontLayer = CALayer()
  private var gpuDizzyStarNodes: [CALayer] = []
  private var dizzyStarPhase: Double = 0.0
  private var dizzyStarSmoothedCrownX: CGFloat = 0.50
  private var dizzyStarSmoothedCrownY: CGFloat = 0.34
  private var hasDizzyStarCrownSeed: Bool = false

  // Pure-GPU 60Hz Expressive Chat-Thinking Choreography (pondering eye-darts + curiosity head-tilt + rising matte-clay thought beads)
  public var isThinkingActive: Bool = false {
    didSet {
      guard isThinkingActive != oldValue else { return }
      if isThinkingActive {
        thinkingElapsed = 0.0
        thinkingNextBlinkAt = 2.65
      }
    }
  }
  private var thinkingElapsed: TimeInterval = 0.0
  private var thinkingIntensity: CGFloat = 0.0
  private var thinkingLeanRad: CGFloat = 0.0
  private var thinkingLidDroop: CGFloat = 0.0
  private var thinkingNextBlinkAt: TimeInterval = 2.65
  private let gpuThinkingBeadLayer = CALayer()
  private var gpuThinkingBeadNodes: [CALayer] = []
  private let gpuSleepZzzLayer = CALayer()
  private var gpuSleepZzzNodes: [CATextLayer] = []
  private let gpuSparkLayer = CALayer()
  private var gpuSparkNodes: [CALayer] = []
  private let gpuLeftQuickAddLayer = CAShapeLayer()
  private let gpuLeftQuickAddPlusLayer = CAShapeLayer()
  private var deferredSyncDepth: Int = 0
  private var needsDeferredSync: Bool = false
  private static let thinkingClayBeadCGImage: CGImage? = LayeredPetView.makeThinkingClayBeadTexture()
  private var gpuEyeSocketLayers: [(clip: CALayer, mask: CAShapeLayer, pupil: CALayer, eyelid: CALayer)] = []
  private var lastGPUEyeLayoutKey: String = ""
  private var isUsingGPULayerPath: Bool = false
  private var lastShadowGeometryKey: String = ""
  private var lastAppliedGPUSpriteID: ObjectIdentifier?
  private var lastRenderedGPUCGImage: CGImage? = nil
  private var lastRenderedGPUBounds: CGRect = .zero
  private var lastRenderedGPUAnchorPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
  private var lastRenderedGPUPosition: CGPoint = .zero
  private var lastRenderedGPUTransform: CATransform3D = CATransform3DIdentity
  private var lastRenderedGPUViewBounds: CGRect = .zero
  private var lastRenderedGPUScaleX: CGFloat = 1.0
  private var lastRenderedGPUScaleY: CGFloat = 1.0
  private var lastRenderedGPURotation: CGFloat = 0.0
  private var lastRenderedGPUFrameKey: String = ""
  private var lastRenderedGPUHadLiveEyes: Bool = false
  private var lastRenderedGPUSockets: [EyeSocketSpec] = []
  private var lastRenderedGPULookX: CGFloat = 0
  private var lastRenderedGPULookY: CGFloat = 0
  private var lastRenderedGPUEffectiveLid: CGFloat = 0
  private var gpuCrossfade: GPUCrossfadeTransition? = nil
  private var lastSyncedLivingPlateAsset: String = ""
  private var lastSyncedWasLivingIdle: Bool = false
  private var lastSyncedLivingUsesLivePupils: Bool = false
  // Post-action idle handoff stabilization: keeps calm neutral face & smooth gaze awakening after clip exit!
  private var idleReturnSoftLockRemaining: TimeInterval = 0.0
  private var idleGazeRampProgress: CGFloat = 1.0
  private let liftedBlackboardKey: String
  private let dragVxBlackboardKey: String
  private let gazeXBlackboardKey: String
  private let gazeYBlackboardKey: String
  private let hoveredBlackboardKey: String
  private var liveEyes: LiveEyeRigSpec?
  private var livingIdle: LivingIdleRigSpec?
  private var livingAssetBaseDirectories: [URL] = []
  public private(set) var livingEmotionKey: String = "calm"

  private enum LivingBlinkState {
    case open(remaining: TimeInterval)
    case blinking(elapsed: TimeInterval, duration: TimeInterval, willDoubleBlink: Bool)
    case doubleGap(remaining: TimeInterval)
  }
  private var livingBlinkState: LivingBlinkState = .open(remaining: 3.4)
  private var livingBlinkLidProgress: CGFloat = 0.0
  private var livingRedrawAccum: TimeInterval = 0.0

  // Phase 1.1 Authentic INFP Naiwa shy gaze aversion -> cautious peek-back -> trusting hold
  private enum INFPShyGazePhase {
    case normal
    case noticeHover(elapsed: TimeInterval)
    case shyAvert(elapsed: TimeInterval, duration: TimeInterval, side: CGFloat)
    case peekBack(elapsed: TimeInterval, duration: TimeInterval, side: CGFloat)
    case trustingHold
  }
  private var shyGazePhase: INFPShyGazePhase = .normal
  private var shyGazeCooldown: TimeInterval = 0.0
  private var shyLidDroop: CGFloat = 0.0
  private var emotionRestingLidDroop: CGFloat = 0.0
  private var shyLeanRad: CGFloat = 0.0

  private static let clayPupilCGImage: CGImage? = LayeredPetView.makeClayPupilTexture()
  private static let greenEyelidCGImage: CGImage? = LayeredPetView.makeGreenEyelidTexture()
  private var customTouchCursor: NSCursor?
  private var customGrabCursor: NSCursor?
  private var lastCursorOverrideSig: String = ""
  private var segmentQueue: [FrameSegment] = []
  private var activeSegment: FrameSegment?
  private var nextVariantByIntent: [String: Int] = [:]

  var activeVariantPatchName: String? { activeSegment?.variantPatch?.url.lastPathComponent }
  private var segmentElapsed: TimeInterval = 0
  private var pendingDanceAudio: URL?
  private var pendingPoseAudioLoops: Bool = false
  private var pendingPoseAudioWaitsForBody: Bool = false
  private var dancePlayer: AVAudioPlayer?

  private func stopDanceAudio() {
    pendingDanceAudio = nil
    pendingPoseAudioLoops = false
    pendingPoseAudioWaitsForBody = false
    dancePlayer?.stop()
    dancePlayer = nil
  }

  private func startDanceAudioIfReady() {
    guard let url = pendingDanceAudio, let intent = displayedIntent else { return }
    if pendingPoseAudioWaitsForBody {
      guard segmentQueue.isEmpty,
            let segment = activeSegment,
            segment.label == intent,
            !segment.looping else { return }
    } else {
      guard activeSegment != nil else { return }
    }
    pendingDanceAudio = nil
    let bypassContextSilence = (NativeAudioPlayer.shared.explicitUserAudioIntent == intent)
    let shouldLoop = pendingPoseAudioLoops
    dancePlayer = NativeAudioPlayer.shared.startDance(
      url: url,
      ignoreContextSilence: bypassContextSilence,
      looping: shouldLoop
    )
  }

  var danceAudioTime: TimeInterval? {
    guard let intent = displayedIntent,
          BasicDanceCatalog.titles[intent] != nil,
          let player = dancePlayer,
          player.isPlaying else { return nil }
    return player.currentTime
  }
  private var currentFrameIndex: Int = 0
  private var lastPoseSignature: String = ""
  private var notifiedOneShotSignature: String = ""
  private var lastAppliedRevision: UInt64 = 0
  private var lastMotionIntent: String?

  private var equippedAttachmentImages: [String: NSImage] = [:]
  private var equippedAttachmentIds: [String: String] = [:]
  private var bubbleText: String?
  private var bubbleAlpha: CGFloat = 0.0
  private var transientBubbleHideTask: DispatchWorkItem?
  private var currentFormManifest: FormManifest?
  private var currentAttachmentCatalog: [String: AttachmentItemSpec] = [:]
  private var currentFormSlots: [String: AttachmentSlotSpec] = [:]
  private var currentAssetSlotOverrides: [String: [String: AttachmentSlotSpec]] = [:]
  private var activeChoice: (spec: ChoicePromptSpec, onSelect: @MainActor (String) -> Void)?
  private var choiceButtons: [NSButton] = []

  private enum CursorVisualState: Equatable {
    case arrow
    case quickAdd
    case grab
    case customTouch
    case zone(PetBodyZone, Bool)
  }

  private var quickAddAlpha: CGFloat = 0.0
  private var quickAddHovered: Bool = false
  private var mouseDownScreen: NSPoint = .zero
  private var grabOffsetInPanel: NSPoint = .zero
  private var isPointerInsidePet: Bool = false
  private var customTrackingAreas: [NSTrackingArea] = []
  private var lastSilhouetteTrackingRect: CGRect = .zero
  private var lastSilhouetteCursorBandSignature: String = ""
  private var lastSilhouetteRefreshWallTime: CFTimeInterval = 0
  private var lastSilhouetteRefreshIntent: String = ""
  private var didDrag = false
  private var pressedQuickAdd = false
  private var pressedValidBodyHit = false
  private var pressedBodyZone: PetBodyZone = .belly
  private var lastCursorVisualState: CursorVisualState? = nil
  private var cachedActiveSilhouetteCG: CGImage? = nil
  private var cachedActiveSilhouette: SpriteAlphaSilhouette? = nil
  private var cachedActiveSilhouetteClipPrefix: String = ""
  private var cachedActiveSilhouetteBuiltAt: CFTimeInterval = 0
  private var cachedPoseRigKey: String = ""
  private var cachedPoseRigValue: PoseRigSpec? = nil
  private var currentTickDecodeMs: Double = 0
  private var currentTickSilhouetteMs: Double = 0
  private var currentTickCursorMs: Double = 0
  private var lastDecodeWasCacheHit: Bool = true
  private let silhouetteCache: NSCache<NSString, SpriteAlphaSilhouette> = {
    let cache = NSCache<NSString, SpriteAlphaSilhouette>()
    cache.countLimit = 160
    return cache
  }()

  // Frame-locked interactive one-shot beat choreography (head-pet 甩头 cue + dramatic freeze hold)
  private var pendingChoreography: OneShotBeatChoreography? = nil
  private var activeChoreography: OneShotBeatChoreography? = nil
  private var choreographyCueFired: Bool = false
  private var choreographyHoldConsumed: Bool = false
  private var choreographyHoldRemaining: TimeInterval = 0.0

  // Multi-stage variable-speed pose choreography (12 expansion poses: snappy entry -> living peak hold -> witty exit)
  private var pendingMultiStageChoreography: MultiStageClipChoreography? = nil
  private var activeMultiStageChoreography: MultiStageClipChoreography? = nil
  private var multiStageFiredIndices: Set<Int> = []
  private var multiStageConsumedHoldIndices: Set<Int> = []
  private var multiStageHoldRemaining: TimeInterval = 0.0
  private var multiStageHoldElapsed: TimeInterval = 0.0
  private var currentMultiStageSpeedMultiplier: Double = 1.0

  public var isMultiStageHoldActiveForTesting: Bool { multiStageHoldRemaining > 0 }
  public var activeMultiStageSpeedForTesting: Double { currentMultiStageSpeedMultiplier }
  public var firedMultiStageIndicesForTesting: Set<Int> { multiStageFiredIndices }

  // Layer 1 PetCore back-and-forth body rub recognizer (replaces ad-hoc head-only tracking!)
  private var petRubRecognizer = PetRubGestureRecognizer()
  private var lastNonIdleDisplayedIntent: String = "idle.front"
  private var lastReportedRemainingTransitionMs: Int64 = -1

  public var hasActiveChoreography: Bool {
    activeChoreography != nil || pendingChoreography != nil
      || activeMultiStageChoreography != nil || pendingMultiStageChoreography != nil
  }

  public var isInActiveChoreographyAfterCue: Bool {
    activeChoreography != nil && choreographyCueFired
  }

  public var activeChoreographyHoldRemaining: TimeInterval {
    max(choreographyHoldRemaining, multiStageHoldRemaining)
  }

  public var isActivelyHeadRubbing: Bool {
    petRubRecognizer.isActivelyRubbing(at: CACurrentMediaTime())
  }

  public func armOneShotChoreography(_ choreography: OneShotBeatChoreography) {
    pendingChoreography = choreography
    activeChoreography = nil
    choreographyCueFired = false
    choreographyHoldConsumed = false
    choreographyHoldRemaining = 0.0
  }

  public func clearOneShotChoreography() {
    pendingChoreography = nil
    activeChoreography = nil
    choreographyCueFired = false
    choreographyHoldConsumed = false
    choreographyHoldRemaining = 0.0
    clearMultiStageChoreography()
  }

  public func armMultiStageChoreography(_ choreography: MultiStageClipChoreography) {
    pendingMultiStageChoreography = choreography
    activeMultiStageChoreography = nil
    multiStageFiredIndices.removeAll()
    multiStageConsumedHoldIndices.removeAll()
    multiStageHoldRemaining = 0.0
    multiStageHoldElapsed = 0.0
    currentMultiStageSpeedMultiplier = 1.0
    if let seg = activeSegment, seg.label == choreography.intentId, !seg.looping, seg.count > 0 {
      activatePendingMultiStageIfMatching(segment: seg)
    }
  }

  public func clearMultiStageChoreography() {
    pendingMultiStageChoreography = nil
    activeMultiStageChoreography = nil
    multiStageFiredIndices.removeAll()
    multiStageConsumedHoldIndices.removeAll()
    multiStageHoldRemaining = 0.0
    multiStageHoldElapsed = 0.0
    currentMultiStageSpeedMultiplier = 1.0
  }

  private func activatePendingMultiStageIfMatching(segment: FrameSegment) {
    if let pending = pendingMultiStageChoreography,
       pending.intentId == segment.label,
       !segment.looping,
       segment.count > 0 {
      pendingMultiStageChoreography = nil
      activeMultiStageChoreography = pending
      multiStageFiredIndices.removeAll()
      multiStageConsumedHoldIndices.removeAll()
      multiStageHoldRemaining = 0.0
      multiStageHoldElapsed = 0.0
      currentMultiStageSpeedMultiplier = pending.stages.first?.speedMultiplier ?? 1.0
      fireMultiStageEntryIfNeeded(frameIndex: 0)
    } else if activeMultiStageChoreography?.intentId != segment.label {
      activeMultiStageChoreography = nil
      multiStageFiredIndices.removeAll()
      multiStageConsumedHoldIndices.removeAll()
      multiStageHoldRemaining = 0.0
      multiStageHoldElapsed = 0.0
      currentMultiStageSpeedMultiplier = 1.0
    }
  }

  private func fireMultiStageEntryIfNeeded(frameIndex: Int) {
    guard let choreo = activeMultiStageChoreography,
          let stageIdx = choreo.stageIndex(forFrame: frameIndex),
          choreo.stages.indices.contains(stageIdx) else {
      currentMultiStageSpeedMultiplier = 1.0
      return
    }
    let stage = choreo.stages[stageIdx]
    currentMultiStageSpeedMultiplier = max(0.35, min(3.0, stage.speedMultiplier))
    guard multiStageFiredIndices.insert(stageIdx).inserted else { return }
    if let cue = stage.foleyCue {
      NativeAudioPlayer.shared.playFoley(cue)
    }
    if stage.jellyImpulse > 0.01 {
      triggerJellyImpulse(strength: stage.jellyImpulse)
    }
    choreo.onStageEntered?(stage)
  }

  public func extendActiveChoreographyHold(by extraSeconds: TimeInterval) {
    guard extraSeconds > 0, activeChoreography != nil else { return }
    if choreographyHoldRemaining > 0 {
      choreographyHoldRemaining = min(2.4, choreographyHoldRemaining + extraSeconds)
    } else if !choreographyHoldConsumed {
      let cur = activeChoreography?.holdDuration ?? 0
      activeChoreography?.holdDuration = min(2.4, cur + extraSeconds)
    }
  }

  private func activatePendingChoreographyIfMatching(segment: FrameSegment) -> Int {
    activatePendingMultiStageIfMatching(segment: segment)
    guard let choreo = pendingChoreography,
          choreo.intentId == segment.label,
          !segment.looping,
          segment.count > 0 else {
      return 0
    }
    pendingChoreography = nil
    activeChoreography = choreo
    choreographyCueFired = false
    choreographyHoldConsumed = false
    choreographyHoldRemaining = 0.0
    return min(max(0, choreo.startFrameIndex), segment.count - 1)
  }

  private func samplePetRubMotion(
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
      triggerJellyImpulse(strength: reversals <= 1 ? 0.15 : 0.18)
      let towardCursorSign: CGFloat = (localPoint.x >= bounds.midX) ? -1.0 : 1.0
      rubWarmupLeanRad = towardCursorSign * 0.056
      rubWarmupLidDroop = max(rubWarmupLidDroop, 0.28)
      spawnGPURubWarmupMotes(near: localPoint)
      NativeAudioPlayer.shared.playFoley(.rubWarm, volumeMultiplier: 0.72)
      if !syncGPULayersIfEligible() {
        needsDisplay = true
      }
    case .triggered(let reversals, let totalTravelPt):
      onPetRubGesture?(reversals, totalTravelPt)
    }
  }

  // Second-order damped harmonic jelly spring (squashPos > 0 means wider & shorter)
  private var squashPos: CGFloat = 0.0
  private var squashVel: CGFloat = 0.0

  // Pure-GPU hover-rub warmup signifier (1st reversal micro-lean + cozy eyelid squint + warm clay motes, zero trig!)
  private struct GPURubMote {
    let layer: CALayer
    var x: CGFloat
    var y: CGFloat
    var vx: CGFloat
    var vy: CGFloat
    var age: TimeInterval
    let lifetime: TimeInterval
    let size: CGFloat
  }
  private var rubWarmupLeanRad: CGFloat = 0.0
  private var rubWarmupLidDroop: CGFloat = 0.0
  private var gpuRubMotes: [GPURubMote] = []

  public var activeRubWarmupIntensityForTesting: CGFloat {
    max(abs(rubWarmupLeanRad), rubWarmupLidDroop)
  }

  public var activeRubWarmupMoteCountForTesting: Int {
    gpuRubMotes.count
  }

  private func spawnGPURubWarmupMotes(near localPoint: NSPoint) {
    guard let root = layer else { return }
    let scaleFactor = NSScreen.main?.backingScaleFactor ?? 2.0
    let clampedX = min(max(bounds.minX + 26, localPoint.x), bounds.maxX - 26)
    let clampedY = min(max(bounds.minY + 36, localPoint.y + 8), bounds.maxY - 20)
    let specs: [(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, size: CGFloat, life: TimeInterval)] = [
      (-8.0, 4.0, -10.0, 26.0, 5.0, 0.48),
      (9.0, 8.0, 11.0, 31.0, 3.8, 0.42),
    ]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for spec in specs {
      if gpuRubMotes.count >= 6 {
        let oldest = gpuRubMotes.removeFirst()
        oldest.layer.removeFromSuperlayer()
      }
      let dot = CALayer()
      dot.contentsScale = scaleFactor
      dot.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
      dot.cornerRadius = spec.size * 0.5
      dot.backgroundColor = NSColor(calibratedRed: 0.99, green: 0.84, blue: 0.42, alpha: 0.92).cgColor
      dot.shadowColor = NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.22, alpha: 0.85).cgColor
      dot.shadowOpacity = 0.75
      dot.shadowRadius = 3.0
      dot.shadowOffset = .zero
      let startX = clampedX + spec.dx
      let startY = clampedY + spec.dy
      dot.position = CGPoint(x: startX, y: startY)
      root.addSublayer(dot)
      gpuRubMotes.append(
        GPURubMote(
          layer: dot,
          x: startX,
          y: startY,
          vx: spec.vx,
          vy: spec.vy,
          age: 0,
          lifetime: spec.life,
          size: spec.size
        )
      )
    }
    CATransaction.commit()
  }

  private func clearGPURubWarmupSignifiers() {
    rubWarmupLeanRad = 0.0
    rubWarmupLidDroop = 0.0
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for mote in gpuRubMotes {
      mote.layer.removeFromSuperlayer()
    }
    CATransaction.commit()
    gpuRubMotes.removeAll()
  }

  // Slice 1 pure-GPU parabolic jump & sprint physical modifiers (zero draw(_:) fallback!)
  private var jumpScaleX: CGFloat = 1.0
  private var jumpScaleY: CGFloat = 1.0
  private var jumpTiltRad: CGFloat = 0.0
  private var jumpShadowOpacity: CGFloat = 1.0
  // N2b Phase-Locked 60fps 3/4 jump clip override (synced directly to ParabolicJumpPlan progress!)
  private var jumpOverrideClipPath: String? = nil
  private var jumpOverrideFrameIndex: Int = -1
  private var jumpOverrideFacingLeft: Bool = false
  private var jumpOverrideImage: NSImage? = nil
  private var jumpOverrideCGImage: CGImage? = nil
  public var isUsingJumpClipOverride: Bool { jumpOverrideClipPath != nil }
  public var activeJumpClipTelemetry: (clipAsset: String, frameIndex: Int, facingLeft: Bool)? {
    guard let clip = jumpOverrideClipPath, jumpOverrideFrameIndex >= 0 else { return nil }
    return (clip, jumpOverrideFrameIndex, jumpOverrideFacingLeft)
  }
  public var locomotionSpeedMultiplier: CGFloat = 1.0
  public var sprintLeanRadians: CGFloat = 0.0

  // 2.5D Live cursor-tracking eyes & natural blink state (driven by ContextBlackboard gazeX/Y + organic idle wander)
  private var lookX: CGFloat = 0.0
  private var lookY: CGFloat = 0.0
  private var lastRawGazeX: CGFloat = 0.0
  private var lastRawGazeY: CGFloat = 0.0
  private var gazeIdleSeconds: TimeInterval = 0.0
  private var blinkProgress: CGFloat = 0.0
  private var blinkElapsed: TimeInterval = 0.0
  private var isBlinking: Bool = false
  private var nextBlinkIn: TimeInterval = 3.8

  // 60fps Lifted pendulum swing spring (driven by ContextBlackboard isLifted + dragVelocityX)
  private var isLiftedState: Bool = false
  private var pendulumAngle: CGFloat = 0.0
  private var pendulumVelocity: CGFloat = 0.0

  // Parabolic joy hop lift & sandbox-grade particles (celebration confetti sparks + floating sleep Zzz)
  private var hopLiftOffset: CGFloat = 0.0
  private var sparkParticles: [SparkParticle] = []
  private var sleepZzzParticles: [SleepZzzParticle] = []
  private var sleepZzzSpawnAccum: TimeInterval = 0.0

  // Continuous Living Idle breathing layer (3.2s natural calm breath rhythm)
  private var idlePhase: TimeInterval = 0.0
  private var idleRedrawAccum: TimeInterval = 0.0
  private var calmIdleSeconds: TimeInterval = 0.0
  private var hasPrunedTransientCachesThisIdle: Bool = false
  /// 48MB / 72-frame sliding LRU video cache (shared safely with the 2-worker concurrent deduplicated
  /// 12-frame + cross-segment WebP prefetcher) preventing MALLOC_SMALL heap bloat while eliminating
  /// main-thread decode & segment-boundary hitches at 60fps.
  private let imageCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = 48 * 1024 * 1024
    cache.countLimit = 72
    return cache
  }()
  private let cgImageCache: NSCache<NSString, CGImage> = {
    let cache = NSCache<NSString, CGImage>()
    cache.totalCostLimit = 48 * 1024 * 1024
    cache.countLimit = 72
    return cache
  }()
  private let webpPrefetchQueue: OperationQueue = {
    let q = OperationQueue()
    q.name = "top.jaxcn.jaxbuffer.webp.prefetch"
    q.qualityOfService = .userInteractive
    q.maxConcurrentOperationCount = 2
    return q
  }()
  private let webpPrefetchGenerationLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)
  private let webpPrefetchInFlightLock = OSAllocatedUnfairLock<Set<String>>(initialState: [])
  private var lastPrefetchedBaseKey: String = ""

  private func resetWebPPrefetchQueue() {
    webpPrefetchGenerationLock.withLock { $0 &+= 1 }
    webpPrefetchQueue.cancelAllOperations()
    webpPrefetchInFlightLock.withLock { $0.removeAll(keepingCapacity: true) }
    lastPrefetchedBaseKey = ""
  }
  /// Dedicated tiny cache for the canonical `living_idle` resting plates so pruning transient video frames never evicts idle!
  private var livingPlateCache: [String: (image: NSImage, cgImage: CGImage)] = [:]
  private var animatedClipCache: [String: AnimatedWebPClip] = [:]
  private var pendingDrawCommitCallbacks: [@MainActor () -> Void] = []

  /// True when resting peacefully in living idle with stationary cursor and zero active motion/particles —
  /// lets `DesktopFloatingStageAdapter` drop timer cadence from 30Hz to 12Hz low-power coalesced mode!
  public var isCalmStationaryIdleForLowPower: Bool {
    isLivingIdleActive
      && !isSpringActiveForDraw
      && !isLivingBlinking
      && gpuCrossfade == nil
      && gpuRubMotes.isEmpty
      && abs(rubWarmupLeanRad) < 0.001
      && abs(bufferApproachLeanRad) < 0.001
      && !isBufferDropApproachActive
      && rubWarmupLidDroop < 0.004
      && shyLidDroop < 0.005
      && abs(targetEmotionRestingLidDroop - emotionRestingLidDroop) < 0.005
      && idleReturnSoftLockRemaining <= 0.001
      && idleGazeRampProgress >= 0.999
      && gazeIdleSeconds >= 2.2
      && !isPointerInsidePet
      && sparkParticles.isEmpty
      && sleepZzzParticles.isEmpty
      && !isDizzyStarVisualActive
      && !isThinkingActive
      && thinkingIntensity < 0.005
      && bufferVortexClip == nil
  }

  /// Releases transient 60fps video frame caches after settling in calm idle, keeping `living_idle` & its silhouettes warm.
  public func pruneTransientVideoFrameCaches() {
    var preservedSilhouettes: [(NSString, SpriteAlphaSilhouette)] = []
    for (key, entry) in livingPlateCache {
      let silKey = "living|\(key)|\(entry.cgImage.width)x\(entry.cgImage.height)" as NSString
      if let sil = silhouetteCache.object(forKey: silKey) {
        preservedSilhouettes.append((silKey, sil))
      }
    }
    imageCache.removeAllObjects()
    cgImageCache.removeAllObjects()
    silhouetteCache.removeAllObjects()
    for (silKey, sil) in preservedSilhouettes {
      silhouetteCache.setObject(sil, forKey: silKey)
    }
    // Re-seed current resting plate references immediately so GPU lookup stays O(1)
    for (key, entry) in livingPlateCache {
      let nsKey = key as NSString
      let cost = max(1, entry.cgImage.bytesPerRow * entry.cgImage.height)
      imageCache.setObject(entry.image, forKey: nsKey, cost: cost)
      cgImageCache.setObject(entry.cgImage, forKey: nsKey, cost: cost)
    }
  }

  public var pinnedLivingPlateCountForTesting: Int { livingPlateCache.count }
  public func hasPinnedLivingPlateForTesting(named asset: String) -> Bool { livingPlateCache[asset] != nil }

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

  public init(frame: NSRect, actorId: String = ActorRef.primaryPet.id) {
    self.actorId = actorId
    self.liftedBlackboardKey = BlackboardKey.isLifted(actorId: actorId)
    self.dragVxBlackboardKey = BlackboardKey.dragVelocityX(actorId: actorId)
    self.gazeXBlackboardKey = BlackboardKey.gazeX(actorId: actorId)
    self.gazeYBlackboardKey = BlackboardKey.gazeY(actorId: actorId)
    self.hoveredBlackboardKey = BlackboardKey.isHovered(actorId: actorId)
    super.init(frame: frame)
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    gpuShadowLayer.isHidden = true
    gpuDizzyStarBackLayer.isHidden = true
    gpuDizzyStarFrontLayer.isHidden = true
    gpuOutgoingSpriteLayer.isHidden = true
    gpuOutgoingSpriteLayer.contentsGravity = .resize
    gpuOutgoingSpriteLayer.magnificationFilter = .trilinear
    gpuOutgoingSpriteLayer.minificationFilter = .trilinear
    gpuOutgoingSpriteLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    gpuSpriteLayer.isHidden = true
    gpuSpriteLayer.contentsGravity = .resize
    gpuSpriteLayer.magnificationFilter = .trilinear
    gpuSpriteLayer.minificationFilter = .trilinear
    gpuSpriteLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    layer?.addSublayer(gpuShadowLayer)
    gpuDizzyStarBackLayer.isHidden = true
    gpuDizzyStarFrontLayer.isHidden = true
    layer?.addSublayer(gpuDizzyStarBackLayer)
    layer?.addSublayer(gpuOutgoingSpriteLayer)
    layer?.addSublayer(gpuSpriteLayer)
    layer?.addSublayer(gpuDizzyStarFrontLayer)
    let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
    for _ in 0..<3 {
      let star = CALayer()
      star.contents = Self.dizzyClayStarCGImage
      star.contentsGravity = .resizeAspect
      star.magnificationFilter = .trilinear
      star.minificationFilter = .trilinear
      star.contentsScale = backingScale
      star.isHidden = true
      gpuDizzyStarFrontLayer.addSublayer(star)
      gpuDizzyStarNodes.append(star)
    }
    gpuThinkingBeadLayer.isHidden = true
    layer?.addSublayer(gpuThinkingBeadLayer)
    gpuSleepZzzLayer.isHidden = true
    layer?.addSublayer(gpuSleepZzzLayer)
    gpuSparkLayer.isHidden = true
    layer?.addSublayer(gpuSparkLayer)
    gpuLeftQuickAddLayer.isHidden = true
    gpuLeftQuickAddLayer.contentsScale = backingScale
    gpuLeftQuickAddPlusLayer.contentsScale = backingScale
    gpuLeftQuickAddPlusLayer.fillColor = nil
    gpuLeftQuickAddPlusLayer.lineWidth = 1.9
    gpuLeftQuickAddPlusLayer.lineCap = .round
    gpuLeftQuickAddLayer.addSublayer(gpuLeftQuickAddPlusLayer)
    layer?.addSublayer(gpuLeftQuickAddLayer)
    layer?.addSublayer(bufferEffectLayer)
    bufferVortexLayer.isHidden = true
    bufferVortexLayer.contentsGravity = .resizeAspect
    bufferVortexLayer.magnificationFilter = .trilinear
    bufferVortexLayer.minificationFilter = .trilinear
    bufferVortexLayer.contentsScale = backingScale
    layer?.addSublayer(bufferVortexLayer)
    for _ in 0..<3 {
      let bead = CALayer()
      bead.contents = Self.thinkingClayBeadCGImage
      bead.contentsGravity = .resizeAspect
      bead.magnificationFilter = .trilinear
      bead.minificationFilter = .trilinear
      bead.contentsScale = backingScale
      bead.isHidden = true
      gpuThinkingBeadLayer.addSublayer(bead)
      gpuThinkingBeadNodes.append(bead)
    }
  }

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bufferEffectLayer.frame = bounds
    CATransaction.commit()
    layoutBufferVortexLayer()
    if let bufferHoverRing { layoutBufferRing(bufferHoverRing, diameterRatio: 0.68) }
    if let bufferHoverInnerRing { layoutBufferRing(bufferHoverInnerRing, diameterRatio: 0.50) }
    lastShadowGeometryKey = ""
    syncWindowOcclusionMask()
    if !syncGPULayersIfEligible() {
      refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: true)
    }
  }

  /// Hardware-accelerated even-odd `CAShapeLayer` mask cutting out `windowOcclusionScreenRect` (with macOS 10pt window corners)
  /// so Naiwa genuinely disappears BEHIND the macOS window on leap-in and genuinely emerges OUT FROM BEHIND it on walk-out!
  public func syncWindowOcclusionMask() {
    guard let rootLayer = layer else { return }
    guard let occScreen = windowOcclusionScreenRect, let win = window else {
      if rootLayer.mask != nil {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.mask = nil
        CATransaction.commit()
      }
      return
    }
    let panelOrigin = win.frame.origin
    let localOcc = CGRect(
      x: occScreen.origin.x - panelOrigin.x,
      y: occScreen.origin.y - panelOrigin.y,
      width: occScreen.width,
      height: occScreen.height
    )
    let path = CGMutablePath()
    path.addRect(bounds.insetBy(dx: -8, dy: -8))
    let clampedR = min(10.0, min(localOcc.width, localOcc.height) * 0.25)
    if localOcc.width > 1 && localOcc.height > 1 {
      path.addRoundedRect(in: localOcc, cornerWidth: clampedR, cornerHeight: clampedR)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    windowOcclusionMaskLayer.frame = bounds
    windowOcclusionMaskLayer.fillRule = .evenOdd
    windowOcclusionMaskLayer.fillColor = NSColor.white.cgColor
    windowOcclusionMaskLayer.path = path
    if rootLayer.mask !== windowOcclusionMaskLayer {
      rootLayer.mask = windowOcclusionMaskLayer
    }
    CATransaction.commit()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func updateFormSlots(
    _ slots: [String: AttachmentSlotSpec],
    assetOverrides: [String: [String: AttachmentSlotSpec]] = [:]
  ) {
    currentFormSlots = slots
    currentAssetSlotOverrides = assetOverrides
    if !(isUsingGPULayerPath && canUseGPULayerFastPath) {
      needsDisplay = true
    }
  }

  public func updateFormContext(
    _ form: FormManifest?,
    attachmentCatalog: [String: AttachmentItemSpec]
  ) {
    currentFormManifest = form
    currentAttachmentCatalog = attachmentCatalog
    if let form {
      currentFormSlots = form.attachmentSlots
      currentAssetSlotOverrides = form.assetSlotOverrides
    }
    if !(isUsingGPULayerPath && canUseGPULayerFastPath) {
      needsDisplay = true
    }
  }

  public func updateLiveEyes(_ spec: LiveEyeRigSpec?) {
    if liveEyes != spec {
      liveEyes = spec
      needsDisplay = true
    }
  }

  /// Configures the declarative `LivingIdleRigSpec` (Route A · Step 1), synchronously warming ONLY the active
  /// resting plate for 0ms first paint while decoding secondary emotion plates asynchronously off-main-thread.
  public func updateLivingIdle(_ spec: LivingIdleRigSpec?, baseDirectories: [URL]) {
    let dirsChanged = !baseDirectories.isEmpty && baseDirectories != livingAssetBaseDirectories
    if !baseDirectories.isEmpty {
      livingAssetBaseDirectories = baseDirectories
    }
    guard livingIdle != spec || dirsChanged else { return }
    livingIdle = spec
    lastGPUEyeLayoutKey = ""
    if let spec, !livingAssetBaseDirectories.isEmpty {
      livingPlateCache.removeAll()
      let activeRel = spec.resolvedPlateAsset(forEmotion: effectiveLivingEmotionKey, preferEyeless: true).asset
      if let img = resolveSafeImage(named: activeRel, baseDirectories: livingAssetBaseDirectories),
         let cg = cgImageCache.object(forKey: activeRel as NSString) {
        livingPlateCache[activeRel] = (img, cg)
      }
      let secondaryRels = Set(spec.allAssetPaths()).subtracting([activeRel])
      if !secondaryRels.isEmpty {
        let dirs = livingAssetBaseDirectories
        let fm = FileManager.default
        var secondaryJobs: [(rel: String, url: URL)] = []
        for rel in secondaryRels {
          let candidates = [rel, "images/\(rel)", "\(rel).png", "images/\(rel).png", "\(rel).webp", "images/\(rel).webp"]
          outer: for dir in dirs {
            for candidate in candidates {
              if let safeURL = PackPathSecurity.resolveSafeURL(relativePath: candidate, inside: dir),
                 fm.fileExists(atPath: safeURL.path) {
                secondaryJobs.append((rel, safeURL))
                break outer
              }
            }
          }
        }
        if !secondaryJobs.isEmpty {
          let jobs = secondaryJobs
          let cacheBox = _PrefetchCacheBox(cache: cgImageCache)
          webpPrefetchQueue.addOperation { [weak self] in
            let decodeOpts: CFDictionary = [
              kCGImageSourceShouldCacheImmediately: true,
              kCGImageSourceShouldCache: true,
            ] as CFDictionary
            var decoded: [(rel: String, cg: CGImage)] = []
            for job in jobs {
              if let src = CGImageSourceCreateWithURL(job.url as CFURL, nil),
                 let rawCG = CGImageSourceCreateImageAtIndex(src, 0, decodeOpts),
                 let cg = Self.materializeNativeBGRA(rawCG) {
                let cost = max(1, cg.bytesPerRow * cg.height)
                cacheBox.cache.setObject(cg, forKey: job.rel as NSString, cost: cost)
                decoded.append((job.rel, cg))
              }
            }
            guard !decoded.isEmpty else { return }
            let finished = decoded
            DispatchQueue.main.async { [weak self] in
              MainActor.assumeIsolated {
                guard let self, self.livingIdle == spec else { return }
                for item in finished {
                  let img = NSImage(cgImage: item.cg, size: NSSize(width: item.cg.width, height: item.cg.height))
                  let cost = max(1, item.cg.bytesPerRow * item.cg.height)
                  self.imageCache.setObject(img, forKey: item.rel as NSString, cost: cost)
                  self.livingPlateCache[item.rel] = (img, item.cg)
                }
              }
            }
          }
        }
      }
      livingBlinkState = .open(remaining: TimeInterval.random(in: spec.blinkMinIntervalSeconds...spec.blinkMaxIntervalSeconds))
    }
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  /// Switches the live sculpted clay facial expression while in living idle (`calm`, `happy`, `curious`, `drowsy`, `grumpy`).
  public func setLivingEmotion(_ emotionKey: String) {
    let normalized: String
    switch emotionKey {
    case "calm", "happy", "curious", "drowsy", "grumpy":
      normalized = emotionKey
    default:
      normalized = "calm"
    }
    guard normalized != livingEmotionKey else { return }
    let prevPlateAsset = livingIdle?.resolvedPlateAsset(forEmotion: effectiveLivingEmotionKey, preferEyeless: true).asset
    let nextPlateAsset = livingIdle?.resolvedPlateAsset(forEmotion: normalized, preferEyeless: true).asset
    let plateChanges = (prevPlateAsset != nextPlateAsset)
    if isLivingIdleActive && idleReturnSoftLockRemaining <= 0.001 && plateChanges {
      beginGPUCrossfadeFromCurrentVisual(duration: 0.14)
    }
    livingEmotionKey = normalized
    // Never flash a calm smile blink during happy/grumpy sculpted expressions
    if !allowsLivingBlinkForCurrentEmotion, let spec = livingIdle {
      livingBlinkState = .open(remaining: TimeInterval.random(in: spec.blinkMinIntervalSeconds...spec.blinkMaxIntervalSeconds))
    }
    if isLivingIdleActive && idleReturnSoftLockRemaining <= 0.001 && plateChanges && (normalized == "happy" || normalized == "grumpy") {
      triggerJellyImpulse(strength: 0.055)
    }
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  public var isLivingIdleCurrentlyActive: Bool { isLivingIdleActive }
  public var isUsingGPUFastPathNow: Bool { isUsingGPULayerPath }
  public var isGPUCrossfadeActiveNow: Bool { gpuCrossfade != nil }

  private var effectiveLivingEmotionKey: String {
    (idleReturnSoftLockRemaining > 0.001) ? "calm" : livingEmotionKey
  }

  private var isLivingIdleActive: Bool {
    guard let spec = livingIdle,
          displayedIntent == spec.targetIntentId,
          jumpOverrideImage == nil,
          !authoredSequence,
          segmentQueue.isEmpty,
          (activeSegment?.count ?? 0) <= 1,
          !isLiftedVisualPose,
          !livingAssetBaseDirectories.isEmpty else {
      return false
    }
    return true
  }

  /// All 5 Wave 1.1 true-source eyeless living plates share identical calibrated eye sockets (`true_sockets`)
  /// and run live 60fps 3D green-eyelid blinks; fall back to `calm`-only when using non-eyeless static plates.
  private var allowsLivingBlinkForCurrentEmotion: Bool {
    if let spec = livingIdle,
       spec.resolvedPlateAsset(forEmotion: effectiveLivingEmotionKey, preferEyeless: true).usesLivePupils {
      return true
    }
    return effectiveLivingEmotionKey == "calm"
  }

  /// Target resting upper-eyelid droop per living-idle emotion:
  /// - `happy`, `calm`, `curious`: strictly 0.0 (100% wide-open sparkling lidless eyes per Douyin standard!)
  /// - `drowsy`: 0.50 (heavy sleepy vivid-green lids while pupils lazily follow cursor underneath)
  /// - `grumpy`: 0.38 (tsundere narrowed vivid-green lids)
  private var targetEmotionRestingLidDroop: CGFloat {
    switch effectiveLivingEmotionKey {
    case "drowsy": return 0.50
    case "grumpy": return 0.38
    default: return 0.0
    }
  }

  private var isLivingBlinking: Bool {
    if case .blinking = livingBlinkState { return true }
    return false
  }

  /// Applies optional pack-declared custom hover/grab cursors (`FormVisualOverrides`),
  /// seamlessly falling back to the standard macOS cursors when unset or missing.
  public func updateVisualOverrides(_ overrides: FormVisualOverrides?, baseDirectories: [URL]) {
    let sig = "\(overrides?.touchCursor?.asset ?? "")|\(overrides?.grabCursor?.asset ?? "")|\(baseDirectories.map(\.path).joined(separator: ","))"
    guard sig != lastCursorOverrideSig else { return }
    lastCursorOverrideSig = sig
    customTouchCursor = overrides?.touchCursor.flatMap { buildCustomCursor(spec: $0, baseDirectories: baseDirectories) }
    customGrabCursor = overrides?.grabCursor.flatMap { buildCustomCursor(spec: $0, baseDirectories: baseDirectories) }
    window?.invalidateCursorRects(for: self)
  }

  /// Clears cached pack images so hot-reloading an external/override pack updates visuals on the next frame!
  public func clearAssetCache() {
    posePlaybackRevision &+= 1
    resetWebPPrefetchQueue()
    cachedPoseRigKey = ""
    cachedPoseRigValue = nil
    imageCache.removeAllObjects()
    cgImageCache.removeAllObjects()
    silhouetteCache.removeAllObjects()
    cachedActiveSilhouetteCG = nil
    cachedActiveSilhouette = nil
    livingPlateCache.removeAll()
    animatedClipCache.removeAll()
    AnimatedWebPClip.clearSharedCache()
    BasicDanceCatalog.invalidateCache()
    stopDanceAudio()
    activeSegment = nil
    segmentQueue.removeAll()
    segmentElapsed = 0
    currentFrameIndex = 0
    lastReportedRemainingTransitionMs = -1
    baseImage = nil
    baseCGImage = nil
    baseImageName = "nil"
    equippedAttachmentImages.removeAll()
    livingIdle = nil
    livingAssetBaseDirectories = []
    customTouchCursor = nil
    customGrabCursor = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gpuSpriteLayer.contents = nil
    gpuOutgoingSpriteLayer.contents = nil
    gpuSleepZzzLayer.isHidden = true
    gpuSparkLayer.isHidden = true
    gpuLeftQuickAddLayer.isHidden = true
    CATransaction.commit()
    lastAppliedGPUSpriteID = nil
    lastRenderedGPUCGImage = nil
    lastRenderedGPUViewBounds = .zero
    lastRenderedGPUFrameKey = ""
    gpuCrossfade = nil
    lastSyncedLivingPlateAsset = ""
    lastSyncedWasLivingIdle = false
    lastSyncedLivingUsesLivePupils = false
    lastGPUEyeLayoutKey = ""
    lastGPUOutgoingEyeLayoutKey = ""
    lastPoseSignature = ""
    lastCursorOverrideSig = ""
  }

  private func buildCustomCursor(spec: CustomCursorSpec, baseDirectories: [URL]) -> NSCursor? {
    guard let raw = resolveSafeImage(named: spec.asset, baseDirectories: baseDirectories) else { return nil }
    let dim = CGFloat(spec.pointSize)
    let scaled = NSImage(size: NSSize(width: dim, height: dim))
    scaled.lockFocus()
    raw.draw(in: NSRect(x: 0, y: 0, width: dim, height: dim), from: .zero, operation: .sourceOver, fraction: 1.0)
    scaled.unlockFocus()
    let hotSpot = NSPoint(x: dim * CGFloat(spec.hotSpotX), y: dim * CGFloat(spec.hotSpotY))
    return NSCursor(image: scaled, hotSpot: hotSpot)
  }

  private var activeTouchCursor: NSCursor { customTouchCursor ?? PetCursorKit.petHeadCursor }
  private var activeGrabCursor: NSCursor { customGrabCursor ?? PetCursorKit.grabHoldCursor }

  public func syncIdlePhase(_ phase: TimeInterval = 0.0) {
    idlePhase = phase
    idleRedrawAccum = 0.0
    squashPos = 0.0
    squashVel = 0.0
  }

  /// Fires `callback` ONLY AFTER `draw(_:)` has actually rendered a non-empty sprite into this view's
  /// live CoreAnimation backing store (with a safety timeout fallback if window is occluded).
  public func notifyAfterNextDraw(_ callback: @escaping @MainActor () -> Void) {
    pendingDrawCommitCallbacks.append(callback)
    disableGPULayerFastPathIfNeeded()
    needsDisplay = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
      self?.drainDrawCommitCallbacks()
    }
  }

  private func drainDrawCommitCallbacks() {
    guard !pendingDrawCommitCallbacks.isEmpty else { return }
    let callbacks = pendingDrawCommitCallbacks
    pendingDrawCommitCallbacks.removeAll()
    for cb in callbacks {
      cb()
    }
  }

  /// Clears all stale visual & hover state before offscreen reuse so Paint-Before-Reveal
  /// never carries over an old sprite, lingering bubble, or hover `+` button from a prior session.
  public func resetTransientVisualState() {
    posePlaybackRevision &+= 1
    flightOverride = nil
    baseCGImage = nil
    disableGPULayerFastPathIfNeeded()
    segmentQueue.removeAll()
    stopDanceAudio()
    activeSegment = nil
    segmentElapsed = 0
    currentFrameIndex = 0
    baseImageName = "nil"
    activeMorph = nil
    gpuCrossfade = nil
    pressedQuickAdd = false
    pressedValidBodyHit = false
    didDrag = false
    lastRenderedGPUCGImage = nil
    idleReturnSoftLockRemaining = 0.0
    idleGazeRampProgress = 1.0
    clearGPURubWarmupSignifiers()
    lastPoseSignature = ""
    lastMotionIntent = nil
    bubbleText = nil
    bubbleAlpha = 0.0
    quickAddAlpha = 0.0
    quickAddHovered = false
    squashPos = 0.0
    squashVel = 0.0
    lookX = 0.0
    lookY = 0.0
    lastRawGazeX = 0.0
    lastRawGazeY = 0.0
    gazeIdleSeconds = 0.0
    blinkProgress = 0.0
    blinkElapsed = 0.0
    isBlinking = false
    nextBlinkIn = 3.6
    isLiftedState = false
    pendulumAngle = 0.0
    pendulumVelocity = 0.0
    hopLiftOffset = 0.0
    sparkParticles.removeAll()
    sleepZzzParticles.removeAll()
    sleepZzzSpawnAccum = 0.0
    idlePhase = 0.0
    idleRedrawAccum = 0.0
    petRubRecognizer.resetAll()
    lastReportedRemainingTransitionMs = -1
    needsDisplay = true
  }

  /// Seamlessly pins the underlying idle sprite before clearing `flightOverride` so
  /// exiting single-window flight into resting idle has zero frame gap or reload delay.
  public func settleFromFlightOverride(
    restingImage: NSImage?,
    restingAssetName: String,
    restingIntentSignature: String
  ) {
    if let restingImage {
      baseImage = restingImage
      baseCGImage = restingImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
      displayedForm = currentFormManifest
      baseImageName = restingAssetName
    }
    activeMorph = nil
    segmentQueue.removeAll()
    stopDanceAudio()
    activeSegment = nil
    lastPoseSignature = restingIntentSignature
    squashPos = 0.0
    squashVel = 0.0
    lookX = 0.0
    lookY = 0.0
    blinkProgress = 0.0
    isBlinking = false
    isLiftedState = false
    pendulumAngle = 0.0
    pendulumVelocity = 0.0
    idlePhase = 0.0
    idleRedrawAccum = 0.0
    flightOverride = nil
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  public func triggerLandingBounce(impactStrength: CGFloat = 1.0) {
    let clamped = max(0.45, min(1.55, impactStrength))
    squashPos = 0.50 * clamped
    squashVel = 1.15 * clamped
    NativeAudioPlayer.shared.playFoley(.land, volumeMultiplier: Float(min(1.15, max(0.6, clamped))))
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  /// Coalesces multiple visual mutations (facing + jump frame + physics + state handoff) into ONE atomic GPU `CATransaction`,
  /// eliminating multi-commit frame tearing and intermediate shadow/scale snaps during takeoff and landing.
  public func performBatchedVisualUpdate(_ body: () -> Void) {
    deferredSyncDepth += 1
    body()
    deferredSyncDepth = max(0, deferredSyncDepth - 1)
    if deferredSyncDepth == 0 && needsDeferredSync {
      needsDeferredSync = false
      if !syncGPULayersIfEligible() {
        needsDisplay = true
      }
    }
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
    var loaded = false
    performBatchedVisualUpdate {
      loaded = applyParabolicJumpFrame(
        clipAsset: clipAsset,
        progress: progress,
        facingLeft: facingLeft,
        baseDirectories: baseDirectories,
        skipCrossfade: skipCrossfade
      )
      applyJumpPhysics(
        scaleX: scaleX,
        scaleY: scaleY,
        tiltRad: tiltRad,
        shadowOpacity: shadowOpacity
      )
    }
    return loaded
  }

  /// Applies pure-GPU CoreAnimation squash/stretch/tilt/shadow overrides during a parabolic jump (zero CPU redraw!).
  public func applyJumpPhysics(scaleX: CGFloat, scaleY: CGFloat, tiltRad: CGFloat, shadowOpacity: CGFloat) {
    jumpScaleX = scaleX
    jumpScaleY = scaleY
    jumpTiltRad = tiltRad
    jumpShadowOpacity = max(0.0, min(1.0, shadowOpacity))
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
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
    guard let clip = resolveAnimatedClip(named: clipAsset, baseDirectories: baseDirectories),
          clip.frameCount > 0 else {
      return false
    }
    let u = max(0.0, min(1.0, progress))
    let idx = min(clip.frameCount - 1, max(0, Int(round(u * Double(clip.frameCount - 1)))))
    if jumpOverrideClipPath == clipAsset && jumpOverrideFrameIndex == idx && jumpOverrideFacingLeft == facingLeft && jumpOverrideImage != nil {
      return true
    }
    let key = "\(clipAsset)#\(idx)" as NSString
    let img: NSImage
    if let cached = imageCache.object(forKey: key) {
      img = cached
    } else if let prefetchedCG = cgImageCache.object(forKey: key) {
      let ns = NSImage(cgImage: prefetchedCG, size: NSSize(width: prefetchedCG.width, height: prefetchedCG.height))
      let cost = max(1, prefetchedCG.bytesPerRow * prefetchedCG.height)
      imageCache.setObject(ns, forKey: key, cost: cost)
      img = ns
    } else {
      let decStart = CACurrentMediaTime()
      guard let cg = clip.decodeCGImage(at: idx) else { return false }
      let decMs = (CACurrentMediaTime() - decStart) * 1000.0
      PetPerfLogger.shared.recordWebPDecode(
        clip: clipAsset, frameIndex: idx, ms: decMs, cacheHit: false, onMainThread: true, hasPatch: false
      )
      let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
      let cost = max(1, cg.bytesPerRow * cg.height)
      imageCache.setObject(ns, forKey: key, cost: cost)
      cgImageCache.setObject(cg, forKey: key, cost: cost)
      img = ns
    }
    // Prefetch next 8 frames of the jump/walk override clip off the main thread with strict in-flight dedup!
    if clip.frameCount > 1 {
      let cacheBox = _PrefetchCacheBox(cache: cgImageCache)
      let genLock = webpPrefetchGenerationLock
      let inFlightLock = webpPrefetchInFlightLock
      let expectedGen = genLock.withLock { $0 }
      for step in 1...8 {
        let nextIdx = idx + step
        if nextIdx >= clip.frameCount { break }
        let k = "\(clipAsset)#\(nextIdx)"
        if cgImageCache.object(forKey: k as NSString) != nil { continue }
        let inserted = inFlightLock.withLock { $0.insert(k).inserted }
        guard inserted else { continue }
        webpPrefetchQueue.addOperation {
          defer { _ = inFlightLock.withLock { $0.remove(k) } }
          if genLock.withLock({ $0 }) != expectedGen { return }
          let nsKey = k as NSString
          if cacheBox.cache.object(forKey: nsKey) != nil { return }
          if let cg = clip.decodeCGImage(at: nextIdx) {
            let cost = max(1, cg.bytesPerRow * cg.height)
            cacheBox.cache.setObject(cg, forKey: nsKey, cost: cost)
          }
        }
      }
    }
    let cg = cgImageCache.object(forKey: key) ?? img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    let enteringOverride = (jumpOverrideClipPath == nil)
    if skipCrossfade {
      gpuCrossfade = nil
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      gpuOutgoingSpriteLayer.isHidden = true
      hideGPUOutgoingEyeSublayers()
      CATransaction.commit()
    } else if enteringOverride && gpuCrossfade == nil {
      beginGPUCrossfadeFromCurrentVisual(duration: 0.08, incomingCGImage: cg)
    }
    jumpOverrideClipPath = clipAsset
    jumpOverrideFrameIndex = idx
    jumpOverrideFacingLeft = facingLeft
    jumpOverrideImage = img
    jumpOverrideCGImage = cg
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
    return true
  }

  public func clearParabolicJumpClipOverride() {
    guard jumpOverrideClipPath != nil || jumpOverrideImage != nil else { return }
    jumpOverrideClipPath = nil
    jumpOverrideFrameIndex = -1
    jumpOverrideImage = nil
    jumpOverrideCGImage = nil
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  /// Resets synthetic jump squash/tilt/shadow while preserving `jumpOverrideImage` until the
  /// incoming landing pose (`jump.land` or `t_fall_to_idle_60`) commits on the exact same transaction (0-frame flash!).
  public func resetJumpTransformPreservingOverride() {
    jumpScaleX = 1.0
    jumpScaleY = 1.0
    jumpTiltRad = 0.0
    jumpShadowOpacity = 1.0
  }

  public func resetJumpPhysics() {
    jumpScaleX = 1.0
    jumpScaleY = 1.0
    jumpTiltRad = 0.0
    jumpShadowOpacity = 1.0
    jumpOverrideClipPath = nil
    jumpOverrideFrameIndex = -1
    jumpOverrideImage = nil
    jumpOverrideCGImage = nil
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  /// Spawns subtle GPU-animated warm-clay dust puffs right under the soles on touchdown (0.28s, zero draw(_:)!).
  public func triggerClayLandingDust(intensity: CGFloat = 1.0) {
    guard let hostLayer = self.layer, bounds.width > 1, bounds.height > 1 else { return }
    let scale = max(0.55, min(1.55, intensity))
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let alphaScale = min(1.3, 0.72 + 0.35 * scale)
    let dustColor: CGColor = (theme.appearanceMode == .dark)
      ? NSColor(calibratedRed: 0.94, green: 0.90, blue: 0.80, alpha: min(0.48, 0.32 * alphaScale)).cgColor
      : NSColor(calibratedRed: 0.45, green: 0.38, blue: 0.26, alpha: min(0.38, 0.24 * alphaScale)).cgColor

    var specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat)] = [
      (-14, -32 * scale, 8 * scale, 7.2 * scale),
      (14, 32 * scale, 9 * scale, 6.8 * scale),
      (0, -10 * scale, 13 * scale, 5.4 * scale),
    ]
    if scale >= 1.15 {
      specs.append((-8, -42 * scale, 14 * scale, 5.2 * scale))
      specs.append((8, 42 * scale, 15 * scale, 5.0 * scale))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for spec in specs {
      let puff = CAShapeLayer()
      puff.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
      puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
      puff.fillColor = dustColor
      let startPos = CGPoint(x: bounds.midX + spec.dx0, y: groundY + 2)
      let endPos = CGPoint(x: bounds.midX + spec.dx1, y: groundY + spec.dy1)
      puff.position = endPos
      puff.opacity = 0.0
      hostLayer.addSublayer(puff)

      let posAnim = CABasicAnimation(keyPath: "position")
      posAnim.fromValue = NSValue(point: startPos)
      posAnim.toValue = NSValue(point: endPos)

      let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
      scaleAnim.fromValue = 0.65
      scaleAnim.toValue = 1.45

      let opAnim = CABasicAnimation(keyPath: "opacity")
      opAnim.fromValue = 1.0
      opAnim.toValue = 0.0

      let group = CAAnimationGroup()
      group.animations = [posAnim, scaleAnim, opAnim]
      group.duration = 0.28
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.fillMode = .forwards
      group.isRemovedOnCompletion = false
      puff.add(group, forKey: "clayDust")

      DispatchQueue.main.asyncAfter(deadline: .now() + 0.31) { [weak puff] in
        puff?.removeFromSuperlayer()
      }
    }
    CATransaction.commit()
  }

  /// Spawns a compact backward push-off dust puff right as the soles leave the floor on parabolic jump takeoff.
  public func triggerClayTakeoffDust(horizontalSign: CGFloat, intensity: CGFloat = 0.85) {
    guard let hostLayer = self.layer, bounds.width > 1, bounds.height > 1 else { return }
    let scale = max(0.55, min(1.3, intensity))
    let back: CGFloat = (horizontalSign >= 0) ? -1.0 : 1.0
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let dustColor: CGColor = (theme.appearanceMode == .dark)
      ? NSColor(calibratedRed: 0.94, green: 0.90, blue: 0.80, alpha: 0.26).cgColor
      : NSColor(calibratedRed: 0.45, green: 0.38, blue: 0.26, alpha: 0.20).cgColor

    let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat)] = [
      (back * 8, back * 26 * scale, 6 * scale, 6.0 * scale),
      (back * 16, back * 36 * scale, 11 * scale, 4.6 * scale),
    ]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for spec in specs {
      let puff = CAShapeLayer()
      puff.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
      puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
      puff.fillColor = dustColor
      let startPos = CGPoint(x: bounds.midX + spec.dx0, y: groundY + 2)
      let endPos = CGPoint(x: bounds.midX + spec.dx1, y: groundY + spec.dy1)
      puff.position = endPos
      puff.opacity = 0.0
      hostLayer.addSublayer(puff)

      let posAnim = CABasicAnimation(keyPath: "position")
      posAnim.fromValue = NSValue(point: startPos)
      posAnim.toValue = NSValue(point: endPos)
      let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
      scaleAnim.fromValue = 0.6
      scaleAnim.toValue = 1.35
      let opAnim = CABasicAnimation(keyPath: "opacity")
      opAnim.fromValue = 0.9
      opAnim.toValue = 0.0

      let group = CAAnimationGroup()
      group.animations = [posAnim, scaleAnim, opAnim]
      group.duration = 0.22
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.fillMode = .forwards
      group.isRemovedOnCompletion = false
      puff.add(group, forKey: "clayTakeoffDust")

      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak puff] in
        puff?.removeFromSuperlayer()
      }
    }
    CATransaction.commit()
  }

  public enum ClayFeedingParticleStyle {
    case happyHearts
    case spicySteam
    case pickyDrops
  }

  /// Plays a crisp 3-beat GPU Q-bounce chewing rhythm (`0.0s / 0.17s / 0.34s`, zero draw(_:)!).
  public func triggerChewSequence(accepted: Bool) {
    if !accepted {
      // Gentle head-shake squish for overfull rejection
      triggerJellyImpulse(strength: 0.22)
      return
    }
    let beats: [(delay: TimeInterval, strength: CGFloat)] = [
      (0.00, 0.30),
      (0.17, 0.24),
      (0.34, 0.28),
    ]
    for beat in beats {
      DispatchQueue.main.asyncAfter(deadline: .now() + beat.delay) { [weak self] in
        self?.triggerJellyImpulse(strength: beat.strength)
      }
    }
  }

  /// Spawns GPU-animated warm-clay feeding particles above Naiwa's head (0.82s self-cleaning, zero draw(_:)!).
  public func triggerFeedingParticles(style: ClayFeedingParticleStyle) {
    guard let hostLayer = self.layer, bounds.width > 1, bounds.height > 1 else { return }
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let headY = groundY + canonicalH * 0.78

    switch style {
    case .happyHearts:
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat, delay: TimeInterval)] = [
        (-16, -24, 34, 10, 0.00),
        (14, 22, 42, 12, 0.10),
        (0, 4, 48, 9, 0.20),
      ]
      let fill = (theme.appearanceMode == .dark)
        ? NSColor(calibratedRed: 0.94, green: 0.76, blue: 0.30, alpha: 0.92).cgColor
        : NSColor(calibratedRed: 0.85, green: 0.56, blue: 0.14, alpha: 0.90).cgColor
      for spec in specs {
        let shape = CAShapeLayer()
        let s = spec.size
        shape.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: s * 0.5, y: s * 0.15))
        p.addCurve(to: CGPoint(x: 0, y: s * 0.65), control1: CGPoint(x: s * 0.12, y: s * 0.35), control2: CGPoint(x: 0, y: s * 0.48))
        p.addArc(center: CGPoint(x: s * 0.25, y: s * 0.65), radius: s * 0.25, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addArc(center: CGPoint(x: s * 0.75, y: s * 0.65), radius: s * 0.25, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addCurve(to: CGPoint(x: s * 0.5, y: s * 0.15), control1: CGPoint(x: s, y: s * 0.48), control2: CGPoint(x: s * 0.88, y: s * 0.35))
        p.closeSubpath()
        shape.path = p
        shape.fillColor = fill
        spawnAnimatedClayParticle(
          shape,
          in: hostLayer,
          from: CGPoint(x: bounds.midX + spec.dx0, y: headY),
          to: CGPoint(x: bounds.midX + spec.dx1, y: headY + spec.dy1),
          duration: 0.72,
          delay: spec.delay
        )
      }

    case .spicySteam:
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat, delay: TimeInterval)] = [
        (-22, -40, 38, 12, 0.00),
        (22, 42, 40, 12, 0.05),
        (-10, -24, 52, 9, 0.14),
        (10, 26, 54, 10, 0.18),
      ]
      let fill = NSColor(calibratedRed: 0.87, green: 0.36, blue: 0.26, alpha: 0.78).cgColor
      for spec in specs {
        let shape = CAShapeLayer()
        shape.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
        shape.path = CGPath(ellipseIn: shape.bounds, transform: nil)
        shape.fillColor = fill
        spawnAnimatedClayParticle(
          shape,
          in: hostLayer,
          from: CGPoint(x: bounds.midX + spec.dx0, y: headY - 6),
          to: CGPoint(x: bounds.midX + spec.dx1, y: headY + spec.dy1),
          duration: 0.68,
          delay: spec.delay
        )
      }

    case .pickyDrops:
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat, delay: TimeInterval)] = [
        (20, 30, -14, 7.5, 0.00),
        (26, 36, -20, 5.5, 0.12),
      ]
      let fill = (theme.appearanceMode == .dark)
        ? NSColor(calibratedRed: 0.72, green: 0.66, blue: 0.56, alpha: 0.72).cgColor
        : NSColor(calibratedRed: 0.52, green: 0.45, blue: 0.35, alpha: 0.65).cgColor
      for spec in specs {
        let shape = CAShapeLayer()
        shape.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size * 1.35)
        shape.path = CGPath(ellipseIn: shape.bounds, transform: nil)
        shape.fillColor = fill
        spawnAnimatedClayParticle(
          shape,
          in: hostLayer,
          from: CGPoint(x: bounds.midX + spec.dx0, y: headY + 4),
          to: CGPoint(x: bounds.midX + spec.dx1, y: headY + spec.dy1),
          duration: 0.58,
          delay: spec.delay
        )
      }
    }
  }

  private func spawnAnimatedClayParticle(
    _ layer: CAShapeLayer,
    in hostLayer: CALayer,
    from startPos: CGPoint,
    to endPos: CGPoint,
    duration: TimeInterval,
    delay: TimeInterval
  ) {
    layer.position = endPos
    layer.opacity = 0.0
    hostLayer.addSublayer(layer)

    let posAnim = CABasicAnimation(keyPath: "position")
    posAnim.fromValue = NSValue(point: startPos)
    posAnim.toValue = NSValue(point: endPos)

    let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
    scaleAnim.fromValue = 0.55
    scaleAnim.toValue = 1.25

    let opAnim = CAKeyframeAnimation(keyPath: "opacity")
    opAnim.values = [0.0, 0.95, 0.75, 0.0]
    opAnim.keyTimes = [0.0, 0.18, 0.68, 1.0]

    let group = CAAnimationGroup()
    group.animations = [posAnim, scaleAnim, opAnim]
    group.duration = duration
    group.beginTime = CACurrentMediaTime() + delay
    group.timingFunction = CAMediaTimingFunction(name: .easeOut)
    group.fillMode = .forwards
    group.isRemovedOnCompletion = false
    layer.add(group, forKey: "clayFeedFX")

    DispatchQueue.main.asyncAfter(deadline: .now() + delay + duration + 0.06) { [weak layer] in
      layer?.removeFromSuperlayer()
    }
  }

  public func triggerJellyImpulse(strength: CGFloat = 0.42) {
    squashPos = max(squashPos, strength)
    squashVel += strength * 2.8
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  /// Displays a lightweight transient Clay speech bubble above the pet without disturbing active animation tracks.
  public func showTransientBubble(_ text: String, duration: TimeInterval = 2.0) {
    transientBubbleHideTask?.cancel()
    bubbleText = text
    bubbleAlpha = 0.05
    disableGPULayerFastPathIfNeeded()
    needsDisplay = true
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.bubbleText = nil
      self.bubbleAlpha = 0.0
      if !self.syncGPULayersIfEligible() {
        self.needsDisplay = true
      }
    }
    transientBubbleHideTask = work
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0.6, duration), execute: work)
  }

  func nudgeReminderGaze() {
    gazeIdleSeconds = 0
  }

  public func triggerReminderRipple(isStrict: Bool) {
    guard let layer else { return }
    let width = bounds.width * 0.76
    let height = width * 0.28
    let footprint = bounds.midY - bounds.height * renderedHeightRatio * 0.5 + baseVerticalOffset
    for delay in isStrict ? [0.0, 0.22] : [0.0] {
      let ring = CAShapeLayer()
      ring.bounds = CGRect(x: 0, y: 0, width: width, height: height)
      ring.position = CGPoint(x: bounds.midX, y: footprint + height * 0.18)
      ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
      ring.fillColor = nil
      ring.strokeColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
      ring.lineWidth = 2.5
      ring.opacity = 0
      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = 0.45
      scale.toValue = 1.18
      let opacity = CABasicAnimation(keyPath: "opacity")
      opacity.fromValue = 0.55
      opacity.toValue = 0
      scale.duration = 0.65
      opacity.duration = 0.65
      let animation = CAAnimationGroup()
      animation.animations = [scale, opacity]
      animation.duration = 0.65
      animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
      animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
      layer.addSublayer(ring)
      ring.add(animation, forKey: "reminder.ripple")
      CATransaction.commit()
    }
  }

  private func bufferBellyCenter() -> CGPoint {
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    return CGPoint(x: bounds.midX, y: groundY + canonicalH * 0.44)
  }

  private func bufferMouthCenter() -> CGPoint {
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    return CGPoint(x: bounds.midX, y: groundY + canonicalH * 0.66)
  }

  private func bufferHeadTopCenter() -> CGPoint {
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    return CGPoint(x: bounds.midX, y: groundY + canonicalH * 0.84)
  }

  private func layoutBufferRing(_ ring: CAShapeLayer, diameterRatio: CGFloat = 0.65) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let diameter = min(bounds.width, bounds.height) * diameterRatio
    ring.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
    ring.position = bufferBellyCenter()
    ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
    ring.strokeColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    CATransaction.commit()
  }

  private func bufferRing(diameterRatio: CGFloat = 0.65, lineWidth: CGFloat = 2.0) -> CAShapeLayer {
    let ring = CAShapeLayer()
    ring.fillColor = nil
    ring.lineWidth = lineWidth
    layoutBufferRing(ring, diameterRatio: diameterRatio)
    return ring
  }

  // Pure-GPU buffer drag-approach lean & posture coupling (eager lean toward card vs tsundere tilt away)
  private var bufferApproachLeanRad: CGFloat = 0.0
  private var bufferApproachTargetLeanRad: CGFloat = 0.0
  private var isBufferDropApproachActive: Bool = false

  public var activeBufferApproachLeanForTesting: CGFloat { bufferApproachLeanRad }

  public func setBufferDropApproach(active: Bool, tsundere: Bool = false, directionX: CGFloat = 0.0) {
    isBufferDropApproachActive = active
    if !active {
      bufferApproachTargetLeanRad = 0.0
      setBufferDropHoverAura(false)
      return
    }
    let clampedDir = max(-1.0, min(1.0, directionX))
    // Positive rotation tilts top-left in AppKit; lean TOWARD cursor when eager, slightly AWAY when tsundere!
    let sign: CGFloat = tsundere ? 1.0 : -1.0
    let mag: CGFloat = tsundere ? 0.048 : 0.088
    let dir: CGFloat = abs(clampedDir) < 0.08 ? 1.0 : (clampedDir > 0 ? 1.0 : -1.0)
    bufferApproachTargetLeanRad = sign * dir * mag
    if tsundere {
      setBufferDropHoverAura(false)
    } else {
      setBufferDropHoverAura(true)
    }
  }

  public func setBufferDropHoverAura(_ active: Bool) {
    guard active else {
      bufferHoverRing?.removeFromSuperlayer()
      bufferHoverRing = nil
      bufferHoverInnerRing?.removeFromSuperlayer()
      bufferHoverInnerRing = nil
      for mote in bufferHoverMotes { mote.removeFromSuperlayer() }
      bufferHoverMotes.removeAll()
      return
    }
    guard bufferHoverMotes.isEmpty else { return }

    // Character-coupled anticipation: lock eyes toward dragged card & micro-bounce eagerly
    nudgeReminderGaze()
    triggerJellyImpulse(strength: 0.14)

    // Subtle mouth-anchored golden energy threads curving directly into Naiwa's mouth (ZERO giant chest dashed rings!)
    let mouth = bufferMouthCenter()
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    let radius = min(bounds.width, bounds.height) * 0.22
    let angles: [CGFloat] = [-2.45, -1.57, -0.68, 0.35]
    for (i, angle) in angles.enumerated() {
      let start = CGPoint(x: mouth.x + cos(angle) * radius, y: mouth.y + sin(angle) * radius * 0.72)
      let mote = CAShapeLayer()
      let sz: CGFloat = i.isMultiple(of: 2) ? 4.4 : 3.4
      mote.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
      mote.path = CGPath(ellipseIn: mote.bounds, transform: nil)
      mote.fillColor = accent
      mote.position = start
      mote.opacity = 0
      bufferEffectLayer.addSublayer(mote)
      bufferHoverMotes.append(mote)

      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: start)
      move.toValue = NSValue(point: mouth)
      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = 1.05
      scale.toValue = 0.28
      let alpha = CAKeyframeAnimation(keyPath: "opacity")
      alpha.values = [0.0, 0.72, 0.45, 0.0]
      alpha.keyTimes = [0.0, 0.25, 0.78, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, scale, alpha]
      g.duration = 0.78
      g.beginTime = CACurrentMediaTime() + Double(i) * 0.19
      g.repeatCount = .infinity
      g.timingFunction = CAMediaTimingFunction(name: .easeIn)
      mote.add(g, forKey: "buffer.hover.mote")
    }
  }

  public func triggerBufferIngestAura() {
    // Character-coupled swallow pulse: a warm golden energy orb glides from mouth DOWN throat into belly!
    let mouth = bufferMouthCenter()
    let belly = bufferBellyCenter()
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor

    let orb = CAShapeLayer()
    let sz: CGFloat = 11.0
    orb.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
    orb.path = CGPath(ellipseIn: orb.bounds, transform: nil)
    orb.fillColor = accent
    orb.shadowColor = accent
    orb.shadowOpacity = 0.85
    orb.shadowRadius = 4.0
    orb.shadowOffset = .zero
    orb.position = belly
    orb.opacity = 0

    let glide = CABasicAnimation(keyPath: "position")
    glide.fromValue = NSValue(point: mouth)
    glide.toValue = NSValue(point: belly)
    let sc = CAKeyframeAnimation(keyPath: "transform.scale")
    sc.values = [0.65, 1.18, 0.88, 1.35]
    sc.keyTimes = [0.0, 0.25, 0.75, 1.0]
    let op = CAKeyframeAnimation(keyPath: "opacity")
    op.values = [0.0, 0.92, 0.85, 0.0]
    op.keyTimes = [0.0, 0.14, 0.78, 1.0]
    let orbGroup = CAAnimationGroup()
    orbGroup.animations = [glide, sc, op]
    orbGroup.duration = 0.44
    orbGroup.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    playBufferEffect(orb, animation: orbGroup)

    // Soft belly arrival bloom right as the energy orb lands in the tummy
    playBufferRing(scale: (0.45, 0.96), opacity: 0.46, duration: 0.36, timing: .easeOut, delay: 0.28, diameterRatio: 0.34, lineWidth: 1.8)
  }

  /// Post-swallow digestion & tiered fullness FX (pure GPU CALayer on `bufferEffectLayer`).
  public func triggerBufferPostSwallowFX(tier: BufferBellyFullnessTier) {
    guard tier != .empty else { return }
    let belly = bufferBellyCenter()
    let mouth = bufferMouthCenter()
    let headTop = bufferHeadTopCenter()
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    let isDark = (theme.appearanceMode == .dark)

    // 1. Warm soft-gold belly digestion glow pulsing smoothly over lower torso
    let glow = CAShapeLayer()
    let glowW = min(bounds.width, bounds.height) * (tier == .stuffed ? 0.42 : 0.34)
    let glowH = glowW * 0.86
    glow.bounds = CGRect(x: 0, y: 0, width: glowW, height: glowH)
    glow.path = CGPath(ellipseIn: glow.bounds, transform: nil)
    glow.position = belly
    glow.fillColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex, alpha: isDark ? 0.26 : 0.22).cgColor
    glow.strokeColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex, alpha: 0.52).cgColor
    glow.lineWidth = 1.4
    glow.opacity = 0
    let glowScale = CAKeyframeAnimation(keyPath: "transform.scale")
    glowScale.values = [0.76, 1.08, 0.96, 1.04]
    glowScale.keyTimes = [0.0, 0.35, 0.72, 1.0]
    let glowOp = CAKeyframeAnimation(keyPath: "opacity")
    glowOp.values = [0.0, 0.92, 0.60, 0.0]
    glowOp.keyTimes = [0.0, 0.24, 0.72, 1.0]
    let glowGroup = CAAnimationGroup()
    glowGroup.animations = [glowScale, glowOp]
    glowGroup.duration = 0.76
    glowGroup.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    playBufferEffect(glow, animation: glowGroup)

    switch tier {
    case .empty:
      break
    case .cozy:
      // 3 tiny matte-clay mini lightning sparks floating happily above head
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, sz: CGFloat, delay: TimeInterval)] = [
        (-16, -24, 28, 9.0, 0.00),
        (14, 22, 34, 10.5, 0.09),
        (0, 3, 40, 8.2, 0.18),
      ]
      for s in specs {
        let bolt = CAShapeLayer()
        bolt.bounds = CGRect(x: 0, y: 0, width: s.sz, height: s.sz)
        let bp = CGMutablePath()
        let w = s.sz
        bp.move(to: CGPoint(x: w * 0.58, y: w * 0.95))
        bp.addLine(to: CGPoint(x: w * 0.20, y: w * 0.44))
        bp.addLine(to: CGPoint(x: w * 0.48, y: w * 0.44))
        bp.addLine(to: CGPoint(x: w * 0.38, y: w * 0.05))
        bp.addLine(to: CGPoint(x: w * 0.80, y: w * 0.56))
        bp.addLine(to: CGPoint(x: w * 0.52, y: w * 0.56))
        bp.closeSubpath()
        bolt.path = bp
        bolt.fillColor = accent
        bolt.position = CGPoint(x: headTop.x + s.dx1, y: headTop.y + s.dy1)
        bolt.opacity = 0
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: headTop.x + s.dx0, y: headTop.y))
        move.toValue = NSValue(point: CGPoint(x: headTop.x + s.dx1, y: headTop.y + s.dy1))
        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 0.55
        sc.toValue = 1.15
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [0.0, 0.94, 0.72, 0.0]
        op.keyTimes = [0.0, 0.20, 0.68, 1.0]
        let g = CAAnimationGroup()
        g.animations = [move, sc, op]
        g.duration = 0.68
        g.beginTime = CACurrentMediaTime() + s.delay
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        playBufferEffect(bolt, animation: g)
      }

    case .snug, .stuffed:
      // Cute matte-clay burp steam puffs drifting softly out from mouth/cheek
      let puffColor = isDark
        ? NSColor(calibratedRed: 0.94, green: 0.92, blue: 0.86, alpha: 0.70).cgColor
        : NSColor(calibratedRed: 0.88, green: 0.82, blue: 0.70, alpha: 0.72).cgColor
      let puffSpecs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, sz: CGFloat, delay: TimeInterval)] = [
        (8, 26, 22, 9.5, 0.00),
        (14, 34, 34, 12.5, 0.12),
      ]
      for p in puffSpecs {
        let puff = CAShapeLayer()
        puff.bounds = CGRect(x: 0, y: 0, width: p.sz, height: p.sz)
        puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
        puff.fillColor = puffColor
        puff.position = CGPoint(x: mouth.x + p.dx1, y: mouth.y + p.dy1)
        puff.opacity = 0
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: mouth.x + p.dx0, y: mouth.y))
        move.toValue = NSValue(point: CGPoint(x: mouth.x + p.dx1, y: mouth.y + p.dy1))
        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 0.48
        sc.toValue = 1.38
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [0.0, 0.86, 0.56, 0.0]
        op.keyTimes = [0.0, 0.22, 0.66, 1.0]
        let g = CAAnimationGroup()
        g.animations = [move, sc, op]
        g.duration = 0.74
        g.beginTime = CACurrentMediaTime() + p.delay
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        playBufferEffect(puff, animation: g)
      }

      if tier == .stuffed {
        // Two gentle matte-clay sweat drops near temple signaling belly is packed
        let dropColor = isDark
          ? NSColor(calibratedRed: 0.76, green: 0.84, blue: 0.86, alpha: 0.78).cgColor
          : NSColor(calibratedRed: 0.48, green: 0.60, blue: 0.66, alpha: 0.72).cgColor
        for (idx, dx) in [(0, CGFloat(-22)), (1, CGFloat(-28))] {
          let drop = CAShapeLayer()
          drop.bounds = CGRect(x: 0, y: 0, width: 6.0, height: 8.5)
          drop.path = CGPath(ellipseIn: drop.bounds, transform: nil)
          drop.fillColor = dropColor
          let start = CGPoint(x: headTop.x + dx, y: headTop.y - 4)
          let end = CGPoint(x: start.x - 4, y: start.y - 18)
          drop.position = end
          drop.opacity = 0
          let move = CABasicAnimation(keyPath: "position")
          move.fromValue = NSValue(point: start)
          move.toValue = NSValue(point: end)
          let op = CAKeyframeAnimation(keyPath: "opacity")
          op.values = [0.0, 0.90, 0.62, 0.0]
          op.keyTimes = [0.0, 0.20, 0.70, 1.0]
          let g = CAAnimationGroup()
          g.animations = [move, op]
          g.duration = 0.62
          g.beginTime = CACurrentMediaTime() + Double(idx) * 0.14
          g.timingFunction = CAMediaTimingFunction(name: .easeIn)
          playBufferEffect(drop, animation: g)
        }
      }
    }
  }

  /// Progressive midair shake sloshing FX (3 glowing energy motes sloshing inside belly + temple sweat drops).
  public func triggerBufferShakeBuildUp(step: Int) {
    let clamped = max(1, min(2, step))
    triggerJellyImpulse(strength: clamped == 1 ? 0.22 : 0.34)
    let belly = bufferBellyCenter()
    let headTop = bufferHeadTopCenter()
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    let sloshSpan: CGFloat = (clamped == 1) ? 14.0 : 20.0
    let isDark = (theme.appearanceMode == .dark)

    // 3 warm energy motes sloshing back-and-forth inside Naiwa's belly contour
    let offsets: [(dy: CGFloat, sz: CGFloat, phase: CGFloat)] = [(-4, 6.2, -1), (3, 5.2, 1), (8, 4.4, -0.7)]
    for o in offsets {
      let mote = CAShapeLayer()
      mote.bounds = CGRect(x: 0, y: 0, width: o.sz, height: o.sz)
      mote.path = CGPath(ellipseIn: mote.bounds, transform: nil)
      mote.fillColor = accent
      mote.position = CGPoint(x: belly.x, y: belly.y + o.dy)
      mote.opacity = 0
      let slosh = CAKeyframeAnimation(keyPath: "position.x")
      slosh.values = [belly.x + o.phase * sloshSpan, belly.x - o.phase * sloshSpan, belly.x + o.phase * sloshSpan * 0.5, belly.x]
      slosh.keyTimes = [0.0, 0.38, 0.74, 1.0]
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.90, 0.72, 0.0]
      op.keyTimes = [0.0, 0.16, 0.72, 1.0]
      let g = CAAnimationGroup()
      g.animations = [slosh, op]
      g.duration = 0.36
      g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      playBufferEffect(mote, animation: g)
    }

    // Matte-clay sweat drops near temple signaling Naiwa is getting dizzy & about to spit!
    let dropColor = isDark
      ? NSColor(calibratedRed: 0.78, green: 0.86, blue: 0.90, alpha: 0.82).cgColor
      : NSColor(calibratedRed: 0.44, green: 0.58, blue: 0.66, alpha: 0.78).cgColor
    for side: CGFloat in (clamped >= 2 ? [-20, 20] : [-18]) {
      let drop = CAShapeLayer()
      drop.bounds = CGRect(x: 0, y: 0, width: 5.5, height: 8.0)
      drop.path = CGPath(ellipseIn: drop.bounds, transform: nil)
      drop.fillColor = dropColor
      let start = CGPoint(x: headTop.x + side, y: headTop.y - 6)
      let end = CGPoint(x: start.x + (side < 0 ? -10 : 10), y: start.y - 12)
      drop.position = end
      drop.opacity = 0
      let mv = CABasicAnimation(keyPath: "position")
      mv.fromValue = NSValue(point: start)
      mv.toValue = NSValue(point: end)
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.92, 0.0]
      op.keyTimes = [0.0, 0.25, 1.0]
      let g = CAAnimationGroup()
      g.animations = [mv, op]
      g.duration = 0.34
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playBufferEffect(drop, animation: g)
    }
  }

  /// Puffs 2 tiny translucent white matte-clay air-smoke rings out from Naiwa's mouth when shaken after fresh cards are empty!
  public func triggerBufferEmptyAirPuff() {
    triggerJellyImpulse(strength: 0.16)
    let mouth = bufferMouthCenter()
    let isDark = (theme.appearanceMode == .dark)
    let strokeColor = isDark
      ? NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.92, alpha: 0.76).cgColor
      : NSColor(calibratedRed: 0.76, green: 0.73, blue: 0.68, alpha: 0.78).cgColor
    for (idx, dx) in [(0, CGFloat(-10)), (1, CGFloat(12))] {
      let ring = CAShapeLayer()
      ring.bounds = CGRect(x: 0, y: 0, width: 14, height: 11)
      ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
      ring.fillColor = nil
      ring.strokeColor = strokeColor
      ring.lineWidth = 1.6
      let end = CGPoint(x: mouth.x + dx, y: mouth.y + 24 + CGFloat(idx) * 8)
      ring.position = end
      ring.opacity = 0
      let mv = CABasicAnimation(keyPath: "position")
      mv.fromValue = NSValue(point: mouth)
      mv.toValue = NSValue(point: end)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 0.45
      sc.toValue = 1.48
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.86, 0.48, 0.0]
      op.keyTimes = [0.0, 0.18, 0.68, 1.0]
      let g = CAAnimationGroup()
      g.animations = [mv, sc, op]
      g.duration = 0.56
      g.beginTime = CACurrentMediaTime() + Double(idx) * 0.11
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playBufferEffect(ring, animation: g)
    }
  }

  public func triggerBufferSpitRipple() {
    // Tight mouth-anchored golden pop ring + 4 matte-clay puffs bursting straight out of Naiwa's mouth!
    let mouth = bufferMouthCenter()
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    let pop = CAShapeLayer()
    let popSize = min(bounds.width, bounds.height) * 0.24
    pop.bounds = CGRect(x: 0, y: 0, width: popSize, height: popSize)
    pop.path = CGPath(ellipseIn: pop.bounds.insetBy(dx: 2, dy: 2), transform: nil)
    pop.position = mouth
    pop.fillColor = nil
    pop.strokeColor = accent
    pop.lineWidth = 2.0
    pop.opacity = 0
    playBufferEffect(pop, animation: bufferRingAnimation(scale: (0.35, 1.32), alpha: (0.76, 0.0), duration: 0.36, timing: .easeOut))

    let isDark = (theme.appearanceMode == .dark)
    let puffColor = isDark
      ? NSColor(calibratedRed: 0.95, green: 0.92, blue: 0.84, alpha: 0.78).cgColor
      : NSColor(calibratedRed: 0.92, green: 0.85, blue: 0.72, alpha: 0.80).cgColor
    let vectors: [(dx: CGFloat, dy: CGFloat, sz: CGFloat, delay: TimeInterval)] = [
      (-20, 14, 9.5, 0.00),
      (20, 16, 9.0, 0.02),
      (-10, 26, 7.5, 0.05),
      (10, 24, 8.0, 0.06),
    ]
    for v in vectors {
      let puff = CAShapeLayer()
      puff.bounds = CGRect(x: 0, y: 0, width: v.sz, height: v.sz)
      puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
      puff.fillColor = puffColor
      let end = CGPoint(x: mouth.x + v.dx, y: mouth.y + v.dy)
      puff.position = end
      puff.opacity = 0
      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: mouth)
      move.toValue = NSValue(point: end)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 0.40
      sc.toValue = 1.38
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.92, 0.50, 0.0]
      op.keyTimes = [0.0, 0.16, 0.65, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, sc, op]
      g.duration = 0.44
      g.beginTime = CACurrentMediaTime() + v.delay
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playBufferEffect(puff, animation: g)
    }
  }

  private func layoutBufferVortexLayer() {
    let mouth = bufferMouthCenter()
    let mode = bufferVortexMode ?? .swallow
    // Strictly mouth-localized vortex (~0.29x–0.32x) so Naiwa's eyes, cheeks & expression stay 100% crisp!
    let side = min(bounds.width, bounds.height) * ((mode == .spit) ? 0.32 : 0.29)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bufferVortexLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    bufferVortexLayer.position = mouth
    CATransaction.commit()
  }

  private func vortexCacheKey(mode: BufferBlackHoleVortexMode, frameIndex: Int) -> String {
    "vortex|\(mode.rawValue)#\(frameIndex)"
  }

  private func prefetchBufferVortexFrames(from startIndex: Int, clip: AnimatedWebPClip, mode: BufferBlackHoleVortexMode) {
    let cacheBox = _PrefetchCacheBox(cache: cgImageCache)
    let inFlightLock = webpPrefetchInFlightLock
    let upper = min(clip.frameCount - 1, startIndex + 10)
    guard startIndex <= upper else { return }
    for idx in startIndex...upper {
      let keyStr = vortexCacheKey(mode: mode, frameIndex: idx)
      if cgImageCache.object(forKey: keyStr as NSString) != nil { continue }
      let inserted = inFlightLock.withLock { $0.insert(keyStr).inserted }
      guard inserted else { continue }
      webpPrefetchQueue.addOperation {
        defer { _ = inFlightLock.withLock { $0.remove(keyStr) } }
        let nsKey = keyStr as NSString
        if cacheBox.cache.object(forKey: nsKey) != nil { return }
        if let cg = clip.decodeCGImage(at: idx) {
          let cost = max(1, cg.bytesPerRow * cg.height)
          cacheBox.cache.setObject(cg, forKey: nsKey, cost: cost)
        }
      }
    }
  }

  private func renderBufferBlackHoleVortexFrame(_ frameIndex: Int, clip: AnimatedWebPClip) {
    let mode = bufferVortexMode ?? .swallow
    let keyStr = vortexCacheKey(mode: mode, frameIndex: frameIndex)
    let nsKey = keyStr as NSString
    prefetchBufferVortexFrames(from: frameIndex + 1, clip: clip, mode: mode)
    let image: CGImage?
    if let cached = cgImageCache.object(forKey: nsKey) {
      image = cached
    } else if let decoded = clip.decodeCGImage(at: frameIndex) {
      let cost = max(1, decoded.bytesPerRow * decoded.height)
      cgImageCache.setObject(decoded, forKey: nsKey, cost: cost)
      image = decoded
    } else {
      image = nil
    }
    guard let image else { return }
    // Smooth envelope feather-in / feather-out locked cleanly to mouth opening frames
    let total = max(1, clip.frameCount)
    let envIn = min(1.0, Float(frameIndex + 1) / 8.0)
    let envOut = min(1.0, Float(max(0, total - 1 - frameIndex)) / 10.0)
    let featheredOpacity = max(0.0, min(0.88, min(envIn, envOut) * 0.88))
    bufferVortexFrameIndex = frameIndex
    layoutBufferVortexLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bufferVortexLayer.contents = image
    bufferVortexLayer.opacity = featheredOpacity
    bufferVortexLayer.isHidden = false
    CATransaction.commit()
  }

  /// Plays the Blender Cycles 3D volumetric black-hole vortex overlay at Naiwa's mouth on a pure-GPU CALayer.
  @discardableResult
  public func triggerBufferBlackHoleVortex(mode: BufferBlackHoleVortexMode) -> Bool {
    guard let url = visualURLResolver?(mode.pluginAssetURI),
          let clip = AnimatedWebPClip.cached(url: url),
          clip.frameCount > 0 else {
      return false
    }
    bufferVortexClip = clip
    bufferVortexMode = mode
    bufferVortexElapsed = 0.0
    bufferVortexFrameIndex = -1
    lastBufferBlackHoleVortexModeForTesting = mode
    renderBufferBlackHoleVortexFrame(0, clip: clip)
    return true
  }

  private func stopBufferBlackHoleVortex() {
    bufferVortexClip = nil
    bufferVortexMode = nil
    bufferVortexElapsed = 0.0
    bufferVortexFrameIndex = -1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bufferVortexLayer.isHidden = true
    bufferVortexLayer.contents = nil
    CATransaction.commit()
  }

  func clearBufferDropEffects() {
    isBufferDropApproachActive = false
    bufferApproachTargetLeanRad = 0.0
    bufferApproachLeanRad = 0.0
    bufferHoverRing = nil
    bufferHoverInnerRing = nil
    bufferHoverMotes.removeAll()
    bufferEffectLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
    stopBufferBlackHoleVortex()
  }

  private func bufferRingAnimation(
    scale: (CGFloat, CGFloat), alpha: (Float, Float), duration: CFTimeInterval, timing: CAMediaTimingFunctionName
  ) -> CAAnimationGroup {
    let size = CABasicAnimation(keyPath: "transform.scale")
    size.fromValue = scale.0
    size.toValue = scale.1
    size.duration = duration
    let opacity = CABasicAnimation(keyPath: "opacity")
    opacity.fromValue = alpha.0
    opacity.toValue = alpha.1
    opacity.duration = duration
    let group = CAAnimationGroup()
    group.animations = [size, opacity]
    group.duration = duration
    group.timingFunction = CAMediaTimingFunction(name: timing)
    return group
  }

  private func playBufferRing(
    scale: (CGFloat, CGFloat),
    opacity: Float,
    duration: CFTimeInterval,
    timing: CAMediaTimingFunctionName,
    delay: CFTimeInterval = 0,
    diameterRatio: CGFloat = 0.65,
    lineWidth: CGFloat = 2.0
  ) {
    let ring = bufferRing(diameterRatio: diameterRatio, lineWidth: lineWidth)
    ring.opacity = 0
    let group = bufferRingAnimation(scale: scale, alpha: (opacity, 0), duration: duration, timing: timing)
    if delay > 0 {
      group.beginTime = CACurrentMediaTime() + delay
    }
    playBufferEffect(ring, animation: group)
  }

  private func playBufferEffect(_ effect: CALayer, animation: CAAnimation) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    CATransaction.setCompletionBlock { effect.removeFromSuperlayer() }
    bufferEffectLayer.addSublayer(effect)
    effect.add(animation, forKey: "buffer.feedback")
    CATransaction.commit()
  }

  func triggerBufferCelebrationSparks() {
    let accent = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex).cgColor
    let secondary = ThemeColorParser.nsColor(hex: theme.stampMutedHex).cgColor
    let origin = bufferHeadTopCenter()

    // 1. Two miniature warm-clay paper darts soaring outward
    for side in [-1.0, 1.0] {
      let dart = CAShapeLayer()
      dart.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
      let dp = CGMutablePath()
      dp.move(to: CGPoint(x: 1.5, y: 6.5))
      dp.addLine(to: CGPoint(x: 11.5, y: 11.2))
      dp.addLine(to: CGPoint(x: 8.8, y: 1.8))
      dp.addLine(to: CGPoint(x: 6.2, y: 5.5))
      dp.closeSubpath()
      dart.path = dp
      dart.fillColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex, alpha: 0.32).cgColor
      dart.strokeColor = accent
      dart.lineWidth = 1.4
      dart.lineJoin = .round
      let start = CGPoint(x: origin.x + CGFloat(side) * 10, y: origin.y - 4)
      let end = CGPoint(x: origin.x + CGFloat(side) * 44, y: origin.y + 42)
      dart.position = end
      dart.opacity = 0
      dart.transform = CATransform3DMakeRotation(side < 0 ? 0.55 : -0.18, 0, 0, 1)

      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: start)
      move.toValue = NSValue(point: end)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 0.72
      sc.toValue = 1.15
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.96, 0.78, 0.0]
      op.keyTimes = [0.0, 0.16, 0.70, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, sc, op]
      g.duration = 0.64
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playBufferEffect(dart, animation: g)
    }

    // 2. Ten crisp matte-clay celebration sparks in varied warm tones & sizes
    for index in 0..<10 {
      let direction = CGFloat(index) - 4.5
      let start = CGPoint(x: origin.x + direction * 4.5, y: origin.y - 6)
      let end = CGPoint(
        x: start.x + direction * 11.0,
        y: start.y + 46.0 - abs(direction) * 3.8 + (index.isMultiple(of: 2) ? 8.0 : 0.0)
      )
      let spark = CAShapeLayer()
      let sz: CGFloat = index.isMultiple(of: 2) ? 5.8 : 4.2
      spark.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
      spark.path = CGPath(ellipseIn: spark.bounds, transform: nil)
      spark.fillColor = index.isMultiple(of: 3) ? secondary : accent
      spark.position = end
      spark.opacity = 0
      let duration = 0.48 + Double(abs(direction)) * 0.032
      let animation = bufferRingAnimation(scale: (1.1, 0.35), alpha: (0.86, 0), duration: duration, timing: .easeOut)
      let motion = CABasicAnimation(keyPath: "position")
      motion.fromValue = NSValue(point: start)
      motion.toValue = NSValue(point: end)
      motion.duration = duration
      animation.animations?.append(motion)
      playBufferEffect(spark, animation: animation)
    }
  }

  /// Emits particles for a presentation that requests a celebration effect.
  public func triggerCelebrationSparks() {
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let originY = groundY + canonicalH * 0.78
    let gold = NSColor(calibratedRed: 0.957, green: 0.741, blue: 0.212, alpha: 1.0)
    let mint = NSColor(calibratedRed: 0.365, green: 0.722, blue: 0.518, alpha: 1.0)
    for i in 0..<14 {
      let ang = CGFloat.pi * CGFloat.random(in: 0.14...0.86)
      let spd = CGFloat.random(in: 75...165)
      sparkParticles.append(SparkParticle(
        x: bounds.midX + CGFloat.random(in: -18...18),
        y: originY + CGFloat.random(in: -8...8),
        vx: cos(ang) * spd,
        vy: sin(ang) * spd + 28,
        radius: CGFloat.random(in: 2.6...4.6),
        life: 0,
        maxLife: TimeInterval.random(in: 0.62...0.88),
        color: i.isMultiple(of: 2) ? gold : mint
      ))
    }
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  public func apply(state: ComposedActorState) {
    let isNewLiveRevision = (state.stateRevision > 0 && state.stateRevision != lastAppliedRevision)

    if let pose = state.pose {
      let clipSig = pose.recipe.declaredClipAssets.joined(separator: ",")
      let sig = "\(pose.resolvedIntent)|\(pose.recipe.visualAsset ?? "")|\((pose.recipe.frameAssets ?? []).joined(separator: ","))|\(clipSig)"
      let hasMultiFrames = !(pose.recipe.frameAssets ?? []).isEmpty || !pose.recipe.resolvedClipAssets.isEmpty
      let shouldReplayOneShot = isNewLiveRevision && state.restartsPose && !pose.recipe.looping && hasMultiFrames
      if sig != lastPoseSignature || baseImage == nil || shouldReplayOneShot {
        let transitionStart = CACurrentMediaTime()
        let transitionFromIntent = displayedIntent ?? "none"
        stopDanceAudio()
        posePlaybackRevision &+= 1
        resetWebPPrefetchQueue()
        if pose.recipe.audioKey != nil, let audioURL = state.oneShotAudioURL {
          pendingDanceAudio = audioURL
          pendingPoseAudioLoops = pose.recipe.looping
          pendingPoseAudioWaitsForBody = (BasicDanceCatalog.titles[pose.resolvedIntent] != nil)
          NativeAudioPlayer.shared.prewarmDanceAudio(url: audioURL)
        }
        let continueCycle = displayedIntent == pose.resolvedIntent && displayedForm?.formId == currentFormManifest?.formId &&
          displayedForm?.outfitId != currentFormManifest?.outfitId && segmentQueue.isEmpty
        let previousIntent = displayedIntent
        if let previousIntent, previousIntent != "idle.front" {
          lastNonIdleDisplayedIntent = previousIntent
        }
        displayedIntent = pose.resolvedIntent
        if pose.resolvedIntent != "idle.front" {
          lastNonIdleDisplayedIntent = pose.resolvedIntent
        }
        lastPoseSignature = sig
        notifiedOneShotSignature = ""
        if previousIntent != displayedIntent, isPointerInsidePet, let win = window {
          let localPt = convert(win.mouseLocationOutsideOfEventStream, from: nil)
          applyClayCursor(for: localPt, forceSet: false)
        }
        if pose.resolvedIntent == "progression.evolved" || pose.resolvedIntent == "reaction.delivered" {
          triggerCelebrationSparks()
          triggerJellyImpulse(strength: 0.38)
        } else if pose.resolvedIntent == "social.wave" {
          triggerJellyImpulse(strength: 0.24)
        }
        if !showsSleepZzz {
          sleepZzzParticles.removeAll()
          sleepZzzSpawnAccum = 0
        }
        var segments: [FrameSegment] = []
        let targetNativeLeft = (pose.recipe.facing == .left)
        if !continueCycle && pose.recipe.strideWidthRatio != nil {
          travelSign = manualTravelSign ?? patrolDirection?() ?? (targetNativeLeft ? -1 : 1)
        }

        // 1. Prepend declarative transition segments (or choreography's dedicated lead-in clip when armed!)
        let clipOpenStart = CACurrentMediaTime()
        var usedChoreoLeadIn = false
        if let pending = pendingChoreography,
           pending.intentId == pose.resolvedIntent,
           let leadRel = pending.leadInClipAsset, !leadRel.isEmpty,
           let leadClip = resolveAnimatedClip(named: leadRel, baseDirectories: pose.assetBaseDirectories) {
          segments.append(FrameSegment(
            label: "摸头顺势入场",
            source: .animatedClip(assetPath: leadRel, clip: leadClip, reversed: false),
            baseDirectories: pose.assetBaseDirectories,
            fps: 60.0,
            looping: false,
            mirrorsTravel: false,
            nativeFacingLeft: false
          ))
          usedChoreoLeadIn = true
        }
        if !usedChoreoLeadIn, let transition = state.transition {
          let resolvedSegs = transition.resolvedSegments
          if !resolvedSegs.isEmpty {
            let isInSequence = (activeSegment?.count ?? 0) > 1
            for (segOffset, segSpec) in resolvedSegs.enumerated() where !segSpec.isEmpty {
              let segMirrors = segSpec.mirrorsTravel || (pose.recipe.mirrorWithTravel == true && resolvedSegs.count == 1)
              let segNativeLeft = (pose.recipe.facing == .left)
                || (pose.recipe.facing == .front && (activeSegment?.nativeFacingLeft == true))
              let segLabel = segSpec.label.isEmpty ? "\(transition.fromIntent) → \(transition.toIntent)" : segSpec.label
              if let clipRel = segSpec.clipAsset, !clipRel.isEmpty,
                 let clip = resolveAnimatedClip(named: clipRel, baseDirectories: pose.assetBaseDirectories) {
                segments.append(FrameSegment(
                  label: segLabel,
                  source: .animatedClip(assetPath: clipRel, clip: clip, reversed: segSpec.reversed),
                  baseDirectories: pose.assetBaseDirectories,
                  fps: max(1.0, segSpec.frameRate),
                  looping: false,
                  mirrorsTravel: segMirrors,
                  nativeFacingLeft: segNativeLeft,
                  strideWidthRatio: segSpec.strideWidthRatio,
                  strideRampInStart: segSpec.strideRampInStart ?? 0.0,
                  strideRampInEnd: segSpec.strideRampInEnd ?? 0.0,
                  strideRampOutStart: segSpec.strideRampOutStart ?? 1.0,
                  strideRampOutEnd: segSpec.strideRampOutEnd ?? 1.0
                ))
              } else if !segSpec.frames.isEmpty {
                let start = (segOffset == 0 && isInSequence) ? (segSpec.frames.firstIndex(of: baseImageName) ?? 0) : 0
                let slice = Array(segSpec.frames[start...])
                if !slice.isEmpty {
                  segments.append(FrameSegment(
                    label: segLabel,
                    source: .paths(slice),
                    baseDirectories: pose.assetBaseDirectories,
                    fps: max(1.0, segSpec.frameRate),
                    looping: false,
                    mirrorsTravel: segMirrors,
                    nativeFacingLeft: segNativeLeft,
                    strideWidthRatio: segSpec.strideWidthRatio,
                    strideRampInStart: segSpec.strideRampInStart ?? 0.0,
                    strideRampInEnd: segSpec.strideRampInEnd ?? 0.0,
                    strideRampOutStart: segSpec.strideRampOutStart ?? 1.0,
                    strideRampOutEnd: segSpec.strideRampOutEnd ?? 1.0
                  ))
                }
              }
            }
            if transition.springImpulse > 0.01 {
              triggerJellyImpulse(strength: CGFloat(min(0.65, transition.springImpulse)))
            }
          }
        }

        // 2. Append target pose Animated WebP clip(s), legacy frame sequence, or static visual (lazy LRU decoded!)
        let poseClips = pose.recipe.resolvedClipAssets
        let poseFramePaths = pose.recipe.frameAssets ?? []
        if !poseClips.isEmpty {
          for (clipIdx, clipRel) in poseClips.enumerated() {
            if let clip = resolveAnimatedClip(named: clipRel, baseDirectories: pose.assetBaseDirectories) {
              let isFinalClip = (clipIdx == poseClips.count - 1)
              var patch: AnimatedWebPClip?
              if poseClips.count == 1, !pose.recipe.looping,
                 let variants = pose.recipe.clipVariantPatches, !variants.isEmpty {
                // Pick once per playback, including menu previews. Reapplying the same state keeps its cup.
                let ordinal = nextVariantByIntent[pose.resolvedIntent, default: 0] % (variants.count + 1)
                if ordinal > 0, let candidate = resolveAnimatedClip(named: variants[ordinal - 1],
                    baseDirectories: pose.assetBaseDirectories), candidate.canPatch(clip) {
                  patch = candidate
                }
                nextVariantByIntent[pose.resolvedIntent] = (ordinal + 1) % (variants.count + 1)
              }
              segments.append(FrameSegment(
                label: pose.resolvedIntent,
                source: .animatedClip(assetPath: clipRel, clip: clip, reversed: false),
                baseDirectories: pose.assetBaseDirectories,
                fps: max(1.0, pose.recipe.frameRate ?? 16.0),
                looping: isFinalClip && pose.recipe.looping,
                mirrorsTravel: pose.recipe.mirrorWithTravel == true,
                nativeFacingLeft: targetNativeLeft,
                strideWidthRatio: pose.recipe.strideWidthRatio,
                loopStartIndex: isFinalClip ? (pose.recipe.loopStartIndex ?? 0) : 0,
                variantPatch: patch
              ))
            }
          }
        } else if !poseFramePaths.isEmpty {
          segments.append(FrameSegment(
            label: pose.resolvedIntent,
            source: .paths(poseFramePaths),
            baseDirectories: pose.assetBaseDirectories,
            fps: max(1.0, pose.recipe.frameRate ?? 12.0),
            looping: pose.recipe.looping,
            mirrorsTravel: pose.recipe.mirrorWithTravel == true,
            nativeFacingLeft: targetNativeLeft,
            strideWidthRatio: pose.recipe.strideWidthRatio,
            loopStartIndex: pose.recipe.loopStartIndex ?? 0
          ))
        } else if let assetName = pose.recipe.visualAsset {
          segments.append(FrameSegment(
            label: pose.resolvedIntent,
            source: .paths([assetName]),
            baseDirectories: pose.assetBaseDirectories,
            fps: 12.0,
            looping: pose.recipe.looping,
            mirrorsTravel: pose.recipe.mirrorWithTravel == true,
            nativeFacingLeft: targetNativeLeft
          ))
        }

        let clipOpenMs = (CACurrentMediaTime() - clipOpenStart) * 1000.0
        if let first = segments.first, first.count > 0 {
          let wasPlayingMidClip = (activeSegment?.count ?? 0) > 1 && (
            (activeSegment?.looping == true) ||
            currentFrameIndex < (activeSegment?.count ?? 1) - 1 ||
            !segmentQueue.isEmpty
          )
          let hadJumpOverride = (jumpOverrideImage != nil)
          activeChoreography = nil
          choreographyCueFired = false
          choreographyHoldConsumed = false
          choreographyHoldRemaining = 0.0
          if let pending = pendingChoreography, pending.intentId != pose.resolvedIntent {
            pendingChoreography = nil
          }
          if let pendingMulti = pendingMultiStageChoreography, pendingMulti.intentId != pose.resolvedIntent {
            pendingMultiStageChoreography = nil
          }
          let choreoStartIdx = activatePendingChoreographyIfMatching(segment: first)
          let resume = (choreoStartIdx == 0) && continueCycle && segments.count == 1 && activeSegment?.count == first.count
          let elapsed: TimeInterval
          if choreoStartIdx > 0 {
            elapsed = Double(choreoStartIdx) / first.fps
          } else {
            elapsed = resume ? segmentElapsed * (activeSegment?.fps ?? first.fps) / first.fps : 0
          }
          let index = first.index(for: Int(elapsed * first.fps))
          let firstKey = first.cacheKey(at: index)
          let authoredZeroBlend = (currentFormManifest?.physicsParams["authoredFrameBlend"] ?? 1.0) < 0.005
          let hasAuthoredTransition = usedChoreoLeadIn || !(state.transition?.resolvedSegments.isEmpty ?? true)
          let isHiddenSidePeekEnter: Bool = {
            if case .animatedClip(let p, _, _) = first.source {
              return p.contains("t_hidden_to_peek")
            }
            return false
          }()
          let blendDuration: TimeInterval
          if isHiddenSidePeekEnter {
            // `t_hidden_to_peek` starts on a 100% transparent empty edge frame right after hiding behind the window ->
            // purge ANY lingering crossfade / outgoing layer so standing idle NEVER ghosts at the window edge!
            blendDuration = 0.0
            gpuCrossfade = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gpuOutgoingSpriteLayer.isHidden = true
            hideGPUOutgoingEyeSublayers()
            CATransaction.commit()
            lastSyncedWasLivingIdle = false
          } else if hadJumpOverride && (pose.resolvedIntent == "jump.land" || hasAuthoredTransition) {
            // Bit-exact landing handoff from jump_airborne_34[-1] -> jump_land_34[0] or pickup_fall[-1] -> t_fall_to_idle[0]
            blendDuration = 0.04
          } else if wasPlayingMidClip {
            // Smooth pure-GPU bridge whenever a running animation is interrupted mid-flight!
            blendDuration = max(0.11, state.transition?.blendDuration ?? 0.12)
          } else if authoredZeroBlend && hasAuthoredTransition {
            // Subtle 70ms GPU crossfade when departing living idle absorbs gaze/breathing/emotion differences with zero pupil flash!
            blendDuration = lastSyncedWasLivingIdle ? 0.07 : 0.0
          } else {
            blendDuration = max(0.08, state.transition?.blendDuration ?? 0.14)
          }
          let blendCurve = state.transition?.curve ?? "easeInOut"
          if let impulse = state.transition?.springImpulse, impulse > 0.01, (state.transition?.resolvedSegments.isEmpty ?? true) {
            triggerJellyImpulse(strength: CGFloat(min(0.45, impulse)))
          }
          // Capture outgoing visual BEFORE clearing jumpOverride or mutating activeSegment!
          let firstDecodeStart = CACurrentMediaTime()
          let firstImg = resolveFrameImage(in: first, at: index)
          let firstDecodeMs = (CACurrentMediaTime() - firstDecodeStart) * 1000.0
          let firstCacheHit = lastDecodeWasCacheHit
          if let firstImg {
            let firstCG = cgImageCache.object(forKey: firstKey as NSString)
              ?? firstImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
            if blendDuration >= 0.02 && canUseGPULayerFastPath && lastRenderedGPUCGImage != nil {
              beginGPUCrossfadeFromCurrentVisual(duration: blendDuration, incomingCGImage: firstCG)
            }
            jumpOverrideClipPath = nil
            jumpOverrideFrameIndex = -1
            jumpOverrideImage = nil
            jumpOverrideCGImage = nil
            activeSegment = first
            segmentQueue = Array(segments.dropFirst())
            segmentElapsed = elapsed
            currentFrameIndex = index
            lastReportedRemainingTransitionMs = -1
            notifyWindowLedgeSitBlendIfNeeded()
            transitionBaseSprite(
              to: firstImg,
              assetName: firstKey,
              blendDuration: (gpuCrossfade != nil) ? 0.0 : blendDuration,
              curve: blendCurve
            )
            // Warm lookahead frames of `first` AND opening frames of `segmentQueue.first` immediately off-main-thread!
            scheduleWebPLookaheadPrefetch(for: first, around: index, forceBoundaryWarm: true)
            startDanceAudioIfReady()
          } else {
            jumpOverrideClipPath = nil
            jumpOverrideFrameIndex = -1
            jumpOverrideImage = nil
            jumpOverrideCGImage = nil
            activeSegment = first
            segmentQueue = Array(segments.dropFirst())
            segmentElapsed = elapsed
            currentFrameIndex = index
            lastReportedRemainingTransitionMs = -1
            notifyWindowLedgeSitBlendIfNeeded()
          }
          let transitionTotalMs = (CACurrentMediaTime() - transitionStart) * 1000.0
          let firstClipLabel: String
          switch first.source {
          case .animatedClip(let p, _, _): firstClipLabel = (p as NSString).lastPathComponent
          case .paths(let ps): firstClipLabel = ps.first.map { ($0 as NSString).lastPathComponent } ?? first.label
          }
          PetPerfLogger.shared.recordTransitionHandoff(
            from: transitionFromIntent,
            to: pose.resolvedIntent,
            segmentCount: segments.count,
            firstClip: firstClipLabel,
            clipOpenMs: clipOpenMs,
            firstFrameDecodeMs: firstDecodeMs,
            firstFrameCacheHit: firstCacheHit,
            gpuSyncMs: 0,
            totalMs: transitionTotalMs
          )
        }
      }
    }

    let assetDirs = state.pose?.assetBaseDirectories ?? []
    if !assetDirs.isEmpty {
      livingAssetBaseDirectories = assetDirs
    }
    var resolvedAttachments: [String: NSImage] = [:]
    var resolvedIds: [String: String] = [:]
    for (slotId, itemIdOrAsset) in state.equippedAttachments {
      let spec = lookupAttachmentSpec(itemIdOrAsset)
      let assetToLoad = spec?.asset ?? itemIdOrAsset
      if let img = resolveSafeImage(named: assetToLoad, baseDirectories: assetDirs) {
        resolvedAttachments[slotId] = img
        resolvedIds[slotId] = itemIdOrAsset
      }
    }
    equippedAttachmentImages = resolvedAttachments
    equippedAttachmentIds = resolvedIds

    let nextBubble = state.bubble?.resolvedText
    if nextBubble != bubbleText {
      if (bubbleText == nil || bubbleText?.isEmpty == true) && !(nextBubble?.isEmpty ?? true) {
        bubbleAlpha = 0.0
      } else if nextBubble == nil || nextBubble?.isEmpty == true {
        bubbleAlpha = 0.0
      }
      bubbleText = nextBubble
    }

    let nextMotionIntent = state.motion?.resolvedIntent
    if isNewLiveRevision, let nextMotionIntent, nextMotionIntent != lastMotionIntent {
      triggerJellyImpulse(strength: 0.38)
    }
    lastMotionIntent = nextMotionIntent
    if state.stateRevision > 0 {
      lastAppliedRevision = state.stateRevision
    }

    if let audioURL = state.oneShotAudioURL, state.pose?.recipe.audioKey == nil {
      let channel = (pluginAudioOwner?(audioURL)).map { "plugin.\($0)" } ?? "fx"
      NativeAudioPlayer.shared.play(url: audioURL, channel: channel)
    }
    if !syncGPULayersIfEligible() {
      needsDisplay = true
    }
  }

  public func tick(dt: TimeInterval, blackboard: any ContextBlackboard) {
    // During single-window flight, CrossWindowLeapController drives 60fps animation directly
    if flightOverride != nil { return }
    let tickStart = CACurrentMediaTime()
    currentTickDecodeMs = 0
    currentTickSilhouetteMs = 0
    currentTickCursorMs = 0
    let prevFrameIdx = currentFrameIndex
    let prevSegLabel = activeSegment?.label
    var frameJump = 0
    var dirty = false
    let clampedDt = min(0.05, max(0.001, dt))

    // 0. Smooth bubble entrance fade (no harsh 1-frame bubble pop!)
    if let text = bubbleText, !text.isEmpty, bubbleAlpha < 0.999 {
      bubbleAlpha = min(1.0, bubbleAlpha + CGFloat(clampedDt) * 5.2)
      dirty = true
    }

    // 0.5 Advance smooth 60fps pure-GPU crossfade & CPU sprite morph (wall-clock synchronized with 60Hz jump/fall timers!)
    if var cf = gpuCrossfade {
      cf.elapsed = max(cf.elapsed + clampedDt, CACurrentMediaTime() - cf.startedAtMediaTime)
      if cf.elapsed >= cf.duration {
        gpuCrossfade = nil
      } else {
        gpuCrossfade = cf
      }
      dirty = true
    }
    if var morph = activeMorph {
      morph.elapsed += clampedDt
      if morph.elapsed >= morph.duration {
        activeMorph = nil
      } else {
        activeMorph = morph
      }
      dirty = true
    }

    // 1. Multi-segment transition + pose frame sequence playback
    if let seg = activeSegment {
      if seg.count > 1 || !segmentQueue.isEmpty {
        let isWalkLoop = seg.looping && (seg.strideWidthRatio ?? 0) > 0
        let hasActiveMultiStage = (activeMultiStageChoreography?.intentId == seg.label && !seg.looping)
        let speedMult: TimeInterval
        if isWalkLoop {
          speedMult = TimeInterval(max(0.5, min(2.0, locomotionSpeedMultiplier)))
        } else if hasActiveMultiStage {
          speedMult = max(0.35, min(3.0, currentMultiStageSpeedMultiplier))
        } else {
          speedMult = 1.0
        }
        let playbackDt = clampedDt * speedMult
        if choreographyHoldRemaining > 0 {
          choreographyHoldRemaining = max(0.0, choreographyHoldRemaining - clampedDt)
        } else if multiStageHoldRemaining > 0 {
          multiStageHoldRemaining = max(0.0, multiStageHoldRemaining - clampedDt)
          multiStageHoldElapsed += clampedDt
          // Subtle living micro-breathing during dramatic pose holds so peak frames feel alive, never frozen!
          let holdBreath = CGFloat(sin(multiStageHoldElapsed * 3.4)) * 0.012
          if abs(squashPos - holdBreath) > 0.001 && abs(squashVel) < 0.05 {
            squashPos = holdBreath
          }
          dirty = true
        } else if let playhead = danceAudioTime {
          // Sample the music clock directly, so a slow draw drops frames without losing the beat.
          segmentElapsed = playhead
        } else if let ratio = seg.strideWidthRatio, ratio.isFinite, ratio > 0, let img = baseImage, let advancePatrol {
          let rig = resolvedPoseRigCached(forAsset: baseImageName)
          let stride = computeCanonicalSpriteGeometry(for: img, rig: rig).width * CGFloat(ratio)
          if seg.looping {
            if stride > 0 {
              let stepDist = stride * seg.fps * playbackDt
              var moved = advancePatrol(travelSign * stepDist)
              if abs(moved) < 0.05 {
                // Smoothly bounce off desktop edge or waypoint without permanently overriding future patrolDirection!
                travelSign = -travelSign
                if manualTravelSign != nil {
                  manualTravelSign = travelSign
                }
                moved = advancePatrol(travelSign * stepDist)
              }
              segmentElapsed += max(abs(moved), stepDist * 0.15) / (stride * seg.fps)
            } else {
              segmentElapsed += playbackDt
            }
          } else {
            // Non-looping enter/exit walk transition: always advance true 60fps clip timeline AND glide
            // smoothly with the declarative Hermite stride envelope so feet NEVER march in place!
            let progress = Double(min(1.0, max(0.0, (segmentElapsed * seg.fps) / Double(max(1, seg.count - 1)))))
            let env = seg.strideEnvelopeMultiplier(atNormalizedProgress: progress)
            if stride > 0 && env > 0.001 {
              let stepDist = stride * seg.fps * playbackDt * CGFloat(env)
              let moved = advancePatrol(travelSign * stepDist)
              if abs(moved) < 0.05 && env > 0.45 {
                travelSign = -travelSign
                if manualTravelSign != nil {
                  manualTravelSign = travelSign
                }
                _ = advancePatrol(travelSign * stepDist)
              }
            }
            segmentElapsed += playbackDt
          }
        } else {
          // A muted/stopped track continues from the last rendered position.
          segmentElapsed += BasicDanceCatalog.performanceIDs.contains(seg.label) ? max(0, dt) : playbackDt
        }
        var rawIdx = Int(segmentElapsed * seg.fps)
        if let multi = activeMultiStageChoreography, !seg.looping, multi.intentId == seg.label {
          if let stageIdx = multi.stageIndex(forFrame: min(rawIdx, max(0, seg.count - 1))),
             multi.stages.indices.contains(stageIdx) {
            let stage = multi.stages[stageIdx]
            fireMultiStageEntryIfNeeded(frameIndex: min(rawIdx, max(0, seg.count - 1)))
            if stage.holdAtEndSeconds > 0,
               !multiStageConsumedHoldIndices.contains(stageIdx),
               rawIdx >= stage.endFrame {
              let clampedHoldIdx = min(max(0, stage.endFrame), max(0, seg.count - 1))
              multiStageConsumedHoldIndices.insert(stageIdx)
              multiStageHoldRemaining = stage.holdAtEndSeconds
              multiStageHoldElapsed = 0.0
              segmentElapsed = Double(clampedHoldIdx) / seg.fps
              rawIdx = clampedHoldIdx
            }
          }
        }
        if let choreo = activeChoreography, !seg.looping, choreo.intentId == seg.label {
          if !choreographyCueFired && rawIdx >= choreo.cueFrameIndex {
            choreographyCueFired = true
            let gen = activeTransitionGeneration
            let settledIntent = displayedIntent ?? seg.label
            lastReportedRemainingTransitionMs = 0
            onEnterTransitionCompleted?(gen, settledIntent)
            let cueCb = choreo.onCueReached
            cueCb?()
          }
          if !choreographyHoldConsumed && choreo.holdDuration > 0 && rawIdx >= choreo.holdFrameIndex {
            let clampedHoldIdx = min(max(0, choreo.holdFrameIndex), max(0, seg.count - 1))
            choreographyHoldConsumed = true
            choreographyHoldRemaining = choreo.holdDuration
            segmentElapsed = Double(clampedHoldIdx) / seg.fps
            rawIdx = clampedHoldIdx
          }
        }
        let authoredBlend = currentFormManifest?.physicsParams["authoredFrameBlend"]
        if !seg.looping && rawIdx >= seg.count {
          if !segmentQueue.isEmpty {
            let seamStart = CACurrentMediaTime()
            let overflow = min(1.0 / max(1.0, seg.fps), max(0.0, segmentElapsed - Double(seg.count) / max(1.0, seg.fps)))
            let nextSeg = segmentQueue.removeFirst()
            activeSegment = nextSeg
            let nextStartIdx = activatePendingChoreographyIfMatching(segment: nextSeg)
            segmentElapsed = (nextStartIdx > 0) ? (Double(nextStartIdx) / nextSeg.fps) : overflow
            currentFrameIndex = nextStartIdx
            notifyWindowLedgeSitBlendIfNeeded()
            let decStart = CACurrentMediaTime()
            var seamCacheHit = true
            if nextSeg.count > 0, let nextImg = resolveFrameImage(in: nextSeg, at: nextStartIdx) {
              seamCacheHit = lastDecodeWasCacheHit
              let nextKey = nextSeg.cacheKey(at: nextStartIdx)
              let segBlend = authoredBlend ?? min(0.11, max(0.055, 0.55 / max(4.0, nextSeg.fps)))
              transitionBaseSprite(to: nextImg, assetName: nextKey, blendDuration: segBlend, curve: "easeInOut")
            }
            let decMs = (CACurrentMediaTime() - decStart) * 1000.0
            let audioStart = CACurrentMediaTime()
            startDanceAudioIfReady()
            let audioMs = (CACurrentMediaTime() - audioStart) * 1000.0
            let seamTotalMs = (CACurrentMediaTime() - seamStart) * 1000.0
            let fromClipName: String = {
              if case .animatedClip(let p, _, _) = seg.source { return (p as NSString).lastPathComponent }
              return seg.label
            }()
            let toClipName: String = {
              if case .animatedClip(let p, _, _) = nextSeg.source { return (p as NSString).lastPathComponent }
              return nextSeg.label
            }()
            PetPerfLogger.shared.recordSegmentBoundary(
              fromClip: fromClipName,
              toClip: toClipName,
              frameIndex: nextStartIdx,
              decodeMs: decMs,
              cacheHit: seamCacheHit,
              audioMs: audioMs,
              totalMs: seamTotalMs
            )
            let awaitingChoreoCue = (activeChoreography != nil && !choreographyCueFired && (activeChoreography?.cueFrameIndex ?? 0) > nextStartIdx)
            if segmentQueue.isEmpty && !awaitingChoreoCue {
              lastReportedRemainingTransitionMs = 0
              let gen = activeTransitionGeneration
              let settledIntent = displayedIntent ?? nextSeg.label
              if settledIntent == "idle.front" {
                onExitTransitionCompleted?(gen, "idle.front")
              } else {
                onEnterTransitionCompleted?(gen, settledIntent)
              }
            } else {
              let rem = remainingTransitionMs
              lastReportedRemainingTransitionMs = rem
              onLifecycleTransitionProgress?(activeTransitionGeneration, rem)
            }
            dirty = true
          } else {
            if currentFrameIndex != seg.count - 1 {
              currentFrameIndex = seg.count - 1
              notifyWindowLedgeSitBlendIfNeeded()
              let lastKey = seg.cacheKey(at: currentFrameIndex)
              if let lastImg = resolveFrameImage(in: seg, at: currentFrameIndex) {
                let segBlend = authoredBlend ?? min(0.10, max(0.05, 0.45 / max(4.0, seg.fps)))
                transitionBaseSprite(to: lastImg, assetName: lastKey, blendDuration: segBlend, curve: "easeInOut")
              }
              dirty = true
            }
            if let finishedIntent = displayedIntent,
               notifiedOneShotSignature != lastPoseSignature {
              activeChoreography = nil
              choreographyHoldRemaining = 0.0
              clearMultiStageChoreography()
              stopDanceAudio()
              notifiedOneShotSignature = lastPoseSignature
              onOneShotSequenceFinished?(activeTransitionGeneration, finishedIntent)
            }
          }
        } else {
          let nextIdx = seg.index(for: rawIdx)
          if nextIdx != currentFrameIndex {
            currentFrameIndex = nextIdx
            if !seg.looping, let intent = displayedIntent {
              onOneShotFrameAdvanced?(activeTransitionGeneration, intent, nextIdx)
            }
            notifyWindowLedgeSitBlendIfNeeded()
            let nextKey = seg.cacheKey(at: nextIdx)
            if let nextImg = resolveFrameImage(in: seg, at: nextIdx) {
              let segBlend = authoredBlend ?? min(0.095, max(0.045, 0.45 / max(4.0, seg.fps)))
              transitionBaseSprite(to: nextImg, assetName: nextKey, blendDuration: segBlend, curve: "easeInOut")
            }
            let trackingTransition = !segmentQueue.isEmpty || (activeChoreography != nil && !choreographyCueFired)
            if trackingTransition {
              let rem = remainingTransitionMs
              if rem != lastReportedRemainingTransitionMs {
                lastReportedRemainingTransitionMs = rem
                onLifecycleTransitionProgress?(activeTransitionGeneration, rem)
              }
            }
            dirty = true
          }
        }
      }
    }

    // 2. Second-order damped harmonic jelly spring
    let isSpringActive = abs(squashPos) > 0.0015 || abs(squashVel) > 0.0015
    if isSpringActive {
      let dtCG = CGFloat(clampedDt)
      let stiffness: CGFloat = 270.0
      let damping: CGFloat = 15.0
      let accel = -stiffness * squashPos - damping * squashVel
      squashVel += accel * dtCG
      squashPos += squashVel * dtCG
      if abs(squashPos) < 0.0015 && abs(squashVel) < 0.004 {
        squashPos = 0
        squashVel = 0
      }
      dirty = true
    }

    // 2.25 Smooth Buffer drag-approach posture lean interpolation
    if abs(bufferApproachTargetLeanRad - bufferApproachLeanRad) > 0.0006 {
      bufferApproachLeanRad += (bufferApproachTargetLeanRad - bufferApproachLeanRad) * min(1.0, CGFloat(clampedDt) * 10.0)
      if abs(bufferApproachTargetLeanRad - bufferApproachLeanRad) <= 0.0006 {
        bufferApproachLeanRad = bufferApproachTargetLeanRad
      }
      dirty = true
    }

    // 2.2 Pure-GPU hover-rub warmup signifier decay & warm-amber mote drift (zero trig!)
    if abs(rubWarmupLeanRad) > 0.0008 || rubWarmupLidDroop > 0.004 || !gpuRubMotes.isEmpty {
      let leanDecay = CGFloat(exp(-clampedDt / 0.24))
      let lidDecay = CGFloat(exp(-clampedDt / 0.30))
      rubWarmupLeanRad *= leanDecay
      rubWarmupLidDroop *= lidDecay
      if abs(rubWarmupLeanRad) < 0.0008 { rubWarmupLeanRad = 0.0 }
      if rubWarmupLidDroop < 0.004 { rubWarmupLidDroop = 0.0 }
      let dtCG = CGFloat(clampedDt)
      let drag = CGFloat(exp(-clampedDt * 2.8))
      var i = gpuRubMotes.count - 1
      var removedAnyMote = false
      while i >= 0 {
        gpuRubMotes[i].age += clampedDt
        if gpuRubMotes[i].age >= gpuRubMotes[i].lifetime {
          if !removedAnyMote {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            removedAnyMote = true
          }
          gpuRubMotes[i].layer.removeFromSuperlayer()
          gpuRubMotes.remove(at: i)
        } else {
          gpuRubMotes[i].vx *= drag
          gpuRubMotes[i].vy *= drag
          gpuRubMotes[i].x += gpuRubMotes[i].vx * dtCG
          gpuRubMotes[i].y += gpuRubMotes[i].vy * dtCG
        }
        i -= 1
      }
      if removedAnyMote {
        CATransaction.commit()
      }
      dirty = true
    }

    // 2.5 L1 ContextBlackboard -> 2.5D Live Cursor-Tracking Eyes + INFP Shy Gaze Aversion/Peek-Back + 60fps 3D Green Eyelid Blink
    let livingActive = isLivingIdleActive
    if livingActive {
      if idleReturnSoftLockRemaining > 0.001 {
        let prevLock = idleReturnSoftLockRemaining
        idleReturnSoftLockRemaining = max(0.0, prevLock - clampedDt)
        if idleReturnSoftLockRemaining <= 0.001 && livingEmotionKey != "calm" {
          let calmAsset = livingIdle?.resolvedPlateAsset(forEmotion: "calm", preferEyeless: true).asset
          let targetAsset = livingIdle?.resolvedPlateAsset(forEmotion: livingEmotionKey, preferEyeless: true).asset
          if calmAsset != targetAsset {
            beginGPUCrossfadeFromCurrentVisual(duration: 0.16)
          }
          dirty = true
        }
      }
      if idleGazeRampProgress < 0.999 {
        idleGazeRampProgress = min(1.0, idleGazeRampProgress + CGFloat(clampedDt) / 0.40)
        dirty = true
      }
    }
    if shyGazeCooldown > 0 {
      shyGazeCooldown = max(0.0, shyGazeCooldown - clampedDt)
    }
    if shouldDrawLiveEyes || livingActive {
      let rawX = CGFloat(blackboard.value(for: gazeXBlackboardKey)?.doubleValue ?? 0.0)
      let rawY = CGFloat(blackboard.value(for: gazeYBlackboardKey)?.doubleValue ?? 0.0)
      let isHoveredNow = isPointerInsidePet || (blackboard.value(for: hoveredBlackboardKey)?.boolValue ?? false)
      if abs(rawX - lastRawGazeX) > 0.008 || abs(rawY - lastRawGazeY) > 0.008 {
        lastRawGazeX = rawX
        lastRawGazeY = rawY
        gazeIdleSeconds = 0.0
      } else {
        gazeIdleSeconds += clampedDt
      }

      // Authentic INFP Naiwa micro-interaction:
      // On gentle hover -> brief shy gaze aversion & soft upper-lid droop ("不喜欢我的可以划走了...") ->
      // if cursor stays kindly nearby -> cautious slow peek-back & clear trusting vivid green gaze!
      let allowShyGaze = livingActive && effectiveLivingEmotionKey == "calm" && idleReturnSoftLockRemaining <= 0.001 && !didDrag && !isLiftedState
      var targetShyLid: CGFloat = 0.0
      var targetShyLean: CGFloat = 0.0
      var shyOverrideTarget: (x: CGFloat, y: CGFloat, speed: CGFloat)? = nil
      if !allowShyGaze {
        shyGazePhase = .normal
      } else {
        switch shyGazePhase {
        case .normal:
          if isHoveredNow && shyGazeCooldown <= 0 {
            shyGazePhase = .noticeHover(elapsed: 0)
          }
        case .noticeHover(let el):
          if !isHoveredNow {
            shyGazePhase = .normal
          } else if el + clampedDt >= 0.16 {
            let side: CGFloat = (rawX >= 0) ? -1.0 : 1.0
            shyGazePhase = .shyAvert(elapsed: 0, duration: 0.92, side: side)
            // Soft involuntary micro-blink as eyes shyly dart away
            if case .open = livingBlinkState {
              livingBlinkState = .blinking(elapsed: 0, duration: 0.16, willDoubleBlink: false)
            }
          } else {
            shyGazePhase = .noticeHover(elapsed: el + clampedDt)
          }
        case .shyAvert(let el, let dur, let side):
          let nextEl = el + clampedDt
          if !isHoveredNow {
            shyGazePhase = .normal
            shyGazeCooldown = 8.0
          } else if nextEl >= dur {
            shyGazePhase = .peekBack(elapsed: 0, duration: 0.68, side: side)
          } else {
            shyGazePhase = .shyAvert(elapsed: nextEl, duration: dur, side: side)
            shyOverrideTarget = (x: side * 0.80, y: -0.28, speed: 12.0)
            targetShyLid = 0.21
            targetShyLean = -side * 0.022
          }
        case .peekBack(let el, let dur, let side):
          let nextEl = el + clampedDt
          if !isHoveredNow {
            shyGazePhase = .normal
            shyGazeCooldown = 12.0
          } else if nextEl >= dur {
            shyGazePhase = .trustingHold
          } else {
            shyGazePhase = .peekBack(elapsed: nextEl, duration: dur, side: side)
            let p = CGFloat(nextEl / dur)
            let smooth = p * p * (3.0 - 2.0 * p)
            let px = (side * 0.80) * (1.0 - smooth) + rawX * smooth
            let py = (-0.28) * (1.0 - smooth) + rawY * smooth
            shyOverrideTarget = (x: px, y: py, speed: 7.5)
            targetShyLid = 0.21 * (1.0 - smooth)
            targetShyLean = (-side * 0.022) * (1.0 - smooth)
          }
        case .trustingHold:
          if !isHoveredNow {
            shyGazePhase = .normal
            shyGazeCooldown = 12.0
          }
        }
      }

      let lidLerp = min(1.0, CGFloat(clampedDt) * 11.0)
      if abs(targetShyLid - shyLidDroop) > 0.002 {
        shyLidDroop += (targetShyLid - shyLidDroop) * lidLerp
        dirty = true
      }
      let targetEmotionLid = livingActive ? targetEmotionRestingLidDroop : 0.0
      if abs(targetEmotionLid - emotionRestingLidDroop) > 0.002 {
        emotionRestingLidDroop += (targetEmotionLid - emotionRestingLidDroop) * min(1.0, CGFloat(clampedDt) * 8.5)
        dirty = true
      }
      if abs(targetShyLean - shyLeanRad) > 0.0005 {
        shyLeanRad += (targetShyLean - shyLeanRad) * lidLerp
        dirty = true
      }

      // 2.6 Expressive 60Hz Chat-Thinking Choreography (pondering eye-darts + curiosity head-tilt + subtle squint)
      let targetThinkIntensity: CGFloat = (isThinkingActive && !isLiftedState && !didDrag) ? 1.0 : 0.0
      if abs(targetThinkIntensity - thinkingIntensity) > 0.002 || isThinkingActive {
        let rate: CGFloat = isThinkingActive ? 7.5 : 10.5
        thinkingIntensity += (targetThinkIntensity - thinkingIntensity) * min(1.0, CGFloat(clampedDt) * rate)
        if thinkingIntensity < 0.002 && !isThinkingActive {
          thinkingIntensity = 0.0
        }
        dirty = true
      }

      var thinkingOverrideTarget: (x: CGFloat, y: CGFloat, speed: CGFloat)? = nil
      var targetThinkLean: CGFloat = 0.0
      var targetThinkLid: CGFloat = 0.0
      if thinkingIntensity > 0.01 {
        thinkingElapsed += clampedDt
        let cycle = thinkingElapsed.truncatingRemainder(dividingBy: 4.8)
        let rawThinkX: CGFloat
        let rawThinkY: CGFloat
        let rawLean: CGFloat
        let rawLid: CGFloat
        if cycle < 1.35 {
          // Beat A: gaze up-left + curious right head tilt ("hmm let me think...")
          rawThinkX = -0.80
          rawThinkY = 0.78
          rawLean = 0.078
          rawLid = 0.19
        } else if cycle < 2.65 {
          // Beat B: shift gaze up-right + flip curiosity tilt ("wait, or maybe...")
          rawThinkX = 0.74
          rawThinkY = 0.84
          rawLean = -0.074
          rawLid = 0.23
        } else if cycle < 3.35 {
          // Beat C: brief shy peek at user ("are you still watching me think?")
          rawThinkX = 0.04
          rawThinkY = -0.14
          rawLean = -0.022
          rawLid = 0.06
          if isThinkingActive && thinkingElapsed >= thinkingNextBlinkAt {
            thinkingNextBlinkAt = thinkingElapsed + 4.8
            if case .open = livingBlinkState {
              livingBlinkState = .blinking(elapsed: 0, duration: 0.15, willDoubleBlink: true)
            }
          }
        } else {
          // Beat D: drift back upward in deeper pondering
          rawThinkX = -0.62
          rawThinkY = 0.72
          rawLean = 0.062
          rawLid = 0.21
        }
        thinkingOverrideTarget = (x: rawThinkX, y: rawThinkY, speed: 6.8)
        targetThinkLean = rawLean * thinkingIntensity
        targetThinkLid = rawLid * thinkingIntensity
        dirty = true
      }
      let thinkSmooth = min(1.0, CGFloat(clampedDt) * 6.5)
      if abs(targetThinkLean - thinkingLeanRad) > 0.0004 {
        thinkingLeanRad += (targetThinkLean - thinkingLeanRad) * thinkSmooth
        dirty = true
      }
      if abs(targetThinkLid - thinkingLidDroop) > 0.002 {
        thinkingLidDroop += (targetThinkLid - thinkingLidDroop) * thinkSmooth
        dirty = true
      }

      let targetX: CGFloat
      let targetY: CGFloat
      let eyeFollowSpeed: CGFloat
      if let ov = thinkingOverrideTarget, thinkingIntensity > 0.15 {
        targetX = ov.x
        targetY = ov.y
        eyeFollowSpeed = ov.speed
      } else if let ov = shyOverrideTarget {
        targetX = ov.x * idleGazeRampProgress
        targetY = ov.y * idleGazeRampProgress
        eyeFollowSpeed = ov.speed
      } else {
        let wanderBlend = CGFloat(max(0.0, min(1.0, (gazeIdleSeconds - 2.8) / 1.6)))
        let wanderX = CGFloat(sin(idlePhase * 0.24) * 0.44 + sin(idlePhase * 0.11 + 1.3) * 0.18)
        let wanderY = CGFloat(sin(idlePhase * 0.17 + 0.6) * 0.22 + 0.06)
        targetX = (rawX * (1.0 - wanderBlend) + wanderX * wanderBlend) * idleGazeRampProgress
        targetY = (rawY * (1.0 - wanderBlend) + wanderY * wanderBlend) * idleGazeRampProgress
        eyeFollowSpeed = 14.0
      }
      let eyeFollow = min(1.0, CGFloat(clampedDt) * eyeFollowSpeed)
      if abs(targetX - lookX) > 0.001 || abs(targetY - lookY) > 0.001 {
        lookX += (targetX - lookX) * eyeFollow
        lookY += (targetY - lookY) * eyeFollow
        dirty = true
      }

      if livingActive, let spec = livingIdle {
        // Asymmetric 60fps 3D green-eyelid blink envelope (170ms: 29% fast close / 21% hold / 50% soft open + 28% double-blink)
        if !allowsLivingBlinkForCurrentEmotion {
          if isLivingBlinking || livingBlinkLidProgress > 0.001 {
            livingBlinkState = .open(remaining: TimeInterval.random(in: spec.blinkMinIntervalSeconds...spec.blinkMaxIntervalSeconds))
            livingBlinkLidProgress = 0.0
            dirty = true
          }
        } else {
          switch livingBlinkState {
          case .open(let rem):
            if livingBlinkLidProgress > 0.001 {
              livingBlinkLidProgress = 0.0
              dirty = true
            }
            let nextRem = rem - clampedDt
            if nextRem <= 0 {
              let isDrowsy = (livingEmotionKey == "drowsy")
              let dur = isDrowsy ? min(0.28, max(0.17, spec.blinkHoldSeconds * 1.6)) : max(0.15, spec.blinkHoldSeconds)
              let willDouble = !isDrowsy && (Double.random(in: 0.0...1.0) < spec.doubleBlinkChance)
              livingBlinkState = .blinking(elapsed: 0.0, duration: dur, willDoubleBlink: willDouble)
              dirty = true
            } else {
              livingBlinkState = .open(remaining: nextRem)
            }
          case .blinking(let el, let dur, let willDouble):
            let nextEl = el + clampedDt
            if nextEl >= dur {
              livingBlinkLidProgress = 0.0
              if willDouble {
                livingBlinkState = .doubleGap(remaining: 0.115)
              } else {
                let lo = livingEmotionKey == "drowsy" ? max(1.8, spec.blinkMinIntervalSeconds * 0.78) : spec.blinkMinIntervalSeconds
                let hi = livingEmotionKey == "drowsy" ? max(lo + 0.4, spec.blinkMaxIntervalSeconds * 0.75) : spec.blinkMaxIntervalSeconds
                livingBlinkState = .open(remaining: TimeInterval.random(in: lo...hi))
              }
            } else {
              let u = nextEl / max(0.05, dur)
              let lid: Double
              if u < 0.29 {
                let t = u / 0.29
                lid = t * t  // crisp fast close
              } else if u < 0.50 {
                lid = 1.0    // brief natural closed hold
              } else {
                let t = (u - 0.50) / 0.50
                lid = 1.0 - (1.0 - pow(1.0 - t, 2.2))  // gentle organic soft open
              }
              livingBlinkLidProgress = CGFloat(max(0.0, min(1.0, lid)))
              livingBlinkState = .blinking(elapsed: nextEl, duration: dur, willDoubleBlink: willDouble)
            }
            dirty = true
          case .doubleGap(let rem):
            livingBlinkLidProgress = 0.0
            let nextRem = rem - clampedDt
            if nextRem <= 0 {
              livingBlinkState = .blinking(elapsed: 0.0, duration: max(0.14, spec.blinkHoldSeconds * 0.88), willDoubleBlink: false)
              dirty = true
            } else {
              livingBlinkState = .doubleGap(remaining: nextRem)
            }
          }
        }
      } else if shouldDrawLiveEyes {
        if isBlinking {
          blinkElapsed += clampedDt
          let blinkDur: TimeInterval = 0.16
          if blinkElapsed >= blinkDur {
            isBlinking = false
            blinkProgress = 0.0
            blinkElapsed = 0.0
            nextBlinkIn = TimeInterval.random(in: 2.8...5.2)
          } else {
            blinkProgress = CGFloat(sin((blinkElapsed / blinkDur) * .pi))
          }
          dirty = true
        } else {
          nextBlinkIn -= clampedDt
          if nextBlinkIn <= 0 {
            isBlinking = true
            blinkElapsed = 0.0
            blinkProgress = 0.05
            dirty = true
          }
        }
      }
    }

    // 2.6 L1 ContextBlackboard -> Damped Pendulum Drag Swing (uses precomputed keys -> zero string allocs!)
    let lifted = blackboard.value(for: liftedBlackboardKey)?.boolValue ?? false
    let dragVx = CGFloat(blackboard.value(for: dragVxBlackboardKey)?.doubleValue ?? 0.0)
    if lifted && abs(dragVx) > 15 { travelSign = dragVx < 0 ? -1 : 1 }
    if lifted != isLiftedState {
      isLiftedState = lifted
      dirty = true
    }
    let visualLifted = isLiftedVisualPose
    if visualLifted || abs(pendulumAngle) > 0.0015 || abs(pendulumVelocity) > 0.003 {
      let dtCG = CGFloat(clampedDt)
      let targetAngle: CGFloat
      if lifted {
        // Negative angle swings the bottom opposite drag velocity (natural inertia lag!)
        targetAngle = max(-0.46, min(0.46, -dragVx * 0.00048))
      } else if visualLifted {
        // Suspended actors respond to drag velocity with damped pendulum motion.
        targetAngle = CGFloat(sin(idlePhase * 1.35)) * 0.055
      } else {
        targetAngle = 0.0
      }
      let stiffness: CGFloat = visualLifted ? 155.0 : 210.0
      let damping: CGFloat = visualLifted ? 12.5 : 16.0
      let accel = stiffness * (targetAngle - pendulumAngle) - damping * pendulumVelocity
      pendulumVelocity += accel * dtCG
      pendulumAngle += pendulumVelocity * dtCG
      if !visualLifted && abs(pendulumAngle) < 0.0015 && abs(pendulumVelocity) < 0.003 {
        pendulumAngle = 0
        pendulumVelocity = 0
      }
      dirty = true
    }

    // 2.7 Parabolic Joy Hop vertical lift arc (keeps ground contact shadow anchored on floor!)
    let targetHopLift: CGFloat
    if isJoyHopIntent, let seg = activeSegment, seg.count >= 4 {
      let totalDur = Double(seg.count) / max(1.0, seg.fps)
      let u = max(0.0, min(1.0, segmentElapsed / max(0.1, totalDur)))
      if u >= 0.25 && u < 0.58 {
        targetHopLift = CGFloat(sin(((u - 0.25) / 0.33) * .pi)) * 26.0
      } else if u >= 0.58 && u < 0.84 {
        targetHopLift = CGFloat(sin(((u - 0.58) / 0.26) * .pi)) * 13.0
      } else {
        targetHopLift = 0.0
      }
    } else if visualLifted && !lifted {
      targetHopLift = 12.0
    } else {
      targetHopLift = 0.0
    }
    if abs(targetHopLift - hopLiftOffset) > 0.05 {
      hopLiftOffset += (targetHopLift - hopLiftOffset) * min(1.0, CGFloat(clampedDt) * 18.0)
      if abs(targetHopLift - hopLiftOffset) <= 0.05 { hopLiftOffset = targetHopLift }
      dirty = true
    }

    // 2.8 Celebration confetti sparks & cozy sleep Zzz particles
    if !sparkParticles.isEmpty {
      let dtCG = CGFloat(clampedDt)
      for i in sparkParticles.indices.reversed() {
        sparkParticles[i].life += clampedDt
        if sparkParticles[i].life >= sparkParticles[i].maxLife {
          sparkParticles.remove(at: i)
          continue
        }
        sparkParticles[i].x += sparkParticles[i].vx * dtCG
        sparkParticles[i].y += sparkParticles[i].vy * dtCG
        sparkParticles[i].vx *= 0.94
        sparkParticles[i].vy -= 210.0 * dtCG
      }
      dirty = true
    }
    if showsSleepZzz {
      sleepZzzSpawnAccum += clampedDt
      if sleepZzzSpawnAccum >= 1.15 {
        sleepZzzSpawnAccum = 0.0
        let canonicalH = bounds.height * renderedHeightRatio
        let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
        sleepZzzParticles.append(SleepZzzParticle(
          x: bounds.midX + canonicalH * 0.20,
          y: groundY + canonicalH * 0.68,
          life: 0,
          maxLife: 2.1,
          fontSize: CGFloat.random(in: 11.0...15.0)
        ))
      }
    }
    if !sleepZzzParticles.isEmpty {
      let dtCG = CGFloat(clampedDt)
      for i in sleepZzzParticles.indices.reversed() {
        sleepZzzParticles[i].life += clampedDt
        if sleepZzzParticles[i].life >= sleepZzzParticles[i].maxLife {
          sleepZzzParticles.remove(at: i)
          continue
        }
        sleepZzzParticles[i].y += 20.0 * dtCG
        sleepZzzParticles[i].x += CGFloat(sin(sleepZzzParticles[i].life * 3.5)) * 10.0 * dtCG
      }
      dirty = true
    }

    // 3.0 Pure-GPU 3D-orbiting sculpted matte-clay dizzy stars (60Hz orbit during crash.dizzy enter/loop/exit)
    if isDizzyStarVisualActive {
      dizzyStarPhase += clampedDt * 0.78
      if dizzyStarPhase > 100.0 {
        dizzyStarPhase -= floor(dizzyStarPhase)
      }
      dirty = true
    } else if hasDizzyStarCrownSeed {
      hasDizzyStarCrownSeed = false
      dizzyStarPhase = 0.0
      dirty = true
    }

    // 3.1 Pure-GPU 60fps Blender Cycles Black-Hole Vortex overlay (Buffer Charge swallow / spit)
    if let vortexClip = bufferVortexClip {
      bufferVortexElapsed += clampedDt
      let targetFrame = Int(floor(bufferVortexElapsed * 60.0))
      if targetFrame >= vortexClip.frameCount {
        stopBufferBlackHoleVortex()
      } else if targetFrame != bufferVortexFrameIndex {
        renderBufferBlackHoleVortexFrame(targetFrame, clip: vortexClip)
      }
    }

    // 3. Continuous Living Idle breathing layer (SKIPPED during authored video sequences & 60Hz jump/fall overrides!)
    if baseImage != nil && !authoredSequence && jumpOverrideImage == nil {
      let basePeriod: Double
      if let spec = livingIdle, isLivingIdleActive {
        basePeriod = (livingEmotionKey == "drowsy") ? (spec.breathPeriodSeconds * 1.32) : spec.breathPeriodSeconds
      } else {
        basePeriod = 3.2
      }
      idlePhase += clampedDt * (2.0 * .pi / max(1.2, basePeriod))
      if idlePhase > 200.0 * .pi {
        idlePhase.formTruncatingRemainder(dividingBy: 4.0 * .pi)
      }
      idleRedrawAccum += clampedDt
      // Adaptive low-power GPU cadence: 30Hz while gazing/blinking/transitioning, 12Hz calm breathing when stationary!
      let isCalmLowPower = isCalmStationaryIdleForLowPower
      if isCalmLowPower {
        calmIdleSeconds += clampedDt
        if !hasPrunedTransientCachesThisIdle && calmIdleSeconds >= 5.0 {
          hasPrunedTransientCachesThisIdle = true
          pruneTransientVideoFrameCaches()
        }
      } else {
        calmIdleSeconds = 0.0
        hasPrunedTransientCachesThisIdle = false
      }
      let highMotionLiving = !isCalmLowPower
      let targetRate = isLivingIdleActive
        ? (currentFormManifest?.physicsParams["idleFrameRate"] ?? (highMotionLiving ? 30.0 : 12.0))
        : (currentFormManifest?.physicsParams["idleFrameRate"] ?? 24.0)
      if idleRedrawAccum >= 1.0 / max(1.0, min(60.0, targetRate)) {
        idleRedrawAccum = 0
        dirty = true
      }
    } else {
      calmIdleSeconds = 0.0
      hasPrunedTransientCachesThisIdle = false
    }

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
      if !syncGPULayersIfEligible() {
        needsDisplay = true
      }
      gpuSyncMs = (CACurrentMediaTime() - gpuStart) * 1000.0
    }
    if let seg = activeSegment, seg.label == prevSegLabel, seg.count > 1 {
      let delta = currentFrameIndex - prevFrameIdx
      if delta > 1 {
        frameJump = delta
      }
    }
    let totalMs = (CACurrentMediaTime() - tickStart) * 1000.0
    let clipLabel: String
    if let seg = activeSegment {
      if case .animatedClip(let p, _, _) = seg.source {
        clipLabel = (p as NSString).lastPathComponent
      } else {
        clipLabel = seg.label
      }
    } else {
      clipLabel = isLivingIdleActive ? "living_idle" : baseImageName
    }
    PetPerfLogger.shared.recordFrameTick(
      totalMs: totalMs,
      advanceMs: advanceMs,
      decodeMs: currentTickDecodeMs,
      gpuSyncMs: gpuSyncMs,
      silhouetteMs: currentTickSilhouetteMs,
      cursorMs: currentTickCursorMs,
      intent: displayedIntent ?? "idle.front",
      clip: clipLabel,
      frameIndex: currentFrameIndex,
      frameJump: frameJump,
      cadenceHz: reportedStageCadenceHz
    )
  }

  private func resolvedPoseRigCached(forAsset asset: String) -> PoseRigSpec? {
    guard let form = currentFormManifest else { return nil }
    let key = "\(form.formId)|\(asset)"
    if key == cachedPoseRigKey {
      return cachedPoseRigValue
    }
    let resolved = form.resolvedPoseRig(forAsset: asset)
    cachedPoseRigKey = key
    cachedPoseRigValue = resolved
    return resolved
  }

  /// Compact O(1) per-pixel alpha mask extracted once per rendered sprite frame so hit-testing,
  /// click-through, and cursor rects hug Naiwa's exact visible pixels across every pose & scale.
  private final class SpriteAlphaSilhouette {
    static let hitAlphaThreshold: UInt8 = 24
    static let maxMaskDim: Int = 80

    let width: Int
    let height: Int
    let alphaBytes: [UInt8]
    /// Bottom-up normalized opaque bounding box (`u ∈ [0,1]`, `v ∈ [0,1]`).
    let normalizedOpaqueBounds: CGRect
    /// Up to 10 horizontal scanline strips in bottom-up normalized sprite coordinates hugging opaque pixels.
    let normalizedCursorBands: [CGRect]

    init?(cgImage: CGImage) {
      let srcW = max(1, cgImage.width)
      let srcH = max(1, cgImage.height)
      let maxSide = max(srcW, srcH)
      let scale = min(1.0, Double(Self.maxMaskDim) / Double(maxSide))
      let w = max(1, Int(round(Double(srcW) * scale)))
      let h = max(1, Int(round(Double(srcH) * scale)))

      var rgba = [UInt8](repeating: 0, count: w * h * 4)
      let drew: Bool = rgba.withUnsafeMutableBytes { rawBuf in
        guard let basePtr = rawBuf.baseAddress,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: basePtr,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
          return false
        }
        ctx.interpolationQuality = .none
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
      }
      guard drew else { return nil }

      var bytes = [UInt8](repeating: 0, count: w * h)
      var minX = w
      var maxX = -1
      var minRow = h
      var maxRow = -1
      let threshold = Self.hitAlphaThreshold
      rgba.withUnsafeBufferPointer { rgbaBuf in
        bytes.withUnsafeMutableBufferPointer { alphaBuf in
          guard let src = rgbaBuf.baseAddress, let dst = alphaBuf.baseAddress else { return }
          for row in 0..<h {
            let rowOffset = row * w
            for col in 0..<w {
              let idx = rowOffset + col
              let a = src[(idx << 2) + 3]
              dst[idx] = a
              if a >= threshold {
                if col < minX { minX = col }
                if col > maxX { maxX = col }
                if row < minRow { minRow = row }
                if row > maxRow { maxRow = row }
              }
            }
          }
        }
      }

      self.width = w
      self.height = h
      self.alphaBytes = bytes

      if maxX >= minX && maxRow >= minRow {
        let wf = CGFloat(w)
        let hf = CGFloat(h)
        let u0 = CGFloat(minX) / wf
        let u1 = CGFloat(maxX + 1) / wf
        let v0 = 1.0 - CGFloat(maxRow + 1) / hf
        let v1 = 1.0 - CGFloat(minRow) / hf
        self.normalizedOpaqueBounds = CGRect(x: u0, y: v0, width: max(0, u1 - u0), height: max(0, v1 - v0))

        let spanRows = max(1, maxRow - minRow + 1)
        let bandCount = min(10, spanRows)
        var bands: [CGRect] = []
        bands.reserveCapacity(bandCount)
        for b in 0..<bandCount {
          let r0 = minRow + (b * spanRows) / bandCount
          let r1 = min(maxRow, minRow + ((b + 1) * spanRows) / bandCount - 1)
          guard r1 >= r0 else { continue }
          var bMinX = w
          var bMaxX = -1
          for row in r0...r1 {
            let rowOffset = row * w
            for col in 0..<w where bytes[rowOffset + col] >= Self.hitAlphaThreshold {
              if col < bMinX { bMinX = col }
              if col > bMaxX { bMaxX = col }
            }
          }
          if bMaxX >= bMinX {
            let bu0 = CGFloat(bMinX) / wf
            let bu1 = CGFloat(bMaxX + 1) / wf
            let bv0 = 1.0 - CGFloat(r1 + 1) / hf
            let bv1 = 1.0 - CGFloat(r0) / hf
            bands.append(CGRect(x: bu0, y: bv0, width: max(0, bu1 - bu0), height: max(0, bv1 - bv0)))
          }
        }
        self.normalizedCursorBands = bands
      } else {
        self.normalizedOpaqueBounds = .zero
        self.normalizedCursorBands = []
      }
    }

    func containsOpaque(u: CGFloat, v: CGFloat, edgeTolerancePx: Int = 1) -> Bool {
      guard u >= -0.02, u <= 1.02, v >= -0.02, v <= 1.02 else { return false }
      let px = Int(floor(u * CGFloat(width)))
      let py = Int(floor((1.0 - v) * CGFloat(height)))
      if px >= 0 && px < width && py >= 0 && py < height {
        if alphaBytes[py * width + px] >= Self.hitAlphaThreshold {
          return true
        }
      }
      guard edgeTolerancePx > 0 else { return false }
      let offsets: [(Int, Int)] = [(-1, 0), (1, 0), (0, -1), (0, 1)]
      for (dx, dy) in offsets {
        let nx = px + dx * edgeTolerancePx
        let ny = py + dy * edgeTolerancePx
        if nx >= 0 && nx < width && ny >= 0 && ny < height {
          if alphaBytes[ny * width + nx] >= Self.hitAlphaThreshold {
            return true
          }
        }
      }
      return false
    }
  }

  private struct SpriteHitPlacement {
    let cgImage: CGImage
    let frameKey: String
    let spriteBounds: CGRect
    let anchorPoint: CGPoint
    let position: CGPoint
    let scaleX: CGFloat
    let scaleY: CGFloat
    let rotation: CGFloat
  }

  private func resolveSpriteSilhouette(for cgImage: CGImage, frameKey: String) -> SpriteAlphaSilhouette? {
    if let cachedCG = cachedActiveSilhouetteCG, cachedCG === cgImage, let cached = cachedActiveSilhouette {
      return cached
    }
    let cacheKeyStr = frameKey.isEmpty ? nil : "\(frameKey)|\(cgImage.width)x\(cgImage.height)"
    if let cacheKeyStr, let cached = silhouetteCache.object(forKey: cacheKeyStr as NSString) {
      cachedActiveSilhouetteCG = cgImage
      cachedActiveSilhouette = cached
      return cached
    }
    // During rapid 60fps clip playback, reuse the active clip's silhouette for up to 100ms (~6 frames)
    // so hovering over an animated character never rasterizes 60 CGContexts/sec on MainActor!
    let clipPrefix = frameKey.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
    let now = CACurrentMediaTime()
    if (authoredSequence || jumpOverrideImage != nil),
       !clipPrefix.isEmpty,
       clipPrefix == cachedActiveSilhouetteClipPrefix,
       let cached = cachedActiveSilhouette,
       (now - cachedActiveSilhouetteBuiltAt) < 0.10 {
      cachedActiveSilhouetteCG = cgImage
      return cached
    }
    let t0 = CACurrentMediaTime()
    guard let built = SpriteAlphaSilhouette(cgImage: cgImage) else { return nil }
    let ms = (CACurrentMediaTime() - t0) * 1000.0
    currentTickSilhouetteMs += ms
    PetPerfLogger.shared.recordSilhouetteBuild(
      frameKey: frameKey.isEmpty ? "anon" : frameKey,
      ms: ms,
      dim: max(built.width, built.height),
      cacheSize: silhouetteCache.countLimit
    )
    if let cacheKeyStr {
      silhouetteCache.setObject(built, forKey: cacheKeyStr as NSString)
    }
    cachedActiveSilhouetteCG = cgImage
    cachedActiveSilhouette = built
    cachedActiveSilhouetteClipPrefix = clipPrefix
    cachedActiveSilhouetteBuiltAt = now
    return built
  }

  private func currentSpriteHitPlacement() -> SpriteHitPlacement? {
    guard bounds.width > 1, bounds.height > 1 else { return nil }
    if isUsingGPULayerPath,
       let cg = lastRenderedGPUCGImage,
       lastRenderedGPUBounds.width > 1,
       lastRenderedGPUBounds.height > 1,
       abs(lastRenderedGPUViewBounds.width - bounds.width) < 0.5,
       abs(lastRenderedGPUViewBounds.height - bounds.height) < 0.5 {
      return SpriteHitPlacement(
        cgImage: cg,
        frameKey: lastRenderedGPUFrameKey,
        spriteBounds: lastRenderedGPUBounds,
        anchorPoint: lastRenderedGPUAnchorPoint,
        position: lastRenderedGPUPosition,
        scaleX: lastRenderedGPUScaleX,
        scaleY: lastRenderedGPUScaleY,
        rotation: lastRenderedGPURotation
      )
    }

    let hasJumpOverride = (jumpOverrideImage != nil && jumpOverrideCGImage != nil)
    let living = hasJumpOverride ? nil : resolveActiveLivingVisual()
    guard let img = jumpOverrideImage ?? living?.image ?? baseImage,
          let cg = jumpOverrideCGImage ?? living?.cgImage ?? baseCGImage ?? img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return nil
    }
    let toRig = hasJumpOverride ? nil : resolvedPoseRigCached(forAsset: baseImageName)
    let toGeom = computeCanonicalSpriteGeometry(for: img, rig: toRig)
    guard toGeom.width > 1, toGeom.height > 1 else { return nil }

    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let visualLifted = isLiftedVisualPose
    let anchorYNormalized: CGFloat
    let anchorPosY: CGFloat
    let rotation: CGFloat
    if visualLifted || abs(pendulumAngle) > 0.002 {
      let pivotLocalY = canonicalH * 0.88
      anchorYNormalized = (pivotLocalY + toGeom.baselineLift) / max(1.0, toGeom.height)
      anchorPosY = groundY + hopLiftOffset + pivotLocalY
      rotation = pendulumAngle
    } else {
      anchorYNormalized = toGeom.baselineLift / max(1.0, toGeom.height)
      anchorPosY = groundY + hopLiftOffset
      rotation = jumpTiltRad
    }
    let frameKey: String
    if hasJumpOverride {
      frameKey = "jump|\(jumpOverrideClipPath ?? "")#\(jumpOverrideFrameIndex)"
    } else if let living {
      frameKey = "living|\(living.assetPath)"
    } else if let seg = activeSegment {
      frameKey = "seg|\(seg.cacheKey(at: currentFrameIndex))"
    } else {
      frameKey = "base|\(baseImageName)"
    }
    return SpriteHitPlacement(
      cgImage: cg,
      frameKey: frameKey,
      spriteBounds: CGRect(x: 0, y: 0, width: toGeom.width, height: toGeom.height),
      anchorPoint: CGPoint(x: 0.5, y: anchorYNormalized),
      position: CGPoint(x: bounds.midX, y: anchorPosY),
      scaleX: mirrorSign,
      scaleY: 1.0,
      rotation: rotation
    )
  }

  private func spriteLocalUV(for localPoint: NSPoint, placement: SpriteHitPlacement) -> (u: CGFloat, v: CGFloat)? {
    let w = placement.spriteBounds.width
    let h = placement.spriteBounds.height
    guard w > 1, h > 1, abs(placement.scaleX) > 0.01, abs(placement.scaleY) > 0.01 else { return nil }
    let tx = localPoint.x - placement.position.x
    let ty = localPoint.y - placement.position.y
    let rx: CGFloat
    let ry: CGFloat
    if abs(placement.rotation) > 0.0005 {
      let c = cos(placement.rotation)
      let s = sin(placement.rotation)
      rx = tx * c + ty * s
      ry = -tx * s + ty * c
    } else {
      rx = tx
      ry = ty
    }
    let lx = rx / placement.scaleX + placement.anchorPoint.x * w
    let ly = ry / placement.scaleY + placement.anchorPoint.y * h
    return (lx / w, ly / h)
  }

  private func viewRect(forNormalizedSpriteRect normRect: CGRect, placement: SpriteHitPlacement) -> CGRect {
    guard !normRect.isEmpty else { return .zero }
    let w = placement.spriteBounds.width
    let h = placement.spriteBounds.height
    let c = cos(placement.rotation)
    let s = sin(placement.rotation)
    let corners: [(CGFloat, CGFloat)] = [
      (normRect.minX, normRect.minY),
      (normRect.maxX, normRect.minY),
      (normRect.minX, normRect.maxY),
      (normRect.maxX, normRect.maxY),
    ]
    var minX = CGFloat.greatestFiniteMagnitude
    var maxX = -CGFloat.greatestFiniteMagnitude
    var minY = CGFloat.greatestFiniteMagnitude
    var maxY = -CGFloat.greatestFiniteMagnitude
    for (u, v) in corners {
      let dx = (u - placement.anchorPoint.x) * w * placement.scaleX
      let dy = (v - placement.anchorPoint.y) * h * placement.scaleY
      let vx = placement.position.x + dx * c - dy * s
      let vy = placement.position.y + dx * s + dy * c
      if vx < minX { minX = vx }
      if vx > maxX { maxX = vx }
      if vy < minY { minY = vy }
      if vy > maxY { maxY = vy }
    }
    let raw = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    let hitClip = CGRect(
      x: minimumHitX,
      y: minimumHitY,
      width: max(0, bounds.width - minimumHitX),
      height: max(0, bounds.height - minimumHitY)
    )
    let clipped = raw.intersection(bounds).intersection(hitClip)
    return clipped.isNull ? .zero : clipped
  }

  private func fallbackSilhouetteBoundingRect() -> CGRect {
    guard bounds.width > 1, bounds.height > 1 else { return .zero }
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let params = currentFormManifest?.physicsParams ?? [:]
    let spriteH = canonicalH * CGFloat(params["growthScale"] ?? 1.0) / CGFloat(max(0.1, params["canvasOccupancy"] ?? 1.0))
    let spriteW = spriteH
    let baselineLift = spriteH * CGFloat(params["canonicalBaselineY"] ?? 0.05729)
    let spriteMinX = bounds.midX - spriteW * 0.5
    let spriteMinY = groundY + hopLiftOffset - baselineLift
    let raw = CGRect(
      x: spriteMinX + spriteW * 0.26,
      y: spriteMinY + spriteH * 0.05,
      width: spriteW * 0.48,
      height: spriteH * 0.85
    )
    let hitClip = CGRect(
      x: minimumHitX,
      y: minimumHitY,
      width: max(0, bounds.width - minimumHitX),
      height: max(0, bounds.height - minimumHitY)
    )
    let clipped = raw.intersection(bounds).intersection(hitClip)
    return clipped.isNull ? .zero : clipped
  }

  private func currentSilhouetteViewGeometry() -> (boundingRect: CGRect, cursorBands: [CGRect]) {
    if let placement = currentSpriteHitPlacement(),
       let silhouette = resolveSpriteSilhouette(for: placement.cgImage, frameKey: placement.frameKey),
       !silhouette.normalizedOpaqueBounds.isEmpty {
      let bbox = viewRect(forNormalizedSpriteRect: silhouette.normalizedOpaqueBounds, placement: placement)
      let bands = silhouette.normalizedCursorBands.compactMap { normBand -> CGRect? in
        let r = viewRect(forNormalizedSpriteRect: normBand, placement: placement).integral
        return (r.width >= 2 && r.height >= 2) ? r : nil
      }
      return (bbox, bands.isEmpty && !bbox.isEmpty ? [bbox.integral] : bands)
    }
    let fallback = fallbackSilhouetteBoundingRect().integral
    return (fallback, fallback.isEmpty ? [] : [fallback])
  }

  /// Tight view-local bounding rect of Naiwa's actual visible silhouette pixels (used for drop-approach & tracking).
  public var currentInteractiveSilhouetteBoundingRect: CGRect {
    currentSilhouetteViewGeometry().boundingRect
  }

  /// Tight scanline cursor rects currently registered for Naiwa's visible silhouette (exposed for deterministic unit tests).
  public var currentSilhouetteCursorBandsForTesting: [CGRect] {
    currentSilhouetteViewGeometry().cursorBands
  }

  /// True while the pointer is hovered over Naiwa, actively dragging, or holding a non-arrow pet cursor.
  public var hasActiveHoverOrDragState: Bool {
    isPointerInsidePet || didDrag || lastCursorVisualState != nil
  }

  /// Pixel-exact silhouette hit-testing in panel local space:
  /// Samples the actual rendered sprite `CGImage`'s alpha channel through the live transform (`scale`, `mirror`, `rotation`,
  /// `anchor`) with ~1-2pt edge forgiveness so transparent air beside Naiwa passes clicks straight through to the desktop!
  /// Falls back to a tight anatomical pear silhouette only when no sprite `CGImage` has been loaded yet.
  public func bodyZone(at localPoint: NSPoint) -> PetBodyZone? {
    guard bounds.width > 1, bounds.height > 1 else { return nil }
    if localPoint.x < minimumHitX || localPoint.y < minimumHitY { return nil }
    if let occ = windowOcclusionScreenRect, let win = window {
      let screenPt = NSPoint(x: win.frame.origin.x + localPoint.x, y: win.frame.origin.y + localPoint.y)
      if occ.contains(screenPt) { return nil }
    }

    if let placement = currentSpriteHitPlacement(),
       let silhouette = resolveSpriteSilhouette(for: placement.cgImage, frameKey: placement.frameKey) {
      guard let (u, v) = spriteLocalUV(for: localPoint, placement: placement) else { return nil }
      guard silhouette.containsOpaque(u: u, v: v, edgeTolerancePx: 1) else { return nil }
      if displayedIntent == "peek.edge" {
        return v >= 0.55 ? .head : .belly
      }
      return v >= 0.60 ? .head : .belly
    }

    // Tight anatomical fallback (only used before any sprite CGImage is loaded, e.g., bare headless unit tests)
    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset
    let params = currentFormManifest?.physicsParams ?? [:]
    let spriteH = canonicalH * CGFloat(params["growthScale"] ?? 1.0) / CGFloat(max(0.1, params["canvasOccupancy"] ?? 1.0))
    let spriteW = spriteH
    let baselineLift = spriteH * CGFloat(params["canonicalBaselineY"] ?? 0.05729)
    let spriteMinX = bounds.midX - spriteW * 0.5
    let spriteMinY = groundY + hopLiftOffset - baselineLift

    let u = (localPoint.x - spriteMinX) / max(1.0, spriteW)
    let v = (localPoint.y - spriteMinY) / max(1.0, spriteH)

    if displayedIntent == "peek.edge" {
      guard v >= 0.18, v <= 0.82 else { return nil }
      let minU: CGFloat = (mirrorSign >= 0) ? 0.41 : 0.18
      let maxU: CGFloat = (mirrorSign >= 0) ? 0.82 : 0.59
      guard u >= minU, u <= maxU else { return nil }
      return v >= 0.55 ? .head : .belly
    }

    let seated = (displayedIntent == "sit.ledge")
    let minV: CGFloat = seated ? 0.018 : 0.055
    let maxV: CGFloat = seated ? 0.875 : 0.895
    guard v >= minV, v <= maxV else { return nil }

    let centerU: CGFloat = seated ? 0.48 : 0.50
    let dx = abs(u - centerU)
    if v >= 0.60 {
      let t = min(1.0, max(0.0, (v - 0.60) / max(0.01, maxV - 0.60)))
      let halfW = 0.21 - t * 0.11 // tight pear head: 0.21 at shoulders -> 0.10 at crown
      return dx <= halfW ? .head : nil
    }
    if v < 0.32 {
      let halfW: CGFloat = seated ? 0.16 : 0.17
      return dx <= halfW ? .belly : nil
    }
    let halfW: CGFloat = seated ? 0.20 : 0.24
    return dx <= halfW ? .belly : nil
  }

  public func hitTest(localPoint: CorePoint, for actorId: String) -> String? {
    guard actorId == self.actorId else { return nil }
    let pt = NSPoint(x: localPoint.x, y: localPoint.y)
    if pt.x < minimumHitX || pt.y < minimumHitY { return nil }
    if let occ = windowOcclusionScreenRect, let win = window {
      let screenPt = NSPoint(x: win.frame.origin.x + pt.x, y: win.frame.origin.y + pt.y)
      if occ.contains(screenPt) { return nil }
    }
    if showsLeftQuickAdd && quickAddAlpha > 0.1 && leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(pt) {
      return "control.leftQuickAdd"
    }
    if let zone = bodyZone(at: pt) {
      return "body.\(zone.rawValue)"
    }
    return nil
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
    if hitTest(localPoint: CorePoint(x: local.x, y: local.y), for: actorId) != nil {
      return self
    }
    return nil
  }

  /// True if `localPoint` hits a visible quick-add button or choice button (excludes main body silhouette).
  func hasNonBodyInteractiveHit(at localPoint: NSPoint) -> Bool {
    if localPoint.x < minimumHitX || localPoint.y < minimumHitY { return false }
    for btn in choiceButtons where btn.frame.contains(localPoint) {
      return true
    }
    if showsLeftQuickAdd && quickAddAlpha > 0.1 && leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(localPoint) {
      return true
    }
    return false
  }

  /// True if `localPoint` hits Naiwa's visible pixel silhouette, visible quick-add control, or choice buttons.
  public func hasInteractiveHit(at localPoint: NSPoint) -> Bool {
    for btn in choiceButtons where btn.frame.contains(localPoint) {
      return true
    }
    return hitTest(localPoint: CorePoint(x: localPoint.x, y: localPoint.y), for: actorId) != nil
  }

  func refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: Bool = false) {
    let now = CACurrentMediaTime()
    let intentNow = displayedIntent ?? "idle.front"
    if !force {
      let intentSettledChanged = (intentNow != lastSilhouetteRefreshIntent) && !authoredSequence
      let needsSeed = lastSilhouetteTrackingRect.isEmpty
      if !needsSeed && !intentSettledChanged {
        // Never rebuild silhouettes, NSTrackingArea, or WindowServer cursor rects at 30–60Hz!
        guard (now - lastSilhouetteRefreshWallTime) >= 0.22 else { return }
        if !isPointerInsidePet && !didDrag {
          if let win = window {
            let mouse = NSEvent.mouseLocation
            guard win.frame.insetBy(dx: -48, dy: -48).contains(mouse) else { return }
          } else {
            return
          }
        }
      }
    }
    let curStart = CACurrentMediaTime()
    let geom = currentSilhouetteViewGeometry()
    let quickAddVisible = showsLeftQuickAdd && quickAddAlpha > 0.15
    let targetRect = geom.boundingRect.insetBy(dx: -2, dy: -2).intersection(bounds).integral
    let delta: CGFloat = lastSilhouetteTrackingRect.isEmpty
      ? (targetRect.isEmpty ? 0 : 999)
      : max(
          max(abs(targetRect.minX - lastSilhouetteTrackingRect.minX), abs(targetRect.maxX - lastSilhouetteTrackingRect.maxX)),
          max(abs(targetRect.minY - lastSilhouetteTrackingRect.minY), abs(targetRect.maxY - lastSilhouetteTrackingRect.maxY))
        )
    let sig = "\(Int(round(targetRect.minX / 4)))|\(Int(round(targetRect.minY / 4)))|\(Int(round(targetRect.width / 4)))|\(Int(round(targetRect.height / 4)))|\(quickAddVisible ? 1 : 0)|\(didDrag ? 1 : 0)|\(geom.cursorBands.count)"
    lastSilhouetteRefreshWallTime = now
    lastSilhouetteRefreshIntent = intentNow
    guard force || delta >= 4.0 || sig != lastSilhouetteCursorBandSignature else { return }
    lastSilhouetteTrackingRect = targetRect
    lastSilhouetteCursorBandSignature = sig
    updateTrackingAreas()
    window?.invalidateCursorRects(for: self)
    let curMs = (CACurrentMediaTime() - curStart) * 1000.0
    currentTickCursorMs += curMs
    PetPerfLogger.shared.recordCursorRectInvalidation(
      reason: force ? "force" : "silhouette_shift",
      bandCount: geom.cursorBands.count,
      ms: curMs
    )
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for old in customTrackingAreas {
      removeTrackingArea(old)
    }
    customTrackingAreas.removeAll()
    // Scope NSTrackingArea strictly to Naiwa's tight visible silhouette (OMIT `.inVisibleRect`, which
    // otherwise expands tracking across the entire 392x392 transparent panel and fires `cursorUpdate`
    // in empty air 100pt away from Naiwa!).
    let silRect: CGRect
    if !lastSilhouetteTrackingRect.isEmpty && bounds.intersects(lastSilhouetteTrackingRect) {
      silRect = lastSilhouetteTrackingRect.intersection(bounds).integral
    } else {
      silRect = currentSilhouetteViewGeometry().boundingRect.insetBy(dx: -2, dy: -2).intersection(bounds).integral
    }
    let trackRect = (silRect.width >= 4 && silRect.height >= 4) ? silRect : bounds
    let bodyArea = NSTrackingArea(
      rect: trackRect,
      options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(bodyArea)
    customTrackingAreas.append(bodyArea)

    if showsLeftQuickAdd && quickAddAlpha > 0.15 {
      let quickRect = leftQuickAddRect.insetBy(dx: -5, dy: -5).intersection(bounds).integral
      if quickRect.width >= 4 && quickRect.height >= 4 {
        let quickArea = NSTrackingArea(
          rect: quickRect,
          options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways],
          owner: self,
          userInfo: nil
        )
        addTrackingArea(quickArea)
        customTrackingAreas.append(quickArea)
      }
    }
  }

  public var isActivelyDragging: Bool { didDrag }
  public var isPointerPressActive: Bool { didDrag || pressedValidBodyHit || pressedQuickAdd }

  /// Reinforces the sculpted hand cursor immediately on window-delivered pointer/cursor events.
  func reinforceCursorForWindowEvent(_ event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    applyClayCursor(for: local, forceSet: true)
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
    if didDrag {
      petRubRecognizer.noteLiftDragStarted()
      let changed = (lastCursorVisualState != .grab)
      lastCursorVisualState = .grab
      if changed {
        activeGrabCursor.set()
        window?.invalidateCursorRects(for: self)
      }
      return true
    }
    if isMouseButtonPressed {
      // Axiom 1: Passive hover rubbing requires NO mouse button pressed (ignores drags in other apps / held presses).
      samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: true, now: now)
      return false
    }
    guard isInsideWindow else {
      samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: false, now: now)
      if isPointerInsidePet || lastCursorVisualState != nil {
        isPointerInsidePet = false
        if let prev = lastCursorVisualState, prev != .arrow {
          NSCursor.arrow.set()
        }
        lastCursorVisualState = nil
      }
      return false
    }
    if showsLeftQuickAdd && quickAddAlpha > 0.15 && leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(localPoint) {
      samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: false, now: now)
      let entered = !isPointerInsidePet || lastCursorVisualState != .quickAdd
      isPointerInsidePet = true
      lastCursorVisualState = .quickAdd
      if entered {
        NSCursor.pointingHand.set()
        window?.invalidateCursorRects(for: self)
      }
      return true
    }
    let resolvedZone: PetBodyZone?
    if let precomputedZone {
      resolvedZone = precomputedZone
    } else {
      resolvedZone = bodyZone(at: localPoint)
    }
    if let zone = resolvedZone {
      let seated = (displayedIntent == "sit.ledge")
      let targetState: CursorVisualState = (customTouchCursor != nil) ? .customTouch : .zone(zone, seated)
      let targetCursor: NSCursor = customTouchCursor ?? PetCursorKit.cursor(for: zone, isSeated: seated)
      let entered = !isPointerInsidePet || lastCursorVisualState != targetState
      isPointerInsidePet = true
      lastCursorVisualState = targetState
      if entered {
        targetCursor.set()
        refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: true)
      }
      // Axiom 1: Back-and-forth gentle rubbing works smoothly across the ENTIRE pet body silhouette!
      samplePetRubMotion(localPoint: localPoint, insideBody: true, isMouseButtonPressed: false, now: now)
      return true
    }
    samplePetRubMotion(localPoint: localPoint, insideBody: false, isMouseButtonPressed: false, now: now)
    if isPointerInsidePet || lastCursorVisualState != nil {
      isPointerInsidePet = false
      if let prev = lastCursorVisualState, prev != .arrow {
        NSCursor.arrow.set()
      }
      lastCursorVisualState = nil
    }
    return false
  }

  public override func resetCursorRects() {
    // Register tight horizontal scanline cursor rects tracing Naiwa's exact visible alpha silhouette
    // so macOS WindowServer reliably switches to our sculpted hand cursor right at Naiwa's body contour!
    discardCursorRects()
    let targetCursor = didDrag ? activeGrabCursor : activeTouchCursor
    let bands = currentSilhouetteViewGeometry().cursorBands
    for band in bands where band.width >= 2 && band.height >= 2 {
      addCursorRect(band, cursor: targetCursor)
    }
    if showsLeftQuickAdd && quickAddAlpha > 0.15 {
      let quickRect = leftQuickAddRect.insetBy(dx: -4, dy: -4).intersection(bounds).integral
      if quickRect.width >= 2 && quickRect.height >= 2 {
        addCursorRect(quickRect, cursor: .pointingHand)
      }
    }
  }

  public override func cursorUpdate(with event: NSEvent) {
    applyClayCursor(for: convert(event.locationInWindow, from: nil), forceSet: true)
  }

  public override func mouseEntered(with event: NSEvent) {
    applyClayCursor(for: convert(event.locationInWindow, from: nil), forceSet: true)
  }

  public override func mouseMoved(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    applyClayCursor(for: local, forceSet: false)
    if !didDrag {
      let pressed = (NSEvent.pressedMouseButtons != 0)
      samplePetRubMotion(localPoint: local, insideBody: bodyZone(at: local) != nil, isMouseButtonPressed: pressed)
    }
  }

  public override func mouseExited(with event: NSEvent) {
    isPointerInsidePet = false
    if !didDrag {
      if let prev = lastCursorVisualState, prev != .arrow {
        NSCursor.arrow.set()
      }
      lastCursorVisualState = nil
    }
  }

  private func applyClayCursor(for localPoint: NSPoint, forceSet: Bool) {
    if didDrag {
      isPointerInsidePet = true
      if forceSet || lastCursorVisualState != .grab {
        lastCursorVisualState = .grab
        activeGrabCursor.set()
      }
      return
    }
    if showsLeftQuickAdd && quickAddAlpha > 0.15 && leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(localPoint) {
      isPointerInsidePet = true
      if forceSet || lastCursorVisualState != .quickAdd {
        lastCursorVisualState = .quickAdd
        NSCursor.pointingHand.set()
      }
      return
    }
    if let zone = bodyZone(at: localPoint) {
      isPointerInsidePet = true
      let targetState: CursorVisualState
      let targetCursor: NSCursor
      if let customTouchCursor {
        targetState = .customTouch
        targetCursor = customTouchCursor
      } else {
        let seated = (displayedIntent == "sit.ledge")
        targetState = .zone(zone, seated)
        targetCursor = PetCursorKit.cursor(for: zone, isSeated: seated)
      }
      if forceSet || lastCursorVisualState != targetState {
        lastCursorVisualState = targetState
        targetCursor.set()
      }
      return
    }
    isPointerInsidePet = false
    if let prev = lastCursorVisualState, prev != .arrow {
      NSCursor.arrow.set()
    }
    lastCursorVisualState = nil
  }

  /// Locks the absolute grab anchor directly to Naiwa's top-center scruff (used when peeling off a window edge)
  /// so rapid trackpad shakes NEVER accumulate cursor-to-pet drift!
  public func lockGrabAnchorToScruff() {
    grabOffsetInPanel = NSPoint(x: bounds.width * 0.5, y: bounds.height * 0.76)
  }

  public override func mouseDown(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    if showsLeftQuickAdd && quickAddAlpha > 0.2 && leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(local) {
      pressedQuickAdd = true
      pressedValidBodyHit = false
      return
    }
    pressedQuickAdd = false
    guard let zone = bodyZone(at: local) else {
      pressedValidBodyHit = false
      return
    }
    pressedValidBodyHit = true
    pressedBodyZone = zone
    petRubRecognizer.notePointerClick(at: CACurrentMediaTime())
    didDrag = false
    mouseDownScreen = NSEvent.mouseLocation
    if let win = window {
      grabOffsetInPanel = NSPoint(
        x: mouseDownScreen.x - win.frame.minX,
        y: mouseDownScreen.y - win.frame.minY
      )
    }
    // Keep the current body-zone cursor crisp on click; switch to grab fist only once drag crosses 6pt!
    applyClayCursor(for: local, forceSet: false)
  }

  public override func mouseDragged(with event: NSEvent) {
    if pressedQuickAdd || !pressedValidBodyHit || !allowsDragPickup { return }
    let cur = NSEvent.mouseLocation
    let dx = cur.x - mouseDownScreen.x
    let dy = cur.y - mouseDownScreen.y
    if !didDrag && hypot(dx, dy) > 6.0 {
      didDrag = true
      petRubRecognizer.noteLiftDragStarted()
      lastCursorVisualState = .grab
      activeGrabCursor.set()
      window?.invalidateCursorRects(for: self)
      onDragStart?(cur)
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
      if bodyZone(at: local) != nil {
        applyClayCursor(for: local, forceSet: true)
      } else {
        isPointerInsidePet = false
        NSCursor.arrow.set()
        lastCursorVisualState = nil
      }
      onDragEnded?(NSEvent.mouseLocation)
      return
    }
    if bodyZone(at: local) != nil {
      applyClayCursor(for: local, forceSet: true)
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
    guard hitTest(localPoint: CorePoint(x: local.x, y: local.y), for: actorId) != nil else { return }
    onRightClick?(event)
  }

  // MARK: - Persistent Real Desktop Drag-and-Drop Feed (NSDraggingDestination)

  public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }

  public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let operation = bufferDropOperation(sender)
    onExternalDropHoverChanged?(!operation.isEmpty)
    return operation
  }

  public override func draggingExited(_ sender: NSDraggingInfo?) {
    onExternalDropHoverChanged?(false)
  }

  public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    onExternalDropHoverChanged?(false)
    let operation = bufferDropOperation(sender)
    if operation == .move, let source = sender.draggingSource as? NativeBufferDragHandleNSView {
      return source.confirmDropOnPet()
    }
    guard operation == .copy else { return false }
    let pb = sender.draggingPasteboard
    let (fileURLs, imageData) = BufferChargeCapabilityModule.pasteboardFilesAndImage(pb)
    let rawText = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = rawText?.isEmpty == false ? rawText : pb.string(forType: .URL)
    let screenPoint = window?.convertPoint(toScreen: sender.draggingLocation) ?? NSEvent.mouseLocation
    return onExternalDropReceived?(text, fileURLs, imageData, screenPoint) ?? false
  }

  private func bufferDropOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
    let local = convert(sender.draggingLocation, from: nil)
    guard acceptsExternalDropFeed, hitTest(localPoint: CorePoint(x: local.x, y: local.y), for: actorId) != nil else {
      return []
    }
    if DeliveryEngine.shared.isInternalDragActive {
      return acceptsInternalBufferCards && sender.draggingSource is NativeBufferDragHandleNSView ? .move : []
    }
    return hasFeedablePasteboardContent(sender.draggingPasteboard) ? .copy : []
  }

  private func hasFeedablePasteboardContent(_ pb: NSPasteboard) -> Bool {
    if let types = pb.types {
      if types.contains(.fileURL) || types.contains(.URL) || types.contains(.string) || types.contains(.png) || types.contains(.tiff) {
        return true
      }
    }
    return false
  }

  private var lastLoggedDrawSig: String = ""

  private(set) var flightDrawCount = 0

  public override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    // Pure GPU CoreAnimation fast path: backing store stays empty transparent, zero CPU rasterization!
    if isUsingGPULayerPath && canUseGPULayerFastPath {
      return
    }
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }

    let winAlpha = window?.alphaValue ?? -1
    let winVisible = window?.isVisible ?? false
    let winOrigin = window?.frame.origin ?? .zero
    let modeLabel = flightOverride.map { "flight:\($0.imageLabel)" } ?? "idle:\(lastPoseSignature)"
    let drawSig = "\(modeLabel)|\(baseImage != nil || flightOverride?.image != nil)|\(bubbleText ?? "nil")|\(String(format: "%.2f", winAlpha))|\(winVisible)|\(String(format: "%.1f", quickAddAlpha))|\(Int(winOrigin.x)),\(Int(winOrigin.y))"
    if drawSig != lastLoggedDrawSig {
      lastLoggedDrawSig = drawSig
      TransitionDiagnostics.shared.log(
        "petView.draw",
        "actor=\(actorId) mode=\(modeLabel) bubble=\(bubbleText ?? "nil") winAlpha=\(String(format: "%.2f", winAlpha)) vis=\(winVisible) plusA=\(String(format: "%.2f", quickAddAlpha)) origin=(\(String(format: "%.1f", winOrigin.x)),\(String(format: "%.1f", winOrigin.y))) squash=\(String(format: "%.3f", squashPos)) idle=\(String(format: "%.3f", idlePhase))"
      )
    }

    // 0. Single-window 60fps cross-window flight pose override (exact same anchor & shadow as normal mode!)
    if let flight = flightOverride, let img = flight.image {
      flightDrawCount += 1
      let aspect = img.size.width / max(1.0, img.size.height)
      let baseH = flight.targetHeight
      let baseW = baseH * aspect
      let baseBottomY = bounds.midY - baseH / 2 + baseVerticalOffset + flightCenterOffset

      ctx.saveGState()
      ctx.translateBy(x: bounds.midX, y: baseBottomY)
      ctx.rotate(by: flight.rotationRad)
      ctx.scaleBy(x: flight.horizontalFlip * flight.scaleX, y: flight.scaleY)
      // Skip expensive per-frame CPU Gaussian blur shadow on 24/60fps authored sequences & livingIdle packs (matches GPU fast path!)
      if !authoredSequence && livingIdle == nil {
        ctx.setShadow(
          offset: Self.ambientShadowOffset,
          blur: Self.ambientShadowBlur,
          color: NSColor.black.withAlphaComponent(Self.ambientShadowAlpha).cgColor
        )
      }
      img.draw(
        in: NSRect(x: -baseW / 2, y: 0, width: baseW, height: baseH),
        from: .zero,
        operation: .sourceOver,
        fraction: 1.0
      )
      ctx.restoreGState()

      if !pendingDrawCommitCallbacks.isEmpty {
        DispatchQueue.main.async { [weak self] in
          self?.drainDrawCommitCallbacks()
        }
      }
      return
    }

    // 1. Base actor visual (canonical physical height normalization + 60fps crossfade morph + live eyes + wearables)
    let hasJumpOverride = (jumpOverrideImage != nil)
    let livingFallback = hasJumpOverride ? nil : resolveActiveLivingVisual()
    if let img = jumpOverrideImage ?? livingFallback?.image ?? baseImage {
      let toRig = hasJumpOverride ? nil : currentFormManifest?.resolvedPoseRig(forAsset: baseImageName)
      let toGeom = computeCanonicalSpriteGeometry(for: img, rig: toRig)

      // Living Idle subtle breathing & micro weight sway + cozy deep sleep breathing + gaze-coupled curiosity lean
      let visualLifted = isLiftedVisualPose
      let breathAmp: CGFloat = isSleepingRestPose ? 0.030 : 0.018
      let breathSpeed: Double = isSleepingRestPose ? 0.62 : 1.0
      let breathFactor: CGFloat = (authoredSequence || hasJumpOverride) ? 0 : (visualLifted ? 0.25 : 1.0)
      let breathY = CGFloat(sin(idlePhase * breathSpeed)) * breathAmp * breathFactor
      let breathX = -breathY * 0.55
      let gazeLean = (!hasJumpOverride && shouldDrawLiveEyes) ? (-lookX * 0.024) : 0.0
      let swayRad: CGFloat
      if visualLifted || authoredSequence || hasJumpOverride {
        swayRad = 0.0
      } else if isSleepingRestPose {
        swayRad = CGFloat(sin(idlePhase * 0.30)) * 0.015
      } else {
        swayRad = CGFloat(sin(idlePhase * 0.5)) * 0.009 + gazeLean
      }

      let squash = ((authoredSequence || hasJumpOverride) && !isSpringActiveForDraw) ? 0 : squashPos
      let effJumpScaleX: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleX - 1.0) * 0.22) : jumpScaleX
      let effJumpScaleY: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleY - 1.0) * 0.22) : jumpScaleY
      let scaleX = mirrorSign * max(0.75, (1.0 + squash * 0.24 + breathX) * effJumpScaleX)
      let scaleY = max(0.75, (1.0 - squash * 0.24 + breathY) * effJumpScaleY)

      // Fixed canonical physical ground plane shared across EVERY pose & EVERY stage!
      let canonicalH = bounds.height * renderedHeightRatio
      let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset

      // Grounded elliptical desk contact shadow (stays anchored on desk while pet jumps or dangles!)
      let sitShadowFactor: CGFloat = isPerchedOnWindowEdge
        ? max(0.0, min(1.0, 1.0 - windowLedgeSitBlend(forTargetIntent: displayedIntent ?? "idle.front")))
        : 1.0
      let effectiveShadowOpacity = jumpShadowOpacity * sitShadowFactor
      let hideShadowForMidair = isLiftedState
        || displayedIntent == "pickup.flail"
        || (displayedIntent == "pickup.fall" && !hasJumpOverride)
        || isSidePeekingPose
      if !hideShadowForMidair && effectiveShadowOpacity > 0.02 {
        let shadowFade = max(0.18, 1.0 - hopLiftOffset / 80.0)
        let shadowW = min(bounds.width * 0.62, toGeom.width * 0.44 * (0.72 + 0.28 * shadowFade) * (1.0 + squash * 0.22))
        let shadowH = max(5.0, canonicalH * 0.072 * (0.70 + 0.30 * shadowFade))
        let shadowRect = CGRect(x: bounds.midX - shadowW * 0.5, y: groundY - shadowH * 0.45, width: shadowW, height: shadowH)
        ctx.saveGState()
        let shadowAlpha = (theme.appearanceMode == .dark ? 0.32 : 0.20) * shadowFade * effectiveShadowOpacity
        let shadowColor = theme.appearanceMode == .dark
          ? NSColor(calibratedRed: 0.0, green: 0.0, blue: 0.0, alpha: shadowAlpha)
          : NSColor(calibratedRed: 0.24, green: 0.19, blue: 0.10, alpha: shadowAlpha)
        ctx.setFillColor(shadowColor.cgColor)
        ctx.fillEllipse(in: shadowRect)
        ctx.restoreGState()
      }

      ctx.saveGState()
      if visualLifted || abs(pendulumAngle) > 0.002 {
        // Pivot around top-center scruff so character swings naturally like a carried plush toy!
        let pivotLocalY = canonicalH * 0.88
        ctx.translateBy(x: bounds.midX, y: groundY + hopLiftOffset + pivotLocalY)
        ctx.rotate(by: pendulumAngle)
        ctx.translateBy(x: 0, y: -pivotLocalY)
        ctx.scaleBy(x: scaleX, y: scaleY)
      } else {
        ctx.translateBy(x: bounds.midX, y: groundY + hopLiftOffset)
        ctx.rotate(by: swayRad)
        ctx.scaleBy(x: scaleX, y: scaleY)
      }
      // Skip extra CPU Gaussian blur shadow on 24/60fps authored sequences & livingIdle packs (grounded desk contact shadow already anchors the pet — matches GPU fast path 1:1 with zero shadow flash!)
      if !authoredSequence && livingIdle == nil {
        ctx.setShadow(
          offset: Self.ambientShadowOffset,
          blur: Self.ambientShadowBlur,
          color: NSColor.black.withAlphaComponent(Self.ambientShadowAlpha).cgColor
        )
      }

      let toRect = NSRect(x: -toGeom.width * 0.5, y: -toGeom.baselineLift, width: toGeom.width, height: toGeom.height)

      if let morph = activeMorph {
        let t = easedMorphProgress(morph)
        let fromGeom = computeCanonicalSpriteGeometry(for: morph.fromImage, rig: morph.fromRig, physics: morph.fromPhysics)
        let fromRect = NSRect(x: -fromGeom.width * 0.5, y: -fromGeom.baselineLift, width: fromGeom.width, height: fromGeom.height)

        // Smoothly interpolated frame & anatomical rig so wearables GLIDE across pose transitions!
        let blendedW = fromGeom.width + (toGeom.width - fromGeom.width) * t
        let blendedH = fromGeom.height + (toGeom.height - fromGeom.height) * t
        let blendedLift = fromGeom.baselineLift + (toGeom.baselineLift - fromGeom.baselineLift) * t
        let blendedRect = NSRect(x: -blendedW * 0.5, y: -blendedLift, width: blendedW, height: blendedH)
        let blendedRig = PoseRigSpec.interpolated(from: morph.fromRig, to: toRig, t: Double(t))

        if !equippedAttachmentImages.isEmpty {
          drawResolvedAttachments(
            in: blendedRect,
            ctx: ctx,
            behindBody: true,
            rigOverride: blendedRig,
            morphFromRig: morph.fromRig,
            morphToRig: toRig,
            morphProgress: t
          )
        }

        // Alpha-preserving crossfade (>= 0.9994 interior opacity, zero dark bleed-through!) WITH live clay pupils on BOTH sides
        let (fromAlpha, toAlpha) = Self.crossfadeOpacities(forNormalizedProgress: t)
        if fromAlpha > 0.01 {
          morph.fromImage.draw(in: fromRect, from: .zero, operation: .sourceOver, fraction: fromAlpha)
          if let eyeRig = morph.fromEyes {
            drawLiveEyes(rig: eyeRig, in: fromRect, ctx: ctx, alpha: fromAlpha)
          } else if !morph.fromLivingSockets.isEmpty {
            drawLivingClayPupils(
              sockets: morph.fromLivingSockets,
              in: fromRect,
              ctx: ctx,
              alpha: fromAlpha,
              lookXOverride: morph.fromLookX,
              lookYOverride: morph.fromLookY,
              effectiveLidOverride: morph.fromEffectiveLid
            )
          }
        }
        if toAlpha > 0.01 {
          img.draw(in: toRect, from: .zero, operation: .sourceOver, fraction: toAlpha)
          if let eyeRig = liveEyes, matchesAssetName(baseImageName, target: eyeRig.eyelessAsset) {
            drawLiveEyes(rig: eyeRig, in: toRect, ctx: ctx, alpha: toAlpha)
          } else if let living = livingFallback, living.usesLivePupils, !living.isBlink {
            drawLivingClayPupils(sockets: living.sockets, in: toRect, ctx: ctx, alpha: toAlpha)
          }
        }

        if !equippedAttachmentImages.isEmpty {
          drawResolvedAttachments(
            in: blendedRect,
            ctx: ctx,
            behindBody: false,
            rigOverride: blendedRig,
            morphFromRig: morph.fromRig,
            morphToRig: toRig,
            morphProgress: t
          )
        }
      } else {
        // 1.0 Behind-body wearables (zOrder < 0, e.g. capes, backpacks, wings)
        if !equippedAttachmentImages.isEmpty {
          drawResolvedAttachments(in: toRect, ctx: ctx, behindBody: true)
        }

        img.draw(in: toRect, from: .zero, operation: .sourceOver, fraction: 1.0)

        // 1.5 Declarative 2.5D live cursor-tracking pupils & natural eyelids (locked inside sprite transform!)
        if let rig = liveEyes, matchesAssetName(baseImageName, target: rig.eyelessAsset) {
          drawLiveEyes(rig: rig, in: toRect, ctx: ctx, alpha: 1.0)
        } else if let living = resolveActiveLivingVisual(), living.usesLivePupils, !living.isBlink {
          drawLivingClayPupils(sockets: living.sockets, in: toRect, ctx: ctx, alpha: 1.0)
        }

        // 2. Anatomical PoseRig-driven & Form-Compatibility-filtered foreground wearables (zOrder >= 0)
        if !equippedAttachmentImages.isEmpty {
          drawResolvedAttachments(in: toRect, ctx: ctx, behindBody: false)
        }
      }
      ctx.restoreGState()
    }

    // 2.5 Sandbox celebration confetti sparks & floating sleep Zzz
    if !sparkParticles.isEmpty || !sleepZzzParticles.isEmpty {
      ctx.saveGState()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      for p in sparkParticles {
        let u = CGFloat(min(1.0, max(0.0, p.life / max(0.01, p.maxLife))))
        let alpha = max(0.0, 1.0 - u * u)
        let r = p.radius * (1.0 - u * 0.35)
        ctx.setFillColor(p.color.withAlphaComponent(alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
      }
      if !sleepZzzParticles.isEmpty {
        let zColor = theme.appearanceMode == .dark
          ? NSColor(calibratedRed: 0.85, green: 0.82, blue: 0.78, alpha: 1.0)
          : NSColor(calibratedRed: 0.48, green: 0.42, blue: 0.34, alpha: 1.0)
        for z in sleepZzzParticles {
          let u = min(1.0, max(0.0, z.life / max(0.01, z.maxLife)))
          let alpha = CGFloat(sin(u * .pi)) * 0.82
          let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: z.fontSize, weight: .bold),
            .foregroundColor: zColor.withAlphaComponent(alpha),
          ]
          NSString(string: "z").draw(at: NSPoint(x: z.x, y: z.y), withAttributes: attrs)
        }
      }
      ctx.restoreGState()
    }

    // 3. Subtle speech bubble at top (smooth alpha fade-in)
    if let text = bubbleText, !text.isEmpty, bubbleAlpha > 0.01 {
      ClaySpeechBubble.draw(text, alpha: bubbleAlpha, bounds: bounds, theme: theme, in: ctx)
    }

    // 4. Hover-revealed left-side quick-add `+` button (desktop floating stage)
    if showsLeftQuickAdd && quickAddAlpha > 0.02 {
      drawLeftQuickAdd(in: ctx)
    }

    // 5. Notify VSync-confirmed handoff waiters once real pixels have been drawn into backing store
    if baseImage != nil && !pendingDrawCommitCallbacks.isEmpty {
      DispatchQueue.main.async { [weak self] in
        self?.drainDrawCommitCallbacks()
      }
    }
  }

  private var shouldDrawLiveEyes: Bool {
    guard let rig = liveEyes else { return false }
    return matchesAssetName(baseImageName, target: rig.eyelessAsset)
  }

  private func beginGPUCrossfadeFromCurrentVisual(duration: TimeInterval, incomingCGImage: CGImage? = nil) {
    guard duration >= 0.02, let prevCG = lastRenderedGPUCGImage else { return }
    if let incomingCGImage, ObjectIdentifier(incomingCGImage) == ObjectIdentifier(prevCG) {
      return
    }
    if let existing = gpuCrossfade {
      let wallElapsed = max(existing.elapsed, CACurrentMediaTime() - existing.startedAtMediaTime)
      if wallElapsed < existing.duration * 0.40 {
        // Keep the active visible outgoing snapshot rather than recapturing a still-fading incoming layer!
        return
      }
    }
    gpuCrossfade = GPUCrossfadeTransition(
      outgoingCGImage: prevCG,
      outgoingBounds: lastRenderedGPUBounds,
      outgoingAnchorPoint: lastRenderedGPUAnchorPoint,
      outgoingPosition: lastRenderedGPUPosition,
      outgoingTransform: lastRenderedGPUTransform,
      outgoingHadLiveEyes: lastRenderedGPUHadLiveEyes,
      outgoingSockets: lastRenderedGPUSockets,
      outgoingLookX: lastRenderedGPULookX,
      outgoingLookY: lastRenderedGPULookY,
      outgoingEffectiveLid: lastRenderedGPUEffectiveLid,
      elapsed: 0.0,
      duration: duration,
      startedAtMediaTime: CACurrentMediaTime()
    )
  }

  private func transitionBaseSprite(
    to nextImage: NSImage,
    assetName nextAssetName: String,
    blendDuration: TimeInterval,
    curve: String
  ) {
    let isSameAsset = !baseImageName.isEmpty && baseImageName == nextAssetName
    if let prevImg = baseImage,
       !isSameAsset,
       blendDuration >= 0.02 {
      if canUseGPULayerFastPath && lastRenderedGPUCGImage != nil {
        beginGPUCrossfadeFromCurrentVisual(duration: blendDuration)
        activeMorph = nil
      } else {
        let prevLiving = resolveActiveLivingVisual()
        let prevVisualImg = prevLiving?.image ?? prevImg
        let prevLivingSockets = (prevLiving?.usesLivePupils == true && !(prevLiving?.isBlink ?? false)) ? (prevLiving?.sockets ?? []) : []
        let prevLid = max(livingBlinkLidProgress, max(shyLidDroop, emotionRestingLidDroop))
        activeMorph = ActiveSpriteMorph(
          fromImage: prevVisualImg,
          fromAssetName: prevLiving?.assetPath ?? baseImageName,
          fromRig: displayedForm?.resolvedPoseRig(forAsset: baseImageName),
          fromEyes: displayedForm?.liveEyes.flatMap { matchesAssetName(baseImageName, target: $0.eyelessAsset) ? $0 : nil },
          fromLivingSockets: prevLivingSockets,
          fromLookX: lookX,
          fromLookY: lookY,
          fromEffectiveLid: prevLid,
          fromPhysics: displayedForm?.physicsParams ?? [:],
          elapsed: 0.0,
          duration: blendDuration,
          curve: curve
        )
      }
    } else if isSameAsset {
      // Same sprite: don't reset an ongoing morph unnecessarily
    } else {
      activeMorph = nil
    }
    baseImage = nextImage
    baseCGImage = cgImageCache.object(forKey: nextAssetName as NSString)
      ?? nextImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    displayedForm = currentFormManifest
    baseImageName = nextAssetName
  }

  private var canUseGPULayerFastPath: Bool {
    flightOverride == nil
      && activeMorph == nil
      && baseImage != nil
      && baseCGImage != nil
      && equippedAttachmentImages.isEmpty
      && liveEyes == nil
      && (bubbleText?.isEmpty ?? true)
      && pendingDrawCommitCallbacks.isEmpty
      && choiceButtons.isEmpty
  }

  private func disableGPULayerFastPathIfNeeded() {
    guard isUsingGPULayerPath else { return }
    isUsingGPULayerPath = false
    lastAppliedGPUSpriteID = nil
    gpuCrossfade = nil
    lastSyncedLivingPlateAsset = ""
    lastSyncedWasLivingIdle = false
    lastSyncedLivingUsesLivePupils = false
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gpuShadowLayer.isHidden = true
    gpuDizzyStarBackLayer.isHidden = true
    gpuDizzyStarFrontLayer.isHidden = true
    gpuThinkingBeadLayer.isHidden = true
    gpuSleepZzzLayer.isHidden = true
    gpuSparkLayer.isHidden = true
    gpuLeftQuickAddLayer.isHidden = true
    gpuOutgoingSpriteLayer.isHidden = true
    gpuSpriteLayer.isHidden = true
    gpuSpriteLayer.opacity = 1.0
    hideGPULivingEyeSublayers()
    hideGPUOutgoingEyeSublayers()
    CATransaction.commit()
  }

  /// Renders the base character + grounded contact shadow + living clay eyes + dual-layer zero-flicker GPU dissolve
  /// directly via CoreAnimation GPU layers (`CALayer.contents`), eliminating 100% of CPU rasterization, eyeless flashes,
  /// and drop-shadow flicker across every 60fps clip and living-idle handoff!
  @discardableResult
  private func syncGPULayersIfEligible() -> Bool {
    if deferredSyncDepth > 0 {
      needsDeferredSync = true
      return isUsingGPULayerPath && canUseGPULayerFastPath
    }
    guard canUseGPULayerFastPath, let fallbackImg = baseImage, let fallbackCG = baseCGImage, bounds.width > 1, bounds.height > 1 else {
      disableGPULayerFastPathIfNeeded()
      return false
    }

    let enteredFastPath = !isUsingGPULayerPath
    let hasJumpOverride = (jumpOverrideImage != nil && jumpOverrideCGImage != nil)
    let rawIsLivingNow = !hasJumpOverride && isLivingIdleActive

    // Stabilize post-action return to living idle BEFORE resolving the plate so frame 0 is ALWAYS neutral `calm`
    // with zero breathing jump, zero gaze snap, and a seamless 90ms GPU dissolve from clip[-1]!
    if rawIsLivingNow && !lastSyncedWasLivingIdle {
      idlePhase = 0.0
      lookX = 0.0
      lookY = 0.0
      shyLidDroop = 0.0
      shyLeanRad = 0.0
      shyGazePhase = .normal
      livingBlinkLidProgress = 0.0
      emotionRestingLidDroop = 0.0
      idleGazeRampProgress = 0.0
      idleReturnSoftLockRemaining = 0.45
      if !enteredFastPath && gpuCrossfade == nil && lastRenderedGPUCGImage != nil {
        beginGPUCrossfadeFromCurrentVisual(duration: 0.09)
      }
    } else if !rawIsLivingNow && lastSyncedWasLivingIdle {
      idleReturnSoftLockRemaining = 0.0
      idleGazeRampProgress = 1.0
      if !enteredFastPath && !isSidePeekingPose && gpuCrossfade == nil && lastRenderedGPUCGImage != nil {
        beginGPUCrossfadeFromCurrentVisual(duration: 0.07)
      }
    }

    let living = hasJumpOverride ? nil : resolveActiveLivingVisual()
    let img = jumpOverrideImage ?? living?.image ?? fallbackImg
    let cg = jumpOverrideCGImage ?? living?.cgImage ?? fallbackCG
    let isLivingNow = (living != nil)

    isUsingGPULayerPath = true

    let toRig = hasJumpOverride ? nil : resolvedPoseRigCached(forAsset: baseImageName)
    let toGeom = computeCanonicalSpriteGeometry(for: img, rig: toRig)

    let visualLifted = isLiftedVisualPose
    var breathY: CGFloat
    var breathX: CGFloat
    let swayRad: CGFloat
    if let spec = livingIdle, isLivingNow {
      // Organic asymmetric diaphragm wave (fuller inhale, softer exhale — never mechanical sine!)
      let rawWave = sin(idlePhase) + 0.16 * sin(2.0 * idlePhase - 0.5)
      let normalizedWave = CGFloat(rawWave / 1.14)
      let amp = CGFloat(effectiveLivingEmotionKey == "drowsy" ? spec.breathAmplitude * 1.25 : spec.breathAmplitude)
      breathY = normalizedWave * amp
      breathX = -breathY * CGFloat(spec.breathSquashRatio)
      // Subtle organic gaze-coupled curiosity lean (up to +/- maxLeanDegrees) + gentle living micro-sway
      let maxLeanRad = CGFloat(spec.maxLeanDegrees * .pi / 180.0)
      let engageFactor = CGFloat(max(0.15, min(1.0, 1.0 - (gazeIdleSeconds - 1.5) / 2.2))) * idleGazeRampProgress
      let gazeLean = -lookX * maxLeanRad * engageFactor
      let microSway = CGFloat(sin(idlePhase * 0.45)) * 0.0065
      let thinkNodY = thinkingIntensity * CGFloat(sin(thinkingElapsed * 3.1)) * 0.014
      breathY += thinkNodY
      breathX -= thinkNodY * 0.55
      swayRad = visualLifted ? 0.0 : (gazeLean * (1.0 - thinkingIntensity * 0.85) + microSway + shyLeanRad + rubWarmupLeanRad + thinkingLeanRad + bufferApproachLeanRad)
    } else {
      let breathAmp: CGFloat = isSleepingRestPose ? 0.030 : 0.018
      let breathSpeed: Double = isSleepingRestPose ? 0.62 : 1.0
      let breathFactor: CGFloat = (authoredSequence || hasJumpOverride) ? 0 : (visualLifted ? 0.25 : 1.0)
      breathY = CGFloat(sin(idlePhase * breathSpeed)) * breathAmp * breathFactor
      breathX = -breathY * 0.55
      let baseSway: CGFloat = (visualLifted || authoredSequence || hasJumpOverride)
        ? 0.0
        : (isSleepingRestPose ? CGFloat(sin(idlePhase * 0.30)) * 0.015 : CGFloat(sin(idlePhase * 0.5)) * 0.009)
      swayRad = (visualLifted || hasJumpOverride) ? 0.0 : (baseSway + rubWarmupLeanRad + thinkingLeanRad + bufferApproachLeanRad)
    }

    let squash = ((authoredSequence || hasJumpOverride) && !isSpringActiveForDraw) ? 0 : squashPos
    let effJumpScaleX: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleX - 1.0) * 0.22) : jumpScaleX
    let effJumpScaleY: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleY - 1.0) * 0.22) : jumpScaleY
    let scaleX = mirrorSign * max(0.70, (1.0 + squash * 0.24 + breathX) * effJumpScaleX)
    let scaleY = max(0.70, (1.0 - squash * 0.24 + breathY) * effJumpScaleY)

    let canonicalH = bounds.height * renderedHeightRatio
    let groundY = bounds.midY - canonicalH * 0.5 + baseVerticalOffset

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    if enteredFastPath {
      // Atomically clear any residual CPU backing-store pixels inside the exact same transaction (zero 1-frame double-draw flash!)
      layer?.contents = nil
    }

    // 1. Grounded contact shadow sublayer (rebuilt only when geometry/theme/squash changes; smooth fall & ledge-sit attenuation!)
    let sitShadowFactor: CGFloat = isPerchedOnWindowEdge
      ? max(0.0, min(1.0, 1.0 - windowLedgeSitBlend(forTargetIntent: displayedIntent ?? "idle.front")))
      : 1.0
    let effectiveShadowOpacity = jumpShadowOpacity * sitShadowFactor
    let hideShadowForMidair = isLiftedState
      || displayedIntent == "pickup.flail"
      || (displayedIntent == "pickup.fall" && !hasJumpOverride)
      || isSidePeekingPose
    if hideShadowForMidair || effectiveShadowOpacity <= 0.02 {
      gpuShadowLayer.isHidden = true
    } else {
      gpuShadowLayer.isHidden = false
      gpuShadowLayer.opacity = Float(effectiveShadowOpacity)
      let shadowFade = max(0.18, 1.0 - hopLiftOffset / 80.0)
      let shadowW = min(bounds.width * 0.62, toGeom.width * 0.44 * (0.72 + 0.28 * shadowFade) * (1.0 + squash * 0.22))
      let shadowH = max(5.0, canonicalH * 0.072 * (0.70 + 0.30 * shadowFade))
      let shadowKey = "\(Int(round(shadowW * 2)))|\(Int(round(shadowH * 2)))|\(Int(round(groundY * 2)))|\(Int(round(bounds.midX * 2)))|\(theme.appearanceMode.rawValue)|\(Int(round(shadowFade * 100)))"
      if shadowKey != lastShadowGeometryKey {
        lastShadowGeometryKey = shadowKey
        let shadowRect = CGRect(x: bounds.midX - shadowW * 0.5, y: groundY - shadowH * 0.45, width: shadowW, height: shadowH)
        gpuShadowLayer.path = CGPath(ellipseIn: shadowRect, transform: nil)
        let shadowAlpha = (theme.appearanceMode == .dark ? 0.32 : 0.20) * shadowFade
        let shadowColor = theme.appearanceMode == .dark
          ? NSColor(calibratedRed: 0.0, green: 0.0, blue: 0.0, alpha: shadowAlpha)
          : NSColor(calibratedRed: 0.24, green: 0.19, blue: 0.10, alpha: shadowAlpha)
        gpuShadowLayer.fillColor = shadowColor.cgColor
      }
    }

    // 2. Hardware-composited character sprite sublayer (pointer-only CGImage swap, zero CATransition pupil glitches!)
    gpuSpriteLayer.isHidden = false
    gpuSpriteLayer.removeAnimation(forKey: "livingPlateFade")
    let currentLivingUsesPupils = (living?.usesLivePupils == true && !(living?.isBlink ?? false))
    let cgID = ObjectIdentifier(cg)
    if cgID != lastAppliedGPUSpriteID {
      gpuSpriteLayer.contents = cg
      lastAppliedGPUSpriteID = cgID
    }
    lastSyncedLivingPlateAsset = living?.assetPath ?? ""
    lastSyncedWasLivingIdle = isLivingNow
    lastSyncedLivingUsesLivePupils = currentLivingUsesPupils

    let spriteBounds = CGRect(x: 0, y: 0, width: toGeom.width, height: toGeom.height)
    let anchorYNormalized: CGFloat
    let anchorPosY: CGFloat
    let rotation: CGFloat
    if visualLifted || abs(pendulumAngle) > 0.002 {
      let pivotLocalY = canonicalH * 0.88
      anchorYNormalized = (pivotLocalY + toGeom.baselineLift) / max(1.0, toGeom.height)
      anchorPosY = groundY + hopLiftOffset + pivotLocalY
      rotation = pendulumAngle
    } else {
      anchorYNormalized = toGeom.baselineLift / max(1.0, toGeom.height)
      anchorPosY = groundY + hopLiftOffset
      let isWalkingNow = (activeSegment?.looping == true) && ((activeSegment?.strideWidthRatio ?? 0) > 0)
      let sprintTilt: CGFloat = (isWalkingNow && sprintLeanRadians > 0.001) ? (-travelSign * sprintLeanRadians) : 0.0
      rotation = swayRad + jumpTiltRad + sprintTilt
    }

    let anchorPoint = CGPoint(x: 0.5, y: anchorYNormalized)
    let spritePosition = CGPoint(x: bounds.midX, y: anchorPosY)
    gpuSpriteLayer.transform = CATransform3DIdentity
    gpuSpriteLayer.bounds = spriteBounds
    gpuSpriteLayer.anchorPoint = anchorPoint
    gpuSpriteLayer.position = spritePosition

    // 2.5 Pure-GPU shaded clay live eye sublayers (mounted INSIDE gpuSpriteLayer -> inherits opacity, breathing, squash & tilt with 0.00px drift!)
    let currentEffectiveLid = max(
      livingBlinkLidProgress,
      max(shyLidDroop, max(emotionRestingLidDroop, max(rubWarmupLidDroop, thinkingLidDroop)))
    )
    if let living, living.usesLivePupils, !living.isBlink, !living.sockets.isEmpty {
      syncGPULivingEyeSublayers(spriteSize: spriteBounds.size, sockets: living.sockets)
    } else {
      hideGPULivingEyeSublayers()
    }

    var t = CATransform3DIdentity
    if abs(rotation) > 0.0005 {
      t = CATransform3DRotate(t, rotation, 0, 0, 1)
    }
    if abs(scaleX - 1.0) > 0.0005 || abs(scaleY - 1.0) > 0.0005 {
      t = CATransform3DScale(t, scaleX, scaleY, 1.0)
    }
    gpuSpriteLayer.transform = t

    // 2.8 Pure-GPU dual-layer alpha-preserving crossfade (wall-clock synchronized & >= 0.9994 interior opacity — zero dark bleed!)
    if var cf = gpuCrossfade {
      let effectiveElapsed = max(cf.elapsed, CACurrentMediaTime() - cf.startedAtMediaTime)
      if effectiveElapsed >= cf.duration {
        gpuCrossfade = nil
        gpuOutgoingSpriteLayer.isHidden = true
        hideGPUOutgoingEyeSublayers()
        gpuSpriteLayer.opacity = 1.0
      } else {
        cf.elapsed = effectiveElapsed
        gpuCrossfade = cf
        let u = CGFloat(effectiveElapsed / max(0.001, cf.duration))
        let (rawOut, rawIn) = Self.crossfadeOpacities(forNormalizedProgress: u)
        let outAlpha = Float(rawOut)
        let inAlpha = Float(rawIn)

        gpuOutgoingSpriteLayer.isHidden = (outAlpha <= 0.005)
        gpuOutgoingSpriteLayer.contents = cf.outgoingCGImage
        gpuOutgoingSpriteLayer.transform = CATransform3DIdentity
        gpuOutgoingSpriteLayer.bounds = cf.outgoingBounds
        gpuOutgoingSpriteLayer.anchorPoint = cf.outgoingAnchorPoint
        gpuOutgoingSpriteLayer.position = cf.outgoingPosition
        gpuOutgoingSpriteLayer.transform = cf.outgoingTransform
        gpuOutgoingSpriteLayer.opacity = outAlpha
        if cf.outgoingHadLiveEyes && !cf.outgoingSockets.isEmpty && outAlpha > 0.005 {
          syncGPUOutgoingEyeSublayers(
            spriteSize: cf.outgoingBounds.size,
            sockets: cf.outgoingSockets,
            lookX: cf.outgoingLookX,
            lookY: cf.outgoingLookY,
            effectiveLid: cf.outgoingEffectiveLid
          )
        } else {
          hideGPUOutgoingEyeSublayers()
        }
        gpuSpriteLayer.opacity = inAlpha
      }
    } else {
      gpuOutgoingSpriteLayer.isHidden = true
      hideGPUOutgoingEyeSublayers()
      gpuSpriteLayer.opacity = 1.0
    }

    // 2.9 Pure-GPU warm-amber rub warmup motes (quadratic fade-out, zero trig!)
    for mote in gpuRubMotes {
      let u = max(0.0, min(1.0, mote.age / max(0.001, mote.lifetime)))
      let alpha = Float(max(0.0, 1.0 - u * u))
      let s = CGFloat(1.0 - 0.32 * u)
      mote.layer.position = CGPoint(x: mote.x, y: mote.y)
      mote.layer.opacity = alpha
      mote.layer.transform = CATransform3DMakeScale(s, s, 1.0)
    }

    // 2.95 Pure-GPU dual-depth 3D-orbiting sculpted matte-clay dizzy stars (behind-crown & in-front-of-crown occlusion!)
    syncGPUDizzyStars(
      spriteBounds: spriteBounds,
      spriteAnchor: anchorPoint,
      spritePosition: spritePosition
    )

    // 2.96 Pure-GPU soft matte-clay rising thinking beads (expressive temple-to-cloud visual link while pondering!)
    syncGPUThinkingBeads(
      spriteBounds: spriteBounds,
      spriteAnchor: anchorPoint,
      spritePosition: spritePosition
    )

    // 2.97 Pure-GPU sleep Zzz, celebration sparks & hover quick-add (never flaps out of GPU fast path!)
    syncGPUSleepZzzParticles()
    syncGPUSparkParticles()
    syncGPULeftQuickAddLayer()

    CATransaction.commit()

    // Record latest committed visual state for zero-flicker outgoing capture AND pixel-exact hit-testing
    let activeFrameKey: String
    if hasJumpOverride {
      activeFrameKey = "jump|\(jumpOverrideClipPath ?? "")#\(jumpOverrideFrameIndex)"
    } else if let living {
      activeFrameKey = "living|\(living.assetPath)"
    } else if let seg = activeSegment {
      activeFrameKey = "seg|\(seg.cacheKey(at: currentFrameIndex))"
    } else {
      activeFrameKey = "base|\(baseImageName)"
    }
    lastRenderedGPUCGImage = cg
    lastRenderedGPUBounds = spriteBounds
    lastRenderedGPUAnchorPoint = anchorPoint
    lastRenderedGPUPosition = spritePosition
    lastRenderedGPUTransform = t
    lastRenderedGPUViewBounds = bounds
    lastRenderedGPUScaleX = scaleX
    lastRenderedGPUScaleY = scaleY
    lastRenderedGPURotation = rotation
    lastRenderedGPUFrameKey = activeFrameKey
    lastRenderedGPUHadLiveEyes = currentLivingUsesPupils
    lastRenderedGPUSockets = currentLivingUsesPupils ? (living?.sockets ?? []) : []
    lastRenderedGPULookX = lookX
    lastRenderedGPULookY = lookY
    lastRenderedGPUEffectiveLid = currentEffectiveLid
    refreshSilhouetteTrackingAndCursorRectsIfNeeded()

    return true
  }

  private func resolveActiveLivingVisual() -> (assetPath: String, image: NSImage, cgImage: CGImage, usesLivePupils: Bool, sockets: [EyeSocketSpec], isBlink: Bool)? {
    guard isLivingIdleActive, let spec = livingIdle else { return nil }
    let resolved = spec.resolvedPlateAsset(forEmotion: effectiveLivingEmotionKey, preferEyeless: true)
    // For eyeless live-pupil plates (e.g. calm), keep the live plate active and drive the smooth 60fps 3D green eyelid sublayer!
    // Only fall back to static blinkAsset when the active emotion has no eyeless live-pupil socket rig.
    if isLivingBlinking && allowsLivingBlinkForCurrentEmotion && !resolved.usesLivePupils {
      if let blinkImg = resolveSafeImage(named: spec.blinkAsset, baseDirectories: livingAssetBaseDirectories),
         let blinkCG = cgImageCache.object(forKey: spec.blinkAsset as NSString) ?? blinkImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        return (spec.blinkAsset, blinkImg, blinkCG, false, [], true)
      }
    }
    if let plateImg = resolveSafeImage(named: resolved.asset, baseDirectories: livingAssetBaseDirectories),
       let plateCG = cgImageCache.object(forKey: resolved.asset as NSString) ?? plateImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
      return (resolved.asset, plateImg, plateCG, resolved.usesLivePupils, resolved.sockets, false)
    }
    return nil
  }

  private func hideGPULivingEyeSublayers() {
    for pair in gpuEyeSocketLayers where !pair.clip.isHidden {
      pair.clip.isHidden = true
    }
  }

  private func hideGPUOutgoingEyeSublayers() {
    for pair in gpuOutgoingEyeSocketLayers where !pair.clip.isHidden {
      pair.clip.isHidden = true
    }
  }

  // MARK: - Pure-GPU 60Hz Dual-Depth 3D Matte-Clay Dizzy Stars (Zero Trig!)

  private enum DizzyStarClipKind {
    case enter
    case loop
    case exit
  }

  private var activeDizzyStarClip: (kind: DizzyStarClipKind, progress: Double)? {
    if let seg = activeSegment {
      if case .animatedClip(let path, _, _) = seg.source {
        let count = max(1, seg.count)
        let u = max(0.0, min(1.0, Double(currentFrameIndex) / Double(max(1, count - 1))))
        if path.contains("t_fall_to_dizzy") {
          return (.enter, u)
        }
        if path.contains("crash_dizzy") {
          return (.loop, u)
        }
        if path.contains("t_dizzy_to_idle") {
          return (.exit, u)
        }
      }
    }
    if displayedIntent == "crash.dizzy" {
      return (.loop, 0.0)
    }
    return nil
  }

  private var isDizzyStarVisualActive: Bool {
    activeDizzyStarClip != nil
  }

  /// Pure rational circle parameterization (Weierstrass substitution per quadrant, zero trig!).
  private static func rationalUnitOrbit(_ phase: Double) -> (x: Double, y: Double) {
    let p = phase - floor(phase)
    let q = Int(floor(p * 4.0)) % 4
    let f = p * 4.0 - Double(q)
    let u = f * (0.7854 + f * (0.080 + f * 0.1346))
    let denom = 1.0 + u * u
    let c = (1.0 - u * u) / denom
    let s = (2.0 * u) / denom
    switch q {
    case 0: return (c, s)
    case 1: return (-s, c)
    case 2: return (-c, -s)
    default: return (s, -c)
    }
  }

  /// GPU-measured 17-point crown anchor curves (normalized top-down 0..1 inside 384×384 WebP space).
  private static let dizzyEnterCrownCurve: [(CGFloat, CGFloat)] = [
    (0.491, 0.250), (0.490, 0.268), (0.489, 0.305), (0.489, 0.352), (0.488, 0.391),
    (0.484, 0.359), (0.474, 0.328), (0.456, 0.331), (0.429, 0.339), (0.411, 0.344),
    (0.402, 0.346), (0.403, 0.346), (0.410, 0.346), (0.419, 0.341), (0.426, 0.339),
    (0.431, 0.339), (0.422, 0.336),
  ]
  private static let dizzyLoopCrownCurve: [(CGFloat, CGFloat)] = [
    (0.422, 0.336), (0.435, 0.333), (0.517, 0.328), (0.639, 0.352), (0.693, 0.385),
    (0.712, 0.380), (0.741, 0.378), (0.758, 0.375), (0.701, 0.349), (0.544, 0.302),
    (0.361, 0.294), (0.233, 0.344), (0.212, 0.370), (0.274, 0.359), (0.400, 0.349),
    (0.429, 0.333), (0.422, 0.336),
  ]
  private static let dizzyExitCrownCurve: [(CGFloat, CGFloat)] = [
    (0.422, 0.336), (0.396, 0.346), (0.380, 0.357), (0.415, 0.344), (0.484, 0.331),
    (0.504, 0.333), (0.498, 0.346), (0.494, 0.367), (0.493, 0.380), (0.490, 0.323),
    (0.484, 0.203), (0.483, 0.107), (0.487, 0.096), (0.492, 0.138), (0.494, 0.125),
    (0.495, 0.109), (0.497, 0.109),
  ]

  private static func sampleCrownCurve(_ curve: [(CGFloat, CGFloat)], progress: Double) -> (CGFloat, CGFloat) {
    let clamped = max(0.0, min(1.0, progress))
    let scaled = clamped * Double(curve.count - 1)
    let i0 = min(curve.count - 1, max(0, Int(floor(scaled))))
    let i1 = min(curve.count - 1, i0 + 1)
    let f = CGFloat(scaled - Double(i0))
    let a = curve[i0], b = curve[i1]
    return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f)
  }

  /// Pre-rendered 96×96 sculpted warm matte soft-clay golden-amber 5-point star CGImage (rendered once!).
  private static let dizzyClayStarCGImage: CGImage? = {
    let dim = 96
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
      data: nil,
      width: dim,
      height: dim,
      bitsPerComponent: 8,
      bytesPerRow: dim * 4,
      space: cs,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let cx = CGFloat(dim) * 0.5
    let cy = CGFloat(dim) * 0.5
    let radius = CGFloat(dim) * 0.39
    let starOuter: [(CGFloat, CGFloat)] = [
      (0.000, 1.000), (0.951, 0.309), (0.588, -0.809), (-0.588, -0.809), (-0.951, 0.309)
    ]
    let starInner: [(CGFloat, CGFloat)] = [
      (0.340, 0.468), (0.550, -0.179), (0.000, -0.578), (-0.550, -0.179), (-0.340, 0.468)
    ]

    var pts: [CGPoint] = []
    for i in 0..<5 {
      pts.append(CGPoint(x: cx + starOuter[i].0 * radius, y: cy + starOuter[i].1 * radius))
      pts.append(CGPoint(x: cx + starInner[i].0 * radius, y: cy + starInner[i].1 * radius))
    }
    let path = CGMutablePath()
    let n = pts.count
    for i in 0..<n {
      let prev = pts[(i + n - 1) % n]
      let curr = pts[i]
      let next = pts[(i + 1) % n]
      let m1 = CGPoint(x: prev.x * 0.35 + curr.x * 0.65, y: prev.y * 0.35 + curr.y * 0.65)
      let m2 = CGPoint(x: next.x * 0.35 + curr.x * 0.65, y: next.y * 0.35 + curr.y * 0.65)
      if i == 0 { path.move(to: m1) } else { path.addLine(to: m1) }
      path.addQuadCurve(to: m2, control: curr)
    }
    path.closeSubpath()

    // Soft warm clay drop shadow + plump golden-amber matte fill
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2.5), blur: 5.0, color: CGColor(red: 0.42, green: 0.27, blue: 0.06, alpha: 0.30))
    ctx.addPath(path)
    ctx.setFillColor(red: 0.98, green: 0.80, blue: 0.24, alpha: 1.0)
    ctx.fillPath()
    ctx.restoreGState()

    // Warm matte-clay rim shading
    ctx.addPath(path)
    ctx.setStrokeColor(red: 0.78, green: 0.53, blue: 0.12, alpha: 0.68)
    ctx.setLineWidth(3.2)
    ctx.strokePath()

    // Soft matte-cream upper-left highlight pillow
    let hl = CGRect(x: cx - radius * 0.36, y: cy + radius * 0.04, width: radius * 0.30, height: radius * 0.30)
    ctx.setFillColor(red: 1.0, green: 0.96, blue: 0.80, alpha: 0.72)
    ctx.fillEllipse(in: hl)
    return ctx.makeImage()
  }()

  private func syncGPUDizzyStars(
    spriteBounds: CGRect,
    spriteAnchor: CGPoint,
    spritePosition: CGPoint
  ) {
    guard let state = activeDizzyStarClip, !gpuDizzyStarNodes.isEmpty else {
      if !gpuDizzyStarBackLayer.isHidden { gpuDizzyStarBackLayer.isHidden = true }
      if !gpuDizzyStarFrontLayer.isHidden { gpuDizzyStarFrontLayer.isHidden = true }
      return
    }

    let envelopeAlpha: Double
    let popScale: Double
    let curve: [(CGFloat, CGFloat)]
    switch state.kind {
    case .enter:
      curve = Self.dizzyEnterCrownCurve
      // Butt slams down by progress ~0.30 -> stars pop out briskly from 0.26..0.52!
      if state.progress < 0.24 {
        envelopeAlpha = 0.0
        popScale = 0.4
      } else if state.progress < 0.54 {
        let p = (state.progress - 0.24) / 0.30
        envelopeAlpha = min(1.0, p * 1.15)
        popScale = 0.42 + 0.74 * p - 0.16 * p * p
      } else {
        envelopeAlpha = 1.0
        popScale = 1.0
      }
    case .loop:
      curve = Self.dizzyLoopCrownCurve
      envelopeAlpha = 1.0
      popScale = 1.0
    case .exit:
      curve = Self.dizzyExitCrownCurve
      // Stars gracefully expand and vanish as Naiwa shakes its head awake (progress 0.00..0.34)
      if state.progress < 0.34 {
        let p = state.progress / 0.34
        envelopeAlpha = max(0.0, 1.0 - p * p)
        popScale = 1.0 + 0.28 * p
      } else {
        envelopeAlpha = 0.0
        popScale = 1.28
      }
    }

    guard envelopeAlpha > 0.01 else {
      gpuDizzyStarBackLayer.isHidden = true
      gpuDizzyStarFrontLayer.isHidden = true
      return
    }

    gpuDizzyStarBackLayer.isHidden = false
    gpuDizzyStarFrontLayer.isHidden = false
    gpuDizzyStarBackLayer.frame = bounds
    gpuDizzyStarFrontLayer.frame = bounds

    let rawCrown = Self.sampleCrownCurve(curve, progress: state.progress)
    if !hasDizzyStarCrownSeed {
      dizzyStarSmoothedCrownX = rawCrown.0
      dizzyStarSmoothedCrownY = rawCrown.1
      hasDizzyStarCrownSeed = true
    } else {
      dizzyStarSmoothedCrownX = dizzyStarSmoothedCrownX * 0.45 + rawCrown.0 * 0.55
      dizzyStarSmoothedCrownY = dizzyStarSmoothedCrownY * 0.45 + rawCrown.1 * 0.55
    }

    let spriteOriginX = spritePosition.x - spriteBounds.width * spriteAnchor.x
    let spriteOriginY = spritePosition.y - spriteBounds.height * spriteAnchor.y
    let haloCX = spriteOriginX + dizzyStarSmoothedCrownX * spriteBounds.width
    let haloCY = spriteOriginY + (1.0 - dizzyStarSmoothedCrownY) * spriteBounds.height + spriteBounds.height * 0.072

    let radX = spriteBounds.width * 0.142 * CGFloat(popScale)
    let radY = spriteBounds.height * 0.036 * CGFloat(popScale)
    let baseSizes: [CGFloat] = [0.098, 0.084, 0.072]

    for k in 0..<gpuDizzyStarNodes.count {
      let node = gpuDizzyStarNodes[k]
      let orbit = Self.rationalUnitOrbit(dizzyStarPhase + Double(k) / Double(gpuDizzyStarNodes.count))
      // Slight -8 deg organic tilted halo
      let ex = CGFloat(orbit.x) * radX
      let ey = CGFloat(orbit.y) * radY
      let tx = ex * 0.99 - ey * 0.14
      let ty = ex * 0.14 + ey * 0.99

      // orbit.y > 0 -> behind Naiwa's small dome head (back layer!); orbit.y <= 0 -> in front of halo (front layer!)
      let isBehindHead = orbit.y > 0.05
      let targetParent = isBehindHead ? gpuDizzyStarBackLayer : gpuDizzyStarFrontLayer
      if node.superlayer !== targetParent {
        node.removeFromSuperlayer()
        targetParent.addSublayer(node)
      }

      let depth01 = (1.0 - orbit.y) * 0.5 // 0 = far back, 1 = front
      let dim = spriteBounds.width * baseSizes[k % baseSizes.count] * CGFloat(0.76 + 0.34 * depth01) * CGFloat(popScale)
      let spinRad = CGFloat((dizzyStarPhase * 1.45 + Double(k) * 0.33) * 2.0 * .pi)

      node.isHidden = false
      node.transform = CATransform3DIdentity
      node.bounds = CGRect(x: 0, y: 0, width: dim, height: dim)
      node.position = CGPoint(x: haloCX + tx, y: haloCY + ty)
      node.transform = CATransform3DMakeRotation(spinRad, 0, 0, 1)
      node.opacity = Float(envelopeAlpha * (0.72 + 0.28 * depth01))
    }
  }

  private func syncGPUThinkingBeads(
    spriteBounds: CGRect,
    spriteAnchor: CGPoint,
    spritePosition: CGPoint
  ) {
    guard thinkingIntensity > 0.02, !isLiftedState, !isSidePeekingPose else {
      gpuThinkingBeadLayer.isHidden = true
      return
    }
    gpuThinkingBeadLayer.isHidden = false
    gpuThinkingBeadLayer.frame = bounds

    let spriteOriginX = spritePosition.x - spriteBounds.width * spriteAnchor.x
    let spriteOriginY = spritePosition.y - spriteBounds.height * spriteAnchor.y
    let templeX = spriteOriginX + spriteBounds.width * (thinkingLeanRad >= 0 ? 0.64 : 0.36)
    let templeY = spriteOriginY + spriteBounds.height * 0.78
    let dirX: CGFloat = (thinkingLeanRad >= 0) ? 1.0 : -1.0
    let sizes: [CGFloat] = [5.5, 7.5, 9.5]

    for (idx, node) in gpuThinkingBeadNodes.enumerated() {
      let period = 1.95
      let u = CGFloat(((thinkingElapsed + Double(idx) * (period / 3.0)).truncatingRemainder(dividingBy: period)) / period)
      let riseY = u * spriteBounds.height * 0.22
      let driftX = dirX * (6.0 + u * 13.0) + CGFloat(sin(Double(u) * .pi * 2.0 + Double(idx))) * 2.4
      let fadeIn = min(1.0, u / 0.22)
      let fadeOut = min(1.0, (1.0 - u) / 0.30)
      let alpha = Float(thinkingIntensity * fadeIn * fadeOut * 0.88)
      let dim = sizes[idx % sizes.count] * (0.78 + 0.34 * u)

      node.isHidden = alpha <= 0.01
      node.bounds = CGRect(x: 0, y: 0, width: dim, height: dim)
      node.position = CGPoint(x: templeX + driftX, y: templeY + riseY)
      node.opacity = alpha
    }
  }

  private func syncGPUSleepZzzParticles() {
    guard !sleepZzzParticles.isEmpty else {
      gpuSleepZzzLayer.isHidden = true
      return
    }
    gpuSleepZzzLayer.isHidden = false
    gpuSleepZzzLayer.frame = bounds
    let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
    while gpuSleepZzzNodes.count < sleepZzzParticles.count {
      let node = CATextLayer()
      node.contentsScale = backingScale
      node.alignmentMode = .center
      node.string = "z"
      node.isHidden = true
      gpuSleepZzzLayer.addSublayer(node)
      gpuSleepZzzNodes.append(node)
    }
    let zColor = (theme.appearanceMode == .dark
      ? NSColor(calibratedRed: 0.85, green: 0.82, blue: 0.78, alpha: 1.0)
      : NSColor(calibratedRed: 0.48, green: 0.42, blue: 0.34, alpha: 1.0)).cgColor
    let boldFont = NSFont.systemFont(ofSize: 13.0, weight: .bold)
    for (idx, node) in gpuSleepZzzNodes.enumerated() {
      guard idx < sleepZzzParticles.count else {
        node.isHidden = true
        continue
      }
      let z = sleepZzzParticles[idx]
      let u = CGFloat(min(1.0, max(0.0, z.life / max(0.01, z.maxLife))))
      // Smooth symmetric arch `4 * u * (1 - u)` (zero trig, peaks cleanly at u = 0.5)
      let alpha = Float(min(1.0, max(0.0, 4.0 * u * (1.0 - u))) * 0.82)
      node.isHidden = alpha <= 0.01
      node.font = boldFont
      node.fontSize = z.fontSize
      node.foregroundColor = zColor
      node.bounds = CGRect(x: 0, y: 0, width: z.fontSize * 1.4, height: z.fontSize * 1.4)
      node.position = CGPoint(x: z.x + z.fontSize * 0.4, y: z.y + z.fontSize * 0.6)
      node.opacity = alpha
    }
  }

  private func syncGPUSparkParticles() {
    guard !sparkParticles.isEmpty else {
      gpuSparkLayer.isHidden = true
      return
    }
    gpuSparkLayer.isHidden = false
    gpuSparkLayer.frame = bounds
    let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
    while gpuSparkNodes.count < sparkParticles.count {
      let dot = CALayer()
      dot.contentsScale = backingScale
      dot.isHidden = true
      gpuSparkLayer.addSublayer(dot)
      gpuSparkNodes.append(dot)
    }
    for (idx, node) in gpuSparkNodes.enumerated() {
      guard idx < sparkParticles.count else {
        node.isHidden = true
        continue
      }
      let p = sparkParticles[idx]
      let u = CGFloat(min(1.0, max(0.0, p.life / max(0.01, p.maxLife))))
      let alpha = Float(max(0.0, 1.0 - u * u))
      let r = p.radius * (1.0 - u * 0.35)
      node.isHidden = alpha <= 0.01
      node.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
      node.cornerRadius = r
      node.position = CGPoint(x: p.x, y: p.y)
      node.backgroundColor = p.color.cgColor
      node.opacity = alpha
    }
  }

  private func syncGPULeftQuickAddLayer() {
    guard showsLeftQuickAdd && quickAddAlpha > 0.02 else {
      gpuLeftQuickAddLayer.isHidden = true
      return
    }
    gpuLeftQuickAddLayer.isHidden = false
    gpuLeftQuickAddLayer.opacity = Float(quickAddAlpha)
    let r = leftQuickAddRect
    gpuLeftQuickAddLayer.frame = r
    let localRect = CGRect(origin: .zero, size: r.size)
    gpuLeftQuickAddLayer.path = CGPath(ellipseIn: localRect.insetBy(dx: 0.5, dy: 0.5), transform: nil)
    let fill = quickAddHovered
      ? ThemeColorParser.nsColor(hex: theme.quickAddHoverHex, alpha: 0.96)
      : ThemeColorParser.nsColor(hex: theme.quickAddFillHex, alpha: theme.quickAddFillAlpha)
    let stroke = ThemeColorParser.nsColor(hex: theme.bubbleBorderHex, alpha: quickAddHovered ? 0.45 : 0.24)
    gpuLeftQuickAddLayer.fillColor = fill.cgColor
    gpuLeftQuickAddLayer.strokeColor = stroke.cgColor
    gpuLeftQuickAddLayer.lineWidth = 1.0

    let plusColor = quickAddHovered
      ? ThemeColorParser.nsColor(hex: theme.quickAddHoverIconHex)
      : ThemeColorParser.nsColor(hex: theme.quickAddIconHex)
    let plusPath = CGMutablePath()
    let cx = localRect.midX
    let cy = localRect.midY
    plusPath.move(to: CGPoint(x: cx - 5.2, y: cy))
    plusPath.addLine(to: CGPoint(x: cx + 5.2, y: cy))
    plusPath.move(to: CGPoint(x: cx, y: cy - 5.2))
    plusPath.addLine(to: CGPoint(x: cx, y: cy + 5.2))
    gpuLeftQuickAddPlusLayer.frame = localRect
    gpuLeftQuickAddPlusLayer.path = plusPath
    gpuLeftQuickAddPlusLayer.strokeColor = plusColor.cgColor
  }

  private static func makeThinkingClayBeadTexture() -> CGImage? {
    let dim = 48
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }
    let r = CGFloat(dim) * 0.42
    let center = CGPoint(x: CGFloat(dim) * 0.5, y: CGFloat(dim) * 0.5)
    let gradColors = [
      CGColor(srgbRed: 1.00, green: 0.985, blue: 0.92, alpha: 0.96),
      CGColor(srgbRed: 0.95, green: 0.85, blue: 0.62, alpha: 0.92),
      CGColor(srgbRed: 0.84, green: 0.66, blue: 0.32, alpha: 0.85),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 0.62, 1.0]) {
      ctx.saveGState()
      ctx.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
      ctx.clip()
      ctx.drawRadialGradient(
        grad,
        startCenter: CGPoint(x: center.x - r * 0.28, y: center.y + r * 0.30),
        startRadius: r * 0.08,
        endCenter: center,
        endRadius: r * 1.05,
        options: [.drawsAfterEndLocation]
      )
      ctx.restoreGState()
    }
    return ctx.makeImage()
  }

  private func syncGPUOutgoingEyeSublayers(
    spriteSize: CGSize,
    sockets: [EyeSocketSpec],
    lookX gx: CGFloat,
    lookY gy: CGFloat,
    effectiveLid lid: CGFloat
  ) {
    let scaleFactor = NSScreen.main?.backingScaleFactor ?? 2.0
    while gpuOutgoingEyeSocketLayers.count < sockets.count {
      let clip = CALayer()
      clip.contentsScale = scaleFactor
      let mask = CAShapeLayer()
      mask.fillColor = NSColor.white.cgColor
      clip.mask = mask

      let pupil = CALayer()
      pupil.contents = Self.clayPupilCGImage
      pupil.contentsGravity = .resize
      pupil.magnificationFilter = .trilinear
      pupil.minificationFilter = .trilinear
      pupil.contentsScale = scaleFactor
      clip.addSublayer(pupil)

      let eyelid = CALayer()
      eyelid.contents = Self.greenEyelidCGImage
      eyelid.contentsGravity = .resize
      eyelid.magnificationFilter = .trilinear
      eyelid.minificationFilter = .trilinear
      eyelid.contentsScale = scaleFactor
      eyelid.isHidden = true
      clip.addSublayer(eyelid)

      gpuOutgoingSpriteLayer.addSublayer(clip)
      gpuOutgoingEyeSocketLayers.append((clip: clip, mask: mask, pupil: pupil, eyelid: eyelid))
    }

    let layoutKey = "\(Int(round(spriteSize.width * 4)))|\(Int(round(spriteSize.height * 4)))|\(sockets.count)"
    let needsGeometryUpdate = (layoutKey != lastGPUOutgoingEyeLayoutKey)
    if needsGeometryUpdate {
      lastGPUOutgoingEyeLayoutKey = layoutKey
    }

    for i in 0..<gpuOutgoingEyeSocketLayers.count {
      let entry = gpuOutgoingEyeSocketLayers[i]
      guard i < sockets.count else {
        entry.clip.isHidden = true
        continue
      }
      let s = sockets[i]
      let sx = CGFloat(s.irisCX) * spriteSize.width
      let sy = (1.0 - CGFloat(s.irisCY)) * spriteSize.height
      let rx = max(2.0, CGFloat(s.irisRX) * spriteSize.width)
      let ry = max(2.0, CGFloat(s.irisRY) * spriteSize.height)
      let prx = max(1.5, CGFloat(s.pupilRX) * spriteSize.width)
      let pry = max(1.5, CGFloat(s.pupilRY) * spriteSize.height)
      let tx = CGFloat(s.travelX) * spriteSize.width
      let ty = CGFloat(s.travelY) * spriteSize.height

      entry.clip.isHidden = false
      if needsGeometryUpdate {
        let clipBounds = CGRect(x: 0, y: 0, width: rx * 2.0, height: ry * 2.0)
        entry.clip.bounds = clipBounds
        entry.clip.position = CGPoint(x: sx, y: sy)
        entry.mask.frame = clipBounds
        entry.mask.path = CGPath(ellipseIn: clipBounds, transform: nil)
        entry.pupil.bounds = CGRect(x: 0, y: 0, width: prx * 2.12, height: pry * 2.12)
        entry.eyelid.bounds = CGRect(x: 0, y: 0, width: rx * 2.16, height: ry * 2.22)
      }
      entry.pupil.position = CGPoint(x: rx + max(-1.0, min(1.0, gx)) * tx, y: ry + max(-1.0, min(1.0, gy)) * ty)
      if lid > 0.006 {
        entry.eyelid.isHidden = false
        let lidH = ry * 2.22
        let openCenterY = ry * 2.0 + lidH * 0.5 + 1.0
        let closedCenterY = ry * 0.94
        entry.eyelid.position = CGPoint(x: rx, y: openCenterY + (closedCenterY - openCenterY) * min(1.0, lid))
      } else {
        entry.eyelid.isHidden = true
      }
    }
  }

  private func syncGPULivingEyeSublayers(spriteSize: CGSize, sockets: [EyeSocketSpec]) {
    let scaleFactor = NSScreen.main?.backingScaleFactor ?? 2.0
    while gpuEyeSocketLayers.count < sockets.count {
      let clip = CALayer()
      clip.contentsScale = scaleFactor
      let mask = CAShapeLayer()
      mask.fillColor = NSColor.white.cgColor
      clip.mask = mask

      let pupil = CALayer()
      pupil.contents = Self.clayPupilCGImage
      pupil.contentsGravity = .resize
      pupil.magnificationFilter = .trilinear
      pupil.minificationFilter = .trilinear
      pupil.contentsScale = scaleFactor
      clip.addSublayer(pupil)

      let eyelid = CALayer()
      eyelid.contents = Self.greenEyelidCGImage
      eyelid.contentsGravity = .resize
      eyelid.magnificationFilter = .trilinear
      eyelid.minificationFilter = .trilinear
      eyelid.contentsScale = scaleFactor
      eyelid.isHidden = true
      clip.addSublayer(eyelid)

      gpuSpriteLayer.addSublayer(clip)
      gpuEyeSocketLayers.append((clip: clip, mask: mask, pupil: pupil, eyelid: eyelid))
    }

    let layoutKey = "\(Int(round(spriteSize.width * 4)))|\(Int(round(spriteSize.height * 4)))|\(effectiveLivingEmotionKey)|\(sockets.count)"
    let needsGeometryUpdate = (layoutKey != lastGPUEyeLayoutKey)
    if needsGeometryUpdate {
      lastGPUEyeLayoutKey = layoutKey
    }

    let effectiveLid = max(
      livingBlinkLidProgress,
      max(shyLidDroop, max(emotionRestingLidDroop, max(rubWarmupLidDroop, thinkingLidDroop)))
    )

    for i in 0..<gpuEyeSocketLayers.count {
      let entry = gpuEyeSocketLayers[i]
      guard i < sockets.count else {
        entry.clip.isHidden = true
        continue
      }
      let s = sockets[i]
      let sx = CGFloat(s.irisCX) * spriteSize.width
      // CoreAnimation NSView layer uses bottom-up Y, while EyeSocketSpec.irisCY is top-down (0 = top)
      let sy = (1.0 - CGFloat(s.irisCY)) * spriteSize.height
      let rx = max(2.0, CGFloat(s.irisRX) * spriteSize.width)
      let ry = max(2.0, CGFloat(s.irisRY) * spriteSize.height)
      let prx = max(1.5, CGFloat(s.pupilRX) * spriteSize.width)
      let pry = max(1.5, CGFloat(s.pupilRY) * spriteSize.height)
      let tx = CGFloat(s.travelX) * spriteSize.width
      let ty = CGFloat(s.travelY) * spriteSize.height

      entry.clip.isHidden = false
      if needsGeometryUpdate {
        let clipBounds = CGRect(x: 0, y: 0, width: rx * 2.0, height: ry * 2.0)
        entry.clip.bounds = clipBounds
        entry.clip.position = CGPoint(x: sx, y: sy)
        entry.mask.frame = clipBounds
        entry.mask.path = CGPath(ellipseIn: clipBounds, transform: nil)
        // 2.12x diameter matches exact glossy jet-black frog pupil scale of 奶娃豆包四视图
        entry.pupil.bounds = CGRect(x: 0, y: 0, width: prx * 2.12, height: pry * 2.12)
        entry.eyelid.bounds = CGRect(x: 0, y: 0, width: rx * 2.16, height: ry * 2.22)
      }

      // Clamp radial travel smoothly within the elliptical eye socket
      let ox = max(-1.0, min(1.0, lookX)) * tx
      let oy = max(-1.0, min(1.0, lookY)) * ty
      entry.pupil.position = CGPoint(x: rx + ox, y: ry + oy)

      // Smooth 60fps 3D vivid-green eyelid slide (in CoreAnimation bottom-up coords, top of clip is y = 2*ry)
      if effectiveLid > 0.006 {
        entry.eyelid.isHidden = false
        let lidH = ry * 2.22
        let openCenterY = ry * 2.0 + lidH * 0.5 + 1.0
        let closedCenterY = ry * 0.94
        let lidY = openCenterY + (closedCenterY - openCenterY) * min(1.0, effectiveLid)
        entry.eyelid.position = CGPoint(x: rx, y: lidY)
      } else {
        entry.eyelid.isHidden = true
      }
    }
  }

  /// CPU fallback drawing of the exact same glossy frog pupils + 3D green eyelids when a speech bubble temporarily leaves GPU fast path.
  private func drawLivingClayPupils(
    sockets: [EyeSocketSpec],
    in spriteRect: NSRect,
    ctx: CGContext,
    alpha: CGFloat,
    lookXOverride: CGFloat? = nil,
    lookYOverride: CGFloat? = nil,
    effectiveLidOverride: CGFloat? = nil
  ) {
    guard let pupilCG = Self.clayPupilCGImage, alpha > 0.01 else { return }
    let lx = lookXOverride ?? lookX
    let ly = lookYOverride ?? lookY
    let effectiveLid = effectiveLidOverride ?? max(
      livingBlinkLidProgress,
      max(shyLidDroop, max(emotionRestingLidDroop, thinkingLidDroop))
    )
    ctx.saveGState()
    ctx.setAlpha(alpha)
    for s in sockets {
      let sx = spriteRect.minX + CGFloat(s.irisCX) * spriteRect.width
      let sy = spriteRect.minY + (1.0 - CGFloat(s.irisCY)) * spriteRect.height
      let rx = max(2.0, CGFloat(s.irisRX) * spriteRect.width)
      let ry = max(2.0, CGFloat(s.irisRY) * spriteRect.height)
      let prx = max(1.5, CGFloat(s.pupilRX) * spriteRect.width)
      let pry = max(1.5, CGFloat(s.pupilRY) * spriteRect.height)
      let tx = CGFloat(s.travelX) * spriteRect.width
      let ty = CGFloat(s.travelY) * spriteRect.height

      ctx.saveGState()
      ctx.addEllipse(in: CGRect(x: sx - rx, y: sy - ry, width: rx * 2.0, height: ry * 2.0))
      ctx.clip()
      let px = sx + max(-1.0, min(1.0, lx)) * tx
      let py = sy + max(-1.0, min(1.0, ly)) * ty
      let pw = prx * 2.12
      let ph = pry * 2.12
      ctx.draw(pupilCG, in: CGRect(x: px - pw * 0.5, y: py - ph * 0.5, width: pw, height: ph))
      if effectiveLid > 0.006, let lidCG = Self.greenEyelidCGImage {
        let lw = rx * 2.16
        let lh = ry * 2.22
        let openCenterY = sy + ry + lh * 0.5 + 1.0
        let closedCenterY = sy - ry * 0.06
        let ly = openCenterY + (closedCenterY - openCenterY) * min(1.0, effectiveLid)
        ctx.draw(lidCG, in: CGRect(x: sx - lw * 0.5, y: ly - lh * 0.5, width: lw, height: lh))
      }
      ctx.restoreGState()
    }
    ctx.restoreGState()
  }

  /// Synthesizes a 128x128 Retina glossy jet-black frog pupil matching original 奶娃豆包四视图 1:1
  /// (deep obsidian core, subtle soft outer feather, crisp upper-left white specular catchlight dot).
  private static func makeClayPupilTexture() -> CGImage? {
    let dim = 128
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
      return nil
    }
    let center = CGPoint(x: CGFloat(dim) * 0.5, y: CGFloat(dim) * 0.5)
    let radius = CGFloat(dim) * 0.49
    let colors: [CGColor] = [
      NSColor(calibratedRed: 0.045, green: 0.050, blue: 0.042, alpha: 0.995).cgColor,
      NSColor(calibratedRed: 0.060, green: 0.065, blue: 0.055, alpha: 0.990).cgColor,
      NSColor(calibratedRed: 0.110, green: 0.120, blue: 0.095, alpha: 0.720).cgColor,
      NSColor(calibratedRed: 0.130, green: 0.145, blue: 0.110, alpha: 0.0).cgColor,
    ]
    let locs: [CGFloat] = [0.0, 0.80, 0.92, 1.0]
    if let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs) {
      ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    // Crisp bright upper-left catchlight dot matching 奶娃豆包四视图 glossy frog eyes (CGContext is bottom-up so +Y is UP)
    let hiCenter = CGPoint(x: center.x - radius * 0.30, y: center.y + radius * 0.31)
    let hiColors: [CGColor] = [
      NSColor(calibratedRed: 1.0, green: 0.995, blue: 0.985, alpha: 0.96).cgColor,
      NSColor(calibratedRed: 1.0, green: 0.990, blue: 0.970, alpha: 0.55).cgColor,
      NSColor(calibratedRed: 1.0, green: 0.985, blue: 0.960, alpha: 0.0).cgColor,
    ]
    if let hiGrad = CGGradient(colorsSpace: cs, colors: hiColors as CFArray, locations: [0.0, 0.52, 1.0]) {
      ctx.drawRadialGradient(hiGrad, startCenter: hiCenter, startRadius: 0, endCenter: hiCenter, endRadius: radius * 0.23, options: [])
    }
    return ctx.makeImage()
  }

  /// Synthesizes a 128x128 3D-shaded vivid leaf-green eyelid dome (#89BD5D) with soft curved olive-green
  /// leading crease rim so 60fps blinks and INFP shy upper-lid droops keep iconic green frog eye ovals intact.
  private static func makeGreenEyelidTexture() -> CGImage? {
    let dim = 128
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
      return nil
    }
    let w = CGFloat(dim)
    let h = CGFloat(dim)
    // Fill upper curved dome in bottom-up CG coords (bottom edge bows gently downward in center like a natural eyelid)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: h))
    path.addLine(to: CGPoint(x: w, y: h))
    path.addLine(to: CGPoint(x: w, y: h * 0.14))
    path.addQuadCurve(to: CGPoint(x: 0, y: h * 0.14), control: CGPoint(x: w * 0.5, y: h * 0.02))
    path.closeSubpath()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let lidColors: [CGColor] = [
      NSColor(calibratedRed: 0.585, green: 0.780, blue: 0.415, alpha: 1.0).cgColor,
      NSColor(calibratedRed: 0.530, green: 0.725, blue: 0.365, alpha: 1.0).cgColor,
      NSColor(calibratedRed: 0.435, green: 0.615, blue: 0.295, alpha: 1.0).cgColor,
    ]
    if let grad = CGGradient(colorsSpace: cs, colors: lidColors as CFArray, locations: [0.0, 0.68, 1.0]) {
      ctx.drawLinearGradient(grad, start: CGPoint(x: w * 0.42, y: h), end: CGPoint(x: w * 0.55, y: h * 0.04), options: [])
    }
    ctx.restoreGState()
    // Delicate matte olive-green curved crease shadow along bottom rim
    let crease = CGMutablePath()
    crease.move(to: CGPoint(x: w * 0.06, y: h * 0.14))
    crease.addQuadCurve(to: CGPoint(x: w * 0.94, y: h * 0.14), control: CGPoint(x: w * 0.5, y: h * 0.03))
    ctx.setStrokeColor(NSColor(calibratedRed: 0.255, green: 0.365, blue: 0.175, alpha: 0.68).cgColor)
    ctx.setLineWidth(3.2)
    ctx.setLineCap(.round)
    ctx.addPath(crease)
    ctx.strokePath()
    return ctx.makeImage()
  }

  private func easedMorphProgress(_ morph: ActiveSpriteMorph) -> CGFloat {
    let u = max(0.0, min(1.0, CGFloat(morph.elapsed / max(0.001, morph.duration))))
    switch morph.curve {
    case "linear":
      return u
    case "spring":
      // Smooth slight ease-out curve matching clay elasticity
      return 1.0 - pow(1.0 - u, 2.4)
    default:
      // Cubic smoothstep easeInOut
      return u * u * (3.0 - 2.0 * u)
    }
  }

  func computeCanonicalSpriteGeometry(for img: NSImage, rig: PoseRigSpec?, physics: [String: Double]? = nil) -> (width: CGFloat, height: CGFloat, baselineLift: CGFloat) {
    let canonicalH = bounds.height * renderedHeightRatio
    let spriteScale = CGFloat(rig?.scaleFactor ?? 1.0)
    let params = physics ?? currentFormManifest?.physicsParams ?? [:]
    var baseH = canonicalH * spriteScale * CGFloat(params["growthScale"] ?? 1) / CGFloat(max(0.1, params["canvasOccupancy"] ?? 1))
    var baseW = baseH * (img.size.width / max(1.0, img.size.height))
    let maxSafeW = bounds.width * 0.96
    if baseW > maxSafeW {
      let k = maxSafeW / baseW
      baseW *= k
      baseH *= k
    }
    // Window-ledge sitting shifts the outer ActorSlotPanel downward (`primarySeatLocalY`) so
    // butt + palms rest flush on the window top edge while dangling webbed feet stay 100% unclipped inside panel bounds!
    let baselineLift = baseH * CGFloat(rig?.baselineY ?? params["canonicalBaselineY"] ?? 0.0)
    return (baseW, baseH, baselineLift)
  }

  private func lookupAttachmentSpec(_ idOrAsset: String) -> AttachmentItemSpec? {
    if let direct = currentAttachmentCatalog[idOrAsset] { return direct }
    let base = (idOrAsset as NSString).lastPathComponent
    return currentAttachmentCatalog.values.first {
      $0.itemId == base || ($0.asset as NSString).lastPathComponent == base
    }
  }

  private struct ResolvedAttachmentDraw {
    let image: NSImage
    let cx: CGFloat
    let cy: CGFloat
    let aw: CGFloat
    let ah: CGFloat
    let anchorX: CGFloat
    let anchorY: CGFloat
    let rotationRad: CGFloat
    let clipMinX: CGFloat?
    let clipMaxX: CGFloat?
    let zOrder: Int
    let alpha: CGFloat
  }

  private func drawResolvedAttachments(
    in localRect: NSRect,
    ctx: CGContext,
    behindBody: Bool,
    rigOverride: PoseRigSpec? = nil,
    morphFromRig: PoseRigSpec? = nil,
    morphToRig: PoseRigSpec? = nil,
    morphProgress: CGFloat? = nil
  ) {
    let baseKey = (baseImageName as NSString).lastPathComponent
    let rig = rigOverride ?? currentFormManifest?.resolvedPoseRig(forAsset: baseImageName)

    var activeSlots = currentFormSlots
    if let overrides = currentAssetSlotOverrides[baseImageName] ?? currentAssetSlotOverrides[baseKey] {
      for (slotId, spec) in overrides {
        activeSlots[slotId] = spec
      }
    }

    var draws: [ResolvedAttachmentDraw] = []
    for (slotId, img) in equippedAttachmentImages {
      let itemId = equippedAttachmentIds[slotId] ?? ""
      let itemSpec = lookupAttachmentSpec(itemId)

      // 1. Enforce per-form wearable compatibility (e.g. halo only on milk_egg, bib on xiao_naiwa, coat on naiwa!)
      if let itemSpec, let form = currentFormManifest, !itemSpec.isCompatible(withForm: form) {
        continue
      }

      // 2. Smooth 60fps alpha fade for PoseRig per-sprite slot suppression (`hiddenSlots`)!
      let slotAlpha: CGFloat
      if let t = morphProgress {
        let fromHides = morphFromRig?.hides(slotId: slotId) ?? false
        let toHides = morphToRig?.hides(slotId: slotId) ?? false
        if fromHides && toHides {
          continue
        } else if !fromHides && toHides {
          slotAlpha = max(0.0, min(1.0, 1.0 - t))
        } else if fromHides && !toHides {
          slotAlpha = max(0.0, min(1.0, t))
        } else {
          slotAlpha = 1.0
        }
        if slotAlpha <= 0.01 { continue }
      } else {
        if let rig, rig.hides(slotId: slotId) {
          continue
        }
        slotAlpha = 1.0
      }

      let imgAspect = img.size.height / max(1.0, img.size.width)
      let seamClipMinX: CGFloat? = (itemSpec?.clipToPoseSeam == true) ? rig?.clipMinX.map { CGFloat($0) } : nil
      let seamClipMaxX: CGFloat? = (itemSpec?.clipToPoseSeam == true) ? rig?.clipMaxX.map { CGFloat($0) } : nil

      // 3. Prefer Anatomical PoseRig geometric auto-solving (`eyeSpan`, `headWidth`, `bodyWidth`, `bodyBox`)!
      if let rig, let itemSpec {
        let matchesPass = behindBody ? (itemSpec.zOrder < 0) : (itemSpec.zOrder >= 0)
        if !matchesPass { continue }

        switch itemSpec.sizingMode {
        case .eyeSpan:
          if let le = rig.leftEye, let re = rig.rightEye {
            let lx = localRect.minX + localRect.width * CGFloat(le.x)
            let ly = localRect.minY + localRect.height * CGFloat(le.y)
            let rx = localRect.minX + localRect.width * CGFloat(re.x)
            let ry = localRect.minY + localRect.height * CGFloat(re.y)
            let cx = (lx + rx) * 0.5
            let cy = (ly + ry) * 0.5
            let eyeSpan = hypot(rx - lx, ry - ly)
            let aw = eyeSpan / CGFloat(max(0.15, itemSpec.widthRatio))
            let ah = aw * imgAspect
            let rot = atan2(ry - ly, rx - lx)
            let lift = ah * CGFloat(itemSpec.liftOffsetRatio)
            let nx = -sin(rot)
            let ny = cos(rot)
            draws.append(ResolvedAttachmentDraw(
              image: img, cx: cx + nx * lift, cy: cy + ny * lift,
              aw: aw, ah: ah,
              anchorX: CGFloat(itemSpec.anchorX), anchorY: CGFloat(itemSpec.anchorY),
              rotationRad: rot, clipMinX: seamClipMinX, clipMaxX: seamClipMaxX, zOrder: itemSpec.zOrder, alpha: slotAlpha
            ))
            continue
          }
        case .headWidth:
          if let ht = rig.headTop, let hw = rig.headWidth {
            let cx = localRect.minX + localRect.width * CGFloat(ht.x)
            let cy = localRect.minY + localRect.height * CGFloat(ht.y)
            let aw = (localRect.width * CGFloat(hw)) * CGFloat(itemSpec.widthRatio)
            let ah = aw * imgAspect
            let rot = CGFloat((rig.headTiltDeg ?? 0.0) * .pi / 180.0)
            let lift = ah * CGFloat(itemSpec.liftOffsetRatio)
            let nx = -sin(rot)
            let ny = cos(rot)
            draws.append(ResolvedAttachmentDraw(
              image: img, cx: cx + nx * lift, cy: cy + ny * lift,
              aw: aw, ah: ah,
              anchorX: CGFloat(itemSpec.anchorX), anchorY: CGFloat(itemSpec.anchorY),
              rotationRad: rot, clipMinX: seamClipMinX, clipMaxX: seamClipMaxX, zOrder: itemSpec.zOrder, alpha: slotAlpha
            ))
            continue
          }
        case .bodyWidth:
          if let nk = rig.neck, let bw = rig.bodyWidth {
            let cx = localRect.minX + localRect.width * CGFloat(nk.x)
            let cy = localRect.minY + localRect.height * CGFloat(nk.y)
            let aw = (localRect.width * CGFloat(bw)) * CGFloat(itemSpec.widthRatio)
            let ah = aw * imgAspect
            let rot = CGFloat((rig.torsoTiltDeg ?? rig.headTiltDeg ?? 0.0) * .pi / 180.0)
            let lift = ah * CGFloat(itemSpec.liftOffsetRatio)
            let nx = -sin(rot)
            let ny = cos(rot)
            draws.append(ResolvedAttachmentDraw(
              image: img, cx: cx + nx * lift, cy: cy + ny * lift,
              aw: aw, ah: ah,
              anchorX: CGFloat(itemSpec.anchorX), anchorY: CGFloat(itemSpec.anchorY),
              rotationRad: rot, clipMinX: seamClipMinX, clipMaxX: seamClipMaxX, zOrder: itemSpec.zOrder, alpha: slotAlpha
            ))
            continue
          }
        case .bodyBox:
          if let torso = rig.torso, let bw = rig.bodyWidth {
            let cx = localRect.minX + localRect.width * CGFloat(torso.x)
            let cy = localRect.minY + localRect.height * CGFloat(torso.y)
            let aw = (localRect.width * CGFloat(bw)) * CGFloat(itemSpec.widthRatio)
            let naturalH = aw * imgAspect
            let ah: CGFloat
            if let th = rig.torsoHeight, th > 0.05 {
              let targetH = localRect.height * CGFloat(th) * CGFloat(itemSpec.heightRatio ?? 1.0)
              // Conform smoothly to crouch/zen torso height while guarding against extreme distortion
              ah = min(naturalH * 1.18, max(naturalH * 0.72, targetH))
            } else {
              ah = naturalH
            }
            let rot = CGFloat((rig.torsoTiltDeg ?? rig.headTiltDeg ?? 0.0) * .pi / 180.0)
            let lift = ah * CGFloat(itemSpec.liftOffsetRatio)
            let nx = -sin(rot)
            let ny = cos(rot)
            draws.append(ResolvedAttachmentDraw(
              image: img, cx: cx + nx * lift, cy: cy + ny * lift,
              aw: aw, ah: ah,
              anchorX: CGFloat(itemSpec.anchorX), anchorY: CGFloat(itemSpec.anchorY),
              rotationRad: rot, clipMinX: seamClipMinX, clipMaxX: seamClipMaxX, zOrder: itemSpec.zOrder, alpha: slotAlpha
            ))
            continue
          }
        case .spriteHeight:
          break
        }
      }

      // 4. Backwards-compatible fallback to legacy AttachmentSlotSpec
      guard let slot = activeSlots[slotId], slot.visible else { continue }
      let matchesPass = behindBody ? (slot.zOrder < 0) : (slot.zOrder >= 0)
      if !matchesPass { continue }
      let cx = localRect.minX + localRect.width * CGFloat(slot.normalizedX)
      let cy = localRect.minY + localRect.height * CGFloat(slot.normalizedY)
      let aw = localRect.height * 0.28 * CGFloat(slot.scale)
      let ah = aw * imgAspect
      draws.append(ResolvedAttachmentDraw(
        image: img, cx: cx, cy: cy, aw: aw, ah: ah,
        anchorX: CGFloat(slot.anchorX), anchorY: CGFloat(slot.anchorY),
        rotationRad: CGFloat(slot.rotationDeg * .pi / 180.0),
        clipMinX: seamClipMinX, clipMaxX: seamClipMaxX, zOrder: slot.zOrder, alpha: slotAlpha
      ))
    }

    guard !draws.isEmpty else { return }
    draws.sort { $0.zOrder < $1.zOrder }

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3.0, color: NSColor.black.withAlphaComponent(0.18).cgColor)
    for item in draws {
      ctx.saveGState()
      if item.clipMinX != nil || item.clipMaxX != nil {
        let minX = localRect.minX + localRect.width * (item.clipMinX ?? -1.0)
        let maxX = localRect.minX + localRect.width * (item.clipMaxX ?? 2.0)
        let clipRect = CGRect(
          x: minX,
          y: localRect.minY - localRect.height,
          width: max(0, maxX - minX),
          height: localRect.height * 3.0
        )
        ctx.clip(to: clipRect)
      }
      ctx.translateBy(x: item.cx, y: item.cy)
      if abs(item.rotationRad) > 0.0005 {
        ctx.rotate(by: item.rotationRad)
      }
      let aRect = NSRect(
        x: -item.aw * item.anchorX,
        y: -item.ah * item.anchorY,
        width: item.aw,
        height: item.ah
      )
      item.image.draw(in: aRect, from: .zero, operation: .sourceOver, fraction: item.alpha)
      ctx.restoreGState()
    }
    ctx.restoreGState()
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
    let view = LayeredPetView(frame: NSRect(origin: .zero, size: cellSize), actorId: "diag")
    view.renderedHeightRatio = 0.62
    view.baseVerticalOffset = -18.0
    view.updateFormContext(form, attachmentCatalog: attachmentCatalog)
    view.updateLiveEyes(form.liveEyes)
    let recipe = PerformanceRecipe(intentId: "diag.\(spriteName)", channels: [.pose], visualAsset: spriteName)
    let perf = ResolvedPerformance(
      actorId: "diag",
      formId: form.formId,
      requestedIntent: recipe.intentId,
      resolvedIntent: recipe.intentId,
      didFallback: false,
      recipe: recipe,
      resolvedText: nil,
      resolvedAudioURL: nil,
      audioAllowed: false,
      assetBaseDirectories: baseDirectories
    )
    let state = ComposedActorState(
      actorId: "diag",
      formId: form.formId,
      pose: perf,
      equippedAttachments: equippedAttachments
    )
    view.apply(state: state)
    view.activeMorph = nil
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    let out = NSImage(size: cellSize)
    out.addRepresentation(rep)
    return out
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
    let view = LayeredPetView(frame: NSRect(origin: .zero, size: cellSize), actorId: "diag")
    view.renderedHeightRatio = 0.62
    view.baseVerticalOffset = -14.0
    view.updateFormContext(form, attachmentCatalog: attachmentCatalog)
    view.updateLiveEyes(form.liveEyes)

    let fromRecipe = PerformanceRecipe(intentId: "diag.from", channels: [.pose], visualAsset: fromSprite)
    let fromPerf = ResolvedPerformance(
      actorId: "diag", formId: form.formId, requestedIntent: fromRecipe.intentId,
      resolvedIntent: fromRecipe.intentId, didFallback: false, recipe: fromRecipe,
      resolvedText: nil, resolvedAudioURL: nil, audioAllowed: false, assetBaseDirectories: baseDirectories
    )
    view.apply(state: ComposedActorState(actorId: "diag", formId: form.formId, pose: fromPerf, equippedAttachments: equippedAttachments))
    view.activeMorph = nil

    if t > 0.001 {
      let toRecipe = PerformanceRecipe(intentId: "diag.to", channels: [.pose], visualAsset: toSprite)
      let toPerf = ResolvedPerformance(
        actorId: "diag", formId: form.formId, requestedIntent: toRecipe.intentId,
        resolvedIntent: toRecipe.intentId, didFallback: false, recipe: toRecipe,
        resolvedText: nil, resolvedAudioURL: nil, audioAllowed: false, assetBaseDirectories: baseDirectories
      )
      let tr = PoseTransitionSpec(fromIntent: "diag.from", toIntent: "diag.to", blendDuration: 1.0, springImpulse: 0.0)
      view.apply(state: ComposedActorState(actorId: "diag", formId: form.formId, pose: toPerf, transition: tr, equippedAttachments: equippedAttachments))
      if t >= 0.999 {
        view.activeMorph = nil
      } else if var m = view.activeMorph {
        m.elapsed = t
        view.activeMorph = m
      }
    }

    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    let out = NSImage(size: cellSize)
    out.addRepresentation(rep)
    return out
  }

  private func matchesAssetName(_ current: String, target: String) -> Bool {
    let lhs = (current as NSString).lastPathComponent
    let rhs = (target as NSString).lastPathComponent
    return !lhs.isEmpty && lhs == rhs
  }

  private func drawLiveEyes(rig: LiveEyeRigSpec, in localRect: NSRect, ctx: CGContext, alpha: CGFloat = 1.0) {
    ctx.saveGState()
    if alpha < 0.999 {
      ctx.setAlpha(alpha)
    }
    // Disable body ambient shadow so pupils & catchlights stay razor-crisp
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    let pupilColor = NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.07, alpha: 0.96).cgColor
    let catchlightColor = NSColor(calibratedRed: 1.0, green: 0.99, blue: 0.96, alpha: 0.88).cgColor
    let eyelidColor = NSColor(calibratedRed: 0.94, green: 0.80, blue: 0.28, alpha: 1.0).cgColor
    let lashColor = NSColor(calibratedRed: 0.36, green: 0.30, blue: 0.14, alpha: 0.65).cgColor

    for socket in rig.sockets {
      let cx = localRect.minX + CGFloat(socket.irisCX) * localRect.width
      // AppKit NSView y=0 is bottom; EyeSocketSpec.irisCY is image-top-origin (0..1)
      let cy = localRect.maxY - CGFloat(socket.irisCY) * localRect.height
      let irx = CGFloat(socket.irisRX) * localRect.width
      let iry = CGFloat(socket.irisRY) * localRect.height
      let prx = CGFloat(socket.pupilRX) * localRect.width
      let pry = CGFloat(socket.pupilRY) * localRect.height
      let tx = CGFloat(socket.travelX) * localRect.width
      let ty = CGFloat(socket.travelY) * localRect.height

      let irisRect = CGRect(x: cx - irx, y: cy - iry, width: irx * 2, height: iry * 2)

      ctx.saveGState()
      ctx.addEllipse(in: irisRect)
      ctx.clip()

      // Smooth cursor-tracking pupil
      let px = cx + mirrorSign * lookX * tx
      let py = cy + lookY * ty
      let pupilRect = CGRect(x: px - prx, y: py - pry, width: prx * 2, height: pry * 2)
      ctx.setFillColor(pupilColor)
      ctx.fillEllipse(in: pupilRect)

      // Primary + subtle secondary specular catchlights so pupils stay lively and expressive at every scale
      let cr = max(0.95, prx * 0.36)
      let catchRect = CGRect(
        x: px - prx * 0.32 - cr,
        y: py + pry * 0.28 - cr,
        width: cr * 2,
        height: cr * 2
      )
      ctx.setFillColor(catchlightColor)
      ctx.fillEllipse(in: catchRect)

      let cr2 = max(0.55, prx * 0.18)
      let catchRect2 = CGRect(
        x: px + prx * 0.32 - cr2,
        y: py - pry * 0.30 - cr2,
        width: cr2 * 2,
        height: cr2 * 2
      )
      ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.99, blue: 0.94, alpha: 0.48).cgColor)
      ctx.fillEllipse(in: catchRect2)

      // Soft warm yellow blinking eyelid descending from upper rim
      if blinkProgress > 0.02 {
        let lidHeight = irisRect.height * min(1.06, blinkProgress * 1.04)
        let lidBottomY = irisRect.maxY - lidHeight
        let lidRect = CGRect(
          x: irisRect.minX - 1,
          y: lidBottomY,
          width: irisRect.width + 2,
          height: lidHeight + 1
        )
        ctx.setFillColor(eyelidColor)
        ctx.fill(lidRect)

        ctx.setStrokeColor(lashColor)
        ctx.setLineWidth(max(0.8, irx * 0.16))
        ctx.move(to: CGPoint(x: irisRect.minX, y: lidBottomY))
        ctx.addLine(to: CGPoint(x: irisRect.maxX, y: lidBottomY))
        ctx.strokePath()
      }

      ctx.restoreGState()
    }

    ctx.restoreGState()
  }

  private func drawLeftQuickAdd(in ctx: CGContext) {
    ctx.saveGState()
    ctx.setAlpha(quickAddAlpha)
    let r = leftQuickAddRect
    let fill = quickAddHovered
      ? ThemeColorParser.nsColor(hex: theme.quickAddHoverHex, alpha: 0.96)
      : ThemeColorParser.nsColor(hex: theme.quickAddFillHex, alpha: theme.quickAddFillAlpha)
    fill.setFill()
    NSBezierPath(ovalIn: r).fill()

    let stroke = ThemeColorParser.nsColor(hex: theme.bubbleBorderHex, alpha: quickAddHovered ? 0.45 : 0.24)
    stroke.setStroke()
    NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).stroke()

    let plusColor = quickAddHovered
      ? ThemeColorParser.nsColor(hex: theme.quickAddHoverIconHex)
      : ThemeColorParser.nsColor(hex: theme.quickAddIconHex)
    ctx.setStrokeColor(plusColor.cgColor)
    ctx.setLineWidth(1.9)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: r.midX - 5.2, y: r.midY))
    ctx.addLine(to: CGPoint(x: r.midX + 5.2, y: r.midY))
    ctx.move(to: CGPoint(x: r.midX, y: r.midY - 5.2))
    ctx.addLine(to: CGPoint(x: r.midX, y: r.midY + 5.2))
    ctx.strokePath()
    ctx.restoreGState()
  }

  private var isSpringActiveForDraw: Bool {
    abs(squashPos) > 0.002 || abs(squashVel) > 0.005
  }

  var visualURLResolver: ((String) -> URL?)?
  var pluginAudioOwner: ((URL) -> String?)?

  private func resolveSafeAsset<T>(
    named name: String, baseDirectories: [URL], load: (URL) -> T?
  ) -> T? {
    if name.hasPrefix("plugin://") {
      return (visualURLResolver?(name)).flatMap(load)
    }
    let fm = FileManager.default
    let candidates = [name, "images/\(name)", "\(name).png", "images/\(name).png", "\(name).webp", "images/\(name).webp"]
    for dir in baseDirectories {
      for rel in candidates {
        if let safeURL = PackPathSecurity.resolveSafeURL(relativePath: rel, inside: dir),
           fm.fileExists(atPath: safeURL.path), let asset = load(safeURL) {
          return asset
        }
      }
    }
    return nil
  }

  private func resolveAnimatedClip(named name: String, baseDirectories: [URL]) -> AnimatedWebPClip? {
    if let cached = animatedClipCache[name] { return cached }
    guard let safeURL = resolveSafeAsset(named: name, baseDirectories: baseDirectories, load: { $0 }),
          let clip = AnimatedWebPClip.cached(url: safeURL) else {
      return nil
    }
    animatedClipCache[name] = clip
    return clip
  }

  private struct _PrefetchCacheBox: @unchecked Sendable {
    let cache: NSCache<NSString, CGImage>
  }

  private struct _PrefetchJob: @unchecked Sendable {
    let clip: AnimatedWebPClip
    let patch: AnimatedWebPClip?
    let actualIndex: Int
    let cacheKey: String
  }

  /// Schedules non-blocking 2-worker concurrent, deduplicated off-main-thread decoding of the next 12 frames
  /// of an active `AnimatedWebPClip` AND crosses segment boundaries into `segmentQueue.first` so transition-to-pose
  /// seams land with 0.0ms hitches and zero duplicate work!
  private func scheduleWebPLookaheadPrefetch(
    for segment: FrameSegment,
    around index: Int,
    forceBoundaryWarm: Bool = false
  ) {
    let baseKey = segment.cacheKey(at: index)
    guard forceBoundaryWarm || baseKey != lastPrefetchedBaseKey else { return }
    lastPrefetchedBaseKey = baseKey

    let lookaheadCount = min(18, Int(ceil(12.0 * max(1.0, currentMultiStageSpeedMultiplier))))
    var jobs: [_PrefetchJob] = []
    jobs.reserveCapacity(lookaheadCount + 6)

    if case .animatedClip(_, let clip, let reversed) = segment.source, segment.count > 1 {
      for offset in 1...lookaheadCount {
        let nextTick = index + offset
        if !segment.looping && nextTick >= segment.count { break }
        let nextIdx = segment.index(for: nextTick)
        let keyStr = segment.cacheKey(at: nextIdx)
        if cgImageCache.object(forKey: keyStr as NSString) == nil {
          let actual = reversed ? (clip.frameCount - 1 - nextIdx) : nextIdx
          jobs.append(_PrefetchJob(clip: clip, patch: segment.variantPatch, actualIndex: actual, cacheKey: keyStr))
        }
      }
    }

    // Cross-segment seam pre-warming: whenever approaching the end of a non-looping segment (or on transition start),
    // decode the opening frames of the queued next segment off-main-thread BEFORE the seam fires!
    let remainingInCurrent = max(0, segment.count - 1 - index)
    var staticPathJob: (key: String, url: URL)? = nil
    if !segment.looping,
       let nextSeg = segmentQueue.first,
       (forceBoundaryWarm || remainingInCurrent <= lookaheadCount + 2),
       nextSeg.count > 0 {
      switch nextSeg.source {
      case .animatedClip(_, let nextClip, let nextReversed):
        let nextStart = (pendingChoreography?.intentId == nextSeg.label)
          ? min(max(0, pendingChoreography?.startFrameIndex ?? 0), nextSeg.count - 1)
          : 0
        let warmCount = min(6, nextSeg.count - nextStart)
        for offset in 0..<warmCount {
          let nextIdx = nextSeg.index(for: nextStart + offset)
          let keyStr = nextSeg.cacheKey(at: nextIdx)
          if cgImageCache.object(forKey: keyStr as NSString) == nil {
            let actual = nextReversed ? (nextClip.frameCount - 1 - nextIdx) : nextIdx
            jobs.append(_PrefetchJob(clip: nextClip, patch: nextSeg.variantPatch, actualIndex: actual, cacheKey: keyStr))
          }
        }
      case .paths(let paths):
        if let firstPath = paths.first,
           livingPlateCache[firstPath] == nil,
           cgImageCache.object(forKey: firstPath as NSString) == nil,
           let resolvedURL = resolveSafeAsset(named: firstPath, baseDirectories: nextSeg.baseDirectories, load: { $0 }) {
          staticPathJob = (firstPath, resolvedURL)
        }
      }
    }

    guard !jobs.isEmpty || staticPathJob != nil else { return }
    let cacheBox = _PrefetchCacheBox(cache: cgImageCache)
    let genLock = webpPrefetchGenerationLock
    let inFlightLock = webpPrefetchInFlightLock
    let expectedGen = genLock.withLock { $0 }

    // Deduplicate every frame strictly against `inFlightLock` and dispatch individual frame ops across 2 workers!
    for job in jobs {
      let inserted = inFlightLock.withLock { $0.insert(job.cacheKey).inserted }
      guard inserted else { continue }
      webpPrefetchQueue.addOperation {
        defer { _ = inFlightLock.withLock { $0.remove(job.cacheKey) } }
        if genLock.withLock({ $0 }) != expectedGen { return }
        let nsKey = job.cacheKey as NSString
        if cacheBox.cache.object(forKey: nsKey) != nil { return }
        if let cg = job.clip.decodeCGImage(at: job.actualIndex, replacingRegionWith: job.patch) {
          let cost = max(1, cg.bytesPerRow * cg.height)
          cacheBox.cache.setObject(cg, forKey: nsKey, cost: cost)
        }
      }
    }
    if let staticJob = staticPathJob {
      let inserted = inFlightLock.withLock { $0.insert(staticJob.key).inserted }
      if inserted {
        webpPrefetchQueue.addOperation {
          defer { _ = inFlightLock.withLock { $0.remove(staticJob.key) } }
          guard genLock.withLock({ $0 }) == expectedGen else { return }
          let nsKey = staticJob.key as NSString
          if cacheBox.cache.object(forKey: nsKey) == nil,
             let src = CGImageSourceCreateWithURL(staticJob.url as CFURL, nil),
             let rawCG = CGImageSourceCreateImageAtIndex(src, 0, [
               kCGImageSourceShouldCacheImmediately: true,
               kCGImageSourceShouldCache: true,
             ] as CFDictionary),
             let cg = Self.materializeNativeBGRA(rawCG) {
            let cost = max(1, cg.bytesPerRow * cg.height)
            cacheBox.cache.setObject(cg, forKey: nsKey, cost: cost)
          }
        }
      }
    }
  }

  private func resolveFrameImage(in segment: FrameSegment, at index: Int) -> NSImage? {
    guard index >= 0 && index < segment.count else { return nil }
    switch segment.source {
    case .paths(let paths):
      let path = paths[index]
      let nsPath = path as NSString
      lastDecodeWasCacheHit = (
        livingPlateCache[path] != nil
          || imageCache.object(forKey: nsPath) != nil
          || cgImageCache.object(forKey: nsPath) != nil
      )
      return resolveSafeImage(named: path, baseDirectories: segment.baseDirectories)
    case .animatedClip(let assetPath, let clip, let reversed):
      let actualIndex = reversed ? (clip.frameCount - 1 - index) : index
      let cacheKey = segment.cacheKey(at: index) as NSString
      scheduleWebPLookaheadPrefetch(for: segment, around: index)
      if let cached = imageCache.object(forKey: cacheKey) {
        lastDecodeWasCacheHit = true
        PetPerfLogger.shared.recordWebPDecode(
          clip: (assetPath as NSString).lastPathComponent,
          frameIndex: actualIndex,
          ms: 0,
          cacheHit: true,
          onMainThread: true,
          hasPatch: segment.variantPatch != nil
        )
        return cached
      }
      if let prefetchedCG = cgImageCache.object(forKey: cacheKey) {
        lastDecodeWasCacheHit = true
        PetPerfLogger.shared.recordWebPDecode(
          clip: (assetPath as NSString).lastPathComponent,
          frameIndex: actualIndex,
          ms: 0,
          cacheHit: true,
          onMainThread: true,
          hasPatch: segment.variantPatch != nil
        )
        let img = NSImage(cgImage: prefetchedCG, size: NSSize(width: prefetchedCG.width, height: prefetchedCG.height))
        let cost = max(1, prefetchedCG.bytesPerRow * prefetchedCG.height)
        imageCache.setObject(img, forKey: cacheKey, cost: cost)
        return img
      }
      lastDecodeWasCacheHit = false
      let decStart = CACurrentMediaTime()
      guard let cg = clip.decodeCGImage(at: actualIndex, replacingRegionWith: segment.variantPatch) else { return nil }
      let decMs = (CACurrentMediaTime() - decStart) * 1000.0
      currentTickDecodeMs += decMs
      PetPerfLogger.shared.recordWebPDecode(
        clip: (assetPath as NSString).lastPathComponent,
        frameIndex: actualIndex,
        ms: decMs,
        cacheHit: false,
        onMainThread: true,
        hasPatch: segment.variantPatch != nil
      )
      let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
      let cost = max(1, cg.bytesPerRow * cg.height)
      imageCache.setObject(img, forKey: cacheKey, cost: cost)
      cgImageCache.setObject(cg, forKey: cacheKey, cost: cost)
      return img
    }
  }

  /// Forces eager decode into Apple Silicon's native premultiplied BGRA8888 bitmap layout so CoreAnimation
  /// never performs lazy ImageIO WebP decompression inside `CATransaction.commit()` on `@MainActor`.
  private nonisolated static func materializeNativeBGRA(_ cgImage: CGImage) -> CGImage? {
    let w = cgImage.width
    let h = cgImage.height
    guard w > 0, h > 0 else { return cgImage }
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let ctx = CGContext(
      data: nil,
      width: w,
      height: h,
      bitsPerComponent: 8,
      bytesPerRow: w * 4,
      space: cs,
      bitmapInfo: info
    ) else {
      return cgImage
    }
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? cgImage
  }

  private func resolveSafeImage(named name: String, baseDirectories: [URL]) -> NSImage? {
    // O(1) pinned living-idle hit: never evicted by 60fps dance frame churn (0.00ms return to idle.front!)
    if let pinned = livingPlateCache[name] {
      let cacheKey = name as NSString
      if cgImageCache.object(forKey: cacheKey) == nil {
        let cost = max(1, pinned.cgImage.bytesPerRow * pinned.cgImage.height)
        cgImageCache.setObject(pinned.cgImage, forKey: cacheKey, cost: cost)
      }
      return pinned.image
    }
    let cacheKey = name as NSString
    if let cached = imageCache.object(forKey: cacheKey) { return cached }
    if let prefetchedCG = cgImageCache.object(forKey: cacheKey) {
      let img = NSImage(cgImage: prefetchedCG, size: NSSize(width: prefetchedCG.width, height: prefetchedCG.height))
      let cost = max(1, prefetchedCG.bytesPerRow * prefetchedCG.height)
      imageCache.setObject(img, forKey: cacheKey, cost: cost)
      return img
    }
    let decodeOpts: CFDictionary = [
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceShouldCache: true
    ] as CFDictionary
    return resolveSafeAsset(named: name, baseDirectories: baseDirectories) { safeURL in
      if let src = CGImageSourceCreateWithURL(safeURL as CFURL, nil),
         let rawCG = CGImageSourceCreateImageAtIndex(src, 0, decodeOpts),
         let cg = Self.materializeNativeBGRA(rawCG) {
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let cost = max(1, cg.bytesPerRow * cg.height)
        imageCache.setObject(img, forKey: cacheKey, cost: cost)
        cgImageCache.setObject(cg, forKey: cacheKey, cost: cost)
        return img
      }
      if let img = NSImage(contentsOf: safeURL) {
        let cost = max(1, Int(img.size.width * img.size.height * 4))
        imageCache.setObject(img, forKey: cacheKey, cost: cost)
        return img
      }
      return nil
    }
  }
}
