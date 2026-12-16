import AVFoundation
import BufferDomain
import Cocoa
import PetCore
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import JaxBufferApp

@MainActor
final class BufferChargeCapabilityTests: XCTestCase {
  private let moduleID = CapabilityModuleId.bufferCharge
  private let route = PetHubRouteId.bufferCharge
  private let form = "adult_naiwa"

  func testPluginLifecyclePreservesBasePackAndLocalData() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let capabilities = runtime.capabilityRegistry
    let module = runtime.bufferModule
    let packs = runtime.kernel.packRegistry
    let audio = NativeAudioPlayer.shared
    let machine = runtime.autonomyController.stateMachine
    let storage = runtime.capabilityContext.modulesRootDirectory.appendingPathComponent(moduleID)
    let file = storage.appendingPathComponent("buffer_v2.json")
    let pack = try XCTUnwrap(runtime.capabilityContext.pluginPackDirectory(for: moduleID))
    let livingIdle = try XCTUnwrap(packs.forms[form]?.livingIdle)
    let intents = ["ingest", "swallow", "deliver", "spit"].map { "plugin.buffer.\($0)" }

    XCTAssertEqual(capabilities.modules.map(\.descriptor.id), [moduleID, CapabilityModuleId.wellnessReminder, CapabilityModuleId.miniGame, CapabilityModuleId.aiChat])
    XCTAssertFalse(module.descriptor.defaultEnabled)
    XCTAssertFalse(capabilities.isEnabled(moduleID))
    XCTAssertNil(module.store)
    XCTAssertFalse(FileManager.default.fileExists(atPath: storage.path))
    XCTAssertNil(module.disabledDataHint())
    XCTAssertFalse(packs.isPluginPackMounted(moduleId: moduleID))
    XCTAssertFalse(runtime.floatingStage.acceptsExternalDropFeed)
    XCTAssertFalse(runtime.floatingStage.supportsLeftQuickAdd)
    XCTAssertTrue(capabilities.allActiveTabs().isEmpty)
    XCTAssertFalse(module.handleDesktopPetShaken())

    capabilities.setModuleEnabled(moduleID, enabled: true)
    XCTAssertTrue(capabilities.isEnabled(moduleID))
    XCTAssertTrue(packs.isPluginPackMounted(moduleId: moduleID))
    XCTAssertEqual(packs.forms[form]?.livingIdle, livingIdle)
    XCTAssertTrue(runtime.floatingStage.acceptsExternalDropFeed)
    XCTAssertFalse(runtime.floatingStage.supportsLeftQuickAdd)
    XCTAssertEqual(capabilities.allActiveTabs().map(\.routeId), [route])
    XCTAssertFalse(module.autoSwallowAfterDelivery)
    XCTAssertNil(module.homeSummaryBadge())
    XCTAssertEqual(packs.dialogueCatalog["buffer.swallow"]?.count, 3)
    XCTAssertEqual(packs.dialogueCatalog["buffer.deliver.mixed_clipboard_hint"]?.count, 2)
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: moduleID), 3)
    for cue in ["swallow", "deliver", "spit"] {
      let wav = pack.appendingPathComponent("audio/clay_buffer_\(cue).wav")
      let data = try Data(contentsOf: wav)
      XCTAssertGreaterThan(data.count, 44)
      XCTAssertGreaterThan(try AVAudioPlayer(data: data).duration, 0)
    }
    for intent in intents {
      XCTAssertTrue(machine.scriptRegistry.hasRegisteredScript(for: intent))
      let expectedResolved: String
      switch intent {
      case "plugin.buffer.swallow", "plugin.buffer.spit":
        expectedResolved = intent
      default:
        expectedResolved = "emotion.happy"
      }
      XCTAssertEqual(packs.resolvePerformance(intentId: intent, forFormId: form)?.resolvedIntent, expectedResolved)
    }
    let expectedPluginClips: [(uri: String, frames: Int, size: Int)] = [
      ("plugin://buffer_charge/clips/buffer_swallow.webp", 320, 384),
      ("plugin://buffer_charge/clips/buffer_spit.webp", 278, 384),
      (BufferChargeEffects.swallow.assetURI, 72, 256),
      (BufferChargeEffects.spit.assetURI, 90, 256),
    ]
    for spec in expectedPluginClips {
      let url = try XCTUnwrap(packs.resolveSafeVisualURL(named: spec.uri), "Missing plugin clip \(spec.uri)")
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url), "Failed to open \(spec.uri)")
      XCTAssertTrue(clip.isFastRandomAccess, "\(spec.uri) must be O(1) independent-keyframe ANMF WebP")
      XCTAssertEqual(clip.frameCount, spec.frames)
      XCTAssertEqual(clip.pixelWidth, spec.size)
      XCTAssertEqual(clip.pixelHeight, spec.size)
      XCTAssertNotNil(clip.decodeCGImage(at: 0))
      XCTAssertNotNil(clip.decodeCGImage(at: spec.frames / 2))
      XCTAssertNotNil(clip.decodeCGImage(at: spec.frames - 1))
    }
    XCTAssertTrue(packs.validationIssues.isEmpty, "\(packs.validationIssues)")

    let card = try XCTUnwrap(module.createCard(text: "保留", pendingAttachments: []))
    XCTAssertEqual(capabilities.allActiveTabs().first?.badgeCount, 1)
    XCTAssertEqual(capabilities.allActiveTabs().first?.hasHighlightDot, true)
    XCTAssertEqual(module.menuTitle, "充能工作台 · 1 张待发")
    XCTAssertEqual(module.homeSummaryBadge(), "1 张待发")
    module.autoSwallowAfterDelivery = true
    let bytes = try Data(contentsOf: file)
    capabilities.setModuleEnabled(moduleID, enabled: false)
    XCTAssertFalse(capabilities.isEnabled(moduleID))
    XCTAssertFalse(packs.isPluginPackMounted(moduleId: moduleID))
    XCTAssertNil(packs.dialogueCatalog["buffer.swallow"])
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: moduleID), 0)
    XCTAssertNil(packs.resolveSafeVisualURL(named: BufferChargeEffects.swallow.assetURI))
    XCTAssertNil(packs.resolveSafeVisualURL(named: BufferChargeEffects.spit.assetURI))
    XCTAssertTrue(intents.allSatisfy { !machine.scriptRegistry.hasRegisteredScript(for: $0) })
    XCTAssertFalse(runtime.floatingStage.acceptsExternalDropFeed)
    XCTAssertFalse(runtime.floatingStage.supportsLeftQuickAdd)
    XCTAssertNil(module.store)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    XCTAssertEqual(module.disabledDataHint(), "本地保留 1 张能量卡")
    XCTAssertFalse(module.handleDesktopPetShaken())

    capabilities.setModuleEnabled(moduleID, enabled: true)
    XCTAssertEqual(module.canvasItems.map(\.id), [card.id])
    XCTAssertTrue(module.autoSwallowAfterDelivery)
  }

  func testDropReorderEditDeliverySwallowAndShakeSpit() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let module = runtime.bufferModule
    let delivery = DeliveryEngine.shared
    defer {
      delivery.isInternalDragActive = false
      runtime.stop()
    }
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    let original = runtime.capabilityContext.modulesRootDirectory.appendingPathComponent("原文件.txt")
    try Data("文件内容".utf8).write(to: original)
    let png = try fixturePNG()

    XCTAssertTrue(runtime.capabilityRegistry.dispatchExternalDrop(
      text: "桌面拖入", fileURLs: [original], imageData: png, screenPoint: .zero, onParasiteStage: false
    ))
    let multimodal = try XCTUnwrap(module.canvasItems.first)
    XCTAssertEqual(multimodal.text, "桌面拖入")
    XCTAssertEqual(multimodal.attachments.map(\.kind), [.file, .image])
    XCTAssertNotEqual(multimodal.attachments.first?.path, original.path)
    let manual = try XCTUnwrap(module.createCard(text: "待编辑", pendingAttachments: []))

    delivery.isInternalDragActive = true
    XCTAssertFalse(module.ingestExternalDrop(text: "拖自己", fileURLs: [original], imageData: png, fromDesktopPet: true))
    delivery.isInternalDragActive = false
    XCTAssertEqual(module.canvasItems.count, 2)

    module.reorderCards(orderedIds: [multimodal.id, manual.id])
    XCTAssertEqual(module.canvasItems.map(\.id), [multimodal.id, manual.id])
    module.updateCardText(itemId: manual.id, text: "修改后的正文")
    XCTAssertEqual(module.canvasItems.last?.text, "修改后的正文")

    module.markCardDeliveredExternally(itemId: multimodal.id)
    XCTAssertTrue(module.bellyItems.isEmpty)
    XCTAssertEqual(module.canvasItems.first?.sentCount, 1)
    XCTAssertEqual(module.canvasItems.first?.lifecycle, .sent)
    module.swallowCard(itemId: multimodal.id, source: "桌面拖拽")
    XCTAssertEqual(module.bellyItems.map(\.id), [multimodal.id])

    module.autoSwallowAfterDelivery = true
    module.markCardDeliveredExternally(itemId: manual.id)
    XCTAssertTrue(module.canvasItems.isEmpty)
    XCTAssertEqual(module.bellyItems.first?.id, manual.id)
    XCTAssertEqual(module.bellyItems.first?.sentCount, 1)
    XCTAssertEqual(module.homeSummaryBadge(), "工作台 0 张 · 肚皮 2 张")

    // Closed Buffer panel MUST refuse shake-to-spit (cards stay safely in belly)
    XCTAssertFalse(module.handleDesktopPetShaken())
    XCTAssertEqual(module.bellyItems.count, 2)

    // With Buffer panel open (Level-1 or Level-2), continuous shake-to-spit ejects fresh (<=60s) cards LIFO,
    // then puffs cute empty white air rings if shaken again before releasing, and resets after lift session ends!
    module.isBufferPanelOpenProvider = { true }
    XCTAssertTrue(module.handleDesktopPetShaken())
    XCTAssertEqual(module.canvasItems.first?.id, manual.id)
    XCTAssertEqual(module.lastHighlightedItemId, manual.id)
    XCTAssertTrue(module.handleDesktopPetShaken())
    XCTAssertEqual(module.canvasItems.first?.id, multimodal.id)
    XCTAssertEqual(module.lastHighlightedItemId, multimodal.id)
    XCTAssertTrue(module.handleDesktopPetShaken(), "Continuing to shake right after emptying fresh cards puffs air rings")
    XCTAssertEqual(module.lastShakeEmptyAirPuffCountForTesting, 1)
    module.handleDesktopLiftShakeSessionEnded()
    XCTAssertFalse(module.handleDesktopPetShaken(), "Fresh lift session with empty belly returns false")
  }

  func testEmptyBellyAndDeactivationReclaimOnlyManagedFiles() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let module = runtime.bufferModule
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    let png = try fixturePNG()
    let source = runtime.capabilityContext.modulesRootDirectory.appendingPathComponent("原图.png")
    try png.write(to: source)
    let attachment = try XCTUnwrap(module.ingestPendingFiles([source]).first)
    let thumbnail = try XCTUnwrap(attachment.thumbnailPath)
    let unsubmitted = try XCTUnwrap(module.ingestPendingImageData(png))
    let saved = try XCTUnwrap(module.createCard(text: "", pendingAttachments: [attachment]))
    module.swallowCard(itemId: saved.id, source: "测试")
    let fm = FileManager.default
    XCTAssertTrue(fm.fileExists(atPath: attachment.path))
    XCTAssertTrue(fm.fileExists(atPath: thumbnail))
    module.emptyBelly()
    XCTAssertTrue(module.bellyItems.isEmpty)
    XCTAssertFalse(fm.fileExists(atPath: attachment.path))
    XCTAssertFalse(fm.fileExists(atPath: thumbnail))
    XCTAssertEqual(try Data(contentsOf: source), png)

    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: false)
    XCTAssertFalse(fm.fileExists(atPath: unsubmitted.path))
    XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(unsubmitted.thumbnailPath)))
    XCTAssertEqual(try Data(contentsOf: source), png)
  }

  func testInternalDragGuardOutlastsDropWithoutClearingNextDrag() async {
    let delivery = DeliveryEngine.shared
    defer { delivery.isInternalDragActive = false }

    let first = delivery.beginInternalDrag()
    let firstCleanup = Task { await delivery.endInternalDrag(generation: first) }
    XCTAssertTrue(delivery.isInternalDragActive)

    let second = delivery.beginInternalDrag()
    await firstCleanup.value
    XCTAssertTrue(delivery.isInternalDragActive)

    await delivery.endInternalDrag(generation: second)
    XCTAssertFalse(delivery.isInternalDragActive)
  }

  func testDropCoordinatesUsePrimaryScreenHeight() {
    XCTAssertEqual(DeliveryEngine.cgPoint(fromAppKitPoint: NSPoint(x: 240, y: 650), primaryScreenHeight: 900),
                   CGPoint(x: 240, y: 250))
    XCTAssertEqual(DeliveryEngine.cgPoint(fromAppKitPoint: NSPoint(x: -120, y: 1050), primaryScreenHeight: 900),
                   CGPoint(x: -120, y: -150))
  }

  func testTrailingTextSkipsFinderMissingBundleAndOwnApp() {
    XCTAssertTrue(DeliveryEngine.shouldSkipTrailingTextPaste(forBundleIdentifier: nil))
    XCTAssertTrue(DeliveryEngine.shouldSkipTrailingTextPaste(forBundleIdentifier: "com.apple.finder"))
    XCTAssertTrue(DeliveryEngine.shouldSkipTrailingTextPaste(forBundleIdentifier: Bundle.main.bundleIdentifier))
    XCTAssertTrue(DeliveryEngine.shouldSkipTrailingTextPaste(
      forBundleIdentifier: "top.jaxcn.buffer", ownBundleIdentifier: "top.jaxcn.buffer"
    ))
    for bundleId in ["com.tencent.xinWeChat", "com.google.Chrome", "com.todesktop.230313mzl4w4u92"] {
      XCTAssertFalse(DeliveryEngine.shouldSkipTrailingTextPaste(forBundleIdentifier: bundleId))
    }
  }

  func testMixedDropFollowUpPlans() {
    let chrome = DeliveryEngine.ExternalDropTarget(pid: 100, bundleIdentifier: "com.google.Chrome", localizedName: "Chrome")
    let finder = DeliveryEngine.ExternalDropTarget(pid: 200, bundleIdentifier: "com.apple.finder", localizedName: "Finder")

    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: false, trailingText: "正文", target: chrome, axTrusted: true), .none)
    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: true, trailingText: nil, target: chrome, axTrusted: true), .none)
    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: true, trailingText: " \n", target: chrome, axTrusted: false), .none)
    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: true, trailingText: "正文", target: nil, axTrusted: true), .skipFinderOrDesktop)
    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: true, trailingText: "正文", target: finder, axTrusted: false), .skipFinderOrDesktop)
    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: true, trailingText: "正文", target: chrome, axTrusted: true),
                   .autoPasteTrailingText(target: chrome))
    XCTAssertEqual(DeliveryEngine.mixedDropFollowUpPlan(hadFiles: true, trailingText: "正文", target: chrome, axTrusted: false),
                   .copyTextAndPromptAccessibility(targetName: "Chrome"))
  }

  func testMixedDropAccessibilityTipClearsOnDeactivation() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    let module = runtime.bufferModule
    let regular = try XCTUnwrap(module.createCard(text: "普通投递", pendingAttachments: []))
    let attachment = try XCTUnwrap(module.ingestPendingImageData(fixturePNG()))
    let mixed = try XCTUnwrap(module.createCard(text: "正文", pendingAttachments: [attachment]))

    module.markCardDeliveredExternally(itemId: regular.id)
    XCTAssertFalse(module.showAccessibilityTipForMixedDrop)
    module.markCardDeliveredExternally(itemId: mixed.id, needsAccessibilityForText: true)
    XCTAssertTrue(module.showAccessibilityTipForMixedDrop)
    XCTAssertEqual(module.canvasItems.first { $0.id == mixed.id }?.sentCount, 1)
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: false)
    XCTAssertFalse(module.showAccessibilityTipForMixedDrop)
  }

  func testNativeDragPrimaryPasteboardSeparatesFilesFromText() throws {
    let fileURL = URL(fileURLWithPath: "/tmp/拖放附件.png")
    let rowType = NativeBufferDragHandleNSView.internalRowType
    let mixed = NativeBufferDragHandleNSView.primaryPasteboardItem(itemId: "mixed", fileURL: fileURL, text: "正文")
    let pasteboardTag = UTTagClass(rawValue: "com.apple.nspboard-type")
    let filenames = try XCTUnwrap(mixed.types.first { type in
      UTType(type.rawValue)?.tags[pasteboardTag]?.contains("NSFilenamesPboardType") == true
    })
    XCTAssertEqual(Set(mixed.types), Set([.fileURL, filenames, rowType]))
    XCTAssertEqual(mixed.string(forType: rowType), "mixed")
    XCTAssertEqual(mixed.string(forType: .fileURL), fileURL.absoluteString)
    XCTAssertEqual(mixed.propertyList(forType: filenames) as? [String], [fileURL.path])
    XCTAssertNil(mixed.string(forType: .string))

    let textOnly = NativeBufferDragHandleNSView.primaryPasteboardItem(itemId: "text", fileURL: nil, text: "只拖正文")
    XCTAssertEqual(Set(textOnly.types), Set([.string, rowType]))
    XCTAssertEqual(textOnly.string(forType: rowType), "text")
    XCTAssertEqual(textOnly.string(forType: .string), "只拖正文")
  }

  func testFailedBellySaveKeepsCardAndManagedAttachment() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let root = runtime.capabilityContext.modulesRootDirectory
    let vault = AttachmentVault(baseDirectory: root)
    let attachment = try vault.ingestImageData(fixturePNG())
    let card = BufferItem(attachments: [attachment], bucketId: BufferItem.bellyBucketId)
    let store = BufferStore(
      persistence: RejectingBufferPersistence(snapshot: BufferSnapshot(items: [card])),
      attachmentCleaner: SandboxedAttachmentFileCleaner(allowedRoots: [vault.attachmentsDirectory, vault.thumbnailsDirectory])
    )

    store.emptyBelly()

    XCTAssertEqual(store.bellyItems.map(\.id), [card.id])
    XCTAssertTrue(FileManager.default.fileExists(atPath: attachment.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(attachment.thumbnailPath)))
    XCTAssertEqual(store.diagnostics.last?.code, "buffer_persist_failed")
  }

  func testBufferEffectsKeepTheGPUSpritePath() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    defer {
      stage.setActive(false)
      runtime.stop()
    }
    runtime.kernel.start()
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    stage.setActive(true)
    let view = try XCTUnwrap(stage.primaryActorPanel?.petView)
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    stage.setDropHoverAura(true)
    stage.emitParticles(.travelingGlow)
    stage.emitParticles(.outwardRipple)
    stage.triggerCelebrationSparks()
    XCTAssertTrue(view.isUsingGPUFastPathNow)
    XCTAssertTrue(runtime.bufferModule.ingestDrop(text: "收下", fileURLs: [], images: [], fromDesktopPet: false))
    XCTAssertEqual(runtime.autonomyController.currentPrimaryIntent, "emotion.happy")
    XCTAssertTrue(runtime.autonomyController.auditLog.contains {
      $0.source == "充能工作台" && $0.headline.hasSuffix("plugin.buffer.ingest")
    })
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: false)
    XCTAssertTrue(view.isUsingGPUFastPathNow)
  }

  func testFeedbackLeavesReminderDanceLiftAndFocusAlone() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let pet = runtime.autonomyController
    let module = runtime.bufferModule
    let cards = PetChoiceBubbleController.shared
    defer {
      cards.dismissReminderCard()
      runtime.floatingStage.setActive(false)
      runtime.stop()
    }
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    runtime.floatingStage.setActive(true)
    XCTAssertTrue(pet.canPlayPluginFeedbackAnimation())
    runtime.capabilityContext.isMiniGameSessionActive = true
    XCTAssertFalse(pet.canPlayPluginFeedbackAnimation())
    XCTAssertTrue(module.ingestDrop(text: "游戏中收下", fileURLs: [], images: [], fromDesktopPet: false))
    XCTAssertEqual(pet.currentPrimaryIntent, "idle.front")
    runtime.capabilityContext.isMiniGameSessionActive = false
    cards.presentReminderCard(spec: .init(title: "喝水", message: "喝口水吧", primaryLabel: "好", isStrict: false),
                             anchorFrame: NSRect(x: 100, y: 100, width: 196, height: 196),
                             theme: runtime.themeController) { _ in }
    let reminderKind = cards.activeCardKind
    XCTAssertNotEqual(reminderKind, .none)
    XCTAssertFalse(pet.canPlayPluginFeedbackAnimation())
    let first = try XCTUnwrap(module.createCard(text: "吞下", pendingAttachments: []))
    module.swallowCard(itemId: first.id, source: "测试")
    let second = try XCTUnwrap(module.createCard(text: "发出", pendingAttachments: []))
    module.markCardDeliveredExternally(itemId: second.id)
    XCTAssertEqual(cards.activeCardKind, reminderKind)
    XCTAssertEqual(pet.currentPrimaryIntent, "idle.front")
    cards.dismissReminderCard()

    pet.triggerManualState("dance.hip", suppressThought: true)
    XCTAssertEqual(pet.currentPrimaryIntent, "dance.hip")
    XCTAssertFalse(pet.canPlayPluginFeedbackAnimation())
    pet.playPluginOneShotFeedback("plugin.buffer.swallow", source: "测试")
    XCTAssertTrue(module.ingestDrop(text: "跳舞时收下", fileURLs: [], images: [], fromDesktopPet: false))
    XCTAssertEqual(pet.currentPrimaryIntent, "dance.hip")

    pet.handlePickupStart(at: .zero)
    XCTAssertFalse(pet.canPlayPluginFeedbackAnimation())
    pet.handlePickupDrop(at: .zero)
    pet.updateFocusProtectionEnabled(true)
    pet.setSimulatedFocusLocked(true)
    XCTAssertTrue(pet.isFocusProtectedNow)
    XCTAssertFalse(pet.canPlayPluginFeedbackAnimation())
  }

  func testShakeAccumulatesSmallDeltasAndRequiresThreeQuickWideReversals() {
    var tracker = DesktopLiftShakeTracker()
    tracker.reset(at: 0, now: 0)
    for (index, x) in [10, 20, 30, 40, 30, 20, 10, 0, 11, 22, 33, 44, 33, 22, 11].enumerated() {
      XCTAssertFalse(tracker.sample(x: CGFloat(x), now: Double(index + 1) * 0.035))
    }
    XCTAssertTrue(tracker.sample(x: 0, now: 0.56))
    for (index, x) in [40, 0, 40, 0].enumerated() {
      XCTAssertFalse(tracker.sample(x: CGFloat(x), now: 0.65 + Double(index) * 0.09))
    }
    tracker.reset(at: 0, now: 3)
    for (index, x) in [37, 0, 37, 0, 37, 0].enumerated() {
      XCTAssertFalse(tracker.sample(x: CGFloat(x), now: 3.05 + Double(index) * 0.05))
    }
    tracker.reset(at: 0, now: 5)
    for (index, x) in [40, 0, 40, 0].enumerated() {
      XCTAssertFalse(tracker.sample(x: CGFloat(x), now: 5.5 + Double(index) * 0.5))
    }
  }

  func testWorkbenchAndBellyRenderAtBothWidthsAndThemes() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let module = runtime.bufferModule
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    XCTAssertTrue(BufferChargeSnapshotFixtures.seed(module: module, in: runtime.capabilityContext.modulesRootDirectory))
    XCTAssertEqual(module.canvasItems.count, 2)
    XCTAssertEqual(module.bellyItems.count, 1)
    XCTAssertEqual(module.canvasItems.first?.attachments.map(\.kind), [.image, .file])
    let output = ProcessInfo.processInfo.environment["JAX_BUFFER_CHARGE_SNAPSHOTS"]
    if let output { try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true) }

    let window = BufferWindowController(
      settingsStore: runtime.settingsStore, themeController: runtime.themeController,
      capabilityRegistry: runtime.capabilityRegistry
    )
    runtime.capabilityContext.hostWindowProvider = { [weak window] in window?.panel }
    defer { window.panel.close() }
    window.selectInspectorTab(route)
    XCTAssertEqual(window.activeInspectorTab, "buffer")
    let folder = URL(fileURLWithPath: output ?? runtime.capabilityContext.modulesRootDirectory.path)
    for (themeID, prefix) in [("morning_cream", "light"), ("midnight_frog", "dark")] {
      runtime.settingsStore.update { $0.petPresentation.selectedThemeId = themeID }
      window.applyTheme(runtime.themeController.activeTheme)
      for width in [520, 480] {
        var images: [Data] = []
        window.panel.setContentSize(NSSize(width: width, height: 560))
        for (mode, name, showHint) in [
          (BufferChargeDashboardView.Mode.workbench, "buffer", false),
          (.workbench, "buffer_mixed_drop_tip", true),
          (.belly, "buffer_belly", true),
        ] {
          module.snapshotMode = mode
          module.showAccessibilityTipForMixedDrop = showHint
          RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.040))
          let url = folder.appendingPathComponent("\(prefix)_\(name)_\(width).png")
          XCTAssertTrue(window.captureContentSnapshotPNG(to: url))
          let png = try Data(contentsOf: url)
          let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
          XCTAssertEqual(bitmap.size.width, CGFloat(width))
          XCTAssertGreaterThan(png.count, 8_000)
          images.append(png)
        }
        XCTAssertNotEqual(images[0], images[1])
        XCTAssertNotEqual(images[0], images[2])
      }
    }
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: false)
    XCTAssertEqual(window.activeInspectorTab, "settings")
  }

  func testSnapshotFixtureUsesPNGWhenBrandIconIsMissing() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let module = runtime.bufferModule
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    let directory = runtime.capabilityContext.modulesRootDirectory

    XCTAssertTrue(BufferChargeSnapshotFixtures.seed(module: module, in: directory, iconData: { nil }))
    let card = try XCTUnwrap(module.canvasItems.first)
    XCTAssertEqual(card.attachments.map(\.kind), [.image, .file])
    let image = try XCTUnwrap(card.attachments.first)
    let png = try Data(contentsOf: URL(fileURLWithPath: image.path))
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
    XCTAssertEqual(bitmap.pixelsWide, 32)
    XCTAssertEqual(bitmap.pixelsHigh, 32)
  }

  func testAttachmentOnlyCardBackgroundHitsNativeDragHandle() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let module = runtime.bufferModule
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    let attachment = try XCTUnwrap(module.ingestPendingImageData(fixturePNG()))
    let card = try XCTUnwrap(module.createCard(text: "", pendingAttachments: [attachment]))
    let window = BufferWindowController(
      settingsStore: runtime.settingsStore, themeController: runtime.themeController,
      capabilityRegistry: runtime.capabilityRegistry
    )
    runtime.capabilityContext.hostWindowProvider = { [weak window] in window?.panel }
    defer { window.panel.close() }
    window.selectInspectorTab(route)
    window.panel.setContentSize(NSSize(width: 480, height: 560))
    let content = try XCTUnwrap(window.panel.contentView)
    content.layoutSubtreeIfNeeded()

    func dragHandles(in view: NSView) -> [NativeBufferDragHandleNSView] {
      if let handle = view as? NativeBufferDragHandleNSView { return [handle] }
      return view.subviews.flatMap { dragHandles(in: $0) }
    }

    let handles = dragHandles(in: content)
    XCTAssertEqual(handles.count, 1)
    let handle = try XCTUnwrap(handles.first)
    XCTAssertEqual(handle.handle?.item.id, card.id)
    let bounds = handle.bounds
    XCTAssertGreaterThan(bounds.width, 300)
    XCTAssertGreaterThan(bounds.height, 40)
    let padding = NSPoint(x: bounds.maxX - 3, y: bounds.minY + 3)
    let besideChip = NSPoint(x: bounds.maxX - 30, y: bounds.maxY - 20)
    for point in [padding, besideChip] {
      XCTAssertTrue(content.hitTest(handle.convert(point, to: content.superview)) === handle)
    }
    let chip = NSPoint(x: bounds.minX + 24, y: besideChip.y)
    XCTAssertFalse(content.hitTest(handle.convert(chip, to: content.superview)) === handle)

    let location = handle.convert(besideChip, to: nil)
    func doubleClickEvent(_ type: NSEvent.EventType) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [], timestamp: 0,
        windowNumber: window.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1
      ))
    }
    handle.mouseDown(with: try doubleClickEvent(.leftMouseDown))
    handle.mouseUp(with: try doubleClickEvent(.leftMouseUp))
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.040))
    XCTAssertTrue(dragHandles(in: content).isEmpty)
    XCTAssertEqual(module.canvasItems.first?.attachments, [attachment])
  }

  func testComposePostSwallowTieredFeedbackBellyPokeAndExternalDropFX() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let module = runtime.bufferModule
    let stage = runtime.floatingStage
    let fx = ClayBufferFXController.shared
    let audio = NativeAudioPlayer.shared
    audio.suppressesHardwarePlaybackForTesting = true
    fx.resetTestingState()
    defer {
      audio.suppressesHardwarePlaybackForTesting = false
      fx.resetTestingState()
      stage.setActive(false)
      runtime.stop()
    }

    runtime.kernel.start()
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    stage.setActive(true)
    let view = try XCTUnwrap(stage.primaryActorPanel?.petView)
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    // 1. User-facing compose triggers audio, highlight & GPU ingest aura
    let composed = try XCTUnwrap(module.commitComposedCard(text: "给输入框准备的一段文字", pendingAttachments: []))
    XCTAssertEqual(module.lastCreatedItemId, composed.id)
    XCTAssertEqual(audio.lastPlayedPluginAudioForTesting?.cueKey, "swallow")
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    // 2. External drop records landing FX at exact cursor point + stamps workbench card
    let dropPt = NSPoint(x: 640, y: 420)
    let beforeStamp = module.deliveredStampRevision
    module.markCardDeliveredExternally(
      itemId: composed.id,
      needsAccessibilityForText: false,
      dropScreenPoint: dropPt,
      targetAppName: "微信"
    )
    XCTAssertEqual(module.deliveredStampRevision, beforeStamp + 1)
    XCTAssertEqual(module.lastDeliveredItemId, composed.id)
    XCTAssertEqual(fx.lastExternalDropFXForTesting, .init(screenPoint: dropPt, targetAppName: "微信", needsAccessibilityForText: false))
    XCTAssertEqual(audio.lastPlayedPluginAudioForTesting?.cueKey, "deliver")

    // 3. Swallow triggers 3D black-hole suction vortex + belly bounce + tiered post-swallow fullness feedback
    let beforeBounce = module.bellyBounceRevision
    module.swallowCard(itemId: composed.id, source: "充能卡片", launchFromScreenPoint: NSPoint(x: 300, y: 300))
    XCTAssertEqual(module.bellyBounceRevision, beforeBounce + 1)
    XCTAssertEqual(module.bellyFullnessTier, .cozy)
    XCTAssertEqual(module.lastPostSwallowTierForTesting, .cozy)
    for frame in 0...98 {
      if frame > 0 { view.tick(dt: 1.0 / 60, blackboard: runtime.kernel.blackboard) }
      XCTAssertEqual(view.committedBodyFrame, frame)
      let active = (24..<96).contains(frame)
      XCTAssertEqual(view.isOverlayActive, active)
      XCTAssertEqual(view.committedOverlayFrame, active ? frame - 24 : nil)
      if active { XCTAssertEqual(view.lastOverlayChannel, BufferChargeEffects.swallow.channel) }
    }
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    // 4. Poking within 6s of swallowing triggers belly-poke easter egg once, then falls back cleanly
    XCTAssertTrue(module.handleRecentSwallowBellyPoke())
    XCTAssertFalse(module.handleRecentSwallowBellyPoke())

    // 5. Strict open-panel-only shake build-up & shake-to-spit triggers mouth-anchored spit vortex & direct flight into open panel!
    XCTAssertFalse(module.handleDesktopLiftShakeProgress(step: 1), "Closed Buffer panel must not build up shake-to-spit")
    XCTAssertFalse(module.handleDesktopPetShaken(), "Closed Buffer panel must refuse shake-to-spit")

    module.isBufferPanelOpenProvider = { true }
    module.bufferOpenPanelDestinationProvider = { NSPoint(x: 920, y: 510) }
    XCTAssertTrue(module.handleDesktopLiftShakeProgress(step: 1))
    XCTAssertTrue(module.handleDesktopLiftShakeProgress(step: 2))
    XCTAssertTrue(module.handleDesktopPetShaken())
    XCTAssertTrue(module.canvasItems.contains { $0.id == composed.id })
    XCTAssertNil(fx.quickSpitItemIdForTesting, "When Buffer panel is open, spat card flies straight into panel without duplicate quick-spit toast")
    XCTAssertEqual(fx.lastFlightDirectionForTesting, .fromPet)
    XCTAssertEqual(view.lastOverlayChannel, BufferChargeEffects.spit.channel)
    XCTAssertTrue(view.isOverlayActive)
    XCTAssertTrue(view.isUsingGPUFastPathNow)
    module.handleDesktopLiftShakeSessionEnded()

    // 6. Snug & stuffed tiers when belly fills up (4..6 -> snug, 7+ -> stuffed)
    for idx in 1...7 {
      let c = try XCTUnwrap(module.createCard(text: "库存卡片 \(idx)", pendingAttachments: []))
      module.swallowCard(itemId: c.id, source: "测试")
      if idx == 4 { XCTAssertEqual(module.bellyFullnessTier, .snug) }
      if idx == 7 { XCTAssertEqual(module.bellyFullnessTier, .stuffed) }
    }
    XCTAssertEqual(module.lastPostSwallowTierForTesting, .stuffed)
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    // 7. Auto-swallow after delivery also triggers belly bounce & post-swallow feedback
    let autoCard = try XCTUnwrap(module.createCard(text: "发完自动吞", pendingAttachments: []))
    module.autoSwallowAfterDelivery = true
    let bounceBeforeAuto = module.bellyBounceRevision
    module.markCardDeliveredExternally(itemId: autoCard.id, dropScreenPoint: NSPoint(x: 500, y: 360), targetAppName: "Cursor")
    XCTAssertEqual(module.bellyBounceRevision, bounceBeforeAuto + 1)
    XCTAssertTrue(module.bellyItems.contains { $0.id == autoCard.id })

    // 8. All 12 reviewed original-meme 60fps expansion poses are unlocked & playable (unbuilt typingWork remains hidden)
    XCTAssertEqual(
      NaiwaExpansionPoseCatalog.playableOptions(in: runtime.kernel.packRegistry, formId: form).map(\.id),
      [
        NaiwaExpansionPoseCatalog.chinRestStand,
        NaiwaExpansionPoseCatalog.chinRestSquat,
        NaiwaExpansionPoseCatalog.chinRestProne,
        NaiwaExpansionPoseCatalog.cheekRest,
        NaiwaExpansionPoseCatalog.kungfu,
        NaiwaExpansionPoseCatalog.battleStance,
        NaiwaExpansionPoseCatalog.highKick,
        NaiwaExpansionPoseCatalog.shadowBox,
        NaiwaExpansionPoseCatalog.greenGloves,
        NaiwaExpansionPoseCatalog.defiance,
        NaiwaExpansionPoseCatalog.fingerWag,
        NaiwaExpansionPoseCatalog.armsCrossed,
      ]
    )

    // 9. Disabling Buffer Charge plugin cleanly stops & clears active black-hole vortex overlay
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: false)
    XCTAssertFalse(view.isOverlayActive)
    XCTAssertTrue(view.isUsingGPUFastPathNow)
  }

  func testBufferCoupledApproach60sFreshnessWindowAndContinuousShakeToSpit() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let module = runtime.bufferModule
    let stage = runtime.floatingStage
    let audio = NativeAudioPlayer.shared
    let priorSuppress = audio.suppressesHardwarePlaybackForTesting
    audio.suppressesHardwarePlaybackForTesting = true
    defer {
      audio.suppressesHardwarePlaybackForTesting = priorSuppress
      stage.setActive(false)
      runtime.stop()
    }
    runtime.kernel.start()
    runtime.capabilityRegistry.setModuleEnabled(moduleID, enabled: true)
    stage.setActive(true)
    let view = try XCTUnwrap(stage.primaryActorPanel?.petView)
    let store = try XCTUnwrap(module.store)

    // 1. Store-level 60s freshness window: old (>60s) card stays digested in belly while fresh (<=60s) cards spit LIFO!
    let t0: Int64 = 1_000_000
    let oldCard = try XCTUnwrap(store.createItem(text: "超过一分钟的旧卡"))
    store.swallowItems(ids: [oldCard.id], nowMs: t0)
    let fresh1 = try XCTUnwrap(store.createItem(text: "刚吃进去的卡 1"))
    store.swallowItems(ids: [fresh1.id], nowMs: t0 + 40_000)
    let fresh2 = try XCTUnwrap(store.createItem(text: "刚吃进去的卡 2"))
    store.swallowItems(ids: [fresh2.id], nowMs: t0 + 55_000)

    let checkNow = t0 + 65_000 // oldCard is 65s old (>60s), fresh1 is 25s old, fresh2 is 10s old
    XCTAssertEqual(store.freshBellyItems(withinMs: 60_000, nowMs: checkNow).map(\.id), [fresh2.id, fresh1.id])

    // 2. Closed panel strictly blocks shake-to-spit even with fresh cards inside belly
    module.isBufferPanelOpenProvider = { false }
    XCTAssertFalse(module.handleDesktopLiftShakeProgress(step: 1, nowMs: checkNow))
    XCTAssertFalse(module.handleDesktopPetShaken(nowMs: checkNow))
    XCTAssertEqual(module.bellyItems.count, 3)

    // 3. Open panel allows continuous multi-spit for fresh1 & fresh2, then puffs empty air rings while leaving oldCard digested!
    module.isBufferPanelOpenProvider = { true }
    module.bufferOpenPanelDestinationProvider = { NSPoint(x: 840, y: 460) }
    XCTAssertTrue(module.handleDesktopLiftShakeProgress(step: 2, nowMs: checkNow))
    XCTAssertTrue(module.handleDesktopPetShaken(nowMs: checkNow))
    XCTAssertEqual(module.canvasItems.first?.id, fresh2.id)
    XCTAssertTrue(module.handleDesktopPetShaken(nowMs: checkNow + 700))
    XCTAssertEqual(module.canvasItems.first?.id, fresh1.id)

    // Only oldCard remains in belly (>60s old): continuing same shake puffs empty white air rings, never spits oldCard!
    XCTAssertTrue(module.handleDesktopPetShaken(nowMs: checkNow + 1_400))
    XCTAssertEqual(module.lastShakeEmptyAirPuffCountForTesting, 1)
    XCTAssertEqual(module.bellyItems.map(\.id), [oldCard.id])

    // After releasing pet, a new shake session with only >60s oldCard gives digested hint and returns false
    module.handleDesktopLiftShakeSessionEnded()
    XCTAssertFalse(module.handleDesktopPetShaken(nowMs: checkNow + 5_000))
    XCTAssertEqual(module.bellyItems.map(\.id), [oldCard.id])

    // 4. DesktopLiftShakeTracker continuous multi-spit while held aloft:
    //    3 reversals for 1st spit, >=0.58s cooldown, then 2 reversals for 2nd & 3rd continuous spits!
    var tracker = DesktopLiftShakeTracker()
    tracker.reset(at: 0, now: 0.0)
    // 1st spit requires 3 wide (>=38pt) reversals
    XCTAssertFalse(tracker.sample(x: 42, now: 0.05))
    XCTAssertFalse(tracker.sample(x: 0, now: 0.12))  // rev 1
    XCTAssertFalse(tracker.sample(x: 42, now: 0.20)) // rev 2
    XCTAssertTrue(tracker.sample(x: 0, now: 0.28))   // rev 3 -> 1st spit!
    // Cooldown (<0.58s) blocks too-fast continuous spit while accumulating reversals
    XCTAssertFalse(tracker.sample(x: 42, now: 0.40))
    XCTAssertFalse(tracker.sample(x: 0, now: 0.50))
    XCTAssertFalse(tracker.sample(x: 42, now: 0.60))
    // Crossing >=0.58s cooldown (0.88 - 0.28 = 0.60s) immediately triggers 2nd continuous spit on the next wide reversal!
    XCTAssertTrue(tracker.sample(x: 0, now: 0.88))   // 2nd continuous spit!
    // After >=0.58s (t >= 1.46), a fresh swing + 2 wide reversals trigger 3rd continuous spit!
    XCTAssertFalse(tracker.sample(x: 44, now: 0.96)) // establish direction +1
    XCTAssertFalse(tracker.sample(x: 0, now: 1.58))  // reversal 1
    XCTAssertTrue(tracker.sample(x: 44, now: 1.66))  // reversal 2 -> 3rd continuous spit!
    // Releasing pet restores strict 3-reversal threshold
    tracker.resetLiftSession()
    tracker.reset(at: 0, now: 3.0)
    XCTAssertFalse(tracker.sample(x: 44, now: 3.05))
    XCTAssertFalse(tracker.sample(x: 0, now: 3.12))
    XCTAssertFalse(tracker.sample(x: 44, now: 3.20))
    XCTAssertTrue(tracker.sample(x: 0, now: 3.28))

    // 5. Live drag-approach Eager vs Tsundere alternation keeps GPU fast path active & clears cleanly
    module.handleDesktopDropApproachChanged(approaching: true, isInternalCard: true, directionX: 1.0)
    let firstMode = try XCTUnwrap(module.lastApproachWasTsundereForTesting)
    XCTAssertTrue(view.isUsingGPUFastPathNow)
    module.handleDesktopDropApproachChanged(approaching: false, isInternalCard: true, directionX: 0.0)
    module.handleDesktopDropApproachChanged(approaching: true, isInternalCard: true, directionX: -1.0)
    let secondMode = try XCTUnwrap(module.lastApproachWasTsundereForTesting)
    XCTAssertNotEqual(firstMode, secondMode, "Drag-approach attitude must alternate between Eager and Tsundere")
    module.handleDesktopDropApproachChanged(approaching: false, isInternalCard: true, directionX: 0.0)
    XCTAssertTrue(view.isUsingGPUFastPathNow)
  }


  private func fixturePNG() throws -> Data {
    let url = try AssetRootLocator.current.get().brand
    return try Data(contentsOf: url)
  }
}


private struct RejectingBufferPersistence: BufferPersistence {
  let snapshot: BufferSnapshot

  func load() throws -> BufferSnapshot? { snapshot }
  func save(_ snapshot: BufferSnapshot) throws { throw CocoaError(.fileWriteOutOfSpace) }
}
