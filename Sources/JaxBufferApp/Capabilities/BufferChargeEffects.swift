import AppKit
import PetCore

enum BufferChargeEffects {
  // Measured in the 384 px source canvas. The stage expects normalized bottom-left coordinates.
  private static func track(_ points: [(Int, Double)]) -> MouthTrack? {
    MouthTrack(points.map { .init(frame: $0.0, position: CorePoint(x: 0.5, y: 1 - $0.1 / 384)) })
  }

  static let swallow = AnimatedOverlayEffectSpec(
    channel: .init("buffer.inward"), assetURI: "plugin://buffer_charge/clips/buffer_vortex_swallow.webp",
    anchor: .mouth, timing: .body(intent: "plugin.buffer.swallow", frames: PlaybackTimelineEvaluator.swallowVortexFrames),
    scale: 0.29, opacity: 0.88,
    mouthTrack: track([(0, 80), (20, 80), (24, 82), (30, 85), (36, 89), (42, 91), (54, 89),
                       (60, 89), (66, 103), (72, 120), (78, 129), (84, 130), (96, 119), (120, 85), (150, 80)]),
    priorityFrame: PlaybackTimelineEvaluator.swallowContactFrame,
    coalesceBeforeFrame: PlaybackTimelineEvaluator.swallowCoalesceBeforeFrame)

  static let spit = AnimatedOverlayEffectSpec(
    channel: .init("buffer.outward"), assetURI: "plugin://buffer_charge/clips/buffer_vortex_spit.webp",
    anchor: .mouth, timing: .body(intent: "plugin.buffer.spit", frames: PlaybackTimelineEvaluator.spitVortexFrames),
    scale: 0.32, opacity: 0.88,
    mouthTrack: track([(0, 80), (36, 93), (72, 113), (95, 108), (114, 98), (150, 91), (200, 80)]))

  static let lifted = AnimatedOverlayEffectSpec(
    channel: spit.channel, assetURI: spit.assetURI, anchor: spit.anchor, timing: .timed(duration: 0.36),
    scale: spit.scale, opacity: spit.opacity)

  static func stance(tsundere: Bool, directionX: CGFloat) -> ApproachStanceSpec {
    let direction: CGFloat = abs(directionX) < 0.08 || directionX > 0 ? 1 : -1
    return ApproachStanceSpec(leanRadians: direction * (tsundere ? 0.048 : -0.088), showsAura: !tsundere)
  }
}

extension BufferBellyFullnessTier {
  var particles: ProceduralParticleSpec? {
    switch self {
    case .empty: nil
    case .cozy: .pulse(.low)
    case .snug: .pulse(.medium)
    case .stuffed: .pulse(.high)
    }
  }
}

extension BufferChargeCapabilityModule: DropReceivingCapability, LiftShakeHandlingCapability,
  PetPokeInterceptingCapability, WindowPresentationCapability {
  public var internalDropType: NSPasteboard.PasteboardType? { NativeBufferDragHandleNSView.internalRowType }

  public func handleInternalDrop(_ source: any PetInternalDragSource) -> Bool {
    isActive && source.sourceModuleID == descriptor.id && source.confirmDropOnPet()
  }

  public func cancelLiftEffects(_ token: LiftSessionToken) { ClayBufferFXController.shared.cancelSpit(for: token) }
  public var windowRoute: String { PetHubRouteId.bufferCharge }
  public var routeAlias: String { "buffer" }
}

extension PetAutonomyController {
  public func noteBufferSwallowNourishment(bellyCount: Int) {
    recordPluginReward(moodGain: bellyCount <= 6 ? 2.5 : 1.0, affectionGain: 0.6, boredomRelief: 3,
      kind: "buffer_belly", title: "肚皮里藏了 \(bellyCount) 张能量卡",
      detail: bellyCount >= 7 ? "肚皮有点撑，摇一摇就能吐回来" : "稳稳收在肚皮里保管中")
  }
}

extension WindowParasiteStageAdapter {
  public func playFeedChargeReaction() {
    resetFeedHover()
    playTransientParasiteIntent("parasite.feedCharge", holdSeconds: 1.55, jellyImpulse: 0.42)
  }

  public func playSpitBackReaction() {
    playTransientParasiteIntent("parasite.spitBack", holdSeconds: 1.25, jellyImpulse: 0.28)
  }
}

// Source compatibility for clients of the original public API. Only the plugin translates
// these names to specifications. Neither the stage nor its tests depend on the aliases.
extension LayeredPetView {
  public enum BufferBlackHoleVortexMode: String, Sendable, Equatable {
    case swallow, spit
    public var pluginAssetURI: String {
      self == .swallow ? BufferChargeEffects.swallow.assetURI : BufferChargeEffects.spit.assetURI
    }
  }

  public var lastBufferBlackHoleVortexModeForTesting: BufferBlackHoleVortexMode? {
    switch lastOverlayChannel {
    case BufferChargeEffects.swallow.channel: .swallow
    case BufferChargeEffects.spit.channel: .spit
    default: nil
    }
  }
  public var isBufferBlackHoleVortexActiveForTesting: Bool {
    isOverlayActive && lastBufferBlackHoleVortexModeForTesting != nil
  }
  public var activeBufferApproachLeanForTesting: CGFloat { activeApproachLeanForTesting }
  public func setBufferDropApproach(active: Bool, tsundere: Bool = false, directionX: CGFloat = 0) {
    setApproachStance(active ? BufferChargeEffects.stance(tsundere: tsundere, directionX: directionX) : nil)
  }
  public func setBufferDropHoverAura(_ active: Bool) { setDropHoverAura(active) }
  public func triggerBufferIngestAura() { emitParticles(.travelingGlow) }
  public func triggerBufferEmptyAirPuff() { emitParticles(.airRings) }
  public func triggerBufferShakeBuildUp(step: Int) { emitParticles(.oscillatingMotes(step: step)) }
  public func triggerBufferSpitRipple() { emitParticles(.outwardRipple) }
  public func triggerBufferPostSwallowFX(tier: BufferBellyFullnessTier) {
    if let particles = tier.particles { emitParticles(particles) }
  }
}

extension DesktopFloatingStageAdapter {
  public var onBufferDropHoverStateChanged: ((Bool, Bool) -> Void)? {
    get { onDropHoverStateChanged }
    set { onDropHoverStateChanged = newValue }
  }
  public var onBufferDropApproachChanged: ((Bool, Bool, CGFloat) -> Void)? {
    get { onDropApproachChanged }
    set { onDropApproachChanged = newValue }
  }
  public func setBufferDropApproach(active: Bool, tsundere: Bool, directionX: CGFloat = 0) {
    let stance = BufferChargeEffects.stance(tsundere: tsundere, directionX: directionX)
    setApproachStance(active && acceptsExternalDropFeed ? stance : nil)
  }
  public func setBufferDropHoverAura(_ active: Bool) { setDropHoverAura(active) }
  public func triggerBufferIngestAura() { emitParticles(.travelingGlow) }
  public func triggerBufferEmptyAirPuff() { emitParticles(.airRings) }
  public func triggerBufferShakeBuildUp(step: Int) { emitParticles(.oscillatingMotes(step: step)) }
  public func triggerBufferSpitRipple() { emitParticles(.outwardRipple) }
  public func triggerBufferPostSwallowFX(tier: BufferBellyFullnessTier) {
    if let particles = tier.particles { emitParticles(particles) }
  }
}
