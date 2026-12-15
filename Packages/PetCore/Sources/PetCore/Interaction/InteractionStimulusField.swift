import Foundation

// MARK: - Layer 2: Continuous Short-Term Stimulus & Emotion Field (Zero State-Name Hardcoding)

/// Rising-edge transition emitted by `InteractionStimulusField` when a continuous potential
/// crosses an activation threshold and atomically consumes/discharges itself.
public enum StimulusEdgeEvent: Equatable, Sendable {
  case none
  /// Sustained rapid poking pushed `agitation` over `agitationPeakThreshold`; field immediately discharged & armed cooldown.
  case agitationPeaked(peakValue: Double)
  /// Gentle back-and-forth rubbing pushed `sootheWarmth` into warm cozy territory.
  case warmthWarmed(value: Double)
  /// Continued affectionate rubbing pushed `sootheWarmth` over `warmthMeltThreshold`; field immediately discharged & armed cooldown.
  case warmthMelted(peakValue: Double)
}

/// Read-only white-box snapshot of the continuous stimulus potentials for Inspector telemetry & testing.
public struct StimulusFieldSnapshot: Equatable, Sendable {
  public let agitation: Double
  public let sootheWarmth: Double
  public let agitationCooldownRemainingMs: Int64
  public let warmthCooldownRemainingMs: Int64
  public let updatedAtMs: Int64

  public init(
    agitation: Double,
    sootheWarmth: Double,
    agitationCooldownRemainingMs: Int64,
    warmthCooldownRemainingMs: Int64,
    updatedAtMs: Int64
  ) {
    self.agitation = agitation
    self.sootheWarmth = sootheWarmth
    self.agitationCooldownRemainingMs = agitationCooldownRemainingMs
    self.warmthCooldownRemainingMs = warmthCooldownRemainingMs
    self.updatedAtMs = updatedAtMs
  }
}

/// Output of applying one physical stimulus impulse into `InteractionStimulusField`.
public struct StimulusUpdate: Equatable, Sendable {
  public let snapshot: StimulusFieldSnapshot
  public let edgeEvent: StimulusEdgeEvent
  public let agitationBefore: Double
  public let warmthBefore: Double

  public init(
    snapshot: StimulusFieldSnapshot,
    edgeEvent: StimulusEdgeEvent,
    agitationBefore: Double,
    warmthBefore: Double
  ) {
    self.snapshot = snapshot
    self.edgeEvent = edgeEvent
    self.agitationBefore = agitationBefore
    self.warmthBefore = warmthBefore
  }
}

/// General continuous short-term stimulus field (`agitation` × `sootheWarmth`) with exact continuous-time
/// exponential decay (`exp(-dt / tau)`) and rising-edge consumption.
///
/// Replaces all ad-hoc state-name counters (`grievanceRepokeCount`, `laughTeaseCount`, `sleepFirstClickOpenedAtMs`).
/// Because edge crossings atomically discharge the curve and arm a cooldown, spamming at any threshold
/// can NEVER loop or repeatedly re-trigger the boundary state.
public struct InteractionStimulusField: Sendable, Equatable {
  public struct Config: Sendable, Equatable {
    /// Exponential decay time constant (seconds) for agitation (`tau = 4.2s` -> casual pokes every >=1.5s never overflow).
    public var agitationDecayTauSeconds: Double
    /// Exponential decay time constant (seconds) for soothing warmth.
    public var warmthDecayTauSeconds: Double
    /// Agitation gained per physical `.poke` (~8 deliberate rapid pokes within ~2s cross `90.0`; casual taps & double-clicks never trigger grievance).
    public var pokeAgitationImpulse: Double
    /// Warmth gained per confirmed `.petRub`.
    public var rubWarmthImpulse: Double
    /// Agitation relieved per confirmed `.petRub`.
    public var rubAgitationRelief: Double
    /// Rising-edge threshold at which agitation peaks (e.g. triggers sulky/grievance reaction).
    public var agitationPeakThreshold: Double
    /// Post-discharge level immediately after an agitation peak is consumed.
    public var agitationDischargeFloor: Double
    /// Post-consumption cooldown preventing repeated agitation peak triggers (default 3 minutes).
    public var agitationEdgeCooldownMs: Int64
    /// First-tier warmth threshold for responsive rub reactions.
    public var warmthFirstThreshold: Double
    /// Rising-edge threshold at which sustained affectionate rubbing melts Naiwa's guard.
    public var warmthMeltThreshold: Double
    /// Post-discharge level immediately after a warmth melt is consumed.
    public var warmthDischargeFloor: Double
    /// Post-consumption cooldown preventing repeated warmth melt triggers.
    public var warmthEdgeCooldownMs: Int64

    public init(
      agitationDecayTauSeconds: Double = 4.2,
      warmthDecayTauSeconds: Double = 16.0,
      pokeAgitationImpulse: Double = 14.0,
      rubWarmthImpulse: Double = 38.0,
      rubAgitationRelief: Double = 46.0,
      agitationPeakThreshold: Double = 90.0,
      agitationDischargeFloor: Double = 12.0,
      agitationEdgeCooldownMs: Int64 = 180_000,
      warmthFirstThreshold: Double = 35.0,
      warmthMeltThreshold: Double = 72.0,
      warmthDischargeFloor: Double = 18.0,
      warmthEdgeCooldownMs: Int64 = 14_000
    ) {
      self.agitationDecayTauSeconds = max(1.0, agitationDecayTauSeconds)
      self.warmthDecayTauSeconds = max(1.0, warmthDecayTauSeconds)
      self.pokeAgitationImpulse = max(1.0, pokeAgitationImpulse)
      self.rubWarmthImpulse = max(1.0, rubWarmthImpulse)
      self.rubAgitationRelief = max(0.0, rubAgitationRelief)
      self.agitationPeakThreshold = min(100.0, max(20.0, agitationPeakThreshold))
      self.agitationDischargeFloor = min(self.agitationPeakThreshold - 10.0, max(0.0, agitationDischargeFloor))
      self.agitationEdgeCooldownMs = max(1_000, agitationEdgeCooldownMs)
      self.warmthFirstThreshold = min(80.0, max(10.0, warmthFirstThreshold))
      self.warmthMeltThreshold = min(100.0, max(self.warmthFirstThreshold + 15.0, warmthMeltThreshold))
      self.warmthDischargeFloor = min(self.warmthFirstThreshold - 5.0, max(0.0, warmthDischargeFloor))
      self.warmthEdgeCooldownMs = max(1_000, warmthEdgeCooldownMs)
    }
  }

  public var config: Config
  public private(set) var agitation: Double = 0.0
  public private(set) var sootheWarmth: Double = 0.0
  public private(set) var agitationEdgeCooldownUntilMs: Int64 = 0
  public private(set) var warmthEdgeCooldownUntilMs: Int64 = 0
  public private(set) var lastUpdatedAtMs: Int64 = 0
  public private(set) var lastPokeAtMs: Int64 = 0
  public private(set) var lastRubAtMs: Int64 = 0

  public init(config: Config = Config()) {
    self.config = config
  }

  /// Advances both continuous curves forward in time via exact exponential decay.
  public mutating func advance(to nowMs: Int64) {
    if lastUpdatedAtMs == 0 {
      lastUpdatedAtMs = nowMs
      return
    }
    let deltaMs = nowMs - lastUpdatedAtMs
    guard deltaMs > 0 else { return }
    let dt = Double(deltaMs) / 1000.0
    let agDecay = exp(-dt / config.agitationDecayTauSeconds)
    let wmDecay = exp(-dt / config.warmthDecayTauSeconds)
    agitation = Self.clamp(agitation * agDecay)
    sootheWarmth = Self.clamp(sootheWarmth * wmDecay)
    if agitation < 0.05 { agitation = 0.0 }
    if sootheWarmth < 0.05 { sootheWarmth = 0.0 }
    lastUpdatedAtMs = nowMs
  }

  /// Returns an immutable read-only snapshot at `nowMs` (applying decay on a temporary copy).
  public func snapshot(at nowMs: Int64) -> StimulusFieldSnapshot {
    var copy = self
    copy.advance(to: nowMs)
    return StimulusFieldSnapshot(
      agitation: copy.agitation,
      sootheWarmth: copy.sootheWarmth,
      agitationCooldownRemainingMs: max(0, copy.agitationEdgeCooldownUntilMs - nowMs),
      warmthCooldownRemainingMs: max(0, copy.warmthEdgeCooldownUntilMs - nowMs),
      updatedAtMs: nowMs
    )
  }

  /// Injects one physical `.poke` impulse, evaluating rising-edge agitation peak with automatic atomic consumption.
  public mutating func applyPoke(
    allowsAgitationEdge: Bool = true,
    nowMs: Int64
  ) -> StimulusUpdate {
    advance(to: nowMs)
    let agBefore = agitation
    let wmBefore = sootheWarmth
    lastPokeAtMs = nowMs

    let inAgitationCooldown = nowMs < agitationEdgeCooldownUntilMs
    let nextAgitation: Double
    if inAgitationCooldown {
      // While calming cooldown is active, keep agitation capped safely below warning levels so
      // spamming during post-forgiveness / post-peak cooldown never pins at 100 or falsely warns,
      // while a single fresh poke still registers a responsive stimulus delta.
      let calmCeiling = max(config.agitationDischargeFloor + 8.0, config.agitationPeakThreshold * 0.55)
      nextAgitation = min(calmCeiling, Self.clamp(agitation + config.pokeAgitationImpulse))
    } else {
      nextAgitation = Self.clamp(agitation + config.pokeAgitationImpulse)
    }
    var edge: StimulusEdgeEvent = .none

    if allowsAgitationEdge && !inAgitationCooldown && nextAgitation >= config.agitationPeakThreshold {
      // Atomic rising-edge consumption: discharge agitation immediately & lock cooldown so rapid spam cannot re-trigger!
      edge = .agitationPeaked(peakValue: nextAgitation)
      agitation = config.agitationDischargeFloor
      agitationEdgeCooldownUntilMs = nowMs + config.agitationEdgeCooldownMs
    } else {
      agitation = nextAgitation
    }

    return StimulusUpdate(
      snapshot: StimulusFieldSnapshot(
        agitation: agitation,
        sootheWarmth: sootheWarmth,
        agitationCooldownRemainingMs: max(0, agitationEdgeCooldownUntilMs - nowMs),
        warmthCooldownRemainingMs: max(0, warmthEdgeCooldownUntilMs - nowMs),
        updatedAtMs: nowMs
      ),
      edgeEvent: edge,
      agitationBefore: agBefore,
      warmthBefore: wmBefore
    )
  }

  /// Injects one confirmed `.petRub` gesture, relieving agitation and elevating soothing warmth with edge consumption.
  public mutating func applyPetRub(
    reversals: Int = 3,
    allowsWarmthMeltEdge: Bool = true,
    nowMs: Int64
  ) -> StimulusUpdate {
    advance(to: nowMs)
    let agBefore = agitation
    let wmBefore = sootheWarmth
    lastRubAtMs = nowMs

    let extraStrokeBonus = min(12.0, Double(max(0, reversals - 2)) * 4.0)
    agitation = Self.clamp(agitation - config.rubAgitationRelief)
    let nextWarmth = Self.clamp(sootheWarmth + config.rubWarmthImpulse + extraStrokeBonus)

    var edge: StimulusEdgeEvent = .none
    if allowsWarmthMeltEdge && nextWarmth >= config.warmthMeltThreshold && nowMs >= warmthEdgeCooldownUntilMs {
      edge = .warmthMelted(peakValue: nextWarmth)
      sootheWarmth = config.warmthDischargeFloor
      warmthEdgeCooldownUntilMs = nowMs + config.warmthEdgeCooldownMs
    } else {
      sootheWarmth = nextWarmth
      if nextWarmth >= config.warmthFirstThreshold {
        edge = .warmthWarmed(value: nextWarmth)
      }
    }

    return StimulusUpdate(
      snapshot: StimulusFieldSnapshot(
        agitation: agitation,
        sootheWarmth: sootheWarmth,
        agitationCooldownRemainingMs: max(0, agitationEdgeCooldownUntilMs - nowMs),
        warmthCooldownRemainingMs: max(0, warmthEdgeCooldownUntilMs - nowMs),
        updatedAtMs: nowMs
      ),
      edgeEvent: edge,
      agitationBefore: agBefore,
      warmthBefore: wmBefore
    )
  }

  /// Applies gentle care relief (e.g. accepted snack feeding or QBE forgiveness) without triggering edges.
  public mutating func applyCareRelief(
    agitationRelief: Double,
    warmthGain: Double,
    agitationCooldownMs: Int64 = 0,
    nowMs: Int64
  ) {
    advance(to: nowMs)
    agitation = Self.clamp(agitation - max(0, agitationRelief))
    sootheWarmth = Self.clamp(sootheWarmth + max(0, warmthGain))
    if agitationCooldownMs > 0 {
      agitationEdgeCooldownUntilMs = max(agitationEdgeCooldownUntilMs, nowMs + agitationCooldownMs)
    }
  }

  /// Explicitly arms agitation cooldown & drains agitation (e.g. after a sulky episode is forgiven or self-healed).
  public mutating func suppressAgitationEscalation(cooldownMs: Int64, nowMs: Int64) {
    advance(to: nowMs)
    agitation = 0.0
    agitationEdgeCooldownUntilMs = max(agitationEdgeCooldownUntilMs, nowMs + max(0, cooldownMs))
  }

  /// Resets transient stimulus potentials on P0 physical pickup or explicit idle reset (preserving long calm cooldowns if desired).
  public mutating func resetTransientPotentials(clearCooldowns: Bool = false, nowMs: Int64) {
    agitation = 0.0
    sootheWarmth = 0.0
    lastUpdatedAtMs = nowMs
    if clearCooldowns {
      agitationEdgeCooldownUntilMs = 0
      warmthEdgeCooldownUntilMs = 0
    }
  }

  private static func clamp(_ v: Double) -> Double {
    min(100.0, max(0.0, v))
  }
}
