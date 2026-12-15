import BufferDomain
import Cocoa
import ImageIO
import Observation
import PetCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
public final class BufferChargeCapabilityModule: PetCapabilityModule {
  public let descriptor = CapabilityModuleDescriptor(
    id: CapabilityModuleId.bufferCharge,
    displayName: "Buffer 充能",
    tagline: "随手收下文字、截图和文件",
    detailDescription: "把卡片拖到其他应用投递，或拖给奶蛙收进肚皮。",
    categoryLabel: "工作台",
    iconKind: .chargeSpark,
    defaultEnabled: false
  )
  public let supportsDesktopQuickAdd = false
  public let acceptsExternalDrop = true
  public var isActive: Bool { store != nil }
  public private(set) var store: BufferStore?
  public var showAccessibilityTipForMixedDrop = false
  public private(set) var bellyBounceRevision: Int = 0
  public private(set) var deliveredStampRevision: Int = 0
  public private(set) var lastDeliveredItemId: String?
  public private(set) var lastCreatedItemId: String?
  public private(set) var lastPostSwallowTierForTesting: BufferBellyFullnessTier?
  private(set) var activationID: UUID?
  var snapshotMode: BufferChargeDashboardView.Mode?

  @ObservationIgnored private weak var runtimeContext: CapabilityRuntimeContext?
  @ObservationIgnored private var snapshotURL: URL?
  @ObservationIgnored private var vault: AttachmentVault?
  @ObservationIgnored private var cleaner: SandboxedAttachmentFileCleaner?
  @ObservationIgnored private var pendingByID: [String: BufferAttachment] = [:]
  @ObservationIgnored private var highlightTask: Task<Void, Never>?
  @ObservationIgnored private var deliveredHighlightTask: Task<Void, Never>?
  @ObservationIgnored private var createdHighlightTask: Task<Void, Never>?
  private struct PendingSpitChoreography {
    let token: UUID
    var vortexTriggered: Bool
    var burstTriggered: Bool
    let fireBurst: @MainActor () -> Void
  }

  /// Strict 60-second freshness window after swallowing during which vigorous shaking spits cards back out.
  public static let shakeSpitFreshnessWindowMs: Int64 = 60_000

  /// Gate provider: returns `true` ONLY while ANY Buffer Charge panel is open
  /// (Main workspace Buffer tab OR Persistent Quick Panel Level-1 Buffer surface OR Level-2 Buffer flyout).
  @ObservationIgnored public var isBufferPanelOpenProvider: (() -> Bool)?
  /// Target screen point of the currently open Buffer Charge panel so spat cards fly straight into it.
  @ObservationIgnored public var bufferOpenPanelDestinationProvider: (() -> NSPoint?)?
  public private(set) var lastShakeEmptyAirPuffCountForTesting: Int = 0
  public private(set) var lastApproachWasTsundereForTesting: Bool? = nil

  /// Frame-accurate beat anchors for 60fps `buffer_spit.webp` (278f) synchronized with `buffer_vortex_spit.webp` (90f, singularity burst at f=42).
  private static let spitVortexLaunchFrame: Int = 72
  private static let spitSingularityBurstFrame: Int = 114

  @ObservationIgnored private var postSwallowTask: Task<Void, Never>?
  @ObservationIgnored private var autoSwallowFlightTask: Task<Void, Never>?
  @ObservationIgnored private var pendingSpit: PendingSpitChoreography?
  @ObservationIgnored private var pendingSpitFallbackTask: Task<Void, Never>?
  @ObservationIgnored private var recentSwallowPokeUntilMs: Int64 = 0
  @ObservationIgnored private var lastHoverBubbleMs: Int64 = 0
  @ObservationIgnored private var lastShakeWarningMs: Int64 = 0
  @ObservationIgnored private var lastShakeDigestedHintMs: Int64 = 0
  @ObservationIgnored private var lastShakeEmptyAirMs: Int64 = 0
  @ObservationIgnored private var continuousShakeSpitCount: Int = 0
  @ObservationIgnored private var approachPersonaCounter: Int = 0
  @ObservationIgnored private var isApproachingInCurrentDrag: Bool = false
  @ObservationIgnored private var activeApproachTsundere: Bool = false
  @ObservationIgnored private var disabledHintCache: (loaded: Bool, value: String?) = (false, nil)

  public init() {}

  private enum Feedback: String, CaseIterable {
    case ingest, swallow, deliver, spit
    var intent: String { "plugin.buffer.\(rawValue)" }
  }

  private static let pluginSceneScripts = Feedback.allCases.map { feedback in
    let poke: SceneInputPolicy
    switch feedback {
    case .swallow, .deliver:
      poke = .tactileReaction(SceneTactileReactionSpec(
        jellyStrength: 0.22, bubbleTone: .speech, lines: [],
        dialogueKey: "buffer.poke.\(feedback.rawValue)", cooldownMs: 850
      ))
    default:
      poke = .ignore
    }
    return PetSceneScript(
      intentId: feedback.intent, displayName: "充能", playbackKind: .oneShot,
      pokePolicy: poke, petRubPolicy: .ignore, qbePolicy: nil
    )
  }

  func bindRuntime(_ context: CapabilityRuntimeContext) {
    snapshotURL = context.modulesRootDirectory.appendingPathComponent(descriptor.id)
      .appendingPathComponent("buffer_v2.json")
    disabledHintCache = (false, nil)
  }

  public func activate(context: CapabilityRuntimeContext) {
    guard !isActive, let pack = context.pluginPackDirectory(for: descriptor.id),
          context.mountPluginAssets(moduleId: descriptor.id, packDirectory: pack,
                                    sceneScripts: Self.pluginSceneScripts) else { return }
    bindRuntime(context)
    let directory = context.dataDirectory(for: descriptor.id)
    let vault = AttachmentVault(baseDirectory: directory)
    let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [vault.attachmentsDirectory, vault.thumbnailsDirectory])
    let persistence = FileBufferPersistence(fileURL: directory.appendingPathComponent("buffer_v2.json"))
    self.runtimeContext = context
    self.vault = vault
    self.cleaner = cleaner
    activationID = UUID()
    store = BufferStore(persistence: persistence, attachmentCleaner: cleaner)
    context.autonomyController?.onPluginOneShotFrameAdvanced = { [weak self] intentId, frameIndex in
      self?.handlePluginOneShotFrameAdvanced(intentId: intentId, frameIndex: frameIndex)
    }
    context.autonomyController?.onPluginOneShotEnded = { [weak self] intentId in
      self?.handlePluginOneShotEnded(intentId: intentId)
    }
  }

  public func deactivate(context: CapabilityRuntimeContext) {
    showAccessibilityTipForMixedDrop = false
    guard isActive else { return }
    highlightTask?.cancel()
    highlightTask = nil
    deliveredHighlightTask?.cancel()
    deliveredHighlightTask = nil
    createdHighlightTask?.cancel()
    createdHighlightTask = nil
    postSwallowTask?.cancel()
    postSwallowTask = nil
    autoSwallowFlightTask?.cancel()
    autoSwallowFlightTask = nil
    pendingSpitFallbackTask?.cancel()
    pendingSpitFallbackTask = nil
    pendingSpit = nil
    context.autonomyController?.onPluginOneShotFrameAdvanced = nil
    context.autonomyController?.onPluginOneShotEnded = nil
    recentSwallowPokeUntilMs = 0
    continuousShakeSpitCount = 0
    isApproachingInCurrentDrag = false
    activeApproachTsundere = false
    lastShakeEmptyAirPuffCountForTesting = 0
    lastApproachWasTsundereForTesting = nil
    lastDeliveredItemId = nil
    lastCreatedItemId = nil
    lastPostSwallowTierForTesting = nil
    ClayBufferFXController.shared.cancelAll()
    context.floatingStage.clearBufferDropEffects()
    context.unmountPluginAssets(moduleId: descriptor.id)
    discardPendingAttachments(Array(pendingByID.values))
    store = nil
    activationID = nil
    snapshotMode = nil
    cleaner = nil
    vault = nil
    runtimeContext = nil
    disabledHintCache = (false, nil)
  }

  public var canvasItems: [BufferItem] { store?.canvasItems ?? [] }
  public var bellyItems: [BufferItem] { store?.bellyItems ?? [] }
  public var lastHighlightedItemId: String? { store?.lastHighlightedItemId }
  public var bellyFullnessTier: BufferBellyFullnessTier { BufferBellyFullnessTier(bellyCount: bellyItems.count) }
  private var stagedCount: Int { store?.stagedCanvasItems.count ?? 0 }

  public var autoSwallowAfterDelivery: Bool {
    get { store?.preferences.autoSwallowAfterDelivery ?? false }
    set { store?.preferences.autoSwallowAfterDelivery = newValue }
  }

  /// Low-level silent card creation (used by fixtures, tests, and internal ingest paths).
  @discardableResult
  public func createCard(text: String, pendingAttachments: [BufferAttachment]) -> BufferItem? {
    var seen: Set<String> = []
    let attachments = pendingAttachments.compactMap { seen.insert($0.id).inserted ? pendingByID[$0.id] : nil }
    guard let item = store?.createItem(text: text, attachments: attachments) else { return nil }
    for attachment in attachments { pendingByID.removeValue(forKey: attachment.id) }
    return item
  }

  /// User-facing manual card submission from the workbench or quick flyout composer with tactile audio,
  /// soft card highlight, and desktop Naiwa acknowledgement.
  @discardableResult
  public func commitComposedCard(text: String, pendingAttachments: [BufferAttachment], source: String = "充能工作台") -> BufferItem? {
    guard let item = createCard(text: text, pendingAttachments: pendingAttachments) else { return nil }
    markNewlyCreatedHighlight(item.id)
    if let stage = runtimeContext?.floatingStage, stage.isActive {
      stage.triggerBufferIngestAura()
    }
    playFeedback(.ingest, source: source, strength: 0.24)
    playAudio("swallow")
    speak("buffer.compose")
    return item
  }

  public func ingestPendingFiles(_ urls: [URL]) -> [BufferAttachment] {
    guard let vault else { return [] }
    let attachments = urls.compactMap { url -> BufferAttachment? in
      guard url.isFileURL else { return nil }
      let hasAccess = url.startAccessingSecurityScopedResource()
      defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
      return try? vault.ingestFile(at: url)
    }
    for attachment in attachments { pendingByID[attachment.id] = attachment }
    return attachments
  }

  public func ingestPendingImageData(_ data: Data) -> BufferAttachment? {
    guard let vault, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
          let ext = type.preferredFilenameExtension, CGImageSourceGetCount(source) > 0,
          let attachment = try? vault.ingestImageData(data, suggestedName: "截图.\(ext)") else { return nil }
    pendingByID[attachment.id] = attachment
    return attachment
  }

  func discardPendingAttachments(_ attachments: [BufferAttachment]) {
    let paths = attachments.compactMap { pendingByID.removeValue(forKey: $0.id) }.flatMap {
      [$0.path] + ($0.thumbnailPath.map { [$0] } ?? [])
    }
    cleaner?.deleteManagedFiles(at: paths)
  }

  public func ingestExternalDrop(text: String?, fileURLs: [URL], imageData: Data?, fromDesktopPet: Bool) -> Bool {
    ingestDrop(text: text, fileURLs: fileURLs, images: imageData.map { [$0] } ?? [], fromDesktopPet: fromDesktopPet)
  }

  func ingestDrop(text: String?, fileURLs: [URL], images: [Data], fromDesktopPet: Bool) -> Bool {
    guard isActive, !DeliveryEngine.shared.isInternalDragActive else { return false }
    return ingest(text: text, fileURLs: fileURLs, images: images,
                  source: fromDesktopPet ? "桌面投喂" : "充能工作台",
                  dialogueKey: fromDesktopPet ? "buffer.ingest.desktop" : nil)
  }

  public func handleExternalDrop(
    text: String?, fileURLs: [URL], imageData: Data?, screenPoint: NSPoint,
    onParasiteStage: Bool, context: CapabilityRuntimeContext
  ) -> Bool {
    guard !onParasiteStage else { return false }
    return ingestExternalDrop(text: text, fileURLs: fileURLs, imageData: imageData, fromDesktopPet: true)
  }

  public var isBufferPanelOpenNow: Bool {
    if let provider = isBufferPanelOpenProvider {
      return provider()
    }
    return runtimeContext?.hostWindowProvider?()?.isVisible == true
  }

  public func freshBellyItems(nowMs: Int64 = CoreClock.nowMs()) -> [BufferItem] {
    store?.freshBellyItems(withinMs: Self.shakeSpitFreshnessWindowMs, nowMs: nowMs) ?? []
  }

  public func handleDesktopDropApproachChanged(approaching: Bool, isInternalCard: Bool, directionX: CGFloat) {
    guard isActive else { return }
    guard let stage = runtimeContext?.floatingStage, stage.isActive else { return }
    if !approaching {
      isApproachingInCurrentDrag = false
      stage.setBufferDropApproach(active: false, tsundere: false, directionX: 0)
      return
    }
    if !isApproachingInCurrentDrag {
      isApproachingInCurrentDrag = true
      // Alternate naturally between Eager waiting and Tsundere deadpan ("爱给我吃不给，随便！")
      // (fuller belly biases slightly more toward tsundere!)
      approachPersonaCounter += 1
      let preferTsundere = (bellyFullnessTier == .snug || bellyFullnessTier == .stuffed)
        ? (approachPersonaCounter % 3 != 0)
        : (approachPersonaCounter % 2 == 0)
      activeApproachTsundere = preferTsundere
      lastApproachWasTsundereForTesting = preferTsundere

      let nowMs = CoreClock.nowMs()
      if (nowMs - lastHoverBubbleMs) >= 2_800 {
        lastHoverBubbleMs = nowMs
        if preferTsundere {
          stage.setPrimaryLivingEmotion("grumpy")
          speak("buffer.approach.tsundere", duration: 2.2)
          // When idle on free desktop, occasionally fold arms in iconic tsundere standoff!
          if let autonomy = runtimeContext?.autonomyController,
             autonomy.currentPrimaryIntent == "idle.front",
             !autonomy.isLiftedNow,
             !autonomy.isFocusProtectedNow,
             NaiwaExpansionPoseCatalog.isPlayable(
               NaiwaExpansionPoseCatalog.armsCrossed,
               in: runtimeContext!.kernel.packRegistry,
               formId: runtimeContext!.kernel.stateStore.profile.activeFormId
             ),
             approachPersonaCounter % 4 == 0 {
            autonomy.triggerManualState(NaiwaExpansionPoseCatalog.armsCrossed, source: "充能傲娇等待", suppressThought: true)
          }
        } else {
          stage.setPrimaryLivingEmotion("curious")
          speak(isInternalCard ? "buffer.hover.card" : "buffer.hover.external", duration: 2.1)
        }
      }
    }
    stage.setBufferDropApproach(active: true, tsundere: activeApproachTsundere, directionX: directionX)
  }

  public func handleDesktopDropHoverChanged(hovering: Bool, isInternalCard: Bool) {
    guard isActive else { return }
    if !hovering {
      isApproachingInCurrentDrag = false
      runtimeContext?.floatingStage.setBufferDropApproach(active: false, tsundere: false, directionX: 0)
      return
    }
    if !isApproachingInCurrentDrag {
      handleDesktopDropApproachChanged(approaching: true, isInternalCard: isInternalCard, directionX: 0.0)
    } else {
      runtimeContext?.floatingStage.setBufferDropApproach(active: true, tsundere: activeApproachTsundere, directionX: 0.0)
    }
  }

  static func pasteboardFilesAndImage(_ pasteboard: NSPasteboard) -> ([URL], Data?) {
    let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    return (files, files.isEmpty ? pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) : nil)
  }

  @discardableResult
  public func ingestFromPasteboard() -> Bool {
    guard isActive else { return false }
    let pasteboard = NSPasteboard.general
    let (files, image) = Self.pasteboardFilesAndImage(pasteboard)
    return ingest(text: pasteboard.string(forType: .string), fileURLs: files,
                  images: image.map { [$0] } ?? [], source: "剪贴板收入", dialogueKey: "buffer.ingest.clipboard")
  }

  private func ingest(text: String?, fileURLs: [URL], images: [Data], source: String, dialogueKey: String?) -> Bool {
    let attachments = ingestPendingFiles(fileURLs) + images.compactMap { ingestPendingImageData($0) }
    guard let created = createCard(text: text ?? "", pendingAttachments: attachments) else {
      discardPendingAttachments(attachments)
      return false
    }
    markNewlyCreatedHighlight(created.id)
    if let stage = runtimeContext?.floatingStage, stage.isActive { stage.triggerBufferIngestAura() }
    playFeedback(.ingest, source: source, strength: 0.36)
    playAudio("swallow")
    if let dialogueKey { speak(dialogueKey) }
    return true
  }

  public func reorderCards(orderedIds: [String]) {
    var seen: Set<String> = []
    store?.reorderCanvasItems(orderedIds: orderedIds.filter { seen.insert($0).inserted })
  }

  public func updateCardText(itemId: String, text: String) {
    store?.updateItemText(itemId: itemId, text: text)
  }

  public func removeAttachment(fromItemId: String, attachmentId: String) {
    store?.removeAttachment(fromItemId: fromItemId, attachmentId: attachmentId)
  }

  public func swallowCard(itemId: String, source: String) {
    swallowCard(itemId: itemId, source: source, launchFromScreenPoint: nil)
  }

  /// Swallows a canvas card into Naiwa's belly, optionally arcing a 60fps mini clay card from the click origin
  /// straight into Naiwa's mouth and following up with the 2-beat post-swallow digestion & fullness feedback.
  public func swallowCard(itemId: String, source: String, launchFromScreenPoint: NSPoint?) {
    guard let store, let item = store.canvasItems.first(where: { $0.id == itemId }) else { return }
    store.swallowItems(ids: [itemId])
    ClayBufferFXController.shared.dismissQuickSpitCard()
    runtimeContext?.floatingStage.setBufferDropHoverAura(false)

    let completeImpact: @MainActor (Bool) -> Void = { [weak self] vortexOpenedAtLaunch in
      guard let self, self.isActive else { return }
      self.bellyBounceRevision += 1
      if !vortexOpenedAtLaunch {
        _ = self.runtimeContext?.floatingStage.triggerBufferBlackHoleVortex(mode: .swallow)
      }
      self.runtimeContext?.floatingStage.triggerBufferIngestAura()
      self.playFeedback(.swallow, source: source, strength: 0.34)
      self.playAudio("swallow")
      self.speak("buffer.swallow", duration: 2.2)
      self.schedulePostSwallowFeedback(bellyCount: self.bellyItems.count)
    }

    if let startPoint = launchFromScreenPoint,
       let context = runtimeContext,
       context.floatingStage.isActive,
       let targetMouth = context.floatingStage.primaryMouthScreenPoint,
       hypot(startPoint.x - targetMouth.x, startPoint.y - targetMouth.y) > 42 {
      let vortexOpenedAtLaunch = !ClayBufferFXController.shared.skipsAnimationsForTesting
        && context.floatingStage.triggerBufferBlackHoleVortex(mode: .swallow)
      ClayBufferFXController.shared.flyCard(
        item: item,
        direction: .toPet,
        from: startPoint,
        to: targetMouth,
        theme: context.themeController.activeTheme,
        onArrived: { completeImpact(vortexOpenedAtLaunch) }
      )
    } else {
      completeImpact(false)
    }
  }

  public func markCardDeliveredExternally(
    itemId: String,
    needsAccessibilityForText: Bool = false,
    dropScreenPoint: NSPoint? = nil,
    targetAppName: String? = nil,
    sourceCardScreenPoint: NSPoint? = nil
  ) {
    guard let store, let snapshotItem = store.canvasItems.first(where: { $0.id == itemId }) else { return }
    let willAutoSwallow = store.preferences.autoSwallowAfterDelivery
    store.markItemDelivered(itemId: itemId)

    // 1. Click-through drop-landing confirmation FX right at the external input box drop cursor!
    if let dropScreenPoint, let theme = runtimeContext?.themeController.activeTheme {
      ClayBufferFXController.shared.showExternalDropLandingFX(
        at: dropScreenPoint,
        targetAppName: targetAppName,
        needsAccessibilityForText: needsAccessibilityForText,
        theme: theme
      )
    }

    // 2. Workbench card stamp highlight & desktop Naiwa celebration
    markDeliveredHighlight(itemId)
    runtimeContext?.floatingStage.triggerCelebrationSparks()
    playFeedback(.deliver, source: "充能投递", strength: 0.30)
    playAudio("deliver")
    if needsAccessibilityForText {
      showAccessibilityTipForMixedDrop = true
      speak("buffer.deliver.mixed_clipboard_hint", duration: 3.4)
    } else {
      speak("buffer.deliver", duration: 2.5)
    }

    // 3. Auto-swallow visual follow-up: brief beat to read the stamp, then fly card into Naiwa's belly + digestion FX!
    if willAutoSwallow {
      let currentBellyCount = bellyItems.count
      if ClayBufferFXController.shared.skipsAnimationsForTesting {
        bellyBounceRevision += 1
        schedulePostSwallowFeedback(bellyCount: currentBellyCount)
      } else {
        autoSwallowFlightTask?.cancel()
        autoSwallowFlightTask = Task { @MainActor [weak self] in
          do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
          guard let self, self.isActive, let context = self.runtimeContext else { return }
          let launchPt = sourceCardScreenPoint ?? dropScreenPoint
          let triggerDigest: @MainActor () -> Void = { [weak self] in
            guard let self, self.isActive else { return }
            self.bellyBounceRevision += 1
            _ = self.runtimeContext?.floatingStage.triggerBufferBlackHoleVortex(mode: .swallow)
            self.runtimeContext?.floatingStage.triggerBufferIngestAura()
            self.playFeedback(.swallow, source: "发完自动吞", strength: 0.28)
            self.playAudio("swallow")
            self.schedulePostSwallowFeedback(bellyCount: self.bellyItems.count)
          }
          if let start = launchPt,
             context.floatingStage.isActive,
             let targetMouth = context.floatingStage.primaryMouthScreenPoint {
            ClayBufferFXController.shared.flyCard(
              item: snapshotItem,
              direction: .toPet,
              from: start,
              to: targetMouth,
              theme: context.themeController.activeTheme,
              maxDuration: 0.34,
              onArrived: triggerDigest
            )
          } else {
            triggerDigest()
          }
        }
      }
    }
  }

  public func refreshAccessibilityStatus() {
    if showAccessibilityTipForMixedDrop && AXIsProcessTrusted() {
      showAccessibilityTipForMixedDrop = false
    }
  }

  public func openAccessibilitySettings() {
    refreshAccessibilityStatus()
    DeliveryEngine.shared.requestAccessibilityPermissionAndOpenSettings()
  }

  public func restoreCardFromBelly(itemId: String, targetScreenPoint: NSPoint? = nil) {
    guard let restored = store?.restoreItemFromBelly(itemId: itemId) else { return }
    didRestore(item: restored, announce: false, fromShake: false, targetScreenPoint: targetScreenPoint)
  }

  public func permanentlyDeleteCard(itemId: String) {
    guard bellyItems.contains(where: { $0.id == itemId }) else { return }
    store?.permanentlyDeleteItem(itemId: itemId)
  }

  public func emptyBelly() {
    guard !bellyItems.isEmpty else { return }
    store?.emptyBelly()
    recentSwallowPokeUntilMs = 0
    if bellyItems.isEmpty {
      runtimeContext?.floatingStage.triggerPrimaryJellyImpulse(strength: 0.22)
      speak("buffer.belly_cleared")
    }
  }

  /// Resets the continuous multi-spit counter whenever Naiwa is released after a midair lift/shake.
  public func handleDesktopLiftShakeSessionEnded() {
    continuousShakeSpitCount = 0
  }

  /// Progressive shake anticipation feedback while lifting Naiwa ONLY when a Buffer panel is open
  /// AND fresh (<=60s) belly cards are ready to slosh & spit!
  @discardableResult
  public func handleDesktopLiftShakeProgress(step: Int, nowMs: Int64 = CoreClock.nowMs()) -> Bool {
    guard isActive, isBufferPanelOpenNow, !freshBellyItems(nowMs: nowMs).isEmpty else { return false }
    runtimeContext?.floatingStage.triggerBufferShakeBuildUp(step: step)
    if step >= 2 {
      if (nowMs - lastShakeWarningMs) >= 2_200 {
        lastShakeWarningMs = nowMs
        speak("buffer.shake.warning", duration: 1.8)
      }
    }
    return true
  }

  /// Strict 1-minute open-panel-only continuous shake-to-spit:
  /// - Closed panel → NEVER spits (returns `false`, normal dizzy reaction).
  /// - Open panel + fresh (<=60s) belly cards → continuously spits cards straight into the open panel with escalating dizzy lines!
  /// - Open panel + fresh cards exhausted mid-shake → puffs empty white air-smoke rings ("空啦空啦！").
  /// - Open panel + only older (>60s) belly cards → gentle digested hint, never spits old archived cards.
  @discardableResult
  public func handleDesktopPetShaken(nowMs: Int64 = CoreClock.nowMs()) -> Bool {
    guard isActive else { return false }
    guard isBufferPanelOpenNow else {
      return false
    }

    if let spat = store?.spitOutLatestFreshBellyItem(withinMs: Self.shakeSpitFreshnessWindowMs, nowMs: nowMs) {
      continuousShakeSpitCount += 1
      runtimeContext?.autonomyController?.markPendingLiftShakeDizzyFromPlugin()
      let destination = bufferOpenPanelDestinationProvider?()
      let dialogueKey: String
      switch continuousShakeSpitCount {
      case 1: dialogueKey = "buffer.shake.spit_1"
      case 2: dialogueKey = "buffer.shake.spit_2"
      default: dialogueKey = "buffer.shake.spit_many"
      }
      didRestore(
        item: spat,
        announce: true,
        fromShake: true,
        targetScreenPoint: destination,
        customSpitDialogueKey: dialogueKey,
        bypassClipDelayForContinuousShake: true
      )
      return true
    }

    // Kept shaking after spitting all fresh cards out -> puff cute empty white air rings!
    if continuousShakeSpitCount > 0 {
      runtimeContext?.autonomyController?.markPendingLiftShakeDizzyFromPlugin()
      runtimeContext?.floatingStage.triggerBufferEmptyAirPuff()
      lastShakeEmptyAirPuffCountForTesting += 1
      if (nowMs - lastShakeEmptyAirMs) >= 1_800 {
        lastShakeEmptyAirMs = nowMs
        playAudio("spit")
        speak("buffer.shake.empty_fresh", duration: 2.3)
      }
      return true
    }

    // Panel open, belly only contains older (>60s) digested items -> polite reminder, do NOT spit!
    if !bellyItems.isEmpty {
      if (nowMs - lastShakeDigestedHintMs) >= 3_500 {
        lastShakeDigestedHintMs = nowMs
        speak("buffer.shake.digested_old", duration: 2.6)
      }
    }
    return false
  }

  /// Post-swallow 6-second belly-poke easter egg: poking Naiwa right after swallowing elicits a cozy belly wobble.
  @discardableResult
  public func handleRecentSwallowBellyPoke() -> Bool {
    guard isActive, !bellyItems.isEmpty, let context = runtimeContext else { return false }
    let nowMs = CoreClock.nowMs()
    guard nowMs <= recentSwallowPokeUntilMs else { return false }
    guard !context.blocksPluginFeedback,
          context.autonomyController?.isFocusProtectedNow != true,
          PetChoiceBubbleController.shared.activeCardKind == .none else { return false }
    recentSwallowPokeUntilMs = 0
    context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.32)
    context.floatingStage.triggerBufferPostSwallowFX(tier: bellyFullnessTier)
    speak("buffer.poke.after_swallow", duration: 2.4)
    return true
  }

  /// Gently invites desktop Naiwa to hop beside the Buffer workbench window when opened.
  public func notifyWorkbenchPresented(windowFrame: NSRect?) {
    guard isActive, snapshotMode == nil, let windowFrame,
          !ClayBufferFXController.shared.skipsAnimationsForTesting else { return }
    runtimeContext?.autonomyController?.hopNearScreenRect(windowFrame, source: "充能工作台")
  }

  private func schedulePostSwallowFeedback(bellyCount: Int) {
    let tier = BufferBellyFullnessTier(bellyCount: bellyCount)
    guard tier != .empty else { return }
    lastPostSwallowTierForTesting = tier
    recentSwallowPokeUntilMs = CoreClock.nowMs() + 6_500
    runtimeContext?.autonomyController?.noteBufferSwallowNourishment(bellyCount: bellyCount)

    postSwallowTask?.cancel()
    if ClayBufferFXController.shared.skipsAnimationsForTesting {
      runtimeContext?.floatingStage.triggerBufferPostSwallowFX(tier: tier)
      return
    }
    postSwallowTask = Task { @MainActor [weak self] in
      // Align cozy belly sparkle with Naiwa's `憋笑` + two tactile belly pats (~1.95s into 60fps `buffer_swallow.webp`).
      do { try await Task.sleep(for: .milliseconds(1_950)) } catch { return }
      guard let self, self.isActive else { return }
      if let stage = self.runtimeContext?.floatingStage, stage.isActive {
        stage.triggerBufferPostSwallowFX(tier: tier)
        stage.triggerPrimaryJellyImpulse(strength: tier == .stuffed ? 0.24 : 0.16)
      }
      do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
      guard self.isActive else { return }
      let key: String
      switch tier {
      case .empty, .cozy: key = "buffer.aftertaste.cozy"
      case .snug: key = "buffer.aftertaste.snug"
      case .stuffed: key = "buffer.aftertaste.stuffed"
      }
      self.speak(key, duration: 2.8)
    }
  }

  private func handlePluginOneShotFrameAdvanced(intentId: String, frameIndex: Int) {
    guard intentId == Feedback.spit.intent, var pending = pendingSpit else { return }
    if !pending.vortexTriggered && frameIndex >= Self.spitVortexLaunchFrame {
      pending.vortexTriggered = true
      pendingSpit = pending
      _ = runtimeContext?.floatingStage.triggerBufferBlackHoleVortex(mode: .spit)
    }
    if !pending.burstTriggered && frameIndex >= Self.spitSingularityBurstFrame {
      completePendingSpitBurst(expectedToken: pending.token)
    }
  }

  private func handlePluginOneShotEnded(intentId: String) {
    guard intentId == Feedback.spit.intent, let pending = pendingSpit else { return }
    completePendingSpitBurst(expectedToken: pending.token)
  }

  private func completePendingSpitBurst(expectedToken: UUID?) {
    guard let pending = pendingSpit else { return }
    if let expectedToken, pending.token != expectedToken { return }
    pendingSpitFallbackTask?.cancel()
    pendingSpitFallbackTask = nil
    pendingSpit = nil
    if !pending.vortexTriggered {
      _ = runtimeContext?.floatingStage.triggerBufferBlackHoleVortex(mode: .spit)
    }
    if !pending.burstTriggered {
      pending.fireBurst()
    }
  }

  private func didRestore(
    item: BufferItem,
    announce: Bool,
    fromShake: Bool,
    targetScreenPoint: NSPoint?,
    customSpitDialogueKey: String? = nil,
    bypassClipDelayForContinuousShake: Bool = false
  ) {
    // Flush any prior spit choreography so rapid back-to-back restores never stall a card launch.
    completePendingSpitBurst(expectedToken: nil)

    let executeSpitBurst: @MainActor () -> Void = { [weak self] in
      guard let self, self.isActive else { return }
      self.runtimeContext?.floatingStage.triggerBufferSpitRipple()
      self.runtimeContext?.floatingStage.triggerPrimaryJellyImpulse(strength: 0.36)
      self.playAudio("spit")
      if announce { self.speak(customSpitDialogueKey ?? "buffer.spit", duration: 2.4) }

      if let context = self.runtimeContext {
        let hostWindow = context.hostWindowProvider?()
        let workbenchVisible = (hostWindow?.isVisible == true) || self.isBufferPanelOpenNow
        let petFrame = context.floatingStage.primaryActorScreenFrame
        let startMouth = context.floatingStage.primaryMouthScreenPoint

        let showQuickSpitIfWorkbenchClosed: @MainActor () -> Void = { [weak self] in
          guard let self, self.isActive, fromShake, !workbenchVisible,
                let ctx = self.runtimeContext,
                let livePetFrame = ctx.floatingStage.primaryActorScreenFrame ?? petFrame else { return }
          ClayBufferFXController.shared.presentQuickSpitCard(
            item: item,
            near: livePetFrame,
            themeController: ctx.themeController,
            onCopy: { copiedItem in
              DeliveryEngine.shared.copyItemToPasteboard(copiedItem)
              ctx.floatingStage.showPrimaryBubble("已经帮你复制到剪贴板啦", duration: 1.8)
            },
            onDragSwallowed: { [weak self] id in
              self?.swallowCard(itemId: id, source: "快取浮条回吞")
            },
            onDragDelivered: { [weak self] id, needsAX, pt, appName in
              self?.markCardDeliveredExternally(
                itemId: id,
                needsAccessibilityForText: needsAX,
                dropScreenPoint: pt,
                targetAppName: appName
              )
            },
            onOpenWorkbench: { [weak ctx] in
              ctx?.onExpandMainWindowToRoute?(PetHubRouteId.bufferCharge)
            }
          )
        }

        if let mouth = startMouth, context.floatingStage.isActive {
          let destination: NSPoint
          if let explicit = targetScreenPoint {
            destination = explicit
          } else if let openDest = self.bufferOpenPanelDestinationProvider?() {
            destination = openDest
          } else if workbenchVisible, let wf = hostWindow?.frame {
            destination = NSPoint(x: wf.midX, y: wf.maxY - 120)
          } else if let pf = petFrame {
            destination = NSPoint(x: pf.minX - 96, y: pf.midY + 12)
          } else {
            destination = NSPoint(x: mouth.x - 110, y: mouth.y + 24)
          }
          ClayBufferFXController.shared.flyCard(
            item: item,
            direction: .fromPet,
            from: mouth,
            to: destination,
            theme: context.themeController.activeTheme,
            maxDuration: 0.34,
            onArrived: showQuickSpitIfWorkbenchClosed
          )
        } else {
          showQuickSpitIfWorkbenchClosed()
        }
      }
    }

    if !bypassClipDelayForContinuousShake {
      playFeedback(.spit, source: fromShake ? "摇一摇吐回" : "肚皮吐回", strength: 0.24)
    }

    let canSyncToSpitClip = !bypassClipDelayForContinuousShake
      && !ClayBufferFXController.shared.skipsAnimationsForTesting
      && runtimeContext?.floatingStage.isActive == true
      && runtimeContext?.autonomyController?.currentPrimaryIntent == Feedback.spit.intent

    if canSyncToSpitClip {
      // Sync 3D Blender black-hole implosion (f=72, 1.20s) -> singularity burst + "噗!" card launch (f=114, 1.90s).
      let token = UUID()
      pendingSpit = PendingSpitChoreography(
        token: token,
        vortexTriggered: false,
        burstTriggered: false,
        fireBurst: executeSpitBurst
      )
      pendingSpitFallbackTask = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(2_350)) } catch { return }
        self?.completePendingSpitBurst(expectedToken: token)
      }
    } else {
      if runtimeContext?.floatingStage.isActive == true {
        _ = runtimeContext?.floatingStage.triggerBufferBlackHoleVortex(mode: .spit)
      }
      executeSpitBurst()
    }

    highlightTask?.cancel()
    highlightTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
      self?.store?.lastHighlightedItemId = nil
    }
  }

  private func markDeliveredHighlight(_ itemId: String) {
    lastDeliveredItemId = itemId
    deliveredStampRevision += 1
    deliveredHighlightTask?.cancel()
    deliveredHighlightTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
      if self?.lastDeliveredItemId == itemId {
        self?.lastDeliveredItemId = nil
      }
    }
  }

  private func markNewlyCreatedHighlight(_ itemId: String) {
    lastCreatedItemId = itemId
    createdHighlightTask?.cancel()
    createdHighlightTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
      if self?.lastCreatedItemId == itemId {
        self?.lastCreatedItemId = nil
      }
    }
  }

  private func playFeedback(_ feedback: Feedback, source: String, strength: CGFloat) {
    guard let context = runtimeContext else { return }
    let form = context.kernel.stateStore.profile.activeFormId
    let fallback = (feedback == .spit) ? "idle.front" : "emotion.happy"
    let intent = context.kernel.packRegistry.preferredIntent(feedback.intent, fallback: fallback, formId: form)
    let stage = context.floatingStage
    guard stage.isActive else { return }
    if let autonomy = context.autonomyController {
      let allowRoutineInterrupt = (feedback == .swallow || feedback == .deliver || feedback == .spit)
      if autonomy.canPlayPluginFeedbackAnimation(allowInterruptingRoutine: allowRoutineInterrupt) {
        stage.triggerPrimaryJellyImpulse(strength: strength)
      } else if feedback == .ingest {
        // The one-shot helper applies a smaller jelly impulse when blocked.
        return
      }
      autonomy.playPluginOneShotFeedback(
        intent,
        source: source,
        allowInterruptingRoutine: allowRoutineInterrupt
      )
    } else {
      stage.triggerPrimaryJellyImpulse(strength: strength)
    }
  }

  private func playAudio(_ key: String) {
    NativeAudioPlayer.shared.playPluginAudio(owner: descriptor.id, cueKey: key)
  }

  private func speak(_ key: String, duration: TimeInterval = 2.6) {
    guard let context = runtimeContext, PetChoiceBubbleController.shared.activeCardKind == .none,
          !context.blocksPluginFeedback,
          context.autonomyController?.isFocusProtectedNow != true else { return }
    let packs = context.kernel.packRegistry
    if let line = packs.dialogueProvider.resolveText(forKey: key, variables: [:], catalog: packs.dialogueCatalog) {
      context.floatingStage.showPrimaryBubble(line, duration: duration, owner: descriptor.id)
    }
  }

  public func disabledDataHint() -> String? {
    if disabledHintCache.loaded { return disabledHintCache.value }
    struct Counts: Decodable {
      struct Location: Decodable { let bucketId: String? }
      let items: [Location]
    }
    let hint: String?
    if let snapshotURL, let data = try? Data(contentsOf: snapshotURL),
       let items = try? JSONDecoder().decode(Counts.self, from: data).items, !items.isEmpty {
      let belly = items.count { $0.bucketId != nil }
      hint = "本地保留 \(items.count - belly) 张能量卡" + (belly > 0 ? " · 肚皮 \(belly) 张" : "")
    } else {
      hint = nil
    }
    disabledHintCache = (true, hint)
    return hint
  }

  public var menuTitle: String { "充能工作台 · \(stagedCount > 0 ? "\(stagedCount) 张待发" : "空")" }

  public func homeSummaryBadge() -> String? {
    guard !canvasItems.isEmpty || !bellyItems.isEmpty else { return nil }
    var summary = stagedCount > 0 ? "\(stagedCount) 张待发" : "工作台 \(canvasItems.count) 张"
    if !bellyItems.isEmpty { summary += " · 肚皮 \(bellyItems.count) 张" }
    return summary
  }

  public func contributedTabs() -> [CapabilityTabDescriptor] {
    guard isActive else { return [] }
    return [CapabilityTabDescriptor(
      routeId: PetHubRouteId.bufferCharge, moduleId: descriptor.id, title: "充能",
      tooltip: "充能工作台与奶蛙肚皮", iconKind: .chargeSpark,
      badgeCount: stagedCount > 0 ? stagedCount : nil, hasHighlightDot: stagedCount > 0
    )]
  }

  public func makeTabView(routeId: String, context: CapabilityRuntimeContext) -> AnyView? {
    guard routeId == PetHubRouteId.bufferCharge, let activationID else { return nil }
    return AnyView(BufferChargeDashboardView(module: self, context: context).id(activationID))
  }

  public func quickSurfaceDescriptor(context: CapabilityRuntimeContext) -> CapabilityQuickSurfaceDescriptor? {
    guard isActive else { return nil }
    let status = homeSummaryBadge() ?? "工作台空 · 拖给奶蛙或直接存剪贴板"
    return CapabilityQuickSurfaceDescriptor(
      moduleId: descriptor.id,
      title: descriptor.displayName,
      statusLine: status,
      iconKind: .chargeSpark,
      propAssetRelativePath: "props/buffer_charge_card.png",
      badgeCount: stagedCount > 0 ? stagedCount : nil,
      hasHighlightDot: stagedCount > 0,
      primaryRouteId: PetHubRouteId.bufferCharge,
      supportsQuickFlyout: true,
      quickActions: [
        CapabilityQuickAction(
          id: "buffer.paste",
          title: "存剪贴板",
          tooltip: "把当前剪贴板里的文字、截图或文件一键收进充能工作台",
          isPrimary: true,
          dismissesQuickMenu: false
        ) { [weak self] in
          guard let self else { return }
          if !self.ingestFromPasteboard() {
            context.floatingStage.showPrimaryBubble("剪贴板里现在是空的，先复制一段文字或截图吧～", duration: 2.4)
          }
        },
      ]
    )
  }

  public func makeQuickFlyoutView(
    context: CapabilityRuntimeContext,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView? {
    guard isActive else { return nil }
    return AnyView(
      BufferChargeQuickFlyoutView(
        module: self,
        context: context,
        onDismissAll: onDismissAll,
        onInteract: onInteract
      )
    )
  }
}
