import BufferDomain
import Cocoa
import PetCore
import PetScenarios
import SettingsDomain

/// Command-line fixtures exercise the installed capabilities with the same windows as the application.
@MainActor
final class CapabilityDiagnostics {
  private let runtime: AppRuntimeBootstrap
  private let windowController: BufferWindowController
  private let quickMenuPanel: NaiwaQuickMenuPanel

  init(runtime: AppRuntimeBootstrap, windowController: BufferWindowController, quickMenuPanel: NaiwaQuickMenuPanel) {
    self.runtime = runtime
    self.windowController = windowController
    self.quickMenuPanel = quickMenuPanel
  }

  func checkWaterReminder() async {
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

  func captureThemes(in directory: URL) async {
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
      windowController.applyCanvasExpansion(targetSize: canvasSize.preferredWindowSize, animated: false)
      try? await Task.sleep(for: .milliseconds(180))
      guard windowController.captureContentSnapshotPNG(to: directory.appendingPathComponent("\(prefix)_\(suffix).png")) else {
        windowController.applyCanvasExpansion(targetSize: nil, animated: false)
        return false
      }
    }
    windowController.applyCanvasExpansion(targetSize: nil, animated: false)
    return true
  }

  func runLifecycleDiagnostics() {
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

  func runAutomatedL1PhysicsDiagnostics() {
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
  func runAutomatedScene3DualTrackAndPolicyDiagnostics() {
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
  func runAutomatedScene4ProgressionAndAttachmentDiagnostics() {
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
}
