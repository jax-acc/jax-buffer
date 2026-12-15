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
  public var preferences: BufferPreferences = BufferPreferences() {
    didSet {
      guard preferences != oldValue else { return }
      persist()
    }
  }
  public var lastHighlightedItemId: String?
  public private(set) var diagnostics: [CoreDiagnostic] = []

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
        self.preferences = loaded.preferences
      }
    } catch {
      diagnostics.append(CoreDiagnostic(
        code: "buffer_recovered_from_corrupt",
        message: error.localizedDescription
      ))
    }
  }

  public var canvasItems: [BufferItem] {
    items
      .filter(\.isOnCanvas)
      .sorted { lhs, rhs in
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        return lhs.createdAtMs > rhs.createdAtMs
      }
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
    let minOrder = canvasItems.map(\.sortOrder).min() ?? 1
    let item = BufferItem(
      text: trimmed,
      attachments: attachments,
      lifecycle: .staged,
      sentCount: 0,
      bucketId: nil,
      sortOrder: minOrder - 1,
      createdAtMs: now,
      updatedAtMs: now
    )
    let previousItems = items
    items.append(item)
    normalizeCanvasSortOrder()
    guard persist() else {
      items = previousItems
      return nil
    }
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
    items[idx].text = trimmed
    items[idx].updatedAtMs = CoreClock.nowMs()
    persist()
  }

  /// Appends new multimodal attachments onto an existing card cleanly.
  public func addAttachments(toItemId itemId: String, attachments: [BufferAttachment]) {
    guard !attachments.isEmpty, let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
    items[idx].attachments.append(contentsOf: attachments)
    items[idx].updatedAtMs = CoreClock.nowMs()
    persist()
  }

  /// Removes a single attachment from a card and safely reclaims its managed file + thumbnail.
  /// If the card now has empty text and zero attachments, deletes the empty card cleanly.
  @discardableResult
  public func removeAttachment(fromItemId itemId: String, attachmentId: String) -> Bool {
    guard let idx = items.firstIndex(where: { $0.id == itemId }),
          let attIdx = items[idx].attachments.firstIndex(where: { $0.id == attachmentId }) else {
      return false
    }
    let previousItems = items
    let removed = items[idx].attachments.remove(at: attIdx)
    let isEmpty = items[idx].isEmpty
    if isEmpty {
      items.remove(at: idx)
    } else {
      items[idx].updatedAtMs = CoreClock.nowMs()
    }
    guard persist() else {
      items = previousItems
      return false
    }
    deleteUnreferencedAttachments([removed.path] + (removed.thumbnailPath.map { [$0] } ?? []))
    if isEmpty { emitBacklog() }
    return true
  }

  public func reorderCanvasItems(orderedIds: [String]) {
    let validCanvas = Set(canvasItems.map(\.id))
    let cleanOrder = orderedIds.filter { validCanvas.contains($0) }
    guard !cleanOrder.isEmpty else { return }

    var nextOrder = 0
    for id in cleanOrder {
      if let idx = items.firstIndex(where: { $0.id == id }) {
        items[idx].sortOrder = nextOrder
        nextOrder += 1
      }
    }
    for item in canvasItems where !cleanOrder.contains(item.id) {
      if let idx = items.firstIndex(where: { $0.id == item.id }) {
        items[idx].sortOrder = nextOrder
        nextOrder += 1
      }
    }
    persist()
    emit(.itemsReordered)
  }

  public func markItemDelivered(itemId: String) {
    guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
    let now = CoreClock.nowMs()
    items[idx].lifecycle = .sent
    items[idx].sentCount += 1
    items[idx].updatedAtMs = now

    let autoSwallow = preferences.autoSwallowAfterDelivery
    if autoSwallow {
      items[idx].updatedAtMs = nextBellyTimestamp(now)
      items[idx].bucketId = BufferItem.bellyBucketId
      items[idx].swallowedAtMs = now
    }
    persist()
    emit(.itemDelivered(itemId: itemId, autoSwallowed: autoSwallow))
    emitBacklog()
  }

  public func swallowItems(ids: [String], nowMs: Int64 = CoreClock.nowMs()) {
    let idSet = Set(ids)
    var nextTimestamp = nextBellyTimestamp(nowMs)
    var moved: [String] = []
    for idx in items.indices where idSet.contains(items[idx].id) && items[idx].isOnCanvas {
      items[idx].bucketId = BufferItem.bellyBucketId
      items[idx].updatedAtMs = nextTimestamp
      items[idx].swallowedAtMs = nowMs
      nextTimestamp += 1
      moved.append(items[idx].id)
    }
    guard !moved.isEmpty else { return }
    persist()
    emit(.itemsSwallowed(itemIds: moved))
    emitBacklog()
  }

  @discardableResult
  public func restoreItemFromBelly(itemId: String) -> BufferItem? {
    guard let idx = items.firstIndex(where: { $0.id == itemId && $0.isInBelly }) else { return nil }
    let now = CoreClock.nowMs()
    let minOrder = canvasItems.map(\.sortOrder).min() ?? 1
    items[idx].bucketId = nil
    items[idx].swallowedAtMs = nil
    items[idx].lifecycle = .staged
    items[idx].sortOrder = minOrder - 1
    items[idx].updatedAtMs = now
    normalizeCanvasSortOrder()
    lastHighlightedItemId = itemId
    persist()
    emit(.itemRestored(itemId: itemId))
    emitBacklog()
    return items[idx]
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
    guard let latest = freshBellyItems(withinMs: withinMs, nowMs: nowMs).first else { return nil }
    return restoreItemFromBelly(itemId: latest.id)
  }

  @discardableResult
  public func spitOutLatestBellyItem() -> BufferItem? {
    guard let latest = bellyItems.first else { return nil }
    return restoreItemFromBelly(itemId: latest.id)
  }

  public func permanentlyDeleteItem(itemId: String) {
    guard let target = items.first(where: { $0.id == itemId }) else { return }
    let previousItems = items
    items.removeAll { $0.id == itemId }
    guard persist() else {
      items = previousItems
      return
    }
    deleteUnreferencedAttachments(collectAttachmentPaths(for: [target]))
    emitBacklog()
  }

  public func emptyBelly() {
    let inside = bellyItems
    guard !inside.isEmpty else { return }
    let previousItems = items
    items.removeAll { $0.isInBelly }
    guard persist() else {
      items = previousItems
      return
    }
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
    var paths: [String] = []
    for item in targetItems {
      for att in item.attachments {
        paths.append(att.path)
        if let thumb = att.thumbnailPath {
          paths.append(thumb)
        }
      }
    }
    return paths
  }

  private func normalizeCanvasSortOrder() {
    let ordered = canvasItems.map(\.id)
    for (rank, id) in ordered.enumerated() {
      if let idx = items.firstIndex(where: { $0.id == id }) {
        items[idx].sortOrder = rank
      }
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
  private func persist() -> Bool {
    let snap = BufferSnapshot(items: items, preferences: preferences)
    do {
      try persistence.save(snap)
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
