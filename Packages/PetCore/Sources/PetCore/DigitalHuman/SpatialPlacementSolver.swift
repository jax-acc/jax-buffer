public struct CoreSize: Sendable, Equatable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }

  fileprivate var valid: Bool { width.isFinite && height.isFinite && width > 0 && height > 0 }
}

private extension CoreRect {
  init(origin: CorePoint, size: CoreSize) {
    self.init(x: origin.x, y: origin.y, width: size.width, height: size.height)
  }

  var right: Double { x + width }
  var top: Double { y + height }
  var origin: CorePoint { CorePoint(x: x, y: y) }

  func expanded(by margin: Double) -> CoreRect {
    CoreRect(x: x - margin, y: y - margin, width: width + 2 * margin, height: height + 2 * margin)
  }

  func contains(_ rect: CoreRect) -> Bool {
    rect.x >= x && rect.y >= y && rect.right <= right && rect.top <= top
  }

  func overlaps(_ rect: CoreRect) -> Bool {
    x < rect.right && right > rect.x && y < rect.top && top > rect.y
  }
}

/// Candidate extrema of the feasible rectangles along each axis, plus the user's projection.
/// Evaluating their Cartesian product also covers corners and arbitrarily narrow gaps.
private func candidateOrigins(
  in screen: CoreRect, size: CoreSize, near preferred: CorePoint, avoiding obstacles: [CoreRect]
) -> [CorePoint] {
  guard size.valid, screen.width >= size.width, screen.height >= size.height else { return [] }
  let maxX = screen.right - size.width
  let maxY = screen.top - size.height
  var xs: Set<Double> = [min(max(preferred.x, screen.x), maxX), screen.x, maxX]
  var ys: Set<Double> = [min(max(preferred.y, screen.y), maxY), screen.y, maxY]
  for obstacle in obstacles {
    xs.insert(obstacle.x - size.width)
    xs.insert(obstacle.right)
    ys.insert(obstacle.y - size.height)
    ys.insert(obstacle.top)
  }
  var result: [CorePoint] = []
  for x in xs where x >= screen.x && x <= maxX {
    for y in ys where y >= screen.y && y <= maxY {
      let point = CorePoint(x: x, y: y)
      let rect = CoreRect(origin: point, size: size)
      if !obstacles.contains(where: { $0.overlaps(rect) }) { result.append(point) }
    }
  }
  func distanceSquared(_ p: CorePoint) -> Double {
    let dx = p.x - preferred.x, dy = p.y - preferred.y
    return dx * dx + dy * dy
  }
  return result.sorted {
    let d1 = distanceSquared($0), d2 = distanceSquared($1)
    if d1 != d2 { return d1 < d2 }
    if $0.y != $1.y { return $0.y < $1.y }
    return $0.x < $1.x
  }
}

public enum JointQuickPanelPlacementSolver {
  public enum Side: Sendable, Equatable { case left, right }

  public enum Resolution: Sendable, Equatable {
    case preferred, besidePet, reversedFlyout, remainingSpace, collapsedFlyout
    /// Neither window may be shown. Keep the pet visible and use the menu-bar relocation action.
    case noRoomForPrimary
  }

  /// The target is the host's own value (e.g. a pinned plugin), independent of the flyout side.
  public struct Placement<Target: Equatable & Sendable>: Equatable, Sendable {
    public let preferredOrigin: CorePoint?
    public let preferredFlyoutTarget: Target?
    public let primaryFrame: CoreRect?
    public let secondaryFrame: CoreRect?
    public let resolution: Resolution
    public var resolvedOrigin: CorePoint? { primaryFrame?.origin }
    public var presentedFlyoutTarget: Target? { secondaryFrame == nil ? nil : preferredFlyoutTarget }
  }

  /// All inputs are visible bounds in one desktop coordinate system. Pass the measured pet
  /// after scaling (0.7x...2.2x), without rescaling the screen, panel sizes or stored origin.
  public static func solve<Target: Equatable & Sendable>(
    visibleFrame screen: CoreRect, petFrame: CoreRect, primarySize l1: CoreSize, secondarySize l2: CoreSize,
    preferredOrigin: CorePoint?, preferredFlyoutTarget: Target?, preferredSide: Side = .right,
    petGap: Double = 12, panelGap: Double = 4
  ) -> Placement<Target> {
    let pet = petFrame.expanded(by: max(0, petGap))
    let gap = max(0, panelGap)
    func placement(_ primary: CoreRect?, _ secondary: CoreRect?, _ reason: Resolution) -> Placement<Target> {
      Placement(preferredOrigin: preferredOrigin, preferredFlyoutTarget: preferredFlyoutTarget,
                primaryFrame: primary, secondaryFrame: secondary, resolution: reason)
    }
    guard l1.valid, screen.width >= l1.width, screen.height >= l1.height else {
      return placement(nil, nil, .noRoomForPrimary)
    }

    let y = min(max(pet.y + (pet.height - l1.height) / 2, screen.y), screen.top - l1.height)
    let left = CorePoint(x: pet.x - l1.width, y: y)
    let right = CorePoint(x: pet.right, y: y)
    let sides = screen.right - pet.right >= pet.x - screen.x ? [right, left] : [left, right]
    var anchors: [CoreRect] = []
    for origin in (preferredOrigin.map { [$0] } ?? []) + sides {
      let rect = CoreRect(origin: origin, size: l1)
      if screen.contains(rect), !rect.overlaps(pet) { anchors.append(rect) }
    }

    func adjacent(to primary: CoreRect, on side: Side) -> CoreRect {
      CoreRect(x: side == .right ? primary.right + gap : primary.x - gap - l2.width,
               y: min(primary.y, screen.top - l2.height), width: l2.width, height: l2.height)
    }
    func fits(_ secondary: CoreRect) -> Bool {
      screen.contains(secondary) && !secondary.overlaps(pet)
    }
    let wantsFlyout = preferredFlyoutTarget != nil
    let canFitFlyout = l2.valid && screen.width >= l2.width && screen.height >= l2.height
    for primary in anchors {
      let reason: Resolution = primary.origin == preferredOrigin ? .preferred : .besidePet
      if !wantsFlyout { return placement(primary, nil, reason) }
      let secondary = adjacent(to: primary, on: preferredSide)
      if canFitFlyout && fits(secondary) { return placement(primary, secondary, reason) }
    }
    let opposite: Side = preferredSide == .right ? .left : .right
    if wantsFlyout && canFitFlyout {
      for primary in anchors {
        let secondary = adjacent(to: primary, on: opposite)
        if fits(secondary) { return placement(primary, secondary, .reversedFlyout) }
      }
    }

    let free = candidateOrigins(in: screen, size: l1, near: preferredOrigin ?? sides[0], avoiding: [pet])
    let primaries = anchors + free.map { CoreRect(origin: $0, size: l1) }
    guard let fallback = primaries.first else { return placement(nil, nil, .noRoomForPrimary) }
    if !wantsFlyout { return placement(fallback, nil, .remainingSpace) }
    if canFitFlyout {
      // Prefer adjacent panels even after relocating L1. Search disjoint free regions last.
      for primary in primaries {
        for side in [preferredSide, opposite] {
          let secondary = adjacent(to: primary, on: side)
          if fits(secondary) { return placement(primary, secondary, .remainingSpace) }
        }
      }
      for primary in primaries {
        let desired = adjacent(to: primary, on: preferredSide).origin
        if let origin = candidateOrigins(in: screen, size: l2, near: desired,
                                         avoiding: [pet, primary.expanded(by: gap)]).first {
          return placement(primary, CoreRect(origin: origin, size: l2), .remainingSpace)
        }
      }
    }
    return placement(fallback, nil, .collapsedFlyout)
  }
}

/// Paths and destinations use the pet's lower-left origin, as in ParabolicJumpPlan.
/// Inflating a host by the reflected footprint reduces swept-rectangle tests to line clipping.
public struct HostObstacleAvoidanceSolver: Sendable {
  public enum Motion: Sendable { case roam, jump }

  private let petSize: CoreSize
  private let obstacles: [CoreRect]
  public let expandedObstacles: [CoreRect]

  public init(hostObstacleRects: [CoreRect], petSize: CoreSize, breathingMargin: Double = 0) {
    self.petSize = petSize
    obstacles = hostObstacleRects.filter { $0.width > 0 && $0.height > 0 }.map {
      $0.expanded(by: max(0, breathingMargin))
    }
    expandedObstacles = obstacles.map {
      CoreRect(x: $0.x - petSize.width, y: $0.y - petSize.height,
               width: $0.width + petSize.width, height: $0.height + petSize.height)
    }
  }

  public func allowsLanding(at origin: CorePoint) -> Bool {
    guard petSize.valid, origin.x.isFinite, origin.y.isFinite else { return false }
    return !expandedObstacles.contains {
      origin.x > $0.x && origin.x < $0.right && origin.y > $0.y && origin.y < $0.top
    }
  }

  public func allowsRoaming(from start: CorePoint, to end: CorePoint) -> Bool {
    guard allowsLanding(at: start), allowsLanding(at: end) else { return false }
    return !expandedObstacles.contains { obstacle in
      var enter = 0.0, leave = 1.0
      // Touching the breathing boundary is allowed. Crossing its interior is not.
      func clip(_ a: Double, _ b: Double, min lower: Double, max upper: Double) -> Bool {
        if a == b { return a > lower && a < upper }
        let t1 = (lower - a) / (b - a), t2 = (upper - a) / (b - a)
        enter = Swift.max(enter, Swift.min(t1, t2))
        leave = Swift.min(leave, Swift.max(t1, t2))
        return enter < leave
      }
      return clip(start.x, end.x, min: obstacle.x, max: obstacle.right)
        && clip(start.y, end.y, min: obstacle.y, max: obstacle.top)
    }
  }

  /// Try the proposed destination first, then nearby safe edges. No route means stay put.
  public func resolve(
    _ motion: Motion, from start: CorePoint, to target: CorePoint, visibleFrame: CoreRect
  ) -> CorePoint? {
    func allowed(_ point: CorePoint) -> Bool {
      switch motion {
      case .jump: return allowsLanding(at: point)
      case .roam: return allowsRoaming(from: start, to: point)
      }
    }
    if visibleFrame.contains(CoreRect(origin: target, size: petSize)), allowed(target) { return target }
    return candidateOrigins(in: visibleFrame, size: petSize, near: target, avoiding: obstacles)
      .first(where: allowed)
  }
}

public enum DecodeResolutionBucketSolver {
  public static let buckets = [384, 512, 768]

  /// Upscale immediately. Only defer a downshift, by 8 physical pixels at a boundary.
  public static func bucket(requiredPixels: Double, sourcePixels: Int, previousBucket: Int? = nil) -> Int {
    guard sourcePixels > 0 else { return 0 }
    let candidate = buckets.first { Double($0) >= requiredPixels } ?? 768
    let capped = min(candidate, sourcePixels)
    if let previousBucket, previousBucket > capped, previousBucket <= min(sourcePixels, 768),
       buckets.contains(previousBucket) || previousBucket == sourcePixels,
       requiredPixels > Double(capped - 8) {
      return previousBucket
    }
    return capped
  }

  public static func bucket(
    renderedSize: CoreSize, backingScaleFactor: Double, sourcePixels: Int, previousBucket: Int? = nil
  ) -> Int {
    bucket(requiredPixels: max(renderedSize.width, renderedSize.height) * backingScaleFactor,
           sourcePixels: sourcePixels, previousBucket: previousBucket)
  }
}
