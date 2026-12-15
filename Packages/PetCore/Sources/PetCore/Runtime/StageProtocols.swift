import Foundation

public struct CorePoint: Sendable, Codable, Equatable {
  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

public struct CoreRect: Sendable, Codable, Equatable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

public enum AnchorEdge: String, Sendable, Codable, Equatable {
  case top
  case bottom
  case left
  case right
}

/// Abstract spatial attachment target decoupling stages from any single host window.
public enum AnchorTarget: Sendable, Codable, Equatable {
  case freeDesktop(origin: CorePoint)
  case hostWindow(frame: CoreRect, edge: AnchorEdge)
  case externalWindow(windowNumber: Int, edge: AnchorEdge)
  case screenEdge(screenId: String, edge: AnchorEdge)
}

/// Swappable rendering backend contract receiving composed multi-track actor state.
@MainActor
public protocol PetRenderer: AnyObject {
  func apply(state: ComposedActorState)
  func tick(dt: TimeInterval, blackboard: any ContextBlackboard)
  func hitTest(localPoint: CorePoint, for actorId: String) -> String?
}

/// Thin stage host adapter supporting multi-actor slots (primary pet + temporary visiting guests).
@MainActor
public protocol StageAdapter: AnyObject {
  var stageId: String { get }
  var isActive: Bool { get }
  func mountActor(_ actorId: String, initialAnchor: AnchorTarget)
  func unmountActor(_ actorId: String)
  func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool)
  func applyComposedState(_ state: ComposedActorState)
  func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void)
  /// Forces an immediate visual surface draw/flush into the backing store during Atomic Stage Handoff.
  func commitVisualFrameNow()
  /// Reveals an offscreen-prepared stage AFTER its backing store has been freshly painted and committed,
  /// guaranteeing Paint-Before-Reveal (zero stale backing-buffer flash on stage reuse).
  func revealPreparedStage()
  /// Invokes `completion` ONLY AFTER the OS compositor (e.g. macOS WindowServer VSync) has actually
  /// drawn and scanned out the revealed stage frame, preventing blank-frame flashes when hiding the old stage.
  func awaitVisualFrameCommitted(_ completion: @escaping @MainActor () -> Void)
}

public extension StageAdapter {
  func commitVisualFrameNow() {}
  func revealPreparedStage() {}
  func awaitVisualFrameCommitted(_ completion: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async {
      completion()
    }
  }
}

/// Host-side command handler bridging `PetCore` commands into BufferDomain / WindowShell.
@MainActor
public protocol HostCommandHandler: AnyObject {
  func handleHostCommand(_ command: HostCommand)
}
