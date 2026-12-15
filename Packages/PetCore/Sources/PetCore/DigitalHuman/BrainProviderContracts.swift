import Foundation

// MARK: - Model-Agnostic AI Brain Adapter Contracts

/// Transport / execution family for a pluggable System 2 brain backend.
/// Swapping between custom OpenAI gateways, OpenAI official, DeepSeek, local Mac MLX/Ollama,
/// self-hosted OpenAI-compatible servers, or future native Apple FoundationModels only changes a Profile/Provider —
/// ZERO edits to INFP soul prompts, memory, emotion, action whitelist, or UI.
public enum BrainProviderKind: String, CaseIterable, Sendable, Codable, Equatable {
  case openAICompatible
  case nativeLocal
  case offlineRules

  public var label: String {
    switch self {
    case .openAICompatible: return "OpenAI 兼容接口"
    case .nativeLocal: return "本机原生推理"
    case .offlineRules: return "纯离线快脑"
    }
  }
}

/// Capability envelope describing what a model profile supports so the engine adapts gracefully
/// across strong cloud models (e.g., GPT-5 / GPT-4.1 / DeepSeek) and smaller local Mac models.
public struct BrainCapabilityProfile: Sendable, Codable, Equatable {
  public var supportsVision: Bool
  public var supportsStrictJSON: Bool
  public var supportsSystemRole: Bool
  public var maxContextTokens: Int
  public var timeoutSeconds: Double
  public var stripThinkingTags: Bool
  /// Optional sampling temperature. `nil` omits `temperature` for reasoning models (e.g. GPT-5 / o-series)
  /// that reject custom temperature parameters.
  public var temperature: Double?

  public init(
    supportsVision: Bool = false,
    supportsStrictJSON: Bool = true,
    supportsSystemRole: Bool = true,
    maxContextTokens: Int = 8192,
    timeoutSeconds: Double = 22.0,
    stripThinkingTags: Bool = true,
    temperature: Double? = nil
  ) {
    self.supportsVision = supportsVision
    self.supportsStrictJSON = supportsStrictJSON
    self.supportsSystemRole = supportsSystemRole
    self.maxContextTokens = max(1024, maxContextTokens)
    self.timeoutSeconds = max(4.0, min(60.0, timeoutSeconds))
    self.stripThinkingTags = stripThinkingTags
    self.temperature = temperature
  }
}

/// Declarative model profile — changing models only switches or edits a profile.
public struct BrainModelProfile: Identifiable, Sendable, Codable, Equatable {
  public let id: String
  public var displayName: String
  public var shortLabel: String
  public var kind: BrainProviderKind
  public var baseURL: String
  public var modelId: String
  /// External cloud APIs enable privacy redaction by default so raw window titles never leave the Mac.
  public var isExternalCloud: Bool
  public var requiresAPIKey: Bool
  public var capabilities: BrainCapabilityProfile

  public init(
    id: String,
    displayName: String,
    shortLabel: String,
    kind: BrainProviderKind,
    baseURL: String,
    modelId: String,
    isExternalCloud: Bool,
    requiresAPIKey: Bool,
    capabilities: BrainCapabilityProfile = BrainCapabilityProfile()
  ) {
    self.id = id
    self.displayName = displayName
    self.shortLabel = shortLabel
    self.kind = kind
    self.baseURL = baseURL
    self.modelId = modelId
    self.isExternalCloud = isExternalCloud
    self.requiresAPIKey = requiresAPIKey
    self.capabilities = capabilities
  }

  public static let presets: [BrainModelProfile] = [
    BrainModelProfile(
      id: "custom_openai",
      displayName: "自定义 OpenAI 兼容网关",
      shortLabel: "自定义",
      kind: .openAICompatible,
      baseURL: "",
      modelId: "gpt-5",
      isExternalCloud: true,
      requiresAPIKey: true,
      capabilities: BrainCapabilityProfile(
        supportsVision: true,
        supportsStrictJSON: true,
        supportsSystemRole: true,
        maxContextTokens: 16384,
        timeoutSeconds: 25.0,
        stripThinkingTags: true,
        temperature: nil
      )
    ),
    BrainModelProfile(
      id: "openai_official",
      displayName: "OpenAI 官方",
      shortLabel: "OpenAI",
      kind: .openAICompatible,
      baseURL: "https://api.openai.com/v1",
      modelId: "gpt-4.1",
      isExternalCloud: true,
      requiresAPIKey: true,
      capabilities: BrainCapabilityProfile(
        supportsVision: true,
        supportsStrictJSON: true,
        supportsSystemRole: true,
        maxContextTokens: 16384,
        timeoutSeconds: 25.0,
        stripThinkingTags: true,
        temperature: nil
      )
    ),
    BrainModelProfile(
      id: "deepseek_api",
      displayName: "DeepSeek API",
      shortLabel: "DeepSeek",
      kind: .openAICompatible,
      baseURL: "https://api.deepseek.com/v1",
      modelId: "deepseek-chat",
      isExternalCloud: true,
      requiresAPIKey: true,
      capabilities: BrainCapabilityProfile(
        supportsVision: false,
        supportsStrictJSON: true,
        supportsSystemRole: true,
        maxContextTokens: 8192,
        timeoutSeconds: 25.0,
        stripThinkingTags: true,
        temperature: 0.7
      )
    ),
    BrainModelProfile(
      id: "mac_local_mlx",
      displayName: "Mac 本地 MLX",
      shortLabel: "Mac本地",
      kind: .openAICompatible,
      baseURL: "http://127.0.0.1:18910/v1",
      modelId: "qwen3-4b-4bit",
      isExternalCloud: false,
      requiresAPIKey: false,
      capabilities: BrainCapabilityProfile(
        supportsVision: false,
        supportsStrictJSON: false,
        supportsSystemRole: true,
        maxContextTokens: 4096,
        timeoutSeconds: 18.0,
        stripThinkingTags: true,
        temperature: 0.7
      )
    ),
    BrainModelProfile(
      id: "mac_local_ollama",
      displayName: "Mac 本地 Ollama",
      shortLabel: "Ollama",
      kind: .openAICompatible,
      baseURL: "http://127.0.0.1:11434/v1",
      modelId: "qwen2.5:7b",
      isExternalCloud: false,
      requiresAPIKey: false,
      capabilities: BrainCapabilityProfile(
        supportsVision: false,
        supportsStrictJSON: true,
        supportsSystemRole: true,
        maxContextTokens: 4096,
        timeoutSeconds: 18.0,
        stripThinkingTags: true,
        temperature: 0.7
      )
    ),
    BrainModelProfile(
      id: "self_hosted_openai",
      displayName: "自建 OpenAI 兼容服务",
      shortLabel: "自建服",
      kind: .openAICompatible,
      baseURL: "http://127.0.0.1:8000/v1",
      modelId: "qwen2.5-14b-instruct",
      isExternalCloud: false,
      requiresAPIKey: false,
      capabilities: BrainCapabilityProfile(
        supportsVision: false,
        supportsStrictJSON: true,
        supportsSystemRole: true,
        maxContextTokens: 8192,
        timeoutSeconds: 20.0,
        stripThinkingTags: true,
        temperature: 0.7
      )
    ),
    BrainModelProfile(
      id: "offline_rules",
      displayName: "纯离线快脑",
      shortLabel: "纯离线",
      kind: .offlineRules,
      baseURL: "",
      modelId: "system1-offline",
      isExternalCloud: false,
      requiresAPIKey: false,
      capabilities: BrainCapabilityProfile(
        supportsVision: false,
        supportsStrictJSON: false,
        supportsSystemRole: false,
        maxContextTokens: 1024,
        timeoutSeconds: 5.0,
        stripThinkingTags: false,
        temperature: nil
      )
    ),
  ]

  public static func preset(id: String) -> BrainModelProfile {
    presets.first(where: { $0.id == id }) ?? presets[0]
  }
}

/// Non-secret per-profile overrides stored safely in `SettingsStore.moduleSettings`.
/// API keys are NEVER stored here; they live exclusively in `BrainSecretStore` (macOS Keychain).
public struct BrainProfileOverride: Sendable, Codable, Equatable {
  public var baseURL: String?
  public var modelId: String?

  public init(baseURL: String? = nil, modelId: String? = nil) {
    self.baseURL = baseURL
    self.modelId = modelId
  }
}

/// Persisted non-secret brain adapter configuration (`moduleSettings["brain_adapter"]`).
public struct BrainAdapterConfig: Sendable, Codable, Equatable {
  public static let moduleKey = "brain_adapter"

  public var enabled: Bool
  public var activeProfileId: String
  public var profileOverrides: [String: BrainProfileOverride]
  /// When true, raw app names and window titles are redacted into broad activity categories before calling AI.
  public var privacyRedacted: Bool
  /// Autonomous slow-brain reflection interval in seconds (`0` = direct chat only, no background API calls).
  public var autonomyIntervalSeconds: Int

  public init(
    enabled: Bool = true,
    activeProfileId: String = "custom_openai",
    profileOverrides: [String: BrainProfileOverride] = [:],
    privacyRedacted: Bool = true,
    autonomyIntervalSeconds: Int = 120
  ) {
    self.enabled = enabled
    self.activeProfileId = activeProfileId
    self.profileOverrides = profileOverrides
    self.privacyRedacted = privacyRedacted
    self.autonomyIntervalSeconds = max(0, min(600, autonomyIntervalSeconds))
  }

  public var resolvedActiveProfile: BrainModelProfile {
    var profile = BrainModelProfile.preset(id: activeProfileId)
    if let ov = profileOverrides[activeProfileId] {
      if let url = ov.baseURL {
        profile.baseURL = url
      }
      if let model = ov.modelId {
        profile.modelId = model
      }
    }
    return profile
  }

  public mutating func setBaseURL(_ value: String, for profileId: String? = nil) {
    let pid = profileId ?? activeProfileId
    var ov = profileOverrides[pid] ?? BrainProfileOverride()
    ov.baseURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
    profileOverrides[pid] = ov
  }

  public mutating func setModelId(_ value: String, for profileId: String? = nil) {
    let pid = profileId ?? activeProfileId
    var ov = profileOverrides[pid] ?? BrainProfileOverride()
    ov.modelId = value.trimmingCharacters(in: .whitespacesAndNewlines)
    profileOverrides[pid] = ov
  }

  private enum CodingKeys: String, CodingKey {
    case enabled, activeProfileId, profileOverrides, privacyRedacted, autonomyIntervalSeconds
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    activeProfileId = try c.decodeIfPresent(String.self, forKey: .activeProfileId) ?? "custom_openai"
    profileOverrides = try c.decodeIfPresent([String: BrainProfileOverride].self, forKey: .profileOverrides) ?? [:]
    privacyRedacted = try c.decodeIfPresent(Bool.self, forKey: .privacyRedacted) ?? true
    autonomyIntervalSeconds = max(0, min(600, try c.decodeIfPresent(Int.self, forKey: .autonomyIntervalSeconds) ?? 120))
  }
}

// MARK: - Provider Request / Response / Error Contracts

public enum BrainMessageRole: String, Sendable, Codable, Equatable {
  case system
  case user
  case assistant
}

public struct BrainMessage: Sendable, Codable, Equatable {
  public let role: BrainMessageRole
  public let content: String

  public init(role: BrainMessageRole, content: String) {
    self.role = role
    self.content = content
  }
}

public struct BrainCompletionRequest: Sendable, Equatable {
  public let messages: [BrainMessage]
  public let expectJSONObject: Bool
  public let maxOutputTokens: Int

  public init(
    messages: [BrainMessage],
    expectJSONObject: Bool = true,
    maxOutputTokens: Int = 260
  ) {
    self.messages = messages
    self.expectJSONObject = expectJSONObject
    self.maxOutputTokens = max(64, min(1024, maxOutputTokens))
  }
}

public struct BrainCompletionResponse: Sendable, Equatable {
  public let rawText: String
  public let modelUsed: String
  public let latencyMs: Int

  public init(rawText: String, modelUsed: String, latencyMs: Int) {
    self.rawText = rawText
    self.modelUsed = modelUsed
    self.latencyMs = max(0, latencyMs)
  }
}

public enum BrainProviderError: Error, Sendable, Equatable {
  case invalidEndpoint(String)
  case missingModelId
  case missingAPIKey
  case httpStatus(Int, String)
  case timeout
  case networkFailure(String)
  case emptyResponse
  case unsupportedKind(BrainProviderKind)

  public var userFriendlyMessage: String {
    switch self {
    case .invalidEndpoint(let raw):
      return raw.isEmpty ? "请先填写接口地址 Base URL" : "接口地址格式无效：\(raw)"
    case .missingModelId:
      return "请填写模型名称 Model ID（如 gpt-5 / gpt-4.1）"
    case .missingAPIKey:
      return "请先保存 API 密钥（仅安全存于 macOS 钥匙串）"
    case .httpStatus(401, _), .httpStatus(403, _):
      return "鉴权失败（HTTP 401/403），请检查 API 密钥或接口权限"
    case .httpStatus(404, _):
      return "接口路径或模型名不存在（HTTP 404），请检查 Base URL 与 Model ID"
    case .httpStatus(429, _):
      return "请求频率或额度受限（HTTP 429），已自动退回本地快脑"
    case .httpStatus(let code, let detail):
      let brief = detail.isEmpty ? "" : "：\(detail.prefix(80))"
      return "服务返回 HTTP \(code)\(brief)"
    case .timeout:
      return "模型响应超时，已自动保持本地快脑运行"
    case .networkFailure(let detail):
      return "无法连接接口：\(detail.prefix(80))"
    case .emptyResponse:
      return "模型返回空内容，请检查模型名是否支持聊天补全"
    case .unsupportedKind(let kind):
      return "暂未安装「\(kind.label)」推理驱动"
    }
  }
}

public struct BrainConnectionTestResult: Sendable, Equatable {
  public let success: Bool
  public let modelUsed: String
  public let latencyMs: Int
  public let message: String

  public init(success: Bool, modelUsed: String, latencyMs: Int, message: String) {
    self.success = success
    self.modelUsed = modelUsed
    self.latencyMs = latencyMs
    self.message = message
  }
}

/// Core model-agnostic provider contract. Every model backend implements ONLY this single method.
public protocol PetBrainModelProvider: Sendable {
  var providerId: String { get }
  var displayName: String { get }
  var supportedKinds: Set<BrainProviderKind> { get }
  func complete(
    _ request: BrainCompletionRequest,
    profile: BrainModelProfile,
    apiKey: String?
  ) async throws -> BrainCompletionResponse
}

/// Secure secret store abstraction so production uses macOS Keychain (`Security.framework`)
/// while unit tests inject `InMemoryBrainSecretStore` cleanly with zero Keychain prompts.
public protocol BrainSecretStore: Sendable {
  func loadKey(forProfileId profileId: String) -> String?
  @discardableResult
  func saveKey(_ key: String, forProfileId profileId: String) -> Bool
  @discardableResult
  func deleteKey(forProfileId profileId: String) -> Bool
  func hasKey(forProfileId profileId: String) -> Bool
}

public extension BrainSecretStore {
  func hasKey(forProfileId profileId: String) -> Bool {
    guard let key = loadKey(forProfileId: profileId) else { return false }
    return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

public final class InMemoryBrainSecretStore: BrainSecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String: String]

  public init(initial: [String: String] = [:]) {
    self.storage = initial
  }

  public func loadKey(forProfileId profileId: String) -> String? {
    lock.lock(); defer { lock.unlock() }
    return storage[profileId]
  }

  @discardableResult
  public func saveKey(_ key: String, forProfileId profileId: String) -> Bool {
    lock.lock(); defer { lock.unlock() }
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      storage.removeValue(forKey: profileId)
    } else {
      storage[profileId] = trimmed
    }
    return true
  }

  @discardableResult
  public func deleteKey(forProfileId profileId: String) -> Bool {
    lock.lock(); defer { lock.unlock() }
    storage.removeValue(forKey: profileId)
    return true
  }
}

/// Registry dispatching any `BrainProviderKind` to its concrete `PetBrainModelProvider`.
@MainActor
public final class BrainProviderRegistry {
  private var providers: [BrainProviderKind: any PetBrainModelProvider] = [:]

  public init(providers: [any PetBrainModelProvider] = []) {
    for p in providers {
      register(p)
    }
  }

  public static func makeDefault() -> BrainProviderRegistry {
    BrainProviderRegistry(providers: [
      OpenAICompatibleBrainProvider(),
    ])
  }

  public func register(_ provider: any PetBrainModelProvider) {
    for kind in provider.supportedKinds {
      providers[kind] = provider
    }
  }

  public func provider(for kind: BrainProviderKind) -> (any PetBrainModelProvider)? {
    providers[kind]
  }
}
