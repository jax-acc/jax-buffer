import AppKit
import BufferDomain
@testable import JaxBufferApp
import SwiftUI
import Foundation
import Observation
import PetCore
import XCTest
import os

/// Fails exactly at the save boundary. Reads always see the last accepted snapshot.
private final class SwitchableBufferPersistence: BufferPersistence {
  private struct State: Sendable {
    var saved: BufferSnapshot
    var reject = false
    var attempts = 0
  }
  private let state: OSAllocatedUnfairLock<State>

  init(_ initial: BufferSnapshot = BufferSnapshot()) {
    state = OSAllocatedUnfairLock(initialState: State(saved: initial))
  }

  var reject: Bool {
    get { state.withLock { $0.reject } }
    set { state.withLock { $0.reject = newValue } }
  }
  var attempts: Int { state.withLock { $0.attempts } }
  var saved: BufferSnapshot { state.withLock { $0.saved } }

  func load() throws -> BufferSnapshot? { saved }

  func save(_ snapshot: BufferSnapshot) throws {
    try state.withLock {
      $0.attempts += 1
      if $0.reject { throw CocoaError(.fileWriteOutOfSpace) }
      $0.saved = snapshot
    }
  }
}

private final class RecordingAttachmentCleaner: AttachmentFileCleaner {
  private let paths = OSAllocatedUnfairLock(initialState: [String]())
  var deleted: [String] { paths.withLock { $0 } }
  func deleteManagedFiles(at paths: [String]) -> Int {
    self.paths.withLock { $0.append(contentsOf: paths) }
    return paths.count
  }
}

@MainActor
final class BufferCommitReliabilityTests: XCTestCase {
  private let file = BufferAttachment(name: "a.txt", path: "managed/a.txt", kind: .file)

  func testRejectedWritesNeverPublishCandidatesOrCleanFiles() {
    let only = BufferAttachment(name: "b.png", path: "managed/b.png", kind: .image, thumbnailPath: "thumb/b.png")
    let inside = BufferAttachment(name: "c.txt", path: "managed/c.txt", kind: .file)
    let initial = BufferSnapshot(items: [
      BufferItem(id: "a", text: "A"),
      BufferItem(id: "b", text: "B", attachments: [file], sortOrder: 1),
      BufferItem(id: "only", attachments: [only], sortOrder: 2),
      BufferItem(id: "belly", attachments: [inside], bucketId: BufferItem.bellyBucketId, swallowedAtMs: 100),
    ])
    let disk = SwitchableBufferPersistence(initial)
    disk.reject = true
    let cleaner = RecordingAttachmentCleaner()
    let store = BufferStore(persistence: disk, attachmentCleaner: cleaner)
    store.lastHighlightedItemId = "a"
    var events: [BufferDomainEvent] = []
    store.observeEvents { events.append($0) }
    let published = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = store.items
      _ = store.preferences
      _ = store.lastHighlightedItemId
    } onChange: {
      published.withLock { $0 = true }
    }

    func rejected(_ write: () -> Void, line: UInt = #line) {
      let attempts = disk.attempts
      let diagnostics = store.diagnostics.count
      write()
      XCTAssertEqual(disk.attempts, attempts + 1, line: line)
      XCTAssertEqual(disk.saved, initial, line: line)
      XCTAssertEqual(store.items, initial.items, line: line)
      XCTAssertEqual(store.preferences, initial.preferences, line: line)
      XCTAssertEqual(store.lastHighlightedItemId, "a", line: line)
      XCTAssertFalse(published.withLock { $0 }, "A transient candidate was observed", line: line)
      XCTAssertTrue(events.isEmpty, line: line)
      XCTAssertTrue(cleaner.deleted.isEmpty, line: line)
      XCTAssertEqual(store.diagnostics.dropFirst(diagnostics).first?.code, "buffer_persist_failed", line: line)
    }

    rejected { store.preferences.autoSwallowAfterDelivery = true }
    rejected { XCTAssertNil(store.createItem(text: "new")) }
    rejected { store.updateItemText(itemId: "a", text: "changed") }
    rejected { store.updateItemText(itemId: "a", text: "  ") }
    rejected { store.addAttachments(toItemId: "a", attachments: [file]) }
    rejected { XCTAssertFalse(store.removeAttachment(fromItemId: "b", attachmentId: file.id)) }
    rejected { XCTAssertFalse(store.removeAttachment(fromItemId: "only", attachmentId: only.id)) }
    rejected { store.reorderCanvasItems(orderedIds: ["only", "b", "a"]) }
    rejected { store.swallowItems(ids: ["a"]) }
    rejected { XCTAssertEqual(store.swallowItemsCommit(ids: ["a", "b"]), .persistenceFailed) }
    rejected { XCTAssertNil(store.restoreItemFromBelly(itemId: "belly")) }
    rejected { XCTAssertEqual(store.restoreItemFromBellyResult(itemId: "belly"), .persistenceFailed) }
    rejected { XCTAssertNil(store.spitOutLatestBellyItem()) }
    rejected { XCTAssertNil(store.spitOutLatestFreshBellyItem(nowMs: 100)) }
    rejected { XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(nowMs: 100), .persistenceFailed) }
    rejected { store.emptyBelly() }
    rejected { store.permanentlyDeleteItem(itemId: "only") }
    rejected { store.markItemDelivered(itemId: "a") }
    XCTAssertEqual(store.pendingLocalRecoveryIds, ["a"])
    disk.reject = false
    store.preferences.autoClearBellyAfterDays = 3
    XCTAssertEqual(disk.saved.items, initial.items)
    XCTAssertEqual(disk.saved.preferences, BufferPreferences(autoClearBellyAfterDays: 3))
  }

  func testSwallowAndRestorePublishOnlyCommittedIDsAndNormalizedItems() throws {
    let disk = SwitchableBufferPersistence()
    let store = BufferStore(persistence: disk)
    let a = try XCTUnwrap(store.createItem(text: "A"))
    let b = try XCTUnwrap(store.createItem(text: "B"))
    XCTAssertEqual(b, store.canvasItems.first)
    let before = disk.attempts
    var events: [BufferDomainEvent] = []
    let token = store.observeEvents { [unowned store] event in
      XCTAssertEqual(store.items, disk.saved.items)
      if case .itemRestored(let id) = event {
        XCTAssertEqual(store.lastHighlightedItemId, id)
        XCTAssertEqual(store.canvasItems.first?.id, id)
      }
      events.append(event)
    }
    defer { store.removeObserver(token) }

    XCTAssertEqual(store.restoreItemFromBellyResult(itemId: a.id), .notFound)
    XCTAssertEqual(store.swallowItemsCommit(ids: ["missing"]), .noChange)
    XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(), .noFreshItem)
    XCTAssertEqual(disk.attempts, before)
    XCTAssertTrue(events.isEmpty)
    XCTAssertEqual(
      store.swallowItemsCommit(ids: [a.id, b.id, a.id, "missing"], nowMs: 1_000),
      .committed(itemIds: [a.id, b.id])
    )
    XCTAssertEqual(store.swallowItemsCommit(ids: [b.id]), .noChange)
    XCTAssertEqual(store.bellyItems.map(\.id), [b.id, a.id])
    XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(nowMs: 61_001), .noFreshItem)
    XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(nowMs: 999), .noFreshItem)
    XCTAssertEqual(disk.attempts, before + 1)
    let restored = store.spitOutLatestFreshBellyItemResult(nowMs: 61_000)
    let front = try XCTUnwrap(store.canvasItems.first)
    XCTAssertEqual(restored, .restored(front))
    XCTAssertEqual(front.id, b.id)
    XCTAssertNil(front.swallowedAtMs)
    XCTAssertEqual(front.lifecycle, .staged)
    XCTAssertEqual(events, [
      .itemsSwallowed(itemIds: [a.id, b.id]),
      .backlogChanged(canvasCount: 0, stagedCount: 0, bellyCount: 2),
      .itemRestored(itemId: b.id),
      .backlogChanged(canvasCount: 1, stagedCount: 1, bellyCount: 1),
    ])
    XCTAssertEqual(store.restoreItemFromBelly(itemId: a.id)?.id, a.id)
    XCTAssertEqual(store.canvasItems.map(\.sortOrder), [0, 1])
    XCTAssertEqual(store.lastHighlightedItemId, a.id)
    store.permanentlyDeleteItem(itemId: a.id)
    XCTAssertNil(store.lastHighlightedItemId)
    XCTAssertEqual(BufferStore(persistence: disk).items, store.items)
  }

  func testR2_12FailedAutoSwallowCannotLeakThroughUnrelatedSavesAndRetriesOnce() throws {
    let mixed = BufferItem(id: "mixed", text: "body", attachments: [file], sentCount: 2)
    let old = BufferItem(id: "old", text: "old", bucketId: BufferItem.bellyBucketId, updatedAtMs: 1, swallowedAtMs: 1)
    let initial = BufferSnapshot(items: [mixed, old], preferences: BufferPreferences(autoSwallowAfterDelivery: true))
    let disk = SwitchableBufferPersistence(initial)
    let store = BufferStore(persistence: disk)
    let kernel = PetKernel()
    let bridge = BufferPetBridge(store: store)
    kernel.registerProducer(bridge)
    kernel.start()
    defer { kernel.stop() }
    var events: [BufferDomainEvent] = []
    store.observeEvents { events.append($0) }
    store.lastHighlightedItemId = mixed.id
    disk.reject = true
    let result = store.markItemDeliveredResult(
      itemId: mixed.id, fileDeliveryOutcome: .delivered, trailingTextOutcome: .autoPasteDispatched, nowMs: 90_000
    )
    XCTAssertEqual(result.fileDeliveryOutcome, .delivered)
    XCTAssertEqual(result.trailingTextOutcome, .autoPasteDispatched)
    XCTAssertEqual(result.localCommitOutcome, .persistenceFailed)
    XCTAssertFalse(result.autoSwallowed)
    XCTAssertTrue(result.pendingLocalRecovery)
    XCTAssertEqual(store.diagnostics.last?.code, "buffer_delivery_pending_local_recovery")
    XCTAssertEqual(store.pendingLocalRecoveryIds, [mixed.id])
    XCTAssertNil(store.beginDeliveryAttempt(itemId: mixed.id, activationID: UUID()))
    XCTAssertEqual(store.retryPendingLocalRecovery(itemId: mixed.id), result)
    XCTAssertEqual(store.items, initial.items)
    XCTAssertEqual(disk.saved, initial)
    XCTAssertEqual(store.lastHighlightedItemId, mixed.id)
    XCTAssertEqual(store.bellyItems, [old])
    XCTAssertTrue(store.freshBellyItems(nowMs: 90_000).isEmpty)
    XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(nowMs: 90_000), .noFreshItem)
    XCTAssertEqual(kernel.blackboard.value(for: "buffer.bellyCount")?.intValue, 1)
    XCTAssertTrue(events.isEmpty)

    disk.reject = false
    let other = try XCTUnwrap(store.createItem(text: "other"))
    store.preferences.autoClearBellyAfterDays = 7
    store.reorderCanvasItems(orderedIds: [mixed.id, other.id])
    let reopened = BufferStore(persistence: disk)
    XCTAssertEqual(reopened.stagedCanvasItems.map(\.id), [mixed.id, other.id])
    XCTAssertNil(reopened.canvasItems.first?.bucketId)
    XCTAssertNil(reopened.canvasItems.first?.swallowedAtMs)
    XCTAssertEqual(reopened.canvasItems.first?.sentCount, 2)
    XCTAssertEqual(reopened.bellyItems, [old])
    XCTAssertEqual(store.pendingLocalRecoveryIds, [mixed.id])

    events.removeAll()
    let attempts = disk.attempts
    let retry = try XCTUnwrap(store.retryPendingLocalRecovery(itemId: mixed.id, nowMs: 160_000))
    XCTAssertEqual(retry.fileDeliveryOutcome, result.fileDeliveryOutcome)
    XCTAssertEqual(retry.trailingTextOutcome, result.trailingTextOutcome)
    XCTAssertEqual(retry.localCommitOutcome, .committed)
    XCTAssertTrue(retry.autoSwallowed)
    XCTAssertFalse(retry.pendingLocalRecovery)
    XCTAssertTrue(store.pendingLocalRecoveryIds.isEmpty)
    XCTAssertNil(store.retryPendingLocalRecovery(itemId: mixed.id))
    XCTAssertEqual(disk.attempts, attempts + 1)
    XCTAssertEqual(store.canvasItems.map(\.id), [other.id])
    XCTAssertEqual(store.bellyItems.first?.sentCount, 3)
    XCTAssertEqual(store.bellyItems.first?.swallowedAtMs, 160_000)
    XCTAssertEqual(store.freshBellyItems(nowMs: 160_000).map(\.id), [mixed.id])
    XCTAssertEqual(store.items, disk.saved.items)
    XCTAssertEqual(kernel.blackboard.value(for: "buffer.bellyCount")?.intValue, 2)
    XCTAssertEqual(events, [
      .itemDelivered(itemId: mixed.id, autoSwallowed: true),
      .backlogChanged(canvasCount: 1, stagedCount: 1, bellyCount: 2),
    ])
  }

  func testR2_12FailedFreshRestoreIsNotAnEmptyBellyAndCanBeRetried() throws {
    let card = BufferItem(id: "fresh", text: "body", bucketId: BufferItem.bellyBucketId, swallowedAtMs: 500)
    let disk = SwitchableBufferPersistence(BufferSnapshot(items: [card]))
    let store = BufferStore(persistence: disk)
    var events: [BufferDomainEvent] = []
    store.observeEvents { events.append($0) }
    disk.reject = true
    XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(nowMs: 501), .persistenceFailed)
    XCTAssertEqual(store.freshBellyItems(nowMs: 502), [card])
    XCTAssertNil(store.lastHighlightedItemId)
    XCTAssertTrue(events.isEmpty)
    disk.reject = false
    _ = try XCTUnwrap(store.createItem(text: "unrelated"))
    XCTAssertEqual(BufferStore(persistence: disk).bellyItems, [card])
    let result = store.spitOutLatestFreshBellyItemResult(nowMs: 503)
    guard case .restored(let item) = result else { return XCTFail("Fresh restore failed") }
    XCTAssertEqual(item.id, card.id)
    XCTAssertEqual(store.lastHighlightedItemId, card.id)
    XCTAssertEqual(store.spitOutLatestFreshBellyItemResult(nowMs: 504), .noFreshItem)
    XCTAssertTrue(BufferStore(persistence: disk).bellyItems.isEmpty)
  }

  func testMixedDeliveryRequiresBothComponentsBeforeAutoSwallow() {
    let card = BufferItem(text: "body", attachments: [file])
    let initial = BufferSnapshot(items: [card], preferences: BufferPreferences(autoSwallowAfterDelivery: true))
    let disk = SwitchableBufferPersistence(initial)
    let store = BufferStore(persistence: disk)
    var events: [BufferDomainEvent] = []
    store.observeEvents { events.append($0) }

    store.markItemDelivered(itemId: card.id)
    let blocked: [(BufferFileDeliveryOutcome, BufferTrailingTextOutcome)] = [
      (.delivered, .pending), (.delivered, .cancelled), (.delivered, .copiedToClipboardFallback),
      (.delivered, .notApplicable), (.notApplicable, .autoPasteDispatched), (.failed, .autoPasteDispatched),
      (.pending, .autoPasteDispatched), (.cancelled, .autoPasteDispatched),
    ]
    for (files, text) in blocked {
      let receipt = store.markItemDeliveredResult(itemId: card.id, fileDeliveryOutcome: files, trailingTextOutcome: text)
      XCTAssertEqual(receipt.fileDeliveryOutcome, files)
      XCTAssertEqual(receipt.trailingTextOutcome, text)
      XCTAssertEqual(receipt.localCommitOutcome, .notAttempted)
      XCTAssertFalse(receipt.autoSwallowed)
      XCTAssertFalse(receipt.pendingLocalRecovery)
    }
    XCTAssertEqual(store.stagedCanvasItems, [card])
    XCTAssertTrue(store.bellyItems.isEmpty)
    XCTAssertTrue(store.pendingLocalRecoveryIds.isEmpty)
    XCTAssertEqual(disk.attempts, 0)
    XCTAssertTrue(events.isEmpty)
    let success = store.markItemDeliveredResult(itemId: card.id, trailingTextOutcome: .autoPasteDispatched)
    XCTAssertTrue(success.autoSwallowed)
    XCTAssertEqual(success.localCommitOutcome, .committed)
    XCTAssertEqual(store.bellyItems.first?.sentCount, 1)
    XCTAssertEqual(store.markItemDeliveredResult(itemId: card.id).localCommitOutcome, .notFound)
    XCTAssertEqual(disk.attempts, 1)
    XCTAssertEqual(events, [
      .itemDelivered(itemId: card.id, autoSwallowed: true),
      .backlogChanged(canvasCount: 0, stagedCount: 0, bellyCount: 1),
    ])
  }

  func testSingleContentAndLegacyDeliveryKeepTheirSuccessSemantics() throws {
    let store = BufferStore()
    let mixed = try XCTUnwrap(store.createItem(text: "body", attachments: [file]))
    store.markItemDelivered(itemId: mixed.id)
    XCTAssertEqual(store.canvasItems.first?.sentCount, 1)
    XCTAssertEqual(store.canvasItems.first?.lifecycle, .sent)
    store.preferences.autoSwallowAfterDelivery = true
    let text = try XCTUnwrap(store.createItem(text: "body"))
    let files = try XCTUnwrap(store.createItem(text: "", attachments: [file]))
    let receipt = store.markItemDeliveredResult(itemId: text.id, fileDeliveryOutcome: .notApplicable)
    XCTAssertTrue(receipt.autoSwallowed)
    XCTAssertEqual(receipt.trailingTextOutcome, .notApplicable)
    store.markItemDelivered(itemId: files.id)
    XCTAssertEqual(store.bellyItems.map(\.id), [files.id, text.id])
    XCTAssertEqual(store.canvasItems.map(\.id), [mixed.id])
  }

  func testLatePasteCannotCommitAfterSupersessionEditOrDeactivation() throws {
    let card = BufferItem(text: "body", attachments: [file])
    let disk = SwitchableBufferPersistence(
      BufferSnapshot(items: [card], preferences: BufferPreferences(autoSwallowAfterDelivery: true))
    )
    let store = BufferStore(persistence: disk)
    let activation = UUID()
    func start() throws -> BufferDeliveryAttempt {
      try XCTUnwrap(store.beginDeliveryAttempt(itemId: card.id, activationID: activation))
    }
    func finish(_ ticket: BufferDeliveryAttempt, owner: UUID?) -> BufferLocalCommitOutcome {
      store.markItemDeliveredResult(
        itemId: card.id, trailingTextOutcome: .autoPasteDispatched, attempt: ticket, currentActivationID: owner
      ).localCommitOutcome
    }
    let old = try start()
    let current = try start()
    XCTAssertNotEqual(old.attemptID, current.attemptID)
    XCTAssertEqual(finish(old, owner: activation), .staleAttempt)
    XCTAssertEqual(finish(current, owner: nil), .staleAttempt)
    XCTAssertEqual(finish(current, owner: UUID()), .staleAttempt)
    XCTAssertEqual(store.markItemDeliveredResult(itemId: card.id).localCommitOutcome, .staleAttempt)
    XCTAssertEqual(disk.attempts, 0)
    store.updateItemText(itemId: card.id, text: "edited")
    XCTAssertFalse(store.isCurrentDeliveryAttempt(current, activationID: activation))
    XCTAssertEqual(finish(current, owner: activation), .staleAttempt)
    let cancelled = try start()
    store.markItemDeliveredResult(
      itemId: card.id, trailingTextOutcome: .cancelled, attempt: cancelled, currentActivationID: activation
    )
    XCTAssertEqual(finish(cancelled, owner: activation), .staleAttempt)
    XCTAssertEqual(store.stagedCanvasItems.first?.text, "edited")
    let ticket = try start()
    store.markItemDeliveredResult(
      itemId: card.id, trailingTextOutcome: .pending, attempt: ticket, currentActivationID: activation
    )
    XCTAssertEqual(disk.attempts, 1)
    XCTAssertTrue(store.isCurrentDeliveryAttempt(ticket, activationID: activation))
    XCTAssertEqual(finish(ticket, owner: activation), .committed)
    XCTAssertEqual(store.bellyItems.first?.sentCount, 1)
  }

  func testLegacyDeliveryFailureNeverConsumesAnEditedOrDeletedCard() throws {
    let disk = SwitchableBufferPersistence()
    let store = BufferStore(persistence: disk)
    store.preferences.autoSwallowAfterDelivery = true
    let a = try XCTUnwrap(store.createItem(text: "a"))
    let b = try XCTUnwrap(store.createItem(text: "b"))
    var events: [BufferDomainEvent] = []
    store.observeEvents { events.append($0) }
    disk.reject = true
    store.markItemDelivered(itemId: a.id)
    store.markItemDelivered(itemId: b.id)
    store.updateItemText(itemId: a.id, text: "rejected")
    store.permanentlyDeleteItem(itemId: b.id)
    XCTAssertEqual(store.pendingLocalRecoveryIds, [a.id, b.id])
    XCTAssertEqual(store.stagedCanvasItems.count, 2)
    XCTAssertTrue(store.freshBellyItems().isEmpty)
    XCTAssertTrue(events.isEmpty)
    disk.reject = false
    store.updateItemText(itemId: a.id, text: "replacement")
    store.permanentlyDeleteItem(itemId: b.id)
    XCTAssertNil(store.retryPendingLocalRecovery(itemId: a.id))
    XCTAssertNil(store.retryPendingLocalRecovery(itemId: b.id))
    XCTAssertTrue(store.pendingLocalRecoveryIds.isEmpty)
    XCTAssertTrue(store.bellyItems.isEmpty)
    XCTAssertEqual(disk.saved.items.first?.text, "replacement")
    XCTAssertEqual(disk.saved.items.first?.sentCount, 0)
  }

  func testFilePersistenceFailureDoesNotLeakIntoNextSuccessfulSnapshot() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let directory = root.appendingPathComponent("state", isDirectory: true)
    let saved = root.appendingPathComponent("saved", isDirectory: true)
    let disk = FileBufferPersistence(fileURL: directory.appendingPathComponent("buffer_v2.json"))
    let store = BufferStore(persistence: disk)
    store.preferences.autoSwallowAfterDelivery = true
    let card = try XCTUnwrap(store.createItem(text: "body"))
    let bytes = try Data(contentsOf: disk.fileURL)

    // A regular file blocking the parent directory reliably rejects writes
    // independent of the user's file permissions.
    try fm.moveItem(at: directory, to: saved)
    let blocker = root.appendingPathComponent("state")
    try Data([0]).write(to: blocker)
    store.markItemDelivered(itemId: card.id)
    XCTAssertEqual(store.pendingLocalRecoveryIds, [card.id])
    XCTAssertEqual(store.items, [card])
    try fm.removeItem(at: blocker)
    try fm.moveItem(at: saved, to: directory)
    XCTAssertEqual(try Data(contentsOf: disk.fileURL), bytes)
    store.preferences.autoClearBellyAfterDays = 7
    XCTAssertEqual(try disk.load()?.items, [card])
    XCTAssertTrue(BufferStore(persistence: disk).bellyItems.isEmpty)
    XCTAssertEqual(store.retryPendingLocalRecovery(itemId: card.id)?.autoSwallowed, true)
    XCTAssertEqual(BufferStore(persistence: disk).bellyItems.map(\.id), [card.id])
  }

  func testRetryOfNonAutoDeliveryDoesNotAdoptNewAutoSwallowPreference() throws {
    let disk = SwitchableBufferPersistence()
    let store = BufferStore(persistence: disk)
    let item = try XCTUnwrap(store.createItem(text: "body"))
    disk.reject = true
    let failure = store.markItemDeliveredResult(itemId: item.id)
    XCTAssertTrue(failure.pendingLocalRecovery)
    XCTAssertEqual(failure.localCommitOutcome, .persistenceFailed)
    disk.reject = false
    store.preferences.autoSwallowAfterDelivery = true
    let retry = try XCTUnwrap(store.retryPendingLocalRecovery(itemId: item.id))
    XCTAssertFalse(retry.autoSwallowed)
    XCTAssertEqual(retry.localCommitOutcome, .committed)
    XCTAssertEqual(store.canvasItems.first?.lifecycle, .sent)
    XCTAssertEqual(store.canvasItems.first?.sentCount, 1)
    XCTAssertTrue(store.bellyItems.isEmpty)
    XCTAssertTrue(store.pendingLocalRecoveryIds.isEmpty)
  }

  private func temporaryVault() throws -> (URL, AttachmentVault, URL, Data) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let png = try XCTUnwrap(Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVQI12P4z8AAAAMBAQAY3Y2wAAAAAElFTkSuQmCC"
    ))
    let original = root.appendingPathComponent("original.png")
    try png.write(to: original)
    return (root, AttachmentVault(baseDirectory: root), original, png)
  }

  func testVaultRejectsDirectoriesLinksAndInvalidImagesWithoutLeavingPartialBatches() async throws {
    let (root, vault, original, png) = try temporaryVault()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("folder", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try png.write(to: folder.appendingPathComponent("real.png"))
    let link = root.appendingPathComponent("alias.png")
    let alias = root.appendingPathComponent("alias-folder")
    try fm.createSymbolicLink(at: link, withDestinationURL: original)
    try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
    let bad = root.appendingPathComponent("broken.png")
    try Data("not pixels".utf8).write(to: bad)
    for source in [folder, link, alias.appendingPathComponent("real.png"), bad] {
      XCTAssertThrowsError(try vault.ingestFile(at: source))
      do {
        _ = try await vault.stageImport(fileURLs: [original, source])
        XCTFail("Accepted an invalid file: \(source.lastPathComponent)")
      } catch {}
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: vault.attachmentsDirectory.path).isEmpty)
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: vault.thumbnailsDirectory.path).isEmpty)
    }
    for bytes in [Data(), Data("invalid".utf8), Data(png.prefix(28))] {
      XCTAssertThrowsError(try vault.ingestImageData(bytes))
      do {
        _ = try await vault.stageImport(fileURLs: [original], images: [bytes])
        XCTFail("An invalid paste must reject the entire import")
      } catch {}
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: vault.attachmentsDirectory.path).isEmpty)
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: vault.thumbnailsDirectory.path).isEmpty)
    }
    let image = try vault.ingestImageData(png, suggestedName: "pasted.jpeg")
    XCTAssertEqual(image.name, "pasted.png")
    XCTAssertEqual(try Data(contentsOf: original), png)
  }

  func testAsyncDropOnlyAcknowledgesCommittedCardsAndRejectsExpiredDrafts() async throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let disk = SwitchableBufferPersistence()
    let module = BufferChargeCapabilityModule(persistence: disk)
    let context = runtime.capabilityContext
    module.activate(context: context)
    let (root, _, file, png) = try temporaryVault()
    defer { module.deactivate(context: context); runtime.stop(); try? FileManager.default.removeItem(at: root) }
    func submit(_ data: Data, expected: BufferChargeCapabilityModule.ImportResult) async {
      var results: [BufferChargeCapabilityModule.ImportResult] = []
      await withCheckedContinuation { done in
        let accepted = module.enqueueDrop(text: "note", fileURLs: [file], images: [data], fromDesktopPet: false) {
          results.append($0)
          XCTAssertEqual(disk.saved.items.count, expected == .committed ? 1 : 0)
          done.resume()
        }
        XCTAssertTrue(accepted)
        XCTAssertTrue(results.isEmpty, "Queue admission is not a save receipt")
        if !accepted { done.resume() }
      }
      XCTAssertEqual(results, [expected])
    }
    await submit(Data("bad".utf8), expected: .invalidAttachment)
    disk.reject = true
    await submit(png, expected: .saveFailed)
    XCTAssertNil(module.lastCreatedItemId)
    disk.reject = false
    await submit(png, expected: .committed)
    XCTAssertEqual(module.canvasItems.first?.attachments.count, 2)
    XCTAssertTrue(module.ingestPendingFiles([file, root]).isEmpty)
    let old = try XCTUnwrap(module.ingestPendingFiles([file]).first)
    module.deactivate(context: context)
    module.activate(context: context)
    let fresh = try XCTUnwrap(module.ingestPendingImageData(png))
    XCTAssertNil(module.createCard(text: "incomplete", pendingAttachments: [old, fresh]))
    XCTAssertNil(module.commitComposedCard(text: "incomplete", pendingAttachments: [old]))
    XCTAssertNil(module.createCard(text: "duplicate", pendingAttachments: [fresh, fresh]))
    XCTAssertEqual(disk.saved.items.count, 1)
    XCTAssertNotNil(module.commitComposedCard(text: "complete", pendingAttachments: [fresh]))
    let deleted = try XCTUnwrap(module.ingestPendingImageData(png))
    try FileManager.default.removeItem(atPath: deleted.path)
    XCTAssertNil(module.commitComposedCard(text: "missing", pendingAttachments: [deleted]))
    XCTAssertEqual(disk.saved.items.count, 2)
  }

  func testPartialAttachmentEvidenceCannotCommitOrAutoSwallow() throws {
    let (root, _, file, _) = try temporaryVault()
    defer { try? FileManager.default.removeItem(at: root) }
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let module = runtime.bufferModule
    defer { runtime.stop() }
    runtime.capabilityRegistry.setModuleEnabled(module.descriptor.id, enabled: true)
    module.autoSwallowAfterDelivery = true
    let attachments = module.ingestPendingFiles([file, file])
    XCTAssertEqual(attachments.count, 2)
    let item = try XCTUnwrap(module.createCard(text: "正文", pendingAttachments: attachments))
    let store = try XCTUnwrap(module.store)
    let delivery = try XCTUnwrap(module.deliveryContext())
    let attempt = try XCTUnwrap(delivery.begin(for: item))
    let rejected = store.markItemDeliveredResult(
      itemId: item.id, deliveredAttachmentIDs: [attachments[0].id], trailingTextOutcome: .autoPasteDispatched,
      attempt: attempt, currentActivationID: module.activationID)
    XCTAssertEqual(rejected.fileDeliveryOutcome, .failed)
    XCTAssertEqual(rejected.localCommitOutcome, .notAttempted)
    XCTAssertTrue(module.prepareNativeDelivery(of: item))
    try FileManager.default.removeItem(atPath: attachments[1].path)
    let raced = try XCTUnwrap(delivery.begin(for: item))
    delivery.onOutcome(raced, .autoPasteDispatched, .zero, nil)
    XCTAssertFalse(module.prepareNativeDelivery(of: item))
    let missing = store.markItemDeliveredResult(itemId: item.id, trailingTextOutcome: .autoPasteDispatched)
    XCTAssertEqual(missing.fileDeliveryOutcome, .failed)
    XCTAssertFalse(missing.autoSwallowed)
    XCTAssertEqual(module.canvasItems, [item])
    XCTAssertTrue(module.bellyItems.isEmpty)
    XCTAssertEqual(module.deliveredStampRevision, 0)
    XCTAssertTrue(store.pendingLocalRecoveryIds.isEmpty)
  }

  func testModuleReloadRetainsOnlyLocalRecoveryForTheUnchangedCard() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let disk = SwitchableBufferPersistence()
    let module = BufferChargeCapabilityModule(persistence: disk)
    let context = runtime.capabilityContext
    module.activate(context: context)
    defer { module.deactivate(context: context); runtime.stop() }
    let card = try XCTUnwrap(module.createCard(text: "sent", pendingAttachments: []))
    let first = try XCTUnwrap(module.deliveryContext())
    let external = try XCTUnwrap(first.begin(for: card))
    disk.reject = true
    first.onOutcome(external, .notApplicable, .zero, nil)
    XCTAssertEqual(module.store?.pendingLocalRecoveryIds, [card.id])
    module.deactivate(context: context)
    module.activate(context: context)
    XCTAssertEqual(module.store?.pendingLocalRecoveryIds, [card.id])
    let next = try XCTUnwrap(module.deliveryContext())
    XCTAssertNil(next.begin(for: card))
    disk.reject = false
    let saves = disk.attempts
    XCTAssertFalse(module.prepareNativeDelivery(of: card))
    XCTAssertEqual(disk.attempts, saves + 1)
    XCTAssertEqual(module.canvasItems.first?.sentCount, 1)
    XCTAssertFalse(module.retryPendingLocalRecovery(itemId: card.id))
    XCTAssertFalse(module.prepareNativeDelivery(of: card), "A stale row cannot resend after a successful recovery")
    XCTAssertTrue(module.prepareNativeDelivery(of: try XCTUnwrap(module.canvasItems.first)))
  }

  func testL2MixedReceiptAndLocalOnlyRetryConsumeOneGestureExactlyOnce() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let disk = SwitchableBufferPersistence()
    let module = BufferChargeCapabilityModule(persistence: disk)
    let context = runtime.capabilityContext
    module.activate(context: context)
    let (root, _, file, _) = try temporaryVault()
    let window = NaiwaQuickSecondaryPanel()
    defer {
      window.orderOut(nil)
      module.deactivate(context: context)
      runtime.stop()
      try? FileManager.default.removeItem(at: root)
    }
    let attachments = module.ingestPendingFiles([file])
    let card = try XCTUnwrap(module.createCard(text: "混排正文", pendingAttachments: attachments))
    module.autoSwallowAfterDelivery = true
    let store = try XCTUnwrap(module.store)
    func flyout() -> some View {
      BufferChargeQuickFlyoutView(module: module, context: context, onDismissAll: {}, onInteract: {})
        .padding(12).background(context.themeController.windowBackground)
    }
    let content = NSHostingView(rootView: flyout())
    window.contentView = content
    window.setContentSize(NaiwaQuickFlyoutGeometry.fixedPanelSize)
    content.layoutSubtreeIfNeeded()
    func findHandle(_ view: NSView) -> NativeBufferDragHandleNSView? {
      if let view = view as? NativeBufferDragHandleNSView { return view }
      for child in view.subviews {
        if let found = findHandle(child) { return found }
      }
      return nil
    }
    let handle = try XCTUnwrap(findHandle(content))
    let delivery = try XCTUnwrap(handle.handle?.deliveryContext)
    XCTAssertEqual(delivery.activationID, module.activationID)
    var down = handle.convert(NSPoint(x: handle.bounds.midX, y: 3), to: nil)
    XCTAssertTrue(content.hitTest(down) === handle)
    func event(_ kind: NSEvent.EventType, _ offset: CGFloat = 0) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: NSPoint(x: down.x + offset, y: down.y),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    XCTAssertTrue(module.allowsNativeDragEvent(try event(.leftMouseDown), in: window))
    XCTAssertTrue(module.allowsNativeDragEvent(try event(.leftMouseDragged, 10), in: window))
    let old = try XCTUnwrap(delivery.begin(for: card))
    let current = try XCTUnwrap(delivery.begin(for: card))
    XCTAssertNotEqual(old.attemptID, current.attemptID)
    delivery.onOutcome(old, .autoPasteDispatched, .zero, nil)
    delivery.onOutcome(current, .pending, .zero, nil)
    XCTAssertEqual(module.canvasItems, [card])
    disk.reject = true
    delivery.onOutcome(current, .autoPasteDispatched, .zero, nil)
    XCTAssertEqual(store.pendingLocalRecoveryIds, [card.id])
    XCTAssertEqual(module.deliveredStampRevision, 0)
    XCTAssertFalse(module.retryPendingLocalRecovery(itemId: card.id))
    if let output = ProcessInfo.processInfo.environment["JAX_BUFFER_TEST_SNAPSHOTS"] {
      let directory = URL(fileURLWithPath: output, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for theme in ["morning_cream", "midnight_frog"] {
        context.themeController.selectTheme(id: theme)
        window.appearance = context.themeController.nsAppearance
        content.rootView = flyout()
        content.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(theme)-retry.png"))
      }
    }
    disk.reject = false
    let refreshed = try XCTUnwrap(findHandle(content))
    down = refreshed.convert(NSPoint(x: refreshed.bounds.midX, y: 3), to: nil)
    let press = try event(.leftMouseDown)
    // Headless AppKit gives synthetic events window number 0. Supply the mounted panel explicitly.
    XCTAssertTrue(content.hitTest(press.locationInWindow) === refreshed, "\(String(describing: content.hitTest(press.locationInWindow))) \(press.locationInWindow) \(refreshed.frame)")
    let saves = disk.attempts
    XCTAssertFalse(DeliveryEngine.shared.isInternalDragSessionActive)
    XCTAssertTrue(module.allowsNativeDragEvent(try event(.leftMouseDown), in: window))
    XCTAssertFalse(module.allowsNativeDragEvent(try event(.leftMouseDragged, 10), in: window))
    XCTAssertFalse(module.allowsNativeDragEvent(try event(.leftMouseDragged, 20), in: window))
    XCTAssertTrue(module.allowsNativeDragEvent(try event(.leftMouseUp), in: window))
    XCTAssertFalse(DeliveryEngine.shared.isInternalDragSessionActive)
    XCTAssertEqual(module.bellyItems.first?.sentCount, 1)
    XCTAssertEqual(module.deliveredStampRevision, 1)
    XCTAssertEqual(disk.attempts, saves + 1)
    XCTAssertFalse(module.retryPendingLocalRecovery(itemId: card.id))
    XCTAssertTrue(store.pendingLocalRecoveryIds.isEmpty)
    XCTAssertNil(delivery.begin(for: card))

    let fresh = try XCTUnwrap(module.createCard(text: "第二张", pendingAttachments: module.ingestPendingFiles([file, file])))
    XCTAssertEqual(fresh.attachments.count, 2)
    XCTAssertTrue(module.prepareNativeDelivery(of: fresh))
    let success = try XCTUnwrap(delivery.begin(for: fresh))
    delivery.onOutcome(success, .pending, .zero, nil)
    XCTAssertEqual(module.canvasItems.map(\.id), [fresh.id])
    delivery.onOutcome(success, .autoPasteDispatched, .zero, nil)
    XCTAssertTrue(module.canvasItems.isEmpty)
    XCTAssertEqual(module.bellyItems.first(where: { $0.id == fresh.id })?.sentCount, 1)
    XCTAssertEqual(module.deliveredStampRevision, 2)
  }

  func testStagingCleansPartialCopyRejectedSaveAndAbandonedImport() async throws {
    let (root, vault, original, png) = try temporaryVault()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    func assertEmpty() throws {
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: vault.attachmentsDirectory.path).isEmpty)
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: vault.thumbnailsDirectory.path).isEmpty)
      XCTAssertEqual(try Data(contentsOf: original), png)
    }
    do {
      _ = try await vault.stageImport(fileURLs: [original, root.appendingPathComponent("missing")])
      XCTFail("The entire batch must fail if a copy fails")
    } catch is CocoaError {
      try assertEmpty()
    }

    let disk = SwitchableBufferPersistence()
    let store = BufferStore(persistence: disk)
    let card = try XCTUnwrap(store.createItem(text: "target"))
    disk.reject = true
    let batch = try await vault.stageImport(fileURLs: [original], images: [png])
    XCTAssertEqual(batch.attachments.map(\.name), ["original.png", "screenshot.png"])
    for attachment in batch.attachments {
      XCTAssertTrue(fm.fileExists(atPath: attachment.path))
      XCTAssertTrue(fm.fileExists(atPath: try XCTUnwrap(attachment.thumbnailPath)))
    }
    let saved = await batch.commit { store.addAttachmentsCommit(toItemId: card.id, attachments: $0) }
    XCTAssertFalse(saved)
    XCTAssertEqual(store.items, [card])
    try assertEmpty()

    let rejected = try await vault.stageImport(images: [png])
    let created = await rejected.commit { store.createItem(text: "", attachments: $0) != nil }
    XCTAssertFalse(created)
    try assertEmpty()

    var abandoned: AttachmentVault.StagedImport? = try await vault.stageImport(images: [png])
    XCTAssertEqual(abandoned?.attachments.count, 1)
    abandoned = nil
    // Another submission waits behind teardown on the same serial worker.
    let cancelled = try await vault.stageImport(images: [png])
    let removed = await cancelled.discard()
    XCTAssertEqual(removed, 2)
    let again = await cancelled.discard()
    XCTAssertEqual(again, 0)
    try assertEmpty()

    let ready = try await vault.stageImport(images: [png])
    let task = Task { @MainActor in
      await ready.commit { _ in
        XCTFail("A cancelled import must not invoke the store")
        return true
      }
    }
    task.cancel()
    let committed = await task.value
    XCTAssertFalse(committed)
    try assertEmpty()
  }

  func testConcurrentStagingKeepsCommittedFilesAndCleansOnlyDiscardedBatch() async throws {
    let (root, vault, original, png) = try temporaryVault()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let disk = FileBufferPersistence(fileURL: root.appendingPathComponent("snapshot.json"))
    let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [vault.attachmentsDirectory, vault.thumbnailsDirectory])
    let store = BufferStore(persistence: disk, attachmentCleaner: cleaner)
    async let first = vault.stageImport(fileURLs: [original])
    async let second = vault.stageImport(images: [png])
    let (keep, cancel) = try await (first, second)
    let file = try XCTUnwrap(keep.attachments.first)
    let thumbnail = try XCTUnwrap(file.thumbnailPath)
    let saved = await keep.commit { store.createItem(text: "saved", attachments: $0) != nil }
    XCTAssertTrue(saved)
    let removed = await cancel.discard()
    let alreadyCommitted = await keep.discard()
    XCTAssertEqual(removed, 2)
    XCTAssertEqual(alreadyCommitted, 0)
    XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(cancel.attachments.first?.path)))
    XCTAssertEqual(try disk.load()?.items, store.items)
    let card = try XCTUnwrap(store.canvasItems.first)
    let shared = try XCTUnwrap(store.createItem(text: "", attachments: [file]))
    store.swallowItems(ids: [card.id])
    store.emptyBelly()
    XCTAssertTrue(fm.fileExists(atPath: file.path))
    XCTAssertTrue(fm.fileExists(atPath: thumbnail))
    XCTAssertTrue(store.removeAttachment(fromItemId: shared.id, attachmentId: file.id))
    XCTAssertFalse(fm.fileExists(atPath: file.path))
    XCTAssertFalse(fm.fileExists(atPath: thumbnail))
    XCTAssertEqual(try Data(contentsOf: original), png)
    XCTAssertTrue(BufferStore(persistence: disk).items.isEmpty)
  }

  func testCleanerHandlesLazyRootsWithoutFollowingLinksToOriginals() throws {
    let (root, _, original, png) = try temporaryVault()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let alias = root.appendingPathComponent("alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: root)
    let vault = AttachmentVault(baseDirectory: alias.appendingPathComponent("not-created-yet"))
    let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [vault.attachmentsDirectory, vault.thumbnailsDirectory])
    let copied = try vault.ingestFile(at: original)
    let outside = root.appendingPathComponent("outside")
    let link = vault.attachmentsDirectory.appendingPathComponent("link")
    try fm.createSymbolicLink(at: outside, withDestinationURL: URL(fileURLWithPath: copied.path))
    try fm.createSymbolicLink(at: link, withDestinationURL: original)
    XCTAssertEqual(cleaner.deleteManagedFiles(at: [original.path, outside.path, link.path]), 0)
    XCTAssertEqual(try Data(contentsOf: original), png)
    XCTAssertTrue(fm.fileExists(atPath: outside.path))
    XCTAssertEqual(cleaner.deleteManagedFiles(at: [copied.path, try XCTUnwrap(copied.thumbnailPath)]), 2)
    XCTAssertEqual(try Data(contentsOf: original), png)
  }

  func testNativeDragHandleEnforcesLocalRecoveryAndMissingAttachmentDirectlyInDeliveryEngine() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let disk = SwitchableBufferPersistence()
    let module = BufferChargeCapabilityModule(persistence: disk)
    let context = runtime.capabilityContext
    module.activate(context: context)
    let (root, _, file, _) = try temporaryVault()
    let window = NaiwaQuickSecondaryPanel()
    defer {
      window.orderOut(nil)
      module.deactivate(context: context)
      runtime.stop()
      try? FileManager.default.removeItem(at: root)
    }

    let attachments = module.ingestPendingFiles([file])
    let card = try XCTUnwrap(module.createCard(text: "直连校验", pendingAttachments: attachments))
    module.autoSwallowAfterDelivery = true
    let delivery = try XCTUnwrap(module.deliveryContext())
    let handle = NativeBufferDragHandle(
      item: card, theme: context.themeController.activeTheme, isEnabled: true,
      onDoubleClick: {}, onSwallowFromMenu: {}, onDragReorderMoved: { _, _ in },
      onDragReorderEnded: { _, _, _ in }, onDropOnPet: { _ in },
      onDeliveredExternally: { _, _ in }, deliveryContext: delivery
    )
    let view = NativeBufferDragHandleNSView(frame: NSRect(x: 0, y: 0, width: 120, height: 32))
    view.handle = handle
    window.contentView = view

    func makeEvent(_ kind: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(
        with: kind, location: NSPoint(x: x, y: 16), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1
      ))
    }

    // 1. Pending local recovery: mouseDragged on NativeBufferDragHandleNSView itself retries local save
    //    once without starting an NSDraggingSession / internal drag.
    let attempt = try XCTUnwrap(delivery.begin(for: card))
    disk.reject = true
    delivery.onOutcome(attempt, .autoPasteDispatched, .zero, nil)
    XCTAssertEqual(module.store?.pendingLocalRecoveryIds, [card.id])
    disk.reject = false
    let savesBefore = disk.attempts
    view.mouseDown(with: try makeEvent(.leftMouseDown, x: 10))
    view.mouseDragged(with: try makeEvent(.leftMouseDragged, x: 25))
    view.mouseDragged(with: try makeEvent(.leftMouseDragged, x: 40))
    view.mouseUp(with: try makeEvent(.leftMouseUp, x: 40))
    XCTAssertFalse(DeliveryEngine.shared.isInternalDragSessionActive)
    XCTAssertEqual(disk.attempts, savesBefore + 1)
    XCTAssertEqual(module.bellyItems.map(\.id), [card.id])

    // 2. Missing attachment file: blocked directly inside NativeBufferDragHandleNSView before dragging.
    let brokenAttachments = module.ingestPendingFiles([file])
    let broken = try XCTUnwrap(module.createCard(text: "缺失附件", pendingAttachments: brokenAttachments))
    try FileManager.default.removeItem(atPath: brokenAttachments[0].path)
    view.handle = NativeBufferDragHandle(
      item: broken, theme: context.themeController.activeTheme, isEnabled: true,
      onDoubleClick: {}, onSwallowFromMenu: {}, onDragReorderMoved: { _, _ in },
      onDragReorderEnded: { _, _, _ in }, onDropOnPet: { _ in },
      onDeliveredExternally: { _, _ in }, deliveryContext: delivery
    )
    view.mouseDown(with: try makeEvent(.leftMouseDown, x: 10))
    view.mouseDragged(with: try makeEvent(.leftMouseDragged, x: 25))
    view.mouseUp(with: try makeEvent(.leftMouseUp, x: 25))
    XCTAssertFalse(DeliveryEngine.shared.isInternalDragSessionActive)
  }
}
