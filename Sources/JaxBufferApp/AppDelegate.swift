import BufferDomain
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
    runtime.capabilityContext.onExpandMainWindowToRoute = { [weak self] route in
      guard let self else { return }
      self.windowController.selectInspectorTab(route)
      self.windowController.show(on: self.windowController.screenAtMouse())
    }
    runtime.capabilityContext.onRequestMiniGameCanvasSize = { [weak self] targetSize in
      self?.windowController.applyMiniGameCanvasExpansion(targetSize: targetSize)
    }
    runtime.capabilityContext.hostWindowProvider = { [weak self] in self?.windowController.panel }
    runtime.autonomyController.onOpenInspectorRequested = { [weak self] in
      guard let self else { return }
      self.windowController.show(on: self.windowController.screenAtMouse())
    }
    runtime.floatingStage.onContextMenu = { [weak self] event, view in
      self?.showPetContextMenu(event: event, in: view)
    }
    runtime.bufferModule.isBufferPanelOpenProvider = { [weak self] in
      guard let self else { return false }
      let mainWindowBufferOpen = self.windowController.panel.isVisible
        && self.windowController.activeInspectorTab == "buffer"
      return mainWindowBufferOpen || self.quickMenuPanel.isBufferSurfaceVisible
    }
    runtime.bufferModule.bufferOpenPanelDestinationProvider = { [weak self] in
      guard let self else { return nil }
      if let quickDest = self.quickMenuPanel.bufferDropDestinationScreenPoint {
        return quickDest
      }
      if self.windowController.panel.isVisible && self.windowController.activeInspectorTab == "buffer" {
        let wf = self.windowController.panel.frame
        return NSPoint(x: wf.midX, y: wf.maxY - 120)
      }
      return nil
    }
    runtime.onThemeApplied = { [weak self] in self?.windowController.applyTheme($0) }
    runtime.onScreenParametersRescue = { [weak self] in self?.windowController.rescueOffScreenIfNeeded() }
    runtime.hotKeyCenter.onHotKeyPressed = { [weak self] in self?.toggleMainWindow() }
    runtime.start()

    if diagnostic {
      runDiagnostic(args)
      return
    }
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
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.runtime.floatingStage.reassertActiveSpace()
        if self.windowController.panel.isVisible {
          self.windowController.panel.reassertActiveSpaceBehavior()
        }
        self.windowController.refreshMiniGameWindowVisibility()
      }
    }

    // Clean desktop-first startup: mount Adult Naiwa directly on desktop without auto-popping panels.
    let targetScreen = windowController.screenAtMouse()
    runtime.floatingStage.setActive(true, preferredScreen: targetScreen)
  }

  public func applicationDidHide(_ notification: Notification) {
    windowController?.refreshMiniGameWindowVisibility()
  }

  public func applicationDidUnhide(_ notification: Notification) {
    windowController?.refreshMiniGameWindowVisibility()
  }

  public func applicationWillTerminate(_ notification: Notification) {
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
    if !runtime.floatingStage.isActive { runtime.floatingStage.setActive(true) }
    if intent == BasicDanceCatalog.water, runtime.reminderModule.isActive {
      runtime.reminderModule.triggerRuleTestNow(id: "preset.water")
    } else {
      runtime.autonomyController.triggerManualState(
        intent,
        source: "菜单栏",
        suppressThought: false
      )
    }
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

  private static func locateAppIconResource(named filename: String) -> URL? {
    if let resRoot = Bundle.main.resourceURL {
      let direct = resRoot.appendingPathComponent(filename)
      if FileManager.default.fileExists(atPath: direct.path) { return direct }
      let inIcons = resRoot.appendingPathComponent("AppIcons/\(filename)")
      if FileManager.default.fileExists(atPath: inIcons.path) { return inIcons }
    }
    if let modRoot = Bundle.module.resourceURL {
      let inIcons = modRoot.appendingPathComponent("AppIcons/\(filename)")
      if FileManager.default.fileExists(atPath: inIcons.path) { return inIcons }
    }
    return nil
  }

  private static func loadAppDockIcon() -> NSImage? {
    if let url = locateAppIconResource(named: "AppIcon.icns"), let img = NSImage(contentsOf: url) {
      return img
    }
    if let url = locateAppIconResource(named: "brand_flag_eye.png"), let img = NSImage(contentsOf: url) {
      return img
    }
    return renderProgrammaticBrandFlagIcon(size: NSSize(width: 512, height: 512))
  }

  private static func loadMenuBarBrandIcon() -> NSImage {
    let targetSize = NSSize(width: 18, height: 18)
    let source = locateAppIconResource(named: "brand_flag_eye.png").flatMap { NSImage(contentsOf: $0) }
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
      if let primaryQuick = surface.quickActions.first(where: { $0.isPrimary && $0.id == "buffer.paste" }) {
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
      let title = runtime.reminderModule.isActive ? "体验喝水提醒" : "看看奶蛙递水"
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
    let autonomy = runtime.autonomyController
    let affect = autonomy.affectState
    let petFrame = runtime.floatingStage.primaryActorScreenFrame
      ?? view.window?.frame
      ?? NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 196, height: 196))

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
      showsAIChatInput: runtime.aiChatModule.isReadyForChat,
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
        if !self.runtime.floatingStage.isActive { self.runtime.floatingStage.setActive(true) }
        if intent == BasicDanceCatalog.water, self.runtime.reminderModule.isActive {
          self.runtime.reminderModule.triggerRuleTestNow(id: "preset.water")
        } else {
          self.runtime.autonomyController.triggerManualState(
            intent,
            source: "随手整活",
            suppressThought: false
          )
        }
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
        self?.runtime.aiChatModule.isReadyForChat ?? false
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

    quickMenuPanel.petScreenFrameProvider = { [weak self] in
      self?.runtime.floatingStage.primaryActorScreenFrame
    }
    quickMenuPanel.present(
      snapshot: snapshot,
      theme: runtime.themeController,
      anchorPetFrame: petFrame,
      actions: actions,
      animated: true,
      preservePersistedState: true
    )
  }

  private func petMenuToggleWindowPerch() {
    if runtime.autonomyController.activeSpatialMode == .windowTopEdge {
      runtime.autonomyController.swapSpatialMode(.freeDesktop)
    } else {
      runtime.autonomyController.triggerPerchOnCurrentWindowNow()
    }
  }

  private func runDiagnostic(_ args: [String]) {
    guard let i = args.firstIndex(where: { $0.hasPrefix("--diag-") }) else { return }
    switch args[i] {
    case "--diag-performances":
      Task { await checkPerformances() }
    case "--diag-water":
      runtime.floatingStage.setActive(true)
      Task { await checkWaterReminder() }
    case "--diag-auto-leap":
      runLeapDiagnostic()
    case "--diag-l1-physics":
      runAutomatedL1PhysicsDiagnostics()
    case "--diag-scene3-policy":
      runAutomatedScene3DualTrackAndPolicyDiagnostics()
    case "--diag-scene4-progression":
      runAutomatedScene4ProgressionAndAttachmentDiagnostics()
    case "--diag-scene5-buffer":
      runAutomatedScene5BufferAndLifecycleDiagnostics()
    case "--diag-ui-snapshots":
      guard args.indices.contains(i + 1) else { exit(2) }
      let dest = URL(fileURLWithPath: args[i + 1], isDirectory: true)
      Task { await captureThemes(in: dest) }
    default:
      print("Unknown diagnostic argument:", args[i])
      exit(2)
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
      var errors: [Double] = []
      var lastFrame = 0
      while view.playbackTelemetry.intentId == initial.intentId {
        guard CACurrentMediaTime() - start < duration + 1.5 else { exit(4) }
        if let time = view.danceAudioTime {
          let frame = view.playbackTelemetry.frameIndex
          guard frame >= lastFrame else { exit(5) }
          lastFrame = frame
          errors.append(abs(time - Double(frame) / initial.fps))
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
      errors.sort()
      guard errors.count > Int(duration * 20), lastFrame > initial.frameCount - 10,
            view.danceAudioTime == nil else {
        print("FAIL", initial.intentId, errors.count, lastFrame)
        exit(6)
      }
      let p95 = errors[errors.count * 95 / 100]
      print("PASS", initial.intentId, initial.frameCount, "samples", errors.count, "p95 milliseconds", p95 * 1000,
            "max milliseconds", (errors.last ?? 0) * 1000)
      guard p95 < 0.05 else { exit(7) }
      try? await Task.sleep(for: .milliseconds(350))
    }
    await checkWaterReminder()
  }

  private func checkWaterReminder() async {
    guard let view = runtime.floatingStage.primaryActorPanel?.petView else { exit(8) }
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: true)
    runtime.reminderModule.triggerRuleTestNow(id: "preset.water")
    let water = view.playbackTelemetry
    guard water.intentId == BasicDanceCatalog.water, water.fps == 60, view.danceAudioTime == nil else { exit(8) }
    let start = CACurrentMediaTime()
    let duration = Double(water.frameCount) / water.fps
    var lastFrame = -1
    while view.playbackTelemetry.intentId == BasicDanceCatalog.water {
      let frame = view.playbackTelemetry.frameIndex
      guard frame >= lastFrame, CACurrentMediaTime() - start < duration + 2,
            PetChoiceBubbleController.shared.activeCardKind == .none else { exit(9) }
      lastFrame = frame
      try? await Task.sleep(for: .milliseconds(8))
    }
    guard lastFrame >= water.frameCount - 10 else { exit(9) }
    print("PASS water playback", lastFrame, "elapsed", CACurrentMediaTime() - start)
    try? await Task.sleep(for: .milliseconds(500))
    runtime.reminderModule.advanceDelivery()
    guard PetChoiceBubbleController.shared.activeCardKind == .gentleReminder else { exit(9) }
    print("PASS water + card")
    runtime.floatingStage.setActive(false)
    runtime.stop()
    exit(0)
  }

  private func captureThemes(in directory: URL) async {
    runtime.floatingStage.setActive(true)
    runtime.autonomyController.updateObservedWorkspace(appName: "Cursor", bundleId: "com.todesktop.230313mzl4w4u92", category: .coding, isFullscreen: false)
    runtime.autonomyController.setAffectDrive(.boredom, to: 78)
    runtime.autonomyController.injectSandboxRapidPoke()
    _ = runtime.autonomyController.executeCognitionDecision(trigger: "快照自检")
    _ = await runtime.autonomyController.sendChatMessageToNaiwa("奶蛙你好可爱呀")

    // Also snapshot all 3 Quick Card lenses + expanded Mini-Game arena in diagnostics!
    let snapRegistry = runtime.capabilityRegistry
    let quickActions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: {},
      pluginSurfacesProvider: { snapRegistry.allActiveQuickSurfaces() },
      pluginToggleItemsProvider: {
        snapRegistry.modules.map { mod in
          let enabled = snapRegistry.isEnabled(mod.descriptor.id)
          return NaiwaQuickPluginToggleItem(
            id: mod.descriptor.id,
            title: mod.descriptor.displayName,
            subtitle: mod.descriptor.tagline,
            isEnabled: enabled
          )
        }
      },
      pluginFlyoutViewProvider: { moduleId, dismissAll, onInteract in
        snapRegistry.makeQuickFlyoutView(
          forModule: moduleId,
          onDismissAll: dismissAll,
          onInteract: onInteract
        )
      },
      isAIChatReadyProvider: { false },
      workspacePrefsProvider: { [weak self] in
        guard let self else { return .init() }
        let s = self.runtime.settingsStore.settings
        return NaiwaQuickWorkspacePrefsSnapshot(
          selectedThemeId: self.runtime.themeController.activeTheme.themeId,
          availableThemes: self.runtime.themeController.availableThemes.map {
            .init(id: $0.themeId, title: $0.displayName, isDark: $0.appearanceMode == .dark)
          },
          petScale: s.petPresentation.petScale,
          focusProtectionEnabled: s.petPolicy.suppressAutonomousWhileFocused,
          audioEnabled: s.petPresentation.audioEnabled,
          audioVolume: s.petPresentation.audioVolume,
          developerDebugMode: s.general.developerDebugMode
        )
      }
    )

    for (id, prefix) in [("morning_cream", "light"), ("midnight_frog", "dark")] {
      runtime.settingsStore.update {
        $0.petPresentation.selectedThemeId = id
        $0.general.developerDebugMode = false
      }
      try? await Task.sleep(for: .milliseconds(120))

      // 1. Fixed-Height Right-Click Quick Card (all 3 lenses + side-by-side Level-2 flyouts!)
      let affect = runtime.autonomyController.affectState
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: true)
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.miniGame, enabled: true)
      let seededForFlyout = BufferChargeSnapshotFixtures.seed(
        module: runtime.bufferModule,
        in: runtime.capabilityContext.modulesRootDirectory
      )
      _ = seededForFlyout
      let quickCaptures: [(NaiwaQuickMenuLens, String, Bool, NaiwaQuickFlyoutTarget?)] = [
        (.interact, "quick_card", false, nil),
        (.interact, "quick_card_mode_expanded", true, nil),
        (.perform, "quick_card_perform", false, nil),
        (.plugins, "quick_card_plugins", false, nil),
        (.plugins, "quick_card_flyout_buffer", false, .pluginModule(CapabilityModuleId.bufferCharge)),
        (.plugins, "quick_card_flyout_reminder", false, .pluginModule(CapabilityModuleId.wellnessReminder)),
        (.plugins, "quick_card_flyout_game", false, .pluginModule(CapabilityModuleId.miniGame)),
        (.plugins, "quick_card_flyout_manager", false, .pluginManager),
        (.interact, "quick_card_flyout_prefs", false, .workspaceQuickPrefs),
      ]
      for (lens, suffix, expandMode, flyout) in quickCaptures {
        let cardSnap = NaiwaQuickMenuSnapshot(
          emotionLabel: affect.emotion.label,
          innerMonologue: affect.innerMonologue,
          isPerchedOnWindow: false,
          initiativeLevel: .balanced,
          feedingEnabled: true,
          audioEnabled: true,
          isDark: (id == "midnight_frog"),
          playableExpansionPoses: NaiwaExpansionPoseCatalog.playableOptions(
            in: runtime.kernel.packRegistry,
            formId: runtime.kernel.stateStore.profile.activeFormId
          ),
          initialLens: lens,
          initiallyExpandCompanionMode: expandMode,
          initialFlyoutTarget: flyout
        )
        quickMenuPanel.present(
          snapshot: cardSnap,
          theme: runtime.themeController,
          anchorPetFrame: NSRect(x: 420, y: 400, width: 196, height: 196),
          actions: quickActions,
          animated: false,
          preservePersistedState: false
        )
        try? await Task.sleep(for: .milliseconds(160))
        guard quickMenuPanel.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_\(suffix).png")) else {
          print("[DIAG-UI] FAIL", suffix, prefix)
          exit(1)
        }
        quickMenuPanel.dismiss(forceTeardown: true)
      }
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: false)
      try? FileManager.default.removeItem(
        at: runtime.capabilityContext.modulesRootDirectory.appendingPathComponent(CapabilityModuleId.bufferCharge, isDirectory: true)
      )
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: false)
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.miniGame, enabled: false)

      // 2. Normal User Mode: 陪伴 & 偏好
      windowController.selectInspectorTab("companion")
      windowController.show(animated: false)
      try? await Task.sleep(for: .milliseconds(160))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_companion.png")) else {
        print("[DIAG-UI] FAIL companion", prefix)
        exit(1)
      }
      windowController.selectInspectorTab("settings")
      try? await Task.sleep(for: .milliseconds(140))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_settings.png")) else {
        print("[DIAG-UI] FAIL settings", prefix)
        exit(1)
      }

      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: true)
      runtime.reminderModule.snapshotExpandedRuleId = "preset.water"
      windowController.selectInspectorTab("reminder")
      try? await Task.sleep(for: .milliseconds(160))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_reminder.png")) else {
        print("[DIAG-UI] FAIL reminder", prefix)
        exit(1)
      }
      runtime.reminderModule.snapshotExpandedRuleId = nil
      runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: false)

      guard PetChoiceBubbleController.captureReminderFloatingSnapshotPNG(
        theme: runtime.themeController,
        to: directory.appendingPathComponent("\(prefix)_reminder_card.png")
      ) else {
        print("[DIAG-UI] FAIL reminder_card", prefix)
        exit(1)
      }

      guard await captureBufferSnapshots(in: directory, prefix: prefix) else {
        print("[DIAG-UI] FAIL buffer", prefix)
        runtime.stop()
        exit(1)
      }

      guard await captureMiniGameSnapshots(in: directory, prefix: prefix) else {
        print("[DIAG-UI] FAIL mini_game", prefix)
        runtime.stop()
        exit(1)
      }

      // 3. Developer Mode: 演播室 & 白盒
      runtime.settingsStore.update { $0.general.developerDebugMode = true }
      windowController.selectInspectorTab("studio")
      try? await Task.sleep(for: .milliseconds(160))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_studio.png")) else {
        print("[DIAG-UI] FAIL studio", prefix)
        exit(1)
      }
      windowController.selectInspectorTab("whitebox")
      windowController.scrollInspectorTo(nil)
      try? await Task.sleep(for: .milliseconds(140))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_whitebox.png")) else {
        print("[DIAG-UI] FAIL whitebox", prefix)
        exit(1)
      }
      windowController.scrollInspectorTo("whitebox_adapters")
      try? await Task.sleep(for: .milliseconds(160))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_whitebox_adapters.png")) else {
        print("[DIAG-UI] FAIL whitebox_adapters", prefix)
        exit(1)
      }
      windowController.scrollInspectorTo(nil)
    }
    print("[DIAG-UI] PASS")
    NSApp.terminate(nil)
  }

  private func captureBufferSnapshots(in directory: URL, prefix: String) async -> Bool {
    let id = CapabilityModuleId.bufferCharge
    let module = runtime.bufferModule
    let fixtures = runtime.capabilityContext.modulesRootDirectory
    runtime.capabilityRegistry.setModuleEnabled(id, enabled: true)
    defer {
      module.snapshotMode = nil
      runtime.capabilityRegistry.setModuleEnabled(id, enabled: false)
      try? FileManager.default.removeItem(at: fixtures.appendingPathComponent(id, isDirectory: true))
    }
    guard module.isActive, BufferChargeSnapshotFixtures.seed(module: module, in: fixtures) else { return false }

    windowController.selectInspectorTab("buffer")
    for (mode, suffix) in [(BufferChargeDashboardView.Mode.workbench, "buffer"), (.belly, "buffer_belly")] {
      module.snapshotMode = mode
      try? await Task.sleep(for: .milliseconds(160))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_\(suffix).png")) else {
        return false
      }
    }
    return true
  }

  private func captureMiniGameSnapshots(in directory: URL, prefix: String) async -> Bool {
    let id = CapabilityModuleId.miniGame
    let module = runtime.miniGameModule
    runtime.capabilityRegistry.setModuleEnabled(id, enabled: true)
    defer { runtime.capabilityRegistry.setModuleEnabled(id, enabled: false) }
    guard module.isActive else { return false }

    for (difficulty, canvasSize, seed, suffix) in [
      (CryingNaiwaDifficulty.classic, CryingNaiwaCanvasSize.standard, UInt64(419), "game"),
      (.eagleEye, .standard, 801, "game_hard"),
      (.eagleEye, .large, 801, "game_large"),
    ] {
      module.prepareSnapshot(difficulty: difficulty, canvasSize: canvasSize, seed: seed)
      windowController.selectInspectorTab("game")
      windowController.applyMiniGameCanvasExpansion(targetSize: canvasSize.preferredWindowSize, animated: false)
      try? await Task.sleep(for: .milliseconds(180))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_\(suffix).png")) else {
        windowController.applyMiniGameCanvasExpansion(targetSize: nil, animated: false)
        return false
      }
    }
    windowController.applyMiniGameCanvasExpansion(targetSize: nil, animated: false)
    return true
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

  private func runAutomatedL1PhysicsDiagnostics() {
    TransitionDiagnostics.shared.resetForNewRun()

    @MainActor final class DiagStageAdapter: StageAdapter {
      let stageId = "stage.diag.l1"
      var isActive = true
      var recordedIntents: [String] = []
      var lastIntent: String?
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) {
        if let intent = state.pose?.resolvedIntent {
          recordedIntents.append(intent)
        }
        lastIntent = state.pose?.resolvedIntent
      }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {}
    }

    let diagBuffer = BufferStore(persistence: InMemoryBufferPersistence())
    let seed = diagBuffer.createItem(text: "L1物理验证能量卡：摇晃吐回测试")
    if let id = seed?.id {
      diagBuffer.swallowItems(ids: [id])
    }

    let diagKernel = PetKernel(packRegistry: ArchitectureDiagnosticPack.makeRegistry())
    let diagBridge = BufferPetBridge(store: diagBuffer)
    let telemetry = DesktopTelemetryProducer()
    let stage = DiagStageAdapter()
    let actorFrame = NSRect(x: 1000, y: 400, width: 168, height: 168)

    telemetry.activeActorGeometryProvider = {
      ActorScreenGeometry(actorId: ActorRef.primaryPet.id, frame: actorFrame, allowsHoverGestures: true, allowsGazeTracking: true)
    }

    diagKernel.registerProducer(diagBridge)
    diagKernel.registerProducer(telemetry)
    diagKernel.addHostCommandHandler(diagBridge)
    diagKernel.registerStage(stage)
    diagKernel.registerScenario(GentlePetScenario(holdSeconds: 0.25))
    diagKernel.registerScenario(StaticStareScenario(holdSeconds: 0.25))
    diagKernel.registerScenario(HoverShakeDizzyScenario(holdSeconds: 0.25))
    diagKernel.registerScenario(PickupLiftAndShakeScenario(waitDropTimeoutSeconds: 5.0, dropRecoverySeconds: 0.15))
    diagKernel.start()
    // Only the timestamped samples below should enter the gesture recognizer.
    telemetry.setSuspended(true)

    Task { @MainActor in
      var failures: [String] = []
      var t: TimeInterval = 10.0

      // 1. Verify initial bellyCount on blackboard & 100 pointer moves produce ZERO SignalBus event storms
      let initialBelly = diagKernel.blackboard.value(for: BlackboardKey.bufferBellyCount)?.intValue ?? -1
      if initialBelly != 1 { failures.append("expected initial bellyCount=1 got \(initialBelly)") }

      for i in 0..<100 {
        let angle = Double(i) * 0.08
        let pt = NSPoint(x: 1084 + cos(angle) * 260, y: 514 + sin(angle) * 210)
        telemetry.processPointerSample(pt, now: t, isMouseDown: false)
        t += 1.0 / 30.0
      }
      if telemetry.totalBlackboardSamples < 100 {
        failures.append("expected >=100 blackboard samples got \(telemetry.totalBlackboardSamples)")
      }
      if telemetry.totalEmittedGestureSignals != 0 {
        failures.append("SignalBus storm detected! expected 0 gesture signals got \(telemetry.totalEmittedGestureSignals)")
      }

      // 2. Verify live gaze vector mapping on ContextBlackboard
      telemetry.processPointerSample(NSPoint(x: 1364, y: 650), now: t, isMouseDown: false)
      t += 1.0 / 30.0
      let rightGazeX = diagKernel.blackboard.value(for: BlackboardKey.gazeX())?.doubleValue ?? 0
      let rightGazeY = diagKernel.blackboard.value(for: BlackboardKey.gazeY())?.doubleValue ?? 0
      if rightGazeX < 0.7 || rightGazeY < 0.2 {
        failures.append("expected positive gaze right/up got (\(rightGazeX), \(rightGazeY))")
      }
      telemetry.processPointerSample(NSPoint(x: 780, y: 340), now: t, isMouseDown: false)
      t += 1.0 / 30.0
      let leftGazeX = diagKernel.blackboard.value(for: BlackboardKey.gazeX())?.doubleValue ?? 0
      if leftGazeX > -0.7 {
        failures.append("expected negative gaze left got \(leftGazeX)")
      }

      // 3. Upper-body samples should trigger the gentle gesture and its semantic pose.
      for i in 0..<48 {
        let x = 1084.0 + sin(Double(i) * 0.22) * 24.0
        let y = 528.0
        telemetry.processPointerSample(NSPoint(x: x, y: y), now: t, isMouseDown: false)
        t += 1.0 / 30.0
      }
      try? await Task.sleep(nanoseconds: 60_000_000)
      if !stage.recordedIntents.contains("reaction.shy") {
        failures.append("expected reaction.shy after gentle head pet, recorded=\(stage.recordedIntents)")
      }

      // 4. Desktop-mode pickup shake must NOT blindly spit; window-mode pickup shake MUST emit animated spit!
      diagKernel.blackboard.set(.string("desktop"), for: BlackboardKey.stageMode)
      telemetry.handleActorPickupStart(at: NSPoint(x: 1084, y: 500), now: t)
      t += 0.03
      try? await Task.sleep(nanoseconds: 50_000_000)
      let liftedNow = diagKernel.blackboard.value(for: BlackboardKey.isLifted())?.boolValue ?? false
      if !liftedNow || !stage.recordedIntents.contains("physical.lifted") {
        failures.append("expected lifted state & physical.lifted pose, lifted=\(liftedNow) intents=\(stage.recordedIntents)")
      }

      // 4a. Desktop shake -> physical.shakeFloating, belly stays 1!
      for i in 0..<12 {
        let x = (i % 2 == 0) ? 1020.0 : 1150.0
        telemetry.handleActorLiftMoved(at: NSPoint(x: x, y: 500), now: t)
        t += 0.05
      }
      let liftVx = abs(diagKernel.blackboard.value(for: BlackboardKey.dragVelocityX())?.doubleValue ?? 0)
      if liftVx < 100 {
        failures.append("expected non-zero blackboard dragVelocityX during shake, got \(liftVx)")
      }
      try? await Task.sleep(nanoseconds: 70_000_000)
      if diagBuffer.bellyItems.count != 1 || !stage.recordedIntents.contains("physical.shakeFloating") {
        failures.append("expected desktop shake to stay playful without spitting: belly=\(diagBuffer.bellyItems.count) intents=\(stage.recordedIntents)")
      }

      // 4b. Window-mode shake (after cooldown) -> HostCommand("buffer.spitOutLatest", animateTrajectory: true) -> commits spit!
      var animatedCallbackInvoked = false
      diagBridge.onAnimatedSpitOutRequested = { commit in
        animatedCallbackInvoked = true
        _ = commit()
      }
      diagKernel.blackboard.set(.string("window"), for: BlackboardKey.stageMode)
      t += 3.5
      for i in 0..<12 {
        let x = (i % 2 == 0) ? 1020.0 : 1150.0
        telemetry.handleActorLiftMoved(at: NSPoint(x: x, y: 500), now: t)
        t += 0.05
      }
      try? await Task.sleep(nanoseconds: 80_000_000)
      if !animatedCallbackInvoked || diagBuffer.bellyItems.count != 0 || diagBuffer.canvasItems.count != 1 {
        failures.append("expected window-mode shake to trigger animated spit: cb=\(animatedCallbackInvoked) belly=\(diagBuffer.bellyItems.count) canvas=\(diagBuffer.canvasItems.count)")
      }
      if !stage.recordedIntents.contains("physical.shakeSpit") {
        failures.append("expected physical.shakeSpit pose, intents=\(stage.recordedIntents)")
      }

      // Release the actor, render the drop, and restore the base pose.
      telemetry.handleActorPickupDrop(at: NSPoint(x: 1084, y: 500), now: t)
      try? await Task.sleep(nanoseconds: 60_000_000)
      let liftedAfterDrop = diagKernel.blackboard.value(for: BlackboardKey.isLifted())?.boolValue ?? true
      if liftedAfterDrop || !stage.recordedIntents.contains("physical.dropped") {
        failures.append("expected drop recovery & isLifted=false, lifted=\(liftedAfterDrop) intents=\(stage.recordedIntents)")
      }
      try? await Task.sleep(nanoseconds: 280_000_000)
      if stage.lastIntent != "idle.base" {
        failures.append("expected idle.base after drop recovery, got \(stage.lastIntent ?? "nil")")
      }

      diagKernel.stop()
      let status = failures.isEmpty ? "PASS" : "FAIL"
      let summary = "status=\(status) samples=\(telemetry.totalBlackboardSamples) signals=\(telemetry.totalEmittedGestureSignals) intents=\(stage.recordedIntents.joined(separator: ",")) bellyAfter=\(diagBuffer.bellyItems.count) canvasAfter=\(diagBuffer.canvasItems.count) failures=\(failures.joined(separator: "; "))"
      TransitionDiagnostics.shared.log("l1.diag.summary", summary)
      print("[L1-PHYSICS-DIAG] \(summary)")
      fflush(stdout)
      exit(failures.isEmpty ? 0 : 1)
    }
  }

  /// Side-effect-free automated Scene 3 runtime diagnostic (`--diag-scene3-policy`):
  /// Verifies real `AppContextProducer` + L2 `PolicyGate` focus deferral & `.silent` mode +
  /// L4 dual-track (`ambient` × `foreground`) per-channel overlay and lossless restoration.
  private func runAutomatedScene3DualTrackAndPolicyDiagnostics() {
    TransitionDiagnostics.shared.resetForNewRun()

    @MainActor final class Scene3Stage: StageAdapter {
      let stageId = "stage.diag.scene3"
      var isActive = true
      var states: [ComposedActorState] = []
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) {
        states.append(state)
      }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {}
    }

    let policy = PolicyGate(config: PolicyConfig(
      initiativeLevel: .balanced,
      autonomousCooldownSeconds: 0,
      suppressAutonomousWhileFocused: true,
      allowAutonomousAudio: false
    ))
    let registry = ArchitectureDiagnosticPack.makeRegistry()
    let diagKernel = PetKernel(policyGate: policy, packRegistry: registry)
    let appCtx = AppContextProducer()
    appCtx.selfBundleIdentifier = "top.jaxcn.buffer"
    appCtx.onFocusStateUpdated = { [weak diagKernel] isProtected in
      diagKernel?.updateFocusState { $0.isFullscreenMediaOrMeeting = isProtected }
    }
    let stage = Scene3Stage()

    diagKernel.registerProducer(appCtx)
    diagKernel.registerStage(stage)
    diagKernel.registerScenario(CodingCompanionAmbientScenario(holdSeconds: 30))
    diagKernel.registerScenario(MeetingQuietAmbientScenario(holdSeconds: 30))
    diagKernel.registerScenario(NeutralAmbientReturnScenario())
    diagKernel.registerScenario(GentlePetScenario(holdSeconds: 0.14))
    diagKernel.registerScenario(AutonomousCompanionCheckInScenario(cooldownSeconds: 0, bubbleHoldSeconds: 0.16))
    diagKernel.start()

    Task { @MainActor in
      var failures: [String] = []
      let baseNow = CoreClock.nowMs()

      // 1. Activating the host after Xcode must preserve the coding context.
      appCtx.applyObservedApplication(bundleId: "com.apple.dt.Xcode", appName: "Xcode", isFullscreenWindow: false, nowMs: baseNow)
      appCtx.applyObservedApplication(bundleId: "top.jaxcn.buffer", appName: "Jax Buffer", isFullscreenWindow: false, nowMs: baseNow + 10)
      try? await Task.sleep(nanoseconds: 60_000_000)
      if stage.states.last?.pose?.resolvedIntent != "ambient.coding" {
        failures.append("expected ambient.coding in Xcode, got \(stage.states.last?.pose?.resolvedIntent ?? "nil")")
      }
      if diagKernel.blackboard.value(for: BlackboardKey.frontmostAppCategory)?.stringValue != "coding" {
        failures.append("self activation clobbered coding category")
      }

      // 2. Overlay foreground GentlePetScenario -> reaction.shy -> finishes -> lossless ambient.coding restoration!
      diagKernel.emitSignal(PhysicalGestureEvent.gentlePet(durationSeconds: 1.3, reversals: 2).toSignal())
      try? await Task.sleep(nanoseconds: 45_000_000)
      let duringPet = stage.states.last
      if duringPet?.pose?.resolvedIntent != "reaction.shy" || duringPet?.activeTracks != [.ambient, .foreground] {
        failures.append("expected dual-track reaction.shy overlay, got pose=\(duringPet?.pose?.resolvedIntent ?? "nil") tracks=\(String(describing: duringPet?.activeTracks))")
      }
      try? await Task.sleep(nanoseconds: 190_000_000)
      if stage.states.last?.pose?.resolvedIntent != "ambient.coding" || stage.states.last?.bubble != nil {
        failures.append("expected lossless restoration to ambient.coding after pet, got pose=\(stage.states.last?.pose?.resolvedIntent ?? "nil") bubble=\(stage.states.last?.bubble?.resolvedText ?? "nil")")
      }

      // 3. Enter Zoom meeting -> focus protected -> 3 autonomous check-ins coalesced into 1 deferred entry & 0 interruptions!
      appCtx.applyObservedApplication(bundleId: "us.zoom.xos", appName: "zoom.us", isFullscreenWindow: false, nowMs: baseNow + 500)
      try? await Task.sleep(nanoseconds: 50_000_000)
      if !diagKernel.policyGate.focusState.isBusy || stage.states.last?.pose?.resolvedIntent != "ambient.meetingQuiet" {
        failures.append("expected busy focus & ambient.meetingQuiet in Zoom, busy=\(diagKernel.policyGate.focusState.isBusy) pose=\(stage.states.last?.pose?.resolvedIntent ?? "nil")")
      }
      appCtx.emitAutonomousCheckInPulse(tag: "m1", ttlMs: 60_000, nowMs: baseNow + 600)
      appCtx.emitAutonomousCheckInPulse(tag: "m2", ttlMs: 60_000, nowMs: baseNow + 700)
      appCtx.emitAutonomousCheckInPulse(tag: "m3", ttlMs: 60_000, nowMs: baseNow + 800)
      try? await Task.sleep(nanoseconds: 45_000_000)
      if diagKernel.director.deferredSignalCount != 1 || stage.states.last?.bubble != nil {
        failures.append("expected 1 coalesced deferred signal & 0 bubbles in Zoom, deferred=\(diagKernel.director.deferredSignalCount)")
      }

      // 4. Return to Xcode -> focus clears -> deferred check-in flushes ONCE overlaying ONLY bubble channel atop ambient.coding!
      appCtx.applyObservedApplication(bundleId: "com.apple.dt.Xcode", appName: "Xcode", isFullscreenWindow: false, nowMs: baseNow + 1200)
      try? await Task.sleep(nanoseconds: 65_000_000)
      let flushed = stage.states.last
      let audible = registry.resolvePerformance(intentId: "autonomous.checkin", forFormId: "default", audioAllowed: true)
      if audible?.resolvedAudioURL == nil {
        failures.append("audio-enabled control did not resolve the diagnostic cue")
      }
      if flushed?.pose?.resolvedIntent != "ambient.coding" || (flushed?.bubble?.resolvedText ?? "").isEmpty || flushed?.oneShotAudioURL != nil {
        failures.append("expected silent bubble-only checkin atop ambient.coding, got pose=\(flushed?.pose?.resolvedIntent ?? "nil") bubble=\(flushed?.bubble?.resolvedText ?? "nil") audio=\(String(describing: flushed?.oneShotAudioURL))")
      }
      try? await Task.sleep(nanoseconds: 210_000_000)

      // 5. Switch policy to .silent -> autonomous check-in strictly denied; switch to Finder -> ambient clears back to idle.base!
      diagKernel.updatePolicy { $0.initiativeLevel = .silent }
      appCtx.emitAutonomousCheckInPulse(tag: "blocked_silent", ttlMs: 60_000, nowMs: baseNow + 2000)
      try? await Task.sleep(nanoseconds: 45_000_000)
      if stage.states.last?.bubble != nil {
        failures.append("expected .silent mode to block autonomous check-in bubble")
      }
      appCtx.applyObservedApplication(bundleId: "com.apple.finder", appName: "Finder", isFullscreenWindow: false, nowMs: baseNow + 2200)
      try? await Task.sleep(nanoseconds: 65_000_000)
      if stage.states.last?.pose?.resolvedIntent != "idle.base" || stage.states.last?.activeTracks.isEmpty != true {
        failures.append("expected clean return to idle.base on Finder, got \(stage.states.last?.pose?.resolvedIntent ?? "nil")")
      }

      diagKernel.stop()
      let status = failures.isEmpty ? "PASS" : "FAIL"
      let summary = "status=\(status) stateTransitions=\(stage.states.count) failures=\(failures.joined(separator: "; "))"
      TransitionDiagnostics.shared.log("scene3.diag.summary", summary)
      print("[SCENE3-DIAG] \(summary)")
      fflush(stdout)
      exit(failures.isEmpty ? 0 : 1)
    }
  }

  /// Side-effect-free automated Scene 4 runtime diagnostic (`--diag-scene4-progression`):
  /// Verifies real JSON `progression.json` + multi-form evolution via
  /// feeding events, L5 capability fallback (`reaction.stare` -> `idle.base`), real-time `attachmentSlots`
  /// live broadcast, JSONL compaction, and cold-restart persistence!
  private func runAutomatedScene4ProgressionAndAttachmentDiagnostics() {
    TransitionDiagnostics.shared.resetForNewRun()

    @MainActor final class Scene4Stage: StageAdapter {
      let stageId = "stage.diag.scene4"
      var isActive = true
      var states: [ComposedActorState] = []
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) {
        states.append(state)
      }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {}
    }

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("jax_scene4_\(UUID().uuidString)", isDirectory: true)
    let registry: PackRegistry
    do {
      registry = try ArchitectureDiagnosticPack.makeProgressionRegistry(in: tmpDir.appendingPathComponent("pack", isDirectory: true))
    } catch {
      try? FileManager.default.removeItem(at: tmpDir)
      print("[SCENE4-DIAG] status=FAIL fixture=\(error)")
      exit(1)
    }
    let persistence = FileProfilePersistence(directoryURL: tmpDir, maxJournalLinesBeforeCompaction: 4, maxRetainedIdempotencyIds: 100)
    let diagBuffer = BufferStore(persistence: InMemoryBufferPersistence())
    let diagBridge = BufferPetBridge(store: diagBuffer)
    let diagKernel = PetKernel(packRegistry: registry, statePersistence: persistence)
    let stage = Scene4Stage()

    diagKernel.registerProducer(diagBridge)
    diagKernel.addHostCommandHandler(diagBridge)
    diagKernel.registerStage(stage)
    diagKernel.registerScenario(FeedGrowthLedgerScenario())
    diagKernel.registerScenario(FormEvolutionCelebrationScenario(celebrationHoldSeconds: 0.14))
    diagKernel.start()

    Task { @MainActor in
      defer { try? FileManager.default.removeItem(at: tmpDir) }
      var failures: [String] = []

      // 1. Starts in `default` form
      if diagKernel.stateStore.profile.activeFormId != "default" {
        failures.append("expected initial form default, got \(diagKernel.stateStore.profile.activeFormId)")
      }

      // 2. Swallow three items to activate the graph's second stage and equip its grant.
      for i in 1...3 {
        if let item = diagBuffer.createItem(text: "场景4成长充能能量 #\(i)") {
          diagBuffer.swallowItems(ids: [item.id])
          try? await Task.sleep(nanoseconds: 55_000_000)
        }
      }
      try? await Task.sleep(nanoseconds: 120_000_000)

      let profileAfter = diagKernel.stateStore.profile
      if profileAfter.activeFormId != "stage_beta" || !profileAfter.unlockedFormIds.contains("stage_beta") {
        failures.append("expected stage_beta, active=\(profileAfter.activeFormId) unlocked=\(profileAfter.unlockedFormIds) fed=\(profileAfter.metrics["energy_fed"] ?? 0)")
      }
      if profileAfter.equippedAttachments["slot_a"] != "item_a" {
        failures.append("expected graph grant in slot_a, got \(profileAfter.equippedAttachments)")
      }
      if !stage.states.contains(where: { $0.pose?.resolvedIntent == "progression.evolved" }) {
        failures.append("expected progression.evolved celebration intent to play")
      }

      // 3. The second stage omits the stare intent, forcing the L5 default fallback.
      let fallbackRes = registry.resolvePerformance(intentId: "reaction.stare", forFormId: "stage_beta")
      if fallbackRes?.didFallback != true || fallbackRes?.resolvedIntent != "idle.base" {
        failures.append("expected stage_beta reaction.stare fallback to idle.base, got \(String(describing: fallbackRes?.resolvedIntent))")
      }

      // 4. Equipping another slot must broadcast both grants synchronously.
      _ = diagKernel.applyDomainEvent(DomainEvent(
        type: DomainEventType.attachmentEquip,
        source: .localUser,
        payload: ["slot": .string("slot_b"), "attachmentId": .string("item_b")]
      ))
      if stage.states.last?.equippedAttachments["slot_b"] != "item_b" ||
         stage.states.last?.equippedAttachments["slot_a"] != "item_a" {
        failures.append("expected immediate live broadcast with both wearables, got \(String(describing: stage.states.last?.equippedAttachments))")
      }

      // 5. Verify JSONL compaction + cold reload persistence
      if !FileManager.default.fileExists(atPath: persistence.compactedIdsURL.path) {
        failures.append("expected JSONL journal compaction file pet_applied_ids_v2.json")
      }
      let reloaded = PetStateStore(persistence: persistence, progressionGraph: registry.progressionGraph)
      if reloaded.profile.activeFormId != "stage_beta" ||
         reloaded.profile.equippedAttachments["slot_a"] != "item_a" ||
         reloaded.profile.equippedAttachments["slot_b"] != "item_b" {
        failures.append("cold reload lost evolved form or attachments: \(reloaded.profile)")
      }

      diagKernel.stop()
      let status = failures.isEmpty ? "PASS" : "FAIL"
      let summary = "status=\(status) activeForm=\(reloaded.profile.activeFormId) wearables=\(reloaded.profile.equippedAttachments.count) compacted=\(FileManager.default.fileExists(atPath: persistence.compactedIdsURL.path)) failures=\(failures.joined(separator: "; "))"
      TransitionDiagnostics.shared.log("scene4.diag.summary", summary)
      print("[SCENE4-DIAG] \(summary)")
      fflush(stdout)
      exit(failures.isEmpty ? 0 : 1)
    }
  }

  private func runAutomatedScene5BufferAndLifecycleDiagnostics() {
    Task { @MainActor in
      var failures: [String] = []
      let fm = FileManager.default
      let tmpRoot = fm.temporaryDirectory.appendingPathComponent("jax_scene5_diag_\(UUID().uuidString)", isDirectory: true)
      defer { try? fm.removeItem(at: tmpRoot) }

      // 1. Default backend is 2.5D
      if PetPresentationSettings().rendererBackend != "2.5d" {
        failures.append("expected default rendererBackend=2.5d")
      }

      // 2. AttachmentVault multimodal ingest (real PNG image + generic text file) & thumbnail creation
      let vault = AttachmentVault(baseDirectory: tmpRoot)
      let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [vault.attachmentsDirectory, vault.thumbnailsDirectory])
      let store = BufferStore(
        persistence: FileBufferPersistence(fileURL: tmpRoot.appendingPathComponent("buffer_v2.json")),
        attachmentCleaner: cleaner
      )

      let sampleImage = NSImage(size: NSSize(width: 64, height: 64))
      sampleImage.lockFocus()
      NSColor(calibratedRed: 0.95, green: 0.78, blue: 0.27, alpha: 1.0).setFill()
      NSRect(x: 0, y: 0, width: 64, height: 64).fill()
      sampleImage.unlockFocus()
      let pngData = sampleImage.tiffRepresentation
        .flatMap { NSBitmapImageRep(data: $0) }?
        .representation(using: .png, properties: [:]) ?? Data()

      let extDoc = tmpRoot.appendingPathComponent("external_source_keep.txt")
      try? fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
      try? "keep original file intact".write(to: extDoc, atomically: true, encoding: .utf8)

      let imgAtt = try? vault.ingestImageData(pngData, suggestedName: "prompt_ref.png")
      let docAtt = try? vault.ingestFile(at: extDoc)
      if imgAtt == nil || imgAtt?.kind != .image || imgAtt?.thumbnailPath == nil {
        failures.append("image attachment ingest/thumbnail failed")
      }
      if docAtt == nil || docAtt?.kind != .file {
        failures.append("file attachment ingest failed")
      }

      // 3. Decoupled BufferStore -> BufferPetBridge -> PetKernel -> BufferDeliveryCelebrationScenario
      let bridge = BufferPetBridge(store: store)
      let diagKernel = PetKernel()
      diagKernel.registerProducer(bridge)
      diagKernel.addHostCommandHandler(bridge)
      diagKernel.registerScenario(BufferDeliveryCelebrationScenario())
      diagKernel.start()

      let itemA = store.createItem(text: "多模态卡片 A", attachments: [imgAtt, docAtt].compactMap { $0 })
      let itemB = store.createItem(text: "纯文本卡片 B")
      if let a = itemA, let b = itemB {
        store.reorderCanvasItems(orderedIds: [a.id, b.id])
        if store.canvasItems.map(\.id) != [a.id, b.id] {
          failures.append("canvas reorder failed")
        }

        // Delivery with autoSwallow = false keeps card on canvas as `.sent`
        store.preferences.autoSwallowAfterDelivery = false
        store.markItemDelivered(itemId: a.id)
        try? await Task.sleep(nanoseconds: 80_000_000)
        if store.canvasItems.first(where: { $0.id == a.id })?.lifecycle != .sent {
          failures.append("expected itemA lifecycle=.sent on canvas")
        }
        if Int(diagKernel.stateStore.profile.metrics["deliveries"] ?? 0) < 1 {
          failures.append("BufferDeliveryCelebrationScenario did not record deliveries metric")
        }

        // Delivery with autoSwallow = true moves card into belly automatically
        store.preferences.autoSwallowAfterDelivery = true
        store.markItemDelivered(itemId: b.id)
        if !store.bellyItems.contains(where: { $0.id == b.id }) {
          failures.append("expected itemB auto-swallowed into belly")
        }

        // Swallow multimodal itemA and empty belly -> managed file + thumbnail reclaimed, original untouched!
        store.swallowItems(ids: [a.id])
        store.emptyBelly()
        if let p = imgAtt?.path, fm.fileExists(atPath: p) {
          failures.append("managed image file was not reclaimed on emptyBelly")
        }
        if let tp = imgAtt?.thumbnailPath, fm.fileExists(atPath: tp) {
          failures.append("managed thumbnail was not reclaimed on emptyBelly")
        }
        if let dp = docAtt?.path, fm.fileExists(atPath: dp) {
          failures.append("managed doc file was not reclaimed on emptyBelly")
        }
        if !fm.fileExists(atPath: extDoc.path) {
          failures.append("external source file was unexpectedly deleted!")
        }
      } else {
        failures.append("failed to create test buffer items")
      }
      diagKernel.stop()

      // 4. GlobalHotKeyCenter live idempotent rebind, conflict detection & disable
      let hk = runtime.hotKeyCenter
      let ok1 = hk.apply(spec: .cmdShiftB)
      let ok2 = hk.apply(spec: .disabled)
      let ok3 = hk.apply(spec: .cmdShiftB)
      let ok4 = hk.apply(spec: .disabled)
      if !ok1 || !ok2 || !ok3 || !ok4 || hk.activeSpec != .disabled {
        failures.append("GlobalHotKeyCenter lifecycle failed ok1=\(ok1) ok2=\(ok2) ok3=\(ok3) ok4=\(ok4)")
      }

      // 5. SystemLifecycleGuard sleep/wake suspension & off-screen monitor rescue
      runtime.floatingStage.setActive(true)
      let runningBefore = runtime.floatingStage.isTimerRunning && runtime.telemetryProducer.isTimerRunning
      runtime.lifecycleGuard.enterSuspendedState(reason: "diag_sleep")
      let stoppedDuringSleep = !runtime.floatingStage.isTimerRunning && !runtime.telemetryProducer.isTimerRunning
      runtime.lifecycleGuard.exitSuspendedState(reason: "diag_wake")
      let resumedAfterWake = runtime.floatingStage.isTimerRunning && runtime.telemetryProducer.isTimerRunning
      if !runningBefore || !stoppedDuringSleep || !resumedAfterWake {
        failures.append("SystemLifecycleGuard suspend/resume failed before=\(runningBefore) sleep=\(stoppedDuringSleep) wake=\(resumedAfterWake)")
      }

      let validDisplay = NSRect(x: 0, y: 0, width: 1440, height: 900)
      let stranded = NSRect(x: -3600, y: 1200, width: 196, height: 196)
      let rescued = SystemLifecycleGuard.clampedOrigin(for: stranded, within: [validDisplay], inset: 14)
      if rescued.x < validDisplay.minX || rescued.x + stranded.width > validDisplay.maxX ||
         rescued.y < validDisplay.minY || rescued.y + stranded.height > validDisplay.maxY {
        failures.append("off-screen rescue failed: \(rescued)")
      }

      let status = failures.isEmpty ? "PASS" : "FAIL"
      let summary = "status=\(status) defaultBackend=\(PetPresentationSettings().rendererBackend) hotkeyOK=\(ok1 && ok2 && ok3) sleepResumeOK=\(runningBefore && stoppedDuringSleep && resumedAfterWake) rescued=(\(Int(rescued.x)),\(Int(rescued.y))) failures=\(failures.joined(separator: "; "))"
      print("[SCENE5-DIAG] \(summary)")
      fflush(stdout)
      exit(failures.isEmpty ? 0 : 1)
    }
  }

}
