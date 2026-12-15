import Foundation
import PetCore

public enum BufferSignalKind {
  public static let itemCreated = "buffer.item.created"
  public static let itemsReordered = "buffer.item.reordered"
  public static let itemDelivered = "buffer.item.delivered"
  public static let itemsSwallowed = "buffer.item.swallowed"
  public static let itemRestored = "buffer.item.restored"
  public static let bellyCleared = "buffer.belly.cleared"
  public static let backlogChanged = "buffer.backlog.changed"
}

public enum BufferHostCommandName {
  public static let spitOutLatest = "buffer.spitOutLatest"
  public static let openQuickCompose = "buffer.openQuickCompose"
  public static let highlightItem = "buffer.highlightItem"
  public static let toggleWindow = "buffer.toggleWindow"
}

/// Thin decoupled adapter connecting `BufferStore` <-> `PetKernel` strictly via
/// normalized signals (`SignalProducer`) and structured host commands (`HostCommandHandler`).
@MainActor
public final class BufferPetBridge: SignalProducer, HostCommandHandler {
  public let producerId = "buffer.domain.bridge"

  private let store: BufferStore
  private var storeObserverToken: UUID?
  private var signalSink: (@MainActor (PetSignal) -> Void)?
  private weak var blackboard: (any ContextBlackboard)?

  public var onOpenQuickComposeRequested: (@MainActor () -> Void)?
  public var onToggleWindowRequested: (@MainActor () -> Void)?
  /// Optional visual-trajectory interceptor for `buffer.spitOutLatest` when `animateTrajectory == true`.
  /// Caller animates the energy droplet from Naiwa's mouth to the slot and invokes `commitSpit()` on impact!
  public var onAnimatedSpitOutRequested: (@MainActor (_ commitSpit: @escaping @MainActor () -> Bool) -> Void)?

  public init(store: BufferStore) {
    self.store = store
  }

  public func start(
    emittingTo sink: @escaping @MainActor (PetSignal) -> Void,
    blackboard: any ContextBlackboard
  ) {
    self.signalSink = sink
    self.blackboard = blackboard

    storeObserverToken = store.observeEvents { [weak self] event in
      self?.forward(event)
    }
    store.syncInitialBacklog()
  }

  public func stop() {
    if let token = storeObserverToken {
      store.removeObserver(token)
      storeObserverToken = nil
    }
    signalSink = nil
    blackboard = nil
  }

  public func handleHostCommand(_ command: HostCommand) {
    switch command.name {
    case BufferHostCommandName.spitOutLatest:
      let animate = command.params["animateTrajectory"]?.boolValue ?? false
      if animate, let animatedHandler = onAnimatedSpitOutRequested {
        animatedHandler { [weak self] in
          self?.store.spitOutLatestBellyItem() != nil
        }
      } else {
        _ = store.spitOutLatestBellyItem()
      }
    case BufferHostCommandName.highlightItem:
      if let itemId = command.params["itemId"]?.stringValue {
        store.lastHighlightedItemId = itemId
      }
    case BufferHostCommandName.openQuickCompose:
      onOpenQuickComposeRequested?()
    case BufferHostCommandName.toggleWindow:
      onToggleWindowRequested?()
    default:
      break
    }
  }

  private func forward(_ event: BufferDomainEvent) {
    switch event {
    case .itemCreated(let itemId):
      emit(kind: BufferSignalKind.itemCreated, payload: ["itemId": .string(itemId)])

    case .itemsReordered:
      emit(kind: BufferSignalKind.itemsReordered, payload: [:])

    case .itemDelivered(let itemId, let autoSwallowed):
      emit(kind: BufferSignalKind.itemDelivered, payload: [
        "itemId": .string(itemId),
        "autoSwallowed": .bool(autoSwallowed),
      ])

    case .itemsSwallowed(let itemIds):
      emit(kind: BufferSignalKind.itemsSwallowed, payload: [
        "count": .number(Double(itemIds.count)),
        "itemIds": .array(itemIds.map { .string($0) }),
      ])

    case .itemRestored(let itemId):
      emit(kind: BufferSignalKind.itemRestored, payload: ["itemId": .string(itemId)])

    case .bellyCleared(let count, let deletedFiles):
      emit(kind: BufferSignalKind.bellyCleared, payload: [
        "count": .number(Double(count)),
        "deletedFileCount": .number(Double(deletedFiles)),
      ])

    case .backlogChanged(let canvasCount, let stagedCount, let bellyCount):
      blackboard?.set(.number(Double(canvasCount)), for: "buffer.canvasCount")
      blackboard?.set(.number(Double(stagedCount)), for: "buffer.stagedCount")
      blackboard?.set(.number(Double(bellyCount)), for: "buffer.bellyCount")
      emit(kind: BufferSignalKind.backlogChanged, payload: [
        "canvasCount": .number(Double(canvasCount)),
        "stagedCount": .number(Double(stagedCount)),
        "bellyCount": .number(Double(bellyCount)),
      ])
    }
  }

  private func emit(kind: String, payload: [String: JSONValue]) {
    let signal = PetSignal(
      kind: kind,
      source: .bufferDomain,
      actor: .localUser,
      targetActorId: ActorRef.primaryPet.id,
      payload: payload
    )
    signalSink?(signal)
  }
}
