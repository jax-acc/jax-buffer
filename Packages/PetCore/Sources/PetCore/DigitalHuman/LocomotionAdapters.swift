import Foundation

// MARK: - Slice 1: Pluggable Parabolic Jump & Sprint Locomotion Contracts

public enum LocomotionStyle: String, CaseIterable, Sendable, Codable, Equatable {
  case parabolicJump
  case smoothSlide

  public var label: String {
    switch self {
    case .parabolicJump: return "抛物线跳跃"
    case .smoothSlide: return "柔和滑动"
    }
  }
}

public enum JumpArcTier: String, CaseIterable, Sendable, Codable, Equatable {
  case low
  case standard
  case high

  public var label: String {
    switch self {
    case .low: return "低"
    case .standard: return "标准"
    case .high: return "高"
    }
  }

  public var peakMultiplier: Double {
    switch self {
    case .low: return 0.65
    case .standard: return 1.0
    case .high: return 1.38
    }
  }
}

public struct LocomotionConfig: Sendable, Codable, Equatable {
  public var style: LocomotionStyle
  public var arcTier: JumpArcTier
  public var landingDustEnabled: Bool
  public var sprintSpeedMultiplier: Double
  public var sprintLeanDegrees: Double

  public init(
    style: LocomotionStyle = .parabolicJump,
    arcTier: JumpArcTier = .standard,
    landingDustEnabled: Bool = true,
    sprintSpeedMultiplier: Double = 1.35,
    sprintLeanDegrees: Double = 6.0
  ) {
    self.style = style
    self.arcTier = arcTier
    self.landingDustEnabled = landingDustEnabled
    self.sprintSpeedMultiplier = max(1.1, min(1.8, sprintSpeedMultiplier))
    self.sprintLeanDegrees = max(0.0, min(14.0, sprintLeanDegrees))
  }
}

public enum ParabolicJumpPhase: String, Sendable, Equatable {
  case anticipation
  case airborne
  case landed
}

public struct ParabolicJumpSample: Sendable, Equatable {
  public let phase: ParabolicJumpPhase
  public let progress: Double
  public let origin: CorePoint
  public let scaleX: Double
  public let scaleY: Double
  public let tiltRadians: Double
  public let shadowOpacity: Double
  public let velocityX: Double
  public let velocityY: Double

  public init(
    phase: ParabolicJumpPhase,
    progress: Double,
    origin: CorePoint,
    scaleX: Double,
    scaleY: Double,
    tiltRadians: Double,
    shadowOpacity: Double,
    velocityX: Double = 0.0,
    velocityY: Double = 0.0
  ) {
    self.phase = phase
    self.progress = progress
    self.origin = origin
    self.scaleX = scaleX
    self.scaleY = scaleY
    self.tiltRadians = tiltRadians
    self.shadowOpacity = shadowOpacity
    self.velocityX = velocityX
    self.velocityY = velocityY
  }
}

/// Deterministic 3-stage constant-gravity Newtonian projectile jump plan:
/// 1. `anticipation` (0.095–0.150s effort-adaptive grounded coil crouch)
/// 2. `airborne` (exact `y(t) = y0 + vy0*t - 0.5*g*t^2` ballistic arc with asymmetric climb/descent timing,
///    velocity-driven squash/stretch, weightless true apex, and launch-to-brace tangent pitch)
/// 3. `landed` (exact target foot contact carrying real vertical impact velocity for scaled cushion & dust)
public struct ParabolicJumpPlan: Sendable, Equatable {
  /// Unified desktop-pet gravity constant (pt/s^2) giving athletic, non-floaty ballistic trajectories.
  public static let defaultGravityPtPerSec2: Double = 3600.0

  public let from: CorePoint
  public let to: CorePoint
  public let anticipationSeconds: Double
  public let flightSeconds: Double
  public let arcPeakY: Double
  public let arcHeightAboveHighest: Double
  public let distancePt: Double
  public let horizontalSign: Double
  public let gravityPtPerSec2: Double
  public let ascentSeconds: Double
  public let descentSeconds: Double
  public let initialVelocityY: Double
  public let horizontalVelocityX: Double
  public let impactSpeedY: Double

  public var totalSeconds: Double { anticipationSeconds + flightSeconds }
  public var riseHeightPt: Double { max(16.0, arcPeakY - from.y) }
  public var fallHeightPt: Double { max(16.0, arcPeakY - to.y) }

  public init(
    from: CorePoint,
    to: CorePoint,
    anticipationSeconds: Double,
    flightSeconds: Double,
    arcPeakY: Double,
    arcHeightAboveHighest: Double,
    distancePt: Double,
    horizontalSign: Double,
    gravityPtPerSec2: Double = ParabolicJumpPlan.defaultGravityPtPerSec2
  ) {
    let g = max(400.0, gravityPtPerSec2)
    let hUp = max(16.0, arcPeakY - from.y)
    let hDown = max(16.0, arcPeakY - to.y)
    let tUp = sqrt(2.0 * hUp / g)
    let tDown = sqrt(2.0 * hDown / g)
    let totalFlight = max(0.08, tUp + tDown)
    let vy0 = sqrt(2.0 * g * hUp)
    let vyImpact = sqrt(2.0 * g * hDown)

    self.from = from
    self.to = to
    self.anticipationSeconds = anticipationSeconds
    self.gravityPtPerSec2 = g
    self.ascentSeconds = tUp
    self.descentSeconds = tDown
    self.flightSeconds = flightSeconds > 0 ? totalFlight : totalFlight
    self.initialVelocityY = vy0
    self.horizontalVelocityX = (to.x - from.x) / totalFlight
    self.impactSpeedY = vyImpact
    self.arcPeakY = arcPeakY
    self.arcHeightAboveHighest = arcHeightAboveHighest
    self.distancePt = distancePt
    self.horizontalSign = horizontalSign
  }

  public func sample(at elapsed: Double) -> ParabolicJumpSample {
    let t = max(0.0, elapsed)
    let effort = min(1.0, max(0.0, (initialVelocityY - 650.0) / 1500.0))

    // Stage 1: Effort-adaptive grounded anticipation coil crouch
    if t < anticipationSeconds {
      let u = min(1.0, t / max(0.01, anticipationSeconds))
      let ease = sin(u * .pi * 0.5)
      let sx = 1.0 + (0.12 + 0.08 * effort) * ease
      let sy = 1.0 - (0.14 + 0.08 * effort) * ease
      // Subtle counter-lean loading spring energy away from launch direction
      let horizFactor = min(1.0, abs(to.x - from.x) / 140.0)
      let tilt = horizontalSign * (0.045 + 0.035 * effort) * horizFactor * ease
      return ParabolicJumpSample(
        phase: .anticipation,
        progress: u,
        origin: from,
        scaleX: sx,
        scaleY: sy,
        tiltRadians: tilt,
        shadowOpacity: 1.0,
        velocityX: 0.0,
        velocityY: 0.0
      )
    }

    // Stage 3: Landed at exact destination carrying true touchdown velocity
    let tau = t - anticipationSeconds
    if tau >= flightSeconds {
      return ParabolicJumpSample(
        phase: .landed,
        progress: 1.0,
        origin: to,
        scaleX: 1.0,
        scaleY: 1.0,
        tiltRadians: 0.0,
        shadowOpacity: 1.0,
        velocityX: horizontalVelocityX,
        velocityY: -impactSpeedY
      )
    }

    // Stage 2: Exact constant-gravity Newtonian projectile flight
    let u = max(0.0, min(1.0, tau / max(0.01, flightSeconds)))
    let x = from.x + horizontalVelocityX * tau
    let y = from.y + initialVelocityY * tau - 0.5 * gravityPtPerSec2 * tau * tau
    let vy = initialVelocityY - gravityPtPerSec2 * tau

    // Velocity-driven biological squash & stretch (stretches on explosive takeoff & plunge, relaxes at TRUE physical apex!)
    let peakRefVy = max(720.0, max(initialVelocityY, impactSpeedY))
    let vyNorm = max(-1.0, min(1.0, vy / peakRefVy))
    let speedEnv = abs(vyNorm)
    let sx = 1.0 - 0.11 * speedEnv + 0.03 * (1.0 - speedEnv)
    let sy = 1.0 + 0.13 * speedEnv - 0.03 * (1.0 - speedEnv)

    // Biologically grounded tangent pitch:
    // - Ascent: drive forward into the leap trajectory (AppKit negative Z tilts right when horizontalSign == +1)
    // - True apex (vy == 0): level weightless hang
    // - Descent: subtle feet-forward landing brace preparing soles for touchdown
    let horizFactor = min(1.0, abs(to.x - from.x) / 140.0)
    let ascentDrive = -horizontalSign * 0.16 * horizFactor * max(0.0, vyNorm)
    let descentBrace = horizontalSign * 0.075 * horizFactor * max(0.0, -vyNorm)
    let tilt = ascentDrive + descentBrace

    // Altitude-driven contact shadow above the start-to-landing chord
    let chordY = from.y + (to.y - from.y) * u
    let altitudeAboveSurface = max(0.0, y - chordY)
    let shadowOpacity = max(0.0, min(1.0, 1.0 - altitudeAboveSurface / 88.0))

    return ParabolicJumpSample(
      phase: .airborne,
      progress: u,
      origin: CorePoint(x: x, y: y),
      scaleX: sx,
      scaleY: sy,
      tiltRadians: tilt,
      shadowOpacity: shadowOpacity,
      velocityX: horizontalVelocityX,
      velocityY: vy
    )
  }
}

@MainActor
public protocol LocomotionAdapter: ObservableAdapter {
  var style: LocomotionStyle { get }
  func planMove(
    from: CorePoint,
    to: CorePoint,
    panelSize: Double,
    screenVisibleFrame: CoreRect,
    config: LocomotionConfig,
    nowMs: Int64
  ) -> ParabolicJumpPlan?
}

public extension LocomotionAdapter {
  var plane: DigitalHumanPlane { .spatial }
}

// MARK: - Locomotion Adapter #1: True Newtonian Gravity Parabolic Jump Adapter

@MainActor
public final class ParabolicJumpLocomotionAdapter: LocomotionAdapter {
  public let adapterId = "locomotion.parabolic_jump.v1"
  public let displayName = "抛物线跳跃物理引擎"
  public let style: LocomotionStyle = .parabolicJump
  public private(set) var health: AdapterHealth = .active

  private var jumpCount: Int = 0
  private var lastSummary: String = "就绪 · 恒定重力抛物线 + 自适应蓄力 + 速度驱动缓冲"
  private var lastMetrics: [String: String] = ["累计跳跃": "0 次"]

  public init() {}

  public func planMove(
    from: CorePoint,
    to: CorePoint,
    panelSize: Double,
    screenVisibleFrame: CoreRect,
    config: LocomotionConfig,
    nowMs: Int64
  ) -> ParabolicJumpPlan? {
    let dx = to.x - from.x
    let dy = to.y - from.y
    let dist = hypot(dx, dy)
    // Tiny micro-adjustments (<16pt, e.g. window drag tracking jitter) stay direct without triggering a jump!
    guard dist >= 16.0 else { return nil }

    let highestY = max(from.y, to.y)
    // Natural athletic apex clearance above the higher endpoint (lower clearance on steep downward drops so it feels crisp)
    let baseArc: Double
    if dy < -120.0 {
      baseArc = min(115.0, max(38.0, abs(dx) * 0.16 + 28.0))
    } else {
      baseArc = min(175.0, max(48.0, dist * 0.22 + max(0.0, dy) * 0.10))
    }
    let desiredArc = baseArc * config.arcTier.peakMultiplier

    // Keep Naiwa's head strictly inside the display's visible frame below the menu bar
    let maxAllowedOriginY = max(highestY + 18.0, (screenVisibleFrame.y + screenVisibleFrame.height) - panelSize * 0.78)
    let clampedPeakY = min(highestY + desiredArc, maxAllowedOriginY)
    let actualArcHeight = max(16.0, clampedPeakY - highestY)

    let g = ParabolicJumpPlan.defaultGravityPtPerSec2
    let hUp = max(16.0, clampedPeakY - from.y)
    let hDown = max(16.0, clampedPeakY - to.y)
    let vy0 = sqrt(2.0 * g * hUp)
    let flightSeconds = sqrt(2.0 * hUp / g) + sqrt(2.0 * hDown / g)
    let effort = min(1.0, max(0.0, (vy0 - 650.0) / 1500.0))
    let anticipationSeconds = 0.095 + 0.055 * effort
    let horizSign: Double = (abs(dx) < 4.0) ? 1.0 : (dx >= 0 ? 1.0 : -1.0)

    jumpCount += 1
    let plan = ParabolicJumpPlan(
      from: from,
      to: to,
      anticipationSeconds: anticipationSeconds,
      flightSeconds: flightSeconds,
      arcPeakY: clampedPeakY,
      arcHeightAboveHighest: actualArcHeight,
      distancePt: dist,
      horizontalSign: horizSign,
      gravityPtPerSec2: g
    )
    lastSummary = "上次跳跃 \(Int(round(dist)))pt（弧高 \(Int(round(actualArcHeight)))pt · 上升 \(Int(round(plan.ascentSeconds * 1000)))ms / 下落 \(Int(round(plan.descentSeconds * 1000)))ms）"
    lastMetrics = [
      "累计跳跃": "\(jumpCount) 次",
      "上次跨距": "\(Int(round(dist)))pt",
      "弧高": "\(Int(round(actualArcHeight)))pt",
      "触地速度": "\(Int(round(plan.impactSpeedY)))pt/s",
    ]

    return plan
  }

  /// Splits very wide cross-screen jumps (`> 780pt` horizontally with modest elevation delta) into
  /// two rhythmic frog bounds so wide displays feel lively & grounded instead of a single missile arc.
  public static func splitMultiHopTargets(from: CorePoint, to: CorePoint) -> [CorePoint] {
    let dx = to.x - from.x
    let dy = to.y - from.y
    let dist = hypot(dx, dy)
    guard dist > 780.0, abs(dy) < 280.0 else {
      return [to]
    }
    let mid = CorePoint(x: round(from.x + dx * 0.52), y: round(from.y + dy * 0.50))
    return [mid, to]
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .spatial,
      health: health,
      summary: lastSummary,
      metrics: lastMetrics,
      updatedAtMs: nowMs
    )
  }
}

// MARK: - Locomotion Adapter #2: Hot-Swappable Smooth Slide Fallback

@MainActor
public final class SmoothSlideLocomotionAdapter: LocomotionAdapter {
  public let adapterId = "locomotion.smooth_slide.v1"
  public let displayName = "柔和滑动位移（低干扰）"
  public let style: LocomotionStyle = .smoothSlide
  public private(set) var health: AdapterHealth = .active

  public init() {}

  public func planMove(
    from: CorePoint,
    to: CorePoint,
    panelSize: Double,
    screenVisibleFrame: CoreRect,
    config: LocomotionConfig,
    nowMs: Int64
  ) -> ParabolicJumpPlan? {
    nil
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .spatial,
      health: health,
      summary: "启用柔和直线滑动，关闭抛物线起跳动效",
      metrics: ["模式": "柔和滑动"],
      updatedAtMs: nowMs
    )
  }
}
