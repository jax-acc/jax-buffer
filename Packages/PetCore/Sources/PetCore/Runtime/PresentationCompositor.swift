import Foundation

/// Composed multi-track, multi-channel live presentation state for a single actor.
/// Stages render purely from this snapshot so foreground completion never clobbers
/// active ambient states and stage switches preserve full visual continuity.
public struct ComposedActorState: Sendable, Equatable {
  public let actorId: String
  public let formId: String
  public let anchor: AnchorTarget?
  public let pose: ResolvedPerformance?
  public let motion: ResolvedPerformance?
  public let bubble: ResolvedPerformance?
  /// Declarative transition specification resolved when transitioning between poses (`nil` on replay).
  public let transition: PoseTransitionSpec?
  /// Monotonically increasing live revision so renderers never re-trigger transient motions on identical replays.
  public let stateRevision: UInt64
  public let restartsPose: Bool
  /// Transient audio trigger emitted only on live performance updates (`nil` on stage replay).
  public let oneShotAudioURL: URL?
  public let equippedAttachments: [String: String]
  public let activeTracks: Set<ScenarioTrack>

  public init(
    actorId: String,
    formId: String,
    anchor: AnchorTarget? = nil,
    pose: ResolvedPerformance? = nil,
    motion: ResolvedPerformance? = nil,
    bubble: ResolvedPerformance? = nil,
    transition: PoseTransitionSpec? = nil,
    stateRevision: UInt64 = 0,
    restartsPose: Bool = false,
    oneShotAudioURL: URL? = nil,
    equippedAttachments: [String: String] = [:],
    activeTracks: Set<ScenarioTrack> = []
  ) {
    self.actorId = actorId
    self.formId = formId
    self.anchor = anchor
    self.pose = pose
    self.motion = motion
    self.bubble = bubble
    self.transition = transition
    self.stateRevision = stateRevision
    self.restartsPose = restartsPose
    self.oneShotAudioURL = oneShotAudioURL
    self.equippedAttachments = equippedAttachments
    self.activeTracks = activeTracks
  }
}

/// Authoritative dual-track (`foreground > ambient > baseDefault`) per-channel
/// presentation mixer shared across all host stages, with automatic pose-transition resolution.
@MainActor
public final class PresentationCompositor {
  private struct ActorLayers {
    var formId: String
    var anchor: AnchorTarget?
    var baseDefault: ResolvedPerformance?
    var ambient: [PerformanceChannel: ResolvedPerformance] = [:]
    var foreground: [PerformanceChannel: ResolvedPerformance] = [:]
    var lastPoseIntent: String?
    var lastRevision: UInt64 = 0
  }

  private var actors: [String: ActorLayers] = [:]
  private var revisionCounter: UInt64 = 0

  /// Optional resolver supplied by `PetKernel` to attach declarative `PoseTransitionSpec`
  /// whenever an actor's effective pose intent changes.
  public var transitionResolver: ((_ formId: String, _ fromIntent: String?, _ toIntent: String) -> PoseTransitionSpec?)?

  public init() {}

  public var mountedActorIds: [String] {
    Array(actors.keys).sorted()
  }

  public func mountActor(
    _ actorId: String,
    formId: String,
    anchor: AnchorTarget,
    baseDefault: ResolvedPerformance?
  ) {
    var layer = actors[actorId] ?? ActorLayers(
      formId: formId,
      anchor: anchor,
      baseDefault: baseDefault,
      lastPoseIntent: baseDefault?.resolvedIntent
    )
    layer.formId = formId
    layer.anchor = anchor
    if let baseDefault { layer.baseDefault = baseDefault }
    actors[actorId] = layer
  }

  public func updateAnchor(_ anchor: AnchorTarget, for actorId: String) {
    actors[actorId]?.anchor = anchor
  }

  public func unmountActor(_ actorId: String) {
    actors.removeValue(forKey: actorId)
  }

  public func setBaseDefault(_ perf: ResolvedPerformance, for actorId: String) {
    var layer = actors[actorId] ?? ActorLayers(
      formId: perf.formId,
      anchor: nil,
      baseDefault: perf,
      lastPoseIntent: perf.resolvedIntent
    )
    layer.formId = perf.formId
    layer.baseDefault = perf
    if layer.lastPoseIntent == nil {
      layer.lastPoseIntent = perf.resolvedIntent
    }
    actors[actorId] = layer
  }

  func refreshAppearance(for actorId: String, resolve: (ResolvedPerformance) -> ResolvedPerformance?) {
    guard var layer = actors[actorId] else { return }
    for channel in [PerformanceChannel.pose, .motion] {
      layer.foreground[channel] = layer.foreground[channel].flatMap(resolve)
      layer.ambient[channel] = layer.ambient[channel].flatMap(resolve)
    }
    layer.lastPoseIntent = (layer.foreground[.pose] ?? layer.ambient[.pose])?.resolvedIntent
    actors[actorId] = layer
  }

  func refreshPackAssets(
    for actorId: String,
    keepBubble: (ResolvedPerformance) -> Bool,
    resolve: (ResolvedPerformance) -> ResolvedPerformance?
  ) {
    refreshAppearance(for: actorId, resolve: resolve)
    guard var layer = actors[actorId] else { return }
    layer.baseDefault = layer.baseDefault.flatMap(resolve)
    if let bubble = layer.foreground[.bubble], !keepBubble(bubble) {
      layer.foreground[.bubble] = nil
    }
    if let bubble = layer.ambient[.bubble], !keepBubble(bubble) {
      layer.ambient[.bubble] = nil
    }
    layer.lastPoseIntent = (layer.foreground[.pose] ?? layer.ambient[.pose] ?? layer.baseDefault)?.resolvedIntent
    actors[actorId] = layer
  }

  /// Writes a resolved performance into the specified track's declared channels and
  /// returns the freshly composed live actor state (including any declared `PoseTransitionSpec`).
  public func apply(
    _ performance: ResolvedPerformance,
    on track: ScenarioTrack,
    equippedAttachments: [String: String],
    playsTransition: Bool = true
  ) -> ComposedActorState {
    var layer = actors[performance.actorId] ?? ActorLayers(
      formId: performance.formId,
      anchor: nil,
      baseDefault: nil
    )
    layer.formId = performance.formId

    let channels = performance.recipe.channels.isEmpty ? [PerformanceChannel.pose] : performance.recipe.channels
    for channel in channels {
      switch channel {
      case .pose, .motion:
        if track == .foreground {
          layer.foreground[channel] = performance
        } else {
          layer.ambient[channel] = performance
        }
      case .bubble:
        // Declarative bubble channel: non-empty resolvedText sets bubble; nil/empty clears lingering bubble on this track!
        let hasText = !(performance.resolvedText?.isEmpty ?? true)
        if track == .foreground {
          if hasText { layer.foreground[.bubble] = performance } else { layer.foreground.removeValue(forKey: .bubble) }
        } else {
          if hasText { layer.ambient[.bubble] = performance } else { layer.ambient.removeValue(forKey: .bubble) }
        }
      case .audio, .attachment:
        break
      }
    }
    actors[performance.actorId] = layer

    let audioURL = performance.audioAllowed ? performance.resolvedAudioURL : nil
    return composeLive(
      actorId: performance.actorId,
      equippedAttachments: equippedAttachments,
      oneShotAudioURL: audioURL,
      restartsPose: channels.contains(.pose) && (track == .foreground || layer.foreground[.pose] == nil),
      playsTransition: playsTransition
    )
  }

  /// Clears one track (e.g. when a foreground scenario finishes or is cancelled) so any
  /// underlying ambient track seamlessly re-surfaces with proper pose-transition metadata.
  public func clearTrack(
    _ track: ScenarioTrack,
    for actorIds: Set<String>,
    equippedAttachments: [String: String]
  ) -> [ComposedActorState] {
    var updated: [ComposedActorState] = []
    for actorId in actorIds {
      guard var layer = actors[actorId] else { continue }
      if track == .foreground {
        layer.foreground.removeAll()
      } else {
        layer.ambient.removeAll()
      }
      actors[actorId] = layer
      updated.append(composeLive(
        actorId: actorId,
        equippedAttachments: equippedAttachments,
        oneShotAudioURL: nil
      ))
    }
    return updated
  }

  /// Silently clears specified tracks without broadcasting intermediate states (used by
  /// `PetKernel.performAtomicStageHandoff` to scrub expired transition poses before syncing).
  public func clearTracksSilently(_ tracks: Set<ScenarioTrack>, for actorIds: Set<String>? = nil) {
    let targets = actorIds ?? Set(actors.keys)
    for actorId in targets {
      guard var layer = actors[actorId] else { continue }
      if tracks.contains(.foreground) { layer.foreground.removeAll() }
      if tracks.contains(.ambient) { layer.ambient.removeAll() }
      let effectivePose = (layer.foreground[.pose] ?? layer.ambient[.pose] ?? layer.baseDefault)?.resolvedIntent
      layer.lastPoseIntent = effectivePose
      actors[actorId] = layer
    }
  }

  /// Produces a silent replay snapshot of every mounted actor for hot/atomic stage handoff.
  public func composedSnapshots(equippedAttachments: [String: String]) -> [ComposedActorState] {
    actors.keys.sorted().map { actorId in
      composeReplay(actorId: actorId, equippedAttachments: equippedAttachments)
    }
  }

  public func composedState(
    for actorId: String,
    equippedAttachments: [String: String]
  ) -> ComposedActorState? {
    guard actors[actorId] != nil else { return nil }
    return composeReplay(actorId: actorId, equippedAttachments: equippedAttachments)
  }

  /// O(1) allocation-free lookup of the actor's active pose intent (avoids building full `PetKernelSnapshot` on hot paths).
  public func currentPoseIntent(for actorId: String) -> String? {
    guard let layer = actors[actorId] else { return nil }
    return (layer.foreground[.pose] ?? layer.ambient[.pose] ?? layer.baseDefault)?.resolvedIntent
  }

  private func composeLive(
    actorId: String,
    equippedAttachments: [String: String],
    oneShotAudioURL: URL?,
    restartsPose: Bool = false,
    playsTransition: Bool = true
  ) -> ComposedActorState {
    guard var layer = actors[actorId] else {
      return ComposedActorState(actorId: actorId, formId: "default", equippedAttachments: equippedAttachments)
    }
    let pose = layer.foreground[.pose] ?? layer.ambient[.pose] ?? layer.baseDefault
    let motion = layer.foreground[.motion] ?? layer.ambient[.motion]
    let bubble = layer.foreground[.bubble] ?? layer.ambient[.bubble]
    let resolvedFormId = pose?.formId ?? layer.formId

    let previousPose = layer.lastPoseIntent
    let nextPose = pose?.resolvedIntent
    let transition: PoseTransitionSpec?
    if playsTransition, let nextPose, nextPose != previousPose {
      transition = transitionResolver?(resolvedFormId, previousPose, nextPose)
    } else {
      transition = nil
    }
    layer.lastPoseIntent = nextPose
    revisionCounter += 1
    layer.lastRevision = revisionCounter
    actors[actorId] = layer

    var tracks: Set<ScenarioTrack> = []
    if !layer.ambient.isEmpty { tracks.insert(.ambient) }
    if !layer.foreground.isEmpty { tracks.insert(.foreground) }

    return ComposedActorState(
      actorId: actorId,
      formId: resolvedFormId,
      anchor: layer.anchor,
      pose: pose,
      motion: motion,
      bubble: bubble,
      transition: transition,
      stateRevision: layer.lastRevision,
      restartsPose: restartsPose,
      oneShotAudioURL: oneShotAudioURL,
      equippedAttachments: equippedAttachments,
      activeTracks: tracks
    )
  }

  private func composeReplay(
    actorId: String,
    equippedAttachments: [String: String]
  ) -> ComposedActorState {
    guard let layer = actors[actorId] else {
      return ComposedActorState(actorId: actorId, formId: "default", equippedAttachments: equippedAttachments)
    }
    let pose = layer.foreground[.pose] ?? layer.ambient[.pose] ?? layer.baseDefault
    let motion = layer.foreground[.motion] ?? layer.ambient[.motion]
    let bubble = layer.foreground[.bubble] ?? layer.ambient[.bubble]

    var tracks: Set<ScenarioTrack> = []
    if !layer.ambient.isEmpty { tracks.insert(.ambient) }
    if !layer.foreground.isEmpty { tracks.insert(.foreground) }

    return ComposedActorState(
      actorId: actorId,
      formId: pose?.formId ?? layer.formId,
      anchor: layer.anchor,
      pose: pose,
      motion: motion,
      bubble: bubble,
      transition: nil,
      stateRevision: layer.lastRevision,
      oneShotAudioURL: nil,
      equippedAttachments: equippedAttachments,
      activeTracks: tracks
    )
  }
}
