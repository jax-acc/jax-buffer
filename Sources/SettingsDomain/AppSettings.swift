import Foundation
import PetCore

public struct GlobalHotKeySpec: Sendable, Codable, Equatable {
  /// Preset identifier (`"option_space"`, `"cmd_shift_b"`, `"ctrl_option_j"`, `"disabled"`).
  public var presetId: String
  public var keyCode: UInt32
  /// Carbon modifier flags (`optionKey = 2048`, `cmdKey = 256`, `shiftKey = 512`, `controlKey = 4096`).
  public var modifiers: UInt32

  public static let optionSpace = GlobalHotKeySpec(presetId: "option_space", keyCode: 49, modifiers: 2048)
  public static let cmdShiftB = GlobalHotKeySpec(presetId: "cmd_shift_b", keyCode: 11, modifiers: 256 | 512)
  public static let ctrlOptionJ = GlobalHotKeySpec(presetId: "ctrl_option_j", keyCode: 38, modifiers: 4096 | 2048)
  public static let disabled = GlobalHotKeySpec(presetId: "disabled", keyCode: 0, modifiers: 0)

  public var isEnabled: Bool { presetId != "disabled" && keyCode != 0 }

  public var displayLabel: String {
    switch presetId {
    case "option_space": return "⌥ Space"
    case "cmd_shift_b": return "⇧⌘ B"
    case "ctrl_option_j": return "⌃⌥ J"
    case "disabled": return "已关闭"
    default: return "⌥ Space"
    }
  }

  public init(presetId: String, keyCode: UInt32, modifiers: UInt32) {
    self.presetId = presetId
    self.keyCode = keyCode
    self.modifiers = modifiers
  }
}

public struct GeneralSettings: Sendable, Codable, Equatable {
  public var launchAtLogin: Bool
  public var showMenuBarBadge: Bool
  public var windowPinned: Bool
  public var doubleClickOutsideToCollapse: Bool
  public var doubleClickTitlebarToCollapse: Bool
  public var globalHotKey: GlobalHotKeySpec
  /// Developer Debug Mode: allows instant switching across Milk Egg / Xiao Naiwa / Naiwa without XP
  /// plus unrestricted accessory & state transition testing.
  public var developerDebugMode: Bool

  public init(
    launchAtLogin: Bool = false,
    showMenuBarBadge: Bool = true,
    windowPinned: Bool = false,
    doubleClickOutsideToCollapse: Bool = true,
    doubleClickTitlebarToCollapse: Bool = true,
    globalHotKey: GlobalHotKeySpec = .optionSpace,
    developerDebugMode: Bool = false
  ) {
    self.launchAtLogin = launchAtLogin
    self.showMenuBarBadge = showMenuBarBadge
    self.windowPinned = windowPinned
    self.doubleClickOutsideToCollapse = doubleClickOutsideToCollapse
    self.doubleClickTitlebarToCollapse = doubleClickTitlebarToCollapse
    self.globalHotKey = globalHotKey
    self.developerDebugMode = developerDebugMode
  }

  private enum CodingKeys: String, CodingKey {
    case launchAtLogin, showMenuBarBadge, windowPinned, doubleClickOutsideToCollapse, doubleClickTitlebarToCollapse, globalHotKey, developerDebugMode
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
    showMenuBarBadge = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarBadge) ?? true
    windowPinned = try c.decodeIfPresent(Bool.self, forKey: .windowPinned) ?? false
    doubleClickOutsideToCollapse = try c.decodeIfPresent(Bool.self, forKey: .doubleClickOutsideToCollapse) ?? true
    doubleClickTitlebarToCollapse = try c.decodeIfPresent(Bool.self, forKey: .doubleClickTitlebarToCollapse) ?? true
    globalHotKey = try c.decodeIfPresent(GlobalHotKeySpec.self, forKey: .globalHotKey) ?? .optionSpace
    developerDebugMode = try c.decodeIfPresent(Bool.self, forKey: .developerDebugMode) ?? false
  }
}

public struct PetPresentationSettings: Sendable, Codable, Equatable {
  public var selectedThemeId: String
  public var audioEnabled: Bool
  public var audioVolume: Float
  public var petScale: Double
  public var followLatestUnlockedForm: Bool
  public var enableUserOverridePacks: Bool
  /// `"2.5d"` (default high-craft Clay sprite renderer) or `"3d_scenekit"` (hot-swappable 3D `.usdz` backend).
  public var rendererBackend: String

  public init(
    selectedThemeId: String = "midnight_frog",
    audioEnabled: Bool = true,
    audioVolume: Float = 0.55,
    petScale: Double = 1.0,
    followLatestUnlockedForm: Bool = true,
    enableUserOverridePacks: Bool = true,
    rendererBackend: String = "2.5d"
  ) {
    self.selectedThemeId = selectedThemeId
    self.audioEnabled = audioEnabled
    self.audioVolume = max(0, min(1, audioVolume))
    self.petScale = max(0.6, min(2.2, petScale))
    self.followLatestUnlockedForm = followLatestUnlockedForm
    self.enableUserOverridePacks = enableUserOverridePacks
    self.rendererBackend = rendererBackend
  }

  private enum CodingKeys: String, CodingKey {
    case selectedThemeId, audioEnabled, audioVolume, petScale, followLatestUnlockedForm, enableUserOverridePacks, rendererBackend
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    selectedThemeId = try c.decodeIfPresent(String.self, forKey: .selectedThemeId) ?? "midnight_frog"
    audioEnabled = try c.decodeIfPresent(Bool.self, forKey: .audioEnabled) ?? true
    audioVolume = max(0, min(1, try c.decodeIfPresent(Float.self, forKey: .audioVolume) ?? 0.55))
    petScale = max(0.6, min(2.2, try c.decodeIfPresent(Double.self, forKey: .petScale) ?? 1.0))
    followLatestUnlockedForm = try c.decodeIfPresent(Bool.self, forKey: .followLatestUnlockedForm) ?? true
    enableUserOverridePacks = try c.decodeIfPresent(Bool.self, forKey: .enableUserOverridePacks) ?? true
    rendererBackend = try c.decodeIfPresent(String.self, forKey: .rendererBackend) ?? "2.5d"
  }
}

public struct SocialPrivacySettings: Sendable, Codable, Equatable {
  /// Strictly locked to `true` (zero network traffic) until future networked phase.
  public var offlineOnlyMode: Bool
  public var acceptRemoteInteractions: Bool

  public init(
    offlineOnlyMode: Bool = true,
    acceptRemoteInteractions: Bool = false
  ) {
    self.offlineOnlyMode = offlineOnlyMode
    self.acceptRemoteInteractions = acceptRemoteInteractions
  }
}

/// Single authoritative user settings aggregate across General, PetPolicy,
/// PetPresentation, SocialPrivacy, enabled capability modules, and namespaced per-module settings.
public struct AppSettings: Sendable, Codable, Equatable {
  public static let currentSchemaVersion = 2

  public let schemaVersion: Int
  public var general: GeneralSettings
  public var petPolicy: PolicyConfig
  public var petPresentation: PetPresentationSettings
  public var socialPrivacy: SocialPrivacySettings
  /// Active pluggable capability module IDs (default: empty — pure desktop pet core only!).
  public var enabledModules: Set<String>
  /// Extensible per-module settings namespace (`moduleId -> key -> JSONValue`)
  /// so capability modules/plugins persist preferences without coupling to core schema.
  public var moduleSettings: [String: [String: JSONValue]]

  public init(
    schemaVersion: Int = AppSettings.currentSchemaVersion,
    general: GeneralSettings = GeneralSettings(),
    petPolicy: PolicyConfig = PolicyConfig(),
    petPresentation: PetPresentationSettings = PetPresentationSettings(),
    socialPrivacy: SocialPrivacySettings = SocialPrivacySettings(),
    enabledModules: Set<String> = [],
    moduleSettings: [String: [String: JSONValue]] = [:]
  ) {
    self.schemaVersion = schemaVersion
    self.general = general
    self.petPolicy = petPolicy
    self.petPresentation = petPresentation
    self.socialPrivacy = socialPrivacy
    self.enabledModules = enabledModules
    self.moduleSettings = moduleSettings
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion, general, petPolicy, petPresentation, socialPrivacy, enabledModules, moduleSettings
    case legacyBuffer = "buffer"
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = Self.currentSchemaVersion
    general = try c.decodeIfPresent(GeneralSettings.self, forKey: .general) ?? GeneralSettings()
    petPolicy = try c.decodeIfPresent(PolicyConfig.self, forKey: .petPolicy) ?? PolicyConfig()
    petPresentation = try c.decodeIfPresent(PetPresentationSettings.self, forKey: .petPresentation) ?? PetPresentationSettings()
    socialPrivacy = try c.decodeIfPresent(SocialPrivacySettings.self, forKey: .socialPrivacy) ?? SocialPrivacySettings()
    enabledModules = try c.decodeIfPresent(Set<String>.self, forKey: .enabledModules) ?? []
    var modules = try c.decodeIfPresent([String: [String: JSONValue]].self, forKey: .moduleSettings) ?? [:]
    // Seamless V1 -> V2 settings migration: preserve legacy top-level `buffer` preferences inside `moduleSettings["buffer_charge"]`.
    if modules["buffer_charge"] == nil,
       let legacyBuffer = try c.decodeIfPresent([String: JSONValue].self, forKey: .legacyBuffer),
       !legacyBuffer.isEmpty {
      modules["buffer_charge"] = legacyBuffer
    }
    moduleSettings = modules
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(schemaVersion, forKey: .schemaVersion)
    try c.encode(general, forKey: .general)
    try c.encode(petPolicy, forKey: .petPolicy)
    try c.encode(petPresentation, forKey: .petPresentation)
    try c.encode(socialPrivacy, forKey: .socialPrivacy)
    try c.encode(Array(enabledModules).sorted(), forKey: .enabledModules)
    try c.encode(moduleSettings, forKey: .moduleSettings)
  }
}


public enum PetScaleTier: String, CaseIterable, Sendable {
  case small, medium, large, xlarge, huge

  public init(scale: Double) {
    switch scale {
    case ..<0.92: self = .small
    case ..<1.12: self = .medium
    case ..<1.42: self = .large
    case ..<1.80: self = .xlarge
    default: self = .huge
    }
  }

  public var scale: Double {
    switch self {
    case .small: 0.85
    case .medium: 1.00
    case .large: 1.25
    case .xlarge: 1.60
    case .huge: 2.00
    }
  }

  public var label: String {
    switch self {
    case .small: "小"
    case .medium: "标准"
    case .large: "大"
    case .xlarge: "超大"
    case .huge: "巨大"
    }
  }
}
