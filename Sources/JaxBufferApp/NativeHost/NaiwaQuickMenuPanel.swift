import AppKit
import Observation
import os
import PetCore
import QuartzCore
import SwiftUI

/// Persisted snapshot of the right-click Quick Card's last visual state across close/reopen & app restarts.
public struct NaiwaQuickMenuPersistedState: Equatable, Sendable, Codable {
  public var lastLensRaw: String
  public var lastFlyoutTargetRaw: String?
  public var lastBufferFlyoutMode: String
  public var lastOriginX: Double?
  public var lastOriginY: Double?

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

/// Lightweight `UserDefaults`-backed store remembering the Quick Card's last lens, Level-2 flyout,
/// Buffer Charge sub-mode, and dragged screen origin (injectable `UserDefaults` for isolated XCTests).
@MainActor
public final class NaiwaQuickMenuStateStore {
  public static let shared = NaiwaQuickMenuStateStore()

  private let defaults: UserDefaults
  private let storageKey: String
  public private(set) var state: NaiwaQuickMenuPersistedState

  public init(
    defaults: UserDefaults = .standard,
    storageKey: String = "top.jaxcn.buffer.quick_menu_persisted_state.v1"
  ) {
    self.defaults = defaults
    self.storageKey = storageKey
    if let data = defaults.data(forKey: storageKey),
       let decoded = try? JSONDecoder().decode(NaiwaQuickMenuPersistedState.self, from: data) {
      self.state = decoded
    } else {
      self.state = NaiwaQuickMenuPersistedState()
    }
  }

  public func saveLens(_ lens: NaiwaQuickMenuLens) {
    guard state.lastLensRaw != lens.rawValue else { return }
    state.lastLensRaw = lens.rawValue
    persist()
  }

  public func saveFlyoutTarget(_ target: NaiwaQuickFlyoutTarget?) {
    let raw = target?.serializedKey
    guard state.lastFlyoutTargetRaw != raw else { return }
    state.lastFlyoutTargetRaw = raw
    persist()
  }

  public func saveBufferFlyoutMode(_ mode: String) {
    let normalized = (mode == "belly") ? "belly" : "workbench"
    guard state.lastBufferFlyoutMode != normalized else { return }
    state.lastBufferFlyoutMode = normalized
    persist()
  }

  public func saveOrigin(_ origin: NSPoint?) {
    let nextX = origin.map { Double(round($0.x)) }
    let nextY = origin.map { Double(round($0.y)) }
    guard state.lastOriginX != nextX || state.lastOriginY != nextY else { return }
    state.lastOriginX = nextX
    state.lastOriginY = nextY
    persist()
  }

  public func reset() {
    state = NaiwaQuickMenuPersistedState()
    defaults.removeObject(forKey: storageKey)
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(state) {
      defaults.set(data, forKey: storageKey)
    }
  }
}

/// Observable ViewModel backing the single reused `NSHostingView` inside `NaiwaQuickMenuPanel` so
/// reopening the persistent panel updates live state in-place in `< 2ms` with zero SwiftUI teardown!
@MainActor
@Observable
public final class NaiwaQuickMenuViewModel {
  public var snapshot: NaiwaQuickMenuSnapshot
  public var activeLens: NaiwaQuickMenuLens
  public var selectedMode: InitiativeLevel
  public var isCompanionModeExpanded: Bool
  public var audioEnabled: Bool
  public var showsAIChatInput: Bool
  public var pluginSurfaces: [CapabilityQuickSurfaceDescriptor]
  public var pluginToggleItems: [NaiwaQuickPluginToggleItem]
  @ObservationIgnored public var actions: NaiwaQuickMenuActions
  @ObservationIgnored public var onLensChanged: ((NaiwaQuickMenuLens) -> Void)?

  public init(snapshot: NaiwaQuickMenuSnapshot, actions: NaiwaQuickMenuActions) {
    self.snapshot = snapshot
    self.activeLens = snapshot.initialLens
    self.selectedMode = snapshot.initiativeLevel == .custom ? .balanced : snapshot.initiativeLevel
    self.isCompanionModeExpanded = snapshot.initiallyExpandCompanionMode
    self.audioEnabled = snapshot.audioEnabled
    self.showsAIChatInput = snapshot.showsAIChatInput
    self.pluginSurfaces = actions.pluginSurfacesProvider()
    self.pluginToggleItems = actions.pluginToggleItemsProvider()
    self.actions = actions
  }

  public func apply(
    snapshot next: NaiwaQuickMenuSnapshot,
    actions nextActions: NaiwaQuickMenuActions,
    lensOverride: NaiwaQuickMenuLens? = nil
  ) {
    self.actions = nextActions
    self.snapshot = next
    self.activeLens = lensOverride ?? next.initialLens
    self.selectedMode = next.initiativeLevel == .custom ? .balanced : next.initiativeLevel
    self.isCompanionModeExpanded = next.initiallyExpandCompanionMode
    self.audioEnabled = next.audioEnabled
    self.showsAIChatInput = nextActions.isAIChatReadyProvider() || next.showsAIChatInput
    self.pluginSurfaces = nextActions.pluginSurfacesProvider()
    self.pluginToggleItems = nextActions.pluginToggleItemsProvider()
  }

  public func refreshPluginsLive() {
    pluginSurfaces = actions.pluginSurfacesProvider()
    pluginToggleItems = actions.pluginToggleItemsProvider()
    showsAIChatInput = actions.isAIChatReadyProvider()
  }

  public var isBufferModuleEnabledInSurface: Bool {
    pluginSurfaces.contains { $0.moduleId == CapabilityModuleId.bufferCharge }
  }
}

/// Active lens inside the fixed-height Right-Click Quick Card.
public enum NaiwaQuickMenuLens: String, CaseIterable, Sendable, Equatable {
  case interact
  case perform
  case plugins

  public var label: String {
    switch self {
    case .interact: return "互动"
    case .perform: return "整活"
    case .plugins: return "插件"
    }
  }
}

/// Lightweight toggle descriptor rendered in the inline plugin manager drawer inside Quick Card.
public struct NaiwaQuickPluginToggleItem: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let subtitle: String
  public let isEnabled: Bool

  public init(id: String, title: String, subtitle: String, isEnabled: Bool) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.isEnabled = isEnabled
  }
}

/// Lightweight dance/scene chip metadata for the Quick Card `整活` lens.
public struct NaiwaQuickPerformanceOption: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String

  public init(id: String, title: String) {
    self.id = id
    self.title = title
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
  public var showsAIChatInput: Bool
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
    self.showsAIChatInput = showsAIChatInput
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
  public var isAIChatReadyProvider: () -> Bool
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
    self.isAIChatReadyProvider = isAIChatReadyProvider
    self.workspacePrefsProvider = workspacePrefsProvider
    self.onSelectTheme = onSelectTheme
    self.onSelectPetScale = onSelectPetScale
    self.onToggleFocusProtection = onToggleFocusProtection
    self.onSetAudioVolume = onSetAudioVolume
    self.onOpenWorkspaceTab = onOpenWorkspaceTab
  }
}

/// Persistent, fixed-height, draggable 3-lens warm-clay floating companion card triggered by right-clicking Naiwa.
/// Conforms 100% to `Clay UI Kit Standard v1.0`: locked panel geometry (zero height jumping across
/// lenses or inline drawers), true persistence (stays open across actions & desktop clicks until explicitly closed),
/// full state memory across reopen, direct Home-page plugin quick-dock, reusable `< 2ms` warm hosting view.
@MainActor
public final class NaiwaQuickMenuPanel: NSPanel {
  public static let cardWidth: CGFloat = 392
  public static let cardHeight: CGFloat = 486
  public static let shadowMargin: CGFloat = 12
  /// Height of the top header drag strip inside the visible card (excluding outer `shadowMargin`).
  public static let headerDragHeight: CGFloat = 57
  public static let fixedPanelSize = NSSize(
    width: cardWidth + shadowMargin * 2,
    height: cardHeight + shadowMargin * 2
  )

  /// Exact window-coordinate rectangle of the draggable top header strip (AppKit bottom-left origin).
  public static var headerDragWindowRect: NSRect {
    NSRect(
      x: shadowMargin,
      y: shadowMargin + cardHeight - headerDragHeight,
      width: cardWidth,
      height: headerDragHeight
    )
  }

  /// Returns `true` iff `windowPoint` (in panel window coordinates) lies inside the top header drag strip.
  public static func isPointInHeaderDragZone(_ windowPoint: NSPoint) -> Bool {
    headerDragWindowRect.contains(windowPoint)
  }

  /// Test hook that intercepts validated header drags so headless XCTests can assert drag gating
  /// without entering AppKit's modal WindowServer drag loop.
  public var onHeaderDragForTesting: ((NSEvent) -> Void)?

  /// Injectable state persistence store (defaults to `.shared`; tests can swap in an isolated store).
  public var stateStore: NaiwaQuickMenuStateStore = .shared

  /// Optional provider returning the desktop pet's current screen rect so double-clicking Naiwa
  /// herself is NEVER mistaken for blank desktop space.
  public var petScreenFrameProvider: (() -> NSRect?)?

  private var localMonitor: Any?
  private var globalDoubleClickMonitor: Any?
  private var globalMouseMoveMonitor: Any?
  private var localMouseMoveMonitor: Any?
  private var hostingView: InstrumentedMenuHostingView<NaiwaQuickMenuRootView>?
  public var hostingViewObjectIdForTesting: ObjectIdentifier? { hostingView.map(ObjectIdentifier.init) }
  public private(set) var viewModel: NaiwaQuickMenuViewModel?
  private var secondaryPanel: NaiwaQuickSecondaryPanel?
  public private(set) var flyoutCoordinator = NaiwaQuickFlyoutCoordinator()
  private var preferredFlyoutSide: NaiwaQuickFlyoutSide = .right
  private var activeTheme: ThemeController?
  private var activeActions: NaiwaQuickMenuActions?
  private var lastPresentedAnimated: Bool = true
  private var lastTrackedFrameForFlyoutSide: NSRect? = nil
  private var preservesStateOnCurrentSession: Bool = true
  private let pointerMoveThrottleLock = OSAllocatedUnfairLock<(time: CFTimeInterval, point: NSPoint)>(
    initialState: (0, .zero)
  )

  public init() {
    super.init(
      contentRect: NSRect(origin: .zero, size: Self.fixedPanelSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 4)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    isMovable = true
    isMovableByWindowBackground = false
  }

  public override var canBecomeKey: Bool { true }
  public override var canBecomeMain: Bool { false }

  /// True whenever this persistent Quick Panel is visible AND exposing a Buffer Charge surface
  /// (either Level-2 Buffer flyout visibly open, OR Level-1 Home quick-dock / Plugins lens while Buffer is active).
  public var isBufferSurfaceVisible: Bool {
    guard isVisible else { return false }
    if isSecondaryPanelVisible && flyoutCoordinator.activeTarget == .pluginModule(CapabilityModuleId.bufferCharge) {
      return true
    }
    guard let vm = viewModel, vm.isBufferModuleEnabledInSurface else { return false }
    return vm.activeLens == .interact || vm.activeLens == .plugins
  }

  /// Target screen coordinate for flying a spat card directly into the visible Quick Panel Buffer surface.
  public var bufferDropDestinationScreenPoint: NSPoint? {
    guard isBufferSurfaceVisible else { return nil }
    if flyoutCoordinator.activeTarget == .pluginModule(CapabilityModuleId.bufferCharge),
       let sec = secondaryPanel, sec.isVisible {
      let r = sec.visualScreenRect
      return NSPoint(x: r.midX, y: r.maxY - 120)
    }
    let r = frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
    return NSPoint(x: r.midX, y: r.maxY - 132)
  }

  /// Clamps a saved panel origin safely inside available screens so multi-monitor unplugs never lose the card.
  public static func clampedPersistedFrame(
    savedOrigin: NSPoint,
    panelSize: NSSize = fixedPanelSize,
    visibleFrames: [NSRect]
  ) -> NSRect? {
    guard !visibleFrames.isEmpty else { return nil }
    let rawRect = NSRect(origin: savedOrigin, size: panelSize)
    let targetVF = visibleFrames.first(where: { $0.intersects(rawRect) }) ?? visibleFrames[0]
    let margin: CGFloat = 12.0
    let maxX = max(targetVF.minX + margin, targetVF.maxX - panelSize.width - margin)
    let maxY = max(targetVF.minY + margin, targetVF.maxY - panelSize.height - margin)
    let x = round(min(max(targetVF.minX + margin, savedOrigin.x), maxX))
    let y = round(min(max(targetVF.minY + margin, savedOrigin.y), maxY))
    return NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
  }

  /// Pure screen-safe anchor calculation guaranteeing 100% visibility inside `visibleFrame`
  /// (especially when Naiwa rests near the bottom edge / Dock or top edge / menu bar).
  public static func anchoredFrame(
    panelSize: NSSize = fixedPanelSize,
    near petFrame: NSRect,
    visibleFrame vf: NSRect
  ) -> NSRect {
    let margin: CGFloat = 12.0
    let gap: CGFloat = 8.0

    let fitsRight = (petFrame.maxX + gap + panelSize.width <= vf.maxX - margin)
    let rawX: CGFloat = fitsRight
      ? (petFrame.maxX + gap)
      : (petFrame.minX - gap - panelSize.width)

    let lowerZoneThreshold = vf.minY + vf.height * 0.35
    let upperZoneThreshold = vf.maxY - vf.height * 0.35
    let rawY: CGFloat
    if petFrame.midY <= lowerZoneThreshold {
      // Bottom-up lift: anchor card cleanly above the Dock / floor so bottom content is never buried.
      rawY = max(vf.minY + margin, petFrame.minY - shadowMargin + 4)
    } else if petFrame.midY >= upperZoneThreshold {
      // Top-down hang: align card top neatly with Naiwa without clipping the menu bar.
      rawY = min(vf.maxY - panelSize.height - margin, petFrame.maxY - panelSize.height + shadowMargin - 4)
    } else {
      rawY = petFrame.midY - panelSize.height * 0.50
    }

    let maxX = max(vf.minX + margin, vf.maxX - panelSize.width - margin)
    let maxY = max(vf.minY + margin, vf.maxY - panelSize.height - margin)
    let x = round(min(max(vf.minX + margin, rawX), maxX))
    let y = round(min(max(vf.minY + margin, rawY), maxY))
    return NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
  }

  public func present(
    snapshot: NaiwaQuickMenuSnapshot,
    theme: ThemeController,
    anchorPetFrame: NSRect,
    actions: NaiwaQuickMenuActions,
    animated: Bool = true,
    preservePersistedState: Bool = false
  ) {
    let tOpenStart = CACurrentMediaTime()
    let previousTheme = activeTheme
    preservesStateOnCurrentSession = preservePersistedState
    activeTheme = theme
    activeActions = actions
    lastPresentedAnimated = animated

    let restoredLens: NaiwaQuickMenuLens
    let restoredFlyout: NaiwaQuickFlyoutTarget?
    if preservePersistedState {
      restoredLens = stateStore.state.lastLens
      let savedFlyout = stateStore.state.lastFlyoutTarget
      if case .pluginModule(let modId) = savedFlyout {
        let stillEnabled = actions.pluginSurfacesProvider().contains { $0.moduleId == modId && $0.supportsQuickFlyout }
        restoredFlyout = stillEnabled ? savedFlyout : nil
      } else {
        restoredFlyout = savedFlyout
      }
    } else {
      restoredLens = snapshot.initialLens
      restoredFlyout = snapshot.initialFlyoutTarget
    }

    let coordinator = flyoutCoordinator
    coordinator.suspendForPersistentHide()
    if previousTheme !== theme {
      secondaryPanel?.teardown(from: self)
      secondaryPanel = nil
    }

    let isWarmReuse: Bool
    let host: InstrumentedMenuHostingView<NaiwaQuickMenuRootView>
    if let existingHost = hostingView, let vm = viewModel, previousTheme === theme {
      vm.apply(snapshot: snapshot, actions: actions, lensOverride: restoredLens)
      vm.onLensChanged = { [weak self] lens in
        guard let self, self.preservesStateOnCurrentSession else { return }
        self.stateStore.saveLens(lens)
      }
      host = existingHost
      isWarmReuse = true
    } else {
      let vm = NaiwaQuickMenuViewModel(snapshot: snapshot, actions: actions)
      vm.activeLens = restoredLens
      vm.onLensChanged = { [weak self] lens in
        guard let self, self.preservesStateOnCurrentSession else { return }
        self.stateStore.saveLens(lens)
      }
      viewModel = vm
      let root = NaiwaQuickMenuRootView(
        viewModel: vm,
        theme: theme,
        flyoutCoordinator: coordinator,
        beginDrag: { [weak self] event in
          guard let self else { return }
          guard let dragEvent = event ?? NSApp.currentEvent else { return }
          guard Self.isPointInHeaderDragZone(dragEvent.locationInWindow) else { return }
          ClayHoverTooltipController.shared.hideAll()
          if let hook = self.onHeaderDragForTesting {
            hook(dragEvent)
          } else {
            self.performDrag(with: dragEvent)
            if self.preservesStateOnCurrentSession {
              self.stateStore.saveOrigin(self.frame.origin)
            }
          }
        },
        onDoubleClickBlank: { [weak self] in
          self?.dismiss()
        }
      )
      let createdHost = InstrumentedMenuHostingView(rootView: root)
      createdHost.safeAreaRegions = []
      createdHost.wantsLayer = true
      createdHost.layer?.backgroundColor = NSColor.clear.cgColor
      contentView = createdHost
      hostingView = createdHost
      host = createdHost
      isWarmReuse = false
    }

    let desiredAppearance = theme.nsAppearance
    if appearance?.name != desiredAppearance?.name {
      appearance = desiredAppearance
    }

    let allVisibleFrames = NSScreen.screens.map(\.visibleFrame)
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorPetFrame) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let targetFrame: NSRect
    if preservePersistedState,
       let savedOrigin = stateStore.state.lastOrigin,
       let clamped = Self.clampedPersistedFrame(savedOrigin: savedOrigin, panelSize: Self.fixedPanelSize, visibleFrames: allVisibleFrames.isEmpty ? [vf] : allVisibleFrames) {
      targetFrame = clamped
    } else {
      targetFrame = Self.anchoredFrame(panelSize: Self.fixedPanelSize, near: anchorPetFrame, visibleFrame: vf)
    }
    setFrame(targetFrame, display: false)

    // Prefer opening Level-2 to the right (matching all `›` chevrons) whenever screen room permits,
    // flipping cleanly to the left only near the right screen edge.
    let targetVF = NSScreen.screens.first(where: { $0.frame.intersects(targetFrame) })?.visibleFrame ?? vf
    let primaryVisual = targetFrame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
    let fitsRight = (primaryVisual.maxX + NaiwaQuickFlyoutGeometry.visualGap + NaiwaQuickFlyoutGeometry.cardWidth <= targetVF.maxX - 10)
    preferredFlyoutSide = fitsRight ? .right : .left
    lastTrackedFrameForFlyoutSide = targetFrame

    coordinator.primaryVisualRectProvider = { [weak self] in
      guard let self, self.isVisible else { return nil }
      return self.frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
    }
    coordinator.secondaryVisualRectProvider = { [weak self] in
      guard let sec = self?.secondaryPanel, sec.isVisible else { return nil }
      return sec.visualScreenRect
    }
    coordinator.onTargetChanged = { [weak self] target in
      guard let self else { return }
      if self.preservesStateOnCurrentSession && self.isVisible {
        self.stateStore.saveFlyoutTarget(target)
      }
      self.syncSecondaryPanel(target: target)
    }

    if animated {
      alphaValue = 0.0
      orderFrontRegardless()
      makeKey()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.10
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
        animator().alphaValue = 1.0
      }
    } else {
      alphaValue = 1.0
      orderFrontRegardless()
      makeKey()
    }

    let openCommitMs = (CACurrentMediaTime() - tOpenStart) * 1000.0
    host.armMenuMetric(
      kind: "L1_OPEN",
      target: restoredLens.rawValue,
      startedAt: tOpenStart,
      commitMs: openCommitMs,
      waitMs: 0,
      warmHit: isWarmReuse
    )

    if let targetFlyout = restoredFlyout {
      // Always force-notify on reopen so a warm coordinator whose `activeTarget` was preserved
      // across persistent hide unconditionally re-attaches & displays `secondaryPanel` right away!
      coordinator.openImmediately(targetFlyout, pinned: true, forceNotify: true)
    } else {
      coordinator.close(notify: true)
      if secondaryPanel?.isVisible == true || secondaryPanel?.isShowingAttached == true {
        syncSecondaryPanel(target: nil)
      }
    }

    installDismissMonitors()
  }

  public var isSecondaryPanelVisible: Bool {
    guard let sec = secondaryPanel else { return false }
    return (sec.isShowingAttached || sec.isVisible) && flyoutCoordinator.activeTarget != nil
  }

  public func openFlyoutForTesting(_ target: NaiwaQuickFlyoutTarget) {
    flyoutCoordinator.openImmediately(target, pinned: true)
  }

  public func flushSecondaryLayoutForTesting() {
    secondaryPanel?.flushLayoutForTesting()
  }

  private func syncSecondaryPanel(target: NaiwaQuickFlyoutTarget?) {
    guard let theme = activeTheme, let actions = activeActions else { return }
    if target != nil {
      // Only re-scan screens when Level-1 actually moved since our last placement!
      if lastTrackedFrameForFlyoutSide != self.frame {
        let screen = self.screen
          ?? NSScreen.screens.first(where: { $0.frame.intersects(self.frame) })
          ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let primaryVisual = self.frame.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
        let fitsRight = (primaryVisual.maxX + NaiwaQuickFlyoutGeometry.visualGap + NaiwaQuickFlyoutGeometry.cardWidth <= vf.maxX - 10)
        preferredFlyoutSide = fitsRight ? .right : .left
        lastTrackedFrameForFlyoutSide = self.frame
      }

      let sec = secondaryPanel ?? NaiwaQuickSecondaryPanel()
      secondaryPanel = sec
      sec.attachAndShow(
        beside: self,
        preferredSide: preferredFlyoutSide,
        coordinator: flyoutCoordinator,
        theme: theme,
        actions: actions,
        animated: lastPresentedAnimated
      )
      installFlyoutMouseMoveMonitorsIfNeeded()
    } else {
      removeFlyoutMouseMoveMonitors()
      secondaryPanel?.hide(detachFrom: self, animated: lastPresentedAnimated)
    }
  }

  /// Closes the persistent panel while persisting its exact state (lens, open flyout, dragged position)
  /// and keeping the warm SwiftUI `hostingView` alive for sub-millisecond reopen!
  public func dismiss(forceTeardown: Bool = false) {
    ClayHoverTooltipController.shared.hideAll()
    if preservesStateOnCurrentSession && isVisible {
      if let vm = viewModel {
        stateStore.saveLens(vm.activeLens)
      }
      let persistedTarget = isSecondaryPanelVisible ? flyoutCoordinator.activeTarget : nil
      stateStore.saveFlyoutTarget(persistedTarget)
      stateStore.saveOrigin(frame.origin)
    }
    removeDismissMonitors()
    flyoutCoordinator.onTargetChanged = nil
    if forceTeardown {
      flyoutCoordinator.close(notify: false)
      secondaryPanel?.teardown(from: self)
      secondaryPanel = nil
      lastTrackedFrameForFlyoutSide = nil
      activeTheme = nil
      activeActions = nil
      orderOut(nil)
      hostingView = nil
      viewModel = nil
      contentView = nil
    } else {
      flyoutCoordinator.suspendForPersistentHide()
      secondaryPanel?.hide(detachFrom: self, animated: false)
      orderOut(nil)
    }
  }

  @discardableResult
  public func captureContentSnapshotPNG(to url: URL) -> Bool {
    guard let host = hostingView else { return false }
    host.layoutSubtreeIfNeeded()
    displayIfNeeded()
    CATransaction.flush()

    let bounds = host.bounds
    guard bounds.width > 1, bounds.height > 1,
          let primaryRep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
      return false
    }
    host.cacheDisplay(in: bounds, to: primaryRep)

    let pngData: Data?
    if isSecondaryPanelVisible, let sec = secondaryPanel, let secondaryRep = sec.renderBitmapRep() {
      // Composite Level-1 + Level-2 side-by-side in exact visual spacing for full visual audit!
      let scale = max(1, Int((primaryRep.pixelsWide / max(1, Int(bounds.width.rounded())))))
      let gapPx = Int((NaiwaQuickFlyoutGeometry.visualGap * CGFloat(scale)).rounded())
      let padOverlap = Int((NaiwaQuickMenuPanel.shadowMargin * 2 * CGFloat(scale)).rounded())
      let totalW = primaryRep.pixelsWide + secondaryRep.pixelsWide - padOverlap + gapPx
      let totalH = max(primaryRep.pixelsHigh, secondaryRep.pixelsHigh)
      let leftIsSecondary = (flyoutCoordinator.resolvedSide == .left)
      let cs = CGColorSpaceCreateDeviceRGB()
      if let ctx = CGContext(
        data: nil,
        width: totalW,
        height: totalH,
        bitsPerComponent: 8,
        bytesPerRow: totalW * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ), let pCG = primaryRep.cgImage, let sCG = secondaryRep.cgImage {
        let pX = leftIsSecondary ? (secondaryRep.pixelsWide - padOverlap + gapPx) : 0
        let sX = leftIsSecondary ? 0 : (primaryRep.pixelsWide - padOverlap + gapPx)
        ctx.draw(pCG, in: CGRect(x: pX, y: 0, width: primaryRep.pixelsWide, height: primaryRep.pixelsHigh))
        ctx.draw(sCG, in: CGRect(x: sX, y: 0, width: secondaryRep.pixelsWide, height: secondaryRep.pixelsHigh))
        if let composed = ctx.makeImage() {
          pngData = NSBitmapImageRep(cgImage: composed).representation(using: .png, properties: [:])
        } else {
          pngData = primaryRep.representation(using: .png, properties: [:])
        }
      } else {
        pngData = primaryRep.representation(using: .png, properties: [:])
      }
    } else {
      pngData = primaryRep.representation(using: .png, properties: [:])
    }

    guard let png = pngData else { return false }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try png.write(to: url, options: .atomic)
      return true
    } catch {
      return false
    }
  }

  /// Evaluates whether a mouse click on `eventWindow` belongs inside this Quick Card hierarchy
  /// (either Level-1 panel, Level-2 child panel, or attached sheets/popovers) so clicks NEVER mis-dismiss!
  public func ownsInteractionWindow(_ eventWindow: NSWindow?) -> Bool {
    guard let win = eventWindow else { return false }
    if win === self || win === secondaryPanel { return true }
    if let parent = win.parent, (parent === self || parent === secondaryPanel) { return true }
    if let sheetParent = win.sheetParent, (sheetParent === self || sheetParent === secondaryPanel) { return true }
    return false
  }

  /// Pure decision logic for external double-click dismissal:
  /// dismisses ONLY when double-clicking blank Desktop wallpaper outside Level-1, Level-2,
  /// the Desktop Pet, and every visible normal application window (so double-clicking a word
  /// inside Cursor/Chrome to replace it with a Buffer card NEVER closes the panel!).
  public static func shouldDismissOnExternalDoubleClick(
    screenPoint: NSPoint,
    primaryFrame: NSRect,
    secondaryFrame: NSRect?,
    petFrame: NSRect?,
    normalWindowRects: [NSRect]
  ) -> Bool {
    if primaryFrame.contains(screenPoint) { return false }
    if let sec = secondaryFrame, sec.contains(screenPoint) { return false }
    if let pet = petFrame, pet.contains(screenPoint) { return false }
    return !normalWindowRects.contains(where: { $0.contains(screenPoint) })
  }

  /// Queries visible normal-layer (`layer == 0`) external app windows converted into AppKit bottom-left screen coordinates.
  /// Invoked ONLY when a global double-click fires while the Quick Panel is open (zero idle overhead).
  private static func visibleNormalAppWindowFramesInAppKitCoords() -> [NSRect] {
    guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
      return []
    }
    let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 900.0
    let selfPID = ProcessInfo.processInfo.processIdentifier
    var rects: [NSRect] = []
    rects.reserveCapacity(16)
    for info in rawList {
      guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
      if let ownerPID = info[kCGWindowOwnerPID as String] as? Int32, ownerPID == selfPID { continue }
      if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
      guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
            let cgRect = CGRect(dictionaryRepresentation: boundsDict),
            cgRect.width > 1, cgRect.height > 1 else { continue }
      let appKitY = primaryMaxY - cgRect.origin.y - cgRect.height
      rects.append(NSRect(x: cgRect.origin.x, y: appKitY, width: cgRect.width, height: cgRect.height))
    }
    return rects
  }

  /// Persistent monitor: NEVER auto-dismisses on single outside clicks!
  /// Handles:
  /// 1. `Esc` when Level-1 or Level-2 is key (respecting IME marked text & Level-2 inline card edit).
  /// 2. External double-click on blank macOS Desktop wallpaper (`shouldDismissOnExternalDoubleClick`).
  /// 3. Marking Level-2 interactions as pinned.
  private func installDismissMonitors() {
    removeDismissMonitors()
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
      guard let self, self.isVisible else { return event }
      if event.type == .keyDown && event.keyCode == 53 && self.ownsInteractionWindow(event.window) { // Esc
        if self.flyoutCoordinator.isEditingInlineText {
          return event
        }
        if let textView = event.window?.firstResponder as? NSTextView, textView.hasMarkedText() {
          return event
        }
        self.dismiss()
        return nil
      }
      if event.type == .leftMouseDown || event.type == .rightMouseDown {
        if let sec = self.secondaryPanel, event.window === sec {
          self.flyoutCoordinator.markInteracted()
        }
      }
      return event
    }

    globalDoubleClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
      guard event.clickCount == 2 else { return }
      let screenPt = NSEvent.mouseLocation
      Task { @MainActor [weak self] in
        guard let self, self.isVisible else { return }
        let secFrame = (self.secondaryPanel?.isVisible == true) ? self.secondaryPanel?.frame : nil
        let petFrame = self.petScreenFrameProvider?()
        let normalWindows = Self.visibleNormalAppWindowFramesInAppKitCoords()
        if Self.shouldDismissOnExternalDoubleClick(
          screenPoint: screenPt,
          primaryFrame: self.frame,
          secondaryFrame: secFrame,
          petFrame: petFrame,
          normalWindowRects: normalWindows
        ) {
          self.dismiss()
        }
      }
    }
  }

  private func installFlyoutMouseMoveMonitorsIfNeeded() {
    guard localMouseMoveMonitor == nil && globalMouseMoveMonitor == nil else { return }
    let throttleLock = pointerMoveThrottleLock
    localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
      guard let self else { return event }
      let pt = NSEvent.mouseLocation
      let now = CACurrentMediaTime()
      let shouldProcess = throttleLock.withLock { st -> Bool in
        let moved = hypot(pt.x - st.point.x, pt.y - st.point.y)
        guard moved >= 2.0 || (now - st.time) >= 0.016 else { return false }
        st = (now, pt)
        return true
      }
      if shouldProcess && self.flyoutCoordinator.activeTarget != nil {
        self.flyoutCoordinator.handlePointerMoved(screenPoint: pt)
      }
      return event
    }
    globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
      let pt = NSEvent.mouseLocation
      let now = CACurrentMediaTime()
      let shouldProcess = throttleLock.withLock { st -> Bool in
        let moved = hypot(pt.x - st.point.x, pt.y - st.point.y)
        guard moved >= 3.0 && (now - st.time) >= 0.024 else { return false }
        st = (now, pt)
        return true
      }
      guard shouldProcess else { return }
      Task { @MainActor [weak self] in
        guard let self, self.flyoutCoordinator.activeTarget != nil else { return }
        self.flyoutCoordinator.handlePointerMoved(screenPoint: pt)
      }
    }
  }

  private func removeFlyoutMouseMoveMonitors() {
    if let gm = globalMouseMoveMonitor {
      NSEvent.removeMonitor(gm)
      globalMouseMoveMonitor = nil
    }
    if let lm = localMouseMoveMonitor {
      NSEvent.removeMonitor(lm)
      localMouseMoveMonitor = nil
    }
  }

  private func removeDismissMonitors() {
    if let l = localMonitor {
      NSEvent.removeMonitor(l)
      localMonitor = nil
    }
    if let gdc = globalDoubleClickMonitor {
      NSEvent.removeMonitor(gdc)
      globalDoubleClickMonitor = nil
    }
    removeFlyoutMouseMoveMonitors()
  }
}

// MARK: - Lightweight Header Drag Surface (AppKit performDrag, Top Header Only)

private struct QuickCardDragSurface: NSViewRepresentable {
  let onDragStart: (NSEvent?) -> Void
  let onDoubleClickBlank: () -> Void

  func makeNSView(context: Context) -> QuickCardDragNSView {
    let view = QuickCardDragNSView()
    view.onDragStart = onDragStart
    view.onDoubleClickBlank = onDoubleClickBlank
    return view
  }

  func updateNSView(_ nsView: QuickCardDragNSView, context: Context) {
    nsView.onDragStart = onDragStart
    nsView.onDoubleClickBlank = onDoubleClickBlank
  }
}

final class QuickCardDragNSView: NSView {
  var onDragStart: ((NSEvent?) -> Void)?
  var onDoubleClickBlank: (() -> Void)?

  override var mouseDownCanMoveWindow: Bool { false }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    ClayHoverTooltipController.shared.hideAll()
    if event.clickCount == 2 {
      onDoubleClickBlank?()
      return
    }
    onDragStart?(event)
  }
}

// MARK: - SwiftUI Fixed-Height 3-Lens Clay Quick Card View (100% ThemeController + ClayUI)

public struct NaiwaQuickMenuRootView: View {
  @Bindable var viewModel: NaiwaQuickMenuViewModel
  @Bindable var theme: ThemeController
  @Bindable var flyoutCoordinator: NaiwaQuickFlyoutCoordinator
  let beginDrag: (NSEvent?) -> Void
  let onDoubleClickBlank: () -> Void

  private static let viewportHeight: CGFloat = 316

  @State private var chatDraft: String = ""
  @SwiftUI.FocusState private var isChatFocused: Bool

  private var snapshot: NaiwaQuickMenuSnapshot { viewModel.snapshot }
  private var actions: NaiwaQuickMenuActions { viewModel.actions }
  private var activeLens: NaiwaQuickMenuLens { viewModel.activeLens }
  private var selectedMode: InitiativeLevel { viewModel.selectedMode }
  private var isCompanionModeExpanded: Bool { viewModel.isCompanionModeExpanded }
  private var audioEnabled: Bool { viewModel.audioEnabled }
  private var showsAIChatInput: Bool { viewModel.showsAIChatInput }
  private var pluginSurfaces: [CapabilityQuickSurfaceDescriptor] { viewModel.pluginSurfaces }
  private var pluginToggleItems: [NaiwaQuickPluginToggleItem] { viewModel.pluginToggleItems }

  public init(
    viewModel: NaiwaQuickMenuViewModel,
    theme: ThemeController,
    flyoutCoordinator: NaiwaQuickFlyoutCoordinator = NaiwaQuickFlyoutCoordinator(),
    beginDrag: @escaping (NSEvent?) -> Void = { _ in },
    onDoubleClickBlank: @escaping () -> Void = {}
  ) {
    self.viewModel = viewModel
    self.theme = theme
    self.flyoutCoordinator = flyoutCoordinator
    self.beginDrag = beginDrag
    self.onDoubleClickBlank = onDoubleClickBlank
  }

  public init(
    snapshot: NaiwaQuickMenuSnapshot,
    theme: ThemeController,
    actions: NaiwaQuickMenuActions,
    flyoutCoordinator: NaiwaQuickFlyoutCoordinator = NaiwaQuickFlyoutCoordinator(),
    beginDrag: @escaping (NSEvent?) -> Void = { _ in },
    onDoubleClickBlank: @escaping () -> Void = {}
  ) {
    self.viewModel = NaiwaQuickMenuViewModel(snapshot: snapshot, actions: actions)
    self.theme = theme
    self.flyoutCoordinator = flyoutCoordinator
    self.beginDrag = beginDrag
    self.onDoubleClickBlank = onDoubleClickBlank
  }

  public var body: some View {
    ZStack(alignment: .topLeading) {
      // Blank-space double-click anywhere behind controls closes the persistent card cleanly!
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
          actions.onDismiss()
        }

      VStack(alignment: .leading, spacing: 8) {
        draggableHeader
        lensSegmentedBar
          .padding(.horizontal, 12)
        lockedViewport
          .padding(.horizontal, 12)
        utilityRow
          .padding(.horizontal, 12)
      }
      .padding(.bottom, 9)
    }
    .frame(width: NaiwaQuickMenuPanel.cardWidth, height: NaiwaQuickMenuPanel.cardHeight, alignment: .top)
    .background {
      ZStack {
        // Shadow strictly on static background RoundedRectangle so CA uses a static shadowPath
        // instead of offscreen-blurring live child controls on every hover/switch frame!
        RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
          .fill(theme.windowBackground)
          .shadow(color: Color.black.opacity(theme.isDark ? 0.42 : 0.14), radius: 12, x: 0, y: 5)
        ClayPaperGrainOverlay(isDark: theme.isDark)
          .clipShape(RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous))
      }
    }
    .overlay(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
        .stroke(theme.borderColor, lineWidth: 0.8)
    )
    .padding(NaiwaQuickMenuPanel.shadowMargin)
    .preferredColorScheme(theme.isDark ? .dark : .light)
    .onChange(of: flyoutCoordinator.refreshRevision) { _, _ in
      refreshPluginsLive()
    }
    .onChange(of: viewModel.activeLens) { _, nextLens in
      viewModel.onLensChanged?(nextLens)
      if !flyoutCoordinator.isPinnedByInteraction {
        flyoutCoordinator.close()
      }
    }
  }

  // MARK: - 1. Draggable Living Header (Figure-Ground: Directly on Clay Background)

  private var draggableHeader: some View {
    ZStack(alignment: .top) {
      QuickCardDragSurface(onDragStart: beginDrag, onDoubleClickBlank: onDoubleClickBlank)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      VStack(alignment: .leading, spacing: 4) {
        // Subtle tactile grab bar centered at top edge
        HStack {
          Spacer(minLength: 0)
          Capsule(style: .continuous)
            .fill(theme.inkFaint.opacity(0.65))
            .frame(width: 28, height: 3)
          Spacer(minLength: 0)
        }
        .padding(.bottom, 1)
        .allowsHitTesting(false)

        HStack(spacing: 6) {
          ClayBrandEyeMark(theme: theme, size: 17)
            .allowsHitTesting(false)
          Text("成年奶蛙")
            .font(ClayMetrics.fontSubTitle)
            .lineLimit(1)
            .foregroundStyle(theme.inkPrimary)
            .allowsHitTesting(false)
          Text(snapshot.emotionLabel)
            .font(ClayMetrics.fontTag)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
              RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                .fill(theme.activeWashSurface)
            )
            .clayHoverTooltip("奶蛙此刻的心情状态（按住顶栏空白处可拖动这张卡片）", theme: theme)

          Spacer(minLength: 4)

          if snapshot.isPlayingMusicDance {
            Button {
              actions.onStopPerformance()
            } label: {
              Text("先停舞")
                .font(ClayMetrics.fontTag)
                .foregroundStyle(theme.destructiveWarm)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(theme.destructiveWarm.opacity(0.14))
                )
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
            .clayHoverTooltip("立刻收势结束当前舞蹈，回到松弛待机", theme: theme)
          } else if snapshot.isPerchedOnWindow && !isCompanionModeExpanded {
            Text("窗顶")
              .font(ClayMetrics.fontTag)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .foregroundStyle(theme.inkMuted)
              .padding(.horizontal, 6)
              .padding(.vertical, 1.5)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(theme.controlTrackSurface)
              )
              .clayHoverTooltip("奶蛙正趴在当前窗口顶部陪你工作", theme: theme)
          }

          companionModeHeaderControl

          _QuickCloseHeaderButton(theme: theme) {
            actions.onDismiss()
          }
        }

        let subtitle = snapshot.activeCravingLine ?? snapshot.innerMonologue
        if !subtitle.isEmpty {
          HStack(spacing: 4) {
            if snapshot.activeCravingSnack != nil {
              Circle()
                .fill(theme.accentPrimary)
                .frame(width: 4.5, height: 4.5)
            }
            Text(subtitle)
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(snapshot.activeCravingSnack != nil ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .allowsHitTesting(false)
        }
      }
      .padding(.top, 7)
      .padding(.horizontal, 14)
    }
    .frame(maxWidth: .infinity)
    .frame(height: NaiwaQuickMenuPanel.headerDragHeight, alignment: .top)
  }

  /// Collapsible icon-led Companion Mode control tucked cleanly in the card header:
  /// - Collapsed (default): single active-mode glyph + subtle disclosure chevron (zero clutter, zero height cost).
  /// - Expanded (on click): inline 3-icon capsule `[ moon.zzz | eye | bubble ]` with hover light tips; selecting any mode applies & collapses cleanly.
  private var companionModeHeaderControl: some View {
    Group {
      if isCompanionModeExpanded {
        HStack(spacing: 2) {
          ForEach(Self.companionModes, id: \.level) { entry in
            _QuickCompanionModeIconButton(
              icon: entry.icon,
              isActive: selectedMode == entry.level,
              tooltip: entry.expandedTooltip,
              theme: theme
            ) {
              withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                viewModel.selectedMode = entry.level
                viewModel.isCompanionModeExpanded = false
              }
              actions.onSelectCompanionMode(entry.level)
            }
          }
        }
        .padding(2)
        .background(
          Capsule(style: .continuous)
            .fill(theme.controlTrackSurface)
        )
        .overlay(
          Capsule(style: .continuous)
            .stroke(theme.borderColor.opacity(0.7), lineWidth: 0.6)
        )
        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
      } else {
        let current = Self.companionModeSpec(for: selectedMode)
        _QuickCompanionModeCollapsedTrigger(
          icon: current.icon,
          tooltip: "陪伴模式：\(current.title)（\(current.shortDesc)）· 点击展开切换",
          theme: theme
        ) {
          withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
            viewModel.isCompanionModeExpanded = true
          }
        }
        .transition(.opacity)
      }
    }
  }

  private struct CompanionModeSpec {
    let level: InitiativeLevel
    let title: String
    let icon: String
    let shortDesc: String
    let expandedTooltip: String
  }

  private static let companionModes: [CompanionModeSpec] = [
    CompanionModeSpec(
      level: .silent,
      title: "打盹",
      icon: "moon.zzz.fill",
      shortDesc: "安静不打扰",
      expandedTooltip: "打盹模式 · 安静打盹不主动打扰（手动喂食与点播照常回应）"
    ),
    CompanionModeSpec(
      level: .low,
      title: "偷瞄",
      icon: "eye.fill",
      shortDesc: "克制陪伴",
      expandedTooltip: "偷瞄模式 · 低打扰安静陪伴，偶尔探头或轻声冒泡泡"
    ),
    CompanionModeSpec(
      level: .balanced,
      title: "搭话",
      icon: "bubble.left.and.text.bubble.right.fill",
      shortDesc: "活泼互动",
      expandedTooltip: "搭话模式 · 更活泼地陪你互动、发呆冒泡与主动撒娇"
    ),
  ]

  private static func companionModeSpec(for level: InitiativeLevel) -> CompanionModeSpec {
    let normalized: InitiativeLevel = (level == .custom) ? .balanced : level
    return companionModes.first(where: { $0.level == normalized }) ?? companionModes[1]
  }

  // MARK: - 2. Primary 3-Lens Segmented Bar (The ONLY bright accent navigation control)

  private var lensSegmentedBar: some View {
    HStack(spacing: 2) {
      ForEach(NaiwaQuickMenuLens.allCases, id: \.self) { lens in
        let isActive = (activeLens == lens)
        Button {
          withAnimation(.easeOut(duration: 0.14)) {
            viewModel.activeLens = lens
            if viewModel.isCompanionModeExpanded { viewModel.isCompanionModeExpanded = false }
          }
          if !flyoutCoordinator.isPinnedByInteraction,
             lens != .plugins && lens != .interact,
             flyoutCoordinator.activeTarget != .workspaceQuickPrefs {
            flyoutCoordinator.close()
          }
          if lens == .plugins || lens == .interact {
            refreshPluginsLive()
          }
        } label: {
          HStack(spacing: 4) {
            Text(lens.label)
              .font(ClayMetrics.fontSegment)
              .lineLimit(1)
              .foregroundStyle(isActive ? theme.onAccentText : theme.inkSecondary)
            if lens == .plugins && (snapshot.hasPluginHighlightDot || pluginSurfaces.contains(where: \.hasHighlightDot)) && !isActive {
              Circle()
                .fill(theme.accentPrimary)
                .frame(width: 4.5, height: 4.5)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(isActive ? theme.accentPrimary : Color.clear)
          )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip(lensTooltip(for: lens), theme: theme)
      }
    }
    .padding(2)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(theme.controlTrackSurface)
    )
    .frame(height: 30)
  }

  private func lensTooltip(for lens: NaiwaQuickMenuLens) -> String {
    switch lens {
    case .interact: return "投喂 6 款风味零食，解锁不同表情与隐藏彩蛋组合"
    case .perform: return "点播 60fps 音乐大舞与各种日常小戏"
    case .plugins: return "快捷操作与管理扩展模块（充能、提醒、寻蛙游戏、AI 对话）"
    }
  }

  // MARK: - 3. Locked-Height Content Viewport (Zero Height Jumping Across All 3 Lenses!)

  @ViewBuilder
  private var lockedViewport: some View {
    Group {
      switch activeLens {
      case .interact:
        interactLensContent

      case .perform:
        ScrollView(.vertical) {
          performancesLensContent
            .padding(.bottom, 2)
        }
        .scrollIndicators(.hidden)

      case .plugins:
        pluginsLensContent
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: Self.viewportHeight, alignment: .top)
    .clipped()
  }

  // MARK: - Lens 1: 互动 (Home Horizontal 4-Plugin Quick-Dock + Proportional Feeding Tray + Optional AI Chat)

  private struct HomePluginDockSlot: Identifiable {
    let id: String
    let shortTitle: String
    let fullTitle: String
    let subtitle: String
    let microStatus: String
    let iconName: String
    let propAssetRelativePath: String?
    let isEnabled: Bool
    let supportsQuickFlyout: Bool
    let badgeCount: Int?
    let hasHighlightDot: Bool
    let surface: CapabilityQuickSurfaceDescriptor?
  }

  private static let canonicalHomePluginOrder: [String] = [
    CapabilityModuleId.bufferCharge,
    CapabilityModuleId.wellnessReminder,
    CapabilityModuleId.miniGame,
    CapabilityModuleId.aiChat,
  ]

  /// Up to 4 plugins arranged horizontally on Home (`互动`) so Buffer, Reminder, Mini-Game, and AI Chat
  /// are always 1 click away (enabled plugins show live badges & toggle Level-2; disabled slots hot-enable & open Level-2).
  private var homeHorizontalPluginSlots: [HomePluginDockSlot] {
    let surfaceById = Dictionary(uniqueKeysWithValues: pluginSurfaces.map { ($0.moduleId, $0) })
    let toggleById = Dictionary(uniqueKeysWithValues: pluginToggleItems.map { ($0.id, $0) })

    var orderedIds: [String] = []
    for canonical in Self.canonicalHomePluginOrder {
      if toggleById[canonical] != nil || surfaceById[canonical] != nil {
        orderedIds.append(canonical)
      }
    }
    for item in pluginToggleItems where !orderedIds.contains(item.id) {
      orderedIds.append(item.id)
    }
    for surf in pluginSurfaces where !orderedIds.contains(surf.moduleId) {
      orderedIds.append(surf.moduleId)
    }

    return orderedIds.prefix(4).map { id in
      let surf = surfaceById[id]
      let toggle = toggleById[id]
      let enabled = (surf != nil) || (toggle?.isEnabled ?? false)
      let fullTitle = surf?.title ?? toggle?.title ?? id
      return HomePluginDockSlot(
        id: id,
        shortTitle: Self.homeShortPluginTitle(for: id, fallback: fullTitle),
        fullTitle: fullTitle,
        subtitle: surf?.statusLine ?? toggle?.subtitle ?? "",
        microStatus: Self.homeMicroStatus(for: id, surface: surf, isEnabled: enabled),
        iconName: surf.map { iconName(for: $0.iconKind) } ?? Self.fallbackIconName(forModuleId: id),
        propAssetRelativePath: surf?.propAssetRelativePath ?? Self.fallbackPropPath(forModuleId: id),
        isEnabled: enabled,
        supportsQuickFlyout: surf?.supportsQuickFlyout ?? true,
        badgeCount: surf?.badgeCount,
        hasHighlightDot: surf?.hasHighlightDot ?? false,
        surface: surf
      )
    }
  }

  private static func homeShortPluginTitle(for moduleId: String, fallback: String) -> String {
    switch moduleId {
    case CapabilityModuleId.bufferCharge: return "Buffer充能"
    case CapabilityModuleId.wellnessReminder: return "定时提醒"
    case CapabilityModuleId.miniGame: return "寻蛙游戏"
    case CapabilityModuleId.aiChat: return "AI 对话"
    default: return fallback
    }
  }

  private static func fallbackIconName(forModuleId moduleId: String) -> String {
    switch moduleId {
    case CapabilityModuleId.bufferCharge: return "bolt.fill"
    case CapabilityModuleId.wellnessReminder: return "drop.fill"
    case CapabilityModuleId.miniGame: return "gamecontroller.fill"
    case CapabilityModuleId.aiChat: return "bubble.left.and.text.bubble.right.fill"
    default: return "square.grid.2x2.fill"
    }
  }

  private static func fallbackPropPath(forModuleId moduleId: String) -> String? {
    switch moduleId {
    case CapabilityModuleId.bufferCharge: return "props/buffer_charge_card.png"
    case CapabilityModuleId.wellnessReminder: return "props/reminder_water_badge.png"
    default: return nil
    }
  }

  private static func homeMicroStatus(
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

  private var interactLensContent: some View {
    let dockSlots = homeHorizontalPluginSlots
    let hasDockSlots = !dockSlots.isEmpty
    let snackPillHeight: CGFloat
    if showsAIChatInput && hasDockSlots {
      snackPillHeight = 68
    } else if hasDockSlots {
      snackPillHeight = 82
    } else if showsAIChatInput {
      snackPillHeight = 84
    } else {
      snackPillHeight = 96
    }

    return VStack(alignment: .leading, spacing: 7) {
      if showsAIChatInput {
        quickChatRow
      }

      homePluginQuickDock(slots: dockSlots)

      if snapshot.feedingEnabled {
        feedingTrayCard(pillHeight: snackPillHeight, compact: hasDockSlots || showsAIChatInput)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          Text("投喂已关闭")
            .font(ClayMetrics.fontSegment)
            .foregroundStyle(theme.inkSecondary)
          Text("可在「工作台 → 陪伴」里重新开启零嘴投喂。")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .fill(theme.itemSurface)
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  @ViewBuilder
  private func homePluginQuickDock(slots: [HomePluginDockSlot]) -> some View {
    if slots.isEmpty {
      let isManagerOpen = (flyoutCoordinator.activeTarget == .pluginManager)
      Button {
        flyoutCoordinator.toggleOrOpenImmediately(.pluginManager)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "bolt.circle.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(theme.accentPrimary)
          Text("快捷插件入口")
            .font(ClayMetrics.fontSegment)
            .foregroundStyle(theme.inkPrimary)
          Text("开启 Buffer 充能、提醒或寻蛙游戏")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 2)
          Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(isManagerOpen ? theme.accentPrimary : theme.inkMuted)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .fill(isManagerOpen ? theme.activeWashSurface.opacity(0.75) : theme.itemSurface)
        )
        .overlay(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .stroke(isManagerOpen ? theme.accentPrimary.opacity(0.45) : Color.clear, lineWidth: 0.8)
        )
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
    } else {
      let enabledCount = slots.filter(\.isEnabled).count
      let bufferQuickAction = pluginSurfaces
        .first(where: { $0.moduleId == CapabilityModuleId.bufferCharge })?
        .quickActions.first
      let isManagerOpen = (flyoutCoordinator.activeTarget == .pluginManager)

      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 5) {
          Text("常驻插件")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
          Text("\(enabledCount)/\(max(pluginToggleItems.count, slots.count))")
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(theme.inkFaint)
          Spacer(minLength: 4)

          if let quickAct = bufferQuickAction {
            Button {
              quickAct.action()
              refreshPluginsLive()
              flyoutCoordinator.bumpRefreshRevision()
            } label: {
              Text(quickAct.title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(theme.activeWashSurface)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .stroke(theme.accentPrimary.opacity(0.42), lineWidth: 0.7)
                )
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
            .clayHoverTooltip(quickAct.tooltip ?? quickAct.title, theme: theme)
          }

          Button {
            flyoutCoordinator.toggleOrOpenImmediately(.pluginManager)
          } label: {
            Text("管理 ›")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(isManagerOpen ? theme.accentPrimary : theme.inkMuted)
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("展开扩展模块管理开关", theme: theme)
        }

        HStack(spacing: 5.5) {
          ForEach(slots) { slot in
            _QuickHomePluginHorizontalTile(
              moduleId: slot.id,
              shortTitle: slot.shortTitle,
              fullTitle: slot.fullTitle,
              subtitle: slot.subtitle,
              microStatus: slot.microStatus,
              iconName: slot.iconName,
              propAssetRelativePath: slot.propAssetRelativePath,
              isEnabled: slot.isEnabled,
              supportsQuickFlyout: slot.supportsQuickFlyout,
              badgeCount: slot.badgeCount,
              hasHighlightDot: slot.hasHighlightDot,
              primaryRouteId: slot.surface?.primaryRouteId,
              theme: theme,
              flyoutCoordinator: flyoutCoordinator,
              actions: actions,
              onRefreshPlugins: refreshPluginsLive
            )
          }
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 7)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }
  }

  private var quickChatRow: some View {
    let hasText = !chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return HStack(spacing: 7) {
      Circle()
        .fill(hasText || isChatFocused ? theme.accentPrimary : theme.inkFaint)
        .frame(width: 5, height: 5)
        .animation(.easeOut(duration: 0.14), value: hasText || isChatFocused)

      ZStack(alignment: .leading) {
        if chatDraft.isEmpty {
          Text("说句话，或“跳个舞 / 15分钟后提醒…”")
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(1)
            .allowsHitTesting(false)
        }
        TextField("", text: $chatDraft)
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          .focused($isChatFocused)
          .tint(theme.accentPrimary)
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkPrimary)
          .onSubmit { submitChat() }
      }

      if hasText {
        Button(action: submitChat) {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(theme.accentPrimary)
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip("发送 (Enter)", theme: theme)
      }
    }
    .padding(.horizontal, 10)
    .frame(height: 30)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(isChatFocused ? theme.inputFocusSurface : theme.inputSurface)
        .animation(.easeOut(duration: 0.14), value: isChatFocused)
    )
  }

  private func feedingTrayCard(pillHeight: CGFloat, compact: Bool) -> some View {
    let row1: [(SnackKind, String)] = [
      (.oatBiscuit, "circle.dotted"),
      (.vitalJuice, "cup.and.saucer.fill"),
      (.creamCandy, "star.fill"),
    ]
    let row2: [(SnackKind, String)] = [
      (.mysteryChili, "flame.fill"),
      (.warmMilk, "mug.fill"),
      (.poppingCandy, "sparkles"),
    ]

    return VStack(alignment: .leading, spacing: compact ? 7 : 9) {
      HStack(spacing: 4) {
        Text("风味投喂")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkMuted)
        Spacer(minLength: 4)
        if let craved = snapshot.activeCravingSnack {
          HStack(spacing: 3.5) {
            Circle()
              .fill(theme.accentPrimary)
              .frame(width: 4.5, height: 4.5)
            Text("正馋\(craved.shortLabel)")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          }
          .clayHoverTooltip("喂中奶蛙此刻最想吃的零食，亲密翻倍并触发高光演出！", theme: theme)
        } else {
          Text("悬停看风味 · 组合触发彩蛋")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkFaint)
            .clayHoverTooltip("6 款零食各有不同反应，连吃同款或辣+果汁还能触发隐藏彩蛋", theme: theme)
        }
      }

      VStack(spacing: compact ? 6.5 : 8) {
        HStack(spacing: 7) {
          ForEach(row1, id: \.0) { snack, icon in
            snackPill(snack, fallbackIcon: icon, height: pillHeight)
          }
        }
        HStack(spacing: 7) {
          ForEach(row2, id: \.0) { snack, icon in
            snackPill(snack, fallbackIcon: icon, height: pillHeight)
          }
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, compact ? 8 : 11)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(theme.itemSurface)
    )
  }

  private func snackPill(_ snack: SnackKind, fallbackIcon: String, height: CGFloat) -> some View {
    let isCraved = (snapshot.activeCravingSnack == snack)
    return _QuickSnackPillButton(
      snack: snack,
      fallbackIcon: fallbackIcon,
      height: height,
      isCraved: isCraved,
      theme: theme
    ) {
      // Persistent panel: feed without dismissing!
      actions.onFeedSnack(snack)
    }
  }

  // MARK: - Lens 2: 整活 (Spacious Zero-Scroll Showcase Inside Enlarged Viewport)

  private var performancesLensContent: some View {
    var musicDances = snapshot.playableDances.isEmpty
      ? BasicDanceCatalog.orderedDances.map { NaiwaQuickPerformanceOption(id: $0.0, title: $0.1) }
      : snapshot.playableDances
    if !musicDances.contains(where: { $0.id == "dance.hip" }) {
      musicDances.append(.init(id: "dance.hip", title: "左右顶胯"))
    }
    var dailyScenes: [NaiwaQuickPerformanceOption] = [
      .init(id: "peek.edge", title: "窗边偷瞄"),
      .init(id: "sit.ledge", title: "托腮发呆"),
      .init(id: "walk.strut", title: "拽步巡街"),
      .init(id: "action.rain_walk", title: "雨中漫步"),
      .init(id: "emotion.laugh", title: "大笑打滚"),
      .init(id: "sleep.prone", title: "坐地打盹"),
    ]
    if snapshot.hasWaterPerformance {
      dailyScenes.append(.init(id: BasicDanceCatalog.water, title: "给我递水"))
    }
    let expansionPoses = snapshot.playableExpansionPoses

    return VStack(alignment: .leading, spacing: 8) {
      Button {
        // Persistent panel: trigger random performance without dismissing!
        actions.onTriggerRandomPerformance()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "sparkles")
            .font(.system(size: 11.5, weight: .semibold))
          Text("随机整一段（轮播不重样）")
            .font(ClayMetrics.fontTag)
            .fontWeight(.semibold)
          Spacer(minLength: 0)
          Text(audioEnabled ? "有声" : "静音")
            .font(ClayMetrics.fontTag)
            .opacity(0.82)
        }
        .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .fill(theme.activeWashSurface)
        )
        .overlay(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .stroke(theme.accentPrimary.opacity(0.45), lineWidth: 0.8)
        )
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("从全部 60fps 音乐大赏里随机轮播一段，绝不重样", theme: theme)

      VStack(alignment: .leading, spacing: 5.5) {
        Text("音乐大赏")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkMuted)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 5.5) {
          ForEach(musicDances) { item in
            perfChip(item)
          }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))

      if !expansionPoses.isEmpty {
        VStack(alignment: .leading, spacing: 5.5) {
          HStack(spacing: 4) {
            Text("经典名场面")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
            Spacer(minLength: 0)
            Text("托腮 · 功夫 · 傲娇")
              .font(.system(size: 10, weight: .regular))
              .foregroundStyle(theme.inkFaint)
          }
          LazyVGrid(
            columns: [
              GridItem(.flexible(), spacing: 5),
              GridItem(.flexible(), spacing: 5),
              GridItem(.flexible(), spacing: 5),
              GridItem(.flexible(), spacing: 5),
            ],
            spacing: 5.5
          ) {
            ForEach(expansionPoses) { item in
              perfChip(item)
            }
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
      }

      VStack(alignment: .leading, spacing: 5.5) {
        Text("日常小戏")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkMuted)
        LazyVGrid(
          columns: [
            GridItem(.flexible(), spacing: 5),
            GridItem(.flexible(), spacing: 5),
            GridItem(.flexible(), spacing: 5),
            GridItem(.flexible(), spacing: 5),
          ],
          spacing: 5.5
        ) {
          ForEach(dailyScenes) { item in
            perfChip(item)
          }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
    }
  }

  private func perfChip(_ option: NaiwaQuickPerformanceOption) -> some View {
    _QuickPerfChipButton(
      title: option.title,
      tooltip: performanceTooltip(for: option),
      theme: theme
    ) {
      // Persistent panel: trigger performance without dismissing!
      actions.onTriggerPerformance(option.id)
    }
  }

  private func performanceTooltip(for option: NaiwaQuickPerformanceOption) -> String {
    switch option.id {
    case "dance.world_abandons_me": return "播放 60fps 音乐大舞《世界抛弃我》（破碎感独舞）"
    case "dance.synchronized_crew": return "播放 60fps 音乐大舞《齐舞》（高能卡点）"
    case "dance.social_shuffle": return "播放 60fps 音乐大舞《社会摇》（甩掉班味）"
    case "dance.kpop_sync": return "播放 60fps 音乐大舞《K-pop 齐舞》（练习室直拍）"
    case "dance.shadow_flow": return "播放 60fps 音乐大舞《影流之舞》（魔性走位）"
    case "dance.mvp": return "播放 60fps 音乐大舞《MVP 舞》（全场最佳返场）"
    case "dance.victory": return "播放 60fps 音乐大舞《胜利之舞》（开心庆祝）"
    case "peek.edge": return "跳到前台窗口背后偷偷探头暗中观察你"
    case "sit.ledge": return "跳上窗口顶部垂脚托腮发呆陪你工作"
    case "walk.strut": return "迈着六亲不认的招牌拽步在桌面巡视一圈"
    case "dance.hip": return "面无表情但身体很诚实的招牌左右顶胯舞（配有声节奏）"
    case "emotion.laugh": return "彻底卸防捧腹大笑打滚（配经典原声笑声）"
    case "sleep.prone": return "在桌面坐地闭眼打个小盹恢复电量"
    case BasicDanceCatalog.water: return "抱起大号笑脸马克杯催你赶紧喝口水"
    case "action.rain_walk": return "冲进小雨里转圈踩水花放飞心情（配雨天轻音乐）"
    default:
      if let expansion = NaiwaExpansionPoseCatalog.orderedPoses.first(where: { $0.id == option.id }) {
        return expansion.tooltip
      }
      return "让奶蛙立刻表演「\(option.title)」"
    }
  }

  // MARK: - Lens 3: 插件 (Scrollable Active Rows + Always-Visible Pinned Extension Manager Bar)

  private var pluginsLensContent: some View {
    let enabledCount = pluginToggleItems.filter(\.isEnabled).count
    let totalCount = max(pluginToggleItems.count, pluginSurfaces.count)

    return VStack(alignment: .leading, spacing: 5) {
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 5) {
          if pluginSurfaces.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
              Text("暂未开启扩展插件")
                .font(ClayMetrics.fontSegment)
                .foregroundStyle(theme.inkPrimary)
              Text("悬停下方「管理扩展」即可在侧边二级面板按需开启充能、提醒、寻蛙游戏或 AI 对话。")
                .font(ClayMetrics.fontTag)
                .foregroundStyle(theme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
          } else {
            ForEach(pluginSurfaces) { surface in
              _QuickPluginMicroRow(
                surface: surface,
                iconName: iconName(for: surface.iconKind),
                theme: theme,
                flyoutCoordinator: flyoutCoordinator,
                actions: actions,
                onRefreshPlugins: refreshPluginsLive
              )
            }
          }

          Color.clear
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
              actions.onDismiss()
            }
        }
        .padding(.bottom, 1)
      }
      .scrollIndicators(.hidden)
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if !pluginToggleItems.isEmpty {
        _QuickPluginManagerTriggerRow(
          enabledCount: enabledCount,
          totalCount: totalCount,
          theme: theme,
          flyoutCoordinator: flyoutCoordinator
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  private func iconName(for kind: CapabilityIconKind) -> String {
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

  private func refreshPluginsLive() {
    viewModel.refreshPluginsLive()
  }

  // MARK: - 4. Quiet Grounded Bottom Utility Bar

  private var utilityRow: some View {
    HStack(spacing: 4) {
      utilityButton(
        key: "summon",
        icon: "cursorarrow.motionlines",
        label: "召来",
        tooltip: "跳到鼠标附近",
        isActive: false
      ) {
        actions.onJumpNearMouse()
      }

      utilityButton(
        key: "perch",
        icon: snapshot.isPerchedOnWindow ? "arrow.down.to.line" : "macwindow.on.rectangle",
        label: snapshot.isPerchedOnWindow ? "桌面" : "窗顶",
        tooltip: snapshot.isPerchedOnWindow ? "回到自由桌面" : "站到窗口顶部",
        isActive: snapshot.isPerchedOnWindow
      ) {
        actions.onToggleWindowPerch()
      }

      utilityButton(
        key: "audio",
        icon: audioEnabled ? "speaker.wave.2" : "speaker.slash",
        label: audioEnabled ? "音效" : "静音",
        tooltip: audioEnabled ? "点击静音" : "开启桌面音效",
        isActive: !audioEnabled
      ) {
        viewModel.audioEnabled.toggle()
        actions.onToggleAudio()
      }

      _QuickWorkspaceUtilityTrigger(
        theme: theme,
        flyoutCoordinator: flyoutCoordinator
      ) {
        actions.onOpenCompanionWindow()
      }

      utilityButton(
        key: "hide",
        icon: "eye.slash",
        label: "隐藏",
        tooltip: "暂时隐藏桌面奶蛙并关闭面板",
        isActive: false
      ) {
        actions.onDismiss()
        actions.onHidePet()
      }
    }
    .frame(height: 38)
  }

  private func utilityButton(
    key: String,
    icon: String,
    label: String,
    tooltip: String,
    isActive: Bool,
    showsDisclosureDot: Bool = false,
    onHoverChange: ((Bool) -> Void)? = nil,
    action: @escaping () -> Void
  ) -> some View {
    _QuickUtilityButton(
      icon: icon,
      label: label,
      tooltip: tooltip,
      isActive: isActive,
      showsDisclosureDot: showsDisclosureDot,
      theme: theme,
      onHoverChange: onHoverChange,
      action: action
    )
  }

  private func submitChat() {
    let trimmed = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    chatDraft = ""
    // Persistent panel: stay open after sending quick chat!
    actions.onSendQuickChat(trimmed)
  }
}

// MARK: - Isolated Local-Hover Micro Controls (Zero Root Re-render on Mouse Hover)

private struct _QuickCloseHeaderButton: View {
  let theme: ThemeController
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(isHovered ? theme.inkPrimary : theme.inkMuted)
        .frame(width: 22, height: 22)
        .background(
          Circle()
            .fill(isHovered ? theme.itemHoverSurface : theme.controlTrackSurface)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip("关闭常驻面板（再次右键奶蛙或按 Esc 也可开关，记忆上次位置与页面）", theme: theme)
    .onHover { isHovered = $0 }
  }
}

/// Horizontal Clay tile inside the Home (`互动`) 4-plugin dock:
/// - Enabled plugin: click toggles/pins its Level-2 flyout immediately (remembered on next right-click!).
/// - Disabled plugin: 1-click hot-enables the module AND opens its Level-2 flyout immediately.
private struct _QuickHomePluginHorizontalTile: View {
  let moduleId: String
  let shortTitle: String
  let fullTitle: String
  let subtitle: String
  let microStatus: String
  let iconName: String
  let propAssetRelativePath: String?
  let isEnabled: Bool
  let supportsQuickFlyout: Bool
  let badgeCount: Int?
  let hasHighlightDot: Bool
  let primaryRouteId: String?
  let theme: ThemeController
  let flyoutCoordinator: NaiwaQuickFlyoutCoordinator
  let actions: NaiwaQuickMenuActions
  let onRefreshPlugins: () -> Void

  @State private var isHovered = false

  var body: some View {
    let target = NaiwaQuickFlyoutTarget.pluginModule(moduleId)
    let isFlyoutOpen = isEnabled && (flyoutCoordinator.activeTarget == target)
    let propImg = propAssetRelativePath.flatMap { ClayPropAssetCache.image(relativePath: $0) }
    let tooltipText: String = {
      if isFlyoutOpen {
        return "\(fullTitle)二级面板已展开（再次点击收起，关闭主面板后会记忆保持）"
      } else if isEnabled {
        return subtitle.isEmpty ? "点击展开「\(fullTitle)」二级操作面板" : "\(fullTitle) · \(subtitle)（点击展开二级面板）"
      } else {
        return subtitle.isEmpty ? "「\(fullTitle)」暂未开启 · 点击一键开启并展开二级面板" : "\(fullTitle)（未开启）· \(subtitle) · 点击一键开启"
      }
    }()

    Button {
      if !isEnabled {
        actions.onTogglePluginModule(moduleId, true)
        onRefreshPlugins()
        flyoutCoordinator.bumpRefreshRevision()
        flyoutCoordinator.openImmediately(target, pinned: true, forceNotify: true)
      } else if supportsQuickFlyout {
        flyoutCoordinator.toggleOrOpenImmediately(target)
      } else if let route = primaryRouteId {
        actions.onOpenPluginRoute(route)
      }
    } label: {
      ZStack(alignment: .topTrailing) {
        VStack(spacing: 3) {
          Group {
            if let propImg {
              Image(nsImage: propImg)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 19, height: 19)
                .opacity(isEnabled ? 1.0 : (isHovered ? 0.80 : 0.45))
            } else {
              Image(systemName: iconName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(isEnabled ? theme.accentPrimary : (isHovered ? theme.inkSecondary : theme.inkMuted))
                .frame(width: 19, height: 19)
            }
          }

          Text(shortTitle)
            .font(.system(size: 10.5, weight: isFlyoutOpen ? .semibold : .medium))
            .foregroundStyle(
              isFlyoutOpen
                ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary)
                : (isEnabled ? theme.inkPrimary : (isHovered ? theme.inkPrimary : theme.inkMuted))
            )
            .lineLimit(1)
            .minimumScaleFactor(0.86)

          Text(microStatus)
            .font(.system(size: 9.5, weight: .regular))
            .foregroundStyle(
              isFlyoutOpen
                ? theme.accentPrimary
                : (isEnabled ? theme.inkMuted : theme.inkFaint)
            )
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: 54)

        if isEnabled {
          if let count = badgeCount, count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
              .font(.system(size: 8.5, weight: .bold))
              .foregroundStyle(theme.onAccentText)
              .padding(.horizontal, 4)
              .padding(.vertical, 1)
              .background(theme.accentPrimary, in: Capsule())
              .padding(3.5)
          } else if isFlyoutOpen || hasHighlightDot {
            Circle()
              .fill(theme.accentPrimary)
              .frame(width: 4.5, height: 4.5)
              .padding(5.5)
          }
        }
      }
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .fill(
            isFlyoutOpen
              ? theme.activeWashSurface
              : (isHovered
                  ? theme.itemHoverSurface
                  : (isEnabled ? theme.controlTrackSurface : theme.controlTrackSurface.opacity(0.55)))
          )
      )
      .overlay(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .stroke(
            isFlyoutOpen
              ? theme.accentPrimary.opacity(0.60)
              : (isEnabled ? Color.clear : theme.borderColor.opacity(0.55)),
            lineWidth: isFlyoutOpen ? 0.9 : 0.6
          )
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip(tooltipText, theme: theme)
    .onHover { isHovered = $0 }
  }
}

private struct _QuickCompanionModeCollapsedTrigger: View {
  let icon: String
  let tooltip: String
  let theme: ThemeController
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 3) {
        Image(systemName: icon)
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(isHovered ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
        Image(systemName: "chevron.down")
          .font(.system(size: 7.5, weight: .bold))
          .foregroundStyle(theme.inkMuted)
      }
      .padding(.horizontal, 7)
      .frame(height: 22)
      .background(
        Capsule(style: .continuous)
          .fill(isHovered ? theme.itemHoverSurface : theme.controlTrackSurface)
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip(tooltip, theme: theme)
    .onHover { isHovered = $0 }
  }
}

private struct _QuickCompanionModeIconButton: View {
  let icon: String
  let isActive: Bool
  let tooltip: String
  let theme: ThemeController
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(
          isActive
            ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary)
            : (isHovered ? theme.inkPrimary : theme.inkMuted)
        )
        .frame(width: 24, height: 20)
        .background(
          Capsule(style: .continuous)
            .fill(isActive ? theme.activeWashSurface : (isHovered ? theme.itemHoverSurface : Color.clear))
        )
        .overlay(
          Capsule(style: .continuous)
            .stroke(isActive ? theme.accentPrimary.opacity(0.45) : Color.clear, lineWidth: 0.75)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip(tooltip, theme: theme)
    .onHover { isHovered = $0 }
  }
}

private struct _QuickSnackPillButton: View {
  let snack: SnackKind
  let fallbackIcon: String
  let height: CGFloat
  let isCraved: Bool
  let theme: ThemeController
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    let isChili = (snack == .mysteryChili)
    let propImg = ClayPropAssetCache.snackImage(for: snack)
    let isCompactPill = (height <= 74)
    Button(action: action) {
      VStack(spacing: isCompactPill ? 2.5 : 5) {
        if let propImg {
          Image(nsImage: propImg)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: isCompactPill ? 22 : 26, height: isCompactPill ? 22 : 26)
        } else {
          Image(systemName: fallbackIcon)
            .font(.system(size: isCompactPill ? 14 : 16, weight: .medium))
            .foregroundStyle(isChili ? theme.destructiveWarm : theme.accentPrimary)
            .frame(width: isCompactPill ? 20 : 24, height: isCompactPill ? 20 : 24)
        }
        Text(snack.shortLabel)
          .font(ClayMetrics.fontSegment)
          .foregroundStyle(isCraved ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkPrimary)
          .lineLimit(1)
        Text(isCraved ? "正嘴馋！" : snack.tagline)
          .font(.system(size: 10, weight: .regular))
          .foregroundStyle(isCraved ? theme.accentPrimary : theme.inkMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .padding(.horizontal, 6)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .fill(isCraved ? theme.activeWashSurface : (isHovered ? theme.itemHoverSurface : theme.controlTrackSurface))
      )
      .overlay(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .stroke(isCraved ? theme.accentPrimary.opacity(0.60) : Color.clear, lineWidth: 0.9)
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip("\(snack.displayName) · \(snack.tagline)\(isCraved ? "（此刻正嘴馋！）" : "")", theme: theme)
    .onHover { isHovered = $0 }
  }
}

private struct _QuickPerfChipButton: View {
  let title: String
  let tooltip: String
  let theme: ThemeController
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.inkPrimary)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .padding(.horizontal, 5)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
            .fill(isHovered ? theme.itemHoverSurface : theme.controlTrackSurface)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip(tooltip, theme: theme)
    .onHover { isHovered = $0 }
  }
}

private struct _QuickUtilityButton: View {
  let icon: String
  let label: String
  let tooltip: String
  let isActive: Bool
  var showsDisclosureDot: Bool = false
  let theme: ThemeController
  var onHoverChange: ((Bool) -> Void)? = nil
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      VStack(spacing: 2.5) {
        Image(systemName: icon)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(isActive ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
        HStack(spacing: 2) {
          Text(label)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(isActive ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkMuted)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
          if showsDisclosureDot {
            Image(systemName: "chevron.right")
              .font(.system(size: 6.5, weight: .bold))
              .foregroundStyle(isActive ? theme.accentPrimary : theme.inkFaint)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(isActive ? theme.activeWashSurface : (isHovered ? theme.itemHoverSurface : Color.clear))
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip(tooltip, theme: theme)
    .onHover { hovering in
      isHovered = hovering
      onHoverChange?(hovering)
    }
  }
}

// MARK: - Isolated Flyout-Active Observers (Zero Root Level-1 Re-Render on Level-2 Switch)

private struct _QuickPluginMicroRow: View {
  let surface: CapabilityQuickSurfaceDescriptor
  let iconName: String
  let theme: ThemeController
  let flyoutCoordinator: NaiwaQuickFlyoutCoordinator
  let actions: NaiwaQuickMenuActions
  let onRefreshPlugins: () -> Void

  var body: some View {
    let target = NaiwaQuickFlyoutTarget.pluginModule(surface.moduleId)
    let isFlyoutOpen = (flyoutCoordinator.activeTarget == target)
    let propImg = surface.propAssetRelativePath.flatMap { ClayPropAssetCache.image(relativePath: $0) }

    HStack(spacing: 7) {
      Button {
        if surface.supportsQuickFlyout {
          flyoutCoordinator.toggleOrOpenImmediately(target)
        } else if let route = surface.primaryRouteId {
          actions.onOpenPluginRoute(route)
        }
      } label: {
        HStack(spacing: 7) {
          if let propImg {
            Image(nsImage: propImg)
              .resizable()
              .interpolation(.high)
              .aspectRatio(contentMode: .fit)
              .frame(width: 19, height: 19)
          } else {
            Image(systemName: iconName)
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(theme.accentPrimary)
              .frame(width: 18)
          }
          VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
              Text(surface.title)
                .font(ClayMetrics.fontSegment)
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)
              if let count = surface.badgeCount, count > 0 {
                Text("\(count)")
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(theme.onAccentText)
                  .padding(.horizontal, 4.5)
                  .padding(.vertical, 0.5)
                  .background(theme.accentPrimary, in: Capsule())
              }
            }
            Text(surface.statusLine)
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .lineLimit(1)
          }
          Spacer(minLength: 2)
        }
        .padding(.leading, 9)
        .padding(.vertical, 7)
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      // Rows with direct Level-2 hover flyout omit a competing tooltip popup so hovering
      // switches cleanly without flashing a third NSPanel above the row.
      .clayHoverTooltip(
        surface.supportsQuickFlyout ? "" : "点击打开「\(surface.title)」工作台（\(surface.statusLine)）",
        theme: theme
      )

      HStack(spacing: 4) {
        if let firstAct = surface.quickActions.first {
          Button {
            // Persistent panel: execute plugin quick action in-place without closing!
            firstAct.action()
            onRefreshPlugins()
            flyoutCoordinator.bumpRefreshRevision()
          } label: {
            Text(firstAct.title)
              .font(ClayMetrics.fontTag)
              .foregroundStyle(firstAct.isPrimary ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .padding(.horizontal, 7)
              .padding(.vertical, 3.5)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(firstAct.isPrimary ? theme.activeWashSurface : theme.controlTrackSurface)
              )
              .overlay(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .stroke(firstAct.isPrimary ? theme.accentPrimary.opacity(0.45) : Color.clear, lineWidth: 0.8)
              )
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip(firstAct.tooltip ?? firstAct.title, theme: theme)
        }

        if surface.supportsQuickFlyout {
          Image(systemName: "chevron.right")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(isFlyoutOpen ? theme.accentPrimary : theme.inkMuted)
            .frame(width: 12)
            .allowsHitTesting(false)
        }
      }
      .padding(.trailing, 9)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(isFlyoutOpen ? theme.activeWashSurface.opacity(0.65) : theme.itemSurface)
    )
    .overlay(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .stroke(isFlyoutOpen ? theme.accentPrimary.opacity(0.45) : Color.clear, lineWidth: 0.8)
    )
    .contentShape(Rectangle())
    .onHover { hovering in
      guard surface.supportsQuickFlyout else { return }
      if hovering {
        flyoutCoordinator.hoverEnteredTrigger(target)
      } else {
        flyoutCoordinator.hoverExitedTrigger(target)
      }
    }
  }
}

private struct _QuickPluginManagerTriggerRow: View {
  let enabledCount: Int
  let totalCount: Int
  let theme: ThemeController
  let flyoutCoordinator: NaiwaQuickFlyoutCoordinator

  var body: some View {
    let isManagerOpen = (flyoutCoordinator.activeTarget == .pluginManager)
    Button {
      flyoutCoordinator.toggleOrOpenImmediately(.pluginManager)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "square.grid.2x2")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(isManagerOpen ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
        Text("管理扩展模块（\(enabledCount)/\(totalCount)）")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(isManagerOpen ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(isManagerOpen ? theme.accentPrimary : theme.inkMuted)
      }
      .padding(.horizontal, 9)
      .frame(height: 24)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .fill(isManagerOpen ? theme.activeWashSurface : theme.controlTrackSurface)
      )
      .overlay(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .stroke(isManagerOpen ? theme.accentPrimary.opacity(0.45) : Color.clear, lineWidth: 0.8)
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .onHover { hovering in
      if hovering {
        flyoutCoordinator.hoverEnteredTrigger(.pluginManager)
      } else {
        flyoutCoordinator.hoverExitedTrigger(.pluginManager)
      }
    }
  }
}

private struct _QuickWorkspaceUtilityTrigger: View {
  let theme: ThemeController
  let flyoutCoordinator: NaiwaQuickFlyoutCoordinator
  let action: () -> Void

  var body: some View {
    let isOpen = (flyoutCoordinator.activeTarget == .workspaceQuickPrefs)
    _QuickUtilityButton(
      icon: "rectangle.stack",
      label: "工作台",
      tooltip: "",
      isActive: isOpen,
      showsDisclosureDot: true,
      theme: theme,
      onHoverChange: { hovering in
        if hovering {
          flyoutCoordinator.hoverEnteredTrigger(.workspaceQuickPrefs)
        } else {
          flyoutCoordinator.hoverExitedTrigger(.workspaceQuickPrefs)
        }
      },
      action: action
    )
  }
}
