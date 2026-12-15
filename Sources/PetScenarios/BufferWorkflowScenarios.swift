import Foundation
import PetCore

/// Scene 5 decoupled Buffer -> PetCore reaction scenario:
/// Whenever a card (text + multimodal attachments) is delivered to an external app,
/// `BufferPetBridge` emits `buffer.item.delivered`. This scenario records the `deliveries`
/// progression metric and performs a brisk celebratory feedback without touching `BufferDomain`.
@MainActor
public final class BufferDeliveryCelebrationScenario: ScenarioProtocol {
  public let descriptor = ScenarioDescriptor(
    id: "builtin.buffer.delivery_celebration",
    category: "buffer_workflow",
    track: .foreground,
    initiative: .userTriggered,
    priority: 72,
    cooldownSeconds: 0.4,
    triggers: [
      ScenarioTrigger(signalKind: "buffer.item.delivered"),
    ]
  )

  public init() {}

  public func execute(context: ScenarioContext, trigger: PetSignal) async {
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .bufferDomain,
      payload: ["key": .string("deliveries"), "delta": .number(1)]
    ))
    let total = Int(context.profile.metrics["deliveries"] ?? 1)
    _ = context.perform(
      intent: "reaction.delivered",
      variables: ["count": .number(Double(total))]
    )
    await context.wait(seconds: 1.1)
  }
}
