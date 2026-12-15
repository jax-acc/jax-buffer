import Foundation

public enum InitiativeKind: String, Sendable, Codable, Hashable {
  case userTriggered
  case autonomous
  case system
  /// User-configured scheduled reminder (e.g. drink water / stretch): independent of silent chat mode
  /// and autonomous chat cooldown, but automatically defers while focused/in a fullscreen meeting.
  case scheduledGentle
  /// High-priority scheduled alarm / deadline: fires on time even during focus/busy sessions (muted in meetings).
  case scheduledStrict
}

public enum InitiativeLevel: String, Sendable, Codable, Hashable, CaseIterable {
  case silent
  case low
  case balanced
  case custom
}

public struct PolicyConfig: Sendable, Codable, Equatable {
  public var initiativeLevel: InitiativeLevel
  public var autonomousCooldownSeconds: TimeInterval
  public var suppressAutonomousWhileFocused: Bool
  public var allowAutonomousAudio: Bool
  public var perCategoryEnabled: [String: Bool]

  public init(
    initiativeLevel: InitiativeLevel = .balanced,
    autonomousCooldownSeconds: TimeInterval = 180,
    suppressAutonomousWhileFocused: Bool = true,
    allowAutonomousAudio: Bool = true,
    perCategoryEnabled: [String: Bool] = [:]
  ) {
    self.initiativeLevel = initiativeLevel
    self.autonomousCooldownSeconds = autonomousCooldownSeconds
    self.suppressAutonomousWhileFocused = suppressAutonomousWhileFocused
    self.allowAutonomousAudio = allowAutonomousAudio
    self.perCategoryEnabled = perCategoryEnabled
  }

  public var effectiveGlobalCooldown: TimeInterval {
    switch initiativeLevel {
    case .silent:
      return .infinity
    case .low:
      return max(autonomousCooldownSeconds, 180)
    case .balanced:
      return min(autonomousCooldownSeconds, 60)
    case .custom:
      return max(0, autonomousCooldownSeconds)
    }
  }
}

public struct FocusState: Sendable, Codable, Equatable {
  public var isTyping: Bool
  public var isFocusSessionActive: Bool
  public var isFullscreenMediaOrMeeting: Bool

  public init(
    isTyping: Bool = false,
    isFocusSessionActive: Bool = false,
    isFullscreenMediaOrMeeting: Bool = false
  ) {
    self.isTyping = isTyping
    self.isFocusSessionActive = isFocusSessionActive
    self.isFullscreenMediaOrMeeting = isFullscreenMediaOrMeeting
  }

  public var isBusy: Bool {
    isTyping || isFocusSessionActive || isFullscreenMediaOrMeeting
  }
}

public enum PreemptionMode: String, Sendable, Codable, Equatable {
  case cancelWithCleanup
  case nonInterruptible
}

public struct PreemptionPolicy: Sendable, Codable, Equatable {
  public let mode: PreemptionMode
  public let minInterruptPriority: Int

  public init(
    mode: PreemptionMode = .cancelWithCleanup,
    minInterruptPriority: Int = 50
  ) {
    self.mode = mode
    self.minInterruptPriority = minInterruptPriority
  }
}

public enum PolicyDecision: Sendable, Equatable {
  case allow(audioAllowed: Bool)
  case deferUntilIdle(reason: String)
  case deny(reason: String)
}
