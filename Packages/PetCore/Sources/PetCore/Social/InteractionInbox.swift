import Foundation

/// Persistent, idempotent inbox buffering remote peer interactions until
/// L2 PolicyGate permits low-interruption playback.
@MainActor
public protocol InteractionInboxStore: AnyObject {
  var pendingCount: Int { get }
  @discardableResult
  func enqueue(_ envelope: SocialEnvelope) throws -> Bool
  func peekNext() -> SocialEnvelope?
  func markConsumed(_ envelopeId: UUID) throws
}

@MainActor
public final class InMemoryInteractionInboxStore: InteractionInboxStore {
  private var pending: [SocialEnvelope] = []
  private var seenIds: Set<UUID> = []

  public init() {}

  public var pendingCount: Int { pending.count }

  @discardableResult
  public func enqueue(_ envelope: SocialEnvelope) throws -> Bool {
    try SocialEnvelopeValidator.validate(envelope)
    guard !seenIds.contains(envelope.envelopeId) else { return false }
    seenIds.insert(envelope.envelopeId)
    pending.append(envelope)
    pending.sort { $0.sentAtMs < $1.sentAtMs }
    return true
  }

  public func peekNext() -> SocialEnvelope? {
    pending.first
  }

  public func markConsumed(_ envelopeId: UUID) throws {
    pending.removeAll { $0.envelopeId == envelopeId }
  }
}

@MainActor
public final class FileInteractionInboxStore: InteractionInboxStore {
  private struct DiskState: Codable {
    var pending: [SocialEnvelope]
    var seenIds: [UUID]
  }

  private let fileURL: URL
  private var pending: [SocialEnvelope] = []
  private var seenIds: Set<UUID> = []

  public init(fileURL: URL) {
    self.fileURL = fileURL
    load()
  }

  public var pendingCount: Int { pending.count }

  @discardableResult
  public func enqueue(_ envelope: SocialEnvelope) throws -> Bool {
    try SocialEnvelopeValidator.validate(envelope)
    guard !seenIds.contains(envelope.envelopeId) else { return false }
    seenIds.insert(envelope.envelopeId)
    pending.append(envelope)
    pending.sort { $0.sentAtMs < $1.sentAtMs }
    try persist()
    return true
  }

  public func peekNext() -> SocialEnvelope? {
    pending.first
  }

  public func markConsumed(_ envelopeId: UUID) throws {
    pending.removeAll { $0.envelopeId == envelopeId }
    try persist()
  }

  private func load() {
    guard FileManager.default.fileExists(atPath: fileURL.path),
          let data = try? Data(contentsOf: fileURL),
          let state = try? JSONDecoder().decode(DiskState.self, from: data) else {
      return
    }
    pending = state.pending
    seenIds = Set(state.seenIds)
  }

  private func persist() throws {
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let state = DiskState(pending: pending, seenIds: Array(seenIds))
    let data = try JSONEncoder().encode(state)
    try data.write(to: fileURL, options: .atomic)
  }
}
