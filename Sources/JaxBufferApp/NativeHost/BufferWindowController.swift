import Cocoa
import PetCore
import PetScenarios
@preconcurrency import QuickLookUI
import SettingsDomain
import SwiftUI

/// Dedicated non-activating floating auxiliary panel matching battle-tested macOS
/// Full-Screen / Multi-Space behavior (`canBecomeKey = true`, `canBecomeMain = false`,
/// permanently `.floating` + `[.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]`).
@MainActor
public final class JaxBufferPanel: NSPanel {
  public override var canBecomeKey: Bool { true }
  public override var canBecomeMain: Bool { false }

  weak var previewProvider: (any QLPreviewPanelDataSource & QLPreviewPanelDelegate)?

  public nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

  public nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = previewProvider
      panel.delegate = previewProvider
    }
  }

  public nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
    }
  }

  public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }

  /// Hard macOS architectural invariant: MUST be called before every reveal so the panel
  /// always appears over the user's current Space / Full-Screen app window (never `.normal`!).
  public func reassertActiveSpaceBehavior() {
    isFloatingPanel = true
    hidesOnDeactivate = false
    level = WindowLayerRole.mainHub.level
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }
}

/// Unified Companion & Preferences Window Controller (`陪伴` / `偏好`, plus optional Developer Mode
/// `演播室` / `白盒` tabs). Strictly adheres to `Clay UI Kit Standard v1.0` (`ClayMetrics` +
/// `ThemeController` tokens, zero dividers, zero hardcoded colors, zero system focus rings,
/// zero safe-area black forehead).
@MainActor
public final class BufferWindowController: NSObject, NSWindowDelegate {
  public static let consoleDefaultSize = ClayMetrics.windowDefaultSize

  public let panel: JaxBufferPanel
  private let containerView: NSView
  private let hostingView: NSHostingView<PetCompanionWindowView>
  private let inspectorModel: PetInspectorModel
  private let settingsStore: SettingsStore
  private let capabilityRegistry: CapabilityRegistry?
  var activeRoute: String { inspectorModel.activeTab }
  private var windowRoutes: [any WindowPresentationCapability] { capabilityRegistry?.windowRoutes ?? [] }
  private var userMovedWindow: Bool = false
  private var isProgrammaticMove: Bool = false
  private var savedCompactFrameBeforeExpansion: NSRect?
  private var isExpandedForCanvas: Bool = false

  init(
    settingsStore: SettingsStore,
    themeController: ThemeController,
    kernel: PetKernel? = nil,
    floatingStage: DesktopFloatingStageAdapter? = nil,
    autonomyController: PetAutonomyController? = nil,
    capabilityRegistry: CapabilityRegistry? = nil
  ) {
    self.settingsStore = settingsStore
    self.capabilityRegistry = capabilityRegistry
    let initialScreen = Self.resolveScreenAtMouse()
    let rect = Self.defaultFrame(on: initialScreen, size: Self.consoleDefaultSize)

    let p = JaxBufferPanel(
      contentRect: rect,
      styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    p.title = "成年奶蛙"
    p.titleVisibility = .hidden
    p.titlebarAppearsTransparent = true
    p.standardWindowButton(.closeButton)?.isHidden = true
    p.standardWindowButton(.miniaturizeButton)?.isHidden = true
    p.standardWindowButton(.zoomButton)?.isHidden = true
    p.isReleasedWhenClosed = false
    p.isMovableByWindowBackground = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.minSize = ClayMetrics.windowMinSize
    p.maxSize = ClayMetrics.windowMaxSize
    p.reassertActiveSpaceBehavior()
    self.panel = p

    let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
    container.autoresizingMask = [.width, .height]
    container.wantsLayer = true
    container.layer?.cornerRadius = ClayMetrics.radiusWindow
    container.layer?.cornerCurve = .continuous
    container.layer?.masksToBounds = true
    self.containerView = container

    let model = PetInspectorModel(
      kernel: kernel,
      floatingStage: floatingStage,
      autonomyController: autonomyController
    )
    model.capabilityRegistry = capabilityRegistry
    self.inspectorModel = model

    weak var owner: BufferWindowController?
    let rootView = PetCompanionWindowView(
      settings: settingsStore,
      theme: themeController,
      inspector: model,
      capabilityRegistry: capabilityRegistry,
      beginDrag: { [weak p] in
        if let event = NSApp.currentEvent { p?.performDrag(with: event) }
      },
      close: { owner?.hide() }
    )
    let hosting = NSHostingView(rootView: rootView)
    // Hard architectural invariant: strip transparent titlebar safe area!
    hosting.safeAreaRegions = []
    hosting.frame = container.bounds
    hosting.autoresizingMask = [.width, .height]
    self.hostingView = hosting

    super.init()
    owner = self
    p.delegate = self
    capabilityRegistry?.onActiveRoutesChanged = { [weak self] routes in
      guard let self else { return }
      let active = self.inspectorModel.activeTab
      guard active != "companion", active != "settings", active != "studio", active != "whitebox",
            !routes.contains(active) else { return }
      self.selectInspectorTab("settings")
    }

    container.addSubview(hosting)
    p.contentView = container
    applyTheme(themeController.activeTheme)
  }

  public static func resolveScreenAtMouse() -> NSScreen? {
    let mouse = NSEvent.mouseLocation
    if let hit = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
      return hit
    }
    return NSScreen.main ?? NSScreen.screens.first
  }

  static let fallbackVisibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 875)

  public static func defaultFrame(on screen: NSScreen?, size: NSSize? = nil) -> NSRect {
    let vf = screen?.visibleFrame ?? fallbackVisibleFrame
    let targetSize = size ?? consoleDefaultSize
    let w = min(max(targetSize.width, ClayMetrics.windowMinSize.width), vf.width - 32)
    let h = min(max(targetSize.height, ClayMetrics.windowMinSize.height), vf.height - 96)
    let petZoneWidth: CGFloat = DesktopFloatingStageAdapter.floatingBasePanelSize + 64
    let desiredX = vf.maxX - petZoneWidth - w - 16
    let x = round(max(vf.minX + 18, min(desiredX, vf.maxX - w - 24)))
    let y = round(max(vf.minY + 28, min(vf.midY - h / 2, vf.maxY - h - 48)))
    return NSRect(x: x, y: y, width: w, height: h)
  }

  public func screenAtMouse() -> NSScreen? {
    Self.resolveScreenAtMouse()
  }

  public func isVisibleOnCurrentSpaceAndScreen(_ targetScreen: NSScreen?) -> Bool {
    guard panel.isVisible, panel.isOnActiveSpace else { return false }
    guard let targetScreen else { return true }
    if let current = panel.screen {
      return current == targetScreen
    }
    return targetScreen.frame.intersects(panel.frame)
  }

  public var activeInspectorTab: String {
    let active = inspectorModel.activeTab
    return windowRoutes.first { $0.windowRoute == active }?.routeAlias ?? active
  }

  public func scrollInspectorTo(_ anchorId: String?) {
    inspectorModel.scrollToAnchorId = anchorId
  }

  /// Selects a tab in the unified window (`companion`, `settings`, `studio`, `whitebox`),
  /// retaining backward-compatible aliases for legacy/diagnostic callers.
  public func selectInspectorTab(_ tabId: String) {
    let devEnabled = settingsStore.settings.general.developerDebugMode
    let route = windowRoutes.first { $0.routeAlias == tabId }?.windowRoute ?? tabId
    switch route {
    case "companion", "chat":
      inspectorModel.activeTab = "companion"
      inspectorModel.lastWorkspaceTab = "companion"
    case "settings", "preferences", "brain_settings":
      inspectorModel.activeTab = "settings"
    case "studio", "life", "status":
      inspectorModel.activeTab = devEnabled ? "studio" : "companion"
    case "whitebox", "brain", "traces", "logs":
      inspectorModel.activeTab = devEnabled ? "whitebox" : "companion"
    case "slots", "rules":
      inspectorModel.activeTab = devEnabled ? "whitebox" : "settings"
    default:
      if capabilityRegistry?.allActiveTabs().contains(where: { $0.routeId == route }) == true {
        inspectorModel.activeTab = route
        inspectorModel.lastWorkspaceTab = route
      } else {
        inspectorModel.activeTab = route.contains(".") ? "settings" : "companion"
      }
    }
    if let autonomy = inspectorModel.autonomyForObservabilitySync {
      autonomy.isObservabilityUIActive = panel.isVisible && (inspectorModel.activeTab == "studio" || inspectorModel.activeTab == "whitebox")
    }
    inspectorModel.refreshLiveTelemetry()
  }

  /// Opens the main floating hub directly to the user's most recent workspace/plugin tab
  /// (never forcing the user back into Preferences).
  public func showLastWorkspace(on preferredScreen: NSScreen? = nil) {
    if inspectorModel.activeTab == "settings" {
      let target = inspectorModel.lastWorkspaceTab
      if target == "companion" || capabilityRegistry?.allActiveTabs().contains(where: { $0.routeId == target }) == true {
        inspectorModel.activeTab = target
      } else {
        inspectorModel.activeTab = "companion"
      }
    }
    show(on: preferredScreen ?? screenAtMouse())
  }

  public func openDeveloperTab(_ tabId: String, on preferredScreen: NSScreen? = nil) {
    if !settingsStore.settings.general.developerDebugMode {
      settingsStore.update { $0.general.developerDebugMode = true }
    }
    selectInspectorTab(tabId)
    show(on: preferredScreen ?? screenAtMouse())
  }

  public func applyTheme(_ theme: UIThemeManifest) {
    let appearance = NSAppearance(named: theme.appearanceMode == .dark ? .darkAqua : .aqua)
    panel.appearance = appearance
    containerView.appearance = appearance
    containerView.layer?.cornerRadius = CGFloat(theme.windowCornerRadius)
    containerView.layer?.backgroundColor = ThemeColorParser.nsColor(
      hex: theme.windowBackgroundHex,
      alpha: theme.windowBackgroundAlpha
    ).cgColor
  }

  public func show(on preferredScreen: NSScreen? = nil, animated: Bool = true) {
    let targetScreen = preferredScreen ?? screenAtMouse()
    let vf = targetScreen?.visibleFrame ?? Self.fallbackVisibleFrame

    // Ensure active tab is valid if Developer Mode was toggled off externally.
    if !settingsStore.settings.general.developerDebugMode &&
       (inspectorModel.activeTab == "studio" || inspectorModel.activeTab == "whitebox") {
      inspectorModel.activeTab = "companion"
    }

    panel.reassertActiveSpaceBehavior()

    let currentSize = panel.frame.size
    let needsReposition = !userMovedWindow || !vf.intersects(panel.frame)
    if needsReposition {
      let targetFrame = Self.defaultFrame(on: targetScreen, size: currentSize)
      isProgrammaticMove = true
      panel.setFrame(targetFrame, display: true)
      isProgrammaticMove = false
    } else {
      var origin = panel.frame.origin
      let w = panel.frame.width
      let h = panel.frame.height
      if origin.x < vf.minX + 8 { origin.x = vf.minX + 8 }
      if origin.x + w > vf.maxX - 8 { origin.x = vf.maxX - w - 8 }
      if origin.y < vf.minY + 8 { origin.y = vf.minY + 8 }
      if origin.y + h > vf.maxY - 132 { origin.y = max(vf.minY + 8, vf.maxY - h - 132) }
      if origin != panel.frame.origin {
        isProgrammaticMove = true
        panel.setFrameOrigin(origin)
        isProgrammaticMove = false
      }
    }

    if panel.isMiniaturized {
      panel.deminiaturize(nil)
    }

    inspectorModel.setPollingActive(true)

    if animated {
      panel.alphaValue = 0.0
      panel.orderFrontRegardless()
      panel.makeKey()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.18
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
        panel.animator().alphaValue = 1.0
      }
    } else {
      panel.alphaValue = 1.0
      panel.orderFrontRegardless()
      panel.makeKey()
    }
    refreshCanvasWindowVisibility()
  }

  func refreshCanvasWindowVisibility() {
    inspectorModel.isHostWindowVisible = panel.isVisible && panel.isOnActiveSpace && !NSApp.isHidden
    if capabilityRegistry?.windowLayout(for: inspectorModel.activeTab) == .canvas {
      panel.maxSize = CGSize(width: 1600, height: 1200)
    } else if !isExpandedForCanvas {
      panel.maxSize = ClayMetrics.windowMaxSize
    }
  }

  /// Smoothly expands the floating window for large canvas modes and restores
  /// the user's compact frame when returning to Standard or leaving the canvas tab.
  public func applyCanvasExpansion(targetSize: CGSize?, animated: Bool = true) {
    let screen = panel.screen ?? screenAtMouse()
    let vf = screen?.visibleFrame ?? Self.fallbackVisibleFrame

    if let targetSize {
      if !isExpandedForCanvas {
        savedCompactFrameBeforeExpansion = panel.frame
      }
      isExpandedForCanvas = true
      panel.maxSize = CGSize(width: 1600, height: 1200)

      let w = round(min(max(targetSize.width, ClayMetrics.windowMinSize.width), vf.width - 48))
      let h = round(min(max(targetSize.height, ClayMetrics.windowMinSize.height), vf.height - 64))
      let centerX = panel.isVisible ? panel.frame.midX : vf.midX
      let centerY = panel.isVisible ? panel.frame.midY : vf.midY
      let rawX = centerX - w / 2
      let rawY = centerY - h / 2
      let maxX = max(vf.minX + 24, vf.maxX - w - 24)
      let maxY = max(vf.minY + 24, vf.maxY - h - 32)
      let x = round(min(max(vf.minX + 24, rawX), maxX))
      let y = round(min(max(vf.minY + 24, rawY), maxY))
      let expanded = NSRect(x: x, y: y, width: w, height: h)
      if panel.frame != expanded {
        isProgrammaticMove = true
        panel.setFrame(expanded, display: true, animate: animated && panel.isVisible)
        isProgrammaticMove = false
      }
    } else {
      let restoreFrame = savedCompactFrameBeforeExpansion
      let wasExpanded = isExpandedForCanvas
      isExpandedForCanvas = false
      savedCompactFrameBeforeExpansion = nil
      if capabilityRegistry?.windowLayout(for: inspectorModel.activeTab) == .canvas {
        panel.maxSize = CGSize(width: 1600, height: 1200)
      } else {
        panel.maxSize = ClayMetrics.windowMaxSize
      }
      guard wasExpanded, var target = restoreFrame else { return }
      let maxX = max(vf.minX + 12, vf.maxX - target.width - 12)
      let maxY = max(vf.minY + 12, vf.maxY - target.height - 12)
      target.origin.x = round(min(max(vf.minX + 12, target.origin.x), maxX))
      target.origin.y = round(min(max(vf.minY + 12, target.origin.y), maxY))
      if panel.frame != target {
        isProgrammaticMove = true
        panel.setFrame(target, display: true, animate: animated && panel.isVisible)
        isProgrammaticMove = false
      }
    }
  }

  public func hide(animated: Bool = true) {
    ClayHoverTooltipController.shared.hideAll()
    inspectorModel.isHostWindowVisible = false
    inspectorModel.setPollingActive(false)
    guard panel.isVisible else { return }
    if animated {
      NSAnimationContext.runAnimationGroup({ ctx in
        ctx.duration = 0.15
        ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
        panel.animator().alphaValue = 0.0
      }, completionHandler: { [weak self] in
        Task { @MainActor in
          self?.panel.orderOut(nil)
          self?.panel.alphaValue = 1.0
        }
      })
    } else {
      panel.orderOut(nil)
      panel.alphaValue = 1.0
    }
  }

  @discardableResult
  func renderContentSnapshot(size: CGSize) -> CGImage? {
    let renderer = ImageRenderer(content: hostingView.rootView.tabContentSnapshot(size: size))
    renderer.scale = 2
    return renderer.cgImage
  }

  func renderWindowSnapshot(size: CGSize) -> CGImage? {
    let renderer = ImageRenderer(content: hostingView.rootView.offscreenSnapshot
      .frame(width: size.width, height: size.height)
      .environment(\.displayScale, 2)
      .environment(\.clayUsesNativeTooltipAnchors, false))
    renderer.scale = 2
    return renderer.cgImage
  }

  public func captureContentSnapshotPNG(to url: URL) -> Bool {
    containerView.layoutSubtreeIfNeeded()
    hostingView.layoutSubtreeIfNeeded()
    panel.displayIfNeeded()
    CATransaction.flush()

    let bounds = containerView.bounds
    guard bounds.width > 1, bounds.height > 1,
          let rep = containerView.bitmapImageRepForCachingDisplay(in: bounds) else {
      return false
    }
    containerView.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else {
      return false
    }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try png.write(to: url, options: .atomic)
      return true
    } catch {
      return false
    }
  }

  public func rescueOffScreenIfNeeded(validFrames: [NSRect]? = nil) {
    let frames = validFrames ?? NSScreen.screens.map(\.visibleFrame)
    guard !frames.isEmpty else { return }
    let clamped = SystemLifecycleGuard.clampedOrigin(for: panel.frame, within: frames, inset: 12)
    if clamped != panel.frame.origin {
      isProgrammaticMove = true
      panel.setFrameOrigin(clamped)
      isProgrammaticMove = false
    }
  }

  public func windowDidMove(_ notification: Notification) {
    if !isProgrammaticMove && panel.isVisible {
      userMovedWindow = true
    }
  }

  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    hide()
    return false
  }
}

enum PetStateCategory: String, CaseIterable, Hashable {
  case all
  case move
  case emotion
  case posture

  var label: String {
    switch self {
    case .all: return "全部"
    case .move: return "移动"
    case .emotion: return "心情"
    case .posture: return "姿态"
    }
  }
}

private struct PetStateOption: Identifiable {
  let id: String
  let label: String
  let detail: String
  let category: PetStateCategory
}

/// Single-source-of-truth Developer Studio action catalog: merges curated Chinese presentation
/// metadata with live `PackRegistry` intents so newly shipped states (e.g. `crash.dizzy`)
/// automatically appear without maintaining duplicated static lists.
private enum PetStateDisplayCatalog {
  private static let hiddenInternalIntents: Set<String> = [
    "pickup.flail",
    "pickup.fall",
    "jump.land",
  ]

  static let curatedStates: [PetStateOption] = [
    // 移动与表演
    .init(id: "walk.normal", label: "自然步行", detail: "日常迈步", category: .move),
    .init(id: "walk.strut", label: "拽步走路", detail: "招牌摆臂", category: .move),
    .init(id: "run.sprint", label: "奔跑冲刺", detail: "交替快跑", category: .move),
    .init(id: "dance.hip", label: "左右顶胯舞", detail: "招牌热舞", category: .move),
    .init(id: BasicDanceCatalog.water, label: "递水提醒", detail: "给你递杯水", category: .move),
    .init(id: "action.rain_walk", label: "在雨中漫步", detail: "雨夜发癫跑", category: .move),
    // 心情与表情
    .init(id: "emotion.happy", label: "开心微笑", detail: "轻柔展颜", category: .emotion),
    .init(id: "emotion.shy", label: "害羞脸红", detail: "偷瞄微红", category: .emotion),
    .init(id: "emotion.laugh", label: "大笑打滚", detail: "乐到翻滚", category: .emotion),
    .init(id: "emotion.curious", label: "好奇盯看", detail: "歪头专注", category: .emotion),
    .init(id: "emotion.drowsy", label: "犯困打盹", detail: "垂睑点头", category: .emotion),
    .init(id: "emotion.grievance", label: "委屈抱肚", detail: "偷瞄等哄", category: .emotion),
    .init(id: "emotion.calm_heal", label: "忧郁释怀", detail: "闭眼深呼吸", category: .emotion),
    .init(id: "think.front", label: "托腮审视", detail: "挑眼琢磨", category: .emotion),
    // 姿态与互动
    .init(id: "idle.front", label: "松弛待机", detail: "活眼呼吸", category: .posture),
    .init(id: "peek.edge", label: "探头偷瞄", detail: "暗中观察", category: .posture),
    .init(id: "sit.ledge", label: "窗沿坐姿", detail: "垂脚晃悠", category: .posture),
    .init(id: "sleep.prone", label: "坐地打盹", detail: "闭眼摸鱼", category: .posture),
    .init(id: "sleep.supine", label: "仰面睡觉", detail: "大字沉睡", category: .posture),
    .init(id: "crash.dizzy", label: "摔晕冒星", detail: "坠落摇头眩晕", category: .posture),
    .init(id: "pickup.showcase", label: "被拎起体验", detail: "悬空扑腾落地", category: .posture),
    .init(id: "fidget.wink", label: "得意眨眼", detail: "俏皮挑眉", category: .posture),
  ]

  static func resolvedStates(availableIntentIds: Set<String>) -> [PetStateOption] {
    var result: [PetStateOption] = []
    var seen: Set<String> = []
    for item in curatedStates {
      if availableIntentIds.isEmpty || availableIntentIds.contains(item.id) {
        result.append(item)
        seen.insert(item.id)
      }
    }
    let extras = availableIntentIds
      .subtracting(seen)
      .subtracting(hiddenInternalIntents)
      .sorted()
    for id in extras {
      let category: PetStateCategory
      if id.hasPrefix("walk.") || id.hasPrefix("run.") || id.hasPrefix("dance.") || id.hasPrefix("action.") {
        category = .move
      } else if id.hasPrefix("emotion.") || id.hasPrefix("think.") {
        category = .emotion
      } else {
        category = .posture
      }
      result.append(PetStateOption(
        id: id,
        label: PetAutonomyController.intentTitle(id),
        detail: BasicDanceCatalog.titles[id] == nil ? id : "舞蹈",
        category: category
      ))
    }
    return result
  }

  static func filtered(by category: PetStateCategory, availableIntentIds: Set<String>) -> [PetStateOption] {
    let all = resolvedStates(availableIntentIds: availableIntentIds)
    guard category != .all else { return all }
    return all.filter { $0.category == category }
  }

  static func title(for intentId: String) -> String {
    if intentId == "pickup.flail" { return "被拎起扑腾" }
    if intentId == "pickup.fall" { return "悬空下坠" }
    return curatedStates.first(where: { $0.id == intentId })?.label ?? PetAutonomyController.intentTitle(intentId)
  }

  static func clipTitle(for rawLabel: String) -> String {
    if rawLabel == "pickup.flail" { return "被拎起扑腾" }
    if rawLabel == "pickup.fall" { return "悬空下坠" }
    if let hit = curatedStates.first(where: { $0.id == rawLabel }) {
      return hit.label
    }
    return BasicDanceCatalog.titles[rawLabel] ?? rawLabel
  }
}

// MARK: - Live Companion & Developer ViewModel

@MainActor
@Observable
final class PetInspectorModel {
  private weak var kernel: PetKernel?
  private weak var floatingStage: DesktopFloatingStageAdapter?
  private weak var autonomy: PetAutonomyController?
  var autonomyForObservabilitySync: PetAutonomyController? { autonomy }
  private var snapshotToken: UUID?
  private var pollTimer: Timer?

  weak var capabilityRegistry: CapabilityRegistry?
  var activeTab: String = "companion"
  var lastWorkspaceTab: String = "companion"
  var isHostWindowVisible = false
  var scrollToAnchorId: String? = nil
  var selectedStateCategory: PetStateCategory = .all
  var selectedTraceCategory: CausalTraceCategory = .all
  var expandedCandidateIds: Set<String> = []
  var expandedTraceIds: Set<UUID> = []

  // L1 Embodiment telemetry
  var activeFormTitle: String = "成年奶蛙"
  var availableIntentIds: Set<String> = []
  var currentIntent: String = "idle.front"
  var activeClipLabel: String = "松弛待机"
  var frameIndex: Int = 0
  var frameCount: Int = 0
  var fps: Double = 60
  var queuedLabels: [String] = []
  var facingLeft: Bool = true
  var desktopPetVisible: Bool = true

  // 5-Plane White-Box Snapshots
  var worldState: WorldState = WorldState()
  var affectState: AffectState = AffectState()
  var memorySnapshot: MemorySnapshot = MemorySnapshot()
  var liveDecision: CognitionDecision? = nil
  var spatialResolution: SpatialAnchorResolution = SpatialAnchorResolution(
    mode: .freeDesktop, targetOrigin: nil, patrolMinX: 12, patrolMaxX: 1200,
    isPerchedOnWindow: false, statusSummary: "自由停靠桌面"
  )
  var causalTraces: [CausalTraceRecord] = []
  var adapterTelemetries: [AdapterTelemetry] = []

  // Pluggable Slots & Rule State
  var activeSpatialMode: SpatialAnchorMode = .freeDesktop
  var activeCognitionId: String = "cognition.system1.utility_ai"
  var activeLocomotionStyle: LocomotionStyle = .parabolicJump
  var jumpArcTier: JumpArcTier = .standard
  var landingDustEnabled: Bool = true
  var isSprintPreviewActive: Bool = false
  var feedingEnabled: Bool = true
  var hungerPace: HungerPace = .gentle
  var appSensorEnabled: Bool = true
  var idleSensorEnabled: Bool = true
  var windowSensorEnabled: Bool = true

  var companionMode: String = "balanced"
  var autonomyStatusText: String = "运行中"
  var autonomyBlocked: Bool = false
  var isAutonomyPaused: Bool = false
  var isSimulatedFocusLocked: Bool = false
  var lastInteractionSummary: String = "等待互动"
  var paceTier: PetPaceTier = .normal
  var allowAutonomousPatrol: Bool = true
  var patrolWarmupSeconds: Int = 3
  var patrolStrutSeconds: Int = 16
  var allowAutonomousDance: Bool = true
  var focusProtectionEnabled: Bool = true
  var singleClickAction: PetSingleClickAction = .think
  var allowDragPickup: Bool = true
  var nowMs: Int64 = CoreClock.nowMs()

  // Model-Agnostic System 2 Slow Brain & Quiet Chat State
  var brainEnabled: Bool = true
  var brainProfileId: String = "custom_openai"
  var brainBaseURLDraft: String = ""
  var brainModelIdDraft: String = "gpt-5"
  var brainAPIKeyDraft: String = ""
  var brainHasSavedKey: Bool = false
  var brainPrivacyRedacted: Bool = true
  var brainAutonomyIntervalSeconds: Int = 120
  var brainIsConfigured: Bool = false
  var brainIsThinking: Bool = false
  var pendingUserChatMessage: String? = nil
  var activeThinkingThought: String? = nil
  var brainStatusText: String = "待填写接口"
  var brainTestResult: BrainConnectionTestResult? = nil
  var brainChatTurns: [BrainChatTurn] = []
  var chatInputDraft: String = ""
  private var lastSyncedBrainProfileId: String? = nil

  init(kernel: PetKernel?, floatingStage: DesktopFloatingStageAdapter?, autonomyController: PetAutonomyController?) {
    self.kernel = kernel
    self.floatingStage = floatingStage
    self.autonomy = autonomyController
    if let kernel {
      snapshotToken = kernel.observeSnapshot { [weak self] snap in
        self?.applySnapshot(snap)
      }
    }
    refreshLiveTelemetry()
  }

  private var isPollingActive: Bool = false
  @ObservationIgnored private var danceAvailability = BasicDanceCatalog.Availability()

  func setPollingActive(_ active: Bool) {
    isPollingActive = active
    if let autonomy {
      autonomy.isObservabilityUIActive = active && (activeTab == "studio" || activeTab == "whitebox")
    }
    if active {
      refreshLiveTelemetry()
      guard pollTimer == nil else { return }
      let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.refreshLiveTelemetry()
        }
      }
      t.tolerance = 0.1
      RunLoop.main.add(t, forMode: .common)
      pollTimer = t
    } else {
      if let autonomy {
        autonomy.isObservabilityUIActive = false
      }
      pollTimer?.invalidate()
      pollTimer = nil
    }
  }

  @inline(__always)
  private func assignIfChanged<T: Equatable>(
    _ keyPath: ReferenceWritableKeyPath<PetInspectorModel, T>,
    _ newValue: T
  ) {
    if self[keyPath: keyPath] != newValue {
      self[keyPath: keyPath] = newValue
    }
  }

  func applySnapshot(_ snap: PetKernelSnapshot) {
    if let registry = kernel?.packRegistry, let form = registry.forms[snap.activeFormId] {
      assignIfChanged(\.activeFormTitle, form.displayName)
      let nextIntents = Set(form.intents.keys)
        .subtracting(BasicDanceCatalog.performanceIDs)
        .union(danceAvailability.performances(in: registry, formId: snap.activeFormId))
      assignIfChanged(\.availableIntentIds, nextIntents)
    }
    guard isPollingActive else { return }
    if let intent = snap.currentPrimaryIntent {
      assignIfChanged(\.currentIntent, intent)
    }
  }

  func refreshLiveTelemetry() {
    let isDevTab = (activeTab == "studio" || activeTab == "whitebox")
    let isConversationTab = (capabilityRegistry?.windowLayout(for: activeTab) == .conversation)

    if let stage = floatingStage {
      assignIfChanged(\.desktopPetVisible, stage.isActive)
      if let tel = stage.primaryPlaybackTelemetry {
        assignIfChanged(\.currentIntent, tel.intentId)
        assignIfChanged(\.facingLeft, tel.facingLeft)
        if isDevTab {
          assignIfChanged(\.activeClipLabel, PetStateDisplayCatalog.clipTitle(for: tel.activeLabel))
          assignIfChanged(\.frameIndex, tel.frameIndex)
          assignIfChanged(\.frameCount, tel.frameCount)
          assignIfChanged(\.fps, tel.fps)
          assignIfChanged(\.queuedLabels, tel.queuedLabels.map(PetStateDisplayCatalog.clipTitle(for:)))
        }
      }
    }
    if let a = autonomy {
      assignIfChanged(\.affectState, a.affectState)
      assignIfChanged(\.spatialResolution, a.spatialResolution)
      assignIfChanged(\.companionMode, Self.modeBucket(for: a.initiativeLevel))
      assignIfChanged(\.autonomyStatusText, a.liveAutonomyStatusText)
      assignIfChanged(\.autonomyBlocked, a.activeBlockReason != nil)
      assignIfChanged(\.isAutonomyPaused, a.isAutonomyPausedManually)
      assignIfChanged(\.allowAutonomousPatrol, a.rules.allowAutonomousPatrol)
      assignIfChanged(\.allowAutonomousDance, a.rules.allowAutonomousDance)
      assignIfChanged(\.focusProtectionEnabled, a.focusProtectionEnabled)
      assignIfChanged(\.feedingEnabled, a.isFeedingEnabled)
      assignIfChanged(\.singleClickAction, a.rules.singleClickAction)
      assignIfChanged(\.allowDragPickup, a.rules.allowDragPickup)

      if isDevTab {
        a.refreshObservabilityIfNeeded()
        assignIfChanged(\.worldState, a.worldState)
        assignIfChanged(\.memorySnapshot, a.memorySnapshot)
        assignIfChanged(\.liveDecision, a.liveDecisionPreview)
        assignIfChanged(\.causalTraces, a.causalTraces)
        assignIfChanged(\.adapterTelemetries, a.adapterTelemetries)
        assignIfChanged(\.activeSpatialMode, a.activeSpatialMode)
        assignIfChanged(\.activeCognitionId, a.activeCognitionAdapterId)
        assignIfChanged(\.activeLocomotionStyle, a.activeLocomotionStyle)
        assignIfChanged(\.jumpArcTier, a.rules.jumpArcTier)
        assignIfChanged(\.landingDustEnabled, a.rules.landingDustEnabled)
        assignIfChanged(\.isSprintPreviewActive, a.isSprintPreviewActive)
        assignIfChanged(\.hungerPace, a.hungerPace)
        assignIfChanged(\.appSensorEnabled, a.appContextSensor.isEnabled)
        assignIfChanged(\.idleSensorEnabled, a.userIdleSensor.isEnabled)
        assignIfChanged(\.windowSensorEnabled, a.windowGeometrySensor.isEnabled)
        assignIfChanged(\.isSimulatedFocusLocked, a.isSimulatedFocusLocked)
        assignIfChanged(\.lastInteractionSummary, a.lastInteractionSummary)
        assignIfChanged(\.paceTier, a.rules.paceTier)
        assignIfChanged(\.patrolWarmupSeconds, a.rules.patrolWarmupSeconds)
        assignIfChanged(\.patrolStrutSeconds, a.rules.patrolStrutSeconds)
        if activeTab == "whitebox" && !a.memorySnapshot.workingItems.isEmpty {
          nowMs = CoreClock.nowMs()
        }
      }

      if isConversationTab || activeTab == "settings" || isDevTab {
        let cfg = a.brainConfig
        let profile = cfg.resolvedActiveProfile
        assignIfChanged(\.brainEnabled, cfg.enabled)
        assignIfChanged(\.brainProfileId, profile.id)
        assignIfChanged(\.brainPrivacyRedacted, cfg.privacyRedacted)
        assignIfChanged(\.brainAutonomyIntervalSeconds, cfg.autonomyIntervalSeconds)
        assignIfChanged(\.brainIsConfigured, a.isSlowBrainConfigured)
        assignIfChanged(\.brainIsThinking, a.isBrainThinking)
        assignIfChanged(\.pendingUserChatMessage, a.pendingUserChatMessage)
        assignIfChanged(\.activeThinkingThought, a.activeThinkingThought)
        assignIfChanged(\.brainStatusText, a.lastBrainStatusText)
        assignIfChanged(\.brainTestResult, a.lastBrainTestResult)
        assignIfChanged(\.brainChatTurns, a.brainChatTurns)
        assignIfChanged(\.brainHasSavedKey, a.hasBrainAPIKey(forProfileId: profile.id))
        if lastSyncedBrainProfileId != profile.id {
          lastSyncedBrainProfileId = profile.id
          brainBaseURLDraft = profile.baseURL
          brainModelIdDraft = profile.modelId
          brainAPIKeyDraft = ""
        }
      }
    }
  }

  var filteredTraces: [CausalTraceRecord] {
    guard selectedTraceCategory != .all else { return causalTraces }
    return causalTraces.filter { $0.category == selectedTraceCategory }
  }

  func telemetry(for adapterId: String) -> AdapterTelemetry? {
    adapterTelemetries.first(where: { $0.adapterId == adapterId })
  }

  // MARK: - Studio & Whitebox Actions

  func triggerState(_ intentId: String) {
    if intentId == "sit.ledge" {
      autonomy?.triggerWindowLedgeSit(source: "演播室")
      refreshLiveTelemetry()
      return
    }
    if intentId == "run.sprint" {
      autonomy?.triggerSprintPreview(source: "演播室")
      refreshLiveTelemetry()
      return
    }
    if let autonomy {
      autonomy.triggerManualState(intentId, source: "演播室")
    } else if let kernel {
      if let stage = floatingStage, !stage.isActive { stage.setActive(true) }
      kernel.transitionPrimaryActor(toIntent: intentId, reason: "演播室")
    }
    refreshLiveTelemetry()
  }

  func triggerFullLocomotionShowcase() {
    autonomy?.startFullLocomotionShowcase(source: "演播室")
    refreshLiveTelemetry()
  }

  func triggerWindowLedgeSit() {
    autonomy?.triggerWindowLedgeSit(source: "演播室")
    refreshLiveTelemetry()
  }

  func triggerAutonomousNow() {
    autonomy?.triggerAutonomousDecisionNow()
    refreshLiveTelemetry()
  }

  func toggleWindowPerchNow() {
    guard let autonomy else { return }
    if autonomy.activeSpatialMode == .windowTopEdge {
      autonomy.swapSpatialMode(.freeDesktop)
    } else {
      autonomy.triggerPerchOnCurrentWindowNow()
    }
    refreshLiveTelemetry()
  }

  func setAffectDrive(_ drive: AffectDrive, to value: Double) {
    autonomy?.setAffectDrive(drive, to: value)
    refreshLiveTelemetry()
  }

  func injectRapidPoke() {
    autonomy?.injectSandboxRapidPoke()
    refreshLiveTelemetry()
  }

  func injectUserReturn() {
    autonomy?.injectSandboxUserReturn()
    refreshLiveTelemetry()
  }

  func swapSpatialMode(_ mode: SpatialAnchorMode) {
    autonomy?.swapSpatialMode(mode)
    refreshLiveTelemetry()
  }

  func swapCognitionAdapter(_ id: String) {
    autonomy?.swapCognitionAdapter(to: id)
    refreshLiveTelemetry()
  }

  func swapLocomotionStyle(_ style: LocomotionStyle) {
    autonomy?.swapLocomotionStyle(style)
    refreshLiveTelemetry()
  }

  func updateJumpArcTier(_ tier: JumpArcTier) {
    autonomy?.updateJumpArcTier(tier)
    refreshLiveTelemetry()
  }

  func updateLandingDustEnabled(_ enabled: Bool) {
    autonomy?.updateLandingDustEnabled(enabled)
    refreshLiveTelemetry()
  }

  func triggerJumpNearMouse() {
    autonomy?.triggerJumpNearMouseWithCountdown(source: "演播室")
    refreshLiveTelemetry()
  }

  func setFeedingEnabled(_ enabled: Bool) {
    autonomy?.setFeedingEnabled(enabled)
    refreshLiveTelemetry()
  }

  func setHungerPace(_ pace: HungerPace) {
    autonomy?.setHungerPace(pace)
    refreshLiveTelemetry()
  }

  func setSensorEnabled(id: String, enabled: Bool) {
    autonomy?.setSensorEnabled(id: id, enabled: enabled)
    refreshLiveTelemetry()
  }

  func toggleAutonomyPaused() {
    guard let autonomy else { return }
    autonomy.isAutonomyPausedManually.toggle()
    refreshLiveTelemetry()
  }

  func setCompanionMode(_ bucket: String) {
    let level: InitiativeLevel = (bucket == "silent") ? .silent : (bucket == "balanced" ? .balanced : .low)
    autonomy?.updateCompanionMode(level)
    refreshLiveTelemetry()
  }

  func setSimulatedFocusLocked(_ locked: Bool) {
    autonomy?.setSimulatedFocusLocked(locked)
    refreshLiveTelemetry()
  }

  func setFocusProtectionEnabled(_ enabled: Bool) {
    autonomy?.updateFocusProtectionEnabled(enabled)
    refreshLiveTelemetry()
  }

  func updateRules(_ mutate: (inout PetM2RulesConfig) -> Void) {
    autonomy?.updateRules(mutate)
    refreshLiveTelemetry()
  }

  // MARK: - AI Brain & Quiet Chat Actions

  var activeBrainPreset: BrainModelProfile {
    BrainModelProfile.preset(id: brainProfileId)
  }

  func setBrainEnabled(_ enabled: Bool) {
    brainEnabled = enabled
    autonomy?.updateBrainConfig { $0.enabled = enabled }
    refreshLiveTelemetry()
  }

  func selectBrainProfile(_ profileId: String) {
    commitBrainEndpointDrafts()
    autonomy?.selectBrainProfile(profileId)
    lastSyncedBrainProfileId = nil
    refreshLiveTelemetry()
  }

  func commitBrainEndpointDrafts() {
    let url = brainBaseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = brainModelIdDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    let pid = brainProfileId
    autonomy?.updateBrainConfig { cfg in
      cfg.setBaseURL(url, for: pid)
      cfg.setModelId(model, for: pid)
    }
    refreshLiveTelemetry()
  }

  func saveBrainAPIKeyDraft() {
    let key = brainAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return }
    commitBrainEndpointDrafts()
    if autonomy?.saveBrainAPIKey(key, forProfileId: brainProfileId) == true {
      brainAPIKeyDraft = ""
    }
    refreshLiveTelemetry()
  }

  func clearBrainAPIKey() {
    _ = autonomy?.clearBrainAPIKey(forProfileId: brainProfileId)
    brainAPIKeyDraft = ""
    refreshLiveTelemetry()
  }

  func setBrainPrivacyRedacted(_ redacted: Bool) {
    brainPrivacyRedacted = redacted
    autonomy?.updateBrainConfig { $0.privacyRedacted = redacted }
    refreshLiveTelemetry()
  }

  func setBrainAutonomyInterval(_ seconds: Int) {
    brainAutonomyIntervalSeconds = seconds
    autonomy?.updateBrainConfig { $0.autonomyIntervalSeconds = seconds }
    refreshLiveTelemetry()
  }

  func testBrainConnection() {
    commitBrainEndpointDrafts()
    let pendingKey = brainAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    if !pendingKey.isEmpty {
      if autonomy?.saveBrainAPIKey(pendingKey, forProfileId: brainProfileId) == true {
        brainAPIKeyDraft = ""
      }
    }
    Task { @MainActor [weak self] in
      guard let self else { return }
      _ = await self.autonomy?.testBrainConnection()
      self.refreshLiveTelemetry()
    }
  }

  func triggerSlowBrainReflectionNow() {
    commitBrainEndpointDrafts()
    Task { @MainActor [weak self] in
      guard let self else { return }
      await self.autonomy?.triggerSlowBrainReflectionNow()
      self.refreshLiveTelemetry()
    }
  }

  func sendChatMessage() {
    let text = chatInputDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !brainIsThinking else { return }
    chatInputDraft = ""
    pendingUserChatMessage = text
    brainIsThinking = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      let sendTask = Task { @MainActor in
        await self.autonomy?.sendChatMessageToNaiwa(text)
      }
      await Task.yield()
      self.refreshLiveTelemetry()
      _ = await sendTask.value
      self.refreshLiveTelemetry()
    }
  }

  func clearChatHistory() {
    autonomy?.clearBrainChatHistory()
    refreshLiveTelemetry()
  }

  func openBrainSettingsTab() {
    activeTab = "settings"
    refreshLiveTelemetry()
  }

  func clearTraces() {
    autonomy?.clearAuditLog()
    expandedTraceIds.removeAll()
    refreshLiveTelemetry()
  }

  func setFacing(left: Bool) {
    facingLeft = left
    floatingStage?.setPrimaryFacing(left: left)
    refreshLiveTelemetry()
  }

  func setDesktopPetVisible(_ visible: Bool) {
    desktopPetVisible = visible
    floatingStage?.setActive(visible)
    refreshLiveTelemetry()
  }

  func toggleCandidateExpanded(_ id: String) {
    if expandedCandidateIds.contains(id) {
      expandedCandidateIds.remove(id)
    } else {
      expandedCandidateIds.insert(id)
    }
  }

  func toggleTraceExpanded(_ id: UUID) {
    if expandedTraceIds.contains(id) {
      expandedTraceIds.remove(id)
    } else {
      expandedTraceIds.insert(id)
    }
  }

  private static func modeBucket(for level: InitiativeLevel) -> String {
    switch level {
    case .silent: return "silent"
    case .low: return "low"
    case .balanced, .custom: return "balanced"
    }
  }
}

// MARK: - Unified Companion & Preferences Window View (Clay UI Kit v1.0)

private struct PetCompanionWindowView: View {
  @Bindable var settings: SettingsStore
  @Bindable var theme: ThemeController
  @Bindable var inspector: PetInspectorModel
  let capabilityRegistry: CapabilityRegistry?
  let beginDrag: () -> Void
  let close: () -> Void
  var isOffscreenSnapshot = false

  var offscreenSnapshot: Self {
    var copy = self
    copy.isOffscreenSnapshot = true
    return copy
  }


  private static let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
  }()

  private var developerModeEnabled: Bool {
    settings.settings.general.developerDebugMode
  }

  private var scaleBucket: PetScaleTier {
    PetScaleTier(scale: settings.settings.petPresentation.petScale)
  }

  private func singleClickTooltip(for action: PetSingleClickAction) -> String {
    switch action {
    case .think: "单击奶蛙时触发托腮思考、眨眼等生动互动反应"
    case .idle: "单击奶蛙时让它乖乖回到松弛待机"
    case .disabled: "单击不触发反应（仍可悬停摸头或右键打开卡片）"
    }
  }

  private var anchorItems: [ClayAnchorItem] {
    var items = [ClayAnchorItem(id: "companion", label: "陪伴", tooltip: "查看奶蛙此刻心情、陪伴节律与互动设置")]
    items += (capabilityRegistry?.allActiveTabs() ?? []).map {
      ClayAnchorItem(
        id: $0.routeId,
        label: $0.title,
        badgeCount: $0.badgeCount,
        hasHighlightDot: $0.hasHighlightDot,
        tooltip: $0.tooltip
      )
    }
    if developerModeEnabled {
      items.append(ClayAnchorItem(id: "studio", label: "演播室", tooltip: "开发者调试：点播动作、调整体征与沙盒测试"))
      items.append(ClayAnchorItem(id: "whitebox", label: "白盒", tooltip: "开发者调试：效用打分、工作记忆与因果轨迹"))
    }
    return items
  }

  private var isViewingDevTab: Bool {
    developerModeEnabled && (inspector.activeTab == "studio" || inspector.activeTab == "whitebox")
  }

  var body: some View {
    ZStack {
      theme.windowBackground.ignoresSafeArea()
      ClayPaperGrainOverlay(isDark: theme.isDark).ignoresSafeArea()
      VStack(alignment: .leading, spacing: 0) {
        topBar
        ClayAnchorBar(items: anchorItems, activeId: $inspector.activeTab, theme: theme,
                      onSelect: { selected in
                        if selected != "settings" && selected != "studio" && selected != "whitebox" {
                          inspector.lastWorkspaceTab = selected
                        }
                        inspector.refreshLiveTelemetry()
                      }, scrolls: !isOffscreenSnapshot)
          .padding(.horizontal, ClayMetrics.horizontalPadding)
          .padding(.bottom, 8)

        if isViewingDevTab {
          developerTelemetryStrip
            .padding(.horizontal, ClayMetrics.horizontalPadding)
            .padding(.bottom, 8)
        }

        if capabilityRegistry?.windowLayout(for: inspector.activeTab) == .canvas {
          tabContent
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              tabContent
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity)
            .id(inspector.activeTab)
            .onChange(of: inspector.scrollToAnchorId) { _, target in
              if let target {
                proxy.scrollTo(target, anchor: .top)
              }
            }
          }
        }
      }
    }
    .ignoresSafeArea()
    .preferredColorScheme(theme.isDark ? .dark : .light)
    .onChange(of: developerModeEnabled) { _, enabled in
      if !enabled && (inspector.activeTab == "studio" || inspector.activeTab == "whitebox") {
        inspector.activeTab = "settings"
      }
    }
  }

  private var tabContent: some View {
    VStack(alignment: .leading, spacing: 18) {
      switch inspector.activeTab {
      case "settings":
        settingsTabContent
      case "studio" where developerModeEnabled:
        studioTabContent
      case "whitebox" where developerModeEnabled:
        whiteboxTabContent
      default:
        let route = inspector.activeTab
        if let view = capabilityRegistry?.makeTabView(for: route) {
          view
            .id(route)
            .onChange(of: inspector.isHostWindowVisible, initial: true) { _, visible in
              let frame = visible ? capabilityRegistry?.context.hostWindowProvider?()?.frame : nil
              capabilityRegistry?.presentWindow(route: route, visible: visible, frame: frame)
            }
            .onDisappear { capabilityRegistry?.presentWindow(route: route, visible: false, frame: nil) }
        } else {
          companionTabContent
        }
      }
    }
    .padding(.horizontal, ClayMetrics.horizontalPadding)
    .padding(.top, 2)
    .padding(.bottom, ClayMetrics.horizontalPadding)
  }

  // ImageRenderer can render the same SwiftUI tab contents without WindowServer.
  // ScrollView and the AppKit titlebar are captured by the native diagnostic.
  func tabContentSnapshot(size: CGSize) -> some View {
    Group {
      if capabilityRegistry?.windowLayout(for: inspector.activeTab) == .canvas {
        tabContent
      } else {
        tabContent.fixedSize(horizontal: false, vertical: true)
      }
    }
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .clipped()
      .background {
        theme.windowBackground
        ClayPaperGrainOverlay(isDark: theme.isDark)
      }
      .environment(\.colorScheme, theme.isDark ? .dark : .light)
      .environment(\.clayUsesNativeTooltipAnchors, false)
  }

  // MARK: - Top Bar (52pt, Zero Divider)

  private var topBar: some View {
    HStack(spacing: 9) {
      ClayBrandEyeMark(theme: theme, size: 22)
      Text(inspector.activeFormTitle)
        .font(ClayMetrics.fontTopTitle)
        .foregroundStyle(theme.brandWordmarkGradient)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)

      if isViewingDevTab {
        Text("调试")
          .font(ClayMetrics.fontTag)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkSecondary)
          .padding(.horizontal, 7)
          .padding(.vertical, 2)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(theme.activeWashSurface)
          )
      }

      if isOffscreenSnapshot {
        Spacer(minLength: 0)
      } else {
        TitlebarDragAndDoubleClickArea(onDragStart: beginDrag, onDoubleClick: close)
      }

      if developerModeEnabled {
        ClayIconButton(
          theme: theme,
          tooltip: inspector.isAutonomyPaused ? "恢复自主行为" : "暂停自主行为",
          isActive: inspector.isAutonomyPaused,
          horizontalPadding: 6,
          minWidth: 30,
          height: 30,
          action: { inspector.toggleAutonomyPaused() }
        ) {
          Image(systemName: inspector.isAutonomyPaused ? "play.fill" : "pause.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(inspector.isAutonomyPaused ? theme.accentPrimary : theme.inkSecondary)
        }
      }

      ClayIconButton(
        theme: theme,
        tooltip: inspector.activeTab == "settings" ? "返回工作台" : "偏好与扩展设置",
        isActive: inspector.activeTab == "settings",
        horizontalPadding: 6,
        minWidth: 30,
        height: 30,
        action: {
          if inspector.activeTab == "settings" {
            let validLast = inspector.lastWorkspaceTab == "companion"
              || (capabilityRegistry?.allActiveTabs().contains(where: { $0.routeId == inspector.lastWorkspaceTab }) ?? false)
            inspector.activeTab = validLast ? inspector.lastWorkspaceTab : "companion"
          } else {
            inspector.activeTab = "settings"
          }
        }
      ) {
        Image(systemName: "gearshape")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(inspector.activeTab == "settings" ? theme.accentPrimary : theme.inkSecondary)
      }

      ClayIconButton(
        theme: theme,
        tooltip: theme.isDark ? "切至燕麦奶纸" : "切至柔雾夜炭",
        isActive: false,
        horizontalPadding: 6,
        minWidth: 30,
        height: 30,
        action: {
          let nextId = theme.isDark ? "morning_cream" : "midnight_frog"
          settings.update { $0.petPresentation.selectedThemeId = nextId }
        }
      ) {
        Image(systemName: theme.isDark ? "sun.max" : "moon")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(theme.inkSecondary)
      }

      ClayIconButton(
        theme: theme,
        tooltip: "收起到桌面",
        isActive: false,
        horizontalPadding: 6,
        minWidth: 30,
        height: 30,
        action: close
      ) {
        Image(systemName: "chevron.down")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(theme.inkSecondary)
      }
    }
    .frame(height: ClayMetrics.topBarHeight)
    .padding(.horizontal, ClayMetrics.horizontalPadding)
  }

  // MARK: - Developer-Only Live Telemetry Strip

  private var developerTelemetryStrip: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 7) {
        Circle()
          .fill(inspector.autonomyBlocked ? theme.stampMuted : theme.accentPrimary)
          .frame(width: 7, height: 7)
        Text(inspector.affectState.emotion.label)
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(theme.activeWashSurface)
          )
        Text(inspector.affectState.innerMonologue)
          .font(ClayMetrics.fontSettingTitle)
          .foregroundStyle(theme.inkPrimary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }

      HStack(spacing: 6) {
        Text(PetStateDisplayCatalog.title(for: inspector.currentIntent))
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkSecondary)
          .lineLimit(1)

        if inspector.frameCount > 0 {
          Text("\(inspector.frameIndex + 1)/\(inspector.frameCount)")
            .font(ClayMetrics.fontMonoMeta)
            .foregroundStyle(theme.inkMuted)
        }

        Text("·")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkFaint)

        Text(inspector.spatialResolution.isPerchedOnWindow
          ? "踩在 \(inspector.spatialResolution.perchedWindowName ?? "窗顶")"
          : "自由桌面")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(inspector.spatialResolution.isPerchedOnWindow
            ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary)
            : theme.inkSecondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1.5)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(inspector.spatialResolution.isPerchedOnWindow ? theme.activeWashSurface : theme.controlTrackSurface)
          )
          .lineLimit(1)

        Spacer(minLength: 4)

        Text(inspector.autonomyBlocked ? "已静默" : inspector.autonomyStatusText.replacingOccurrences(of: "运行中 · ", with: ""))
          .font(ClayMetrics.fontMonoMeta)
          .foregroundStyle(theme.inkMuted)
          .lineLimit(1)
      }

      if !inspector.queuedLabels.isEmpty {
        Text("自动衔接：\(inspector.queuedLabels.joined(separator: " → "))")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.accentPrimary)
          .lineLimit(1)
      }
    }
    .padding(ClayMetrics.itemPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(theme.itemSurface)
    )
  }

  // MARK: - Tab 1: 陪伴 (Pure Living Companion Status + Rhythm + Mouse Gestures — Zero Unconfigured AI Noise!)

  @ViewBuilder
  private var companionTabContent: some View {
    // 1. Quiet Living Status Card
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("此刻状态", theme: theme)
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 7) {
          Text(inspector.affectState.emotion.label)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
              RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                .fill(theme.activeWashSurface)
            )
            .clayHoverTooltip("奶蛙此刻的情绪状态，会随喂食、抚摸与时间自然起伏", theme: theme)
          Text(inspector.spatialResolution.isPerchedOnWindow
            ? "窗顶 · \(inspector.spatialResolution.perchedWindowName ?? "当前窗口")"
            : "自由桌面")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
              RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                .fill(theme.controlTrackSurface)
            )
            .clayHoverTooltip(
              inspector.spatialResolution.isPerchedOnWindow
                ? "正趴在当前窗口顶部陪你工作，随时可将它拖离"
                : "在桌面底部自由活动，拎起拖到任意窗口顶边即可趴上去",
              theme: theme
            )
          Spacer(minLength: 0)
        }

        Text(inspector.affectState.innerMonologue.isEmpty ? "安安静静待在桌边陪着你。" : inspector.affectState.innerMonologue)
          .font(ClayMetrics.fontSettingTitle)
          .foregroundStyle(theme.inkPrimary)
          .fixedSize(horizontal: false, vertical: true)

        Text("右键桌面奶蛙即可投喂 6 款风味零食、点播整活大舞或直达已开启的扩展插件。")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(ClayMetrics.itemPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }

    // 2. Companion Rhythm
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("陪伴节律", theme: theme)
      VStack(spacing: ClayMetrics.settingRowSpacing) {
        ClaySettingRow(title: "陪伴模式", subtitle: "控制奶蛙主动冒泡与互动的频率", theme: theme) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.companionMode },
              set: { inspector.setCompanionMode($0) }
            ),
            options: [
              ClayTextSegmentedOption(value: "silent", label: "打盹", tooltip: "安静打盹，不主动打扰（手动喂食、点播仍会立刻回应）"),
              ClayTextSegmentedOption(value: "low", label: "偷瞄", tooltip: "低打扰安静陪伴，偶尔探头或轻声冒思考泡泡"),
              ClayTextSegmentedOption(value: "balanced", label: "搭话", tooltip: "更活跃地陪你互动、发呆冒泡与主动撒娇"),
            ],
            theme: theme,
            horizontalPadding: 10
          )
        }
        ClaySettingRow(title: "全屏专注保护", subtitle: "看视频、开会或演示时自动静默", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.focusProtectionEnabled },
              set: { inspector.setFocusProtectionEnabled($0) }
            ),
            theme: theme
          )
        }
        ClaySettingRow(title: "自主走动与散步", subtitle: "平时在桌面自由溜达与探索", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.allowAutonomousPatrol },
              set: { v in inspector.updateRules { $0.allowAutonomousPatrol = v } }
            ),
            theme: theme
          )
        }
        ClaySettingRow(title: "偶尔兴起热舞", subtitle: "心情愉悦时自发小跳一段", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.allowAutonomousDance },
              set: { v in inspector.updateRules { $0.allowAutonomousDance = v } }
            ),
            theme: theme
          )
        }
        ClaySettingRow(title: "零食投喂互动", subtitle: "右键卡片可投喂，饿了会轻声讨食", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.feedingEnabled },
              set: { inspector.setFeedingEnabled($0) }
            ),
            theme: theme
          )
        }
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }

    // 3. Mouse & Physical Interaction
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("鼠标与互动", theme: theme)
      VStack(spacing: ClayMetrics.settingRowSpacing) {
        ClaySettingRow(
          title: "左键轻戳",
          subtitle: "悬停轻抚可顺毛，持续揉搓会逗笑",
          theme: theme
        ) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.singleClickAction },
              set: { act in inspector.updateRules { $0.singleClickAction = act } }
            ),
            options: PetSingleClickAction.allCases.map {
              ClayTextSegmentedOption(value: $0, label: $0.label, tooltip: singleClickTooltip(for: $0))
            },
            theme: theme,
            horizontalPadding: 8
          )
        }
        ClaySettingRow(
          title: "按住拎起与拖拽",
          subtitle: "可拖上窗口顶部坐下陪工，拖离后自动冷却防吸回",
          theme: theme
        ) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.allowDragPickup },
              set: { v in inspector.updateRules { $0.allowDragPickup = v } }
            ),
            theme: theme
          )
        }
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }
  }

  // MARK: - Tab 2: 偏好 (Appearance, Audio, AI Brain & System)

  @ViewBuilder
  private var settingsTabContent: some View {
    // 1. Appearance & Sound
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("外观与声音", theme: theme)
      VStack(spacing: ClayMetrics.settingRowSpacing) {
        ClaySettingRow(title: "桌面显示奶蛙", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.desktopPetVisible },
              set: { inspector.setDesktopPetVisible($0) }
            ),
            theme: theme
          )
        }
        ClaySettingRow(title: "纸面主题", theme: theme) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { theme.activeTheme.themeId },
              set: { id in settings.update { $0.petPresentation.selectedThemeId = id } }
            ),
            options: theme.availableThemes.map {
              ClayTextSegmentedOption(
                value: $0.themeId,
                label: $0.displayName,
                tooltip: $0.appearanceMode == .dark ? "柔雾夜炭深色暖纸面" : "燕麦奶纸浅色暖纸面"
              )
            },
            theme: theme,
            horizontalPadding: 10
          )
        }
        VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
          VStack(alignment: .leading, spacing: 3) {
            Text("体型比例").font(ClayMetrics.fontSettingTitle).foregroundStyle(theme.inkPrimary)
            Text("放大至超大或巨大可清晰观察表情与动作细节")
              .font(ClayMetrics.fontSettingCaption).foregroundStyle(theme.inkMuted)
          }
          ClayTextSegmentedControl(
            selection: Binding(get: { scaleBucket }, set: { tier in
              settings.update { $0.petPresentation.petScale = tier.scale }
            }),
            options: PetScaleTier.allCases.map {
              .init(value: $0, label: $0.label, tooltip: "\(Int(($0.scale * 100).rounded()))% 桌面奶蛙显示比例")
            },
            theme: theme, horizontalPadding: 6, equalWidth: true
          )
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityLabel("体型比例")
        }
        ClaySettingRow(title: "桌面交互音效", subtitle: "轻柔粘土拟音，随时可静音", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { settings.settings.petPresentation.audioEnabled },
              set: { enabled in settings.update { $0.petPresentation.audioEnabled = enabled } }
            ),
            theme: theme
          )
        }
        if settings.settings.petPresentation.audioEnabled {
          ClaySettingRow(title: "音效音量", theme: theme) {
            ClaySlider(
              value: Binding(
                get: { Double(settings.settings.petPresentation.audioVolume) },
                set: { val in settings.update { $0.petPresentation.audioVolume = Float(val) } }
              ),
              in: 0.05...1.0,
              step: 0.05,
              defaultValue: 0.55,
              theme: theme
            )
          }
        }
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }

    if let registry = capabilityRegistry, !registry.modules.isEmpty {
      VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
        ClaySectionHeader("扩展模块", theme: theme)
        ForEach(registry.modules, id: \.descriptor.id) { module in
          let id = module.descriptor.id
          let enabled = registry.isEnabled(id)
          ClaySettingRow(
            title: module.descriptor.displayName,
            subtitle: enabled ? module.homeSummaryBadge() ?? module.descriptor.tagline
              : module.disabledDataHint() ?? module.descriptor.tagline,
            theme: theme
          ) {
            if enabled, let route = registry.firstRoute(forModule: id) {
              ClayActionChip(title: "打开 →", theme: theme, tooltip: "直接打开「\(module.descriptor.displayName)」工作台") {
                inspector.activeTab = route
              }
            }
            ClayToggle(isOn: Binding(
              get: { registry.isEnabled(id) }, set: { registry.setModuleEnabled(id, enabled: $0) }
            ), theme: theme)
            .accessibilityLabel(module.descriptor.displayName)
          }
          .padding(ClayMetrics.itemPadding)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface))
        }
      }
    }

    // 2. System & Developer Mode Toggle
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("系统与调试", theme: theme)
      VStack(spacing: ClayMetrics.settingRowSpacing) {
        ClaySettingRow(title: "唤醒快捷键", subtitle: "随时打开或收起本窗口", theme: theme) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { settings.settings.general.globalHotKey.presetId },
              set: { preset in
                let spec: GlobalHotKeySpec
                switch preset {
                case "cmd_shift_b": spec = .cmdShiftB
                case "ctrl_option_j": spec = .ctrlOptionJ
                case "disabled": spec = .disabled
                default: spec = .optionSpace
                }
                settings.update { $0.general.globalHotKey = spec }
              }
            ),
            options: [
              ClayTextSegmentedOption(value: "option_space", label: "⌥ Space", tooltip: "按 Option + Space 随时呼出或收起主窗口"),
              ClayTextSegmentedOption(value: "cmd_shift_b", label: "⇧⌘ B", tooltip: "按 Shift + Command + B 随时呼出或收起主窗口"),
              ClayTextSegmentedOption(value: "disabled", label: "关闭", tooltip: "停用全局快捷键，仅通过菜单栏或奶蛙卡片打开"),
            ],
            theme: theme,
            horizontalPadding: 11
          )
        }

        ClaySettingRow(
          title: "开发者调试模式",
          subtitle: "展开「演播室」与「白盒」页，用于动作验收与决策调试",
          theme: theme
        ) {
          ClayToggle(
            isOn: Binding(
              get: { settings.settings.general.developerDebugMode },
              set: { enabled in settings.update { $0.general.developerDebugMode = enabled } }
            ),
            theme: theme
          )
        }
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }
  }

  // MARK: - Tab 3 (Dev): 演播室 (Dynamic Full Action Deck + Vitals + Sandbox)

  @ViewBuilder
  private var studioTabContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      ClaySectionHeader("快捷演播", theme: theme)
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          ClayActionChip(title: "全段连走", theme: theme, primary: true) {
            inspector.triggerFullLocomotionShowcase()
          }
          ClayActionChip(title: "窗沿垂脚坐", theme: theme, primary: inspector.currentIntent == "sit.ledge") {
            inspector.triggerWindowLedgeSit()
          }
          ClayActionChip(title: "跳去鼠标旁", theme: theme) {
            inspector.triggerJumpNearMouse()
          }
          Spacer(minLength: 0)
        }
        HStack(spacing: 6) {
          ClayActionChip(title: "立即决策", theme: theme) {
            inspector.triggerAutonomousNow()
          }
          ClayActionChip(
            title: inspector.activeSpatialMode == .windowTopEdge ? "回自由桌面" : "站上窗顶",
            theme: theme
          ) {
            inspector.toggleWindowPerchNow()
          }
          ClayActionChip(title: "回到待机", theme: theme) {
            inspector.triggerState("idle.front")
          }
          Spacer(minLength: 0)
        }
      }
    }

    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        ClaySectionHeader("全量动作演播库", theme: theme)
        Spacer(minLength: 4)
        ClayTextSegmentedControl(
          selection: Binding(
            get: { inspector.facingLeft },
            set: { inspector.setFacing(left: $0) }
          ),
          options: [
            ClayTextSegmentedOption(value: true, label: "朝左"),
            ClayTextSegmentedOption(value: false, label: "朝右"),
          ],
          theme: theme,
          horizontalPadding: 7
        )
      }

      ClayTextSegmentedControl(
        selection: $inspector.selectedStateCategory,
        options: PetStateCategory.allCases.map { ClayTextSegmentedOption(value: $0, label: $0.label) },
        theme: theme,
        horizontalPadding: 10
      )

      let filteredStates = PetStateDisplayCatalog.filtered(
        by: inspector.selectedStateCategory,
        availableIntentIds: inspector.availableIntentIds
      )
      LazyVGrid(
        columns: [
          GridItem(.flexible(minimum: 0, maximum: .infinity), spacing: ClayMetrics.itemSpacing),
          GridItem(.flexible(minimum: 0, maximum: .infinity), spacing: ClayMetrics.itemSpacing),
        ],
        spacing: ClayMetrics.itemSpacing
      ) {
        ForEach(filteredStates) { option in
          stateButton(option)
        }
      }
      .frame(maxWidth: .infinity)
    }

    VStack(alignment: .leading, spacing: 6) {
      HStack {
        ClaySectionHeader("生命体征实验", theme: theme)
        Spacer()
        Text("拖动实时改写驱动值")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
      }
      VStack(spacing: 8) {
        ForEach(AffectDrive.allCases, id: \.self) { drive in
          let val = inspector.affectState.value(for: drive)
          let arrow = inspector.affectState.trend(for: drive).arrow
          let highlight = (drive == .boredom && val >= 64)
            || (drive == .mood && val >= 80)
            || (drive == .satiety && val < 30)
          ClayMetricGaugeSlider(
            label: drive.label,
            value: val,
            trendArrow: arrow,
            emphasized: highlight,
            theme: theme
          ) { newVal in
            inspector.setAffectDrive(drive, to: newVal)
          }
        }
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }

    VStack(alignment: .leading, spacing: 6) {
      ClaySectionHeader("活体沙盒与此刻世界", theme: theme)
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          ClayActionChip(title: "模拟连戳 4 次", theme: theme) {
            inspector.injectRapidPoke()
          }
          ClayActionChip(title: "模拟久离归来", theme: theme) {
            inspector.injectUserReturn()
          }
          Spacer(minLength: 0)
        }
        ClaySettingRow(title: "模拟全屏专注锁", subtitle: "实时验证大脑拦截与窗顶退回", theme: theme) {
          ClayToggle(
            isOn: Binding(
              get: { inspector.isSimulatedFocusLocked },
              set: { inspector.setSimulatedFocusLocked($0) }
            ),
            theme: theme
          )
        }
        Text(inspector.worldState.humanSummary)
          .font(ClayMetrics.fontSettingTitle)
          .foregroundStyle(theme.inkPrimary)
          .fixedSize(horizontal: false, vertical: true)
        Text(inspector.spatialResolution.statusSummary)
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(inspector.spatialResolution.isPerchedOnWindow ? theme.accentPrimary : theme.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 6) {
          Text("最近互动：\(inspector.lastInteractionSummary)")
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(1)
          Spacer(minLength: 4)
          Text("点戳 \(inspector.memorySnapshot.episodic.tapCount) · 喂食 \(inspector.memorySnapshot.episodic.feedCount) · 巡逻 \(inspector.memorySnapshot.episodic.patrolCount)")
            .font(ClayMetrics.fontMonoMeta)
            .foregroundStyle(theme.inkMuted)
        }
      }
      .padding(ClayMetrics.itemPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }
  }

  // MARK: - Tab 4 (Dev): 白盒 (Utility AI + Working Memory + Adapters + Sensors + Causal Traces)

  @ViewBuilder
  private var whiteboxTabContent: some View {
    // 1. Utility AI Scoreboard
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        ClaySectionHeader("效用打分天平", theme: theme)
        Spacer()
        ClayActionChip(title: "立即执行", theme: theme, primary: true) {
          inspector.triggerAutonomousNow()
        }
      }

      if let decision = inspector.liveDecision {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            Text(decision.adapterName)
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkSecondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(theme.controlTrackSurface)
              )
            Spacer(minLength: 4)
            Text("点击条目展开加减拆解")
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(theme.inkMuted)
          }

          Text(decision.summary)
            .font(ClayMetrics.fontSettingTitle)
            .foregroundStyle(theme.inkPrimary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(ClayMetrics.itemPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
            .fill(theme.itemSurface)
        )

        VStack(spacing: ClayMetrics.itemSpacing) {
          ForEach(decision.candidates) { candidate in
            let isWinner = !decision.wasBlocked && decision.chosenAction?.actionId == candidate.actionId
            candidateUtilityRow(candidate, isWinner: isWinner)
          }
        }
      }
    }

    // 2. Working Memory
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        ClaySectionHeader("工作记忆（自然遗忘）", theme: theme)
        Spacer()
        Text("长期亲密 \(Int(round(inspector.memorySnapshot.persistentAffection)))")
          .font(ClayMetrics.fontMonoMeta)
          .foregroundStyle(theme.inkMuted)
      }

      if inspector.memorySnapshot.workingItems.isEmpty {
        Text("当前无活跃短时记忆——连戳奶蛙或在「演播室」注入沙盒事件即可实时观察。")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
          .padding(ClayMetrics.itemPadding)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
              .fill(theme.itemSurface)
          )
      } else {
        VStack(spacing: ClayMetrics.itemSpacing) {
          ForEach(inspector.memorySnapshot.workingItems) { item in
            let rem = item.remainingSeconds(nowMs: inspector.nowMs)
            HStack(spacing: 8) {
              Circle()
                .fill(theme.accentPrimary)
                .frame(width: 6, height: 6)
              VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                  .font(ClayMetrics.fontSettingTitle)
                  .foregroundStyle(theme.inkPrimary)
                Text(item.detail)
                  .font(ClayMetrics.fontSettingCaption)
                  .foregroundStyle(theme.inkSecondary)
                  .lineLimit(2)
              }
              Spacer(minLength: 4)
              Text("剩 \(rem)s")
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(theme.inkMuted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(theme.controlTrackSurface)
                )
            }
            .padding(ClayMetrics.itemPadding)
            .background(
              RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
                .fill(theme.itemSurface)
            )
          }
        }
      }
    }

    // 3. Hot-Swappable Core Adapters & Tuning Parameters
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("核心适配器与节律参数", theme: theme)
        .id("whitebox_adapters")
      VStack(spacing: 12) {
        ClaySettingRow(
          title: "空间锚定适配器",
          subtitle: inspector.spatialResolution.statusSummary,
          theme: theme
        ) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.activeSpatialMode },
              set: { inspector.swapSpatialMode($0) }
            ),
            options: SpatialAnchorMode.allCases.map { ClayTextSegmentedOption(value: $0, label: $0.label) },
            theme: theme,
            horizontalPadding: 9
          )
        }

        ClaySettingRow(
          title: "位移物理适配器",
          subtitle: inspector.activeLocomotionStyle == .parabolicJump
            ? "蓄力 → 抛物线腾空 → 落地 Q 弹"
            : "柔和直线滑动（低干扰）",
          theme: theme
        ) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.activeLocomotionStyle },
              set: { inspector.swapLocomotionStyle($0) }
            ),
            options: LocomotionStyle.allCases.map { ClayTextSegmentedOption(value: $0, label: $0.label) },
            theme: theme,
            horizontalPadding: 8
          )
        }

        if inspector.activeLocomotionStyle == .parabolicJump {
          ClaySettingRow(title: "跳跃弧高", theme: theme) {
            ClayTextSegmentedControl(
              selection: Binding(
                get: { inspector.jumpArcTier },
                set: { inspector.updateJumpArcTier($0) }
              ),
              options: JumpArcTier.allCases.map { ClayTextSegmentedOption(value: $0, label: $0.label) },
              theme: theme,
              horizontalPadding: 11
            )
          }
          ClaySettingRow(title: "落地微尘特效", theme: theme) {
            ClayToggle(
              isOn: Binding(
                get: { inspector.landingDustEnabled },
                set: { inspector.updateLandingDustEnabled($0) }
              ),
              theme: theme
            )
          }
        }

        ClaySettingRow(
          title: "认知快脑适配器",
          subtitle: inspector.activeCognitionId == "cognition.system1.utility_ai"
            ? "情感 / 记忆 / 场景联合打分"
            : "低打扰守护，迎客或极无聊时微动",
          theme: theme
        ) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.activeCognitionId },
              set: { inspector.swapCognitionAdapter($0) }
            ),
            options: [
              ClayTextSegmentedOption(value: "cognition.system1.utility_ai", label: "效用快脑"),
              ClayTextSegmentedOption(value: "cognition.system1.quiet_guard", label: "静默守护"),
            ],
            theme: theme,
            horizontalPadding: 9
          )
        }

        ClaySettingRow(title: "决策间隔", theme: theme) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.paceTier },
              set: { tier in inspector.updateRules { $0.paceTier = tier } }
            ),
            options: PetPaceTier.allCases.map { ClayTextSegmentedOption(value: $0, label: $0.shortLabel) },
            theme: theme,
            horizontalPadding: 11
          )
        }

        ClaySettingRow(title: "常步热身时长", subtitle: "开始巡逻前的自然慢步热身", theme: theme) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.patrolWarmupSeconds },
              set: { sec in inspector.updateRules { $0.patrolWarmupSeconds = sec } }
            ),
            options: [
              ClayTextSegmentedOption(value: 2, label: "2s"),
              ClayTextSegmentedOption(value: 3, label: "3s"),
            ],
            theme: theme,
            horizontalPadding: 14
          )
        }

        ClaySettingRow(title: "拽步巡逻时长", subtitle: "单次自主巡逻持续时间", theme: theme) {
          ClayTextSegmentedControl(
            selection: Binding(
              get: { inspector.patrolStrutSeconds },
              set: { sec in inspector.updateRules { $0.patrolStrutSeconds = sec } }
            ),
            options: [
              ClayTextSegmentedOption(value: 10, label: "10s"),
              ClayTextSegmentedOption(value: 16, label: "16s"),
              ClayTextSegmentedOption(value: 24, label: "24s"),
            ],
            theme: theme,
            horizontalPadding: 12
          )
        }

        if inspector.feedingEnabled {
          ClaySettingRow(title: "自然变饿节奏", subtitle: "绝不饿死，仅在低饱食时轻声讨食", theme: theme) {
            ClayTextSegmentedControl(
              selection: Binding(
                get: { inspector.hungerPace },
                set: { inspector.setHungerPace($0) }
              ),
              options: HungerPace.allCases.map { ClayTextSegmentedOption(value: $0, label: $0.label) },
              theme: theme,
              horizontalPadding: 10
            )
          }
        }
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }

    // 4. Pluggable Sensors
    VStack(alignment: .leading, spacing: 8) {
      ClaySectionHeader("可插拔感知传感器", theme: theme)
      VStack(spacing: 12) {
        sensorRow(
          id: MacOSAppContextSensor.id,
          title: "应用与专注场景感知",
          isOn: Binding(
            get: { inspector.appSensorEnabled },
            set: { inspector.setSensorEnabled(id: MacOSAppContextSensor.id, enabled: $0) }
          )
        )
        sensorRow(
          id: MacOSUserIdleSensor.id,
          title: "键鼠活跃与昼夜感知",
          isOn: Binding(
            get: { inspector.idleSensorEnabled },
            set: { inspector.setSensorEnabled(id: MacOSUserIdleSensor.id, enabled: $0) }
          )
        )
        sensorRow(
          id: MacOSWindowGeometrySensor.id,
          title: "前台窗口几何感知",
          isOn: Binding(
            get: { inspector.windowSensorEnabled },
            set: { inspector.setSensorEnabled(id: MacOSWindowGeometrySensor.id, enabled: $0) }
          )
        )
      }
      .padding(ClayMetrics.itemPadding)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }

    // 5. Causal Traces Audit Stream
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        ClaySectionHeader(
          inspector.causalTraces.isEmpty ? "因果轨迹" : "因果轨迹（\(inspector.causalTraces.count)）",
          theme: theme
        )
        Spacer(minLength: 4)
        if !inspector.causalTraces.isEmpty {
          ClayActionChip(title: "清空", theme: theme) {
            inspector.clearTraces()
          }
        }
      }

      ScrollView(.horizontal) {
        HStack(spacing: 4) {
          ForEach(CausalTraceCategory.allCases, id: \.self) { cat in
            let selected = (inspector.selectedTraceCategory == cat)
            Button {
              inspector.selectedTraceCategory = cat
            } label: {
              Text(cat.label)
                .font(ClayMetrics.fontSegment)
                .foregroundStyle(selected ? theme.onAccentText : theme.inkSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(selected ? theme.accentPrimary : theme.controlTrackSurface)
                )
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
          }
        }
      }
      .scrollIndicators(.hidden)

      let items = inspector.filteredTraces
      if items.isEmpty {
        Text("暂无该分类的因果轨迹。点击上方「立即执行」或在「演播室」触发动作即可观察完整决策链。")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
          .padding(ClayMetrics.itemPadding)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
              .fill(theme.itemSurface)
          )
      } else {
        VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
          ForEach(items.prefix(40)) { trace in
            traceCard(trace)
          }
        }
      }
    }
  }

  // MARK: - Subviews

  private func optimisticUserTurnRow(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("你")
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.inkSecondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
            .fill(theme.controlTrackSurface)
        )
      Text(text)
        .font(ClayMetrics.fontSettingTitle)
        .foregroundStyle(theme.inkPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(theme.controlTrackSurface.opacity(0.65))
    )
  }

  private func liveThinkingThoughtRow(_ thought: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Circle()
          .fill(theme.accentPrimary)
          .frame(width: 6, height: 6)
        Text("奶蛙 · 脑内小剧场")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1.5)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(theme.activeWashSurface)
          )
        Spacer(minLength: 0)
      }
      Text(thought)
        .font(ClayMetrics.fontSettingCaption.italic())
        .foregroundStyle(theme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(theme.activeWashSurface.opacity(0.45))
    )
  }

  private func brainChatTurnRow(_ turn: BrainChatTurn) -> some View {
    let isUser = (turn.role == .user)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        Text(isUser ? "你" : "奶蛙")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(isUser ? theme.inkSecondary : (theme.isDark ? theme.accentPrimary : theme.inkPrimary))
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(isUser ? theme.controlTrackSurface : theme.activeWashSurface)
          )

        if !isUser, let actionId = turn.actionId {
          Text(PetStateDisplayCatalog.title(for: actionId))
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
        }

        Spacer(minLength: 4)

        if developerModeEnabled, !isUser, let ms = turn.latencyMs, ms > 0 {
          Text("\(ms)ms")
            .font(ClayMetrics.fontMonoMeta)
            .foregroundStyle(theme.inkFaint)
        }
      }

      Text(turn.text)
        .font(ClayMetrics.fontSettingTitle)
        .foregroundStyle(theme.inkPrimary)
        .fixedSize(horizontal: false, vertical: true)

      if !isUser, let mono = turn.innerMonologue, !mono.isEmpty, mono != inspector.affectState.innerMonologue {
        Text("内心戏：\(mono)")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(isUser ? theme.controlTrackSurface.opacity(0.65) : theme.activeWashSurface.opacity(0.55))
    )
  }

  private func candidateUtilityRow(_ candidate: CandidateUtilityScore, isWinner: Bool) -> some View {
    let expanded = inspector.expandedCandidateIds.contains(candidate.actionId)
    let scoreInt = Int(round(candidate.totalScore))
    let fraction = CGFloat(max(0.03, min(1.0, candidate.totalScore / 100.0)))

    return Button {
      inspector.toggleCandidateExpanded(candidate.actionId)
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Circle()
            .fill(candidate.isBlocked ? theme.inkFaint : (isWinner ? theme.accentPrimary : theme.stampMuted))
            .frame(width: 6, height: 6)
          Text(candidate.label)
            .font(ClayMetrics.fontSettingTitle)
            .foregroundStyle(candidate.isBlocked ? theme.inkMuted : theme.inkPrimary)
            .lineLimit(1)

          if isWinner {
            Text("首选")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.onAccentText)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(theme.accentPrimary)
              )
          }

          Spacer(minLength: 4)

          if let reason = candidate.blockReason, candidate.isBlocked {
            Text(reason)
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(theme.inkMuted)
              .lineLimit(1)
          } else {
            Text("\(scoreInt) 分")
              .font(ClayMetrics.fontMonoCount)
              .foregroundStyle(isWinner ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
          }

          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(theme.inkMuted)
        }

        GeometryReader { geo in
          ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: ClayMetrics.radiusPill, style: .continuous)
              .fill(theme.controlTrackSurface)
              .frame(height: 5)
            RoundedRectangle(cornerRadius: ClayMetrics.radiusPill, style: .continuous)
              .fill(candidate.isBlocked ? theme.inkFaint : (isWinner ? theme.accentPrimary : theme.stampMuted))
              .frame(width: max(4, geo.size.width * fraction), height: 5)
          }
        }
        .frame(height: 5)

        if expanded && !candidate.factors.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(candidate.factors) { factor in
              let d = Int(round(factor.delta))
              let signStr = d >= 0 ? "+\(d)" : "\(d)"
              HStack(alignment: .top, spacing: 6) {
                Text(signStr)
                  .font(ClayMetrics.fontMonoMeta)
                  .lineLimit(1)
                  .foregroundStyle(d >= 0 ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.destructiveWarm)
                  .frame(width: 36, alignment: .trailing)
                Text("\(factor.label)：\(factor.reason)")
                  .font(ClayMetrics.fontSettingCaption)
                  .foregroundStyle(theme.inkSecondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
          .padding(.top, 2)
        }
      }
      .padding(ClayMetrics.itemPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(isWinner ? theme.activeWashSurface : theme.itemSurface)
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
  }

  private func brainPresetPill(_ preset: BrainModelProfile) -> some View {
    let isSelected = (inspector.brainProfileId == preset.id)
    return Button {
      inspector.selectBrainProfile(preset.id)
    } label: {
      Text(preset.shortLabel)
        .font(ClayMetrics.fontSegment)
        .foregroundStyle(isSelected ? theme.onAccentText : theme.inkSecondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
            .fill(isSelected ? theme.accentPrimary : theme.controlTrackSurface)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
  }

  private func sensorRow(id: String, title: String, isOn: Binding<Bool>) -> some View {
    let tel = inspector.telemetry(for: id)
    let subtitle = tel?.summary ?? (isOn.wrappedValue ? "运行中" : "已停用")
    return ClaySettingRow(title: title, subtitle: subtitle, theme: theme) {
      HStack(spacing: 6) {
        Circle()
          .fill(sensorHealthColor(tel?.health ?? (isOn.wrappedValue ? .active : .disabled)))
          .frame(width: 6, height: 6)
        ClayToggle(isOn: isOn, theme: theme)
      }
    }
  }

  private func sensorHealthColor(_ health: AdapterHealth) -> Color {
    switch health {
    case .active: return theme.accentPrimary
    case .standby: return theme.stampMuted
    case .degraded: return theme.destructiveWarm
    case .disabled: return theme.inkFaint
    }
  }

  private func traceCard(_ trace: CausalTraceRecord) -> some View {
    let expanded = inspector.expandedTraceIds.contains(trace.id)
    return Button {
      inspector.toggleTraceExpanded(trace.id)
    } label: {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 6) {
          Text(trace.category.label)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(traceForeground(trace.category))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
              RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                .fill(traceBackground(trace.category))
            )
          Text(trace.source)
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkSecondary)
            .lineLimit(1)
          Spacer(minLength: 4)
          Text(Self.timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(trace.timestampMs) / 1000.0)))
            .font(ClayMetrics.fontMonoMeta)
            .foregroundStyle(theme.inkMuted)
          if !trace.steps.isEmpty {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 9.5, weight: .semibold))
              .foregroundStyle(theme.inkMuted)
          }
        }

        Text(trace.headline)
          .font(ClayMetrics.fontSettingTitle)
          .foregroundStyle(theme.inkPrimary)
          .fixedSize(horizontal: false, vertical: true)

        if !trace.humanSummary.isEmpty {
          Text(trace.humanSummary)
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        if expanded && !trace.steps.isEmpty {
          VStack(alignment: .leading, spacing: 5) {
            ForEach(trace.steps) { step in
              VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                  Text(step.stage)
                    .font(ClayMetrics.fontTag)
                    .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
                  Text(step.headline)
                    .font(ClayMetrics.fontSettingCaption)
                    .foregroundStyle(theme.inkPrimary)
                    .lineLimit(2)
                }
                if !step.detail.isEmpty {
                  Text(step.detail)
                    .font(ClayMetrics.fontSettingCaption)
                    .foregroundStyle(theme.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
                }
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 5)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(theme.controlTrackSurface)
              )
            }
            Text("traceId: \(trace.traceId)")
              .font(ClayMetrics.fontMonoMeta)
              .foregroundStyle(theme.inkFaint)
          }
          .padding(.top, 3)
        }
      }
      .padding(ClayMetrics.itemPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(theme.itemSurface)
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
  }

  private func traceForeground(_ cat: CausalTraceCategory) -> Color {
    switch cat {
    case .blocked: return theme.destructiveWarm
    case .decision, .spatial, .interaction: return theme.isDark ? theme.accentPrimary : theme.inkPrimary
    default: return theme.inkSecondary
    }
  }

  private func traceBackground(_ cat: CausalTraceCategory) -> Color {
    switch cat {
    case .blocked: return theme.destructiveWarm.opacity(0.14)
    case .decision, .spatial, .interaction: return theme.activeWashSurface
    default: return theme.controlTrackSurface
    }
  }

  private func stateButton(_ option: PetStateOption) -> some View {
    let isCurrent = inspector.currentIntent == option.id
    return Button {
      inspector.triggerState(option.id)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(option.label)
          .font(ClayMetrics.fontSettingTitle)
          .foregroundStyle(isCurrent ? theme.onAccentText : theme.inkPrimary)
          .lineLimit(1)
        Text(option.detail)
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(isCurrent ? theme.onAccentText.opacity(0.82) : theme.inkMuted)
          .lineLimit(1)
      }
      .padding(.horizontal, ClayMetrics.itemPadding)
      .padding(.vertical, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(isCurrent ? theme.accentPrimary : theme.controlTrackSurface)
      )
    }
    .buttonStyle(.clayPlain)
    .frame(maxWidth: .infinity)
    .focusEffectDisabled()
  }
}
