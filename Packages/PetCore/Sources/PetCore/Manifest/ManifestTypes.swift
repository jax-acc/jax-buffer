import Foundation

public enum PackLayer: Int, Sendable, Codable, Comparable {
  case builtIn = 0
  case pluginOverlay = 1
  case external = 2
  case userOverride = 3

  public static func < (lhs: PackLayer, rhs: PackLayer) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

public enum PerformanceChannel: String, Sendable, Codable, Hashable {
  case pose
  case attachment
  case motion
  case audio
  case bubble
}

public struct AttachmentSlotSpec: Sendable, Codable, Equatable {
  public let slotId: String
  public let normalizedX: Double
  public let normalizedY: Double
  /// Width normalized to sprite HEIGHT (`localRect.height * 0.28 * scale`) so attachments keep
  /// consistent physical proportions across narrow standing and wide-arm sitting poses!
  public let scale: Double
  /// Normalized pivot inside the attachment image (`0..1`, bottom-left origin).
  /// Use `anchorY: 0.06` for hats/sprouts so their base perches on top of the head.
  public let anchorX: Double
  public let anchorY: Double
  /// Rotation in degrees (counter-clockwise in AppKit coordinates).
  public let rotationDeg: Double
  /// Set `false` inside `assetSlotOverrides` to declaratively hide incompatible wearables on specific sprites.
  public let visible: Bool
  public let zOrder: Int

  public init(
    slotId: String,
    normalizedX: Double,
    normalizedY: Double,
    scale: Double = 1.0,
    anchorX: Double = 0.5,
    anchorY: Double = 0.5,
    rotationDeg: Double = 0.0,
    visible: Bool = true,
    zOrder: Int = 10
  ) {
    self.slotId = slotId
    self.normalizedX = normalizedX
    self.normalizedY = normalizedY
    self.scale = scale
    self.anchorX = anchorX
    self.anchorY = anchorY
    self.rotationDeg = rotationDeg
    self.visible = visible
    self.zOrder = zOrder
  }

  private enum CodingKeys: String, CodingKey {
    case slotId, normalizedX, normalizedY, scale, anchorX, anchorY, rotationDeg, visible, zOrder
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    slotId = try c.decode(String.self, forKey: .slotId)
    normalizedX = try c.decodeIfPresent(Double.self, forKey: .normalizedX) ?? 0.5
    normalizedY = try c.decodeIfPresent(Double.self, forKey: .normalizedY) ?? 0.5
    scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
    anchorX = try c.decodeIfPresent(Double.self, forKey: .anchorX) ?? 0.5
    anchorY = try c.decodeIfPresent(Double.self, forKey: .anchorY) ?? 0.5
    rotationDeg = try c.decodeIfPresent(Double.self, forKey: .rotationDeg) ?? 0.0
    visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
    zOrder = try c.decodeIfPresent(Int.self, forKey: .zOrder) ?? 10
  }
}

/// Normalized 2D coordinate inside a sprite canvas (`x`: 0..1 left-to-right, `y`: 0..1 bottom-to-top).
public struct NormalizedPoint2D: Sendable, Codable, Equatable {
  public let x: Double
  public let y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

/// Anatomical landmark rig declared ONCE per sprite PNG inside `FormManifest.poseRigs`.
/// Completely decouples character poses from accessory catalog (`(F * P) + A` instead of `F * P * A`):
/// adding new glasses/hats/halos requires ZERO edits to any pose sprite!
public struct PoseRigSpec: Sendable, Codable, Equatable {
  /// Optional sprite filename to inherit landmarks from (e.g. `"milk_egg_eyeless.png"`).
  public let inheritFrom: String?
  /// Twin eye centers (`0..1`, bottom-up). Automatically derives midpoint, real `eyeSpan`, and head tilt!
  public let leftEye: NormalizedPoint2D?
  public let rightEye: NormalizedPoint2D?
  /// Head crown anchor (`0..1`, bottom-up), normalized head width (`0..1` of sprite width), and tilt degrees.
  public let headTop: NormalizedPoint2D?
  public let headWidth: Double?
  public let headTiltDeg: Double?
  /// Optional neck/collar anchor & normalized body width for scarves, bowties, and collars.
  public let neck: NormalizedPoint2D?
  public let bodyWidth: Double?
  /// Optional torso center (`0..1`, bottom-up), normalized torso height (`0..1`), and torso tilt for outerwear/coats/backpacks.
  public let torso: NormalizedPoint2D?
  public let torsoHeight: Double?
  public let torsoTiltDeg: Double?
  /// Optional horizontal seam clip bounds (`0..1` inside sprite) so window-clinging poses tuck clothing cleanly behind the host window border.
  public let clipMinX: Double?
  public let clipMaxX: Double?
  /// Canonical physical scale multiplier relative to the form's idle body height (`1.0` = standard height;
  /// compensates sprites with extra transparent padding or wider postures so physical character volume stays constant!).
  public let scaleFactor: Double?
  /// Normalized bottom-up Y (`0..1`) of the character's resting feet/base inside the PNG canvas so every pose
  /// shares the exact same physical ground plane without vertical floating or bouncing.
  public let baselineY: Double?
  /// Slot IDs explicitly hidden on this pose (only hide slots that are genuinely occluded/unwearable in this specific pose).
  public let hiddenSlots: [String]

  public init(
    inheritFrom: String? = nil,
    leftEye: NormalizedPoint2D? = nil,
    rightEye: NormalizedPoint2D? = nil,
    headTop: NormalizedPoint2D? = nil,
    headWidth: Double? = nil,
    headTiltDeg: Double? = nil,
    neck: NormalizedPoint2D? = nil,
    bodyWidth: Double? = nil,
    torso: NormalizedPoint2D? = nil,
    torsoHeight: Double? = nil,
    torsoTiltDeg: Double? = nil,
    clipMinX: Double? = nil,
    clipMaxX: Double? = nil,
    scaleFactor: Double? = nil,
    baselineY: Double? = nil,
    hiddenSlots: [String] = []
  ) {
    self.inheritFrom = inheritFrom
    self.leftEye = leftEye
    self.rightEye = rightEye
    self.headTop = headTop
    self.headWidth = headWidth
    self.headTiltDeg = headTiltDeg
    self.neck = neck
    self.bodyWidth = bodyWidth
    self.torso = torso
    self.torsoHeight = torsoHeight
    self.torsoTiltDeg = torsoTiltDeg
    self.clipMinX = clipMinX
    self.clipMaxX = clipMaxX
    self.scaleFactor = scaleFactor
    self.baselineY = baselineY
    self.hiddenSlots = hiddenSlots
  }

  private enum CodingKeys: String, CodingKey {
    case inheritFrom, leftEye, rightEye, headTop, headWidth, headTiltDeg
    case neck, bodyWidth, torso, torsoHeight, torsoTiltDeg, clipMinX, clipMaxX
    case scaleFactor, baselineY, hiddenSlots
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    inheritFrom = try c.decodeIfPresent(String.self, forKey: .inheritFrom)
    leftEye = try c.decodeIfPresent(NormalizedPoint2D.self, forKey: .leftEye)
    rightEye = try c.decodeIfPresent(NormalizedPoint2D.self, forKey: .rightEye)
    headTop = try c.decodeIfPresent(NormalizedPoint2D.self, forKey: .headTop)
    headWidth = try c.decodeIfPresent(Double.self, forKey: .headWidth)
    headTiltDeg = try c.decodeIfPresent(Double.self, forKey: .headTiltDeg)
    neck = try c.decodeIfPresent(NormalizedPoint2D.self, forKey: .neck)
    bodyWidth = try c.decodeIfPresent(Double.self, forKey: .bodyWidth)
    torso = try c.decodeIfPresent(NormalizedPoint2D.self, forKey: .torso)
    torsoHeight = try c.decodeIfPresent(Double.self, forKey: .torsoHeight)
    torsoTiltDeg = try c.decodeIfPresent(Double.self, forKey: .torsoTiltDeg)
    clipMinX = try c.decodeIfPresent(Double.self, forKey: .clipMinX)
    clipMaxX = try c.decodeIfPresent(Double.self, forKey: .clipMaxX)
    scaleFactor = try c.decodeIfPresent(Double.self, forKey: .scaleFactor)
    baselineY = try c.decodeIfPresent(Double.self, forKey: .baselineY)
    hiddenSlots = try c.decodeIfPresent([String].self, forKey: .hiddenSlots) ?? []
  }

  public func hides(slotId: String) -> Bool {
    hiddenSlots.contains("*") || hiddenSlots.contains(slotId)
  }

  /// Smoothly interpolates anatomical landmarks between two poses (`t` in `0...1`) so glasses,
  /// hats, halos, and coats glide cleanly across state transitions with zero 1-frame jumps!
  public static func interpolated(from a: PoseRigSpec?, to b: PoseRigSpec?, t: Double) -> PoseRigSpec? {
    let u = max(0.0, min(1.0, t))
    guard let a else { return b }
    guard let b else { return a }
    func lerp(_ lhs: Double?, _ rhs: Double?) -> Double? {
      if let l = lhs, let r = rhs { return l + (r - l) * u }
      return u < 0.5 ? lhs : rhs
    }
    func lerpPt(_ lhs: NormalizedPoint2D?, _ rhs: NormalizedPoint2D?) -> NormalizedPoint2D? {
      if let l = lhs, let r = rhs {
        return NormalizedPoint2D(x: l.x + (r.x - l.x) * u, y: l.y + (r.y - l.y) * u)
      }
      return u < 0.5 ? lhs : rhs
    }
    return PoseRigSpec(
      inheritFrom: nil,
      leftEye: lerpPt(a.leftEye, b.leftEye),
      rightEye: lerpPt(a.rightEye, b.rightEye),
      headTop: lerpPt(a.headTop, b.headTop),
      headWidth: lerp(a.headWidth, b.headWidth),
      headTiltDeg: lerp(a.headTiltDeg, b.headTiltDeg),
      neck: lerpPt(a.neck, b.neck),
      bodyWidth: lerp(a.bodyWidth, b.bodyWidth),
      torso: lerpPt(a.torso, b.torso),
      torsoHeight: lerp(a.torsoHeight, b.torsoHeight),
      torsoTiltDeg: lerp(a.torsoTiltDeg, b.torsoTiltDeg),
      clipMinX: lerp(a.clipMinX, b.clipMinX),
      clipMaxX: lerp(a.clipMaxX, b.clipMaxX),
      scaleFactor: lerp(a.scaleFactor ?? 1.0, b.scaleFactor ?? 1.0),
      baselineY: lerp(a.baselineY ?? 0.0, b.baselineY ?? 0.0),
      hiddenSlots: u < 0.5 ? a.hiddenSlots : b.hiddenSlots
    )
  }
}

/// Sizing rule telling the renderer how to auto-fit an attachment across arbitrarily proportioned forms.
public enum AttachmentSizingMode: String, Sendable, Codable, Equatable {
  /// Auto-fits width from real `eyeSpan / widthRatio` (where `widthRatio` is lens-center separation inside asset).
  case eyeSpan
  /// Auto-fits width from `headWidth * widthRatio` (hats, sprouts, crowns, angel halos).
  case headWidth
  /// Auto-fits width from `bodyWidth * widthRatio` (scarves, bowties, neck collars).
  case bodyWidth
  /// Auto-fits torso outerwear/capes from BOTH `bodyWidth * widthRatio` and `torsoHeight * heightRatio` centered at `rig.torso`.
  case bodyBox
  /// Legacy height-normalized fallback (`spriteHeight * 0.28 * widthRatio`).
  case spriteHeight
}

/// First-class wearable item declaration stored in `attachments.json` (form-compatibility aware!).
public struct AttachmentItemSpec: Sendable, Codable, Equatable {
  public let itemId: String
  public let displayName: String
  public let slotId: String
  public let asset: String
  /// Forms allowed to wear this accessory (`["*"]` = any form that supports `slotId`, or explicit list e.g. `["milk_egg"]`).
  public let compatibleForms: [String]
  public let sizingMode: AttachmentSizingMode
  public let widthRatio: Double
  /// Optional vertical ratio for `.bodyBox` outerwear sizing (multiplier against `rig.torsoHeight`).
  public let heightRatio: Double?
  public let anchorX: Double
  public let anchorY: Double
  /// Vertical offset as a fraction of the attachment's own height (e.g. `+0.92` lifts a floating halo above headTop).
  public let liftOffsetRatio: Double
  /// When true, clips this attachment against `PoseRigSpec.clipMinX/clipMaxX` (e.g. tucking a coat flush behind the Buffer window edge on side-peek poses).
  public let clipToPoseSeam: Bool
  /// Drawing order (`< 0` draws behind character body for capes/backpacks/wings; `>= 0` draws in front of character body).
  public let zOrder: Int

  public init(
    itemId: String,
    displayName: String,
    slotId: String,
    asset: String,
    compatibleForms: [String] = ["*"],
    sizingMode: AttachmentSizingMode = .spriteHeight,
    widthRatio: Double = 1.0,
    heightRatio: Double? = nil,
    anchorX: Double = 0.5,
    anchorY: Double = 0.5,
    liftOffsetRatio: Double = 0.0,
    clipToPoseSeam: Bool = false,
    zOrder: Int = 18
  ) {
    self.itemId = itemId
    self.displayName = displayName
    self.slotId = slotId
    self.asset = asset
    self.compatibleForms = compatibleForms
    self.sizingMode = sizingMode
    self.widthRatio = widthRatio
    self.heightRatio = heightRatio
    self.anchorX = anchorX
    self.anchorY = anchorY
    self.liftOffsetRatio = liftOffsetRatio
    self.clipToPoseSeam = clipToPoseSeam
    self.zOrder = zOrder
  }

  private enum CodingKeys: String, CodingKey {
    case itemId, displayName, slotId, asset, compatibleForms, sizingMode, widthRatio, heightRatio, anchorX, anchorY, liftOffsetRatio, clipToPoseSeam, zOrder
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    itemId = try c.decode(String.self, forKey: .itemId)
    displayName = try c.decode(String.self, forKey: .displayName)
    slotId = try c.decode(String.self, forKey: .slotId)
    asset = try c.decode(String.self, forKey: .asset)
    compatibleForms = try c.decodeIfPresent([String].self, forKey: .compatibleForms) ?? ["*"]
    sizingMode = try c.decodeIfPresent(AttachmentSizingMode.self, forKey: .sizingMode) ?? .spriteHeight
    widthRatio = try c.decodeIfPresent(Double.self, forKey: .widthRatio) ?? 1.0
    heightRatio = try c.decodeIfPresent(Double.self, forKey: .heightRatio)
    anchorX = try c.decodeIfPresent(Double.self, forKey: .anchorX) ?? 0.5
    anchorY = try c.decodeIfPresent(Double.self, forKey: .anchorY) ?? 0.5
    liftOffsetRatio = try c.decodeIfPresent(Double.self, forKey: .liftOffsetRatio) ?? 0.0
    clipToPoseSeam = try c.decodeIfPresent(Bool.self, forKey: .clipToPoseSeam) ?? false
    zOrder = try c.decodeIfPresent(Int.self, forKey: .zOrder) ?? 18
  }

  public func isCompatible(withForm form: FormManifest) -> Bool {
    guard form.attachmentSlots[slotId] != nil || form.supportedSlots.contains(slotId) else {
      return false
    }
    return compatibleForms.contains("*") || compatibleForms.contains(form.formId)
  }
}

public enum FacingDirection: String, Sendable, Codable, Equatable {
  case front
  case left
  case right
}

/// A single authored transition clip inside a single-hop or multi-hop `PoseTransitionSpec`.
/// Supports BOTH legacy single-frame arrays (`frames`) AND compact multi-frame Animated WebP clips (`clipAsset` + `reversed`).
public struct TransitionSegmentSpec: Sendable, Codable, Equatable {
  public let label: String
  public let frames: [String]
  public let clipAsset: String?
  public let clipFrameCount: Int?
  public let reversed: Bool
  public let frameRate: Double
  public let mirrorsTravel: Bool
  /// Optional foot-locked translation stride during walking enter/exit transitions (eliminates treadmill marching in place!).
  public let strideWidthRatio: Double?
  /// Normalized clip progress (`0...1`) where stride acceleration begins (default `0.0`).
  public let strideRampInStart: Double?
  /// Normalized clip progress (`0...1`) where stride reaches full speed (default `0.0`).
  public let strideRampInEnd: Double?
  /// Normalized clip progress (`0...1`) where stride deceleration begins (default `1.0`).
  public let strideRampOutStart: Double?
  /// Normalized clip progress (`0...1`) where stride reaches full stop (default `1.0`).
  public let strideRampOutEnd: Double?

  public var isEmpty: Bool {
    frames.isEmpty && (clipAsset?.isEmpty ?? true)
  }

  /// Smooth C¹ Hermite stride envelope `[0, 1]` at normalized clip progress `u ∈ [0, 1]`.
  public func strideEnvelopeMultiplier(atNormalizedProgress rawProgress: Double) -> Double {
    guard let ratio = strideWidthRatio, ratio.isFinite, ratio > 0 else { return 0.0 }
    let u = max(0.0, min(1.0, rawProgress))
    let inStart = max(0.0, min(1.0, strideRampInStart ?? 0.0))
    let inEnd = max(inStart, min(1.0, strideRampInEnd ?? inStart))
    let outStart = max(0.0, min(1.0, strideRampOutStart ?? 1.0))
    let outEnd = max(outStart, min(1.0, strideRampOutEnd ?? outStart))

    let rampIn: Double
    if u < inStart {
      rampIn = 0.0
    } else if inEnd > inStart && u < inEnd {
      let t = (u - inStart) / (inEnd - inStart)
      rampIn = t * t * (3.0 - 2.0 * t)
    } else {
      rampIn = 1.0
    }

    let rampOut: Double
    if u > outEnd {
      rampOut = 0.0
    } else if outEnd > outStart && u > outStart {
      let t = 1.0 - (u - outStart) / (outEnd - outStart)
      rampOut = t * t * (3.0 - 2.0 * t)
    } else {
      rampOut = 1.0
    }
    return max(0.0, min(1.0, rampIn * rampOut))
  }

  public init(
    label: String,
    frames: [String] = [],
    clipAsset: String? = nil,
    clipFrameCount: Int? = nil,
    reversed: Bool = false,
    frameRate: Double = 24.0,
    mirrorsTravel: Bool = false,
    strideWidthRatio: Double? = nil,
    strideRampInStart: Double? = nil,
    strideRampInEnd: Double? = nil,
    strideRampOutStart: Double? = nil,
    strideRampOutEnd: Double? = nil
  ) {
    self.label = label
    self.frames = frames
    self.clipAsset = clipAsset
    self.clipFrameCount = clipFrameCount
    self.reversed = reversed
    self.frameRate = frameRate
    self.mirrorsTravel = mirrorsTravel
    self.strideWidthRatio = strideWidthRatio
    self.strideRampInStart = strideRampInStart
    self.strideRampInEnd = strideRampInEnd
    self.strideRampOutStart = strideRampOutStart
    self.strideRampOutEnd = strideRampOutEnd
  }

  private enum CodingKeys: String, CodingKey {
    case label, frames, clipAsset, clipFrameCount, reversed, frameRate, mirrorsTravel
    case strideWidthRatio, strideRampInStart, strideRampInEnd, strideRampOutStart, strideRampOutEnd
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
    frames = try c.decodeIfPresent([String].self, forKey: .frames) ?? []
    clipAsset = try c.decodeIfPresent(String.self, forKey: .clipAsset)
    clipFrameCount = try c.decodeIfPresent(Int.self, forKey: .clipFrameCount)
    reversed = try c.decodeIfPresent(Bool.self, forKey: .reversed) ?? false
    frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate) ?? 24.0
    mirrorsTravel = try c.decodeIfPresent(Bool.self, forKey: .mirrorsTravel) ?? false
    strideWidthRatio = try c.decodeIfPresent(Double.self, forKey: .strideWidthRatio)
    strideRampInStart = try c.decodeIfPresent(Double.self, forKey: .strideRampInStart)
    strideRampInEnd = try c.decodeIfPresent(Double.self, forKey: .strideRampInEnd)
    strideRampOutStart = try c.decodeIfPresent(Double.self, forKey: .strideRampOutStart)
    strideRampOutEnd = try c.decodeIfPresent(Double.self, forKey: .strideRampOutEnd)
  }
}

/// Declarative transition rule bridging two distinct poses without hard 1-frame visual snaps.
/// Supports direct edges, auto-reversed symmetric edges (`reversible`), and BFS multi-hop chains (`segments` + `routedPath`).
public struct PoseTransitionSpec: Sendable, Codable, Equatable {
  public let fromIntent: String
  public let toIntent: String
  public let clipLabel: String?
  public let reverseClipLabel: String?
  public let viaFrames: [String]
  public let segments: [TransitionSegmentSpec]
  public let frameRate: Double
  public let reversible: Bool
  /// Populated by the BFS multi-hop transition router (e.g. `["dance.hip", "idle.front", "think.front", "walk.normal"]`).
  public let routedPath: [String]
  /// Duration in seconds for smooth equal-energy crossfade & landmark morph (default `0.16s`; MUST be >= 0.05s).
  public let blendDuration: Double
  /// Easing curve (`"easeInOut"`, `"spring"`, or `"linear"`).
  public let curve: String
  public let springImpulse: Double
  public let preserveMomentum: Bool

  public init(
    fromIntent: String,
    toIntent: String,
    viaFrames: [String] = [],
    frameRate: Double = 10.0,
    blendDuration: Double = 0.16,
    curve: String = "easeInOut",
    springImpulse: Double = 0.28,
    preserveMomentum: Bool = true,
    clipLabel: String? = nil,
    reverseClipLabel: String? = nil,
    reversible: Bool = false,
    segments: [TransitionSegmentSpec] = [],
    routedPath: [String] = []
  ) {
    self.fromIntent = fromIntent
    self.toIntent = toIntent
    self.clipLabel = clipLabel
    self.reverseClipLabel = reverseClipLabel
    self.viaFrames = viaFrames
    self.segments = segments
    self.frameRate = frameRate
    self.reversible = reversible
    self.routedPath = routedPath
    self.blendDuration = blendDuration
    self.curve = curve
    self.springImpulse = springImpulse
    self.preserveMomentum = preserveMomentum
  }

  /// Normalized playable segments (prefers explicit `segments`, falls back to wrapping `viaFrames`).
  public var resolvedSegments: [TransitionSegmentSpec] {
    if !segments.isEmpty { return segments }
    guard !viaFrames.isEmpty else { return [] }
    return [
      TransitionSegmentSpec(
        label: clipLabel ?? "\(fromIntent) → \(toIntent)",
        frames: viaFrames,
        frameRate: frameRate,
        mirrorsTravel: false
      )
    ]
  }

  /// Synthesizes the reversed transition edge when `reversible == true`.
  public func reversedTransition() -> PoseTransitionSpec {
    let revSegments = resolvedSegments.reversed().map { seg in
      TransitionSegmentSpec(
        label: reverseClipLabel ?? "\(seg.label)（倒放）",
        frames: Array(seg.frames.reversed()),
        clipAsset: seg.clipAsset,
        clipFrameCount: seg.clipFrameCount,
        reversed: !seg.reversed,
        frameRate: seg.frameRate,
        mirrorsTravel: seg.mirrorsTravel,
        strideWidthRatio: seg.strideWidthRatio,
        strideRampInStart: seg.strideRampOutEnd.map { 1.0 - $0 },
        strideRampInEnd: seg.strideRampOutStart.map { 1.0 - $0 },
        strideRampOutStart: seg.strideRampInEnd.map { 1.0 - $0 },
        strideRampOutEnd: seg.strideRampInStart.map { 1.0 - $0 }
      )
    }
    let revFrames = revSegments.flatMap(\.frames)
    return PoseTransitionSpec(
      fromIntent: toIntent,
      toIntent: fromIntent,
      viaFrames: revFrames.isEmpty ? Array(viaFrames.reversed()) : revFrames,
      frameRate: frameRate,
      blendDuration: blendDuration,
      curve: curve,
      springImpulse: springImpulse,
      preserveMomentum: preserveMomentum,
      clipLabel: reverseClipLabel ?? clipLabel.map { "\($0)（倒放）" },
      reverseClipLabel: clipLabel,
      reversible: false,
      segments: revSegments,
      routedPath: [toIntent, fromIntent]
    )
  }

  private enum CodingKeys: String, CodingKey {
    case fromIntent, toIntent, clipLabel, reverseClipLabel, viaFrames, segments, frameRate, reversible, routedPath, blendDuration, curve, springImpulse, preserveMomentum
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    fromIntent = try c.decode(String.self, forKey: .fromIntent)
    toIntent = try c.decode(String.self, forKey: .toIntent)
    clipLabel = try c.decodeIfPresent(String.self, forKey: .clipLabel)
    reverseClipLabel = try c.decodeIfPresent(String.self, forKey: .reverseClipLabel)
    viaFrames = try c.decodeIfPresent([String].self, forKey: .viaFrames) ?? []
    segments = try c.decodeIfPresent([TransitionSegmentSpec].self, forKey: .segments) ?? []
    frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate) ?? 10.0
    reversible = try c.decodeIfPresent(Bool.self, forKey: .reversible) ?? false
    routedPath = try c.decodeIfPresent([String].self, forKey: .routedPath) ?? []
    blendDuration = try c.decodeIfPresent(Double.self, forKey: .blendDuration) ?? 0.16
    curve = try c.decodeIfPresent(String.self, forKey: .curve) ?? "easeInOut"
    springImpulse = try c.decodeIfPresent(Double.self, forKey: .springImpulse) ?? 0.28
    preserveMomentum = try c.decodeIfPresent(Bool.self, forKey: .preserveMomentum) ?? true
  }
}

/// Declarative performance recipe bound to an abstract semantic intent inside a form manifest.
public struct PerformanceRecipe: Sendable, Codable, Equatable {
  public let intentId: String
  public let channels: [PerformanceChannel]
  public let visualAsset: String?
  public let frameAssets: [String]?
  /// Single multi-frame Animated WebP clip path (e.g. `"clips/walk_normal.webp"`).
  public let clipAsset: String?
  /// Ordered chain of multi-frame Animated WebP clips played seamlessly back-to-back with zero duplicate files on disk.
  public let clipAssets: [String]?
  /// Alternate printed regions for a single one-shot clip. Each patch uses the base frame clock.
  public let clipVariantPatches: [String]?
  /// Optional declared total frame count for metadata & manifest validation.
  public let clipFrameCount: Int?
  public let mirrorWithTravel: Bool?
  public let strideWidthRatio: Double?
  public let loopStartIndex: Int?
  public let frameRate: Double?
  public let facing: FacingDirection?
  public let audioKey: String?
  public let dialogueKey: String?
  public let motionProfile: String?
  public let durationSeconds: TimeInterval?
  public let looping: Bool

  /// Unified ordered clip asset paths declared via `clipAssets` or `clipAsset`.
  public var resolvedClipAssets: [String] {
    if let list = clipAssets, !list.isEmpty { return list }
    if let single = clipAsset, !single.isEmpty { return [single] }
    return []
  }

  public var declaredClipAssets: [String] {
    resolvedClipAssets + (clipVariantPatches ?? [])
  }

  public init(
    intentId: String,
    channels: [PerformanceChannel] = [.pose],
    visualAsset: String? = nil,
    frameAssets: [String]? = nil,
    clipAsset: String? = nil,
    clipAssets: [String]? = nil,
    clipVariantPatches: [String]? = nil,
    clipFrameCount: Int? = nil,
    mirrorWithTravel: Bool? = nil,
    strideWidthRatio: Double? = nil,
    loopStartIndex: Int? = nil,
    frameRate: Double? = nil,
    facing: FacingDirection? = nil,
    audioKey: String? = nil,
    dialogueKey: String? = nil,
    motionProfile: String? = nil,
    durationSeconds: TimeInterval? = nil,
    looping: Bool = false
  ) {
    self.intentId = intentId
    self.channels = channels
    self.visualAsset = visualAsset
    self.frameAssets = frameAssets
    self.clipAsset = clipAsset
    self.clipAssets = clipAssets
    self.clipVariantPatches = clipVariantPatches
    self.clipFrameCount = clipFrameCount
    self.mirrorWithTravel = mirrorWithTravel
    self.strideWidthRatio = strideWidthRatio
    self.loopStartIndex = loopStartIndex
    self.frameRate = frameRate
    self.facing = facing
    self.audioKey = audioKey
    self.dialogueKey = dialogueKey
    self.motionProfile = motionProfile
    self.durationSeconds = durationSeconds
    self.looping = looping
  }
}

/// Normalized eye socket geometry on an eyeless sprite (`0..1` image-top-origin coordinates)
/// enabling zero-hardcoding 60fps cursor-tracking pupils & natural blinking.
public struct EyeSocketSpec: Sendable, Codable, Equatable {
  public let irisCX: Double
  public let irisCY: Double
  public let irisRX: Double
  public let irisRY: Double
  public let pupilRX: Double
  public let pupilRY: Double
  public let travelX: Double
  public let travelY: Double

  public init(
    irisCX: Double,
    irisCY: Double,
    irisRX: Double,
    irisRY: Double,
    pupilRX: Double,
    pupilRY: Double,
    travelX: Double,
    travelY: Double
  ) {
    self.irisCX = irisCX
    self.irisCY = irisCY
    self.irisRX = irisRX
    self.irisRY = irisRY
    self.pupilRX = pupilRX
    self.pupilRY = pupilRY
    self.travelX = travelX
    self.travelY = travelY
  }
}

/// Declarative 2.5D live eye-tracking rig declared inside `FormManifest` JSON.
public struct LiveEyeRigSpec: Sendable, Codable, Equatable {
  public let eyelessAsset: String
  public let sockets: [EyeSocketSpec]

  public init(eyelessAsset: String, sockets: [EyeSocketSpec]) {
    self.eyelessAsset = eyelessAsset
    self.sockets = sockets
  }
}

/// Declarative living-base idle rig (`Route A · Step 1`):
/// Pairs pixel-locked sculpted clay emotion plates, a sculpted closed-eyelid blink plate,
/// and pure-GPU live eye-tracking sockets so resting states stay alive at <= 2% CPU without
/// mechanical repeating wink loops.
public struct LivingIdleRigSpec: Sendable, Codable, Equatable {
  public let targetIntentId: String
  public let blinkAsset: String
  public let emotionAssets: [String: String]
  public let eyelessEmotionAssets: [String: String]
  public let emotionSockets: [String: [EyeSocketSpec]]
  public let sockets: [EyeSocketSpec]
  public let breathPeriodSeconds: Double
  public let breathAmplitude: Double
  public let breathSquashRatio: Double
  public let maxLeanDegrees: Double
  public let blinkMinIntervalSeconds: Double
  public let blinkMaxIntervalSeconds: Double
  public let blinkHoldSeconds: Double
  public let doubleBlinkChance: Double

  public init(
    targetIntentId: String = "idle.front",
    blinkAsset: String,
    emotionAssets: [String: String],
    eyelessEmotionAssets: [String: String] = [:],
    emotionSockets: [String: [EyeSocketSpec]] = [:],
    sockets: [EyeSocketSpec] = [],
    breathPeriodSeconds: Double = 3.5,
    breathAmplitude: Double = 0.017,
    breathSquashRatio: Double = 0.55,
    maxLeanDegrees: Double = 1.4,
    blinkMinIntervalSeconds: Double = 2.8,
    blinkMaxIntervalSeconds: Double = 6.2,
    blinkHoldSeconds: Double = 0.13,
    doubleBlinkChance: Double = 0.20
  ) {
    self.targetIntentId = targetIntentId
    self.blinkAsset = blinkAsset
    self.emotionAssets = emotionAssets
    self.eyelessEmotionAssets = eyelessEmotionAssets
    self.emotionSockets = emotionSockets
    self.sockets = sockets
    self.breathPeriodSeconds = max(1.2, min(10.0, breathPeriodSeconds))
    self.breathAmplitude = max(0.0, min(0.06, breathAmplitude))
    self.breathSquashRatio = max(0.0, min(1.0, breathSquashRatio))
    self.maxLeanDegrees = max(0.0, min(6.0, maxLeanDegrees))
    self.blinkMinIntervalSeconds = max(0.8, blinkMinIntervalSeconds)
    self.blinkMaxIntervalSeconds = max(self.blinkMinIntervalSeconds, blinkMaxIntervalSeconds)
    self.blinkHoldSeconds = max(0.06, min(0.35, blinkHoldSeconds))
    self.doubleBlinkChance = max(0.0, min(1.0, doubleBlinkChance))
  }

  private enum CodingKeys: String, CodingKey {
    case targetIntentId, blinkAsset, emotionAssets, eyelessEmotionAssets, emotionSockets, sockets
    case breathPeriodSeconds, breathAmplitude, breathSquashRatio, maxLeanDegrees
    case blinkMinIntervalSeconds, blinkMaxIntervalSeconds, blinkHoldSeconds, doubleBlinkChance
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    targetIntentId = try c.decodeIfPresent(String.self, forKey: .targetIntentId) ?? "idle.front"
    blinkAsset = try c.decode(String.self, forKey: .blinkAsset)
    emotionAssets = try c.decodeIfPresent([String: String].self, forKey: .emotionAssets) ?? [:]
    eyelessEmotionAssets = try c.decodeIfPresent([String: String].self, forKey: .eyelessEmotionAssets) ?? [:]
    emotionSockets = try c.decodeIfPresent([String: [EyeSocketSpec]].self, forKey: .emotionSockets) ?? [:]
    sockets = try c.decodeIfPresent([EyeSocketSpec].self, forKey: .sockets) ?? []
    breathPeriodSeconds = max(1.2, min(10.0, try c.decodeIfPresent(Double.self, forKey: .breathPeriodSeconds) ?? 3.5))
    breathAmplitude = max(0.0, min(0.06, try c.decodeIfPresent(Double.self, forKey: .breathAmplitude) ?? 0.017))
    breathSquashRatio = max(0.0, min(1.0, try c.decodeIfPresent(Double.self, forKey: .breathSquashRatio) ?? 0.55))
    maxLeanDegrees = max(0.0, min(6.0, try c.decodeIfPresent(Double.self, forKey: .maxLeanDegrees) ?? 1.4))
    let minBlink = max(0.8, try c.decodeIfPresent(Double.self, forKey: .blinkMinIntervalSeconds) ?? 2.8)
    blinkMinIntervalSeconds = minBlink
    blinkMaxIntervalSeconds = max(minBlink, try c.decodeIfPresent(Double.self, forKey: .blinkMaxIntervalSeconds) ?? 6.2)
    blinkHoldSeconds = max(0.06, min(0.35, try c.decodeIfPresent(Double.self, forKey: .blinkHoldSeconds) ?? 0.13))
    doubleBlinkChance = max(0.0, min(1.0, try c.decodeIfPresent(Double.self, forKey: .doubleBlinkChance) ?? 0.20))
  }

  /// Resolves the best base sprite asset for an emotion key, preferring its eyeless sclera plate
  /// when live GPU pupils are available for that emotion.
  public func resolvedPlateAsset(forEmotion emotion: String, preferEyeless: Bool) -> (asset: String, usesLivePupils: Bool, sockets: [EyeSocketSpec]) {
    let key = emotion.isEmpty ? "calm" : emotion
    if preferEyeless, let eyeless = eyelessEmotionAssets[key], !eyeless.isEmpty {
      let resolvedSockets = emotionSockets[key] ?? sockets
      if !resolvedSockets.isEmpty {
        return (eyeless, true, resolvedSockets)
      }
    }
    if let plate = emotionAssets[key], !plate.isEmpty {
      return (plate, false, [])
    }
    if preferEyeless, let calmEyeless = eyelessEmotionAssets["calm"], !calmEyeless.isEmpty, !sockets.isEmpty {
      return (calmEyeless, true, sockets)
    }
    let fallback = emotionAssets["calm"] ?? blinkAsset
    return (fallback, false, [])
  }

  public func allAssetPaths() -> [String] {
    var paths: [String] = [blinkAsset]
    paths.append(contentsOf: emotionAssets.values)
    paths.append(contentsOf: eyelessEmotionAssets.values)
    return paths
  }
}

/// Optional custom cursor override declared in `FormManifest.visualOverrides`.
/// `hotSpotX/Y` are normalized `0..1` coordinates from top-left (`0.5, 0.5` = center).
public struct CustomCursorSpec: Sendable, Codable, Equatable {
  public let asset: String
  public let hotSpotX: Double
  public let hotSpotY: Double
  public let pointSize: Double

  public init(
    asset: String,
    hotSpotX: Double = 0.5,
    hotSpotY: Double = 0.5,
    pointSize: Double = 24.0
  ) {
    self.asset = asset
    self.hotSpotX = max(0, min(1, hotSpotX))
    self.hotSpotY = max(0, min(1, hotSpotY))
    self.pointSize = max(12, min(48, pointSize))
  }

  private enum CodingKeys: String, CodingKey {
    case asset, hotSpotX, hotSpotY, pointSize
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    asset = try c.decode(String.self, forKey: .asset)
    hotSpotX = max(0, min(1, try c.decodeIfPresent(Double.self, forKey: .hotSpotX) ?? 0.5))
    hotSpotY = max(0, min(1, try c.decodeIfPresent(Double.self, forKey: .hotSpotY) ?? 0.5))
    pointSize = max(12, min(48, try c.decodeIfPresent(Double.self, forKey: .pointSize) ?? 24.0))
  }
}

/// Optional 3D rig descriptor allowing `SceneKitPetView` (or future RealityKit backends)
/// to load external `.usdz`/`.scn` models and bind wearables directly to 3D skeleton bone nodes
/// by name. A form without a model has no geometry on a 3D stage.
public struct Model3DRigSpec: Sendable, Codable, Equatable {
  public let modelAsset: String?
  public let boneSlots: [String: String]
  public let scale: Double

  public init(
    modelAsset: String? = nil,
    boneSlots: [String: String] = ["head_top": "slot_head_top", "eyes": "slot_eyes"],
    scale: Double = 1.0
  ) {
    self.modelAsset = modelAsset
    self.boneSlots = boneSlots
    self.scale = max(0.1, min(5.0, scale))
  }

  private enum CodingKeys: String, CodingKey {
    case modelAsset, boneSlots, scale
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    modelAsset = try c.decodeIfPresent(String.self, forKey: .modelAsset)
    boneSlots = try c.decodeIfPresent([String: String].self, forKey: .boneSlots) ?? ["head_top": "slot_head_top", "eyes": "slot_eyes"]
    scale = max(0.1, min(5.0, try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0))
  }
}

/// Optional visual/VFX override slots allowing external/Track-B asset packs to customize
/// hover/grab cursors and energy spit droplet sprites without modifying Swift code.
public struct FormVisualOverrides: Sendable, Codable, Equatable {
  public let touchCursor: CustomCursorSpec?
  public let grabCursor: CustomCursorSpec?
  public let energyDropletAsset: String?

  public init(
    touchCursor: CustomCursorSpec? = nil,
    grabCursor: CustomCursorSpec? = nil,
    energyDropletAsset: String? = nil
  ) {
    self.touchCursor = touchCursor
    self.grabCursor = grabCursor
    self.energyDropletAsset = energyDropletAsset
  }
}

/// Fully data-driven form descriptor supporting arbitrary forms, capability declarations,
/// attachment slots, declarative pose transitions, live eye rigs, visual overrides, and fallback resolution.
public struct FormManifest: Sendable, Codable, Equatable {
  public var outfitId: String?
  public var outfitName: String?
  public var defaultOutfitId: String?
  public var outfits: [String: FormManifest] = [:]
  public let formId: String
  public let displayName: String
  public let capabilities: Set<String>
  public let defaultIntentId: String
  public let attachmentSlots: [String: AttachmentSlotSpec]
  /// Optional explicit set of slot IDs this form can equip (e.g. `["head_top", "halo", "eyes"]`).
  /// When empty, defaults to `Set(attachmentSlots.keys)`.
  public let supportedSlots: Set<String>
  /// Per-sprite-asset attachment slot geometry overrides (keyed by sprite filename such as `"body_zen.png"`),
  /// guaranteeing accurate alignment & visibility across poses with different aspect ratios or facing angles.
  public let assetSlotOverrides: [String: [String: AttachmentSlotSpec]]
  /// Per-sprite anatomical landmark rigs (eye pair, crown & headWidth, neck & bodyWidth, hiddenSlots).
  /// When non-empty, `ManifestValidator` enforces 100% coverage over every sprite referenced by this form!
  public let poseRigs: [String: PoseRigSpec]
  public let liveEyes: LiveEyeRigSpec?
  public let livingIdle: LivingIdleRigSpec?
  public let model3D: Model3DRigSpec?
  public let visualOverrides: FormVisualOverrides?
  public let intents: [String: PerformanceRecipe]
  public let transitions: [PoseTransitionSpec]
  public let fallbackIntents: [String: String]
  public let physicsParams: [String: Double]

  public init(
    formId: String,
    displayName: String,
    capabilities: Set<String> = [],
    defaultIntentId: String = "idle.base",
    attachmentSlots: [String: AttachmentSlotSpec] = [:],
    supportedSlots: Set<String> = [],
    assetSlotOverrides: [String: [String: AttachmentSlotSpec]] = [:],
    poseRigs: [String: PoseRigSpec] = [:],
    liveEyes: LiveEyeRigSpec? = nil,
    livingIdle: LivingIdleRigSpec? = nil,
    model3D: Model3DRigSpec? = nil,
    visualOverrides: FormVisualOverrides? = nil,
    intents: [String: PerformanceRecipe] = [:],
    transitions: [PoseTransitionSpec] = [],
    fallbackIntents: [String: String] = [:],
    physicsParams: [String: Double] = [:]
  ) {
    self.formId = formId
    self.displayName = displayName
    self.capabilities = capabilities
    self.defaultIntentId = defaultIntentId
    self.attachmentSlots = attachmentSlots
    self.supportedSlots = supportedSlots
    self.assetSlotOverrides = assetSlotOverrides
    self.poseRigs = poseRigs
    self.liveEyes = liveEyes
    self.livingIdle = livingIdle
    self.model3D = model3D
    self.visualOverrides = visualOverrides
    self.intents = intents
    self.transitions = transitions
    self.fallbackIntents = fallbackIntents
    self.physicsParams = physicsParams
  }

  /// Resolves the effective attachment slot map for a specific rendered sprite filename.
  public func resolvedAttachmentSlots(forAsset assetName: String) -> [String: AttachmentSlotSpec] {
    let baseName = (assetName as NSString).lastPathComponent
    guard let overrides = assetSlotOverrides[assetName] ?? assetSlotOverrides[baseName] else {
      return attachmentSlots
    }
    var merged = attachmentSlots
    for (slotId, spec) in overrides {
      merged[slotId] = spec
    }
    return merged
  }

  /// Resolves the effective anatomical `PoseRigSpec` for a sprite filename, following `inheritFrom` safely.
  public func resolvedPoseRig(forAsset assetName: String) -> PoseRigSpec? {
    let baseName = (assetName as NSString).lastPathComponent
    guard var cur = poseRigs[assetName] ?? poseRigs[baseName] else { return nil }
    var chain: [PoseRigSpec] = [cur]
    var visited: Set<String> = [assetName, baseName]
    while let parentKey = cur.inheritFrom {
      let parentBase = (parentKey as NSString).lastPathComponent
      guard !visited.contains(parentKey), !visited.contains(parentBase),
            let parent = poseRigs[parentKey] ?? poseRigs[parentBase] else {
        break
      }
      visited.insert(parentKey)
      visited.insert(parentBase)
      chain.append(parent)
      cur = parent
    }
    // Fold from ancestor -> child so child fields override ancestor fields cleanly
    var leftEye: NormalizedPoint2D?
    var rightEye: NormalizedPoint2D?
    var headTop: NormalizedPoint2D?
    var headWidth: Double?
    var headTiltDeg: Double?
    var neck: NormalizedPoint2D?
    var bodyWidth: Double?
    var torso: NormalizedPoint2D?
    var torsoHeight: Double?
    var torsoTiltDeg: Double?
    var clipMinX: Double?
    var clipMaxX: Double?
    var scaleFactor: Double?
    var baselineY: Double?
    var hidden: Set<String> = []
    for node in chain.reversed() {
      if let v = node.leftEye { leftEye = v }
      if let v = node.rightEye { rightEye = v }
      if let v = node.headTop { headTop = v }
      if let v = node.headWidth { headWidth = v }
      if let v = node.headTiltDeg { headTiltDeg = v }
      if let v = node.neck { neck = v }
      if let v = node.bodyWidth { bodyWidth = v }
      if let v = node.torso { torso = v }
      if let v = node.torsoHeight { torsoHeight = v }
      if let v = node.torsoTiltDeg { torsoTiltDeg = v }
      if let v = node.clipMinX { clipMinX = v }
      if let v = node.clipMaxX { clipMaxX = v }
      if let v = node.scaleFactor { scaleFactor = v }
      if let v = node.baselineY { baselineY = v }
      hidden.formUnion(node.hiddenSlots)
    }
    return PoseRigSpec(
      inheritFrom: nil,
      leftEye: leftEye,
      rightEye: rightEye,
      headTop: headTop,
      headWidth: headWidth,
      headTiltDeg: headTiltDeg,
      neck: neck,
      bodyWidth: bodyWidth,
      torso: torso,
      torsoHeight: torsoHeight,
      torsoTiltDeg: torsoTiltDeg,
      clipMinX: clipMinX,
      clipMaxX: clipMaxX,
      scaleFactor: scaleFactor,
      baselineY: baselineY,
      hiddenSlots: Array(hidden).sorted()
    )
  }

  /// Returns every unique visual sprite PNG referenced across all intents, transitions, liveEyes, and livingIdle.
  public func allReferencedVisualAssets() -> Set<String> {
    var set: Set<String> = []
    if let ea = liveEyes?.eyelessAsset, !ea.isEmpty {
      set.insert((ea as NSString).lastPathComponent)
    }
    if let li = livingIdle {
      for p in li.allAssetPaths() where !p.isEmpty {
        set.insert((p as NSString).lastPathComponent)
      }
    }
    for recipe in intents.values {
      if let va = recipe.visualAsset, !va.isEmpty {
        set.insert((va as NSString).lastPathComponent)
      }
      for fr in recipe.frameAssets ?? [] where !fr.isEmpty {
        set.insert((fr as NSString).lastPathComponent)
      }
      for clip in recipe.declaredClipAssets where !clip.isEmpty {
        set.insert((clip as NSString).lastPathComponent)
      }
    }
    for tr in transitions {
      for fr in tr.viaFrames where !fr.isEmpty {
        set.insert((fr as NSString).lastPathComponent)
      }
      for seg in tr.segments {
        for fr in seg.frames where !fr.isEmpty {
          set.insert((fr as NSString).lastPathComponent)
        }
        if let clip = seg.clipAsset, !clip.isEmpty {
          set.insert((clip as NSString).lastPathComponent)
        }
      }
    }
    return set
  }

  private enum CodingKeys: String, CodingKey {
    case outfits, outfitId, outfitName, defaultOutfitId, formId, displayName, capabilities, defaultIntentId, attachmentSlots, supportedSlots, assetSlotOverrides, poseRigs, liveEyes, livingIdle, model3D, visualOverrides, intents, transitions, fallbackIntents, physicsParams
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    outfitId = try c.decodeIfPresent(String.self, forKey: .outfitId)
    outfits = try c.decodeIfPresent([String: FormManifest].self, forKey: .outfits) ?? [:]
    outfitName = try c.decodeIfPresent(String.self, forKey: .outfitName)
    defaultOutfitId = try c.decodeIfPresent(String.self, forKey: .defaultOutfitId)
    formId = try c.decode(String.self, forKey: .formId)
    displayName = try c.decode(String.self, forKey: .displayName)
    capabilities = try c.decodeIfPresent(Set<String>.self, forKey: .capabilities) ?? []
    defaultIntentId = try c.decodeIfPresent(String.self, forKey: .defaultIntentId) ?? "idle.base"
    attachmentSlots = try c.decodeIfPresent([String: AttachmentSlotSpec].self, forKey: .attachmentSlots) ?? [:]
    supportedSlots = try c.decodeIfPresent(Set<String>.self, forKey: .supportedSlots) ?? []
    assetSlotOverrides = try c.decodeIfPresent([String: [String: AttachmentSlotSpec]].self, forKey: .assetSlotOverrides) ?? [:]
    poseRigs = try c.decodeIfPresent([String: PoseRigSpec].self, forKey: .poseRigs) ?? [:]
    liveEyes = try c.decodeIfPresent(LiveEyeRigSpec.self, forKey: .liveEyes)
    livingIdle = try c.decodeIfPresent(LivingIdleRigSpec.self, forKey: .livingIdle)
    model3D = try c.decodeIfPresent(Model3DRigSpec.self, forKey: .model3D)
    visualOverrides = try c.decodeIfPresent(FormVisualOverrides.self, forKey: .visualOverrides)
    intents = try c.decodeIfPresent([String: PerformanceRecipe].self, forKey: .intents) ?? [:]
    transitions = try c.decodeIfPresent([PoseTransitionSpec].self, forKey: .transitions) ?? []
    fallbackIntents = try c.decodeIfPresent([String: String].self, forKey: .fallbackIntents) ?? [:]
    physicsParams = try c.decodeIfPresent([String: Double].self, forKey: .physicsParams) ?? [:]
  }
}

public struct DialogueEntry: Sendable, Codable, Equatable {
  public let text: String
  public let weight: Double

  public init(text: String, weight: Double = 1.0) {
    self.text = text
    self.weight = max(0.01, weight)
  }
}

public struct CharacterPackManifest: Sendable, Codable, Equatable {
  public static let supportedSchemaVersion = 1

  public let schemaVersion: Int
  public let packId: String
  public let displayName: String
  public let forms: [String: FormManifest]
  public let attachments: [String: AttachmentItemSpec]
  public let themes: [String: UIThemeManifest]
  public let dialogue: [String: [DialogueEntry]]
  public let audioFiles: [String: String]
  public let progression: ProgressionGraph?
  public let defaultPolicy: PolicyConfig?

  public init(
    schemaVersion: Int = CharacterPackManifest.supportedSchemaVersion,
    packId: String,
    displayName: String,
    forms: [String: FormManifest] = [:],
    attachments: [String: AttachmentItemSpec] = [:],
    themes: [String: UIThemeManifest] = [:],
    dialogue: [String: [DialogueEntry]] = [:],
    audioFiles: [String: String] = [:],
    progression: ProgressionGraph? = nil,
    defaultPolicy: PolicyConfig? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.packId = packId
    self.displayName = displayName
    self.forms = forms
    self.attachments = attachments
    self.themes = themes
    self.dialogue = dialogue
    self.audioFiles = audioFiles
    self.progression = progression
    self.defaultPolicy = defaultPolicy
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion, packId, displayName, forms, attachments, themes, dialogue, audioFiles, progression, defaultPolicy
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
    packId = try c.decode(String.self, forKey: .packId)
    displayName = try c.decode(String.self, forKey: .displayName)
    forms = try c.decodeIfPresent([String: FormManifest].self, forKey: .forms) ?? [:]
    attachments = try c.decodeIfPresent([String: AttachmentItemSpec].self, forKey: .attachments) ?? [:]
    themes = try c.decodeIfPresent([String: UIThemeManifest].self, forKey: .themes) ?? [:]
    dialogue = try c.decodeIfPresent([String: [DialogueEntry]].self, forKey: .dialogue) ?? [:]
    audioFiles = try c.decodeIfPresent([String: String].self, forKey: .audioFiles) ?? [:]
    progression = try c.decodeIfPresent(ProgressionGraph.self, forKey: .progression)
    defaultPolicy = try c.decodeIfPresent(PolicyConfig.self, forKey: .defaultPolicy)
  }
}

public struct ResolvedPerformance: Sendable, Equatable {
  public let actorId: String
  public let formId: String
  public let requestedIntent: String
  public let resolvedIntent: String
  public let didFallback: Bool
  public let recipe: PerformanceRecipe
  public let resolvedText: String?
  public let resolvedAudioURL: URL?
  public let audioAllowed: Bool
  public let assetBaseDirectories: [URL]

  public init(
    actorId: String,
    formId: String,
    requestedIntent: String,
    resolvedIntent: String,
    didFallback: Bool,
    recipe: PerformanceRecipe,
    resolvedText: String?,
    resolvedAudioURL: URL?,
    audioAllowed: Bool,
    assetBaseDirectories: [URL] = []
  ) {
    self.actorId = actorId
    self.formId = formId
    self.requestedIntent = requestedIntent
    self.resolvedIntent = resolvedIntent
    self.didFallback = didFallback
    self.recipe = recipe
    self.resolvedText = resolvedText
    self.resolvedAudioURL = resolvedAudioURL
    self.audioAllowed = audioAllowed
    self.assetBaseDirectories = assetBaseDirectories
  }
}

public enum ValidationSeverity: String, Sendable, Codable, Equatable {
  case warning
  case error
}

public struct ManifestValidationIssue: Sendable, Codable, Equatable {
  public let severity: ValidationSeverity
  public let packId: String
  public let code: String
  public let message: String

  public init(severity: ValidationSeverity, packId: String, code: String, message: String) {
    self.severity = severity
    self.packId = packId
    self.code = code
    self.message = message
  }
}
