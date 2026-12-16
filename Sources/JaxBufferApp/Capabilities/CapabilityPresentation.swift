import AppKit
import PetCore
import SwiftUI

/// Public menu initializer labels and the persisted v1 schema stay source and storage compatible.
/// Persisted snapshot of the right-click Quick Card's last visual state across close/reopen & app restarts.
public struct NaiwaQuickMenuPersistedState: Equatable, Sendable, Codable {
  public var lastLensRaw: String
  public var lastFlyoutTargetRaw: String?
  public var lastBufferFlyoutMode: String
  public var lastOriginX: Double?
  public var lastOriginY: Double?
  // Optional for existing v1 records. Only explicit user choices are persisted.
  public var preferredSideRaw: String?
  public var preferredSide: NaiwaQuickFlyoutSide { preferredSideRaw == "left" ? .left : .right }
  public var preferredOrigin: NSPoint? { lastOrigin }
  public var preferredPinnedFlyoutTarget: NaiwaQuickFlyoutTarget? { lastFlyoutTarget }

  public init(
    lastLensRaw: String = NaiwaQuickMenuLens.interact.rawValue,
    lastFlyoutTargetRaw: String? = nil,
    lastBufferFlyoutMode: String = "workbench",
    lastOriginX: Double? = nil,
    lastOriginY: Double? = nil
  ) {
    self.lastLensRaw = lastLensRaw
    self.lastFlyoutTargetRaw = lastFlyoutTargetRaw
    self.lastBufferFlyoutMode = lastBufferFlyoutMode
    self.lastOriginX = lastOriginX
    self.lastOriginY = lastOriginY
  }

  public var lastLens: NaiwaQuickMenuLens {
    NaiwaQuickMenuLens(rawValue: lastLensRaw) ?? .interact
  }

  public var lastFlyoutTarget: NaiwaQuickFlyoutTarget? {
    lastFlyoutTargetRaw.flatMap(NaiwaQuickFlyoutTarget.init(serializedKey:))
  }

  public var lastOrigin: NSPoint? {
    guard let x = lastOriginX, let y = lastOriginY, x.isFinite, y.isFinite else { return nil }
    return NSPoint(x: x, y: y)
  }
}

/// Snapshot of live companion context fed into the lightweight right-click Quick Card.
public struct NaiwaQuickMenuSnapshot: Equatable, Sendable {
  public var emotionLabel: String
  public var innerMonologue: String
  public var isPerchedOnWindow: Bool
  public var initiativeLevel: InitiativeLevel
  public var feedingEnabled: Bool
  public var audioEnabled: Bool
  public var isDark: Bool
  /// Strictly `true` ONLY when the pluggable `AI 对话` module is enabled AND configured with a ready model.
  public var showsCommandInput: Bool
  public var isPlayingMusicDance: Bool
  public var activeCravingSnack: SnackKind?
  public var activeCravingLine: String?
  public var playableDances: [NaiwaQuickPerformanceOption]
  public var playableExpansionPoses: [NaiwaQuickPerformanceOption]
  public var hasWaterPerformance: Bool
  public var hasPluginHighlightDot: Bool
  public var initialLens: NaiwaQuickMenuLens
  public var initiallyExpandCompanionMode: Bool
  public var initialFlyoutTarget: NaiwaQuickFlyoutTarget?

  public init(
    emotionLabel: String,
    innerMonologue: String,
    isPerchedOnWindow: Bool,
    initiativeLevel: InitiativeLevel,
    feedingEnabled: Bool,
    audioEnabled: Bool = true,
    isDark: Bool,
    showsAIChatInput: Bool = false,
    isPlayingMusicDance: Bool = false,
    activeCravingSnack: SnackKind? = nil,
    activeCravingLine: String? = nil,
    playableDances: [NaiwaQuickPerformanceOption] = [],
    playableExpansionPoses: [NaiwaQuickPerformanceOption] = [],
    hasWaterPerformance: Bool = true,
    hasPluginHighlightDot: Bool = false,
    initialLens: NaiwaQuickMenuLens = .interact,
    initiallyExpandCompanionMode: Bool = false,
    initialFlyoutTarget: NaiwaQuickFlyoutTarget? = nil
  ) {
    self.emotionLabel = emotionLabel
    self.innerMonologue = innerMonologue
    self.isPerchedOnWindow = isPerchedOnWindow
    self.initiativeLevel = initiativeLevel
    self.feedingEnabled = feedingEnabled
    self.audioEnabled = audioEnabled
    self.isDark = isDark
    self.showsCommandInput = showsAIChatInput
    self.isPlayingMusicDance = isPlayingMusicDance
    self.activeCravingSnack = activeCravingSnack
    self.activeCravingLine = activeCravingLine
    self.playableDances = playableDances
    self.playableExpansionPoses = playableExpansionPoses
    self.hasWaterPerformance = hasWaterPerformance
    self.hasPluginHighlightDot = hasPluginHighlightDot
    self.initialLens = initialLens
    self.initiallyExpandCompanionMode = initiallyExpandCompanionMode
    self.initialFlyoutTarget = initialFlyoutTarget
  }
}

/// Callback handlers wired by `AppDelegate` so `NaiwaQuickMenuPanel` stays decoupled and pure UI.
@MainActor
public struct NaiwaQuickMenuActions {
  public var onSendQuickChat: (String) -> Void
  public var onFeedSnack: (SnackKind) -> Void
  public var onJumpNearMouse: () -> Void
  public var onToggleWindowPerch: () -> Void
  public var onSelectCompanionMode: (InitiativeLevel) -> Void
  public var onToggleAudio: () -> Void
  public var onOpenCompanionWindow: () -> Void
  public var onHidePet: () -> Void
  public var onDismiss: () -> Void
  public var onTriggerPerformance: (String) -> Void
  public var onTriggerRandomPerformance: () -> Void
  public var onStopPerformance: () -> Void
  public var onTogglePluginModule: (String, Bool) -> Void
  public var onOpenPluginRoute: (String) -> Void
  public var pluginSurfacesProvider: () -> [CapabilityQuickSurfaceDescriptor]
  public var pluginToggleItemsProvider: () -> [NaiwaQuickPluginToggleItem]
  public var pluginFlyoutViewProvider: (
    String,
    @escaping @MainActor () -> Void,
    @escaping @MainActor () -> Void
  ) -> AnyView?
  public var isCommandInputReady: () -> Bool
  public var workspacePrefsProvider: () -> NaiwaQuickWorkspacePrefsSnapshot
  public var onSelectTheme: (String) -> Void
  public var onSelectPetScale: (Double) -> Void
  public var onToggleFocusProtection: (Bool) -> Void
  public var onSetAudioVolume: (Float) -> Void
  public var onOpenWorkspaceTab: (String) -> Void

  public init(
    onSendQuickChat: @escaping (String) -> Void,
    onFeedSnack: @escaping (SnackKind) -> Void,
    onJumpNearMouse: @escaping () -> Void,
    onToggleWindowPerch: @escaping () -> Void,
    onSelectCompanionMode: @escaping (InitiativeLevel) -> Void,
    onToggleAudio: @escaping () -> Void = {},
    onOpenCompanionWindow: @escaping () -> Void,
    onHidePet: @escaping () -> Void,
    onDismiss: @escaping () -> Void,
    onTriggerPerformance: @escaping (String) -> Void = { _ in },
    onTriggerRandomPerformance: @escaping () -> Void = {},
    onStopPerformance: @escaping () -> Void = {},
    onTogglePluginModule: @escaping (String, Bool) -> Void = { _, _ in },
    onOpenPluginRoute: @escaping (String) -> Void = { _ in },
    pluginSurfacesProvider: @escaping () -> [CapabilityQuickSurfaceDescriptor] = { [] },
    pluginToggleItemsProvider: @escaping () -> [NaiwaQuickPluginToggleItem] = { [] },
    pluginFlyoutViewProvider: @escaping (
      String,
      @escaping @MainActor () -> Void,
      @escaping @MainActor () -> Void
    ) -> AnyView? = { _, _, _ in nil },
    isAIChatReadyProvider: @escaping () -> Bool = { false },
    workspacePrefsProvider: @escaping () -> NaiwaQuickWorkspacePrefsSnapshot = { .init() },
    onSelectTheme: @escaping (String) -> Void = { _ in },
    onSelectPetScale: @escaping (Double) -> Void = { _ in },
    onToggleFocusProtection: @escaping (Bool) -> Void = { _ in },
    onSetAudioVolume: @escaping (Float) -> Void = { _ in },
    onOpenWorkspaceTab: @escaping (String) -> Void = { _ in }
  ) {
    self.onSendQuickChat = onSendQuickChat
    self.onFeedSnack = onFeedSnack
    self.onJumpNearMouse = onJumpNearMouse
    self.onToggleWindowPerch = onToggleWindowPerch
    self.onSelectCompanionMode = onSelectCompanionMode
    self.onToggleAudio = onToggleAudio
    self.onOpenCompanionWindow = onOpenCompanionWindow
    self.onHidePet = onHidePet
    self.onDismiss = onDismiss
    self.onTriggerPerformance = onTriggerPerformance
    self.onTriggerRandomPerformance = onTriggerRandomPerformance
    self.onStopPerformance = onStopPerformance
    self.onTogglePluginModule = onTogglePluginModule
    self.onOpenPluginRoute = onOpenPluginRoute
    self.pluginSurfacesProvider = pluginSurfacesProvider
    self.pluginToggleItemsProvider = pluginToggleItemsProvider
    self.pluginFlyoutViewProvider = pluginFlyoutViewProvider
    self.isCommandInputReady = isAIChatReadyProvider
    self.workspacePrefsProvider = workspacePrefsProvider
    self.onSelectTheme = onSelectTheme
    self.onSelectPetScale = onSelectPetScale
    self.onToggleFocusProtection = onToggleFocusProtection
    self.onSetAudioVolume = onSetAudioVolume
    self.onOpenWorkspaceTab = onOpenWorkspaceTab
  }
}


extension NaiwaQuickMenuStateStore {
  public func saveBufferFlyoutMode(_ mode: String) {
    let value = mode == "belly" ? "belly" : "workbench"
    updateState { $0.lastBufferFlyoutMode = value }
  }
}

extension NaiwaQuickMenuPanel {
  public var isBufferSurfaceVisible: Bool { isSurfaceVisible(for: CapabilityModuleId.bufferCharge) }
  public var bufferDropDestinationScreenPoint: NSPoint? { destination(for: CapabilityModuleId.bufferCharge) }
}

enum CapabilityDockPresentation {
  @MainActor static let commandPlaceholder: LocalizedStringKey = "说句话，或“跳个舞 / 15分钟后提醒…”"
  static let tooltip = "快捷操作与管理扩展模块（充能、提醒、寻蛙游戏、AI 对话）"
  @MainActor static let activationHint: LocalizedStringKey = "悬停下方「管理扩展」即可在侧边二级面板按需开启充能、提醒、寻蛙游戏或 AI 对话。"
  @MainActor static let emptyHint: LocalizedStringKey = "开启 Buffer 充能、提醒或寻蛙游戏"
  static let pinnedActionModule = CapabilityModuleId.bufferCharge
  static let canonicalHomePluginOrder: [String] = [
    CapabilityModuleId.bufferCharge,
    CapabilityModuleId.wellnessReminder,
    CapabilityModuleId.miniGame,
    CapabilityModuleId.aiChat,
  ]
  static func homeShortPluginTitle(for moduleId: String, fallback: String) -> String {
    switch moduleId {
    case CapabilityModuleId.bufferCharge: return "Buffer充能"
    case CapabilityModuleId.wellnessReminder: return "定时提醒"
    case CapabilityModuleId.miniGame: return "寻蛙游戏"
    case CapabilityModuleId.aiChat: return "AI 对话"
    default: return fallback
    }
  }

  static func fallbackIconName(forModuleId moduleId: String) -> String {
    switch moduleId {
    case CapabilityModuleId.bufferCharge: return "bolt.fill"
    case CapabilityModuleId.wellnessReminder: return "drop.fill"
    case CapabilityModuleId.miniGame: return "gamecontroller.fill"
    case CapabilityModuleId.aiChat: return "bubble.left.and.text.bubble.right.fill"
    default: return "square.grid.2x2.fill"
    }
  }

  static func fallbackPropPath(forModuleId moduleId: String) -> String? {
    switch moduleId {
    case CapabilityModuleId.bufferCharge: return "props/buffer_charge_card.png"
    case CapabilityModuleId.wellnessReminder: return "props/reminder_water_badge.png"
    default: return nil
    }
  }

  static func homeMicroStatus(
    for moduleId: String,
    surface: CapabilityQuickSurfaceDescriptor?,
    isEnabled: Bool
  ) -> String {
    guard isEnabled, let surf = surface else { return "点按开启" }
    switch moduleId {
    case CapabilityModuleId.bufferCharge:
      if let count = surf.badgeCount, count > 0 {
        return "\(count)张待发"
      }
      return "随时暂存"
    case CapabilityModuleId.wellnessReminder:
      return surf.hasHighlightDot ? "计时中" : "已开启"
    case CapabilityModuleId.miniGame:
      return "来一局"
    case CapabilityModuleId.aiChat:
      return surf.hasHighlightDot ? "已就绪" : "待配置"
    default:
      return "已开启"
    }
  }

  static func symbol(for kind: CapabilityIconKind) -> String {
    switch kind {
    case .chargeSpark: return "bolt.fill"
    case .frogTummy: return "circle.circle.fill"
    case .waterDrop: return "drop.fill"
    case .arcadeGame: return "gamecontroller.fill"
    case .aiChat: return "bubble.left.and.text.bubble.right.fill"
    case .modulesGrid: return "square.grid.2x2.fill"
    case .petHome: return "house.fill"
    }
  }
}

extension PlaybackActionSource {
  var pluginPriorityCeiling: PetActionPriority? {
    switch self {
    case .pluginApproach, .pluginIngest: .p3Autonomous
    case .desktopDrop, .userSwallow, .autoSwallow, .userSpit: .p1ExplicitUser
    default: nil
    }
  }
}

enum CapabilityIntentCatalog {
  static let oneShots: Set<String> = ["plugin.buffer.swallow", "plugin.buffer.spit"]
}

extension PetAutonomyController {
  public var isAIChatModuleActive: Bool {
    get { allowsAutonomousReflection }
    set { allowsAutonomousReflection = newValue }
  }

  public nonisolated static func computeNonOccludingMiniGameJumpOrigin(
    petSize: NSSize, windowFrame: NSRect, avoidingScreenRect: NSRect?, visibleFrame: NSRect
  ) -> (origin: NSPoint, faceLeft: Bool) {
    computeNonOccludingCanvasJumpOrigin(petSize: petSize, windowFrame: windowFrame,
      avoidingScreenRect: avoidingScreenRect, visibleFrame: visibleFrame)
  }

  public func hopNearMiniGameWindow(
    windowFrame: NSRect, avoidingScreenRect: NSRect?, tauntPoseIntent: String?, tauntLine: String?, source: String
  ) {
    hopNearCanvasWindow(windowFrame: windowFrame, avoidingScreenRect: avoidingScreenRect,
                        tauntPoseIntent: tauntPoseIntent, tauntLine: tauntLine, source: source)
  }
}

extension BufferWindowController {
  public func applyMiniGameCanvasExpansion(targetSize: CGSize?, animated: Bool = true) {
    applyCanvasExpansion(targetSize: targetSize, animated: animated)
  }
}

// Existing clients can still use the original property labels.
extension NaiwaQuickMenuViewModel {
  public var showsAIChatInput: Bool {
    get { showsCommandInput }
    set { showsCommandInput = newValue }
  }
  public var isBufferModuleEnabledInSurface: Bool {
    pluginSurfaces.contains { $0.moduleId == CapabilityModuleId.bufferCharge }
  }
}

extension NaiwaQuickMenuSnapshot {
  public var showsAIChatInput: Bool {
    get { showsCommandInput }
    set { showsCommandInput = newValue }
  }
}

extension NaiwaQuickMenuActions {
  public var isAIChatReadyProvider: () -> Bool {
    get { isCommandInputReady }
    set { isCommandInputReady = newValue }
  }
}
