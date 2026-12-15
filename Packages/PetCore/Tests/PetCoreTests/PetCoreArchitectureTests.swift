import Foundation
import XCTest
@testable import PetCore

// MARK: - Test Doubles

@MainActor
private final class MockStageAdapter: StageAdapter {
  let stageId: String
  var isActive: Bool = true
  var mountedActors: [String: AnchorTarget] = [:]
  var composedStates: [ComposedActorState] = []
  var commitCount: Int = 0
  var revealCount: Int = 0
  var lifecycleLog: [String] = []
  var lastChoicePrompt: ChoicePromptSpec?
  var pendingChoiceCallback: (@MainActor (String) -> Void)?

  init(stageId: String = "stage.mock", isActive: Bool = true) {
    self.stageId = stageId
    self.isActive = isActive
  }

  func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {
    mountedActors[actorId] = initialAnchor
  }

  func unmountActor(_ actorId: String) {
    mountedActors.removeValue(forKey: actorId)
  }

  func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {
    mountedActors[actorId] = anchor
  }

  func applyComposedState(_ state: ComposedActorState) {
    composedStates.append(state)
    lifecycleLog.append("apply:\(state.pose?.resolvedIntent ?? "nil")")
  }

  func commitVisualFrameNow() {
    commitCount += 1
    lifecycleLog.append("commit")
  }

  func revealPreparedStage() {
    revealCount += 1
    lifecycleLog.append("reveal")
  }

  func awaitVisualFrameCommitted(_ completion: @escaping @MainActor () -> Void) {
    lifecycleLog.append("await_vsync_commit")
    DispatchQueue.main.async {
      completion()
    }
  }

  func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {
    lastChoicePrompt = spec
    pendingChoiceCallback = onSelect
  }
}

@MainActor
private final class RecordingHostCommandHandler: HostCommandHandler {
  var commands: [HostCommand] = []
  func handleHostCommand(_ command: HostCommand) {
    commands.append(command)
  }
}

@MainActor
private final class RecordingCustomAction: CustomActionHandler {
  let actionId: String
  var calls: [[String: JSONValue]] = []

  init(actionId: String) {
    self.actionId = actionId
  }

  func perform(params: [String: JSONValue], context: ScenarioContext) async throws {
    calls.append(params)
  }
}

@MainActor
private final class BidirectionalEasterEggScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.bidirectional_story",
    category: "story",
    track: .foreground,
    initiative: .userTriggered,
    priority: 60,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 80),
    triggers: [ScenarioTrigger(signalKind: "input.probe")]
  )

  var didEnterEasterEgg = false
  var didRunCleanup = false

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    _ = context.perform(intent: "cue.probe")
    if let reply = await context.awaitSignal(timeout: 2.0, matching: { $0.kind == "input.secret_reply" }) {
      didEnterEasterEgg = true
      _ = try? await context.runCustomAction(id: "fx.test_burst", params: ["source": .string(reply.kind)])
      _ = context.mutateState(DomainEvent(
        type: DomainEventType.flagSet,
        source: .localUser,
        payload: ["key": .string("easter_egg_unlocked")]
      ))
      context.emitHostCommand(HostCommand(name: "host.celebrate"))
    }
  }

  func cleanup(context: ScenarioContext) async {
    didRunCleanup = true
  }
}

@MainActor
private final class WildcardWaitingScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.wildcard_waiter",
    category: "story",
    track: .foreground,
    initiative: .userTriggered,
    priority: 40,
    preemption: PreemptionPolicy(mode: .cancelWithCleanup, minInterruptPriority: 80),
    triggers: [ScenarioTrigger(signalKind: "input.wait_any")]
  )

  var swallowedEmergency = false
  var cleanedUp = false

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    if let sig = await context.awaitSignal(timeout: 2.0, matching: { _ in true }) {
      if sig.isEmergencyPreempt { swallowedEmergency = true }
    }
  }

  func cleanup(context: ScenarioContext) async {
    cleanedUp = true
  }
}

@MainActor
private final class HighPriorityPreemptorScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.high_priority",
    category: "physical",
    track: .foreground,
    initiative: .userTriggered,
    priority: 95,
    triggers: [ScenarioTrigger(signalKind: "input.urgent")]
  )

  var executed = false

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    executed = true
    _ = context.perform(intent: "cue.urgent")
  }
}

@MainActor
private final class AmbientBackgroundScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.ambient_bg",
    category: "scene",
    track: .ambient,
    initiative: .system,
    priority: 20,
    triggers: [ScenarioTrigger(signalKind: "scene.enter")]
  )

  var isRunning = false

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    isRunning = true
    _ = context.perform(intent: "ambient.coding")
    await context.wait(seconds: 5.0)
  }

  func cleanup(context: ScenarioContext) async {
    isRunning = false
  }
}

@MainActor
private final class ChoiceBranchScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.choice_branch",
    category: "story",
    track: .foreground,
    initiative: .userTriggered,
    priority: 70,
    triggers: [ScenarioTrigger(signalKind: "input.ask")]
  )

  var selectedBranch: String?

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    let spec = ChoicePromptSpec(
      title: "要继续吗？",
      options: [ChoiceOption(id: "yes", label: "继续"), ChoiceOption(id: "no", label: "算了")]
    )
    selectedBranch = await context.presentChoice(spec, timeout: 2.0)
  }
}

@MainActor
private final class AutonomousNoticeScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.autonomous_notice",
    category: "ambient_story",
    track: .foreground,
    initiative: .autonomous,
    priority: 40,
    cooldownSeconds: 30,
    triggers: [ScenarioTrigger(signalKind: "schedule.tick")]
  )

  var runCount = 0
  var lastPayloadTag: String?

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    runCount += 1
    lastPayloadTag = trigger.payload["tag"]?.stringValue
    _ = context.perform(intent: "cue.probe")
  }
}

@MainActor
private final class EvolutionStoryScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "story.evolve",
    category: "progression",
    track: .foreground,
    initiative: .system,
    priority: 90,
    triggers: []
  )

  var evolvedToFormId: String?

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    evolvedToFormId = trigger.payload["toFormId"]?.stringValue
    _ = context.perform(intent: "cue.probe")
  }
}

@MainActor
private final class GuestSocialFeedScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.social_feed",
    category: "social",
    track: .foreground,
    initiative: .system,
    priority: 65,
    triggers: [ScenarioTrigger(signalKind: "social.feed", allowedSources: [.remotePeer])]
  )

  var handledSender: String?

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    handledSender = trigger.payload["senderDisplayName"]?.stringValue
    let guestId = trigger.actor.id
    context.mountGuestActor(guestId, anchor: .freeDesktop(origin: CorePoint(x: 200, y: 200)))
    _ = context.mutateState(DomainEvent(
      type: DomainEventType.metricAdd,
      source: .remotePeer,
      payload: ["key": .string("energy"), "delta": .number(5)]
    ))
    _ = context.perform(
      intent: "cue.probe",
      variables: ["sender": .string(handledSender ?? "")]
    )
    context.unmountGuestActor(guestId)
  }
}

// MARK: - Core Architecture Test Suite

@MainActor
final class PetCoreArchitectureTests: XCTestCase {
  func testLayeredJSONManifestOverrideFallbackAndPathTraversalSecurity() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("petcore_pack_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let builtInDir = tmp.appendingPathComponent("builtin")
    let overrideDir = tmp.appendingPathComponent("override")
    try FileManager.default.createDirectory(at: builtInDir.appendingPathComponent("forms"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: builtInDir.appendingPathComponent("sounds"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: overrideDir.appendingPathComponent("sounds"), withIntermediateDirectories: true)

    // Place a secret file OUTSIDE pack roots to test path traversal blocking!
    let secretFile = tmp.appendingPathComponent("secret.wav")
    try Data([0x99]).write(to: secretFile)
    try Data([0x01, 0x02]).write(to: builtInDir.appendingPathComponent("sounds/base.wav"))
    try Data([0x03, 0x04]).write(to: overrideDir.appendingPathComponent("sounds/custom.wav"))

    // Direct PackPathSecurity assertions
    XCTAssertNil(PackPathSecurity.resolveSafeURL(relativePath: "../secret.wav", inside: builtInDir))
    XCTAssertNil(PackPathSecurity.resolveSafeURL(relativePath: "/etc/passwd", inside: builtInDir))
    XCTAssertNil(PackPathSecurity.resolveSafeURL(relativePath: "~/Desktop/a.png", inside: builtInDir))
    XCTAssertNotNil(PackPathSecurity.resolveSafeURL(relativePath: "sounds/base.wav", inside: builtInDir))

    let builtInPack = CharacterPackManifest(
      packId: "builtin",
      displayName: "BuiltIn",
      forms: [:],
      dialogue: ["greet": [DialogueEntry(text: "你好 {name}", weight: 1.0)]],
      audioFiles: ["tap": "base.wav"]
    )
    let baseForm = FormManifest(
      formId: "form_seed",
      displayName: "Seed",
      capabilities: ["idle"],
      defaultIntentId: "idle.base",
      intents: [
        "idle.base": PerformanceRecipe(intentId: "idle.base", channels: [.pose], visualAsset: "seed.png"),
        "cue.basic": PerformanceRecipe(intentId: "cue.basic", channels: [.pose, .audio, .bubble], visualAsset: "seed_tap.png", audioKey: "tap", dialogueKey: "greet"),
      ],
      fallbackIntents: ["cue.advanced": "cue.basic"]
    )
    try JSONEncoder().encode(builtInPack).write(to: builtInDir.appendingPathComponent("pack.json"))
    try JSONEncoder().encode(baseForm).write(to: builtInDir.appendingPathComponent("forms/form_seed.json"))

    let overridePack = CharacterPackManifest(
      packId: "user_override",
      displayName: "Override",
      dialogue: ["greet": [DialogueEntry(text: "欢迎回来 {name}!", weight: 1.0)]],
      audioFiles: ["tap": "custom.wav"]
    )
    try JSONEncoder().encode(overridePack).write(to: overrideDir.appendingPathComponent("pack.json"))

    let registry = PackRegistry(dialogueProvider: ManifestDialogueProvider(randomUnit: { 0.1 }))
    registry.registerPackDirectory(builtInDir, layer: .builtIn)
    registry.registerPackDirectory(overrideDir, layer: .userOverride)

    // Register malicious traversal pack -> validator MUST reject & isolate it!
    let maliciousPack = CharacterPackManifest(
      packId: "malicious_traversal",
      displayName: "Malicious",
      forms: [
        "form_seed": FormManifest(
          formId: "form_seed",
          displayName: "Malicious",
          intents: ["idle.base": PerformanceRecipe(intentId: "idle.base", visualAsset: "../../secret.png")]
        ),
      ],
      audioFiles: ["tap": "../secret.wav"]
    )
    registry.registerInMemoryPack(maliciousPack, layer: .external)

    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_asset_path" && $0.severity == .error })
    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_audio_path" && $0.severity == .error })

    let resolved = try XCTUnwrap(registry.resolvePerformance(
      intentId: "cue.advanced",
      forFormId: "form_seed",
      variables: ["name": .string("Jax")],
      audioAllowed: true
    ))
    XCTAssertTrue(resolved.didFallback)
    XCTAssertEqual(resolved.resolvedIntent, "cue.basic")
    XCTAssertEqual(resolved.resolvedText, "欢迎回来 Jax!")
    XCTAssertEqual(resolved.resolvedAudioURL?.lastPathComponent, "custom.wav")
  }

  func testDataDrivenProgressionUnifiedPipelineJournalCompactionAndCorruptBackup() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("petcore_state_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }

    // 1. Corrupt profile recovery creates `.bak` and records diagnostic cleanly
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let corruptProfileURL = tmp.appendingPathComponent("pet_profile_v2.json")
    try Data("{broken json".utf8).write(to: corruptProfileURL)

    let graph = ProgressionGraph(
      initialFormId: "stage_alpha",
      transitions: [
        ProgressionTransition(
          id: "alpha_to_beta",
          fromFormId: "stage_alpha",
          toFormId: "stage_beta",
          condition: .metric(key: "care", op: .gte, value: 5),
          autoActivate: true,
          transitionScenarioId: "story.evolve"
        ),
      ]
    )

    let persistence = FileProfilePersistence(
      directoryURL: tmp,
      maxJournalLinesBeforeCompaction: 5,
      maxRetainedIdempotencyIds: 100
    )
    let pack = CharacterPackManifest(
      packId: "p",
      displayName: "P",
      forms: [
        "stage_alpha": FormManifest(formId: "stage_alpha", displayName: "A", intents: ["idle.base": PerformanceRecipe(intentId: "idle.base"), "cue.probe": PerformanceRecipe(intentId: "cue.probe")]),
        "stage_beta": FormManifest(formId: "stage_beta", displayName: "B", intents: ["idle.base": PerformanceRecipe(intentId: "idle.base"), "cue.probe": PerformanceRecipe(intentId: "cue.probe")]),
      ],
      progression: graph
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)

    let kernel = PetKernel(packRegistry: registry, statePersistence: persistence)
    let evoScenario = EvolutionStoryScenario()
    kernel.registerScenario(evoScenario)
    kernel.start()

    // Confirm corrupt profile backup was created & diagnostic recorded
    let filesAfterRecovery = try FileManager.default.contentsOfDirectory(atPath: tmp.path)
    XCTAssertTrue(filesAfterRecovery.contains { $0.hasPrefix("pet_profile_v2.corrupt.") && $0.hasSuffix(".bak") })
    XCTAssertTrue(kernel.stateStore.diagnostics.contains { $0.code == "profile_recovered_from_corrupt" })

    // 2. Direct non-scenario mutation via kernel.applyDomainEvent MUST trigger evolution & compact journal!
    var firstEventId = UUID()
    for i in 0..<5 {
      let ev = DomainEvent(
        type: DomainEventType.metricAdd,
        source: .bufferDomain,
        payload: ["key": .string("care"), "delta": .number(1)]
      )
      if i == 0 { firstEventId = ev.eventId }
      XCTAssertTrue(kernel.applyDomainEvent(ev))
    }
    try await Task.sleep(nanoseconds: 60_000_000)

    XCTAssertEqual(kernel.stateStore.profile.activeFormId, "stage_beta")
    XCTAssertEqual(evoScenario.evolvedToFormId, "stage_beta", "Non-scenario state mutations must auto-trigger progression scenarios!")
    XCTAssertTrue(FileManager.default.fileExists(atPath: persistence.compactedIdsURL.path))

    // 3. Reload after compaction -> old eventId MUST still be deduplicated!
    let reloadedStore = PetStateStore(persistence: persistence, progressionGraph: graph)
    XCTAssertEqual(reloadedStore.profile.activeFormId, "stage_beta")
    XCTAssertFalse(reloadedStore.apply(DomainEvent(
      eventId: firstEventId,
      type: DomainEventType.metricAdd,
      payload: ["key": .string("care"), "delta": .number(99)]
    )), "Compacted idempotency IDs must survive restart and block replay!")
  }

  func testDualTrackPresentationCompositorRestorationAndHotStageHandoff() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("petcore_comp_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.createDirectory(at: tmp.appendingPathComponent("sounds"), withIntermediateDirectories: true)
    try Data([0x01]).write(to: tmp.appendingPathComponent("sounds/tap.wav"))

    let pack = CharacterPackManifest(
      packId: "comp_pack",
      displayName: "Comp",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Default",
          defaultIntentId: "idle.base",
          intents: [
            "idle.base": PerformanceRecipe(intentId: "idle.base", channels: [.pose], visualAsset: "idle.png"),
            "ambient.coding": PerformanceRecipe(intentId: "ambient.coding", channels: [.pose], visualAsset: "glasses.png"),
            "cue.probe": PerformanceRecipe(intentId: "cue.probe", channels: [.pose, .audio, .bubble], visualAsset: "tap.png", audioKey: "tap", dialogueKey: "hi"),
          ]
        ),
      ],
      dialogue: ["hi": [DialogueEntry(text: "嗨", weight: 1.0)]],
      audioFiles: ["tap": "tap.wav"]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn, rootDirectory: tmp)

    let kernel = PetKernel(packRegistry: registry)
    let stageA = MockStageAdapter(stageId: "stage.A", isActive: true)
    let stageB = MockStageAdapter(stageId: "stage.B", isActive: false)
    let ambient = AmbientBackgroundScenario()

    @MainActor final class ShortForegroundScenario: ScenarioProtocol {
      let descriptor = ScenarioDescriptor(
        id: "test.short_fg",
        track: .foreground,
        initiative: .userTriggered,
        priority: 60,
        triggers: [ScenarioTrigger(signalKind: "input.short_tap")]
      )
      func execute(context: ScenarioContext, trigger: PetSignal) async {
        _ = context.perform(intent: "cue.probe")
        await context.wait(seconds: 0.06)
      }
    }

    kernel.registerStage(stageA)
    kernel.registerStage(stageB)
    kernel.registerScenario(ambient)
    kernel.registerScenario(ShortForegroundScenario())
    kernel.start()

    // 1. Start ambient coding state -> Stage A displays glasses.png
    kernel.emitSignal(PetSignal(kind: "scene.enter", source: .localSystem))
    try await Task.sleep(nanoseconds: 40_000_000)
    XCTAssertEqual(stageA.composedStates.last?.pose?.resolvedIntent, "ambient.coding")

    // 2. Trigger short foreground tap -> overlays tap.png + audio + bubble
    kernel.emitSignal(PetSignal(kind: "input.short_tap", source: .localUser))
    try await Task.sleep(nanoseconds: 25_000_000)
    let duringFG = try XCTUnwrap(stageA.composedStates.last)
    XCTAssertEqual(duringFG.pose?.resolvedIntent, "cue.probe")
    XCTAssertEqual(duringFG.bubble?.resolvedText, "嗨")
    XCTAssertNotNil(duringFG.oneShotAudioURL)

    // 3. Foreground finishes -> compositor automatically restores ambient.coding WITHOUT clobbering to idle.base!
    try await Task.sleep(nanoseconds: 90_000_000)
    let afterFG = try XCTUnwrap(stageA.composedStates.last)
    XCTAssertEqual(afterFG.pose?.resolvedIntent, "ambient.coding", "Ambient state must resurface intact after foreground completes")
    XCTAssertNil(afterFG.bubble)
    XCTAssertNil(afterFG.oneShotAudioURL)

    // 4. Hot stage switch (Stage A -> Stage B) replays current ambient state silently (zero stale audio!)
    stageA.isActive = false
    stageB.isActive = true
    kernel.syncActiveStage("stage.B")
    let handedOff = try XCTUnwrap(stageB.composedStates.last)
    XCTAssertEqual(handedOff.pose?.resolvedIntent, "ambient.coding")
    XCTAssertNil(handedOff.oneShotAudioURL, "Hot stage handoff must NOT replay historical one-shot audio")

    kernel.stop()
  }

  func testBidirectionalScenarioEmergencyPreemptionAndChoiceBranch() async throws {
    let pack = CharacterPackManifest(
      packId: "test_pack",
      displayName: "Test",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Default",
          defaultIntentId: "idle.base",
          intents: [
            "idle.base": PerformanceRecipe(intentId: "idle.base", channels: [.pose]),
            "cue.probe": PerformanceRecipe(intentId: "cue.probe", channels: [.pose, .bubble]),
            "cue.urgent": PerformanceRecipe(intentId: "cue.urgent", channels: [.pose]),
          ]
        ),
      ]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)

    let kernel = PetKernel(packRegistry: registry)
    let stage = MockStageAdapter()
    let hostCommands = RecordingHostCommandHandler()
    let customAction = RecordingCustomAction(actionId: "fx.test_burst")
    let story = BidirectionalEasterEggScenario()
    let wildcard = WildcardWaitingScenario()
    let urgent = HighPriorityPreemptorScenario()
    let choiceScenario = ChoiceBranchScenario()

    kernel.registerStage(stage)
    kernel.addHostCommandHandler(hostCommands)
    kernel.registerCustomAction(customAction)
    kernel.registerScenario(story)
    kernel.registerScenario(wildcard)
    kernel.registerScenario(urgent)
    kernel.registerScenario(choiceScenario)
    kernel.start()

    // 1. Bidirectional reply -> customAction + state mutation + hostCommand
    kernel.emitSignal(PetSignal(kind: "input.probe", source: .localUser))
    try await Task.sleep(nanoseconds: 40_000_000)
    kernel.emitSignal(PetSignal(kind: "input.secret_reply", source: .localUser))
    try await Task.sleep(nanoseconds: 70_000_000)
    XCTAssertTrue(story.didEnterEasterEgg)
    XCTAssertTrue(story.didRunCleanup)
    XCTAssertEqual(customAction.calls.count, 1)
    XCTAssertEqual(hostCommands.commands.map(\.name), ["host.celebrate"])

    // 2. Emergency preempt signal MUST bypass low-priority wildcard awaitSignal waiter!
    kernel.emitSignal(PetSignal(kind: "input.wait_any", source: .localUser))
    try await Task.sleep(nanoseconds: 40_000_000)
    kernel.emitSignal(PetSignal(kind: "input.urgent", source: .localUser, isEmergencyPreempt: true))
    try await Task.sleep(nanoseconds: 80_000_000)
    XCTAssertFalse(wildcard.swallowedEmergency, "Wildcard low-priority waiter must not swallow emergency preempt signals")
    XCTAssertTrue(wildcard.cleanedUp)
    XCTAssertTrue(urgent.executed)

    // 3. Choice prompt routing
    kernel.emitSignal(PetSignal(kind: "input.ask", source: .localUser))
    try await Task.sleep(nanoseconds: 40_000_000)
    stage.pendingChoiceCallback?("yes")
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(choiceScenario.selectedBranch, "yes")

    kernel.stop()
  }

  func testDeferredQueueDeduplicationAndTTLExpiration() async throws {
    let clockBox = ClockBox(nowMs: 1_700_000_000_000)
    let policyGate = PolicyGate(
      config: PolicyConfig(
        initiativeLevel: .low,
        autonomousCooldownSeconds: 180,
        suppressAutonomousWhileFocused: true
      ),
      focusState: FocusState(isTyping: true),
      clockMs: { clockBox.nowMs }
    )
    let pack = CharacterPackManifest(
      packId: "p",
      displayName: "P",
      forms: ["default": FormManifest(formId: "default", displayName: "D", intents: ["cue.probe": PerformanceRecipe(intentId: "cue.probe")])]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)

    let kernel = PetKernel(policyGate: policyGate, packRegistry: registry)
    let autoScenario = AutonomousNoticeScenario()
    kernel.registerScenario(autoScenario)
    kernel.start()

    // 1. Emit 3 duplicate deferred signals with same dedupeKey -> coalesced into 1 latest entry!
    kernel.emitSignal(PetSignal(kind: "schedule.tick", source: .localSystem, payload: ["tag": .string("v1")], dedupeKey: "backlog", ttlMs: 60_000))
    kernel.emitSignal(PetSignal(kind: "schedule.tick", source: .localSystem, payload: ["tag": .string("v2")], dedupeKey: "backlog", ttlMs: 60_000))
    kernel.emitSignal(PetSignal(kind: "schedule.tick", source: .localSystem, payload: ["tag": .string("v3")], dedupeKey: "backlog", ttlMs: 60_000))
    XCTAssertEqual(kernel.director.deferredSignalCount, 1)

    // Exit busy BEFORE TTL expires -> runs ONCE with latest payload "v3"
    clockBox.nowMs += 10_000
    kernel.updateFocusState { $0.isTyping = false }
    try await Task.sleep(nanoseconds: 60_000_000)
    XCTAssertEqual(autoScenario.runCount, 1)
    XCTAssertEqual(autoScenario.lastPayloadTag, "v3")

    // 2. Re-enter meeting, enqueue signal with 30s TTL, advance clock 2 hours -> expired & dropped on flush!
    clockBox.nowMs += 300_000
    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = true }
    kernel.emitSignal(PetSignal(kind: "schedule.tick", source: .localSystem, payload: ["tag": .string("stale")], dedupeKey: "meeting_tip", ttlMs: 30_000))
    XCTAssertEqual(kernel.director.deferredSignalCount, 1)

    clockBox.nowMs += 7_200_000 // +2 hours
    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = false }
    try await Task.sleep(nanoseconds: 60_000_000)
    XCTAssertEqual(autoScenario.runCount, 1, "Expired deferred signals must be discarded after long focus/meeting")
  }

  func testSocialEnvelopeWhitelistInboxIdempotencyAndMultiActorVisit() async throws {
    let sender = PeerDescriptor(peerId: "peer_001", displayName: "好友奶蛋", petFormId: "egg_v1")

    XCTAssertThrowsError(try SocialEnvelopeValidator.validate(SocialEnvelope(interactionType: "shell.exec", sender: sender)))
    XCTAssertThrowsError(try SocialEnvelopeValidator.validate(SocialEnvelope(
      interactionType: "social.feed",
      sender: sender,
      params: ["script": .string("rm -rf /")]
    )))

    let pack = CharacterPackManifest(
      packId: "social_test",
      displayName: "Social",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Default",
          intents: ["cue.probe": PerformanceRecipe(intentId: "cue.probe", channels: [.pose, .bubble], dialogueKey: "social_fed")]
        ),
      ],
      dialogue: ["social_fed": [DialogueEntry(text: "收到 {sender} 的投喂！", weight: 1.0)]]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)

    let policy = PolicyGate(
      config: PolicyConfig(initiativeLevel: .low, suppressAutonomousWhileFocused: true),
      focusState: FocusState(isFocusSessionActive: true)
    )
    let kernel = PetKernel(policyGate: policy, packRegistry: registry)
    let stage = MockStageAdapter()
    let socialScenario = GuestSocialFeedScenario()
    kernel.registerStage(stage)
    kernel.registerScenario(socialScenario)
    kernel.start()

    let envelope = SocialEnvelope(
      interactionType: "social.feed",
      sender: sender,
      params: ["snack": .string("milk_drop")]
    )
    XCTAssertTrue(kernel.receiveSocialEnvelope(envelope))
    XCTAssertFalse(kernel.receiveSocialEnvelope(envelope))
    XCTAssertEqual(kernel.socialInbox.pendingCount, 1)

    kernel.updateFocusState { $0.isFocusSessionActive = false }
    try await Task.sleep(nanoseconds: 80_000_000)

    XCTAssertEqual(kernel.socialInbox.pendingCount, 0)
    XCTAssertEqual(socialScenario.handledSender, "好友奶蛋")
    XCTAssertEqual(kernel.stateStore.profile.relationships["peer_001"]?.interactionCount, 1)
    XCTAssertEqual(kernel.stateStore.profile.metrics["energy"], 5)
    XCTAssertTrue(
      stage.composedStates.contains { $0.bubble?.resolvedText == "收到 好友奶蛋 的投喂！" },
      "Social feed scenario must present interpolated guest feed bubble during execution"
    )
    XCTAssertNil(stage.composedStates.last?.bubble, "Foreground bubble must clear cleanly when scenario finishes")
    XCTAssertNil(stage.mountedActors["guest:peer_001"])
  }

  func testUIThemeManifestLayeredOverridePathSecurityAndFallback() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("petcore_theme_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let builtInDir = tmp.appendingPathComponent("builtin")
    let overrideDir = tmp.appendingPathComponent("override")
    try FileManager.default.createDirectory(at: builtInDir.appendingPathComponent("themes"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: overrideDir.appendingPathComponent("themes"), withIntermediateDirectories: true)

    let pack = CharacterPackManifest(packId: "builtin", displayName: "BuiltIn")
    let midnight = UIThemeManifest(themeId: "midnight_frog", displayName: "午夜奶蛙", appearanceMode: .dark, accentPrimaryHex: "#FDE047")
    let morning = UIThemeManifest(themeId: "morning_cream", displayName: "晨雾奶霜", appearanceMode: .light, accentPrimaryHex: "#EAB308")
    try JSONEncoder().encode(pack).write(to: builtInDir.appendingPathComponent("pack.json"))
    try JSONEncoder().encode(midnight).write(to: builtInDir.appendingPathComponent("themes/midnight_frog.json"))
    try JSONEncoder().encode(morning).write(to: builtInDir.appendingPathComponent("themes/morning_cream.json"))

    let overridePack = CharacterPackManifest(packId: "override", displayName: "Override")
    let customMorning = UIThemeManifest(themeId: "morning_cream", displayName: "定制奶霜", appearanceMode: .light, accentPrimaryHex: "#FF9900")
    try JSONEncoder().encode(overridePack).write(to: overrideDir.appendingPathComponent("pack.json"))
    try JSONEncoder().encode(customMorning).write(to: overrideDir.appendingPathComponent("themes/morning_cream.json"))

    let registry = PackRegistry()
    registry.registerPackDirectory(builtInDir, layer: .builtIn)
    registry.registerPackDirectory(overrideDir, layer: .userOverride)

    // Unsafe theme emptyStateAsset traversal must be blocked and isolated
    let maliciousThemePack = CharacterPackManifest(
      packId: "bad_theme",
      displayName: "BadTheme",
      themes: [
        "evil": UIThemeManifest(themeId: "evil", displayName: "Evil", emptyStateAsset: "../../secret.png"),
      ]
    )
    registry.registerInMemoryPack(maliciousThemePack, layer: .external)
    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_theme_asset_path" && $0.severity == .error })
    XCTAssertNil(registry.themes["evil"])

    // Verify user override wins & unknown theme falls back cleanly to midnight_frog
    XCTAssertEqual(registry.availableThemes.count, 2)
    XCTAssertEqual(registry.resolveTheme(id: "morning_cream").displayName, "定制奶霜")
    XCTAssertEqual(registry.resolveTheme(id: "morning_cream").accentPrimaryHex, "#FF9900")
    XCTAssertEqual(registry.resolveTheme(id: "nonexistent").themeId, "midnight_frog")
  }

  func testPoseTransitionGraphPathSecurityAndAtomicStageHandoff() async throws {
    let pack = CharacterPackManifest(
      packId: "trans_pack",
      displayName: "Trans",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Default",
          defaultIntentId: "idle.base",
          intents: [
            "idle.base": PerformanceRecipe(intentId: "idle.base", channels: [.pose], visualAsset: "body_stare.png", facing: .left, looping: true),
            "onboarding.jumpLift": PerformanceRecipe(intentId: "onboarding.jumpLift", channels: [.pose, .motion], visualAsset: "jump_launch.png", facing: .right),
            "onboarding.landed": PerformanceRecipe(intentId: "onboarding.landed", channels: [.pose, .bubble], visualAsset: "body_stare.png", facing: .left),
          ],
          transitions: [
            PoseTransitionSpec(
              fromIntent: "onboarding.jumpLift",
              toIntent: "idle.base",
              viaFrames: ["jump_rise.png", "jump_settle.png"],
              frameRate: 10.0,
              springImpulse: 0.25
            ),
          ]
        ),
      ]
    )

    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)

    // 1. Unsafe path traversal in transition viaFrames MUST be blocked by ManifestValidator!
    let badTransPack = CharacterPackManifest(
      packId: "bad_trans",
      displayName: "BadTrans",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Bad",
          transitions: [
            PoseTransitionSpec(fromIntent: "*", toIntent: "idle.base", viaFrames: ["../../leak.png"]),
          ]
        ),
      ]
    )
    registry.registerInMemoryPack(badTransPack, layer: .external)
    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_transition_asset_path" && $0.severity == .error })

    // 2. Compositor attaches PoseTransitionSpec when pose changes (jumpLift -> idle.base)
    let kernel = PetKernel(packRegistry: registry)
    let stageOut = MockStageAdapter(stageId: "stage.out", isActive: true)
    let stageIn = MockStageAdapter(stageId: "stage.in", isActive: false)
    kernel.registerStage(stageOut)
    kernel.registerStage(stageIn)
    kernel.start()

    let jumpPerf = try XCTUnwrap(registry.resolvePerformance(intentId: "onboarding.jumpLift", forFormId: "default"))
    _ = kernel.compositor.apply(jumpPerf, on: .foreground, equippedAttachments: [:])
    let restored = kernel.compositor.clearTrack(.foreground, for: [ActorRef.primaryPet.id], equippedAttachments: [:])
    XCTAssertEqual(restored.first?.pose?.resolvedIntent, "idle.base")
    XCTAssertEqual(restored.first?.transition?.viaFrames, ["jump_rise.png", "jump_settle.png"])

    // 3. Atomic Stage Handoff enforces Paint-Before-Reveal:
    //    scrub stale foreground -> apply settled pose -> commit backing store -> reveal -> next turn hide outgoing!
    _ = kernel.compositor.apply(jumpPerf, on: .foreground, equippedAttachments: [:])
    var orderLog: [String] = []
    stageIn.isActive = true

    let exp = expectation(description: "atomic handoff committed")
    kernel.performAtomicStageHandoff(
      toStageId: "stage.in",
      clearTracksBeforeSync: [.foreground],
      settledIntentForPrimary: "onboarding.landed"
    ) {
      orderLog.append("outgoing_hidden")
      stageOut.isActive = false
      exp.fulfill()
    }
    XCTAssertEqual(stageIn.composedStates.last?.pose?.resolvedIntent, "onboarding.landed")
    XCTAssertEqual(stageIn.commitCount, 1)
    XCTAssertEqual(stageIn.revealCount, 1)
    XCTAssertEqual(stageIn.lifecycleLog, ["apply:onboarding.landed", "commit", "reveal", "await_vsync_commit"])
    XCTAssertTrue(stageOut.isActive, "Outgoing stage must stay visible until after VSync visual commit confirmation")
    orderLog.append("incoming_revealed")

    await fulfillment(of: [exp], timeout: 1.0)
    XCTAssertEqual(orderLog, ["incoming_revealed", "outgoing_hidden"])
    XCTAssertFalse(stageOut.isActive)
    kernel.stop()
  }

  func testL1BlackboardZeroEventStormPhysicalGestureRecognizerAndLiveEyeSecurity() {
    // 1. High-frequency ContextBlackboard telemetry NEVER triggers SignalBus dispatches
    let blackboard = InMemoryContextBlackboard()
    let bus = SignalBus(blackboard: blackboard)
    var emittedSignals: [PetSignal] = []
    _ = bus.subscribe { emittedSignals.append($0) }
    for i in 0..<200 {
      blackboard.set(.number(Double(i)), for: BlackboardKey.pointerScreenX)
      blackboard.set(.number(Double(i) * 0.5), for: BlackboardKey.pointerScreenY)
      blackboard.set(.number(sin(Double(i) * 0.1)), for: BlackboardKey.gazeX())
      blackboard.set(.number(cos(Double(i) * 0.1)), for: BlackboardKey.gazeY())
    }
    XCTAssertEqual(emittedSignals.count, 0, "High-frequency blackboard writes must never cause SignalBus storms")
    XCTAssertEqual(blackboard.value(for: BlackboardKey.pointerScreenX)?.doubleValue, 199.0)

    // 2. Deterministic PhysicalGestureRecognizer: static stare, gentle pet, hover shake (with overshoot grace), and lift shake
    var rec = PhysicalGestureRecognizer()
    var t: TimeInterval = 10.0

    // 2a. Static stare >= 2.5s
    var stareEvent: PhysicalGestureEvent?
    for _ in 0..<90 {
      if let ev = rec.sampleHover(x: 100, y: 100, insideActorBounds: true, inHeadRegion: false, now: t) {
        stareEvent = ev
        break
      }
      t += 1.0 / 30.0
    }
    if case .staticStare = stareEvent {} else {
      XCTFail("Expected .staticStare after motionless hover, got \(String(describing: stareEvent))")
    }

    // 2b. Gentle head petting >= 1.15s with slow reversals
    t += 1.0
    var petEvent: PhysicalGestureEvent?
    for i in 0..<50 {
      let x = 100.0 + sin(Double(i) * 0.24) * 24.0
      if let ev = rec.sampleHover(x: x, y: 140, insideActorBounds: true, inHeadRegion: true, now: t) {
        petEvent = ev
        break
      }
      t += 1.0 / 30.0
    }
    if case .gentlePet = petEvent {} else {
      XCTFail("Expected .gentlePet after slow head stroking, got \(String(describing: petEvent))")
    }

    // 2c. Hover shake with brief out-of-bounds overshoot within 0.24s grace window
    t += 1.0
    var hoverShakeEvent: PhysicalGestureEvent?
    for i in 0..<16 {
      let x = (i % 2 == 0) ? 40.0 : 170.0
      // Simulate brief edge overshoot on every 3rd sample (< 0.24s grace)
      let inside = (i % 3 != 1)
      if let ev = rec.sampleHover(x: x, y: 120, insideActorBounds: inside, inHeadRegion: true, now: t) {
        hoverShakeEvent = ev
        break
      }
      t += 0.05
    }
    if case .hoverShake = hoverShakeEvent {} else {
      XCTFail("Expected .hoverShake across brief overshoot grace window, got \(String(describing: hoverShakeEvent))")
    }

    // 2d. Active pickup -> mid-air high-frequency shake -> drop (verify emergency preemption semantics!)
    t += 1.0
    let startEv = rec.beginLiftDrag(x: 500, y: 400, now: t)
    XCTAssertTrue(rec.isLifted)
    let startSig = startEv.toSignal()
    XCTAssertEqual(startSig.kind, PhysicalSignalKind.pickupStart)
    XCTAssertTrue(startSig.isEmergencyPreempt, "Pickup start must preempt active foreground scenarios immediately")

    var shakeEv: PhysicalGestureEvent?
    var maxAbsVx = 0.0
    for i in 0..<12 {
      t += 0.05
      let x = (i % 2 == 0) ? 430.0 : 570.0
      let (vx, _, ev) = rec.sampleLiftDrag(x: x, y: 400, now: t)
      maxAbsVx = max(maxAbsVx, abs(vx))
      if let ev {
        shakeEv = ev
        break
      }
    }
    XCTAssertGreaterThan(maxAbsVx, 400.0)
    guard case .highFreqShake = shakeEv else {
      XCTFail("Expected .highFreqShake during vigorous lifted drag, got \(String(describing: shakeEv))")
      return
    }
    XCTAssertFalse(shakeEv!.toSignal().isEmergencyPreempt, "In-session highFreqShake must reach awaitSignal waiters")

    t += 0.05
    let dropEv = rec.endLiftDrag(x: 500, y: 400, now: t)
    XCTAssertFalse(rec.isLifted)
    guard case .pickupDrop = dropEv else {
      XCTFail("Expected .pickupDrop on drag end, got \(String(describing: dropEv))")
      return
    }
    XCTAssertFalse(dropEv!.toSignal().isEmergencyPreempt, "In-session pickupDrop must reach awaitSignal waiters")

    // 3. ManifestValidator liveEyes path traversal security + layered merge preservation
    let validRig = LiveEyeRigSpec(
      eyelessAsset: "body_stare_eyeless.png",
      sockets: [EyeSocketSpec(irisCX: 0.3, irisCY: 0.1, irisRX: 0.03, irisRY: 0.03, pupilRX: 0.015, pupilRY: 0.015, travelX: 0.01, travelY: 0.01)]
    )
    let basePack = CharacterPackManifest(
      packId: "eye_base",
      displayName: "EyeBase",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Default",
          liveEyes: validRig,
          intents: ["idle.base": PerformanceRecipe(intentId: "idle.base", visualAsset: "body_stare_eyeless.png")]
        ),
      ]
    )
    let overridePack = CharacterPackManifest(
      packId: "eye_override",
      displayName: "EyeOverride",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Default Override",
          liveEyes: nil,
          intents: ["reaction.tap": PerformanceRecipe(intentId: "reaction.tap", visualAsset: "tap.png")]
        ),
      ]
    )
    let maliciousEyePack = CharacterPackManifest(
      packId: "eye_evil",
      displayName: "EvilEye",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "Evil",
          liveEyes: LiveEyeRigSpec(eyelessAsset: "../../etc/passwd", sockets: []),
          model3D: Model3DRigSpec(modelAsset: "../../../secret.usdz"),
          visualOverrides: FormVisualOverrides(
            touchCursor: CustomCursorSpec(asset: "../cursor.png"),
            energyDropletAsset: "/tmp/drop.png"
          )
        ),
      ]
    )

    let registry = PackRegistry()
    registry.registerInMemoryPack(basePack, layer: .builtIn)
    registry.registerInMemoryPack(overridePack, layer: .userOverride)
    registry.registerInMemoryPack(maliciousEyePack, layer: .external)

    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_live_eye_asset_path" && $0.severity == .error })
    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_model3d_asset_path" && $0.severity == .error })
    XCTAssertTrue(registry.validationIssues.contains { $0.code == "unsafe_visual_override_path" && $0.severity == .error })
    XCTAssertEqual(registry.forms["default"]?.liveEyes, validRig, "Override without liveEyes must preserve base form liveEyes rig")
  }

  func testAppContextClassifierAndSilentPolicyDeferredFlush() async throws {
    // 1. Pure-Swift AppContextClassifier determinism across coding, meeting, writing, general & fullscreen media
    let xcode = AppContextClassifier.classify(bundleId: "com.apple.dt.Xcode", appName: "Xcode", isFullscreenWindow: true)
    XCTAssertEqual(xcode.category, .coding)
    XCTAssertFalse(xcode.isFullscreenMediaOrMeeting, "Fullscreen IDE coding should keep coding companion alive rather than meeting lockout")

    let zoom = AppContextClassifier.classify(bundleId: "us.zoom.xos", appName: "zoom.us", isFullscreenWindow: false)
    XCTAssertEqual(zoom.category, .meeting)
    XCTAssertTrue(zoom.isFullscreenMediaOrMeeting)

    let safariFS = AppContextClassifier.classify(bundleId: "com.apple.Safari", appName: "Safari", isFullscreenWindow: true)
    XCTAssertEqual(safariFS.category, .general)
    XCTAssertTrue(safariFS.isFullscreenMediaOrMeeting, "Fullscreen media browser must activate focus protection")

    let obsidian = AppContextClassifier.classify(bundleId: "md.obsidian", appName: "Obsidian", isFullscreenWindow: false)
    XCTAssertEqual(obsidian.category, .writing)
    XCTAssertFalse(obsidian.isFullscreenMediaOrMeeting)

    // 2. Switching initiativeLevel from .silent -> .balanced while not busy flushes eligible social/deferred work cleanly
    let policy = PolicyGate(config: PolicyConfig(initiativeLevel: .silent))
    let pack = CharacterPackManifest(
      packId: "p",
      displayName: "P",
      forms: ["default": FormManifest(formId: "default", displayName: "D", intents: ["cue.probe": PerformanceRecipe(intentId: "cue.probe")])]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)
    let kernel = PetKernel(policyGate: policy, packRegistry: registry)
    let auto = AutonomousNoticeScenario()
    kernel.registerScenario(auto)
    kernel.start()

    kernel.emitSignal(PetSignal(kind: "schedule.tick", source: .localSystem))
    try await Task.sleep(nanoseconds: 40_000_000)
    XCTAssertEqual(auto.runCount, 0, "Silent mode must deny autonomous notices")

    kernel.updatePolicy { $0.initiativeLevel = .balanced }
    kernel.emitSignal(PetSignal(kind: "schedule.tick", source: .localSystem))
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(auto.runCount, 1, "Leaving silent mode must allow autonomous notices immediately")
    kernel.stop()
  }

  func testPoseRigZeroMissCoverageAndFormExclusiveAttachmentCompatibility() throws {
    let eggForm = FormManifest(
      formId: "milk_egg",
      displayName: "奶蛋",
      supportedSlots: ["head_top", "halo", "eyes"],
      poseRigs: [
        "egg_idle.png": PoseRigSpec(
          leftEye: NormalizedPoint2D(x: 0.37, y: 0.74),
          rightEye: NormalizedPoint2D(x: 0.63, y: 0.74),
          headTop: NormalizedPoint2D(x: 0.50, y: 0.94),
          headWidth: 0.42
        ),
        "egg_blink.png": PoseRigSpec(inheritFrom: "egg_idle.png"),
        "egg_side.png": PoseRigSpec(
          leftEye: NormalizedPoint2D(x: 0.41, y: 0.71),
          rightEye: NormalizedPoint2D(x: 0.69, y: 0.67),
          headTop: NormalizedPoint2D(x: 0.56, y: 0.82),
          headWidth: 0.52,
          clipMinX: 0.137
        ),
      ],
      intents: [
        "idle.base": PerformanceRecipe(intentId: "idle.base", visualAsset: "egg_idle.png"),
        "reaction.tap": PerformanceRecipe(intentId: "reaction.tap", frameAssets: ["egg_blink.png", "egg_idle.png"]),
        "parasite.sidePeek": PerformanceRecipe(intentId: "parasite.sidePeek", visualAsset: "egg_side.png"),
      ]
    )
    let frogForm = FormManifest(
      formId: "default",
      displayName: "经典奶蛙",
      supportedSlots: ["head_top", "eyes", "neck", "outerwear"],
      poseRigs: [
        "frog_idle.png": PoseRigSpec(
          leftEye: NormalizedPoint2D(x: 0.28, y: 0.89),
          rightEye: NormalizedPoint2D(x: 0.50, y: 0.89),
          headTop: NormalizedPoint2D(x: 0.47, y: 0.97),
          headWidth: 0.45,
          bodyWidth: 0.78,
          torso: NormalizedPoint2D(x: 0.49, y: 0.52),
          torsoHeight: 0.44
        ),
      ],
      intents: [
        "idle.base": PerformanceRecipe(intentId: "idle.base", visualAsset: "frog_idle.png"),
      ]
    )
    let glasses = AttachmentItemSpec(
      itemId: "acc_round_glasses.png",
      displayName: "金丝圆框眼镜",
      slotId: "eyes",
      asset: "acc_round_glasses.png",
      compatibleForms: ["*"],
      sizingMode: .eyeSpan,
      widthRatio: 0.558
    )
    let halo = AttachmentItemSpec(
      itemId: "acc_angel_halo.png",
      displayName: "奶蛋天使光环",
      slotId: "halo",
      asset: "acc_angel_halo.png",
      compatibleForms: ["milk_egg"],
      sizingMode: .headWidth,
      widthRatio: 0.92,
      liftOffsetRatio: 0.24
    )
    let coat = AttachmentItemSpec(
      itemId: "acc_padded_coat.png",
      displayName: "暖绒盘扣小棉袄",
      slotId: "outerwear",
      asset: "acc_padded_coat.png",
      compatibleForms: ["default"],
      sizingMode: .bodyBox,
      widthRatio: 1.0,
      heightRatio: 1.0,
      clipToPoseSeam: true,
      zOrder: 12
    )
    let validPack = CharacterPackManifest(
      packId: "rig_valid",
      displayName: "ValidRig",
      forms: ["milk_egg": eggForm, "default": frogForm],
      attachments: [glasses.itemId: glasses, halo.itemId: halo, coat.itemId: coat]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(validPack, layer: .builtIn)
    XCTAssertTrue(registry.validationIssues.filter { $0.severity == .error }.isEmpty)

    // Verify inheritFrom resolution & window-mode seam continuity
    let resolvedBlink = try XCTUnwrap(registry.forms["milk_egg"]?.resolvedPoseRig(forAsset: "egg_blink.png"))
    XCTAssertEqual(resolvedBlink.leftEye?.x ?? 0, 0.37, accuracy: 0.001)
    let resolvedSide = try XCTUnwrap(registry.forms["milk_egg"]?.resolvedPoseRig(forAsset: "egg_side.png"))
    XCTAssertFalse(resolvedSide.hides(slotId: "eyes"))
    XCTAssertEqual(resolvedSide.clipMinX ?? 0, 0.137, accuracy: 0.001)

    // Verify form-exclusive wearable compatibility filtering!
    let eggWearables = registry.compatibleAttachments(forFormId: "milk_egg").map(\.itemId)
    let frogWearables = registry.compatibleAttachments(forFormId: "default").map(\.itemId)
    XCTAssertTrue(eggWearables.contains("acc_angel_halo.png"))
    XCTAssertFalse(eggWearables.contains("acc_padded_coat.png"), "Coat is frog-only and must not show on milk_egg")
    XCTAssertTrue(eggWearables.contains("acc_round_glasses.png"))
    XCTAssertFalse(frogWearables.contains("acc_angel_halo.png"), "Halo is milk_egg-exclusive and must not show on frog form")
    XCTAssertTrue(frogWearables.contains("acc_padded_coat.png"))
    XCTAssertTrue(frogWearables.contains("acc_round_glasses.png"))

    // Verify ManifestValidator catches uncalibrated sprites, cyclic inheritFrom, AND parasite blanket-hide!
    let brokenPack = CharacterPackManifest(
      packId: "rig_broken",
      displayName: "BrokenRig",
      forms: [
        "milk_egg": FormManifest(
          formId: "milk_egg",
          displayName: "BrokenEgg",
          poseRigs: [
            "a.png": PoseRigSpec(inheritFrom: "b.png"),
            "b.png": PoseRigSpec(inheritFrom: "a.png"),
            "side_blanket.png": PoseRigSpec(hiddenSlots: ["*"]),
          ],
          intents: [
            "idle.base": PerformanceRecipe(intentId: "idle.base", visualAsset: "a.png"),
            "reaction.tap": PerformanceRecipe(intentId: "reaction.tap", visualAsset: "uncalibrated_pose.png"),
            "parasite.sidePeek": PerformanceRecipe(intentId: "parasite.sidePeek", visualAsset: "side_blanket.png"),
          ]
        ),
      ]
    )
    let issues = ManifestValidator.validate(brokenPack)
    XCTAssertTrue(issues.contains { $0.code == "uncalibrated_pose_rig" && $0.severity == .error })
    XCTAssertTrue(issues.contains { $0.code == "cyclic_pose_rig_inheritance" && $0.severity == .error })
    XCTAssertTrue(issues.contains { $0.code == "parasite_blanket_hidden_slots" && $0.severity == .error })

    // Verify PoseRigSpec smooth landmark interpolation & transition matrix hard-cut / catch-all enforcement!
    let rigA = PoseRigSpec(
      leftEye: NormalizedPoint2D(x: 0.36, y: 0.74),
      rightEye: NormalizedPoint2D(x: 0.64, y: 0.74),
      headTop: NormalizedPoint2D(x: 0.50, y: 0.94),
      headWidth: 0.42,
      headTiltDeg: 0.0,
      scaleFactor: 1.0,
      baselineY: 0.01
    )
    let rigB = PoseRigSpec(
      leftEye: NormalizedPoint2D(x: 0.26, y: 0.68),
      rightEye: NormalizedPoint2D(x: 0.44, y: 0.72),
      headTop: NormalizedPoint2D(x: 0.44, y: 0.92),
      headWidth: 0.38,
      headTiltDeg: 14.0,
      scaleFactor: 1.08,
      baselineY: 0.07
    )
    let midRig = try XCTUnwrap(PoseRigSpec.interpolated(from: rigA, to: rigB, t: 0.5))
    XCTAssertEqual(midRig.headTiltDeg ?? 0, 7.0, accuracy: 0.01)
    XCTAssertEqual(midRig.scaleFactor ?? 0, 1.04, accuracy: 0.001)
    XCTAssertEqual(midRig.baselineY ?? 0, 0.04, accuracy: 0.001)

    let hardCutPack = CharacterPackManifest(
      packId: "hard_cut",
      displayName: "HardCut",
      forms: [
        "milk_egg": FormManifest(
          formId: "milk_egg",
          displayName: "HardCutEgg",
          poseRigs: [
            "a.png": PoseRigSpec(scaleFactor: 1.0),
            "b.png": PoseRigSpec(scaleFactor: 1.0),
          ],
          intents: [
            "idle.base": PerformanceRecipe(intentId: "idle.base", visualAsset: "a.png"),
            "reaction.tap": PerformanceRecipe(intentId: "reaction.tap", visualAsset: "b.png"),
          ],
          transitions: [
            PoseTransitionSpec(fromIntent: "idle.base", toIntent: "reaction.tap", blendDuration: 0.0),
          ]
        ),
      ]
    )
    let trIssues = ManifestValidator.validate(hardCutPack)
    XCTAssertTrue(trIssues.contains { $0.code == "hard_cut_transition" && $0.severity == .error })
    XCTAssertTrue(trIssues.contains { $0.code == "incomplete_transition_matrix" && $0.severity == .error })
  }

  func testScheduledGentleStrictPolicyAndHotScenarioUnregisterCancellation() async throws {
    @MainActor final class GentleWaterScenario: ScenarioProtocol {
      let descriptor = ScenarioDescriptor(
        id: "cap.reminder.water",
        category: "reminder",
        track: .foreground,
        initiative: .scheduledGentle,
        priority: 72,
        triggers: [ScenarioTrigger(signalKind: "schedule.water")]
      )
      var runCount = 0
      func execute(context: ScenarioContext, trigger: PetSignal) async {
        runCount += 1
        _ = context.perform(intent: "cue.probe")
        await context.wait(seconds: 2.0)
      }
    }

    @MainActor final class StrictAlarmScenario: ScenarioProtocol {
      let descriptor = ScenarioDescriptor(
        id: "cap.reminder.alarm",
        category: "reminder",
        track: .foreground,
        initiative: .scheduledStrict,
        priority: 82,
        triggers: [ScenarioTrigger(signalKind: "schedule.alarm")]
      )
      var runCount = 0
      func execute(context: ScenarioContext, trigger: PetSignal) async {
        runCount += 1
        _ = context.perform(intent: "cue.urgent")
      }
    }

    let pack = CharacterPackManifest(
      packId: "sched_pack",
      displayName: "Sched",
      forms: [
        "default": FormManifest(
          formId: "default",
          displayName: "D",
          defaultIntentId: "idle.base",
          intents: [
            "idle.base": PerformanceRecipe(intentId: "idle.base", channels: [.pose]),
            "cue.probe": PerformanceRecipe(intentId: "cue.probe", channels: [.pose]),
            "cue.urgent": PerformanceRecipe(intentId: "cue.urgent", channels: [.pose]),
          ]
        ),
      ]
    )
    let registry = PackRegistry()
    registry.registerInMemoryPack(pack, layer: .builtIn)

    // Even in SILENT chat mode, scheduled gentle reminders MUST fire when NOT busy,
    // and DEFER cleanly while in a fullscreen meeting!
    let policy = PolicyGate(
      config: PolicyConfig(initiativeLevel: .silent),
      focusState: FocusState(isFullscreenMediaOrMeeting: true)
    )
    let kernel = PetKernel(policyGate: policy, packRegistry: registry)
    let stage = MockStageAdapter()
    let gentle = GentleWaterScenario()
    let strict = StrictAlarmScenario()
    kernel.registerStage(stage)
    kernel.registerScenario(gentle)
    kernel.registerScenario(strict)
    kernel.start()

    // 1. During fullscreen meeting: gentle defers, strict fires immediately!
    kernel.emitSignal(PetSignal(kind: "schedule.water", source: .capabilityModule, dedupeKey: "water", ttlMs: 60_000))
    try await Task.sleep(nanoseconds: 35_000_000)
    XCTAssertEqual(gentle.runCount, 0)
    XCTAssertEqual(kernel.director.deferredSignalCount, 1)

    kernel.emitSignal(PetSignal(kind: "schedule.alarm", source: .capabilityModule))
    try await Task.sleep(nanoseconds: 35_000_000)
    XCTAssertEqual(strict.runCount, 1, "Strict alarm must fire on time even during silent + meeting")

    // 2. Exit meeting -> deferred gentle reminder flushes & starts running even in silent chat mode!
    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = false }
    try await Task.sleep(nanoseconds: 45_000_000)
    XCTAssertEqual(gentle.runCount, 1)
    XCTAssertEqual(kernel.director.activeScenarioId(on: .foreground), "cap.reminder.water")

    // 3. Hot-unregistering running capability scenario MUST immediately cancel it and restore idle!
    kernel.unregisterScenario(id: "cap.reminder.water")
    try await Task.sleep(nanoseconds: 30_000_000)
    XCTAssertNil(kernel.director.activeScenarioId(on: .foreground))
    XCTAssertEqual(stage.composedStates.last?.pose?.resolvedIntent, "idle.base")
    kernel.stop()
  }

  func testMultiHopTransitionRouterReversibleEdgesAndDecisionAuditLog() {
    let form = FormManifest(
      formId: "adult_naiwa",
      displayName: "成年奶蛙",
      defaultIntentId: "idle.front",
      intents: [
        "idle.front": PerformanceRecipe(intentId: "idle.front", frameAssets: ["clips/idle/f000.webp"], frameRate: 24, facing: .front, looping: true),
        "think.front": PerformanceRecipe(intentId: "think.front", frameAssets: ["clips/think/f000.webp"], frameRate: 24, facing: .front, looping: true),
        "walk.normal": PerformanceRecipe(intentId: "walk.normal", frameAssets: ["clips/walk/f000.webp"], frameRate: 24, facing: .left, looping: true),
        "walk.strut": PerformanceRecipe(intentId: "walk.strut", frameAssets: ["clips/strut/f000.webp"], frameRate: 16, facing: .left, looping: true),
        "dance.hip": PerformanceRecipe(intentId: "dance.hip", frameAssets: ["clips/dance/f000.webp"], frameRate: 24, facing: .front, looping: true),
      ],
      transitions: [
        PoseTransitionSpec(
          fromIntent: "idle.front", toIntent: "think.front",
          viaFrames: ["clips/t1/a.webp", "clips/t1/b.webp"], frameRate: 24, blendDuration: 0.06, springImpulse: 0,
          clipLabel: "起手托腮", reverseClipLabel: "放下手回待机", reversible: true
        ),
        PoseTransitionSpec(
          fromIntent: "think.front", toIntent: "walk.normal",
          viaFrames: ["clips/t2/a.webp", "clips/t3/a.webp"], frameRate: 24, blendDuration: 0.06, springImpulse: 0,
          segments: [
            TransitionSegmentSpec(label: "拿定主意转左", frames: ["clips/t2/a.webp"], frameRate: 24, mirrorsTravel: true),
            TransitionSegmentSpec(label: "挺胸起步", frames: ["clips/t3/a.webp"], frameRate: 24, mirrorsTravel: true),
          ]
        ),
        PoseTransitionSpec(
          fromIntent: "walk.normal", toIntent: "walk.strut",
          viaFrames: ["clips/t4/a.webp"], frameRate: 24, blendDuration: 0.06, springImpulse: 0,
          clipLabel: "常步渐入拽步"
        ),
        PoseTransitionSpec(
          fromIntent: "walk.strut", toIntent: "idle.front",
          viaFrames: ["clips/t5/a.webp"], frameRate: 24, blendDuration: 0.06, springImpulse: 0,
          clipLabel: "刹住回待机"
        ),
        PoseTransitionSpec(
          fromIntent: "idle.front", toIntent: "dance.hip",
          viaFrames: ["clips/t6/a.webp"], frameRate: 24, blendDuration: 0.06, springImpulse: 0,
          clipLabel: "正面待机进舞"
        ),
        PoseTransitionSpec(
          fromIntent: "dance.hip", toIntent: "idle.front",
          viaFrames: ["clips/t7/a.webp"], frameRate: 24, blendDuration: 0.06, springImpulse: 0,
          clipLabel: "跳完收势回待机"
        ),
      ]
    )

    let registry = PackRegistry()
    registry.registerInMemoryPack(CharacterPackManifest(packId: "test.multihop", displayName: "Test", forms: ["adult_naiwa": form]), layer: .builtIn)
    XCTAssertTrue(registry.validationIssues.isEmpty, "\(registry.validationIssues)")

    // 1. Reversible edge synthesizes reversed frames cleanly
    let rev = registry.resolveTransition(from: "think.front", to: "idle.front", forFormId: "adult_naiwa")
    XCTAssertEqual(rev?.viaFrames, ["clips/t1/b.webp", "clips/t1/a.webp"])
    XCTAssertEqual(rev?.resolvedSegments.first?.label, "放下手回待机")

    // 2. BFS multi-hop route from dance.hip -> walk.strut spans 4 hops with all 5 segments in order
    let multi = registry.resolveTransition(from: "dance.hip", to: "walk.strut", forFormId: "adult_naiwa")
    XCTAssertEqual(multi?.routedPath, ["dance.hip", "idle.front", "think.front", "walk.normal", "walk.strut"])
    XCTAssertEqual(multi?.resolvedSegments.map(\.label), ["跳完收势回待机", "起手托腮", "拿定主意转左", "挺胸起步", "常步渐入拽步"])
    XCTAssertEqual(multi?.viaFrames, ["clips/t7/a.webp", "clips/t1/a.webp", "clips/t1/b.webp", "clips/t2/a.webp", "clips/t3/a.webp", "clips/t4/a.webp"])

    // 3. PetKernel.transitionPrimaryActor drives compositor & records decision log
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let first = kernel.transitionPrimaryActor(toIntent: "dance.hip", reason: "inspector")
    XCTAssertEqual(first?.pose?.resolvedIntent, "dance.hip")
    XCTAssertEqual(first?.transition?.routedPath, ["idle.front", "dance.hip"])

    let second = kernel.transitionPrimaryActor(toIntent: "walk.strut", reason: "inspector")
    XCTAssertEqual(second?.pose?.resolvedIntent, "walk.strut")
    XCTAssertEqual(second?.transition?.routedPath, ["dance.hip", "idle.front", "think.front", "walk.normal", "walk.strut"])

    let snap = kernel.makeSnapshot()
    XCTAssertEqual(snap.currentPrimaryIntent, "walk.strut")
    XCTAssertEqual(snap.recentDecisions.count, 2)
    XCTAssertEqual(snap.recentDecisions.first?.segmentLabels, ["跳完收势回待机", "起手托腮", "拿定主意转左", "挺胸起步", "常步渐入拽步"])

    // 4. Path traversal inside TransitionSegmentSpec.frames MUST be rejected by ManifestValidator
    let badForm = FormManifest(
      formId: "bad", displayName: "Bad", defaultIntentId: "a",
      intents: ["a": PerformanceRecipe(intentId: "a", visualAsset: "a.png")],
      transitions: [
        PoseTransitionSpec(
          fromIntent: "a", toIntent: "b", frameRate: 24, blendDuration: 0.06,
          segments: [TransitionSegmentSpec(label: "evil", frames: ["../secret.png"], frameRate: 24)]
        )
      ]
    )
    let issues = ManifestValidator.validate(CharacterPackManifest(packId: "bad", displayName: "Bad", forms: ["bad": badForm]))
    XCTAssertTrue(issues.contains { $0.code == "unsafe_transition_asset_path" })
  }

  func testLivingIdleRigValidationAndPlateResolution() throws {
    let sock = EyeSocketSpec(irisCX: 0.43, irisCY: 0.17, irisRX: 0.015, irisRY: 0.02, pupilRX: 0.009, pupilRY: 0.01, travelX: 0.005, travelY: 0.006)
    let rig = LivingIdleRigSpec(
      blinkAsset: "clips/living_idle/blink.webp",
      emotionAssets: ["calm": "clips/living_idle/calm.webp", "happy": "clips/living_idle/happy.webp"],
      eyelessEmotionAssets: ["calm": "clips/living_idle/calm_eyeless.webp"],
      sockets: [sock]
    )
    let calmEye = rig.resolvedPlateAsset(forEmotion: "calm", preferEyeless: true)
    XCTAssertEqual(calmEye.asset, "clips/living_idle/calm_eyeless.webp")
    XCTAssertTrue(calmEye.usesLivePupils)
    XCTAssertEqual(calmEye.sockets.count, 1)

    let happyPlate = rig.resolvedPlateAsset(forEmotion: "happy", preferEyeless: true)
    XCTAssertEqual(happyPlate.asset, "clips/living_idle/happy.webp")
    XCTAssertFalse(happyPlate.usesLivePupils)

    let fallback = rig.resolvedPlateAsset(forEmotion: "unknown", preferEyeless: true)
    XCTAssertEqual(fallback.asset, "clips/living_idle/calm_eyeless.webp")
    XCTAssertTrue(fallback.usesLivePupils)

    // Path traversal inside LivingIdleRigSpec MUST be rejected by ManifestValidator
    let unsafeRig = LivingIdleRigSpec(
      blinkAsset: "../escape.webp",
      emotionAssets: ["calm": "clips/living_idle/calm.webp"],
      eyelessEmotionAssets: ["calm": "/etc/passwd"],
      sockets: [sock]
    )
    let badForm = FormManifest(
      formId: "bad_living",
      displayName: "Bad",
      defaultIntentId: "idle.front",
      livingIdle: unsafeRig,
      intents: ["idle.front": PerformanceRecipe(intentId: "idle.front", visualAsset: "clips/living_idle/calm.webp")]
    )
    let issues = ManifestValidator.validate(CharacterPackManifest(packId: "bad_living", displayName: "Bad", forms: ["bad_living": badForm]))
    XCTAssertGreaterThanOrEqual(issues.filter { $0.code == "unsafe_living_idle_asset_path" }.count, 2)
  }
}

private final class ClockBox: @unchecked Sendable {
  var nowMs: Int64
  init(nowMs: Int64) { self.nowMs = nowMs }
}
