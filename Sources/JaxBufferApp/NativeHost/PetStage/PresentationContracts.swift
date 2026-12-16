import AppKit
import PetCore

/// A channel is chosen by the producer. It carries no rendering policy.
public struct OverlayEffectChannel: Hashable, Sendable {
  public let id: String
  public init(_ id: String) { self.id = id }
}

public struct AnimatedOverlayEffectSpec: Sendable, Equatable {
  public enum Anchor: Sendable, Equatable {
    case mouth, torso, crown, normalized(CorePoint)
  }
  public enum Timing: Sendable, Equatable {
    case body(intent: String, frames: Range<Int>)
    case timed(duration: TimeInterval)
  }

  public let channel: OverlayEffectChannel
  public let assetURI: String
  public let anchor: Anchor
  public let timing: Timing
  public let scale: CGFloat
  public let opacity: Float
  public let mouthTrack: MouthTrack?
  public let priorityFrame: Int?
  public let coalesceBeforeFrame: Int?

  public init(
    channel: OverlayEffectChannel, assetURI: String, anchor: Anchor, timing: Timing,
    scale: CGFloat, opacity: Float = 1, mouthTrack: MouthTrack? = nil,
    priorityFrame: Int? = nil, coalesceBeforeFrame: Int? = nil
  ) {
    self.channel = channel
    self.assetURI = assetURI
    self.anchor = anchor
    self.timing = timing
    self.scale = scale
    self.opacity = opacity
    self.mouthTrack = mouthTrack
    self.priorityFrame = priorityFrame
    self.coalesceBeforeFrame = coalesceBeforeFrame
  }

  func index(for identity: PlaybackIdentity, frame: Int) -> Int? {
    guard identity.segmentKind == .body, case .body(let intent, let frames) = timing,
          identity.resolvedIntent == intent, frames.contains(frame) else { return nil }
    return frame - frames.lowerBound
  }
}

public enum ProceduralParticleSpec: Equatable, Sendable {
  public enum Intensity: Sendable { case low, medium, high }
  case travelingGlow, pulse(Intensity), oscillatingMotes(step: Int), airRings, outwardRipple
  case sparks, impulse(strength: CGFloat), attentionRipple(emphasized: Bool)
}

public struct ApproachStanceSpec: Sendable, Equatable {
  public let leanRadians: CGFloat
  public let showsAura: Bool

  public init(leanRadians: CGFloat, showsAura: Bool) {
    self.leanRadians = leanRadians
    self.showsAura = showsAura
  }
}

/// Only the originating drag can confirm an internal drop. The registry checks the live receiver.
@MainActor
public protocol PetInternalDragSource: AnyObject {
  var sourceModuleID: String { get }
  func confirmDropOnPet() -> Bool
}

@MainActor
enum PetDropPayload {
  static func filesAndImage(_ pasteboard: NSPasteboard) -> ([URL], Data?) {
    let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    return (files, files.isEmpty ? pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) : nil)
  }
}

@MainActor
enum DesktopWindowGeometry {
  static var ownWindowFrames: [CGRect] {
    NSApp?.windows.compactMap {
      $0.isVisible && !$0.isMiniaturized ? $0.frame : nil
    } ?? []
  }
}
