import Foundation

/// Detected discrete physical gesture normalized from continuous pointer/drag trajectories.
public enum PhysicalGestureEvent: Equatable, Sendable {
  case gentlePet(durationSeconds: Double, reversals: Int)
  case staticStare(durationSeconds: Double)
  case hoverShake(reversals: Int, peakSpeed: Double)
  case pickupStart(x: Double, y: Double)
  case highFreqShake(reversals: Int, peakSpeed: Double)
  case pickupDrop(x: Double, y: Double, releaseSpeedX: Double, releaseSpeedY: Double)

  public var signalKind: String {
    switch self {
    case .gentlePet: return PhysicalSignalKind.gentlePet
    case .staticStare: return PhysicalSignalKind.staticStare
    case .hoverShake: return PhysicalSignalKind.hoverShake
    case .pickupStart: return PhysicalSignalKind.pickupStart
    case .highFreqShake: return PhysicalSignalKind.highFreqShake
    case .pickupDrop: return PhysicalSignalKind.pickupDrop
    }
  }

  public func toSignal(
    actorId: String = ActorRef.primaryPet.id,
    timestampMs: Int64 = CoreClock.nowMs()
  ) -> PetSignal {
    let payload: [String: JSONValue]
    let urgent: Bool
    switch self {
    case .gentlePet(let dur, let rev):
      payload = ["durationSeconds": .number(dur), "reversals": .number(Double(rev))]
      urgent = false
    case .staticStare(let dur):
      payload = ["durationSeconds": .number(dur)]
      urgent = false
    case .hoverShake(let rev, let peak):
      payload = ["reversals": .number(Double(rev)), "peakSpeed": .number(peak)]
      urgent = false
    case .pickupStart(let x, let y):
      payload = ["x": .number(x), "y": .number(y)]
      urgent = true
    case .highFreqShake(let rev, let peak):
      payload = ["reversals": .number(Double(rev)), "peakSpeed": .number(peak)]
      urgent = false
    case .pickupDrop(let x, let y, let vx, let vy):
      payload = [
        "x": .number(x),
        "y": .number(y),
        "releaseSpeedX": .number(vx),
        "releaseSpeedY": .number(vy),
      ]
      urgent = false
    }

    return PetSignal(
      kind: signalKind,
      source: .localUser,
      actor: .localUser,
      targetActorId: actorId,
      payload: payload,
      timestampMs: timestampMs,
      isEmergencyPreempt: urgent
    )
  }
}

/// Pure-Swift, deterministic, zero-UI L1 physical gesture recognizer that converts
/// 30-60Hz raw pointer & drag samples into clean discrete `PhysicalGestureEvent`s
/// with overshoot grace windows, reversal hysteresis, and anti-spam cooldowns.
public struct PhysicalGestureRecognizer: Sendable {
  public struct Config: Sendable, Equatable {
    public var outOfBoundsGraceSeconds: TimeInterval
    public var gentlePetMinSpeed: Double
    public var gentlePetMaxSpeed: Double
    public var gentlePetHoldSeconds: TimeInterval
    public var gentlePetCooldownSeconds: TimeInterval
    public var staticStareMaxSpeed: Double
    public var staticStareHoldSeconds: TimeInterval
    public var staticStareCooldownSeconds: TimeInterval
    public var hoverShakeMinSpeed: Double
    public var hoverShakeWindowSeconds: TimeInterval
    public var hoverShakeMinReversals: Int
    public var hoverShakeCooldownSeconds: TimeInterval
    public var liftShakeMinSpeed: Double
    public var liftShakeWindowSeconds: TimeInterval
    public var liftShakeMinReversals: Int
    public var liftShakeCooldownSeconds: TimeInterval

    public init(
      outOfBoundsGraceSeconds: TimeInterval = 0.24,
      gentlePetMinSpeed: Double = 14.0,
      gentlePetMaxSpeed: Double = 340.0,
      gentlePetHoldSeconds: TimeInterval = 1.15,
      gentlePetCooldownSeconds: TimeInterval = 5.0,
      staticStareMaxSpeed: Double = 10.0,
      staticStareHoldSeconds: TimeInterval = 2.5,
      staticStareCooldownSeconds: TimeInterval = 9.0,
      hoverShakeMinSpeed: Double = 420.0,
      hoverShakeWindowSeconds: TimeInterval = 2.0,
      hoverShakeMinReversals: Int = 6,
      hoverShakeCooldownSeconds: TimeInterval = 5.5,
      liftShakeMinSpeed: Double = 460.0,
      liftShakeWindowSeconds: TimeInterval = 1.4,
      liftShakeMinReversals: Int = 4,
      liftShakeCooldownSeconds: TimeInterval = 3.2
    ) {
      self.outOfBoundsGraceSeconds = outOfBoundsGraceSeconds
      self.gentlePetMinSpeed = gentlePetMinSpeed
      self.gentlePetMaxSpeed = gentlePetMaxSpeed
      self.gentlePetHoldSeconds = gentlePetHoldSeconds
      self.gentlePetCooldownSeconds = gentlePetCooldownSeconds
      self.staticStareMaxSpeed = staticStareMaxSpeed
      self.staticStareHoldSeconds = staticStareHoldSeconds
      self.staticStareCooldownSeconds = staticStareCooldownSeconds
      self.hoverShakeMinSpeed = hoverShakeMinSpeed
      self.hoverShakeWindowSeconds = hoverShakeWindowSeconds
      self.hoverShakeMinReversals = hoverShakeMinReversals
      self.hoverShakeCooldownSeconds = hoverShakeCooldownSeconds
      self.liftShakeMinSpeed = liftShakeMinSpeed
      self.liftShakeWindowSeconds = liftShakeWindowSeconds
      self.liftShakeMinReversals = liftShakeMinReversals
      self.liftShakeCooldownSeconds = liftShakeCooldownSeconds
    }
  }

  public let config: Config

  // Passive hover state
  private var lastHoverPoint: (x: Double, y: Double)?
  private var lastHoverTime: TimeInterval = 0
  private var lastHoverDxSign: Int = 0
  private var petDuration: TimeInterval = 0
  private var petReversals: Int = 0
  private var petCooldownUntil: TimeInterval = 0
  private var stillDuration: TimeInterval = 0
  private var stareCooldownUntil: TimeInterval = 0
  private var hoverShakeReversals: [(time: TimeInterval, speed: Double)] = []
  private var hoverShakeCooldownUntil: TimeInterval = 0
  private var outOfBoundsSince: TimeInterval?

  // Active lifted drag state
  public private(set) var isLifted: Bool = false
  private var lastLiftPoint: (x: Double, y: Double)?
  private var lastLiftTime: TimeInterval = 0
  private var lastLiftDxSign: Int = 0
  private var liftVelocityX: Double = 0
  private var liftVelocityY: Double = 0
  private var liftShakeReversals: [(time: TimeInterval, speed: Double)] = []
  private var liftShakeCooldownUntil: TimeInterval = 0

  public init(config: Config = Config()) {
    self.config = config
  }

  public mutating func resetHoverState() {
    lastHoverPoint = nil
    lastHoverDxSign = 0
    petDuration = 0
    petReversals = 0
    stillDuration = 0
    hoverShakeReversals.removeAll()
    outOfBoundsSince = nil
  }

  public mutating func resetAll() {
    resetHoverState()
    isLifted = false
    lastLiftPoint = nil
    lastLiftTime = 0
    lastLiftDxSign = 0
    liftVelocityX = 0
    liftVelocityY = 0
    liftShakeReversals.removeAll()
  }

  /// Processes a passive hover sample (~30Hz) while pointer is NOT dragging the actor.
  public mutating func sampleHover(
    x: Double,
    y: Double,
    insideActorBounds: Bool,
    inHeadRegion: Bool,
    now: TimeInterval
  ) -> PhysicalGestureEvent? {
    guard !isLifted else {
      resetHoverState()
      lastHoverTime = now
      return nil
    }

    if !insideActorBounds {
      let since = outOfBoundsSince ?? now
      outOfBoundsSince = since
      stillDuration = 0

      if now - since > config.outOfBoundsGraceSeconds {
        resetHoverState()
        lastHoverTime = now
        return nil
      }

      if let prev = lastHoverPoint, lastHoverTime > 0 {
        let dt = max(0.004, min(0.15, now - lastHoverTime))
        let dx = x - prev.x
        let dy = y - prev.y
        let speed = hypot(dx, dy) / dt
        let curSign = dx > 1.2 ? 1 : (dx < -1.2 ? -1 : 0)
        if curSign != 0 {
          if lastHoverDxSign != 0 && curSign != lastHoverDxSign && speed > config.hoverShakeMinSpeed {
            hoverShakeReversals.append((now, speed))
          }
          lastHoverDxSign = curSign
        }
        hoverShakeReversals = hoverShakeReversals.filter { now - $0.time <= config.hoverShakeWindowSeconds }
        if hoverShakeReversals.count >= config.hoverShakeMinReversals && now >= hoverShakeCooldownUntil {
          let count = hoverShakeReversals.count
          let peak = hoverShakeReversals.map(\.speed).max() ?? speed
          hoverShakeReversals.removeAll()
          petDuration = 0
          stillDuration = 0
          hoverShakeCooldownUntil = now + config.hoverShakeCooldownSeconds
          lastHoverPoint = (x, y)
          lastHoverTime = now
          return .hoverShake(reversals: count, peakSpeed: peak)
        }
      }
      lastHoverPoint = (x, y)
      lastHoverTime = now
      return nil
    }
    outOfBoundsSince = nil

    guard let prev = lastHoverPoint, lastHoverTime > 0 else {
      lastHoverPoint = (x, y)
      lastHoverTime = now
      return nil
    }

    let dt = max(0.004, min(0.15, now - lastHoverTime))
    let dx = x - prev.x
    let dy = y - prev.y
    let speed = hypot(dx, dy) / dt

    lastHoverPoint = (x, y)
    lastHoverTime = now

    let curSign = dx > 1.2 ? 1 : (dx < -1.2 ? -1 : 0)
    let reversed = (curSign != 0 && lastHoverDxSign != 0 && curSign != lastHoverDxSign)
    if curSign != 0 {
      lastHoverDxSign = curSign
    }

    // 1. High-speed horizontal hover shake over pet -> dizzy
    if speed > config.hoverShakeMinSpeed && reversed {
      hoverShakeReversals.append((now, speed))
    }
    hoverShakeReversals = hoverShakeReversals.filter { now - $0.time <= config.hoverShakeWindowSeconds }
    if hoverShakeReversals.count >= config.hoverShakeMinReversals && now >= hoverShakeCooldownUntil {
      let count = hoverShakeReversals.count
      let peak = hoverShakeReversals.map(\.speed).max() ?? speed
      hoverShakeReversals.removeAll()
      petDuration = 0
      stillDuration = 0
      hoverShakeCooldownUntil = now + config.hoverShakeCooldownSeconds
      return .hoverShake(reversals: count, peakSpeed: peak)
    }

    // 2. Gentle slow stroking over head/cheeks -> shy
    if inHeadRegion && speed >= config.gentlePetMinSpeed && speed <= config.gentlePetMaxSpeed {
      petDuration += dt
      stillDuration = 0
      if reversed { petReversals += 1 }
      if petDuration >= config.gentlePetHoldSeconds && petReversals >= 1 && now >= petCooldownUntil {
        let dur = petDuration
        let rev = petReversals
        petDuration = 0
        petReversals = 0
        petCooldownUntil = now + config.gentlePetCooldownSeconds
        return .gentlePet(durationSeconds: dur, reversals: rev)
      }
    } else if speed > config.gentlePetMaxSpeed {
      petDuration = max(0, petDuration - dt * 1.5)
    } else {
      petDuration = max(0, petDuration - dt * 0.45)
    }

    // 3. Motionless static stare
    if speed < config.staticStareMaxSpeed {
      stillDuration += dt
      if stillDuration >= config.staticStareHoldSeconds && now >= stareCooldownUntil {
        let dur = stillDuration
        stillDuration = 0
        stareCooldownUntil = now + config.staticStareCooldownSeconds
        return .staticStare(durationSeconds: dur)
      }
    } else {
      stillDuration = 0
    }

    return nil
  }

  /// Begins an active pickup/lift drag gesture.
  public mutating func beginLiftDrag(x: Double, y: Double, now: TimeInterval) -> PhysicalGestureEvent {
    resetHoverState()
    isLifted = true
    lastLiftPoint = (x, y)
    lastLiftTime = now
    lastLiftDxSign = 0
    liftVelocityX = 0
    liftVelocityY = 0
    liftShakeReversals.removeAll()
    return .pickupStart(x: x, y: y)
  }

  /// Processes a lifted drag sample, returning smoothed `(vx, vy)` velocity for the blackboard
  /// and an optional `.highFreqShake` discrete event when vigorously shaken mid-air.
  public mutating func sampleLiftDrag(
    x: Double,
    y: Double,
    now: TimeInterval
  ) -> (vx: Double, vy: Double, event: PhysicalGestureEvent?) {
    guard isLifted else { return (0, 0, nil) }
    guard let prev = lastLiftPoint, lastLiftTime > 0 else {
      lastLiftPoint = (x, y)
      lastLiftTime = now
      return (0, 0, nil)
    }

    let dt = max(0.004, min(0.12, now - lastLiftTime))
    let dx = x - prev.x
    let dy = y - prev.y
    let rawVx = dx / dt
    let rawVy = dy / dt
    let speed = hypot(rawVx, rawVy)

    // Smooth velocity gently so pendulum angle reacts crisply without jitter
    liftVelocityX = liftVelocityX * 0.35 + rawVx * 0.65
    liftVelocityY = liftVelocityY * 0.35 + rawVy * 0.65
    lastLiftPoint = (x, y)
    lastLiftTime = now

    let curSign = dx > 2.5 ? 1 : (dx < -2.5 ? -1 : 0)
    let reversed = (curSign != 0 && lastLiftDxSign != 0 && curSign != lastLiftDxSign)
    if curSign != 0 {
      lastLiftDxSign = curSign
    }

    if speed >= config.liftShakeMinSpeed && reversed {
      liftShakeReversals.append((now, speed))
    }
    liftShakeReversals = liftShakeReversals.filter { now - $0.time <= config.liftShakeWindowSeconds }

    if liftShakeReversals.count >= config.liftShakeMinReversals && now >= liftShakeCooldownUntil {
      let count = liftShakeReversals.count
      let peak = liftShakeReversals.map(\.speed).max() ?? speed
      liftShakeReversals.removeAll()
      liftShakeCooldownUntil = now + config.liftShakeCooldownSeconds
      return (liftVelocityX, liftVelocityY, .highFreqShake(reversals: count, peakSpeed: peak))
    }

    return (liftVelocityX, liftVelocityY, nil)
  }

  /// Ends the active pickup/lift drag gesture and returns `.pickupDrop`.
  public mutating func endLiftDrag(x: Double, y: Double, now: TimeInterval) -> PhysicalGestureEvent? {
    guard isLifted else { return nil }
    let vx = liftVelocityX
    let vy = liftVelocityY
    isLifted = false
    lastLiftPoint = nil
    lastLiftTime = now
    lastLiftDxSign = 0
    liftVelocityX = 0
    liftVelocityY = 0
    liftShakeReversals.removeAll()
    return .pickupDrop(x: x, y: y, releaseSpeedX: vx, releaseSpeedY: vy)
  }
}
