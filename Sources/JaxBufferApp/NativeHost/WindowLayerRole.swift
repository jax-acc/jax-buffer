import AppKit

/// Offsets from the desktop floating layer. Declaration order is back to front.
public enum WindowLayerRole: Int, CaseIterable, Sendable {
  case mainHub = 0
  case quickPanel = 1
  case petActor = 2
  case thoughtBubble = 3
  case choiceBubble = 4
  case flightFX = 5
  case quickLook = 6
  case tooltip = 10

  public var level: NSWindow.Level { Self.level(for: .desktop(self)) }

  public static func level(for mode: WindowLifecycleLayerMode) -> NSWindow.Level {
    switch mode {
    case .desktop(let role):
      NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + role.rawValue)
    case .parasiteDocked(let hostLevel):
      // Ordering relative to the host is only meaningful on the same layer.
      hostLevel
    case .parasiteLifted:
      petActor.level
    case .crossWindowLeapActor:
      NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
    case .crossWindowLeapFX:
      // The leap's shadow/dust pass stays behind its single actor.
      NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    case .crossWindowLeapLandingFX(let actorLevel):
      // During mid-air descent back onto the desktop, keep landing dust behind the actor.
      NSWindow.Level(rawValue: actorLevel.rawValue - 1)
    }
  }

  public static func isStrictlyOrdered(_ roles: [Self] = allCases) -> Bool {
    zip(roles, roles.dropFirst()).allSatisfy { $0.level.rawValue < $1.level.rawValue }
  }
}

public enum WindowLifecycleLayerMode: Equatable, Sendable {
  case desktop(WindowLayerRole)
  case parasiteDocked(hostLevel: NSWindow.Level)
  case parasiteLifted
  case crossWindowLeapActor
  case crossWindowLeapFX
  case crossWindowLeapLandingFX(actorLevel: NSWindow.Level)
}
