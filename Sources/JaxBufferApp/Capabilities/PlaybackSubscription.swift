import Foundation
import PetCore

public enum PlaybackEvent {
  /// Inside the visual transaction, before it becomes visible.
  case presentation(PlaybackFrameRequest, PlaybackTimelineEvaluator.ContinuousState)
  /// After the frame has committed, including frames that crossed no cues.
  case cues(PlaybackFrameRequest, [PlaybackTimelineEvaluator.CueID])
  case cancelled(PlaybackIdentity)

  var identity: PlaybackIdentity {
    switch self {
    case .presentation(let frame, _), .cues(let frame, _): return frame.identity
    case .cancelled(let identity): return identity
    }
  }
}

/// The subscriber retains the handle. The dispatcher never owns a plugin or its callbacks.
@MainActor
public final class PlaybackSubscriptionToken {
  public let moduleId: String
  public let activationID: UUID
  public let performanceID: UUID
  fileprivate let id = UUID()
  private weak var router: PlaybackEventRouter?
  fileprivate var callback: (@MainActor (PlaybackEvent) -> Void)?
  public var isCancelled: Bool { callback == nil || router == nil }

  fileprivate init(moduleId: String, activationID: UUID, performanceID: UUID,
                   router: PlaybackEventRouter, callback: @escaping @MainActor (PlaybackEvent) -> Void) {
    self.moduleId = moduleId
    self.activationID = activationID
    self.performanceID = performanceID
    self.router = router
    self.callback = callback
  }

  public func cancel() {
    callback = nil
    router?.remove(id)
    router = nil
  }
}

/// One router per stage. An activation owns its subscriptions and visual declarations together.
@MainActor
final class PlaybackEventRouter {
  private struct WeakToken { weak var value: PlaybackSubscriptionToken? }
  private var tokens: [UUID: WeakToken] = [:]
  private var owners: [String: UUID] = [:]
  private var dropIntents: [UUID: Set<String>] = [:]

  func registerDropIntents(_ intents: Set<String>, owner: UUID) {
    if isActive(owner) { dropIntents[owner] = intents }
  }

  func isDropIntent(_ intent: String) -> Bool { dropIntents.values.contains { $0.contains(intent) } }

  private var effects: [UUID: [String: AnimatedOverlayEffectSpec]] = [:]

  func activate(_ moduleId: String, as id: UUID) {
    guard !isActive(id) else { return }
    revoke(moduleId)
    owners[moduleId] = id
  }

  func revoke(_ moduleId: String) {
    guard let id = owners.removeValue(forKey: moduleId) else { return }
    effects[id] = nil
    dropIntents[id] = nil
    for token in tokens.values where token.value?.moduleId == moduleId { token.value?.cancel() }
  }

  func activation(for moduleId: String) -> UUID? { owners[moduleId] }
  func isActive(_ id: UUID) -> Bool { owners.values.contains(id) }

  func install(_ spec: AnimatedOverlayEffectSpec, moduleId: String, activationID: UUID) {
    guard owners[moduleId] == activationID, case .body(let intent, _) = spec.timing else { return }
    effects[activationID, default: [:]][intent] = spec
  }

  func effect(for intent: String, owner: UUID?) -> AnimatedOverlayEffectSpec? {
    owner.flatMap { effects[$0]?[intent] }
  }

  var registeredEffectAssetURIs: [String] {
    Set(effects.values.flatMap { $0.values.map(\.assetURI) }).sorted()
  }

  func subscribe(
    moduleId: String, activationID: UUID, performanceID: UUID,
    onEvent: @escaping @MainActor (PlaybackEvent) -> Void
  ) -> PlaybackSubscriptionToken? {
    guard owners[moduleId] == activationID else { return nil }
    tokens = tokens.filter { $0.value.value != nil }
    let token = PlaybackSubscriptionToken(moduleId: moduleId, activationID: activationID,
      performanceID: performanceID, router: self, callback: onEvent)
    tokens[token.id] = WeakToken(value: token)
    return token
  }

  fileprivate func remove(_ id: UUID) { tokens[id] = nil }

  func publish(_ event: PlaybackEvent) {
    guard !tokens.isEmpty, let owner = event.identity.ownerActivationID else { return }
    // A callback may synchronously unload a module or start another performance.
    for entry in tokens.values {
      guard let token = entry.value, token.activationID == owner, owners[token.moduleId] == owner,
            token.performanceID == event.identity.performanceID, let callback = token.callback else { continue }
      if case .cancelled = event { token.cancel() }
      callback(event)
    }
  }

  func finish(_ ticket: PlaybackIdentity) {
    for entry in tokens.values {
      guard let token = entry.value, token.activationID == ticket.ownerActivationID,
            token.performanceID == ticket.performanceID else { continue }
      token.cancel()
    }
  }
}

extension CapabilityRuntimeContext {
  public func playbackActivation(for moduleId: String) -> UUID? {
    floatingStage.playbackEvents.activation(for: moduleId)
  }

  public func registerDropIntents(_ intents: Set<String>, moduleId: String, activationID: UUID) {
    guard playbackActivation(for: moduleId) == activationID else { return }
    floatingStage.playbackEvents.registerDropIntents(intents, owner: activationID)
  }

  public func installOverlay(_ spec: AnimatedOverlayEffectSpec, moduleId: String, activationID: UUID) {
    floatingStage.playbackEvents.install(spec, moduleId: moduleId, activationID: activationID)
  }

  func revokePlayback(moduleId: String) {
    guard let owner = playbackActivation(for: moduleId) else { return }
    floatingStage.playbackEvents.revoke(moduleId)
    floatingStage.revokePresentation(owner: owner)
  }

  public func subscribeToPlayback(
    moduleId: String, activationID: UUID, performanceID: UUID,
    onEvent: @escaping @MainActor (PlaybackEvent) -> Void
  ) -> PlaybackSubscriptionToken? {
    floatingStage.playbackEvents.subscribe(moduleId: moduleId, activationID: activationID,
                                           performanceID: performanceID, onEvent: onEvent)
  }
}
