import Foundation

public enum RaceOutcome<A: Sendable, B: Sendable>: Sendable {
  case first(A)
  case second(B)
}

/// High-level choreography context handed to every running scenario.
@MainActor
public final class ScenarioContext {
  public let runId: UUID
  public let scenarioId: String
  public let track: ScenarioTrack
  public let audioAllowed: Bool

  internal private(set) var touchedActorIds: Set<String> = [ActorRef.primaryPet.id]
  private weak var director: ScenarioDirector?
  private var localVars: [String: JSONValue] = [:]

  internal init(
    runId: UUID,
    scenarioId: String,
    track: ScenarioTrack,
    audioAllowed: Bool,
    director: ScenarioDirector
  ) {
    self.runId = runId
    self.scenarioId = scenarioId
    self.track = track
    self.audioAllowed = audioAllowed
    self.director = director
  }

  public var profile: PetProfile {
    director?.stateStore.profile ?? PetProfile()
  }

  public var blackboard: any ContextBlackboard {
    director?.blackboard ?? InMemoryContextBlackboard()
  }

  public func setLocal(_ value: JSONValue?, for key: String) {
    localVars[key] = value
  }

  public func localValue(for key: String) -> JSONValue? {
    localVars[key]
  }

  public func recordTrace(step: String, detail: String = "") {
    director?.appendTrace(ScenarioTraceEntry(
      scenarioId: scenarioId,
      runId: runId,
      step: step,
      detail: detail
    ))
  }

  @discardableResult
  public func perform(
    intent: String,
    fallbackIntent: String? = nil,
    actorId: String = ActorRef.primaryPet.id,
    formIdOverride: String? = nil,
    variables: [String: JSONValue] = [:]
  ) -> ResolvedPerformance? {
    touchedActorIds.insert(actorId)
    recordTrace(step: "perform", detail: "\(track.rawValue):\(actorId):\(intent)")
    return director?.dispatchPerformance(
      intentId: director?.packRegistry.preferredIntent(intent, fallback: fallbackIntent, formId: formIdOverride ?? profile.activeFormId) ?? intent,
      track: track,
      actorId: actorId,
      formIdOverride: formIdOverride,
      variables: variables,
      audioAllowed: audioAllowed
    )
  }

  public func wait(seconds: TimeInterval) async {
    guard seconds > 0 else { return }
    recordTrace(step: "wait", detail: String(format: "%.3fs", seconds))
    let ns = UInt64(max(0, seconds) * 1_000_000_000)
    try? await Task.sleep(nanoseconds: ns)
  }

  /// Suspends until a matching signal arrives or timeout elapses (returns `nil` on timeout/cancellation).
  public func awaitSignal(
    timeout: TimeInterval,
    matching predicate: @escaping @Sendable (PetSignal) -> Bool
  ) async -> PetSignal? {
    guard let director else { return nil }
    recordTrace(step: "awaitSignal", detail: String(format: "timeout=%.3fs", timeout))
    let signal = await director.awaitSignal(runId: runId, timeout: timeout, matching: predicate)
    recordTrace(step: "awaitSignal.done", detail: signal?.kind ?? "timeout_or_cancelled")
    return signal
  }

  /// Presents a lightweight interactive choice prompt on the active stage and waits for selection.
  public func presentChoice(
    _ spec: ChoicePromptSpec,
    timeout: TimeInterval
  ) async -> String? {
    guard let director else { return nil }
    recordTrace(step: "choicePrompt", detail: spec.title)
    let optionId = await director.awaitChoice(runId: runId, spec: spec, timeout: timeout)
    recordTrace(step: "choicePrompt.done", detail: optionId ?? "timeout_or_cancelled")
    return optionId
  }

  /// Runs two async choreography branches concurrently and cancels the loser as soon as one finishes.
  public func race<A: Sendable, B: Sendable>(
    _ first: @escaping @MainActor () async -> A,
    _ second: @escaping @MainActor () async -> B
  ) async -> RaceOutcome<A, B>? {
    recordTrace(step: "race.start", detail: "")
    let t1 = Task { @MainActor in await first() }
    let t2 = Task { @MainActor in await second() }

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let gate = OnceGate()
        Task { @MainActor in
          let value = await t1.value
          if gate.claim() {
            t2.cancel()
            continuation.resume(returning: .first(value))
          }
        }
        Task { @MainActor in
          let value = await t2.value
          if gate.claim() {
            t1.cancel()
            continuation.resume(returning: .second(value))
          }
        }
      }
    } onCancel: {
      t1.cancel()
      t2.cancel()
    }
  }

  @discardableResult
  public func mutateState(_ event: DomainEvent) -> Bool {
    recordTrace(step: "mutateState", detail: event.type)
    return director?.applyDomainEvent(event) ?? false
  }

  public func emitHostCommand(_ command: HostCommand) {
    recordTrace(step: "emitCommand", detail: command.name)
    director?.emitHostCommand(command)
  }

  public func mountGuestActor(_ actorId: String, anchor: AnchorTarget) {
    touchedActorIds.insert(actorId)
    recordTrace(step: "mountActor", detail: actorId)
    director?.mountActor(actorId, anchor: anchor)
  }

  public func unmountGuestActor(_ actorId: String) {
    recordTrace(step: "unmountActor", detail: actorId)
    director?.unmountActor(actorId)
  }

  public func callSubScenario(id: String, trigger: PetSignal) async {
    recordTrace(step: "callSubScenario", detail: id)
    await director?.executeSubScenario(id: id, parentContext: self, trigger: trigger)
  }

  @discardableResult
  public func runCustomAction(id: String, params: [String: JSONValue] = [:]) async throws -> Bool {
    recordTrace(step: "customAction", detail: id)
    return try await director?.executeCustomAction(id: id, params: params, context: self) ?? false
  }
}

internal final class OnceGate: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  func claim() -> Bool {
    lock.lock(); defer { lock.unlock() }
    if claimed { return false }
    claimed = true
    return true
  }
}
