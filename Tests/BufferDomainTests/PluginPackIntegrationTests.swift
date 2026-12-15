import Foundation
import XCTest
import PetCore
@testable import JaxBufferApp

@MainActor
final class PluginPackIntegrationTests: XCTestCase {
  func testBundledWellnessPackFollowsSettingsLifecycle() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let registry = runtime.kernel.packRegistry
    let capabilities = runtime.capabilityRegistry
    let machine = runtime.autonomyController.stateMachine
    let moduleId = CapabilityModuleId.wellnessReminder
    let formId = "adult_naiwa"
    let intent = "plugin.reminder.water"
    let completeKey = "reminder.complete.water"
    let audio = NativeAudioPlayer.shared
    let previousSuppression = audio.suppressesHardwarePlaybackForTesting
    audio.suppressesHardwarePlaybackForTesting = true
    runtime.kernel.start()
    defer {
      runtime.stop()
      audio.suppressesHardwarePlaybackForTesting = previousSuppression
    }

    XCTAssertFalse(runtime.reminderModule.descriptor.defaultEnabled)
    XCTAssertFalse(capabilities.isEnabled(moduleId))
    XCTAssertFalse(registry.isPluginPackMounted(moduleId: moduleId))
    XCTAssertNil(registry.dialogueCatalog[completeKey])
    XCTAssertFalse(machine.scriptRegistry.hasRegisteredScript(for: intent))
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: moduleId), 0)
    XCTAssertFalse(runtime.scheduler.isTimerRunning)
    let livingIdle = try XCTUnwrap(registry.forms[formId]?.livingIdle)
    XCTAssertNotNil(runtime.capabilityContext.pluginPackDirectory(for: moduleId))

    capabilities.setModuleEnabled(moduleId, enabled: true)
    XCTAssertTrue(capabilities.isEnabled(moduleId))
    XCTAssertTrue(registry.isPluginPackMounted(moduleId: moduleId))
    XCTAssertEqual(registry.forms[formId]?.livingIdle, livingIdle)
    XCTAssertEqual(registry.dialogueCatalog[completeKey]?.count, 3)
    XCTAssertEqual(registry.resolvePerformance(intentId: intent, forFormId: formId)?.resolvedIntent, "emotion.happy")
    XCTAssertEqual(registry.resolvePerformance(intentId: "plugin.reminder.milestone", forFormId: formId)?.resolvedIntent, "dance.hip")
    XCTAssertEqual(registry.resolvePerformance(intentId: "plugin.reminder.milestone_grand", forFormId: formId)?.resolvedIntent, "emotion.laugh")
    XCTAssertTrue(machine.scriptRegistry.hasRegisteredScript(for: intent))
    XCTAssertEqual(machine.sceneDialogueLines?("reminder.poke.water"), ["别戳啦，水杯都要晃洒咯…"])
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: moduleId), 2)
    XCTAssertTrue(runtime.scheduler.isTimerRunning)
    XCTAssertTrue(registry.validationIssues.isEmpty, "\(registry.validationIssues)")

    capabilities.setModuleEnabled(moduleId, enabled: false)
    XCTAssertFalse(capabilities.isEnabled(moduleId))
    XCTAssertFalse(registry.isPluginPackMounted(moduleId: moduleId))
    XCTAssertEqual(registry.forms[formId]?.livingIdle, livingIdle)
    XCTAssertNil(registry.dialogueCatalog[completeKey])
    XCTAssertNil(registry.forms[formId]?.fallbackIntents[intent])
    XCTAssertFalse(machine.scriptRegistry.hasRegisteredScript(for: intent))
    XCTAssertNil(machine.sceneDialogueLines?("reminder.poke.water"))
    XCTAssertEqual(runtime.scheduler.scheduledRuleCount, 0)
    XCTAssertFalse(runtime.scheduler.isTimerRunning)
    XCTAssertEqual(runtime.reminderModule.deliveryCoordinator.pendingCount, 0)
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: moduleId), 0)
    XCTAssertTrue(registry.validationIssues.isEmpty, "\(registry.validationIssues)")
  }

  func testUnmountWhilePluginClipIsPlayingDropsStageAndAudioReferences() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let context = runtime.capabilityContext
    let registry = runtime.kernel.packRegistry
    let stage = runtime.floatingStage
    let audio = NativeAudioPlayer.shared
    let previousAudioSettings = (audio.isEnabled, audio.isContextSilenced, audio.suppressesHardwarePlaybackForTesting, audio.volume)
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
      stage.setActive(false)
      runtime.stop()
      audio.unloadPluginAudio(owner: "demo")
      audio.apply(enabled: previousAudioSettings.0, volume: previousAudioSettings.3)
      audio.isContextSilenced = previousAudioSettings.1
      audio.suppressesHardwarePlaybackForTesting = previousAudioSettings.2
      try? files.removeItem(at: root)
    }

    audio.apply(enabled: true, volume: 0.55)
    audio.isContextSilenced = false
    audio.suppressesHardwarePlaybackForTesting = true
    let builtIn = try XCTUnwrap(AppRuntimeBootstrap.locateBuiltInPackDirectory())
    let clipDestination = root.appendingPathComponent("images/clips/drink.webp")
    try files.createDirectory(at: clipDestination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.copyItem(at: builtIn.appendingPathComponent("images/clips/t_idle_to_happy.webp"), to: clipDestination)
    try files.copyItem(at: builtIn.appendingPathComponent(PetFoleyCue.qbeBead.relativeAssetPath),
                       to: root.appendingPathComponent("ping.wav"))
    let intent = "plugin.demo.drink"
    let clip = "plugin://demo/clips/drink.webp"
    let form = FormManifest(
      formId: "adult_naiwa", displayName: "", defaultIntentId: "",
      intents: [intent: .init(intentId: intent, clipAsset: clip, frameRate: 60, audioKey: "demo.ping", looping: true)],
      transitions: [.init(fromIntent: intent, toIntent: "idle.front", segments: [.init(label: "plugin exit", clipAsset: clip)])]
    )
    let manifest = CharacterPackManifest(
      packId: "plugin.demo", displayName: "Demo", forms: ["adult_naiwa": form],
      audioFiles: ["demo.ping": "plugin://demo/ping.wav"]
    )
    try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("pack.json"))
    let script = PetSceneScript(
      intentId: intent, displayName: "Drink", playbackKind: .sustained(defaultHoldMinSeconds: 5, defaultHoldMaxSeconds: 5, manualHoldSeconds: 5),
      pokePolicy: .ignore, petRubPolicy: .ignore, qbePolicy: nil
    )
    XCTAssertTrue(context.mountPluginAssets(moduleId: "demo", packDirectory: root, sceneScripts: [script]))
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: "demo"), 1)
    audio.isContextSilenced = true
    XCTAssertFalse(audio.playPluginAudio(owner: "demo", cueKey: "demo.ping"))
    audio.isContextSilenced = false
    XCTAssertTrue(audio.playPluginAudio(owner: "demo", cueKey: "demo.ping"))
    XCTAssertEqual(audio.lastPlayedPluginAudioForTesting?.owner, "demo")
    XCTAssertEqual(audio.lastPlayedPluginAudioForTesting?.cueKey, "demo.ping")

    stage.setActive(true)
    runtime.autonomyController.triggerManualState(intent, holdSeconds: 5, suppressThought: true)
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, intent)
    let playing = try XCTUnwrap(stage.primaryPlaybackTelemetry)
    XCTAssertEqual(playing.intentId, intent)
    XCTAssertGreaterThan(playing.frameCount, 1)
    XCTAssertNotNil(registry.resolveSafeVisualURL(named: clip))

    context.unmountPluginAssets(moduleId: "demo")

    XCTAssertEqual(runtime.kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    XCTAssertEqual(runtime.autonomyController.stateMachine.phase, .resting)
    XCTAssertEqual(stage.primaryPlaybackTelemetry?.intentId, "idle.front")
    XCTAssertFalse(stage.primaryPlaybackTelemetry?.queuedLabels.contains("plugin exit") ?? true)
    XCTAssertEqual(runtime.kernel.makeSnapshot().recentDecisions.first?.segmentLabels, [])
    XCTAssertFalse(registry.isPluginPackMounted(moduleId: "demo"))
    XCTAssertFalse(runtime.autonomyController.stateMachine.scriptRegistry.hasRegisteredScript(for: intent))
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: "demo"), 0)
    XCTAssertFalse(audio.playPluginAudio(owner: "demo", cueKey: "demo.ping"))
    XCTAssertNil(registry.resolveSafeVisualURL(named: clip))
    XCTAssertNil(registry.resolveAudioURL(forKey: "demo.ping"))
  }
}
