import Foundation

/// Structured state-transition audit entry surfaced in the live Pet State Inspector.
public struct PetDecisionLogEntry: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let timestampMs: Int64
  public let fromIntent: String?
  public let toIntent: String
  public let reason: String
  public let routedPath: [String]
  public let segmentLabels: [String]

  public init(
    id: UUID = UUID(),
    timestampMs: Int64 = CoreClock.nowMs(),
    fromIntent: String?,
    toIntent: String,
    reason: String,
    routedPath: [String],
    segmentLabels: [String]
  ) {
    self.id = id
    self.timestampMs = timestampMs
    self.fromIntent = fromIntent
    self.toIntent = toIntent
    self.reason = reason
    self.routedPath = routedPath
    self.segmentLabels = segmentLabels
  }
}

/// Read-only projection pushed to native SwiftUI dashboards, settings, and debug inspectors.
public struct PetKernelSnapshot: Sendable, Equatable {
  public let activeFormId: String
  public let activeOutfitId: String?
  public let unlockedFormIds: Set<String>
  public let metrics: [String: Double]
  public let policyConfig: PolicyConfig
  public let focusState: FocusState
  public let activeForegroundScenarioId: String?
  public let activeAmbientScenarioId: String?
  public let pendingSocialInboxCount: Int
  public let validationIssues: [ManifestValidationIssue]
  public let diagnostics: [CoreDiagnostic]
  public let recentTraces: [ScenarioTraceEntry]
  public let currentPrimaryIntent: String?
  public let recentDecisions: [PetDecisionLogEntry]
}

/// Single authoritative Pet Brain aggregating L1~L5, `PresentationCompositor`, and the Social Port.
@MainActor
public final class PetKernel {
  public let blackboard: InMemoryContextBlackboard
  public let signalBus: SignalBus
  public let policyGate: PolicyGate
  public let stateStore: PetStateStore
  public let packRegistry: PackRegistry
  public let customActions: CustomActionRegistry
  public let compositor: PresentationCompositor
  public let director: ScenarioDirector
  public let socialInbox: any InteractionInboxStore
  public let socialTransport: any SocialTransport

  private var stages: [String: any StageAdapter] = [:]
  private var hostCommandHandlers: [UUID: any HostCommandHandler] = [:]
  private var snapshotObservers: [UUID: @MainActor (PetKernelSnapshot) -> Void] = [:]
  private var busToken: UUID?
  private var stateToken: UUID?
  private var isStarted = false
  private var lastBroadcastFormId: String = ""
  private var lastBroadcastAttachments: [String: String] = [:]
  public private(set) var recentDecisions: [PetDecisionLogEntry] = []

  public init(
    blackboard: InMemoryContextBlackboard = InMemoryContextBlackboard(),
    policyGate: PolicyGate = PolicyGate(),
    packRegistry: PackRegistry = PackRegistry(),
    statePersistence: any ProfilePersistence = InMemoryProfilePersistence(),
    customActions: CustomActionRegistry = CustomActionRegistry(),
    socialInbox: any InteractionInboxStore = InMemoryInteractionInboxStore(),
    socialTransport: any SocialTransport = LocalOfflineTransport()
  ) {
    self.blackboard = blackboard
    self.signalBus = SignalBus(blackboard: blackboard)
    self.policyGate = policyGate
    self.packRegistry = packRegistry
    self.customActions = customActions
    self.compositor = PresentationCompositor()
    self.stateStore = PetStateStore(
      persistence: statePersistence,
      progressionGraph: packRegistry.progressionGraph
    )
    self.director = ScenarioDirector(
      stateStore: stateStore,
      policyGate: policyGate,
      packRegistry: packRegistry,
      blackboard: blackboard,
      customActions: customActions
    )
    self.socialInbox = socialInbox
    self.socialTransport = socialTransport

    packRegistry.applyOutfits(stateStore.profile.selectedOutfits ?? [:])
    wireInternalBindings()
    seedPrimaryCompositorBase()
    lastBroadcastFormId = stateStore.profile.activeFormId
    lastBroadcastAttachments = stateStore.profile.equippedAttachments
  }

  public func start() {
    guard !isStarted else { return }
    isStarted = true
    stateStore.progressionGraph = packRegistry.progressionGraph
    seedPrimaryCompositorBase()
    signalBus.startAllProducers()
    socialTransport.start { [weak self] envelope in
      self?.receiveSocialEnvelope(envelope)
    }
    notifySnapshotObservers()
  }

  public func stop() {
    guard isStarted else { return }
    isStarted = false
    socialTransport.stop()
    signalBus.stopAllProducers()
    director.cancelAll()
    notifySnapshotObservers()
  }

  // MARK: Registration

  public func registerProducer(_ producer: any SignalProducer) {
    signalBus.registerProducer(producer)
  }

  public func unregisterProducer(id: String) {
    signalBus.unregisterProducer(id: id)
  }

  public func registerScenario(_ scenario: any ScenarioProtocol) {
    director.register(scenario)
  }

  public func unregisterScenario(id: String) {
    director.unregister(scenarioId: id)
  }

  public func registerScenarioLoader(_ loader: any ScenarioLoader) throws {
    try director.registerLoader(loader)
  }

  public func registerCustomAction(_ handler: any CustomActionHandler) {
    customActions.register(handler)
  }

  public func unregisterCustomAction(actionId: String) {
    customActions.unregister(actionId: actionId)
  }

  public func registerStage(_ stage: any StageAdapter) {
    stages[stage.stageId] = stage
  }

  public func unregisterStage(id: String) {
    stages.removeValue(forKey: id)
  }

  /// Replays all currently mounted actors and their composed dual-track state to a
  /// freshly activated stage (without replaying transient one-shot audio).
  public func syncActiveStage(_ stageId: String) {
    guard let stage = stages[stageId], stage.isActive else { return }
    let snapshots = compositor.composedSnapshots(equippedAttachments: stateStore.profile.equippedAttachments)
    for state in snapshots {
      if let anchor = state.anchor {
        stage.mountActor(state.actorId, initialAnchor: anchor)
      }
      stage.applyComposedState(state)
    }
  }

  /// Atomic Stage Handoff protocol (Paint-Before-Reveal / Zero Blank Frames / Zero Stale-Pose Flash):
  /// 1. Scrubs expired transition tracks (and optionally settles primary actor onto target intent)
  ///    BEFORE touching the incoming stage;
  /// 2. Syncs composed target state to the offscreen-prepared incoming stage and commits its fresh backing store;
  /// 3. Reveals the freshly painted incoming stage (`revealPreparedStage()`);
  /// 4. Invokes `onTargetCommitted` on the next main runloop display turn so the outgoing stage is
  ///    only hidden AFTER the incoming stage's fresh pixels are already on screen.
  public func performAtomicStageHandoff(
    toStageId targetStageId: String,
    clearTracksBeforeSync: Set<ScenarioTrack> = [],
    settledIntentForPrimary: String? = nil,
    onTargetCommitted: @escaping @MainActor () -> Void
  ) {
    if !clearTracksBeforeSync.isEmpty {
      compositor.clearTracksSilently(clearTracksBeforeSync)
    }
    if let settledIntent = settledIntentForPrimary {
      let formId = stateStore.profile.activeFormId
      if let resolved = packRegistry.resolvePerformance(
        intentId: settledIntent,
        forFormId: formId,
        actorId: ActorRef.primaryPet.id,
        audioAllowed: false
      ) {
        _ = compositor.apply(
          resolved,
          on: .foreground,
          equippedAttachments: stateStore.profile.equippedAttachments
        )
      }
    }

    syncActiveStage(targetStageId)
    if let targetStage = stages[targetStageId], targetStage.isActive {
      targetStage.commitVisualFrameNow()
      targetStage.revealPreparedStage()
      targetStage.awaitVisualFrameCommitted {
        onTargetCommitted()
      }
    } else {
      DispatchQueue.main.async {
        onTargetCommitted()
      }
    }
  }

  @discardableResult
  public func addHostCommandHandler(_ handler: any HostCommandHandler) -> UUID {
    let token = UUID()
    hostCommandHandlers[token] = handler
    return token
  }

  public func removeHostCommandHandler(_ token: UUID) {
    hostCommandHandlers.removeValue(forKey: token)
  }

  @discardableResult
  public func observeSnapshot(_ observer: @escaping @MainActor (PetKernelSnapshot) -> Void) -> UUID {
    let token = UUID()
    snapshotObservers[token] = observer
    observer(makeSnapshot())
    return token
  }

  public func removeSnapshotObserver(_ token: UUID) {
    snapshotObservers.removeValue(forKey: token)
  }

  // MARK: Unified Mutation & Runtime Controls

  /// Single unified entry point for applying external domain mutations (auto-evaluates progression!).
  @discardableResult
  public func applyDomainEvent(_ event: DomainEvent) -> Bool {
    let applied = stateStore.apply(event, blackboard: blackboard.snapshot(), evaluateTransitions: true)
    if applied {
      seedPrimaryCompositorBase()
      notifySnapshotObservers()
    }
    return applied
  }

  public func emitSignal(_ signal: PetSignal) {
    signalBus.emit(signal)
    notifySnapshotObservers()
  }

  public func updatePolicy(_ mutate: (inout PolicyConfig) -> Void) {
    let wasSilent = (policyGate.config.initiativeLevel == .silent)
    mutate(&policyGate.config)
    if wasSilent && policyGate.config.initiativeLevel != .silent && !policyGate.focusState.isBusy {
      director.flushDeferredSignals()
      _ = drainNextSocialEnvelopeIfAllowed()
    }
    notifySnapshotObservers()
  }

  public func updateFocusState(_ mutate: (inout FocusState) -> Void) {
    let wasBusy = policyGate.focusState.isBusy
    mutate(&policyGate.focusState)
    blackboard.set(.bool(policyGate.focusState.isBusy), for: "focus.isBusy")
    if wasBusy && !policyGate.focusState.isBusy {
      director.flushDeferredSignals()
      _ = drainNextSocialEnvelopeIfAllowed()
    }
    notifySnapshotObservers()
  }

  public func reloadPacks() {
    packRegistry.reloadAll()
    stateStore.progressionGraph = packRegistry.progressionGraph
    seedPrimaryCompositorBase()
    for stage in stages.values where stage.isActive {
      syncActiveStage(stage.stageId)
    }
    notifySnapshotObservers()
  }

  /// Rebind live tracks after a pack change and replay steady snapshots without one-shot audio or transitions.
  public func refreshPackAssets(
    previousDialogueCatalog: [String: [DialogueEntry]],
    removedPrimaryIntents: Set<String> = []
  ) {
    stateStore.progressionGraph = packRegistry.progressionGraph
    seedPrimaryCompositorBase()
    for actorId in compositor.mountedActorIds {
      func resolve(_ previous: ResolvedPerformance) -> ResolvedPerformance? {
        guard actorId != ActorRef.primaryPet.id || !removedPrimaryIntents.contains(previous.requestedIntent) else {
          return nil
        }
        return packRegistry.resolvePerformance(
          intentId: previous.requestedIntent, forFormId: previous.formId, actorId: actorId, audioAllowed: false
        )
      }
      compositor.refreshPackAssets(for: actorId, keepBubble: { previous in
        guard let key = previous.recipe.dialogueKey, let current = resolve(previous),
              key == current.recipe.dialogueKey else { return false }
        return previousDialogueCatalog[key] == packRegistry.dialogueCatalog[key]
      }, resolve: resolve)
    }
    for stage in stages.values where stage.isActive {
      syncActiveStage(stage.stageId)
    }
    notifySnapshotObservers()
  }

  @discardableResult
  public func selectAppearance(formId: String, outfitId: String? = nil) -> Bool {
    guard let base = packRegistry.baseForms[formId] else { return false }
    var payload: [String: JSONValue] = ["formId": .string(formId)]
    if let outfitId {
      guard base.outfitId == outfitId || base.outfits[outfitId] != nil else { return false }
      payload["outfitId"] = .string(outfitId)
    }
    return stateStore.apply(DomainEvent(type: DomainEventType.appearanceSelect, source: .localUser, payload: payload), evaluateTransitions: false)
  }

  @discardableResult
  public func activateForm(_ formId: String, force: Bool = false) -> Bool {
    let applied = applyDomainEvent(DomainEvent(
      type: DomainEventType.formActivate,
      source: .localUser,
      payload: ["formId": .string(formId), "force": .bool(force)]
    ))
    if applied, let composed = compositor.composedState(
      for: ActorRef.primaryPet.id,
      equippedAttachments: stateStore.profile.equippedAttachments
    ) {
      broadcastComposedState(composed)
    }
    return applied
  }

  // MARK: Social Inbox Ingestion & Low-Interruption Draining

  @discardableResult
  public func receiveSocialEnvelope(_ envelope: SocialEnvelope) -> Bool {
    guard (try? socialInbox.enqueue(envelope)) == true else { return false }
    _ = drainNextSocialEnvelopeIfAllowed()
    notifySnapshotObservers()
    return true
  }

  @discardableResult
  public func drainNextSocialEnvelopeIfAllowed() -> Bool {
    guard policyGate.canDrainSocialInboxNow(),
          let envelope = socialInbox.peekNext() else {
      return false
    }
    try? socialInbox.markConsumed(envelope.envelopeId)

    let peerEvent = DomainEvent(
      eventId: envelope.envelopeId,
      type: DomainEventType.peerInteraction,
      source: .remotePeer,
      payload: [
        "peerId": .string(envelope.sender.peerId),
        "displayName": .string(envelope.sender.displayName),
        "formId": .string(envelope.sender.petFormId),
      ],
      timestampMs: envelope.sentAtMs
    )
    _ = applyDomainEvent(peerEvent)

    var payload = envelope.params
    payload["senderPeerId"] = .string(envelope.sender.peerId)
    payload["senderDisplayName"] = .string(envelope.sender.displayName)
    payload["senderPetFormId"] = .string(envelope.sender.petFormId)

    let signal = PetSignal(
      id: envelope.envelopeId,
      kind: envelope.interactionType,
      source: .remotePeer,
      actor: ActorRef(id: "guest:\(envelope.sender.peerId)", role: .guestPet),
      targetActorId: ActorRef.primaryPet.id,
      payload: payload,
      timestampMs: envelope.sentAtMs
    )
    signalBus.emit(signal)
    notifySnapshotObservers()
    return true
  }

  /// Transitions the primary actor to a target semantic intent via `PresentationCompositor`
  /// (automatically resolving direct, reversible, or BFS multi-hop transition chains) and records
  /// a structured decision entry for the Pet State Inspector.
  @discardableResult
  public func transitionPrimaryActor(
    toIntent intentId: String,
    reason: String = "manual",
    audioAllowed: Bool = true,
    playsTransition: Bool = true
  ) -> ComposedActorState? {
    let formId = stateStore.profile.activeFormId
    let previous = compositor.composedState(
      for: ActorRef.primaryPet.id,
      equippedAttachments: stateStore.profile.equippedAttachments
    )?.pose?.resolvedIntent
    guard let resolved = packRegistry.resolvePerformance(
      intentId: intentId,
      forFormId: formId,
      actorId: ActorRef.primaryPet.id,
      audioAllowed: audioAllowed
    ) else { return nil }
    let composed = compositor.apply(
      resolved,
      on: .foreground,
      equippedAttachments: stateStore.profile.equippedAttachments,
      playsTransition: playsTransition
    )
    let entry = PetDecisionLogEntry(
      fromIntent: previous,
      toIntent: resolved.resolvedIntent,
      reason: reason,
      routedPath: composed.transition?.routedPath ?? (previous.map { [$0, resolved.resolvedIntent] } ?? [resolved.resolvedIntent]),
      segmentLabels: (composed.transition?.resolvedSegments ?? []).map(\.label).filter { !$0.isEmpty }
    )
    recentDecisions.insert(entry, at: 0)
    if recentDecisions.count > 40 {
      recentDecisions.removeLast(recentDecisions.count - 40)
    }
    broadcastComposedState(composed)
    notifySnapshotObservers()
    return composed
  }

  /// O(1) allocation-free lookup of the primary actor's active pose intent.
  public var currentPrimaryIntent: String? {
    compositor.currentPoseIntent(for: ActorRef.primaryPet.id)
  }

  public func makeSnapshot() -> PetKernelSnapshot {
    let currentPose = compositor.composedState(
      for: ActorRef.primaryPet.id,
      equippedAttachments: stateStore.profile.equippedAttachments
    )?.pose?.resolvedIntent
    return PetKernelSnapshot(
      activeFormId: stateStore.profile.activeFormId,
      activeOutfitId: packRegistry.forms[stateStore.profile.activeFormId]?.outfitId,
      unlockedFormIds: stateStore.profile.unlockedFormIds,
      metrics: stateStore.profile.metrics,
      policyConfig: policyGate.config,
      focusState: policyGate.focusState,
      activeForegroundScenarioId: director.activeScenarioId(on: .foreground),
      activeAmbientScenarioId: director.activeScenarioId(on: .ambient),
      pendingSocialInboxCount: socialInbox.pendingCount,
      validationIssues: packRegistry.validationIssues,
      diagnostics: stateStore.diagnostics,
      recentTraces: director.traces,
      currentPrimaryIntent: currentPose,
      recentDecisions: recentDecisions
    )
  }

  // MARK: Internal Wiring

  private func wireInternalBindings() {
    compositor.transitionResolver = { [weak self] formId, fromIntent, toIntent in
      self?.packRegistry.resolveTransition(from: fromIntent, to: toIntent, forFormId: formId)
    }

    busToken = signalBus.subscribe { [weak self] signal in
      self?.director.handleSignal(signal)
    }
    stateToken = stateStore.observe { [weak self] profile in
      guard let self else { return }
      let oldOutfit = self.packRegistry.forms[profile.activeFormId]?.outfitId
      self.packRegistry.applyOutfits(profile.selectedOutfits ?? [:])
      let outfitChanged = oldOutfit != self.packRegistry.forms[profile.activeFormId]?.outfitId
      let formChanged = (profile.activeFormId != self.lastBroadcastFormId)
      let attachmentsChanged = (profile.equippedAttachments != self.lastBroadcastAttachments)
      if formChanged || outfitChanged {
        self.compositor.refreshAppearance(for: ActorRef.primaryPet.id) { performance in
          self.packRegistry.resolvePerformance(intentId: performance.requestedIntent, forFormId: profile.activeFormId,
                                               actorId: performance.actorId, audioAllowed: false)
        }
      }
      if formChanged || outfitChanged || attachmentsChanged {
        self.lastBroadcastFormId = profile.activeFormId
        self.lastBroadcastAttachments = profile.equippedAttachments
        self.seedPrimaryCompositorBase()
        if let composed = self.compositor.composedState(
          for: ActorRef.primaryPet.id,
          equippedAttachments: profile.equippedAttachments
        ) {
          self.broadcastComposedState(composed)
        }
      }
      self.notifySnapshotObservers()
    }
    stateStore.onProgressionUnlocked = { [weak self] unlock in
      guard let self else { return }
      self.seedPrimaryCompositorBase()
      if let scenarioId = unlock.transition.transitionScenarioId {
        let evoSignal = PetSignal(
          kind: "progression.unlocked",
          source: .localSystem,
          actor: .primaryPet,
          payload: [
            "fromFormId": .string(unlock.transition.fromFormId),
            "toFormId": .string(unlock.transition.toFormId),
            "transitionId": .string(unlock.transition.id),
          ],
          timestampMs: unlock.appliedEvent.timestampMs
        )
        self.director.triggerScenario(id: scenarioId, trigger: evoSignal)
      }
    }

    director.onTrackPerformanceResolved = { [weak self] perf, track in
      guard let self else { return }
      let composed = self.compositor.apply(
        perf,
        on: track,
        equippedAttachments: self.stateStore.profile.equippedAttachments
      )
      self.broadcastComposedState(composed)
    }

    director.onTrackCleared = { [weak self] track, actorIds in
      guard let self else { return }
      let restored = self.compositor.clearTrack(
        track,
        for: actorIds,
        equippedAttachments: self.stateStore.profile.equippedAttachments
      )
      for state in restored {
        self.broadcastComposedState(state)
      }
    }

    director.onHostCommand = { [weak self] cmd in
      guard let self else { return }
      for handler in self.hostCommandHandlers.values {
        handler.handleHostCommand(cmd)
      }
    }

    director.onPresentChoice = { [weak self] spec, onSelect in
      guard let self else { return }
      if let activeStage = self.stages.values.first(where: { $0.isActive }) ?? self.stages.values.first {
        activeStage.presentChoice(spec, onSelect: onSelect)
      }
    }

    director.onMountActor = { [weak self] actorId, anchor in
      guard let self else { return }
      let formId = self.stateStore.profile.activeFormId
      let base = self.packRegistry.resolvePerformance(
        intentId: self.packRegistry.forms[formId]?.defaultIntentId ?? "idle.base",
        forFormId: formId,
        actorId: actorId,
        audioAllowed: false
      )
      self.compositor.mountActor(actorId, formId: formId, anchor: anchor, baseDefault: base)
      for stage in self.stages.values where stage.isActive {
        stage.mountActor(actorId, initialAnchor: anchor)
      }
    }

    director.onUnmountActor = { [weak self] actorId in
      guard let self else { return }
      self.compositor.unmountActor(actorId)
      for stage in self.stages.values {
        stage.unmountActor(actorId)
      }
    }
  }

  private func seedPrimaryCompositorBase() {
    let formId = stateStore.profile.activeFormId
    let defaultIntent = packRegistry.forms[formId]?.defaultIntentId ?? "idle.base"
    if let resolved = packRegistry.resolvePerformance(
      intentId: defaultIntent,
      forFormId: formId,
      actorId: ActorRef.primaryPet.id,
      audioAllowed: false
    ) {
      compositor.setBaseDefault(resolved, for: ActorRef.primaryPet.id)
    }
  }

  private func broadcastComposedState(_ state: ComposedActorState) {
    for stage in stages.values where stage.isActive {
      stage.applyComposedState(state)
    }
  }

  private func notifySnapshotObservers() {
    let snap = makeSnapshot()
    for observer in snapshotObservers.values {
      observer(snap)
    }
  }
}
