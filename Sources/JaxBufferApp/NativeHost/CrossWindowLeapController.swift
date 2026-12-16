import Cocoa
import PetCore

/// Particle emitted during jump takeoff & landing impact.
private struct JumpDustParticle {
  var x: CGFloat
  var y: CGFloat
  var vx: CGFloat
  var vy: CGFloat
  var radius: CGFloat
  var maxLife: CGFloat
  var life: CGFloat = 0
  var color: NSColor
}

/// Pure FX-only full-screen click-through underlay rendering ONLY environmental effects:
/// dynamic ground contact shadow, takeoff impulse ring, and soft dust/sparkle puffs.
/// NEVER draws the pet sprite — the real `ActorSlotPanel` itself flies across the screen
/// and lands directly onto the desktop, eliminating landing window handoff flicker completely!
private final class LeapFXOverlayView: NSView {
  var shadowCenter: NSPoint = .zero
  var shadowWidth: CGFloat = 60
  var shadowAlpha: CGFloat = 0.0

  var particles: [JumpDustParticle] = []
  var launchRingCenter: NSPoint = .zero
  var launchRingProgress: CGFloat = -1.0

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }

    // 1. Soft dynamic ground contact shadow
    if shadowAlpha > 0.01 && shadowWidth > 4 {
      ctx.saveGState()
      let shH = max(6.0, shadowWidth * 0.24)
      let c1 = NSColor.black.withAlphaComponent(shadowAlpha * 0.34).cgColor
      let c2 = NSColor.black.withAlphaComponent(0.0).cgColor
      if let grad = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [c1, c2] as CFArray,
        locations: [0.0, 1.0]
      ) {
        ctx.translateBy(x: shadowCenter.x, y: shadowCenter.y)
        ctx.scaleBy(x: 1.0, y: shH / shadowWidth)
        ctx.drawRadialGradient(
          grad,
          startCenter: .zero,
          startRadius: 2,
          endCenter: .zero,
          endRadius: shadowWidth * 0.55,
          options: []
        )
      }
      ctx.restoreGState()
    }

    // 2. Crisp takeoff impulse ring
    if launchRingProgress >= 0 && launchRingProgress < 1.0 {
      let t = launchRingProgress
      let ease = 1.0 - pow(1.0 - t, 3.0)
      let rx = 18.0 + ease * 38.0
      let ry = rx * 0.36
      let alpha = (1.0 - t) * 0.55
      ctx.saveGState()
      ctx.setStrokeColor(NSColor(calibratedRed: 0.99, green: 0.89, blue: 0.38, alpha: alpha).cgColor)
      ctx.setLineWidth(max(1.0, 3.0 * (1.0 - t)))
      ctx.strokeEllipse(in: CGRect(x: launchRingCenter.x - rx, y: launchRingCenter.y - ry, width: rx * 2, height: ry * 2))
      ctx.restoreGState()
    }

    // 3. Soft dust & sparkle particles
    for p in particles {
      let norm = max(0, min(1, p.life / p.maxLife))
      let alpha = (1.0 - norm) * 0.82
      let r = p.radius * (0.65 + 0.55 * norm)
      ctx.saveGState()
      ctx.setFillColor(p.color.withAlphaComponent(alpha).cgColor)
      ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
      ctx.restoreGState()
    }
  }
}

/// Optional per-leap sprite asset overrides so different forms / opening actors (e.g. Milk Egg
/// breaking out of the dark theater stage) reuse the exact 1.11s zero-handoff leap physics!
public struct LeapSpriteOverride: Sendable {
  public let idle: String
  public let restingIdle: String
  public let crouch: String
  public let launch: String
  public let apex: String
  public let land: String
  public let rise: String
  public let settle: String

  public init(
    idle: String,
    restingIdle: String,
    crouch: String,
    launch: String,
    apex: String,
    land: String,
    rise: String,
    settle: String
  ) {
    self.idle = idle
    self.restingIdle = restingIdle
    self.crouch = crouch
    self.launch = launch
    self.apex = apex
    self.land = land
    self.rise = rise
    self.settle = settle
  }

  static func declared(by form: FormManifest) -> Self? {
    guard let jump = form.intents["onboarding.jumpLift"], let frames = jump.frameAssets, frames.count == 4,
          let idle = form.intents["flight.settle"]?.visualAsset,
          let resting = form.intents[form.defaultIntentId]?.visualAsset else { return nil }
    return Self(idle: idle, restingIdle: resting, crouch: frames[0], launch: frames[1], apex: frames[2],
                land: frames[3], rise: form.intents["flight.settle"]?.frameAssets?.first ?? idle, settle: idle)
  }


}

/// L6 Single-Window Continuous Cross-Window Leap Coordinator.
/// Flies the real `ActorSlotPanel` (`LayeredPetView`) directly from takeoff -> parabolic flight ->
/// multi-keyframe landing recovery ->
/// resting desktop idle in the EXACT SAME `NSPanel`, with a separate FX-only underlay for dust/shadows.
/// Landing window handoff count = 0 -> physically immune to WindowServer handoff flicker!
@MainActor
public final class CrossWindowLeapController {
  public static let shared = CrossWindowLeapController()

  private var fxPanel: NSPanel?
  private var fxView: LeapFXOverlayView?
  private weak var flyingActorPanel: ActorSlotPanel?
  private let driver = StageFrameDriver()
  private var generation: UInt64 = 0
  private var drawToken: CrossWindowDrawToken?
  private var originalActorLevel: NSWindow.Level = .floating
  private var originalActorState: (origin: CGPoint, alpha: CGFloat, visible: Bool, ignoresMouse: Bool)?

  private var startMediaTime: CFTimeInterval = 0
  private var preparing = false
  private var elapsed: CGFloat = 0
  private var screenFrame: NSRect = .zero
  private var startScreen: NSPoint = .zero
  private var endScreen: NSPoint = .zero
  private var endPanelOrigin: NSPoint = .zero
  private var startLocal: NSPoint = .zero
  private var endLocal: NSPoint = .zero
  private var startHeight: CGFloat = 95
  private var endHeight: CGFloat = 124.32
  private var landingCenterOffset: CGFloat = 0
  private var apexLift: CGFloat = 155

  private var imgCrouch: NSImage?
  private var imgLaunch: NSImage?
  private var imgApex: NSImage?
  private var imgLand: NSImage?
  private var imgRise: NSImage?
  private var imgSettle: NSImage?
  private var imgIdle: NSImage?
  private var imgRestingIdle: NSImage?

  private var didPlayTakeoff: Bool = false
  private var didLowerWindowLevel: Bool = false
  private var didPlayLanding: Bool = false
  private var didSettleActor: Bool = false
  private var onTakeoffCallback: (() -> Void)?
  private var onLandingCallback: (() -> Void)?
  private var onActorSettledCallback: ((NSImage?) -> Void)?
  private var onCancelledCallback: (() -> Void)?

  public static let totalDuration: TimeInterval = 1.11
  private let crouchDur: CGFloat = 0.17
  private let flightDur: CGFloat = 0.48
  private let recoveryDur: CGFloat = 0.46

  private init() {}

  func playSingleWindowLeap(
    actorPanel: ActorSlotPanel,
    fromScreenCenter startScreen: NSPoint,
    startHeight: CGFloat,
    toLandingTarget landing: DesktopFloatingStageAdapter.DesktopLandingTarget,
    packRegistry: PackRegistry,
    spriteOverride: LeapSpriteOverride? = nil,
    calibrationImage: NSImage? = nil,
    restingForm: FormManifest? = nil,
    onActorTakeoffCommitted: @escaping @MainActor () -> Void,
    onTakeoff: @escaping @MainActor () -> Void,
    onLandingImpact: @escaping @MainActor () -> Void,
    onActorSettledInPlace: @escaping @MainActor (_ restingImage: NSImage?) -> Void,
    onCancelled: (@MainActor () -> Void)? = nil
  ) {
    teardown()

    guard let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(startScreen) || $0.frame.contains(landing.petCenterScreen) })
      ?? NSScreen.main ?? NSScreen.screens.first else { onCancelled?(); return }
    let epoch = generation
    originalActorLevel = actorPanel.level
    originalActorState = (actorPanel.frame.origin, actorPanel.alphaValue, actorPanel.isVisible, actorPanel.ignoresMouseEvents)
    let sf = targetScreen.frame
    self.screenFrame = sf
    self.startScreen = startScreen
    self.endScreen = landing.petCenterScreen
    self.endPanelOrigin = landing.panelOrigin
    self.startLocal = NSPoint(x: startScreen.x - sf.minX, y: startScreen.y - sf.minY)
    self.endLocal = NSPoint(x: landing.petCenterScreen.x - sf.minX, y: landing.petCenterScreen.y - sf.minY)
    self.startHeight = startHeight
    self.endHeight = landing.petRenderedHeight
    self.flyingActorPanel = actorPanel

    let horizontalSpan = hypot(endLocal.x - startLocal.x, endLocal.y - startLocal.y)
    self.apexLift = min(210, max(125, horizontalSpan * 0.46))

    didSettleActor = false
    preparing = true
    onCancelledCallback = onCancelled
    let poses = spriteOverride ?? restingForm.flatMap(LeapSpriteOverride.declared)
    var urls: [String: URL] = [:]
    if let poses {
      for name in Set([poses.idle, poses.restingIdle, poses.crouch, poses.launch, poses.apex,
                       poses.land, poses.rise, poses.settle]) {
        urls[name] = packRegistry.resolveSafeVisualURL(named: name)
      }
    }
    let mount = actorPanel.petView.mountGeneration
    actorPanel.petView.prepareFlightSprites(urls) { [weak self, weak actorPanel] images in
      guard let self, generation == epoch, preparing else { return }
      guard let actorPanel, actorPanel === flyingActorPanel, actorPanel.petView.mountGeneration == mount,
            NSScreen.screens.contains(where: { $0.frame == sf }) else { teardown(); return }
      preparing = false
      beginFlight(actorPanel: actorPanel, epoch: epoch, poses: poses, images: images,
                  calibrationImage: calibrationImage, restingForm: restingForm, packRegistry: packRegistry,
                  onActorTakeoffCommitted: onActorTakeoffCommitted, onTakeoff: onTakeoff,
                  onLandingImpact: onLandingImpact, onActorSettledInPlace: onActorSettledInPlace)
    }
    // Clearing the asset generation can discard pending cache completions.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      guard let self, generation == epoch, preparing else { return }
      teardown()
    }
  }

  private func beginFlight(
    actorPanel: ActorSlotPanel, epoch: UInt64, poses: LeapSpriteOverride?, images: [String: NSImage],
    calibrationImage: NSImage?, restingForm: FormManifest?, packRegistry: PackRegistry,
    onActorTakeoffCommitted: @escaping @MainActor () -> Void,
    onTakeoff: @escaping @MainActor () -> Void, onLandingImpact: @escaping @MainActor () -> Void,
    onActorSettledInPlace: @escaping @MainActor (NSImage?) -> Void
  ) {
    let sf = screenFrame
    func frame(_ key: KeyPath<LeapSpriteOverride, String>, fallback: KeyPath<LeapSpriteOverride, String>) -> NSImage? {
      guard let poses else { return calibrationImage }
      return images[poses[keyPath: key]] ?? images[poses[keyPath: fallback]] ?? calibrationImage
    }
    imgIdle = frame(\.idle, fallback: \.restingIdle)
    imgRestingIdle = frame(\.restingIdle, fallback: \.idle)
    imgCrouch = frame(\.crouch, fallback: \.idle)
    imgLaunch = frame(\.launch, fallback: \.idle)
    imgApex = frame(\.apex, fallback: \.launch)
    imgLand = frame(\.land, fallback: \.idle)
    imgRise = frame(\.rise, fallback: \.idle)
    imgSettle = frame(\.settle, fallback: \.idle)

    guard imgIdle != nil, imgCrouch != nil, imgLaunch != nil, imgApex != nil, imgLand != nil,
          imgRise != nil, imgSettle != nil, imgRestingIdle != nil else { teardown(); return }

    // 1. FX-only underlay (sits directly BELOW flyingActorPanel, NEVER draws the pet sprite!)
    landingCenterOffset = 0
    actorPanel.petView.flightCenterOffset = 0
    if let restingForm, let image = imgRestingIdle,
       let asset = restingForm.intents[restingForm.defaultIntentId]?.visualAsset {
      actorPanel.petView.updateFormContext(restingForm, attachmentCatalog: packRegistry.attachments)
      let geometry = actorPanel.petView.computeCanonicalSpriteGeometry(for: image, rig: restingForm.resolvedPoseRig(forAsset: asset))
      landingCenterOffset = (geometry.height - endHeight) / 2 - geometry.baselineLift
      endHeight = geometry.height
    }
    let fp = NSPanel(
      contentRect: sf,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    fp.isFloatingPanel = true
    fp.level = WindowLayerRole.level(for: .crossWindowLeapFX)
    fp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    fp.backgroundColor = .clear
    fp.isOpaque = false
    fp.hasShadow = false
    fp.hidesOnDeactivate = false
    fp.ignoresMouseEvents = true

    let fv = LeapFXOverlayView(frame: NSRect(origin: .zero, size: sf.size))
    fv.shadowCenter = NSPoint(x: startLocal.x, y: startLocal.y - startHeight * 0.482)
    fv.shadowWidth = startHeight * 0.56
    fv.shadowAlpha = 0.0
    fp.contentView = fv
    fp.orderFrontRegardless()

    // 2. Position the ONE AND ONLY ActorSlotPanel directly at the exact takeoff screen spot!
    let startOrigin = panelOrigin(forPetCenterScreen: startScreen, panelSize: actorPanel.frame.size)
    actorPanel.petView.resetTransientVisualState()
    actorPanel.ignoresMouseEvents = true
    actorPanel.level = WindowLayerRole.level(for: .crossWindowLeapActor)
    actorPanel.setFrameOrigin(startOrigin)
    actorPanel.alphaValue = 1.0
    actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
      image: imgIdle ?? imgCrouch,
      imageLabel: "takeoff_sync",
      targetHeight: startHeight,
      scaleX: 1.0,
      scaleY: 1.0,
      horizontalFlip: 1.0,
      rotationRad: 0.0
    )
    actorPanel.orderFrontRegardless()
    CATransaction.flush()

    self.fxPanel = fp
    self.fxView = fv
    self.elapsed = 0
    self.didPlayTakeoff = false
    self.didLowerWindowLevel = false
    self.didPlayLanding = false
    self.didSettleActor = false
    self.onTakeoffCallback = onTakeoff
    self.onLandingCallback = onLandingImpact
    self.onActorSettledCallback = onActorSettledInPlace

    drawToken = actorPanel.petView.notifyAfterNextDraw(generation: epoch) { [weak self, weak actorPanel] drawn in
      guard let self, let actorPanel, flyingActorPanel === actorPanel, drawToken == drawn,
            generation == drawn.generation, actorPanel.windowNumber == drawn.windowNumber else { return }
      drawToken = nil
      TransitionDiagnostics.shared.log("leap.takeoffCommitted", "confirmed actor window draw")
      onActorTakeoffCommitted()
      guard generation == epoch, flyingActorPanel === actorPanel else { return }
      startMediaTime = CACurrentMediaTime()
      driver.start(window: actorPanel, hz: 60) { [weak self] dt in
        guard let self, self.generation == epoch else { return }
        self.elapsed = CGFloat(CACurrentMediaTime() - self.startMediaTime)
        self.step(dt: min(0.05, max(0.001, dt)))
      }
    } onCancel: { [weak self] in
      guard let self, self.generation == epoch else { return }
      self.teardown()
    }
  }

  private func panelOrigin(forPetCenterScreen center: NSPoint, panelSize: NSSize) -> NSPoint {
    let vertOffset = flyingActorPanel?.petView.baseVerticalOffset ?? LayeredPetView.defaultBaseVerticalOffset
    return NSPoint(
      x: round(center.x - panelSize.width * 0.5),
      y: round(center.y - panelSize.height * 0.5 - vertOffset)
    )
  }

  private func step(dt: CGFloat) {
    guard let fv = fxView, let actorPanel = flyingActorPanel else {
      teardown()
      return
    }

    // Step environmental dust & takeoff ring particles
    for i in (0..<fv.particles.count).reversed() {
      fv.particles[i].life += dt
      if fv.particles[i].life >= fv.particles[i].maxLife {
        fv.particles.remove(at: i)
      } else {
        fv.particles[i].x += fv.particles[i].vx * dt
        fv.particles[i].y += fv.particles[i].vy * dt
        fv.particles[i].vx *= max(0, 1.0 - 4.2 * dt)
        fv.particles[i].vy -= 140.0 * dt
      }
    }
    if fv.launchRingProgress >= 0 {
      fv.launchRingProgress += dt / 0.28
      if fv.launchRingProgress >= 1.0 { fv.launchRingProgress = -1.0 }
    }

    let flightEnd = crouchDur + flightDur
    let totalDur = flightEnd + recoveryDur
    let dirSign: CGFloat = (endLocal.x >= startLocal.x) ? 1.0 : -1.0

    if elapsed < crouchDur {
      // Phase 1: Energetic anticipation crouch inside ActorSlotPanel
      let t = elapsed / crouchDur
      let ease = t * t * (3.0 - 2.0 * t)
      let centerScreen = NSPoint(x: startScreen.x, y: startScreen.y - ease * 4.0)
      actorPanel.setFrameOrigin(panelOrigin(forPetCenterScreen: centerScreen, panelSize: actorPanel.frame.size))
      actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
        image: imgCrouch ?? imgIdle,
        imageLabel: "jump_crouch",
        targetHeight: startHeight,
        scaleX: 1.0 + ease * 0.12,
        scaleY: 1.0 - ease * 0.12,
        horizontalFlip: dirSign,
        rotationRad: -dirSign * ease * 0.05
      )
      fv.shadowCenter = NSPoint(x: startLocal.x, y: startLocal.y - startHeight * 0.482)
      fv.shadowWidth = startHeight * (0.62 + ease * 0.16)
      fv.shadowAlpha = 0.52 + ease * 0.24

    } else if elapsed < flightEnd {
      // Phase 2: True 60fps parabolic cross-window flight of ActorSlotPanel itself!
      if !didPlayTakeoff {
        didPlayTakeoff = true
        fv.launchRingCenter = NSPoint(x: startLocal.x, y: startLocal.y - startHeight * 0.46)
        fv.launchRingProgress = 0.0
        spawnDustBurst(at: fv.launchRingCenter, count: 6, speedScale: 0.7, in: fv)
        onTakeoffCallback?()
        onTakeoffCallback = nil
      }

      let t = (elapsed - crouchDur) / flightDur
      // Once main window has finished fading out (~t > 0.55), restore normal floating window level mid-air
      // so there is ZERO level change at landing!
      if !didLowerWindowLevel && t > 0.55 {
        didLowerWindowLevel = true
        let normalLevel = originalActorLevel
        actorPanel.level = normalLevel
        fxPanel?.level = WindowLayerRole.level(for: .crossWindowLeapLandingFX(actorLevel: normalLevel))
      }

      let sx = startScreen.x + (endScreen.x - startScreen.x) * t
      let linearSY = startScreen.y + (endScreen.y - startScreen.y) * t
      let arcY = 4.0 * apexLift * t * (1.0 - t)
      let curCenterScreen = NSPoint(x: sx, y: linearSY + arcY)
      let curH = startHeight + (endHeight - startHeight) * t
      actorPanel.petView.flightCenterOffset = landingCenterOffset * t

      actorPanel.setFrameOrigin(panelOrigin(forPetCenterScreen: curCenterScreen, panelSize: actorPanel.frame.size))

      if t < 0.36 {
        let stretch = sin((t / 0.36) * .pi)
        actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
          image: imgLaunch ?? imgApex ?? imgIdle,
          imageLabel: "jump_launch",
          targetHeight: curH,
          scaleX: 1.0 - stretch * 0.09,
          scaleY: 1.0 + stretch * 0.11,
          horizontalFlip: dirSign,
          rotationRad: -dirSign * (0.11 - t * 0.14)
        )
      } else {
        let settle = (t - 0.36) / 0.64
        actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
          image: imgApex ?? imgIdle,
          imageLabel: "jump_apex",
          targetHeight: curH,
          scaleX: 1.0,
          scaleY: 1.0 + (settle > 0.75 ? (settle - 0.75) * 0.24 : 0.0),
          horizontalFlip: dirSign,
          rotationRad: dirSign * ((t - 0.48) * 0.20)
        )
      }

      let lx = curCenterScreen.x - screenFrame.minX
      let groundY = (linearSY - screenFrame.minY) - curH * 0.482
      let altitudeNorm = min(1.0, arcY / max(1.0, apexLift))
      fv.shadowCenter = NSPoint(x: lx, y: groundY)
      fv.shadowWidth = curH * (0.64 - altitudeNorm * 0.28)
      fv.shadowAlpha = max(0.10, 0.72 * (1.0 - altitudeNorm * 0.72))

    } else if elapsed < totalDur {
      // Phase 3: Continuous multi-keyframe landing recovery locked at EXACT final desktop panelOrigin!
      if !didPlayLanding {
        actorPanel.petView.flightCenterOffset = landingCenterOffset
        didPlayLanding = true
        actorPanel.setFrameOrigin(endPanelOrigin)
        let footPt = NSPoint(x: endLocal.x, y: endLocal.y - endHeight * 0.46)
        spawnDustBurst(at: footPt, count: 12, speedScale: 1.0, in: fv)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        onLandingCallback?()
        onLandingCallback = nil
      }

      let t = (elapsed - flightEnd) / recoveryDur
      fv.shadowCenter = NSPoint(x: endLocal.x, y: endLocal.y - endHeight * 0.482)

      if t < 0.28 {
        let p = t / 0.28
        let squash = (1.0 - p * 0.55)
        actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
          image: imgLand ?? imgIdle,
          imageLabel: "jump_land",
          targetHeight: endHeight,
          scaleX: 1.0 + squash * 0.11,
          scaleY: 1.0 - squash * 0.11,
          horizontalFlip: dirSign,
          rotationRad: 0
        )
        fv.shadowWidth = endHeight * 0.78
        fv.shadowAlpha = 0.70
      } else if t < 0.56 {
        let p = (t - 0.28) / 0.28
        let lift = sin(p * .pi)
        actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
          image: imgRise ?? imgLand ?? imgIdle,
          imageLabel: "jump_rise",
          targetHeight: endHeight,
          scaleX: 1.0 - lift * 0.035,
          scaleY: 1.0 + lift * 0.045,
          horizontalFlip: 1.0,
          rotationRad: 0
        )
        fv.shadowWidth = endHeight * (0.72 - p * 0.08)
        fv.shadowAlpha = 0.58 - p * 0.18
      } else if t < 0.80 {
        let p = (t - 0.56) / 0.24
        let cushion = sin(p * .pi) * 0.025
        actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
          image: imgSettle ?? imgIdle,
          imageLabel: "jump_settle",
          targetHeight: endHeight,
          scaleX: 1.0 + cushion,
          scaleY: 1.0 - cushion,
          horizontalFlip: 1.0,
          rotationRad: 0
        )
        fv.shadowWidth = endHeight * 0.62
        fv.shadowAlpha = 0.40 * (1.0 - p * 0.65)
      } else {
        let p = (t - 0.80) / 0.20
        let settle = sin(p * .pi) * 0.015 * (1.0 - p)
        actorPanel.petView.flightOverride = LayeredPetView.FlightFrameOverride(
          image: imgIdle,
          imageLabel: "settle",
          targetHeight: endHeight,
          scaleX: 1.0 - settle,
          scaleY: 1.0 + settle,
          horizontalFlip: 1.0,
          rotationRad: 0
        )
        fv.shadowWidth = endHeight * 0.60
        fv.shadowAlpha = 0.14 * (1.0 - p)
      }

    } else {
      // Phase 4: ZERO-HANDOFF IN-PLACE SETTLE!
      // ActorSlotPanel NEVER hides, NEVER moves, NEVER recreates — it simply exits flightOverride
      // onto the matching resting frame while the FX underlay finishes fading any last dust.
      if !didSettleActor {
        didSettleActor = true
        fv.shadowAlpha = 0
        actorPanel.ignoresMouseEvents = false
        actorPanel.level = originalActorLevel
        TransitionDiagnostics.shared.log(
          "leap.inPlaceSettle",
          "elapsed=\(String(format: "%.3f", elapsed)) origin=(\(endPanelOrigin.x),\(endPanelOrigin.y)) windowHandoffs=0"
        )
        let settleCb = onActorSettledCallback
        onActorSettledCallback = nil
        onCancelledCallback = nil
        settleCb?(imgRestingIdle ?? imgIdle)
      }

      if fv.particles.isEmpty && fv.launchRingProgress < 0 {
        teardownFXOnly()
        return
      }
    }

    fv.needsDisplay = true
  }

  private func spawnDustBurst(at pt: NSPoint, count: Int, speedScale: CGFloat, in fv: LeapFXOverlayView) {
    let warmCream = NSColor(calibratedRed: 0.98, green: 0.95, blue: 0.86, alpha: 1.0)
    let softGold = NSColor(calibratedRed: 0.99, green: 0.89, blue: 0.42, alpha: 1.0)
    for i in 0..<count {
      let side: CGFloat = (i % 2 == 0) ? -1.0 : 1.0
      let spread = CGFloat.random(in: 55...145) * speedScale
      let lift = CGFloat.random(in: 24...88) * speedScale
      let isSparkle = (i % 4 == 0)
      fv.particles.append(JumpDustParticle(
        x: pt.x + side * CGFloat.random(in: 6...18),
        y: pt.y + CGFloat.random(in: -2...6),
        vx: side * spread,
        vy: lift,
        radius: isSparkle ? CGFloat.random(in: 3.0...4.8) : CGFloat.random(in: 6.5...12.5),
        maxLife: CGFloat.random(in: 0.26...0.44),
        color: isSparkle ? softGold : warmCream
      ))
    }
  }

  private func teardownFXOnly() {
    if fxPanel != nil {
      TransitionDiagnostics.shared.log("leap.fxTeardown", "fx_only_underlay_closed_pet_untouched")
    }
    driver.stop()
    fxPanel?.orderOut(nil)
    fxPanel = nil
    fxView = nil
    flyingActorPanel = nil
  }

  public func teardown() {
    if fxPanel != nil {
      TransitionDiagnostics.shared.log("leap.teardown", "cancelled_or_reset")
    }
    generation &+= 1
    preparing = false
    if let drawToken { flyingActorPanel?.petView.cancelDraw(drawToken) }
    drawToken = nil
    driver.stop()
    let cancelled = onCancelledCallback
    onTakeoffCallback = nil
    onLandingCallback = nil
    onActorSettledCallback = nil
    onCancelledCallback = nil
    if let actorPanel = flyingActorPanel, !didSettleActor {
      actorPanel.petView.flightOverride = nil
      actorPanel.level = originalActorLevel
      if let state = originalActorState {
        if !state.visible { actorPanel.orderOut(nil) }
        actorPanel.setFrameOrigin(state.origin)
        actorPanel.alphaValue = state.alpha
        actorPanel.ignoresMouseEvents = state.ignoresMouse
      }
    }
    originalActorState = nil
    fxPanel?.orderOut(nil)
    fxPanel = nil
    fxView = nil
    flyingActorPanel = nil
    cancelled?()
  }
}
