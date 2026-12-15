import Foundation

/// Dual-track (`ambient` + `foreground`) reactive choreography engine (L4).
/// Enforces L2 policy, TTL + deduplicated deferred signals, emergency preemption
/// bypass over low-priority waiters, and lossless track cleanup via `PresentationCompositor`.
@MainActor
public final class ScenarioDirector {
  public static let defaultDeferredTTLMs: Int64 = 300_000 // 5 minutes

  public let stateStore: PetStateStore
  public let policyGate: PolicyGate
  public let packRegistry: PackRegistry
  public let blackboard: any ContextBlackboard
  public let customActions: CustomActionRegistry

  public var onTrackPerformanceResolved: (@MainActor (ResolvedPerformance, ScenarioTrack) -> Void)?
  public var onTrackCleared: (@MainActor (ScenarioTrack, Set<String>) -> Void)?
  public var onHostCommand: (@MainActor (HostCommand) -> Void)?
  public var onPresentChoice: (@MainActor (ChoicePromptSpec, @escaping @MainActor (String) -> Void) -> Void)?
  public var onMountActor: (@MainActor (String, AnchorTarget) -> Void)?
  public var onUnmountActor: (@MainActor (String) -> Void)?

  private var scenarios: [String: any ScenarioProtocol] = [:]
  private var loaders: [String: any ScenarioLoader] = [:]
  private var runningByTrack: [ScenarioTrack: RunningSlot] = [:]
  private var signalWaiters: [UUID: SignalWaiter] = [:]
  private var choiceWaiters: [UUID: ChoiceWaiter] = [:]
  private var deferredQueue: [DeferredSignalEntry] = []

  public private(set) var traces: [ScenarioTraceEntry] = []
  private let maxTraceCount = 200

  private struct RunningSlot {
    let runId: UUID
    let scenario: any ScenarioProtocol
    let context: ScenarioContext
    let task: Task<Void, Never>
  }

  private struct SignalWaiter {
    let runId: UUID
    let predicate: @Sendable (PetSignal) -> Bool
    let resolve: (PetSignal?) -> Void
  }

  private struct ChoiceWaiter {
    let runId: UUID
    let promptId: UUID
    let resolve: (String?) -> Void
  }

  private struct DeferredSignalEntry {
    let signal: PetSignal
    let dedupeKey: String
    let expiresAtMs: Int64
  }

  public init(
    stateStore: PetStateStore,
    policyGate: PolicyGate,
    packRegistry: PackRegistry,
    blackboard: any ContextBlackboard,
    customActions: CustomActionRegistry = CustomActionRegistry()
  ) {
    self.stateStore = stateStore
    self.policyGate = policyGate
    self.packRegistry = packRegistry
    self.blackboard = blackboard
    self.customActions = customActions
  }

  public func register(_ scenario: any ScenarioProtocol) {
    scenarios[scenario.descriptor.id] = scenario
  }

  public func unregister(scenarioId: String) {
    scenarios.removeValue(forKey: scenarioId)
    cancelScenario(id: scenarioId)
  }

  /// Immediately cancels a currently running scenario by ID on either track and clears its compositor contribution.
  public func cancelScenario(id scenarioId: String) {
    for track in [ScenarioTrack.foreground, ScenarioTrack.ambient] {
      if let slot = runningByTrack[track], slot.scenario.descriptor.id == scenarioId {
        runningByTrack.removeValue(forKey: track)
        slot.task.cancel()
        cancelWaiters(forRunId: slot.runId)
        onTrackCleared?(track, slot.context.touchedActorIds)
      }
    }
    deferredQueue.removeAll { $0.dedupeKey.hasPrefix("\(scenarioId):") }
  }

  public func registerLoader(_ loader: any ScenarioLoader) throws {
    loaders[loader.loaderId] = loader
    for scenario in try loader.loadScenarios() {
      register(scenario)
    }
  }

  public func activeScenarioId(on track: ScenarioTrack) -> String? {
    runningByTrack[track]?.scenario.descriptor.id
  }

  public var deferredSignalCount: Int {
    pruneExpiredDeferredSignals()
    return deferredQueue.count
  }

  public func handleSignal(_ signal: PetSignal) {
    // 1. Emergency preempt signals bypass low-priority awaiting waiters!
    if !signal.isEmergencyPreempt {
      let matchingWaiterIds = signalWaiters.compactMap { id, waiter in
        waiter.predicate(signal) ? id : nil
      }
      if !matchingWaiterIds.isEmpty {
        for id in matchingWaiterIds {
          if let waiter = signalWaiters.removeValue(forKey: id) {
            waiter.resolve(signal)
          }
        }
        return
      }
    }

    // 2. Match registered scenario triggers ordered by descending priority.
    let profile = stateStore.profile
    let bb = blackboard.snapshot()
    let candidates = scenarios.values
      .filter { scenario in
        scenario.descriptor.triggers.contains { $0.matches(signal: signal, profile: profile, blackboard: bb) }
      }
      .sorted { $0.descriptor.priority > $1.descriptor.priority }

    guard let winner = candidates.first else { return }
    tryStart(scenario: winner, trigger: signal)
  }

  /// Directly starts a registered scenario by ID (e.g. progression evolution storyline).
  public func triggerScenario(id: String, trigger: PetSignal) {
    guard let scenario = scenarios[id] else { return }
    tryStart(scenario: scenario, trigger: trigger)
  }

  /// Flushes non-expired, deduplicated deferred signals once focus/busy protection clears.
  public func flushDeferredSignals() {
    pruneExpiredDeferredSignals()
    guard !deferredQueue.isEmpty else { return }
    let ready = deferredQueue.map(\.signal)
    deferredQueue.removeAll()
    for signal in ready {
      handleSignal(signal)
    }
  }

  public func cancelAll() {
    for track in [ScenarioTrack.foreground, ScenarioTrack.ambient] {
      if let slot = runningByTrack.removeValue(forKey: track) {
        slot.task.cancel()
        cancelWaiters(forRunId: slot.runId)
        onTrackCleared?(track, slot.context.touchedActorIds)
      }
    }
  }

  private func tryStart(scenario: any ScenarioProtocol, trigger: PetSignal) {
    let desc = scenario.descriptor
    let policyDecision = policyGate.evaluate(
      scenarioId: desc.id,
      category: desc.category,
      initiative: desc.initiative,
      scenarioCooldownSeconds: desc.cooldownSeconds
    )

    let audioAllowed: Bool
    switch policyDecision {
    case .allow(let audio):
      audioAllowed = audio
    case .deferUntilIdle(let reason):
      appendTrace(ScenarioTraceEntry(scenarioId: desc.id, runId: UUID(), step: "deferred", detail: reason))
      enqueueDeferred(signal: trigger, scenarioId: desc.id)
      return
    case .deny(let reason):
      appendTrace(ScenarioTraceEntry(scenarioId: desc.id, runId: UUID(), step: "denied", detail: reason))
      return
    }

    // Enforce preemption policy on target track.
    var preemptedSlot: RunningSlot?
    if let current = runningByTrack[desc.track] {
      let curPolicy = current.scenario.descriptor.preemption
      if curPolicy.mode == .nonInterruptible && !trigger.isEmergencyPreempt {
        appendTrace(ScenarioTraceEntry(
          scenarioId: desc.id,
          runId: UUID(),
          step: "blocked_non_interruptible",
          detail: "by \(current.scenario.descriptor.id)"
        ))
        return
      }
      if !trigger.isEmergencyPreempt &&
         desc.priority < curPolicy.minInterruptPriority &&
         desc.priority <= current.scenario.descriptor.priority {
        appendTrace(ScenarioTraceEntry(
          scenarioId: desc.id,
          runId: UUID(),
          step: "blocked_priority",
          detail: "\(desc.priority) < \(curPolicy.minInterruptPriority)"
        ))
        return
      }
      preemptedSlot = runningByTrack.removeValue(forKey: desc.track)
      if let old = preemptedSlot {
        old.task.cancel()
        cancelWaiters(forRunId: old.runId)
      }
    }

    policyGate.recordStarted(
      scenarioId: desc.id,
      initiative: desc.initiative,
      scenarioCooldownSeconds: desc.cooldownSeconds
    )

    let runId = UUID()
    let context = ScenarioContext(
      runId: runId,
      scenarioId: desc.id,
      track: desc.track,
      audioAllowed: audioAllowed,
      director: self
    )

    let task = Task { @MainActor [weak self] in
      if let old = preemptedSlot {
        await old.task.value
      }
      guard let self, !Task.isCancelled else { return }
      self.appendTrace(ScenarioTraceEntry(scenarioId: desc.id, runId: runId, step: "start", detail: trigger.kind))
      await scenario.execute(context: context, trigger: trigger)
      await scenario.cleanup(context: context)
      self.cancelWaiters(forRunId: runId)
      self.appendTrace(ScenarioTraceEntry(
        scenarioId: desc.id,
        runId: runId,
        step: Task.isCancelled ? "cancelled_cleaned" : "completed",
        detail: ""
      ))
      if self.runningByTrack[desc.track]?.runId == runId {
        self.runningByTrack.removeValue(forKey: desc.track)
        // Release this track's layers so any underlying track (e.g. ambient) re-surfaces cleanly!
        self.onTrackCleared?(desc.track, context.touchedActorIds)
      }
    }

    runningByTrack[desc.track] = RunningSlot(runId: runId, scenario: scenario, context: context, task: task)
  }

  private func enqueueDeferred(signal: PetSignal, scenarioId: String) {
    pruneExpiredDeferredSignals()
    let now = policyGate.nowMs
    let ttl = signal.ttlMs ?? Self.defaultDeferredTTLMs
    guard ttl > 0 else { return }
    let key = signal.dedupeKey ?? "\(scenarioId)::\(signal.kind)"
    let entry = DeferredSignalEntry(signal: signal, dedupeKey: key, expiresAtMs: now + ttl)

    if let idx = deferredQueue.firstIndex(where: { $0.dedupeKey == key }) {
      deferredQueue[idx] = entry
    } else {
      if deferredQueue.count >= 32 {
        deferredQueue.removeFirst()
      }
      deferredQueue.append(entry)
    }
  }

  private func pruneExpiredDeferredSignals() {
    let now = policyGate.nowMs
    deferredQueue.removeAll { $0.expiresAtMs <= now }
  }

  // MARK: Internal hooks invoked by ScenarioContext

  internal func appendTrace(_ entry: ScenarioTraceEntry) {
    traces.append(entry)
    if traces.count > maxTraceCount {
      traces.removeFirst(traces.count - maxTraceCount)
    }
  }

  internal func dispatchPerformance(
    intentId: String,
    track: ScenarioTrack,
    actorId: String,
    formIdOverride: String?,
    variables: [String: JSONValue],
    audioAllowed: Bool
  ) -> ResolvedPerformance? {
    let targetForm = formIdOverride ?? stateStore.profile.activeFormId
    guard let resolved = packRegistry.resolvePerformance(
      intentId: intentId,
      forFormId: targetForm,
      actorId: actorId,
      variables: variables,
      audioAllowed: audioAllowed
    ) else {
      return nil
    }
    onTrackPerformanceResolved?(resolved, track)
    return resolved
  }

  internal func applyDomainEvent(_ event: DomainEvent) -> Bool {
    // Progression evaluation is unified inside PetStateStore.apply + onProgressionUnlocked!
    stateStore.apply(event, blackboard: blackboard.snapshot(), evaluateTransitions: true)
  }

  internal func emitHostCommand(_ command: HostCommand) {
    onHostCommand?(command)
  }

  internal func mountActor(_ actorId: String, anchor: AnchorTarget) {
    onMountActor?(actorId, anchor)
  }

  internal func unmountActor(_ actorId: String) {
    onUnmountActor?(actorId)
  }

  internal func executeSubScenario(id: String, parentContext: ScenarioContext, trigger: PetSignal) async {
    guard let sub = scenarios[id] else { return }
    await sub.execute(context: parentContext, trigger: trigger)
  }

  internal func executeCustomAction(id: String, params: [String: JSONValue], context: ScenarioContext) async throws -> Bool {
    guard let handler = customActions.handler(for: id) else { return false }
    try await handler.perform(params: params, context: context)
    return true
  }

  internal func awaitSignal(
    runId: UUID,
    timeout: TimeInterval,
    matching predicate: @escaping @Sendable (PetSignal) -> Bool
  ) async -> PetSignal? {
    let waiterId = UUID()
    let gate = OnceGate()
    let timeoutTaskBox = TaskBox()

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let finish: @MainActor (PetSignal?) -> Void = { [weak self] signal in
          guard gate.claim() else { return }
          self?.signalWaiters.removeValue(forKey: waiterId)
          timeoutTaskBox.cancel()
          continuation.resume(returning: signal)
        }

        signalWaiters[waiterId] = SignalWaiter(runId: runId, predicate: predicate, resolve: finish)

        if timeout > 0 {
          let ns = UInt64(timeout * 1_000_000_000)
          timeoutTaskBox.set(Task { @MainActor in
            try? await Task.sleep(nanoseconds: ns)
            finish(nil)
          })
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        if let waiter = self?.signalWaiters.removeValue(forKey: waiterId) {
          waiter.resolve(nil)
        }
        timeoutTaskBox.cancel()
      }
    }
  }

  internal func awaitChoice(
    runId: UUID,
    spec: ChoicePromptSpec,
    timeout: TimeInterval
  ) async -> String? {
    let waiterId = UUID()
    let gate = OnceGate()
    let timeoutTaskBox = TaskBox()

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let finish: @MainActor (String?) -> Void = { [weak self] choice in
          guard gate.claim() else { return }
          self?.choiceWaiters.removeValue(forKey: waiterId)
          timeoutTaskBox.cancel()
          continuation.resume(returning: choice)
        }

        choiceWaiters[waiterId] = ChoiceWaiter(runId: runId, promptId: spec.promptId, resolve: finish)
        onPresentChoice?(spec) { selectedOptionId in
          finish(selectedOptionId)
        }

        if timeout > 0 {
          let ns = UInt64(timeout * 1_000_000_000)
          timeoutTaskBox.set(Task { @MainActor in
            try? await Task.sleep(nanoseconds: ns)
            finish(nil)
          })
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        if let waiter = self?.choiceWaiters.removeValue(forKey: waiterId) {
          waiter.resolve(nil)
        }
        timeoutTaskBox.cancel()
      }
    }
  }

  private func cancelWaiters(forRunId runId: UUID) {
    let sIds = signalWaiters.compactMap { $0.value.runId == runId ? $0.key : nil }
    for id in sIds {
      if let waiter = signalWaiters.removeValue(forKey: id) {
        waiter.resolve(nil)
      }
    }
    let cIds = choiceWaiters.compactMap { $0.value.runId == runId ? $0.key : nil }
    for id in cIds {
      if let waiter = choiceWaiters.removeValue(forKey: id) {
        waiter.resolve(nil)
      }
    }
  }
}

private final class TaskBox: @unchecked Sendable {
  private let lock = NSLock()
  private var task: Task<Void, Never>?

  func set(_ task: Task<Void, Never>) {
    lock.lock(); defer { lock.unlock() }
    self.task = task
  }

  func cancel() {
    lock.lock()
    let current = task
    task = nil
    lock.unlock()
    current?.cancel()
  }
}
