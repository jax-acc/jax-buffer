import Foundation

/// Identity value object keeping local UUID isolation while reserving fields
/// for future unified platform accounts & public IDs.
public struct OwnerIdentity: Sendable, Codable, Equatable {
  public let localPetUUID: UUID
  public var remoteAccountId: String?
  public var remotePublicCode: String?

  public init(
    localPetUUID: UUID = UUID(),
    remoteAccountId: String? = nil,
    remotePublicCode: String? = nil
  ) {
    self.localPetUUID = localPetUUID
    self.remoteAccountId = remoteAccountId
    self.remotePublicCode = remotePublicCode
  }
}

public struct PeerRecord: Sendable, Codable, Equatable {
  public let peerId: String
  public var displayName: String
  public var lastKnownFormId: String?
  public var interactionCount: Int
  public var lastInteractionAtMs: Int64

  public init(
    peerId: String,
    displayName: String,
    lastKnownFormId: String? = nil,
    interactionCount: Int = 0,
    lastInteractionAtMs: Int64 = 0
  ) {
    self.peerId = peerId
    self.displayName = displayName
    self.lastKnownFormId = lastKnownFormId
    self.interactionCount = interactionCount
    self.lastInteractionAtMs = lastInteractionAtMs
  }
}

/// Persistent pet state snapshot decoupled from hard-coded stages or species enums.
public struct PetProfile: Sendable, Codable, Equatable {
  public static let currentSchemaVersion = 2

  public let schemaVersion: Int
  public var identity: OwnerIdentity
  public var activeFormId: String
  public var selectedOutfits: [String: String]?
  public var growthFormBeforePreview: String?
  public var unlockedFormIds: Set<String>
  public var metrics: [String: Double]
  public var inventory: [String: Int]
  public var equippedAttachments: [String: String]
  public var flags: Set<String>
  public var relationships: [String: PeerRecord]
  public var lastSeenAtMs: Int64

  public init(
    schemaVersion: Int = PetProfile.currentSchemaVersion,
    identity: OwnerIdentity = OwnerIdentity(),
    activeFormId: String = "default",
    unlockedFormIds: Set<String>? = nil,
    metrics: [String: Double] = [:],
    inventory: [String: Int] = [:],
    equippedAttachments: [String: String] = [:],
    flags: Set<String> = [],
    relationships: [String: PeerRecord] = [:],
    lastSeenAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.schemaVersion = schemaVersion
    self.identity = identity
    self.activeFormId = activeFormId
    self.unlockedFormIds = unlockedFormIds ?? [activeFormId]
    self.metrics = metrics
    self.inventory = inventory
    self.equippedAttachments = equippedAttachments
    self.flags = flags
    self.relationships = relationships
    self.lastSeenAtMs = lastSeenAtMs
  }
}
