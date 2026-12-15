import AppKit
import Foundation
import PetCore
import SettingsDomain

@MainActor
public final class AppRuntimeBootstrap {
  let settingsStore: SettingsStore
  let themeController: ThemeController
  let kernel: PetKernel
  let hotKeyCenter = GlobalHotKeyCenter()
  let lifecycleGuard = SystemLifecycleGuard()
  let telemetryProducer = DesktopTelemetryProducer()
  let appContextProducer = AppContextProducer()
  let floatingStage: DesktopFloatingStageAdapter
  let autonomyController: PetAutonomyController
  let scheduler = PetSchedulerService()
  let capabilityContext: CapabilityRuntimeContext
  let capabilityRegistry: CapabilityRegistry
  let bufferModule = BufferChargeCapabilityModule()
  let reminderModule = WellnessReminderCapabilityModule()
  let miniGameModule = MiniGameCapabilityModule()
  let aiChatModule = AIChatCapabilityModule()
  private let diagnosticModulesDirectory: URL?

  var onThemeApplied: ((UIThemeManifest) -> Void)?
  var onScreenParametersRescue: (() -> Void)?
  private var settingsObserver: UUID?
  private let isDiagnosticRun: Bool

  init(forDiagnostics: Bool = false) {
    self.isDiagnosticRun = forDiagnostics
    let persistence: any SettingsPersistence = forDiagnostics
      ? InMemorySettingsPersistence()
      : FileSettingsPersistence(fileURL: FileSettingsPersistence.defaultURL())
    settingsStore = SettingsStore(persistence: persistence)
    let registry = PackRegistry()
    if let pack = Self.locateBuiltInPackDirectory() {
      registry.registerPackDirectory(pack, layer: .builtIn)
    }
    ClayPropAssetCache.configure(packRegistry: registry)
    themeController = ThemeController(packRegistry: registry, initialThemeId: settingsStore.settings.petPresentation.selectedThemeId)
    let initialPolicy = settingsStore.settings.petPolicy
    kernel = PetKernel(packRegistry: registry)
    kernel.updatePolicy { $0 = initialPolicy }
    if registry.forms["adult_naiwa"] != nil {
      kernel.activateForm("adult_naiwa", force: true)
    }
    floatingStage = DesktopFloatingStageAdapter(kernel: kernel, themeController: themeController)
    floatingStage.applyTheme(themeController.activeTheme)
    floatingStage.applyScale(settingsStore.settings.petPresentation.petScale)
    kernel.registerStage(floatingStage)

    let brainSecrets: any BrainSecretStore = forDiagnostics
      ? InMemoryBrainSecretStore()
      : KeychainBrainSecretStore()
    autonomyController = PetAutonomyController(
      kernel: kernel,
      settingsStore: settingsStore,
      floatingStage: floatingStage,
      telemetryProducer: telemetryProducer,
      brainSecretStore: brainSecrets
    )
    let modulesDirectory: URL
    if forDiagnostics {
      modulesDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("JaxBuffer-diagnostic-\(UUID().uuidString)")
      diagnosticModulesDirectory = modulesDirectory
    } else {
      modulesDirectory = FileSettingsPersistence.defaultURL().deletingLastPathComponent().appendingPathComponent("modules")
      diagnosticModulesDirectory = nil
    }
    capabilityContext = CapabilityRuntimeContext(
      kernel: kernel, settingsStore: settingsStore, themeController: themeController,
      scheduler: scheduler, floatingStage: floatingStage,
      parasiteStage: WindowParasiteStageAdapter(kernel: kernel, themeController: themeController),
      modulesRootDirectory: modulesDirectory,
      pluginPacksRootDirectory: Self.locatePluginPacksDirectory()
    )
    kernel.registerStage(capabilityContext.parasiteStage)
    capabilityRegistry = CapabilityRegistry(context: capabilityContext)
    capabilityContext.autonomyController = autonomyController
    bufferModule.bindRuntime(capabilityContext)
    capabilityRegistry.register(bufferModule)
    reminderModule.bindRuntime(capabilityContext)
    capabilityRegistry.register(reminderModule)
    miniGameModule.bindRuntime(capabilityContext)
    capabilityRegistry.register(miniGameModule)
    aiChatModule.bindRuntime(capabilityContext)
    capabilityRegistry.register(aiChatModule)
    capabilityRegistry.syncWithSettings(settingsStore.settings)
    kernel.registerProducer(scheduler)

    floatingStage.onExternalDropFeed = { [weak self] text, urls, image, point in
      self?.capabilityRegistry.dispatchExternalDrop(
        text: text, fileURLs: urls, imageData: image, screenPoint: point, onParasiteStage: false
      ) ?? false
    }
    floatingStage.onBufferDropHoverStateChanged = { [weak self] hovering, isInternalCard in
      self?.bufferModule.handleDesktopDropHoverChanged(hovering: hovering, isInternalCard: isInternalCard)
    }
    floatingStage.onBufferDropApproachChanged = { [weak self] approaching, isInternalCard, directionX in
      self?.bufferModule.handleDesktopDropApproachChanged(
        approaching: approaching,
        isInternalCard: isInternalCard,
        directionX: directionX
      )
    }
    autonomyController.isPluginFeedbackContextBlocked = { [weak self] in
      self?.capabilityContext.blocksPluginFeedback ?? false
    }
    autonomyController.onDesktopLiftShakeDetected = { [weak self] in
      self?.bufferModule.handleDesktopPetShaken() ?? false
    }
    autonomyController.onDesktopLiftShakeProgress = { [weak self] step in
      self?.bufferModule.handleDesktopLiftShakeProgress(step: step) ?? false
    }
    autonomyController.onDesktopLiftShakeSessionEnded = { [weak self] in
      self?.bufferModule.handleDesktopLiftShakeSessionEnded()
    }
    autonomyController.onRecentPluginPokeIntercept = { [weak self] in
      self?.bufferModule.handleRecentSwallowBellyPoke() ?? false
    }

    floatingStage.onReminderVisibilityChanged = { [weak self] in
      Task { @MainActor [weak self] in self?.reminderModule.advanceDelivery() }
    }
    capabilityContext.onReminderContextChanged = { [weak self] in self?.reminderModule.advanceDelivery() }
    capabilityContext.onMiniGameRoundEnded = { [weak self] in
      self?.reminderModule.deliveryCoordinator.notifyMiniGameRoundEnded()
      self?.reminderModule.advanceDelivery()
    }
    autonomyController.handleNaturalReminder = { [weak self] input in
      guard let self, let parsed = NaturalReminderParser.parse(input) else { return nil }
      return self.reminderModule.handleNaturalReminder(parsed)
    }

    if forDiagnostics {
      autonomyController.minimumChatThinkingSeconds = 0.0
    }

    lifecycleGuard.onSuspendRequested = { [weak self] _ in
      self?.scheduler.setSuspendedForSystemSleep(true)
      self?.reminderModule.handleSystemWillSleep()
      self?.miniGameModule.setSuspended(true)
      self?.telemetryProducer.setSuspended(true)
      self?.floatingStage.setSuspendedForSystemSleep(true)
      self?.autonomyController.stop()
    }
    lifecycleGuard.onResumeRequested = { [weak self] _ in
      guard let self else { return }
      self.telemetryProducer.setSuspended(false)
      self.floatingStage.setSuspendedForSystemSleep(false)
      if !self.isDiagnosticRun {
        self.autonomyController.start()
      }
      self.reminderModule.handleSystemDidWake()
      self.scheduler.setSuspendedForSystemSleep(false)
      self.miniGameModule.setSuspended(false)
    }

    if forDiagnostics {
      kernel.registerProducer(telemetryProducer)
    } else {
      appContextProducer.initiativeLevelProvider = { [weak self] in
        self?.settingsStore.settings.petPolicy.initiativeLevel ?? .balanced
      }
      appContextProducer.onObservedAppChanged = { [weak self] snap in
        guard let self else { return }
        self.capabilityContext.appContext = snap
        if let front = NSWorkspace.shared.frontmostApplication {
          self.autonomyController.windowGeometrySensor.noteObservedFrontmostApp(
            pid: front.processIdentifier,
            bundleId: snap.bundleId,
            appName: snap.appName
          )
        }
        self.autonomyController.updateObservedWorkspace(
          appName: snap.appName, bundleId: snap.bundleId, category: snap.category,
          isFullscreen: snap.isFullscreenMediaOrMeeting
        )
        self.reminderModule.advanceDelivery()
      }
      kernel.registerProducer(appContextProducer)

      floatingStage.onPrimaryActorTapZone = { [weak self] _, _ in
        self?.autonomyController.handlePoke()
      }
      floatingStage.onPrimaryActorTap = { [weak self] _ in
        self?.autonomyController.handlePoke()
      }
      floatingStage.onActorPickupStart = { [weak self] _, pt in
        self?.autonomyController.handlePickupStart(at: pt)
      }
      floatingStage.onActorLiftMoved = { [weak self] _, pt in
        self?.autonomyController.handleLiftMoved(at: pt)
      }
      floatingStage.onActorPickupDrop = { [weak self] _, pt in
        self?.autonomyController.handlePickupDrop(at: pt)
      }
    }

    lifecycleGuard.onScreenParametersChanged = { [weak self] in
      self?.autonomyController.invalidateCachedScreenGeometry()
      self?.floatingStage.rescueOffScreenActors()
      self?.onScreenParametersRescue?()
    }
    NativeAudioPlayer.shared.preloadFoleyAssets(baseDirectories: kernel.packRegistry.prioritizedNonPluginAssetDirectories)
    NativeAudioPlayer.shared.apply(
      enabled: settingsStore.settings.petPresentation.audioEnabled,
      volume: settingsStore.settings.petPresentation.audioVolume
    )
    settingsObserver = settingsStore.observe { [weak self] settings in
      guard let self else { return }
      self.themeController.selectTheme(id: settings.petPresentation.selectedThemeId)
      self.floatingStage.applyTheme(self.themeController.activeTheme)
      self.floatingStage.applyScale(settings.petPresentation.petScale)
      self.capabilityContext.parasiteStage.applyScale(settings.petPresentation.petScale)
      self.capabilityRegistry.syncWithSettings(settings)
      self.reminderModule.advanceDelivery()
      NativeAudioPlayer.shared.apply(enabled: settings.petPresentation.audioEnabled, volume: settings.petPresentation.audioVolume)
      if !forDiagnostics { self.hotKeyCenter.apply(spec: settings.general.globalHotKey) }
      self.onThemeApplied?(self.themeController.activeTheme)
    }
  }

  func start() {
    lifecycleGuard.start()
    kernel.start()
    if !isDiagnosticRun {
      // Ensure blackboard reference is wired into telemetryProducer for drag pendulum physics (no 30Hz polling needed!).
      telemetryProducer.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
      telemetryProducer.setSuspended(true)
      autonomyController.start()
      prewarmActiveFormClipsAsync()
    }
  }

  /// Pre-indexes all transition and core pose Animated WebP headers off the main thread at startup so the very
  /// first state transition after launch hits `AnimatedWebPClip.sharedClipCache` with 0.0ms RIFF parse overhead.
  private func prewarmActiveFormClipsAsync() {
    let activeFormId = kernel.stateStore.profile.activeFormId
    guard let form = kernel.packRegistry.forms[activeFormId] else { return }
    let baseDirs = kernel.packRegistry.prioritizedNonPluginAssetDirectories
    var relativeNames: [String] = []
    for transition in form.transitions {
      for seg in transition.resolvedSegments {
        if let clip = seg.clipAsset, !clip.isEmpty {
          relativeNames.append(clip)
        }
      }
    }
    for recipe in form.intents.values {
      for clip in recipe.resolvedClipAssets {
        relativeNames.append(clip)
      }
      for patch in recipe.clipVariantPatches ?? [] {
        relativeNames.append(patch)
      }
    }
    let fm = FileManager.default
    var urls: [URL] = []
    var seenPaths: Set<String> = []
    for name in relativeNames {
      let candidates = [name, "images/\(name)", "\(name).webp", "images/\(name).webp"]
      outer: for dir in baseDirs {
        for rel in candidates {
          if let safeURL = PackPathSecurity.resolveSafeURL(relativePath: rel, inside: dir),
             fm.fileExists(atPath: safeURL.path),
             seenPaths.insert(safeURL.path).inserted {
            let fileSize = (try? safeURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            // Pre-index all lightweight transition & core pose clips (<= 5MB); keep huge 20–68MB dance WebPs cold until played.
            if fileSize > 0 && fileSize <= 5 * 1024 * 1024 {
              urls.append(safeURL)
            }
            break outer
          }
        }
      }
    }
    AnimatedWebPClip.prewarmIndexAsync(urls: urls)
  }

  func stop() {
    capabilityRegistry.deactivateAll()
    autonomyController.stop()
    if let token = settingsObserver { settingsStore.removeObserver(token) }
    hotKeyCenter.unregister()
    lifecycleGuard.stop()
    kernel.stop()
    if let diagnosticModulesDirectory { try? FileManager.default.removeItem(at: diagnosticModulesDirectory) }
  }

  static func locateBuiltInPackDirectory() -> URL? {
    func pack(in root: URL?) -> URL? {
      guard let url = root?.appendingPathComponent("BuiltInPacks/default_naiwa", isDirectory: true),
            FileManager.default.fileExists(atPath: url.appendingPathComponent("pack.json").path) else { return nil }
      return url
    }
    if Bundle.main.bundleURL.pathExtension == "app" {
      return pack(in: Bundle.main.resourceURL)
    }
    return pack(in: Bundle.module.resourceURL)
  }

  static func locatePluginPacksDirectory() -> URL? {
    let resources = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.resourceURL : Bundle.module.resourceURL
    guard let directory = resources?.appendingPathComponent("PluginPacks", isDirectory: true),
          (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
    return directory
  }
}
