import QuartzCore
import Cocoa
import ImageIO
import os
import PetCore

/// Owns overlay and particle layers. Body effects commit with a sprite, while timed effects retire with their lift.
@MainActor
final class PetOverlayRenderer {
  private unowned let stageView: LayeredPetView

  init(stageView: LayeredPetView) { self.stageView = stageView }

  var priorityFrame: Int? { overlaySpec?.priorityFrame }

  func bind(_ effect: AnimatedOverlayEffectSpec?, baseDirectories: [URL]) {
    overlaySpec = effect
    overlayClip = effect.flatMap {
      stageView.playback.resolveAnimatedClip(named: $0.assetURI, baseDirectories: baseDirectories)
    }
  }

  func updateMouthPosition(_ point: CorePoint?) { mouthPosition = point }

  func presentBodyOverlay(_ overlay: (AnimatedOverlayEffectSpec, Int, CGImage)?) {
    guard shakeToken == nil else { return }
    guard let (spec, index, pixels) = overlay, spec == overlaySpec, let clip = overlayClip else {
      clearAnimatedOverlay()
      return
    }
    displayOverlay(spec, clip: clip, frame: index, image: pixels)
  }

  func hideDizzyLayers() {
    gpuDizzyStarBackLayer.isHidden = true
    gpuDizzyStarFrontLayer.isHidden = true
  }

  func attachBehindSprite() {
    hideDizzyLayers()
    stageView.layer?.addSublayer(gpuDizzyStarBackLayer)
  }

  func attachInFrontOfSprite() {
    stageView.layer?.addSublayer(gpuDizzyStarFrontLayer)
  }

  func hideParticles() {
    gpuSleepZzzLayer.isHidden = true
    gpuSparkLayer.isHidden = true
  }

  func hideMoodLayers() {
    hideDizzyLayers()
    gpuThinkingBeadLayer.isHidden = true
    hideParticles()
  }

  func clearSleepParticles() {
    sleepZzzParticles.removeAll()
    sleepZzzSpawnAccum = 0.0
  }

  func resetParticles() {
    clearGPURubWarmupSignifiers()
    sparkParticles.removeAll()
    clearSleepParticles()
  }

  func syncRubMotes() {
    // 2.9 Pure-GPU warm-amber rub warmup motes (quadratic fade-out, zero trig!)
    for mote in gpuRubMotes {
      let u = max(0.0, min(1.0, mote.age / max(0.001, mote.lifetime)))
      let alpha = Float(max(0.0, 1.0 - u * u))
      let s = CGFloat(1.0 - 0.32 * u)
      mote.layer.position = CGPoint(x: mote.x, y: mote.y)
      mote.layer.opacity = alpha
      mote.layer.transform = CATransform3DMakeScale(s, s, 1.0)
    }
  }

  func drawParticles(in ctx: CGContext) {
    // 2.5 Sandbox celebration confetti sparks & floating sleep Zzz
    if !sparkParticles.isEmpty || !sleepZzzParticles.isEmpty {
      ctx.saveGState()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      for p in sparkParticles {
        let u = CGFloat(min(1.0, max(0.0, p.life / max(0.01, p.maxLife))))
        let alpha = max(0.0, 1.0 - u * u)
        let r = p.radius * (1.0 - u * 0.35)
        ctx.setFillColor(p.color.withAlphaComponent(alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
      }
      if !sleepZzzParticles.isEmpty {
        let zColor = stageView.theme.appearanceMode == .dark
          ? NSColor(calibratedRed: 0.85, green: 0.82, blue: 0.78, alpha: 1.0)
          : NSColor(calibratedRed: 0.48, green: 0.42, blue: 0.34, alpha: 1.0)
        for z in sleepZzzParticles {
          let u = min(1.0, max(0.0, z.life / max(0.01, z.maxLife)))
          let alpha = CGFloat(sin(u * .pi)) * 0.82
          let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: z.fontSize, weight: .bold),
            .foregroundColor: zColor.withAlphaComponent(alpha),
          ]
          NSString(string: "z").draw(at: NSPoint(x: z.x, y: z.y), withAttributes: attrs)
        }
      }
      ctx.restoreGState()
    }
  }

  struct SparkParticle {
    var x: CGFloat
    var y: CGFloat
    var vx: CGFloat
    var vy: CGFloat
    var radius: CGFloat
    var life: TimeInterval
    var maxLife: TimeInterval
    var color: NSColor
  }

  struct SleepZzzParticle {
    var x: CGFloat
    var y: CGFloat
    var life: TimeInterval
    var maxLife: TimeInterval
    var fontSize: CGFloat
  }

  // Pure-GPU CoreAnimation fast-path layers (zero per-frame CPU rasterization AND zero-flicker GPU dual-layer dissolve!)
  private var hoverRing: CAShapeLayer?
  private var hoverInnerRing: CAShapeLayer?
  private var hoverMotes: [CAShapeLayer] = []
  private let particleLayer = CALayer()
  private let animatedOverlayLayer = CALayer()
  private(set) var activeOverlayClip: AnimatedWebPClip? = nil
  private var activeOverlaySpec: AnimatedOverlayEffectSpec? = nil
  private var overlayFrameIndex: Int = -1
  private(set) var lastOverlayChannel: OverlayEffectChannel?
  var isOverlayActive: Bool { activeOverlayClip != nil }
  private let gpuDizzyStarBackLayer = CALayer()
  private let gpuDizzyStarFrontLayer = CALayer()
  private var gpuDizzyStarNodes: [CALayer] = []
  private var dizzyStarPhase: Double = 0.0
  private var dizzyStarSmoothedCrownX: CGFloat = 0.50
  private var dizzyStarSmoothedCrownY: CGFloat = 0.34
  private var hasDizzyStarCrownSeed: Bool = false
  private let gpuThinkingBeadLayer = CALayer()
  private var gpuThinkingBeadNodes: [CALayer] = []
  private let gpuSleepZzzLayer = CALayer()
  private var gpuSleepZzzNodes: [CATextLayer] = []
  private let gpuSparkLayer = CALayer()
  private var gpuSparkNodes: [CALayer] = []
  private static let thinkingClayBeadCGImage: CGImage? = PetOverlayRenderer.makeThinkingClayBeadTexture()

  // Pure-GPU hover-rub warmup signifier (1st reversal micro-lean + cozy eyelid squint + warm clay motes, zero trig!)
  struct GPURubMote {
    let layer: CALayer
    var x: CGFloat
    var y: CGFloat
    var vx: CGFloat
    var vy: CGFloat
    var age: TimeInterval
    let lifetime: TimeInterval
    let size: CGFloat
  }
  var rubWarmupLeanRad: CGFloat = 0.0
  var rubWarmupLidDroop: CGFloat = 0.0
  private(set) var gpuRubMotes: [GPURubMote] = []

  var activeRubWarmupIntensityForTesting: CGFloat {
    max(abs(rubWarmupLeanRad), rubWarmupLidDroop)
  }

  var activeRubWarmupMoteCountForTesting: Int {
    gpuRubMotes.count
  }

  func spawnGPURubWarmupMotes(near localPoint: NSPoint) {
    guard let root = stageView.layer else { return }
    let scaleFactor = NSScreen.main?.backingScaleFactor ?? 2.0
    let clampedX = min(max(stageView.bounds.minX + 26, localPoint.x), stageView.bounds.maxX - 26)
    let clampedY = min(max(stageView.bounds.minY + 36, localPoint.y + 8), stageView.bounds.maxY - 20)
    let specs: [(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, size: CGFloat, life: TimeInterval)] = [
      (-8.0, 4.0, -10.0, 26.0, 5.0, 0.48),
      (9.0, 8.0, 11.0, 31.0, 3.8, 0.42),
    ]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for spec in specs {
      if gpuRubMotes.count >= 6 {
        let oldest = gpuRubMotes.removeFirst()
        oldest.layer.removeFromSuperlayer()
      }
      let dot = CALayer()
      dot.contentsScale = scaleFactor
      dot.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
      dot.cornerRadius = spec.size * 0.5
      dot.backgroundColor = NSColor(calibratedRed: 0.99, green: 0.84, blue: 0.42, alpha: 0.92).cgColor
      dot.shadowColor = NSColor(calibratedRed: 0.96, green: 0.72, blue: 0.22, alpha: 0.85).cgColor
      dot.shadowOpacity = 0.75
      dot.shadowRadius = 3.0
      dot.shadowOffset = .zero
      let startX = clampedX + spec.dx
      let startY = clampedY + spec.dy
      dot.position = CGPoint(x: startX, y: startY)
      root.addSublayer(dot)
      gpuRubMotes.append(
        GPURubMote(
          layer: dot,
          x: startX,
          y: startY,
          vx: spec.vx,
          vy: spec.vy,
          age: 0,
          lifetime: spec.life,
          size: spec.size
        )
      )
    }
    CATransaction.commit()
  }

  func clearGPURubWarmupSignifiers() {
    rubWarmupLeanRad = 0.0
    rubWarmupLidDroop = 0.0
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for mote in gpuRubMotes {
      mote.layer.removeFromSuperlayer()
    }
    CATransaction.commit()
    gpuRubMotes.removeAll()
  }
  private(set) var sparkParticles: [SparkParticle] = []
  private(set) var sleepZzzParticles: [SleepZzzParticle] = []
  private var sleepZzzSpawnAccum: TimeInterval = 0.0
  private var overlayClip: AnimatedWebPClip?
  private var mouthPosition: CorePoint?
  private var overlaySpec: AnimatedOverlayEffectSpec?
  var committedOverlayFrame: Int? { overlayFrameIndex >= 0 ? overlayFrameIndex : nil }

  /// Spawns subtle GPU-animated warm-clay dust puffs right under the soles on touchdown (0.28s, zero draw(_:)!).
  func triggerClayLandingDust(intensity: CGFloat = 1.0) {
    guard let hostLayer = self.stageView.layer, stageView.bounds.width > 1, stageView.bounds.height > 1 else { return }
    let scale = max(0.55, min(1.55, intensity))
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    let alphaScale = min(1.3, 0.72 + 0.35 * scale)
    let dustColor: CGColor = (stageView.theme.appearanceMode == .dark)
      ? NSColor(calibratedRed: 0.94, green: 0.90, blue: 0.80, alpha: min(0.48, 0.32 * alphaScale)).cgColor
      : NSColor(calibratedRed: 0.45, green: 0.38, blue: 0.26, alpha: min(0.38, 0.24 * alphaScale)).cgColor

    var specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat)] = [
      (-14, -32 * scale, 8 * scale, 7.2 * scale),
      (14, 32 * scale, 9 * scale, 6.8 * scale),
      (0, -10 * scale, 13 * scale, 5.4 * scale),
    ]
    if scale >= 1.15 {
      specs.append((-8, -42 * scale, 14 * scale, 5.2 * scale))
      specs.append((8, 42 * scale, 15 * scale, 5.0 * scale))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for spec in specs {
      let puff = CAShapeLayer()
      puff.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
      puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
      puff.fillColor = dustColor
      let startPos = CGPoint(x: stageView.bounds.midX + spec.dx0, y: groundY + 2)
      let endPos = CGPoint(x: stageView.bounds.midX + spec.dx1, y: groundY + spec.dy1)
      puff.position = endPos
      puff.opacity = 0.0
      hostLayer.addSublayer(puff)

      let posAnim = CABasicAnimation(keyPath: "position")
      posAnim.fromValue = NSValue(point: startPos)
      posAnim.toValue = NSValue(point: endPos)

      let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
      scaleAnim.fromValue = 0.65
      scaleAnim.toValue = 1.45

      let opAnim = CABasicAnimation(keyPath: "opacity")
      opAnim.fromValue = 1.0
      opAnim.toValue = 0.0

      let group = CAAnimationGroup()
      group.animations = [posAnim, scaleAnim, opAnim]
      group.duration = 0.28
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.fillMode = .forwards
      group.isRemovedOnCompletion = false
      puff.add(group, forKey: "clayDust")

      DispatchQueue.main.asyncAfter(deadline: .now() + 0.31) { [weak puff] in
        puff?.removeFromSuperlayer()
      }
    }
    CATransaction.commit()
  }

  /// Spawns a compact backward push-off dust puff right as the soles leave the floor on parabolic jump takeoff.
  func triggerClayTakeoffDust(horizontalSign: CGFloat, intensity: CGFloat = 0.85) {
    guard let hostLayer = self.stageView.layer, stageView.bounds.width > 1, stageView.bounds.height > 1 else { return }
    let scale = max(0.55, min(1.3, intensity))
    let back: CGFloat = (horizontalSign >= 0) ? -1.0 : 1.0
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    let dustColor: CGColor = (stageView.theme.appearanceMode == .dark)
      ? NSColor(calibratedRed: 0.94, green: 0.90, blue: 0.80, alpha: 0.26).cgColor
      : NSColor(calibratedRed: 0.45, green: 0.38, blue: 0.26, alpha: 0.20).cgColor

    let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat)] = [
      (back * 8, back * 26 * scale, 6 * scale, 6.0 * scale),
      (back * 16, back * 36 * scale, 11 * scale, 4.6 * scale),
    ]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for spec in specs {
      let puff = CAShapeLayer()
      puff.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
      puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
      puff.fillColor = dustColor
      let startPos = CGPoint(x: stageView.bounds.midX + spec.dx0, y: groundY + 2)
      let endPos = CGPoint(x: stageView.bounds.midX + spec.dx1, y: groundY + spec.dy1)
      puff.position = endPos
      puff.opacity = 0.0
      hostLayer.addSublayer(puff)

      let posAnim = CABasicAnimation(keyPath: "position")
      posAnim.fromValue = NSValue(point: startPos)
      posAnim.toValue = NSValue(point: endPos)
      let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
      scaleAnim.fromValue = 0.6
      scaleAnim.toValue = 1.35
      let opAnim = CABasicAnimation(keyPath: "opacity")
      opAnim.fromValue = 0.9
      opAnim.toValue = 0.0

      let group = CAAnimationGroup()
      group.animations = [posAnim, scaleAnim, opAnim]
      group.duration = 0.22
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.fillMode = .forwards
      group.isRemovedOnCompletion = false
      puff.add(group, forKey: "clayTakeoffDust")

      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak puff] in
        puff?.removeFromSuperlayer()
      }
    }
    CATransaction.commit()
  }

  /// Spawns GPU-animated warm-clay feeding particles above Naiwa's head (0.82s self-cleaning, zero draw(_:)!).
  func triggerFeedingParticles(style: LayeredPetView.ClayFeedingParticleStyle) {
    guard let hostLayer = self.stageView.layer, stageView.bounds.width > 1, stageView.bounds.height > 1 else { return }
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    let headY = groundY + canonicalH * 0.78

    switch style {
    case .happyHearts:
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat, delay: TimeInterval)] = [
        (-16, -24, 34, 10, 0.00),
        (14, 22, 42, 12, 0.10),
        (0, 4, 48, 9, 0.20),
      ]
      let fill = (stageView.theme.appearanceMode == .dark)
        ? NSColor(calibratedRed: 0.94, green: 0.76, blue: 0.30, alpha: 0.92).cgColor
        : NSColor(calibratedRed: 0.85, green: 0.56, blue: 0.14, alpha: 0.90).cgColor
      for spec in specs {
        let shape = CAShapeLayer()
        let s = spec.size
        shape.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: s * 0.5, y: s * 0.15))
        p.addCurve(to: CGPoint(x: 0, y: s * 0.65), control1: CGPoint(x: s * 0.12, y: s * 0.35), control2: CGPoint(x: 0, y: s * 0.48))
        p.addArc(center: CGPoint(x: s * 0.25, y: s * 0.65), radius: s * 0.25, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addArc(center: CGPoint(x: s * 0.75, y: s * 0.65), radius: s * 0.25, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addCurve(to: CGPoint(x: s * 0.5, y: s * 0.15), control1: CGPoint(x: s, y: s * 0.48), control2: CGPoint(x: s * 0.88, y: s * 0.35))
        p.closeSubpath()
        shape.path = p
        shape.fillColor = fill
        spawnAnimatedClayParticle(
          shape,
          in: hostLayer,
          from: CGPoint(x: stageView.bounds.midX + spec.dx0, y: headY),
          to: CGPoint(x: stageView.bounds.midX + spec.dx1, y: headY + spec.dy1),
          duration: 0.72,
          delay: spec.delay
        )
      }

    case .spicySteam:
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat, delay: TimeInterval)] = [
        (-22, -40, 38, 12, 0.00),
        (22, 42, 40, 12, 0.05),
        (-10, -24, 52, 9, 0.14),
        (10, 26, 54, 10, 0.18),
      ]
      let fill = NSColor(calibratedRed: 0.87, green: 0.36, blue: 0.26, alpha: 0.78).cgColor
      for spec in specs {
        let shape = CAShapeLayer()
        shape.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
        shape.path = CGPath(ellipseIn: shape.bounds, transform: nil)
        shape.fillColor = fill
        spawnAnimatedClayParticle(
          shape,
          in: hostLayer,
          from: CGPoint(x: stageView.bounds.midX + spec.dx0, y: headY - 6),
          to: CGPoint(x: stageView.bounds.midX + spec.dx1, y: headY + spec.dy1),
          duration: 0.68,
          delay: spec.delay
        )
      }

    case .pickyDrops:
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, size: CGFloat, delay: TimeInterval)] = [
        (20, 30, -14, 7.5, 0.00),
        (26, 36, -20, 5.5, 0.12),
      ]
      let fill = (stageView.theme.appearanceMode == .dark)
        ? NSColor(calibratedRed: 0.72, green: 0.66, blue: 0.56, alpha: 0.72).cgColor
        : NSColor(calibratedRed: 0.52, green: 0.45, blue: 0.35, alpha: 0.65).cgColor
      for spec in specs {
        let shape = CAShapeLayer()
        shape.bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size * 1.35)
        shape.path = CGPath(ellipseIn: shape.bounds, transform: nil)
        shape.fillColor = fill
        spawnAnimatedClayParticle(
          shape,
          in: hostLayer,
          from: CGPoint(x: stageView.bounds.midX + spec.dx0, y: headY + 4),
          to: CGPoint(x: stageView.bounds.midX + spec.dx1, y: headY + spec.dy1),
          duration: 0.58,
          delay: spec.delay
        )
      }
    }
  }

  private func spawnAnimatedClayParticle(
    _ layer: CAShapeLayer,
    in hostLayer: CALayer,
    from startPos: CGPoint,
    to endPos: CGPoint,
    duration: TimeInterval,
    delay: TimeInterval
  ) {
    layer.position = endPos
    layer.opacity = 0.0
    hostLayer.addSublayer(layer)

    let posAnim = CABasicAnimation(keyPath: "position")
    posAnim.fromValue = NSValue(point: startPos)
    posAnim.toValue = NSValue(point: endPos)

    let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
    scaleAnim.fromValue = 0.55
    scaleAnim.toValue = 1.25

    let opAnim = CAKeyframeAnimation(keyPath: "opacity")
    opAnim.values = [0.0, 0.95, 0.75, 0.0]
    opAnim.keyTimes = [0.0, 0.18, 0.68, 1.0]

    let group = CAAnimationGroup()
    group.animations = [posAnim, scaleAnim, opAnim]
    group.duration = duration
    group.beginTime = CACurrentMediaTime() + delay
    group.timingFunction = CAMediaTimingFunction(name: .easeOut)
    group.fillMode = .forwards
    group.isRemovedOnCompletion = false
    layer.add(group, forKey: "clayFeedFX")

    DispatchQueue.main.asyncAfter(deadline: .now() + delay + duration + 0.06) { [weak layer] in
      layer?.removeFromSuperlayer()
    }
  }

  func triggerAttentionRipple(isStrict: Bool) {
    guard let layer = stageView.layer else { return }
    let width = stageView.bounds.width * 0.76
    let height = width * 0.28
    let footprint = stageView.bounds.midY - stageView.bounds.height * stageView.renderedHeightRatio * 0.5 + stageView.baseVerticalOffset
    for delay in isStrict ? [0.0, 0.22] : [0.0] {
      let ring = CAShapeLayer()
      ring.bounds = CGRect(x: 0, y: 0, width: width, height: height)
      ring.position = CGPoint(x: stageView.bounds.midX, y: footprint + height * 0.18)
      ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
      ring.fillColor = nil
      ring.strokeColor = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
      ring.lineWidth = 2.5
      ring.opacity = 0
      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = 0.45
      scale.toValue = 1.18
      let opacity = CABasicAnimation(keyPath: "opacity")
      opacity.fromValue = 0.55
      opacity.toValue = 0
      scale.duration = 0.65
      opacity.duration = 0.65
      let animation = CAAnimationGroup()
      animation.animations = [scale, opacity]
      animation.duration = 0.65
      animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
      animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
      layer.addSublayer(ring)
      ring.add(animation, forKey: "attention.ripple")
      CATransaction.commit()
    }
  }

  private func torsoCenter() -> CGPoint {
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    return CGPoint(x: stageView.bounds.midX, y: groundY + canonicalH * 0.44)
  }

  func mouthCenter() -> CGPoint {
    spritePoint(mouthPosition ?? CorePoint(x: 0.5, y: 1 - 80.0 / 384))
  }

  private func spritePoint(_ point: CorePoint) -> CGPoint {
    guard let placement = stageView.geometry.currentSpriteHitPlacement() else {
      return CGPoint(x: stageView.bounds.midX, y: stageView.bounds.midY + stageView.bounds.height * stageView.renderedHeightRatio * (point.y - 0.5)
        + stageView.baseVerticalOffset)
    }
    let dx = (point.x - placement.anchorPoint.x) * placement.spriteBounds.width * placement.scaleX
    let dy = (point.y - placement.anchorPoint.y) * placement.spriteBounds.height * placement.scaleY
    let c = cos(placement.rotation), s = sin(placement.rotation)
    return CGPoint(x: placement.position.x + dx * c - dy * s, y: placement.position.y + dx * s + dy * c)
  }

  var mouthScreenPoint: CGPoint? {
    guard let window = stageView.window else { return nil }
    return window.convertPoint(toScreen: stageView.convert(mouthCenter(), to: nil))
  }

  func overlayPixels(frame: Int) -> (AnimatedOverlayEffectSpec, PetPlaybackSessionController.PixelRequest)? {
    guard let id = stageView.playback.playbackIdentity, stageView.playback.isCurrent(id), let mode = overlaySpec,
          let index = mode.index(for: id, frame: frame), let clip = overlayClip else { return nil }
    guard (0..<clip.frameCount).contains(index) else { return nil }
    return (mode, stageView.playback.clipPixels(clip, index: index, bucket: max(clip.pixelWidth, clip.pixelHeight)))
  }

  func displayOverlay(_ mode: AnimatedOverlayEffectSpec, clip: AnimatedWebPClip, frame: Int, image: CGImage) {
    activeOverlayClip = clip
    activeOverlaySpec = mode
    lastOverlayChannel = mode.channel
    overlayFrameIndex = frame
    layoutAnimatedOverlay()
    animatedOverlayLayer.contents = image
    animatedOverlayLayer.opacity = mode.opacity
    animatedOverlayLayer.isHidden = false
  }

  // A timed overlay is tied to the current lift, independent of body playback.
  private var timedSpec: AnimatedOverlayEffectSpec?
  private(set) var shakeToken: LiftSessionToken?
  private var shakeSequence: UInt64 = 0
  private var shakeElapsed: TimeInterval = 0
  private var requestedShakeFrame = -1
  private var shakeClip: AnimatedWebPClip?

  func revokePresentation(owner: UUID) {
    if shakeToken?.ownerActivationID == owner { endTimedOverlay() }
    if stageView.playback.playbackIdentity?.ownerActivationID == owner {
      clearBinding()
    }
  }

  func clearBinding() {
    clearAnimatedOverlay()
    overlayClip = nil
    overlaySpec = nil
    mouthPosition = nil
  }

  func beginTimedOverlay(_ spec: AnimatedOverlayEffectSpec, token: LiftSessionToken) {
    guard token.mountGeneration == stageView.playback.mountGeneration, stageView.playback.presentationEnabled,
          stageView.playbackEvents?.isActive(token.ownerActivationID) == true,
          case .timed(let duration) = spec.timing, duration > 0, duration.isFinite,
          let clip = stageView.playback.resolveAnimatedClip(
            named: spec.assetURI, baseDirectories: stageView.playback.activeSegment?.baseDirectories ?? []
          ) else { return }
    endTimedOverlay()
    timedSpec = spec
    shakeToken = token
    shakeClip = clip
    shakeElapsed = 0
    advanceTimedOverlay(by: 0)
    stageView.onPlaybackCadenceChanged?()
  }

  func endTimedOverlay() {
    guard shakeToken != nil else { return }
    shakeSequence &+= 1
    shakeToken = nil
    timedSpec = nil
    shakeClip = nil
    requestedShakeFrame = -1
    clearAnimatedOverlay()
  }

  private func advanceTimedOverlay(by dt: TimeInterval) {
    guard let token = shakeToken, let clip = shakeClip, let spec = timedSpec,
          case .timed(let duration) = spec.timing else { return }
    shakeElapsed += dt
    guard shakeElapsed < duration, token.mountGeneration == stageView.playback.mountGeneration,
          stageView.playbackEvents?.isActive(token.ownerActivationID) == true else { endTimedOverlay(); return }
    let index = min(clip.frameCount - 1, Int(shakeElapsed * Double(clip.frameCount) / duration))
    guard requestedShakeFrame != index else { return }
    requestedShakeFrame = index
    let sequence = shakeSequence
    let work = stageView.playback.clipPixels(clip, index: index, bucket: max(clip.pixelWidth, clip.pixelHeight))
    stageView.frameCache.request(work.key, priority: .current, decode: work.decode) { [weak self] pixels in
      guard let self, shakeToken == token, shakeSequence == sequence, index > overlayFrameIndex,
            token.mountGeneration == stageView.playback.mountGeneration,
            stageView.playbackEvents?.isActive(token.ownerActivationID) == true, let pixels else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      displayOverlay(spec, clip: clip, frame: index, image: pixels)
      CATransaction.commit()
    }
  }

  private func crownCenter() -> CGPoint {
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    return CGPoint(x: stageView.bounds.midX, y: groundY + canonicalH * 0.84)
  }

  private func layoutHalo(_ ring: CAShapeLayer, diameterRatio: CGFloat = 0.65) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let diameter = min(stageView.bounds.width, stageView.bounds.height) * diameterRatio
    ring.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
    ring.position = torsoCenter()
    ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
    ring.strokeColor = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
    CATransaction.commit()
  }

  private func halo(diameterRatio: CGFloat = 0.65, lineWidth: CGFloat = 2.0) -> CAShapeLayer {
    let ring = CAShapeLayer()
    ring.fillColor = nil
    ring.lineWidth = lineWidth
    layoutHalo(ring, diameterRatio: diameterRatio)
    return ring
  }

  // GPU drag-approach posture
  private(set) var approachLeanRad: CGFloat = 0.0
  private var approachTargetLeanRad: CGFloat = 0.0
  private(set) var isDropApproachActive: Bool = false

  var activeApproachLeanForTesting: CGFloat { approachLeanRad }

  func setApproachStance(_ stance: ApproachStanceSpec?) {
    isDropApproachActive = stance != nil
    approachTargetLeanRad = stance?.leanRadians ?? 0
    setDropHoverAura(stance?.showsAura ?? false)
  }
  func setDropHoverAura(_ active: Bool) {
    guard active else {
      hoverRing?.removeFromSuperlayer()
      hoverRing = nil
      hoverInnerRing?.removeFromSuperlayer()
      hoverInnerRing = nil
      for mote in hoverMotes { mote.removeFromSuperlayer() }
      hoverMotes.removeAll()
      return
    }
    guard hoverMotes.isEmpty else { return }

    // Character-coupled anticipation: lock eyes toward dragged card & micro-bounce eagerly
    stageView.nudgeAttentionGaze()
    stageView.triggerJellyImpulse(strength: 0.14)

    // Subtle mouth-anchored golden energy threads curving directly into Naiwa's mouth (ZERO giant chest dashed rings!)
    let mouth = mouthCenter()
    let accent = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
    let radius = min(stageView.bounds.width, stageView.bounds.height) * 0.22
    let angles: [CGFloat] = [-2.45, -1.57, -0.68, 0.35]
    for (i, angle) in angles.enumerated() {
      let start = CGPoint(x: mouth.x + cos(angle) * radius, y: mouth.y + sin(angle) * radius * 0.72)
      let mote = CAShapeLayer()
      let sz: CGFloat = i.isMultiple(of: 2) ? 4.4 : 3.4
      mote.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
      mote.path = CGPath(ellipseIn: mote.bounds, transform: nil)
      mote.fillColor = accent
      mote.position = start
      mote.opacity = 0
      particleLayer.addSublayer(mote)
      hoverMotes.append(mote)

      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: start)
      move.toValue = NSValue(point: mouth)
      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = 1.05
      scale.toValue = 0.28
      let alpha = CAKeyframeAnimation(keyPath: "opacity")
      alpha.values = [0.0, 0.72, 0.45, 0.0]
      alpha.keyTimes = [0.0, 0.25, 0.78, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, scale, alpha]
      g.duration = 0.78
      g.beginTime = CACurrentMediaTime() + Double(i) * 0.19
      g.repeatCount = .infinity
      g.timingFunction = CAMediaTimingFunction(name: .easeIn)
      mote.add(g, forKey: "overlay.hover.mote")
    }
  }

  func emitParticles(_ spec: ProceduralParticleSpec) {
    switch spec {
    case .travelingGlow: emitTravelingGlow()
    case .pulse(let intensity): emitPulse(intensity)
    case .oscillatingMotes(let step): emitOscillatingMotes(step: step)
    case .airRings: emitAirRings()
    case .outwardRipple: emitOutwardRipple()
    case .sparks: emitRadialSparks()
    case .impulse(let strength): stageView.triggerJellyImpulse(strength: strength)
    case .attentionRipple(let emphasized): triggerAttentionRipple(isStrict: emphasized)
    }
  }

  private func emitTravelingGlow() {
    let mouth = mouthCenter()
    let belly = torsoCenter()
    let accent = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor

    let orb = CAShapeLayer()
    let sz: CGFloat = 11.0
    orb.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
    orb.path = CGPath(ellipseIn: orb.bounds, transform: nil)
    orb.fillColor = accent
    orb.shadowColor = accent
    orb.shadowOpacity = 0.85
    orb.shadowRadius = 4.0
    orb.shadowOffset = .zero
    orb.position = belly
    orb.opacity = 0

    let glide = CABasicAnimation(keyPath: "position")
    glide.fromValue = NSValue(point: mouth)
    glide.toValue = NSValue(point: belly)
    let sc = CAKeyframeAnimation(keyPath: "transform.scale")
    sc.values = [0.65, 1.18, 0.88, 1.35]
    sc.keyTimes = [0.0, 0.25, 0.75, 1.0]
    let op = CAKeyframeAnimation(keyPath: "opacity")
    op.values = [0.0, 0.92, 0.85, 0.0]
    op.keyTimes = [0.0, 0.14, 0.78, 1.0]
    let orbGroup = CAAnimationGroup()
    orbGroup.animations = [glide, sc, op]
    orbGroup.duration = 0.44
    orbGroup.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    playParticle(orb, animation: orbGroup)

    // Soft belly arrival bloom right as the energy orb lands in the tummy
    playHalo(scale: (0.45, 0.96), opacity: 0.46, duration: 0.36, timing: .easeOut, delay: 0.28, diameterRatio: 0.34, lineWidth: 1.8)
  }

  private func emitPulse(_ tier: ProceduralParticleSpec.Intensity) {
    let belly = torsoCenter()
    let mouth = mouthCenter()
    let headTop = crownCenter()
    let accent = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
    let isDark = (stageView.theme.appearanceMode == .dark)

    let glow = CAShapeLayer()
    let glowW = min(stageView.bounds.width, stageView.bounds.height) * (tier == .high ? 0.42 : 0.34)
    let glowH = glowW * 0.86
    glow.bounds = CGRect(x: 0, y: 0, width: glowW, height: glowH)
    glow.path = CGPath(ellipseIn: glow.bounds, transform: nil)
    glow.position = belly
    glow.fillColor = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex, alpha: isDark ? 0.26 : 0.22).cgColor
    glow.strokeColor = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex, alpha: 0.52).cgColor
    glow.lineWidth = 1.4
    glow.opacity = 0
    let glowScale = CAKeyframeAnimation(keyPath: "transform.scale")
    glowScale.values = [0.76, 1.08, 0.96, 1.04]
    glowScale.keyTimes = [0.0, 0.35, 0.72, 1.0]
    let glowOp = CAKeyframeAnimation(keyPath: "opacity")
    glowOp.values = [0.0, 0.92, 0.60, 0.0]
    glowOp.keyTimes = [0.0, 0.24, 0.72, 1.0]
    let glowGroup = CAAnimationGroup()
    glowGroup.animations = [glowScale, glowOp]
    glowGroup.duration = 0.76
    glowGroup.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    playParticle(glow, animation: glowGroup)

    switch tier {
    case .low:
      // 3 tiny matte-clay mini lightning sparks floating happily above head
      let specs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, sz: CGFloat, delay: TimeInterval)] = [
        (-16, -24, 28, 9.0, 0.00),
        (14, 22, 34, 10.5, 0.09),
        (0, 3, 40, 8.2, 0.18),
      ]
      for s in specs {
        let bolt = CAShapeLayer()
        bolt.bounds = CGRect(x: 0, y: 0, width: s.sz, height: s.sz)
        let bp = CGMutablePath()
        let w = s.sz
        bp.move(to: CGPoint(x: w * 0.58, y: w * 0.95))
        bp.addLine(to: CGPoint(x: w * 0.20, y: w * 0.44))
        bp.addLine(to: CGPoint(x: w * 0.48, y: w * 0.44))
        bp.addLine(to: CGPoint(x: w * 0.38, y: w * 0.05))
        bp.addLine(to: CGPoint(x: w * 0.80, y: w * 0.56))
        bp.addLine(to: CGPoint(x: w * 0.52, y: w * 0.56))
        bp.closeSubpath()
        bolt.path = bp
        bolt.fillColor = accent
        bolt.position = CGPoint(x: headTop.x + s.dx1, y: headTop.y + s.dy1)
        bolt.opacity = 0
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: headTop.x + s.dx0, y: headTop.y))
        move.toValue = NSValue(point: CGPoint(x: headTop.x + s.dx1, y: headTop.y + s.dy1))
        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 0.55
        sc.toValue = 1.15
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [0.0, 0.94, 0.72, 0.0]
        op.keyTimes = [0.0, 0.20, 0.68, 1.0]
        let g = CAAnimationGroup()
        g.animations = [move, sc, op]
        g.duration = 0.68
        g.beginTime = CACurrentMediaTime() + s.delay
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        playParticle(bolt, animation: g)
      }

    case .medium, .high:
      // Cute matte-clay burp steam puffs drifting softly out from mouth/cheek
      let puffColor = isDark
        ? NSColor(calibratedRed: 0.94, green: 0.92, blue: 0.86, alpha: 0.70).cgColor
        : NSColor(calibratedRed: 0.88, green: 0.82, blue: 0.70, alpha: 0.72).cgColor
      let puffSpecs: [(dx0: CGFloat, dx1: CGFloat, dy1: CGFloat, sz: CGFloat, delay: TimeInterval)] = [
        (8, 26, 22, 9.5, 0.00),
        (14, 34, 34, 12.5, 0.12),
      ]
      for p in puffSpecs {
        let puff = CAShapeLayer()
        puff.bounds = CGRect(x: 0, y: 0, width: p.sz, height: p.sz)
        puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
        puff.fillColor = puffColor
        puff.position = CGPoint(x: mouth.x + p.dx1, y: mouth.y + p.dy1)
        puff.opacity = 0
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: mouth.x + p.dx0, y: mouth.y))
        move.toValue = NSValue(point: CGPoint(x: mouth.x + p.dx1, y: mouth.y + p.dy1))
        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 0.48
        sc.toValue = 1.38
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [0.0, 0.86, 0.56, 0.0]
        op.keyTimes = [0.0, 0.22, 0.66, 1.0]
        let g = CAAnimationGroup()
        g.animations = [move, sc, op]
        g.duration = 0.74
        g.beginTime = CACurrentMediaTime() + p.delay
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        playParticle(puff, animation: g)
      }

      if tier == .high {
        let dropColor = isDark
          ? NSColor(calibratedRed: 0.76, green: 0.84, blue: 0.86, alpha: 0.78).cgColor
          : NSColor(calibratedRed: 0.48, green: 0.60, blue: 0.66, alpha: 0.72).cgColor
        for (idx, dx) in [(0, CGFloat(-22)), (1, CGFloat(-28))] {
          let drop = CAShapeLayer()
          drop.bounds = CGRect(x: 0, y: 0, width: 6.0, height: 8.5)
          drop.path = CGPath(ellipseIn: drop.bounds, transform: nil)
          drop.fillColor = dropColor
          let start = CGPoint(x: headTop.x + dx, y: headTop.y - 4)
          let end = CGPoint(x: start.x - 4, y: start.y - 18)
          drop.position = end
          drop.opacity = 0
          let move = CABasicAnimation(keyPath: "position")
          move.fromValue = NSValue(point: start)
          move.toValue = NSValue(point: end)
          let op = CAKeyframeAnimation(keyPath: "opacity")
          op.values = [0.0, 0.90, 0.62, 0.0]
          op.keyTimes = [0.0, 0.20, 0.70, 1.0]
          let g = CAAnimationGroup()
          g.animations = [move, op]
          g.duration = 0.62
          g.beginTime = CACurrentMediaTime() + Double(idx) * 0.14
          g.timingFunction = CAMediaTimingFunction(name: .easeIn)
          playParticle(drop, animation: g)
        }
      }
    }
  }

  /// Progressive midair shake sloshing FX (3 glowing energy motes sloshing inside belly + temple sweat drops).
  private func emitOscillatingMotes(step: Int) {
    let clamped = max(1, min(2, step))
    stageView.triggerJellyImpulse(strength: clamped == 1 ? 0.22 : 0.34)
    let belly = torsoCenter()
    let headTop = crownCenter()
    let accent = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
    let sloshSpan: CGFloat = (clamped == 1) ? 14.0 : 20.0
    let isDark = (stageView.theme.appearanceMode == .dark)

    // 3 warm energy motes sloshing back-and-forth inside Naiwa's belly contour
    let offsets: [(dy: CGFloat, sz: CGFloat, phase: CGFloat)] = [(-4, 6.2, -1), (3, 5.2, 1), (8, 4.4, -0.7)]
    for o in offsets {
      let mote = CAShapeLayer()
      mote.bounds = CGRect(x: 0, y: 0, width: o.sz, height: o.sz)
      mote.path = CGPath(ellipseIn: mote.bounds, transform: nil)
      mote.fillColor = accent
      mote.position = CGPoint(x: belly.x, y: belly.y + o.dy)
      mote.opacity = 0
      let slosh = CAKeyframeAnimation(keyPath: "position.x")
      slosh.values = [belly.x + o.phase * sloshSpan, belly.x - o.phase * sloshSpan, belly.x + o.phase * sloshSpan * 0.5, belly.x]
      slosh.keyTimes = [0.0, 0.38, 0.74, 1.0]
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.90, 0.72, 0.0]
      op.keyTimes = [0.0, 0.16, 0.72, 1.0]
      let g = CAAnimationGroup()
      g.animations = [slosh, op]
      g.duration = 0.36
      g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      playParticle(mote, animation: g)
    }

    let dropColor = isDark
      ? NSColor(calibratedRed: 0.78, green: 0.86, blue: 0.90, alpha: 0.82).cgColor
      : NSColor(calibratedRed: 0.44, green: 0.58, blue: 0.66, alpha: 0.78).cgColor
    for side: CGFloat in (clamped >= 2 ? [-20, 20] : [-18]) {
      let drop = CAShapeLayer()
      drop.bounds = CGRect(x: 0, y: 0, width: 5.5, height: 8.0)
      drop.path = CGPath(ellipseIn: drop.bounds, transform: nil)
      drop.fillColor = dropColor
      let start = CGPoint(x: headTop.x + side, y: headTop.y - 6)
      let end = CGPoint(x: start.x + (side < 0 ? -10 : 10), y: start.y - 12)
      drop.position = end
      drop.opacity = 0
      let mv = CABasicAnimation(keyPath: "position")
      mv.fromValue = NSValue(point: start)
      mv.toValue = NSValue(point: end)
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.92, 0.0]
      op.keyTimes = [0.0, 0.25, 1.0]
      let g = CAAnimationGroup()
      g.animations = [mv, op]
      g.duration = 0.34
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playParticle(drop, animation: g)
    }
  }

  private func emitAirRings() {
    stageView.triggerJellyImpulse(strength: 0.16)
    let mouth = mouthCenter()
    let isDark = (stageView.theme.appearanceMode == .dark)
    let strokeColor = isDark
      ? NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.92, alpha: 0.76).cgColor
      : NSColor(calibratedRed: 0.76, green: 0.73, blue: 0.68, alpha: 0.78).cgColor
    for (idx, dx) in [(0, CGFloat(-10)), (1, CGFloat(12))] {
      let ring = CAShapeLayer()
      ring.bounds = CGRect(x: 0, y: 0, width: 14, height: 11)
      ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
      ring.fillColor = nil
      ring.strokeColor = strokeColor
      ring.lineWidth = 1.6
      let end = CGPoint(x: mouth.x + dx, y: mouth.y + 24 + CGFloat(idx) * 8)
      ring.position = end
      ring.opacity = 0
      let mv = CABasicAnimation(keyPath: "position")
      mv.fromValue = NSValue(point: mouth)
      mv.toValue = NSValue(point: end)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 0.45
      sc.toValue = 1.48
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.86, 0.48, 0.0]
      op.keyTimes = [0.0, 0.18, 0.68, 1.0]
      let g = CAAnimationGroup()
      g.animations = [mv, sc, op]
      g.duration = 0.56
      g.beginTime = CACurrentMediaTime() + Double(idx) * 0.11
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playParticle(ring, animation: g)
    }
  }

  private func emitOutwardRipple() {
    // Tight mouth-anchored golden pop ring + 4 matte-clay puffs bursting straight out of Naiwa's mouth!
    let mouth = mouthCenter()
    let accent = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
    let pop = CAShapeLayer()
    let popSize = min(stageView.bounds.width, stageView.bounds.height) * 0.24
    pop.bounds = CGRect(x: 0, y: 0, width: popSize, height: popSize)
    pop.path = CGPath(ellipseIn: pop.bounds.insetBy(dx: 2, dy: 2), transform: nil)
    pop.position = mouth
    pop.fillColor = nil
    pop.strokeColor = accent
    pop.lineWidth = 2.0
    pop.opacity = 0
    playParticle(pop, animation: haloAnimation(scale: (0.35, 1.32), alpha: (0.76, 0.0), duration: 0.36, timing: .easeOut))

    let isDark = (stageView.theme.appearanceMode == .dark)
    let puffColor = isDark
      ? NSColor(calibratedRed: 0.95, green: 0.92, blue: 0.84, alpha: 0.78).cgColor
      : NSColor(calibratedRed: 0.92, green: 0.85, blue: 0.72, alpha: 0.80).cgColor
    let vectors: [(dx: CGFloat, dy: CGFloat, sz: CGFloat, delay: TimeInterval)] = [
      (-20, 14, 9.5, 0.00),
      (20, 16, 9.0, 0.02),
      (-10, 26, 7.5, 0.05),
      (10, 24, 8.0, 0.06),
    ]
    for v in vectors {
      let puff = CAShapeLayer()
      puff.bounds = CGRect(x: 0, y: 0, width: v.sz, height: v.sz)
      puff.path = CGPath(ellipseIn: puff.bounds, transform: nil)
      puff.fillColor = puffColor
      let end = CGPoint(x: mouth.x + v.dx, y: mouth.y + v.dy)
      puff.position = end
      puff.opacity = 0
      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: mouth)
      move.toValue = NSValue(point: end)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 0.40
      sc.toValue = 1.38
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.92, 0.50, 0.0]
      op.keyTimes = [0.0, 0.16, 0.65, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, sc, op]
      g.duration = 0.44
      g.beginTime = CACurrentMediaTime() + v.delay
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playParticle(puff, animation: g)
    }
  }

  private func layoutAnimatedOverlay() {
    guard let spec = activeOverlaySpec else { return }
    let position: CGPoint
    switch spec.anchor {
    case .mouth: position = mouthCenter()
    case .torso: position = torsoCenter()
    case .crown: position = crownCenter()
    case .normalized(let point): position = spritePoint(point)
    }
    let side = min(stageView.bounds.width, stageView.bounds.height) * spec.scale
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    animatedOverlayLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    animatedOverlayLayer.position = position
    CATransaction.commit()
  }

  func clearAnimatedOverlay() {
    activeOverlayClip = nil
    activeOverlaySpec = nil
    overlayFrameIndex = -1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    animatedOverlayLayer.isHidden = true
    animatedOverlayLayer.contents = nil
    CATransaction.commit()
  }

  func clearDropEffects(owner: UUID? = nil) {
    isDropApproachActive = false
    approachTargetLeanRad = 0.0
    approachLeanRad = 0.0
    hoverRing?.removeFromSuperlayer()
    hoverRing = nil
    hoverInnerRing?.removeFromSuperlayer()
    hoverInnerRing = nil
    for mote in hoverMotes { mote.removeFromSuperlayer() }
    hoverMotes.removeAll()
    if let owner {
      revokePresentation(owner: owner)
    } else {
      particleLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
      endTimedOverlay()
      clearAnimatedOverlay()
    }
  }

  private func haloAnimation(
    scale: (CGFloat, CGFloat), alpha: (Float, Float), duration: CFTimeInterval, timing: CAMediaTimingFunctionName
  ) -> CAAnimationGroup {
    let size = CABasicAnimation(keyPath: "transform.scale")
    size.fromValue = scale.0
    size.toValue = scale.1
    size.duration = duration
    let opacity = CABasicAnimation(keyPath: "opacity")
    opacity.fromValue = alpha.0
    opacity.toValue = alpha.1
    opacity.duration = duration
    let group = CAAnimationGroup()
    group.animations = [size, opacity]
    group.duration = duration
    group.timingFunction = CAMediaTimingFunction(name: timing)
    return group
  }

  private func playHalo(
    scale: (CGFloat, CGFloat),
    opacity: Float,
    duration: CFTimeInterval,
    timing: CAMediaTimingFunctionName,
    delay: CFTimeInterval = 0,
    diameterRatio: CGFloat = 0.65,
    lineWidth: CGFloat = 2.0
  ) {
    let ring = halo(diameterRatio: diameterRatio, lineWidth: lineWidth)
    ring.opacity = 0
    let group = haloAnimation(scale: scale, alpha: (opacity, 0), duration: duration, timing: timing)
    if delay > 0 {
      group.beginTime = CACurrentMediaTime() + delay
    }
    playParticle(ring, animation: group)
  }

  private func playParticle(_ effect: CALayer, animation: CAAnimation) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    CATransaction.setCompletionBlock { effect.removeFromSuperlayer() }
    particleLayer.addSublayer(effect)
    effect.add(animation, forKey: "overlay.feedback")
    CATransaction.commit()
  }

  func emitRadialSparks() {
    let accent = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex).cgColor
    let secondary = ThemeColorParser.nsColor(hex: stageView.theme.stampMutedHex).cgColor
    let origin = crownCenter()

    // 1. Two miniature warm-clay paper darts soaring outward
    for side in [-1.0, 1.0] {
      let dart = CAShapeLayer()
      dart.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
      let dp = CGMutablePath()
      dp.move(to: CGPoint(x: 1.5, y: 6.5))
      dp.addLine(to: CGPoint(x: 11.5, y: 11.2))
      dp.addLine(to: CGPoint(x: 8.8, y: 1.8))
      dp.addLine(to: CGPoint(x: 6.2, y: 5.5))
      dp.closeSubpath()
      dart.path = dp
      dart.fillColor = ThemeColorParser.nsColor(hex: stageView.theme.accentPrimaryHex, alpha: 0.32).cgColor
      dart.strokeColor = accent
      dart.lineWidth = 1.4
      dart.lineJoin = .round
      let start = CGPoint(x: origin.x + CGFloat(side) * 10, y: origin.y - 4)
      let end = CGPoint(x: origin.x + CGFloat(side) * 44, y: origin.y + 42)
      dart.position = end
      dart.opacity = 0
      dart.transform = CATransform3DMakeRotation(side < 0 ? 0.55 : -0.18, 0, 0, 1)

      let move = CABasicAnimation(keyPath: "position")
      move.fromValue = NSValue(point: start)
      move.toValue = NSValue(point: end)
      let sc = CABasicAnimation(keyPath: "transform.scale")
      sc.fromValue = 0.72
      sc.toValue = 1.15
      let op = CAKeyframeAnimation(keyPath: "opacity")
      op.values = [0.0, 0.96, 0.78, 0.0]
      op.keyTimes = [0.0, 0.16, 0.70, 1.0]
      let g = CAAnimationGroup()
      g.animations = [move, sc, op]
      g.duration = 0.64
      g.timingFunction = CAMediaTimingFunction(name: .easeOut)
      playParticle(dart, animation: g)
    }

    // 2. Ten crisp matte-clay celebration sparks in varied warm tones & sizes
    for index in 0..<10 {
      let direction = CGFloat(index) - 4.5
      let start = CGPoint(x: origin.x + direction * 4.5, y: origin.y - 6)
      let end = CGPoint(
        x: start.x + direction * 11.0,
        y: start.y + 46.0 - abs(direction) * 3.8 + (index.isMultiple(of: 2) ? 8.0 : 0.0)
      )
      let spark = CAShapeLayer()
      let sz: CGFloat = index.isMultiple(of: 2) ? 5.8 : 4.2
      spark.bounds = CGRect(x: 0, y: 0, width: sz, height: sz)
      spark.path = CGPath(ellipseIn: spark.bounds, transform: nil)
      spark.fillColor = index.isMultiple(of: 3) ? secondary : accent
      spark.position = end
      spark.opacity = 0
      let duration = 0.48 + Double(abs(direction)) * 0.032
      let animation = haloAnimation(scale: (1.1, 0.35), alpha: (0.86, 0), duration: duration, timing: .easeOut)
      let motion = CABasicAnimation(keyPath: "position")
      motion.fromValue = NSValue(point: start)
      motion.toValue = NSValue(point: end)
      motion.duration = duration
      animation.animations?.append(motion)
      playParticle(spark, animation: animation)
    }
  }

  /// Emits particles for a presentation that requests a celebration effect.
  func triggerCelebrationSparks() {
    let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
    let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
    let originY = groundY + canonicalH * 0.78
    let gold = NSColor(calibratedRed: 0.957, green: 0.741, blue: 0.212, alpha: 1.0)
    let mint = NSColor(calibratedRed: 0.365, green: 0.722, blue: 0.518, alpha: 1.0)
    for i in 0..<14 {
      let ang = CGFloat.pi * CGFloat.random(in: 0.14...0.86)
      let spd = CGFloat.random(in: 75...165)
      sparkParticles.append(SparkParticle(
        x: stageView.bounds.midX + CGFloat.random(in: -18...18),
        y: originY + CGFloat.random(in: -8...8),
        vx: cos(ang) * spd,
        vy: sin(ang) * spd + 28,
        radius: CGFloat.random(in: 2.6...4.6),
        life: 0,
        maxLife: TimeInterval.random(in: 0.62...0.88),
        color: i.isMultiple(of: 2) ? gold : mint
      ))
    }
    if !stageView.sprites.syncGPULayersIfEligible() {
      stageView.needsDisplay = true
    }
  }

  // MARK: - Pure-GPU 60Hz Dual-Depth 3D Matte-Clay Dizzy Stars (Zero Trig!)

  private enum DizzyStarClipKind {
    case enter
    case loop
    case exit
  }

  private var activeDizzyStarClip: (kind: DizzyStarClipKind, progress: Double)? {
    if let seg = stageView.playback.activeSegment {
      if case .animatedClip(let path, _, _) = seg.source {
        let count = max(1, seg.count)
        let u = max(0.0, min(1.0, Double(stageView.playback.currentFrameIndex) / Double(max(1, count - 1))))
        if path.contains("t_fall_to_dizzy") {
          return (.enter, u)
        }
        if path.contains("crash_dizzy") {
          return (.loop, u)
        }
        if path.contains("t_dizzy_to_idle") {
          return (.exit, u)
        }
      }
    }
    if stageView.playback.displayedIntent == "crash.dizzy" {
      return (.loop, 0.0)
    }
    return nil
  }

  var isDizzyStarVisualActive: Bool {
    activeDizzyStarClip != nil
  }

  /// Pure rational circle parameterization (Weierstrass substitution per quadrant, zero trig!).
  private static func rationalUnitOrbit(_ phase: Double) -> (x: Double, y: Double) {
    let p = phase - floor(phase)
    let q = Int(floor(p * 4.0)) % 4
    let f = p * 4.0 - Double(q)
    let u = f * (0.7854 + f * (0.080 + f * 0.1346))
    let denom = 1.0 + u * u
    let c = (1.0 - u * u) / denom
    let s = (2.0 * u) / denom
    switch q {
    case 0: return (c, s)
    case 1: return (-s, c)
    case 2: return (-c, -s)
    default: return (s, -c)
    }
  }

  /// GPU-measured 17-point crown anchor curves (normalized top-down 0..1 inside 384×384 WebP space).
  private static let dizzyEnterCrownCurve: [(CGFloat, CGFloat)] = [
    (0.491, 0.250), (0.490, 0.268), (0.489, 0.305), (0.489, 0.352), (0.488, 0.391),
    (0.484, 0.359), (0.474, 0.328), (0.456, 0.331), (0.429, 0.339), (0.411, 0.344),
    (0.402, 0.346), (0.403, 0.346), (0.410, 0.346), (0.419, 0.341), (0.426, 0.339),
    (0.431, 0.339), (0.422, 0.336),
  ]
  private static let dizzyLoopCrownCurve: [(CGFloat, CGFloat)] = [
    (0.422, 0.336), (0.435, 0.333), (0.517, 0.328), (0.639, 0.352), (0.693, 0.385),
    (0.712, 0.380), (0.741, 0.378), (0.758, 0.375), (0.701, 0.349), (0.544, 0.302),
    (0.361, 0.294), (0.233, 0.344), (0.212, 0.370), (0.274, 0.359), (0.400, 0.349),
    (0.429, 0.333), (0.422, 0.336),
  ]
  private static let dizzyExitCrownCurve: [(CGFloat, CGFloat)] = [
    (0.422, 0.336), (0.396, 0.346), (0.380, 0.357), (0.415, 0.344), (0.484, 0.331),
    (0.504, 0.333), (0.498, 0.346), (0.494, 0.367), (0.493, 0.380), (0.490, 0.323),
    (0.484, 0.203), (0.483, 0.107), (0.487, 0.096), (0.492, 0.138), (0.494, 0.125),
    (0.495, 0.109), (0.497, 0.109),
  ]

  private static func sampleCrownCurve(_ curve: [(CGFloat, CGFloat)], progress: Double) -> (CGFloat, CGFloat) {
    let clamped = max(0.0, min(1.0, progress))
    let scaled = clamped * Double(curve.count - 1)
    let i0 = min(curve.count - 1, max(0, Int(floor(scaled))))
    let i1 = min(curve.count - 1, i0 + 1)
    let f = CGFloat(scaled - Double(i0))
    let a = curve[i0], b = curve[i1]
    return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f)
  }

  /// Pre-rendered 96×96 sculpted warm matte soft-clay golden-amber 5-point star CGImage (rendered once!).
  private static let dizzyClayStarCGImage: CGImage? = {
    let dim = 96
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
      data: nil,
      width: dim,
      height: dim,
      bitsPerComponent: 8,
      bytesPerRow: dim * 4,
      space: cs,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let cx = CGFloat(dim) * 0.5
    let cy = CGFloat(dim) * 0.5
    let radius = CGFloat(dim) * 0.39
    let starOuter: [(CGFloat, CGFloat)] = [
      (0.000, 1.000), (0.951, 0.309), (0.588, -0.809), (-0.588, -0.809), (-0.951, 0.309)
    ]
    let starInner: [(CGFloat, CGFloat)] = [
      (0.340, 0.468), (0.550, -0.179), (0.000, -0.578), (-0.550, -0.179), (-0.340, 0.468)
    ]

    var pts: [CGPoint] = []
    for i in 0..<5 {
      pts.append(CGPoint(x: cx + starOuter[i].0 * radius, y: cy + starOuter[i].1 * radius))
      pts.append(CGPoint(x: cx + starInner[i].0 * radius, y: cy + starInner[i].1 * radius))
    }
    let path = CGMutablePath()
    let n = pts.count
    for i in 0..<n {
      let prev = pts[(i + n - 1) % n]
      let curr = pts[i]
      let next = pts[(i + 1) % n]
      let m1 = CGPoint(x: prev.x * 0.35 + curr.x * 0.65, y: prev.y * 0.35 + curr.y * 0.65)
      let m2 = CGPoint(x: next.x * 0.35 + curr.x * 0.65, y: next.y * 0.35 + curr.y * 0.65)
      if i == 0 { path.move(to: m1) } else { path.addLine(to: m1) }
      path.addQuadCurve(to: m2, control: curr)
    }
    path.closeSubpath()

    // Soft warm clay drop shadow + plump golden-amber matte fill
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2.5), blur: 5.0, color: CGColor(red: 0.42, green: 0.27, blue: 0.06, alpha: 0.30))
    ctx.addPath(path)
    ctx.setFillColor(red: 0.98, green: 0.80, blue: 0.24, alpha: 1.0)
    ctx.fillPath()
    ctx.restoreGState()

    // Warm matte-clay rim shading
    ctx.addPath(path)
    ctx.setStrokeColor(red: 0.78, green: 0.53, blue: 0.12, alpha: 0.68)
    ctx.setLineWidth(3.2)
    ctx.strokePath()

    // Soft matte-cream upper-left highlight pillow
    let hl = CGRect(x: cx - radius * 0.36, y: cy + radius * 0.04, width: radius * 0.30, height: radius * 0.30)
    ctx.setFillColor(red: 1.0, green: 0.96, blue: 0.80, alpha: 0.72)
    ctx.fillEllipse(in: hl)
    return ctx.makeImage()
  }()

  func syncGPUDizzyStars(
    spriteBounds: CGRect,
    spriteAnchor: CGPoint,
    spritePosition: CGPoint
  ) {
    guard let state = activeDizzyStarClip, !gpuDizzyStarNodes.isEmpty else {
      if !gpuDizzyStarBackLayer.isHidden { gpuDizzyStarBackLayer.isHidden = true }
      if !gpuDizzyStarFrontLayer.isHidden { gpuDizzyStarFrontLayer.isHidden = true }
      return
    }

    let envelopeAlpha: Double
    let popScale: Double
    let curve: [(CGFloat, CGFloat)]
    switch state.kind {
    case .enter:
      curve = Self.dizzyEnterCrownCurve
      // Butt slams down by progress ~0.30 -> stars pop out briskly from 0.26..0.52!
      if state.progress < 0.24 {
        envelopeAlpha = 0.0
        popScale = 0.4
      } else if state.progress < 0.54 {
        let p = (state.progress - 0.24) / 0.30
        envelopeAlpha = min(1.0, p * 1.15)
        popScale = 0.42 + 0.74 * p - 0.16 * p * p
      } else {
        envelopeAlpha = 1.0
        popScale = 1.0
      }
    case .loop:
      curve = Self.dizzyLoopCrownCurve
      envelopeAlpha = 1.0
      popScale = 1.0
    case .exit:
      curve = Self.dizzyExitCrownCurve
      // Stars gracefully expand and vanish as Naiwa shakes its head awake (progress 0.00..0.34)
      if state.progress < 0.34 {
        let p = state.progress / 0.34
        envelopeAlpha = max(0.0, 1.0 - p * p)
        popScale = 1.0 + 0.28 * p
      } else {
        envelopeAlpha = 0.0
        popScale = 1.28
      }
    }

    guard envelopeAlpha > 0.01 else {
      gpuDizzyStarBackLayer.isHidden = true
      gpuDizzyStarFrontLayer.isHidden = true
      return
    }

    gpuDizzyStarBackLayer.isHidden = false
    gpuDizzyStarFrontLayer.isHidden = false
    gpuDizzyStarBackLayer.frame = stageView.bounds
    gpuDizzyStarFrontLayer.frame = stageView.bounds

    let rawCrown = Self.sampleCrownCurve(curve, progress: state.progress)
    if !hasDizzyStarCrownSeed {
      dizzyStarSmoothedCrownX = rawCrown.0
      dizzyStarSmoothedCrownY = rawCrown.1
      hasDizzyStarCrownSeed = true
    } else {
      dizzyStarSmoothedCrownX = dizzyStarSmoothedCrownX * 0.45 + rawCrown.0 * 0.55
      dizzyStarSmoothedCrownY = dizzyStarSmoothedCrownY * 0.45 + rawCrown.1 * 0.55
    }

    let spriteOriginX = spritePosition.x - spriteBounds.width * spriteAnchor.x
    let spriteOriginY = spritePosition.y - spriteBounds.height * spriteAnchor.y
    let haloCX = spriteOriginX + dizzyStarSmoothedCrownX * spriteBounds.width
    let haloCY = spriteOriginY + (1.0 - dizzyStarSmoothedCrownY) * spriteBounds.height + spriteBounds.height * 0.072

    let radX = spriteBounds.width * 0.142 * CGFloat(popScale)
    let radY = spriteBounds.height * 0.036 * CGFloat(popScale)
    let baseSizes: [CGFloat] = [0.098, 0.084, 0.072]

    for k in 0..<gpuDizzyStarNodes.count {
      let node = gpuDizzyStarNodes[k]
      let orbit = Self.rationalUnitOrbit(dizzyStarPhase + Double(k) / Double(gpuDizzyStarNodes.count))
      // Slight -8 deg organic tilted halo
      let ex = CGFloat(orbit.x) * radX
      let ey = CGFloat(orbit.y) * radY
      let tx = ex * 0.99 - ey * 0.14
      let ty = ex * 0.14 + ey * 0.99

      // orbit.y > 0 -> behind Naiwa's small dome head (back layer!); orbit.y <= 0 -> in front of halo (front layer!)
      let isBehindHead = orbit.y > 0.05
      let targetParent = isBehindHead ? gpuDizzyStarBackLayer : gpuDizzyStarFrontLayer
      if node.superlayer !== targetParent {
        node.removeFromSuperlayer()
        targetParent.addSublayer(node)
      }

      let depth01 = (1.0 - orbit.y) * 0.5 // 0 = far back, 1 = front
      let dim = spriteBounds.width * baseSizes[k % baseSizes.count] * CGFloat(0.76 + 0.34 * depth01) * CGFloat(popScale)
      let spinRad = CGFloat((dizzyStarPhase * 1.45 + Double(k) * 0.33) * 2.0 * .pi)

      node.isHidden = false
      node.transform = CATransform3DIdentity
      node.bounds = CGRect(x: 0, y: 0, width: dim, height: dim)
      node.position = CGPoint(x: haloCX + tx, y: haloCY + ty)
      node.transform = CATransform3DMakeRotation(spinRad, 0, 0, 1)
      node.opacity = Float(envelopeAlpha * (0.72 + 0.28 * depth01))
    }
  }

  func syncGPUThinkingBeads(
    spriteBounds: CGRect,
    spriteAnchor: CGPoint,
    spritePosition: CGPoint
  ) {
    guard stageView.sprites.thinkingIntensity > 0.02, !stageView.sprites.isLiftedState, !stageView.playback.isSidePeekingPose else {
      gpuThinkingBeadLayer.isHidden = true
      return
    }
    gpuThinkingBeadLayer.isHidden = false
    gpuThinkingBeadLayer.frame = stageView.bounds

    let spriteOriginX = spritePosition.x - spriteBounds.width * spriteAnchor.x
    let spriteOriginY = spritePosition.y - spriteBounds.height * spriteAnchor.y
    let templeX = spriteOriginX + spriteBounds.width * (stageView.sprites.thinkingLeanRad >= 0 ? 0.64 : 0.36)
    let templeY = spriteOriginY + spriteBounds.height * 0.78
    let dirX: CGFloat = (stageView.sprites.thinkingLeanRad >= 0) ? 1.0 : -1.0
    let sizes: [CGFloat] = [5.5, 7.5, 9.5]

    for (idx, node) in gpuThinkingBeadNodes.enumerated() {
      let period = 1.95
      let u = CGFloat(((stageView.sprites.thinkingElapsed + Double(idx) * (period / 3.0)).truncatingRemainder(dividingBy: period)) / period)
      let riseY = u * spriteBounds.height * 0.22
      let driftX = dirX * (6.0 + u * 13.0) + CGFloat(sin(Double(u) * .pi * 2.0 + Double(idx))) * 2.4
      let fadeIn = min(1.0, u / 0.22)
      let fadeOut = min(1.0, (1.0 - u) / 0.30)
      let alpha = Float(stageView.sprites.thinkingIntensity * fadeIn * fadeOut * 0.88)
      let dim = sizes[idx % sizes.count] * (0.78 + 0.34 * u)

      node.isHidden = alpha <= 0.01
      node.bounds = CGRect(x: 0, y: 0, width: dim, height: dim)
      node.position = CGPoint(x: templeX + driftX, y: templeY + riseY)
      node.opacity = alpha
    }
  }

  func syncGPUSleepZzzParticles() {
    guard !sleepZzzParticles.isEmpty else {
      gpuSleepZzzLayer.isHidden = true
      return
    }
    gpuSleepZzzLayer.isHidden = false
    gpuSleepZzzLayer.frame = stageView.bounds
    let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
    while gpuSleepZzzNodes.count < sleepZzzParticles.count {
      let node = CATextLayer()
      node.contentsScale = backingScale
      node.alignmentMode = .center
      node.string = "z"
      node.isHidden = true
      gpuSleepZzzLayer.addSublayer(node)
      gpuSleepZzzNodes.append(node)
    }
    let zColor = (stageView.theme.appearanceMode == .dark
      ? NSColor(calibratedRed: 0.85, green: 0.82, blue: 0.78, alpha: 1.0)
      : NSColor(calibratedRed: 0.48, green: 0.42, blue: 0.34, alpha: 1.0)).cgColor
    let boldFont = NSFont.systemFont(ofSize: 13.0, weight: .bold)
    for (idx, node) in gpuSleepZzzNodes.enumerated() {
      guard idx < sleepZzzParticles.count else {
        node.isHidden = true
        continue
      }
      let z = sleepZzzParticles[idx]
      let u = CGFloat(min(1.0, max(0.0, z.life / max(0.01, z.maxLife))))
      // Smooth symmetric arch `4 * u * (1 - u)` (zero trig, peaks cleanly at u = 0.5)
      let alpha = Float(min(1.0, max(0.0, 4.0 * u * (1.0 - u))) * 0.82)
      node.isHidden = alpha <= 0.01
      node.font = boldFont
      node.fontSize = z.fontSize
      node.foregroundColor = zColor
      node.bounds = CGRect(x: 0, y: 0, width: z.fontSize * 1.4, height: z.fontSize * 1.4)
      node.position = CGPoint(x: z.x + z.fontSize * 0.4, y: z.y + z.fontSize * 0.6)
      node.opacity = alpha
    }
  }

  func syncGPUSparkParticles() {
    guard !sparkParticles.isEmpty else {
      gpuSparkLayer.isHidden = true
      return
    }
    gpuSparkLayer.isHidden = false
    gpuSparkLayer.frame = stageView.bounds
    let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
    while gpuSparkNodes.count < sparkParticles.count {
      let dot = CALayer()
      dot.contentsScale = backingScale
      dot.isHidden = true
      gpuSparkLayer.addSublayer(dot)
      gpuSparkNodes.append(dot)
    }
    for (idx, node) in gpuSparkNodes.enumerated() {
      guard idx < sparkParticles.count else {
        node.isHidden = true
        continue
      }
      let p = sparkParticles[idx]
      let u = CGFloat(min(1.0, max(0.0, p.life / max(0.01, p.maxLife))))
      let alpha = Float(max(0.0, 1.0 - u * u))
      let r = p.radius * (1.0 - u * 0.35)
      node.isHidden = alpha <= 0.01
      node.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
      node.cornerRadius = r
      node.position = CGPoint(x: p.x, y: p.y)
      node.backgroundColor = p.color.cgColor
      node.opacity = alpha
    }
  }

  private static func makeThinkingClayBeadTexture() -> CGImage? {
    let dim = 48
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }
    let r = CGFloat(dim) * 0.42
    let center = CGPoint(x: CGFloat(dim) * 0.5, y: CGFloat(dim) * 0.5)
    let gradColors = [
      CGColor(srgbRed: 1.00, green: 0.985, blue: 0.92, alpha: 0.96),
      CGColor(srgbRed: 0.95, green: 0.85, blue: 0.62, alpha: 0.92),
      CGColor(srgbRed: 0.84, green: 0.66, blue: 0.32, alpha: 0.85),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 0.62, 1.0]) {
      ctx.saveGState()
      ctx.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
      ctx.clip()
      ctx.drawRadialGradient(
        grad,
        startCenter: CGPoint(x: center.x - r * 0.28, y: center.y + r * 0.30),
        startRadius: r * 0.08,
        endCenter: center,
        endRadius: r * 1.05,
        options: [.drawsAfterEndLocation]
      )
      ctx.restoreGState()
    }
    return ctx.makeImage()
  }

  // MARK: - Stage coordination

  func attachMoodLayers(backingScale: CGFloat) {
    for _ in 0..<3 {
      let star = CALayer()
      star.contents = Self.dizzyClayStarCGImage
      star.contentsGravity = .resizeAspect
      star.magnificationFilter = .trilinear
      star.minificationFilter = .trilinear
      star.contentsScale = backingScale
      star.isHidden = true
      gpuDizzyStarFrontLayer.addSublayer(star)
      gpuDizzyStarNodes.append(star)
    }
    gpuThinkingBeadLayer.isHidden = true
    stageView.layer?.addSublayer(gpuThinkingBeadLayer)
    gpuSleepZzzLayer.isHidden = true
    stageView.layer?.addSublayer(gpuSleepZzzLayer)
    gpuSparkLayer.isHidden = true
    stageView.layer?.addSublayer(gpuSparkLayer)
  }

  func attachEffects(backingScale: CGFloat) {
    stageView.layer?.addSublayer(particleLayer)
    animatedOverlayLayer.isHidden = true
    animatedOverlayLayer.contentsGravity = .resizeAspect
    animatedOverlayLayer.magnificationFilter = .trilinear
    animatedOverlayLayer.minificationFilter = .trilinear
    animatedOverlayLayer.contentsScale = backingScale
    stageView.layer?.addSublayer(animatedOverlayLayer)
    for _ in 0..<3 {
      let bead = CALayer()
      bead.contents = Self.thinkingClayBeadCGImage
      bead.contentsGravity = .resizeAspect
      bead.magnificationFilter = .trilinear
      bead.minificationFilter = .trilinear
      bead.contentsScale = backingScale
      bead.isHidden = true
      gpuThinkingBeadLayer.addSublayer(bead)
      gpuThinkingBeadNodes.append(bead)
    }
  }

  func layout() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    particleLayer.frame = stageView.bounds
    CATransaction.commit()
    layoutAnimatedOverlay()
    if let hoverRing { layoutHalo(hoverRing, diameterRatio: 0.68) }
    if let hoverInnerRing { layoutHalo(hoverInnerRing, diameterRatio: 0.50) }
  }

  func advanceStance(clampedDt: TimeInterval, dirty: inout Bool) {
    // 2.25 Smooth drag-approach posture lean interpolation
    if abs(approachTargetLeanRad - approachLeanRad) > 0.0006 {
      approachLeanRad += (approachTargetLeanRad - approachLeanRad) * min(1.0, CGFloat(clampedDt) * 10.0)
      if abs(approachTargetLeanRad - approachLeanRad) <= 0.0006 {
        approachLeanRad = approachTargetLeanRad
      }
      dirty = true
    }

    // 2.2 Pure-GPU hover-rub warmup signifier decay & warm-amber mote drift (zero trig!)
    if abs(rubWarmupLeanRad) > 0.0008 || rubWarmupLidDroop > 0.004 || !gpuRubMotes.isEmpty {
      let leanDecay = CGFloat(exp(-clampedDt / 0.24))
      let lidDecay = CGFloat(exp(-clampedDt / 0.30))
      rubWarmupLeanRad *= leanDecay
      rubWarmupLidDroop *= lidDecay
      if abs(rubWarmupLeanRad) < 0.0008 { rubWarmupLeanRad = 0.0 }
      if rubWarmupLidDroop < 0.004 { rubWarmupLidDroop = 0.0 }
      let dtCG = CGFloat(clampedDt)
      let drag = CGFloat(exp(-clampedDt * 2.8))
      var i = gpuRubMotes.count - 1
      var removedAnyMote = false
      while i >= 0 {
        gpuRubMotes[i].age += clampedDt
        if gpuRubMotes[i].age >= gpuRubMotes[i].lifetime {
          if !removedAnyMote {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            removedAnyMote = true
          }
          gpuRubMotes[i].layer.removeFromSuperlayer()
          gpuRubMotes.remove(at: i)
        } else {
          gpuRubMotes[i].vx *= drag
          gpuRubMotes[i].vy *= drag
          gpuRubMotes[i].x += gpuRubMotes[i].vx * dtCG
          gpuRubMotes[i].y += gpuRubMotes[i].vy * dtCG
        }
        i -= 1
      }
      if removedAnyMote {
        CATransaction.commit()
      }
      dirty = true
    }
  }

  func advanceParticles(dt: TimeInterval, clampedDt: TimeInterval, dirty: inout Bool) {
    // 2.8 Celebration confetti sparks & cozy sleep Zzz particles
    if !sparkParticles.isEmpty {
      let dtCG = CGFloat(clampedDt)
      for i in sparkParticles.indices.reversed() {
        sparkParticles[i].life += clampedDt
        if sparkParticles[i].life >= sparkParticles[i].maxLife {
          sparkParticles.remove(at: i)
          continue
        }
        sparkParticles[i].x += sparkParticles[i].vx * dtCG
        sparkParticles[i].y += sparkParticles[i].vy * dtCG
        sparkParticles[i].vx *= 0.94
        sparkParticles[i].vy -= 210.0 * dtCG
      }
      dirty = true
    }
    if stageView.playback.showsSleepZzz {
      sleepZzzSpawnAccum += clampedDt
      if sleepZzzSpawnAccum >= 1.15 {
        sleepZzzSpawnAccum = 0.0
        let canonicalH = stageView.bounds.height * stageView.renderedHeightRatio
        let groundY = stageView.bounds.midY - canonicalH * 0.5 + stageView.baseVerticalOffset
        sleepZzzParticles.append(SleepZzzParticle(
          x: stageView.bounds.midX + canonicalH * 0.20,
          y: groundY + canonicalH * 0.68,
          life: 0,
          maxLife: 2.1,
          fontSize: CGFloat.random(in: 11.0...15.0)
        ))
      }
    }
    if !sleepZzzParticles.isEmpty {
      let dtCG = CGFloat(clampedDt)
      for i in sleepZzzParticles.indices.reversed() {
        sleepZzzParticles[i].life += clampedDt
        if sleepZzzParticles[i].life >= sleepZzzParticles[i].maxLife {
          sleepZzzParticles.remove(at: i)
          continue
        }
        sleepZzzParticles[i].y += 20.0 * dtCG
        sleepZzzParticles[i].x += CGFloat(sin(sleepZzzParticles[i].life * 3.5)) * 10.0 * dtCG
      }
      dirty = true
    }

    // 3.0 Pure-GPU 3D-orbiting sculpted matte-clay dizzy stars (60Hz orbit during crash.dizzy enter/loop/exit)
    if isDizzyStarVisualActive {
      dizzyStarPhase += clampedDt * 0.78
      if dizzyStarPhase > 100.0 {
        dizzyStarPhase -= floor(dizzyStarPhase)
      }
      dirty = true
    } else if hasDizzyStarCrownSeed {
      hasDizzyStarCrownSeed = false
      dizzyStarPhase = 0.0
      dirty = true
    }

    advanceTimedOverlay(by: dt)
  }
}
