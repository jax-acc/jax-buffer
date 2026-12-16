/// One owner per mouse sequence. An unclaimed press also locks routing until release.
public enum DesktopInputOwnership: Equatable, Sendable {
  case none
  case panelButtonPress
  case panelHeaderDrag
  case petPickupDrag
  case internalCardDrag
  case externalFileDrag

  public var isDropSession: Bool { self == .internalCardDrag || self == .externalFileDrag }
}

@MainActor
public final class DesktopInputOwnershipController {
  public static let shared = DesktopInputOwnershipController()

  public enum ReleaseReason: Sendable {
    case mouseUp, escape, cancel, spaceChanged, hide
  }

  public struct HitPolicy: Equatable, Sendable {
    public let ignoresMouseEvents: Bool
    public let preactivateDrop: Bool
    public let acceptsDrop: Bool
  }

  public private(set) var owner: DesktopInputOwnership = .none
  public private(set) var isPressed = false
  // The input lock ends on mouse-up. Delayed pasteboard callbacks need a separate receipt fence.
  var internalDropPending = false
  var isInternalDragSessionActive: Bool { owner == .internalCardDrag }

  public private(set) var generation: UInt64 = 0

  public init() {}

  /// Panel controls win their own press even when the cursor crosses the actor later.
  /// A mere button-down (including over a card) cannot establish a pasteboard session.
  @discardableResult
  public func mouseDown(
    _ requested: DesktopInputOwnership, insideFrame: Bool = false, committedBodyHit: Bool = false
  ) -> DesktopInputOwnership {
    guard !isPressed, !requested.isDropSession else { return owner }
    generation &+= 1
    isPressed = true
    owner = requested == .petPickupDrag && !(insideFrame && committedBodyHit) ? .none : requested
    return owner
  }

  /// Call only from a real dragging source/destination. A press that started on empty
  /// space can turn into a drag, but another control's press cannot be stolen.
  @discardableResult
  public func beginDrag(_ session: DesktopInputOwnership) -> UInt64? {
    guard session.isDropSession, owner == .none else { return nil }
    generation &+= 1
    isPressed = true
    owner = session
    return generation
  }

  /// Evaluate against the committed silhouette again at performDrop. Proximity alone
  /// can wake a destination, but can never authorize an actual drop.
  public func hitPolicy(insideFrame: Bool, committedBodyHit: Bool, nearSilhouette: Bool) -> HitPolicy {
    let hit = insideFrame && committedBodyHit
    let approach = owner.isDropSession && insideFrame && nearSilhouette
    let capture: Bool
    switch owner {
    case .none: capture = !isPressed && hit
    case .panelButtonPress, .panelHeaderDrag: capture = false
    case .petPickupDrag: capture = true
    case .internalCardDrag, .externalFileDrag: capture = approach
    }
    return HitPolicy(
      ignoresMouseEvents: !capture, preactivateDrop: approach, acceptsDrop: approach && hit
    )
  }

  /// Pass the generation for delayed native callbacks so a previous session cannot end the next one.
  public func release(_ reason: ReleaseReason, generation expected: UInt64? = nil) {
    guard expected == nil || expected == generation else { return }
    owner = .none
    isPressed = false
  }
}
