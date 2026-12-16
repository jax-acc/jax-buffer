import AppKit
import Foundation
import os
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
  private struct PrewarmKey: Equatable {
    let formId: String
    let registryRevision: UInt64
    let clearGeneration: UInt64
    let effectURIs: [String]
  }

  private var settingsObserver: UUID?
  private var kernelSnapshotObserver: UUID?
  private var lastPrewarmedKey: PrewarmKey?
  private var deferredLargeBatchKey: PrewarmKey?
  private var prewarmScheduled = false
  private var pendingForcePrewarm = false
  private var pendingLargeBatchOnly = false
  private var isRuntimeActive = false
  private var runtimeGeneration: UInt64 = 0
  private let pressureObserverId = UUID()
  private let pressureMonitor: SystemMemoryPressureMonitor
  private let activePrewarmSerial = OSAllocatedUnfairLock<UInt64>(initialState: 0)
  private let isDiagnosticRun: Bool
  private let enablesActiveFormPrewarm: Bool
  private(set) var prewarmLaunchCountForTesting = 0
  var hasDeferredLargeBatchForTesting: Bool { deferredLargeBatchKey != nil }

  var isCommandInputReady: Bool { aiChatModule.isReadyForChat }
  var waterPerformanceMenuTitle: String { reminderModule.isActive ? "体验喝水提醒" : "看看奶蛙递水" }

  func playMenuPerformance(_ intent: String, source: String) {
    if !floatingStage.isActive { floatingStage.setActive(true) }
    if intent == BasicDanceCatalog.water, reminderModule.isActive {
      reminderModule.triggerRuleTestNow(id: "preset.water")
    } else {
      autonomyController.triggerManualState(intent, source: source, suppressThought: false)
    }
  }

  init(
    forDiagnostics: Bool = false,
    enableActiveFormPrewarm: Bool? = nil,
    pressureMonitor: SystemMemoryPressureMonitor = .shared
  ) {
    self.isDiagnosticRun = forDiagnostics
    self.enablesActiveFormPrewarm = enableActiveFormPrewarm ?? !forDiagnostics
    self.pressureMonitor = pressureMonitor
    let persistence: any SettingsPersistence = forDiagnostics
      ? InMemorySettingsPersistence()
      : FileSettingsPersistence(fileURL: FileSettingsPersistence.defaultURL())
    settingsStore = SettingsStore(persistence: persistence)
    let registry = PackRegistry()
    registry.verifyBuiltinCatalog = AssetRootLocator.shared?.verifyCatalog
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
    capabilityContext.parasiteStage.requestExternalDrop = { [weak self] text, urls, image, point in
      self?.capabilityRegistry.dispatchExternalDrop(
        text: text, fileURLs: urls, imageData: image, screenPoint: point, onParasiteStage: true
      ) ?? false
    }
    floatingStage.onInternalDrop = { [weak self] in self?.capabilityRegistry.dispatchInternalDrop($0) ?? false }
    floatingStage.onDropHoverStateChanged = { [weak self] hovering, internalDrag in
      self?.capabilityRegistry.dropHover(hovering, internalDrag: internalDrag)
    }
    floatingStage.onDropApproachChanged = { [weak self] approaching, internalDrag, directionX in
      self?.capabilityRegistry.dropApproach(approaching, internalDrag: internalDrag, directionX: directionX)
    }
    autonomyController.liftFeedbackOwner = { [weak self] in self?.capabilityRegistry.liftOwner }
    autonomyController.onCancelLiftEffects = { [weak self] in self?.capabilityRegistry.cancelLiftEffects($0) }
    autonomyController.isPluginFeedbackContextBlocked = { [weak self] in
      self?.capabilityContext.blocksPluginFeedback ?? false
    }
    autonomyController.onDesktopLiftShakeDetected = { [weak self] in
      self?.capabilityRegistry.shakeDetected() ?? false
    }
    autonomyController.onDesktopLiftShakeProgress = { [weak self] step in
      self?.capabilityRegistry.shakeProgress(step) ?? false
    }
    autonomyController.onDesktopLiftShakeSessionEnded = { [weak self] in
      self?.capabilityRegistry.endShakeSession()
    }
    autonomyController.onRecentPluginPokeIntercept = { [weak self] in
      self?.capabilityRegistry.interceptPoke() ?? false
    }

    floatingStage.onPresentationVisibilityChanged = { [weak self] in
      Task { @MainActor [weak self] in self?.reminderModule.advanceDelivery() }
    }
    capabilityContext.onReminderContextChanged = { [weak self] in self?.reminderModule.advanceDelivery() }
    capabilityContext.onPackAssetsRefreshed = { [weak self] in
      guard let self, self.isRuntimeActive, self.enablesActiveFormPrewarm else { return }
      self.scheduleActiveFormPrewarm(force: true)
    }
    capabilityContext.onCapabilitiesDidChange = { [weak self] in
      guard let self, self.isRuntimeActive, self.enablesActiveFormPrewarm else { return }
      self.scheduleActiveFormPrewarm(force: true)
    }
    capabilityContext.onMiniGameRoundEnded = { [weak self] in
      self?.reminderModule.deliveryCoordinator.notifyMiniGameRoundEnded()
      self?.reminderModule.advanceDelivery()
    }
    autonomyController.handleNaturalCommand = { [weak self] input in
      self?.capabilityRegistry.dispatchNaturalCommand(input)
    }

    if forDiagnostics {
      autonomyController.minimumChatThinkingSeconds = 0.0
    }

    lifecycleGuard.onScreenSaverChanged = { [weak self] active in
      self?.capabilityRegistry.dispatchLifecycle(active ? .screenSaverStarted : .screenSaverStopped)
    }
    lifecycleGuard.onSuspendRequested = { [weak self] _ in
      self?.scheduler.setSuspendedForSystemSleep(true)
      self?.capabilityRegistry.dispatchLifecycle(.sleep)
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
      self.capabilityRegistry.dispatchLifecycle(.wake)
      self.scheduler.setSuspendedForSystemSleep(false)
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
    isRuntimeActive = true
    runtimeGeneration &+= 1
    let activeGen = runtimeGeneration
    lifecycleGuard.start()
    kernel.start()
    if enablesActiveFormPrewarm {
      _ = pressureMonitor.register(id: pressureObserverId) { [weak self] snapshot in
        guard snapshot.level == 0 else { return }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isRuntimeActive, self.runtimeGeneration == activeGen,
                let deferred = self.deferredLargeBatchKey,
                deferred == self.currentPrewarmKey() else { return }
          self.scheduleActiveFormPrewarm(force: false, largeClipsOnly: true)
        }
      }
      kernelSnapshotObserver = kernel.observeSnapshot { [weak self] _ in
        guard let self, self.isRuntimeActive, self.runtimeGeneration == activeGen else { return }
        let currentKey = self.currentPrewarmKey()
        if self.lastPrewarmedKey == currentKey && self.deferredLargeBatchKey == nil {
          return
        }
        self.scheduleActiveFormPrewarm(force: false)
      }
      // `kernel.observeSnapshot` invokes once immediately; scheduleActiveFormPrewarm coalesces it
      // so `start()` launches exactly one prewarm pass instead of duplicating work.
      scheduleActiveFormPrewarm(force: false)
    }
    if !isDiagnosticRun {
      // Ensure blackboard reference is wired into telemetryProducer for drag pendulum physics (no 30Hz polling needed!).
      telemetryProducer.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
      telemetryProducer.setSuspended(true)
      autonomyController.start()
    }
  }

  private func currentPrewarmKey() -> PrewarmKey {
    PrewarmKey(
      formId: kernel.stateStore.profile.activeFormId,
      registryRevision: kernel.packRegistry.formAssetsRevision,
      clearGeneration: AnimatedWebPClip.clearGeneration,
      effectURIs: floatingStage.playbackEvents.registeredEffectAssetURIs
    )
  }

  /// Coalesces multiple pack/plugin/overlay registrations within the same MainActor turn into one
  /// prewarm pass that runs AFTER `module.activate(context:)` finishes installing all overlay specs.
  func scheduleActiveFormPrewarm(force: Bool = false, largeClipsOnly: Bool = false) {
    guard isRuntimeActive, enablesActiveFormPrewarm else { return }
    if force {
      pendingForcePrewarm = true
      pendingLargeBatchOnly = false
    } else if !pendingForcePrewarm && largeClipsOnly {
      pendingLargeBatchOnly = true
    } else if !largeClipsOnly {
      pendingLargeBatchOnly = false
    }
    guard !prewarmScheduled else { return }
    prewarmScheduled = true
    let capturedGen = runtimeGeneration
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.prewarmScheduled = false
      let shouldForce = self.pendingForcePrewarm
      let largeOnly = self.pendingLargeBatchOnly
      self.pendingForcePrewarm = false
      self.pendingLargeBatchOnly = false
      guard self.isRuntimeActive, self.runtimeGeneration == capturedGen else { return }
      let key = self.currentPrewarmKey()
      if largeOnly {
        guard self.deferredLargeBatchKey == key else { return }
        self.prewarmActiveFormClipsAsync(largeClipsOnly: true)
        return
      }
      if !shouldForce, self.lastPrewarmedKey == key {
        return
      }
      self.prewarmActiveFormClipsAsync(largeClipsOnly: false)
    }
  }

  /// Resolves and pre-indexes active-form transition, locomotion, pose, plugin, and performance WebP headers
  /// completely off `@MainActor`, then publishes the revision-, form-, and activation-fenced clip map into
  /// both stages so even the very first state transition runs with zero `@MainActor` symlink/stat/RIFF overhead.
  func prewarmActiveFormClipsAsync(largeClipsOnly: Bool = false) {
    guard isRuntimeActive else { return }
    let key = currentPrewarmKey()
    let activeFormId = key.formId
    guard let form = kernel.packRegistry.forms[activeFormId] else { return }
    let registryRevision = key.registryRevision
    let clearGeneration = key.clearGeneration
    let assetDirectories = kernel.packRegistry.prioritizedAssetDirectories
    let pluginRoots = kernel.packRegistry.pluginPackRootEntries
    let pluginActivations: [String: UUID] = Dictionary(uniqueKeysWithValues: pluginRoots.compactMap { entry in
      guard let activation = NativeAudioPlayer.shared.ownerActivationID(for: entry.moduleId) else { return nil }
      return (entry.moduleId, activation)
    })
    lastPrewarmedKey = key
    if !largeClipsOnly {
      deferredLargeBatchKey = nil
    }
    prewarmLaunchCountForTesting += 1
    let capturedGen = runtimeGeneration
    let serial = activePrewarmSerial.withLock { current -> UInt64 in
      current &+= 1
      return current
    }

    var clipNames: [String] = []
    for transition in form.transitions {
      for seg in transition.resolvedSegments {
        if let clip = seg.clipAsset, !clip.isEmpty {
          clipNames.append(clip)
        }
      }
    }
    // Core interactive choreography lead-in and parabolic jump clips are not listed as intent bodies.
    clipNames.append(contentsOf: [
      "clips/t_idle_to_headpet.webp",
      "clips/jump_anticipation_34.webp",
      "clips/jump_airborne_34.webp",
    ])
    for intentId in form.intents.keys.sorted() {
      guard let recipe = form.intents[intentId] else { continue }
      clipNames.append(contentsOf: recipe.resolvedClipAssets)
      clipNames.append(contentsOf: recipe.clipVariantPatches ?? [])
    }
    clipNames.append(contentsOf: key.effectURIs)

    let activeSerialLock = activePrewarmSerial
    let monitor = pressureMonitor
    AnimatedWebPClip.prewarmActiveFormIndexAsync(
      clipNames: clipNames,
      assetDirectories: assetDirectories,
      pluginRoots: pluginRoots,
      pluginActivations: pluginActivations,
      generation: clearGeneration,
      largeClipsOnly: largeClipsOnly,
      pressureLevelProvider: { monitor.currentPressureLevel },
      shouldContinue: { activeSerialLock.withLock { $0 == serial } },
      onBatchReady: { [weak self] batchIndex, entries in
        guard let self,
              self.isRuntimeActive,
              self.runtimeGeneration == capturedGen,
              self.activePrewarmSerial.withLock({ $0 == serial }),
              self.kernel.stateStore.profile.activeFormId == activeFormId,
              self.kernel.packRegistry.formAssetsRevision == registryRevision,
              AnimatedWebPClip.clearGeneration == clearGeneration else { return }
        let snapshot = PetPlaybackSessionController.PrewarmedClipSnapshot(
          registryRevision: registryRevision,
          clearGeneration: clearGeneration,
          formId: activeFormId,
          batchIndex: batchIndex,
          baseDirectories: assetDirectories,
          entries: entries
        )
        self.floatingStage.installPrewarmedClips(snapshot)
        self.capabilityContext.parasiteStage.installPrewarmedClips(snapshot)
      },
      onCompleted: { [weak self] deferredLargeBatchDueToPressure in
        guard let self,
              self.isRuntimeActive,
              self.runtimeGeneration == capturedGen,
              self.activePrewarmSerial.withLock({ $0 == serial }) else { return }
        if deferredLargeBatchDueToPressure {
          self.deferredLargeBatchKey = key
        } else if self.deferredLargeBatchKey == key {
          self.deferredLargeBatchKey = nil
        }
      }
    )
  }

  func stop() {
    // Disarm prewarm scheduling and cancel in-flight passes BEFORE deactivating plugins so plugin
    // teardown cannot re-trigger prewarm resurrection on a stopped runtime.
    isRuntimeActive = false
    runtimeGeneration &+= 1
    prewarmScheduled = false
    pendingForcePrewarm = false
    pendingLargeBatchOnly = false
    deferredLargeBatchKey = nil
    activePrewarmSerial.withLock { $0 &+= 1 }
    pressureMonitor.unregister(id: pressureObserverId)
    if let token = kernelSnapshotObserver { kernel.removeSnapshotObserver(token); kernelSnapshotObserver = nil }
    capabilityContext.onPackAssetsRefreshed = nil
    capabilityContext.onCapabilitiesDidChange = nil
    capabilityRegistry.deactivateAll()
    autonomyController.stop()
    if let token = settingsObserver { settingsStore.removeObserver(token) }
    hotKeyCenter.unregister()
    lifecycleGuard.stop()
    kernel.stop()
    if let diagnosticModulesDirectory { try? FileManager.default.removeItem(at: diagnosticModulesDirectory) }
  }

  static func locateBuiltInPackDirectory() -> URL? {
    AssetRootLocator.shared?.builtInPack
  }

  static func locatePluginPacksDirectory() -> URL? {
    AssetRootLocator.shared?.plugins
  }
}
