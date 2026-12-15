import Foundation

public enum ScenarioTrack: String, Sendable, Codable, Hashable {
  /// Persistent environmental accompaniment (e.g. coding focus, backlog mood, music rhythm).
  case ambient
  /// Interactive foreground choreography (user actions, multi-step storylines, evolution, social visits).
  case foreground
}

public struct ScenarioTrigger: Sendable, Codable, Equatable {
  public let signalKind: String
  public let allowedSources: Set<SignalSource>?
  public let guardPredicate: PredicateExpression

  public init(
    signalKind: String,
    allowedSources: Set<SignalSource>? = nil,
    guardPredicate: PredicateExpression = .alwaysTrue
  ) {
    self.signalKind = signalKind
    self.allowedSources = allowedSources
    self.guardPredicate = guardPredicate
  }

  public func matches(
    signal: PetSignal,
    profile: PetProfile,
    blackboard: [String: JSONValue]
  ) -> Bool {
    guard signal.kind == signalKind else { return false }
    if let allowedSources, !allowedSources.contains(signal.source) {
      return false
    }
    return guardPredicate.evaluate(profile: profile, blackboard: blackboard)
  }
}

public struct ScenarioDescriptor: Sendable, Codable, Equatable {
  public let id: String
  public let category: String
  public let track: ScenarioTrack
  public let initiative: InitiativeKind
  public let priority: Int
  public let cooldownSeconds: TimeInterval
  public let preemption: PreemptionPolicy
  public let triggers: [ScenarioTrigger]

  public init(
    id: String,
    category: String = "interaction",
    track: ScenarioTrack = .foreground,
    initiative: InitiativeKind = .userTriggered,
    priority: Int = 50,
    cooldownSeconds: TimeInterval = 0,
    preemption: PreemptionPolicy = PreemptionPolicy(),
    triggers: [ScenarioTrigger] = []
  ) {
    self.id = id
    self.category = category
    self.track = track
    self.initiative = initiative
    self.priority = priority
    self.cooldownSeconds = cooldownSeconds
    self.preemption = preemption
    self.triggers = triggers
  }
}

public struct ScenarioTraceEntry: Sendable, Codable, Equatable {
  public let timestampMs: Int64
  public let scenarioId: String
  public let runId: UUID
  public let step: String
  public let detail: String

  public init(
    timestampMs: Int64 = CoreClock.nowMs(),
    scenarioId: String,
    runId: UUID,
    step: String,
    detail: String
  ) {
    self.timestampMs = timestampMs
    self.scenarioId = scenarioId
    self.runId = runId
    self.step = step
    self.detail = detail
  }
}

/// Escape hatch for real-time 60fps physics, particle effects, or OS-native actions
/// invoked cleanly from any scenario (Swift module or future JSON adapter).
@MainActor
public protocol CustomActionHandler: AnyObject {
  var actionId: String { get }
  func perform(params: [String: JSONValue], context: ScenarioContext) async throws
}

@MainActor
public final class CustomActionRegistry {
  private var handlers: [String: any CustomActionHandler] = [:]

  public init() {}

  public func register(_ handler: any CustomActionHandler) {
    handlers[handler.actionId] = handler
  }

  public func unregister(actionId: String) {
    handlers.removeValue(forKey: actionId)
  }

  public func handler(for actionId: String) -> (any CustomActionHandler)? {
    handlers[actionId]
  }

  public var registeredActionIds: [String] {
    Array(handlers.keys).sorted()
  }
}
