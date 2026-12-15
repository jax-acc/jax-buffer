import Cocoa
import PetCore
import SceneKit

/// Transparent 2D Retina HUD overlay mounted above `SCNView` for razor-sharp speech bubbles
/// and desktop hover `+` button (never clips into 3D wearables or blurs under MSAA).
@MainActor
private final class SceneKitHUDOverlayView: NSView {
  var theme: UIThemeManifest = .fallbackMidnight { didSet { needsDisplay = true } }
  var bubbleText: String? { didSet { needsDisplay = true } }
  var bubbleAlpha: CGFloat = 0.0 { didSet { needsDisplay = true } }
  var showsLeftQuickAdd: Bool = false { didSet { needsDisplay = true } }
  var quickAddAlpha: CGFloat = 0.0 { didSet { needsDisplay = true } }
  var quickAddHovered: Bool = false { didSet { needsDisplay = true } }

  var leftQuickAddRect: NSRect {
    NSRect(x: bounds.minX + 14, y: 16, width: 26, height: 26)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }

    if let text = bubbleText, !text.isEmpty, bubbleAlpha > 0.01 {
      ClaySpeechBubble.draw(text, alpha: bubbleAlpha, bounds: bounds, theme: theme, in: ctx)
    }

    if showsLeftQuickAdd && quickAddAlpha > 0.02 {
      ctx.saveGState()
      ctx.setAlpha(quickAddAlpha)
      let r = leftQuickAddRect
      let fill = quickAddHovered
        ? ThemeColorParser.nsColor(hex: theme.quickAddHoverHex, alpha: 0.96)
        : ThemeColorParser.nsColor(hex: theme.quickAddFillHex, alpha: theme.quickAddFillAlpha)
      fill.setFill()
      NSBezierPath(ovalIn: r).fill()

      let stroke = ThemeColorParser.nsColor(hex: theme.bubbleBorderHex, alpha: quickAddHovered ? 0.45 : 0.24)
      stroke.setStroke()
      NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).stroke()

      let plusColor = quickAddHovered
        ? ThemeColorParser.nsColor(hex: theme.quickAddHoverIconHex)
        : ThemeColorParser.nsColor(hex: theme.quickAddIconHex)
      ctx.setStrokeColor(plusColor.cgColor)
      ctx.setLineWidth(1.9)
      ctx.setLineCap(.round)
      ctx.move(to: CGPoint(x: r.midX - 5.2, y: r.midY))
      ctx.addLine(to: CGPoint(x: r.midX + 5.2, y: r.midY))
      ctx.move(to: CGPoint(x: r.midX, y: r.midY - 5.2))
      ctx.addLine(to: CGPoint(x: r.midX, y: r.midY + 5.2))
      ctx.strokePath()
      ctx.restoreGState()
    }
  }
}

/// Native SceneKit stage for a model supplied by the active pack.
@MainActor
public final class SceneKitPetView: NSView, PetRenderer {
  public let actorId: String
  public var showsLeftQuickAdd: Bool = false {
    didSet { hudOverlay.showsLeftQuickAdd = showsLeftQuickAdd }
  }
  public var minimumHitX: CGFloat = 0.0
  public var theme: UIThemeManifest = .fallbackMidnight {
    didSet {
      hudOverlay.theme = theme
      updateStudioLightingForTheme()
    }
  }

  public var onTapActor: ((_ actorId: String, _ clickCount: Int) -> Void)?
  public var onDragStart: ((_ screenPoint: NSPoint) -> Void)?
  public var onDragToOrigin: ((_ targetOrigin: NSPoint) -> Void)?
  public var onDragMoved: ((_ dx: CGFloat, _ dy: CGFloat) -> Void)?
  public var onDragSample: ((_ screenPoint: NSPoint) -> Void)?
  public var onDragEnded: ((_ screenPoint: NSPoint) -> Void)?
  public var onTapLeftQuickAdd: (() -> Void)?
  public var onRightClick: ((NSEvent) -> Void)?

  private let scnView: SCNView
  private let hudOverlay: SceneKitHUDOverlayView
  private let scene = SCNScene()

  // Studio lights (dynamically tuned for Oat Paper light vs Soft Charcoal dark!)
  private let keyLightNode = SCNNode()
  private let fillLightNode = SCNNode()
  private let rimLightNode = SCNNode()
  private let ambientLightNode = SCNNode()

  private let motionNode = SCNNode()
  private var model: SCNNode?
  private var modelURL: URL?
  private var modelSpec: Model3DRigSpec?
  private var sockets: [String: SCNNode] = [:]
  private var mounted: [String: (url: URL, node: SCNNode)] = [:]
  private var lastAppliedRevision: UInt64 = 0
  private var lastMotionIntent: String?
  private var squashPos: CGFloat = 0
  private var squashVel: CGFloat = 0
  private var isLiftedState = false
  private var pendulumAngle: CGFloat = 0
  private var pendulumVel: CGFloat = 0

  // Interactive pointer / cursor state
  private var customTouchCursor: NSCursor?
  private var customGrabCursor: NSCursor?
  private var mouseDownScreen: NSPoint = .zero
  private var grabOffsetInPanel: NSPoint = .zero
  private var isPointerInsidePet: Bool = false
  private var customTrackingArea: NSTrackingArea?
  private var didDrag: Bool = false
  private var pressedQuickAdd: Bool = false
  private var activeChoice: (spec: ChoicePromptSpec, onSelect: @MainActor (String) -> Void)?
  private var choiceButtons: [NSButton] = []

  private var pendingDrawCommitCallbacks: [@MainActor () -> Void] = []

  public init(frame: NSRect, actorId: String = ActorRef.primaryPet.id) {
    self.actorId = actorId
    self.scnView = SCNView(frame: NSRect(origin: .zero, size: frame.size))
    self.hudOverlay = SceneKitHUDOverlayView(frame: NSRect(origin: .zero, size: frame.size))
    super.init(frame: frame)

    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor

    scnView.autoresizingMask = [.width, .height]
    scnView.scene = scene
    scnView.backgroundColor = .clear
    scnView.wantsLayer = true
    scnView.layer?.backgroundColor = NSColor.clear.cgColor
    scnView.layer?.isOpaque = false
    scnView.antialiasingMode = .multisampling4X
    scnView.allowsCameraControl = false
    scnView.autoenablesDefaultLighting = false
    // Power-aware demand-driven rendering (zero wasted GPU cycles when idle!)
    scnView.rendersContinuously = false
    scnView.isPlaying = false

    hudOverlay.autoresizingMask = [.width, .height]
    hudOverlay.wantsLayer = true
    hudOverlay.layer?.backgroundColor = NSColor.clear.cgColor

    addSubview(scnView)
    addSubview(hudOverlay)

    setupCameraAndStudioLights()
    scene.rootNode.addChildNode(motionNode)
    updateStudioLightingForTheme()
    requestSceneRender()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func layout() {
    super.layout()
    scnView.frame = bounds
    hudOverlay.frame = bounds
  }

  // MARK: - Scene, Camera & Dual-Theme Matte Clay Studio Lights

  private func setupCameraAndStudioLights() {
    scene.background.contents = NSColor.clear

    let cameraNode = SCNNode()
    let cam = SCNCamera()
    cam.fieldOfView = 30.0
    cam.zNear = 0.1
    cam.zFar = 50.0
    cameraNode.camera = cam
    // Leave room above the model for the HUD.
    cameraNode.position = SCNVector3(0, 1.12, 5.20)
    cameraNode.look(at: SCNVector3(0, 1.04, 0))
    scene.rootNode.addChildNode(cameraNode)
    scnView.pointOfView = cameraNode

    let key = SCNLight()
    key.type = .directional
    key.intensity = 920
    key.castsShadow = false
    keyLightNode.light = key
    keyLightNode.position = SCNVector3(-2.4, 3.8, 3.4)
    keyLightNode.look(at: SCNVector3(0, 0.7, 0))
    scene.rootNode.addChildNode(keyLightNode)

    let fill = SCNLight()
    fill.type = .directional
    fill.intensity = 420
    fillLightNode.light = fill
    fillLightNode.position = SCNVector3(3.0, 1.5, 2.2)
    fillLightNode.look(at: SCNVector3(0, 0.7, 0))
    scene.rootNode.addChildNode(fillLightNode)

    let rim = SCNLight()
    rim.type = .directional
    rim.intensity = 520
    rimLightNode.light = rim
    rimLightNode.position = SCNVector3(0.4, 2.6, -3.5)
    rimLightNode.look(at: SCNVector3(0, 0.9, 0))
    scene.rootNode.addChildNode(rimLightNode)

    let ambient = SCNLight()
    ambient.type = .ambient
    ambient.intensity = 440
    ambientLightNode.light = ambient
    scene.rootNode.addChildNode(ambientLightNode)
  }

  private func updateStudioLightingForTheme() {
    let isDark = (theme.appearanceMode == .dark)
    keyLightNode.light?.color = isDark
      ? NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.88, alpha: 1.0)
      : NSColor(calibratedRed: 1.0, green: 0.98, blue: 0.94, alpha: 1.0)
    keyLightNode.light?.intensity = isDark ? 880 : 980
    fillLightNode.light?.color = isDark
      ? NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.96, alpha: 1.0)
      : NSColor(calibratedRed: 0.99, green: 0.96, blue: 0.90, alpha: 1.0)
    fillLightNode.light?.intensity = isDark ? 360 : 480
    rimLightNode.light?.color = isDark
      ? NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.52, alpha: 1.0)
      : NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.78, alpha: 1.0)
    rimLightNode.light?.intensity = isDark ? 640 : 420
    ambientLightNode.light?.intensity = isDark ? 420 : 520
    requestSceneRender()
  }

  // MARK: - Manifest models

  private func modelURL(named relativePath: String, in directories: [URL]) -> URL? {
    for directory in directories {
      if let url = PackPathSecurity.resolveSafeURL(relativePath: relativePath, inside: directory),
         FileManager.default.fileExists(atPath: url.path) { return url }
    }
    return nil
  }

  func clearModel() {
    model?.removeFromParentNode()
    model = nil
    modelURL = nil
    modelSpec = nil
    sockets.removeAll()
    mounted.removeAll()
    requestSceneRender()
  }

  public func updateModel3D(_ spec: Model3DRigSpec?, baseDirectories: [URL]) {
    guard let spec, let asset = spec.modelAsset,
          let url = modelURL(named: asset, in: baseDirectories) else {
      if model != nil { clearModel() }
      return
    }
    guard url != modelURL || modelSpec != spec else { return }
    clearModel()
    guard let imported = try? SCNScene(url: url, options: nil) else { return }
    let root = imported.rootNode.clone()
    let scale = CGFloat(spec.scale)
    root.scale = SCNVector3(root.scale.x * scale, root.scale.y * scale, root.scale.z * scale)
    motionNode.addChildNode(root)
    model = root
    modelURL = url
    modelSpec = spec
    sockets = spec.boneSlots.compactMapValues { root.childNode(withName: $0, recursively: true) }
    requestSceneRender()
  }

  func updateAttachments(_ equipped: [String: String], catalog: [String: AttachmentItemSpec], baseDirectories: [URL]) {
    for slot in Array(mounted.keys) where equipped[slot] == nil {
      mounted.removeValue(forKey: slot)?.node.removeFromParentNode()
    }
    for (slot, id) in equipped {
      let item = catalog[id] ?? catalog.values.first { $0.asset == id }
      guard let item, let socket = sockets[slot], item.slotId == slot,
            let url = modelURL(named: item.asset, in: baseDirectories),
            ["scn", "usdz", "usd", "usda", "usdc", "dae"].contains(url.pathExtension.lowercased()) else {
        mounted.removeValue(forKey: slot)?.node.removeFromParentNode()
        continue
      }
      guard mounted[slot]?.url != url else { continue }
      mounted.removeValue(forKey: slot)?.node.removeFromParentNode()
      guard let imported = try? SCNScene(url: url, options: nil) else { continue }
      let node = imported.rootNode.clone()
      socket.addChildNode(node)
      mounted[slot] = (url, node)
    }
  }

  public func updateVisualOverrides(_ overrides: FormVisualOverrides?, baseDirectories: [URL]) {
    customTouchCursor = overrides?.touchCursor.flatMap { buildCustomCursor(spec: $0, baseDirectories: baseDirectories) }
    customGrabCursor = overrides?.grabCursor.flatMap { buildCustomCursor(spec: $0, baseDirectories: baseDirectories) }
    window?.invalidateCursorRects(for: self)
  }

  private func buildCustomCursor(spec: CustomCursorSpec, baseDirectories: [URL]) -> NSCursor? {
    let fm = FileManager.default
    let candidates = [spec.asset, "images/\(spec.asset)"]
    for dir in baseDirectories {
      for rel in candidates {
        if let safeURL = PackPathSecurity.resolveSafeURL(relativePath: rel, inside: dir),
           fm.fileExists(atPath: safeURL.path),
           let raw = NSImage(contentsOf: safeURL) {
          let dim = CGFloat(spec.pointSize)
          let scaled = NSImage(size: NSSize(width: dim, height: dim))
          scaled.lockFocus()
          raw.draw(in: NSRect(x: 0, y: 0, width: dim, height: dim), from: .zero, operation: .sourceOver, fraction: 1.0)
          scaled.unlockFocus()
          return NSCursor(image: scaled, hotSpot: NSPoint(x: dim * CGFloat(spec.hotSpotX), y: dim * CGFloat(spec.hotSpotY)))
        }
      }
    }
    return nil
  }

  private var activeTouchCursor: NSCursor { customTouchCursor ?? .openHand }
  private var activeGrabCursor: NSCursor { customGrabCursor ?? .closedHand }

  // MARK: - PetRenderer Protocol Implementation

  public func apply(state: ComposedActorState) {
    let isNewLiveRevision = (state.stateRevision > 0 && state.stateRevision != lastAppliedRevision)

    let nextBubble = state.bubble?.resolvedText
    if nextBubble != hudOverlay.bubbleText {
      if (hudOverlay.bubbleText == nil || hudOverlay.bubbleText?.isEmpty == true) && !(nextBubble?.isEmpty ?? true) {
        hudOverlay.bubbleAlpha = 0.0
      } else if nextBubble == nil || nextBubble?.isEmpty == true {
        hudOverlay.bubbleAlpha = 0.0
      }
      hudOverlay.bubbleText = nextBubble
    }

    let nextMotion = state.motion?.resolvedIntent
    if isNewLiveRevision, let nextMotion, nextMotion != lastMotionIntent {
      triggerJellyImpulse(strength: 0.36)
    }
    lastMotionIntent = nextMotion
    if state.stateRevision > 0 {
      lastAppliedRevision = state.stateRevision
    }

    if let audioURL = state.oneShotAudioURL {
      if let pose = state.pose, pose.recipe.audioKey != nil {
        let bypass = (NativeAudioPlayer.shared.explicitUserAudioIntent == pose.resolvedIntent)
        _ = NativeAudioPlayer.shared.startDance(url: audioURL, ignoreContextSilence: bypass, looping: pose.recipe.looping)
      } else {
        NativeAudioPlayer.shared.play(url: audioURL)
      }
    }

    requestSceneRender()
  }

  public func tick(dt: TimeInterval, blackboard: any ContextBlackboard) {
    let clampedDt = min(0.05, max(0.001, dt))
    var motionChanged = false

    // 1. Bubble entrance fade
    if let text = hudOverlay.bubbleText, !text.isEmpty, hudOverlay.bubbleAlpha < 0.999 {
      hudOverlay.bubbleAlpha = min(1.0, hudOverlay.bubbleAlpha + CGFloat(clampedDt) * 5.2)
    }

    guard model != nil else { return }

    // 4. Damped harmonic jelly spring
    if abs(squashPos) > 0.0015 || abs(squashVel) > 0.0015 {
      let dtCG = CGFloat(clampedDt)
      let accel = -260.0 * squashPos - 14.5 * squashVel
      squashVel += accel * dtCG
      squashPos += squashVel * dtCG
      if abs(squashPos) < 0.0015 && abs(squashVel) < 0.004 {
        squashPos = 0
        squashVel = 0
      }
      motionChanged = true
    }

    // 5. 60fps 3D Scruff Pendulum Spring when lifted
    let lifted = blackboard.value(for: BlackboardKey.isLifted(actorId: actorId))?.boolValue ?? false
    let dragVx = CGFloat(blackboard.value(for: BlackboardKey.dragVelocityX(actorId: actorId))?.doubleValue ?? 0.0)
    if lifted != isLiftedState {
      isLiftedState = lifted
      motionChanged = true
    }
    if lifted || abs(pendulumAngle) > 0.0015 || abs(pendulumVel) > 0.003 {
      let dtCG = CGFloat(clampedDt)
      let targetAngle: CGFloat = lifted ? max(-0.46, min(0.46, -dragVx * 0.00048)) : 0.0
      let k: CGFloat = lifted ? 155.0 : 210.0
      let d: CGFloat = lifted ? 12.5 : 16.0
      let accel = k * (targetAngle - pendulumAngle) - d * pendulumVel
      pendulumVel += accel * dtCG
      pendulumAngle += pendulumVel * dtCG
      if !lifted && abs(pendulumAngle) < 0.0015 && abs(pendulumVel) < 0.003 {
        pendulumAngle = 0
        pendulumVel = 0
      }
      motionChanged = true
    }

    if motionChanged {
      let wide = max(0.75, 1 + squashPos * 0.20)
      motionNode.scale = SCNVector3(wide, max(0.75, 1 - squashPos * 0.20), wide)
      motionNode.eulerAngles.z = pendulumAngle
      requestSceneRender()
    }

    // 7. Hover `+` button on desktop stage
    if showsLeftQuickAdd, let win = window {
      let mouse = NSEvent.mouseLocation
      let inside = win.frame.contains(mouse)
      let target: CGFloat = (inside && !didDrag) ? 1.0 : 0.0
      if abs(hudOverlay.quickAddAlpha - target) > 0.01 {
        hudOverlay.quickAddAlpha += (target - hudOverlay.quickAddAlpha) * min(1.0, CGFloat(clampedDt) * 16.0)
      }
      let local = NSPoint(x: mouse.x - win.frame.minX, y: mouse.y - win.frame.minY)
      let hoverPlus = inside && hudOverlay.leftQuickAddRect.insetBy(dx: -4, dy: -4).contains(local)
      if hoverPlus != hudOverlay.quickAddHovered {
        hudOverlay.quickAddHovered = hoverPlus
      }
    }

  }

  private func requestSceneRender() {
    scnView.needsDisplay = true
    if !pendingDrawCommitCallbacks.isEmpty {
      DispatchQueue.main.async { [weak self] in
        self?.drainDrawCommitCallbacks()
      }
    }
  }

  public func triggerJellyImpulse(strength: CGFloat = 0.40) {
    squashPos = max(squashPos, strength)
    squashVel += strength * 2.6
    requestSceneRender()
  }

  public func resetTransientVisualState() {
    hudOverlay.bubbleText = nil
    hudOverlay.bubbleAlpha = 0
    hudOverlay.quickAddAlpha = 0
    hudOverlay.quickAddHovered = false
    squashPos = 0
    squashVel = 0
    pendulumAngle = 0
    pendulumVel = 0
    isLiftedState = false
    motionNode.scale = SCNVector3(1, 1, 1)
    motionNode.eulerAngles.z = 0
    requestSceneRender()
  }

  public func notifyAfterNextDraw(_ callback: @escaping @MainActor () -> Void) {
    pendingDrawCommitCallbacks.append(callback)
    requestSceneRender()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
      self?.drainDrawCommitCallbacks()
    }
  }

  private func drainDrawCommitCallbacks() {
    guard !pendingDrawCommitCallbacks.isEmpty else { return }
    let cbs = pendingDrawCommitCallbacks
    pendingDrawCommitCallbacks.removeAll()
    for cb in cbs { cb() }
  }

  public func hitTest(localPoint: CorePoint, for actorId: String) -> String? {
    guard actorId == self.actorId else { return nil }
    let pt = NSPoint(x: localPoint.x, y: localPoint.y)
    if pt.x < minimumHitX { return nil }
    if showsLeftQuickAdd && hudOverlay.quickAddAlpha > 0.1 && hudOverlay.leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(pt) {
      return "control.leftQuickAdd"
    }
    guard model != nil else { return nil }
    let bodyRect = bounds.insetBy(dx: bounds.width * 0.14, dy: bounds.height * 0.08)
    return bodyRect.contains(pt) ? "body" : nil
  }

  public func showChoicePrompt(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {
    clearChoicePrompt()
    activeChoice = (spec, onSelect)
    hudOverlay.bubbleText = spec.title
    hudOverlay.bubbleAlpha = 1.0
    let count = spec.options.count
    guard count > 0 else { return }
    let btnW: CGFloat = min(76, (bounds.width - 16) / CGFloat(count) - 4)
    let totalW = CGFloat(count) * btnW + CGFloat(max(0, count - 1)) * 6
    let startX = (bounds.width - totalW) / 2
    for (idx, opt) in spec.options.enumerated() {
      let btn = NSButton(title: opt.label, target: self, action: #selector(handleChoiceButton(_:)))
      btn.bezelStyle = .rounded
      btn.controlSize = .small
      btn.identifier = NSUserInterfaceItemIdentifier(opt.id)
      btn.frame = NSRect(x: startX + CGFloat(idx) * (btnW + 6), y: 6, width: btnW, height: 22)
      addSubview(btn)
      choiceButtons.append(btn)
    }
  }

  public func clearChoicePrompt() {
    for btn in choiceButtons { btn.removeFromSuperview() }
    choiceButtons.removeAll()
    activeChoice = nil
  }

  @objc private func handleChoiceButton(_ sender: NSButton) {
    guard let optId = sender.identifier?.rawValue, let active = activeChoice else { return }
    clearChoicePrompt()
    active.onSelect(optId)
  }

  // MARK: - Native Pointer, Zero-Drift Drag & Hollow Clay Cursor

  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  public override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    for btn in choiceButtons where btn.frame.contains(local) { return btn }
    if hitTest(localPoint: CorePoint(x: local.x, y: local.y), for: actorId) != nil {
      return self
    }
    return nil
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let old = customTrackingArea { removeTrackingArea(old) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    customTrackingArea = area
  }

  public override func resetCursorRects() {
    super.resetCursorRects()
    let hitRect = NSRect(x: minimumHitX, y: 0, width: max(0, bounds.width - minimumHitX), height: bounds.height)
    if hitRect.width > 0 {
      addCursorRect(hitRect, cursor: didDrag ? activeGrabCursor : activeTouchCursor)
    }
  }

  public override func cursorUpdate(with event: NSEvent) {
    applyClayCursor(for: convert(event.locationInWindow, from: nil))
  }

  public override func mouseEntered(with event: NSEvent) {
    isPointerInsidePet = true
    applyClayCursor(for: convert(event.locationInWindow, from: nil))
  }

  public override func mouseMoved(with event: NSEvent) {
    applyClayCursor(for: convert(event.locationInWindow, from: nil))
  }

  public override func mouseExited(with event: NSEvent) {
    isPointerInsidePet = false
    if !didDrag { NSCursor.arrow.set() }
  }

  private func applyClayCursor(for localPoint: NSPoint) {
    if didDrag { activeGrabCursor.set(); return }
    if showsLeftQuickAdd && hudOverlay.quickAddAlpha > 0.15 && hudOverlay.leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(localPoint) {
      NSCursor.pointingHand.set()
      return
    }
    if hitTest(localPoint: CorePoint(x: localPoint.x, y: localPoint.y), for: actorId) != nil {
      activeTouchCursor.set()
    } else {
      NSCursor.arrow.set()
    }
  }

  public func lockGrabAnchorToScruff() {
    grabOffsetInPanel = NSPoint(x: bounds.width * 0.5, y: bounds.height * 0.72)
  }

  public override func mouseDown(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    if showsLeftQuickAdd && hudOverlay.quickAddAlpha > 0.2 && hudOverlay.leftQuickAddRect.insetBy(dx: -5, dy: -5).contains(local) {
      pressedQuickAdd = true
      return
    }
    pressedQuickAdd = false
    didDrag = false
    mouseDownScreen = NSEvent.mouseLocation
    if let win = window {
      grabOffsetInPanel = NSPoint(
        x: mouseDownScreen.x - win.frame.minX,
        y: mouseDownScreen.y - win.frame.minY
      )
    }
    activeGrabCursor.set()
  }

  public override func mouseDragged(with event: NSEvent) {
    if pressedQuickAdd { return }
    let cur = NSEvent.mouseLocation
    let dx = cur.x - mouseDownScreen.x
    let dy = cur.y - mouseDownScreen.y
    if !didDrag && hypot(dx, dy) > 6.0 {
      didDrag = true
      activeGrabCursor.set()
      onDragStart?(cur)
    }
    if didDrag {
      let targetOrigin = NSPoint(
        x: round(cur.x - grabOffsetInPanel.x),
        y: round(cur.y - grabOffsetInPanel.y)
      )
      if let onDragToOrigin {
        onDragToOrigin(targetOrigin)
      } else {
        onDragMoved?(dx, dy)
      }
      onDragSample?(cur)
      mouseDownScreen = cur
    }
  }

  public override func mouseUp(with event: NSEvent) {
    if pressedQuickAdd {
      pressedQuickAdd = false
      let local = convert(event.locationInWindow, from: nil)
      if hudOverlay.leftQuickAddRect.insetBy(dx: -6, dy: -6).contains(local) {
        onTapLeftQuickAdd?()
      }
      return
    }
    if didDrag {
      didDrag = false
      if isPointerInsidePet { activeTouchCursor.set() } else { NSCursor.arrow.set() }
      onDragEnded?(NSEvent.mouseLocation)
      return
    }
    if isPointerInsidePet { activeTouchCursor.set() }
    onTapActor?(actorId, event.clickCount)
  }

  public override func rightMouseUp(with event: NSEvent) {
    onRightClick?(event)
  }

}
