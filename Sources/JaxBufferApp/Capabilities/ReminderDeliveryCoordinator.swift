import Foundation
import Observation

public enum ReminderCardKind: Equatable, Sendable {
  case none, gentleReminder, strictReminder, storyQBE
}

public struct ReminderArbitrationSnapshot: Equatable, Sendable {
  public var isMidairLocked = false
  public var isTransitionLocked = false
  public var isInteractingOrThinking = false
  public var activeInteractionDurationSec: TimeInterval = 0
  public var currentIntent = "idle.front"
  public var isUserTriggeredPerformance = false
  public var isFullscreenOrMeeting = false
  public var isGamingApp = false
  public var isMiniGameActive = false
  public var isSilentMode = false
  public var isPetHidden = false
  public var activeCardKind: ReminderCardKind = .none

  public init() {}
}

@MainActor
@Observable
public final class ReminderDeliveryCoordinator {
  struct Item: Equatable {
    let rule: ReminderRuleModel
    var expiresAt: Date = .distantFuture
    var missedDuringSleep = false
    var startsAt: Date = .distantPast
    var manualPreview = false
    var completedDance = false
    var strict: Bool { rule.urgency == "strict" }
  }

  struct Delivery: Equatable {
    var items: [Item]
    let overlay: Bool
    let allowsFollowLeap: Bool
    let revealPet: Bool
    let beacon: Bool

    var strict: Bool { items[0].strict }
    var manualPreview: Bool { items[0].manualPreview }
    var completedDance: Bool { items[0].completedDance }
    var expiresAt: Date { items[0].expiresAt }
    var title: String { items[0].rule.title }
    var message: String {
      if items[0].missedDuringSleep { return "刚才电脑休眠时错过了：\(title)\n\(items[0].rule.message)" }
      return items[0].rule.message
    }
  }

  enum Action: Equatable {
    case wait
    case requestIdle
    case present(Delivery)
  }

  private struct Pending: Equatable {
    let item: Item
    var readyAt: Date = .distantPast
    var wasMidair = false
    var wasInteracting = false
    var wasExternallyProtected = false
    var followFused = false
    var waitForVisible = false
    var waitingForRound = false
    var crossedRoundBoundary = false
    var performanceBegan: Date?
    var requestedExit = false
  }

  private var queue: [Pending] = []
  private(set) var foreground: Delivery?
  private var foregroundItems: [Item] { foreground?.items ?? [] }
  public private(set) var shouldRestoreHiddenAfterReminder = false
  private var didEndRound = false

  public init() {}

  var pendingCount: Int { queue.count }

  func markForegroundDanceCompleted() {
    foreground?.items[0].completedDance = true
  }

  func requeueForeground(waitForVisible: Bool = false) {
    let items = foregroundItems
    foreground = nil
    queue.insert(contentsOf: items.map {
      Pending(item: $0, readyAt: $0.startsAt, followFused: true, waitForVisible: waitForVisible)
    }, at: 0)
  }
  var pendingRuleIds: Set<String> { Set(queue.map(\.item.rule.id)) }

  func enqueue(_ item: Item) {
    guard !queue.contains(where: { $0.item.rule.id == item.rule.id }),
          !foregroundItems.contains(where: { $0.rule.id == item.rule.id }) else { return }
    queue.append(Pending(item: item, readyAt: item.startsAt))
  }

  public func notifyMiniGameRoundEnded() {
    didEndRound = true
  }

  func remove(ruleId: String) {
    queue.removeAll { $0.item.rule.id == ruleId }
  }

  func closeForeground() {
    foreground = nil
  }

  func takeHiddenRestoration() -> Bool {
    let restore = shouldRestoreHiddenAfterReminder
    shouldRestoreHiddenAfterReminder = false
    return restore
  }

  func reset() {
    queue.removeAll()
    foreground = nil
    didEndRound = false
  }

  func advance(_ state: ReminderArbitrationSnapshot, at now: Date, requiresDance: Bool = false) -> Action {
    if queue.contains(where: { $0.item.expiresAt < now }) {
      queue.removeAll { $0.item.expiresAt < now }
    }
    let protected = state.isFullscreenOrMeeting || state.isGamingApp
    let performing = Self.performanceIntents.contains(state.currentIntent)
    let playingBasicDance = BasicDanceCatalog.performanceIDs.contains(state.currentIntent)
    var eligible: [(index: Int, overlay: Bool, beacon: Bool)] = []
    var shouldRequestExit = false

    for index in queue.indices {
      var entry = queue[index]
      defer { if entry != queue[index] { queue[index] = entry } }
      let strict = entry.item.strict
      let requiresSafeStage = requiresDance || entry.item.completedDance
      if entry.wasMidair && !state.isMidairLocked {
        entry.readyAt = max(entry.readyAt, now.addingTimeInterval(strict ? 0.4 : 1.5))
      }
      entry.wasMidair = state.isMidairLocked
      if entry.wasInteracting && !state.isInteractingOrThinking {
        entry.readyAt = max(entry.readyAt, now.addingTimeInterval(strict ? 1 : 2.5))
      }
      entry.wasInteracting = state.isInteractingOrThinking
      if entry.wasExternallyProtected && !protected {
        entry.readyAt = max(entry.readyAt, now.addingTimeInterval(strict ? 0.6 : 3))
      }
      entry.wasExternallyProtected = protected
      if protected { entry.followFused = true }
      if state.isMiniGameActive && !entry.crossedRoundBoundary { entry.waitingForRound = true }
      if entry.waitingForRound && (didEndRound || (!state.isMiniGameActive && (!strict || requiresSafeStage))) {
        entry.waitingForRound = false
        entry.crossedRoundBoundary = didEndRound
        if !strict { entry.readyAt = max(entry.readyAt, now.addingTimeInterval(3)) }
      }
      if performing && entry.performanceBegan == nil { entry.performanceBegan = now }
      if state.currentIntent == "idle.front", !state.isTransitionLocked, entry.performanceBegan != nil {
        entry.performanceBegan = nil
        if !strict { entry.readyAt = max(entry.readyAt, now.addingTimeInterval(1.2)) }
      }

      guard !state.isMidairLocked, !state.isTransitionLocked, !protected,
            !entry.waitingForRound,
            !(entry.waitForVisible && state.isPetHidden),
            strict || entry.item.manualPreview || (!state.isSilentMode && !state.isPetHidden),
            now >= entry.readyAt else { continue }
      let beacon = !requiresSafeStage && state.isInteractingOrThinking && strict && state.activeInteractionDurationSec >= 15
      guard (!requiresSafeStage || !state.isMiniGameActive),
            !state.isInteractingOrThinking || beacon else { continue }
      guard !playingBasicDance || beacon else { continue }
      let canUseSlot = state.activeCardKind == .none ||
        (strict && state.activeCardKind == .gentleReminder && foreground != nil)
      guard canUseSlot else { continue }

      if requiresSafeStage {
        if state.currentIntent == "idle.front" {
          eligible.append((index, false, false))
        } else if strict && performing && !state.isUserTriggeredPerformance && !entry.requestedExit {
          shouldRequestExit = true
        }
        continue
      }

      var overlay = beacon
      if let began = entry.performanceBegan {
        if entry.item.manualPreview || (strict && state.isUserTriggeredPerformance && performing) {
          overlay = true
        } else if strict && !beacon && !entry.requestedExit {
          shouldRequestExit = true
          continue
        } else if !strict && now.timeIntervalSince(began) >= 20 {
          overlay = true
        } else if !beacon {
          continue
        }
      }
      eligible.append((index, overlay, beacon))
    }
    didEndRound = false

    if let first = eligible.first(where: { queue[$0.index].item.strict }) ?? eligible.first {
      let selected = queue[first.index]
      let isStrict = selected.item.strict
      let batch = Delivery(
        items: [selected.item],
        overlay: first.overlay,
        allowsFollowLeap: !selected.item.completedDance && !state.isMiniGameActive &&
          !selected.followFused && !first.overlay && !first.beacon,
        revealPet: (isStrict || selected.item.manualPreview) && state.isPetHidden,
        beacon: first.beacon
      )
      queue.remove(at: first.index)
      if isStrict && state.activeCardKind == .gentleReminder {
        requeueForeground()
      }
      foreground = batch
      if batch.revealPet { shouldRestoreHiddenAfterReminder = true }
      return .present(batch)
    }
    if shouldRequestExit {
      for pending in queue.indices where queue[pending].item.strict && queue[pending].performanceBegan != nil {
        queue[pending].requestedExit = true
      }
      return .requestIdle
    }
    return .wait
  }

  static let performanceIntents: Set<String> = Set([
    "dance.hip", "walk.strut", "action.rain_walk", "emotion.laugh",
  ]).union(BasicDanceCatalog.performanceIDs)
}
