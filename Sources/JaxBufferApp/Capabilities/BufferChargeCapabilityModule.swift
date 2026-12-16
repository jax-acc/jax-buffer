import BufferDomain
import Cocoa
import Observation
import PetCore
import SwiftUI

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
  @ObservationIgnored private var playbackSubscription: PlaybackSubscriptionToken?
  var snapshotMode: BufferChargeDashboardView.Mode?

  @ObservationIgnored private weak var runtimeContext: CapabilityRuntimeContext?
  @ObservationIgnored private var snapshotURL: URL?
  @ObservationIgnored private var vault: AttachmentVault?
  @ObservationIgnored private var cleaner: SandboxedAttachmentFileCleaner?
  private struct PendingAttachment {
    let attachment: BufferAttachment
    let activationID: UUID
  }
  @ObservationIgnored private var pendingByID: [String: PendingAttachment] = [:]
  @ObservationIgnored private var highlightTask: Task<Void, Never>?
  @ObservationIgnored private weak var activePreDragSource: NativeBufferDragHandleNSView?
  @ObservationIgnored private var preparedFiles: [String: (revision: Int64, ids: [String], source: NSPoint?)] = [:]
  @ObservationIgnored private var localRecoveries: [BufferStore.LocalRecovery] = []
  @ObservationIgnored private var deliveredHighlightTask: Task<Void, Never>?
  @ObservationIgnored private var createdHighlightTask: Task<Void, Never>?
  private struct Swallow {
    let request: UUID
    let item: BufferItem
    let origin: CGPoint
    var tier: BufferBellyFullnessTier?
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

  @ObservationIgnored private var swallow: Swallow?
  @ObservationIgnored private var pendingSpit: (request: UUID, fire: @MainActor () -> Void)?
  @ObservationIgnored private(set) var patFrames: [Int] = []
  @ObservationIgnored private let injectedPersistence: (any BufferPersistence)?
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

  public init() { injectedPersistence = nil }
  init(persistence: any BufferPersistence) { injectedPersistence = persistence }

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
    activationID = context.playbackActivation(for: descriptor.id)
    if let activationID {
      context.registerDropIntents(Set(Self.pluginSceneScripts.map(\.intentId)),
                                  moduleId: descriptor.id, activationID: activationID)
      for effect in [BufferChargeEffects.swallow, BufferChargeEffects.spit] {
        context.installOverlay(effect, moduleId: descriptor.id, activationID: activationID)
      }
    }
    let activeStore = BufferStore(persistence: injectedPersistence ?? persistence, attachmentCleaner: cleaner)
    activeStore.restoreLocalRecoveries(localRecoveries)
    localRecoveries.removeAll()
    store = activeStore
  }

  public func deactivate(context: CapabilityRuntimeContext) {
    showAccessibilityTipForMixedDrop = false
    guard isActive else { return }
    activePreDragSource = nil
    preparedFiles.removeAll()
    localRecoveries = store?.takeLocalRecoveries() ?? []
    playbackSubscription?.cancel()
    playbackSubscription = nil
    presentedWorkbenchFrame = nil
    highlightTask?.cancel()
    highlightTask = nil
    deliveredHighlightTask?.cancel()
    deliveredHighlightTask = nil
    createdHighlightTask?.cancel()
    createdHighlightTask = nil
    if let activationID, context.floatingStage.primaryPlaybackIdentity?.ownerActivationID == activationID,
       let autonomy = context.autonomyController {
      autonomy.exitPluginIntentForUnload(ownedIntents: [autonomy.currentPrimaryIntent])
    }
    context.autonomyController?.endLiftFeedback()
    pendingSpit = nil
    swallow = nil
    patFrames.removeAll()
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
    context.floatingStage.clearDropEffects(owner: activationID)
    context.unmountPluginAssets(moduleId: descriptor.id)
    discardPendingAttachments(pendingByID.values.map(\.attachment))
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
    guard let activationID else { return nil }
    var seen: Set<String> = []
    for attachment in pendingAttachments {
      guard seen.insert(attachment.id).inserted, let pending = pendingByID[attachment.id],
            pending.activationID == activationID, pending.attachment == attachment,
            AttachmentVault.isRegularFile(at: URL(fileURLWithPath: attachment.path)) else { return nil }
    }
    guard let item = store?.createItem(text: text, attachments: pendingAttachments) else { return nil }
    for attachment in pendingAttachments { pendingByID.removeValue(forKey: attachment.id) }
    return item
  }

  /// User-facing manual card submission from the workbench or quick flyout composer with tactile audio,
  /// soft card highlight, and desktop Naiwa acknowledgement.
  @discardableResult
  public func commitComposedCard(text: String, pendingAttachments: [BufferAttachment], source: String = "充能工作台") -> BufferItem? {
    guard let item = createCard(text: text, pendingAttachments: pendingAttachments) else { return nil }
    markNewlyCreatedHighlight(item.id)
    if let stage = runtimeContext?.floatingStage, stage.isActive {
      stage.emitParticles(.travelingGlow)
    }
    playFeedback(.ingest, source: source, strength: 0.24)
    playAudio("swallow")
    speak("buffer.compose")
    return item
  }

  public func ingestPendingFiles(_ urls: [URL]) -> [BufferAttachment] {
    guard let vault, let activationID else { return [] }
    var attachments: [BufferAttachment] = []
    for url in urls {
      let hasAccess = url.startAccessingSecurityScopedResource()
      defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
      guard let attachment = try? vault.ingestFile(at: url) else {
        discardPendingAttachments(attachments)
        return []
      }
      pendingByID[attachment.id] = PendingAttachment(attachment: attachment, activationID: activationID)
      attachments.append(attachment)
    }
    return attachments
  }

  public func ingestPendingImageData(_ data: Data) -> BufferAttachment? {
    guard let vault, let activationID,
          let attachment = try? vault.ingestImageData(data, suggestedName: "截图") else { return nil }
    pendingByID[attachment.id] = PendingAttachment(attachment: attachment, activationID: activationID)
    return attachment
  }

  func discardPendingAttachments(_ attachments: [BufferAttachment]) {
    let paths = attachments.compactMap { pendingByID.removeValue(forKey: $0.id)?.attachment }.flatMap {
      [$0.path] + ($0.thumbnailPath.map { [$0] } ?? [])
    }
    cleaner?.deleteManagedFiles(at: paths)
  }

  public func ingestExternalDrop(text: String?, fileURLs: [URL], imageData: Data?, fromDesktopPet: Bool) -> Bool {
    ingestDrop(text: text, fileURLs: fileURLs, images: imageData.map { [$0] } ?? [], fromDesktopPet: fromDesktopPet)
  }

  func ingestDrop(text: String?, fileURLs: [URL], images: [Data], fromDesktopPet: Bool) -> Bool {
    guard isActive, !DeliveryEngine.shared.isInternalDragActive else { return false }
    if runtimeContext?.floatingStage.isActive == true {
      return enqueueDrop(text: text, fileURLs: fileURLs, images: images, fromDesktopPet: fromDesktopPet)
    }
    let attachments = ingestPendingFiles(fileURLs) + images.compactMap { ingestPendingImageData($0) }
    guard attachments.count == fileURLs.count + images.count else {
      discardPendingAttachments(attachments)
      return false
    }
    let saved = finishIngest(text: text, attachments: attachments, desktop: fromDesktopPet, origin: nil,
                             source: fromDesktopPet ? "桌面投喂" : "充能工作台", dialogueKey: nil)
    if !saved { discardPendingAttachments(attachments) }
    return saved
  }

  public func handleExternalDrop(
    text: String?, fileURLs: [URL], imageData: Data?, screenPoint: NSPoint,
    onParasiteStage: Bool, context: CapabilityRuntimeContext
  ) -> Bool {
    guard !onParasiteStage else { return false }
    if context.floatingStage.isActive {
      return enqueueDrop(text: text, fileURLs: fileURLs, images: imageData.map { [$0] } ?? [],
                         fromDesktopPet: true, origin: screenPoint)
    }
    return ingestExternalDrop(text: text, fileURLs: fileURLs, imageData: imageData, fromDesktopPet: true)
  }

  @ObservationIgnored private var presentedWorkbenchFrame: NSRect?
  public func windowPresentationChanged(visible: Bool, frame: NSRect?) {
    presentedWorkbenchFrame = visible ? frame : nil
  }

  // The workbench and its host window have separate lifetimes. Switching Spaces must not replay the hop.
  public func workbenchPresentationChanged(visible: Bool, frame: NSRect?) {
    presentedWorkbenchFrame = visible ? frame : nil
    if visible { notifyWorkbenchPresented(windowFrame: frame) }
  }

  public var isBufferPanelOpenNow: Bool {
    if let provider = isBufferPanelOpenProvider {
      return provider()
    }
    if let context = runtimeContext, let workbench = context.workbenchFrame {
      return workbench(windowRoute) != nil || context.quickSurfaceDestination?(descriptor.id) != nil
    }
    if let window = runtimeContext?.hostWindowProvider?() { return window.isVisible }
    return presentedWorkbenchFrame != nil
  }

  private func openPanelDestination() -> NSPoint? {
    if let bufferOpenPanelDestinationProvider { return bufferOpenPanelDestinationProvider() }
    if let point = runtimeContext?.quickSurfaceDestination?(descriptor.id) { return point }
    let frame: NSRect?
    if let workbench = runtimeContext?.workbenchFrame {
      frame = workbench(windowRoute)
    } else {
      frame = presentedWorkbenchFrame
    }
    guard let frame else { return nil }
    return NSPoint(x: frame.midX, y: frame.maxY - 120)
  }

  public func freshBellyItems(nowMs: Int64 = CoreClock.nowMs()) -> [BufferItem] {
    store?.freshBellyItems(withinMs: Self.shakeSpitFreshnessWindowMs, nowMs: nowMs) ?? []
  }

  public func handleDesktopDropApproachChanged(approaching: Bool, isInternalCard: Bool, directionX: CGFloat) {
    guard isActive else { return }
    guard let stage = runtimeContext?.floatingStage, stage.isActive else { return }
    if !approaching {
      isApproachingInCurrentDrag = false
      stage.setApproachStance(nil)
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
             approachPersonaCounter % 4 == 0, let activationID {
            autonomy.admitPluginPlayback(NaiwaExpansionPoseCatalog.armsCrossed, action: .pluginApproach,
                                         source: "充能傲娇等待", owner: activationID)
          }
        } else {
          stage.setPrimaryLivingEmotion("curious")
          speak(isInternalCard ? "buffer.hover.card" : "buffer.hover.external", duration: 2.1)
        }
      }
    }
    stage.setApproachStance(BufferChargeEffects.stance(tsundere: activeApproachTsundere, directionX: directionX))
  }

  public func handleDesktopDropHoverChanged(hovering: Bool, isInternalCard: Bool) {
    guard isActive else { return }
    if !hovering {
      isApproachingInCurrentDrag = false
      runtimeContext?.floatingStage.setApproachStance(nil)
      return
    }
    if !isApproachingInCurrentDrag {
      handleDesktopDropApproachChanged(approaching: true, isInternalCard: isInternalCard, directionX: 0.0)
    } else {
      runtimeContext?.floatingStage.setApproachStance(BufferChargeEffects.stance(tsundere: activeApproachTsundere, directionX: 0))
    }
  }

  static func pasteboardFilesAndImage(_ pasteboard: NSPasteboard) -> ([URL], Data?) {
    PetDropPayload.filesAndImage(pasteboard)
  }

  @discardableResult
  public func ingestFromPasteboard() -> Bool {
    ingestFromPasteboard(onResult: nil)
  }

  enum ImportResult: Equatable {
    case committed, invalidAttachment, saveFailed
  }

  func ingestFromPasteboard(onResult: (@MainActor (ImportResult) -> Void)?) -> Bool {
    guard isActive else { return false }
    let pasteboard = NSPasteboard.general
    let (files, image) = Self.pasteboardFilesAndImage(pasteboard)
    return enqueueDrop(text: pasteboard.string(forType: .string), fileURLs: files,
                       images: image.map { [$0] } ?? [], fromDesktopPet: false,
                       source: "剪贴板收入", dialogueKey: "buffer.ingest.clipboard", onResult: onResult)
  }

  /// Keep the drop's security scope until the whole batch commits or rolls back.
  @discardableResult
  func stageAttachments(
    files: [URL], images: [Data], onFinish: @escaping @MainActor () -> Void = {},
    onFailure: (@MainActor () -> Void)? = nil,
    consume: @escaping @MainActor ([BufferAttachment]) -> Bool
  ) -> Bool {
    guard let vault, let activationID, !files.isEmpty || !images.isEmpty else { return false }
    let scoped = files.filter { $0.startAccessingSecurityScopedResource() }
    Task { [weak self] in
      defer {
        scoped.forEach { $0.stopAccessingSecurityScopedResource() }
        onFinish()
      }
      do {
        let batch = try await vault.stageImport(fileURLs: files, images: images)
        await batch.commit { [weak self] attachments in
          guard let self, activationID == self.activationID else { return false }
          for attachment in attachments {
            self.pendingByID[attachment.id] = PendingAttachment(attachment: attachment, activationID: activationID)
          }
          if consume(attachments) { return true }
          for attachment in attachments { self.pendingByID[attachment.id] = nil }
          return false
        }
      } catch {
        guard self?.activationID == activationID else { return }
        if let onFailure { onFailure() }
        else { self?.runtimeContext?.floatingStage.showPrimaryBubble("附件没有收好，请再试一次。", duration: 2) }
      }
    }
    return true
  }

  @discardableResult
  func enqueueDrop(
    text: String?, fileURLs: [URL], images: [Data], fromDesktopPet: Bool, origin: CGPoint? = nil,
    source: String? = nil, dialogueKey: String? = nil,
    onResult: (@MainActor (ImportResult) -> Void)? = nil
  ) -> Bool {
    guard isActive, !DeliveryEngine.shared.isInternalDragActive,
          !fileURLs.isEmpty || !images.isEmpty || text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    else { return false }
    let consume: @MainActor ([BufferAttachment]) -> Bool = { [weak self] attachments in
      guard let self else { return false }
      let saved = self.finishIngest(text: text, attachments: attachments, desktop: fromDesktopPet, origin: origin,
                                    source: source ?? (fromDesktopPet ? "桌面投喂" : "充能工作台"),
                                    dialogueKey: dialogueKey)
      if let onResult { onResult(saved ? .committed : .saveFailed) }
      else if !saved { self.runtimeContext?.floatingStage.showPrimaryBubble("保存失败，请再试一次。", duration: 2) }
      return saved
    }
    if fileURLs.isEmpty && images.isEmpty { return consume([]) || onResult != nil }
    if let onResult {
      return stageAttachments(files: fileURLs, images: images, onFailure: { onResult(.invalidAttachment) }, consume: consume)
    }
    return stageAttachments(files: fileURLs, images: images, consume: consume)
  }

  private func finishIngest(
    text: String?, attachments: [BufferAttachment], desktop: Bool,
    origin: CGPoint?, source: String, dialogueKey: String?
  ) -> Bool {
    guard let created = createCard(text: text ?? "", pendingAttachments: attachments) else { return false }
    markNewlyCreatedHighlight(created.id)
    if desktop {
      presentSwallow(created, from: origin, action: .desktopDrop, source: source)
    } else {
      if let stage = runtimeContext?.floatingStage, stage.isActive { stage.emitParticles(.travelingGlow) }
      playFeedback(.ingest, source: source, strength: 0.36)
      playAudio("swallow")
      if let dialogueKey { speak(dialogueKey) }
    }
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
    guard case .committed(let ids) = store.swallowItemsCommit(ids: [itemId]), ids.contains(itemId) else { return }
    presentSwallow(item, from: launchFromScreenPoint, action: .userSwallow, source: source)
  }

  func allowsNativeDragEvent(_ event: NSEvent, in window: NSWindow?) -> Bool {
    switch event.type {
    case .leftMouseDown:
      activePreDragSource = nil
      guard let content = window?.contentView,
            let source = content.hitTest(event.locationInWindow) as? NativeBufferDragHandleNSView else { return true }
      guard let context = source.handle?.deliveryContext, context.store === store else {
        return source.evaluatePreDragGate(for: event, in: window)
      }
      activePreDragSource = source
      return source.evaluatePreDragGate(for: event, in: window)
    case .leftMouseDragged:
      guard let source = activePreDragSource else { return true }
      return source.evaluatePreDragGate(for: event, in: window)
    case .leftMouseUp:
      let source = activePreDragSource
      activePreDragSource = nil
      return source?.evaluatePreDragGate(for: event, in: window) ?? true
    default:
      return true
    }
  }

  @discardableResult
  func prepareNativeDelivery(of item: BufferItem, source: NSPoint? = nil) -> Bool {
    preparedFiles[item.id] = nil
    guard let store else { return false }
    if store.pendingLocalRecoveryIds.contains(item.id) {
      retryPendingLocalRecovery(itemId: item.id)
      return false
    }
    guard store.canStartDelivery(of: item) else { return false }
    let urls = DeliveryEngine.shared.validFileURLs(for: item)
    guard urls.count == item.attachments.count, urls.allSatisfy(AttachmentVault.isRegularFile(at:)) else {
      runtimeContext?.floatingStage.showPrimaryBubble("附件缺失，未投递。请检查卡片。", duration: 3)
      return false
    }
    let live = Set(store.canvasItems.map(\.id))
    preparedFiles = preparedFiles.filter { live.contains($0.key) }
    preparedFiles[item.id] = (item.updatedAtMs, item.attachments.map(\.id), source)
    return true
  }

  @discardableResult
  func retryPendingLocalRecovery(itemId: String) -> Bool {
    guard let store, let item = store.canvasItems.first(where: { $0.id == itemId }),
          let receipt = store.retryPendingLocalRecovery(itemId: itemId) else { return false }
    guard receipt.localCommitOutcome == .committed else {
      runtimeContext?.floatingStage.showPrimaryBubble("本地记录仍未保存，未重复投递。", duration: 3)
      return false
    }
    presentCommittedDelivery(receipt, item: item, source: nil, needsAccessibilityForText: false)
    return true
  }

  func deliveryContext(source: CGPoint? = nil) -> NativeBufferDeliveryContext? {
    guard let store, let activationID else { return nil }
    return NativeBufferDeliveryContext(store: store, activationID: activationID,
      currentActivationID: { [weak self] in self?.activationID },
      prepareForDrag: { [weak self] item, origin in
        self?.prepareNativeDelivery(of: item, source: origin ?? source) ?? false
      },
      onOutcome: { [weak self] attempt, outcome, point, target in
        guard let self, let item = self.store?.canvasItems.first(where: { $0.id == attempt.itemId }),
              self.store?.isCurrentDeliveryAttempt(attempt, activationID: self.activationID) == true else { return }
        let selected = self.preparedFiles[item.id]
        let fromDrag = selected?.revision == attempt.itemRevision
        if outcome != .pending { self.preparedFiles[item.id] = nil }
        let file: BufferFileDeliveryOutcome = item.attachments.isEmpty ? .notApplicable : .delivered
        self.markCardDeliveredExternally(
          itemId: attempt.itemId, needsAccessibilityForText: outcome == .copiedToClipboardFallback,
          dropScreenPoint: point, targetAppName: target, sourceCardScreenPoint: source ?? selected?.source,
          trailingTextOutcome: outcome, attempt: attempt, fileDeliveryOutcome: file,
          deliveredAttachmentIDs: fromDrag ? selected?.ids : nil)
      })
  }
  public func markCardDeliveredExternally(
    itemId: String,
    needsAccessibilityForText: Bool = false,
    dropScreenPoint: NSPoint? = nil,
    targetAppName: String? = nil,
    sourceCardScreenPoint: NSPoint? = nil,
    trailingTextOutcome: BufferTrailingTextOutcome? = nil,
    attempt: BufferDeliveryAttempt? = nil,
    fileDeliveryOutcome: BufferFileDeliveryOutcome = .delivered,
    deliveredAttachmentIDs: [String]? = nil
  ) {
    guard let store, let snapshotItem = store.canvasItems.first(where: { $0.id == itemId }) else { return }
    let receipt = store.markItemDeliveredResult(
      itemId: itemId, fileDeliveryOutcome: fileDeliveryOutcome, deliveredAttachmentIDs: deliveredAttachmentIDs,
      trailingTextOutcome: trailingTextOutcome ?? (needsAccessibilityForText && autoSwallowAfterDelivery ? .copiedToClipboardFallback : .notApplicable),
      attempt: attempt, currentActivationID: activationID)
    guard receipt.localCommitOutcome != .staleAttempt else { return }
    if needsAccessibilityForText || receipt.trailingTextOutcome == .copiedToClipboardFallback {
      showAccessibilityTipForMixedDrop = true
      speak("buffer.deliver.mixed_clipboard_hint", duration: 3.4)
    }
    if receipt.pendingLocalRecovery {
      runtimeContext?.floatingStage.showPrimaryBubble("已投递，记录未保存。再次拖动只会重试保存。", duration: 3.5)
    }
    guard receipt.localCommitOutcome == .committed else { return }

    // 1. Click-through drop-landing confirmation FX right at the external input box drop cursor!
    if let dropScreenPoint, let theme = runtimeContext?.themeController.activeTheme {
      ClayBufferFXController.shared.showExternalDropLandingFX(
        at: dropScreenPoint,
        targetAppName: targetAppName,
        needsAccessibilityForText: needsAccessibilityForText,
        theme: theme
      )
    }

    presentCommittedDelivery(receipt, item: snapshotItem, source: sourceCardScreenPoint ?? dropScreenPoint,
                             needsAccessibilityForText: needsAccessibilityForText)
  }

  private func presentCommittedDelivery(
    _ receipt: BufferDeliveryCommitResult, item: BufferItem, source: NSPoint?, needsAccessibilityForText: Bool
  ) {
    ClayBufferFXController.shared.dismissQuickSpitCard(delivered: item.id)
    markDeliveredHighlight(item.id)
    if receipt.autoSwallowed {
      presentSwallow(item, from: source, action: .autoSwallow, source: "发完自动吞")
    } else {
      runtimeContext?.floatingStage.triggerCelebrationSparks()
      playFeedback(.deliver, source: "充能投递", strength: 0.30)
      playAudio("deliver")
      if !needsAccessibilityForText { speak("buffer.deliver", duration: 2.5) }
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
    guard case .restored(let restored) = store?.restoreItemFromBellyResult(itemId: itemId) else { return }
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
    runtimeContext?.autonomyController?.endLiftFeedback()
    continuousShakeSpitCount = 0
  }

  /// Progressive shake anticipation feedback while lifting Naiwa ONLY when a Buffer panel is open
  /// AND fresh (<=60s) belly cards are ready to slosh & spit!
  @discardableResult
  public func handleDesktopLiftShakeProgress(step: Int, nowMs: Int64 = CoreClock.nowMs()) -> Bool {
    guard isActive, isBufferPanelOpenNow, !freshBellyItems(nowMs: nowMs).isEmpty else { return false }
    if let activationID { runtimeContext?.autonomyController?.beginLiftFeedback(owner: activationID) }
    runtimeContext?.floatingStage.emitParticles(.oscillatingMotes(step: step))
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

    guard let store else { return false }
    switch store.spitOutLatestFreshBellyItemResult(withinMs: Self.shakeSpitFreshnessWindowMs, nowMs: nowMs) {
    case .restored(let spat):
      continuousShakeSpitCount += 1
      runtimeContext?.autonomyController?.markPendingLiftShakeDizzyFromPlugin()
      let destination = openPanelDestination()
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
        customSpitDialogueKey: dialogueKey
      )
      return true
    case .persistenceFailed, .notFound: return false
    case .noFreshItem: break
    }

    // Kept shaking after spitting all fresh cards out -> puff cute empty white air rings!
    if continuousShakeSpitCount > 0 {
      runtimeContext?.autonomyController?.markPendingLiftShakeDizzyFromPlugin()
      runtimeContext?.floatingStage.emitParticles(.airRings)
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
  func interceptPoke() -> Bool {
    guard handleRecentSwallowBellyPoke() else { return false }
    runtimeContext?.autonomyController?.recordPluginInteraction("刚吞完卡被戳肚皮")
    return true
  }

  public func handleRecentSwallowBellyPoke() -> Bool {
    guard isActive, !bellyItems.isEmpty, let context = runtimeContext else { return false }
    let nowMs = CoreClock.nowMs()
    guard nowMs <= recentSwallowPokeUntilMs else { return false }
    guard !context.blocksPluginFeedback,
          context.autonomyController?.isFocusProtectedNow != true,
          PetChoiceBubbleController.shared.activeCardKind == .none else { return false }
    recentSwallowPokeUntilMs = 0
    context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.32)
    if let particles = bellyFullnessTier.particles { context.floatingStage.emitParticles(particles) }
    speak("buffer.poke.after_swallow", duration: 2.4)
    return true
  }

  /// Gently invites desktop Naiwa to hop beside the Buffer workbench window when opened.
  public func notifyWorkbenchPresented(windowFrame: NSRect?) {
    guard isActive, snapshotMode == nil, let windowFrame else { return }
    runtimeContext?.autonomyController?.hopNearScreenRect(windowFrame, source: "充能工作台")
  }

  /// Physical inventory belongs to the successful save. All subsequent cues belong
  /// to a cancellable body performance, even when the resolved pose is built in.
  private func presentSwallow(
    _ item: BufferItem, from origin: CGPoint?, action: PlaybackActionSource, source: String
  ) {
    var tier: BufferBellyFullnessTier?
    if action != .desktopDrop {
      tier = bellyFullnessTier
      bellyBounceRevision += 1
      lastPostSwallowTierForTesting = tier
      recentSwallowPokeUntilMs = CoreClock.nowMs() + 6_500
      runtimeContext?.autonomyController?.noteBufferSwallowNourishment(bellyCount: bellyItems.count)
    }
    guard let context = runtimeContext, let owner = activationID, context.floatingStage.isActive,
          context.floatingStage.primaryMountGeneration != nil,
          let autonomy = context.autonomyController else { return }
    ClayBufferFXController.shared.dismissQuickSpitCard()
    context.floatingStage.setDropHoverAura(false)
    guard let subscription = observeBody(context, owner: owner) else { return }
    let old = swallow
    let request = UUID()
    swallow = Swallow(request: request, item: item, origin: origin ?? NSEvent.mouseLocation, tier: tier)
    let admission = autonomy.admitPluginPlayback(Feedback.swallow.intent, action: action, source: source,
                                                owner: owner, requestID: request, performanceID: subscription.performanceID)
    switch admission {
    case .accepted(let id) where id.resolvedIntent == Feedback.swallow.intent:
      playbackSubscription = subscription
    case .coalesced(let current):
      subscription.cancel()
      swallow = old?.request == current.requestID ? old : nil
      if let tier { swallow?.tier = tier }
    default:
      subscription.cancel()
      swallow = old?.request == context.floatingStage.primaryPlaybackIdentity?.requestID ? old : nil
    }
  }

  /// Reserve the ticket before admission. A hot first frame can commit on the same call stack.
  private func observeBody(_ context: CapabilityRuntimeContext, owner: UUID) -> PlaybackSubscriptionToken? {
    context.subscribeToPlayback(moduleId: descriptor.id, activationID: owner, performanceID: UUID()) {
      [weak self] event in self?.receive(event)
    }
  }

  private func receive(_ event: PlaybackEvent) {
    guard event.identity.ownerActivationID == activationID, let context = runtimeContext else { return }
    switch event {
    case .cancelled(let identity):
      ClayBufferFXController.shared.cancelSwallow(identity.performanceID)
      if swallow?.request == identity.requestID { swallow = nil }
      if pendingSpit?.request == identity.requestID { pendingSpit = nil }
    case .presentation(let frame, let state):
      guard let mouth = context.floatingStage.presentingMouthPoint,
            let swallow, frame.identity.requestID == swallow.request else { return }
      ClayBufferFXController.shared.presentSwallow(
        frame, phase: state.card, item: swallow.item, from: swallow.origin,
        mouth: mouth, theme: context.themeController.activeTheme)
    case .cues(let frame, let cues):
      guard context.floatingStage.isActive, frame.identity.segmentKind == .body else { return }
      if frame.identity.resolvedIntent == Feedback.spit.intent,
         self.pendingSpit?.request == frame.identity.requestID, cues.contains(.spitRelease) {
        let release = self.pendingSpit?.fire
        self.pendingSpit = nil
        release?()
        return
      }
      guard let swallow = self.swallow, frame.identity.requestID == swallow.request,
            frame.identity.resolvedIntent == Feedback.swallow.intent else { return }
      if frame.frameIndex == 0 {
        self.patFrames.removeAll(keepingCapacity: true)
        self.playAudio("swallow")
        self.speak(swallow.tier == nil ? "buffer.ingest.desktop" : "buffer.swallow", duration: 2.2)
      }
      for cue in cues {
        switch cue {
        case .visibleContact:
          context.floatingStage.emitParticles(.travelingGlow)
        case .bellyPat(let frame):
          guard let tier = swallow.tier else { continue }
          self.patFrames.append(frame)
          if let particles = tier.particles { context.floatingStage.emitParticles(particles) }
          context.floatingStage.triggerPrimaryJellyImpulse(strength: tier == .stuffed ? 0.24 : 0.16)
          if frame == 206 {
            let key: String
            switch tier {
            case .empty, .cozy: key = "buffer.aftertaste.cozy"
            case .snug: key = "buffer.aftertaste.snug"
            case .stuffed: key = "buffer.aftertaste.stuffed"
            }
            self.speak(key, duration: 2.8)
          }
        default: break
        }
      }
    }
  }

  private func didRestore(
    item: BufferItem,
    announce: Bool,
    fromShake: Bool,
    targetScreenPoint: NSPoint?,
    customSpitDialogueKey: String? = nil
  ) {

    let executeSpitBurst: @MainActor () -> Void = { [weak self] in
      guard let self, self.isActive else { return }
      self.runtimeContext?.floatingStage.emitParticles(.outwardRipple)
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
                let ctx = self.runtimeContext, let delivery = self.deliveryContext(),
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
            deliveryContext: delivery,
            onOpenWorkbench: { [weak ctx] in
              ctx?.onExpandMainWindowToRoute?(PetHubRouteId.bufferCharge)
            }
          )
        }

        if let mouth = startMouth, context.floatingStage.isActive {
          let destination: NSPoint
          if let explicit = targetScreenPoint {
            destination = explicit
          } else if let openDest = self.openPanelDestination() {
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
            lift: fromShake ? context.autonomyController?.activeLiftToken : nil,
            onArrived: showQuickSpitIfWorkbenchClosed
          )
        } else {
          showQuickSpitIfWorkbenchClosed()
        }
      }
    }

    if let context = runtimeContext, let owner = activationID,
       let autonomy = context.autonomyController, context.floatingStage.isActive,
       let mount = context.floatingStage.primaryMountGeneration {
      if fromShake {
        if let token = autonomy.activeLiftToken,
           token.authorizesShakeSpit(activeLift: autonomy.activeLiftToken, activeOwner: activationID),
           token.mountGeneration == mount {
          context.floatingStage.playTimedOverlay(BufferChargeEffects.lifted, token: token)
          executeSpitBurst()
        }
      } else if let subscription = observeBody(context, owner: owner) {
        let request = UUID()
        pendingSpit = (request, executeSpitBurst)
        if case .accepted(let id) = autonomy.admitPluginPlayback(
          Feedback.spit.intent, action: .userSpit, source: "肚皮吐回", owner: owner, requestID: request,
          performanceID: subscription.performanceID
        ), id.resolvedIntent == Feedback.spit.intent {
          playbackSubscription = subscription
          context.floatingStage.triggerPrimaryJellyImpulse(strength: 0.24)
        } else {
          subscription.cancel()
          pendingSpit = nil
        }
      }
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
    guard let context = runtimeContext, let owner = activationID,
          let autonomy = context.autonomyController else { return }
    if case .accepted = autonomy.admitPluginPlayback(
      feedback.intent, action: .pluginIngest, source: source, owner: owner
    ) {
      context.floatingStage.triggerPrimaryJellyImpulse(strength: strength)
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
