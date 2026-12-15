import Foundation

// MARK: - Layer 1: Physical Gesture Normalization (Zero-Conflict 4-Channel Vocabulary)

/// Explicit UI-driven user choice (QBE card option, Quick Menu / Inspector trigger, Snack, or Direct Chat).
public enum PetExplicitChoice: Equatable, Sendable {
  case quickBeatOption(sceneKey: String, optionId: String)
  case manualIntent(intentId: String, holdSeconds: Int?)
}

/// Canonical zero-conflict physical input language emitted by Layer 1 to Layer 2/3.
/// - No left-click double-click wait timers (0ms instant response).
/// - No hidden anatomical zone (head / belly / feet) differences.
public enum PetPhysicalInput: Equatable, Sendable {
  /// Left-click anywhere on the pet silhouette (0ms instant response).
  case poke
  /// Deliberate hover back-and-forth rubbing over the pet body (no left mouse button pressed).
  case petRub(reversals: Int, totalTravelPt: Double)
  /// P0 highest-priority press-and-drag physical lift start.
  case liftDragStart
  /// P0 press-and-drag physical lift release.
  case liftDragEnd
  /// Explicit user selection from a visible surface (QBE card, Quick Menu, Inspector).
  case explicitChoice(PetExplicitChoice)

  public var displayLabel: String {
    switch self {
    case .poke:
      return "左键轻戳"
    case .petRub(let rev, _):
      return "来回轻抚(\(rev)次往复)"
    case .liftDragStart:
      return "按住拎起"
    case .liftDragEnd:
      return "松手放下"
    case .explicitChoice(.quickBeatOption(let scene, let opt)):
      return "QBE明牌选择(\(scene):\(opt))"
    case .explicitChoice(.manualIntent(let intent, _)):
      return "显式切换(\(intent))"
    }
  }
}

/// Result of feeding one hover pointer sample into `PetRubGestureRecognizer`.
public enum PetRubSampleOutcome: Equatable, Sendable {
  case none
  /// User has completed `reversals` (< required) back-and-forth strokes — View may give a subtle soft-clay micro-yield.
  case warmingUp(reversals: Int)
  /// Deliberate back-and-forth rubbing confirmed; emit `.petRub(reversals:totalTravelPt:)`.
  case triggered(reversals: Int, totalTravelPt: Double)
}

/// Pure-Swift, deterministic Layer 1 hover back-and-forth rub recognizer.
/// Filters out casual mouse pass-throughs, overshoot pullbacks, supersonic flicks, and post-click hand jitter
/// by requiring multiple deliberate directional reversals (`>= requiredReversals`) with minimum leg travel
/// and bounded natural petting speed across the pet's body silhouette.
public struct PetRubGestureRecognizer: Sendable, Equatable {
  public struct Config: Sendable, Equatable {
    /// Number of clear directional reversals required (3 reversals = e.g. left -> right -> left -> right = 2 full strokes).
    public var requiredReversals: Int
    /// Minimum displacement along the stroke axis before a direction flip counts as a real reversal (rejects micro-jitter).
    public var minLegTravelPt: Double
    /// Minimum cumulative travel across the pet body before triggering.
    public var minTotalTravelPt: Double
    /// Lower bound on rubbing speed (rejects stationary drift).
    public var minSpeedPtPerSec: Double
    /// Upper bound on rubbing speed (rejects high-speed swipe-across startles).
    public var maxSpeedPtPerSec: Double
    /// Grace window when pointer briefly grazes outside the silhouette during back-and-forth rubbing.
    public var outOfBoundsGraceSeconds: TimeInterval
    /// Pause duration after which an incomplete rub sequence resets cleanly.
    public var strokeIdleTimeoutSeconds: TimeInterval
    /// Suppression window immediately following any mouse click (prevents click jitter spilling into rub).
    public var postClickSuppressionSeconds: TimeInterval
    /// Minimum spacing between successive emitted `.petRub` events during continuous rubbing.
    public var triggerCooldownSeconds: TimeInterval

    public init(
      requiredReversals: Int = 2,
      minLegTravelPt: Double = 12.0,
      minTotalTravelPt: Double = 52.0,
      minSpeedPtPerSec: Double = 20.0,
      maxSpeedPtPerSec: Double = 1250.0,
      outOfBoundsGraceSeconds: TimeInterval = 0.18,
      strokeIdleTimeoutSeconds: TimeInterval = 0.52,
      postClickSuppressionSeconds: TimeInterval = 0.45,
      triggerCooldownSeconds: TimeInterval = 1.15
    ) {
      self.requiredReversals = max(2, requiredReversals)
      self.minLegTravelPt = max(4.0, minLegTravelPt)
      self.minTotalTravelPt = max(24.0, minTotalTravelPt)
      self.minSpeedPtPerSec = max(1.0, minSpeedPtPerSec)
      self.maxSpeedPtPerSec = max(minSpeedPtPerSec + 50.0, maxSpeedPtPerSec)
      self.outOfBoundsGraceSeconds = max(0.0, outOfBoundsGraceSeconds)
      self.strokeIdleTimeoutSeconds = max(0.15, strokeIdleTimeoutSeconds)
      self.postClickSuppressionSeconds = max(0.0, postClickSuppressionSeconds)
      self.triggerCooldownSeconds = max(0.2, triggerCooldownSeconds)
    }
  }

  public var config: Config

  private var lastPointX: Double? = nil
  private var lastPointY: Double? = nil
  /// Timestamp of the last accepted `(lastPointX, lastPointY)` point so true average velocity `dist / dt`
  /// is preserved accurately across sub-threshold samples and brief out-of-bounds grazes.
  private var lastPointTime: TimeInterval = 0
  private var lastMoveTime: TimeInterval = 0
  private var outOfBoundsSince: TimeInterval? = nil

  // Independent X & Y axis peak/hysteresis trackers so horizontal, vertical, diagonal, and circular rubbing
  // work smoothly across any sampling rate (30Hz–120Hz) without losing strokes after a short entry leg.
  private var dirX: Int = 0
  private var initMinX: Double = 0
  private var initMaxX: Double = 0
  private var extremeX: Double = 0
  private var reversalsX: Int = 0

  private var dirY: Int = 0
  private var initMinY: Double = 0
  private var initMaxY: Double = 0
  private var extremeY: Double = 0
  private var reversalsY: Int = 0

  private var totalTravelPt: Double = 0
  private var lastWarmupNotifiedReversals: Int = 0
  private var suppressedUntil: TimeInterval = 0
  private var cooldownUntil: TimeInterval = 0

  public init(config: Config = Config()) {
    self.config = config
  }

  /// True while the user is actively stroking inside the pet body (used to suppress pointer-swipe startle).
  public func isActivelyRubbing(at now: TimeInterval) -> Bool {
    guard lastMoveTime > 0, (now - lastMoveTime) < config.strokeIdleTimeoutSeconds else { return false }
    return totalTravelPt >= 16.0 && max(reversalsX, reversalsY) >= 1
  }

  /// Resets in-progress rub accumulation while preserving cooldowns.
  public mutating func resetStroke() {
    lastPointX = nil
    lastPointY = nil
    lastPointTime = 0
    outOfBoundsSince = nil
    dirX = 0
    initMinX = 0
    initMaxX = 0
    extremeX = 0
    reversalsX = 0
    dirY = 0
    initMinY = 0
    initMaxY = 0
    extremeY = 0
    reversalsY = 0
    totalTravelPt = 0
    lastWarmupNotifiedReversals = 0
  }

  /// Resets everything including cooldowns and click suppression (e.g. stage deactivation or tests).
  public mutating func resetAll() {
    resetStroke()
    lastMoveTime = 0
    suppressedUntil = 0
    cooldownUntil = 0
  }

  /// Records a pointer click (mouseDown / mouseUp) so click-release hand tremor never misfires a rub.
  public mutating func notePointerClick(at now: TimeInterval) {
    resetStroke()
    suppressedUntil = max(suppressedUntil, now + config.postClickSuppressionSeconds)
  }

  /// Records a P0 drag-lift start, cancelling any partial rub state immediately.
  public mutating func noteLiftDragStarted() {
    resetStroke()
  }

  /// Samples a passive hover coordinate (`insideBody` = pointer lies within the pet silhouette,
  /// `isMouseButtonPressed` = true whenever any mouse button is currently held down).
  public mutating func sampleHover(
    x: Double,
    y: Double,
    insideBody: Bool,
    isMouseButtonPressed: Bool = false,
    now: TimeInterval
  ) -> PetRubSampleOutcome {
    if isMouseButtonPressed || now < suppressedUntil {
      resetStroke()
      return .none
    }

    if !insideBody {
      let since = outOfBoundsSince ?? now
      outOfBoundsSince = since
      if (now - since) > config.outOfBoundsGraceSeconds {
        resetStroke()
      }
      return .none
    }
    outOfBoundsSince = nil

    guard let prevX = lastPointX, let prevY = lastPointY, lastPointTime > 0, now >= lastPointTime else {
      seedAnchor(x: x, y: y, now: now)
      return .none
    }

    if lastMoveTime > 0 && (now - lastMoveTime) > config.strokeIdleTimeoutSeconds {
      resetStroke()
      seedAnchor(x: x, y: y, now: now)
      return .none
    }

    let dx = x - prevX
    let dy = y - prevY
    let dist = hypot(dx, dy)

    // Keep `lastPointX/Y` and `lastPointTime` intact for sub-threshold micro samples so true average velocity is preserved!
    guard dist >= 1.5 else {
      return .none
    }

    let dt = max(0.004, now - lastPointTime)
    let speed = dist / dt
    lastPointX = x
    lastPointY = y
    lastPointTime = now

    // Reject supersonic swipe-across trajectories so a fast cursor pass-through never accumulates reversals.
    if speed > config.maxSpeedPtPerSec {
      resetStroke()
      seedAnchor(x: x, y: y, now: now)
      return .none
    }
    if speed < config.minSpeedPtPerSec {
      return .none
    }

    lastMoveTime = now
    totalTravelPt += dist

    // Peak/hysteresis horizontal reversal tracking
    if dirX == 0 {
      initMinX = min(initMinX, x)
      initMaxX = max(initMaxX, x)
      if (x - initMinX) >= config.minLegTravelPt {
        dirX = 1
        extremeX = x
      } else if (initMaxX - x) >= config.minLegTravelPt {
        dirX = -1
        extremeX = x
      }
    } else if dirX > 0 {
      if x > extremeX {
        extremeX = x
      } else if (extremeX - x) >= config.minLegTravelPt {
        reversalsX += 1
        dirX = -1
        extremeX = x
      }
    } else {
      if x < extremeX {
        extremeX = x
      } else if (x - extremeX) >= config.minLegTravelPt {
        reversalsX += 1
        dirX = 1
        extremeX = x
      }
    }

    // Peak/hysteresis vertical reversal tracking
    if dirY == 0 {
      initMinY = min(initMinY, y)
      initMaxY = max(initMaxY, y)
      if (y - initMinY) >= config.minLegTravelPt {
        dirY = 1
        extremeY = y
      } else if (initMaxY - y) >= config.minLegTravelPt {
        dirY = -1
        extremeY = y
      }
    } else if dirY > 0 {
      if y > extremeY {
        extremeY = y
      } else if (extremeY - y) >= config.minLegTravelPt {
        reversalsY += 1
        dirY = -1
        extremeY = y
      }
    } else {
      if y < extremeY {
        extremeY = y
      } else if (y - extremeY) >= config.minLegTravelPt {
        reversalsY += 1
        dirY = 1
        extremeY = y
      }
    }

    let effectiveReversals = max(reversalsX, reversalsY)

    if effectiveReversals >= config.requiredReversals && totalTravelPt >= config.minTotalTravelPt {
      guard now >= cooldownUntil else {
        return .none
      }
      let emittedTravel = totalTravelPt
      cooldownUntil = now + config.triggerCooldownSeconds
      resetStroke()
      seedAnchor(x: x, y: y, now: now)
      return .triggered(reversals: effectiveReversals, totalTravelPt: emittedTravel)
    }

    if effectiveReversals > lastWarmupNotifiedReversals && effectiveReversals < config.requiredReversals {
      lastWarmupNotifiedReversals = effectiveReversals
      return .warmingUp(reversals: effectiveReversals)
    }

    return .none
  }

  private mutating func seedAnchor(x: Double, y: Double, now: TimeInterval) {
    lastPointX = x
    lastPointY = y
    lastPointTime = now
    lastMoveTime = now
    initMinX = x
    initMaxX = x
    initMinY = y
    initMaxY = y
  }
}
