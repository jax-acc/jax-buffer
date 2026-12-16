import QuartzCore
import Cocoa
import ImageIO
import os
import PetCore

/// Owns sprite layers, poses, transforms, live eyes, attachments and the outgoing frame used for blending.
@MainActor
final class PetSpriteLayerRenderer {
  private unowned let stageView: LayeredPetView

  init(stageView: LayeredPetView) { self.stageView = stageView }

  func prepareForRemount() {
    baseCGImage = nil
    disableGPULayerFastPathIfNeeded()
    baseImageName = "nil"
    activeMorph = nil
    gpuCrossfade = nil
    lastRenderedGPUCGImage = nil
    idleReturnSoftLockRemaining = 0.0
    idleGazeRampProgress = 1.0
    resetRestingMotion()
    lastRawGazeX = 0.0
    lastRawGazeY = 0.0
    gazeIdleSeconds = 0.0
    blinkElapsed = 0.0
    nextBlinkIn = 3.6
    hopLiftOffset = 0.0
  }

  private func resetRestingMotion() {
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
  }

  func pinRestingSprite(_ restingImage: NSImage?, named restingAssetName: String) {
    if let restingImage {
      baseImage = restingImage
      baseCGImage = restingImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
      stageView.playback.noteDisplayedForm()
      baseImageName = restingAssetName
    }
    activeMorph = nil
  }

  func settleFromFlight() {
    resetRestingMotion()
  }

  func beginBodyPresentation() {
    jumpOverrideClipPath = nil
    jumpOverrideFrameIndex = -1
    jumpOverrideImage = nil
    jumpOverrideCGImage = nil
  }

  func invalidateJumpRequests() {
    jumpSequence &+= 1
    stageView.frameCache.cancelPlayback(scope: jumpScope)
  }

  func clearOutgoingPose() {
    gpuCrossfade = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gpuOutgoingSpriteLayer.isHidden = true
    hideGPUOutgoingEyeSublayers()
    CATransaction.commit()
    lastSyncedWasLivingIdle = false
  }

  func setAttachmentCatalog(_ attachmentCatalog: [String: AttachmentItemSpec], for form: FormManifest?) {
    currentAttachmentCatalog = attachmentCatalog
    if let form {
      currentFormSlots = form.attachmentSlots
      currentAssetSlotOverrides = form.assetSlotOverrides
    }
  }

  func clearAssetCache() {
    invalidateJumpRequests()
    jumpOverrideClipPath = nil
    jumpOverrideFrameIndex = -1
    jumpOverrideImage = nil
    jumpOverrideCGImage = nil
    cachedPoseRigKey = ""
    cachedPoseRigValue = nil
    baseImage = nil
    baseCGImage = nil
    baseImageName = "nil"
    equippedAttachmentImages.removeAll()
    livingIdle = nil
    livingAssetBaseDirectories = []
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gpuSpriteLayer.contents = nil
    gpuOutgoingSpriteLayer.contents = nil
    stageView.overlays.hideParticles()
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
  }

  func reverseTravelDirection() {
    travelSign = -travelSign
    if manualTravelSign != nil { manualTravelSign = travelSign }
  }

  var travelSign: CGFloat = -1
  private(set) var manualTravelSign: CGFloat? = nil
  var mirrorSign: CGFloat {
    if jumpOverrideClipPath != nil {
      return jumpOverrideFacingLeft ? -1 : 1
    }
    guard let seg = stageView.playback.activeSegment, seg.mirrorsTravel else { return 1 }
    return seg.nativeFacingLeft ? -travelSign : travelSign
  }

  var isFacingLeft: Bool { travelSign < 0 }

  func setPreferredFacing(left: Bool) {
    let sign: CGFloat = left ? -1 : 1
    manualTravelSign = sign
    travelSign = sign
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }
  private var isJoyHopIntent: Bool {
    stageView.playback.displayedIntent == "progression.evolved"
  }

  struct ActiveSpriteMorph {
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

  struct GPUCrossfadeTransition {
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

  private(set) var baseImage: NSImage?
  private(set) var baseCGImage: CGImage?
  private(set) var baseImageName: String = "nil"
  private var activeMorph: ActiveSpriteMorph? = nil
  private let gpuShadowLayer = CAShapeLayer()
  private let gpuOutgoingSpriteLayer = CALayer()
  private let windowOcclusionMaskLayer = CAShapeLayer()
  /// Screen-space rectangle of a macOS window currently occluding Naiwa from behind (used during
  /// `peek.edge` Act 1 leap-in behind window and Act 3 walk-out from behind window!).
  var windowOcclusionScreenRect: NSRect? = nil {
    didSet {
      syncWindowOcclusionMask()
    }
  }
  private var gpuOutgoingEyeSocketLayers: [(clip: CALayer, mask: CAShapeLayer, pupil: CALayer, eyelid: CALayer)] = []
  private var lastGPUOutgoingEyeLayoutKey: String = ""
  private let gpuSpriteLayer = CALayer()

  // Pure-GPU 60Hz Expressive Chat-Thinking Choreography (pondering eye-darts + curiosity head-tilt + rising matte-clay thought beads)
  var isThinkingActive: Bool = false {
    didSet {
      guard isThinkingActive != oldValue else { return }
      if isThinkingActive {
        thinkingElapsed = 0.0
        thinkingNextBlinkAt = 2.65
      }
    }
  }
  private(set) var thinkingElapsed: TimeInterval = 0.0
  private(set) var thinkingIntensity: CGFloat = 0.0
  private(set) var thinkingLeanRad: CGFloat = 0.0
  private var thinkingLidDroop: CGFloat = 0.0
  private var thinkingNextBlinkAt: TimeInterval = 2.65
  private let gpuLeftQuickAddLayer = CAShapeLayer()
  private let gpuLeftQuickAddPlusLayer = CAShapeLayer()
  private var deferredSyncDepth: Int = 0
  private var needsDeferredSync: Bool = false
  private var gpuEyeSocketLayers: [(clip: CALayer, mask: CAShapeLayer, pupil: CALayer, eyelid: CALayer)] = []
  private var lastGPUEyeLayoutKey: String = ""
  private(set) var isUsingGPULayerPath: Bool = false
  var lastShadowGeometryKey: String = ""
  private var lastAppliedGPUSpriteID: ObjectIdentifier?
  private(set) var lastRenderedGPUCGImage: CGImage? = nil
  private(set) var lastRenderedGPUBounds: CGRect = .zero
  private(set) var lastRenderedGPUAnchorPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
  private(set) var lastRenderedGPUPosition: CGPoint = .zero
  private var lastRenderedGPUTransform: CATransform3D = CATransform3DIdentity
  private(set) var lastRenderedGPUViewBounds: CGRect = .zero
  private(set) var lastRenderedGPUScaleX: CGFloat = 1.0
  private(set) var lastRenderedGPUScaleY: CGFloat = 1.0
  private(set) var lastRenderedGPURotation: CGFloat = 0.0
  private(set) var lastRenderedGPUFrameKey: String = ""
  private var lastRenderedGPUHadLiveEyes: Bool = false
  private var lastRenderedGPUSockets: [EyeSocketSpec] = []
  private var lastRenderedGPULookX: CGFloat = 0
  private var lastRenderedGPULookY: CGFloat = 0
  private var lastRenderedGPUEffectiveLid: CGFloat = 0
  private(set) var gpuCrossfade: GPUCrossfadeTransition? = nil
  private var lastSyncedLivingPlateAsset: String = ""
  private(set) var lastSyncedWasLivingIdle: Bool = false
  private var lastSyncedLivingUsesLivePupils: Bool = false
  // Post-action idle handoff stabilization: keeps calm neutral face & smooth gaze awakening after clip exit!
  private(set) var idleReturnSoftLockRemaining: TimeInterval = 0.0
  private(set) var idleGazeRampProgress: CGFloat = 1.0
  private var liveEyes: LiveEyeRigSpec?
  private(set) var livingIdle: LivingIdleRigSpec?
  var livingAssetBaseDirectories: [URL] = []
  private(set) var livingEmotionKey: String = "calm"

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
  private(set) var shyLidDroop: CGFloat = 0.0
  private(set) var emotionRestingLidDroop: CGFloat = 0.0
  private var shyLeanRad: CGFloat = 0.0

  private static let clayPupilCGImage: CGImage? = PetSpriteLayerRenderer.makeClayPupilTexture()
  private static let greenEyelidCGImage: CGImage? = PetSpriteLayerRenderer.makeGreenEyelidTexture()

  var equippedAttachmentImages: [String: NSImage] = [:]
  var equippedAttachmentIds: [String: String] = [:]
  private var currentAttachmentCatalog: [String: AttachmentItemSpec] = [:]
  private var currentFormSlots: [String: AttachmentSlotSpec] = [:]
  private var currentAssetSlotOverrides: [String: [String: AttachmentSlotSpec]] = [:]
  private var cachedPoseRigKey: String = ""
  private var cachedPoseRigValue: PoseRigSpec? = nil

  // Second-order damped harmonic jelly spring (squashPos > 0 means wider & shorter)
  var squashPos: CGFloat = 0.0
  private(set) var squashVel: CGFloat = 0.0

  // Slice 1 pure-GPU parabolic jump & sprint physical modifiers (zero draw(_:) fallback!)
  private var jumpScaleX: CGFloat = 1.0
  private var jumpScaleY: CGFloat = 1.0
  private(set) var jumpTiltRad: CGFloat = 0.0
  private var jumpShadowOpacity: CGFloat = 1.0
  // N2b Phase-Locked 60fps 3/4 jump clip override (synced directly to ParabolicJumpPlan progress!)
  private(set) var jumpOverrideClipPath: String? = nil
  private(set) var jumpOverrideFrameIndex: Int = -1
  private var jumpOverrideFacingLeft: Bool = false
  private(set) var jumpOverrideImage: NSImage? = nil
  private(set) var jumpOverrideCGImage: CGImage? = nil
  var isUsingJumpClipOverride: Bool { jumpOverrideClipPath != nil }
  var activeJumpClipTelemetry: (clipAsset: String, frameIndex: Int, facingLeft: Bool)? {
    guard let clip = jumpOverrideClipPath, jumpOverrideFrameIndex >= 0 else { return nil }
    return (clip, jumpOverrideFrameIndex, jumpOverrideFacingLeft)
  }
  var locomotionSpeedMultiplier: CGFloat = 1.0
  var sprintLeanRadians: CGFloat = 0.0

  // 2.5D Live cursor-tracking eyes & natural blink state (driven by ContextBlackboard gazeX/Y + organic idle wander)
  private var lookX: CGFloat = 0.0
  private var lookY: CGFloat = 0.0
  private var lastRawGazeX: CGFloat = 0.0
  private var lastRawGazeY: CGFloat = 0.0
  private(set) var gazeIdleSeconds: TimeInterval = 0.0
  private var blinkProgress: CGFloat = 0.0
  private var blinkElapsed: TimeInterval = 0.0
  private var isBlinking: Bool = false
  private var nextBlinkIn: TimeInterval = 3.8

  // 60fps Lifted pendulum swing spring (driven by ContextBlackboard isLifted + dragVelocityX)
  private(set) var isLiftedState: Bool = false
  private(set) var pendulumAngle: CGFloat = 0.0
  private var pendulumVelocity: CGFloat = 0.0

  // Parabolic joy hop lift & sandbox-grade particles (celebration confetti sparks + floating sleep Zzz)
  private(set) var hopLiftOffset: CGFloat = 0.0

  // Continuous Living Idle breathing layer (3.2s natural calm breath rhythm)
  private var idlePhase: TimeInterval = 0.0
  private var idleRedrawAccum: TimeInterval = 0.0
  private var calmIdleSeconds: TimeInterval = 0.0
  private var hasPrunedTransientCachesThisIdle: Bool = false
  private let jumpScope = UUID()
  private var jumpSequence: UInt64 = 0

  /// Hardware-accelerated even-odd `CAShapeLayer` mask cutting out `windowOcclusionScreenRect` (with macOS 10pt window corners)
  /// so Naiwa genuinely disappears BEHIND the macOS window on leap-in and genuinely emerges OUT FROM BEHIND it on walk-out!
  func syncWindowOcclusionMask() {
    guard let rootLayer = stageView.layer else { return }
    guard let occScreen = windowOcclusionScreenRect, let win = stageView.window else {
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
    path.addRect(stageView.bounds.insetBy(dx: -8, dy: -8))
    let clampedR = min(10.0, min(localOcc.width, localOcc.height) * 0.25)
    if localOcc.width > 1 && localOcc.height > 1 {
      path.addRoundedRect(in: localOcc, cornerWidth: clampedR, cornerHeight: clampedR)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    windowOcclusionMaskLayer.frame = stageView.bounds
    windowOcclusionMaskLayer.fillRule = .evenOdd
    windowOcclusionMaskLayer.fillColor = NSColor.white.cgColor
    windowOcclusionMaskLayer.path = path
    if rootLayer.mask !== windowOcclusionMaskLayer {
      rootLayer.mask = windowOcclusionMaskLayer
    }
    CATransaction.commit()
  }

  func updateFormSlots(
    _ slots: [String: AttachmentSlotSpec],
    assetOverrides: [String: [String: AttachmentSlotSpec]] = [:]
  ) {
    currentFormSlots = slots
    currentAssetSlotOverrides = assetOverrides
    if !(isUsingGPULayerPath && canUseGPULayerFastPath) {
      stageView.needsDisplay = true
    }
  }

  func updateLiveEyes(_ spec: LiveEyeRigSpec?) {
    if liveEyes != spec {
      liveEyes = spec
      stageView.needsDisplay = true
    }
  }

  /// The active plate is requested first. All plates use the same budgeted cache as body frames.
  func updateLivingIdle(_ spec: LivingIdleRigSpec?, baseDirectories: [URL]) {
    let dirsChanged = !baseDirectories.isEmpty && baseDirectories != livingAssetBaseDirectories
    if !baseDirectories.isEmpty {
      livingAssetBaseDirectories = baseDirectories
    }
    if let form = stageView.playback.currentFormManifest, !livingAssetBaseDirectories.isEmpty {
      stageView.playback.prewarmHub(form: form, directories: livingAssetBaseDirectories)
    }
    guard livingIdle != spec || dirsChanged else { return }
    livingIdle = spec
    lastGPUEyeLayoutKey = ""
    if let spec, !livingAssetBaseDirectories.isEmpty {
      stageView.playback.retainLivingPlates(Set(spec.allAssetPaths()))
      let active = spec.resolvedPlateAsset(forEmotion: effectiveLivingEmotionKey, preferEyeless: true).asset
      for name in [active] + stageView.playback.livingPlates.subtracting([active]).sorted() {
        stageView.playback.loadStill(name, directories: livingAssetBaseDirectories, priority: .nextSegment) {
          [weak self] _ in
          guard let self, livingIdle == spec else { return }
          if !syncGPULayersIfEligible() { stageView.needsDisplay = true }
        }
      }
      livingBlinkState = .open(remaining: TimeInterval.random(in: spec.blinkMinIntervalSeconds...spec.blinkMaxIntervalSeconds))
    }
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  /// Switches the live sculpted clay facial expression while in living idle (`calm`, `happy`, `curious`, `drowsy`, `grumpy`).
  func setLivingEmotion(_ emotionKey: String) {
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
      stageView.needsDisplay = true
    }
  }

  var isLivingIdleCurrentlyActive: Bool { isLivingIdleActive }
  var isUsingGPUFastPathNow: Bool { isUsingGPULayerPath }
  var isGPUCrossfadeActiveNow: Bool { gpuCrossfade != nil }

  private var effectiveLivingEmotionKey: String {
    (idleReturnSoftLockRemaining > 0.001) ? "calm" : livingEmotionKey
  }

  var isLivingIdleActive: Bool {
    guard let spec = livingIdle,
          stageView.playback.displayedIntent == spec.targetIntentId,
          jumpOverrideImage == nil,
          !stageView.playback.authoredSequence,
          stageView.playback.segmentQueue.isEmpty,
          (stageView.playback.activeSegment?.count ?? 0) <= 1,
          !stageView.playback.isLiftedVisualPose,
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
  var targetEmotionRestingLidDroop: CGFloat {
    switch effectiveLivingEmotionKey {
    case "drowsy": return 0.50
    case "grumpy": return 0.38
    default: return 0.0
    }
  }

  var isLivingBlinking: Bool {
    if case .blinking = livingBlinkState { return true }
    return false
  }

  func syncIdlePhase(_ phase: TimeInterval = 0.0) {
    idlePhase = phase
    idleRedrawAccum = 0.0
    squashPos = 0.0
    squashVel = 0.0
  }

  func triggerLandingBounce(impactStrength: CGFloat = 1.0) {
    let clamped = max(0.45, min(1.55, impactStrength))
    squashPos = 0.50 * clamped
    squashVel = 1.15 * clamped
    NativeAudioPlayer.shared.playFoley(.land, volumeMultiplier: Float(min(1.15, max(0.6, clamped))))
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  /// Coalesces multiple visual mutations (facing + jump frame + physics + state handoff) into ONE atomic GPU `CATransaction`,
  /// eliminating multi-commit frame tearing and intermediate shadow/scale snaps during takeoff and landing.
  func performBatchedVisualUpdate(_ body: () -> Void) {
    deferredSyncDepth += 1
    body()
    deferredSyncDepth = max(0, deferredSyncDepth - 1)
    if deferredSyncDepth == 0 && needsDeferredSync {
      needsDeferredSync = false
      if !syncGPULayersIfEligible() {
        stageView.needsDisplay = true
      }
    }
  }

  /// Atomically updates both the phase-locked jump/fall clip frame and GPU squash/tilt/shadow overrides in ONE transaction.
  @discardableResult
  func applyParabolicJumpStep(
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
  func applyJumpPhysics(scaleX: CGFloat, scaleY: CGFloat, tiltRad: CGFloat, shadowOpacity: CGFloat) {
    jumpScaleX = scaleX
    jumpScaleY = scaleY
    jumpTiltRad = tiltRad
    jumpShadowOpacity = max(0.0, min(1.0, shadowOpacity))
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  /// Phase-locks an authored 60fps O(1) 3/4 jump WebP (`jump_anticipation_34` / `jump_airborne_34`) directly
  /// to `ParabolicJumpPlan` normalized progress `u in [0, 1]`, automatically mirroring left/right!
  @discardableResult
  func applyParabolicJumpFrame(
    clipAsset: String,
    progress: Double,
    facingLeft: Bool,
    baseDirectories: [URL],
    skipCrossfade: Bool = false
  ) -> Bool {
    guard let clip = stageView.playback.resolveAnimatedClip(named: clipAsset, baseDirectories: baseDirectories),
          clip.frameCount > 0 else {
      return false
    }
    let u = max(0.0, min(1.0, progress))
    let idx = min(clip.frameCount - 1, max(0, Int(round(u * Double(clip.frameCount - 1)))))
    if jumpOverrideClipPath == clipAsset && jumpOverrideFrameIndex == idx && jumpOverrideFacingLeft == facingLeft && jumpOverrideImage != nil {
      return true
    }
    jumpSequence &+= 1
    let seq = jumpSequence
    let size = stageView.playback.bucket(for: clip, asset: clipAsset, remember: false)
    let work = stageView.playback.clipPixels(clip, index: idx, bucket: size)
    let jumpLookahead = stageView.frameCache.lookaheadDepth(
      frameBytes: max(1, size) * max(1, size) * 4, requested: 8, scope: jumpScope
    )
    let future = jumpLookahead > 0
      ? ((idx + 1)..<min(clip.frameCount, idx + 1 + jumpLookahead)).map {
          stageView.playback.clipPixels(clip, index: $0, bucket: size)
        }
      : []
    stageView.frameCache.updatePlaybackWindow(scope: jumpScope,
      keeping: Set(future.map(\.key)).union([work.key]), through: seq)
    let accepted = stageView.frameCache.requestForDisplay(
      work.key, scope: jumpScope, sequence: seq, decode: work.decode
    ) { [weak self] cg, receipt in
      guard let self, seq == jumpSequence, let cg else { return }
      let img = stageView.playback.sprite(cg)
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
        stageView.needsDisplay = true
      }
      receipt.markApplied()
    }
    for (offset, item) in future.enumerated() {
      stageView.playback.prefetch(item, priority: .lookahead, scope: jumpScope, lookaheadSlot: offset + 1)
    }
    return accepted
  }

  func clearParabolicJumpClipOverride() {
    invalidateJumpRequests()
    guard jumpOverrideClipPath != nil || jumpOverrideImage != nil else { return }
    jumpOverrideClipPath = nil
    jumpOverrideFrameIndex = -1
    jumpOverrideImage = nil
    jumpOverrideCGImage = nil
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  /// Resets synthetic jump squash/tilt/shadow while preserving `jumpOverrideImage` until the
  /// incoming landing pose (`jump.land` or `t_fall_to_idle_60`) commits on the exact same transaction (0-frame flash!).
  func resetJumpTransformPreservingOverride() {
    jumpScaleX = 1.0
    jumpScaleY = 1.0
    jumpTiltRad = 0.0
    jumpShadowOpacity = 1.0
  }

  func resetJumpPhysics() {
    invalidateJumpRequests()
    jumpScaleX = 1.0
    jumpScaleY = 1.0
    jumpTiltRad = 0.0
    jumpShadowOpacity = 1.0
    jumpOverrideClipPath = nil
    jumpOverrideFrameIndex = -1
    jumpOverrideImage = nil
    jumpOverrideCGImage = nil
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  /// Plays a crisp 3-beat GPU Q-bounce chewing rhythm (`0.0s / 0.17s / 0.34s`, zero draw(_:)!).
  func triggerChewSequence(accepted: Bool) {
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

  func triggerJellyImpulse(strength: CGFloat = 0.42) {
    squashPos = max(squashPos, strength)
    squashVel += strength * 2.8
    if !syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  func nudgeAttentionGaze() {
    gazeIdleSeconds = 0
  }

  func resolvedPoseRigCached(forAsset asset: String) -> PoseRigSpec? {
    guard let form = stageView.playback.currentFormManifest else { return nil }
    let key = "\(form.formId)|\(asset)"
    if key == cachedPoseRigKey {
      return cachedPoseRigValue
    }
    let resolved = form.resolvedPoseRig(forAsset: asset)
    cachedPoseRigKey = key
    cachedPoseRigValue = resolved
    return resolved
  }

  private var lastLoggedDrawSig: String = ""

  private(set) var flightDrawCount = 0

  private var shouldDrawLiveEyes: Bool {
    guard let rig = liveEyes else { return false }
    return matchesAssetName(baseImageName, target: rig.eyelessAsset)
  }

  func beginGPUCrossfadeFromCurrentVisual(duration: TimeInterval, incomingCGImage: CGImage? = nil) {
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

  func transitionBaseSprite(
    to nextImage: NSImage,
    assetName nextAssetName: String,
    blendDuration: TimeInterval,
    curve: String, cgImage: CGImage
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
          fromRig: stageView.playback.displayedForm?.resolvedPoseRig(forAsset: baseImageName),
          fromEyes: stageView.playback.displayedForm?.liveEyes.flatMap { matchesAssetName(baseImageName, target: $0.eyelessAsset) ? $0 : nil },
          fromLivingSockets: prevLivingSockets,
          fromLookX: lookX,
          fromLookY: lookY,
          fromEffectiveLid: prevLid,
          fromPhysics: stageView.playback.displayedForm?.physicsParams ?? [:],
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
    baseCGImage = cgImage
    stageView.playback.noteDisplayedForm()
    baseImageName = nextAssetName
  }

  var canUseGPULayerFastPath: Bool {
    stageView.flightOverride == nil
      && activeMorph == nil
      && baseImage != nil
      && baseCGImage != nil
      && equippedAttachmentImages.isEmpty
      && liveEyes == nil
      && (stageView.bubbleText?.isEmpty ?? true)
      && stageView.pendingDrawCommitCallbacks.isEmpty
      && stageView.choiceButtons.isEmpty
  }

  func disableGPULayerFastPathIfNeeded() {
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
    stageView.overlays.hideMoodLayers()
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
  func syncGPULayersIfEligible() -> Bool {
    if deferredSyncDepth > 0 {
      needsDeferredSync = true
      return isUsingGPULayerPath && canUseGPULayerFastPath
    }
    guard canUseGPULayerFastPath, let fallbackImg = baseImage, let fallbackCG = baseCGImage, stageView.bounds.width > 1, stageView.bounds.height > 1 else {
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
      if !enteredFastPath && !stageView.playback.isSidePeekingPose && gpuCrossfade == nil && lastRenderedGPUCGImage != nil {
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

    let visualLifted = stageView.playback.isLiftedVisualPose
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
      swayRad = visualLifted ? 0.0 : (gazeLean * (1.0 - thinkingIntensity * 0.85) + microSway + shyLeanRad + stageView.overlays.rubWarmupLeanRad + thinkingLeanRad + stageView.overlays.approachLeanRad)
    } else {
      let breathAmp: CGFloat = stageView.playback.isSleepingRestPose ? 0.030 : 0.018
      let breathSpeed: Double = stageView.playback.isSleepingRestPose ? 0.62 : 1.0
      let breathFactor: CGFloat = (stageView.playback.authoredSequence || hasJumpOverride) ? 0 : (visualLifted ? 0.25 : 1.0)
      breathY = CGFloat(sin(idlePhase * breathSpeed)) * breathAmp * breathFactor
      breathX = -breathY * 0.55
      let baseSway: CGFloat = (visualLifted || stageView.playback.authoredSequence || hasJumpOverride)
        ? 0.0
        : (stageView.playback.isSleepingRestPose ? CGFloat(sin(idlePhase * 0.30)) * 0.015 : CGFloat(sin(idlePhase * 0.5)) * 0.009)
      swayRad = (visualLifted || hasJumpOverride) ? 0.0 : (baseSway + stageView.overlays.rubWarmupLeanRad + thinkingLeanRad + stageView.overlays.approachLeanRad)
    }

    let squash = ((stageView.playback.authoredSequence || hasJumpOverride) && !isSpringActiveForDraw) ? 0 : squashPos
    let effJumpScaleX: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleX - 1.0) * 0.22) : jumpScaleX
    let effJumpScaleY: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleY - 1.0) * 0.22) : jumpScaleY
    let scaleX = mirrorSign * max(0.70, (1.0 + squash * 0.24 + breathX) * effJumpScaleX)
    let scaleY = max(0.70, (1.0 - squash * 0.24 + breathY) * effJumpScaleY)

    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    if enteredFastPath {
      // Atomically clear any residual CPU backing-store pixels inside the exact same transaction (zero 1-frame double-draw flash!)
      stageView.layer?.contents = nil
    }

    // 1. Grounded contact shadow sublayer (rebuilt only when geometry/theme/squash changes; smooth fall & ledge-sit attenuation!)
    let sitShadowFactor: CGFloat = stageView.isPerchedOnWindowEdge
      ? max(0.0, min(1.0, 1.0 - stageView.windowLedgeSitBlend(forTargetIntent: stageView.playback.displayedIntent ?? "idle.front")))
      : 1.0
    let effectiveShadowOpacity = jumpShadowOpacity * sitShadowFactor
    let hideShadowForMidair = isLiftedState
      || stageView.playback.displayedIntent == "pickup.flail"
      || (stageView.playback.displayedIntent == "pickup.fall" && !hasJumpOverride)
      || stageView.playback.isSidePeekingPose
    if hideShadowForMidair || effectiveShadowOpacity <= 0.02 {
      gpuShadowLayer.isHidden = true
    } else {
      gpuShadowLayer.isHidden = false
      gpuShadowLayer.opacity = Float(effectiveShadowOpacity)
      let shadowFade = max(0.18, 1.0 - hopLiftOffset / 80.0)
      let shadowW = min(stageView.bounds.width * 0.62, toGeom.width * 0.44 * (0.72 + 0.28 * shadowFade) * (1.0 + squash * 0.22))
      let shadowH = max(5.0, canonicalH * 0.072 * (0.70 + 0.30 * shadowFade))
      let shadowKey = "\(Int(round(shadowW * 2)))|\(Int(round(shadowH * 2)))|\(Int(round(groundY * 2)))|\(Int(round(stageView.bounds.midX * 2)))|\(stageView.theme.appearanceMode.rawValue)|\(Int(round(shadowFade * 100)))"
      if shadowKey != lastShadowGeometryKey {
        lastShadowGeometryKey = shadowKey
        let shadowRect = CGRect(x: stageView.bounds.midX - shadowW * 0.5, y: groundY - shadowH * 0.45, width: shadowW, height: shadowH)
        gpuShadowLayer.path = CGPath(ellipseIn: shadowRect, transform: nil)
        let shadowAlpha = (stageView.theme.appearanceMode == .dark ? 0.32 : 0.20) * shadowFade
        let shadowColor = stageView.theme.appearanceMode == .dark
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
      let isWalkingNow = (stageView.playback.activeSegment?.looping == true) && ((stageView.playback.activeSegment?.strideWidthRatio ?? 0) > 0)
      let sprintTilt: CGFloat = (isWalkingNow && sprintLeanRadians > 0.001) ? (-travelSign * sprintLeanRadians) : 0.0
      rotation = swayRad + jumpTiltRad + sprintTilt
    }

    let anchorPoint = CGPoint(x: 0.5, y: anchorYNormalized)
    let spritePosition = CGPoint(x: stageView.bounds.midX, y: anchorPosY)
    gpuSpriteLayer.transform = CATransform3DIdentity
    gpuSpriteLayer.bounds = spriteBounds
    gpuSpriteLayer.anchorPoint = anchorPoint
    gpuSpriteLayer.position = spritePosition

    // 2.5 Pure-GPU shaded clay live eye sublayers (mounted INSIDE gpuSpriteLayer -> inherits opacity, breathing, squash & tilt with 0.00px drift!)
    let currentEffectiveLid = max(
      livingBlinkLidProgress,
      max(shyLidDroop, max(emotionRestingLidDroop, max(stageView.overlays.rubWarmupLidDroop, thinkingLidDroop)))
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
        let (rawOut, rawIn) = LayeredPetView.crossfadeOpacities(forNormalizedProgress: u)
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

    stageView.overlays.syncRubMotes()

    // 2.95 Pure-GPU dual-depth 3D-orbiting sculpted matte-clay dizzy stars (behind-crown & in-front-of-crown occlusion!)
    stageView.overlays.syncGPUDizzyStars(
      spriteBounds: spriteBounds,
      spriteAnchor: anchorPoint,
      spritePosition: spritePosition
    )

    // 2.96 Pure-GPU soft matte-clay rising thinking beads (expressive temple-to-cloud visual link while pondering!)
    stageView.overlays.syncGPUThinkingBeads(
      spriteBounds: spriteBounds,
      spriteAnchor: anchorPoint,
      spritePosition: spritePosition
    )

    // 2.97 Pure-GPU sleep Zzz, celebration sparks & hover quick-add (never flaps out of GPU fast path!)
    stageView.overlays.syncGPUSleepZzzParticles()
    stageView.overlays.syncGPUSparkParticles()
    syncGPULeftQuickAddLayer()

    CATransaction.commit()

    // Record latest committed visual state for zero-flicker outgoing capture AND pixel-exact hit-testing
    let activeFrameKey: String
    if hasJumpOverride {
      activeFrameKey = "jump|\(jumpOverrideClipPath ?? "")#\(jumpOverrideFrameIndex)"
    } else if let living {
      activeFrameKey = "living|\(living.assetPath)"
    } else if let seg = stageView.playback.activeSegment {
      activeFrameKey = "seg|\(seg.cacheKey(at: stageView.playback.currentFrameIndex))"
    } else {
      activeFrameKey = "base|\(baseImageName)"
    }
    lastRenderedGPUCGImage = cg
    lastRenderedGPUBounds = spriteBounds
    lastRenderedGPUAnchorPoint = anchorPoint
    lastRenderedGPUPosition = spritePosition
    lastRenderedGPUTransform = t
    lastRenderedGPUViewBounds = stageView.bounds
    lastRenderedGPUScaleX = scaleX
    lastRenderedGPUScaleY = scaleY
    lastRenderedGPURotation = rotation
    lastRenderedGPUFrameKey = activeFrameKey
    lastRenderedGPUHadLiveEyes = currentLivingUsesPupils
    lastRenderedGPUSockets = currentLivingUsesPupils ? (living?.sockets ?? []) : []
    lastRenderedGPULookX = lookX
    lastRenderedGPULookY = lookY
    lastRenderedGPUEffectiveLid = currentEffectiveLid
    stageView.refreshSilhouetteTrackingAndCursorRectsIfNeeded()

    return true
  }

  func resolveActiveLivingVisual() -> (assetPath: String, image: NSImage, cgImage: CGImage, usesLivePupils: Bool, sockets: [EyeSocketSpec], isBlink: Bool)? {
    guard isLivingIdleActive, let spec = livingIdle else { return nil }
    let resolved = spec.resolvedPlateAsset(forEmotion: effectiveLivingEmotionKey, preferEyeless: true)
    // For eyeless live-pupil plates (e.g. calm), keep the live plate active and drive the smooth 60fps 3D green eyelid sublayer!
    // Only fall back to static blinkAsset when the active emotion has no eyeless live-pupil socket rig.
    if isLivingBlinking && allowsLivingBlinkForCurrentEmotion && !resolved.usesLivePupils {
      if let key = stageView.playback.cachedStaticKey(named: spec.blinkAsset, directories: livingAssetBaseDirectories),
         let blinkCG = stageView.frameCache.image(for: key) {
        let blinkImg = stageView.playback.sprite(blinkCG)
        return (spec.blinkAsset, blinkImg, blinkCG, false, [], true)
      }
    }
    if let key = stageView.playback.cachedStaticKey(named: resolved.asset, directories: livingAssetBaseDirectories),
       stageView.frameCache.image(for: key) == nil,
       stageView.playback.beginStaticRequest(resolved.asset) {
      let name = resolved.asset
      let accepted = stageView.frameCache.requestForDisplay(key, priority: .nextSegment, decode: {
        PetPlaybackSessionController.readStill(URL(fileURLWithPath: key.assetIdentity))
      }) { [weak self] image, receipt in
        guard let self else { return }
        stageView.playback.endStaticRequest(name)
        guard image != nil, livingIdle == spec else { return }
        stageView.needsDisplay = true
        if isLivingIdleActive { _ = syncGPULayersIfEligible() }
        receipt.markApplied()
      }
      if !accepted { stageView.playback.endStaticRequest(name) }
    }
    if let key = stageView.playback.cachedStaticKey(named: resolved.asset, directories: livingAssetBaseDirectories),
       let plateCG = stageView.frameCache.image(for: key) {
      let plateImg = stageView.playback.sprite(plateCG)
      return (resolved.asset, plateImg, plateCG, resolved.usesLivePupils, resolved.sockets, false)
    }
    return nil
  }

  private func hideGPULivingEyeSublayers() {
    for pair in gpuEyeSocketLayers where !pair.clip.isHidden {
      pair.clip.isHidden = true
    }
  }

  func hideGPUOutgoingEyeSublayers() {
    for pair in gpuOutgoingEyeSocketLayers where !pair.clip.isHidden {
      pair.clip.isHidden = true
    }
  }

  private func syncGPULeftQuickAddLayer() {
    guard stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.02 else {
      gpuLeftQuickAddLayer.isHidden = true
      return
    }
    gpuLeftQuickAddLayer.isHidden = false
    gpuLeftQuickAddLayer.opacity = Float(stageView.quickAddAlpha)
    let r = stageView.leftQuickAddRect
    gpuLeftQuickAddLayer.frame = r
    let localRect = CGRect(origin: .zero, size: r.size)
    gpuLeftQuickAddLayer.path = CGPath(ellipseIn: localRect.insetBy(dx: 0.5, dy: 0.5), transform: nil)
    let fill = stageView.quickAddHovered
      ? ThemeColorParser.nsColor(hex: stageView.theme.quickAddHoverHex, alpha: 0.96)
      : ThemeColorParser.nsColor(hex: stageView.theme.quickAddFillHex, alpha: stageView.theme.quickAddFillAlpha)
    let stroke = ThemeColorParser.nsColor(hex: stageView.theme.bubbleBorderHex, alpha: stageView.quickAddHovered ? 0.45 : 0.24)
    gpuLeftQuickAddLayer.fillColor = fill.cgColor
    gpuLeftQuickAddLayer.strokeColor = stroke.cgColor
    gpuLeftQuickAddLayer.lineWidth = 1.0

    let plusColor = stageView.quickAddHovered
      ? ThemeColorParser.nsColor(hex: stageView.theme.quickAddHoverIconHex)
      : ThemeColorParser.nsColor(hex: stageView.theme.quickAddIconHex)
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
      max(shyLidDroop, max(emotionRestingLidDroop, max(stageView.overlays.rubWarmupLidDroop, thinkingLidDroop)))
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
    computeCanonicalSpriteGeometry(size: img.size, rig: rig, physics: physics)
  }

  func computeCanonicalSpriteGeometry(
    size: CGSize, rig: PoseRigSpec?, physics: [String: Double]? = nil
  ) -> (width: CGFloat, height: CGFloat, baselineLift: CGFloat) {
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let spriteScale = CGFloat(rig?.scaleFactor ?? 1.0)
    let params = physics ?? stageView.playback.currentFormManifest?.physicsParams ?? [:]
    var baseH = canonicalH * spriteScale * CGFloat(params["growthScale"] ?? 1) / CGFloat(max(0.1, params["canvasOccupancy"] ?? 1))
    var baseW = baseH * (size.width / max(1, size.height))
    let maxSafeW = stageView.bounds.width * 0.96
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

  func lookupAttachmentSpec(_ idOrAsset: String) -> AttachmentItemSpec? {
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
    let rig = rigOverride ?? stageView.playback.currentFormManifest?.resolvedPoseRig(forAsset: baseImageName)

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
      if let itemSpec, let form = stageView.playback.currentFormManifest, !itemSpec.isCompatible(withForm: form) {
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
  static func renderAttachmentMatrixCell(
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
    view.sprites.activeMorph = nil
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    let out = NSImage(size: cellSize)
    out.addRepresentation(rep)
    return out
  }

  /// Renders a live engine mid-transition frame at progress `t` (`0...1`) between two sprites
  /// to visually prove smooth equal-energy crossfade & wearable landmark gliding!
  static func renderTransitionSampleCell(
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
    view.sprites.activeMorph = nil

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
        view.sprites.activeMorph = nil
      } else if var m = view.sprites.activeMorph {
        m.elapsed = t
        view.sprites.activeMorph = m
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
    ctx.setAlpha(stageView.quickAddAlpha)
    let r = stageView.leftQuickAddRect
    let fill = stageView.quickAddHovered
      ? ThemeColorParser.nsColor(hex: stageView.theme.quickAddHoverHex, alpha: 0.96)
      : ThemeColorParser.nsColor(hex: stageView.theme.quickAddFillHex, alpha: stageView.theme.quickAddFillAlpha)
    fill.setFill()
    NSBezierPath(ovalIn: r).fill()

    let stroke = ThemeColorParser.nsColor(hex: stageView.theme.bubbleBorderHex, alpha: stageView.quickAddHovered ? 0.45 : 0.24)
    stroke.setStroke()
    NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).stroke()

    let plusColor = stageView.quickAddHovered
      ? ThemeColorParser.nsColor(hex: stageView.theme.quickAddHoverIconHex)
      : ThemeColorParser.nsColor(hex: stageView.theme.quickAddIconHex)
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

  var isSpringActiveForDraw: Bool {
    abs(squashPos) > 0.002 || abs(squashVel) > 0.005
  }

  // MARK: - Stage coordination

  func configureLayers() {
    gpuShadowLayer.isHidden = true
    stageView.overlays.hideDizzyLayers()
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
  }

  func attachSprites() {
    stageView.layer?.addSublayer(gpuShadowLayer)
    stageView.overlays.attachBehindSprite()
    stageView.layer?.addSublayer(gpuOutgoingSpriteLayer)
    stageView.layer?.addSublayer(gpuSpriteLayer)
    stageView.overlays.attachInFrontOfSprite()
  }

  func attachQuickAdd(backingScale: CGFloat) {
    gpuLeftQuickAddLayer.isHidden = true
    gpuLeftQuickAddLayer.contentsScale = backingScale
    gpuLeftQuickAddPlusLayer.contentsScale = backingScale
    gpuLeftQuickAddPlusLayer.fillColor = nil
    gpuLeftQuickAddPlusLayer.lineWidth = 1.9
    gpuLeftQuickAddPlusLayer.lineCap = .round
    gpuLeftQuickAddLayer.addSublayer(gpuLeftQuickAddPlusLayer)
    stageView.layer?.addSublayer(gpuLeftQuickAddLayer)
  }

  func advanceBlend(clampedDt: TimeInterval, dirty: inout Bool) {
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
  }

  func advanceSpring(clampedDt: TimeInterval, dirty: inout Bool) {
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
  }

  func advanceGaze(dt: TimeInterval, clampedDt: TimeInterval, blackboard: any ContextBlackboard, dirty: inout Bool) {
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
      let rawX = CGFloat(blackboard.value(for: stageView.gazeXBlackboardKey)?.doubleValue ?? 0.0)
      let rawY = CGFloat(blackboard.value(for: stageView.gazeYBlackboardKey)?.doubleValue ?? 0.0)
      let isHoveredNow = stageView.isPointerInsidePet || (blackboard.value(for: stageView.hoveredBlackboardKey)?.boolValue ?? false)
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
      let allowShyGaze = livingActive && effectiveLivingEmotionKey == "calm" && idleReturnSoftLockRemaining <= 0.001 && !stageView.didDrag && !isLiftedState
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
      let targetThinkIntensity: CGFloat = (isThinkingActive && !isLiftedState && !stageView.didDrag) ? 1.0 : 0.0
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
  }

  func advanceMotion(dt: TimeInterval, clampedDt: TimeInterval, blackboard: any ContextBlackboard, dirty: inout Bool) {
    // 2.6 L1 ContextBlackboard -> Damped Pendulum Drag Swing (uses precomputed keys -> zero string allocs!)
    let lifted = blackboard.value(for: stageView.liftedBlackboardKey)?.boolValue ?? false
    let dragVx = CGFloat(blackboard.value(for: stageView.dragVxBlackboardKey)?.doubleValue ?? 0.0)
    if lifted && abs(dragVx) > 15 { travelSign = dragVx < 0 ? -1 : 1 }
    if lifted != isLiftedState {
      isLiftedState = lifted
      dirty = true
    }
    let visualLifted = stageView.playback.isLiftedVisualPose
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
    if isJoyHopIntent, let seg = stageView.playback.activeSegment, seg.count >= 4 {
      let totalDur = Double(seg.count) / max(1.0, seg.fps)
      let u = max(0.0, min(1.0, stageView.playback.segmentElapsed / max(0.1, totalDur)))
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
  }

  func advanceBreathing(dt: TimeInterval, clampedDt: TimeInterval, dirty: inout Bool) {
    // 3. Continuous Living Idle breathing layer (SKIPPED during authored video sequences & 60Hz jump/fall overrides!)
    if baseImage != nil && !stageView.playback.authoredSequence && jumpOverrideImage == nil {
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
      let isCalmLowPower = stageView.isCalmStationaryIdleForLowPower
      if isCalmLowPower {
        calmIdleSeconds += clampedDt
        if !hasPrunedTransientCachesThisIdle && calmIdleSeconds >= 5.0 {
          hasPrunedTransientCachesThisIdle = true
          stageView.pruneTransientVideoFrameCaches()
        }
      } else {
        calmIdleSeconds = 0.0
        hasPrunedTransientCachesThisIdle = false
      }
      let highMotionLiving = !isCalmLowPower
      let targetRate = isLivingIdleActive
        ? (stageView.playback.currentFormManifest?.physicsParams["idleFrameRate"] ?? (highMotionLiving ? 30.0 : 12.0))
        : (stageView.playback.currentFormManifest?.physicsParams["idleFrameRate"] ?? 24.0)
      if idleRedrawAccum >= 1.0 / max(1.0, min(60.0, targetRate)) {
        idleRedrawAccum = 0
        dirty = true
      }
    } else {
      calmIdleSeconds = 0.0
      hasPrunedTransientCachesThisIdle = false
    }
  }

  func draw(_ dirtyRect: NSRect) {
    // Pure GPU CoreAnimation fast path: backing store stays empty transparent, zero CPU rasterization!
    if isUsingGPULayerPath && canUseGPULayerFastPath {
      return
    }
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }

    let winAlpha = stageView.window?.alphaValue ?? -1
    let winVisible = stageView.window?.isVisible ?? false
    let winOrigin = stageView.window?.frame.origin ?? .zero
    let modeLabel = stageView.flightOverride.map { "flight:\($0.imageLabel)" } ?? "idle:\(stageView.playback.lastPoseSignature)"
    let drawSig = "\(modeLabel)|\(baseImage != nil || stageView.flightOverride?.image != nil)|\(stageView.bubbleText ?? "nil")|\(String(format: "%.2f", winAlpha))|\(winVisible)|\(String(format: "%.1f", stageView.quickAddAlpha))|\(Int(winOrigin.x)),\(Int(winOrigin.y))"
    if drawSig != lastLoggedDrawSig {
      lastLoggedDrawSig = drawSig
      TransitionDiagnostics.shared.log(
        "petView.draw",
        "actor=\(stageView.actorId) mode=\(modeLabel) bubble=\(stageView.bubbleText ?? "nil") winAlpha=\(String(format: "%.2f", winAlpha)) vis=\(winVisible) plusA=\(String(format: "%.2f", stageView.quickAddAlpha)) origin=(\(String(format: "%.1f", winOrigin.x)),\(String(format: "%.1f", winOrigin.y))) squash=\(String(format: "%.3f", squashPos)) idle=\(String(format: "%.3f", idlePhase))"
      )
    }

    // 0. Single-window 60fps cross-window flight pose override (exact same anchor & shadow as normal mode!)
    if let flight = stageView.flightOverride, let img = flight.image {
      flightDrawCount += 1
      let aspect = img.size.width / max(1.0, img.size.height)
      let baseH = flight.targetHeight
      let baseW = baseH * aspect
      let baseBottomY = stageView.bounds.midY - baseH / 2 + stageView.baseVerticalOffset + stageView.flightCenterOffset

      ctx.saveGState()
      ctx.translateBy(x: stageView.bounds.midX, y: baseBottomY)
      ctx.rotate(by: flight.rotationRad)
      ctx.scaleBy(x: flight.horizontalFlip * flight.scaleX, y: flight.scaleY)
      // Skip expensive per-frame CPU Gaussian blur shadow on 24/60fps authored sequences & livingIdle packs (matches GPU fast path!)
      if !stageView.playback.authoredSequence && livingIdle == nil {
        ctx.setShadow(
          offset: LayeredPetView.ambientShadowOffset,
          blur: LayeredPetView.ambientShadowBlur,
          color: NSColor.black.withAlphaComponent(LayeredPetView.ambientShadowAlpha).cgColor
        )
      }
      img.draw(
        in: NSRect(x: -baseW / 2, y: 0, width: baseW, height: baseH),
        from: .zero,
        operation: .sourceOver,
        fraction: 1.0
      )
      ctx.restoreGState()

      stageView.acknowledgeDraw()
      return
    }

    // 1. Base actor visual (canonical physical height normalization + 60fps crossfade morph + live eyes + wearables)
    let hasJumpOverride = (jumpOverrideImage != nil)
    let livingFallback = hasJumpOverride ? nil : resolveActiveLivingVisual()
    if let img = jumpOverrideImage ?? livingFallback?.image ?? baseImage {
      let toRig = hasJumpOverride ? nil : stageView.playback.currentFormManifest?.resolvedPoseRig(forAsset: baseImageName)
      let toGeom = computeCanonicalSpriteGeometry(for: img, rig: toRig)

      // Living Idle subtle breathing & micro weight sway + cozy deep sleep breathing + gaze-coupled curiosity lean
      let visualLifted = stageView.playback.isLiftedVisualPose
      let breathAmp: CGFloat = stageView.playback.isSleepingRestPose ? 0.030 : 0.018
      let breathSpeed: Double = stageView.playback.isSleepingRestPose ? 0.62 : 1.0
      let breathFactor: CGFloat = (stageView.playback.authoredSequence || hasJumpOverride) ? 0 : (visualLifted ? 0.25 : 1.0)
      let breathY = CGFloat(sin(idlePhase * breathSpeed)) * breathAmp * breathFactor
      let breathX = -breathY * 0.55
      let gazeLean = (!hasJumpOverride && shouldDrawLiveEyes) ? (-lookX * 0.024) : 0.0
      let swayRad: CGFloat
      if visualLifted || stageView.playback.authoredSequence || hasJumpOverride {
        swayRad = 0.0
      } else if stageView.playback.isSleepingRestPose {
        swayRad = CGFloat(sin(idlePhase * 0.30)) * 0.015
      } else {
        swayRad = CGFloat(sin(idlePhase * 0.5)) * 0.009 + gazeLean
      }

      let squash = ((stageView.playback.authoredSequence || hasJumpOverride) && !isSpringActiveForDraw) ? 0 : squashPos
      let effJumpScaleX: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleX - 1.0) * 0.22) : jumpScaleX
      let effJumpScaleY: CGFloat = hasJumpOverride ? (1.0 + (jumpScaleY - 1.0) * 0.22) : jumpScaleY
      let scaleX = mirrorSign * max(0.75, (1.0 + squash * 0.24 + breathX) * effJumpScaleX)
      let scaleY = max(0.75, (1.0 - squash * 0.24 + breathY) * effJumpScaleY)

      // Fixed canonical physical ground plane shared across EVERY pose & EVERY stage!
      let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
      let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset

      // Grounded elliptical desk contact shadow (stays anchored on desk while pet jumps or dangles!)
      let sitShadowFactor: CGFloat = stageView.isPerchedOnWindowEdge
        ? max(0.0, min(1.0, 1.0 - stageView.windowLedgeSitBlend(forTargetIntent: stageView.playback.displayedIntent ?? "idle.front")))
        : 1.0
      let effectiveShadowOpacity = jumpShadowOpacity * sitShadowFactor
      let hideShadowForMidair = isLiftedState
        || stageView.playback.displayedIntent == "pickup.flail"
        || (stageView.playback.displayedIntent == "pickup.fall" && !hasJumpOverride)
        || stageView.playback.isSidePeekingPose
      if !hideShadowForMidair && effectiveShadowOpacity > 0.02 {
        let shadowFade = max(0.18, 1.0 - hopLiftOffset / 80.0)
        let shadowW = min(stageView.bounds.width * 0.62, toGeom.width * 0.44 * (0.72 + 0.28 * shadowFade) * (1.0 + squash * 0.22))
        let shadowH = max(5.0, canonicalH * 0.072 * (0.70 + 0.30 * shadowFade))
        let shadowRect = CGRect(x: stageView.bounds.midX - shadowW * 0.5, y: groundY - shadowH * 0.45, width: shadowW, height: shadowH)
        ctx.saveGState()
        let shadowAlpha = (stageView.theme.appearanceMode == .dark ? 0.32 : 0.20) * shadowFade * effectiveShadowOpacity
        let shadowColor = stageView.theme.appearanceMode == .dark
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
        ctx.translateBy(x: stageView.bounds.midX, y: groundY + hopLiftOffset + pivotLocalY)
        ctx.rotate(by: pendulumAngle)
        ctx.translateBy(x: 0, y: -pivotLocalY)
        ctx.scaleBy(x: scaleX, y: scaleY)
      } else {
        ctx.translateBy(x: stageView.bounds.midX, y: groundY + hopLiftOffset)
        ctx.rotate(by: swayRad)
        ctx.scaleBy(x: scaleX, y: scaleY)
      }
      // Skip extra CPU Gaussian blur shadow on 24/60fps authored sequences & livingIdle packs (grounded desk contact shadow already anchors the pet — matches GPU fast path 1:1 with zero shadow flash!)
      if !stageView.playback.authoredSequence && livingIdle == nil {
        ctx.setShadow(
          offset: LayeredPetView.ambientShadowOffset,
          blur: LayeredPetView.ambientShadowBlur,
          color: NSColor.black.withAlphaComponent(LayeredPetView.ambientShadowAlpha).cgColor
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
        let (fromAlpha, toAlpha) = LayeredPetView.crossfadeOpacities(forNormalizedProgress: t)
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

    stageView.overlays.drawParticles(in: ctx)

    // 3. Subtle speech bubble at top (smooth alpha fade-in)
    if let text = stageView.bubbleText, !text.isEmpty, stageView.bubbleAlpha > 0.01 {
      ClaySpeechBubble.draw(text, alpha: stageView.bubbleAlpha, bounds: stageView.bounds, theme: stageView.theme, in: ctx)
    }

    // 4. Hover-revealed left-side quick-add `+` button (desktop floating stage)
    if stageView.showsLeftQuickAdd && stageView.quickAddAlpha > 0.02 {
      drawLeftQuickAdd(in: ctx)
    }

    // 5. Notify VSync-confirmed handoff waiters once real pixels have been drawn into backing store
    if baseImage != nil { stageView.acknowledgeDraw() }
  }
}
