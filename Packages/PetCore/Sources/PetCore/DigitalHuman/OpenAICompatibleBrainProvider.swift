import Foundation

/// Pluggable HTTP transport for deterministic testing without live network dependency.
public protocol BrainHTTPTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionBrainHTTPTransport: BrainHTTPTransport, Sendable {
  public init() {}

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let config = URLSessionConfiguration.ephemeral
    config.waitsForConnectivity = false
    config.timeoutIntervalForRequest = request.timeoutInterval
    config.timeoutIntervalForResource = request.timeoutInterval + 4.0
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw BrainProviderError.networkFailure("响应格式异常")
    }
    return (data, http)
  }
}

/// Universal OpenAI-compatible Chat Completions provider.
/// Works seamlessly across custom OpenAI proxies/gateways (GPT-5 / GPT-4.1 / o-series),
/// OpenAI official, DeepSeek, Mac local `mlx_lm.server`, `Ollama`, `llama-server`, and self-hosted vLLM servers.
public final class OpenAICompatibleBrainProvider: PetBrainModelProvider, Sendable {
  public let providerId = "provider.openai_compatible.v1"
  public let displayName = "OpenAI 兼容通用适配器"
  public let supportedKinds: Set<BrainProviderKind> = [.openAICompatible]

  private let transport: any BrainHTTPTransport

  public init(transport: any BrainHTTPTransport = URLSessionBrainHTTPTransport()) {
    self.transport = transport
  }

  /// Resolves user-pasted Base URLs cleanly:
  /// - `https://proxy.example.com` → `https://proxy.example.com/v1/chat/completions`
  /// - `https://proxy.example.com/v1` → `https://proxy.example.com/v1/chat/completions`
  /// - `https://proxy.example.com/custom/v1/` → `https://proxy.example.com/custom/v1/chat/completions`
  /// - `https://proxy.example.com/v1/chat/completions` → kept intact
  public static func resolveChatCompletionsURL(from rawBaseURL: String) throws -> URL {
    let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let parsed = URL(string: trimmed),
          let scheme = parsed.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
          parsed.host != nil else {
      throw BrainProviderError.invalidEndpoint(trimmed)
    }

    var normalized = trimmed
    while normalized.hasSuffix("/") {
      normalized.removeLast()
    }
    let lower = normalized.lowercased()
    if lower.hasSuffix("/chat/completions") {
      guard let url = URL(string: normalized) else {
        throw BrainProviderError.invalidEndpoint(trimmed)
      }
      return url
    }

    let path = parsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let targetString: String
    if path.isEmpty {
      targetString = normalized + "/v1/chat/completions"
    } else {
      targetString = normalized + "/chat/completions"
    }
    guard let finalURL = URL(string: targetString) else {
      throw BrainProviderError.invalidEndpoint(trimmed)
    }
    return finalURL
  }

  public func complete(
    _ request: BrainCompletionRequest,
    profile: BrainModelProfile,
    apiKey: String?
  ) async throws -> BrainCompletionResponse {
    let endpoint = try Self.resolveChatCompletionsURL(from: profile.baseURL)
    let modelId = profile.modelId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !modelId.isEmpty else {
      throw BrainProviderError.missingModelId
    }
    let cleanKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
    if profile.requiresAPIKey && (cleanKey == nil || cleanKey!.isEmpty) {
      throw BrainProviderError.missingAPIKey
    }

    let startMs = CoreClock.nowMs()
    let isModernReasoningModel = Self.looksLikeReasoningOrGPT5(modelId)

    let primaryBody = buildRequestBody(
      request: request,
      profile: profile,
      modelId: modelId,
      useStrictJSON: request.expectJSONObject && profile.capabilities.supportsStrictJSON,
      includeTemperature: !isModernReasoningModel && profile.capabilities.temperature != nil,
      useMaxCompletionTokens: isModernReasoningModel
    )

    do {
      let (data, http) = try await performPost(
        endpoint: endpoint,
        body: primaryBody,
        apiKey: cleanKey,
        timeoutSeconds: profile.capabilities.timeoutSeconds
      )
      if (200...299).contains(http.statusCode) {
        return try parseCompletionResponse(data: data, fallbackModel: modelId, startMs: startMs)
      }

      let errDetail = Self.extractErrorDetail(from: data)
      // Automatic compatibility retry for HTTP 400 caused by parameter dialect differences
      // (e.g., max_tokens vs max_completion_tokens, temperature, or response_format on newer/custom gateways).
      if http.statusCode == 400 && Self.shouldRetryWithMinimalCompatibilityBody(errDetail) {
        let compatBody = buildRequestBody(
          request: request,
          profile: profile,
          modelId: modelId,
          useStrictJSON: false,
          includeTemperature: false,
          useMaxCompletionTokens: !isModernReasoningModel
        )
        let (retryData, retryHTTP) = try await performPost(
          endpoint: endpoint,
          body: compatBody,
          apiKey: cleanKey,
          timeoutSeconds: profile.capabilities.timeoutSeconds
        )
        if (200...299).contains(retryHTTP.statusCode) {
          return try parseCompletionResponse(data: retryData, fallbackModel: modelId, startMs: startMs)
        }
        throw BrainProviderError.httpStatus(retryHTTP.statusCode, Self.extractErrorDetail(from: retryData))
      }

      throw BrainProviderError.httpStatus(http.statusCode, errDetail)
    } catch let err as BrainProviderError {
      throw err
    } catch let urlErr as URLError where urlErr.code == .timedOut {
      throw BrainProviderError.timeout
    } catch {
      throw BrainProviderError.networkFailure(error.localizedDescription)
    }
  }

  private func buildRequestBody(
    request: BrainCompletionRequest,
    profile: BrainModelProfile,
    modelId: String,
    useStrictJSON: Bool,
    includeTemperature: Bool,
    useMaxCompletionTokens: Bool
  ) -> [String: Any] {
    var mappedMessages: [[String: String]] = []
    if profile.capabilities.supportsSystemRole {
      mappedMessages = request.messages.map { ["role": $0.role.rawValue, "content": $0.content] }
    } else {
      // Fold system messages into the leading user turn for models without system role support.
      let sysParts = request.messages.filter { $0.role == .system }.map(\.content)
      let nonSys = request.messages.filter { $0.role != .system }
      var injected = false
      for msg in nonSys {
        if !injected && msg.role == .user && !sysParts.isEmpty {
          mappedMessages.append(["role": "user", "content": sysParts.joined(separator: "\n") + "\n\n" + msg.content])
          injected = true
        } else {
          mappedMessages.append(["role": msg.role.rawValue, "content": msg.content])
        }
      }
      if !injected && !sysParts.isEmpty {
        mappedMessages.append(["role": "user", "content": sysParts.joined(separator: "\n")])
      }
    }

    var body: [String: Any] = [
      "model": modelId,
      "messages": mappedMessages,
      "stream": false,
    ]
    if useMaxCompletionTokens {
      body["max_completion_tokens"] = request.maxOutputTokens
    } else {
      body["max_tokens"] = request.maxOutputTokens
    }
    if includeTemperature, let temp = profile.capabilities.temperature {
      body["temperature"] = temp
    }
    if useStrictJSON {
      body["response_format"] = ["type": "json_object"]
    }
    return body
  }

  private func performPost(
    endpoint: URL,
    body: [String: Any],
    apiKey: String?,
    timeoutSeconds: Double
  ) async throws -> (Data, HTTPURLResponse) {
    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.timeoutInterval = timeoutSeconds
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    if let apiKey, !apiKey.isEmpty {
      req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
    return try await transport.send(req)
  }

  private func parseCompletionResponse(
    data: Data,
    fallbackModel: String,
    startMs: Int64
  ) throws -> BrainCompletionResponse {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw BrainProviderError.emptyResponse
    }
    let modelUsed = (json["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackModel
    guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
      throw BrainProviderError.emptyResponse
    }
    let message = first["message"] as? [String: Any] ?? [:]

    var text = Self.extractMessageText(from: message["content"])
    if text.isEmpty, let reasoning = message["reasoning_content"] as? String {
      text = reasoning
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw BrainProviderError.emptyResponse
    }
    let elapsed = max(1, Int(CoreClock.nowMs() - startMs))
    return BrainCompletionResponse(rawText: trimmed, modelUsed: modelUsed, latencyMs: elapsed)
  }

  private static func extractMessageText(from rawContent: Any?) -> String {
    if let str = rawContent as? String {
      return str
    }
    if let parts = rawContent as? [[String: Any]] {
      return parts.compactMap { part -> String? in
        if let text = part["text"] as? String { return text }
        if let content = part["content"] as? String { return content }
        return nil
      }.joined(separator: "\n")
    }
    return ""
  }

  private static func extractErrorDetail(from data: Data) -> String {
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
        return msg
      }
      if let msg = json["message"] as? String {
        return msg
      }
    }
    return String(data: data, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  private static func looksLikeReasoningOrGPT5(_ modelId: String) -> Bool {
    let lower = modelId.lowercased()
    return lower.hasPrefix("gpt-5")
      || lower.hasPrefix("o1")
      || lower.hasPrefix("o3")
      || lower.hasPrefix("o4")
      || lower.contains("/gpt-5")
      || lower.contains("/o3")
      || lower.contains("/o4")
  }

  private static func shouldRetryWithMinimalCompatibilityBody(_ detail: String) -> Bool {
    let lower = detail.lowercased()
    return lower.contains("max_tokens")
      || lower.contains("max_completion_tokens")
      || lower.contains("temperature")
      || lower.contains("response_format")
      || lower.contains("json_object")
      || lower.contains("unsupported parameter")
  }
}
