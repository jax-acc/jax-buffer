import Foundation

/// Central low-interruption gate & cooldown budget manager (L2).
/// Uses standard Unix millisecond clock for deterministic testing and cross-platform consistency.
@MainActor
public final class PolicyGate {
  public var config: PolicyConfig
  public var focusState: FocusState
  private let clockMs: @Sendable () -> Int64

  private var lastAutonomousRunAtMs: Int64?
  private var perScenarioCooldownUntilMs: [String: Int64] = [:]

  public init(
    config: PolicyConfig = PolicyConfig(),
    focusState: FocusState = FocusState(),
    clockMs: @escaping @Sendable () -> Int64 = { CoreClock.nowMs() }
  ) {
    self.config = config
    self.focusState = focusState
    self.clockMs = clockMs
  }

  public var nowMs: Int64 { clockMs() }

  public func evaluate(
    scenarioId: String,
    category: String,
    initiative: InitiativeKind,
    scenarioCooldownSeconds: TimeInterval
  ) -> PolicyDecision {
    let now = clockMs()

    if let enabled = config.perCategoryEnabled[category], !enabled {
      return .deny(reason: "category_disabled:\(category)")
    }

    if let until = perScenarioCooldownUntilMs[scenarioId], now < until {
      return .deny(reason: "scenario_cooldown:\(scenarioId)")
    }

    switch initiative {
    case .userTriggered:
      return .allow(audioAllowed: true)

    case .system:
      return .allow(audioAllowed: !focusState.isFullscreenMediaOrMeeting)

    case .scheduledGentle:
      if focusState.isBusy {
        return .deferUntilIdle(reason: "focus_protected_scheduled")
      }
      return .allow(audioAllowed: !focusState.isFullscreenMediaOrMeeting)

    case .scheduledStrict:
      return .allow(audioAllowed: !focusState.isFullscreenMediaOrMeeting)

    case .autonomous:
      if config.initiativeLevel == .silent {
        return .deny(reason: "initiative_silent")
      }
      if config.suppressAutonomousWhileFocused && focusState.isBusy {
        return .deferUntilIdle(reason: "focus_protected")
      }
      let globalCooldown = config.effectiveGlobalCooldown
      if globalCooldown.isFinite, let last = lastAutonomousRunAtMs {
        let elapsedMs = now - last
        if elapsedMs < Int64(globalCooldown * 1000.0) {
          return .deny(reason: "global_autonomous_cooldown")
        }
      }
      let audioOK = config.allowAutonomousAudio && !focusState.isFullscreenMediaOrMeeting
      return .allow(audioAllowed: audioOK)
    }
  }

  public func recordStarted(
    scenarioId: String,
    initiative: InitiativeKind,
    scenarioCooldownSeconds: TimeInterval
  ) {
    let now = clockMs()
    if scenarioCooldownSeconds > 0 {
      perScenarioCooldownUntilMs[scenarioId] = now + Int64(scenarioCooldownSeconds * 1000.0)
    }
    if initiative == .autonomous {
      lastAutonomousRunAtMs = now
    }
  }

  public func canDrainSocialInboxNow() -> Bool {
    if config.initiativeLevel == .silent { return false }
    if config.suppressAutonomousWhileFocused && focusState.isBusy { return false }
    return true
  }

  public func resetCooldowns() {
    lastAutonomousRunAtMs = nil
    perScenarioCooldownUntilMs.removeAll()
  }
}
