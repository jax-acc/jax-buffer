import Foundation
import XCTest
@testable import JaxBufferApp
@testable import PetCore
@testable import SettingsDomain

private final class MockIntegrationBrainProvider: PetBrainModelProvider, @unchecked Sendable {
  let providerId = "provider.mock.integration"
  let displayName = "集成测试模型"
  let supportedKinds: Set<BrainProviderKind> = [.openAICompatible]

  var rawJSON: String
  var delayMilliseconds: Int = 0
  var capturedLastUserMessage: String = ""

  init(rawJSON: String, delayMilliseconds: Int = 0) {
    self.rawJSON = rawJSON
    self.delayMilliseconds = delayMilliseconds
  }

  func complete(
    _ request: BrainCompletionRequest,
    profile: BrainModelProfile,
    apiKey: String?
  ) async throws -> BrainCompletionResponse {
    capturedLastUserMessage = request.messages.last?.content ?? ""
    if delayMilliseconds > 0 {
      try? await Task.sleep(for: .milliseconds(delayMilliseconds))
    }
    return BrainCompletionResponse(rawText: rawJSON, modelUsed: profile.modelId, latencyMs: max(88, delayMilliseconds))
  }
}

@MainActor
final class BrainAdapterIntegrationTests: XCTestCase {
  private func makeAutonomyFixture(
    provider: any PetBrainModelProvider,
    secretStore: InMemoryBrainSecretStore
  ) -> (PetAutonomyController, SettingsStore, PetKernel, DesktopFloatingStageAdapter) {
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let packRegistry = PackRegistry()
    if let pack = AppRuntimeBootstrap.locateBuiltInPackDirectory() {
      packRegistry.registerPackDirectory(pack, layer: .builtIn)
    }
    let theme = ThemeController(packRegistry: packRegistry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: packRegistry)
    if packRegistry.forms["adult_naiwa"] != nil {
      kernel.activateForm("adult_naiwa", force: true)
    }
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    kernel.registerStage(stage)
    let telemetry = DesktopTelemetryProducer()
    let providerRegistry = BrainProviderRegistry(providers: [provider])
    let controller = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry,
      brainSecretStore: secretStore,
      brainProviderRegistry: providerRegistry
    )
    controller.waitsForTransitionQueueBeforeCountdown = false
    return (controller, settings, kernel, stage)
  }

  func testSettingsPersistenceNeverStoresAPIKeysAndPreservesProfileOverrides() throws {
    let mock = MockIntegrationBrainProvider(rawJSON: #"{"action":"emotion.shy","bubble":"嗯…","inner_monologue":"小声","mood_delta":2,"affection_delta":1}"#)
    let secrets = InMemoryBrainSecretStore()
    let (controller, settings, _, _) = makeAutonomyFixture(provider: mock, secretStore: secrets)

    controller.updateBrainConfig { cfg in
      cfg.setBaseURL("https://my-gateway.example/v1", for: "custom_openai")
      cfg.setModelId("gpt-5", for: "custom_openai")
      cfg.privacyRedacted = true
      cfg.autonomyIntervalSeconds = 120
    }
    XCTAssertTrue(controller.saveBrainAPIKey("sk-never-write-to-settings-json", forProfileId: "custom_openai"))
    XCTAssertTrue(controller.isSlowBrainConfigured)

    // Serialize AppSettings to JSON and assert the API key NEVER appears anywhere in settings!
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let encoded = try encoder.encode(settings.settings)
    let jsonText = String(data: encoded, encoding: .utf8) ?? ""
    XCTAssertFalse(jsonText.contains("sk-never-write-to-settings-json"), "API key MUST NEVER leak into AppSettings JSON!")
    XCTAssertTrue(jsonText.contains("https://my-gateway.example/v1"))
    XCTAssertTrue(jsonText.contains("gpt-5"))
    let decodedCfg = settings.decodeModuleSettings(BrainAdapterConfig.self, moduleId: BrainAdapterConfig.moduleKey)
    XCTAssertEqual(decodedCfg?.resolvedActiveProfile.baseURL, "https://my-gateway.example/v1")
    XCTAssertEqual(decodedCfg?.resolvedActiveProfile.modelId, "gpt-5")

    // Switch to DeepSeek and back -> custom OpenAI overrides stay intact!
    controller.selectBrainProfile("deepseek_api")
    XCTAssertEqual(controller.activeBrainProfile.id, "deepseek_api")
    controller.selectBrainProfile("custom_openai")
    XCTAssertEqual(controller.activeBrainProfile.baseURL, "https://my-gateway.example/v1")
    XCTAssertEqual(controller.activeBrainProfile.modelId, "gpt-5")
    XCTAssertTrue(controller.hasBrainAPIKey(forProfileId: "custom_openai"))
  }

  func testDirectChatTriggersWhitelisted60FPSActionMemoryAndCausalTrace() async {
    let mock = MockIntegrationBrainProvider(
      rawJSON: #"{"action":"emotion.happy","bubble":"别突然这么夸我…留下的都是喜欢我的对吧","inner_monologue":"耳朵发烫了，偷偷乐起来","mood_delta":5,"affection_delta":2,"memory_note":"主人今天夸我可爱"}"#
    )
    let secrets = InMemoryBrainSecretStore(initial: ["custom_openai": "sk-placeholder"])
    let (controller, _, kernel, _) = makeAutonomyFixture(provider: mock, secretStore: secrets)

    controller.updateBrainConfig { cfg in
      cfg.setBaseURL("https://custom.gateway.example/v1", for: "custom_openai")
      cfg.setModelId("gpt-5", for: "custom_openai")
      cfg.privacyRedacted = true
    }
    controller.updateObservedWorkspace(appName: "PrivateBankApp", bundleId: "com.bank.app", category: .general, isFullscreen: false)

    let moodBefore = controller.affectState.mood
    let outcome = await controller.sendChatMessageToNaiwa("奶蛙你今天真可爱")

    XCTAssertEqual(outcome?.usedRemoteModel, true)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy")
    XCTAssertGreaterThan(controller.affectState.mood, moodBefore)
    XCTAssertTrue(controller.memorySnapshot.workingItems.contains(where: { $0.detail.contains("主人今天夸我可爱") }))
    XCTAssertEqual(controller.brainChatTurns.count, 2)
    XCTAssertTrue(controller.causalTraces.first?.headline.contains("开心微笑") ?? false)
  }

  func testAutonomousReflectionRejectsDriftedActionAndRespectsFocusLock() async {
    let mock = MockIntegrationBrainProvider(
      rawJSON: #"{"action":"think.front","bubble":"","inner_monologue":"安安静静陪着","mood_delta":1,"affection_delta":0,"memory_note":""}"#
    )
    let secrets = InMemoryBrainSecretStore(initial: ["custom_openai": "sk-placeholder"])
    let (controller, _, kernel, stage) = makeAutonomyFixture(provider: mock, secretStore: secrets)
    stage.setActive(true)

    controller.updateBrainConfig { cfg in
      cfg.setBaseURL("https://custom.gateway.example/v1", for: "custom_openai")
      cfg.setModelId("gpt-5", for: "custom_openai")
    }

    // 1. Focus-locked -> autonomous slow brain must NOT fire
    controller.setSimulatedFocusLocked(true)
    let blocked = await controller.runAutonomousSlowBrainReflection(trigger: "单测", ignoreThrottle: true)
    XCTAssertNil(blocked)

    // 2. Unlocked -> fires, clamps unverified legacy `think.front` to `idle.front`, keeps silent bubble
    controller.setSimulatedFocusLocked(false)
    let suggestion = await controller.runAutonomousSlowBrainReflection(trigger: "单测", ignoreThrottle: true)
    XCTAssertNotNil(suggestion)
    XCTAssertEqual(suggestion?.preferredActionId, "idle.front")
    XCTAssertNil(suggestion?.bubbleText)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
  }

  func testDirectChatBloomsRollingINFPThinkingCloudAndMorphsIntoSpeechReply() async {
    // 1. Verify NaiwaThinkingTheater produces context-aware, non-cliche 4-beat sequences
    let codingBeats = NaiwaThinkingTheater.makeBeatSequence(for: "帮我看下这个 bug 怎么改", seed: 1)
    XCTAssertEqual(codingBeats.count, 4)
    XCTAssertEqual(codingBeats[0].mood, .coding)
    let foodBeats = NaiwaThinkingTheater.makeBeatSequence(for: "好饿呀想吃烧烤", seed: 2)
    XCTAssertEqual(foodBeats[0].mood, .hungry)
    let praiseBeats = NaiwaThinkingTheater.makeBeatSequence(for: "奶蛙真的好可爱", seed: 3)
    XCTAssertEqual(praiseBeats[0].mood, .cozy)
    for beat in codingBeats + foodBeats + praiseBeats {
      XCTAssertFalse(beat.text.contains("正在思考中"))
      XCTAssertFalse(beat.text.contains("请稍候"))
    }

    // 2. Verify live multi-beat thinking cloud during delayed remote LLM chat, then clean speech landing
    let mock = MockIntegrationBrainProvider(
      rawJSON: #"{"action":"emotion.happy","bubble":"想好了，其实我一直在等你叫我。","inner_monologue":"差点说漏嘴了","mood_delta":4,"affection_delta":2}"#,
      delayMilliseconds: 420
    )
    let secrets = InMemoryBrainSecretStore(initial: ["custom_openai": "sk-placeholder"])
    let (controller, _, _, stage) = makeAutonomyFixture(provider: mock, secretStore: secrets)
    controller.updateBrainConfig { cfg in
      cfg.setBaseURL("https://custom.gateway.example/v1", for: "custom_openai")
      cfg.setModelId("gpt-5", for: "custom_openai")
    }
    controller.minimumChatThinkingSeconds = 0.0
    XCTAssertGreaterThanOrEqual(controller.thinkingBeatStepSeconds, 3.5, "Default thinking text cadence must stay calm and readable")
    controller.thinkingBeatStepSeconds = 0.25

    let chatTask = Task { @MainActor in
      await controller.sendChatMessageToNaiwa("今天写代码好累呀")
    }

    // Beat 0: instant optimistic user turn + expressive GPU thinking posture + thinking cloud visible immediately!
    try? await Task.sleep(for: .milliseconds(60))
    XCTAssertTrue(controller.isBrainThinking)
    XCTAssertTrue(stage.isPrimaryThinkingActive, "Naiwa must engage expressive GPU thinking posture while pondering")
    XCTAssertEqual(controller.pendingUserChatMessage, "今天写代码好累呀")
    let beat0Text = controller.activeThinkingThought
    XCTAssertNotNil(beat0Text)
    if case .thought = stage.lastShownBubbleStyle {
      // Expected sculpted thought cloud during thinking
    } else {
      XCTFail("Expected .thought bubble while thinking, got \(String(describing: stage.lastShownBubbleStyle))")
    }
    XCTAssertEqual(stage.lastShownBubbleText, beat0Text)

    // Beat 1: after 250ms step (+60ms timer tolerance margin), cloud seamlessly morphs in-place to escalation Beat 1!
    try? await Task.sleep(for: .milliseconds(310))
    XCTAssertTrue(controller.isBrainThinking)
    XCTAssertTrue(stage.isPrimaryThinkingActive)
    XCTAssertNotNil(controller.activeThinkingThought)
    XCTAssertNotEqual(controller.activeThinkingThought, beat0Text, "Slow remote reply must roll into a fresh whimsical thought beat")
    XCTAssertEqual(stage.lastShownBubbleText, controller.activeThinkingThought)

    // Reply lands cleanly into curved speech bubble & releases thinking posture
    let outcome = await chatTask.value
    XCTAssertEqual(outcome?.usedRemoteModel, true)
    XCTAssertFalse(controller.isBrainThinking)
    XCTAssertFalse(stage.isPrimaryThinkingActive, "Thinking posture must release cleanly once reply lands")
    XCTAssertNil(controller.pendingUserChatMessage)
    XCTAssertNil(controller.activeThinkingThought)
    XCTAssertEqual(stage.lastShownBubbleStyle, .speech)
    XCTAssertEqual(stage.lastShownBubbleText, "想好了，其实我一直在等你叫我。")
  }
}
