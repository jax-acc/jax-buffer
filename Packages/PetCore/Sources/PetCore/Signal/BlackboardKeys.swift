import Foundation

/// Standard high-frequency `ContextBlackboard` telemetry keys shared across L1 producers,
/// L4 scenarios, and L6 renderers. Continuous high-frequency telemetry (30-60Hz pointer,
/// gaze, drag velocity) lives exclusively on the blackboard to avoid `SignalBus` event storms.
public enum BlackboardKey {
  // Global pointer telemetry (screen points)
  public static let pointerScreenX = "pointer.screenX"
  public static let pointerScreenY = "pointer.screenY"
  public static let pointerSpeed = "pointer.speed"

  // Per-actor high-frequency continuous physical & gaze state
  public static func gazeX(actorId: String = ActorRef.primaryPet.id) -> String { "actor.\(actorId).gazeX" }
  public static func gazeY(actorId: String = ActorRef.primaryPet.id) -> String { "actor.\(actorId).gazeY" }
  public static func isHovered(actorId: String = ActorRef.primaryPet.id) -> String { "actor.\(actorId).isHovered" }
  public static func isLifted(actorId: String = ActorRef.primaryPet.id) -> String { "actor.\(actorId).isLifted" }
  public static func dragVelocityX(actorId: String = ActorRef.primaryPet.id) -> String { "actor.\(actorId).dragVelocityX" }
  public static func dragVelocityY(actorId: String = ActorRef.primaryPet.id) -> String { "actor.\(actorId).dragVelocityY" }

  // Buffer domain read-only backlog telemetry (published by BufferPetBridge)
  public static let bufferCanvasCount = "buffer.canvasCount"
  public static let bufferStagedCount = "buffer.stagedCount"
  public static let bufferBellyCount = "buffer.bellyCount"

  // Active stage context ("window" | "desktop" | "onboarding")
  public static let stageMode = "stage.activeMode"

  // Foreground macOS app & focus protection context (published by AppContextProducer)
  public static let frontmostAppBundleId = "app.frontmost.bundleId"
  public static let frontmostAppName = "app.frontmost.name"
  public static let frontmostAppCategory = "app.frontmost.category"
  public static let focusIsBusy = "focus.isBusy"
}

/// Normalized discrete physical gesture signal kinds emitted by L1 gesture recognizers.
public enum PhysicalSignalKind {
  public static let gentlePet = "input.pet.gentle"
  public static let staticStare = "input.hover.static_stare"
  public static let hoverShake = "input.shake.hover"
  public static let pickupStart = "input.pickup.start"
  public static let pickupDrop = "input.pickup.drop"
  public static let highFreqShake = "input.shake.high_freq"
}

/// Normalized scene & autonomous scheduling signal kinds driving L2 policy & L4 ambient/foreground tracks.
public enum SceneSignalKind {
  public static let appContextChanged = "scene.app.changed"
  public static let autonomousCheckIn = "schedule.autonomous.checkin"
}
