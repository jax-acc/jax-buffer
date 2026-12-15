import Foundation

/// Minimal descriptor of a remote peer and its pet for cross-user interactions.
public struct PeerDescriptor: Sendable, Codable, Equatable {
  public let peerId: String
  public let displayName: String
  public let petFormId: String
  public let equippedAttachments: [String: String]

  public init(
    peerId: String,
    displayName: String,
    petFormId: String,
    equippedAttachments: [String: String] = [:]
  ) {
    self.peerId = peerId
    self.displayName = displayName
    self.petFormId = petFormId
    self.equippedAttachments = equippedAttachments
  }
}

/// Whitelisted structured cross-user interaction envelope using standard Unix ms timestamps.
public struct SocialEnvelope: Sendable, Codable, Equatable {
  public static let currentProtocolVersion = 1

  public let envelopeId: UUID
  public let protocolVersion: Int
  public let interactionType: String
  public let sender: PeerDescriptor
  public let params: [String: JSONValue]
  public let sentAtMs: Int64

  public init(
    envelopeId: UUID = UUID(),
    protocolVersion: Int = SocialEnvelope.currentProtocolVersion,
    interactionType: String,
    sender: PeerDescriptor,
    params: [String: JSONValue] = [:],
    sentAtMs: Int64 = CoreClock.nowMs()
  ) {
    self.envelopeId = envelopeId
    self.protocolVersion = protocolVersion
    self.interactionType = interactionType
    self.sender = sender
    self.params = params
    self.sentAtMs = sentAtMs
  }
}

public enum SocialValidationError: Error, Equatable, Sendable {
  case unsupportedProtocolVersion(Int)
  case disallowedInteractionType(String)
  case emptySenderId
  case tooManyParams(Int)
  case disallowedParamKey(String)
  case excessiveNestingDepth(Int)
  case excessiveStringLength(String)
}

public enum SocialEnvelopeValidator {
  public static let defaultAllowedTypes: Set<String> = [
    "social.feed",
    "social.visit",
    "social.gift",
    "social.wave",
    "social.note",
  ]

  private static let forbiddenParamKeys: Set<String> = [
    "script", "code", "exec", "eval", "shell", "command", "scenarioJson",
  ]

  public static func validate(
    _ envelope: SocialEnvelope,
    allowedTypes: Set<String> = defaultAllowedTypes
  ) throws {
    guard envelope.protocolVersion == SocialEnvelope.currentProtocolVersion else {
      throw SocialValidationError.unsupportedProtocolVersion(envelope.protocolVersion)
    }
    guard allowedTypes.contains(envelope.interactionType) else {
      throw SocialValidationError.disallowedInteractionType(envelope.interactionType)
    }
    guard !envelope.sender.peerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SocialValidationError.emptySenderId
    }
    guard envelope.params.count <= 16 else {
      throw SocialValidationError.tooManyParams(envelope.params.count)
    }
    for (key, value) in envelope.params {
      if forbiddenParamKeys.contains(key) {
        throw SocialValidationError.disallowedParamKey(key)
      }
      if value.nestingDepth > 4 {
        throw SocialValidationError.excessiveNestingDepth(value.nestingDepth)
      }
      if let s = value.stringValue, s.count > 240 {
        throw SocialValidationError.excessiveStringLength(key)
      }
    }
  }
}
