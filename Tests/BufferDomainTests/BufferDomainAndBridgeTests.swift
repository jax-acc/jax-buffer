import BufferDomain
import Foundation
import PetCore
import PetScenarios
import SettingsDomain
import XCTest

@MainActor
private final class ShakeSpitOutDemoScenario: ScenarioProtocol {
  let descriptor = ScenarioDescriptor(
    id: "test.shake_spit_out",
    category: "physical",
    track: .foreground,
    initiative: .userTriggered,
    priority: 85,
    triggers: [
      ScenarioTrigger(
        signalKind: "input.shake.high_freq",
        guardPredicate: .blackboard(key: "buffer.bellyCount", op: .gt, value: .number(0))
      ),
    ]
  )

  func execute(context: ScenarioContext, trigger: PetSignal) async {
    context.emitHostCommand(HostCommand(name: BufferHostCommandName.spitOutLatest))
  }
}

@MainActor
final class BufferDomainAndBridgeTests: XCTestCase {
  func testReorderDeliveryPreferenceAndDecoupledPetCoreCommandLoop() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("buffer_v2_\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let persistence = FileBufferPersistence(fileURL: tmp)
    let store = BufferStore(persistence: persistence)

    let a = try XCTUnwrap(store.createItem(text: "卡片 A"))
    let b = try XCTUnwrap(store.createItem(text: "卡片 B"))
    let c = try XCTUnwrap(store.createItem(text: "卡片 C"))
    XCTAssertEqual(store.canvasItems.map(\.id), [c.id, b.id, a.id])

    // 1. Explicit drag-reorder persists order cleanly
    store.reorderCanvasItems(orderedIds: [a.id, c.id, b.id])
    XCTAssertEqual(store.canvasItems.map(\.id), [a.id, c.id, b.id])

    // 2. Default delivery keeps item on canvas
    XCTAssertFalse(store.preferences.autoSwallowAfterDelivery)
    store.markItemDelivered(itemId: a.id)
    XCTAssertEqual(store.canvasItems.count, 3)

    // 3. Enabling autoSwallowAfterDelivery moves delivered item directly into belly
    store.preferences.autoSwallowAfterDelivery = true
    store.markItemDelivered(itemId: b.id)
    XCTAssertEqual(store.canvasItems.count, 2)
    XCTAssertEqual(store.bellyItems.map(\.id), [b.id])

    // 4. Bridge syncs backlog to PetCore blackboard and honors HostCommand `buffer.spitOutLatest`
    let kernel = PetKernel()
    let bridge = BufferPetBridge(store: store)
    kernel.registerProducer(bridge)
    kernel.addHostCommandHandler(bridge)
    kernel.registerScenario(ShakeSpitOutDemoScenario())
    kernel.start()

    XCTAssertEqual(kernel.blackboard.value(for: "buffer.canvasCount")?.intValue, 2)
    XCTAssertEqual(kernel.blackboard.value(for: "buffer.bellyCount")?.intValue, 1)

    kernel.emitSignal(PetSignal(kind: "input.shake.high_freq", source: .localUser))
    try await Task.sleep(nanoseconds: 60_000_000)

    XCTAssertEqual(store.canvasItems.count, 3)
    XCTAssertEqual(store.bellyItems.count, 0)
    XCTAssertEqual(store.lastHighlightedItemId, b.id)

    let reloaded = BufferStore(persistence: persistence)
    XCTAssertTrue(reloaded.preferences.autoSwallowAfterDelivery)
    XCTAssertEqual(reloaded.canvasItems.count, 3)
    XCTAssertEqual(reloaded.canvasItems.first?.id, b.id)
  }

  func testUnifiedSettingsStorePersistenceCorruptRecoveryModuleExtensionsAndLiveSync() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings_v2_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let settingsURL = dir.appendingPathComponent("settings_v2.json")
    try Data("corrupted!!".utf8).write(to: settingsURL)

    // 1. Corrupt settings file backs up to .bak and recovers safely to defaults (pure Pet Core: enabledModules empty!)
    let persistence = FileSettingsPersistence(fileURL: settingsURL)
    let settingsStore = SettingsStore(persistence: persistence)
    XCTAssertTrue(settingsStore.diagnostics.contains { $0.code == "settings_recovered_from_corrupt" })
    XCTAssertTrue(settingsStore.settings.enabledModules.isEmpty, "Default Pet-Core install must start with zero plugins enabled")
    let dirFiles = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    XCTAssertTrue(dirFiles.contains { $0.hasPrefix("settings_v2.corrupt.") && $0.hasSuffix(".bak") })

    // 2. Live 0ms sync to PetKernel + decoupled typed module settings (`BufferPreferences`) + module toggles
    let kernel = PetKernel()
    let bufferStore = BufferStore()
    settingsStore.observe { next in
      kernel.updatePolicy { $0 = next.petPolicy }
      if let prefs = settingsStore.decodeModuleSettings(BufferPreferences.self, moduleId: "buffer_charge") {
        bufferStore.preferences = prefs
      }
    }

    settingsStore.update {
      $0.petPolicy.initiativeLevel = .silent
      $0.petPresentation.audioVolume = 0.25
    }
    settingsStore.setModuleEnabled("buffer_charge", enabled: true)
    settingsStore.setModuleEnabled("wellness_reminder", enabled: true)
    settingsStore.encodeModuleSettings(BufferPreferences(autoSwallowAfterDelivery: true), moduleId: "buffer_charge")
    settingsStore.setModuleValue(.number(25), moduleId: "pomodoro", key: "minutes")

    XCTAssertEqual(kernel.policyGate.config.initiativeLevel, .silent)
    XCTAssertTrue(settingsStore.isModuleEnabled("buffer_charge"))
    XCTAssertTrue(settingsStore.isModuleEnabled("wellness_reminder"))
    XCTAssertTrue(bufferStore.preferences.autoSwallowAfterDelivery)
    XCTAssertEqual(settingsStore.moduleValue(moduleId: "pomodoro", key: "minutes")?.intValue, 25)

    // 3. Reload from disk -> enabledModules & typed module settings survive restart!
    let reloaded = SettingsStore(persistence: persistence)
    XCTAssertEqual(reloaded.settings.petPolicy.initiativeLevel, .silent)
    XCTAssertTrue(reloaded.isModuleEnabled("buffer_charge"))
    XCTAssertEqual(reloaded.decodeModuleSettings(BufferPreferences.self, moduleId: "buffer_charge")?.autoSwallowAfterDelivery, true)
    XCTAssertEqual(reloaded.settings.petPresentation.audioVolume, 0.25, accuracy: 0.001)
    XCTAssertEqual(reloaded.moduleValue(moduleId: "pomodoro", key: "minutes")?.intValue, 25)

    // 4. Legacy V1 settings JSON with top-level `"buffer"` auto-migrates into `moduleSettings["buffer_charge"]`!
    let legacyURL = dir.appendingPathComponent("legacy_settings.json")
    let legacyJSON = """
    {
      "schemaVersion": 1,
      "buffer": { "autoSwallowAfterDelivery": true, "autoClearBellyAfterDays": 7 }
    }
    """
    try Data(legacyJSON.utf8).write(to: legacyURL)
    let migrated = SettingsStore(persistence: FileSettingsPersistence(fileURL: legacyURL))
    let migratedPrefs = migrated.decodeModuleSettings(BufferPreferences.self, moduleId: "buffer_charge")
    XCTAssertEqual(migratedPrefs?.autoSwallowAfterDelivery, true)
    XCTAssertEqual(migratedPrefs?.autoClearBellyAfterDays, 7)

    // 5. Reset to defaults restores pure Pet Core baseline cleanly (first-install default = .balanced 搭话模式 + unified audio)
    reloaded.resetToDefaults()
    XCTAssertEqual(reloaded.settings.petPolicy.initiativeLevel, .balanced)
    XCTAssertTrue(reloaded.settings.petPolicy.allowAutonomousAudio)
    XCTAssertTrue(reloaded.settings.enabledModules.isEmpty)
    XCTAssertNil(reloaded.moduleValue(moduleId: "pomodoro", key: "minutes"))
  }

  func testLegacyV1BufferMigrationAndSandboxedAttachmentCleanup() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("buffer_mig_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let attDir = dir.appendingPathComponent("attachments", isDirectory: true)
    let thumbDir = dir.appendingPathComponent("thumbnails", isDirectory: true)
    let externalDir = dir.appendingPathComponent("outside_user_docs", isDirectory: true)
    try FileManager.default.createDirectory(at: attDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

    let managedImg = attDir.appendingPathComponent("clip1.png")
    let managedThumb = thumbDir.appendingPathComponent("clip1.jpg")
    let externalSecret = externalDir.appendingPathComponent("important.pdf")
    try Data([1, 2, 3]).write(to: managedImg)
    try Data([4, 5, 6]).write(to: managedThumb)
    try Data([7, 8, 9]).write(to: externalSecret)

    // Write legacy V1 Flutter snapshot (`buffer_state.json`)
    let legacyJSON = """
    {
      "version": 1,
      "items": [
        {
          "id": "v1-active",
          "text": "来自 V1 的活跃卡片",
          "attachments": [],
          "lifecycle": "staged",
          "sentCount": 0,
          "bucketId": null,
          "createdAtMs": 1700000000000,
          "updatedAtMs": 1700000000000
        },
        {
          "id": "v1-belly",
          "text": "来自 V1 肚子里的卡片",
          "attachments": [
            {
              "id": "att-1",
              "name": "clip1.png",
              "path": "\(managedImg.path)",
              "kind": "image",
              "sizeBytes": 3,
              "thumbnailPath": "\(managedThumb.path)"
            },
            {
              "id": "att-ext",
              "name": "important.pdf",
              "path": "\(externalSecret.path)",
              "kind": "file",
              "sizeBytes": 3
            }
          ],
          "lifecycle": "sent",
          "sentCount": 1,
          "bucketId": "done",
          "createdAtMs": 1700000001000,
          "updatedAtMs": 1700000001000
        }
      ]
    }
    """
    let v1URL = dir.appendingPathComponent("buffer_state.json")
    let v2URL = dir.appendingPathComponent("buffer_v2.json")
    try Data(legacyJSON.utf8).write(to: v1URL)

    let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [attDir, thumbDir])
    let persistence = FileBufferPersistence(fileURL: v2URL, legacyV1FileURL: v1URL)
    let store = BufferStore(persistence: persistence, attachmentCleaner: cleaner)

    // 1. Migrated both active & legacy bucket item into V2 cleanly while leaving V1 file untouched
    XCTAssertEqual(store.canvasItems.map(\.id), ["v1-active"])
    XCTAssertEqual(store.bellyItems.map(\.id), ["v1-belly"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: v1URL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: v2URL.path))

    // 2. Emptying belly deletes managed attachment + thumbnail, but NEVER touches outside user files!
    store.emptyBelly()
    XCTAssertTrue(store.bellyItems.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: managedImg.path), "Managed attachment should be reclaimed")
    XCTAssertFalse(FileManager.default.fileExists(atPath: managedThumb.path), "Managed thumbnail should be reclaimed")
    XCTAssertTrue(FileManager.default.fileExists(atPath: externalSecret.path), "Cleaner must never delete files outside managed roots")
  }

  func testOneShotScenarioPersistsCompletionAndSupportsExplicitReplay() async throws {
    @MainActor final class ScenarioFixture: ScenarioProtocol {
      let descriptor = ScenarioDescriptor(
        id: "test.oneShot", category: "test", track: .foreground, initiative: .system,
        priority: 95, cooldownSeconds: 0, triggers: [
          ScenarioTrigger(signalKind: "test.start", guardPredicate: .not(.hasFlag("test.completed"))),
          ScenarioTrigger(signalKind: "test.replay"),
        ]
      )

      func execute(context: ScenarioContext, trigger: PetSignal) async {
        context.emitHostCommand(HostCommand(name: "test.started"))
        let prep = await context.race({
          await context.awaitSignal(timeout: 1) { $0.kind == "test.dismiss" }
        }, {
          await context.wait(seconds: 0.01)
          return true
        })
        if case .first = prep {
          context.emitHostCommand(HostCommand(name: "test.dismissed"))
          return
        }
        context.emitHostCommand(HostCommand(name: "test.ready"))
        while !Task.isCancelled {
          guard let response = await context.awaitSignal(timeout: 0, matching: { signal in
            ["test.inspect", "test.confirm", "test.dismiss"].contains(signal.kind)
          }) else { return }
          switch response.kind {
          case "test.inspect":
            context.emitHostCommand(HostCommand(name: "test.inspected"))
          case "test.confirm":
            _ = context.mutateState(DomainEvent(type: DomainEventType.flagSet, source: .localUser,
              payload: ["key": .string("test.completed")]))
            context.emitHostCommand(HostCommand(name: "test.finished"))
            return
          default:
            context.emitHostCommand(HostCommand(name: "test.dismissed"))
            return
          }
        }
      }
    }

    @MainActor final class RecordingHost: HostCommandHandler {
      var names: [String] = []
      func handleHostCommand(_ command: HostCommand) { names.append(command.name) }

      func waitFor(_ name: String) async throws {
        for _ in 0..<100 where !names.contains(name) {
          try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(names.contains(name), "Missing host command \(name)")
      }
    }

    let persistence = InMemoryProfilePersistence()
    func start(_ host: RecordingHost) -> PetKernel {
      let kernel = PetKernel(statePersistence: persistence)
      kernel.addHostCommandHandler(host)
      kernel.registerScenario(ScenarioFixture())
      kernel.start()
      return kernel
    }
    let host = RecordingHost()
    let first = start(host)
    first.emitSignal(PetSignal(kind: "test.start", source: .localSystem))
    try await host.waitFor("test.ready")
    XCTAssertEqual(host.names, ["test.started", "test.ready"])
    XCTAssertFalse(first.stateStore.profile.flags.contains("test.completed"))
    first.emitSignal(PetSignal(kind: "test.inspect", source: .localUser))
    try await host.waitFor("test.inspected")
    first.emitSignal(PetSignal(kind: "test.confirm", source: .localUser))
    try await host.waitFor("test.finished")
    XCTAssertTrue(first.stateStore.profile.flags.contains("test.completed"))
    first.stop()

    let replayHost = RecordingHost()
    let cold = start(replayHost)
    defer { cold.stop() }
    XCTAssertTrue(cold.stateStore.profile.flags.contains("test.completed"))
    cold.emitSignal(PetSignal(kind: "test.start", source: .localSystem))
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertTrue(replayHost.names.isEmpty)
    cold.emitSignal(PetSignal(kind: "test.replay", source: .localUser))
    try await replayHost.waitFor("test.ready")
    cold.emitSignal(PetSignal(kind: "test.dismiss", source: .localUser))
    try await replayHost.waitFor("test.dismissed")
    XCTAssertFalse(replayHost.names.contains("test.finished"))
  }

  func testNativeWindowThemesMatchTheDesignStandard() throws {
    let (_, registry) = try bundledBuiltInPack()
    XCTAssertEqual(Set(registry.themes.keys), ["morning_cream", "midnight_frog"])
    let oatTheme = try XCTUnwrap(registry.themes["morning_cream"])
    XCTAssertEqual(oatTheme.displayName, "燕麦奶纸")
    XCTAssertEqual(oatTheme.appearanceMode, .light)
    XCTAssertEqual(oatTheme.windowCornerRadius, 10.0)
    XCTAssertEqual(oatTheme.surfaceCornerRadius, 6.0)
    XCTAssertEqual(oatTheme.windowBackgroundHex.uppercased(), "#F6F2E8")
    XCTAssertEqual(oatTheme.accentPrimaryHex.uppercased(), "#D89A16")

    let charcoalTheme = try XCTUnwrap(registry.themes["midnight_frog"])
    XCTAssertEqual(charcoalTheme.displayName, "柔雾夜炭")
    XCTAssertEqual(charcoalTheme.appearanceMode, .dark)
    XCTAssertEqual(charcoalTheme.windowCornerRadius, 10.0)
    XCTAssertEqual(charcoalTheme.surfaceCornerRadius, 6.0)
    XCTAssertEqual(charcoalTheme.windowBackgroundHex.uppercased(), "#1D1C19")
    XCTAssertEqual(charcoalTheme.accentPrimaryHex.uppercased(), "#F0C64A")

  }

  func testPickupShakeSpitOutScenarioEndToEndWithBlackboard() async throws {
    @MainActor final class RecordingStage: StageAdapter {
      let stageId = "stage.test.physical"
      var isActive = true
      var intents: [String] = []
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) {
        if let id = state.pose?.resolvedIntent {
          intents.append(id)
        }
      }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {}
    }

    let registry = makeScenarioRegistry()

    let store = BufferStore(persistence: InMemoryBufferPersistence())
    let snack = try XCTUnwrap(store.createItem(text: "肚子里的一条能量"))
    store.swallowItems(ids: [snack.id])
    XCTAssertEqual(store.bellyItems.count, 1)
    XCTAssertEqual(store.canvasItems.count, 0)

    let kernel = PetKernel(packRegistry: registry)
    let bridge = BufferPetBridge(store: store)
    let stage = RecordingStage()
    kernel.registerProducer(bridge)
    kernel.addHostCommandHandler(bridge)
    kernel.registerStage(stage)
    kernel.registerScenario(PickupLiftAndShakeScenario(waitDropTimeoutSeconds: 3.0, dropRecoverySeconds: 0.05))
    kernel.start()

    XCTAssertEqual(kernel.blackboard.value(for: BlackboardKey.bufferBellyCount)?.intValue, 1)

    // 1. Grab / pickup actor -> enters physical.lifted
    kernel.blackboard.set(.string("desktop"), for: BlackboardKey.stageMode)
    kernel.emitSignal(PhysicalGestureEvent.pickupStart(x: 200, y: 200).toSignal())
    try await Task.sleep(nanoseconds: 40_000_000)
    XCTAssertEqual(stage.intents.last, "physical.lifted")

    // 1b. Shake in desktop floating mode -> playful shakeFloating ONLY (must NOT blindly spit!)
    kernel.emitSignal(PhysicalGestureEvent.highFreqShake(reversals: 5, peakSpeed: 980).toSignal())
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(store.bellyItems.count, 1)
    XCTAssertTrue(stage.intents.contains("physical.shakeFloating"))

    // 2. Vigorous mid-air shake in WINDOW mode -> bellyCount > 0 -> HostCommand("buffer.spitOutLatest", animateTrajectory: true) restores item!
    var animatedSpitInvoked = false
    bridge.onAnimatedSpitOutRequested = { commit in
      animatedSpitInvoked = true
      _ = commit()
    }
    kernel.blackboard.set(.string("window"), for: BlackboardKey.stageMode)
    kernel.emitSignal(PhysicalGestureEvent.highFreqShake(reversals: 5, peakSpeed: 980).toSignal())
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertTrue(animatedSpitInvoked)
    XCTAssertEqual(store.bellyItems.count, 0)
    XCTAssertEqual(store.canvasItems.count, 1)
    XCTAssertEqual(store.canvasItems.first?.id, snack.id)
    XCTAssertEqual(kernel.blackboard.value(for: BlackboardKey.bufferBellyCount)?.intValue, 0)
    XCTAssertTrue(stage.intents.contains("physical.shakeSpit"))

    // 3. Second mid-air shake while belly is now empty -> physical.shakeEmpty
    kernel.emitSignal(PhysicalGestureEvent.highFreqShake(reversals: 4, peakSpeed: 880).toSignal())
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertTrue(stage.intents.contains("physical.shakeEmpty"))

    // 4. Release / drop -> physical.dropped -> clean return to idle.base
    kernel.emitSignal(PhysicalGestureEvent.pickupDrop(x: 200, y: 200, releaseSpeedX: 0, releaseSpeedY: 0).toSignal())
    try await Task.sleep(nanoseconds: 140_000_000)
    XCTAssertTrue(stage.intents.contains("physical.dropped"))
    XCTAssertEqual(stage.intents.last, "idle.base")
    XCTAssertEqual(kernel.stateStore.profile.metrics["pickups"], 1)

    kernel.stop()
  }

  func testScene3DualTrackAmbientRestorationAndFocusDeferredCoalescing() async throws {
    @MainActor final class CapturingStage: StageAdapter {
      let stageId = "stage.test.scene3"
      var isActive = true
      var states: [ComposedActorState] = []
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) {
        states.append(state)
      }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {}
    }

    let registry = makeScenarioRegistry()

    let policy = PolicyGate(config: PolicyConfig(
      initiativeLevel: .balanced,
      autonomousCooldownSeconds: 0,
      suppressAutonomousWhileFocused: true,
      allowAutonomousAudio: false
    ))
    let kernel = PetKernel(policyGate: policy, packRegistry: registry)
    let stage = CapturingStage()
    kernel.registerStage(stage)
    kernel.registerScenario(CodingCompanionAmbientScenario(holdSeconds: 10))
    kernel.registerScenario(MeetingQuietAmbientScenario(holdSeconds: 10))
    kernel.registerScenario(NeutralAmbientReturnScenario())
    kernel.registerScenario(GentlePetScenario(holdSeconds: 0.08))
    kernel.registerScenario(AutonomousCompanionCheckInScenario(cooldownSeconds: 0, bubbleHoldSeconds: 0.08))
    kernel.start()

    // 1. Coding context activates ambient.coding on .ambient track
    kernel.blackboard.set(.string(AppContextCategory.coding.rawValue), for: BlackboardKey.frontmostAppCategory)
    kernel.emitSignal(PetSignal(kind: SceneSignalKind.appContextChanged, source: .localSystem))
    try await Task.sleep(nanoseconds: 45_000_000)
    XCTAssertEqual(stage.states.last?.pose?.resolvedIntent, "ambient.coding")

    // 2. Foreground gentle pet overlays reaction.shy and restores ambient.coding intact when finished
    kernel.emitSignal(PhysicalGestureEvent.gentlePet(durationSeconds: 1.2, reversals: 2).toSignal())
    try await Task.sleep(nanoseconds: 30_000_000)
    XCTAssertEqual(stage.states.last?.pose?.resolvedIntent, "reaction.shy")
    try await Task.sleep(nanoseconds: 110_000_000)
    XCTAssertEqual(stage.states.last?.pose?.resolvedIntent, "ambient.coding")
    XCTAssertNil(stage.states.last?.bubble)

    // 3. Focus protection defers & deduplicates 3 autonomous pulses into 1; releasing focus overlays bubble-only on ambient.coding
    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = true }
    for tag in ["a", "b", "c"] {
      kernel.emitSignal(PetSignal(
        kind: SceneSignalKind.autonomousCheckIn,
        source: .localSystem,
        payload: ["tag": .string(tag)],
        dedupeKey: "autonomous.checkin",
        ttlMs: 60_000
      ))
    }
    XCTAssertEqual(kernel.director.deferredSignalCount, 1)
    XCTAssertNil(stage.states.last?.bubble)

    kernel.updateFocusState { $0.isFullscreenMediaOrMeeting = false }
    try await Task.sleep(nanoseconds: 45_000_000)
    XCTAssertEqual(stage.states.last?.pose?.resolvedIntent, "ambient.coding", "Bubble-only checkin must keep ambient.coding pose")
    XCTAssertNotNil(stage.states.last?.bubble?.resolvedText)
    XCTAssertNil(stage.states.last?.oneShotAudioURL)

    // 4. Returning to general desktop clears ambient track back to idle.base (fixture rest pose)
    try await Task.sleep(nanoseconds: 100_000_000)
    kernel.blackboard.set(.string(AppContextCategory.general.rawValue), for: BlackboardKey.frontmostAppCategory)
    kernel.emitSignal(PetSignal(kind: SceneSignalKind.appContextChanged, source: .localSystem))
    try await Task.sleep(nanoseconds: 45_000_000)
    XCTAssertEqual(stage.states.last?.pose?.resolvedIntent, "idle.base")
    XCTAssertEqual(stage.states.last?.pose?.recipe.visualAsset, "fixture-idle.png")

    kernel.stop()
  }

  func testScene4DataDrivenProgressionEvolutionAndAttachmentBroadcastEndToEnd() async throws {
    @MainActor final class CapturingStage: StageAdapter {
      let stageId = "stage.test.scene4"
      var isActive = true
      var states: [ComposedActorState] = []
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) {
        states.append(state)
      }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {}
    }

    let registry = makeScenarioRegistry()

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("scene4_unit_\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let persistence = FileProfilePersistence(directoryURL: tmpDir, maxJournalLinesBeforeCompaction: 4, maxRetainedIdempotencyIds: 64)

    let store = BufferStore(persistence: InMemoryBufferPersistence())
    let bridge = BufferPetBridge(store: store)
    let kernel = PetKernel(packRegistry: registry, statePersistence: persistence)
    let stage = CapturingStage()

    kernel.registerProducer(bridge)
    kernel.addHostCommandHandler(bridge)
    kernel.registerStage(stage)
    kernel.registerScenario(FeedGrowthLedgerScenario())
    kernel.registerScenario(FormEvolutionCelebrationScenario(celebrationHoldSeconds: 0.08))
    kernel.start()

    XCTAssertEqual(kernel.stateStore.profile.activeFormId, "origin")

    for i in 1...10 {
      let item = try XCTUnwrap(store.createItem(text: "测试条目 #\(i)"))
      store.swallowItems(ids: [item.id])
      try await Task.sleep(nanoseconds: 25_000_000)
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertTrue(kernel.stateStore.profile.unlockedFormIds.contains("middle"))
    XCTAssertFalse(kernel.stateStore.profile.unlockedFormIds.contains("advanced"))
    XCTAssertEqual(kernel.stateStore.profile.activeFormId, "origin", "Low-disturbance evolution must wait for user hatch activation")

    XCTAssertTrue(kernel.activateForm("middle"))
    XCTAssertEqual(kernel.stateStore.profile.activeFormId, "middle")
    XCTAssertTrue(kernel.applyDomainEvent(DomainEvent(type: DomainEventType.metricAdd, source: .localUser,
      payload: ["key": .string("growth_xp"), "delta": .number(70)])))
    XCTAssertTrue(kernel.stateStore.profile.unlockedFormIds.contains("advanced"))
    XCTAssertTrue(kernel.activateForm("advanced"))
    let bonus = try XCTUnwrap(store.createItem(text: "奖励条目"))
    store.swallowItems(ids: [bonus.id])
    try await Task.sleep(nanoseconds: 160_000_000)

    XCTAssertEqual(kernel.stateStore.profile.activeFormId, "decorated")
    XCTAssertTrue(kernel.stateStore.profile.unlockedFormIds.contains("decorated"))
    XCTAssertEqual(kernel.stateStore.profile.equippedAttachments["eyes"], "fixture-badge")
    XCTAssertTrue(stage.states.contains { $0.pose?.resolvedIntent == "progression.evolved" })

    // Equip head_top sprout -> PetKernel immediately broadcasts updated attachments without waiting for next pose!
    XCTAssertTrue(kernel.applyDomainEvent(DomainEvent(
      type: DomainEventType.attachmentEquip,
      source: .localUser,
      payload: ["slot": .string("head_top"), "attachmentId": .string("fixture-marker")]
    )))
    XCTAssertEqual(stage.states.last?.equippedAttachments["head_top"], "fixture-marker")
    XCTAssertEqual(stage.states.last?.equippedAttachments["eyes"], "fixture-badge")

    // Verify journal compaction & cold restart persistence
    XCTAssertTrue(FileManager.default.fileExists(atPath: persistence.compactedIdsURL.path))
    let reloaded = PetStateStore(persistence: persistence, progressionGraph: registry.progressionGraph)
    XCTAssertEqual(reloaded.profile.activeFormId, "decorated")
    XCTAssertEqual(reloaded.profile.equippedAttachments["eyes"], "fixture-badge")
    XCTAssertEqual(reloaded.profile.equippedAttachments["head_top"], "fixture-marker")

    kernel.stop()
  }

  func testScene5MultimodalAttachmentVaultDeliveryCelebrationAndHotKeySettings() async throws {
    let fm = FileManager.default
    let tmpDir = fm.temporaryDirectory.appendingPathComponent("scene5_unit_\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: tmpDir) }
    try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

    // 1. Default backend is 2.5D and GlobalHotKeySpec decodes backwards-compatibly
    XCTAssertEqual(PetPresentationSettings().rendererBackend, "2.5d")
    XCTAssertEqual(GeneralSettings().globalHotKey, .optionSpace)
    let legacyJSON = #"{"launchAtLogin":true,"showMenuBarBadge":true,"windowPinned":false,"doubleClickOutsideToCollapse":true,"doubleClickTitlebarToCollapse":true}"#
    let decodedGeneral = try JSONDecoder().decode(GeneralSettings.self, from: Data(legacyJSON.utf8))
    XCTAssertTrue(decodedGeneral.launchAtLogin)
    XCTAssertEqual(decodedGeneral.globalHotKey, .optionSpace)

    // 2. AttachmentVault real PNG image ingestion + thumbnail generation + generic file ingestion
    let vault = AttachmentVault(baseDirectory: tmpDir)
    let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [vault.attachmentsDirectory, vault.thumbnailsDirectory])
    let store = BufferStore(
      persistence: FileBufferPersistence(fileURL: tmpDir.appendingPathComponent("buffer_v2.json")),
      attachmentCleaner: cleaner
    )

    // Minimal valid 1x1 PNG bytes
    let tinyPNG = Data([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
      0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
      0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00,
      0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ])
    let imgAtt = try vault.ingestImageData(tinyPNG, suggestedName: "clip.png")
    XCTAssertEqual(imgAtt.kind, .image)
    XCTAssertTrue(fm.fileExists(atPath: imgAtt.path))
    let thumbPath = try XCTUnwrap(imgAtt.thumbnailPath)
    XCTAssertTrue(fm.fileExists(atPath: thumbPath))

    let externalDoc = tmpDir.appendingPathComponent("user_original.pdf")
    try Data("%PDF-1.4".utf8).write(to: externalDoc)
    let docAtt = try vault.ingestFile(at: externalDoc)
    XCTAssertEqual(docAtt.kind, .file)
    XCTAssertTrue(fm.fileExists(atPath: docAtt.path))

    // 3. Decoupled BufferDeliveryCelebrationScenario increments `deliveries` metric
    let registry = makeScenarioRegistry()
    XCTAssertTrue(registry.validationIssues.filter { $0.severity == .error }.isEmpty)

    let kernel = PetKernel(packRegistry: registry)
    let bridge = BufferPetBridge(store: store)
    kernel.registerProducer(bridge)
    kernel.addHostCommandHandler(bridge)
    kernel.registerScenario(BufferDeliveryCelebrationScenario())
    kernel.start()

    let item = try XCTUnwrap(store.createItem(text: "带附件的 Prompt", attachments: [imgAtt, docAtt]))
    // Verify inline edit, single-attachment delete + managed disk cleanup, and re-attach
    store.updateItemText(itemId: item.id, text: "修改后的 Prompt")
    XCTAssertEqual(store.canvasItems.first(where: { $0.id == item.id })?.text, "修改后的 Prompt")
    XCTAssertTrue(store.removeAttachment(fromItemId: item.id, attachmentId: docAtt.id))
    XCTAssertFalse(fm.fileExists(atPath: docAtt.path))
    XCTAssertTrue(fm.fileExists(atPath: externalDoc.path))
    XCTAssertEqual(store.canvasItems.first(where: { $0.id == item.id })?.attachments.count, 1)
    let docAtt2 = try vault.ingestFile(at: externalDoc)
    store.addAttachments(toItemId: item.id, attachments: [docAtt2])
    XCTAssertEqual(store.canvasItems.first(where: { $0.id == item.id })?.attachments.count, 2)

    store.markItemDelivered(itemId: item.id)
    try await Task.sleep(nanoseconds: 80_000_000)
    XCTAssertEqual(Int(kernel.stateStore.profile.metrics["deliveries"] ?? 0), 1)

    // 4. Emptying belly deletes managed copies & thumbnails while preserving user's original external file
    store.swallowItems(ids: [item.id])
    store.emptyBelly()
    XCTAssertFalse(fm.fileExists(atPath: imgAtt.path))
    XCTAssertFalse(fm.fileExists(atPath: thumbPath))
    XCTAssertFalse(fm.fileExists(atPath: docAtt2.path))
    XCTAssertTrue(fm.fileExists(atPath: externalDoc.path))

    kernel.stop()
  }
}
