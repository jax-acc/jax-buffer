import Cocoa
import PetCore

/// Snapshot of an active actor's screen-space geometry queried by `DesktopTelemetryProducer` at 30Hz.
public struct ActorScreenGeometry: Sendable {
  public let actorId: String
  public let frame: NSRect
  public let allowsHoverGestures: Bool
  public let allowsGazeTracking: Bool

  public init(
    actorId: String,
    frame: NSRect,
    allowsHoverGestures: Bool = true,
    allowsGazeTracking: Bool = true
  ) {
    self.actorId = actorId
    self.frame = frame
    self.allowsHoverGestures = allowsHoverGestures
    self.allowsGazeTracking = allowsGazeTracking
  }
}

/// L1 Host SignalProducer implementing the High-Frequency Blackboard + Physical Gesture
/// acquisition layer (`pet-core-blueprint.md` §3 L1):
/// - Updates `ContextBlackboard` at 30Hz with strict deadzone throttling (ZERO SignalBus event storms!)
/// - Normalizes raw cursor hover & active pickup/drag motion through `PhysicalGestureRecognizer`
///   into clean discrete `PetSignal` events (`input.pet.gentle`, `input.hover.static_stare`,
///   `input.shake.hover`, `input.pickup.start`, `input.shake.high_freq`, `input.pickup.drop`).
@MainActor
public final class DesktopTelemetryProducer: SignalProducer {
  public let producerId = "producer.desktop.telemetry"

  private var emitSink: (@MainActor (PetSignal) -> Void)?
  private weak var blackboard: (any ContextBlackboard)?
  private var timer: Timer?

  private var recognizer = PhysicalGestureRecognizer()
  private var lastPointerPoint: NSPoint?
  private var lastPointerTime: TimeInterval = 0
  private var lastWrittenPointerX: Double = .nan
  private var lastWrittenPointerY: Double = .nan
  private var lastWrittenGazeX: Double = .nan
  private var lastWrittenGazeY: Double = .nan

  /// Diagnostic counters proving zero SignalBus storm under high-frequency blackboard telemetry.
  public private(set) var totalBlackboardSamples: Int = 0
  public private(set) var totalEmittedGestureSignals: Int = 0

  /// Host supplies the currently visible primary actor's screen frame (floating or right-edge parasite).
  public var activeActorGeometryProvider: (@MainActor () -> ActorScreenGeometry?)?

  public init() {}

  public func start(
    emittingTo sink: @escaping @MainActor (PetSignal) -> Void,
    blackboard: any ContextBlackboard
  ) {
    self.emitSink = sink
    self.blackboard = blackboard
    startTimerIfNeeded()
  }

  public func stop() {
    timer?.invalidate()
    timer = nil
    recognizer.resetAll()
    emitSink = nil
  }

  /// Directly called by `DesktopFloatingStageAdapter` when a drag lift crosses the 6pt threshold.
  public func handleActorPickupStart(
    actorId: String = ActorRef.primaryPet.id,
    at screenPoint: NSPoint,
    now: TimeInterval = CACurrentMediaTime()
  ) {
    let event = recognizer.beginLiftDrag(x: Double(screenPoint.x), y: Double(screenPoint.y), now: now)
    writeLiftState(actorId: actorId, lifted: true, vx: 0, vy: 0)
    emit(event.toSignal(actorId: actorId))
  }

  /// Called continuously during an active lifted drag (60Hz mouseDragged) to update blackboard velocity
  /// for pendulum physics and detect `input.shake.high_freq`.
  public func handleActorLiftMoved(
    actorId: String = ActorRef.primaryPet.id,
    at screenPoint: NSPoint,
    now: TimeInterval = CACurrentMediaTime()
  ) {
    let (vx, vy, event) = recognizer.sampleLiftDrag(x: Double(screenPoint.x), y: Double(screenPoint.y), now: now)
    writeLiftState(actorId: actorId, lifted: true, vx: vx, vy: vy)
    if let event {
      emit(event.toSignal(actorId: actorId))
    }
  }

  /// Called when the user releases the lifted actor.
  public func handleActorPickupDrop(
    actorId: String = ActorRef.primaryPet.id,
    at screenPoint: NSPoint,
    now: TimeInterval = CACurrentMediaTime()
  ) {
    let event = recognizer.endLiftDrag(x: Double(screenPoint.x), y: Double(screenPoint.y), now: now)
    writeLiftState(actorId: actorId, lifted: false, vx: 0, vy: 0)
    if let event {
      emit(event.toSignal(actorId: actorId))
    }
  }

  /// Processes a single pointer telemetry sample (used both by the 30Hz timer and deterministic diagnostics).
  public func processPointerSample(_ mouse: NSPoint, now: TimeInterval = CACurrentMediaTime(), isMouseDown: Bool? = nil) {
    guard let blackboard else { return }
    totalBlackboardSamples += 1

    // 1. Update global pointer telemetry on ContextBlackboard (deadzone 0.5pt -> zero noise)
    let mx = Double(mouse.x)
    let my = Double(mouse.y)
    var speed: Double = 0
    if let prev = lastPointerPoint, lastPointerTime > 0 {
      let dt = max(0.004, min(0.25, now - lastPointerTime))
      speed = hypot(mx - Double(prev.x), my - Double(prev.y)) / dt
    }
    lastPointerPoint = mouse
    lastPointerTime = now

    if lastWrittenPointerX.isNaN || abs(mx - lastWrittenPointerX) > 0.5 {
      blackboard.set(.number(mx), for: BlackboardKey.pointerScreenX)
      lastWrittenPointerX = mx
    }
    if lastWrittenPointerY.isNaN || abs(my - lastWrittenPointerY) > 0.5 {
      blackboard.set(.number(my), for: BlackboardKey.pointerScreenY)
      lastWrittenPointerY = my
    }
    blackboard.set(.number(round(speed)), for: BlackboardKey.pointerSpeed)

    guard let geom = activeActorGeometryProvider?() else {
      return
    }

    // 2. Compute responsive radial nonlinear gaze vector [-1, 1] from actor's eye center to cursor
    //    Uses tanh(dist / 95pt) so even small nearby cursor moves produce vivid, unmistakable eye tracking!
    if geom.allowsGazeTracking {
      let eyeCenterX = geom.frame.midX
      let eyeCenterY = geom.frame.minY + geom.frame.height * 0.72
      let dx = mx - Double(eyeCenterX)
      let dy = my - Double(eyeCenterY)
      let dist = hypot(dx, dy)
      let gain = dist > 2.0 ? tanh(dist / 95.0) : 0.0
      let gx = dist > 2.0 ? max(-1.0, min(1.0, (dx / dist) * gain)) : 0.0
      let gy = dist > 2.0 ? max(-1.0, min(1.0, (dy / dist) * gain)) : 0.0
      if lastWrittenGazeX.isNaN || abs(gx - lastWrittenGazeX) > 0.003 {
        blackboard.set(.number(gx), for: BlackboardKey.gazeX(actorId: geom.actorId))
        lastWrittenGazeX = gx
      }
      if lastWrittenGazeY.isNaN || abs(gy - lastWrittenGazeY) > 0.003 {
        blackboard.set(.number(gy), for: BlackboardKey.gazeY(actorId: geom.actorId))
        lastWrittenGazeY = gy
      }
    }

    // 3. Passive hover & gesture acquisition (strictly skipped while button pressed or lifted)
    let bodyRect = geom.frame.insetBy(dx: geom.frame.width * 0.14, dy: geom.frame.height * 0.10)
    let inside = bodyRect.contains(mouse)
    blackboard.set(.bool(inside), for: BlackboardKey.isHovered(actorId: geom.actorId))

    let buttonDown = isMouseDown ?? (NSEvent.pressedMouseButtons != 0)
    if buttonDown || recognizer.isLifted || !geom.allowsHoverGestures {
      if buttonDown && !recognizer.isLifted {
        recognizer.resetHoverState()
      }
      return
    }

    let inHead = inside && (mouse.y >= bodyRect.minY + bodyRect.height * 0.50)
    if let gesture = recognizer.sampleHover(
      x: mx,
      y: my,
      insideActorBounds: inside,
      inHeadRegion: inHead,
      now: now
    ) {
      emit(gesture.toSignal(actorId: geom.actorId))
    }
  }

  private func writeLiftState(actorId: String, lifted: Bool, vx: Double, vy: Double) {
    guard let blackboard else { return }
    blackboard.set(.bool(lifted), for: BlackboardKey.isLifted(actorId: actorId))
    blackboard.set(.number(vx), for: BlackboardKey.dragVelocityX(actorId: actorId))
    blackboard.set(.number(vy), for: BlackboardKey.dragVelocityY(actorId: actorId))
  }

  private func emit(_ signal: PetSignal) {
    totalEmittedGestureSignals += 1
    TransitionDiagnostics.shared.log(
      "l1.gestureSignal",
      "kind=\(signal.kind) actor=\(signal.targetActorId ?? "nil") samples=\(totalBlackboardSamples) signals=\(totalEmittedGestureSignals)"
    )
    emitSink?(signal)
  }

  public var isTimerRunning: Bool { timer != nil }
  private var isSuspended: Bool = false
  private var lastPolledMousePoint: NSPoint = NSPoint(x: CGFloat.nan, y: CGFloat.nan)
  private var lastPolledActorFrame: NSRect = .zero
  private var lastPolledSpeedNonZero: Bool = true

  public func setSuspended(_ suspended: Bool) {
    guard suspended != isSuspended else { return }
    isSuspended = suspended
    if suspended {
      timer?.invalidate()
      timer = nil
    } else if emitSink != nil {
      startTimerIfNeeded()
    }
  }

  private func startTimerIfNeeded() {
    guard timer == nil, !isSuspended else { return }
    // 15Hz with 15ms coalescing tolerance + zero-Task direct MainActor isolation + stationary early-out
    let t = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        guard let geom = self.activeActorGeometryProvider?() else { return }
        let mouse = NSEvent.mouseLocation
        let pointerMoved = self.lastPolledMousePoint.x.isNaN
          || abs(mouse.x - self.lastPolledMousePoint.x) >= 1.0
          || abs(mouse.y - self.lastPolledMousePoint.y) >= 1.0
        let actorMoved = (geom.frame != self.lastPolledActorFrame)
        if !pointerMoved && !actorMoved && !self.lastPolledSpeedNonZero {
          return
        }
        self.lastPolledMousePoint = mouse
        self.lastPolledActorFrame = geom.frame
        self.lastPolledSpeedNonZero = pointerMoved
        self.processPointerSample(mouse)
      }
    }
    t.tolerance = 0.015
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }
}
