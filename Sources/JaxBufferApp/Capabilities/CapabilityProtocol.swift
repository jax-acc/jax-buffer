import Cocoa
import Foundation
import PetCore
import SettingsDomain
import SwiftUI

/// Stable IDs for built-in toggleable capability modules.
public enum CapabilityModuleId {
  public static let bufferCharge = "buffer_charge"
  public static let wellnessReminder = "wellness_reminder"
  public static let miniGame = "mini_game"
  public static let aiChat = "ai_chat"
}

/// Stable navigation route identifiers for the neutral Pet Hub window.
public enum PetHubRouteId {
  public static let bufferCharge = "buffer.charge"
  public static let petHome = "core.pet_home"
  public static let capabilities = "core.capabilities"
  public static let settings = "core.settings"
  public static let reminderDashboard = "reminder.dashboard"
  public static let miniGameHub = "minigame.hub"
  public static let aiChat = "ai.chat"
}

public enum CapabilityIconKind: String, Sendable, Equatable {
  case chargeSpark
  case frogTummy
  case waterDrop
  case arcadeGame
  case aiChat
  case modulesGrid
  case petHome
}

public struct CapabilityModuleDescriptor: Sendable, Identifiable, Equatable {
  public let id: String
  public let displayName: String
  public let tagline: String
  public let detailDescription: String
  public let categoryLabel: String
  public let iconKind: CapabilityIconKind
  public let defaultEnabled: Bool

  public init(
    id: String,
    displayName: String,
    tagline: String,
    detailDescription: String,
    categoryLabel: String,
    iconKind: CapabilityIconKind,
    defaultEnabled: Bool = false
  ) {
    self.id = id
    self.displayName = displayName
    self.tagline = tagline
    self.detailDescription = detailDescription
    self.categoryLabel = categoryLabel
    self.iconKind = iconKind
    self.defaultEnabled = defaultEnabled
  }
}

public struct CapabilityTabDescriptor: Identifiable {
  public var id: String { routeId }
  public let routeId: String
  public let moduleId: String
  public let title: String
  public let tooltip: String
  public let iconKind: CapabilityIconKind
  public let badgeCount: Int?
  public let hasHighlightDot: Bool

  public init(
    routeId: String,
    moduleId: String,
    title: String,
    tooltip: String,
    iconKind: CapabilityIconKind,
    badgeCount: Int? = nil,
    hasHighlightDot: Bool = false
  ) {
    self.routeId = routeId
    self.moduleId = moduleId
    self.title = title
    self.tooltip = tooltip
    self.iconKind = iconKind
    self.badgeCount = badgeCount
    self.hasHighlightDot = hasHighlightDot
  }
}

public struct CapabilityMenuItem: Identifiable {
  public let id = UUID()
  public let moduleId: String
  public let title: String
  public let action: @MainActor () -> Void

  public init(moduleId: String, title: String, action: @escaping @MainActor () -> Void) {
    self.moduleId = moduleId
    self.title = title
    self.action = action
  }
}

/// One inline micro-action rendered directly inside a capability module's Quick Card micro-surface.
public struct CapabilityQuickAction: Identifiable {
  public let id: String
  public let title: String
  public let tooltip: String?
  public let isPrimary: Bool
  public let dismissesQuickMenu: Bool
  public let action: @MainActor () -> Void

  public init(
    id: String,
    title: String,
    tooltip: String? = nil,
    isPrimary: Bool = false,
    dismissesQuickMenu: Bool = true,
    action: @escaping @MainActor () -> Void
  ) {
    self.id = id
    self.title = title
    self.tooltip = tooltip
    self.isPrimary = isPrimary
    self.dismissesQuickMenu = dismissesQuickMenu
    self.action = action
  }
}

/// Protocol-driven lightweight quick surface declared by an active capability module.
/// Powers BOTH the Right-Click Quick Card (`插件` lens) and dynamic menu bar entries with zero hardcoding.
public struct CapabilityQuickSurfaceDescriptor: Identifiable {
  public var id: String { moduleId }
  public let moduleId: String
  public let title: String
  public let statusLine: String
  public let iconKind: CapabilityIconKind
  public let propAssetRelativePath: String?
  public let badgeCount: Int?
  public let hasHighlightDot: Bool
  public let primaryRouteId: String?
  public let supportsQuickFlyout: Bool
  public let quickActions: [CapabilityQuickAction]
  public let inlineInputPlaceholder: String?
  public let inlineInputHandler: (@MainActor (String) -> String?)?

  public init(
    moduleId: String,
    title: String,
    statusLine: String,
    iconKind: CapabilityIconKind,
    propAssetRelativePath: String? = nil,
    badgeCount: Int? = nil,
    hasHighlightDot: Bool = false,
    primaryRouteId: String? = nil,
    supportsQuickFlyout: Bool = false,
    quickActions: [CapabilityQuickAction] = [],
    inlineInputPlaceholder: String? = nil,
    inlineInputHandler: (@MainActor (String) -> String?)? = nil
  ) {
    self.moduleId = moduleId
    self.title = title
    self.statusLine = statusLine
    self.iconKind = iconKind
    self.propAssetRelativePath = propAssetRelativePath
    self.badgeCount = badgeCount
    self.hasHighlightDot = hasHighlightDot
    self.primaryRouteId = primaryRouteId
    self.supportsQuickFlyout = supportsQuickFlyout
    self.quickActions = quickActions
    self.inlineInputPlaceholder = inlineInputPlaceholder
    self.inlineInputHandler = inlineInputHandler
  }
}

/// Runtime services injected into every capability module on activation & UI rendering.
@MainActor
public final class CapabilityRuntimeContext {
  public let kernel: PetKernel
  public let settingsStore: SettingsStore
  public let themeController: ThemeController
  public let scheduler: PetSchedulerService
  public let floatingStage: DesktopFloatingStageAdapter
  public let parasiteStage: WindowParasiteStageAdapter
  public let modulesRootDirectory: URL
  public let pluginPacksRootDirectory: URL?

  public var onShowToast: (@MainActor (String) -> Void)?
  public var onNavigateToRoute: (@MainActor (String) -> Void)?
  public var onToggleMainWindow: (@MainActor () -> Void)?
  public var onExpandMainWindowToRoute: (@MainActor (String) -> Void)?
  public var onRequestCanvasSize: (@MainActor (CGSize?) -> Void)?
  public var onRequestMiniGameCanvasSize: (@MainActor (CGSize?) -> Void)? {
    get { onRequestCanvasSize }
    set { onRequestCanvasSize = newValue }
  }
  public var hostWindowProvider: (@MainActor () -> NSWindow?)?

  weak var registry: CapabilityRegistry?
  var workbenchFrame: (@MainActor (String) -> NSRect?)?
  var quickSurfaceDestination: (@MainActor (String) -> NSPoint?)?
  weak var autonomyController: PetAutonomyController?
  var appContext: AppContextSnapshot?
  var onReminderContextChanged: (() -> Void)?
  var onMiniGameRoundEnded: (() -> Void)?
  var onPackAssetsRefreshed: (() -> Void)?
  var onCapabilitiesDidChange: (() -> Void)?
  public var isMiniGameSessionActive = false {
    didSet { if oldValue != isMiniGameSessionActive { onReminderContextChanged?() } }
  }

  public func notifyMiniGameRoundEnded() {
    onMiniGameRoundEnded?()
  }

  var blocksPluginFeedback: Bool {
    isMiniGameSessionActive || appContext?.category == .gaming || appContext?.isFullscreenWindow == true
  }

  func arbitrationSnapshot() -> ReminderArbitrationSnapshot {
    var result = autonomyController?.reminderArbitrationSnapshot() ?? ReminderArbitrationSnapshot()
    result.isPetHidden = !floatingStage.isActive && !parasiteStage.isActive
    result.isSilentMode = settingsStore.settings.petPolicy.initiativeLevel == .silent
    result.isGamingApp = appContext?.category == .gaming || result.isGamingApp
    result.isFullscreenOrMeeting = result.isFullscreenOrMeeting ||
      appContext?.isFullscreenWindow == true || appContext?.category == .meeting
    result.isMiniGameActive = isMiniGameSessionActive
    result.activeCardKind = PetChoiceBubbleController.shared.activeCardKind
    return result
  }

  public init(
    kernel: PetKernel,
    settingsStore: SettingsStore,
    themeController: ThemeController,
    scheduler: PetSchedulerService,
    floatingStage: DesktopFloatingStageAdapter,
    parasiteStage: WindowParasiteStageAdapter,
    modulesRootDirectory: URL,
    pluginPacksRootDirectory: URL? = nil
  ) {
    self.kernel = kernel
    self.settingsStore = settingsStore
    self.themeController = themeController
    self.scheduler = scheduler
    self.floatingStage = floatingStage
    self.parasiteStage = parasiteStage
    self.modulesRootDirectory = modulesRootDirectory
    self.pluginPacksRootDirectory = pluginPacksRootDirectory
  }

  func presentWorkbench(_ module: any WindowPresentationCapability, visible: Bool) {
    let frame = visible ? hostWindowProvider?()?.frame : nil
    if let registry {
      registry.presentWorkbench(route: module.windowRoute, visible: visible, frame: frame)
    } else if module.isActive {
      module.workbenchPresentationChanged(visible: visible, frame: frame)
    }
  }

  public func pluginPackDirectory(for moduleId: String) -> URL? {
    guard PackPathSecurity.isSafePluginModuleId(moduleId), let root = pluginPacksRootDirectory,
          let directory = PackPathSecurity.resolveSafeURL(relativePath: moduleId, inside: root),
          FileManager.default.fileExists(atPath: directory.appendingPathComponent("pack.json").path) else { return nil }
    return directory
  }

  @discardableResult
  public func mountPluginAssets(
    moduleId: String, packDirectory: URL?, sceneScripts: [PetSceneScript] = []
  ) -> Bool {
    guard PackPathSecurity.isSafePluginModuleId(moduleId) else { return false }
    let registry = kernel.packRegistry
    let previousDialogueCatalog = registry.dialogueCatalog
    if let directory = packDirectory {
      guard registry.registerPluginPack(moduleId: moduleId, directory: directory) else { return false }
      NativeAudioPlayer.shared.preloadPluginAudio(
        owner: moduleId, audioMap: registry.pluginAudioFiles(moduleId: moduleId), baseDirectory: directory
      )
    }
    let activation = NativeAudioPlayer.shared.ownerActivationID(for: moduleId) ?? playbackActivation(for: moduleId) ?? UUID()
    floatingStage.playbackEvents.activate(moduleId, as: activation)
    autonomyController?.stateMachine.registerPluginScripts(sceneScripts, owner: moduleId)
    if packDirectory != nil {
      refreshPluginAssets(previousDialogueCatalog: previousDialogueCatalog)
    }
    return true
  }

  public func unmountPluginAssets(moduleId: String) {
    revokePlayback(moduleId: moduleId)
    let registry = kernel.packRegistry
    let formId = kernel.stateStore.profile.activeFormId
    let machine = autonomyController?.stateMachine
    let ownedIntents = registry.pluginOwnedIntentIds(moduleId: moduleId, forFormId: formId)
      .union(machine?.scriptRegistry.ownedIntentIds(owner: moduleId) ?? [])
    if let autonomyController {
      autonomyController.exitPluginIntentForUnload(ownedIntents: ownedIntents)
    } else if let pose = kernel.compositor.composedState(
      for: ActorRef.primaryPet.id, equippedAttachments: kernel.stateStore.profile.equippedAttachments
    )?.pose, ownedIntents.contains(pose.requestedIntent) || ownedIntents.contains(pose.resolvedIntent) {
      kernel.transitionPrimaryActor(toIntent: "idle.front", reason: "卸载扩展模块", audioAllowed: false, playsTransition: false)
    }
    machine?.unregisterPluginScripts(owner: moduleId)
    floatingStage.dismissPrimaryBubble(owner: moduleId)
    NativeAudioPlayer.shared.unloadPluginAudio(owner: moduleId)
    guard registry.isPluginPackMounted(moduleId: moduleId) else { return }
    let previousDialogueCatalog = registry.dialogueCatalog
    registry.unregisterPluginPack(moduleId: moduleId)
    let removedIntents = ownedIntents.filter { intent in
      registry.forms[formId]?.intents[intent] == nil && registry.forms[formId]?.fallbackIntents[intent] == nil
    }
    refreshPluginAssets(previousDialogueCatalog: previousDialogueCatalog, removedPrimaryIntents: removedIntents)
  }

  private func refreshPluginAssets(
    previousDialogueCatalog: [String: [DialogueEntry]], removedPrimaryIntents: Set<String> = []
  ) {
    floatingStage.clearAllAssetCaches(resync: false)
    parasiteStage.clearAllAssetCaches(resync: false)
    kernel.refreshPackAssets(previousDialogueCatalog: previousDialogueCatalog, removedPrimaryIntents: removedPrimaryIntents)
    autonomyController?.reconcileAfterPackAssetRefresh()
    onPackAssetsRefreshed?()
  }

  public func dataDirectory(for moduleId: String) -> URL {
    let dir = modulesRootDirectory.appendingPathComponent(moduleId, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  public func activePetScreenFrame() -> NSRect? {
    if parasiteStage.isActive, let f = parasiteStage.primaryActorScreenFrame {
      return f
    }
    if floatingStage.isActive, let f = floatingStage.primaryActorScreenFrame {
      return f
    }
    return nil
  }

  public func awardGrowthXP(xp: Double, metricKey: String? = nil, metricDelta: Double = 1.0) {
    // Growth is a domain mutation. A foreground performance must not preempt a reward.
    func addMetric(_ key: String, delta: Double) {
      kernel.applyDomainEvent(DomainEvent(
        type: DomainEventType.metricAdd, source: .capabilityModule,
        payload: ["key": .string(key), "delta": .number(max(1, delta))]
      ))
    }
    addMetric("growth_xp", delta: xp)
    if let metricKey, !metricKey.isEmpty {
      addMetric(metricKey, delta: metricDelta)
    }
  }
}

/// First-class pluggable capability contract: modules stay completely dormant (zero memory/timers/scenarios)
/// until enabled by the user, and can be toggled ON/OFF live at runtime without restarting.
@MainActor
public protocol PetCapabilityModule: AnyObject {
  var descriptor: CapabilityModuleDescriptor { get }
  var isActive: Bool { get }

  func activate(context: CapabilityRuntimeContext)
  func deactivate(context: CapabilityRuntimeContext)

  /// Optional live sync when `AppSettings` updates.
  func handleSettingsChanged(_ settings: AppSettings, context: CapabilityRuntimeContext)

  /// Optional compact summary chip shown on Pet Home when enabled (e.g. `"3 条待发"` / `"28分钟后喝水"`).
  func homeSummaryBadge() -> String?
  /// Optional gentle hint shown in Capability Center when disabled (e.g. `"本地保留 4 条历史充能"`).
  func disabledDataHint() -> String?

  /// Dynamic navigation tabs contributed to Pet Hub top bar when active.
  func contributedTabs() -> [CapabilityTabDescriptor]
  /// Dynamic right-click menu entries contributed to pet context menu when active.
  func contributedContextMenuItems(context: CapabilityRuntimeContext) -> [CapabilityMenuItem]
  /// Protocol-driven micro-surface rendered in the Quick Card `插件` lens & dynamic companion menu.
  func quickSurfaceDescriptor(context: CapabilityRuntimeContext) -> CapabilityQuickSurfaceDescriptor?

  /// Optional Level-2 hover flyout workbench attached smoothly beside the Right-Click Quick Card,
  /// letting users complete common plugin tasks in-place without dismissing the card or flashing the main window.
  func makeQuickFlyoutView(
    context: CapabilityRuntimeContext,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView?

  /// Primary tab view for any `routeId` contributed by this module.
  func makeTabView(routeId: String, context: CapabilityRuntimeContext) -> AnyView?

  /// Optional settings anchor title & section rendered inside Settings when active.
  var settingsAnchorId: String? { get }
  var settingsAnchorLabel: String? { get }
  func makeSettingsSectionView(context: CapabilityRuntimeContext) -> AnyView?
}

public extension PetCapabilityModule {
  func handleSettingsChanged(_ settings: AppSettings, context: CapabilityRuntimeContext) {}
  func homeSummaryBadge() -> String? { nil }
  func disabledDataHint() -> String? { nil }
  func contributedContextMenuItems(context: CapabilityRuntimeContext) -> [CapabilityMenuItem] { [] }
  func quickSurfaceDescriptor(context: CapabilityRuntimeContext) -> CapabilityQuickSurfaceDescriptor? { nil }
  func makeQuickFlyoutView(
    context: CapabilityRuntimeContext,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView? { nil }
  var settingsAnchorId: String? { nil }
  var settingsAnchorLabel: String? { nil }
  func makeSettingsSectionView(context: CapabilityRuntimeContext) -> AnyView? { nil }
}

@MainActor
public protocol DropReceivingCapability: PetCapabilityModule {
  var supportsDesktopQuickAdd: Bool { get }
  var acceptsExternalDrop: Bool { get }
  var internalDropType: NSPasteboard.PasteboardType? { get }
  func handleExternalDrop(
    text: String?, fileURLs: [URL], imageData: Data?, screenPoint: NSPoint,
    onParasiteStage: Bool, context: CapabilityRuntimeContext
  ) -> Bool
  func handleInternalDrop(_ source: any PetInternalDragSource) -> Bool
  func handleDesktopDropHoverChanged(hovering: Bool, isInternalCard: Bool)
  func handleDesktopDropApproachChanged(approaching: Bool, isInternalCard: Bool, directionX: CGFloat)
}

public extension DropReceivingCapability {
  var supportsDesktopQuickAdd: Bool { false }
  var internalDropType: NSPasteboard.PasteboardType? { nil }
  func handleInternalDrop(_ source: any PetInternalDragSource) -> Bool { false }
  func handleDesktopDropHoverChanged(hovering: Bool, isInternalCard: Bool) {}
  func handleDesktopDropApproachChanged(approaching: Bool, isInternalCard: Bool, directionX: CGFloat) {}
}

@MainActor
public protocol LiftShakeHandlingCapability: PetCapabilityModule {
  func handleDesktopLiftShakeProgress(step: Int, nowMs: Int64) -> Bool
  func handleDesktopPetShaken(nowMs: Int64) -> Bool
  func handleDesktopLiftShakeSessionEnded()
  func cancelLiftEffects(_ token: LiftSessionToken)
}

@MainActor
protocol PetPokeInterceptingCapability: PetCapabilityModule {
  func interceptPoke() -> Bool
}

public enum CapabilityWindowLayout: Sendable { case scrolling, canvas, conversation }

@MainActor
public protocol WindowPresentationCapability: PetCapabilityModule {
  var windowRoute: String { get }
  var routeAlias: String { get }
  var windowLayout: CapabilityWindowLayout { get }
  func windowPresentationChanged(visible: Bool, frame: NSRect?)
  func workbenchPresentationChanged(visible: Bool, frame: NSRect?)
}

public extension WindowPresentationCapability {
  var windowLayout: CapabilityWindowLayout { .scrolling }
  func windowPresentationChanged(visible: Bool, frame: NSRect?) {}
  func workbenchPresentationChanged(visible: Bool, frame: NSRect?) {}
}

public enum CapabilityLifecycleEvent: Equatable, Sendable {
  case foreground, background, screenSaverStarted, screenSaverStopped, sleep, wake, willUnload
}

/// Display lock and screen saver can overlap. Resume on the last release only.
struct CapabilitySuspension {
  private(set) var sleeping = false
  private(set) var screenSaver = false
  var suspended: Bool { sleeping || screenSaver }

  mutating func update(_ event: CapabilityLifecycleEvent) -> Bool? {
    let wasSuspended = suspended
    switch event {
    case .sleep: sleeping = true
    case .wake: sleeping = false
    case .screenSaverStarted: screenSaver = true
    case .screenSaverStopped: screenSaver = false
    case .willUnload: self = Self()
    case .foreground, .background: break
    }
    return wasSuspended == suspended ? nil : suspended
  }
}

@MainActor
public protocol SystemLifecycleObservingCapability: PetCapabilityModule {
  func handleLifecycle(_ event: CapabilityLifecycleEvent)
}

@MainActor
public protocol NaturalCommandHandlingCapability: PetCapabilityModule {
  func handleNaturalCommand(_ input: String) -> String?
  func disabledCommandResponse(_ input: String) -> String?
}

public extension NaturalCommandHandlingCapability {
  func disabledCommandResponse(_ input: String) -> String? { nil }
}
