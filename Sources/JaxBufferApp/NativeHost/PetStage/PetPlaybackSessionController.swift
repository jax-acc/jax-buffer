import QuartzCore
import Cocoa
import ImageIO
import os
import PetCore

/// Owns the pending ticket, segment queue, audio clock and committed timeline. A visual commit is the only frame advance.
@MainActor
final class PetPlaybackSessionController {
  private unowned let stageView: LayeredPetView

  init(stageView: LayeredPetView) { self.stageView = stageView }

  func beginTick() {
    currentTickDecodeMs = 0
    currentTickGPUSyncMs = 0
  }

  func beginRemount() {
    mountGeneration &+= 1
    posePlaybackRevision &+= 1
    invalidatePlayback()
  }

  func resetSegments() {
    segmentQueue.removeAll()
    stopDanceAudio()
    activeSegment = nil
    segmentElapsed = 0
    currentFrameIndex = 0
    lastPoseSignature = ""
    lastMotionIntent = nil
    lastReportedRemainingTransitionMs = -1
  }

  func settleFromFlight(restingIntentSignature: String) {
    segmentQueue.removeAll()
    invalidatePlayback()
    activeSegment = nil
    lastPoseSignature = restingIntentSignature
  }

  func noteDisplayedForm() { displayedForm = currentFormManifest }
  func retainLivingPlates(_ paths: Set<String>) { livingPlates = paths }
  func beginStaticRequest(_ name: String) -> Bool { pendingStaticImages.insert(name).inserted }
  func endStaticRequest(_ name: String) { pendingStaticImages.remove(name) }

  enum FrameSource {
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

  struct FrameSegment {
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
    var isBody = false

    var pluginNames: [String] {
      switch source {
      case .paths(let paths): return paths.filter { $0.hasPrefix("plugin://") }
      case .animatedClip(let path, _, _): return path.hasPrefix("plugin://") ? [path] : []
      }
    }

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

    func lap(for tick: Int) -> Int {
      guard looping, tick >= count else { return 0 }
      let start = min(max(0, loopStartIndex), max(0, count - 1))
      return 1 + (tick - count) / max(1, count - start)
    }

    func index(for tick: Int) -> Int {
      let n = count
      if tick < n { return tick }
      guard looping else { return max(0, n - 1) }
      let start = min(max(0, loopStartIndex), max(0, n - 1))
      return start + (tick - n) % max(1, n - start)
    }
  }

  var playbackTelemetry: LayeredPetView.PlaybackTelemetry {
    let requested = pendingSegment ?? activeSegment
    return LayeredPetView.PlaybackTelemetry(
      intentId: displayedIntent ?? "idle.front",
      activeLabel: activeSegment?.label ?? stageView.sprites.baseImageName,
      frameIndex: currentFrameIndex,
      frameCount: requested?.count ?? (stageView.sprites.baseImage == nil ? 0 : 1),
      fps: requested?.fps ?? 0,
      isLooping: requested?.looping ?? true,
      queuedLabels: segmentQueue.map(\.label),
      facingLeft: stageView.sprites.travelSign < 0
    )
  }

  /// True while actively stepping a multi-frame transition or pose clip authored above 30fps (e.g. 60fps transitions & animations),
  /// allowing `DesktopFloatingStageAdapter` to run at native 60Hz instead of dropping half the frames at 30Hz!
  var prefers60HzPlayback: Bool {
    if stageView.overlays.activeOverlayClip != nil { return true }
    if stageView.overlays.shakeToken != nil { return true }
    guard let seg = pendingSegment ?? activeSegment else { return false }
    if isFirstFramePending { return seg.fps > 30.5 }
    let playingMultiFrame = (seg.count > 1 || !segmentQueue.isEmpty)
      && (seg.looping || !segmentQueue.isEmpty || currentFrameIndex < seg.count - 1)
    guard playingMultiFrame else { return false }
    return seg.fps > 30.5
  }

  /// Current stage tick cadence (12 / 30 / 60 Hz) reported by the hosting stage adapter for perf telemetry.
  var reportedStageCadenceHz: Double = 30.0

  func hasOneShotSequence(for intent: String) -> Bool {
    guard hasAcceptedOrPlayingOneShot, displayedIntent == intent, let tail = segmentQueue.last ?? pendingSegment ?? activeSegment else { return false }
    return tail.label == intent && !tail.looping && tail.count > 1
  }

  /// Exact remaining duration (ms) of all in-flight Enter/Exit transition clips ahead of the target pose segment
  /// (including any un-fired choreography opening cue frames up to `cueFrameIndex`).
  var remainingTransitionMs: Int64 {
    guard let seg = pendingSegment ?? activeSegment, let session = playbackSession, !session.stage.isTerminal else { return 0 }
    if session.stage == .acceptedPending { return max(1, session.remainingTransitionMs) }
    var totalSeconds = 0.0
    if !seg.isBody {
      totalSeconds = Double(max(1, seg.count - currentFrameIndex)) / max(1.0, seg.fps)
      for queued in segmentQueue.prefix(while: { !$0.isBody }) {
        totalSeconds += Double(queued.count) / max(1.0, queued.fps)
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
  var actionLifecyclePhase: PetLifecyclePhase {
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
  var authoredSequence: Bool {
    guard let seg = activeSegment, seg.count > 1,
          currentFormManifest?.physicsParams["authoredFrameBlend"] != nil else { return false }
    if !segmentQueue.isEmpty || seg.looping { return true }
    return currentFrameIndex < seg.count - 1
  }
  var isSleepingRestPose: Bool {
    guard let intent = displayedIntent else { return false }
    let sleepIntent = (intent == "rest.sleep" || intent == "ambient.meetingQuiet" || intent == "parasite.modeNap")
    return sleepIntent && !authoredSequence
  }
  var showsSleepZzz: Bool {
    guard let intent = displayedIntent else { return false }
    return intent == "sleep.prone" || intent == "sleep.supine" || isSleepingRestPose
  }
  var isLiftedVisualPose: Bool {
    stageView.sprites.isLiftedState || displayedIntent == "gesture.lifted" || displayedIntent == "physical.lifted" || displayedIntent == "pickup.flail"
  }
  private var isWindowLedgeSittingPose: Bool {
    stageView.isPerchedOnWindowEdge && windowLedgeSitBlend(forTargetIntent: displayedIntent ?? "idle.front") > 0.5
  }
  var isSidePeekingPose: Bool {
    if displayedIntent == "peek.edge" { return true }
    if let seg = activeSegment, case .animatedClip(let path, _, _) = seg.source {
      return path.contains("t_hidden_to_peek") || path.contains("t_peek_to_hidden") || path.contains("peek_edge")
    }
    return false
  }

  func windowLedgeSitBlend(forTargetIntent targetIntent: String) -> CGFloat {
    if let seg = activeSegment, case .animatedClip(let assetPath, _, _) = seg.source {
      let denom = CGFloat(max(1, seg.count - 1))
      let u = CGFloat(min(max(0, currentFrameIndex), max(0, seg.count - 1))) / denom
      if let authored = LayeredPetView.windowLedgeSitBlend(forClipAssetPath: assetPath, progress: u) {
        return authored
      }
    }
    return targetIntent == "sit.ledge" ? 1.0 : 0.0
  }

  private func notifyWindowLedgeSitBlendIfNeeded() {
    let blend = windowLedgeSitBlend(forTargetIntent: displayedIntent ?? "idle.front")
    guard abs(blend - stageView.lastNotifiedSitBlend) > 0.002 else { return }
    stageView.lastNotifiedSitBlend = blend
    stageView.onWindowLedgeSitBlendChanged?(blend)
  }
  private(set) var posePlaybackRevision: UInt64 = 0
  private(set) var displayedForm: FormManifest?
  private(set) var displayedIntent: String?
  private(set) var segmentQueue: [FrameSegment] = []
  // The renderer may resync the outgoing image while the incoming segment waits for audio or pixels.
  private(set) var activeSegment: FrameSegment?
  private var pendingSegment: FrameSegment?
  var isFirstFramePending: Bool { playbackSession?.stage == .acceptedPending }
  private var nextVariantByIntent: [String: Int] = [:]

  var activeVariantPatchName: String? { activeSegment?.variantPatch?.url.lastPathComponent }
  private(set) var segmentElapsed: TimeInterval = 0
  private var pendingDanceAudio: URL?
  private var pendingPoseAudioLoops: Bool = false
  private var pendingPoseAudioWaitsForBody: Bool = false
  private var dancePlayer: AudioPlaybackHandle?

  func stopDanceAudio() {
    pendingDanceAudio = nil
    pendingPoseAudioLoops = false
    pendingPoseAudioWaitsForBody = false
    dancePlayer?.cancel()
    dancePlayer = nil
    reservationDeadline = nil
    startAnchor = nil
  }

  private func beginSegment(
    _ segment: FrameSegment, at index: Int, performance: PlaybackIdentity? = nil
  ) {
    guard presentationEnabled, let intent = displayedIntent else { return }
    let body = segment.isBody
    let id = PlaybackIdentity(
      requestID: performance?.requestID ?? pendingIdentity?.request ?? UUID(),
      performanceID: performance?.performanceID ?? pendingIdentity?.performance ?? UUID(),
      segmentOrdinal: (performance?.segmentOrdinal ?? -1) + 1, mountGeneration: mountGeneration,
      assetRevision: assetRevision, dependentAssetRevision: dependentAssetRevision,
      variantIdentity: segment.variantPatch?.url.path, poseRevision: posePlaybackRevision,
      ownerActivationID: performance?.ownerActivationID ?? pendingIdentity?.owner ?? activeAssetOwners.values.first,
      resolvedIntent: intent, segmentKind: body ? .body : .transition)
    let remaining = segmentQueue.prefix { !$0.isBody }.reduce(0.0) { $0 + Double($1.count) / $1.fps }
    var session = PlaybackSessionStateMachine(
      identity: id, frameCount: segment.count, startFrame: index,
      durationMs: Int64(ceil(Double(segment.count - index) * 1000 / segment.fps)),
      queuedTransitionMs: Int64(ceil(remaining * 1000)),
      isOneShot: !(segmentQueue.last ?? segment).looping && (segmentQueue.last ?? segment).count > 1,
      isLastSegment: segmentQueue.isEmpty)
    if performance != nil {
      guard var previous = playbackSession, previous.advance(to: session) else { return }
      session = previous
    }
    let audioURL = !pendingPoseAudioWaitsForBody || body ? pendingDanceAudio : nil
    let clocked = audioURL != nil && pendingPoseAudioWaitsForBody
    performanceStartedAt = stageView.hostTime()
    guard let first = session.accept(atMs: Int64(performanceStartedAt * 1000), audioClocked: clocked) else { return }
    playbackSession = session
    pendingFirst = nil
    holdFractionMs = 0
    // Attach the new consumer before withdrawing the old scope so its already
    // queued next-segment frame can be promoted instead of decoded twice.
    let retiringScope = performance == nil ? nil : frameScope
    if retiringScope != nil {
      frameScope = UUID()
      pendingOverlay = nil
    }
    defer {
      if let retiringScope { stageView.frameCache.cancelPlayback(scope: retiringScope) }
    }
    pendingSegment = segment
    let initialTick = Int((segmentElapsed * segment.fps + 1e-8).rounded(.down))
    lastRequestedTick = initialTick
    requestedLogicalTickBySequence[first.identity.frameRequestSequence] = initialTick
    let effect = body ? stageView.playbackEvents?.effect(for: intent, owner: id.ownerActivationID) : nil
    stageView.overlays.bind(effect, baseDirectories: segment.baseDirectories)
    timeline = PlaybackTimelineEvaluator(identity: id, mouthTrack: effect?.mouthTrack,
                                         choreography: choreographyCues(for: segment))
    if let audioURL {
      pendingDanceAudio = nil
      let ignoreSilence = stageView.audio.explicitUserAudioIntent == intent
      let owner = id.ownerActivationID ?? stageView.pluginAssetOwner?(audioURL).flatMap { stageView.audio.ownerActivationID(for: $0) }
      if clocked {
        dancePlayer = stageView.audio.prepareDanceAsync(
          url: audioURL, performanceID: id.performanceID, ignoreContextSilence: ignoreSilence,
          ownerActivationID: owner
        ) { [weak self] decision in
          self?.audioPrepared(decision, for: id)
        }
      } else {
        // AAC accompanies the transition but never supplies the visual clock.
        dancePlayer = stageView.audio.prepareAndStartDanceHandle(
          url: audioURL, performanceID: id.performanceID, ignoreContextSilence: ignoreSilence,
          looping: pendingPoseAudioLoops, ownerActivationID: owner)
      }
    }
    requestPixels(first, in: segment)
  }

  private func audioPrepared(_ decision: DancePreparation, for id: PlaybackIdentity) {
    guard isCurrent(id) else {
      if case .ready(let handle) = decision { handle.cancel() }
      return
    }
    let state: PlaybackPendingReadiness.AudioState
    switch decision {
    case .muted: state = .muted
    case .timedOut: state = .timedOut
    case .unavailable, .cancelled: state = .unavailable
    case .ready: state = .ready
    }
    // The coordinator owns the timeout race. Record its single winning decision on this segment.
    let now = Int64(stageView.hostTime() * 1000)
    let deadline = Int64(performanceStartedAt * 1000) + PlaybackSessionStateMachine.audioTimeoutMs
    let when = state == .timedOut ? max(now, deadline) : now
    let accepted = playbackSession?.resolveAudio(state, for: id, atMs: when)
    if case .ready(let handle) = decision {
      if accepted == .ready { dancePlayer = handle } else { handle.cancel() }
    }
    releaseFirstFrame()
  }

  private func releaseFirstFrame() {
    guard let (first, image, receipt) = pendingFirst, let session = playbackSession, isCurrent(first.identity),
          session.stage == .acceptedPending, session.readiness.imageReady else { return }
    let id = session.identity
    if session.readiness.audioState == .ready {
      if !session.readiness.startScheduled {
        guard let player = dancePlayer, playbackSession?.scheduleStart(for: id) == true else { return }
        let target = stageView.hostTime() + 0.080
        reservationDeadline = stageView.hostTime() + 0.300
        stageView.audio.scheduleDance(player, atHostTime: target) { [weak self] sample in
          guard let self, self.isCurrent(id), self.playbackSession?.stage == .acceptedPending,
                self.reservationDeadline != nil else { return }
          self.reservationDeadline = nil
          if let sample, sample.performanceID == id.performanceID {
            self.startAnchor = sample.anchorHostTime
          } else {
            _ = self.playbackSession?.revokeAudioStart(for: id, muted: false)
            self.stopDanceAudio()
          }
          self.releaseFirstFrame()
        }
        return
      }
      if let deadline = reservationDeadline {
        guard stageView.hostTime() >= deadline else { return }
        _ = playbackSession?.revokeAudioStart(for: id, muted: false)
        stopDanceAudio()
      }
      if let anchor = startAnchor {
        if dancePlayer?.snapshot == nil {
          // Revocation is synchronous in the audio mailbox, including mute before the anchor.
          _ = playbackSession?.revokeAudioStart(for: id, muted: true)
          stopDanceAudio()
        } else if stageView.hostTime() < anchor { return }
      }
    }
    guard playbackSession?.readiness.canCommitFirstFrame == true else { return }
    pendingFirst = nil
    present(first, image: image, receipt: receipt)
  }

  private func choreographyCues(for segment: FrameSegment) -> [PlaybackTimelineEvaluator.Cue] {
    guard segment.isBody, !segment.looping else { return [] }
    var cues: [PlaybackTimelineEvaluator.Cue] = []
    if let beat = activeChoreography, beat.intentId == segment.label {
      cues.append(.init(id: "beat", frame: beat.cueFrameIndex))
      if beat.holdDuration > 0 {
        cues.append(.init(id: "pause", frame: min(beat.holdFrameIndex, segment.count - 1),
                          holdMs: Int64((beat.holdDuration * 1000).rounded())))
      }
    }
    if let multi = activeMultiStageChoreography, multi.intentId == segment.label {
      for (i, stage) in multi.stages.enumerated() {
        cues.append(.init(id: "enter\(i)", frame: stage.startFrame))
        if stage.holdAtEndSeconds > 0 {
          cues.append(.init(id: "hold\(i)", frame: min(segment.count - 1, stage.endFrame),
                            holdMs: Int64((stage.holdAtEndSeconds * 1000).rounded())))
        }
      }
    }
    return cues
  }

  private func requestPixels(_ request: PlaybackFrameRequest, in segment: FrameSegment) {
    guard let work = pixels(segment, index: request.frameIndex, current: true) else {
      failPlayback(request)
      return
    }
    let started = CACurrentMediaTime()
    let needsBoundaryHitCheck = (playbackSession?.stage == .acceptedPending && previousClip != nil)
    let hit = needsBoundaryHitCheck && (stageView.frameCache.image(for: work.key) != nil)
    var synchronousCommitMs: Double = 0
    let accepted = stageView.frameCache.requestForDisplay(
      work.key, scope: frameScope, sequence: request.identity.frameRequestSequence,
      firstFrame: isFirstFramePending, decode: work.decode
    ) { [weak self] image, receipt in
      guard let self, isCurrent(request.identity), let session = playbackSession else { return }
      let callbackStart = CACurrentMediaTime()
      let elapsed = (callbackStart - started) * 1000
      guard let image else {
        failPlayback(request)
        return
      }
      if session.stage == .acceptedPending {
        guard playbackSession?.markImageReady(request) == true else { return }
        if let previousClip {
          PetPerfLogger.shared.recordSegmentBoundary(
            fromClip: previousClip, toClip: segment.label, frameIndex: request.frameIndex,
            decodeMs: elapsed, cacheHit: hit, audioMs: 0, totalMs: elapsed)
        }
        stageView.frameCache.holdForDisplay(image, scope: frameScope)
        pendingFirst = (request, image, receipt)
        releaseFirstFrame()
      } else {
        present(request, image: image, receipt: receipt)
      }
      synchronousCommitMs += (CACurrentMediaTime() - callbackStart) * 1000
    }
    // Attribute only cache-lookup / request overhead to decodeMs, never GPU commit or prefetch work.
    let lookupMs = max(0, (CACurrentMediaTime() - started) * 1000 - synchronousCommitMs)
    currentTickDecodeMs += lookupMs
    if !accepted { failPlayback(request) }
  }

  private func present(_ request: PlaybackFrameRequest, image: CGImage, receipt: FrameApplication) {
    guard let session = playbackSession, isCurrent(request.identity),
          let state = timeline?.prepare(request, in: session),
          (pendingOverlay?.request.identity.frameRequestSequence ?? 0) <= request.identity.frameRequestSequence
    else { return }
    pendingOverlay = nil
    stageView.frameCache.holdForDisplay(nil, scope: frameScope)
    if let (mode, work) = stageView.overlays.overlayPixels(frame: request.frameIndex) {
      // Hold at most one body. Old overlay callbacks carry only the ticket.
      stageView.frameCache.holdForDisplay(image, scope: frameScope)
      pendingOverlay = (request, image, receipt)
      let accepted = stageView.frameCache.requestForDisplay(
        work.key, scope: frameScope, sequence: request.identity.frameRequestSequence,
        firstFrame: isFirstFramePending, decode: work.decode
      ) { [weak self] overlay, overlayReceipt in
        guard let self, isCurrent(request.identity), let waiting = pendingOverlay,
              waiting.request == request else { return }
        pendingOverlay = nil
        stageView.frameCache.holdForDisplay(nil, scope: frameScope)
        commitVisual(request, image: waiting.image, state: state, receipt: waiting.receipt,
                     overlay: overlay.map { (mode, work.key.frameIndex, $0) }, overlayReceipt: overlayReceipt)
      }
      if accepted { return }
      pendingOverlay = nil
      stageView.frameCache.holdForDisplay(nil, scope: frameScope)
    }
    commitVisual(request, image: image, state: state, receipt: receipt, overlay: nil)
  }

  private func commitVisual(
    _ request: PlaybackFrameRequest, image: CGImage, state: PlaybackTimelineEvaluator.ContinuousState,
    receipt: FrameApplication, overlay: (AnimatedOverlayEffectSpec, Int, CGImage)?,
    overlayReceipt: FrameApplication? = nil
  ) {
    guard var session = playbackSession, var evaluator = timeline, let segment = pendingSegment ?? activeSegment,
          isCurrent(request.identity), evaluator.prepare(request, in: session) == state else { return }
    let first = session.stage == .acceptedPending
    let id = request.identity, index = request.frameIndex
    let start = CACurrentMediaTime()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if first {
      if startBlend.duration >= 0.02 && stageView.sprites.canUseGPULayerFastPath && stageView.sprites.lastRenderedGPUCGImage != nil {
        stageView.sprites.beginGPUCrossfadeFromCurrentVisual(duration: startBlend.duration, incomingCGImage: image)
      }
      stageView.sprites.beginBodyPresentation()
      activeSegment = segment
      pendingSegment = nil
    }
    currentFrameIndex = index
    let blend = currentFormManifest?.physicsParams["authoredFrameBlend"] ?? min(0.095, max(0.045, 0.45 / segment.fps))
    stageView.sprites.transitionBaseSprite(to: sprite(image, segment: segment), assetName: segment.cacheKey(at: index),
                         blendDuration: first ? (stageView.sprites.gpuCrossfade == nil ? startBlend.duration : 0) : blend,
                         curve: first ? startBlend.curve : "easeInOut", cgImage: image)
    stageView.overlays.updateMouthPosition(state.mouth)
    if !stageView.sprites.syncGPULayersIfEligible() { stageView.needsDisplay = true }
    stageView.overlays.presentBodyOverlay(overlay)
    if id.segmentKind == .body { stageView.playbackEvents?.publish(.presentation(request, state)) }
    CATransaction.commit()
    guard isCurrent(id), let events = evaluator.commit(request, in: &session) else { return }
    if first { session.beginPlaying(for: session.identity) }
    playbackSession = session
    timeline = evaluator
    receipt.markApplied()
    if overlay != nil { overlayReceipt?.markApplied() }
    if first && segment.isBody, let nextVariant {
      nextVariantByIntent[nextVariant.intent] = nextVariant.ordinal
      self.nextVariant = nil
    }
    if session.remainingHoldMs > 0 {
      segmentElapsed = Double(index) / segment.fps
      holdFractionMs = 0
    }
    let now = CACurrentMediaTime()
    let commitSyncMs = (now - start) * 1000
    currentTickGPUSyncMs += commitSyncMs
    let committedLogicalTick = requestedLogicalTickBySequence.removeValue(forKey: id.frameRequestSequence)
    if requestedLogicalTickBySequence.count > 32 {
      requestedLogicalTickBySequence = requestedLogicalTickBySequence.filter { $0.key >= id.frameRequestSequence }
    }
    if first {
      actualStageCommitHz = 0
      submissionStart = now
      lastSubmittedAt = nil
      submittedFrames = 0
      lastCommittedPerformanceID = id.performanceID
      lastCommittedSegmentOrdinal = id.segmentOrdinal
      lastCommittedLogicalTick = committedLogicalTick ?? index
      PetPerfLogger.shared.recordCommittedFrame(skipped: 0)
      PetPerfLogger.shared.recordTransitionGPUCommit(intent: id.resolvedIntent,
        generation: stageView.activeTransitionGeneration, gpuSyncMs: commitSyncMs)
    } else {
      let currentLogicalTick = committedLogicalTick ?? index
      var skipped = 0
      if lastCommittedPerformanceID == id.performanceID,
         lastCommittedSegmentOrdinal == id.segmentOrdinal,
         let prevTick = lastCommittedLogicalTick {
        if currentLogicalTick > prevTick + 1 {
          skipped = currentLogicalTick - prevTick - 1
        }
      }
      lastCommittedPerformanceID = id.performanceID
      lastCommittedSegmentOrdinal = id.segmentOrdinal
      lastCommittedLogicalTick = currentLogicalTick
      PetPerfLogger.shared.recordCommittedFrame(skipped: skipped)
    }
    if let last = lastSubmittedAt {
      PetPerfLogger.shared.recordDisplayInterval(ms: (now - last) * 1000)
      submittedFrames += 1
      if let start = submissionStart, now > start { actualStageCommitHz = Double(submittedFrames) / (now - start) }
    }
    lastSubmittedAt = now
    prefetch(after: request, in: segment)
    notifyWindowLedgeSitBlendIfNeeded()
    guard isCurrent(id) else { return }
    emitCues(events, request: request, first: first, segment: segment)
    if first { stageView.onPlaybackCadenceChanged?() }
  }

  private func emitCues(
    _ events: [PlaybackTimelineEvaluator.CueID], request: PlaybackFrameRequest,
    first: Bool, segment: FrameSegment
  ) {
    let id = request.identity, generation = stageView.activeTransitionGeneration
    for event in events {
      guard isCurrent(id) else { return }
      guard case .choreography(let name) = event else { continue }
      switch name {
      case "beat":
        choreographyCueFired = true
        lastReportedRemainingTransitionMs = 0
        stageView.onEnterTransitionCompleted?(generation, id.resolvedIntent)
        if isCurrent(id) { activeChoreography?.onCueReached?() }
      case "pause":
        choreographyHoldConsumed = true
        choreographyHoldRemaining = activeChoreography?.holdDuration ?? 0
      default:
        if name.hasPrefix("enter"), let i = Int(name.dropFirst(5)),
           let stages = activeMultiStageChoreography?.stages, stages.indices.contains(i) {
          fireMultiStageEntryIfNeeded(frameIndex: stages[i].startFrame)
        } else if name.hasPrefix("hold") {
          multiStageHoldRemaining = Double(playbackSession?.remainingHoldMs ?? 0) / 1000
          multiStageHoldElapsed = 0
        }
      }
    }
    guard isCurrent(id) else { return }
    if segment.isBody {
      stageView.playbackEvents?.publish(.cues(request, events))
      guard isCurrent(id) else { return }
      if !segment.looping && segment.count > 1 {
        stageView.onOneShotFrameAdvanced?(generation, id.resolvedIntent, request.frameIndex)
      }
    }
    guard isCurrent(id) else { return }
    if first && pendingStageCompletion && segment.isBody && remainingTransitionMs == 0 {
      pendingStageCompletion = false
      if lastReportedRemainingTransitionMs != 0 {
        lastReportedRemainingTransitionMs = 0
        if id.resolvedIntent == "idle.front" { stageView.onExitTransitionCompleted?(generation, id.resolvedIntent) }
        else { stageView.onEnterTransitionCompleted?(generation, id.resolvedIntent) }
      }
    } else if remainingTransitionMs > 0 && remainingTransitionMs != lastReportedRemainingTransitionMs {
      lastReportedRemainingTransitionMs = remainingTransitionMs
      stageView.onLifecycleTransitionProgress?(generation, remainingTransitionMs)
    }
  }

  // Plan crossings before issuing a decode. Pending frames never consume a hold or end a segment.
  private func evaluateFrameCrossing(toward target: Int, in segment: FrameSegment) {
    guard var session = playbackSession, let timeline, session.stage == .playing else { return }
    let local = session.endsOnLastFrame ? target : segment.index(for: target)
    guard let index = timeline.nextFrame(toward: local, in: session) else { return }
    let tick = session.endsOnLastFrame ? index : target
    guard let previous = lastRequestedTick, tick > previous,
          let request = session.requestFrame(index, startsNewLoop: segment.lap(for: tick) > segment.lap(for: previous))
    else { return }
    playbackSession = session
    lastRequestedTick = tick
    requestedLogicalTickBySequence[request.identity.frameRequestSequence] = tick
    requestPixels(request, in: segment)
  }

  private func finishSegmentIfReady(_ segment: FrameSegment) {
    guard var session = playbackSession, session.stage == .finalFrameCommitted, session.remainingHoldMs == 0,
          let frame = session.committedFrame, isCurrent(frame.identity) else { return }
    if !segmentQueue.isEmpty {
      let next = segmentQueue.removeFirst()
      let start = activatePendingChoreographyIfMatching(segment: next)
      previousClip = segment.label
      segmentElapsed = Double(start) / next.fps
      startBlend = (currentFormManifest?.physicsParams["authoredFrameBlend"] ?? 0.06, "easeInOut")
      pendingStageCompletion = true
      stageView.overlays.clearAnimatedOverlay()
      beginSegment(next, at: start, performance: frame.identity)
    } else if session.complete(for: frame.identity) {
      playbackSession = session
      retireSegment()
      activeChoreography = nil
      choreographyHoldRemaining = 0
      clearMultiStageChoreography()
      stopDanceAudio()
      stageView.overlays.clearAnimatedOverlay()
      stageView.playbackEvents?.finish(frame.identity)
      if session.isOneShot { stageView.onOneShotSequenceFinished?(stageView.activeTransitionGeneration, frame.identity.resolvedIntent) }
    }
  }
  var danceAudioSnapshot: AudioClockSnapshot? {
    guard let intent = displayedIntent, BasicDanceCatalog.titles[intent] != nil,
          let sample = dancePlayer?.snapshot, sample.isActuallyPlaying,
          sample.performanceID == playbackIdentity?.performanceID else { return nil }
    return sample
  }

  var danceAudioTime: TimeInterval? {
    guard let intent = displayedIntent,
          BasicDanceCatalog.titles[intent] != nil,
          let player = dancePlayer,
          player.isPlaying else { return nil }
    return player.effectiveAudioTime(atHostTime: stageView.hostTime())
  }
  private(set) var currentFrameIndex: Int = 0
  private(set) var lastPoseSignature: String = ""
  private var lastAppliedRevision: UInt64 = 0
  private var lastMotionIntent: String?
  private(set) var currentFormManifest: FormManifest?
  private(set) var currentTickDecodeMs: Double = 0
  private(set) var currentTickGPUSyncMs: Double = 0

  // Frame-locked interactive one-shot beat choreography (head-pet 甩头 cue + dramatic freeze hold)
  private var pendingChoreography: LayeredPetView.OneShotBeatChoreography? = nil
  private var activeChoreography: LayeredPetView.OneShotBeatChoreography? = nil
  private var choreographyCueFired: Bool = false
  private var choreographyHoldConsumed: Bool = false
  private var choreographyHoldRemaining: TimeInterval = 0.0

  // Multi-stage variable-speed pose choreography (12 expansion poses: snappy entry -> living peak hold -> witty exit)
  private var pendingMultiStageChoreography: LayeredPetView.MultiStageClipChoreography? = nil
  private var activeMultiStageChoreography: LayeredPetView.MultiStageClipChoreography? = nil
  private var multiStageFiredIndices: Set<Int> = []
  private var multiStageHoldRemaining: TimeInterval = 0.0
  private var multiStageHoldElapsed: TimeInterval = 0.0
  private var currentMultiStageSpeedMultiplier: Double = 1.0

  var isMultiStageHoldActiveForTesting: Bool { multiStageHoldRemaining > 0 }
  var activeMultiStageSpeedForTesting: Double { currentMultiStageSpeedMultiplier }
  var firedMultiStageIndicesForTesting: Set<Int> { multiStageFiredIndices }
  private var lastNonIdleDisplayedIntent: String = "idle.front"
  private var lastReportedRemainingTransitionMs: Int64 = -1

  var hasActiveChoreography: Bool {
    activeChoreography != nil || pendingChoreography != nil
      || activeMultiStageChoreography != nil || pendingMultiStageChoreography != nil
  }

  var isInActiveChoreographyAfterCue: Bool {
    activeChoreography != nil && choreographyCueFired
  }

  var activeChoreographyHoldRemaining: TimeInterval {
    max(choreographyHoldRemaining, multiStageHoldRemaining)
  }

  var isActivelyHeadRubbing: Bool {
    stageView.petRubRecognizer.isActivelyRubbing(at: CACurrentMediaTime())
  }

  func armOneShotChoreography(_ choreography: LayeredPetView.OneShotBeatChoreography) {
    pendingChoreography = choreography
    activeChoreography = nil
    choreographyCueFired = false
    choreographyHoldConsumed = false
    choreographyHoldRemaining = 0.0
  }

  func clearOneShotChoreography() {
    pendingChoreography = nil
    activeChoreography = nil
    choreographyCueFired = false
    choreographyHoldConsumed = false
    choreographyHoldRemaining = 0.0
    clearMultiStageChoreography()
  }

  func armMultiStageChoreography(_ choreography: LayeredPetView.MultiStageClipChoreography) {
    pendingMultiStageChoreography = choreography
    activeMultiStageChoreography = nil
    multiStageFiredIndices.removeAll()
    multiStageHoldRemaining = 0.0
    multiStageHoldElapsed = 0.0
    currentMultiStageSpeedMultiplier = 1.0
    if let seg = pendingSegment ?? activeSegment, seg.label == choreography.intentId, !seg.looping, seg.count > 0,
       let session = playbackSession, !session.stage.isTerminal {
      activatePendingMultiStageIfMatching(segment: seg)
      timeline = PlaybackTimelineEvaluator(identity: session.identity, choreography: choreographyCues(for: seg))
      if let frame = session.committedBodyFrame { fireMultiStageEntryIfNeeded(frameIndex: frame) }
    }
  }

  func clearMultiStageChoreography() {
    pendingMultiStageChoreography = nil
    activeMultiStageChoreography = nil
    multiStageFiredIndices.removeAll()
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
      multiStageHoldRemaining = 0.0
      multiStageHoldElapsed = 0.0
      currentMultiStageSpeedMultiplier = pending.stages.first?.speedMultiplier ?? 1.0
    } else if activeMultiStageChoreography?.intentId != segment.label {
      activeMultiStageChoreography = nil
      multiStageFiredIndices.removeAll()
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
    let start = CACurrentMediaTime()
    if let cue = stage.foleyCue { stageView.audio.playFoley(cue) }
    let afterFoley = CACurrentMediaTime()
    if stage.jellyImpulse > 0.01 { stageView.triggerJellyImpulse(strength: stage.jellyImpulse) }
    let bubble = CACurrentMediaTime()
    choreo.onStageEntered?(stage)
    let end = CACurrentMediaTime()
    PetPerfLogger.shared.recordMultiStageEntry(intent: choreo.intentId, stageIndex: stageIdx, frameIndex: frameIndex,
      foleyMs: (afterFoley - start) * 1000, bubbleMs: (end - bubble) * 1000, totalMs: (end - start) * 1000)
  }

  func extendActiveChoreographyHold(by extraSeconds: TimeInterval) {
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
  private(set) var assetRevision: UInt64 = 0
  private(set) var globalRegistryRevision: UInt64 = 0
  private(set) var dependentAssetRevision: UInt64 = 0
  private(set) var mountGeneration: UInt64 = 0
  private struct CachedClipEntry {
    let clip: AnimatedWebPClip
    let url: URL
    let baseDirectories: [URL]
    let clearGeneration: UInt64
    let pluginModuleId: String?
    let pluginActivationID: UUID?
  }

  private var animatedClipCache: [ClipKey: CachedClipEntry] = [:]
  private struct ClipKey: Hashable {
    let revision: UInt64
    let registryRevision: UInt64
    let name: String
  }
  private var lastCommittedPerformanceID: UUID?
  private var lastCommittedSegmentOrdinal: Int?
  private var lastCommittedLogicalTick: Int?
  private var requestedLogicalTickBySequence: [UInt64: Int] = [:]
  private(set) var livingPlates: Set<String> = []
  private struct StaticKey: Hashable {
    let registryRevision: UInt64
    let name: String
    let baseDirectories: [URL]
  }
  private var staticKeys: [StaticKey: FrameCacheKey] = [:]
  private var pendingStaticImages: Set<String> = []
  private var hubForm: String?
  private(set) var decodeBucketPx = 0
  private var bucketSource = 0
  private var lastSubmittedAt: TimeInterval?
  private var submittedFrames = 0
  private var submissionStart: TimeInterval?
  private(set) var actualStageCommitHz: Double = 0
  private(set) var playbackSession: PlaybackSessionStateMachine?
  private var timeline: PlaybackTimelineEvaluator?
  private typealias WaitingFrame = (request: PlaybackFrameRequest, image: CGImage, receipt: FrameApplication)
  private var pendingFirst: WaitingFrame?
  private var pendingOverlay: WaitingFrame?
  private var frameScope = UUID()

  private func retireSegment() {
    stageView.frameCache.cancelPlayback(scope: frameScope)
    frameScope = UUID()
    pendingFirst = nil
    pendingOverlay = nil
    requestedLogicalTickBySequence.removeAll(keepingCapacity: true)
  }
  private var lastRequestedTick: Int?
  private var nextVariant: (intent: String, ordinal: Int)?
  private var startBlend: (duration: TimeInterval, curve: String) = (0, "easeInOut")
  private var previousClip: String?
  private var performanceStartedAt: TimeInterval = 0
  private var reservationDeadline: TimeInterval?
  private var startAnchor: TimeInterval?
  private var holdFractionMs = 0.0
  private var pendingStageCompletion = false
  private var pendingIdentity: (request: UUID, owner: UUID?, performance: UUID?)?
  private var activeAssetOwners: [String: UUID] = [:]
  private var dependencyActivations: [String: UUID] = [:]
  private var pluginAssetIdentities: [URL: (module: String, key: String)] = [:]
  private(set) var presentationEnabled = true
  var playbackIdentity: PlaybackIdentity? { playbackSession?.identity }
  var committedBodyFrame: Int? { playbackSession?.committedBodyFrame }
  var hasAcceptedOrPlayingOneShot: Bool { playbackSession?.hasAcceptedOrPlayingOneShot == true }

  func preparePlayback(requestID: UUID, ownerActivationID: UUID?, performanceID: UUID? = nil) {
    pendingIdentity = (requestID, ownerActivationID, performanceID)
  }

  func configureFrameCacheRecovery() {
    stageView.frameCache.setOnPressureRecoveredToNormal { [weak self] in
      guard let self else { return }
      self.hubForm = nil
      if let form = self.currentFormManifest, !self.stageView.sprites.livingAssetBaseDirectories.isEmpty {
        self.prewarmHub(form: form, directories: self.stageView.sprites.livingAssetBaseDirectories)
      }
    }
  }

  func setFrameScheduler(_ scheduler: any FrameDecodeScheduling) {
    invalidatePlayback()
    stageView.frameScheduler = scheduler
    stageView.frameCache = PetFrameCache(
      assetRevision: assetRevision, formId: hubForm ?? "",
      scheduler: scheduler, label: stageView.actorId
    )
    configureFrameCacheRecovery()
    lastPoseSignature = ""
    staticKeys.removeAll()
    pendingStaticImages.removeAll()
    livingPlates.removeAll()
  }

  func setPresentationEnabled(_ enabled: Bool) {
    guard presentationEnabled != enabled else { return }
    presentationEnabled = enabled
    if !enabled {
      mountGeneration &+= 1
      stageView.endTimedOverlay()
      invalidatePlayback()
      stageView.invalidateDraws()
      // The host keeps inactive panels for reuse. Retain the displayed sprite, but retire
      // speculative frames and jobs from this mount before the next one can request pixels.
      stageView.frameCache.clear()
      pendingStaticImages.removeAll()
      stageView.geometry.cancelRasterization()
      hubForm = nil
      lastPoseSignature = ""
    }
  }

  struct PrewarmedClipSnapshot: Sendable {
    let registryRevision: UInt64
    let clearGeneration: UInt64
    let formId: String
    let batchIndex: Int
    let baseDirectories: [URL]
    let entries: [AnimatedWebPClip.PrewarmedClipEntry]
  }

  func installPrewarmedClips(_ snapshot: PrewarmedClipSnapshot) {
    guard snapshot.registryRevision == globalRegistryRevision,
          snapshot.clearGeneration == AnimatedWebPClip.clearGeneration else { return }
    if let currentFormId = currentFormManifest?.formId, currentFormId != snapshot.formId {
      return
    }
    for entry in snapshot.entries {
      var verifiedActivation: UUID?
      if let module = entry.pluginModuleId {
        guard let expected = entry.pluginActivationID,
              let live = stageView.audio.ownerActivationID(for: module),
              expected == live else {
          continue
        }
        verifiedActivation = live
        pluginAssetIdentities[entry.url] = (module, live.uuidString + "/" + entry.url.path)
      }
      let key = ClipKey(revision: assetRevision, registryRevision: globalRegistryRevision, name: entry.name)
      animatedClipCache[key] = CachedClipEntry(
        clip: entry.clip,
        url: entry.url,
        baseDirectories: snapshot.baseDirectories,
        clearGeneration: snapshot.clearGeneration,
        pluginModuleId: entry.pluginModuleId,
        pluginActivationID: verifiedActivation
      )
    }
  }

  /// Unfiltered read-only inspection helpers so tests can prove stale snapshots were never written
  /// into the underlying cache rather than merely hidden by read-time validity filters.
  var rawAnimatedClipCacheCountForTesting: Int { animatedClipCache.count }
  func rawHasAnimatedClipEntryForTesting(named name: String) -> Bool {
    animatedClipCache.keys.contains { $0.name == name }
  }
  var rawStaticKeyCountForTesting: Int { staticKeys.count }

  func hasCachedAnimatedClipForTesting(named name: String, baseDirectories: [URL]) -> Bool {
    let key = ClipKey(revision: assetRevision, registryRevision: globalRegistryRevision, name: name)
    guard let entry = animatedClipCache[key],
          entry.clearGeneration == AnimatedWebPClip.clearGeneration,
          entry.baseDirectories == baseDirectories else { return false }
    if let module = entry.pluginModuleId {
      guard let expected = entry.pluginActivationID,
            let live = stageView.audio.ownerActivationID(for: module),
            expected == live else { return false }
    }
    return true
  }

  func registryDidChange(_ registry: PackRegistry) {
    globalRegistryRevision = registry.formAssetsRevision
    // File paths can recur across activations. Keep unrelated pixels and work in flight,
    // but make unmounted or activation-changed plugin keys unreachable even when the actor already left the pose.
    staticKeys = staticKeys.filter { key, value in
      key.registryRevision == globalRegistryRevision && value.patchIdentity == nil && !key.name.hasPrefix("plugin://")
    }
    pluginAssetIdentities = pluginAssetIdentities.filter { _, value in
      guard registry.isPluginPackMounted(moduleId: value.module),
            let live = stageView.audio.ownerActivationID(for: value.module) else { return false }
      return value.key.hasPrefix(live.uuidString + "/")
    }
    animatedClipCache = animatedClipCache.filter { key, entry in
      guard key.registryRevision == globalRegistryRevision,
            entry.clearGeneration == AnimatedWebPClip.clearGeneration,
            !key.name.hasPrefix("plugin://"),
            entry.pluginModuleId == nil else { return false }
      return true
    }
    guard let session = playbackSession else { return }
    let ownerChanged = activeAssetOwners.contains { name, activation in
      stageView.audio.ownerActivationID(for: name) != activation || !registry.isPluginPackMounted(moduleId: name)
    }
    let removed = ([pendingSegment ?? activeSegment].compactMap { $0 } + segmentQueue).contains { segment in
      segment.pluginNames.contains { registry.resolveSafeVisualURL(named: $0) == nil }
    }
    if removed || ownerChanged || (session.identity.segmentKind == .body &&
        registry.forms[currentFormManifest?.formId ?? ""]?.intents[session.identity.resolvedIntent] == nil) {
      dependentAssetRevision &+= 1
      clearAssetCache()
    }
  }

  func invalidatePlayback() {
    let old = playbackSession?.identity
    if let old { playbackSession?.cancel(for: old) }
    retireSegment()
    pendingStageCompletion = false
    nextVariant = nil
    pendingSegment = nil
    lastRequestedTick = nil
    timeline = nil
    activeAssetOwners.removeAll()
    stopDanceAudio()
    stageView.overlays.clearBinding()
    stageView.sprites.invalidateJumpRequests()
    if let old { stageView.playbackEvents?.publish(.cancelled(old)) }
  }

  func isCurrent(_ id: PlaybackIdentity) -> Bool {
    presentationEnabled && id.mountGeneration == mountGeneration && id.assetRevision == assetRevision
      && id.dependentAssetRevision == dependentAssetRevision && id.poseRevision == posePlaybackRevision
      && playbackSession?.identity.isSameSegment(as: id) == true && playbackSession?.stage.isTerminal == false
  }

  private func failBodyResolution(intent: String, ordinal: Int) {
    let id = PlaybackIdentity(
      requestID: pendingIdentity?.request ?? UUID(), performanceID: pendingIdentity?.performance ?? UUID(),
      segmentOrdinal: ordinal, mountGeneration: mountGeneration, assetRevision: assetRevision,
      dependentAssetRevision: dependentAssetRevision, poseRevision: posePlaybackRevision,
      ownerActivationID: pendingIdentity?.owner ?? activeAssetOwners.values.first,
      resolvedIntent: intent, segmentKind: .body)
    playbackSession = .failedResolution(identity: id)
    finishFailure(id)
  }

  private func failPlayback(_ request: PlaybackFrameRequest) {
    guard playbackSession?.fail(request) == true else { return }
    finishFailure(request.identity)
  }

  private func finishFailure(_ id: PlaybackIdentity) {
    segmentQueue.removeAll()
    clearOneShotChoreography()
    invalidatePlayback()
    stageView.endTimedOverlay()
    stageView.onPlaybackFailure?(id)
  }

  // The raw ANMF is indexed in source pixels. Use its unscaled aspect ratio for layout even
  // after a thumbnail rounds a non-square clip's pixel dimensions.
  func bucket(for clip: AnimatedWebPClip, asset: String, remember: Bool) -> Int {
    let longest = max(clip.pixelWidth, clip.pixelHeight)
    let size = CGSize(width: clip.pixelWidth, height: clip.pixelHeight)
    let rig = currentFormManifest?.resolvedPoseRig(forAsset: asset)
    let actualRenderedRect = stageView.sprites.computeCanonicalSpriteGeometry(size: size, rig: rig)
    let px = DecodeResolutionBucketSolver.bucket(
      renderedSize: CoreSize(width: actualRenderedRect.width, height: actualRenderedRect.height),
      backingScaleFactor: Double(stageView.window?.backingScaleFactor ?? 1), sourcePixels: longest,
      previousBucket: bucketSource == longest ? decodeBucketPx : nil)
    if remember { bucketSource = longest; decodeBucketPx = px }
    return px
  }

  struct PixelRequest: Sendable {
    let key: FrameCacheKey
    let decode: @Sendable () -> CGImage?
  }

  private func pixels(_ segment: FrameSegment, index: Int, current: Bool = false) -> PixelRequest? {
    switch segment.source {
    case .paths(let paths):
      return staticPixels(paths[index], directories: segment.baseDirectories)
    case .animatedClip(let name, let clip, let reversed):
      let size = bucket(for: clip, asset: name, remember: current)
      return clipPixels(clip, index: reversed ? clip.frameCount - 1 - index : index,
                        bucket: size, patch: segment.variantPatch)
    }
  }

  func clipPixels(
    _ clip: AnimatedWebPClip, index: Int, bucket: Int, patch: AnimatedWebPClip? = nil
  ) -> PixelRequest {
    let key = FrameCacheKey(assetIdentity: pluginAssetIdentities[clip.url]?.key ?? clip.url.path,
                            assetRevision: assetRevision, decodeBucketPx: bucket, frameIndex: index,
                            patchIdentity: patch.map { pluginAssetIdentities[$0.url]?.key ?? $0.url.path })
    return PixelRequest(key: key) {
      clip.decodeCGImage(at: index, maxDimension: bucket, replacingRegionWith: patch)
    }
  }

  func cachedStaticKey(named name: String, directories: [URL]) -> FrameCacheKey? {
    staticKeys[StaticKey(registryRevision: globalRegistryRevision, name: name, baseDirectories: directories)]
  }

  func staticPixels(_ name: String, directories: [URL]) -> PixelRequest? {
    let cacheKey = StaticKey(registryRevision: globalRegistryRevision, name: name, baseDirectories: directories)
    if let key = staticKeys[cacheKey] {
      return PixelRequest(key: key) { Self.readStill(URL(fileURLWithPath: key.assetIdentity)) }
    }
    guard let url = resolveSafeAsset(named: name, baseDirectories: directories, load: { $0 }) else { return nil }
    let module = PackPathSecurity.parsePluginAssetURI(name)?.moduleId ?? stageView.pluginAssetOwner?(url)
    let activation = module.flatMap { stageView.audio.ownerActivationID(for: $0) }
    let key = FrameCacheKey(assetIdentity: url.path, assetRevision: assetRevision, decodeBucketPx: 768,
                            frameIndex: 0, patchIdentity: activation?.uuidString)
    staticKeys[cacheKey] = key
    return PixelRequest(key: key) { Self.readStill(url) }
  }

  nonisolated static func readStill(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let raw = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else { return nil }
    return materializeNativeBGRA(raw)
  }

  /// Leap preparation shares frame ownership with the stage, including in-flight requests.
  func prepareFlightSprites(
    _ urls: [String: URL], ready: @escaping @MainActor ([String: NSImage]) -> Void
  ) {
    guard !urls.isEmpty else { ready([:]); return }
    var images: [String: NSImage] = [:]
    var remaining = urls.count
    for (name, url) in urls {
      let key = FrameCacheKey(assetIdentity: url.path, assetRevision: assetRevision,
                              decodeBucketPx: 768, frameIndex: 0)
      let accept: @MainActor @Sendable (CGImage?) -> Void = { [weak self] image in
        if let image { images[name] = self?.sprite(image) }
        remaining -= 1
        if remaining == 0 { ready(images) }
      }
      if !stageView.frameCache.request(key, priority: .handoff, decode: { Self.readStill(url) }, completion: accept) {
        accept(nil)
      }
    }
  }

  func loadStill(
    _ name: String, directories: [URL], priority: FrameDecodePriority,
    apply: @escaping @MainActor @Sendable (CGImage) -> Void
  ) {
    guard let work = staticPixels(name, directories: directories) else { return }
    stageView.frameCache.requestForDisplay(work.key, priority: priority, decode: work.decode) { [weak self] image, receipt in
      guard let self, work.key.assetRevision == assetRevision, let image else { return }
      apply(image)
      receipt.markApplied()
    }
  }

  private func resolveSafeImage(named name: String, baseDirectories: [URL]) -> NSImage? {
    guard let work = staticPixels(name, directories: baseDirectories) else { return nil }
    if let image = stageView.frameCache.image(for: work.key) { return sprite(image) }
    if pendingStaticImages.insert(name).inserted {
      let accepted = stageView.frameCache.requestForDisplay(work.key, decode: work.decode) { [weak self] image, receipt in
        guard let self else { return }
        pendingStaticImages.remove(name)
        guard let image else { return }
        for (slot, asset) in requestedAttachments where asset == name {
          stageView.sprites.equippedAttachmentImages[slot] = sprite(image)
          receipt.markApplied()
        }
        if !stageView.sprites.syncGPULayersIfEligible() { stageView.needsDisplay = true }
      }
      if !accepted { pendingStaticImages.remove(name) }
    }
    return stageView.frameCache.image(for: work.key).map { sprite($0) }
  }

  private var requestedAttachments: [String: String] = [:]

  func sprite(_ image: CGImage, segment: FrameSegment? = nil) -> NSImage {
    var size = NSSize(width: image.width, height: image.height)
    if case .animatedClip(_, let clip, _) = segment?.source {
      size = NSSize(width: clip.pixelWidth, height: clip.pixelHeight)
    }
    return NSImage(cgImage: image, size: size)
  }

  func prefetch(
    _ work: PixelRequest?, priority: FrameDecodePriority, scope: UUID? = nil, lookaheadSlot: Int? = nil
  ) {
    guard let work else { return }
    stageView.frameCache.request(
      work.key, priority: priority, scope: scope, lookaheadSlot: lookaheadSlot, decode: work.decode
    )
  }

  private func prefetch(after request: PlaybackFrameRequest, in segment: FrameSegment) {
    let frame = request.frameIndex
    var window: [(PixelRequest, FrameDecodePriority, Int?)] = []
    var keys = Set<FrameCacheKey>()
    func include(_ work: PixelRequest?, _ priority: FrameDecodePriority, _ slot: Int? = nil) {
      if let work, keys.insert(work.key).inserted { window.append((work, priority, slot)) }
    }
    if let next = segmentQueue.first { include(pixels(next, index: 0), .nextSegment) }
    // All frames in a WebP segment share the current render geometry. Do not resolve
    // the rig again for every lookahead slot on every display tick.
    let future: (Int) -> PixelRequest?
    switch segment.source {
    case .animatedClip(_, let clip, let reversed):
      let bucket = decodeBucketPx
      future = { index in
        self.clipPixels(clip, index: reversed ? clip.frameCount - 1 - index : index,
                        bucket: bucket, patch: segment.variantPatch)
      }
    case .paths:
      future = { self.pixels(segment, index: $0) }
    }
    let frameBytes = max(1, decodeBucketPx) * max(1, decodeBucketPx) * 4
    let allowedLookahead = stageView.frameCache.lookaheadDepth(
      frameBytes: frameBytes, requested: 10, scope: frameScope
    )
    if segment.count > 1 {
      var lookaheadAdded = 0
      for offset in 1...10 {
        let next = frame + offset
        if next >= segment.count && !segment.looping { break }
        let index = segment.index(for: next)
        if index == frame { break }
        let isPriorityFrame = (index == stageView.overlays.priorityFrame)
        let priority: FrameDecodePriority = isPriorityFrame ? .handoff : .lookahead
        let slot: Int?
        if !isPriorityFrame {
          guard lookaheadAdded < allowedLookahead else { continue }
          lookaheadAdded += 1
          slot = lookaheadAdded
        } else {
          slot = nil
        }
        include(future(index), priority, slot)
        if let (_, fx) = stageView.overlays.overlayPixels(frame: index) { include(fx, priority, slot) }
      }
    }
    if let current = future(frame) { keys.insert(current.key) }
    if let (_, fx) = stageView.overlays.overlayPixels(frame: frame) { keys.insert(fx.key) }
    stageView.frameCache.updatePlaybackWindow(scope: frameScope, keeping: keys,
                                              through: request.identity.frameRequestSequence)
    // Hit/join before reserving bytes: an existing pixel never consumes another slot.
    for (work, priority, slot) in window {
      prefetch(work, priority: priority, scope: frameScope, lookaheadSlot: slot)
    }
  }

  func prewarmHub(form: FormManifest, directories: [URL]) {
    guard hubForm != form.formId else { return }
    hubForm = form.formId
    stageView.frameCache.updateContext(assetRevision: assetRevision, formId: form.formId)
    let names = Array(Set(form.intents.keys.sorted().compactMap { key in
      form.transitions.first { $0.fromIntent == form.defaultIntentId && $0.toIntent == key }?
        .resolvedSegments.first?.clipAsset
    })).sorted().prefix(PetFrameCache.hubLimit)
    let orderedNames = Array(names)
    let epoch = AnimatedWebPClip.clearGeneration
    let cache = stageView.frameCache, revision = assetRevision, formId = form.formId
    stageView.frameScheduler.schedule(priority: .hub) {
      let canonicalDirs = directories.map(PackPathSecurity.canonicalRootDirectory)
      var urls: [URL] = []
      urls.reserveCapacity(orderedNames.count)
      for name in orderedNames {
        if let safeURL = PackPathSecurity.resolveRegularVisualFile(named: name, inCanonicalDirectories: canonicalDirs) {
          urls.append(safeURL)
        }
      }
      let clips = urls.compactMap { AnimatedWebPClip.cached(url: $0, generation: epoch) }
      cache.prewarmHub(clips, assetRevision: revision, formId: formId)
    }
  }

  /// Releases transient 60fps video frame caches after settling in calm idle, keeping `living_idle` & its silhouettes warm.
  func pruneTransientVideoFrameCaches() {
    guard playbackSession?.stage != .acceptedPending else { return }
    stageView.frameCache.pruneTransientFrames()
  }

  var pinnedLivingPlateCountForTesting: Int { livingPlates.filter { hasPinnedLivingPlateForTesting(named: $0) }.count }
  func hasPinnedLivingPlateForTesting(named asset: String) -> Bool {
    guard livingPlates.contains(asset) else { return false }
    return staticKeys.contains { $0.key.name == asset && stageView.frameCache.image(for: $0.value) != nil }
  }

  func updateFormContext(
    _ form: FormManifest?,
    attachmentCatalog: [String: AttachmentItemSpec]
  ) {
    if let prevId = currentFormManifest?.formId, let nextId = form?.formId, prevId != nextId {
      animatedClipCache.removeAll(keepingCapacity: true)
    }
    currentFormManifest = form
    stageView.sprites.setAttachmentCatalog(attachmentCatalog, for: form)
    if !(stageView.sprites.isUsingGPULayerPath && stageView.sprites.canUseGPULayerFastPath) {
      stageView.needsDisplay = true
    }
  }

  /// Clears cached pack images so hot-reloading an external/override pack updates visuals on the next frame!
  func clearAssetCache() {
    posePlaybackRevision &+= 1
    invalidatePlayback()
    stageView.invalidateDraws()
    stageView.endTimedOverlay()
    assetRevision &+= 1
    hubForm = nil
    stageView.frameCache.updateContext(assetRevision: assetRevision, formId: "")
    staticKeys.removeAll()
    pendingStaticImages.removeAll()
    stageView.geometry.clearAssetCache()
    livingPlates.removeAll()
    animatedClipCache.removeAll()
    dependencyActivations.removeAll()
    pluginAssetIdentities.removeAll()
    AnimatedWebPClip.clearSharedCache()
    BasicDanceCatalog.invalidateCache()
    stopDanceAudio()
    activeSegment = nil
    segmentQueue.removeAll()
    segmentElapsed = 0
    currentFrameIndex = 0
    lastReportedRemainingTransitionMs = -1
    stageView.sprites.clearAssetCache()
    lastPoseSignature = ""
  }

  func apply(state: ComposedActorState) {
    defer { pendingIdentity = nil }
    guard presentationEnabled else { return }
    let isNewLiveRevision = (state.stateRevision > 0 && state.stateRevision != lastAppliedRevision)

    if let pose = state.pose {
      let clipSig = pose.recipe.declaredClipAssets.joined(separator: ",")
      let sig = "\(pose.resolvedIntent)|\(pose.recipe.visualAsset ?? "")|\((pose.recipe.frameAssets ?? []).joined(separator: ","))|\(clipSig)"
      let hasMultiFrames = !(pose.recipe.frameAssets ?? []).isEmpty || !pose.recipe.resolvedClipAssets.isEmpty
      let shouldReplayOneShot = isNewLiveRevision && state.restartsPose && !pose.recipe.looping && hasMultiFrames
      if sig != lastPoseSignature || playbackSession == nil || shouldReplayOneShot || pendingIdentity != nil {
        let transitionStart = CACurrentMediaTime()
        let transitionFromIntent = displayedIntent ?? "none"
        invalidatePlayback()
        posePlaybackRevision &+= 1
        if pose.recipe.audioKey != nil, let audioURL = state.oneShotAudioURL {
          pendingDanceAudio = audioURL
          pendingPoseAudioLoops = pose.recipe.looping
          pendingPoseAudioWaitsForBody = (BasicDanceCatalog.titles[pose.resolvedIntent] != nil)
          stageView.audio.prewarmDanceAudio(url: audioURL, ownerActivationID: pendingIdentity?.owner)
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
        if previousIntent != displayedIntent, stageView.isPointerInsidePet, let win = stageView.window {
          let localPt = stageView.convert(win.mouseLocationOutsideOfEventStream, from: nil)
          stageView.geometry.applyClayCursor(for: localPt, forceSet: false)
        }
        if pose.resolvedIntent == "progression.evolved" || pose.resolvedIntent == "reaction.delivered" {
          stageView.triggerCelebrationSparks()
          stageView.triggerJellyImpulse(strength: 0.38)
        } else if pose.resolvedIntent == "social.wave" {
          stageView.triggerJellyImpulse(strength: 0.24)
        }
        if !showsSleepZzz {
          stageView.overlays.clearSleepParticles()
        }
        var segments: [FrameSegment] = []
        let targetNativeLeft = (pose.recipe.facing == .left)
        if !continueCycle && pose.recipe.strideWidthRatio != nil {
          stageView.sprites.travelSign = stageView.sprites.manualTravelSign ?? stageView.patrolDirection?() ?? (targetNativeLeft ? -1 : 1)
        }

        var pendingTransitionSpringImpulse: CGFloat = 0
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
                let start = (segOffset == 0 && isInSequence) ? (segSpec.frames.firstIndex(of: stageView.sprites.baseImageName) ?? 0) : 0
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
              pendingTransitionSpringImpulse = CGFloat(min(0.65, transition.springImpulse))
            }
          }
        }

        // 2. Append target pose Animated WebP clip(s), legacy frame sequence, or static visual (lazy LRU decoded!)
        let bodyStart = segments.count
        let poseClips = pose.recipe.resolvedClipAssets
        let poseFramePaths = pose.recipe.frameAssets ?? []
        if !poseClips.isEmpty {
          for (clipIdx, clipRel) in poseClips.enumerated() {
            guard let clip = resolveAnimatedClip(named: clipRel, baseDirectories: pose.assetBaseDirectories),
                  clip.frameCount > 0 else {
              // A missing middle/tail body invalidates the whole performance, including its lead-in.
              failBodyResolution(intent: pose.resolvedIntent, ordinal: bodyStart + clipIdx)
              return
            }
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
              nextVariant = (pose.resolvedIntent, (ordinal + 1) % (variants.count + 1))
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

        for i in bodyStart..<segments.count { segments[i].isBody = true }
        // Plugin manifests also use relative paths.
        // Resolve ownership from the chosen file, independently of who requested playback.
        for segment in segments {
          switch segment.source {
          case .animatedClip(_, let clip, _):
            for url in [clip.url, segment.variantPatch?.url].compactMap({ $0 }) {
              if let module = pluginAssetIdentities[url]?.module {
                activeAssetOwners[module] = stageView.audio.ownerActivationID(for: module)
              }
            }
          case .paths(let names):
            for name in segment.pluginNames {
              if let module = PackPathSecurity.parsePluginAssetURI(name)?.moduleId {
                activeAssetOwners[module] = stageView.audio.ownerActivationID(for: module)
              }
            }
            if let first = names.first, !first.hasPrefix("plugin://"),
               let key = staticPixels(first, directories: segment.baseDirectories)?.key, key.patchIdentity != nil,
               let module = stageView.pluginAssetOwner?(URL(fileURLWithPath: key.assetIdentity)) {
              activeAssetOwners[module] = stageView.audio.ownerActivationID(for: module)
            }
          }
        }
        if let audioURL = state.oneShotAudioURL, let module = stageView.pluginAssetOwner?(audioURL) {
          activeAssetOwners[module] = stageView.audio.ownerActivationID(for: module)
        }
        if dependencyActivations != activeAssetOwners {
          dependencyActivations = activeAssetOwners
          dependentAssetRevision &+= 1
        }
        let clipOpenMs = (CACurrentMediaTime() - clipOpenStart) * 1000
        if pendingTransitionSpringImpulse > 0.01 {
          stageView.triggerJellyImpulse(strength: pendingTransitionSpringImpulse)
        }
        if let first = segments.first, first.count > 0, segments.count > bodyStart {
          let wasPlayingMidClip = (activeSegment?.count ?? 0) > 1 && (
            (activeSegment?.looping == true) ||
            currentFrameIndex < (activeSegment?.count ?? 1) - 1 ||
            !segmentQueue.isEmpty
          )
          let hadJumpOverride = (stageView.sprites.jumpOverrideImage != nil)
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
            stageView.sprites.clearOutgoingPose()
          } else if hadJumpOverride && (pose.resolvedIntent == "jump.land" || hasAuthoredTransition) {
            // Bit-exact landing handoff from jump_airborne_34[-1] -> jump_land_34[0] or pickup_fall[-1] -> t_fall_to_idle[0]
            blendDuration = 0.04
          } else if wasPlayingMidClip {
            // Smooth pure-GPU bridge whenever a running animation is interrupted mid-flight!
            blendDuration = max(0.11, state.transition?.blendDuration ?? 0.12)
          } else if authoredZeroBlend && hasAuthoredTransition {
            // Subtle 70ms GPU crossfade when departing living idle absorbs gaze/breathing/emotion differences with zero pupil flash!
            blendDuration = stageView.sprites.lastSyncedWasLivingIdle ? 0.07 : 0.0
          } else {
            blendDuration = max(0.08, state.transition?.blendDuration ?? 0.14)
          }
          let blendCurve = state.transition?.curve ?? "easeInOut"
          if let impulse = state.transition?.springImpulse, impulse > 0.01, (state.transition?.resolvedSegments.isEmpty ?? true) {
            stageView.triggerJellyImpulse(strength: CGFloat(min(0.45, impulse)))
          }
          // Capture outgoing visual BEFORE clearing jumpOverride or mutating activeSegment!
          let firstDecodeStart = CACurrentMediaTime()
          let firstCacheHit = pixels(first, index: index).flatMap { stageView.frameCache.image(for: $0.key) } != nil
          startBlend = (blendDuration, blendCurve)
          segmentQueue = Array(segments.dropFirst())
          segmentElapsed = elapsed
          previousClip = nil
          lastReportedRemainingTransitionMs = -1
          pendingStageCompletion = true
          beginSegment(first, at: index)
          let firstDecodeMs = (CACurrentMediaTime() - firstDecodeStart) * 1000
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
        } else {
          activeSegment = nil
          segmentQueue.removeAll()
          lastPoseSignature = ""
        }
      }
    }

    let assetDirs = state.pose?.assetBaseDirectories ?? []
    if !assetDirs.isEmpty {
      stageView.sprites.livingAssetBaseDirectories = assetDirs
    }
    var resolvedAttachments: [String: NSImage] = [:]
    var resolvedIds: [String: String] = [:]
    requestedAttachments.removeAll()
    for (slotId, itemIdOrAsset) in state.equippedAttachments {
      let spec = stageView.sprites.lookupAttachmentSpec(itemIdOrAsset)
      let assetToLoad = spec?.asset ?? itemIdOrAsset
      requestedAttachments[slotId] = assetToLoad
      resolvedIds[slotId] = itemIdOrAsset
      if let img = resolveSafeImage(named: assetToLoad, baseDirectories: assetDirs) {
        resolvedAttachments[slotId] = img
      }
    }
    stageView.sprites.equippedAttachmentImages = resolvedAttachments
    stageView.sprites.equippedAttachmentIds = resolvedIds

    let nextBubble = state.bubble?.resolvedText
    if nextBubble != stageView.bubbleText {
      if (stageView.bubbleText == nil || stageView.bubbleText?.isEmpty == true) && !(nextBubble?.isEmpty ?? true) {
        stageView.bubbleAlpha = 0.0
      } else if nextBubble == nil || nextBubble?.isEmpty == true {
        stageView.bubbleAlpha = 0.0
      }
      stageView.bubbleText = nextBubble
    }

    let nextMotionIntent = state.motion?.resolvedIntent
    if isNewLiveRevision, let nextMotionIntent, nextMotionIntent != lastMotionIntent {
      stageView.triggerJellyImpulse(strength: 0.38)
    }
    lastMotionIntent = nextMotionIntent
    if state.stateRevision > 0 {
      lastAppliedRevision = state.stateRevision
    }

    if let audioURL = state.oneShotAudioURL, state.pose?.recipe.audioKey == nil {
      let channel = (stageView.pluginAssetOwner?(audioURL)).map { "plugin.\($0)" } ?? "fx"
      NativeAudioPlayer.shared.play(url: audioURL, channel: channel)
    }
    if !stageView.sprites.syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  private func resolveSafeAsset<T>(
    named name: String, baseDirectories: [URL], load: (URL) -> T?
  ) -> T? {
    if name.hasPrefix("plugin://") {
      return (stageView.visualURLResolver?(name)).flatMap(load)
    }
    let canonicalDirs = baseDirectories.map(PackPathSecurity.canonicalRootDirectory)
    guard let safeURL = PackPathSecurity.resolveRegularVisualFile(
      named: name, inCanonicalDirectories: canonicalDirs
    ) else { return nil }
    return load(safeURL)
  }

  func resolveAnimatedClip(named name: String, baseDirectories: [URL]) -> AnimatedWebPClip? {
    let key = ClipKey(revision: assetRevision, registryRevision: globalRegistryRevision, name: name)
    let currentGeneration = AnimatedWebPClip.clearGeneration
    if let cached = animatedClipCache[key],
       cached.clearGeneration == currentGeneration,
       cached.baseDirectories == baseDirectories {
      if let module = cached.pluginModuleId {
        if let expected = cached.pluginActivationID,
           let live = stageView.audio.ownerActivationID(for: module),
           expected == live {
          return cached.clip
        }
        animatedClipCache.removeValue(forKey: key)
        pluginAssetIdentities.removeValue(forKey: cached.url)
      } else {
        return cached.clip
      }
    }
    guard let safeURL = resolveSafeAsset(named: name, baseDirectories: baseDirectories, load: { $0 }),
          let clip = AnimatedWebPClip.cached(url: safeURL, generation: currentGeneration) else {
      return nil
    }
    let pluginModule = PackPathSecurity.parsePluginAssetURI(name)?.moduleId ?? stageView.pluginAssetOwner?(safeURL)
    let pluginActivation = pluginModule.flatMap { stageView.audio.ownerActivationID(for: $0) }
    if let pluginModule, let pluginActivation {
      pluginAssetIdentities[safeURL] = (pluginModule, pluginActivation.uuidString + "/" + safeURL.path)
    }
    if pluginModule == nil || pluginActivation != nil {
      animatedClipCache[key] = CachedClipEntry(
        clip: clip,
        url: safeURL,
        baseDirectories: baseDirectories,
        clearGeneration: currentGeneration,
        pluginModuleId: pluginModule,
        pluginActivationID: pluginActivation
      )
    }
    return clip
  }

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

  // MARK: - Stage coordination

  func advancePlayback(dt: TimeInterval, clampedDt: TimeInterval, dirty: inout Bool) {
    // 1. Multi-segment transition + pose frame sequence playback
    if playbackSession?.stage == .acceptedPending {
      releaseFirstFrame()
    } else if let seg = activeSegment, let id = playbackIdentity, isCurrent(id),
              seg.count > 1 || !segmentQueue.isEmpty {
      let holding = (playbackSession?.remainingHoldMs ?? 0) > 0 || choreographyHoldRemaining > 0
      let ms = holdFractionMs + max(dt, 0) * 1000
      holdFractionMs = ms - floor(ms)
      playbackSession?.consumeTime(Int64(ms), for: id)
      if holding {
        choreographyHoldRemaining = max(0, choreographyHoldRemaining - dt)
        multiStageHoldRemaining = Double(playbackSession?.remainingHoldMs ?? 0) / 1000
        multiStageHoldElapsed += clampedDt
        if multiStageHoldRemaining > 0 && abs(stageView.sprites.squashVel) < 0.05 {
          stageView.sprites.squashPos = CGFloat(sin(multiStageHoldElapsed * 3.4)) * 0.012
          dirty = true
        }
      } else {
        let isWalkLoop = seg.looping && (seg.strideWidthRatio ?? 0) > 0
        let hasActiveMultiStage = (activeMultiStageChoreography?.intentId == seg.label && !seg.looping)
        let speedMult: TimeInterval
        if isWalkLoop {
          speedMult = TimeInterval(max(0.5, min(2.0, stageView.sprites.locomotionSpeedMultiplier)))
        } else if hasActiveMultiStage {
          speedMult = max(0.35, min(3.0, currentMultiStageSpeedMultiplier))
        } else {
          speedMult = 1.0
        }
        let playbackDt = max(0, dt) * speedMult
        if let playhead = danceAudioTime {
          segmentElapsed = max(segmentElapsed, playhead)
        } else if let ratio = seg.strideWidthRatio, ratio.isFinite, ratio > 0, let img = stageView.sprites.baseImage, let advancePatrol = stageView.advancePatrol {
          let rig = stageView.sprites.resolvedPoseRigCached(forAsset: stageView.sprites.baseImageName)
          let stride = stageView.computeCanonicalSpriteGeometry(for: img, rig: rig).width * CGFloat(ratio)
          if seg.looping {
            if stride > 0 {
              let stepDist = stride * seg.fps * playbackDt
              var moved = advancePatrol(stageView.sprites.travelSign * stepDist)
              if abs(moved) < 0.05 {
                // Smoothly bounce off desktop edge or waypoint without permanently overriding future patrolDirection!
                stageView.sprites.reverseTravelDirection()
                moved = advancePatrol(stageView.sprites.travelSign * stepDist)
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
              let moved = advancePatrol(stageView.sprites.travelSign * stepDist)
              if abs(moved) < 0.05 && env > 0.45 {
                stageView.sprites.reverseTravelDirection()
                _ = advancePatrol(stageView.sprites.travelSign * stepDist)
              }
            }
            segmentElapsed += playbackDt
          }
        } else {
          // A muted/stopped track continues from the last rendered position.
          segmentElapsed += BasicDanceCatalog.performanceIDs.contains(seg.label) ? max(0, dt) : playbackDt
        }
        let target = Int((segmentElapsed * seg.fps + 1e-8).rounded(.down))
        evaluateFrameCrossing(toward: target, in: seg)
        if !seg.looping, target >= seg.count, isCurrent(id) { finishSegmentIfReady(seg) }
      }
    }
  }
}
