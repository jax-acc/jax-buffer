import Foundation
import PetCore

/// L3 Growth Ledger Scenario: Converts `buffer.item.swallowed` domain signals into
/// persistent L3 `energy_fed` metrics via the unified `PetStateStore.apply` pipeline,
/// automatically triggering `ProgressionGraph` evaluation without overriding visuals.
@MainActor
public final class FeedGrowthLedgerScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.progression.feed_ledger",
    category: "progression",
    track: .foreground,
    initiative: .system,
    priority: 15,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 20),
    triggers: [
      ScenarioTrigger(signalKind: "buffer.item.swallowed", allowedSources: [.bufferDomain]),
    ]
  )

  public init() {}

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    let count = max(1.0, trigger.payload["count"]?.doubleValue ?? 1.0)
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .bufferDomain,
      payload: ["key": .string("energy_fed"), "delta": .number(count)]
    ))
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .capabilityModule,
      payload: ["key": .string("growth_xp"), "delta": .number(count * 5.0)]
    ))
    context.recordTrace(step: "ledger.energy_fed", detail: "+\(Int(count)) (+\(Int(count * 5)) XP)")
  }
}

/// Unified L3 Growth XP Ledger Scenario: allows ANY capability module (Reminders, Mini-Games,
/// Core Pet Snacks, Future Plugins) to reward standard `growth_xp` + optional module counters
/// via `capability.growth.award` signals without touching ProgressionGraph internals!
@MainActor
public final class CapabilityGrowthLedgerScenario: ScenarioProtocol {
  public static let scenarioId = "builtin.progression.capability_growth"
  public static let signalKind = "capability.growth.award"

  public let descriptor = ScenarioDescriptor(
    id: CapabilityGrowthLedgerScenario.scenarioId,
    category: "progression",
    track: .foreground,
    initiative: .system,
    priority: 16,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 22),
    triggers: [
      ScenarioTrigger(signalKind: CapabilityGrowthLedgerScenario.signalKind),
    ]
  )

  public init() {}

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    let xp = max(1.0, trigger.payload["xp"]?.doubleValue ?? 5.0)
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .capabilityModule,
      payload: ["key": .string("growth_xp"), "delta": .number(xp)]
    ))
    if let secondaryKey = trigger.payload["metricKey"]?.stringValue, !secondaryKey.isEmpty {
      let delta = max(1.0, trigger.payload["metricDelta"]?.doubleValue ?? 1.0)
      _ = context.mutateState(DomainEvent(
        type: DomainEventType.metricAdd,
        source: .capabilityModule,
        payload: ["key": .string(secondaryKey), "delta": .number(delta)]
      ))
    }
    context.recordTrace(step: "ledger.growth_xp", detail: "+\(Int(xp)) XP")
  }
}

/// L3/L4 Data-Driven Evolution Celebration Scenario:
/// Triggered directly by `PetKernel.stateStore.onProgressionUnlocked` via
/// `ProgressionTransition.transitionScenarioId` ("builtin.progression.evolve_celebrate").
/// Grants & equips the unlocked form's signature accessory and performs `progression.evolved`
/// (which gracefully degrades via `fallbackIntents` on forms without custom evolution poses).
@MainActor
public final class FormEvolutionCelebrationScenario: ScenarioProtocol {
  public static let scenarioId = "builtin.progression.evolve_celebrate"

  public let descriptor = ScenarioDescriptor(
    id: FormEvolutionCelebrationScenario.scenarioId,
    category: "progression",
    track: .foreground,
    initiative: .system,
    priority: 92,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 96),
    triggers: []
  )

  private let celebrationHoldSeconds: TimeInterval

  public init(celebrationHoldSeconds: TimeInterval = 2.6) {
    self.celebrationHoldSeconds = celebrationHoldSeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    let toFormId = trigger.payload["toFormId"]?.stringValue ?? context.profile.activeFormId
    context.recordTrace(step: "progression.evolve", detail: "toFormId=\(toFormId)")

    _ = context.perform(
      intent: "progression.evolved",
      formIdOverride: toFormId,
      variables: ["form": .string(toFormId)]
    )
    await context.wait(seconds: celebrationHoldSeconds)
  }
}
