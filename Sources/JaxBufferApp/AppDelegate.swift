import Cocoa
import PetCore
import PetScenarios
import SettingsDomain

@MainActor
private final class _MenuActionBox: NSObject {
  let handler: @MainActor () -> Void
  init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
  private var runtime: AppRuntimeBootstrap!
  private var windowController: BufferWindowController!
  private var danceAvailability = BasicDanceCatalog.Availability()
  private var statusItem: NSStatusItem?
  private var spaceObserver: NSObjectProtocol?
  private lazy var quickMenuPanel = NaiwaQuickMenuPanel()

  // Movement intentionally excludes transient bubbles, preview windows and effects.
  var ownWindowFrames: [NSRect] { DesktopWindowGeometry.ownWindowFrames }

  var hostObstacleRects: [NSRect] {
    var rects = quickMenuPanel.visiblePanelFrames
    if let hub = windowController?.panel, hub.isVisible && !hub.isMiniaturized { rects.append(hub.frame) }
    return rects
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    let args = CommandLine.arguments
    let diagnostic = args.contains { $0.hasPrefix("--diag-") }
    NSApp.setActivationPolicy(diagnostic ? .accessory : .regular)
    if !diagnostic {
      if let dockIcon = Self.loadAppDockIcon() {
        NSApp.applicationIconImage = dockIcon
      }
      setupMainMenu()
    }
    runtime = AppRuntimeBootstrap(forDiagnostics: diagnostic)
    windowController = BufferWindowController(
      settingsStore: runtime.settingsStore,
      themeController: runtime.themeController,
      kernel: runtime.kernel,
      floatingStage: runtime.floatingStage,
      autonomyController: runtime.autonomyController,
      capabilityRegistry: runtime.capabilityRegistry
    )
    windowController.panel.level = WindowLayerRole.mainHub.level
    runtime.autonomyController.hostObstacleRects = { [weak self] in self?.hostObstacleRects ?? [] }
    quickMenuPanel.ownWindowFramesProvider = { [weak self] in self?.ownWindowFrames ?? [] }
    runtime.capabilityContext.onExpandMainWindowToRoute = { [weak self] route in
      guard let self else { return }
      self.windowController.selectInspectorTab(route)
      self.windowController.show(on: self.windowController.screenAtMouse())
    }
    runtime.capabilityContext.onRequestCanvasSize = { [weak self] targetSize in
      self?.windowController.applyCanvasExpansion(targetSize: targetSize)
    }
    runtime.capabilityContext.hostWindowProvider = { [weak self] in self?.windowController.panel }
    runtime.autonomyController.onOpenInspectorRequested = { [weak self] in
      guard let self else { return }
      self.windowController.show(on: self.windowController.screenAtMouse())
    }
    runtime.floatingStage.onContextMenu = { [weak self] event, view in
      self?.showPetContextMenu(event: event, in: view)
    }
    runtime.capabilityContext.workbenchFrame = { [weak self] route in
      guard let self, self.windowController.panel.isVisible, self.windowController.activeRoute == route else { return nil }
      return self.windowController.panel.frame
    }
    runtime.capabilityContext.quickSurfaceDestination = { [weak self] in self?.quickMenuPanel.destination(for: $0) }
    runtime.onThemeApplied = { [weak self] in self?.windowController.applyTheme($0) }
    runtime.onScreenParametersRescue = { [weak self] in self?.windowController.rescueOffScreenIfNeeded() }
    runtime.hotKeyCenter.onHotKeyPressed = { [weak self] in self?.toggleMainWindow() }
    runtime.start()

    if diagnostic {
      runDiagnostic(args)
      return
    }
    DesktopPointerRouting.shared.install()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    statusItem = item
    if let button = item.button {
      let flagIcon = Self.loadMenuBarBrandIcon()
      flagIcon.accessibilityDescription = "成年奶蛙"
      button.image = flagIcon
      button.imageScaling = .scaleProportionallyDown
      button.toolTip = "Jax Buffer · 成年奶蛙"
      button.target = self
      button.action = #selector(handleStatusClick)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        DesktopPointerRouting.shared.release(.spaceChanged)
        self.runtime.floatingStage.reassertActiveSpace()
        if self.windowController.panel.isVisible {
          self.windowController.panel.reassertActiveSpaceBehavior()
        }
        self.windowController.refreshCanvasWindowVisibility()
      }
    }

    // Clean desktop-first startup: mount Adult Naiwa directly on desktop without auto-popping panels.
    let targetScreen = windowController.screenAtMouse()
    runtime.floatingStage.setActive(true, preferredScreen: targetScreen)
    let idle = Notification.Name("JaxBuffer.prewarmQuickMenu")
    NotificationCenter.default.addObserver(self, selector: #selector(prewarmQuickMenu(_:)), name: idle, object: self)
    NotificationQueue.default.enqueue(Notification(name: idle, object: self), postingStyle: .whenIdle)
  }

  public func applicationDidBecomeActive(_ notification: Notification) {
    runtime?.capabilityRegistry.dispatchLifecycle(.foreground)
  }

  public func applicationDidResignActive(_ notification: Notification) {
    runtime?.capabilityRegistry.dispatchLifecycle(.background)
  }

  public func applicationWillHide(_ notification: Notification) {
    DesktopPointerRouting.shared.release(.hide)
  }

  public func applicationDidHide(_ notification: Notification) {
    windowController?.refreshCanvasWindowVisibility()
  }

  public func applicationDidUnhide(_ notification: Notification) {
    windowController?.refreshCanvasWindowVisibility()
  }

  public func applicationWillTerminate(_ notification: Notification) {
    DesktopPointerRouting.shared.uninstall()
    if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    runtime?.floatingStage.setActive(false)
    ClaySnackTossController.shared.cancel()
    CrossWindowLeapController.shared.teardown()
    NativeAudioPlayer.shared.stopAll()
    runtime?.stop()
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !runtime.floatingStage.isActive {
      runtime.floatingStage.setActive(true, preferredScreen: windowController.screenAtMouse())
    }
    windowController.show()
    return true
  }

  @objc private func toggleDesktopPet() {
    let next = !runtime.floatingStage.isActive
    runtime.floatingStage.setActive(next, preferredScreen: windowController.screenAtMouse())
  }

  @objc private func relocatePetToClearSpot() {
    let first = windowController.screenAtMouse()
    let frames = [first?.visibleFrame].compactMap { $0 } + NSScreen.screens.filter { $0 !== first }.map(\.visibleFrame)
    if !runtime.autonomyController.relocatePetToClearSpot(in: frames) { NSSound.beep() }
  }

  @objc private func toggleMainWindow() {
    let screen = windowController.screenAtMouse()
    if windowController.isVisibleOnCurrentSpaceAndScreen(screen) {
      windowController.hide()
    } else {
      windowController.show(on: screen)
    }
  }

  @objc private func toggleAudioFromMenu() {
    runtime.settingsStore.update { $0.petPresentation.audioEnabled.toggle() }
  }

  @objc private func toggleDeveloperModeFromMenu() {
    let next = !runtime.settingsStore.settings.general.developerDebugMode
    runtime.settingsStore.update { $0.general.developerDebugMode = next }
  }

  @objc private func openStudioFromMenu() {
    windowController.openDeveloperTab("studio", on: windowController.screenAtMouse())
  }

  @objc private func openWhiteboxFromMenu() {
    windowController.openDeveloperTab("whitebox", on: windowController.screenAtMouse())
  }

  @objc private func menuSelectModeSilent() { runtime.autonomyController.updateCompanionMode(.silent) }
  @objc private func menuSelectModeLow() { runtime.autonomyController.updateCompanionMode(.low) }
  @objc private func menuSelectModeBalanced() { runtime.autonomyController.updateCompanionMode(.balanced) }

  @objc private func playPerformance(_ sender: NSMenuItem) {
    guard let intent = sender.representedObject as? String else { return }
    runtime.playMenuPerformance(intent, source: "菜单栏")
  }

  @objc private func menuTriggerHipDance() {
    if !runtime.floatingStage.isActive {
      runtime.floatingStage.setActive(true)
    }
    runtime.autonomyController.triggerManualState("dance.hip", source: "菜单栏", holdSeconds: 10)
  }

  @objc private func menuTriggerStrutWalk() {
    if !runtime.floatingStage.isActive {
      runtime.floatingStage.setActive(true)
    }
    runtime.autonomyController.triggerManualState("walk.strut", source: "菜单栏", holdSeconds: 12)
  }

  public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    buildCompanionMenu(includeQuit: false)
  }

  private func setupMainMenu() {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu()
    let openItem = appMenu.addItem(withTitle: "打开奶蛙伴侣…", action: #selector(openCompanionFromMenu), keyEquivalent: ",")
    openItem.target = self
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "隐藏 Jax Buffer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "退出 Jax Buffer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "编辑")
    editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    NSApp.mainMenu = mainMenu
  }

  @objc private func openCompanionFromMenu() {
    windowController.show(on: windowController.screenAtMouse())
  }

  private static func loadAppDockIcon() -> NSImage? {
    if let url = AssetRootLocator.shared?.appIcon, let img = NSImage(contentsOf: url) {
      return img
    }
    if let url = AssetRootLocator.shared?.brand, let img = NSImage(contentsOf: url) {
      return img
    }
    return renderProgrammaticBrandFlagIcon(size: NSSize(width: 512, height: 512))
  }

  private static func loadMenuBarBrandIcon() -> NSImage {
    let targetSize = NSSize(width: 18, height: 18)
    let source = (AssetRootLocator.shared?.menuBar).flatMap { NSImage(contentsOf: $0) }
    let img = NSImage(size: targetSize, flipped: false) { rect in
      NSGraphicsContext.current?.imageInterpolation = .high
      if let source {
        source.draw(in: rect.insetBy(dx: 0.5, dy: 0.5), from: .zero, operation: .sourceOver, fraction: 1.0)
      } else {
        Self.drawBrandFlagVector(in: rect.insetBy(dx: 0.5, dy: 0.5))
      }
      return true
    }
    img.isTemplate = false
    return img
  }

  private static func renderProgrammaticBrandFlagIcon(size: NSSize) -> NSImage {
    let img = NSImage(size: size, flipped: false) { rect in
      Self.drawBrandFlagVector(in: rect.insetBy(dx: size.width * 0.08, dy: size.height * 0.08))
      return true
    }
    img.isTemplate = false
    return img
  }

  private static func drawBrandFlagVector(in rect: NSRect) {
    let radius = min(rect.width, rect.height) * 0.24
    let bg = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    NSColor(calibratedRed: 0.96, green: 0.85, blue: 0.28, alpha: 1.0).setFill()
    bg.fill()
    let irisSize = min(rect.width, rect.height) * 0.56
    let irisRect = NSRect(x: rect.midX - irisSize / 2, y: rect.midY - irisSize / 2, width: irisSize, height: irisSize)
    NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.44, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: irisRect).fill()
    let pupilSize = min(rect.width, rect.height) * 0.30
    let pupilRect = NSRect(x: rect.midX - pupilSize / 2, y: rect.midY - pupilSize / 2, width: pupilSize, height: pupilSize)
    NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: pupilRect).fill()
  }

  @objc private func openPluginRouteFromMenu(_ sender: NSMenuItem) {
    guard let route = sender.representedObject as? String else { return }
    runtime.capabilityContext.onExpandMainWindowToRoute?(route)
  }

  @objc private func runPluginQuickActionFromMenu(_ sender: NSMenuItem) {
    if let box = sender.representedObject as? _MenuActionBox {
      box.handler()
    }
  }

  private func buildCompanionMenu(includeQuit: Bool) -> NSMenu {
    let menu = NSMenu()
    menu.appearance = runtime.themeController.nsAppearance

    let emotion = runtime.autonomyController.affectState.emotion.label
    let header = NSMenuItem(title: "成年奶蛙 · \(emotion)", action: nil, keyEquivalent: "")
    header.isEnabled = false
    menu.addItem(header)
    menu.addItem(.separator())

    let screen = windowController.screenAtMouse()
    let windowTitle = windowController.isVisibleOnCurrentSpaceAndScreen(screen) ? "收起奶蛙伴侣" : "打开奶蛙伴侣"
    let windowItem = menu.addItem(withTitle: windowTitle, action: #selector(toggleMainWindow), keyEquivalent: "")
    windowItem.target = self

    let petTitle = runtime.floatingStage.isActive ? "隐藏桌面奶蛙" : "显示桌面奶蛙"
    let petItem = menu.addItem(withTitle: petTitle, action: #selector(toggleDesktopPet), keyEquivalent: "")
    petItem.target = self
    menu.addItem(withTitle: "将奶蛙移回空位", action: #selector(relocatePetToClearSpot), keyEquivalent: "").target = self
    // Protocol-driven active capability shortcuts (zero module hardcoding!)
    let activeSurfaces = runtime.capabilityRegistry.allActiveQuickSurfaces()
    for surface in activeSurfaces {
      if let route = surface.primaryRouteId {
        let item = menu.addItem(
          withTitle: "\(surface.title) · \(surface.statusLine)",
          action: #selector(openPluginRouteFromMenu(_:)),
          keyEquivalent: ""
        )
        item.target = self
        item.representedObject = route
      }
      if let primaryQuick = surface.quickActions.first(where: { $0.isPrimary && surface.moduleId == CapabilityDockPresentation.pinnedActionModule }) {
        let qaItem = menu.addItem(
          withTitle: "粘贴剪贴板到充能",
          action: #selector(runPluginQuickActionFromMenu(_:)),
          keyEquivalent: ""
        )
        qaItem.target = self
        qaItem.representedObject = _MenuActionBox(primaryQuick.action)
      }
    }
    menu.addItem(.separator())

    let available = danceAvailability.performances(in: runtime.kernel.packRegistry,
      formId: runtime.kernel.stateStore.profile.activeFormId)
    let dances = NSMenu()
    for (intent, title) in BasicDanceCatalog.orderedDances where available.contains(intent) {
      let item = dances.addItem(withTitle: title, action: #selector(playPerformance(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = intent
    }
    if !dances.items.isEmpty {
      menu.addItem(withTitle: "点一支舞", action: nil, keyEquivalent: "").submenu = dances
    }
    if available.contains(BasicDanceCatalog.water) {
      let title = runtime.waterPerformanceMenuTitle
      let item = menu.addItem(withTitle: title, action: #selector(playPerformance(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = BasicDanceCatalog.water
    }
    let hipDanceItem = menu.addItem(withTitle: "跳段左右顶胯舞", action: #selector(menuTriggerHipDance), keyEquivalent: "")
    hipDanceItem.target = self
    let strutWalkItem = menu.addItem(withTitle: "去臭屁拽步巡街", action: #selector(menuTriggerStrutWalk), keyEquivalent: "")
    strutWalkItem.target = self
    menu.addItem(.separator())

    let modeRoot = NSMenuItem(title: "陪伴模式", action: nil, keyEquivalent: "")
    let modeSub = NSMenu()
    modeSub.appearance = runtime.themeController.nsAppearance
    let activeLevel = runtime.autonomyController.initiativeLevel
    let modeEntries: [(String, Selector, Bool)] = [
      ("打盹（安静）", #selector(menuSelectModeSilent), activeLevel == .silent),
      ("偷瞄（克制）", #selector(menuSelectModeLow), activeLevel == .low),
      ("搭话（主动）", #selector(menuSelectModeBalanced), activeLevel == .balanced || activeLevel == .custom),
    ]
    for (title, sel, isActive) in modeEntries {
      let item = modeSub.addItem(withTitle: title, action: sel, keyEquivalent: "")
      item.target = self
      item.state = isActive ? .on : .off
    }
    modeRoot.submenu = modeSub
    menu.addItem(modeRoot)

    let audioItem = menu.addItem(withTitle: "桌面音效", action: #selector(toggleAudioFromMenu), keyEquivalent: "")
    audioItem.target = self
    audioItem.state = runtime.settingsStore.settings.petPresentation.audioEnabled ? .on : .off
    menu.addItem(.separator())

    let devEnabled = runtime.settingsStore.settings.general.developerDebugMode
    let devItem = menu.addItem(withTitle: "开发者调试模式", action: #selector(toggleDeveloperModeFromMenu), keyEquivalent: "")
    devItem.target = self
    devItem.state = devEnabled ? .on : .off
    if devEnabled {
      let studioItem = menu.addItem(withTitle: "打开动作演播室", action: #selector(openStudioFromMenu), keyEquivalent: "")
      studioItem.target = self
      let whiteboxItem = menu.addItem(withTitle: "打开白盒观测", action: #selector(openWhiteboxFromMenu), keyEquivalent: "")
      whiteboxItem.target = self
    }

    if includeQuit {
      menu.addItem(.separator())
      let quitItem = menu.addItem(withTitle: "退出 Jax Buffer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      quitItem.target = NSApp
    }

    return menu
  }

  @objc private func handleStatusClick() {
    guard let button = statusItem?.button else { return }
    let menu = buildCompanionMenu(includeQuit: true)
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
  }

  private func showPetContextMenu(event: NSEvent, in view: NSView) {
    // Persistent Quick Card: right-clicking Naiwa while already open cleanly toggles it closed (saving state)!
    if quickMenuPanel.isVisible {
      quickMenuPanel.dismiss()
      return
    }
    let petFrame = runtime.floatingStage.primaryActorScreenFrame
      ?? view.window?.frame
      ?? NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 196, height: 196))

    let (snapshot, actions) = quickMenuContent()
    quickMenuPanel.petScreenFrameProvider = { [weak self] in self?.runtime.floatingStage.primaryActorScreenFrame }
    quickMenuPanel.present(snapshot: snapshot, theme: runtime.themeController, anchorPetFrame: petFrame,
                           actions: actions, animated: true, preservePersistedState: true)
  }

  @objc private func prewarmQuickMenu(_ notification: Notification) {
    guard !quickMenuPanel.isVisible, quickMenuPanel.viewModel == nil else { return }
    let (snapshot, actions) = quickMenuContent()
    quickMenuPanel.prewarm(snapshot: snapshot, theme: runtime.themeController, actions: actions)
  }

  private func quickMenuContent() -> (NaiwaQuickMenuSnapshot, NaiwaQuickMenuActions) {
    let autonomy = runtime.autonomyController
    let affect = autonomy.affectState
    let available = danceAvailability.performances(
      in: runtime.kernel.packRegistry,
      formId: runtime.kernel.stateStore.profile.activeFormId
    )
    let playableDances = BasicDanceCatalog.orderedDances
      .filter { available.contains($0.0) }
      .map { NaiwaQuickPerformanceOption(id: $0.0, title: $0.1) }
    let playableExpansionPoses = NaiwaExpansionPoseCatalog.playableOptions(
      in: runtime.kernel.packRegistry,
      formId: runtime.kernel.stateStore.profile.activeFormId
    )
    let craving = autonomy.activeCravingSnapshot()
    let hasPluginDot = runtime.capabilityRegistry.allActiveQuickSurfaces().contains(where: \.hasHighlightDot)

    let snapshot = NaiwaQuickMenuSnapshot(
      emotionLabel: affect.emotion.label,
      innerMonologue: affect.innerMonologue,
      isPerchedOnWindow: autonomy.activeSpatialMode == .windowTopEdge,
      initiativeLevel: autonomy.initiativeLevel,
      feedingEnabled: autonomy.isFeedingEnabled,
      audioEnabled: runtime.settingsStore.settings.petPresentation.audioEnabled,
      isDark: runtime.themeController.activeTheme.appearanceMode == .dark,
      showsAIChatInput: runtime.isCommandInputReady,
      isPlayingMusicDance: autonomy.isPlayingMusicDance,
      activeCravingSnack: craving?.snack,
      activeCravingLine: craving?.line,
      playableDances: playableDances,
      playableExpansionPoses: playableExpansionPoses,
      hasWaterPerformance: available.contains(BasicDanceCatalog.water),
      hasPluginHighlightDot: hasPluginDot,
      initialLens: .interact
    )

    let actions = NaiwaQuickMenuActions(
      onSendQuickChat: { [weak self] message in
        guard let self else { return }
        Task { @MainActor in
          _ = await self.runtime.autonomyController.sendChatMessageToNaiwa(message)
        }
      },
      onFeedSnack: { [weak self] snack in
        self?.runtime.autonomyController.feedSnack(snack, source: "随手卡片", launchScreenPoint: NSEvent.mouseLocation)
      },
      onJumpNearMouse: { [weak self] in
        self?.runtime.autonomyController.triggerJumpNearMouseWithCountdown(source: "随手卡片")
      },
      onToggleWindowPerch: { [weak self] in
        self?.petMenuToggleWindowPerch()
      },
      onSelectCompanionMode: { [weak self] level in
        self?.runtime.autonomyController.updateCompanionMode(level)
      },
      onToggleAudio: { [weak self] in
        guard let self else { return }
        self.runtime.settingsStore.update { $0.petPresentation.audioEnabled.toggle() }
      },
      onOpenCompanionWindow: { [weak self] in
        guard let self else { return }
        self.windowController.showLastWorkspace(on: self.windowController.screenAtMouse())
      },
      onHidePet: { [weak self] in
        self?.toggleDesktopPet()
      },
      onDismiss: { [weak self] in
        self?.quickMenuPanel.dismiss()
      },
      onTriggerPerformance: { [weak self] intent in
        guard let self else { return }
        self.runtime.playMenuPerformance(intent, source: "随手整活")
      },
      onTriggerRandomPerformance: { [weak self] in
        guard let self else { return }
        if !self.runtime.floatingStage.isActive { self.runtime.floatingStage.setActive(true) }
        self.runtime.autonomyController.triggerRandomPerformance(source: "随手随机整活")
      },
      onStopPerformance: { [weak self] in
        self?.runtime.autonomyController.stopActivePerformance(source: "随手卡片收舞")
      },
      onTogglePluginModule: { [weak self] moduleId, enabled in
        self?.runtime.capabilityRegistry.setModuleEnabled(moduleId, enabled: enabled)
      },
      onOpenPluginRoute: { [weak self] route in
        self?.runtime.capabilityContext.onExpandMainWindowToRoute?(route)
      },
      pluginSurfacesProvider: { [weak self] in
        self?.runtime.capabilityRegistry.allActiveQuickSurfaces() ?? []
      },
      pluginToggleItemsProvider: { [weak self] in
        guard let self else { return [] }
        return self.runtime.capabilityRegistry.modules.map { mod in
          let enabled = self.runtime.capabilityRegistry.isEnabled(mod.descriptor.id)
          let sub = enabled ? (mod.homeSummaryBadge() ?? mod.descriptor.tagline) : (mod.disabledDataHint() ?? mod.descriptor.tagline)
          return NaiwaQuickPluginToggleItem(
            id: mod.descriptor.id,
            title: mod.descriptor.displayName,
            subtitle: sub,
            isEnabled: enabled
          )
        }
      },
      pluginFlyoutViewProvider: { [weak self] moduleId, dismissAll, onInteract in
        self?.runtime.capabilityRegistry.makeQuickFlyoutView(
          forModule: moduleId,
          onDismissAll: dismissAll,
          onInteract: onInteract
        )
      },
      isAIChatReadyProvider: { [weak self] in
        self?.runtime.isCommandInputReady ?? false
      },
      workspacePrefsProvider: { [weak self] in
        guard let self else { return .init() }
        let s = self.runtime.settingsStore.settings
        let themeOptions = self.runtime.themeController.availableThemes.map {
          NaiwaQuickWorkspacePrefsSnapshot.ThemeOption(
            id: $0.themeId,
            title: $0.displayName,
            isDark: $0.appearanceMode == .dark
          )
        }
        return NaiwaQuickWorkspacePrefsSnapshot(
          selectedThemeId: self.runtime.themeController.activeTheme.themeId,
          availableThemes: themeOptions,
          petScale: s.petPresentation.petScale,
          focusProtectionEnabled: s.petPolicy.suppressAutonomousWhileFocused,
          audioEnabled: s.petPresentation.audioEnabled,
          audioVolume: s.petPresentation.audioVolume,
          developerDebugMode: s.general.developerDebugMode
        )
      },
      onSelectTheme: { [weak self] themeId in
        self?.runtime.settingsStore.update { $0.petPresentation.selectedThemeId = themeId }
      },
      onSelectPetScale: { [weak self] scale in
        self?.runtime.settingsStore.update { $0.petPresentation.petScale = scale }
      },
      onToggleFocusProtection: { [weak self] enabled in
        self?.runtime.settingsStore.update { $0.petPolicy.suppressAutonomousWhileFocused = enabled }
      },
      onSetAudioVolume: { [weak self] vol in
        self?.runtime.settingsStore.update { $0.petPresentation.audioVolume = vol }
      },
      onOpenWorkspaceTab: { [weak self] tabId in
        guard let self else { return }
        self.windowController.selectInspectorTab(tabId)
        self.windowController.show(on: self.windowController.screenAtMouse())
      }
    )

    return (snapshot, actions)
  }

  private func petMenuToggleWindowPerch() {
    if runtime.autonomyController.activeSpatialMode == .windowTopEdge {
      runtime.autonomyController.swapSpatialMode(.freeDesktop)
    } else {
      runtime.autonomyController.triggerPerchOnCurrentWindowNow()
    }
  }

  private var capabilityDiagnostics: CapabilityDiagnostics {
    CapabilityDiagnostics(runtime: runtime, windowController: windowController, quickMenuPanel: quickMenuPanel)
  }

  private func runDiagnostic(_ args: [String]) {
    guard let i = args.firstIndex(where: { $0.hasPrefix("--diag-") }) else { return }
    switch args[i] {
    case "--diag-performances":
      Task { await checkPerformances() }
    case "--diag-water":
      runtime.floatingStage.setActive(true)
      Task { await capabilityDiagnostics.checkWaterReminder() }
    case "--diag-auto-leap":
      runLeapDiagnostic()
    case "--diag-l1-physics":
      capabilityDiagnostics.runAutomatedL1PhysicsDiagnostics()
    case "--diag-scene3-policy":
      capabilityDiagnostics.runAutomatedScene3DualTrackAndPolicyDiagnostics()
    case "--diag-scene4-progression":
      capabilityDiagnostics.runAutomatedScene4ProgressionAndAttachmentDiagnostics()
    case "--diag-scene5-buffer":
      capabilityDiagnostics.runLifecycleDiagnostics()
    case "--diag-ui-snapshots":
      guard args.indices.contains(i + 1) else { exit(2) }
      let dest = URL(fileURLWithPath: args[i + 1], isDirectory: true)
      Task { await capabilityDiagnostics.captureThemes(in: dest) }
    default:
      print("Unknown diagnostic argument:", args[i])
      exit(2)
    }
  }

  /// NativeAudioPlayer selects diagnosticHighRateSampling for --diag-performances.
  /// The backend publishes device positions every 20 ms without extrapolating.
  /// A faster main-actor poll must never turn the same reading into new samples.
  struct PerformanceDrift {
    let fps: Double
    private(set) var lastFrame = 0
    private(set) var errors: [TimeInterval] = []
    private var lastAudioTime: TimeInterval = 0
    private var lastSequence: UInt64?

    mutating func record(sample: AudioClockSnapshot, committedFrame: Int) -> Bool {
      guard sample.isActuallyPlaying, lastSequence.map({ sample.sampleSequence > $0 }) ?? true else { return true }
      let position = sample.sampledAudioTime
      guard position.isFinite, position >= lastAudioTime, committedFrame >= lastFrame else { return false }
      lastSequence = sample.sampleSequence
      lastFrame = committedFrame
      lastAudioTime = position
      errors.append(abs(position - Double(committedFrame) / fps))
      return true
    }

    init(fps: Double) { self.fps = fps }

    func percentile95() -> TimeInterval? {
      guard !errors.isEmpty else { return nil }
      return errors.sorted()[errors.count * 95 / 100]
    }

    mutating func record(audioTime: TimeInterval, committedFrame: Int) -> Bool {
      guard audioTime.isFinite, audioTime >= lastAudioTime, committedFrame >= lastFrame else { return false }
      lastFrame = committedFrame
      if audioTime > lastAudioTime {
        lastAudioTime = audioTime
        errors.append(abs(audioTime - Double(committedFrame) / fps))
      }
      return true
    }
  }

  /// Exercise the shipped music clock and menu without audible output or writing user settings.
  private func checkPerformances() async {
    runtime.floatingStage.setActive(true)
    let menu = buildCompanionMenu(includeQuit: false)
    guard let view = runtime.floatingStage.primaryActorPanel?.petView,
          let dances = menu.item(withTitle: "点一支舞")?.submenu, dances.items.count == 7 else { exit(2) }
    for item in dances.items {
      playPerformance(item)
      let start = CACurrentMediaTime()
      let initial = view.playbackTelemetry
      guard initial.intentId == item.representedObject as? String, initial.fps == 60,
            runtime.floatingStage.currentStageTickHzForTesting == 60 else { exit(3) }
      let duration = Double(initial.frameCount) / initial.fps
      var drift = PerformanceDrift(fps: initial.fps)
      while view.playbackTelemetry.intentId == initial.intentId {
        guard CACurrentMediaTime() - start < duration + 1.5 else { exit(4) }
        if let sample = view.playback.danceAudioSnapshot, let frame = view.committedBodyFrame {
          guard drift.record(sample: sample, committedFrame: frame) else { exit(5) }
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
      let count = drift.errors.count
      guard count > Int(duration * 20), drift.lastFrame > initial.frameCount - 10,
            view.playback.danceAudioSnapshot == nil, let p95 = drift.percentile95() else {
        print("FAIL", initial.intentId, "independent audio samples", count, "last sampled frame", drift.lastFrame)
        exit(6)
      }
      let passed = p95 > 0 && p95 < 0.05
      print(passed ? "PASS" : "FAIL", initial.intentId, initial.frameCount, "samples", count,
            "observed Hz", Double(count) / duration, "p95 milliseconds", p95 * 1000,
            "max milliseconds", (drift.errors.max() ?? 0) * 1000)
      guard passed else { exit(7) }
      try? await Task.sleep(for: .milliseconds(350))
    }
    await capabilityDiagnostics.checkWaterReminder()
  }

  /// Exercise the real WindowServer panel twice with an in-memory calibration mark.
  private func runLeapDiagnostic() {
    TransitionDiagnostics.shared.resetForNewRun()
    let mark = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
      NSColor.labelColor.setFill()
      rect.insetBy(dx: 2, dy: 2).fill()
      return true
    }
    let stage = runtime.floatingStage
    let target = stage.computeLandingTarget(nearWindowFrame: windowController.panel.frame)
    let start = NSPoint(x: windowController.panel.frame.midX, y: windowController.panel.frame.midY)
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
      print("[DIAG-AUTO-LEAP] FAIL timed out")
      exit(1)
    }
    Task { @MainActor in
      let actor = stage.acquirePrimaryPanelForSingleWindowLeap()
      let panelNumber = actor.windowNumber
      for _ in 0..<2 {
        let countBefore = actor.petView.flightDrawCount
        var events: [String] = []
        let completed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
          CrossWindowLeapController.shared.playSingleWindowLeap(
            actorPanel: actor, fromScreenCenter: start, startHeight: target.petRenderedHeight,
            toLandingTarget: target, packRegistry: runtime.kernel.packRegistry, calibrationImage: mark,
            onActorTakeoffCommitted: { events.append("commit") },
            onTakeoff: { events.append("launch") }, onLandingImpact: { events.append("land") },
            onActorSettledInPlace: { image in
              stage.settleInPlaceAfterSingleWindowLeap(restingImage: image, settledOrigin: target.panelOrigin,
                                                       restingAssetName: "diagnostic")
              events.append("settle")
              continuation.resume(returning: true)
            },
            onCancelled: { continuation.resume(returning: false) }
          )
        }
        guard completed, events == ["commit", "launch", "land", "settle"],
              actor.petView.flightDrawCount > countBefore, actor.windowNumber == panelNumber,
              actor === stage.primaryActorPanel, actor.isVisible,
              abs(actor.frame.minX - target.panelOrigin.x) <= 1,
              abs(actor.frame.minY - target.panelOrigin.y) <= 1 else {
          print("[DIAG-AUTO-LEAP] FAIL", events)
          exit(1)
        }
      }
      print("[DIAG-AUTO-LEAP] PASS 2/2 WindowServer flights, rendered frames, one panel")
      NSApp.terminate(nil)
    }
  }
}
