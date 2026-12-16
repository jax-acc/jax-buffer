import Cocoa
import PetCore

extension CoreRect {
  init(_ rect: NSRect) {
    self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
  }
}

@MainActor
extension ComposedActorState {
  func applyingPreviewEquipment(from kernel: PetKernel) -> Self {
    let profile = kernel.stateStore.profile
    guard actorId == ActorRef.primaryPet.id, formId == profile.activeFormId,
          !profile.unlockedFormIds.contains(formId),
          let defaults = kernel.packRegistry.progressionGraph.transitions.first(where: { $0.toFormId == formId })?.unlockEquipment
    else { return self }
    let equipment = defaults.merging(equippedAttachments) { _, equipped in equipped }
    guard equipment != equippedAttachments else { return self }
    return Self(actorId: actorId, formId: formId, anchor: anchor, pose: pose, motion: motion, bubble: bubble,
                transition: transition, stateRevision: stateRevision, restartsPose: restartsPose, oneShotAudioURL: oneShotAudioURL,
                equippedAttachments: equipment, activeTracks: activeTracks)
  }
}

/// Hot-switchable L6 rendering backend mode (zero changes to L1~L5 PetCore!).
public enum PetRendererMode: String, Sendable, Equatable {
  case layered25D = "2.5d"
  case sceneKit3D = "3d_scenekit"

  public init(rawSetting: String) {
    self = (rawSetting == Self.sceneKit3D.rawValue) ? .sceneKit3D : .layered25D
  }
}

/// Pure deterministic 60fps gravity freefall kinematics used by `#17` midair pickup drop.
public struct GravityFallKinematics: Sendable, Equatable {
  public static let gravityPtPerSec2: CGFloat = 2300.0
  public static let horizontalDragPerSec: CGFloat = 2.6
  public static let minDropThresholdPt: CGFloat = 14.0
  /// Generous open-air gravity drop distance (~0.58s real freefall on 1440p) when released with NO standable window below.
  public static let openAirDropDistancePt: CGFloat = 380.0
  /// When within this altitude (~bottom 1/3 of screen) of the screen bottom floor (and no window is above bottom), snap cleanly onto the bottom floor.
  public static let nearBottomSnapAltitudePt: CGFloat = 480.0

  public struct State: Sendable, Equatable {
    public var x: CGFloat
    public var y: CGFloat
    public var vx: CGFloat
    public var vy: CGFloat
    public var landed: Bool
  }

  public struct PortalStepResult: Sendable, Equatable {
    public let state: State
    public let remainingWraps: Int
    /// Non-nil (`1`, `2`, `3`) on the exact frame Naiwa plunges past the bottom edge and bursts back out of the top bezel!
    public let wrappedPassIndex: Int?
  }

  public static func step(
    _ state: State,
    dt: CGFloat,
    floorY: CGFloat,
    minX: CGFloat,
    maxX: CGFloat
  ) -> State {
    guard !state.landed else { return state }
    let clampedDt = max(0.001, min(0.05, dt))
    let nextVy = state.vy - gravityPtPerSec2 * clampedDt
    let avgVy = 0.5 * (state.vy + nextVy)
    let drag = CGFloat(exp(-Double(horizontalDragPerSec * clampedDt)))
    let nextVx = state.vx * drag
    var nextX = state.x + 0.5 * (state.vx + nextVx) * clampedDt
    if nextX < minX {
      nextX = minX
    } else if nextX > maxX {
      nextX = maxX
    }
    let rawNextY = state.y + avgVy * clampedDt
    if rawNextY <= floorY && nextVy <= 0 {
      return State(x: nextX, y: floorY, vx: 0, vy: nextVy, landed: true)
    }
    return State(x: nextX, y: rawNextY, vx: nextVx, vy: nextVy, landed: false)
  }

  /// Pure deterministic 60fps gravity step supporting multi-loop vertical screen portal wrapping:
  /// while `remainingWraps > 0`, plunges cleanly past `wrapBottomY` and re-emerges from `wrapTopY`
  /// at capped comedic terminal velocity (`maxTerminalFallSpeed`) so every pass is crisp and readable;
  /// once `remainingWraps == 0`, impacts solidly onto `floorY`!
  public static func stepWithVerticalPortals(
    _ state: State,
    dt: CGFloat,
    floorY: CGFloat,
    minX: CGFloat,
    maxX: CGFloat,
    remainingWraps: Int,
    totalWraps: Int,
    wrapBottomY: CGFloat,
    wrapTopY: CGFloat,
    maxTerminalFallSpeed: CGFloat = 1280.0
  ) -> PortalStepResult {
    guard !state.landed else {
      return PortalStepResult(state: state, remainingWraps: remainingWraps, wrappedPassIndex: nil)
    }
    guard remainingWraps > 0 else {
      let clampedState = State(
        x: state.x,
        y: state.y,
        vx: state.vx,
        vy: max(-maxTerminalFallSpeed * 1.15, state.vy),
        landed: false
      )
      let next = step(clampedState, dt: dt, floorY: floorY, minX: minX, maxX: maxX)
      return PortalStepResult(state: next, remainingWraps: 0, wrappedPassIndex: nil)
    }

    let clampedDt = max(0.001, min(0.05, dt))
    let nextVy = max(-maxTerminalFallSpeed, state.vy - gravityPtPerSec2 * clampedDt)
    let avgVy = 0.5 * (state.vy + nextVy)
    let drag = CGFloat(exp(-Double(horizontalDragPerSec * clampedDt)))
    let nextVx = state.vx * drag
    let nextX = min(max(state.x + 0.5 * (state.vx + nextVx) * clampedDt, minX), maxX)
    let rawNextY = state.y + avgVy * clampedDt

    if rawNextY <= wrapBottomY && nextVy <= 0 {
      let nextRemaining = remainingWraps - 1
      let passIdx = max(1, totalWraps - nextRemaining)
      let wrapped = State(
        x: nextX,
        y: wrapTopY,
        vx: nextVx * 0.7,
        vy: min(-780.0, nextVy),
        landed: false
      )
      return PortalStepResult(state: wrapped, remainingWraps: nextRemaining, wrappedPassIndex: passIdx)
    }
    return PortalStepResult(
      state: State(x: nextX, y: rawNextY, vx: nextVx, vy: nextVy, landed: false),
      remainingWraps: remainingWraps,
      wrappedPassIndex: nil
    )
  }
}

/// Pure deterministic full-screen angled roaming & horizontal left↔right screen portal wrap kinematics.
public struct DesktopRoamKinematics: Sendable, Equatable {
  public static let minDiagonalSlope: CGFloat = 0.22
  public static let maxDiagonalSlope: CGFloat = 0.56

  /// Picks a genuine diagonal roaming vector (`|dY/dX| ∈ [0.22, 0.56]`, `~12°..30°`) and a generous
  /// straight-leg travel distance (`>= 480pt`) so Naiwa explores the full screen and NEVER turns around after 2 steps!
  public static func pickNextDiagonalLeg(
    currentY: CGFloat,
    minY: CGFloat,
    maxY: CGFloat,
    screenWidth: CGFloat
  ) -> (slopeY: CGFloat, legDistancePt: CGFloat) {
    let spanY = max(1.0, maxY - minY)
    let normY = (currentY - minY) / spanY
    let absSlope = CGFloat.random(in: minDiagonalSlope...maxDiagonalSlope)
    let sign: CGFloat
    if normY < 0.22 {
      sign = 1.0
    } else if normY > 0.78 {
      sign = -1.0
    } else {
      sign = Bool.random() ? 1.0 : -1.0
    }
    let minLeg = max(480.0, screenWidth * 0.36)
    let maxLeg = max(minLeg + 220.0, screenWidth * 0.58)
    return (slopeY: sign * absSlope, legDistancePt: CGFloat.random(in: minLeg...maxLeg))
  }

  /// Seamless left↔right horizontal screen portal wrap-around:
  /// once Naiwa's body walks completely past the left bezel (`sf.minX - 0.76 * w`), warps to the right bezel
  /// (`sf.maxX - 0.24 * w`) so she smoothly walks in from the opposite side (and vice versa!).
  public static func stepHorizontalWrap(
    nextX: CGFloat,
    deltaX: CGFloat,
    panelWidth: CGFloat,
    screenFrame: NSRect
  ) -> (originX: CGFloat, wrappedExitedLeft: Bool?) {
    let leftExitX = screenFrame.minX - panelWidth * 0.76
    let rightExitX = screenFrame.maxX - panelWidth * 0.24
    if deltaX < 0 && nextX <= leftExitX {
      return (rightExitX, true)
    }
    if deltaX > 0 && nextX >= rightExitX {
      return (leftExitX, false)
    }
    return (nextX, nil)
  }
}

/// Minimal click-through soft butter-cream glow indicator rendered right along a standable window's top edge
/// while dragging Naiwa overhead, giving immediate visual clarity that releasing will perch on that window.
@MainActor
private final class WindowDropIndicatorPanel: NSPanel {
  static let hintLabelText = "松手坐这里"
  static let barCenterLocalY: CGFloat = 8.0

  private let pillLayer = CALayer()
  private let coreLayer = CALayer()

  init() {
    let size = NSSize(width: 136, height: 42)
    super.init(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    acceptsMouseMovedEvents = true
    level = WindowLayerRole.flightFX.level
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    ignoresMouseEvents = true
    hidesOnDeactivate = false

    let host = NSView(frame: NSRect(origin: .zero, size: size))
    host.wantsLayer = true
    let root = host.layer!
    root.masksToBounds = false

    // Soft warm butter-cream outer glow bar centered at y = 8pt (hugs the targeted window top edge)
    pillLayer.frame = CGRect(x: 10, y: 4, width: size.width - 20, height: 8)
    pillLayer.cornerRadius = 4.0
    pillLayer.backgroundColor = NSColor(calibratedRed: 0.99, green: 0.89, blue: 0.45, alpha: 0.78).cgColor
    pillLayer.shadowColor = NSColor(calibratedRed: 0.99, green: 0.86, blue: 0.36, alpha: 0.95).cgColor
    pillLayer.shadowOpacity = 0.85
    pillLayer.shadowRadius = 6.0
    pillLayer.shadowOffset = .zero
    root.addSublayer(pillLayer)

    // Crisp creamy core highlight line
    coreLayer.frame = CGRect(x: 18, y: 6.5, width: size.width - 36, height: 3.0)
    coreLayer.cornerRadius = 1.5
    coreLayer.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.98, blue: 0.88, alpha: 0.96).cgColor
    root.addSublayer(coreLayer)

    // Restrained Pure-Clay magnetic affordance pill right above the glow beam ("松手坐这里")
    let badgeW: CGFloat = 82
    let badgeH: CGFloat = 20
    let badge = NSView(frame: NSRect(x: round((size.width - badgeW) * 0.5), y: 17, width: badgeW, height: badgeH))
    badge.wantsLayer = true
    if let badgeLayer = badge.layer {
      badgeLayer.cornerRadius = badgeH * 0.5
      badgeLayer.backgroundColor = NSColor(calibratedRed: 0.985, green: 0.955, blue: 0.89, alpha: 0.95).cgColor
      badgeLayer.borderColor = NSColor(calibratedRed: 0.84, green: 0.66, blue: 0.30, alpha: 0.68).cgColor
      badgeLayer.borderWidth = 0.9
      badgeLayer.shadowColor = NSColor(calibratedRed: 0.22, green: 0.16, blue: 0.08, alpha: 0.24).cgColor
      badgeLayer.shadowOpacity = 1.0
      badgeLayer.shadowRadius = 4.0
      badgeLayer.shadowOffset = CGSize(width: 0, height: -1.5)
    }

    let label = NSTextField(labelWithString: Self.hintLabelText)
    label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    label.textColor = NSColor(calibratedRed: 0.27, green: 0.21, blue: 0.13, alpha: 1.0)
    label.alignment = .center
    label.frame = NSRect(x: 0, y: 3, width: badgeW, height: 14)
    badge.addSubview(label)
    host.addSubview(badge)

    contentView = host
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Window identity complements the process-wide press token. A second actor may
/// never inherit a pickup, and ordering out an unrelated panel cannot cancel it.
@MainActor
final class DesktopPointerRouting {
  static let shared = DesktopPointerRouting()
  private let input = DesktopInputOwnershipController.shared
  private weak var source: NSWindow?
  private var pressGeneration: UInt64?
  private var dragBaseline: Int?
  private var localMonitor: Any?
  private var globalMonitor: Any?

  func install() {
    guard localMonitor == nil else { return }
    let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .keyDown]
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      self?.observe(event, external: false)
      return event
    }
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      self?.observe(event, external: true)
    }
  }

  func uninstall() {
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    localMonitor = nil
    globalMonitor = nil
    release(.hide)
  }

  private func observe(_ event: NSEvent, external: Bool) {
    switch event.type {
    case .leftMouseDown:
      // A mouse-up consumed by a native tracking loop must not poison a new sequence.
      if input.isPressed { release(.cancel) }
      if external {
        dragBaseline = NSPasteboard(name: .drag).changeCount
        press(.none, in: nil)
      } else if !(event.window is ActorSlotPanel || event.window is NaiwaQuickMenuPanel
                    || event.window is NaiwaQuickSecondaryPanel) {
        press(.none, in: event.window)
      }
    case .leftMouseDragged where external:
      // A selection, resize, or window drag has no new drag pasteboard.
      guard let dragBaseline, input.owner == .none else { return }
      let board = NSPasteboard(name: .drag)
      guard board.changeCount != dragBaseline,
            board.availableType(from: [.fileURL, .URL, .string, .png, .tiff]) != nil else { return }
      self.dragBaseline = nil
      pressGeneration = input.beginDrag(.externalFileDrag)
    case .leftMouseUp:
      // The dragging source consumes its own token in endedAt after classifying
      // the native operation. Releasing it here would turn a drop into a cancel.
      if input.owner == .internalCardDrag {
        stopActorCapture()
      } else if input.owner == .petPickupDrag {
        // The actor delivers a matching up before retiring its generation.
        if external || event.window !== source { release(.cancel) }
      } else {
        release(.mouseUp)
      }
    case .keyDown where event.keyCode == 53:
      release(.escape)
    default:
      break
    }
  }

  /// AppKit tracking loops (e.g. a slider) can consume the up event before a
  /// monitor sees it. Only reconcile sequences started here, never retire a
  /// native card source before its terminal draggingSession callback.
  func reconcileButtonState(isLeftPressed: Bool) {
    guard !isLeftPressed, let pressGeneration, input.isPressed,
          input.generation == pressGeneration, input.owner != .internalCardDrag else { return }
    release(input.owner == .petPickupDrag ? .cancel : .mouseUp)
  }

  func panelEvent(_ event: NSEvent, in window: NSWindow) {
    switch event.type {
    case .leftMouseDown:
      let hit = window.contentView?.hitTest(event.locationInWindow)
      // An unclaimed card press locks routing but can be promoted by the native
      // drag source only after crossing its drag threshold.
      let owner: DesktopInputOwnership
      if hit is any PetInternalDragSource {
        owner = .none
      } else if hit is QuickCardDragNSView, NaiwaQuickMenuPanel.isPointInHeaderDragZone(event.locationInWindow) {
        owner = .panelHeaderDrag
      } else {
        owner = .panelButtonPress
      }
      press(owner, in: window)
    case .leftMouseUp:
      if input.owner != .internalCardDrag { release(.mouseUp, from: window) }
    case .keyDown where event.keyCode == 53:
      release(.escape)
    default:
      break
    }
  }

  func press(_ owner: DesktopInputOwnership, in window: NSWindow?, bodyHit: Bool = false) {
    guard !input.isPressed else { return }
    input.mouseDown(owner, insideFrame: bodyHit, committedBodyHit: bodyHit)
    source = window
    pressGeneration = input.generation
    if owner == .panelButtonPress || owner == .panelHeaderDrag || owner == .none {
      stopActorCapture()
    }
  }

  func ownsPickup(_ actor: ActorSlotPanel) -> Bool {
    input.owner == .petPickupDrag && source === actor && pressGeneration == input.generation
  }

  func release(_ reason: DesktopInputOwnershipController.ReleaseReason, from window: NSWindow? = nil) {
    if let window {
      let hidingDropTarget = window is ActorSlotPanel && input.owner == .externalFileDrag
      guard hidingDropTarget || window === source else {
        if reason != .mouseUp, let actor = window as? ActorSlotPanel {
          actor.petView.cancelActivePickup()
        }
        return
      }
    }
    let actor = source as? ActorSlotPanel
    dragBaseline = nil
    source = nil
    pressGeneration = nil
    if input.isPressed { input.release(reason) }
    if reason != .mouseUp { actor?.petView.cancelActivePickup() }
    stopActorCapture()
  }

  private func stopActorCapture() {
    for case let actor as ActorSlotPanel in NSApp.windows where actor.isVisible && !actor.ignoresMouseEvents {
      actor.ignoresMouseEvents = true
    }
  }
}

/// Thin non-activating floating borderless panel hosting one actor slot on screen.
/// Hot-swaps cleanly between `LayeredPetView` (2.5D PNG) and lazy `SceneKitPetView` (native 3D Metal).
@MainActor
final class ActorSlotPanel: NSPanel {
  let actorId: String
  let petView: LayeredPetView
  private(set) var sceneKitView: SceneKitPetView?
  private(set) var rendererMode: PetRendererMode = .layered25D

  var onTapActor: ((_ actorId: String, _ clickCount: Int) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onTapActorZone: ((_ actorId: String, _ clickCount: Int, _ zone: PetBodyZone) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onDragStart: ((_ screenPoint: NSPoint) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onDragToOrigin: ((_ targetOrigin: NSPoint) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onDragMoved: ((_ dx: CGFloat, _ dy: CGFloat) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onDragSample: ((_ screenPoint: NSPoint) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onDragEnded: ((_ screenPoint: NSPoint) -> Void)? {
    didSet { syncCallbacks() }
  }
  var onTapLeftQuickAdd: (() -> Void)? {
    didSet { syncCallbacks() }
  }
  var onRightClick: ((NSEvent) -> Void)? {
    didSet { syncCallbacks() }
  }

  init(
    size: NSSize, actorId: String, showsLeftQuickAdd: Bool,
    packRegistry: PackRegistry, initialMode: PetRendererMode = .layered25D
  ) {
    self.actorId = actorId
    self.petView = LayeredPetView(frame: NSRect(origin: .zero, size: size), actorId: actorId)
    self.petView.registryDidChange(packRegistry)
    self.petView.showsLeftQuickAdd = showsLeftQuickAdd
    self.petView.visualURLResolver = { [weak packRegistry] in packRegistry?.resolveSafeVisualURL(named: $0) }
    self.petView.pluginAssetOwner = { [weak packRegistry] in packRegistry?.pluginAudioOwner(for: $0) }
    super.init(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    acceptsMouseMovedEvents = true
    level = WindowLayerRole.level(for: .desktop(.petActor))
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    // Start click-through by default; zero-latency pointer sync enables mouse events ONLY over
    // Naiwa's exact visible pixel silhouette (or visible quick-add / choice buttons / active drags).
    ignoresMouseEvents = true
    contentView = petView
    petView.onPresentedHitGeometryChanged = { [weak self] in self?.refreshPassiveCapture() }
    if initialMode == .sceneKit3D {
      setRendererMode(.sceneKit3D)
    }
  }

  /// Set `true` while offscreen prewarming or invisible so pointer sync never re-enables mouse capture.
  var isMouseInteractionSuspended: Bool = false {
    didSet {
      if isMouseInteractionSuspended {
        DesktopPointerRouting.shared.release(.hide, from: self)
        ignoresMouseEvents = true
      }
    }
  }

  override func cancelOperation(_ sender: Any?) {
    DesktopPointerRouting.shared.release(.cancel, from: self)
    super.cancelOperation(sender)
  }

  override func orderOut(_ sender: Any?) {
    DesktopPointerRouting.shared.release(.hide, from: self)
    ignoresMouseEvents = true
    super.orderOut(sender)
  }

  /// True when `localPoint` (in panel coordinates) lies on Naiwa's actual visible silhouette,
  /// visible quick-add button, or visible choice buttons.
  func hasInteractiveHit(at localPoint: NSPoint) -> Bool {
    guard !isMouseInteractionSuspended, alphaValue >= 0.05, petView.flightOverride == nil else {
      return false
    }
    if rendererMode == .sceneKit3D, let v3 = sceneKitView {
      return v3.hitTest(localPoint: CorePoint(x: localPoint.x, y: localPoint.y), for: actorId) != nil
    }
    return petView.hasInteractiveHit(at: localPoint)
  }

  /// A frame can change under a stationary pointer between input ticks. Drop
  /// the previous capture as the new pixels appear, then recheck on mask commit.
  /// Existing presses and native drag sessions retain their own routing.
  private func refreshPassiveCapture() {
    guard rendererMode == .layered25D, !petView.isPointerPressActive,
          !DesktopInputOwnershipController.shared.isPressed else { return }
    guard isVisible else {
      if !ignoresMouseEvents { ignoresMouseEvents = true }
      return
    }
    let point = NSEvent.mouseLocation
    guard frame.contains(point) else {
      if !ignoresMouseEvents { ignoresMouseEvents = true }
      return
    }
    let capture = NSEvent.pressedMouseButtons & 1 == 0
      && hasInteractiveHit(at: convertPoint(fromScreen: point))
    if ignoresMouseEvents == capture { ignoresMouseEvents = !capture }
  }

  /// Compact 10pt approach halo around Naiwa's visible silhouette ONLY while an external left-button
  /// drag-to-feed session is in flight, giving macOS Drag Manager clean entry into `NSDraggingDestination`
  /// without ever blocking desktop clicks during normal pointer movement.
  private func isNearDropSilhouette(at localPoint: NSPoint, bodyHit: Bool) -> Bool {
    guard !isMouseInteractionSuspended, alphaValue >= 0.05, petView.flightOverride == nil else {
      return false
    }
    guard petView.acceptsExternalDropFeed else { return false }
    if rendererMode == .sceneKit3D { return bodyHit }
    if bodyHit { return true }
    let sil = petView.currentInteractiveSilhouetteBoundingRect
    guard !sil.isEmpty else { return false }
    return sil.insetBy(dx: -10, dy: -10).contains(localPoint)
  }

  /// The destination callback is itself proof of a real native drag (including
  /// one that started before our global event monitor was installed).
  func acceptExternalDrop(at point: NSPoint) -> Bool {
    let input = DesktopInputOwnershipController.shared
    if input.owner == .none { input.beginDrag(.externalFileDrag) }
    guard input.owner == .externalFileDrag else { return false }
    defer { DesktopPointerRouting.shared.release(.mouseUp) }
    guard frame.contains(point) else { return false }
    let local = convertPoint(fromScreen: point)
    let bodyHit = rendererMode == .sceneKit3D ? hasInteractiveHit(at: local) : petView.geometry.isBodyDropTarget(at: local)
    return input.hitPolicy(
      insideFrame: true, committedBodyHit: bodyHit,
      nearSilhouette: isNearDropSilhouette(at: local, bodyHit: bodyHit)
    ).acceptsDrop
  }

  /// Synchronizes `ignoresMouseEvents` (100% transparent-air click-through outside Naiwa's visible silhouette)
  /// and sculpted hover cursor state at pointer-move latency.
  @discardableResult
  func syncMousePassThroughAndCursor(
    screenMouse: NSPoint,
    isLeftButtonPressed: Bool,
    isAnyButtonPressed: Bool,
    now: TimeInterval = CACurrentMediaTime()
  ) -> Bool {
    guard !isMouseInteractionSuspended, alphaValue >= 0.05, petView.flightOverride == nil else {
      if !ignoresMouseEvents {
        ignoresMouseEvents = true
      }
      _ = petView.syncExternalHoverCursor(
        localPoint: NSPoint(x: -1000, y: -1000),
        isInsideWindow: false,
        isMouseButtonPressed: isAnyButtonPressed,
        now: now
      )
      return false
    }

    let insideFrame = frame.contains(screenMouse)
    let localPt = NSPoint(x: screenMouse.x - frame.minX, y: screenMouse.y - frame.minY)
    let input = DesktopInputOwnershipController.shared
    let pressingOrDraggingPet = DesktopPointerRouting.shared.ownsPickup(self)

    // Single silhouette hit-test per pointer event (skipped completely while already pressing/dragging pet!)
    let precomputedZone: PetBodyZone?
    let hitInteractive: Bool
    if pressingOrDraggingPet || !insideFrame || input.owner == .panelHeaderDrag || input.owner == .panelButtonPress {
      precomputedZone = nil
      hitInteractive = pressingOrDraggingPet
    } else if rendererMode == .layered25D {
      if petView.hasNonBodyInteractiveHit(at: localPt) {
        precomputedZone = nil
        hitInteractive = true
      } else {
        let z = petView.bodyZone(at: localPt)
        precomputedZone = z
        hitInteractive = (z != nil)
      }
    } else {
      precomputedZone = nil
      hitInteractive = hasInteractiveHit(at: localPt)
    }

    let near = input.owner.isDropSession && isLeftButtonPressed && insideFrame
      && isNearDropSilhouette(at: localPt, bodyHit: rendererMode == .sceneKit3D ? hitInteractive : precomputedZone != nil)
    let policy = input.hitPolicy(insideFrame: insideFrame, committedBodyHit: hitInteractive, nearSilhouette: near)
    let shouldIgnore = policy.ignoresMouseEvents
      || (input.owner == .petPickupDrag && !pressingOrDraggingPet)
      || (input.owner == .none && isLeftButtonPressed)

    let wasIgnoring = ignoresMouseEvents
    if ignoresMouseEvents != shouldIgnore {
      ignoresMouseEvents = shouldIgnore
      if wasIgnoring && !shouldIgnore {
        if rendererMode == .layered25D {
          petView.refreshSilhouetteTrackingAndCursorRectsIfNeeded(force: true)
        } else {
          invalidateCursorRects(for: activeRendererView)
        }
      }
    }

    if rendererMode == .layered25D {
      _ = petView.syncExternalHoverCursor(
        localPoint: localPt,
        isInsideWindow: insideFrame && !shouldIgnore,
        isMouseButtonPressed: isAnyButtonPressed,
        now: now,
        precomputedZone: Optional(precomputedZone)
      )
    }
    return !shouldIgnore && (pressingOrDraggingPet || hitInteractive)
  }

  override func sendEvent(_ event: NSEvent) {
    let routing = DesktopPointerRouting.shared
    switch event.type {
    case .leftMouseDown:
      let hit = frame.contains(convertPoint(toScreen: event.locationInWindow))
        && hasInteractiveHit(at: event.locationInWindow)
      guard hit else {
        ignoresMouseEvents = true
        return
      }
      routing.press(.petPickupDrag, in: self, bodyHit: true)
      guard routing.ownsPickup(self) else { return }
    case .leftMouseDragged:
      guard routing.ownsPickup(self) else { return }
    case .leftMouseUp:
      guard routing.ownsPickup(self) else { return }
      if rendererMode == .layered25D, petView.isPointerPressActive, !petView.matchesPickup(event) { return }
      super.sendEvent(event)
      routing.release(.mouseUp, from: self)
      return
    case .keyDown where event.keyCode == 53:
      routing.release(.escape)
    default:
      break
    }
    if rendererMode == .layered25D,
       !ignoresMouseEvents,
       (event.type == .cursorUpdate || event.type == .mouseEntered) {
      petView.reinforceCursorForWindowEvent(event)
    }
    super.sendEvent(event)
  }

  var activeRendererView: NSView {
    (rendererMode == .sceneKit3D) ? (sceneKitView ?? petView) : petView
  }

  func setRendererMode(_ mode: PetRendererMode) {
    guard mode != rendererMode else { return }
    rendererMode = mode
    if mode == .sceneKit3D {
      let v3 = sceneKitView ?? SceneKitPetView(frame: NSRect(origin: .zero, size: frame.size), actorId: actorId)
      v3.frame = NSRect(origin: .zero, size: frame.size)
      v3.theme = petView.theme
      v3.showsLeftQuickAdd = petView.showsLeftQuickAdd
      v3.minimumHitX = petView.minimumHitX
      sceneKitView = v3
      contentView = v3
    } else {
      petView.frame = NSRect(origin: .zero, size: frame.size)
      contentView = petView
    }
    syncCallbacks()
  }

  func applyTheme(_ theme: UIThemeManifest) {
    petView.theme = theme
    sceneKitView?.theme = theme
  }

  func setMinimumHitX(_ value: CGFloat) {
    petView.minimumHitX = value
    sceneKitView?.minimumHitX = value
  }

  func setMinimumHitY(_ value: CGFloat) {
    petView.minimumHitY = value
  }

  func lockGrabAnchorToScruff() {
    petView.lockGrabAnchorToScruff()
    sceneKitView?.lockGrabAnchorToScruff()
  }

  func syncContentSize(_ newSize: NSSize) {
    petView.frame = NSRect(origin: .zero, size: newSize)
    sceneKitView?.frame = NSRect(origin: .zero, size: newSize)
  }

  func applyComposedState(
    _ state: ComposedActorState,
    form: FormManifest?,
    attachmentCatalog: [String: AttachmentItemSpec] = [:],
    baseDirectories: [URL]
  ) {
    if let form {
      petView.updateFormContext(form, attachmentCatalog: attachmentCatalog)
      petView.updateLiveEyes(form.liveEyes)
      petView.updateLivingIdle(form.livingIdle, baseDirectories: baseDirectories)
      petView.updateVisualOverrides(form.visualOverrides, baseDirectories: baseDirectories)
    }
    sceneKitView?.updateModel3D(form?.model3D, baseDirectories: baseDirectories)
    sceneKitView?.updateVisualOverrides(form?.visualOverrides, baseDirectories: baseDirectories)
    sceneKitView?.updateAttachments(state.equippedAttachments, catalog: attachmentCatalog, baseDirectories: baseDirectories)
    petView.apply(state: state)
    sceneKitView?.apply(state: state)
  }

  func tickRenderer(dt: TimeInterval, blackboard: any ContextBlackboard) {
    if rendererMode == .sceneKit3D, let v3 = sceneKitView {
      v3.tick(dt: dt, blackboard: blackboard)
    } else {
      petView.tick(dt: dt, blackboard: blackboard)
    }
  }

  func triggerJellyImpulse(strength: CGFloat) {
    if rendererMode == .sceneKit3D {
      sceneKitView?.triggerJellyImpulse(strength: strength)
    } else {
      petView.triggerJellyImpulse(strength: strength)
    }
  }


  func triggerCelebrationSparks() {
    petView.triggerCelebrationSparks()
  }

  func setLivingEmotion(_ emotionKey: String) {
    petView.setLivingEmotion(emotionKey)
  }

  func resetTransientVisualState() {
    petView.resetTransientVisualState()
    sceneKitView?.resetTransientVisualState()
  }

  func clearAssetCache() {
    petView.clearAssetCache()
    sceneKitView?.clearModel()
  }

  func notifyAfterNextDraw(_ callback: @escaping @MainActor () -> Void) {
    if rendererMode == .sceneKit3D, let v3 = sceneKitView {
      v3.notifyAfterNextDraw(callback)
    } else {
      petView.notifyAfterNextDraw(callback)
    }
  }

  func showChoicePrompt(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {
    if rendererMode == .sceneKit3D, let v3 = sceneKitView {
      v3.showChoicePrompt(spec, onSelect: onSelect)
    } else {
      petView.showChoicePrompt(spec, onSelect: onSelect)
    }
  }

  private func syncCallbacks() {
    petView.onTapActor = onTapActor
    petView.onTapActorZone = onTapActorZone
    petView.onDragStart = onDragStart
    petView.onDragToOrigin = onDragToOrigin
    petView.onDragMoved = onDragMoved
    petView.onDragSample = onDragSample
    petView.onDragEnded = onDragEnded
    petView.onTapLeftQuickAdd = onTapLeftQuickAdd
    petView.onRightClick = onRightClick

    sceneKitView?.onTapActor = onTapActor
    sceneKitView?.onDragStart = onDragStart
    sceneKitView?.onDragToOrigin = onDragToOrigin
    sceneKitView?.onDragMoved = onDragMoved
    sceneKitView?.onDragSample = onDragSample
    sceneKitView?.onDragEnded = onDragEnded
    sceneKitView?.onTapLeftQuickAdd = onTapLeftQuickAdd
    sceneKitView?.onRightClick = onRightClick
  }

  func reassertActiveSpaceBehavior(stationary: Bool = true) {
    isFloatingPanel = true
    hidesOnDeactivate = false
    level = WindowLayerRole.level(for: petView.flightOverride == nil ? .desktop(.petActor) : .crossWindowLeapActor)
    collectionBehavior = stationary
      ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      : [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
}

/// L6 Stage Adapter #1: Free desktop floating stage supporting primary + guest actor slots.
@MainActor
public final class DesktopFloatingStageAdapter: StageAdapter {
  public let stageId = "stage.desktop.floating"
  public private(set) var isActive: Bool = false

  private let kernel: PetKernel
  private var actorPanels: [String: ActorSlotPanel] = [:]
  private let frameDriver = StageFrameDriver()
  private var currentTheme: UIThemeManifest = .fallbackMidnight
  public private(set) var rendererMode: PetRendererMode = .layered25D
  public private(set) var petScale: CGFloat = 1.0
  public private(set) var supportsLeftQuickAdd: Bool = false
  public private(set) var acceptsExternalDropFeed: Bool = false
  public private(set) var primaryLivingEmotionKey: String = "calm"
  public private(set) var isPointerCloseToPrimaryActor: Bool = false
  public var onPrimaryPointerProximityChanged: ((Bool) -> Void)?
  public var onPrimaryPointerStartle: (() -> Void)?
  public var onPrimaryOneShotFinished: ((_ generation: UInt64, _ intentId: String) -> Void)?
  public var onPrimaryOneShotFrameAdvanced: ((_ generation: UInt64, _ intentId: String, _ frameIndex: Int) -> Void)?
  public var onPrimaryWindowLedgeSitBlendChanged: ((_ sitBlend: CGFloat) -> Void)?
  private var primaryPerchedOnWindowEdge: Bool = false
  private var gazeTickDivider: Int = 0
  private var lastSampledMousePoint: NSPoint?
  private var lastSampledActorOrigin: NSPoint?
  private var lastGazeSampleTime: TimeInterval = 0
  private var lastPointerStartleAt: TimeInterval = 0
  private let thoughtBubblePanel = PetThoughtBubblePanel()
  public private(set) var lastShownBubbleText: String?
  private var primaryBubbleOwner: String?
  public private(set) var lastShownBubbleStyle: PetBubbleStyle?
  public var isThoughtBubbleVisible: Bool { thoughtBubblePanel.isShowingBubble }
  public private(set) var activeQuickBeatEventSpec: QuickBeatEventSpec?
  public private(set) var lastQuickBeatEventSpec: QuickBeatEventSpec?
  private var activeQuickBeatOnSelect: (@MainActor (String) -> Void)?
  private var activeQuickBeatOnTimeout: (@MainActor () -> Void)?
  public var isQuickBeatEventActive: Bool { activeQuickBeatEventSpec != nil }

  public var onDoubleClickOpenWindow: (() -> Void)?
  public var onPrimaryActorTap: ((_ clickCount: Int) -> Void)?
  public var onPrimaryActorTapZone: ((_ clickCount: Int, _ zone: PetBodyZone) -> Void)?
  public var onPrimaryPetRubGesture: ((_ reversals: Int, _ totalTravelPt: Double) -> Void)?
  public var onPrimaryTransitionProgress: ((_ generation: UInt64, _ remainingMs: Int64) -> Void)?
  public var onPrimaryEnterCompleted: ((_ generation: UInt64, _ intentId: String) -> Void)?
  public var onPrimaryExitCompleted: ((_ generation: UInt64, _ targetIntent: String) -> Void)?
  public var onPrimaryStageDeactivatedOrSuspended: (() -> Void)?
  var onActorPickupCancelled: (() -> Void)?
  public var onTapLeftQuickAdd: (() -> Void)?
  public var onContextMenu: ((NSEvent, NSView) -> Void)?
  public var onActorPickupStart: ((_ actorId: String, _ screenPoint: NSPoint) -> Void)?
  public var onActorLiftMoved: ((_ actorId: String, _ screenPoint: NSPoint) -> Void)?

  public var onActorPickupDrop: ((_ actorId: String, _ screenPoint: NSPoint) -> Void)?

  let playbackEvents = PlaybackEventRouter()
  var internalDropTypes: [NSPasteboard.PasteboardType] = [] {
    didSet { primaryActorPanel?.petView.internalDropTypes = internalDropTypes }
  }
  var onInternalDrop: ((any PetInternalDragSource) -> Bool)?
  public var onExternalDropFeed: ((_ text: String?, _ fileURLs: [URL], _ imageData: Data?, _ screenPoint: NSPoint) -> Bool)?
  public var onDropHoverStateChanged: ((_ hovering: Bool, _ isInternalCard: Bool) -> Void)?
  public var onDropApproachChanged: ((_ approaching: Bool, _ isInternalCard: Bool, _ directionX: CGFloat) -> Void)?
  private var isDragApproachingPrimary: Bool = false
  public var onPrimaryHorizontalPortalWrap: ((_ exitedLeft: Bool) -> Void)?
  private var allowsDragPickup: Bool = true
  private var patrolLegTraveledPt: CGFloat = 0
  private var desktopRoamSlopeY: CGFloat = 0
  private var desktopRoamLegRemainingPt: CGFloat = 0
  private var desktopRoamAccumY: CGFloat = 0
  private var activePatrolScreenFrame: NSRect? = nil
  private var activePatrolVisibleFrame: NSRect? = nil
  public var patrolTurnSpanPt: CGFloat = 720
  /// Optional horizontal patrol bounds injected by active `SpatialAnchorAdapter` (e.g. Window Top-Edge span!).
  public var patrolBoundsOverride: (minX: CGFloat, maxX: CGFloat)? = nil

  // Slice 1: Pure-GPU 60fps monotonic Newtonian parabolic jump & sprint state (zero ongoing timer when grounded!)
  private var activeJumpTimer: Timer?
  private var activeJumpPlan: ParabolicJumpPlan?
  private var pendingJumpPlans: [ParabolicJumpPlan] = []
  private var pendingJumpOcclusionRects: [NSRect?] = []
  private var activeJumpOcclusionRect: NSRect? = nil
  private var activeJumpPreservesOverrideOnLand: Bool = false
  private var activeJumpStartTime: CFTimeInterval = 0
  private var activeJumpLeadSeconds: TimeInterval = 0.26
  private var activeJumpShowDust: Bool = true
  private var activeJumpDidFireTakeoffDust: Bool = false
  private var activeJumpCompletion: (() -> Void)?
  public private(set) var isSprintModeActive: Bool = false

  // Plan A `peek.edge` Act 3 masked 60fps walk-out from behind floating window
  private var sidePeekWalkOutTimer: Timer?
  private var sidePeekWalkOutStartTime: CFTimeInterval = 0
  private var sidePeekWalkOutCompletion: ((_ finalOrigin: NSPoint) -> Void)?

  // Real 60fps gravity freefall & showcase hoist physics for `#17` midair pickup release (+ 3-loop vertical portal fall!)
  private var activeFallTimer: Timer?
  private var activeFallState: GravityFallKinematics.State?
  private var activeFallFloorY: CGFloat = 0
  private var activeFallMinX: CGFloat = 0
  private var activeFallMaxX: CGFloat = 0
  private var activeFallStartY: CGFloat = 0
  private var activeFallLastTickTime: CFTimeInterval = 0
  private var activeFallCompletion: ((_ dropDistance: CGFloat, _ impactSpeed: CGFloat) -> Void)?
  private var activeFallPortalRemainingWraps: Int = 0
  private var activeFallPortalTotalWraps: Int = 0
  private var activeFallPortalWrapBottomY: CGFloat = 0
  private var activeFallPortalWrapTopY: CGFloat = 0
  private var activeFallPortalWrapCallback: ((_ passIndex: Int) -> Void)?
  private var activeHoistTimer: Timer?
  private var activeHoistStartY: CGFloat = 0
  private var activeHoistTargetY: CGFloat = 0
  private var activeHoistStartTime: CFTimeInterval = 0
  private var activeHoistDuration: TimeInterval = 0.55
  private var activeHoistCompletion: (() -> Void)?
  private var lastDragOriginForVelocity: NSPoint?
  private var lastDragTimestampForVelocity: CFTimeInterval = 0
  private var smoothedDragVelocity: CGPoint = .zero
  private var rainWalkOrbitAnchor: NSPoint? = nil
  private var rainWalkOrbitStartTime: CFTimeInterval = 0
  private var dropIndicatorPanel: WindowDropIndicatorPanel? = nil
  /// Set `true` in deterministic unit tests so gravity freefall & showcase hoist settle synchronously.
  public var skipsGravityFallAnimationForTesting: Bool = false

  public var isPerformingParabolicJump: Bool {
    activeJumpTimer != nil
  }

  public var isPerformingGravityFall: Bool {
    activeFallTimer != nil
  }

  public var isPerformingPickupShowcaseHoist: Bool {
    activeHoistTimer != nil
  }

  public var isPerformingSidePeekWalkOut: Bool {
    sidePeekWalkOutTimer != nil
  }

  public var isPerformingAnyMidairPhysics: Bool {
    activeJumpTimer != nil || activeFallTimer != nil || activeHoistTimer != nil || sidePeekWalkOutTimer != nil
  }

  public func cancelActiveGravityFall() {
    activeFallTimer?.invalidate()
    activeFallTimer = nil
    activeFallState = nil
    activeFallCompletion = nil
    activeFallPortalRemainingWraps = 0
    activeFallPortalTotalWraps = 0
    activeFallPortalWrapCallback = nil
    activeHoistTimer?.invalidate()
    activeHoistTimer = nil
    activeHoistCompletion = nil
    actorPanels[ActorRef.primaryPet.id]?.petView.resetJumpPhysics()
  }

  /// Recent smoothed pointer velocity recorded at drag release (`pt/s`; negative `y` = downward throw/pull).
  public var latestDragReleaseVelocity: CGPoint {
    if CACurrentMediaTime() - lastDragTimestampForVelocity <= 0.16 {
      return smoothedDragVelocity
    }
    return .zero
  }

  /// Ensures Naiwa never parks half off-screen after finishing a walk right across a left/right screen portal bezel.
  public func clampPrimaryActorInsideVisibleScreenIfStraddlingBezel(animated: Bool = true) {
    guard let panel = actorPanels[ActorRef.primaryPet.id] else { return }
    let frame = panel.frame
    let screen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? activePatrolVisibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let minX = vf.minX + 12.0
    let maxX = max(minX, vf.maxX - frame.width - 12.0)
    let minY = vf.minY + 12.0
    let maxY = max(minY, vf.maxY - frame.height - 12.0)
    let clampedX = round(min(max(frame.origin.x, minX), maxX))
    let clampedY = round(min(max(frame.origin.y, minY), maxY))
    if abs(clampedX - frame.origin.x) > 1.0 || abs(clampedY - frame.origin.y) > 1.0 {
      setPrimaryActorOrigin(NSPoint(x: clampedX, y: clampedY), animated: animated, duration: 0.28)
    }
  }

  public func cancelActiveJump() {
    activeJumpTimer?.invalidate()
    activeJumpTimer = nil
    activeJumpPlan = nil
    pendingJumpPlans.removeAll()
    pendingJumpOcclusionRects.removeAll()
    activeJumpOcclusionRect = nil
    activeJumpPreservesOverrideOnLand = false
    activeJumpDidFireTakeoffDust = false
    activeJumpCompletion = nil
    if let panel = actorPanels[ActorRef.primaryPet.id] {
      panel.petView.windowOcclusionScreenRect = nil
      panel.petView.resetJumpPhysics()
      if panel.alphaValue < 0.99 {
        panel.alphaValue = 1.0
      }
    }
  }

  public func setPrimaryPanelVisible(_ visible: Bool) {
    guard let panel = actorPanels[ActorRef.primaryPet.id] else { return }
    if !visible {
      DesktopPointerRouting.shared.release(.hide, from: panel)
      panel.ignoresMouseEvents = true
    }
    let targetAlpha: CGFloat = visible ? 1.0 : 0.0
    if abs(panel.alphaValue - targetAlpha) > 0.005 {
      panel.alphaValue = targetAlpha
    }
  }

  public func setPrimaryWindowOcclusionRect(_ rect: CoreRect?) {
    guard let panel = actorPanels[ActorRef.primaryPet.id] else { return }
    if let rect {
      panel.petView.windowOcclusionScreenRect = NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    } else {
      panel.petView.windowOcclusionScreenRect = nil
    }
  }

  public func cancelSidePeekWalkOut(clearOcclusion: Bool = true) {
    sidePeekWalkOutTimer?.invalidate()
    sidePeekWalkOutTimer = nil
    sidePeekWalkOutCompletion = nil
    if let panel = actorPanels[ActorRef.primaryPet.id] {
      if clearOcclusion {
        panel.petView.windowOcclusionScreenRect = nil
      }
      panel.petView.clearParabolicJumpClipOverride()
      if clearOcclusion && panel.alphaValue < 0.99 {
        panel.alphaValue = 1.0
      }
    }
  }

  /// Computes the bottom desktop floor `origin.y` for the screen containing `panelFrame`
  /// (aligned with `SystemLifecycleGuard.clampedOrigin(..., inset: 14)`).
  public func computeDesktopBottomFloorOriginY(for panelFrame: NSRect) -> CGFloat {
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(panelFrame) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    return round(vf.minY + 14.0)
  }

  /// Launches real 60fps gravity freefall (`g = 2300 pt/s^2`) from the panel's current midair altitude
  /// down to `targetFloorOriginY`, optionally executing `verticalPortalWraps` bottom→top screen portal traversals
  /// before crashing solidly onto the bottom desktop floor!
  public func startPrimaryGravityFall(
    targetFloorOriginY: CGFloat,
    horizontalBounds: (minX: CGFloat, maxX: CGFloat)? = nil,
    initialVelocity: CGPoint? = nil,
    verticalPortalWraps: Int = 0,
    onPortalWrap: (@MainActor (_ passIndex: Int) -> Void)? = nil,
    onImpact: @escaping @MainActor (_ dropDistance: CGFloat, _ impactSpeed: CGFloat) -> Void
  ) {
    cancelActiveJump()
    cancelActiveGravityFall()
    guard let panel = actorPanels[ActorRef.primaryPet.id] else {
      onImpact(0, 0)
      return
    }
    let frame = panel.frame
    let floorY = round(targetFloorOriginY)
    let dropDistance = max(0, frame.origin.y - floorY)
    let clampedWraps = max(0, verticalPortalWraps)

    let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) })
      ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first
    let sf = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let minX = horizontalBounds?.minX ?? (vf.minX + 12.0)
    let maxX = max(minX, horizontalBounds?.maxX ?? (vf.maxX - frame.width - 12.0))

    if clampedWraps == 0 && dropDistance <= GravityFallKinematics.minDropThresholdPt {
      let snappedX = round(min(max(frame.origin.x, minX), maxX))
      if let landing = clearLanding(at: NSPoint(x: snappedX, y: floorY), for: frame, within: vf) {
        panel.setFrameOrigin(landing)
      }
      panel.petView.resetJumpPhysics()
      panel.petView.triggerLandingBounce()
      onImpact(dropDistance, 0)
      return
    }

    if skipsGravityFallAnimationForTesting || !panel.isVisible {
      let snappedX = round(min(max(frame.origin.x, minX), maxX))
      if clampedWraps > 0 {
        for pass in 1...clampedWraps {
          onPortalWrap?(pass)
        }
      }
      if let landing = clearLanding(at: NSPoint(x: snappedX, y: floorY), for: frame, within: vf) {
        panel.setFrameOrigin(landing)
      }
      panel.petView.resetJumpPhysics()
      let totalEstDrop = dropDistance + CGFloat(clampedWraps) * sf.height
      let estImpactSpeed = min(1450.0, sqrt(2.0 * GravityFallKinematics.gravityPtPerSec2 * max(1.0, totalEstDrop)))
      onImpact(totalEstDrop, estImpactSpeed)
      return
    }

    // Use fresh release momentum if drag ended recently (< 160ms ago); otherwise pure vertical drop!
    let now = CACurrentMediaTime()
    let rawVel: CGPoint
    if let explicit = initialVelocity {
      rawVel = explicit
    } else if now - lastDragTimestampForVelocity <= 0.16 {
      rawVel = smoothedDragVelocity
    } else {
      rawVel = .zero
    }
    let vx0 = max(-380.0, min(380.0, rawVel.x))
    let vy0: CGFloat
    if clampedWraps > 0 {
      // Ensure portal freefall starts with crisp downward plunge momentum even from gentle drag-down release!
      vy0 = min(-340.0, max(-780.0, rawVel.y * 0.72))
    } else if rawVel.y > 45.0 {
      vy0 = min(240.0, rawVel.y * 0.45)
    } else if rawVel.y < -60.0 {
      vy0 = max(-620.0, rawVel.y * 0.65)
    } else {
      vy0 = -90.0
    }

    activeFallState = GravityFallKinematics.State(
      x: frame.origin.x,
      y: frame.origin.y,
      vx: vx0,
      vy: vy0,
      landed: false
    )
    activeFallFloorY = floorY
    activeFallMinX = minX
    activeFallMaxX = maxX
    activeFallStartY = frame.origin.y
    activeFallLastTickTime = now
    activeFallCompletion = onImpact
    activeFallPortalRemainingWraps = clampedWraps
    activeFallPortalTotalWraps = clampedWraps
    activeFallPortalWrapBottomY = sf.minY - frame.height * 0.78
    activeFallPortalWrapTopY = sf.maxY - frame.height * 0.22
    activeFallPortalWrapCallback = onPortalWrap

    // Immediate frame-0 midair physics & phase-locked pickup_fall_60 clip in ONE atomic GPU commit
    // (preserves the active pickup.flail -> pickup.fall crossfade without overwriting with a self-crossfade!)
    let initShadow = (clampedWraps > 0) ? 0.0 : max(0.0, min(0.92, 1.0 - dropDistance / 150.0))
    _ = panel.petView.applyParabolicJumpStep(
      clipAsset: "clips/pickup_fall_60.webp",
      progress: 0.0,
      facingLeft: false,
      baseDirectories: kernel.packRegistry.prioritizedAssetDirectories,
      scaleX: 0.98,
      scaleY: 1.03,
      tiltRad: 0,
      shadowOpacity: initShadow
    )

    let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stepActiveGravityFall()
      }
    }
    t.tolerance = 0.002
    RunLoop.main.add(t, forMode: .common)
    activeFallTimer = t
  }

  private func stepActiveGravityFall() {
    guard let prev = activeFallState, let panel = actorPanels[ActorRef.primaryPet.id] else {
      cancelActiveGravityFall()
      return
    }
    let now = CACurrentMediaTime()
    let dt = CGFloat(max(1.0 / 240.0, min(0.05, now - activeFallLastTickTime)))
    activeFallLastTickTime = now

    let next: GravityFallKinematics.State
    if activeFallPortalTotalWraps > 0 {
      let portalStep = GravityFallKinematics.stepWithVerticalPortals(
        prev,
        dt: dt,
        floorY: activeFallFloorY,
        minX: activeFallMinX,
        maxX: activeFallMaxX,
        remainingWraps: activeFallPortalRemainingWraps,
        totalWraps: activeFallPortalTotalWraps,
        wrapBottomY: activeFallPortalWrapBottomY,
        wrapTopY: activeFallPortalWrapTopY
      )
      next = portalStep.state
      activeFallPortalRemainingWraps = portalStep.remainingWraps
      if let passIdx = portalStep.wrappedPassIndex {
        activeFallPortalWrapCallback?(passIdx)
      }
    } else {
      next = GravityFallKinematics.step(
        prev,
        dt: dt,
        floorY: activeFallFloorY,
        minX: activeFallMinX,
        maxX: activeFallMaxX
      )
    }
    activeFallState = next
    let proposed = NSPoint(x: round(next.x), y: round(next.y))
    if !next.landed {
      panel.setFrameOrigin(proposed)
    } else if let landing = clearLanding(at: proposed, for: panel.frame) {
      panel.setFrameOrigin(landing)
    }

    if next.landed {
      let portalBonus = CGFloat(activeFallPortalTotalWraps) * max(600.0, activeFallPortalWrapTopY - activeFallPortalWrapBottomY)
      let dropDistance = max(0, activeFallStartY - activeFallFloorY) + portalBonus
      let impactSpeed = abs(next.vy)
      let completion = activeFallCompletion
      let wasPortalCrash = (activeFallPortalTotalWraps > 0)
      activeFallTimer?.invalidate()
      activeFallTimer = nil
      activeFallState = nil
      activeFallCompletion = nil
      activeFallPortalRemainingWraps = 0
      activeFallPortalTotalWraps = 0
      activeFallPortalWrapCallback = nil

      // Atomically hand off final pickup_fall_60 frame -> landing bounce + t_fall_to_idle_60[0] in ONE GPU commit (0-frame flash!)
      let impactStrength = wasPortalCrash ? 1.48 : max(0.75, min(1.50, impactSpeed / 1050.0))
      let jellyStrength = wasPortalCrash ? 0.44 : min(0.42, max(0.20, 0.18 + impactSpeed / 3200.0))
      panel.petView.performBatchedVisualUpdate {
        panel.petView.resetJumpTransformPreservingOverride()
        panel.petView.triggerLandingBounce(impactStrength: impactStrength * 0.65)
        panel.petView.triggerClayLandingDust(intensity: impactStrength)
        panel.petView.triggerJellyImpulse(strength: jellyStrength)
        completion?(dropDistance, impactSpeed)
        panel.petView.clearParabolicJumpClipOverride()
      }
      return
    }

    let fallProgress: Double
    if activeFallPortalTotalWraps > 0 {
      let span = max(1.0, activeFallPortalWrapTopY - activeFallPortalWrapBottomY)
      let rawU = max(0.0, min(1.0, Double((activeFallPortalWrapTopY - next.y) / span)))
      fallProgress = (activeFallPortalRemainingWraps > 0) ? (0.14 + rawU * 0.80) : rawU
    } else {
      let totalDrop = max(1.0, activeFallStartY - activeFallFloorY)
      fallProgress = max(0.0, min(1.0, Double((activeFallStartY - next.y) / totalDrop)))
    }
    let altitude = max(0, next.y - activeFallFloorY)
    let speedNorm = min(1.0, abs(next.vy) / 1450.0)
    let scaleX = 1.0 - 0.08 * speedNorm
    let scaleY = 1.0 + 0.11 * speedNorm
    let tiltRad = max(-0.14, min(0.14, -next.vx / 1800.0))
    let shadowOpacity: CGFloat = (activeFallPortalRemainingWraps > 0)
      ? 0.0
      : max(0.0, min(0.92, 1.0 - altitude / 150.0))
    _ = panel.petView.applyParabolicJumpStep(
      clipAsset: "clips/pickup_fall_60.webp",
      progress: fallProgress,
      facingLeft: false,
      baseDirectories: kernel.packRegistry.prioritizedAssetDirectories,
      scaleX: scaleX,
      scaleY: scaleY,
      tiltRad: tiltRad,
      shadowOpacity: shadowOpacity,
      skipCrossfade: activeFallPortalTotalWraps > 0
    )
  }

  /// Smoothly hoists the primary pet upward into midair for the `"被拎起体验"` live physical showcase.
  public func hoistPrimaryForShowcase(
    liftDeltaY: CGFloat = 220.0,
    duration: TimeInterval = 0.52,
    onReachedApex: @escaping @MainActor () -> Void
  ) {
    cancelActiveJump()
    cancelActiveGravityFall()
    guard let panel = actorPanels[ActorRef.primaryPet.id] else {
      onReachedApex()
      return
    }
    let frame = panel.frame
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) })
      ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let maxTopY = max(frame.origin.y, vf.maxY - frame.height - 24.0)
    let targetY = round(min(frame.origin.y + liftDeltaY, maxTopY))

    if skipsGravityFallAnimationForTesting || !panel.isVisible || abs(targetY - frame.origin.y) < 4.0 {
      panel.setFrameOrigin(NSPoint(x: frame.origin.x, y: targetY))
      onReachedApex()
      return
    }

    activeHoistStartY = frame.origin.y
    activeHoistTargetY = targetY
    activeHoistStartTime = CACurrentMediaTime()
    activeHoistDuration = max(0.15, duration)
    activeHoistCompletion = onReachedApex

    let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stepActiveShowcaseHoist()
      }
    }
    t.tolerance = 0.002
    RunLoop.main.add(t, forMode: .common)
    activeHoistTimer = t
  }

  private func stepActiveShowcaseHoist() {
    guard let panel = actorPanels[ActorRef.primaryPet.id] else {
      cancelActiveGravityFall()
      return
    }
    let elapsed = CACurrentMediaTime() - activeHoistStartTime
    let u = max(0.0, min(1.0, elapsed / activeHoistDuration))
    // Cubic ease-out lift (snappy yank up into midair)
    let eased = 1.0 - pow(1.0 - u, 3.0)
    let curY = activeHoistStartY + (activeHoistTargetY - activeHoistStartY) * CGFloat(eased)
    panel.setFrameOrigin(NSPoint(x: panel.frame.origin.x, y: round(curY)))

    if u >= 1.0 {
      let completion = activeHoistCompletion
      activeHoistTimer?.invalidate()
      activeHoistTimer = nil
      activeHoistCompletion = nil
      completion?()
    }
  }

  private func recordDragOriginForVelocity(_ origin: NSPoint) {
    let now = CACurrentMediaTime()
    if let prev = lastDragOriginForVelocity {
      let dt = now - lastDragTimestampForVelocity
      if dt > 0.003 && dt < 0.16 {
        let instVx = (origin.x - prev.x) / CGFloat(dt)
        let instVy = (origin.y - prev.y) / CGFloat(dt)
        smoothedDragVelocity = CGPoint(
          x: smoothedDragVelocity.x * 0.45 + instVx * 0.55,
          y: smoothedDragVelocity.y * 0.45 + instVy * 0.55
        )
      } else if dt >= 0.16 {
        smoothedDragVelocity = .zero
      }
    }
    lastDragOriginForVelocity = origin
    lastDragTimestampForVelocity = now
  }

  public func setPrimarySprintMode(active: Bool, speedMultiplier: Double = 1.0, leanDegrees: Double = 0.0) {
    isSprintModeActive = active
    guard let petView = actorPanels[ActorRef.primaryPet.id]?.petView else { return }
    petView.locomotionSpeedMultiplier = active ? CGFloat(max(1.0, min(1.8, speedMultiplier))) : 1.0
    petView.sprintLeanRadians = active ? CGFloat(leanDegrees * .pi / 180.0) : 0.0
  }

  public func setPrimaryPerchedOnWindowEdge(_ perched: Bool) {
    primaryPerchedOnWindowEdge = perched
    actorPanels[ActorRef.primaryPet.id]?.petView.isPerchedOnWindowEdge = perched
  }

  /// Executes a single-window 3-stage Newtonian parabolic jump (`Anticipation -> Takeoff Dust -> Ballistic Arc -> Velocity-Scaled Touchdown`).
  public func performParabolicJump(
    plan: ParabolicJumpPlan,
    showLandingDust: Bool,
    onLanded: (() -> Void)? = nil
  ) {
    performParabolicJumpSequence(plans: [plan], showLandingDust: showLandingDust, onLanded: onLanded)
  }

  /// Chains one or more consecutive Newtonian parabolic jumps (used for energetic 2-hop cross-screen frog leaps
  /// AND Plan A `peek.edge` Act 1 behind-window dive-in with per-leg window occlusion masking!).
  public func performParabolicJumpSequence(
    plans: [ParabolicJumpPlan],
    showLandingDust: Bool,
    legOcclusionRects: [NSRect?] = [],
    preserveOverrideOnLand: Bool = false,
    onLanded: (() -> Void)? = nil
  ) {
    cancelActiveJump()
    guard let first = plans.first, let panel = actorPanels[ActorRef.primaryPet.id] else {
      onLanded?()
      return
    }
    pendingJumpPlans = Array(plans.dropFirst())
    let firstOcc: NSRect? = legOcclusionRects.first ?? nil
    pendingJumpOcclusionRects = legOcclusionRects.count > 1 ? Array(legOcclusionRects.dropFirst()) : []
    activeJumpPreservesOverrideOnLand = preserveOverrideOnLand
    startSingleJumpLeg(
      first,
      on: panel,
      showLandingDust: showLandingDust,
      isFollowUpHop: false,
      occlusionRect: firstOcc,
      onLanded: onLanded
    )
  }

  private func startSingleJumpLeg(
    _ plan: ParabolicJumpPlan,
    on panel: ActorSlotPanel,
    showLandingDust: Bool,
    isFollowUpHop: Bool,
    occlusionRect: NSRect? = nil,
    onLanded: (() -> Void)?
  ) {
    guard let safe = clearLanding(at: NSPoint(x: plan.to.x, y: plan.to.y), for: panel.frame) else {
      cancelActiveJump()
      return
    }
    let from = CorePoint(x: panel.frame.minX, y: panel.frame.minY)
    let to = CorePoint(x: safe.x, y: safe.y)
    // Previous hops can be displaced by panels opened during flight.
    let plan = to == plan.to && from == plan.from ? plan : ParabolicJumpPlan(
      from: from, to: to, anticipationSeconds: plan.anticipationSeconds, flightSeconds: plan.flightSeconds,
      arcPeakY: max(from.y, to.y) + plan.arcHeightAboveHighest, arcHeightAboveHighest: plan.arcHeightAboveHighest,
      distancePt: hypot(to.x - from.x, to.y - from.y), horizontalSign: to.x < from.x ? -1 : 1,
      gravityPtPerSec2: plan.gravityPtPerSec2
    )
    let facingLeft = plan.horizontalSign < 0
    activeJumpPlan = plan
    activeJumpOcclusionRect = occlusionRect
    activeJumpStartTime = CACurrentMediaTime()
    activeJumpLeadSeconds = isFollowUpHop ? 0.10 : 0.30
    activeJumpShowDust = showLandingDust
    activeJumpDidFireTakeoffDust = false
    activeJumpCompletion = onLanded

    // Atomically commit facing + occlusion + frame-0 crouch anticipation + initial physics in ONE GPU transaction!
    let baseDirs = kernel.packRegistry.prioritizedAssetDirectories
    let s0 = plan.sample(at: 0)
    panel.petView.performBatchedVisualUpdate {
      setPrimaryFacing(left: facingLeft)
      panel.petView.windowOcclusionScreenRect = occlusionRect
      _ = panel.petView.applyParabolicJumpStep(
        clipAsset: "clips/jump_anticipation_34.webp",
        progress: 0.0,
        facingLeft: facingLeft,
        baseDirectories: baseDirs,
        scaleX: CGFloat(s0.scaleX),
        scaleY: CGFloat(s0.scaleY),
        tiltRad: CGFloat(s0.tiltRadians),
        shadowOpacity: CGFloat(s0.shadowOpacity)
      )
    }

    let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.stepActiveParabolicJump()
      }
    }
    t.tolerance = 0.002
    RunLoop.main.add(t, forMode: .common)
    activeJumpTimer = t
  }

  private func stepActiveParabolicJump() {
    guard let plan = activeJumpPlan, let panel = actorPanels[ActorRef.primaryPet.id] else {
      cancelActiveJump()
      return
    }
    let rawElapsed = CACurrentMediaTime() - activeJumpStartTime
    let totalAnt = activeJumpLeadSeconds + plan.anticipationSeconds
    let facingLeft = plan.horizontalSign < 0
    let baseDirs = kernel.packRegistry.prioritizedAssetDirectories

    // Stage 1: Visual 3/4 eye-glance + juicy squat coil anticipation before ballistic liftoff (ONE atomic GPU commit!)
    if rawElapsed < totalAnt {
      let antU = max(0.0, min(1.0, rawElapsed / max(0.01, totalAnt)))
      let planAntT = min(plan.anticipationSeconds * 0.99, max(0.0, rawElapsed - activeJumpLeadSeconds))
      let sample = plan.sample(at: planAntT)
      panel.setFrameOrigin(NSPoint(x: round(sample.origin.x), y: round(sample.origin.y)))
      panel.petView.syncWindowOcclusionMask()
      _ = panel.petView.applyParabolicJumpStep(
        clipAsset: "clips/jump_anticipation_34.webp",
        progress: antU,
        facingLeft: facingLeft,
        baseDirectories: baseDirs,
        scaleX: CGFloat(sample.scaleX),
        scaleY: CGFloat(sample.scaleY),
        tiltRad: CGFloat(sample.tiltRadians),
        shadowOpacity: CGFloat(sample.shadowOpacity)
      )
      return
    }

    let planElapsed = rawElapsed - activeJumpLeadSeconds
    let sample = plan.sample(at: planElapsed)
    let proposed = NSPoint(x: round(sample.origin.x), y: round(sample.origin.y))
    if sample.phase == .landed {
      guard let landing = clearLanding(at: proposed, for: panel.frame) else { cancelActiveJump(); return }
      panel.setFrameOrigin(landing)
    } else {
      panel.setFrameOrigin(proposed)
    }
    panel.petView.syncWindowOcclusionMask()

    if sample.phase == .airborne && !activeJumpDidFireTakeoffDust {
      activeJumpDidFireTakeoffDust = true
      if activeJumpShowDust {
        let takeoffIntensity = CGFloat(max(0.65, min(1.25, plan.initialVelocityY / 1150.0)))
        panel.petView.triggerClayTakeoffDust(horizontalSign: CGFloat(plan.horizontalSign), intensity: takeoffIntensity)
      }
    }

    if sample.phase == .landed {
      let showDust = activeJumpShowDust
      let completion = activeJumpCompletion
      let hadOcclusion = (activeJumpOcclusionRect != nil)
      let preserveOverride = activeJumpPreservesOverrideOnLand
      let impactStrength = CGFloat(max(0.60, min(1.45, plan.impactSpeedY / 1100.0)))
      activeJumpTimer?.invalidate()
      activeJumpTimer = nil
      activeJumpPlan = nil
      activeJumpCompletion = nil

      // Atomically hand off final jump_airborne_34 frame -> next hop OR jump.land[0] in ONE GPU commit (zero shadow/scale snap!)
      panel.petView.performBatchedVisualUpdate {
        panel.petView.resetJumpTransformPreservingOverride()
        setPrimaryFacing(left: facingLeft)
        if !hadOcclusion {
          panel.petView.triggerLandingBounce(impactStrength: impactStrength * 0.55)
          if showDust {
            panel.petView.triggerClayLandingDust(intensity: impactStrength)
          }
        }
        if !pendingJumpPlans.isEmpty {
          let nextPlan = pendingJumpPlans.removeFirst()
          let nextOcc: NSRect? = pendingJumpOcclusionRects.isEmpty ? nil : pendingJumpOcclusionRects.removeFirst()
          startSingleJumpLeg(
            nextPlan,
            on: panel,
            showLandingDust: showDust,
            isFollowUpHop: true,
            occlusionRect: nextOcc,
            onLanded: completion
          )
          return
        }
        activeJumpOcclusionRect = nil
        activeJumpPreservesOverrideOnLand = false
        completion?()
        if !preserveOverride {
          panel.petView.clearParabolicJumpClipOverride()
        }
      }
      return
    }

    // Stage 2: Apex-locked 60fps 3/4 airborne clip (`0..0.42` rising to tucked apex -> `0.42..1.0` spotting touchdown!)
    if sample.phase == .airborne {
      let tau = max(0.0, planElapsed - plan.anticipationSeconds)
      let airU: Double
      if tau <= plan.ascentSeconds {
        airU = 0.42 * min(1.0, tau / max(0.01, plan.ascentSeconds))
      } else {
        airU = 0.42 + 0.58 * min(1.0, (tau - plan.ascentSeconds) / max(0.01, plan.descentSeconds))
      }
      _ = panel.petView.applyParabolicJumpStep(
        clipAsset: "clips/jump_airborne_34.webp",
        progress: airU,
        facingLeft: facingLeft,
        baseDirectories: baseDirs,
        scaleX: CGFloat(sample.scaleX),
        scaleY: CGFloat(sample.scaleY),
        tiltRad: CGFloat(sample.tiltRadians),
        shadowOpacity: CGFloat(sample.shadowOpacity)
      )
    } else {
      panel.petView.applyJumpPhysics(
        scaleX: CGFloat(sample.scaleX),
        scaleY: CGFloat(sample.scaleY),
        tiltRad: CGFloat(sample.tiltRadians),
        shadowOpacity: CGFloat(sample.shadowOpacity)
      )
    }
  }

  public var primaryFootLocalY: CGFloat {
    let panelDim = round(Self.floatingBasePanelSize * petScale)
    let canonicalH = panelDim * Self.floatingHeightRatio
    let vertOffset = round(Self.floatingBaseVerticalOffset * petScale)
    return panelDim * 0.5 - canonicalH * 0.5 + vertOffset
  }

  /// Local Y inside the floating panel where `#8 sit.ledge`'s butt & palms rest on a window top edge (`~46.7pt` at 1.0x).
  /// Shifting the outer `ActorSlotPanel` down by `primarySeatLocalY - primaryFootLocalY` (`~29.4pt`) lets both dangling
  /// legs and 3-toed webbed feet hang naturally in front of the window titlebar with ZERO bottom clipping!
  public var primarySeatLocalY: CGFloat {
    let panelDim = round(Self.floatingBasePanelSize * petScale)
    let canonicalH = panelDim * Self.floatingHeightRatio
    return primaryFootLocalY + canonicalH * 0.2344
  }

  /// Exact physical surface contact local Y inside the panel for a given posture intent when perched on a window top edge.
  /// Tracks 60Hz authored transition progress (`t_idle_to_sit_chin` / `t_sit_chin_to_idle`) in live mode so feet & butt
  /// stay glued with 0px slip across standing → hop → sit → hop-up → standing!
  public func primaryWindowContactLocalY(forIntent intentId: String) -> CGFloat {
    let sitBlend: CGFloat
    if !skipsGravityFallAnimationForTesting, let panel = actorPanels[ActorRef.primaryPet.id] {
      sitBlend = panel.petView.windowLedgeSitBlend(forTargetIntent: intentId)
    } else {
      sitBlend = (intentId == "sit.ledge") ? 1.0 : 0.0
    }
    return primaryFootLocalY + (primarySeatLocalY - primaryFootLocalY) * sitBlend
  }

  /// Exact normalized horizontal wall occlusion cut inside `384x384` Plan A `peek_edge_v6` assets (`280.0 / 384.0`).
  /// Pixels left of `280` are the body leaning out from behind the window; pixels right of `280` (`+31px`)
  /// are the 3 plump olive-brown fingers + soft translucent contact shadow pressing ON TOP of the window!
  public static let peekWallRatioX: CGFloat = 280.0 / 384.0
  public static let peekCanonicalBaselineY: CGFloat = 0.05729

  /// Pure deterministic 0.00px Plan A side-peek panel origin calculation for both `.left` (native)
  /// and `.right` (horizontally mirrored `scaleX = -1`) window edges at any `petScale`.
  public static func sidePeekPanelOrigin(
    for windowFrame: CoreRect,
    edge: MacOSWindowGeometrySensor.WindowSideEdge,
    screenVisibleFrame: CoreRect,
    petScale: CGFloat
  ) -> NSPoint {
    let clampedScale = max(0.75, min(2.2, petScale))
    let panelDim = round(Self.floatingBasePanelSize * clampedScale)
    let canonicalH = panelDim * Self.floatingHeightRatio
    let vertOffset = round(Self.floatingBaseVerticalOffset * clampedScale)
    let baselineLift = canonicalH * Self.peekCanonicalBaselineY
    let spriteCenterLocalY = panelDim * 0.5 + vertOffset - baselineLift

    let wallOffsetFromMidX = (Self.peekWallRatioX - 0.5) * canonicalH
    let wallLocalX: CGFloat = (edge == .left)
      ? (panelDim * 0.5 + wallOffsetFromMidX)
      : (panelDim * 0.5 - wallOffsetFromMidX)
    let borderX: CGFloat = (edge == .left)
      ? CGFloat(windowFrame.x)
      : CGFloat(windowFrame.x + windowFrame.width)
    let originX = round(borderX - wallLocalX)

    // Upper-middle band (62% up from window bottom) sits comfortably below macOS titlebar traffic lights
    let winMinY = CGFloat(windowFrame.y)
    let winMaxY = CGFloat(windowFrame.y + windowFrame.height)
    let vfMinY = CGFloat(screenVisibleFrame.y)
    let vfMaxY = CGFloat(screenVisibleFrame.y + screenVisibleFrame.height)
    let preferredCenterY = winMinY + CGFloat(windowFrame.height) * 0.62
    let lowY = max(winMinY + 64.0 * clampedScale, vfMinY + 56.0 * clampedScale)
    let highY = min(winMaxY - 76.0 * clampedScale, vfMaxY - 56.0 * clampedScale)
    let targetCenterY: CGFloat
    if lowY <= highY {
      targetCenterY = min(max(preferredCenterY, lowY), highY)
    } else {
      targetCenterY = (winMinY + winMaxY) * 0.5
    }
    let originY = round(targetCenterY - spriteCenterLocalY)
    return NSPoint(x: originX, y: originY)
  }

  public func primarySidePeekOrigin(
    for windowFrame: CoreRect,
    edge: MacOSWindowGeometrySensor.WindowSideEdge,
    screenVisibleFrame: CoreRect
  ) -> NSPoint {
    Self.sidePeekPanelOrigin(
      for: windowFrame,
      edge: edge,
      screenVisibleFrame: screenVisibleFrame,
      petScale: petScale
    )
  }

  /// Screen-edge fallback when zero floating windows have side clearance: aligns `wall_x_384 = 280.0`
  /// cleanly to the right bezel of `screenVisibleFrame` so Naiwa peeks in from the screen edge without floating in mid-air.
  public func primarySidePeekFallbackScreenOrigin(screenVisibleFrame: CoreRect) -> NSPoint {
    let virtualRightWallWindow = CoreRect(
      x: screenVisibleFrame.x + screenVisibleFrame.width,
      y: screenVisibleFrame.y + screenVisibleFrame.height * 0.18,
      width: 300,
      height: screenVisibleFrame.height * 0.64
    )
    return Self.sidePeekPanelOrigin(
      for: virtualRightWallWindow,
      edge: .left,
      screenVisibleFrame: screenVisibleFrame,
      petScale: petScale
    )
  }

  /// Panel origin placing Naiwa 100% hidden behind `windowFrame`'s `edge` (body center deep inside the window
  /// so even maximally stretched airborne/landing frames stay 100% occluded behind the window border!).
  public static func sidePeekHiddenBehindOrigin(
    for windowFrame: CoreRect,
    edge: MacOSWindowGeometrySensor.WindowSideEdge,
    peekOriginY: CGFloat,
    petScale: CGFloat
  ) -> NSPoint {
    let clampedScale = max(0.75, min(2.2, petScale))
    let panelDim = round(Self.floatingBasePanelSize * clampedScale)
    let insetBehind: CGFloat = min(86.0 * clampedScale, CGFloat(windowFrame.width) * 0.45)
    let centerX: CGFloat = (edge == .left)
      ? (CGFloat(windowFrame.x) + insetBehind)
      : (CGFloat(windowFrame.x + windowFrame.width) - insetBehind)
    return NSPoint(x: round(centerX - panelDim * 0.5), y: round(peekOriginY))
  }

  /// Clean exterior staging point just outside `windowFrame`'s `edge` (used as Leg 1 staging when starting in front of the window).
  public static func sidePeekOutsideLaunchOrigin(
    for windowFrame: CoreRect,
    edge: MacOSWindowGeometrySensor.WindowSideEdge,
    peekOriginY: CGFloat,
    screenVisibleFrame: CoreRect,
    petScale: CGFloat
  ) -> NSPoint {
    let clampedScale = max(0.75, min(2.2, petScale))
    let panelDim = round(Self.floatingBasePanelSize * clampedScale)
    let vfMinX = CGFloat(screenVisibleFrame.x)
    let vfMaxX = CGFloat(screenVisibleFrame.x + screenVisibleFrame.width)
    let offsetOut: CGFloat = 68.0 * clampedScale
    let minMargin: CGFloat = 48.0 * clampedScale
    let centerX: CGFloat = (edge == .left)
      ? max(vfMinX + minMargin, CGFloat(windowFrame.x) - offsetOut)
      : min(vfMaxX - minMargin, CGFloat(windowFrame.x + windowFrame.width) + offsetOut)
    return NSPoint(x: round(centerX - panelDim * 0.5), y: round(peekOriginY))
  }

  /// Destination origin completely outside `windowFrame`'s `edge` where Naiwa finishes walking out after peeking.
  public static func sidePeekWalkOutDestination(
    for windowFrame: CoreRect,
    edge: MacOSWindowGeometrySensor.WindowSideEdge,
    peekOriginY: CGFloat,
    screenVisibleFrame: CoreRect,
    petScale: CGFloat
  ) -> NSPoint {
    let clampedScale = max(0.75, min(2.2, petScale))
    let panelDim = round(Self.floatingBasePanelSize * clampedScale)
    let vfMinX = CGFloat(screenVisibleFrame.x)
    let vfMaxX = CGFloat(screenVisibleFrame.x + screenVisibleFrame.width)
    let offsetOut: CGFloat = 82.0 * clampedScale
    let minMargin: CGFloat = 54.0 * clampedScale
    let centerX: CGFloat = (edge == .left)
      ? max(vfMinX + minMargin, CGFloat(windowFrame.x) - offsetOut)
      : min(vfMaxX - minMargin, CGFloat(windowFrame.x + windowFrame.width) + offsetOut)
    return NSPoint(x: round(centerX - panelDim * 0.5), y: round(peekOriginY))
  }

  /// Act 3 continuous 60fps walk-out from behind `windowFrame`:
  /// Phase A (`0..1.45s`): Naiwa starts 100% occluded behind `edge`, walks smoothly outward (`walk_normal_34.webp`)
  ///   while the hardware window-occlusion mask progressively slices her body out from behind the window border!
  /// Phase B (`1.45..2.55s`): Once 100% clear of the window border, removes the mask and plays `t_walk_34_to_idle.webp`
  ///   with a gentle final deceleration step turning forward into resting `idle.front` (ZERO teleport, ZERO flash!).
  public func performSidePeekWalkOut(
    windowFrame: CoreRect,
    edge: MacOSWindowGeometrySensor.WindowSideEdge,
    peekOriginY: CGFloat,
    screenVisibleFrame: CoreRect,
    onFinished: @escaping @MainActor (_ finalOrigin: NSPoint) -> Void
  ) {
    cancelSidePeekWalkOut(clearOcclusion: false)
    guard let panel = actorPanels[ActorRef.primaryPet.id] else {
      onFinished(.zero)
      return
    }
    let startOrigin = Self.sidePeekHiddenBehindOrigin(
      for: windowFrame,
      edge: edge,
      peekOriginY: peekOriginY,
      petScale: petScale
    )
    let emergeOrigin = Self.sidePeekWalkOutDestination(
      for: windowFrame,
      edge: edge,
      peekOriginY: peekOriginY,
      screenVisibleFrame: screenVisibleFrame,
      petScale: petScale
    )
    let walkOutSign: CGFloat = (edge == .left) ? -1.0 : 1.0
    let clampedScale = max(0.75, min(2.2, petScale))
    let panelDim = round(Self.floatingBasePanelSize * clampedScale)
    let vfMinX = CGFloat(screenVisibleFrame.x) + 12.0
    let vfMaxX = max(vfMinX, CGFloat(screenVisibleFrame.x + screenVisibleFrame.width) - panelDim - 12.0)
    let finalOrigin = NSPoint(
      x: round(min(max(emergeOrigin.x + walkOutSign * 16.0 * clampedScale, vfMinX), vfMaxX)),
      y: emergeOrigin.y
    )

    if skipsGravityFallAnimationForTesting {
      panel.petView.windowOcclusionScreenRect = nil
      panel.petView.clearParabolicJumpClipOverride()
      setPrimaryFacing(left: false)
      panel.setFrameOrigin(finalOrigin)
      onFinished(finalOrigin)
      return
    }

    let occNSRect = NSRect(x: windowFrame.x, y: windowFrame.y, width: windowFrame.width, height: windowFrame.height)
    let facingLeft = (edge == .left)
    let baseDirs = kernel.packRegistry.prioritizedAssetDirectories
    let walkDuration: CFTimeInterval = 1.45
    let settleDuration: CFTimeInterval = 1.10
    let totalDuration = walkDuration + settleDuration

    setPrimaryFacing(left: facingLeft)
    panel.setFrameOrigin(startOrigin)
    panel.petView.windowOcclusionScreenRect = occNSRect
    _ = panel.petView.applyParabolicJumpFrame(
      clipAsset: "clips/walk_normal_34.webp",
      progress: 0.0,
      facingLeft: facingLeft,
      baseDirectories: baseDirs,
      skipCrossfade: true
    )
    panel.petView.syncWindowOcclusionMask()

    sidePeekWalkOutStartTime = CACurrentMediaTime()
    sidePeekWalkOutCompletion = onFinished

    let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let activePanel = self.actorPanels[ActorRef.primaryPet.id] else {
          self?.cancelSidePeekWalkOut(clearOcclusion: true)
          return
        }
        let elapsed = CACurrentMediaTime() - self.sidePeekWalkOutStartTime
        if elapsed < walkDuration {
          let u = CGFloat(max(0.0, min(1.0, elapsed / walkDuration)))
          let x = startOrigin.x + (emergeOrigin.x - startOrigin.x) * u
          let y = startOrigin.y + (emergeOrigin.y - startOrigin.y) * u
          activePanel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
          // Advance walk_normal_34.webp (`230f @ 60fps = 3.833s`) at true native walking cadence
          let walkPhase = (elapsed / 3.833).truncatingRemainder(dividingBy: 1.0)
          _ = activePanel.petView.applyParabolicJumpFrame(
            clipAsset: "clips/walk_normal_34.webp",
            progress: walkPhase,
            facingLeft: facingLeft,
            baseDirectories: baseDirs,
            skipCrossfade: true
          )
          activePanel.petView.syncWindowOcclusionMask()
          return
        }

        // Phase B: Cleared the window border -> remove occlusion mask & decelerate forward into idle.front!
        if activePanel.petView.windowOcclusionScreenRect != nil {
          activePanel.petView.windowOcclusionScreenRect = nil
        }
        let settleElapsed = elapsed - walkDuration
        let s = max(0.0, min(1.0, settleElapsed / settleDuration))
        // Smooth quadratic ease-out (`1 - (1 - s)^2`) for the final deceleration stride
        let easeOut = CGFloat(1.0 - (1.0 - s) * (1.0 - s))
        let x = emergeOrigin.x + (finalOrigin.x - emergeOrigin.x) * easeOut
        activePanel.setFrameOrigin(NSPoint(x: round(x), y: finalOrigin.y))
        _ = activePanel.petView.applyParabolicJumpFrame(
          clipAsset: "clips/t_walk_34_to_idle.webp",
          progress: s,
          facingLeft: facingLeft,
          baseDirectories: baseDirs,
          skipCrossfade: true
        )

        if elapsed >= totalDuration {
          let done = self.sidePeekWalkOutCompletion
          self.sidePeekWalkOutTimer?.invalidate()
          self.sidePeekWalkOutTimer = nil
          self.sidePeekWalkOutCompletion = nil
          activePanel.setFrameOrigin(finalOrigin)
          activePanel.petView.windowOcclusionScreenRect = nil
          activePanel.petView.clearParabolicJumpClipOverride()
          self.setPrimaryFacing(left: false)
          done?(finalOrigin)
        }
      }
    }
    t.tolerance = 0.002
    RunLoop.main.add(t, forMode: .common)
    sidePeekWalkOutTimer = t
  }

  /// Displays a soft butter-cream landing indicator along the targeted window's top edge while dragging overhead.
  public func showWindowDropLedgeIndicator(windowFrame: CoreRect, petMidX: CGFloat) {
    guard isActive else { return }
    isWindowDropLedgeIndicatorVisible = true
    guard !skipsGravityFallAnimationForTesting else { return }
    let indicator = dropIndicatorPanel ?? {
      let p = WindowDropIndicatorPanel()
      dropIndicatorPanel = p
      return p
    }()
    let w = indicator.frame.width
    let minX = CGFloat(windowFrame.x) + 10.0
    let maxX = max(minX, CGFloat(windowFrame.x + windowFrame.width) - w - 10.0)
    let targetX = round(min(max(petMidX - w * 0.5, minX), maxX))
    let targetY = round(CGFloat(windowFrame.y + windowFrame.height) - WindowDropIndicatorPanel.barCenterLocalY)
    indicator.setFrameOrigin(NSPoint(x: targetX, y: targetY))
    if !indicator.isVisible {
      indicator.alphaValue = 0.0
      indicator.orderFrontRegardless()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.12
        indicator.animator().alphaValue = 1.0
      }
    }
  }

  public func hideWindowDropLedgeIndicator() {
    isWindowDropLedgeIndicatorVisible = false
    guard let indicator = dropIndicatorPanel, indicator.isVisible else { return }
    indicator.orderOut(nil)
  }

  public private(set) var isWindowDropLedgeIndicatorVisible: Bool = false
  public var windowDropLedgeHintLabelForTesting: String { WindowDropIndicatorPanel.hintLabelText }

  /// Only the host knows which workspace surfaces are actually visible. Take a
  /// fresh snapshot for each movement, including a final check at touchdown.
  var hostObstacleRects: @MainActor () -> [NSRect] = { [] }

  private func avoidance(for size: NSSize) -> HostObstacleAvoidanceSolver? {
    let obstacles = hostObstacleRects()
    guard !obstacles.isEmpty else { return nil }
    return HostObstacleAvoidanceSolver(
      hostObstacleRects: obstacles.map { CoreRect($0.integral) },
      petSize: CoreSize(width: size.width, height: size.height), breathingMargin: 12
    )
  }

  func canRoam(from frame: NSRect, to target: NSPoint, wrapping: Bool = false) -> Bool {
    guard let solver = avoidance(for: frame.size) else { return true }
    let end = CorePoint(x: round(target.x), y: round(target.y))
    if wrapping { return solver.allowsLanding(at: end) }
    return solver.allowsRoaming(from: CorePoint(x: frame.minX, y: frame.minY), to: end)
  }

  /// Search only the contact strip. Both the standing and seated bounds must
  /// stay clear throughout the authored descent onto the ledge.
  func windowSeat(
    on window: WindowGeometrySnapshot, frame: NSRect, preferredX: CGFloat
  ) -> (origin: NSPoint, minX: CGFloat, maxX: CGFloat)? {
    guard window.isOnScreen, !window.isMinimized, !window.isFullscreen else { return nil }
    let edge = window.frame, screen = window.screenVisibleFrame
    let edgeLower = ceil(edge.x + 14)
    let edgeUpper = floor(edge.x + edge.width - 14 - frame.width)
    guard edgeLower <= edgeUpper else { return nil }
    let screenIntersectsEdgeX = (edge.x + edge.width > screen.x) && (edge.x < screen.x + screen.width)
    let lower = screenIntersectsEdgeX ? ceil(max(edgeLower, screen.x)) : edgeLower
    let upper = screenIntersectsEdgeX ? floor(min(edgeUpper, screen.x + screen.width - frame.width)) : edgeUpper
    let seatY = round(edge.y + edge.height - primarySeatLocalY - 1.5)
    let footY = round(edge.y + edge.height - primaryFootLocalY - 1.5)
    guard lower <= upper, seatY >= screen.y, footY + frame.height <= screen.y + screen.height else { return nil }
    let size = NSSize(width: frame.width, height: frame.height + footY - seatY)
    let proposed = CorePoint(x: min(upper, max(lower, round(preferredX))), y: seatY)
    let strip = CoreRect(x: lower, y: seatY, width: upper - lower + size.width, height: size.height)
    let x: Double
    if let solver = avoidance(for: size) {
      guard let point = solver.resolve(.jump, from: CorePoint(x: frame.minX, y: frame.minY),
                                       to: proposed, visibleFrame: strip),
            point.y == seatY, point.x >= lower, point.x <= upper else { return nil }
      x = point.x
    } else {
      x = proposed.x
    }
    return (NSPoint(x: x, y: skipsGravityFallAnimationForTesting ? seatY : footY), CGFloat(lower), CGFloat(upper))
  }

  func clearLanding(
    at point: NSPoint, for frame: NSRect, within visibleFrame: NSRect? = nil
  ) -> NSPoint? {
    guard let solver = avoidance(for: frame.size) else { return point }
    let target = CorePoint(x: round(point.x), y: round(point.y))
    if solver.allowsLanding(at: target) { return point }
    let bounds = visibleFrame ?? NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame
      ?? primaryActorPanel?.screen?.visibleFrame ?? BufferWindowController.fallbackVisibleFrame
    let start = CorePoint(x: frame.minX, y: frame.minY)
    // Keep contact with the current ledge when only part of it is obstructed.
    if primaryPerchedOnWindowEdge, let ledge = patrolBoundsOverride {
      let lower = max(ceil(ledge.minX), bounds.minX)
      let upper = min(floor(ledge.maxX), bounds.maxX - frame.width)
      let strip = CoreRect(x: lower, y: target.y, width: upper - lower + frame.width, height: frame.height)
      if let replacement = solver.resolve(.jump, from: start, to: target, visibleFrame: strip) {
        return NSPoint(x: replacement.x, y: replacement.y)
      }
    }
    return solver.resolve(.jump, from: start, to: target, visibleFrame: CoreRect(bounds))
      .map { NSPoint(x: $0.x, y: $0.y) }
  }

  /// A rescue must be fully on screen even when the previous display vanished.
  /// Prefer breathing room, then allow touching edges before declaring no space.
  func clearSpot(in visibleFrames: [NSRect]) -> NSPoint? {
    guard let frame = primaryActorScreenFrame else { return nil }
    let obstacles = hostObstacleRects().map { CoreRect($0.integral) }
    let size = CoreSize(width: frame.width, height: frame.height)
    let start = CorePoint(x: frame.minX, y: frame.minY)
    for margin in [12.0, 0.0] {
      let solver = HostObstacleAvoidanceSolver(hostObstacleRects: obstacles, petSize: size, breathingMargin: margin)
      for screen in visibleFrames {
        let target = CorePoint(x: round(screen.maxX - frame.width - 48), y: round(screen.minY + 28))
        if let point = solver.resolve(.jump, from: start, to: target, visibleFrame: CoreRect(screen)) {
          return NSPoint(x: point.x, y: point.y)
        }
      }
    }
    return nil
  }

  func relocatePetToClearSpot(at origin: NSPoint) {
    cancelActiveJump()
    cancelActiveGravityFall()
    cancelSidePeekWalkOut()
    rainWalkOrbitAnchor = nil
    resetPatrolLegDistance()
    primaryActorPanel?.setFrameOrigin(origin)
    syncPrimaryHoverCursorIfNeeded(force: true)
    syncThoughtBubbleAnchorIfNeeded()
  }

  public func setPrimaryActorOrigin(
    _ origin: NSPoint, animated: Bool, duration: TimeInterval = 0.22,
    onArrival: (@MainActor () -> Void)? = nil
  ) {
    guard let panel = actorPanels[ActorRef.primaryPet.id] else { return }
    let desired = NSPoint(x: round(origin.x), y: round(origin.y))
    let rounded: NSPoint
    if primaryPerchedOnWindowEdge {
      guard let safe = clearLanding(at: desired, for: panel.frame), safe.y == desired.y,
            patrolBoundsOverride.map({ safe.x >= floor($0.minX) && safe.x <= ceil($0.maxX) }) ?? true else { return }
      rounded = safe
    } else {
      rounded = desired
    }
    guard canRoam(from: panel.frame, to: rounded, wrapping: !animated) else { return }
    guard abs(panel.frame.origin.x - rounded.x) > 0.5 || abs(panel.frame.origin.y - rounded.y) > 0.5 else {
      onArrival?()
      return
    }
    if animated && !skipsGravityFallAnimationForTesting {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = duration
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        panel.animator().setFrameOrigin(rounded)
      } completionHandler: {
        if let onArrival { Task { @MainActor in onArrival() } }
      }
    } else {
      panel.setFrameOrigin(rounded)
      if panel.petView.windowOcclusionScreenRect != nil {
        panel.petView.syncWindowOcclusionMask()
      }
      onArrival?()
    }
  }

  public func resetPatrolLegDistance() {
    patrolLegTraveledPt = 0
    desktopRoamSlopeY = 0
    desktopRoamLegRemainingPt = 0
    desktopRoamAccumY = 0
  }

  public var primaryActorScreenFrame: NSRect? {
    guard isActive else { return nil }
    return actorPanels[ActorRef.primaryPet.id]?.frame
  }

  /// WindowServer numbers of all mounted floating pet panels + drop indicator (so window scans ignore only pet UI, not main app windows!).
  public var mountedActorWindowNumbers: Set<Int> {
    var nums = Set(actorPanels.values.map(\.windowNumber).filter { $0 > 0 })
    if let indNum = dropIndicatorPanel?.windowNumber, indNum > 0 {
      nums.insert(indNum)
    }
    if let qbeNum = PetChoiceBubbleController.shared.activePanelWindowNumber {
      nums.insert(qbeNum)
    }
    return nums
  }

  /// The mounted desktop panel used by the single-window handoff.
  var primaryActorPanel: ActorSlotPanel? {
    actorPanels[ActorRef.primaryPet.id]
  }

  public var primaryPlaybackTelemetry: LayeredPetView.PlaybackTelemetry? {
    actorPanels[ActorRef.primaryPet.id]?.petView.playbackTelemetry
  }

  /// Optional test hook allowing unit tests to simulate `.entering` / `.exiting` transition phases deterministically.
  public var testingLifecyclePhaseOverride: PetLifecyclePhase? = nil

  /// Real GPU playback lifecycle phase of the primary actor (`.entering` / `.exiting` / `.performing` / `.resting` / `.midairLocked`).
  public var primaryActionLifecyclePhase: PetLifecyclePhase {
    if let override = testingLifecyclePhaseOverride {
      return override
    }
    if isPerformingAnyMidairPhysics {
      let cur = actorPanels[ActorRef.primaryPet.id]?.petView.playbackTelemetry.intentId ?? "pickup.fall"
      return .midairLocked(intent: cur)
    }
    guard let panel = actorPanels[ActorRef.primaryPet.id] else {
      return .resting
    }
    return panel.petView.actionLifecyclePhase
  }

  public var primaryRemainingTransitionMs: Int64 {
    actorPanels[ActorRef.primaryPet.id]?.petView.remainingTransitionMs ?? 0
  }

  public func setPrimaryTransitionGeneration(_ generation: UInt64) {
    actorPanels[ActorRef.primaryPet.id]?.petView.activeTransitionGeneration = generation
  }

  public var isPrimaryInAnyChoreography: Bool {
    actorPanels[ActorRef.primaryPet.id]?.petView.hasActiveChoreography ?? false
  }

  public func setPrimaryFacing(left: Bool) {
    actorPanels[ActorRef.primaryPet.id]?.petView.setPreferredFacing(left: left)
  }

  public func setAllowsDragPickup(_ enabled: Bool) {
    allowsDragPickup = enabled
    for panel in actorPanels.values {
      panel.petView.allowsDragPickup = enabled
    }
  }

  func triggerAttentionPreCue() {
    triggerPrimaryJellyImpulse(strength: 0.09)
    primaryActorPanel?.petView.nudgeAttentionGaze()
    lastSampledMousePoint = nil
    gazeTickDivider = 1
    samplePrimaryLiveGazeIfNeeded()
  }

  var primaryPlaybackIdentity: PlaybackIdentity? { primaryActorPanel?.petView.playbackIdentity }
  var primaryMountGeneration: UInt64? { primaryActorPanel?.petView.mountGeneration }
  var presentingMouthPoint: CGPoint? { primaryActorPanel?.petView.mouthScreenPoint }

  public var primaryMouthScreenPoint: NSPoint? {
    guard let panel = actorPanels[ActorRef.primaryPet.id], panel.isVisible else { return nil }
    return panel.petView.mouthScreenPoint
  }

  public var primaryBellyScreenPoint: NSPoint? {
    guard let panel = actorPanels[ActorRef.primaryPet.id], panel.isVisible else { return nil }
    let frame = panel.frame
    let canonicalH = frame.height * Self.floatingHeightRatio
    return NSPoint(x: frame.midX, y: frame.minY + primaryFootLocalY + canonicalH * 0.44)
  }

  public func setDropHoverAura(_ active: Bool) {
    primaryActorPanel?.petView.setDropHoverAura(active && (acceptsExternalDropFeed || !internalDropTypes.isEmpty) && isActive)
  }

  public func setApproachStance(_ stance: ApproachStanceSpec?) {
    let effective = isActive && (acceptsExternalDropFeed || !internalDropTypes.isEmpty) ? stance : nil
    if effective != nil { wakeToHighCadenceIfNeeded() }
    primaryActorPanel?.petView.setApproachStance(effective)
  }

  public func emitParticles(_ spec: ProceduralParticleSpec) {
    primaryActorPanel?.petView.emitParticles(spec)
  }

  func triggerCelebrationSparks() { emitParticles(.sparks) }

  func revokePresentation(owner: UUID) {
    primaryActorPanel?.petView.revokePresentation(owner: owner)
  }

  func playTimedOverlay(_ spec: AnimatedOverlayEffectSpec, token: LiftSessionToken) {
    primaryActorPanel?.petView.beginTimedOverlay(spec, token: token)
  }
  func clearDropEffects(owner: UUID? = nil) {
    actorPanels[ActorRef.primaryPet.id]?.petView.clearDropEffects(owner: owner)
  }

  public func triggerPrimaryJellyImpulse(strength: CGFloat = 0.36) {
    wakeToHighCadenceIfNeeded()
    actorPanels[ActorRef.primaryPet.id]?.triggerJellyImpulse(strength: strength)
  }

  /// Toggles pure-GPU 60Hz expressive pondering posture (upward eye-darts + curiosity tilt + rising matte-clay beads).
  public func setPrimaryThinkingActive(_ active: Bool) {
    if active {
      wakeToHighCadenceIfNeeded()
    }
    actorPanels[ActorRef.primaryPet.id]?.petView.isThinkingActive = active
  }

  public var isPrimaryThinkingActive: Bool {
    actorPanels[ActorRef.primaryPet.id]?.petView.isThinkingActive ?? false
  }

  public func triggerPrimaryLandingBounce() {
    wakeToHighCadenceIfNeeded()
    actorPanels[ActorRef.primaryPet.id]?.petView.triggerLandingBounce()
  }

  public func armPrimaryOneShotChoreography(_ choreography: LayeredPetView.OneShotBeatChoreography) {
    actorPanels[ActorRef.primaryPet.id]?.petView.armOneShotChoreography(choreography)
  }

  public func armPrimaryMultiStageChoreography(_ choreography: LayeredPetView.MultiStageClipChoreography) {
    actorPanels[ActorRef.primaryPet.id]?.petView.armMultiStageChoreography(choreography)
  }

  public func clearPrimaryOneShotChoreography() {
    actorPanels[ActorRef.primaryPet.id]?.petView.clearOneShotChoreography()
  }

  public func extendPrimaryChoreographyHold(by extraSeconds: TimeInterval) {
    actorPanels[ActorRef.primaryPet.id]?.petView.extendActiveChoreographyHold(by: extraSeconds)
  }

  public var isPrimaryInActiveChoreographyAfterCue: Bool {
    actorPanels[ActorRef.primaryPet.id]?.petView.isInActiveChoreographyAfterCue ?? false
  }

  public var primaryChoreographyHoldRemaining: TimeInterval {
    actorPanels[ActorRef.primaryPet.id]?.petView.activeChoreographyHoldRemaining ?? 0
  }

  public func showPrimaryThought(_ text: String, mood: PetThoughtMood = .daydream, duration: TimeInterval = 4.6) {
    showPrimaryBubble(text, style: .thought(mood: mood), duration: duration)
  }

  /// Seamlessly updates an already-visible Thought Cloud in place (no tear-down blink) during multi-beat thinking.
  public func morphPrimaryThought(_ text: String, mood: PetThoughtMood = .thinking, duration: TimeInterval = 5.0) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    primaryBubbleOwner = nil
    lastShownBubbleText = trimmed
    lastShownBubbleStyle = .thought(mood: mood)
    guard isActive, let panel = actorPanels[ActorRef.primaryPet.id], panel.isVisible else { return }
    let crownY = primaryBubbleCrownLocalY(for: panel)
    thoughtBubblePanel.morphThoughtInPlace(
      text: trimmed,
      mood: mood,
      theme: currentTheme,
      extendDuration: duration,
      petScreenFrame: panel.frame,
      crownLocalY: crownY,
      preferredTailOnLeft: preferredBubbleTailOnLeft(for: panel)
    )
  }

  public func showPrimaryBubble(
    _ text: String, style: PetBubbleStyle = .speech, duration: TimeInterval = 2.6, owner: String? = nil
  ) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      dismissPrimaryBubble(owner: owner)
      return
    }
    primaryBubbleOwner = owner
    lastShownBubbleText = trimmed
    lastShownBubbleStyle = style
    guard isActive, let panel = actorPanels[ActorRef.primaryPet.id], panel.isVisible else { return }
    let crownY = primaryBubbleCrownLocalY(for: panel)
    thoughtBubblePanel.show(
      text: trimmed,
      style: style,
      theme: currentTheme,
      duration: duration,
      petScreenFrame: panel.frame,
      crownLocalY: crownY,
      preferredTailOnLeft: preferredBubbleTailOnLeft(for: panel)
    )
  }

  public func dismissPrimaryBubble(owner: String? = nil) {
    if let owner, primaryBubbleOwner != owner { return }
    primaryBubbleOwner = nil
    thoughtBubblePanel.dismiss()
  }

  /// Presents a compact, non-activating Pure-Clay Quick-Beat Event (QBE) card above Naiwa with 1–2 tactile pills
  /// and a draining warm amber-honey countdown bar. Also tracks full state cleanly in headless unit tests!
  public func showPrimaryQuickBeatEvent(
    _ spec: QuickBeatEventSpec,
    style: PetBubbleStyle = .speech,
    onSelect: @escaping @MainActor (String) -> Void,
    onTimeout: @escaping @MainActor () -> Void
  ) {
    dismissPrimaryQuickBeatEvent()
    dismissPrimaryBubble()
    activeQuickBeatEventSpec = spec
    lastQuickBeatEventSpec = spec
    lastShownBubbleText = spec.promptText
    lastShownBubbleStyle = style
    activeQuickBeatOnSelect = onSelect
    activeQuickBeatOnTimeout = onTimeout

    guard isActive,
          !skipsGravityFallAnimationForTesting,
          let panel = actorPanels[ActorRef.primaryPet.id],
          panel.isVisible else {
      return
    }
    PetChoiceBubbleController.shared.presentQuickBeatEvent(
      spec: spec,
      anchorFrame: panel.frame,
      theme: choiceTheme,
      onSelect: { [weak self] optionId in
        guard let self, self.activeQuickBeatEventSpec?.id == spec.id else { return }
        let handler = self.activeQuickBeatOnSelect
        self.clearQuickBeatTrackingOnly()
        handler?(optionId)
      },
      onTimeout: { [weak self] in
        guard let self, self.activeQuickBeatEventSpec?.id == spec.id else { return }
        let handler = self.activeQuickBeatOnTimeout
        self.clearQuickBeatTrackingOnly()
        handler?()
      }
    )
  }

  public private(set) var quickBeatHighlightPulseCount: Int = 0

  /// Gently brightens & nudges the active QBE card when the user pokes Naiwa's body while QBE is visible (Axiom 2).
  public func pulsePrimaryQuickBeatCardHighlight() {
    guard activeQuickBeatEventSpec != nil else { return }
    quickBeatHighlightPulseCount += 1
    PetChoiceBubbleController.shared.pulseQuickBeatCardHighlight()
  }

  public func dismissPrimaryQuickBeatEvent() {
    clearQuickBeatTrackingOnly()
    PetChoiceBubbleController.shared.dismissQuickBeatEvent()
  }

  /// Deterministic test hook: simulates clicking one QBE pill option in headless unit tests.
  @discardableResult
  public func triggerQuickBeatOptionForTesting(_ optionId: String) -> Bool {
    guard let spec = activeQuickBeatEventSpec,
          spec.options.contains(where: { $0.id == optionId }) else {
      return false
    }
    let handler = activeQuickBeatOnSelect
    dismissPrimaryQuickBeatEvent()
    handler?(optionId)
    return true
  }

  /// Deterministic test hook: simulates the QBE countdown bar draining to zero without user intervention.
  @discardableResult
  public func expireQuickBeatEventForTesting() -> Bool {
    guard activeQuickBeatEventSpec != nil else { return false }
    let handler = activeQuickBeatOnTimeout
    dismissPrimaryQuickBeatEvent()
    handler?()
    return true
  }

  private func clearQuickBeatTrackingOnly() {
    activeQuickBeatEventSpec = nil
    activeQuickBeatOnSelect = nil
    activeQuickBeatOnTimeout = nil
  }

  private func preferredBubbleTailOnLeft(for panel: ActorSlotPanel) -> Bool? {
    let tel = panel.petView.playbackTelemetry
    if tel.intentId == "walk.normal" || tel.intentId == "walk.strut" || tel.intentId == "run.sprint" {
      // Trail gently behind Naiwa's walking direction (walking left -> cloud trails top-right; walking right -> top-left)
      return tel.facingLeft
    }
    return nil
  }

  private func primaryBubbleCrownLocalY(for panel: ActorSlotPanel) -> CGFloat {
    let h = panel.frame.height
    let canonicalH = h * Self.floatingHeightRatio
    let groundY = h * 0.5 - canonicalH * 0.5 + LayeredPetView.defaultBaseVerticalOffset
    return groundY + canonicalH * 0.88
  }

  private var lastSyncedBubbleAnchorFrame: NSRect = .zero
  private var lastSyncedBubbleTailPref: Bool? = nil
  private var lastHoverSampleMouse: NSPoint = NSPoint(x: CGFloat.nan, y: CGFloat.nan)
  private var lastHoverWasInsidePanel: Bool = false
  private var lastHoverActorFrame: NSRect = .zero
  private var lastHoverButtons: Int = 0
  private var localPointerMonitor: Any?
  private var globalPointerMonitor: Any?

  private func installPointerMonitorsIfNeeded() {
    guard localPointerMonitor == nil && globalPointerMonitor == nil else { return }
    let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      self?.syncPrimaryHoverCursorIfNeeded(fromPointerMonitor: true)
      return event
    }
    globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          self?.syncPrimaryHoverCursorIfNeeded(fromPointerMonitor: true)
        }
      } else {
        Task { @MainActor [weak self] in
          self?.syncPrimaryHoverCursorIfNeeded(fromPointerMonitor: true)
        }
      }
    }
  }

  private func removePointerMonitors() {
    if let local = localPointerMonitor {
      NSEvent.removeMonitor(local)
      localPointerMonitor = nil
    }
    if let global = globalPointerMonitor {
      NSEvent.removeMonitor(global)
      globalPointerMonitor = nil
    }
  }

  private func syncThoughtBubbleAnchorIfNeeded() {
    guard let panel = actorPanels[ActorRef.primaryPet.id], panel.isVisible else { return }
    PetChoiceBubbleController.shared.repositionQuickBeatEventIfVisible(anchorFrame: panel.frame)
    guard thoughtBubblePanel.isShowingBubble else {
      lastSyncedBubbleAnchorFrame = .zero
      return
    }
    let tailPref = preferredBubbleTailOnLeft(for: panel)
    if panel.frame == lastSyncedBubbleAnchorFrame && tailPref == lastSyncedBubbleTailPref {
      return
    }
    lastSyncedBubbleAnchorFrame = panel.frame
    lastSyncedBubbleTailPref = tailPref
    thoughtBubblePanel.updateAnchor(
      petScreenFrame: panel.frame,
      crownLocalY: primaryBubbleCrownLocalY(for: panel),
      preferredTailOnLeft: tailPref
    )
  }

  private func syncPrimaryHoverCursorIfNeeded(force: Bool = false, fromPointerMonitor: Bool = false) {
    guard isActive, !isSystemSuspended else { return }
    let now = CACurrentMediaTime()
    let mouse = NSEvent.mouseLocation
    let pressed = NSEvent.pressedMouseButtons
    let isLeftPressed = (pressed & 1) != 0
    DesktopPointerRouting.shared.reconcileButtonState(isLeftPressed: isLeftPressed)
    let isAnyPressed = (pressed != 0)
    let internalDrag = DesktopInputOwnershipController.shared.isInternalDragSessionActive

    for (actorId, panel) in actorPanels {
      guard panel.isVisible else { continue }
      if actorId == ActorRef.primaryPet.id {
        let inside = panel.frame.contains(mouse)
        let frameMoved = (panel.frame != lastHoverActorFrame)
        let buttonsChanged = (pressed != lastHoverButtons)
        // Fast O(1) early-out whenever the pointer is outside the panel and already click-through/unhovered
        // (even while moving across the rest of the screen at 120–1000Hz!).
        if !force
            && !inside
            && !lastHoverWasInsidePanel
            && !frameMoved
            && !buttonsChanged
            && !internalDrag
            && panel.ignoresMouseEvents
            && !panel.petView.hasActiveHoverOrDragState {
          if fromPointerMonitor {
            PetPerfLogger.shared.recordMouseEvent(earlyOut: true)
          }
          continue
        }
        // Crossing a silhouette edge must update click-through on this event.
        if fromPointerMonitor { PetPerfLogger.shared.recordMouseEvent(earlyOut: false) }
        lastHoverSampleMouse = mouse
        lastHoverWasInsidePanel = inside
        lastHoverActorFrame = panel.frame
        lastHoverButtons = pressed
      }
      _ = panel.syncMousePassThroughAndCursor(
        screenMouse: mouse,
        isLeftButtonPressed: isLeftPressed,
        isAnyButtonPressed: isAnyPressed,
        now: now
      )
    }
  }

  /// Deterministic test helper driving the exact same live click-through + sculpted cursor sync path
  /// for a caller-specified screen coordinate without depending on hardware mouse position.
  /// Pressed drag-to-feed samples model an external source by default. Pass nil
  /// to exercise a plain press or let the real routing owner take precedence.
  @discardableResult
  public func syncPrimaryPointerPassThroughForTesting(
    screenPoint: NSPoint,
    isLeftButtonPressed: Bool = false,
    dragSource: DesktopInputOwnership? = .externalFileDrag,
    now: TimeInterval = CACurrentMediaTime()
  ) -> (hitInteractive: Bool, ignoresMouseEvents: Bool)? {
    guard let panel = actorPanels[ActorRef.primaryPet.id] else { return nil }
    let input = DesktopInputOwnershipController.shared
    let simulatedDrag = isLeftButtonPressed && !input.isPressed && panel.petView.acceptsExternalDropFeed
      ? dragSource.flatMap(input.beginDrag) : nil
    defer { if let simulatedDrag { input.release(.mouseUp, generation: simulatedDrag) } }
    let hit = panel.syncMousePassThroughAndCursor(
      screenMouse: screenPoint,
      isLeftButtonPressed: isLeftButtonPressed,
      isAnyButtonPressed: isLeftButtonPressed,
      now: now
    )
    return (hitInteractive: hit, ignoresMouseEvents: panel.ignoresMouseEvents)
  }

  /// Set `true` in deterministic unit tests so snack consumption completes synchronously without a 0.34s flight timer.
  public var skipsSnackFlightAnimationForTesting: Bool = false

  /// Tosses a warm-clay snack parabolically into Naiwa's mouth (or sky-entry point when handing off
  /// directly into a bespoke 60fps `eat.*` catch-and-eat clip, avoiding duplicate 2D/3D snacks).
  /// Runs synchronously in headless tests when no visible panel is mounted on WindowServer.
  public func tossSnackToPrimaryActor(
    _ snack: SnackKind,
    from startPoint: NSPoint?,
    outcome: FeedingOutcome,
    willPlayBespokeEatClip: Bool = false,
    onConsumed: @escaping @MainActor () -> Void
  ) {
    guard !skipsSnackFlightAnimationForTesting, let panel = actorPanels[ActorRef.primaryPet.id], panel.isVisible else {
      onConsumed()
      return
    }
    let panelFrame = panel.frame
    let canonicalH = panelFrame.height * Self.floatingHeightRatio
    let targetPoint: NSPoint
    if willPlayBespokeEatClip {
      // Arc smoothly up to the top entry border above Naiwa's head so the bespoke 60fps clip's
      // 3D snack seamlessly drops straight from that exact point into Naiwa's paws!
      targetPoint = NSPoint(x: panelFrame.midX, y: panelFrame.maxY + 4)
    } else {
      targetPoint = NSPoint(
        x: panelFrame.midX,
        y: panelFrame.minY + primaryFootLocalY + canonicalH * 0.56
      )
    }
    let launchPoint: NSPoint
    if let explicit = startPoint, hypot(explicit.x - targetPoint.x, explicit.y - targetPoint.y) > 48 {
      launchPoint = explicit
    } else {
      launchPoint = NSPoint(x: targetPoint.x - 135, y: targetPoint.y - (willPlayBespokeEatClip ? 36 : -42))
    }

    if willPlayBespokeEatClip {
      // Launch Naiwa's brisk 60fps catch-and-eat animation immediately in parallel with a snappy 0.26s sky-entry arc
      // so Naiwa lifts his head & opens his paws as the snack flies up, meeting the 3D drop seamlessly with zero sloth lag!
      ClaySnackTossController.shared.toss(
        snack: snack,
        from: launchPoint,
        to: targetPoint,
        maxDuration: 0.26
      ) {}
      onConsumed()
      return
    }

    ClaySnackTossController.shared.toss(snack: snack, from: launchPoint, to: targetPoint) { [weak self] in
      guard let self, let livePanel = self.actorPanels[ActorRef.primaryPet.id] else {
        onConsumed()
        return
      }
      livePanel.petView.triggerChewSequence(accepted: outcome.accepted)
      let particleStyle: LayeredPetView.ClayFeedingParticleStyle
      if !outcome.accepted || outcome.isPickyRepeat {
        particleStyle = .pickyDrops
      } else if outcome.triggersSpicyDance {
        particleStyle = .spicySteam
      } else {
        particleStyle = .happyHearts
      }
      livePanel.petView.triggerFeedingParticles(style: particleStyle)
      onConsumed()
    }
  }

  public func triggerPrimaryFeedingParticles(style: LayeredPetView.ClayFeedingParticleStyle) {
    actorPanels[ActorRef.primaryPet.id]?.petView.triggerFeedingParticles(style: style)
  }

  public func setPrimaryLivingEmotion(_ emotionKey: String) {
    primaryLivingEmotionKey = emotionKey
    actorPanels[ActorRef.primaryPet.id]?.setLivingEmotion(emotionKey)
  }

  public var primaryActorUsingGPUFastPath: Bool {
    actorPanels[ActorRef.primaryPet.id]?.petView.isUsingGPUFastPathNow ?? false
  }

  public var primaryActorLivingIdleActive: Bool {
    actorPanels[ActorRef.primaryPet.id]?.petView.isLivingIdleCurrentlyActive ?? false
  }

  public var primaryPendulumDegrees: Double {
    actorPanels[ActorRef.primaryPet.id]?.petView.currentPendulumDegrees ?? 0.0
  }

  public func reassertActiveSpace() {
    guard isActive else { return }
    for panel in actorPanels.values {
      panel.reassertActiveSpaceBehavior(stationary: true)
      if !panel.isVisible {
        panel.orderFrontRegardless()
      }
    }
  }

  private let choiceTheme: ThemeController

  public init(kernel: PetKernel, themeController: ThemeController) {
    choiceTheme = themeController
    self.kernel = kernel
  }

  public func applyTheme(_ theme: UIThemeManifest) {
    currentTheme = theme
    thoughtBubblePanel.applyTheme(theme)
    for panel in actorPanels.values {
      panel.applyTheme(theme)
    }
  }

  public func setSupportsLeftQuickAdd(_ enabled: Bool) {
    guard enabled != supportsLeftQuickAdd else { return }
    supportsLeftQuickAdd = enabled
    for (actorId, panel) in actorPanels where actorId == ActorRef.primaryPet.id {
      panel.petView.showsLeftQuickAdd = enabled
      panel.sceneKitView?.showsLeftQuickAdd = enabled
      panel.activeRendererView.needsDisplay = true
    }
  }

  public func setAcceptsExternalDropFeed(_ enabled: Bool) {
    guard enabled != acceptsExternalDropFeed else { return }
    acceptsExternalDropFeed = enabled
    for (actorId, panel) in actorPanels where actorId == ActorRef.primaryPet.id {
      panel.petView.acceptsExternalDropFeed = enabled
    }
  }

  public func applyRendererMode(_ mode: PetRendererMode) {
    guard mode != rendererMode else { return }
    rendererMode = mode
    for panel in actorPanels.values {
      panel.setRendererMode(mode)
    }
    if isActive {
      kernel.syncActiveStage(stageId)
    }
  }

  private var prewarmedClipSnapshots: [Int: PetPlaybackSessionController.PrewarmedClipSnapshot] = [:]

  func installPrewarmedClips(_ snapshot: PetPlaybackSessionController.PrewarmedClipSnapshot) {
    guard snapshot.registryRevision == kernel.packRegistry.formAssetsRevision,
          snapshot.clearGeneration == AnimatedWebPClip.clearGeneration,
          snapshot.formId == kernel.stateStore.profile.activeFormId else { return }
    prewarmedClipSnapshots = prewarmedClipSnapshots.filter {
      $0.value.registryRevision == snapshot.registryRevision
        && $0.value.clearGeneration == snapshot.clearGeneration
        && $0.value.formId == snapshot.formId
    }
    prewarmedClipSnapshots[snapshot.batchIndex] = snapshot
    let liveRevision = kernel.packRegistry.formAssetsRevision
    for panel in actorPanels.values {
      if panel.petView.playback.globalRegistryRevision != liveRevision {
        panel.petView.registryDidChange(kernel.packRegistry)
      }
      panel.petView.installPrewarmedClips(snapshot)
    }
  }

  public func clearCachedAssetsAfterPackReload() {
    prewarmedClipSnapshots.removeAll()
    for panel in actorPanels.values { panel.clearAssetCache() }
    NativeAudioPlayer.shared.invalidateAudioCaches()
  }

  public func clearAllAssetCaches(resync: Bool = true) {
    prewarmedClipSnapshots.removeAll()
    for panel in actorPanels.values {
      if resync { panel.clearAssetCache() }
      else { panel.petView.registryDidChange(kernel.packRegistry) }
    }
    if resync { kernel.syncActiveStage(stageId) }
  }

  public static let floatingBasePanelSize: CGFloat = 196.0
  public static let floatingHeightRatio: CGFloat = 0.64
  public static let floatingBaseVerticalOffset: CGFloat = -18.0

  /// Proportionally scales every floating actor slot around its bottom-center foot anchor (0ms live update).
  public func applyScale(_ scale: Double) {
    let clamped = CGFloat(max(0.7, min(2.2, scale)))
    guard abs(clamped - petScale) > 0.001 else { return }
    petScale = clamped
    let newDim = round(Self.floatingBasePanelSize * clamped)
    for panel in actorPanels.values {
      let old = panel.frame
      let visibleFrame = panel.screen?.visibleFrame ?? NSScreen.screens.first {
        $0.frame.contains(NSPoint(x: old.midX, y: old.midY))
      }?.visibleFrame
      let frame = Self.scaledPanelFrame(from: old, scale: clamped, visibleFrame: visibleFrame)
      panel.setFrame(frame, display: true)
      panel.syncContentSize(NSSize(width: newDim, height: newDim))
      panel.petView.baseVerticalOffset = round(Self.floatingBaseVerticalOffset * clamped)
      panel.activeRendererView.needsDisplay = true
    }
  }

  static func scaledPanelFrame(from old: NSRect, scale: CGFloat, visibleFrame: NSRect?) -> NSRect {
    let dimension = round(floatingBasePanelSize * scale)
    let oldScale = old.height / floatingBasePanelSize
    let footRatio = (1 - floatingHeightRatio) * 0.5
    let oldFoot = old.height * footRatio + round(floatingBaseVerticalOffset * oldScale)
    let newFoot = dimension * footRatio + round(floatingBaseVerticalOffset * scale)
    var frame = NSRect(x: round(old.midX - dimension / 2), y: round(old.minY + oldFoot - newFoot),
                       width: dimension, height: dimension)
    if let visibleFrame {
      frame.origin = SystemLifecycleGuard.clampedOrigin(for: frame, within: [visibleFrame])
    }
    return frame
  }

  public struct DesktopLandingTarget {
    public let panelOrigin: NSPoint
    public let petCenterScreen: NSPoint
    public let petRenderedHeight: CGFloat
  }

  /// Computes the exact pixel-accurate desktop landing geometry so `CrossWindowLeapController`
  /// lands at the same position as the resting actor on the desktop.
  public func computeLandingTarget(nearWindowFrame windowFrame: NSRect) -> DesktopLandingTarget {
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(windowFrame) }) ?? NSScreen.main
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let panelSize: CGFloat = round(Self.floatingBasePanelSize * petScale)
    let vertOffset: CGFloat = round(Self.floatingBaseVerticalOffset * petScale)
    // Prefer landing cleanly to the right of the window's center; if window is near right edge,
    // still ensure a crisp visible horizontal arc across the window border.
    let desiredX = windowFrame.maxX - panelSize + 28.0
    let landX = min(max(vf.minX + 18.0, desiredX), vf.maxX - panelSize - 18.0)
    let desiredY = windowFrame.midY - panelSize * 0.42
    let landY = min(max(vf.minY + 30.0, desiredY), vf.maxY - panelSize - 24.0)
    // Snap panel origin to exact integral screen points to match AppKit NSWindow backing alignment (0.0pt jitter!)
    let proposed = NSPoint(x: round(landX), y: round(landY))
    let frame = NSRect(origin: proposed, size: NSSize(width: panelSize, height: panelSize))
    let panelOrigin = clearLanding(at: proposed, for: frame, within: vf) ?? primaryActorScreenFrame?.origin ?? proposed
    let renderedH = panelSize * Self.floatingHeightRatio
    let petCenter = NSPoint(
      x: panelOrigin.x + panelSize * 0.5,
      y: panelOrigin.y + panelSize * 0.5 + vertOffset
    )
    return DesktopLandingTarget(
      panelOrigin: panelOrigin,
      petCenterScreen: petCenter,
      petRenderedHeight: renderedH
    )
  }

  /// Returns the primary `ActorSlotPanel` mounted and ready to act as the SINGLE continuous
  /// rendering carrier throughout takeoff -> parabolic flight -> landing recovery -> resting idle.
  func acquirePrimaryPanelForSingleWindowLeap() -> ActorSlotPanel {
    mountActorOffscreen(
      ActorRef.primaryPet.id,
      initialAnchor: .freeDesktop(origin: CorePoint(x: 0, y: 0))
    )
    let panel = actorPanels[ActorRef.primaryPet.id]!
    panel.petView.setPresentationEnabled(true)
    panel.setRendererMode(.layered25D)
    panel.resetTransientVisualState()
    return panel
  }

  /// Completes a single-window leap IN PLACE on the exact same `ActorSlotPanel` (0 window handoffs!):
  /// marks stage active, clears `flightOverride` directly onto the settled resting sprite,
  /// and starts the living idle timer.
  func settleInPlaceAfterSingleWindowLeap(
    restingImage: NSImage?,
    settledOrigin: NSPoint,
    restingAssetName: String,
    restingIntentSignature: String? = nil
  ) {
    isActive = true
    if let primary = actorPanels[ActorRef.primaryPet.id] {
      let formId = kernel.stateStore.profile.activeFormId
      let form = kernel.packRegistry.forms[formId]
      primary.petView.updateLiveEyes(form?.liveEyes)
      primary.petView.updateLivingIdle(form?.livingIdle, baseDirectories: kernel.packRegistry.prioritizedAssetDirectories)
      primary.setLivingEmotion(primaryLivingEmotionKey)
      if let safe = clearLanding(at: settledOrigin, for: primary.frame) {
        primary.setFrameOrigin(safe)
      }
      primary.isMouseInteractionSuspended = false
      primary.alphaValue = 1.0
      primary.petView.settleFromFlightOverride(
        restingImage: restingImage,
        restingAssetName: restingAssetName,
        restingIntentSignature: restingIntentSignature ?? "onboarding.landed|\(restingAssetName)|"
      )
      if rendererMode == .sceneKit3D {
        primary.setRendererMode(.sceneKit3D)
      }
      syncPrimaryHoverCursorIfNeeded(force: true)
    }
    startTimerIfNeeded()
  }

  /// Pre-warms `ActorSlotPanel` inside macOS WindowServer at `alphaValue = 0.0` (invisible & click-through)
  /// during mid-flight so its GPU IOSurface is already allocated and hot BEFORE landing handoff!
  public func prewarmForAtomicHandoff(at origin: NSPoint) {
    TransitionDiagnostics.shared.log("desktop.prewarm", "origin=(\(origin.x),\(origin.y))")
    mountActorOffscreen(
      ActorRef.primaryPet.id,
      initialAnchor: .freeDesktop(origin: CorePoint(x: origin.x, y: origin.y))
    )
    if let primary = actorPanels[ActorRef.primaryPet.id] {
      primary.petView.setPresentationEnabled(!isSystemSuspended)
      primary.isMouseInteractionSuspended = true
      primary.ignoresMouseEvents = true
      primary.alphaValue = 0.0
      primary.setFrameOrigin(origin)
      primary.petView.resetTransientVisualState()
      primary.orderFrontRegardless()
      CATransaction.flush()
    }
  }

  /// Prepares the already GPU-warmed desktop stage panel invisibly (`alphaValue = 0.0`) at an exact screen origin
  /// WITHOUT calling `orderOut(nil)` (which would purge macOS WindowServer's IOSurface and cause a 1-frame blank flash!).
  public func prepareOffscreenForAtomicHandoff(at origin: NSPoint) {
    TransitionDiagnostics.shared.log("desktop.prepareOffscreen", "origin=(\(origin.x),\(origin.y)) existingPanel=\(actorPanels[ActorRef.primaryPet.id] != nil)")
    isActive = true
    mountActorOffscreen(
      ActorRef.primaryPet.id,
      initialAnchor: .freeDesktop(origin: CorePoint(x: origin.x, y: origin.y))
    )
    if let primary = actorPanels[ActorRef.primaryPet.id] {
      primary.petView.setPresentationEnabled(!isSystemSuspended)
      primary.isMouseInteractionSuspended = true
      primary.ignoresMouseEvents = true
      primary.alphaValue = 0.0
      primary.setFrameOrigin(origin)
      primary.petView.resetTransientVisualState()
      if !primary.isVisible {
        primary.orderFrontRegardless()
      }
    }
    startTimerIfNeeded()
  }

  /// Seamlessly mounts, paints, commits, and reveals the desktop pet at an exact screen origin.
  public func activateSilentlyAt(origin: NSPoint) {
    prepareOffscreenForAtomicHandoff(at: origin)
    kernel.syncActiveStage(stageId)
    commitVisualFrameNow()
    revealPreparedStage()
  }

  public func commitVisualFrameNow() {
    for panel in actorPanels.values {
      panel.activeRendererView.needsDisplay = true
      panel.displayIfNeeded()
    }
    CATransaction.flush()
  }

  public func revealPreparedStage() {
    TransitionDiagnostics.shared.log("desktop.reveal", "panels=\(actorPanels.count)")
    for panel in actorPanels.values {
      panel.isMouseInteractionSuspended = false
      panel.alphaValue = 1.0
      panel.activeRendererView.needsDisplay = true
      panel.orderFrontRegardless()
    }
    CATransaction.flush()
    syncPrimaryHoverCursorIfNeeded(force: true)
  }

  /// Waits until the active renderer has ACTUALLY painted the revealed pixels AND 3 display VSyncs (~50ms)
  /// have scanned out to macOS WindowServer before allowing the outgoing stage to hide!
  public func awaitVisualFrameCommitted(_ completion: @escaping @MainActor () -> Void) {
    TransitionDiagnostics.shared.log("desktop.awaitCommit.begin", "")
    guard let primary = actorPanels[ActorRef.primaryPet.id] else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
        TransitionDiagnostics.shared.log("desktop.awaitCommit.done", "no_primary")
        completion()
      }
      return
    }
    primary.notifyAfterNextDraw {
      TransitionDiagnostics.shared.log("desktop.awaitCommit.drew", "waiting 50ms for VSync scanout")
      // Wait 3 real 60Hz VSync intervals (~50ms) after backing-store draw so WindowServer GPU scanout is guaranteed!
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
        TransitionDiagnostics.shared.log("desktop.awaitCommit.done", "vsync_confirmed")
        completion()
      }
    }
  }

  public func activateWithLandingDrop(fromWindowFrame windowFrame: NSRect) {
    let landing = computeLandingTarget(nearWindowFrame: windowFrame)
    let startOrigin = CorePoint(x: landing.panelOrigin.x - 24, y: landing.panelOrigin.y + 120)
    let targetOrigin = landing.panelOrigin

    isActive = true
    mountActor(ActorRef.primaryPet.id, initialAnchor: .freeDesktop(origin: startOrigin))
    if let primary = actorPanels[ActorRef.primaryPet.id] {
      primary.alphaValue = 0.0
      primary.orderFrontRegardless()
      startTimerIfNeeded()
      kernel.syncActiveStage(stageId)

      NSAnimationContext.runAnimationGroup({ ctx in
        ctx.duration = 0.34
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        primary.animator().alphaValue = 1.0
        primary.animator().setFrameOrigin(targetOrigin)
      }, completionHandler: { [weak primary] in
        Task { @MainActor in
          primary?.petView.triggerLandingBounce()
        }
      })
    }
  }

  var onPresentationVisibilityChanged: (() -> Void)?

  public func setActive(_ active: Bool, preferredScreen: NSScreen? = nil) {
    let changed = active != isActive
    isActive = active
    for panel in actorPanels.values { panel.petView.setPresentationEnabled(active && !isSystemSuspended) }
    defer { if changed { onPresentationVisibilityChanged?() } }
    if active {
      kernel.blackboard.set(.string("desktop"), for: BlackboardKey.stageMode)
      let targetScreen = preferredScreen ?? BufferWindowController.resolveScreenAtMouse()
      let vf = targetScreen?.visibleFrame ?? BufferWindowController.fallbackVisibleFrame
      let panelDim = round(Self.floatingBasePanelSize * petScale)
      if actorPanels[ActorRef.primaryPet.id] == nil {
        let origin = CorePoint(x: round(vf.maxX - panelDim - 48), y: round(vf.minY + 28))
        mountActorOffscreen(ActorRef.primaryPet.id, initialAnchor: .freeDesktop(origin: origin))
      } else if let primary = actorPanels[ActorRef.primaryPet.id] {
        // Relocate onto target display if floating pet is off-screen or on a disconnected monitor
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(primary.frame) }) {
          let target = NSPoint(x: round(vf.maxX - primary.frame.width - 48), y: round(vf.minY + 28))
          if let safe = clearLanding(at: target, for: primary.frame, within: vf) {
            primary.setFrameOrigin(safe)
          }
        }
      }
      for panel in actorPanels.values {
        panel.reassertActiveSpaceBehavior(stationary: true)
      }
      // Paint-Before-Reveal: sync fresh state & commit backing store BEFORE revealing reused panel!
      kernel.syncActiveStage(stageId)
      commitVisualFrameNow()
      revealPreparedStage()
      startTimerIfNeeded()
    } else {
      cancelActiveJump()
      cancelActiveGravityFall()
      hideWindowDropLedgeIndicator()
      dismissPrimaryQuickBeatEvent()
      dismissPrimaryBubble()
      rainWalkOrbitAnchor = nil
      clearDropEffects()
      for panel in actorPanels.values {
        panel.resetTransientVisualState()
        panel.orderOut(nil)
      }
      stopTimer()
      onPrimaryStageDeactivatedOrSuspended?()
    }
  }

  public func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {
    mountActorOffscreen(actorId, initialAnchor: initialAnchor)
    if isActive, let panel = actorPanels[actorId] {
      panel.orderFrontRegardless()
    }
  }

  private func mountActorOffscreen(_ actorId: String, initialAnchor: AnchorTarget) {
    let isPrimary = (actorId == ActorRef.primaryPet.id)
    let panelDim = round(Self.floatingBasePanelSize * petScale)
    let panel = actorPanels[actorId] ?? ActorSlotPanel(
      size: NSSize(width: panelDim, height: panelDim),
      actorId: actorId,
      showsLeftQuickAdd: isPrimary && supportsLeftQuickAdd,
      packRegistry: kernel.packRegistry,
      initialMode: rendererMode
    )
    let currentRegistryRevision = kernel.packRegistry.formAssetsRevision
    let currentClearGeneration = AnimatedWebPClip.clearGeneration
    let currentFormId = kernel.stateStore.profile.activeFormId
    if panel.petView.playback.globalRegistryRevision != currentRegistryRevision {
      panel.petView.registryDidChange(kernel.packRegistry)
    }
    for snapshot in prewarmedClipSnapshots.values
    where snapshot.registryRevision == currentRegistryRevision
      && snapshot.clearGeneration == currentClearGeneration
      && snapshot.formId == currentFormId {
      panel.petView.installPrewarmedClips(snapshot)
    }
    panel.petView.showsLeftQuickAdd = isPrimary && supportsLeftQuickAdd
    panel.petView.allowsDragPickup = allowsDragPickup
    panel.petView.renderedHeightRatio = Self.floatingHeightRatio
    var remainingTravel: CGFloat = 0
    panel.petView.patrolDirection = { [weak self, weak panel] in
      remainingTravel = 0
      self?.desktopRoamLegRemainingPt = 0
      self?.desktopRoamAccumY = 0
      guard let panel else { return 1 }
      if let bounds = self?.patrolBoundsOverride {
        let mid = (bounds.minX + bounds.maxX) * 0.5
        return panel.frame.minX > mid ? -1 : 1
      }
      // Free full-screen mode supports seamless left↔right screen portal wraps, so pick direction freely!
      return Bool.random() ? 1 : -1
    }
    panel.petView.advancePatrol = { [weak self, weak panel] delta in
      guard let self, let panel, !self.isPerformingParabolicJump else { return 0 }
      let frame = panel.frame
      if let liveScreen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main ?? NSScreen.screens.first {
        self.activePatrolScreenFrame = liveScreen.frame
        self.activePatrolVisibleFrame = liveScreen.visibleFrame
      }
      guard let sf = self.activePatrolScreenFrame, let visible = self.activePatrolVisibleFrame else { return 0 }

      let activeLocomotionIntent = panel.petView.playbackTelemetry.intentId

      // Case 1: Perched on a floating macOS window top edge (`patrolBoundsOverride != nil`) -> stay strictly horizontal on the window ledge!
      if let bounds = self.patrolBoundsOverride {
        let minX = bounds.minX
        let maxX = max(minX, bounds.maxX)
        remainingTravel += delta
        let originX = min(max(frame.minX + remainingTravel, minX), maxX)
        if abs(originX - frame.minX) < 0.01 {
          self.patrolLegTraveledPt = 0
          remainingTravel = 0
          return 0
        }
        let target = NSPoint(x: originX, y: frame.minY)
        guard self.canRoam(from: frame, to: target) else {
          remainingTravel = 0
          return 0
        }
        panel.setFrameOrigin(target)
        remainingTravel = originX - panel.frame.minX
        // Return intended non-zero travel delta so sub-pixel AppKit rounding never triggers a false mid-ledge turnaround.
        return delta
      }

      // Case 2: Free Full-Screen Angled Roaming + Seamless Left↔Right Screen Portal Wrap-Around!
      // Keep the same diagonal slope during decelerating walk-to-idle exit strides (`abs(desktopRoamSlopeY) > 0.001`)!
      let minY = visible.minY + 12.0
      let maxY = max(minY, visible.maxY - frame.height - 12.0)
      let isActiveWalkIntent = (activeLocomotionIntent == "walk.normal" || activeLocomotionIntent == "walk.strut" || activeLocomotionIntent == "run.sprint")
      let supportsAngledRoam = isActiveWalkIntent || abs(self.desktopRoamSlopeY) > 0.001

      if isActiveWalkIntent && self.desktopRoamLegRemainingPt <= 0 {
        let leg = DesktopRoamKinematics.pickNextDiagonalLeg(
          currentY: frame.minY,
          minY: minY,
          maxY: maxY,
          screenWidth: sf.width
        )
        self.desktopRoamSlopeY = leg.slopeY
        self.desktopRoamLegRemainingPt = leg.legDistancePt
      }

      remainingTravel += delta
      let rawNextX = frame.minX + remainingTravel
      let wrapResult = DesktopRoamKinematics.stepHorizontalWrap(
        nextX: rawNextX,
        deltaX: delta,
        panelWidth: frame.width,
        screenFrame: sf
      )

      var targetY = frame.minY
      if supportsAngledRoam {
        let stepX = abs(delta)
        self.desktopRoamAccumY += stepX * self.desktopRoamSlopeY
        let clampedY = min(max(frame.minY + self.desktopRoamAccumY, minY), maxY)
        let appliedY = round(clampedY)
        if appliedY <= minY + 1.0 && self.desktopRoamSlopeY < 0 {
          self.desktopRoamSlopeY = max(DesktopRoamKinematics.minDiagonalSlope, abs(self.desktopRoamSlopeY))
          self.desktopRoamAccumY = 0
        } else if appliedY >= maxY - 1.0 && self.desktopRoamSlopeY > 0 {
          self.desktopRoamSlopeY = -max(DesktopRoamKinematics.minDiagonalSlope, abs(self.desktopRoamSlopeY))
          self.desktopRoamAccumY = 0
        } else {
          self.desktopRoamAccumY -= (appliedY - frame.minY)
        }
        targetY = appliedY
      }

      let target = NSPoint(x: wrapResult.originX, y: targetY)
      guard self.canRoam(from: frame, to: target, wrapping: wrapResult.wrappedExitedLeft != nil) else {
        remainingTravel = 0
        self.resetPatrolLegDistance()
        return 0
      }
      panel.setFrameOrigin(target)
      if let exitedLeft = wrapResult.wrappedExitedLeft {
        remainingTravel = 0
        self.desktopRoamLegRemainingPt -= abs(delta)
        self.onPrimaryHorizontalPortalWrap?(exitedLeft)
        // Return non-zero `delta` so LayeredPetView preserves travel direction seamlessly across the screen portal!
        return delta
      }

      remainingTravel = wrapResult.originX - panel.frame.minX
      if supportsAngledRoam {
        self.desktopRoamLegRemainingPt -= abs(delta)
        if self.desktopRoamLegRemainingPt <= 0 {
          // After covering a full >=480pt angled leg across the screen, 75% continue forward on a fresh diagonal angle,
          // and only 25% turn around (completely eliminates nervous 2-step turnarounds!).
          if Int.random(in: 0..<100) < 25 {
            self.desktopRoamAccumY = 0
            remainingTravel = 0
            return 0
          }
        }
      }
      // Always return intended non-zero `delta` unless intentionally turning around after a full leg,
      // preventing AppKit sub-pixel frame rounding (`moved == 0`) from ever triggering false 2-step turnarounds!
      return delta
    }
    panel.petView.baseVerticalOffset = round(Self.floatingBaseVerticalOffset * petScale)
    panel.applyTheme(currentTheme)
    let activeForm = kernel.packRegistry.forms[kernel.stateStore.profile.activeFormId]
    panel.petView.updateLiveEyes(activeForm?.liveEyes)
    panel.petView.updateLivingIdle(activeForm?.livingIdle, baseDirectories: kernel.packRegistry.prioritizedAssetDirectories)
    if isPrimary {
      panel.petView.onPlaybackCadenceChanged = { [weak self] in
        guard let self, frameDriver.active, !isSystemSuspended, performanceCadence != needsPerformanceCadence else { return }
        installStageTimer(lowPower: false)
      }
      panel.setLivingEmotion(primaryLivingEmotionKey)
      panel.petView.isPerchedOnWindowEdge = primaryPerchedOnWindowEdge
      panel.petView.onOneShotSequenceFinished = { [weak self, weak panel] generation, finishedIntent in
        guard let self, let panel, self.primaryActorPanel === panel else { return }
        self.onPrimaryOneShotFinished?(generation, finishedIntent)
      }
      panel.petView.onOneShotFrameAdvanced = { [weak self, weak panel] generation, intentId, frameIndex in
        guard let self, let panel, self.primaryActorPanel === panel else { return }
        self.onPrimaryOneShotFrameAdvanced?(generation, intentId, frameIndex)
      }
      panel.petView.onWindowLedgeSitBlendChanged = { [weak self] sitBlend in
        self?.onPrimaryWindowLedgeSitBlendChanged?(sitBlend)
      }
      panel.petView.onPetRubGesture = { [weak self] reversals, travel in
        self?.onPrimaryPetRubGesture?(reversals, travel)
      }
      panel.petView.onLifecycleTransitionProgress = { [weak self] gen, remMs in
        self?.onPrimaryTransitionProgress?(gen, remMs)
      }
      panel.petView.onEnterTransitionCompleted = { [weak self] gen, intent in
        self?.onPrimaryEnterCompleted?(gen, intent)
      }
      panel.petView.onExitTransitionCompleted = { [weak self] gen, target in
        self?.onPrimaryExitCompleted?(gen, target)
      }
    }
    if isPrimary {
      panel.petView.playbackEvents = playbackEvents
      panel.petView.internalDropTypes = internalDropTypes
      panel.petView.onInternalDrop = { [weak self] in self?.onInternalDrop?($0) ?? false }
    }
    panel.petView.acceptsExternalDropFeed = isPrimary && acceptsExternalDropFeed
    panel.petView.onExternalDropHoverChanged = { [weak self] hovering in
      guard let self, isPrimary else { return }
      self.setDropHoverAura(hovering)
      self.onDropHoverStateChanged?(hovering, DesktopInputOwnershipController.shared.isInternalDragSessionActive)
    }
    panel.petView.onExternalDropReceived = { [weak self, weak panel] text, fileURLs, imageData, screenPt in
      guard isPrimary, panel?.acceptExternalDrop(at: screenPt) == true else { return false }
      return self?.onExternalDropFeed?(text, fileURLs, imageData, screenPt) ?? false
    }
    panel.onTapActorZone = { [weak self] tappedId, clickCount, zone in
      guard let self else { return }
      if isPrimary, let onPrimaryActorTapZone = self.onPrimaryActorTapZone {
        onPrimaryActorTapZone(clickCount, zone)
        return
      }
      if isPrimary, let onPrimaryActorTap = self.onPrimaryActorTap {
        onPrimaryActorTap(clickCount)
        return
      }
      if isPrimary && clickCount >= 2 {
        self.onDoubleClickOpenWindow?()
        return
      }
      self.kernel.emitSignal(PetSignal(
        kind: "input.actor.tap",
        source: .localUser,
        actor: .localUser,
        targetActorId: tappedId,
        payload: ["clickCount": .number(Double(clickCount)), "zone": .string(zone.rawValue)]
      ))
    }
    panel.onTapActor = { [weak self] tappedId, clickCount in
      guard let self else { return }
      if isPrimary, let onPrimaryActorTap = self.onPrimaryActorTap {
        onPrimaryActorTap(clickCount)
        return
      }
      if isPrimary && clickCount >= 2 {
        self.onDoubleClickOpenWindow?()
        return
      }
      self.kernel.emitSignal(PetSignal(
        kind: "input.actor.tap",
        source: .localUser,
        actor: .localUser,
        targetActorId: tappedId,
        payload: ["clickCount": .number(Double(clickCount))]
      ))
    }
    panel.onDragStart = { [weak self, weak panel] screenPoint in
      if let self, actorId == ActorRef.primaryPet.id {
        self.rainWalkOrbitAnchor = nil
        self.cancelActiveGravityFall()
        self.smoothedDragVelocity = .zero
        self.lastDragOriginForVelocity = panel?.frame.origin
        self.lastDragTimestampForVelocity = CACurrentMediaTime()
      }
      self?.onActorPickupStart?(actorId, screenPoint)
    }
    panel.onDragToOrigin = { [weak self, weak panel] targetOrigin in
      panel?.setFrameOrigin(targetOrigin)
      if let self, actorId == ActorRef.primaryPet.id {
        self.recordDragOriginForVelocity(targetOrigin)
      }
    }
    panel.onDragMoved = { [weak self, weak panel] dx, dy in
      guard let panel else { return }
      var origin = panel.frame.origin
      origin.x += dx
      origin.y += dy
      panel.setFrameOrigin(origin)
      if let self, actorId == ActorRef.primaryPet.id {
        self.recordDragOriginForVelocity(origin)
      }
    }
    panel.onDragSample = { [weak self] screenPoint in
      self?.onActorLiftMoved?(actorId, screenPoint)
    }
    panel.petView.onPickupCancelled = { [weak self] in
      guard let self, actorId == ActorRef.primaryPet.id else { return }
      self.smoothedDragVelocity = .zero
      self.lastDragOriginForVelocity = nil
      self.onActorPickupCancelled?()
    }
    panel.onDragEnded = { [weak self] screenPoint in
      self?.onActorPickupDrop?(actorId, screenPoint)
    }
    panel.onTapLeftQuickAdd = { [weak self] in
      self?.onTapLeftQuickAdd?()
    }
    panel.onRightClick = { [weak self, weak panel] event in
      guard let self, let view = panel?.activeRendererView else { return }
      self.onContextMenu?(event, view)
    }
    actorPanels[actorId] = panel
    updateAnchor(initialAnchor, for: actorId, animated: false)
  }

  public func unmountActor(_ actorId: String) {
    if let panel = actorPanels.removeValue(forKey: actorId) {
      panel.petView.setPresentationEnabled(false)
      panel.orderOut(nil)
    }
  }

  public func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {
    guard let panel = actorPanels[actorId] else { return }
    let targetOrigin: NSPoint
    switch anchor {
    case .freeDesktop(let origin):
      targetOrigin = NSPoint(x: origin.x, y: origin.y)
    case .hostWindow(let frame, let edge):
      switch edge {
      case .top:
        targetOrigin = NSPoint(x: frame.x + frame.width * 0.5 - panel.frame.width / 2, y: frame.y + frame.height - 24)
      case .bottom:
        targetOrigin = NSPoint(x: frame.x + frame.width * 0.5 - panel.frame.width / 2, y: frame.y - panel.frame.height + 24)
      case .left:
        targetOrigin = NSPoint(x: frame.x - panel.frame.width + 32, y: frame.y + frame.height * 0.5 - panel.frame.height / 2)
      case .right:
        targetOrigin = NSPoint(x: frame.x + frame.width - 32, y: frame.y + frame.height * 0.5 - panel.frame.height / 2)
      }
    case .externalWindow, .screenEdge:
      targetOrigin = panel.frame.origin
    }

    guard let targetOrigin = clearLanding(at: targetOrigin, for: panel.frame),
          !animated || canRoam(from: panel.frame, to: targetOrigin) else { return }
    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.2
        panel.animator().setFrameOrigin(targetOrigin)
      }
    } else {
      panel.setFrameOrigin(targetOrigin)
    }
  }

  public func applyComposedState(_ state: ComposedActorState) {
    guard let panel = actorPanels[state.actorId] else { return }
    if panel.petView.playback.globalRegistryRevision != kernel.packRegistry.formAssetsRevision {
      panel.petView.registryDidChange(kernel.packRegistry)
    }
    wakeToHighCadenceIfNeeded()
    panel.applyComposedState(
      state.applyingPreviewEquipment(from: kernel),
      form: kernel.packRegistry.forms[state.formId],
      attachmentCatalog: kernel.packRegistry.attachments,
      baseDirectories: kernel.packRegistry.prioritizedAssetDirectories
    )
    if frameDriver.active, performanceCadence != needsPerformanceCadence {
      installStageTimer(lowPower: false)
    }
  }

  public func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {
    if let panel = actorPanels[spec.actorId] ?? actorPanels[ActorRef.primaryPet.id] {
      PetChoiceBubbleController.shared.present(
        spec: spec,
        anchorFrame: panel.frame,
        theme: choiceTheme,
        onSelect: onSelect
      )
    }
  }

  public var isTimerRunning: Bool { frameDriver.active }
  private var isSystemSuspended: Bool = false

  public func setSuspendedForSystemSleep(_ suspended: Bool) {
    guard suspended != isSystemSuspended else { return }
    isSystemSuspended = suspended
    for panel in actorPanels.values { panel.petView.setPresentationEnabled(!suspended) }
    if suspended {
      DesktopPointerRouting.shared.release(.hide)
      clearDropEffects()
      cancelActiveJump()
      cancelActiveGravityFall()
      hideWindowDropLedgeIndicator()
      dismissPrimaryQuickBeatEvent()
      stopTimer()
      onPrimaryStageDeactivatedOrSuspended?()
    } else if isActive {
      kernel.syncActiveStage(stageId)
      startTimerIfNeeded()
    }
  }

  public func rescueOffScreenActors(validFrames: [NSRect]? = nil) {
    let frames = validFrames ?? NSScreen.screens.map(\.visibleFrame)
    guard !frames.isEmpty else { return }
    for panel in actorPanels.values {
      let clamped = SystemLifecycleGuard.clampedOrigin(for: panel.frame, within: frames, inset: 14)
      if clamped != panel.frame.origin,
         let safe = clearLanding(at: clamped, for: panel.frame, within: frames.first { $0.contains(clamped) }) {
        panel.setFrameOrigin(safe)
      }
    }
  }

  private var isTimerInLowPowerIdleCadence: Bool = false
  private var performanceCadence = false
  private var needsPerformanceCadence: Bool {
    guard let petView = primaryActorPanel?.petView else { return false }
    if petView.prefers60HzPlayback { return true }
    return BasicDanceCatalog.performanceIDs.contains(petView.playbackTelemetry.intentId)
  }

  /// Current active tick rate (60Hz performances / 30Hz active / 12Hz calm stationary idle) exposed for power telemetry & unit tests.
  public var currentStageTickHzForTesting: Double { frameDriver.hz }
  public var actualStageCommitHz: Double { primaryActorPanel?.petView.actualStageCommitHz ?? 0 }

  private func shouldUseLowPowerIdleCadence() -> Bool {
    guard isActive,
          !isSystemSuspended,
          !isPerformingAnyMidairPhysics,
          rainWalkOrbitAnchor == nil,
          !actorPanels.isEmpty else {
      return false
    }
    for panel in actorPanels.values {
      if !panel.petView.isCalmStationaryIdleForLowPower {
        return false
      }
    }
    return true
  }

  private func startTimerIfNeeded() {
    guard !isSystemSuspended else { return }
    installPointerMonitorsIfNeeded()
    guard !frameDriver.active else { return }
    installStageTimer(lowPower: shouldUseLowPowerIdleCadence())
  }

  private func wakeToHighCadenceIfNeeded() {
    guard frameDriver.active, !isSystemSuspended, isTimerInLowPowerIdleCadence else { return }
    installStageTimer(lowPower: false)
  }

  private func installStageTimer(lowPower: Bool) {
    performanceCadence = needsPerformanceCadence
    isTimerInLowPowerIdleCadence = lowPower && !performanceCadence
    let hz: Double = performanceCadence ? 60 : (lowPower ? 12 : 30)
    for panel in actorPanels.values { panel.petView.reportedStageCadenceHz = hz }
    frameDriver.start(window: primaryActorPanel, hz: hz) { [weak self] dt in
      guard let self else { return }
      syncPrimaryHoverCursorIfNeeded()
      samplePrimaryLiveGazeIfNeeded()
      stepRainWalkOrbitIfNeeded()
      for panel in actorPanels.values { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
      syncThoughtBubbleAnchorIfNeeded()
      let low = !needsPerformanceCadence && shouldUseLowPowerIdleCadence()
      if frameDriver.active && (low != isTimerInLowPowerIdleCadence || performanceCadence != needsPerformanceCadence) {
        installStageTimer(lowPower: low)
      }
    }
  }

  /// Drives a phase-locked 2D figure-8 / elliptical tabletop orbit during `#19 action.rain_walk`
  /// synchronized to the 150-frame (5.0s) full 360-degree wrap-around T-Rex dance!
  private func stepRainWalkOrbitIfNeeded() {
    guard isActive,
          !isSystemSuspended,
          let panel = actorPanels[ActorRef.primaryPet.id] else {
      rainWalkOrbitAnchor = nil
      return
    }
    let tel = panel.petView.playbackTelemetry
    let inRainOrbit = (
      tel.intentId == "action.rain_walk"
        && tel.queuedLabels.isEmpty
        && !isPerformingAnyMidairPhysics
    )
    if !inRainOrbit {
      if let anchor = rainWalkOrbitAnchor {
        rainWalkOrbitAnchor = nil
        if !isPerformingAnyMidairPhysics && NSEvent.pressedMouseButtons == 0 {
          setPrimaryActorOrigin(anchor, animated: true)
        }
      }
      return
    }

    let frame = panel.frame
    let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
    let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    let minX = patrolBoundsOverride?.minX ?? (vf.minX + 14.0)
    let maxX = max(minX, patrolBoundsOverride?.maxX ?? (vf.maxX - frame.width - 14.0))

    if rainWalkOrbitAnchor == nil {
      rainWalkOrbitAnchor = frame.origin
      rainWalkOrbitStartTime = CACurrentMediaTime()
    }
    guard let anchor = rainWalkOrbitAnchor else { return }

    let elapsed = max(0.0, CACurrentMediaTime() - rainWalkOrbitStartTime)
    let period = 3.0 // exact 181 frames / 60 fps (Route 2 1:1 original Douyin sync)
    let phase = (elapsed.truncatingRemainder(dividingBy: period)) / period
    let theta = 2.0 * Double.pi * phase
    let env = min(1.0, elapsed / 0.35)

    // Keep horizontal orbital radius cozy & symmetric within available room (center shifts gently if near edge)
    let halfRoom = max(24.0, min(115.0, (maxX - minX) * 0.44))
    let safeCenterX = min(max(anchor.x, minX + halfRoom), maxX - halfRoom)
    let cx = anchor.x + (safeCenterX - anchor.x) * CGFloat(env)
    let dx = halfRoom * CGFloat(sin(theta) * env)
    // Arc gently upward (+32pt into background depth) during both right-back & left-back 360° spins!
    let s = sin(theta)
    let dy = 32.0 * CGFloat(s * s * env)

    let targetX = round(min(max(cx + dx, minX), maxX))
    let maxY = max(vf.minY + 12.0, vf.maxY - frame.height - 12.0)
    let targetY = round(min(max(anchor.y + dy, vf.minY + 12.0), maxY))
    if abs(frame.origin.x - targetX) > 0.5 || abs(frame.origin.y - targetY) > 0.5 {
      let target = NSPoint(x: targetX, y: targetY)
      if canRoam(from: frame, to: target) { panel.setFrameOrigin(target) }
    }
  }

  /// Ultra-lightweight 15Hz cursor gaze & proximity sampler piggybacking on the single 30Hz stage timer
  /// (ZERO extra timers, skips blackboard writes whenever pointer & actor frame are stationary!).
  private func samplePrimaryLiveGazeIfNeeded() {
    gazeTickDivider = (gazeTickDivider + 1) & 1
    guard gazeTickDivider == 0,
          isActive,
          !isSystemSuspended,
          let panel = actorPanels[ActorRef.primaryPet.id],
          panel.isVisible else {
      return
    }
    let mouse = NSEvent.mouseLocation
    let frame = panel.frame
    let nowSec = Date().timeIntervalSinceReferenceDate
    let dtSample = lastGazeSampleTime > 0 ? max(0.02, min(0.5, nowSec - lastGazeSampleTime)) : 0.066
    let prevMForSpeed = lastSampledMousePoint
    if let prevM = lastSampledMousePoint,
       let prevO = lastSampledActorOrigin,
       hypot(mouse.x - prevM.x, mouse.y - prevM.y) < 1.5,
       hypot(frame.origin.x - prevO.x, frame.origin.y - prevO.y) < 1.0 {
      return
    }
    lastSampledMousePoint = mouse
    lastSampledActorOrigin = frame.origin
    lastGazeSampleTime = nowSec

    let eyeCenterX = frame.midX
    let eyeCenterY = frame.minY + frame.height * 0.68
    let dx = Double(mouse.x - eyeCenterX)
    let dy = Double(mouse.y - eyeCenterY)
    let dist = hypot(dx, dy)
    let gain = dist > 3.0 ? tanh(dist / 135.0) : 0.0
    let gx = dist > 3.0 ? max(-1.0, min(1.0, (dx / dist) * gain)) : 0.0
    let gy = dist > 3.0 ? max(-1.0, min(1.0, (dy / dist) * gain)) : 0.0
    kernel.blackboard.set(.number(gx), for: BlackboardKey.gazeX(actorId: ActorRef.primaryPet.id))
    kernel.blackboard.set(.number(gy), for: BlackboardKey.gazeY(actorId: ActorRef.primaryPet.id))

    // High-speed cursor swipe startle reflex (strictly above PetRub's 1250 pt/s upper bound so brisk rubbing never startles!)
    if let prevM = prevMForSpeed, !panel.petView.isActivelyHeadRubbing, dist < 135.0, (nowSec - lastPointerStartleAt) > 2.8 {
      let speed = hypot(Double(mouse.x - prevM.x), Double(mouse.y - prevM.y)) / dtSample
      if speed > 1350.0 {
        lastPointerStartleAt = nowSec
        panel.triggerJellyImpulse(strength: 0.20)
        onPrimaryPointerStartle?()
      }
    }

    // Hysteresis prevents rapid curious/calm flickering around the boundary (enter < 175pt, exit > 215pt)
    let nextClose = isPointerCloseToPrimaryActor ? (dist < 215.0) : (dist < 175.0)
    if nextClose != isPointerCloseToPrimaryActor {
      isPointerCloseToPrimaryActor = nextClose
      onPrimaryPointerProximityChanged?(nextClose)
    }

    // Separate enter and leave radii avoid flicker at the boundary.
    let internalDrag = DesktopInputOwnershipController.shared.isInternalDragSessionActive && !internalDropTypes.isEmpty
    let nextApproach = internalDrag && (isDragApproachingPrimary ? (dist < 270.0) : (dist < 230.0))
    if nextApproach != isDragApproachingPrimary {
      isDragApproachingPrimary = nextApproach
      let dirX = dist > 1.0 ? CGFloat(dx / dist) : 0.0
      onDropApproachChanged?(nextApproach, true, dirX)
    } else if nextApproach {
      // Continuously update eye/body tracking angle toward moving dragged card
      let dirX = dist > 1.0 ? CGFloat(dx / dist) : 0.0
      onDropApproachChanged?(true, true, dirX)
    }
  }

  /// The kernel retains registered stages even after the runtime stops.
  /// Keep visibility ownership with the host while disarming the driver and its pending frames.
  func setControllerPlaybackRunning(_ running: Bool) {
    guard isActive, !isSystemSuspended, running != frameDriver.active else { return }
    for panel in actorPanels.values { panel.petView.setPresentationEnabled(running) }
    if running {
      kernel.syncActiveStage(stageId)
      startTimerIfNeeded()
    } else {
      stopTimer()
    }
  }

  private func stopTimer() {
    frameDriver.stop()
    removePointerMonitors()
  }
}

/// L6 Stage Adapter #2: Top-perched (default) / Edge-docked 3D/2.5D window companion stage (`ordered: .below` host!)
/// sharing the EXACT 1:1 canonical physical pet scale of `DesktopFloatingStageAdapter`.
/// Host window ALWAYS renders strictly ABOVE the pet character so controls are NEVER obscured or blocked.
@MainActor
public final class WindowParasiteStageAdapter: StageAdapter {
  public let stageId = "stage.window.parasite"
  public private(set) var isActive: Bool = false
  public private(set) var dockEdge: AnchorEdge = .top

  private let kernel: PetKernel
  private weak var hostWindow: NSWindow?
  private var actorPanels: [String: ActorSlotPanel] = [:]
  private let frameDriver = StageFrameDriver()
  private var localPointerMonitor: Any?
  private var globalPointerMonitor: Any?
  private var transientResetTask: Task<Void, Never>?
  private var liftReturnTask: Task<Void, Never>?
  private var isDragFeedHovering: Bool = false
  private var currentTheme: UIThemeManifest = .fallbackMidnight
  public private(set) var rendererMode: PetRendererMode = .layered25D
  public private(set) var petScale: CGFloat = 1.0
  public private(set) var isLiftedFromEdge: Bool = false
  public private(set) var acceptsExternalDropFeed: Bool = false

  public var onContextMenu: ((NSEvent, NSView) -> Void)?
  public var onActorPickupStart: ((_ actorId: String, _ screenPoint: NSPoint) -> Void)?
  public var onActorLiftMoved: ((_ actorId: String, _ screenPoint: NSPoint) -> Void)?
  public var onActorPickupDrop: ((_ actorId: String, _ screenPoint: NSPoint) -> Void)?
  public var onExternalDropFeed: ((_ text: String?, _ fileURLs: [URL], _ imageData: Data?, _ screenPoint: NSPoint) -> Void)?
  var requestExternalDrop: ((String?, [URL], Data?, NSPoint) -> Bool)?

  public var primaryActorScreenFrame: NSRect? {
    guard isActive else { return nil }
    return actorPanels[ActorRef.primaryPet.id]?.frame
  }

  /// Exposes the real side-attached `ActorSlotPanel` for screen-space FX coordinators.
  var primaryActorPanel: ActorSlotPanel? {
    actorPanels[ActorRef.primaryPet.id]
  }

  /// Screen-space coordinates of Naiwa's mouth for launching the clay energy droplet trajectory VFX!
  public var primaryMouthScreenPoint: NSPoint? {
    primaryActorPanel?.petView.mouthScreenPoint
  }

  private let choiceTheme: ThemeController

  public init(kernel: PetKernel, themeController: ThemeController) {
    choiceTheme = themeController
    self.kernel = kernel
  }

  public func applyTheme(_ theme: UIThemeManifest) {
    currentTheme = theme
    for panel in actorPanels.values {
      panel.applyTheme(theme)
    }
  }

  public func applyRendererMode(_ mode: PetRendererMode) {
    guard mode != rendererMode else { return }
    rendererMode = mode
    for panel in actorPanels.values {
      panel.setRendererMode(mode)
    }
    if isActive {
      applySidePeekRestingState()
    }
  }

  private var parasitePrewarmedClipSnapshots: [Int: PetPlaybackSessionController.PrewarmedClipSnapshot] = [:]

  func installPrewarmedClips(_ snapshot: PetPlaybackSessionController.PrewarmedClipSnapshot) {
    guard snapshot.registryRevision == kernel.packRegistry.formAssetsRevision,
          snapshot.clearGeneration == AnimatedWebPClip.clearGeneration,
          snapshot.formId == kernel.stateStore.profile.activeFormId else { return }
    parasitePrewarmedClipSnapshots = parasitePrewarmedClipSnapshots.filter {
      $0.value.registryRevision == snapshot.registryRevision
        && $0.value.clearGeneration == snapshot.clearGeneration
        && $0.value.formId == snapshot.formId
    }
    parasitePrewarmedClipSnapshots[snapshot.batchIndex] = snapshot
    let liveRevision = kernel.packRegistry.formAssetsRevision
    for panel in actorPanels.values {
      if panel.petView.playback.globalRegistryRevision != liveRevision {
        panel.petView.registryDidChange(kernel.packRegistry)
      }
      panel.petView.installPrewarmedClips(snapshot)
    }
  }

  public func clearCachedAssetsAfterPackReload() {
    parasitePrewarmedClipSnapshots.removeAll()
    for panel in actorPanels.values { panel.clearAssetCache() }
    NativeAudioPlayer.shared.invalidateAudioCaches()
  }

  public func clearAllAssetCaches(resync: Bool = true) {
    parasitePrewarmedClipSnapshots.removeAll()
    for panel in actorPanels.values {
      if resync { panel.clearAssetCache() }
      else { panel.petView.registryDidChange(kernel.packRegistry) }
    }
    if resync { kernel.syncActiveStage(stageId) }
  }

  /// Proportionally scales the window-perched pet using the EXACT 1:1 canonical panel & height metrics of DesktopFloatingStageAdapter.
  public func applyScale(_ scale: Double) {
    let clamped = CGFloat(max(0.7, min(2.2, scale)))
    guard abs(clamped - petScale) > 0.001 else { return }
    petScale = clamped
    let dim = round(DesktopFloatingStageAdapter.floatingBasePanelSize * clamped)
    let newSize = NSSize(width: dim, height: dim)
    for panel in actorPanels.values {
      panel.setFrame(NSRect(origin: panel.frame.origin, size: newSize), display: true)
      panel.syncContentSize(newSize)
      panel.petView.renderedHeightRatio = DesktopFloatingStageAdapter.floatingHeightRatio
      panel.petView.baseVerticalOffset = round(DesktopFloatingStageAdapter.floatingBaseVerticalOffset * clamped)
      if !isLiftedFromEdge {
        applyDockedHitInsets(to: panel)
      }
      panel.activeRendererView.needsDisplay = true
    }
    if isActive, !isLiftedFromEdge, let host = hostWindow {
      syncHostFrame(host.frame)
    }
  }

  public func setAcceptsExternalDropFeed(_ enabled: Bool) {
    guard enabled != acceptsExternalDropFeed else { return }
    acceptsExternalDropFeed = enabled
    for (actorId, panel) in actorPanels where actorId == ActorRef.primaryPet.id {
      panel.petView.acceptsExternalDropFeed = enabled
    }
  }

  private func applyDockedHitInsets(to panel: ActorSlotPanel) {
    switch dockEdge {
    case .top:
      panel.setMinimumHitX(0.0)
      panel.setMinimumHitY(round(30.0 * petScale))
    case .right:
      panel.setMinimumHitX(round(56.0 * petScale))
      panel.setMinimumHitY(0.0)
    default:
      panel.setMinimumHitX(0.0)
      panel.setMinimumHitY(0.0)
    }
  }

  public func attach(to host: NSWindow) {
    hostWindow = host
    isActive = true
    isLiftedFromEdge = false
    liftReturnTask?.cancel()
    liftReturnTask = nil
    kernel.blackboard.set(.string("window"), for: BlackboardKey.stageMode)
    let coreFrame = CoreRect(
      x: host.frame.minX,
      y: host.frame.minY,
      width: host.frame.width,
      height: host.frame.height
    )
    mountActor(ActorRef.primaryPet.id, initialAnchor: .hostWindow(frame: coreFrame, edge: dockEdge))
    primaryActorPanel?.petView.setPresentationEnabled(true)
    attachPanelToHost(actorId: ActorRef.primaryPet.id)
    startTimerIfNeeded()
    applySidePeekRestingState()
  }

  public func detach() {
    isActive = false
    isLiftedFromEdge = false
    transientResetTask?.cancel()
    transientResetTask = nil
    liftReturnTask?.cancel()
    liftReturnTask = nil
    stopTimer()
    for panel in actorPanels.values {
      if let host = hostWindow, panel.parent === host {
        host.removeChildWindow(panel)
      }
      panel.petView.setPresentationEnabled(false)
      panel.orderOut(nil)
    }
  }

  public func syncHostFrame(_ rect: NSRect) {
    guard isActive, !isLiftedFromEdge else { return }
    let coreRect = CoreRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    updateAnchor(.hostWindow(frame: coreRect, edge: dockEdge), for: ActorRef.primaryPet.id, animated: false)
  }

  /// Live drag-to-feed anticipation: opens Naiwa's mouth wide when the user drags a card near Naiwa!
  public func setDragFeedHover(_ hovering: Bool) {
    guard isActive, hovering != isDragFeedHovering else { return }
    isDragFeedHovering = hovering
    transientResetTask?.cancel()
    transientResetTask = nil

    if hovering {
      let formId = kernel.stateStore.profile.activeFormId
      if let perf = kernel.packRegistry.resolvePerformance(
        intentId: "parasite.feedHover",
        forFormId: formId,
        actorId: ActorRef.primaryPet.id,
        audioAllowed: false
      ) {
        let composed = kernel.compositor.apply(
          perf,
          on: .foreground,
          equippedAttachments: kernel.stateStore.profile.equippedAttachments
        )
        applyComposedState(composed)
      }
      actorPanels[ActorRef.primaryPet.id]?.triggerJellyImpulse(strength: 0.24)
    } else {
      applySidePeekRestingState()
    }
  }

  public func playModeChangedReaction(level: InitiativeLevel) {
    let intentId: String
    switch level {
    case .silent: intentId = "parasite.modeNap"
    case .low: intentId = "parasite.modePeek"
    case .balanced, .custom: intentId = "parasite.modeChat"
    }
    playTransientParasiteIntent(intentId, holdSeconds: 1.7, jellyImpulse: level == .silent ? 0.08 : 0.24)
  }

  func resetFeedHover() { isDragFeedHovering = false }

  func playTransientParasiteIntent(_ intentId: String, holdSeconds: TimeInterval, jellyImpulse: CGFloat) {
    guard isActive else { return }
    transientResetTask?.cancel()
    let formId = kernel.stateStore.profile.activeFormId
    if let perf = kernel.packRegistry.resolvePerformance(
      intentId: intentId,
      forFormId: formId,
      actorId: ActorRef.primaryPet.id,
      audioAllowed: true
    ) {
      let composed = kernel.compositor.apply(
        perf,
        on: .foreground,
        equippedAttachments: kernel.stateStore.profile.equippedAttachments
      )
      applyComposedState(composed)
      if jellyImpulse > 0.01 {
        actorPanels[ActorRef.primaryPet.id]?.triggerJellyImpulse(strength: jellyImpulse)
      }
      if let audioURL = perf.resolvedAudioURL {
        let channel = kernel.packRegistry.pluginAudioOwner(for: audioURL).map { "plugin.\($0)" } ?? "fx"
        NativeAudioPlayer.shared.play(url: audioURL, channel: channel)
      }
    }

    transientResetTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000))
      guard !Task.isCancelled, let self, self.isActive else { return }
      self.applySidePeekRestingState()
    }
  }

  private func applySidePeekRestingState() {
    guard isActive else { return }
    let formId = kernel.stateStore.profile.activeFormId
    let restingIntent = (dockEdge == .top) ? "idle.base" : "parasite.sidePeek"
    let previous = kernel.compositor.composedState(for: ActorRef.primaryPet.id, equippedAttachments: kernel.stateStore.profile.equippedAttachments)?.pose?.resolvedIntent
    kernel.compositor.clearTracksSilently([.foreground])
    if let resting = kernel.packRegistry.resolvePerformance(
      intentId: restingIntent,
      forFormId: formId,
      actorId: ActorRef.primaryPet.id,
      audioAllowed: false
    ) {
      let tr = kernel.packRegistry.resolveTransition(from: previous, to: resting.resolvedIntent, forFormId: formId)
      let composed = ComposedActorState(
        actorId: ActorRef.primaryPet.id,
        formId: formId,
        pose: resting,
        transition: tr,
        equippedAttachments: kernel.stateStore.profile.equippedAttachments
      )
      applyComposedState(composed)
    } else {
      kernel.syncActiveStage(stageId)
    }
  }

  public func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {
    let dim = round(DesktopFloatingStageAdapter.floatingBasePanelSize * petScale)
    let size = NSSize(width: dim, height: dim)
    let panel = actorPanels[actorId] ?? ActorSlotPanel(
      size: size,
      actorId: actorId,
      showsLeftQuickAdd: false,
      packRegistry: kernel.packRegistry,
      initialMode: rendererMode
    )
    let currentRegistryRevision = kernel.packRegistry.formAssetsRevision
    let currentClearGeneration = AnimatedWebPClip.clearGeneration
    let currentFormId = kernel.stateStore.profile.activeFormId
    if panel.petView.playback.globalRegistryRevision != currentRegistryRevision {
      panel.petView.registryDidChange(kernel.packRegistry)
    }
    for snapshot in parasitePrewarmedClipSnapshots.values
    where snapshot.registryRevision == currentRegistryRevision
      && snapshot.clearGeneration == currentClearGeneration
      && snapshot.formId == currentFormId {
      panel.petView.installPrewarmedClips(snapshot)
    }
    panel.petView.renderedHeightRatio = DesktopFloatingStageAdapter.floatingHeightRatio
    panel.petView.baseVerticalOffset = round(DesktopFloatingStageAdapter.floatingBaseVerticalOffset * petScale)
    panel.applyTheme(currentTheme)
    let isPrimary = (actorId == ActorRef.primaryPet.id)
    panel.petView.acceptsExternalDropFeed = isPrimary && acceptsExternalDropFeed
    panel.petView.onExternalDropHoverChanged = { [weak self] hovering in
      guard let self, isPrimary else { return }
      self.setDragFeedHover(hovering)
    }
    panel.petView.onExternalDropReceived = { [weak self, weak panel] text, fileURLs, imageData, screenPt in
      guard let self, isPrimary, self.onExternalDropFeed != nil || self.requestExternalDrop != nil,
            panel?.acceptExternalDrop(at: screenPt) == true else { return false }
      if let handler = self.onExternalDropFeed {
        handler(text, fileURLs, imageData, screenPt)
        return true
      }
      return self.requestExternalDrop?(text, fileURLs, imageData, screenPt) ?? false
    }
    applyDockedHitInsets(to: panel)
    panel.reassertActiveSpaceBehavior(stationary: false)
    panel.onTapActorZone = { [weak self] tappedId, clickCount, zone in
      guard let self else { return }
      self.actorPanels[tappedId]?.triggerJellyImpulse(strength: 0.36)
      self.kernel.emitSignal(PetSignal(
        kind: "input.actor.tap",
        source: .localUser,
        actor: .localUser,
        targetActorId: tappedId,
        payload: ["clickCount": .number(Double(clickCount)), "zone": .string(zone.rawValue)]
      ))
    }
    panel.onTapActor = { [weak self] tappedId, clickCount in
      guard let self else { return }
      self.actorPanels[tappedId]?.triggerJellyImpulse(strength: 0.36)
      self.kernel.emitSignal(PetSignal(
        kind: "input.actor.tap",
        source: .localUser,
        actor: .localUser,
        targetActorId: tappedId,
        payload: ["clickCount": .number(Double(clickCount))]
      ))
    }
    panel.onDragStart = { [weak self, weak panel] screenPoint in
      guard let self, let panel else { return }
      self.transientResetTask?.cancel()
      self.transientResetTask = nil
      self.liftReturnTask?.cancel()
      self.liftReturnTask = nil
      self.isLiftedFromEdge = true
      if let host = self.hostWindow, panel.parent === host {
        host.removeChildWindow(panel)
      }
      panel.level = WindowLayerRole.level(for: .parasiteLifted)
      panel.setMinimumHitX(0.0)
      panel.setMinimumHitY(0.0)
      panel.lockGrabAnchorToScruff()
      self.onActorPickupStart?(actorId, screenPoint)
    }
    panel.onDragToOrigin = { [weak panel] targetOrigin in
      panel?.setFrameOrigin(targetOrigin)
    }
    panel.onDragSample = { [weak self] screenPoint in
      self?.onActorLiftMoved?(actorId, screenPoint)
    }
    panel.petView.onPickupCancelled = { [weak self, weak panel] in
      guard let self, let panel, self.isLiftedFromEdge else { return }
      self.snapBackToHostEdge(actorId: actorId, panel: panel)
    }
    panel.onDragEnded = { [weak self, weak panel] screenPoint in
      guard let self, let panel else { return }
      self.onActorPickupDrop?(actorId, screenPoint)
      self.snapBackToHostEdge(actorId: actorId, panel: panel)
    }
    panel.onRightClick = { [weak self, weak panel] event in
      guard let self, let view = panel?.activeRendererView else { return }
      self.onContextMenu?(event, view)
    }
    actorPanels[actorId] = panel
    updateAnchor(initialAnchor, for: actorId, animated: false)
    if isActive {
      attachPanelToHost(actorId: actorId)
    }
  }

  private func snapBackToHostEdge(actorId: String, panel: ActorSlotPanel) {
    liftReturnTask?.cancel()
    guard let host = hostWindow else {
      isLiftedFromEdge = false
      return
    }
    let coreRect = CoreRect(
      x: host.frame.minX,
      y: host.frame.minY,
      width: host.frame.width,
      height: host.frame.height
    )
    updateAnchor(.hostWindow(frame: coreRect, edge: dockEdge), for: actorId, animated: true)

    liftReturnTask = Task { [weak self, weak panel] in
      try? await Task.sleep(nanoseconds: 290_000_000)
      guard !Task.isCancelled, let self, let panel, self.isActive else { return }
      self.isLiftedFromEdge = false
      self.applyDockedHitInsets(to: panel)
      self.attachPanelToHost(actorId: actorId)
      if let host = self.hostWindow {
        self.syncHostFrame(host.frame)
      }
      self.applySidePeekRestingState()
      panel.triggerJellyImpulse(strength: 0.30)
    }
  }

  public func unmountActor(_ actorId: String) {
    if let panel = actorPanels.removeValue(forKey: actorId) {
      if let host = hostWindow, panel.parent === host {
        host.removeChildWindow(panel)
      }
      panel.petView.setPresentationEnabled(false)
      panel.orderOut(nil)
    }
  }

  public func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {
    guard let panel = actorPanels[actorId] else { return }
    guard case .hostWindow(let frame, let edge) = anchor else { return }
    let origin: NSPoint
    switch edge {
    case .top:
      // Tuck character's lower ~12pt smoothly BEHIND the host window's top edge (ordered: .below)
      // so the host window always sits on top and ZERO controls are ever occluded or blocked!
      let footSeatInset = round(30.0 * petScale)
      origin = NSPoint(
        x: round(frame.x + frame.width * 0.5 - panel.frame.width * 0.5),
        y: round(frame.y + frame.height - footSeatInset)
      )
    case .right:
      let s = petScale
      let seamX = 55.0 * s
      let verticalDrop = 266.0 * (0.45 + 0.55 * s)
      origin = NSPoint(
        x: round(frame.x + frame.width - seamX),
        y: round(frame.y + frame.height - verticalDrop)
      )
    case .bottom:
      origin = NSPoint(x: round(frame.x + frame.width * 0.5 - panel.frame.width / 2), y: round(frame.y - panel.frame.height + 24))
    case .left:
      origin = NSPoint(x: round(frame.x - panel.frame.width + 55), y: round(frame.y + frame.height * 0.5 - panel.frame.height / 2))
    }
    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.2
        panel.animator().setFrameOrigin(origin)
      }
    } else {
      panel.setFrameOrigin(origin)
    }
  }

  public func applyComposedState(_ state: ComposedActorState) {
    guard isActive, let panel = actorPanels[state.actorId] else { return }
    if panel.petView.playback.globalRegistryRevision != kernel.packRegistry.formAssetsRevision {
      panel.petView.registryDidChange(kernel.packRegistry)
    }
    var adapted = state
    // When docked on the right edge, replace front idle with sidePeek; when perched on TOP, use full canonical poses!
    if dockEdge == .right, !isLiftedFromEdge, !state.activeTracks.contains(.foreground), let pose = state.pose,
       pose.resolvedIntent == "idle.base" || pose.resolvedIntent == "reaction.tap" || pose.resolvedIntent.hasPrefix("ambient.") {
      if let sidePeek = kernel.packRegistry.resolvePerformance(
        intentId: "parasite.sidePeek",
        forFormId: state.formId,
        actorId: state.actorId,
        audioAllowed: false
      ) {
        adapted = ComposedActorState(
          actorId: state.actorId,
          formId: state.formId,
          anchor: state.anchor,
          pose: sidePeek,
          motion: state.motion,
          bubble: state.bubble,
          transition: state.transition,
          stateRevision: state.stateRevision,
          restartsPose: state.restartsPose,
          oneShotAudioURL: state.oneShotAudioURL,
          equippedAttachments: state.equippedAttachments,
          activeTracks: state.activeTracks
        )
      }
    }
    panel.applyComposedState(
      adapted.applyingPreviewEquipment(from: kernel),
      form: kernel.packRegistry.forms[adapted.formId],
      attachmentCatalog: kernel.packRegistry.attachments,
      baseDirectories: kernel.packRegistry.prioritizedAssetDirectories
    )
  }

  public func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) {
    if let panel = actorPanels[spec.actorId] ?? actorPanels[ActorRef.primaryPet.id] {
      PetChoiceBubbleController.shared.present(
        spec: spec,
        anchorFrame: panel.frame,
        theme: choiceTheme,
        onSelect: onSelect
      )
    }
  }

  public func commitVisualFrameNow() {
    for panel in actorPanels.values {
      panel.activeRendererView.needsDisplay = true
      panel.displayIfNeeded()
    }
    CATransaction.flush()
  }

  public func awaitVisualFrameCommitted(_ completion: @escaping @MainActor () -> Void) {
    guard let primary = actorPanels[ActorRef.primaryPet.id] else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { completion() }
      return
    }
    primary.notifyAfterNextDraw {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
        completion()
      }
    }
  }

  private func attachPanelToHost(actorId: String) {
    guard let host = hostWindow, let panel = actorPanels[actorId] else { return }
    if panel.parent === host {
      host.removeChildWindow(panel)
    }
    // CRITICAL Z-ORDER INVARIANT:
    // Host window sits strictly ABOVE the pet character! Both windows MUST share the exact same
    // NSWindow.Level before `addChildWindow(..., ordered: .below)`, otherwise macOS WindowServer
    // still floats a higher-level child above its parent.
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.level = WindowLayerRole.level(for: .parasiteDocked(hostLevel: host.level))
    panel.order(.below, relativeTo: host.windowNumber)
    host.addChildWindow(panel, ordered: .below)
  }

  public var isTimerRunning: Bool { frameDriver.active }
  private var isSystemSuspended: Bool = false

  public func setSuspendedForSystemSleep(_ suspended: Bool) {
    guard suspended != isSystemSuspended else { return }
    isSystemSuspended = suspended
    for panel in actorPanels.values { panel.petView.setPresentationEnabled(!suspended) }
    if suspended {
      DesktopPointerRouting.shared.release(.hide)
      stopTimer()
    } else if isActive {
      kernel.syncActiveStage(stageId)
      startTimerIfNeeded()
    }
  }

  public func rescueOffScreenActors(validFrames: [NSRect]? = nil) {
    let frames = validFrames ?? NSScreen.screens.map(\.visibleFrame)
    guard !frames.isEmpty else { return }
    for panel in actorPanels.values {
      let clamped = SystemLifecycleGuard.clampedOrigin(for: panel.frame, within: frames, inset: 14)
      if clamped != panel.frame.origin {
        panel.setFrameOrigin(clamped)
      }
    }
  }

  private func syncParasitePointerPassThroughAndCursors() {
    guard isActive, !isSystemSuspended else { return }
    let mouse = NSEvent.mouseLocation
    let pressed = NSEvent.pressedMouseButtons
    let isLeftPressed = (pressed & 1) != 0
    DesktopPointerRouting.shared.reconcileButtonState(isLeftPressed: isLeftPressed)
    let isAnyPressed = (pressed != 0)
    let internalDrag = DesktopInputOwnershipController.shared.isInternalDragSessionActive
    let now = CACurrentMediaTime()
    for panel in actorPanels.values where panel.isVisible {
      if !panel.frame.contains(mouse)
          && !internalDrag
          && panel.ignoresMouseEvents
          && !panel.petView.hasActiveHoverOrDragState {
        continue
      }
      _ = panel.syncMousePassThroughAndCursor(
        screenMouse: mouse,
        isLeftButtonPressed: isLeftPressed,
        isAnyButtonPressed: isAnyPressed,
        now: now
      )
    }
  }

  private func installPointerMonitorsIfNeeded() {
    guard localPointerMonitor == nil && globalPointerMonitor == nil else { return }
    let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
    localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      self?.syncParasitePointerPassThroughAndCursors()
      return event
    }
    globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          self?.syncParasitePointerPassThroughAndCursors()
        }
      } else {
        Task { @MainActor [weak self] in
          self?.syncParasitePointerPassThroughAndCursors()
        }
      }
    }
  }

  private func removePointerMonitors() {
    if let local = localPointerMonitor {
      NSEvent.removeMonitor(local)
      localPointerMonitor = nil
    }
    if let global = globalPointerMonitor {
      NSEvent.removeMonitor(global)
      globalPointerMonitor = nil
    }
  }

  private func startTimerIfNeeded() {
    guard !isSystemSuspended else { return }
    installPointerMonitorsIfNeeded()
    syncParasitePointerPassThroughAndCursors()
    refreshCadence()
  }

  public var currentStageTickHzForTesting: Double { frameDriver.hz }
  public var actualStageCommitHz: Double { primaryActorPanel?.petView.actualStageCommitHz ?? 0 }

  private func refreshCadence() {
    let hz: Double = actorPanels.values.contains { $0.petView.prefers60HzPlayback } ? 60 :
      (actorPanels.values.allSatisfy { $0.petView.isCalmStationaryIdleForLowPower } ? 12 : 30)
    guard hz != frameDriver.hz else { return }
    for panel in actorPanels.values { panel.petView.reportedStageCadenceHz = hz }
    frameDriver.start(window: primaryActorPanel, hz: hz) { [weak self] dt in
      guard let self else { return }
      syncParasitePointerPassThroughAndCursors()
      for panel in actorPanels.values { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
      if frameDriver.active { refreshCadence() }
    }
  }

  private func stopTimer() {
    frameDriver.stop()
    removePointerMonitors()
  }
}
