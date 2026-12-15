import PetCore

enum PetExperience: String, CaseIterable {
  case idle = "idle.base", walk = "patrol.walk", focus = "ambient.coding", wave = "social.wave"
  case water = "reminder.water", stretch = "reminder.stretch", eyes = "reminder.eyes"
  case sleep = "rest.sleep", jump = "progression.evolved", lifted = "gesture.lifted"

  var label: String {
    switch self {
    case .idle: "待机活眼"
    case .walk: "侧身巡逻"
    case .focus: "专注陪写"
    case .wave: "开心招手"
    case .water: "喝水提醒"
    case .stretch: "久坐伸展"
    case .eyes: "护眼远眺"
    case .sleep: "哈欠入睡"
    case .jump: "开心蹦跳"
    case .lifted: "恐高拎起"
    }
  }

  var signal: PetSignal {
    PetSignal(kind: "input.experience", source: .localUser, payload: ["action": .string(rawValue)])
  }

  var fallback: String? {
    switch self {
    case .wave, .jump: "reaction.tap"
    case .walk: "parasite.sidePeek"
    case .sleep: "parasite.modeNap"
    case .lifted: "physical.lifted"
    case .eyes: "social.wave"
    default: nil
    }
  }

  var reminder: ReminderCategoryKind? {
    switch self {
    case .water: .water
    case .stretch: .stretch
    case .eyes: .eyes
    default: nil
    }
  }
}

@MainActor
final class PetExperienceScenario: ScenarioProtocol {
  static let scenarioId = "builtin.experience"
  let descriptor = ScenarioDescriptor(id: scenarioId, category: "experience", track: .foreground,
    initiative: .userTriggered, priority: 95, cooldownSeconds: 0,
    triggers: [ScenarioTrigger(signalKind: "input.experience", allowedSources: [.localUser])])
  private let module: WellnessReminderCapabilityModule

  init(module: WellnessReminderCapabilityModule) { self.module = module }

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    guard let action = trigger.payload["action"]?.stringValue.flatMap(PetExperience.init) else { return }
    if let kind = action.reminder {
      await module.presentExperience(kind, context: context)
    } else if action == .idle {
      context.perform(intent: "idle.base")
    } else {
      context.perform(intent: action.rawValue, fallbackIntent: action.fallback)
      let hold: Double
      switch action {
      case .walk: hold = 5.5
      case .sleep: hold = 8.5
      case .focus: hold = 6.0
      case .lifted: hold = 4.5
      case .wave: hold = 1.6
      case .jump: hold = 1.4
      default: hold = 3.0
      }
      await context.wait(seconds: hold)
      if action == .lifted {
        _ = context.perform(intent: "physical.dropped", fallbackIntent: "idle.base")
        await context.wait(seconds: 0.45)
      }
    }
  }
}
