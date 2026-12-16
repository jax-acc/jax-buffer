import Foundation

public enum PlaybackSegmentKind: Sendable, Hashable {
  case transition, body
}

/// The host supplies IDs and revisions. A global registry refresh is not a playback dependency.
public struct PlaybackIdentity: Sendable, Hashable {
  public let requestID: UUID
  public let performanceID: UUID
  public let segmentOrdinal: Int
  public let mountGeneration: UInt64
  public private(set) var frameRequestSequence: UInt64
  public let assetRevision: UInt64
  public let dependentAssetRevision: UInt64
  public let variantIdentity: String?
  public let poseRevision: UInt64
  public let ownerActivationID: UUID?
  public let resolvedIntent: String
  public let segmentKind: PlaybackSegmentKind

  public init(
    requestID: UUID, performanceID: UUID, segmentOrdinal: Int, mountGeneration: UInt64,
    frameRequestSequence: UInt64 = 0, assetRevision: UInt64, dependentAssetRevision: UInt64,
    variantIdentity: String? = nil, poseRevision: UInt64, ownerActivationID: UUID? = nil,
    resolvedIntent: String, segmentKind: PlaybackSegmentKind
  ) {
    self.requestID = requestID
    self.performanceID = performanceID
    self.segmentOrdinal = segmentOrdinal
    self.mountGeneration = mountGeneration
    self.frameRequestSequence = frameRequestSequence
    self.assetRevision = assetRevision
    self.dependentAssetRevision = dependentAssetRevision
    self.variantIdentity = variantIdentity
    self.poseRevision = poseRevision
    self.ownerActivationID = ownerActivationID
    self.resolvedIntent = resolvedIntent
    self.segmentKind = segmentKind
  }

  public func withFrameRequestSequence(_ sequence: UInt64) -> Self {
    var copy = self
    copy.frameRequestSequence = sequence
    return copy
  }

  public func isSameSegment(as other: Self) -> Bool {
    withFrameRequestSequence(other.frameRequestSequence) == other
  }
}

public enum PlaybackLifecycleStage: Sendable, Equatable {
  case requested, acceptedPending, firstFrameCommitted, playing, finalFrameCommitted
  case completed, cancelled, failed

  public var isTerminal: Bool {
    self == .completed || self == .cancelled || self == .failed
  }
}

public struct PlaybackPendingReadiness: Sendable, Equatable {
  public enum AudioState: Sendable, Equatable {
    case notRequired, waiting, ready, muted, unavailable, timedOut
  }

  public fileprivate(set) var imageReady: Bool
  public fileprivate(set) var audioState: AudioState
  public fileprivate(set) var startScheduled: Bool

  public init(imageReady: Bool = false, audioState: AudioState = .notRequired, startScheduled: Bool = false) {
    self.imageReady = imageReady
    self.audioState = audioState
    self.startScheduled = startScheduled
  }

  public var canCommitFirstFrame: Bool {
    guard imageReady else { return false }
    switch audioState {
    case .waiting: return false
    case .ready: return startScheduled
    case .notRequired, .muted, .unavailable, .timedOut: return true
    }
  }
}

public enum PlaybackBlockReason: Sendable, Equatable {
  case physicalLock, focusProtection, protectedPerformance, priorityCap, transition
  case notPlaying, contactWindowClosed, intentMismatch, missingAsset, inactiveOwner
}

public enum PlaybackAdmission: Sendable, Equatable {
  case accepted(PlaybackIdentity)
  case buffered(PlaybackBlockReason)
  case coalesced(PlaybackIdentity)
  case rejected(PlaybackBlockReason)
  case unavailable(PlaybackBlockReason)
}

public enum PlaybackActionSource: String, Sendable, CaseIterable {
  case explicitMenu, userSwallow, autoSwallow, desktopDrop, pluginApproach, reminderPerformance
  case physicalOrSafety, directTouch, autonomous, pluginIngest, userSpit
}

/// Chosen by the host arbiter. Sharing an intent or an audio track grants no privileges.
public struct PlaybackActionPolicy: Sendable, Equatable {
  public enum ProtectionOwner: Sendable, Equatable {
    case reminderPerformance, explicitMusic
  }

  public let actionSource: PlaybackActionSource
  public let priorityCap: PetActionPriority
  public let protectionOwner: ProtectionOwner?
  public let audioExemption: Bool

  public init(
    actionSource: PlaybackActionSource, priorityCap: PetActionPriority,
    protectionOwner: ProtectionOwner? = nil, audioExemption: Bool = false
  ) {
    self.actionSource = actionSource
    self.priorityCap = priorityCap
    self.protectionOwner = protectionOwner
    self.audioExemption = audioExemption
  }

  public func cappedPriority(_ requested: PetActionPriority) -> PetActionPriority {
    max(priorityCap, requested)  // P0 has the smallest raw value.
  }
}

/// The P0 owner clears its active token on release, landing, cancellation or unload.
public struct LiftSessionToken: Sendable, Hashable {
  public let sessionID: UUID
  public let mountGeneration: UInt64
  public let ownerActivationID: UUID

  public init(sessionID: UUID, mountGeneration: UInt64, ownerActivationID: UUID) {
    self.sessionID = sessionID
    self.mountGeneration = mountGeneration
    self.ownerActivationID = ownerActivationID
  }

  public func authorizesShakeSpit(activeLift: Self?, activeOwner: UUID?) -> Bool {
    self == activeLift && ownerActivationID == activeOwner
  }
}

public struct CrossWindowDrawToken: Sendable, Hashable {
  public let drawRequestID: UUID
  public let windowNumber: Int
  public let generation: UInt64
  public let frameIdentity: PlaybackIdentity

  public init(drawRequestID: UUID, windowNumber: Int, generation: UInt64, frameIdentity: PlaybackIdentity) {
    self.drawRequestID = drawRequestID
    self.windowNumber = windowNumber
    self.generation = generation
    self.frameIdentity = frameIdentity
  }
}

/// Carry the entire request through decode and presentation, including cache hits.
public struct PlaybackFrameRequest: Sendable, Equatable {
  public let identity: PlaybackIdentity
  public let frameIndex: Int

  fileprivate init(identity: PlaybackIdentity, frameIndex: Int) {
    self.identity = identity
    self.frameIndex = frameIndex
  }
}

/// A single owner serializes inputs. No timers, renderer calls or completion closures live here.
/// Install a new value to supersede a performance. Keep the last pixels until commit succeeds.
public struct PlaybackSessionStateMachine: Sendable {
  public static let audioTimeoutMs: Int64 = 180
  public let identity: PlaybackIdentity
  public let frameCount: Int
  public let isOneShot: Bool
  public let isLastSegment: Bool
  public private(set) var stage: PlaybackLifecycleStage = .requested
  public private(set) var readiness = PlaybackPendingReadiness()
  public private(set) var committedFrame: PlaybackFrameRequest?
  public private(set) var remainingDurationMs: Int64
  public private(set) var remainingHoldMs: Int64 = 0
  private let queuedTransitionMs: Int64
  private var acceptedAtMs: Int64 = 0
  private var lastRequest: PlaybackFrameRequest
  private var loopStartSequence: UInt64 = 0

  public init(
    identity: PlaybackIdentity, frameCount: Int, startFrame: Int = 0,
    durationMs: Int64, queuedTransitionMs: Int64 = 0,
    isOneShot: Bool = true, isLastSegment: Bool = true
  ) {
    self.identity = identity
    self.frameCount = frameCount
    self.isOneShot = isOneShot
    self.isLastSegment = isLastSegment
    self.remainingDurationMs = max(0, durationMs)
    self.queuedTransitionMs = max(0, queuedTransitionMs)
    self.lastRequest = PlaybackFrameRequest(identity: identity, frameIndex: startFrame)
  }

  public var hasAcceptedOrPlayingOneShot: Bool {
    isOneShot && stage != .requested && !stage.isTerminal
  }

  public var remainingTransitionMs: Int64 {
    guard stage != .requested, !stage.isTerminal else { return 0 }
    guard stage == .acceptedPending || identity.segmentKind == .transition else { return queuedTransitionMs }
    return queuedTransitionMs + min(remainingDurationMs, Int64.max - queuedTransitionMs)
  }

  public var committedBodyFrame: Int? {
    guard identity.segmentKind == .body, !stage.isTerminal else { return nil }
    return committedFrame?.frameIndex
  }

  /// Only an already committed swallow body can take another card. Business receipts stay separate.
  public var swallowCoalescingAdmission: PlaybackAdmission {
    guard identity.resolvedIntent == "plugin.buffer.swallow" else { return .unavailable(.intentMismatch) }
    guard stage == .playing, let frame = committedBodyFrame, let committedFrame else {
      return .buffered(.notPlaying)
    }
    return frame < PlaybackTimelineEvaluator.swallowCoalesceBeforeFrame ? .coalesced(committedFrame.identity) : .buffered(.contactWindowClosed)
  }

  /// The first frame uses the supplied sequence. Following requests use strictly increasing values.
  public mutating func accept(atMs now: Int64, audioClocked: Bool = false) -> PlaybackFrameRequest? {
    guard stage == .requested else { return nil }
    guard identity.segmentOrdinal >= 0, lastRequest.frameIndex >= 0, lastRequest.frameIndex < frameCount else {
      stage = .failed
      return nil
    }
    acceptedAtMs = now
    readiness.audioState = audioClocked ? .waiting : .notRequired
    stage = .acceptedPending
    return lastRequest
  }

  @discardableResult
  public mutating func markImageReady(_ request: PlaybackFrameRequest) -> Bool {
    guard stage == .acceptedPending, request == lastRequest, !readiness.imageReady else { return false }
    readiness.imageReady = true
    return true
  }

  /// The first eligible result wins. At exactly 180 ms either event may win in delivery order.
  /// Return the winning decision exactly once. If the timer is delayed, a late ready callback
  /// publishes .timedOut so the host can still start silently without waiting for another event.
  @discardableResult
  public mutating func resolveAudio(
    _ result: PlaybackPendingReadiness.AudioState, for ticket: PlaybackIdentity, atMs now: Int64
  ) -> PlaybackPendingReadiness.AudioState? {
    guard stage == .acceptedPending, ticket == identity, readiness.audioState == .waiting,
          now >= acceptedAtMs, result != .waiting, result != .notRequired else { return nil }
    let deadline = min(acceptedAtMs, Int64.max - Self.audioTimeoutMs) + Self.audioTimeoutMs
    if result == .timedOut && now < deadline { return nil }
    readiness.audioState = now > deadline ? .timedOut : result
    return readiness.audioState
  }

  @discardableResult
  public mutating func scheduleStart(for ticket: PlaybackIdentity) -> Bool {
    guard stage == .acceptedPending, ticket == identity, readiness.imageReady,
          readiness.audioState == .ready, !readiness.startScheduled else { return false }
    readiness.startScheduled = true
    return true
  }

  /// Policy changes and failed hardware reservations revoke a ready start without reopening the race.
  /// A true result instructs the backend to cancel the existing reservation.
  public mutating func revokeAudioStart(for ticket: PlaybackIdentity, muted: Bool) -> Bool {
    guard stage == .acceptedPending || stage == .firstFrameCommitted,
          ticket == identity, readiness.audioState == .ready else { return false }
    let hadReservation = readiness.startScheduled
    readiness.startScheduled = false
    readiness.audioState = muted ? .muted : .unavailable
    return hadReservation
  }

  public mutating func requestFrame(_ index: Int, startsNewLoop: Bool = false) -> PlaybackFrameRequest? {
    guard stage == .playing, remainingHoldMs == 0, index >= 0, index < frameCount,
          lastRequest.identity.frameRequestSequence < .max else { return nil }
    if endsOnLastFrame && index <= lastRequest.frameIndex { return nil }
    let next = identity.withFrameRequestSequence(lastRequest.identity.frameRequestSequence + 1)
    // A wrap supersedes the entire previous lap, even before the new head is decoded.
    // Within a lap allow slower decoders to make forward progress behind the clock.
    if !endsOnLastFrame && (startsNewLoop || index < lastRequest.frameIndex) {
      loopStartSequence = next.frameRequestSequence
    }
    lastRequest = PlaybackFrameRequest(identity: next, frameIndex: index)
    return lastRequest
  }

  /// Check immediately before preparing the synchronous visual transaction.
  public func canCommit(_ request: PlaybackFrameRequest) -> Bool {
    if stage == .acceptedPending { return request == lastRequest && readiness.canCommitFirstFrame }
    guard stage == .playing, remainingHoldMs == 0, let committedFrame,
          request.frameIndex >= 0, request.frameIndex < frameCount,
          identity.isSameSegment(as: request.identity),
          request.identity.frameRequestSequence >= loopStartSequence,
          request.identity.frameRequestSequence > committedFrame.identity.frameRequestSequence,
          request.identity.frameRequestSequence < lastRequest.identity.frameRequestSequence
            || request == lastRequest else { return false }
    return !endsOnLastFrame || request.frameIndex > committedFrame.frameIndex
  }

  /// Call only after the whole visual transaction succeeds. Emit frame cues only on success.
  @discardableResult
  public mutating func commit(_ request: PlaybackFrameRequest, holdMs: Int64 = 0) -> Bool {
    guard canCommit(request) else { return false }
    committedFrame = request
    remainingHoldMs = max(0, holdMs)
    if stage == .acceptedPending {
      stage = .firstFrameCommitted
    } else if endsOnLastFrame && request.frameIndex == frameCount - 1 {
      stage = .finalFrameCommitted
      remainingDurationMs = 0
    }
    return true
  }

  @discardableResult
  public mutating func beginPlaying(for ticket: PlaybackIdentity) -> Bool {
    guard stage == .firstFrameCommitted, ticket == identity else { return false }
    stage = .playing
    if endsOnLastFrame && committedFrame?.frameIndex == frameCount - 1 {
      stage = .finalFrameCommitted
      remainingDurationMs = 0
    }
    return true
  }

  public mutating func consumeTime(_ deltaMs: Int64, for ticket: PlaybackIdentity) {
    guard identity.isSameSegment(as: ticket), deltaMs > 0 else { return }
    if remainingHoldMs > 0, stage == .playing || stage == .finalFrameCommitted {
      // A long tick cannot consume the next stage's hold before that frame has been presented.
      remainingHoldMs -= min(deltaMs, remainingHoldMs)
    } else if stage == .playing {
      remainingDurationMs -= min(deltaMs, remainingDurationMs)
    }
  }

  /// Advances a queue without an intervening natural-end signal, even for repeated identical clips.
  @discardableResult
  public mutating func advance(to next: Self) -> Bool {
    guard stage == .finalFrameCommitted, remainingHoldMs == 0, !isLastSegment, next.stage == .requested,
          next.identity.requestID == identity.requestID, next.identity.performanceID == identity.performanceID,
          next.identity.mountGeneration == identity.mountGeneration,
          next.identity.ownerActivationID == identity.ownerActivationID,
          next.identity.segmentOrdinal > identity.segmentOrdinal else { return false }
    self = next
    return true
  }

  /// The only true result that authorizes a natural performance completion.
  public mutating func complete(for ticket: PlaybackIdentity) -> Bool {
    guard stage == .finalFrameCommitted, remainingHoldMs == 0, isLastSegment,
          committedFrame?.identity == ticket else { return false }
    stage = .completed
    return true
  }

  /// A required clip could not even be indexed. There is no frame token to fail.
  public static func failedResolution(identity: PlaybackIdentity) -> Self {
    var session = Self(identity: identity, frameCount: 0, durationMs: 0)
    session.stage = .failed
    return session
  }

  @discardableResult
  public mutating func fail(_ request: PlaybackFrameRequest) -> Bool {
    guard request == lastRequest, stage == .acceptedPending || canCommit(request) else { return false }
    readiness.startScheduled = false
    stage = .failed
    return true
  }

  @discardableResult
  public mutating func cancel(for ticket: PlaybackIdentity) -> Bool {
    guard !stage.isTerminal, identity.isSameSegment(as: ticket) else { return false }
    readiness.startScheduled = false
    remainingHoldMs = 0
    stage = .cancelled
    return true
  }

  public var endsOnLastFrame: Bool {
    isOneShot || !isLastSegment || identity.segmentKind == .transition
  }
}
