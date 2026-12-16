import Foundation
import Observation
import PetCore

public enum BufferDomainEvent: Sendable, Equatable {
  case itemCreated(itemId: String)
  case itemsReordered
  case itemDelivered(itemId: String, autoSwallowed: Bool)
  case itemsSwallowed(itemIds: [String])
  case itemRestored(itemId: String)
  case bellyCleared(count: Int, deletedFileCount: Int)
  case backlogChanged(canvasCount: Int, stagedCount: Int, bellyCount: Int)
}

/// Pure Swift Buffer domain store decoupled from UI and PetCore internals,
/// with managed attachment reclamation and structured storage diagnostics.
@MainActor
@Observable
public final class BufferStore {
  public private(set) var items: [BufferItem] = []
  private var savedPreferences = BufferPreferences()
  public var preferences: BufferPreferences {
    get { savedPreferences }
    set {
      guard newValue != savedPreferences,
            persist(BufferSnapshot(items: items, preferences: newValue)) else { return }
      savedPreferences = newValue
    }
  }
  public var lastHighlightedItemId: String?
  public private(set) var diagnostics: [CoreDiagnostic] = []

  /// Recovery is session-local. Never retain a failed candidate in the snapshot
  /// that an unrelated edit, reorder or preference change will save.
  public var pendingLocalRecoveryIds: Set<String> { Set(pendingDeliveries.keys) }
  fileprivate struct Delivery {
    let file: BufferFileDeliveryOutcome
    let text: BufferTrailingTextOutcome
    let autoSwallow: Bool
  }
  private var pendingDeliveries: [String: Delivery] = [:]

  /// Transfer only failed receipts across an in-process module reload. Drafts,
  /// attempts and UI state belong to the old activation.
  package struct LocalRecovery {
    fileprivate let original: BufferItem
    fileprivate let delivery: Delivery
  }

  package func takeLocalRecoveries() -> [LocalRecovery] {
    defer { pendingDeliveries.removeAll() }
    return items.compactMap { item in
      pendingDeliveries[item.id].map { LocalRecovery(original: item, delivery: $0) }
    }
  }

  package func restoreLocalRecoveries(_ receipts: [LocalRecovery]) {
    for receipt in receipts where receipt.original.isOnCanvas && items.contains(receipt.original) {
      pendingDeliveries[receipt.original.id] = receipt.delivery
    }
  }

  @ObservationIgnored private var deliveryAttempts: [String: BufferDeliveryAttempt] = [:]

  private let persistence: any BufferPersistence
  private let attachmentCleaner: (any AttachmentFileCleaner)?
  private var eventObservers: [UUID: @MainActor (BufferDomainEvent) -> Void] = [:]

  public init(
    persistence: any BufferPersistence = InMemoryBufferPersistence(),
    attachmentCleaner: (any AttachmentFileCleaner)? = nil
  ) {
    self.persistence = persistence
    self.attachmentCleaner = attachmentCleaner
    do {
      if let loaded = try persistence.load() {
        self.items = loaded.items
        self.savedPreferences = loaded.preferences
      }
    } catch {
      diagnostics.append(CoreDiagnostic(
        code: "buffer_recovered_from_corrupt",
        message: error.localizedDescription
      ))
    }
  }

  public var canvasItems: [BufferItem] {
    items.filter(\.isOnCanvas).sorted(by: Self.canvasPrecedes)
  }

  private nonisolated static func canvasPrecedes(_ lhs: BufferItem, _ rhs: BufferItem) -> Bool {
    if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
    return lhs.createdAtMs > rhs.createdAtMs
  }

  public var stagedCanvasItems: [BufferItem] {
    canvasItems.filter { $0.lifecycle == .staged }
  }

  public var bellyItems: [BufferItem] {
    items
      .filter(\.isInBelly)
      .sorted { $0.updatedAtMs > $1.updatedAtMs }
  }

  @discardableResult
  public func observeEvents(_ handler: @escaping @MainActor (BufferDomainEvent) -> Void) -> UUID {
    let token = UUID()
    eventObservers[token] = handler
    return token
  }

  public func removeObserver(_ token: UUID) {
    eventObservers.removeValue(forKey: token)
  }

  @discardableResult
  public func createItem(text: String, attachments: [BufferAttachment] = []) -> BufferItem? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || !attachments.isEmpty else { return nil }

    let now = CoreClock.nowMs()
    let item = BufferItem(
      text: trimmed,
      attachments: attachments,
      lifecycle: .staged,
      sentCount: 0,
      bucketId: nil,
      createdAtMs: now,
      updatedAtMs: now
    )
    var nextItems = items
    nextItems.append(item)
    moveToCanvasFront(nextItems.count - 1, in: &nextItems)
    guard commit(nextItems) else { return nil }
    emit(.itemCreated(itemId: item.id))
    emitBacklog()
    return item
  }

  public func updateItemText(itemId: String, text: String) {
    guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty && items[idx].attachments.isEmpty {
      permanentlyDeleteItem(itemId: itemId)
      return
    }
    var nextItems = items
    nextItems[idx].text = trimmed
    nextItems[idx].updatedAtMs = CoreClock.nowMs()
    commit(nextItems, changedIds: [itemId])
  }

  /// Appends new multimodal attachments onto an existing card cleanly.
  public func addAttachments(toItemId itemId: String, attachments: [BufferAttachment]) {
    _ = addAttachmentsCommit(toItemId: itemId, attachments: attachments)
  }

  /// The vault can release newly staged files if the target vanished or saving failed.
  @discardableResult
  public func addAttachmentsCommit(toItemId itemId: String, attachments: [BufferAttachment]) -> Bool {
    guard !attachments.isEmpty, let idx = items.firstIndex(where: { $0.id == itemId }) else { return false }
    var nextItems = items
    nextItems[idx].attachments.append(contentsOf: attachments)
    nextItems[idx].updatedAtMs = CoreClock.nowMs()
    return commit(nextItems, changedIds: [itemId])
  }

  /// Removes a single attachment from a card and safely reclaims its managed file + thumbnail.
  /// If the card now has empty text and zero attachments, deletes the empty card cleanly.
  @discardableResult
  public func removeAttachment(fromItemId itemId: String, attachmentId: String) -> Bool {
    guard let idx = items.firstIndex(where: { $0.id == itemId }),
          let attIdx = items[idx].attachments.firstIndex(where: { $0.id == attachmentId }) else {
      return false
    }
    var nextItems = items
    let removed = nextItems[idx].attachments.remove(at: attIdx)
    let isEmpty = nextItems[idx].isEmpty
    if isEmpty {
      nextItems.remove(at: idx)
    } else {
      nextItems[idx].updatedAtMs = CoreClock.nowMs()
    }
    guard commit(nextItems, changedIds: [itemId]) else { return false }
    deleteUnreferencedAttachments(removed.managedPaths)
    if isEmpty { emitBacklog() }
    return true
  }

  public func reorderCanvasItems(orderedIds: [String]) {
    let canvas = canvasItems
    var remaining = Set(canvas.map(\.id))
    let cleanOrder = orderedIds.filter { remaining.remove($0) != nil }
    guard !cleanOrder.isEmpty else { return }

    let order = cleanOrder + canvas.map(\.id).filter { remaining.remove($0) != nil }
    let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    var nextItems = items
    for idx in nextItems.indices where nextItems[idx].isOnCanvas {
      if let rank = ranks[nextItems[idx].id] { nextItems[idx].sortOrder = rank }
    }
    guard commit(nextItems) else { return }
    emit(.itemsReordered)
  }

  public func markItemDelivered(itemId: String) {
    _ = markItemDeliveredResult(itemId: itemId)
  }

  /// Only the current, complete card may initiate native delivery. Sorting is
  /// allowed while a row is mounted, edits in the same millisecond are not.
  public func canStartDelivery(of snapshot: BufferItem) -> Bool {
    guard !pendingLocalRecoveryIds.contains(snapshot.id),
          let live = items.first(where: { $0.id == snapshot.id && $0.isOnCanvas }) else { return false }
    return live.updatedAtMs == snapshot.updatedAtMs && live.sentCount == snapshot.sentCount
      && live.text == snapshot.text && live.attachments == snapshot.attachments
  }

  /// A later attempt supersedes an earlier callback for the same card.
  public func beginDeliveryAttempt(itemId: String, activationID: UUID) -> BufferDeliveryAttempt? {
    guard pendingDeliveries[itemId] == nil,
          let item = items.first(where: { $0.id == itemId && $0.isOnCanvas }) else { return nil }
    let attempt = BufferDeliveryAttempt(
      itemId: itemId, attemptID: UUID(), itemRevision: item.updatedAtMs, activationID: activationID
    )
    deliveryAttempts[itemId] = attempt
    return attempt
  }

  public func isCurrentDeliveryAttempt(_ attempt: BufferDeliveryAttempt, activationID: UUID?) -> Bool {
    attempt.activationID == activationID && deliveryAttempts[attempt.itemId] == attempt
      && items.contains { $0.id == attempt.itemId && $0.isOnCanvas && $0.updatedAtMs == attempt.itemRevision }
  }

  @discardableResult
  public func markItemDeliveredResult(
    itemId: String,
    fileDeliveryOutcome: BufferFileDeliveryOutcome = .delivered,
    deliveredAttachmentIDs: [String]? = nil,
    trailingTextOutcome: BufferTrailingTextOutcome = .notApplicable,
    attempt: BufferDeliveryAttempt? = nil,
    currentActivationID: UUID? = nil,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> BufferDeliveryCommitResult {
    let attachments = items.first { $0.id == itemId }?.attachments ?? []
    // A native multi-file receipt must prove every requested attachment, in
    // order. In particular a surviving subset cannot authorize automatic storage.
    let requiresEvidence = attachments.count > 1 || deliveredAttachmentIDs != nil
    // Direct legacy confirmations have no native attempt. They can only
    // confirm a multi-file card if every original file is still available.
    let matchesSelection = deliveredAttachmentIDs == attachments.map(\.id)
      || (attempt == nil && deliveredAttachmentIDs == nil)
    let incomplete = fileDeliveryOutcome == .delivered && requiresEvidence
      && (!matchesSelection || !attachments.allSatisfy { AttachmentVault.isRegularFile(at: URL(fileURLWithPath: $0.path)) })
    let delivery = Delivery(
      file: incomplete ? .failed : fileDeliveryOutcome, text: trailingTextOutcome, autoSwallow: preferences.autoSwallowAfterDelivery
    )
    func skipped(_ outcome: BufferLocalCommitOutcome) -> BufferDeliveryCommitResult {
      BufferDeliveryCommitResult(
        itemId: itemId, fileDeliveryOutcome: delivery.file, trailingTextOutcome: delivery.text,
        localCommitOutcome: outcome, autoSwallowed: false, pendingLocalRecovery: pendingDeliveries[itemId] != nil
      )
    }
    guard let idx = items.firstIndex(where: { $0.id == itemId && $0.isOnCanvas }) else {
      return skipped(.notFound)
    }
    if let attempt {
      guard attempt.itemId == itemId, isCurrentDeliveryAttempt(attempt, activationID: currentActivationID) else {
        return skipped(.staleAttempt)
      }
    } else if deliveryAttempts[itemId] != nil {
      return skipped(.staleAttempt)
    }
    guard pendingDeliveries[itemId] == nil else { return skipped(.notAttempted) }

    let item = items[idx]
    let hasFiles = !item.attachments.isEmpty
    let mixed = hasFiles && !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    // The legacy callback can stamp a non-auto delivery, but cannot certify
    // that a mixed drag's delayed paste ran. Never infer that from a file drop.
    let fileComplete = delivery.file == .delivered || (!hasFiles && delivery.file == .notApplicable)
    let textComplete = delivery.text == .autoPasteDispatched
      || (delivery.text == .notApplicable && !(mixed && delivery.autoSwallow))
    guard fileComplete && textComplete else {
      if delivery.file == .failed || delivery.file == .cancelled
        || delivery.text == .cancelled || delivery.text == .copiedToClipboardFallback {
        deliveryAttempts[itemId] = nil
      }
      return skipped(.notAttempted)
    }
    return commitDelivery(delivery, at: idx, nowMs: nowMs)
  }

  /// Rebuild only the local mutation from the latest committed items. A retry
  /// never dispatches a file or paste, and a consumed receipt cannot run twice.
  @discardableResult
  public func retryPendingLocalRecovery(
    itemId: String, nowMs: Int64 = CoreClock.nowMs()
  ) -> BufferDeliveryCommitResult? {
    guard let delivery = pendingDeliveries[itemId],
          let idx = items.firstIndex(where: { $0.id == itemId && $0.isOnCanvas }) else { return nil }
    return commitDelivery(delivery, at: idx, nowMs: nowMs)
  }

  private func commitDelivery(_ delivery: Delivery, at idx: Int, nowMs: Int64) -> BufferDeliveryCommitResult {
    let itemId = items[idx].id
    var nextItems = items
    nextItems[idx].lifecycle = .sent
    nextItems[idx].sentCount += 1
    nextItems[idx].updatedAtMs = nowMs
    if delivery.autoSwallow {
      nextItems[idx].updatedAtMs = nextBellyTimestamp(nowMs)
      nextItems[idx].bucketId = BufferItem.bellyBucketId
      nextItems[idx].swallowedAtMs = nowMs
    }
    let saved = commit(nextItems, changedIds: [itemId])
    let result = BufferDeliveryCommitResult(
      itemId: itemId, fileDeliveryOutcome: delivery.file, trailingTextOutcome: delivery.text,
      localCommitOutcome: saved ? .committed : .persistenceFailed,
      autoSwallowed: saved && delivery.autoSwallow, pendingLocalRecovery: !saved
    )
    guard saved else {
      deliveryAttempts[itemId] = nil
      if pendingDeliveries[itemId] == nil {
        pendingDeliveries[itemId] = delivery
        diagnostics.append(CoreDiagnostic(
          code: "buffer_delivery_pending_local_recovery",
          message: "External delivery completed. Retry only the local commit."
        ))
      }
      return result
    }
    emit(.itemDelivered(itemId: itemId, autoSwallowed: result.autoSwallowed))
    emitBacklog()
    return result
  }

  public func swallowItems(ids: [String], nowMs: Int64 = CoreClock.nowMs()) {
    _ = swallowItemsCommit(ids: ids, nowMs: nowMs)
  }

  @discardableResult
  public func swallowItemsCommit(ids: [String], nowMs: Int64 = CoreClock.nowMs()) -> BufferSwallowCommitResult {
    let idSet = Set(ids)
    var nextTimestamp = nextBellyTimestamp(nowMs)
    var nextItems = items
    var moved: [String] = []
    for idx in items.indices where idSet.contains(items[idx].id) && items[idx].isOnCanvas {
      nextItems[idx].bucketId = BufferItem.bellyBucketId
      nextItems[idx].updatedAtMs = nextTimestamp
      nextItems[idx].swallowedAtMs = nowMs
      nextTimestamp += 1
      moved.append(items[idx].id)
    }
    guard !moved.isEmpty else { return .noChange }
    guard commit(nextItems, changedIds: moved) else { return .persistenceFailed }
    emit(.itemsSwallowed(itemIds: moved))
    emitBacklog()
    return .committed(itemIds: moved)
  }

  @discardableResult
  public func restoreItemFromBelly(itemId: String) -> BufferItem? {
    restoreItemFromBellyResult(itemId: itemId).restoredItem
  }

  @discardableResult
  public func restoreItemFromBellyResult(itemId: String) -> BufferRestoreResult {
    guard let idx = items.firstIndex(where: { $0.id == itemId && $0.isInBelly }) else { return .notFound }
    var nextItems = items
    nextItems[idx].bucketId = nil
    nextItems[idx].swallowedAtMs = nil
    nextItems[idx].lifecycle = .staged
    nextItems[idx].updatedAtMs = CoreClock.nowMs()
    moveToCanvasFront(idx, in: &nextItems)
    guard commit(nextItems, changedIds: [itemId]) else { return .persistenceFailed }
    lastHighlightedItemId = itemId
    emit(.itemRestored(itemId: itemId))
    emitBacklog()
    return .restored(nextItems[idx])
  }

  /// Belly items swallowed within the last `withinMs` window (newest first), used by the
  /// 1-minute open-panel continuous shake-to-spit interaction.
  public func freshBellyItems(withinMs: Int64 = 60_000, nowMs: Int64 = CoreClock.nowMs()) -> [BufferItem] {
    bellyItems.filter { item in
      guard let sw = item.swallowedAtMs else { return false }
      let age = nowMs - sw
      return age >= 0 && age <= withinMs
    }
  }

  @discardableResult
  public func spitOutLatestFreshBellyItem(withinMs: Int64 = 60_000, nowMs: Int64 = CoreClock.nowMs()) -> BufferItem? {
    spitOutLatestFreshBellyItemResult(withinMs: withinMs, nowMs: nowMs).restoredItem
  }

  @discardableResult
  public func spitOutLatestFreshBellyItemResult(
    withinMs: Int64 = 60_000, nowMs: Int64 = CoreClock.nowMs()
  ) -> BufferRestoreResult {
    guard let latest = freshBellyItems(withinMs: withinMs, nowMs: nowMs).first else { return .noFreshItem }
    return restoreItemFromBellyResult(itemId: latest.id)
  }

  @discardableResult
  public func spitOutLatestBellyItem() -> BufferItem? {
    guard let latest = bellyItems.first else { return nil }
    return restoreItemFromBelly(itemId: latest.id)
  }

  public func permanentlyDeleteItem(itemId: String) {
    guard let target = items.first(where: { $0.id == itemId }) else { return }
    let nextItems = items.filter { $0.id != itemId }
    guard commit(nextItems, changedIds: [itemId]) else { return }
    deleteUnreferencedAttachments(collectAttachmentPaths(for: [target]))
    emitBacklog()
  }

  public func emptyBelly() {
    let inside = bellyItems
    guard !inside.isEmpty else { return }
    let nextItems = items.filter(\.isOnCanvas)
    guard commit(nextItems, changedIds: inside.map(\.id)) else { return }
    let deletedFiles = deleteUnreferencedAttachments(collectAttachmentPaths(for: inside))
    emit(.bellyCleared(count: inside.count, deletedFileCount: deletedFiles))
    emitBacklog()
  }

  public func syncInitialBacklog() {
    emitBacklog()
  }

  private func nextBellyTimestamp(_ now: Int64) -> Int64 {
    max(now, (bellyItems.first?.updatedAtMs ?? 0) + 1)
  }

  @discardableResult
  private func deleteUnreferencedAttachments(_ paths: [String]) -> Int {
    guard let attachmentCleaner else { return 0 }
    let retained = Set(collectAttachmentPaths(for: items))
    return attachmentCleaner.deleteManagedFiles(at: paths.filter { !retained.contains($0) })
  }

  private func collectAttachmentPaths(for targetItems: [BufferItem]) -> [String] {
    targetItems.flatMap(\.attachments).flatMap(\.managedPaths)
  }

  private func moveToCanvasFront(_ index: Int, in nextItems: inout [BufferItem]) {
    let others = nextItems.indices
      .filter { $0 != index && nextItems[$0].isOnCanvas }
      .sorted { Self.canvasPrecedes(nextItems[$0], nextItems[$1]) }
    nextItems[index].sortOrder = 0
    for (rank, idx) in others.enumerated() {
      nextItems[idx].sortOrder = rank + 1
    }
  }

  private func emitBacklog() {
    emit(.backlogChanged(
      canvasCount: canvasItems.count,
      stagedCount: stagedCanvasItems.count,
      bellyCount: bellyItems.count
    ))
  }

  private func emit(_ event: BufferDomainEvent) {
    for handler in eventObservers.values {
      handler(event)
    }
  }

  @discardableResult
  private func commit(_ nextItems: [BufferItem], changedIds: [String] = []) -> Bool {
    guard persist(BufferSnapshot(items: nextItems, preferences: preferences)) else { return false }
    items = nextItems
    // Content and membership changes retire old receipts even for two edits
    // in the same millisecond. Sorting unrelated cards does not retire them.
    for id in changedIds {
      deliveryAttempts[id] = nil
      if pendingDeliveries[id] != nil { pendingDeliveries[id] = nil }
    }
    if let highlighted = lastHighlightedItemId, changedIds.contains(highlighted),
       !nextItems.contains(where: { $0.id == highlighted && $0.isOnCanvas }) {
      lastHighlightedItemId = nil
    }
    return true
  }

  private func persist(_ snapshot: BufferSnapshot) -> Bool {
    do {
      try persistence.save(snapshot)
      return true
    } catch {
      diagnostics.append(CoreDiagnostic(
        code: "buffer_persist_failed",
        message: error.localizedDescription
      ))
      return false
    }
  }
}
