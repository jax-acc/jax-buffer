import Foundation
import PetCore

/// Modular L4 scenario #1: Soft slow head petting (`input.pet.gentle`) -> shy reaction.
@MainActor
public final class GentlePetScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.physical.gentle_pet",
    category: "physical",
    track: .foreground,
    initiative: .userTriggered,
    priority: 62,
    cooldownSeconds: 0,
    triggers: [
      ScenarioTrigger(signalKind: PhysicalSignalKind.gentlePet),
    ]
  )

  private let holdSeconds: TimeInterval

  public init(holdSeconds: TimeInterval = 2.2) {
    self.holdSeconds = holdSeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .localUser,
      payload: ["key": .string("pet_count"), "delta": .number(1)]
    ))
    _ = context.perform(intent: "reaction.shy")
    await context.wait(seconds: holdSeconds)
  }
}

/// Modular L4 scenario #2: Motionless hover (`input.hover.static_stare`) -> deadpan stare bubble.
@MainActor
public final class StaticStareScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.physical.static_stare",
    category: "physical",
    track: .foreground,
    initiative: .userTriggered,
    priority: 55,
    cooldownSeconds: 0,
    triggers: [
      ScenarioTrigger(signalKind: PhysicalSignalKind.staticStare),
    ]
  )

  private let holdSeconds: TimeInterval

  public init(holdSeconds: TimeInterval = 2.0) {
    self.holdSeconds = holdSeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    _ = context.perform(intent: "reaction.stare")
    await context.wait(seconds: holdSeconds)
  }
}

/// Modular L4 scenario #3: Vigorous hover shake (`input.shake.hover`) -> dizzy laugh head.
@MainActor
public final class HoverShakeDizzyScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.physical.hover_shake",
    category: "physical",
    track: .foreground,
    initiative: .userTriggered,
    priority: 70,
    cooldownSeconds: 0,
    triggers: [
      ScenarioTrigger(signalKind: PhysicalSignalKind.hoverShake),
    ]
  )

  private let holdSeconds: TimeInterval

  public init(holdSeconds: TimeInterval = 2.3) {
    self.holdSeconds = holdSeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    _ = context.perform(intent: "reaction.dizzy")
    await context.wait(seconds: holdSeconds)
  }
}

/// Modular L4 reactive scenario #4: Desktop pickup (`input.pickup.start`) ->
/// stays suspended in `physical.lifted` while awaiting EITHER `input.shake.high_freq`
/// (which inspects `ContextBlackboard["buffer.bellyCount"]` and emits `HostCommand("buffer.spitOutLatest")`
/// if energy is inside!) OR `input.pickup.drop` (smooth landing recovery `physical.dropped`).
@MainActor
public final class PickupLiftAndShakeScenario: ScenarioProtocol {
  public static let spitOutHostCommand = "buffer.spitOutLatest"

  public let descriptor = ScenarioDescriptor(
    id: "builtin.physical.pickup_lift_shake",
    category: "physical",
    track: .foreground,
    initiative: .userTriggered,
    priority: 90,
    cooldownSeconds: 0,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 95),
    triggers: [
      ScenarioTrigger(signalKind: PhysicalSignalKind.pickupStart),
    ]
  )

  private let waitDropTimeoutSeconds: TimeInterval
  private let dropRecoverySeconds: TimeInterval

  public init(
    waitDropTimeoutSeconds: TimeInterval = 60.0,
    dropRecoverySeconds: TimeInterval = 0.48
  ) {
    self.waitDropTimeoutSeconds = waitDropTimeoutSeconds
    self.dropRecoverySeconds = dropRecoverySeconds
  }

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .localUser,
      payload: ["key": .string("pickups"), "delta": .number(1)]
    ))
    _ = context.perform(intent: "physical.lifted")

    // Reactive multi-step loop: remain lifted until user drops (or timeout), reacting live to mid-air shakes!
    while !Task.isCancelled {
      let next = await context.awaitSignal(timeout: waitDropTimeoutSeconds) { sig in
        sig.kind == PhysicalSignalKind.highFreqShake || sig.kind == PhysicalSignalKind.pickupDrop
      }
      guard let sig = next else { break }

      if sig.kind == PhysicalSignalKind.highFreqShake {
        let stageMode = context.blackboard.value(for: BlackboardKey.stageMode)?.stringValue ?? "window"
        let bellyCount = context.blackboard.value(for: BlackboardKey.bufferBellyCount)?.intValue ?? 0
        context.recordTrace(step: "shake.evaluate", detail: "stageMode=\(stageMode) bellyCount=\(bellyCount)")
        if stageMode == "window" {
          if bellyCount > 0 {
            context.emitHostCommand(HostCommand(
              name: Self.spitOutHostCommand,
              params: ["animateTrajectory": .bool(true)]
            ))
            _ = context.perform(intent: "physical.shakeSpit")
          } else {
            _ = context.perform(intent: "physical.shakeEmpty")
          }
        } else {
          // Desktop floating mode: playful shake only — energy spit requires window stage so user sees the energy fly into the slot!
          _ = context.perform(intent: "physical.shakeFloating")
        }
        // Keep reacting if user keeps holding & shakes again after settling back to lifted!
        continue
      }

      if sig.kind == PhysicalSignalKind.pickupDrop {
        _ = context.perform(intent: "physical.dropped")
        await context.wait(seconds: dropRecoverySeconds)
        break
      }
    }
  }
}
