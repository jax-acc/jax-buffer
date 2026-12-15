import Foundation
import PetCore

/// L4 Ambient Track Scenario #1: Activates a calm focus companion pose (`ambient.coding`)
/// whenever the user is working in an IDE or terminal. Lives purely on `.ambient` track so
/// any `.foreground` user interaction (tap, gentle pet, pickup, autonomous bubble) overlays cleanly
/// and automatically restores `ambient.coding` on completion!
@MainActor
public final class CodingCompanionAmbientScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.ambient.coding_companion",
    category: "scene_ambient",
    track: .ambient,
    initiative: .system,
    priority: 25,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 20),
    triggers: [
      ScenarioTrigger(
        signalKind: SceneSignalKind.appContextChanged,
        guardPredicate: .blackboard(
          key: BlackboardKey.frontmostAppCategory,
          op: .eq,
          value: .string(AppContextCategory.coding.rawValue)
        )
      ),
    ]
  )

  private let holdSeconds: TimeInterval

  public init(holdSeconds: TimeInterval = 86_400) {
    self.holdSeconds = holdSeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    context.recordTrace(step: "ambient.coding.enter", detail: trigger.payload["appName"]?.stringValue ?? "")
    _ = context.perform(intent: "ambient.coding")
    await context.wait(seconds: holdSeconds)
  }

  public func cleanup(context: ScenarioContext) async {
    context.recordTrace(step: "ambient.coding.exit", detail: "")
  }
}

/// L4 Ambient Track Scenario #2: Enters silent unobtrusive zen pose during meetings / fullscreen media.
@MainActor
public final class MeetingQuietAmbientScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.ambient.meeting_quiet",
    category: "scene_ambient",
    track: .ambient,
    initiative: .system,
    priority: 30,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 20),
    triggers: [
      ScenarioTrigger(
        signalKind: SceneSignalKind.appContextChanged,
        guardPredicate: .blackboard(
          key: BlackboardKey.frontmostAppCategory,
          op: .eq,
          value: .string(AppContextCategory.meeting.rawValue)
        )
      ),
    ]
  )

  private let holdSeconds: TimeInterval

  public init(holdSeconds: TimeInterval = 86_400) {
    self.holdSeconds = holdSeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    context.recordTrace(step: "ambient.meeting.enter", detail: trigger.payload["appName"]?.stringValue ?? "")
    _ = context.perform(intent: "ambient.meetingQuiet")
    await context.wait(seconds: holdSeconds)
  }

  public func cleanup(context: ScenarioContext) async {
    context.recordTrace(step: "ambient.meeting.exit", detail: "")
  }
}

/// L4 Ambient Track Scenario #3: Cleanly releases any active ambient accompaniment track
/// when returning to general/writing apps so `PresentationCompositor` restores `idle.base` (live eyes).
@MainActor
public final class NeutralAmbientReturnScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.ambient.neutral_return",
    category: "scene_ambient",
    track: .ambient,
    initiative: .system,
    priority: 25,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 20),
    triggers: [
      ScenarioTrigger(
        signalKind: SceneSignalKind.appContextChanged,
        guardPredicate: .blackboard(
          key: BlackboardKey.frontmostAppCategory,
          op: .eq,
          value: .string(AppContextCategory.general.rawValue)
        )
      ),
      ScenarioTrigger(
        signalKind: SceneSignalKind.appContextChanged,
        guardPredicate: .blackboard(
          key: BlackboardKey.frontmostAppCategory,
          op: .eq,
          value: .string(AppContextCategory.writing.rawValue)
        )
      ),
    ]
  )

  public init() {}

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    // Completing immediately instructs ScenarioDirector to clear the `.ambient` track cleanly
    // so PresentationCompositor restores `idle.base` with live cursor-tracking eyes!
    context.recordTrace(step: "ambient.neutral.clear", detail: trigger.payload["category"]?.stringValue ?? "")
  }
}

/// L4 Autonomous Foreground Scenario: Low-disturbance periodic gentle whisper (`channels: ["bubble"]` only!).
/// Strictly governed by L2 `PolicyGate`:
/// - Denied in `.silent` mode
/// - Coalesced into TTL + `dedupeKey` deferred queue while `focusState.isBusy` (meetings / fullscreen / typing)
/// - Overlays ONLY the bubble channel so any active `.ambient` pose stays intact underneath!
@MainActor
public final class AutonomousCompanionCheckInScenario: ScenarioProtocol {
  public let descriptor: ScenarioDescriptor

  private let bubbleHoldSeconds: TimeInterval

  public init(cooldownSeconds: TimeInterval = 60, bubbleHoldSeconds: TimeInterval = 3.2) {
    self.bubbleHoldSeconds = bubbleHoldSeconds
    self.descriptor = ScenarioDescriptor(
      id: "builtin.autonomous.companion_checkin",
      category: "autonomous_companion",
      track: .foreground,
      initiative: .autonomous,
      priority: 35,
      cooldownSeconds: cooldownSeconds,
      preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 40),
      triggers: [
        ScenarioTrigger(signalKind: SceneSignalKind.autonomousCheckIn),
      ]
    )
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    let appName = context.blackboard.value(for: BlackboardKey.frontmostAppName)?.stringValue ?? ""
    let canvasCount = context.blackboard.value(for: BlackboardKey.bufferCanvasCount)?.intValue ?? 0
    context.recordTrace(step: "autonomous.checkin.show", detail: "app=\(appName) canvas=\(canvasCount)")
    let vars: [String: JSONValue] = [
      "app": .string(appName.isEmpty ? "桌面" : appName),
      "count": .number(Double(canvasCount)),
    ]
    _ = context.perform(intent: "autonomous.checkin", variables: vars)
    await context.wait(seconds: bubbleHoldSeconds)
  }
}
