import Foundation

public enum AttachmentKind: String, Sendable, Codable, Equatable {
  case image
  case video
  case audio
  case file
}

public struct BufferAttachment: Sendable, Codable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let path: String
  public let kind: AttachmentKind
  public let sizeBytes: Int64
  public let durationMs: Int?
  public let thumbnailPath: String?

  public init(
    id: String = UUID().uuidString,
    name: String,
    path: String,
    kind: AttachmentKind,
    sizeBytes: Int64 = 0,
    durationMs: Int? = nil,
    thumbnailPath: String? = nil
  ) {
    self.id = id
    self.name = name
    self.path = path
    self.kind = kind
    self.sizeBytes = sizeBytes
    self.durationMs = durationMs
    self.thumbnailPath = thumbnailPath
  }
}

public enum ItemLifecycle: String, Sendable, Codable, Equatable {
  case staged
  case sent
}

public struct BufferItem: Sendable, Codable, Equatable, Identifiable {
  public static let bellyBucketId = "trash"

  public let id: String
  public var text: String
  public var attachments: [BufferAttachment]
  public var lifecycle: ItemLifecycle
  public var sentCount: Int
  public var bucketId: String?
  public var sortOrder: Int
  public let createdAtMs: Int64
  public var updatedAtMs: Int64
  /// Wall-clock timestamp (ms) when this card was last swallowed into Naiwa's belly (`nil` when on canvas).
  /// Powers the 60-second fresh shake-to-spit window while keeping older persisted items backward-compatible.
  public var swallowedAtMs: Int64?

  public init(
    id: String = UUID().uuidString,
    text: String = "",
    attachments: [BufferAttachment] = [],
    lifecycle: ItemLifecycle = .staged,
    sentCount: Int = 0,
    bucketId: String? = nil,
    sortOrder: Int = 0,
    createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    swallowedAtMs: Int64? = nil
  ) {
    self.id = id
    self.text = text
    self.attachments = attachments
    self.lifecycle = lifecycle
    self.sentCount = sentCount
    self.bucketId = bucketId
    self.sortOrder = sortOrder
    self.createdAtMs = createdAtMs
    self.updatedAtMs = updatedAtMs
    self.swallowedAtMs = swallowedAtMs
  }

  public var isOnCanvas: Bool { bucketId == nil }
  public var isInBelly: Bool { bucketId != nil }
  public var isEmpty: Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
  }
}

public struct BufferPreferences: Sendable, Codable, Equatable {
  /// Default `false`: delivered cards stay on canvas until fed to pet; when `true`,
  /// delivered cards move automatically into the belly recycle bin.
  public var autoSwallowAfterDelivery: Bool
  /// Optional auto-clean window for belly items (`nil` = keep until manually emptied).
  public var autoClearBellyAfterDays: Int?

  public init(
    autoSwallowAfterDelivery: Bool = false,
    autoClearBellyAfterDays: Int? = nil
  ) {
    self.autoSwallowAfterDelivery = autoSwallowAfterDelivery
    self.autoClearBellyAfterDays = autoClearBellyAfterDays
  }
}

public struct BufferSnapshot: Sendable, Codable, Equatable {
  public static let currentSchemaVersion = 2

  public let schemaVersion: Int
  public var items: [BufferItem]
  public var preferences: BufferPreferences

  public init(
    schemaVersion: Int = BufferSnapshot.currentSchemaVersion,
    items: [BufferItem] = [],
    preferences: BufferPreferences = BufferPreferences()
  ) {
    self.schemaVersion = schemaVersion
    self.items = items
    self.preferences = preferences
  }
}
