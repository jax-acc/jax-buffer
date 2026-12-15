import Foundation
import XCTest
@testable import PetCore

private final class MockHTTPTransport: BrainHTTPTransport, @unchecked Sendable {
  private let lock = NSLock()
  var capturedRequests: [URLRequest] = []
  var handlers: [(URLRequest) throws -> (Data, Int)]

  init(handlers: [(URLRequest) throws -> (Data, Int)]) {
    self.handlers = handlers
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let handler: (URLRequest) throws -> (Data, Int) = lock.withLock {
      capturedRequests.append(request)
      if handlers.count > 1 {
        return handlers.removeFirst()
      }
      return handlers[0]
    }
    let (data, code) = try handler(request)
    let resp = HTTPURLResponse(
      url: request.url!,
      statusCode: code,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"]
    )!
    return (data, resp)
  }
}

private final class ScriptedBrainProvider: PetBrainModelProvider, @unchecked Sendable {
  let providerId = "provider.scripted.test"
  let displayName = "测试脚本模型"
  let supportedKinds: Set<BrainProviderKind> = [.openAICompatible]

  private let lock = NSLock()
  var capturedProfiles: [BrainModelProfile] = []
  var capturedRequests: [BrainCompletionRequest] = []
  var nextResponse: @Sendable (BrainCompletionRequest, BrainModelProfile) throws -> BrainCompletionResponse

  init(nextResponse: @escaping @Sendable (BrainCompletionRequest, BrainModelProfile) throws -> BrainCompletionResponse) {
    self.nextResponse = nextResponse
  }

  func complete(
    _ request: BrainCompletionRequest,
    profile: BrainModelProfile,
    apiKey: String?
  ) async throws -> BrainCompletionResponse {
    lock.withLock {
      capturedProfiles.append(profile)
      capturedRequests.append(request)
    }
    return try nextResponse(request, profile)
  }
}

final class UniversalBrainAdapterTests: XCTestCase {
  func testOpenAIURLResolutionHandlesAllCommonGatewayFormats() throws {
    XCTAssertEqual(
      try OpenAICompatibleBrainProvider.resolveChatCompletionsURL(from: "https://my-gateway.example.com").absoluteString,
      "https://my-gateway.example.com/v1/chat/completions"
    )
    XCTAssertEqual(
      try OpenAICompatibleBrainProvider.resolveChatCompletionsURL(from: "https://my-gateway.example.com/v1/").absoluteString,
      "https://my-gateway.example.com/v1/chat/completions"
    )
    XCTAssertEqual(
      try OpenAICompatibleBrainProvider.resolveChatCompletionsURL(from: "https://my-gateway.example.com/openai/v1").absoluteString,
      "https://my-gateway.example.com/openai/v1/chat/completions"
    )
    XCTAssertEqual(
      try OpenAICompatibleBrainProvider.resolveChatCompletionsURL(from: "https://my-gateway.example.com/v1/chat/completions").absoluteString,
      "https://my-gateway.example.com/v1/chat/completions"
    )
    XCTAssertThrowsError(try OpenAICompatibleBrainProvider.resolveChatCompletionsURL(from: ""))
    XCTAssertThrowsError(try OpenAICompatibleBrainProvider.resolveChatCompletionsURL(from: "ftp://invalid.local"))
  }

  func testGPT5UsesMaxCompletionTokensAndRetriesOnHTTP400DialectError() async throws {
    let okJSON = """
    {"model":"gpt-5","choices":[{"message":{"content":"{\\"action\\":\\"emotion.shy\\",\\"bubble\\":\\"别突然夸我…\\",\\"inner_monologue\\":\\"耳朵烫了\\",\\"mood_delta\\":4,\\"affection_delta\\":2}"}}]}
    """.data(using: .utf8)!
    let err400 = """
    {"error":{"message":"Unsupported parameter: 'response_format' is not supported with this model."}}
    """.data(using: .utf8)!

    let transport = MockHTTPTransport(handlers: [
      { _ in (err400, 400) },
      { _ in (okJSON, 200) },
    ])
    let provider = OpenAICompatibleBrainProvider(transport: transport)
    var profile = BrainModelProfile.preset(id: "custom_openai")
    profile.baseURL = "https://custom.openai.example/v1"
    profile.modelId = "gpt-5"

    let resp = try await provider.complete(
      BrainCompletionRequest(messages: [
        BrainMessage(role: .system, content: "sys"),
        BrainMessage(role: .user, content: "hello"),
      ]),
      profile: profile,
      apiKey: "sk-test-only-placeholder"
    )

    XCTAssertEqual(resp.modelUsed, "gpt-5")
    XCTAssertEqual(transport.capturedRequests.count, 2)
    XCTAssertEqual(transport.capturedRequests[0].value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-only-placeholder")

    let firstBody = try XCTUnwrap(JSONSerialization.jsonObject(with: transport.capturedRequests[0].httpBody!) as? [String: Any])
    XCTAssertNotNil(firstBody["max_completion_tokens"])
    XCTAssertNil(firstBody["temperature"])
    XCTAssertNotNil(firstBody["response_format"])

    let retryBody = try XCTUnwrap(JSONSerialization.jsonObject(with: transport.capturedRequests[1].httpBody!) as? [String: Any])
    XCTAssertNil(retryBody["response_format"])
  }

  func testOutputParserStripsThinkingTagsEnforcesWhitelistAndBlocksAssistantCliches() {
    // 1. DeepSeek/Qwen thinking tags + markdown fence + unverified legacy action rejection (`think.front` -> `idle.front`)
    let rawDrifted = """
    <think>我想托腮思考或者飞起来，但这些还没过 Wave 2 零号门禁...</think>
    ```json
    {"action":"think.front","bubble":"","inner_monologue":"还是安静看着你写代码吧","mood_delta":2,"affection_delta":1,"memory_note":"你在认真写代码"}
    ```
    """
    let parsed1 = NaiwaBrainOutputParser.parse(rawText: rawDrifted, isDirectChat: false)
    XCTAssertEqual(parsed1.actionId, "idle.front", "Unverified non-whitelisted think.front MUST be sanitized to idle.front")
    XCTAssertNil(parsed1.bubbleText, "Autonomous silent turn must preserve nil bubble")
    XCTAssertEqual(parsed1.memoryNote, "你在认真写代码")

    // 1b. Strictly enforce 11-state Pure 60fps Living Pool (including 60fps Wan-Animate/Flow remastered dance.hip & walk.strut!)
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("idle.front"), "idle.front")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("walk.normal"), "walk.normal")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("walk.strut"), "walk.strut")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("拽步巡街"), "walk.strut")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("dance.hip"), "dance.hip")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("左右顶胯舞"), "dance.hip")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("sit.ledge"), "sit.ledge")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("peek.edge"), "peek.edge")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("暗中观察"), "peek.edge")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("action.rain_walk"), "action.rain_walk")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("emotion.happy"), "emotion.happy")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("emotion.laugh"), "emotion.laugh")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("emotion.grievance"), "emotion.grievance")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("sleep.prone"), "sleep.prone")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("emotion.shy"), "idle.front")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("emotion.drowsy"), "sit.ledge")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("fly.rocket"), "idle.front")

    // 2. Zero Gate #0 blocks customer-service AI cliché
    let rawCliche = """
    {"action":"emotion.laugh","bubble":"作为人工智能语言模型，我随时为您服务！","inner_monologue":"嗯","mood_delta":1,"affection_delta":0}
    """
    let parsed2 = NaiwaBrainOutputParser.parse(rawText: rawCliche, isDirectChat: true)
    XCTAssertEqual(parsed2.actionId, "emotion.laugh")
    XCTAssertFalse((parsed2.bubbleText ?? "").contains("作为人工智能"))
    XCTAssertFalse((parsed2.bubbleText ?? "").contains("随时为您服务"))

    // 3. Weak local model plain-text fallback maps cleanly into approved 5-state pool
    let parsed3 = NaiwaBrainOutputParser.parse(rawText: "嗯…其实我刚才偷偷瞄了你一眼", isDirectChat: true)
    XCTAssertEqual(parsed3.actionId, "idle.front")
    XCTAssertEqual(parsed3.bubbleText, "嗯…其实我刚才偷偷瞄了你一眼")
  }

  func testPrivacyRedactionStripsSensitiveAppNamesWhenEnabled() {
    let ctx = CognitionContext(
      world: WorldState(
        frontmostAppName: "TopSecretSalarySheet - Excel",
        frontmostBundleId: "com.microsoft.Excel",
        appCategory: .writing,
        userPresence: .active,
        dayPhase: .evening
      ),
      affect: AffectState(),
      memory: MemorySnapshot(),
      initiativeLevel: .low,
      focusProtected: false,
      focusBlockReason: nil,
      currentIntent: "idle.front",
      allowPatrol: true,
      allowDance: true,
      patrolDurationSeconds: 16,
      windowPerchEnabled: false,
      isCurrentlyPerchedOnWindow: false,
      canPerchOnWindowNow: false,
      windowPerchRejectReason: nil
    )

    let redacted = NaiwaPrivacyContextFormatter.format(context: ctx, privacyRedacted: true)
    XCTAssertFalse(redacted.contains("TopSecretSalarySheet"))
    XCTAssertTrue(redacted.contains("文档写作"))

    let full = NaiwaPrivacyContextFormatter.format(context: ctx, privacyRedacted: false)
    XCTAssertTrue(full.contains("TopSecretSalarySheet"))
  }

  @MainActor
  func testModelAgnosticHotSwapAcrossCustomGPT5AndLocalMacMLXWithoutChangingEngine() async {
    let provider = ScriptedBrainProvider { _, profile in
      let action = profile.id == "custom_openai" ? "emotion.happy" : "emotion.laugh"
      let raw = "{\"action\":\"\(action)\",\"bubble\":\"收到，我用的是 \(profile.modelId)\",\"inner_monologue\":\"换壳不换魂\",\"mood_delta\":3,\"affection_delta\":1}"
      return BrainCompletionResponse(rawText: raw, modelUsed: profile.modelId, latencyMs: 142)
    }
    let registry = BrainProviderRegistry(providers: [provider])
    let secrets = InMemoryBrainSecretStore(initial: ["custom_openai": "sk-placeholder-key"])

    var cfg = BrainAdapterConfig(enabled: true, activeProfileId: "custom_openai", privacyRedacted: true, autonomyIntervalSeconds: 120)
    cfg.setBaseURL("https://my-custom-gateway.example/v1", for: "custom_openai")
    cfg.setModelId("gpt-5", for: "custom_openai")

    let slot = ModelBackedSlowBrainSlot(config: cfg, providerRegistry: registry, secretStore: secrets)
    XCTAssertTrue(slot.isConfigured)

    let ctx = CognitionContext(
      world: WorldState(frontmostAppName: "PrivateDoc", appCategory: .coding),
      affect: AffectState(),
      memory: MemorySnapshot(),
      initiativeLevel: .low,
      focusProtected: false,
      focusBlockReason: nil,
      currentIntent: "idle.front",
      allowPatrol: true,
      allowDance: true,
      patrolDurationSeconds: 16,
      windowPerchEnabled: false,
      isCurrentlyPerchedOnWindow: false,
      canPerchOnWindowNow: false,
      windowPerchRejectReason: nil
    )

    let out1 = await slot.converse(userMessage: "奶蛙你好呀", context: ctx)
    XCTAssertTrue(out1.usedRemoteModel)
    XCTAssertEqual(out1.suggestion.preferredActionId, "emotion.happy")
    XCTAssertEqual(out1.suggestion.modelId, "gpt-5")

    // Hot-swap ONLY profile config to local Mac MLX (no API key required!)
    cfg.activeProfileId = "mac_local_mlx"
    slot.updateConfig(cfg)
    XCTAssertTrue(slot.isConfigured)

    let out2 = await slot.converse(userMessage: "现在切到本地了吗", context: ctx)
    XCTAssertTrue(out2.usedRemoteModel)
    XCTAssertEqual(out2.suggestion.preferredActionId, "emotion.laugh")
    XCTAssertEqual(out2.suggestion.modelId, "qwen3-4b-4bit")
    XCTAssertEqual(slot.chatHistory.count, 4, "Conversation memory persists seamlessly across model hot-swap!")
  }
}
