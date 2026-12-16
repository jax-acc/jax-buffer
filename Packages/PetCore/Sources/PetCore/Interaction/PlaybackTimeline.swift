/// Positions are in normalized, bottom-left-origin body coordinates. The asset supplies
/// the anchors so flight and overlay renderers can use exactly the same point.
public struct MouthTrack: Sendable, Equatable {
  public struct Keyframe: Sendable, Equatable {
    public let frame: Int
    public let position: CorePoint

    public init(frame: Int, position: CorePoint) {
      self.frame = frame
      self.position = position
    }
  }

  private let keys: [Keyframe]

  public init?(_ keyframes: [Keyframe]) {
    let sorted = keyframes.sorted { $0.frame < $1.frame }
    guard !sorted.isEmpty, sorted.allSatisfy({
      $0.frame >= 0 && (0...1).contains($0.position.x) && (0...1).contains($0.position.y)
    }), zip(sorted, sorted.dropFirst()).allSatisfy({ $0.frame != $1.frame }) else { return nil }
    keys = sorted
  }

  public func position(at frame: Int) -> CorePoint {
    guard let upper = keys.firstIndex(where: { $0.frame >= frame }) else { return keys[keys.count - 1].position }
    let b = keys[upper]
    guard upper > 0, frame != b.frame else { return b.position }
    let a = keys[upper - 1]
    let u = Double(frame - a.frame) / Double(b.frame - a.frame)
    return CorePoint(
      x: a.position.x + (b.position.x - a.position.x) * u,
      y: a.position.y + (b.position.y - a.position.y) * u
    )
  }
}

/// One evaluator per segment. Plan mandatory stops before decoding, sample the whole visual
/// state before drawing, then consume cues only when that very frame has been committed.
public struct PlaybackTimelineEvaluator: Sendable {
  public enum CardPhase: Sendable, Equatable {
    case hidden
    case approaching(progress: Double)
    case visibleContact
    case absorbing(progress: Double)

    public var opacity: Double {
      switch self {
      case .hidden: return 0
      case .approaching, .visibleContact: return 1
      case .absorbing(let progress): return 1 - progress
      }
    }
  }

  public struct ContinuousState: Sendable, Equatable {
    /// nil is an instruction to clear any previous vortex, including when an entire interval was skipped.
    public let vortexFrame: Int?
    public let mouth: CorePoint?
    public let card: CardPhase

    public static let cleared = Self(vortexFrame: nil, mouth: nil, card: .hidden)
  }

  public enum CueID: Sendable, Hashable {
    case visibleContact
    case bellyPat(frame: Int)
    case spitVortex, spitRelease
    case choreography(String)
  }

  /// An ordinary entry cue fires on crossing. A positive hold requires this exact frame to be seen.
  public struct Cue: Sendable, Equatable {
    public let cueID: CueID
    public let frame: Int
    public let holdMs: Int64

    public init(id: String, frame: Int, holdMs: Int64 = 0) {
      self.init(cueID: .choreography(id), frame: frame, holdMs: max(0, holdMs))
    }

    fileprivate init(cueID: CueID, frame: Int, holdMs: Int64 = 0) {
      self.cueID = cueID
      self.frame = frame
      self.holdMs = holdMs
    }

    fileprivate var requiresCommit: Bool { holdMs > 0 || cueID == .visibleContact }
  }

  public static let swallowVortexFrames: Range<Int> = 24..<96
  public static let swallowContactFrame = 36
  public static let swallowAbsorbEndFrame = 42
  public static let swallowCoalesceBeforeFrame = 34
  public static let swallowBellyPatFrames: [Int] = [185, 206]
  public static let spitVortexFrames: Range<Int> = 72..<162
  public static let spitReleaseFrame = 114

  public let identity: PlaybackIdentity
  private let mouthTrack: MouthTrack?
  private let cues: [Cue]
  private var consumed: Set<CueID> = []

  public init(identity: PlaybackIdentity, mouthTrack: MouthTrack? = nil, choreography: [Cue] = []) {
    self.identity = identity
    self.mouthTrack = mouthTrack
    var ordered = choreography
    if identity.segmentKind == .body {
      switch identity.resolvedIntent {
      case "plugin.buffer.swallow":
        ordered.append(Cue(cueID: .visibleContact, frame: Self.swallowContactFrame))
        for pat in Self.swallowBellyPatFrames {
          ordered.append(Cue(cueID: .bellyPat(frame: pat), frame: pat))
        }
      case "plugin.buffer.spit":
        ordered += [
          Cue(cueID: .spitVortex, frame: Self.spitVortexFrames.lowerBound),
          Cue(cueID: .spitRelease, frame: Self.spitReleaseFrame),
        ]
      default: break
      }
    }
    cues = ordered.sorted { $0.frame < $1.frame }
  }

  /// Issue the decode for the earliest required stop, never an unreachable frame beyond it.
  public func requestFrame(toward target: Int, in session: inout PlaybackSessionStateMachine) -> PlaybackFrameRequest? {
    guard let index = nextFrame(toward: target, in: session) else { return nil }
    return session.requestFrame(index)
  }

  private func accepts(_ request: PlaybackFrameRequest, in session: PlaybackSessionStateMachine) -> Bool {
    guard session.identity == identity, session.canCommit(request) else { return false }
    return session.stage == .acceptedPending || nextFrame(toward: request.frameIndex, in: session) == request.frameIndex
  }

  /// For a proposed visual transaction. The caller must not draw a stale request.
  public func prepare(_ request: PlaybackFrameRequest, in session: PlaybackSessionStateMachine) -> ContinuousState? {
    guard accepts(request, in: session) else { return nil }
    return continuousState(at: request.frameIndex)
  }

  public func currentState(in session: PlaybackSessionStateMachine) -> ContinuousState {
    guard session.identity == identity, let frame = session.committedBodyFrame else { return .cleared }
    return continuousState(at: frame)
  }

  /// Stateless sampling of a body frame, independent of the path taken to reach it.
  public func continuousState(at frame: Int) -> ContinuousState {
    guard identity.segmentKind == .body, frame >= 0 else { return .cleared }
    let mouth = mouthTrack?.position(at: frame)
    guard identity.resolvedIntent == "plugin.buffer.swallow" else {
      return ContinuousState(vortexFrame: nil, mouth: mouth, card: .hidden)
    }
    let card: CardPhase
    switch frame {
    case ..<Self.swallowContactFrame:
      card = .approaching(progress: Double(frame) / Double(Self.swallowContactFrame))
    case Self.swallowContactFrame:
      card = .visibleContact
    case (Self.swallowContactFrame + 1)...Self.swallowAbsorbEndFrame:
      card = .absorbing(progress: Double(frame - Self.swallowContactFrame) / Double(Self.swallowAbsorbEndFrame - Self.swallowContactFrame))
    default:
      card = .hidden
    }
    return ContinuousState(
      vortexFrame: Self.swallowVortexFrames.contains(frame) ? frame - Self.swallowVortexFrames.lowerBound : nil,
      mouth: mouth,
      card: card
    )
  }

  /// Retry the original clock target after presenting the stop and waiting out its hold.
  /// Planning is side-effect free, including repeated ticks while the decode is in flight.
  public func nextFrame(toward target: Int, in session: PlaybackSessionStateMachine) -> Int? {
    guard session.identity == identity, session.stage == .playing, session.remainingHoldMs == 0,
          let previous = session.committedFrame?.frameIndex, target >= 0 else { return nil }
    let end = min(target, session.frameCount - 1)
    // Local indices wrap. canCommit orders loop callbacks by request sequence.
    guard session.endsOnLastFrame else { return end }
    guard end > previous else { return nil }
    return cues.first {
      $0.requiresCommit && $0.frame > previous && $0.frame <= end && !consumed.contains($0.cueID)
    }?.frame ?? end
  }

  /// nil means rejected. An empty array means committed without any new one-shot effects.
  public mutating func commit(
    _ request: PlaybackFrameRequest, in session: inout PlaybackSessionStateMachine
  ) -> [CueID]? {
    guard accepts(request, in: session) else { return nil }
    let previous = session.committedFrame?.frameIndex ?? (request.frameIndex - 1)
    let crossed = cues.filter {
      $0.frame > previous && $0.frame <= request.frameIndex && !consumed.contains($0.cueID)
    }
    let holdMs = crossed.lazy.map(\.holdMs).max() ?? 0
    guard session.commit(request, holdMs: holdMs) else { return nil }

    var events: [CueID] = []
    for cue in crossed where consumed.insert(cue.cueID).inserted {
      // Consume both IDs but emit only the latest impulse when one tick spans both pats.
      if cue.cueID == .bellyPat(frame: 185), request.frameIndex >= 206 { continue }
      events.append(cue.cueID)
    }
    return events
  }
}
