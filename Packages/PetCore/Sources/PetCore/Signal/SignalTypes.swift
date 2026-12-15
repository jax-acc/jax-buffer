import Foundation

public enum CoreClock {
  /// Standard Unix epoch timestamp in milliseconds (`Int64`), portable across
  /// Swift clients and any future Go/Node/Python backend services.
  public static func nowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000.0)
  }
}

public enum SignalSource: String, Sendable, Codable, Hashable {
  case localUser
  case localSystem
  case bufferDomain
  case capabilityModule
  case externalHook
  case remotePeer
}

public enum ActorRole: String, Sendable, Codable, Hashable {
  case primaryPet
  case guestPet
  case user
  case system
}

public struct ActorRef: Sendable, Codable, Hashable {
  public let id: String
  public let role: ActorRole

  public init(id: String, role: ActorRole) {
    self.id = id
    self.role = role
  }

  public static let primaryPet = ActorRef(id: "primary", role: .primaryPet)
  public static let localUser = ActorRef(id: "user:local", role: .user)
  public static let system = ActorRef(id: "system:local", role: .system)
}

/// Normalized discrete event routed through L1 SignalBus -> L2 Policy -> L3/L4.
public struct PetSignal: Sendable, Codable, Equatable {
  public let id: UUID
  public let kind: String
  public let source: SignalSource
  public let actor: ActorRef
  public let targetActorId: String?
  public let payload: [String: JSONValue]
  public let timestampMs: Int64
  /// Optional key used to coalesce duplicate deferred signals while busy/focused.
  public let dedupeKey: String?
  /// Optional time-to-live (ms) when deferred; expired signals are dropped on flush.
  public let ttlMs: Int64?
  /// When true, bypasses low-priority awaiting scenario waiters to allow urgent preemption.
  public let isEmergencyPreempt: Bool

  public init(
    id: UUID = UUID(),
    kind: String,
    source: SignalSource,
    actor: ActorRef = .localUser,
    targetActorId: String? = ActorRef.primaryPet.id,
    payload: [String: JSONValue] = [:],
    timestampMs: Int64 = CoreClock.nowMs(),
    dedupeKey: String? = nil,
    ttlMs: Int64? = nil,
    isEmergencyPreempt: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.source = source
    self.actor = actor
    self.targetActorId = targetActorId
    self.payload = payload
    self.timestampMs = timestampMs
    self.dedupeKey = dedupeKey
    self.ttlMs = ttlMs
    self.isEmergencyPreempt = isEmergencyPreempt
  }
}

/// Decoupled command emitted by PetCore toward host domains (e.g. BufferDomain or WindowShell).
public struct HostCommand: Sendable, Codable, Equatable {
  public let id: UUID
  public let name: String
  public let params: [String: JSONValue]
  public let timestampMs: Int64

  public init(
    id: UUID = UUID(),
    name: String,
    params: [String: JSONValue] = [:],
    timestampMs: Int64 = CoreClock.nowMs()
  ) {
    self.id = id
    self.name = name
    self.params = params
    self.timestampMs = timestampMs
  }
}

public struct ChoiceOption: Sendable, Codable, Equatable {
  public let id: String
  public let label: String

  public init(id: String, label: String) {
    self.id = id
    self.label = label
  }
}

/// Lightweight interactive choice prompt surfaced by a stage during multi-step scenarios.
public struct ChoicePromptSpec: Sendable, Codable, Equatable {
  public let promptId: UUID
  public let actorId: String
  public let title: String
  public let options: [ChoiceOption]

  public init(
    promptId: UUID = UUID(),
    actorId: String = ActorRef.primaryPet.id,
    title: String,
    options: [ChoiceOption]
  ) {
    self.promptId = promptId
    self.actorId = actorId
    self.title = title
    self.options = options
  }
}

/// Structured storage/runtime diagnostic replacing silent `try?` error swallowing.
public struct CoreDiagnostic: Sendable, Codable, Equatable {
  public let code: String
  public let message: String
  public let timestampMs: Int64

  public init(code: String, message: String, timestampMs: Int64 = CoreClock.nowMs()) {
    self.code = code
    self.message = message
    self.timestampMs = timestampMs
  }
}
